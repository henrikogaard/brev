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

@testable import BrevBackend
import CryptoKit
import Foundation
import SQLite3
import Testing

@Suite("Local store key recovery")
struct LocalStoreKeyRecoveryTests {
    private struct LockedKeyProvider: LocalStoreKeyProviding {
        func symmetricKey() throws -> SymmetricKey {
            throw LocalStoreCipherError.keychain(status: errSecInteractionNotAllowed)
        }
    }

    private struct DiscardFailure: Error {}

    /// A one-table store that counts how often the discard step ran.
    private final class Store {
        let database: OpaquePointer
        private(set) var discards = 0

        init() throws {
            var pointer: OpaquePointer?
            #expect(sqlite3_open(":memory:", &pointer) == SQLITE_OK)
            database = try #require(pointer)
            run("CREATE TABLE rows (value TEXT NOT NULL);")
        }

        deinit { sqlite3_close(database) }

        func run(_ sql: String) {
            #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        }

        func insert(_ values: [String]) {
            values.forEach { run("INSERT INTO rows VALUES ('\($0)');") }
        }

        var values: [String] {
            var statement: OpaquePointer?
            sqlite3_prepare_v2(database, "SELECT value FROM rows ORDER BY rowid;", -1, &statement, nil)
            defer { sqlite3_finalize(statement) }
            var result: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append(String(cString: sqlite3_column_text(statement, 0)))
            }
            return result
        }

        @discardableResult
        func recover(_ cipher: LocalStoreCipher, mayContainEncryptedRows: Bool = true, failing: Bool = false) -> Bool {
            let recovery = LocalStoreKeyRecovery(database: database, cipher: cipher)
            return recovery.recoverIfKeyWasReplaced(
                mayContainEncryptedRows: mayContainEncryptedRows, columns: [.init("rows", "value")]
            ) {
                discards += 1
                _ = try recovery.deleteUnreadableRows(table: "rows", encryptedColumns: ["value"], returning: [])
                if failing { throw DiscardFailure() }
            }
        }
    }

    private static func key(_ byte: UInt8) throws -> LocalStoreCipher {
        try LocalStoreCipher(rawKeyData: Data(repeating: byte, count: 32))
    }

    @Test("a replaced key discards only unreadable rows, once")
    func replacedKey() throws {
        let keyA = try Self.key(0xA1), keyB = try Self.key(0xB2)
        let store = try Store()
        #expect(!store.recover(keyA))
        try store.insert([keyA.sealString("old"), "plaintext"])
        #expect(!store.recover(keyA))

        #expect(store.recover(keyB))
        #expect(store.values == ["plaintext"])
        try store.insert([keyB.sealString("new")])
        #expect(!store.recover(keyB))
        #expect(store.discards == 1)
        #expect(store.values.count == 2)
    }

    @Test("a store from before fingerprints needs several unreadable rows and no readable one")
    func storeWithoutFingerprint() throws {
        let keyA = try Self.key(0xA1), keyB = try Self.key(0xB2)
        let replaced = try Store()
        try replaced.insert([keyA.sealString("one"), keyA.sealString("two")])
        #expect(replaced.recover(keyB))

        let damaged = try Store()
        try damaged.insert([keyA.sealString("damaged"), keyA.sealString("also damaged"), keyB.sealString("fine")])
        #expect(!damaged.recover(keyB))
        #expect(damaged.values.count == 3)

        let single = try Store()
        try single.insert([keyA.sealString("only")])
        #expect(!single.recover(keyB))
        // The rightful key still opens it and later proves a real replacement.
        #expect(!single.recover(keyA))
        #expect(single.recover(keyB))
    }

    @Test("damaged rows never count as a replaced key")
    func damagedRows() throws {
        let keyA = try Self.key(0xA1)
        let store = try Store()
        store.recover(keyA)
        let other = try Self.key(0xC3)
        try store.insert([keyA.sealString("fine"), other.sealString("damaged"), "BRV1:not-base64"])
        #expect(!store.recover(keyA))
        #expect(store.values.count == 3)

        let malformed = try Store()
        malformed.insert(["BRV1:AAAA", "BRV1:not-base64"])
        #expect(!malformed.recover(keyA))
        #expect(malformed.values.count == 2)
    }

    @Test("a locked Keychain, a cancelled prompt and an in-memory key discard nothing")
    func unavailableKey() throws {
        let keyA = try Self.key(0xA1)
        let store = try Store()
        store.recover(keyA)
        try store.insert([keyA.sealString("one"), keyA.sealString("two")])

        #expect(!store.recover(LocalStoreCipher(keyProvider: LockedKeyProvider())))
        #expect(!store.recover(.ephemeral()))
        #expect(!store.recover(.processEphemeral))
        #expect(store.values.count == 2)
        #expect(!store.recover(keyA))
        #expect(store.discards == 0)
    }

    @Test("a schema older than encryption is only marked")
    func olderSchema() throws {
        let store = try Store()
        store.insert(["BRV1: a plaintext subject", "BRV1: another"])
        #expect(try !store.recover(Self.key(0xB2), mayContainEncryptedRows: false))
        #expect(store.values.count == 2)
    }

    @Test("a failed discard changes nothing and is tried again")
    func failedDiscard() throws {
        let keyA = try Self.key(0xA1), keyB = try Self.key(0xB2)
        let store = try Store()
        store.recover(keyA)
        try store.insert([keyA.sealString("one"), "plaintext"])
        #expect(!store.recover(keyB, failing: true))
        #expect(store.values.count == 2)
        #expect(store.recover(keyB))
        #expect(store.values == ["plaintext"])
    }

    @Test("losses add up per account and empty ones are not kept")
    func recoveryLog() throws {
        let suite = "brev.key-recovery.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LocalStoreRecoveryLog.record([.init(accountName: "none@example.test")], defaults: defaults)
        #expect(defaults.object(forKey: LocalStoreRecoveryLog.defaultsKey) == nil)
        LocalStoreRecoveryLog.record(
            [.init(accountName: "a@example.test", localDrafts: 1, scheduledSends: 2)],
            defaults: defaults
        )
        LocalStoreRecoveryLog.record([
            .init(accountName: "a@example.test", savedDrafts: 1), .init(accountName: "b@example.test", localDrafts: 3)
        ], defaults: defaults)
        let stored = try #require(defaults.data(forKey: LocalStoreRecoveryLog.defaultsKey))
        #expect(LocalStoreRecoveryLog.losses(in: stored) == [
            .init(accountName: "a@example.test", localDrafts: 1, savedDrafts: 1, scheduledSends: 2),
            .init(accountName: "b@example.test", localDrafts: 3)
        ])
    }
}
