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
@testable import BrevSyncEngine
import Foundation
import SQLite3
import Testing

@Suite("IMAP indexed retention sweep")
struct IMAPRetentionSweepTests {
    @Test("a repeated sweep touches only cached old payloads and rewrites no search row")
    func repeatedSweepTouchesOnlyCachedPayloads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brev-retention-sweep-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("index.sqlite")
        let engine = try BrevSyncEngine(databaseURL: databaseURL)
        let now = Date()
        let oldHeaders = (1 ... 100).map { uid in
            Self.header(uid: uid, date: now.addingTimeInterval(-200 * 86400 - Double(uid) * 60))
        }
        let recentHeaders = (101 ... 102).map { uid in Self.header(uid: uid, date: now.addingTimeInterval(-86400)) }
        await engine.storeHeaders(oldHeaders + recentHeaders, account: Self.account)
        let sources = RemovalCountingSourceCache(
            FileIMAPMessageSourceCache(rootDirectory: root.appendingPathComponent("sources"))
        )
        let bodies = RemovalCountingBodyCache(FileIMAPMessageBodyCache(rootDirectory: root.appendingPathComponent("bodies")))
        let cachedOld: Set<MessageHeader.ID> = ["INBOX:10", "INBOX:20", "INBOX:30"]
        let cachedRecent: Set<MessageHeader.ID> = ["INBOX:101", "INBOX:102"]
        for id in cachedOld.union(cachedRecent) {
            await seedPayload(id: id, sources: sources, bodies: bodies, engine: engine)
        }
        let backend = backend(index: engine, root: root, sourceCache: sources, bodyCache: bodies)

        await backend.applyRetention(folderID: "INBOX", retentionDays: 90, keepsBodies: true)

        #expect(await Set(sources.removedMessageIDs) == cachedOld)
        #expect(await sources.removedMessageIDs.count == cachedOld.count)
        #expect(await Set(bodies.removedMessageIDs) == cachedOld)
        #expect(await bodies.removedMessageIDs.count == cachedOld.count)
        #expect(await sources.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == cachedRecent)
        #expect(await bodies.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == cachedRecent)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == cachedRecent)

        await sources.resetRemovals()
        await bodies.resetRemovals()
        let searchRowsBeforeNoOpSweep = try Self.searchRowIDs(databaseURL)

        await backend.applyRetention(folderID: "INBOX", retentionDays: 90, keepsBodies: true)

        #expect(await sources.removedMessageIDs.isEmpty)
        #expect(await bodies.removedMessageIDs.isEmpty)
        #expect(try Self.searchRowIDs(databaseURL) == searchRowsBeforeNoOpSweep)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == cachedRecent)

        // An old message opened after the previous sweep is still evicted by the next one.
        await seedPayload(id: "INBOX:40", sources: sources, bodies: bodies, engine: engine)
        await backend.applyRetention(folderID: "INBOX", retentionDays: 90, keepsBodies: true)

        #expect(await sources.removedMessageIDs == ["INBOX:40"])
        #expect(await bodies.removedMessageIDs == ["INBOX:40"])
        #expect(await sources.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == cachedRecent)
        #expect(await bodies.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == cachedRecent)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == cachedRecent)
        await backend.disconnect()
    }

    @Test("a repeated headers-only sweep keeps pinned bodies and rewrites no search row")
    func repeatedHeadersOnlySweepRewritesNoSearchRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brev-retention-sweep-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("index.sqlite")
        let engine = try BrevSyncEngine(databaseURL: databaseURL)
        await engine.storeHeaders((1 ... 50).map { Self.header(uid: $0, date: Date()) }, account: Self.account)
        let sources = RemovalCountingSourceCache(
            FileIMAPMessageSourceCache(rootDirectory: root.appendingPathComponent("sources"))
        )
        let bodies = RemovalCountingBodyCache(FileIMAPMessageBodyCache(rootDirectory: root.appendingPathComponent("bodies")))
        let pinned: Set<MessageHeader.ID> = ["INBOX:20"]
        for id in ["INBOX:10", "INBOX:20"] {
            await seedPayload(id: id, sources: sources, bodies: bodies, engine: engine)
        }
        let backend = backend(index: engine, root: root, sourceCache: sources, bodyCache: bodies)

        await backend.applyRetention(folderID: "INBOX", retentionDays: nil, keepsBodies: false, keepingMessageIDs: pinned)

        #expect(try Self.messagesWithSearchBodyText(databaseURL) == pinned)
        #expect(await sources.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == pinned)
        let searchRowsBeforeNoOpSweep = try Self.searchRowIDs(databaseURL)

        await backend.applyRetention(folderID: "INBOX", retentionDays: nil, keepsBodies: false, keepingMessageIDs: pinned)

        #expect(try Self.searchRowIDs(databaseURL) == searchRowsBeforeNoOpSweep)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == pinned)

        // A message opened after the previous sweep is still evicted, and no other row is rewritten.
        // INBOX:40 holds the highest FTS rowid, so its rewrite may reuse it; check its body text instead.
        await seedPayload(id: "INBOX:40", sources: sources, bodies: bodies, engine: engine)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == pinned.union(["INBOX:40"]))
        let searchRowsBeforeEviction = try Self.searchRowIDs(databaseURL).filter { $0.key != "INBOX:40" }
        await backend.applyRetention(folderID: "INBOX", retentionDays: nil, keepsBodies: false, keepingMessageIDs: pinned)

        #expect(try Self.searchRowIDs(databaseURL).filter { $0.key != "INBOX:40" } == searchRowsBeforeEviction)
        #expect(try Self.messagesWithSearchBodyText(databaseURL) == pinned)
        #expect(await sources.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == pinned)
        #expect(await bodies.cachedMessageIDs(accountID: Self.account.id, folderID: "INBOX") == pinned)
        await backend.disconnect()
    }

    private func seedPayload(
        id: MessageHeader.ID,
        sources: RemovalCountingSourceCache,
        bodies: RemovalCountingBodyCache,
        engine: BrevSyncEngine
    ) async {
        let uid = Int(id.split(separator: ":").last ?? "") ?? 0
        let raw = "Content-Type: text/plain; charset=utf-8\r\n\r\nCobalt ledger \(uid)"
        await sources.setSource(IMAPMessageSource(uid: uid, rawMessage: raw), accountID: Self.account.id, messageID: id)
        await bodies.setBody(MessageBody(messageID: id), accountID: Self.account.id, messageID: id)
        await engine.storeRawMessage(Data(raw.utf8), for: id, account: Self.account)
    }

    private static func header(uid: Int, date: Date) -> MessageHeader {
        MessageHeader(
            id: "INBOX:\(uid)",
            threadID: "t\(uid)",
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.test"),
            subject: "Synthetic \(uid)",
            snippet: "",
            date: date
        )
    }

    /// Maps every indexed message to its FTS rowid; a rewrite always allocates a new rowid.
    private static func searchRowIDs(_ url: URL) throws -> [String: Int64] {
        var rows: [String: Int64] = [:]
        try query(url, "SELECT message_id, fts_rowid FROM message_search_index;") { stmt in
            rows[String(cString: sqlite3_column_text(stmt, 0))] = sqlite3_column_int64(stmt, 1)
        }
        return rows
    }

    private static func messagesWithSearchBodyText(_ url: URL) throws -> Set<String> {
        var ids = Set<String>()
        try query(url, "SELECT message_id FROM message_search WHERE body != '';") { stmt in
            ids.insert(String(cString: sqlite3_column_text(stmt, 0)))
        }
        return ids
    }

    private static func query(_ url: URL, _ sql: String, row: (OpaquePointer?) -> Void) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            row(stmt)
        }
    }

    private static let account = BrevAccount(id: "synthetic", displayName: "Synthetic", emailAddress: "reader@example.test")
    private static let folders = [Folder(id: "INBOX", name: "Inbox", role: .inbox)]

    private func backend(
        index: BrevSyncEngine,
        root: URL,
        sourceCache: any IMAPMessageSourceCache,
        bodyCache: any IMAPMessageBodyCache
    ) -> IMAPSMTPBackend {
        let configuration = IMAPAccountConfiguration(
            accountID: Self.account.id, emailAddress: Self.account.emailAddress, displayName: Self.account.displayName,
            incoming: MailServerSettings(kind: .imap, host: "imap.example.test", port: 993, tlsMode: .implicit,
                                         authentication: .password),
            outgoing: MailServerSettings(kind: .smtp, host: "smtp.example.test", port: 587, tlsMode: .startTLS,
                                         authentication: .password),
            credentialID: Self.account.id
        )
        let credential = MailAccountCredential(
            incomingUsername: "synthetic", outgoingUsername: "synthetic", secret: "fixture", authentication: .password
        )
        let folders =
            InMemoryIMAPFolderSnapshotCache(snapshotsByAccount: [Self.account.id: IMAPFolderCacheSnapshot(folders: Self.folders)])
        return IMAPSMTPBackend(account: Self.account, configuration: configuration, credential: credential,
                               listFolders: { _, _ in
                                   Issue.record("Retention must not connect")
                                   return []
                               }, folderCache: folders, headerCache: LegacyIMAPMailboxHeaderCache(rootDirectory: root),
                               sourceCache: sourceCache, bodyCache: bodyCache, localSearchIndex: index)
    }
}

/// Records each per-message source removal so a sweep's file-system work is observable.
private actor RemovalCountingSourceCache: IMAPMessageSourceCache {
    private let inner: any IMAPMessageSourceCache
    private(set) var removedMessageIDs: [MessageHeader.ID] = []

    init(_ inner: any IMAPMessageSourceCache) {
        self.inner = inner
    }

    func resetRemovals() {
        removedMessageIDs = []
    }

    func cachedMessageIDs(accountID: BrevAccount.ID, folderID: Folder.ID) async -> Set<MessageHeader.ID> {
        await inner.cachedMessageIDs(accountID: accountID, folderID: folderID)
    }

    func cachedMessageIDs(accountID: BrevAccount.ID, matching candidates: Set<MessageHeader.ID>) async -> Set<MessageHeader.ID> {
        await inner.cachedMessageIDs(accountID: accountID, matching: candidates)
    }

    func source(accountID: BrevAccount.ID, messageID: MessageHeader.ID) async -> IMAPMessageSource? {
        await inner.source(accountID: accountID, messageID: messageID)
    }

    func setSource(_ source: IMAPMessageSource, accountID: BrevAccount.ID, messageID: MessageHeader.ID) async {
        await inner.setSource(source, accountID: accountID, messageID: messageID)
    }

    func removeSource(accountID: BrevAccount.ID, messageID: MessageHeader.ID) async {
        removedMessageIDs.append(messageID)
        await inner.removeSource(accountID: accountID, messageID: messageID)
    }

    func removeSources(inFolder folderID: Folder.ID, accountID: BrevAccount.ID) async {
        await inner.removeSources(inFolder: folderID, accountID: accountID)
    }

    func removeSources(inFolder folderID: Folder.ID, accountID: BrevAccount.ID, exceptMessageIDs: Set<MessageHeader.ID>) async {
        await inner.removeSources(inFolder: folderID, accountID: accountID, exceptMessageIDs: exceptMessageIDs)
    }

    func sizeBytes(accountID: BrevAccount.ID) async -> Int {
        await inner.sizeBytes(accountID: accountID)
    }

    func clear(accountID: BrevAccount.ID) async {
        await inner.clear(accountID: accountID)
    }
}

/// Records each per-message parsed-body removal so a sweep's file-system work is observable.
private actor RemovalCountingBodyCache: IMAPMessageBodyCache {
    private let inner: any IMAPMessageBodyCache
    private(set) var removedMessageIDs: [MessageHeader.ID] = []

    init(_ inner: any IMAPMessageBodyCache) {
        self.inner = inner
    }

    func resetRemovals() {
        removedMessageIDs = []
    }

    func cachedMessageIDs(accountID: BrevAccount.ID, folderID: Folder.ID) async -> Set<MessageHeader.ID> {
        await inner.cachedMessageIDs(accountID: accountID, folderID: folderID)
    }

    func cachedMessageIDs(accountID: BrevAccount.ID, matching candidates: Set<MessageHeader.ID>) async -> Set<MessageHeader.ID> {
        await inner.cachedMessageIDs(accountID: accountID, matching: candidates)
    }

    func body(accountID: BrevAccount.ID, messageID: MessageHeader.ID) async -> MessageBody? {
        await inner.body(accountID: accountID, messageID: messageID)
    }

    func setBody(_ body: MessageBody, accountID: BrevAccount.ID, messageID: MessageHeader.ID) async {
        await inner.setBody(body, accountID: accountID, messageID: messageID)
    }

    func removeBody(accountID: BrevAccount.ID, messageID: MessageHeader.ID) async {
        removedMessageIDs.append(messageID)
        await inner.removeBody(accountID: accountID, messageID: messageID)
    }

    func removeBodies(inFolder folderID: Folder.ID, accountID: BrevAccount.ID) async {
        await inner.removeBodies(inFolder: folderID, accountID: accountID)
    }

    func removeBodies(inFolder folderID: Folder.ID, accountID: BrevAccount.ID, exceptMessageIDs: Set<MessageHeader.ID>) async {
        await inner.removeBodies(inFolder: folderID, accountID: accountID, exceptMessageIDs: exceptMessageIDs)
    }

    func sizeBytes(accountID: BrevAccount.ID) async -> Int {
        await inner.sizeBytes(accountID: accountID)
    }

    func clear(accountID: BrevAccount.ID) async {
        await inner.clear(accountID: accountID)
    }
}
