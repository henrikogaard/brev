/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

import Foundation
import SQLite3

/// Detects that a local store was encrypted with a key this device no longer has.
///
/// The encryption key never leaves the device, so a restore onto a new device or a
/// Keychain reset leaves rows that can never be read again. Each store keeps a
/// one-way fingerprint of its key. Rows are only discarded when that fingerprint
/// proves the key changed, or when a store without one holds several encrypted
/// rows and the current key opens none of them. A key that cannot be read right
/// now, a single damaged row and an in-memory test key never discard anything.
public struct LocalStoreKeyRecovery {
    /// One column that can hold `BRV1` payloads.
    public struct EncryptedColumn: Sendable {
        let table: String
        let name: String

        /// Names an encrypted column of a store table.
        public init(_ table: String, _ name: String) {
            self.table = table
            self.name = name
        }
    }

    private enum KeyState {
        /// A stored row opened, or there was nothing encrypted to test.
        case current
        case replaced
        /// Too little evidence to decide, so the store stays exactly as it is.
        case undecided
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let encryptedPrefix = "X'42525631'"

    private let database: OpaquePointer
    private let cipher: LocalStoreCipher

    /// Creates a check for an open, writable connection that has no transaction in progress.
    public init(database: OpaquePointer, cipher: LocalStoreCipher) {
        self.database = database
        self.cipher = cipher
    }

    /// Runs `discard` once if the key that encrypted this store is gone.
    ///
    /// The check and `discard` share one write transaction. Any failure rolls both
    /// back and leaves the store as it was, so its reads keep failing closed.
    /// - Parameters:
    ///   - mayContainEncryptedRows: False for schemas older than payload encryption.
    ///   - columns: Every encrypted column, smallest payloads first.
    ///   - discard: Removes the rebuildable cache and the unreadable authored rows.
    /// - Returns: Whether rows were discarded and committed.
    @discardableResult
    public func recoverIfKeyWasReplaced(
        mayContainEncryptedRows: Bool,
        columns: [EncryptedColumn],
        discard: () throws -> Void
    ) -> Bool {
        guard cipher.hasPersistentKey, let fingerprint = try? cipher.keyFingerprint() else { return false }
        if (try? storedFingerprint()) == fingerprint { return false }
        do {
            try execute("BEGIN IMMEDIATE;")
            // Another connection may have finished the same recovery meanwhile.
            let stored = try storedFingerprint()
            var state = KeyState.current
            if stored != fingerprint, mayContainEncryptedRows {
                state = try keyState(columns: columns, keyChanged: stored != nil)
            }
            if state == .replaced { try discard() }
            if state != .undecided, stored != fingerprint { try store(fingerprint) }
            try execute("COMMIT;")
            return state == .replaced
        } catch {
            try? execute("ROLLBACK;")
            return false
        }
    }

    /// Deletes rows whose encrypted columns the current key cannot open.
    /// Plaintext rows, readable rows and damaged envelopes stay.
    /// - Returns: The `returning` columns of each deleted row.
    public func deleteUnreadableRows(
        table: String,
        encryptedColumns: [String],
        returning: [String]
    ) throws -> [[String?]] {
        let selected = (["rowid"] + encryptedColumns + returning).joined(separator: ", ")
        var deleted: [(rowID: Int64, values: [String?])] = []
        try forEachRow("SELECT \(selected) FROM \(table);") { statement in
            let isUnreadable = encryptedColumns.indices.contains { opens(statement, column: Int32($0 + 1)) == false }
            guard isUnreadable else { return true }
            deleted.append((
                sqlite3_column_int64(statement, 0),
                returning.indices.map { text(statement, column: Int32(1 + encryptedColumns.count + $0)) }
            ))
            return true
        }
        for row in deleted {
            try execute("DELETE FROM \(table) WHERE rowid = \(row.rowID);")
        }
        return deleted.map(\.values)
    }

    private func keyState(columns: [EncryptedColumn], keyChanged: Bool) throws -> KeyState {
        var failures = 0
        var opened = false
        for column in columns {
            try forEachRow("""
            SELECT \(column.name) FROM \(column.table)
            WHERE substr(CAST(\(column.name) AS BLOB), 1, 4) = \(Self.encryptedPrefix);
            """) { statement in
                switch opens(statement, column: 0) {
                case true?: opened = true
                case false?: failures += 1
                case nil: break
                }
                // A changed key needs one unreadable row. Without a fingerprint, one readable row settles it.
                return keyChanged ? failures == 0 : !opened
            }
            if keyChanged ? failures > 0 : opened { break }
        }
        if keyChanged { return failures > 0 ? .replaced : .current }
        if opened || failures == 0 { return .current }
        return failures > 1 ? .replaced : .undecided
    }

    /// Whether the current key opens the payload, or nil when the payload says nothing about the key.
    private func opens(_ statement: OpaquePointer, column: Int32) -> Bool? {
        do {
            if sqlite3_column_type(statement, column) == SQLITE_TEXT {
                guard let value = text(statement, column: column), LocalStoreCipher.isEncryptedString(value) else { return nil }
                _ = try cipher.openString(value)
            } else {
                guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
                let value = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
                guard LocalStoreCipher.isEncrypted(value) else { return nil }
                _ = try cipher.open(value)
            }
            return true
        } catch LocalStoreCipherError.decryptionFailed {
            return false
        } catch {
            return nil
        }
    }

    // MARK: Fingerprint

    private func storedFingerprint() throws -> Data? {
        var tableExists = false
        try forEachRow("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'local_store_key';") { _ in
            tableExists = true
            return false
        }
        guard tableExists else { return nil }
        var fingerprint: Data?
        try forEachRow("SELECT fingerprint FROM local_store_key WHERE id = 1;") { statement in
            if let bytes = sqlite3_column_blob(statement, 0) {
                fingerprint = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            }
            return false
        }
        return fingerprint
    }

    private func store(_ fingerprint: Data) throws {
        try execute(
            "CREATE TABLE IF NOT EXISTS local_store_key (id INTEGER PRIMARY KEY CHECK (id = 1), fingerprint BLOB NOT NULL);"
        )
        let hex = fingerprint.map { String(format: "%02x", $0) }.joined()
        try execute("INSERT OR REPLACE INTO local_store_key (id, fingerprint) VALUES (1, X'\(hex)');")
    }

    // MARK: SQLite

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw SQLiteFailure() }
    }

    /// Steps through `sql` until `body` returns false.
    private func forEachRow(_ sql: String, body: (OpaquePointer) throws -> Bool) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteFailure()
        }
        defer { sqlite3_finalize(statement) }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard try body(statement) else { return }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw SQLiteFailure() }
    }

    private func text(_ statement: OpaquePointer, column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private struct SQLiteFailure: Error {}
}

/// Content that existed only on this device and was lost with its encryption key.
public struct LocalStoreRecoveryLoss: Codable, Sendable, Equatable {
    /// Address, or account identifier when no address is known, shown to the user.
    public let accountName: String
    /// Drafts, or attachments of a draft, with no copy at the mail provider.
    public var localDrafts: Int
    /// Drafts the provider also has, possibly without the latest changes.
    public var savedDrafts: Int
    /// Messages waiting on this device for their scheduled time.
    public var scheduledSends: Int

    /// Creates a loss summary for one account.
    public init(accountName: String, localDrafts: Int = 0, savedDrafts: Int = 0, scheduledSends: Int = 0) {
        self.accountName = accountName
        self.localDrafts = localDrafts
        self.savedDrafts = savedDrafts
        self.scheduledSends = scheduledSends
    }

    var isEmpty: Bool {
        localDrafts == 0 && savedDrafts == 0 && scheduledSends == 0
    }
}

/// Keeps losses on this device until the user has dismissed the notice about them.
public enum LocalStoreRecoveryLog {
    /// Preference key, also observed by the notice. Never synced or exported.
    public static let defaultsKey = "localStore.recoveryLosses"

    private static let lock = NSLock()

    /// Adds losses to those the user has not dismissed yet.
    public static func record(_ losses: [LocalStoreRecoveryLoss]) {
        record(losses, defaults: .standard)
    }

    static func record(_ losses: [LocalStoreRecoveryLoss], defaults: UserDefaults) {
        let new = losses.filter { !$0.isEmpty }
        guard !new.isEmpty else { return }
        lock.withLock {
            var all = Self.losses(in: defaults.data(forKey: defaultsKey) ?? Data())
            for loss in new {
                if let index = all.firstIndex(where: { $0.accountName == loss.accountName }) {
                    all[index].localDrafts += loss.localDrafts
                    all[index].savedDrafts += loss.savedDrafts
                    all[index].scheduledSends += loss.scheduledSends
                } else {
                    all.append(loss)
                }
            }
            defaults.set(try? JSONEncoder().encode(all), forKey: defaultsKey)
        }
    }

    /// Decodes a stored preference value.
    public static func losses(in data: Data) -> [LocalStoreRecoveryLoss] {
        (try? JSONDecoder().decode([LocalStoreRecoveryLoss].self, from: data)) ?? []
    }
}
