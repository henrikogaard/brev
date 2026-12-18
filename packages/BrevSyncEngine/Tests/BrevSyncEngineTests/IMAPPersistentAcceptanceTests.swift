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
import Testing

@Suite("Persistent IMAP cutover acceptance", .serialized)
struct IMAPPersistentAcceptanceTests {
    private let helpers = IMAPLegacyRecoveryTests()
    private let account = IMAPLegacyRecoveryTests.account
    private let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)

    @Test("10k historical headers survive failed archival, reopen and public recovery without stale content")
    func persistentLifecycle() async throws {
        let fixture = try IMAPLegacyRecoveryTests.Fixture(sqlite: true)
        defer { fixture.cleanUp() }
        let sourceRoot = fixture.root.appendingPathComponent("sources")
        let bodyRoot = fixture.root.appendingPathComponent("bodies")
        let legacyRoot = fixture.root.appendingPathComponent("legacy")
        let directory = legacyRoot.appendingPathComponent(MailCacheKeyNaming.hexKey(account.id))
            .appendingPathComponent("headers")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(MailCacheKeyNaming.hexKey(inbox.id)).json")
        let headers = (1 ... 10000).map { uid in
            helpers.header(uid, subject: "Quarantined historical \(uid)", date: TimeInterval(uid))
        }
        let data = try JSONEncoder().encode(helpers.snapshot(headers))
        try data.write(to: file)
        let initial = BrevSyncEngine(store: fixture.store)
        let current = (1 ... 50).map { helpers.header($0, subject: "Current server \($0)", date: 20000, isRead: true) }
        try await initial.storeIMAPPage(helpers.page(current, next: "before:1"), account: account)
        let other = BrevAccount(id: "isolated", displayName: "Other", emailAddress: "other@example.test")
        try await initial.storeIMAPPage(helpers.page([helpers.header(10000, subject: "Other account")]), account: other)
        let id = "INBOX:10000"
        await FileIMAPMessageSourceCache(rootDirectory: sourceRoot).setSource(
            IMAPMessageSource(uid: 10000, rawMessage: "Content-Type: text/plain\r\n\r\nstalesecret"),
            accountID: account.id, messageID: id
        )
        await FileIMAPMessageBodyCache(rootDirectory: bodyRoot).setBody(
            MessageBody(messageID: id, plainText: "stalesecret"), accountID: account.id, messageID: id
        )
        let legacy = LegacyIMAPMailboxHeaderCache(rootDirectory: legacyRoot)
        let adapter = IndexedIMAPMailboxHeaderCache(index: initial, account: account, legacy: legacy)
        try helpers.sql(fixture.databaseURL, """
        CREATE TRIGGER fail_large_archive BEFORE INSERT ON imap_legacy_recovery
        WHEN NEW.message_id = 'INBOX:9999' BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END;
        """)
        await #expect(throws: (any Error).self) { try await adapter.prepare(folderID: inbox.id) }
        #expect(try Data(contentsOf: file) == data)
        #expect(try helpers.scalar(fixture.databaseURL, "SELECT COUNT(*) FROM imap_legacy_recovery;") == 0)
        try helpers.sql(fixture.databaseURL, "DROP TRIGGER fail_large_archive;")
        let started = ContinuousClock.now
        try await adapter.prepare(folderID: inbox.id)
        let migration = ContinuousClock.now - started
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try helpers.scalar(fixture.databaseURL, "SELECT COUNT(*) FROM imap_legacy_recovery;") == 9950)

        let reopened = try BrevSyncEngine(databaseURL: fixture.databaseURL)
        #expect(try await reopened.imapHeaders(ids: current.map(\.id), folderID: inbox.id, account: account)
            .sorted { $0.id < $1.id } == current.sorted { $0.id < $1.id })
        #expect(try await reopened.imapHeaderMetadata(folderID: inbox.id, account: account)?.highestModSeq == 4)
        #expect(try await reopened.imapHeaderMetadata(folderID: inbox.id, account: account)?.nextPageToken == "before:1")
        #expect(await reopened.search(SearchQuery(text: "Quarantined"), account: account).isEmpty)
        #expect(try await reopened.imapThreadingHeaders(for: current, folderID: inbox.id, account: account).count == 50)
        let offline = helpers.backend(reopened, legacy: LegacyIMAPMailboxHeaderCache(rootDirectory: legacyRoot),
                                      sources: FileIMAPMessageSourceCache(rootDirectory: sourceRoot),
                                      bodies: FileIMAPMessageBodyCache(rootDirectory: bodyRoot))
        await #expect(throws: (any Error).self) { _ = try await offline.body(for: id) }
        await #expect(throws: (any Error).self) { _ = try await offline.rawSource(for: id) }
        #expect(await offline.cachedAttachmentMessages(in: [inbox]).allSatisfy { $0.header.id != id })

        let recorder = IMAPLegacyRecoveryTests.FetchRecorder()
        let mutations = IMAPLegacyRecoveryTests.FetchRecorder()
        let online = helpers.backend(reopened, legacy: legacy,
                                     sources: FileIMAPMessageSourceCache(rootDirectory: sourceRoot),
                                     bodies: FileIMAPMessageBodyCache(rootDirectory: bodyRoot),
                                     fetch: { _, _, _, uid in
                                         IMAPMessageSource(uid: uid, rawMessage: "Content-Type: text/plain\r\n\r\nFresh server")
                                     }, messages: { _, _, _, token, _ in
                                         await recorder.record(token)
                                         return IMAPMessageListingPage(messages: [IMAPMessageListing(
                                             uid: 10000, messageID: "current@example.test", subject: "Recovered current",
                                             from: Correspondent(email: "sender@example.test"), to: [], cc: [], bcc: [],
                                             date: Date(timeIntervalSince1970: 30000), isRead: true, isFlagged: true,
                                             isAnswered: false
                                         )], uidValidity: 777, highestModSeq: 4, nextPageToken: nil)
                                     }, condstore: { _, _, _, _ in (highestModSeq: 4, uidValidity: 777, changes: []) },
                                     flag: { _, _, _, _, _, _ in await mutations.record("flag") },
                                     move: { _, _, source, uids, destination, _ in
                                         await mutations.record("\(source)->\(destination)")
                                         return IMAPMoveResult(uidValidity: 777,
                                                               uidMappings: Dictionary(uniqueKeysWithValues: uids
                                                                   .map { ($0, $0) }))
                                     })
        try await online.refresh(folder: inbox)
        try await online.refresh(folder: inbox)
        #expect(await recorder.tokens == ["first", "first"])
        #expect(try await reopened.imapHeaders(ids: [id], folderID: inbox.id, account: account).first?
            .subject == "Recovered current")
        await #expect(throws: (any Error).self) { _ = try await offline.rawSource(for: id) }
        #expect(try await online.rawSource(for: id).contains("Fresh server"))
        #expect(try await offline.body(for: id).plainText?.contains("Fresh server") == true)
        try await online.connect()
        try await online.setRead(false, for: [id])
        #expect(try await reopened.imapHeaders(ids: [id], folderID: inbox.id, account: account).first?.isRead == false)
        let undo = try #require(try await online.moveWithUndo(
            messageIDs: [id], from: inbox, to: Folder(id: "Archive", name: "Archive", role: .archive),
            sourceID: MailSourceID(accountID: account.id, mailboxID: account.id)
        ))
        #expect(try await reopened.imapHeaders(ids: [id], folderID: inbox.id, account: account).isEmpty)
        #expect(try await undo.restore() == [id: id])
        #expect(await mutations.tokens == ["flag", "INBOX->Archive", "Archive->INBOX"])
        try await online.refresh(folder: inbox)
        #expect(try await reopened.imapHeaders(ids: [id], folderID: inbox.id, account: account).first?.isRead == true)
        #expect(await recorder.tokens == ["first", "first", "first"])
        await online.disconnect()

        try await offline.resetLocalCacheAndIndex(for: MailSourceID(accountID: account.id, mailboxID: account.id))
        let cleared = try BrevSyncEngine(databaseURL: fixture.databaseURL)
        #expect(try helpers.scalar(
            fixture.databaseURL,
            "SELECT COUNT(*) FROM imap_legacy_recovery WHERE header_json IS NOT NULL;"
        ) == 0)
        #expect(try await cleared.hasIMAPRecoveryRecord(messageID: id, account: account))
        #expect(await cleared.cachedRawMessage(for: id, account: account) == nil)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file)
        try await IndexedIMAPMailboxHeaderCache(index: cleared, account: account,
                                                legacy: LegacyIMAPMailboxHeaderCache(rootDirectory: legacyRoot))
            .prepare(folderID: inbox.id)
        #expect(try await cleared.imapHeaders(ids: [id], folderID: inbox.id, account: account).isEmpty)
        #expect(try await cleared.imapHeaders(ids: [id], folderID: inbox.id, account: other).count == 1)
        let accounts = InMemoryAccountStore()
        await accounts.add(account)
        await accounts.add(other)
        let connector = IMAPAccountConnector(accountStore: accounts,
                                             configurationStore: InMemoryIMAPAccountConfigurationStore(),
                                             credentialStore: InMemoryMailCredentialStore(), listFolders: { _, _ in [] },
                                             sourceCache: FileIMAPMessageSourceCache(rootDirectory: sourceRoot),
                                             bodyCache: FileIMAPMessageBodyCache(rootDirectory: bodyRoot),
                                             localSearchIndex: { _ in cleared })
        await connector.removeAccount(account.id)
        #expect(try helpers.scalar(fixture.databaseURL, "SELECT COUNT(*) FROM imap_legacy_recovery;") == 0)
        #expect(try await cleared.imapHeaders(ids: [id], folderID: inbox.id, account: other).count == 1)
        print(
            "PERF persistent-recovery rows=10000 indexed=50 quarantine=9950 legacy_bytes=\(data.count) archive_duration=\(migration) first_page_requests=3 mutations=3 isolation=passed restart=passed"
        )
    }

    // MARK: - UIDVALIDITY change across a relaunch (#269)

    @Test("a cached relaunch re-validates UIDVALIDITY after a foreground read cancels the background refresh")
    func relaunchRevalidatesAfterForegroundRead() async throws {
        let relaunch = try await UIDValidityRelaunch(helpers: helpers)
        defer { relaunch.cleanUp() }
        let backend = relaunch.backend()
        try await backend.connect()

        let first = try await backend.messages(in: inbox, pageToken: nil)
        #expect(!first.headers.isEmpty)
        #expect(!first.headers.map(\.id).contains("INBOX:101"))
        _ = try? await backend.body(for: first.headers[0].id)

        try await relaunch.expectResynced(backend)
        await backend.disconnect()
    }

    @Test("the IDLE SELECT detects a UIDVALIDITY change without a listing")
    func idleSelectDetectsUIDValidityChange() async throws {
        let relaunch = try await UIDValidityRelaunch(helpers: helpers)
        defer { relaunch.cleanUp() }
        let backend = relaunch.backend(idleSelections: [778])
        try await backend.connect()
        let changes = backend.subscribeToChanges()
        let drain = Task { for await _ in changes {} }
        defer { drain.cancel() }

        try await relaunch.expectResynced(backend)
        await backend.disconnect()
    }

    @Test("re-selecting the watched folder re-validates UIDVALIDITY")
    func idleReselectRevalidatesUIDValidity() async throws {
        let relaunch = try await UIDValidityRelaunch(helpers: helpers, serverUIDValidity: 777)
        defer { relaunch.cleanUp() }
        let backend = relaunch.backend(idleSelections: [777, 778])
        try await backend.connect()
        let changes = backend.subscribeToChanges()
        let drain = Task { for await _ in changes {} }
        defer { drain.cancel() }

        #expect(try await UIDValidityRelaunch.poll { await relaunch.server.subscriptions == ["INBOX"] })
        _ = try await backend.messages(in: UIDValidityRelaunch.archive, pageToken: nil)
        #expect(try await UIDValidityRelaunch.poll { await relaunch.server.subscriptions == ["INBOX", "Archive"] })
        await backend.focusInboxForBackgroundSubscription()
        #expect(try await UIDValidityRelaunch.poll {
            await relaunch.server.subscriptions == ["INBOX", "Archive", "INBOX"]
        })

        try await relaunch.expectResynced(backend)
        await backend.disconnect()
    }

    @Test("an explicit refresh detects a UIDVALIDITY change on a cached relaunch")
    func explicitRefreshDetectsUIDValidityChange() async throws {
        let relaunch = try await UIDValidityRelaunch(helpers: helpers)
        defer { relaunch.cleanUp() }
        let backend = relaunch.backend()

        try await backend.refresh(folder: inbox)

        try await relaunch.expectResynced(backend)
        await backend.disconnect()
    }
}

/// The "previous launch" left INBOX cached at UIDVALIDITY 777 (first page
/// 51-100 plus the `before:51` window 1-50) and queued one INBOX and one
/// Archive mutation. The relaunched backend starts with an empty legacy cache
/// over the reopened SQLite store while the server now reports UIDVALIDITY 778.
private struct UIDValidityRelaunch {
    static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    static let archive = Folder(id: "Archive", name: "Archive", role: .archive)

    let helpers: IMAPLegacyRecoveryTests
    let fixture: IMAPLegacyRecoveryTests.Fixture
    let engine: BrevSyncEngine
    let server: Server
    let queue: UserDefaultsMutationQueue
    let conflicts: UserDefaultsMutationConflictStore
    let inboxMutation = PendingMutation(kind: .setRead(true), messageIDs: ["INBOX:7"])
    let archiveMutation = PendingMutation(kind: .delete, messageIDs: ["Archive:7"])
    private let defaultsSuite = "brev-uidvalidity-relaunch-\(UUID().uuidString)"

    init(helpers: IMAPLegacyRecoveryTests, serverUIDValidity: Int = 778) async throws {
        self.helpers = helpers
        fixture = try IMAPLegacyRecoveryTests.Fixture(sqlite: true)
        let account = IMAPLegacyRecoveryTests.account
        let previous = BrevSyncEngine(store: fixture.store)
        let older = (1 ... 50).map { helpers.header($0, date: TimeInterval($0)) }
        let firstPage = (51 ... 100).map { helpers.header($0, date: TimeInterval($0)) }
        // The older window is written first: every page write replaces the
        // folder's next-page token, and the first page owns it.
        try await previous.storeIMAPPage(helpers.page(older, token: "before:51"), account: account)
        try await previous.storeIMAPPage(helpers.page(firstPage, next: "before:51"), account: account)
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        queue = UserDefaultsMutationQueue(defaults: defaults)
        conflicts = UserDefaultsMutationConflictStore(defaults: defaults)
        try await queue.enqueue(inboxMutation)
        try await queue.enqueue(archiveMutation)
        engine = try BrevSyncEngine(databaseURL: fixture.databaseURL)
        server = Server(uidValidity: serverUIDValidity)

        let metadata = try await engine.imapHeaderMetadata(folderID: "INBOX", account: account)
        #expect(metadata?.uidValidity == 777)
        #expect(metadata?.nextPageToken == "before:51")
        #expect(try count("message_headers", "uid BETWEEN 1 AND 100") == 100)
        #expect(try count("imap_page_windows", "page_key = 'before:51'") == 50)
    }

    func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        fixture.cleanUp()
    }

    func backend(idleSelections: [Int]? = nil) -> IMAPSMTPBackend {
        let server = server
        var idleEvents: IMAPSMTPBackend.IdleEventOperation?
        if let idleSelections {
            idleEvents = { _, _, folderID in await server.subscribe(folderID: folderID, selections: idleSelections) }
        }
        return helpers.backend(
            engine,
            legacy: InMemoryIMAPMailboxHeaderCache(),
            sources: InMemoryIMAPMessageSourceCache(),
            bodies: InMemoryIMAPMessageBodyCache(),
            messages: { _, _, folderID, _, _ in
                let uidValidity = await server.uidValidity
                let messages = folderID == "INBOX" ? [IMAPMessageListing(
                    uid: 101, messageID: "renumbered@example.test", subject: "After renumber",
                    from: Correspondent(email: "sender@example.test"), to: [], cc: [], bcc: [],
                    date: Date(timeIntervalSince1970: 500), isRead: false, isFlagged: false, isAnswered: false
                )] : []
                return IMAPMessageListingPage(messages: messages, uidValidity: uidValidity, highestModSeq: 4,
                                              nextPageToken: nil)
            },
            condstore: { _, _, _, _ in (highestModSeq: 4, uidValidity: await server.uidValidity, changes: []) },
            idleEvents: idleEvents,
            queue: queue,
            conflicts: conflicts,
            extraFolders: [IMAPFolderListing(path: "Archive", displayName: "Archive", delimiter: "/",
                                             flags: [], role: .archive)]
        )
    }

    /// Waits for the refetch at the new UIDVALIDITY to land, then checks that
    /// nothing from the old generation survived and the INBOX mutation became
    /// a conflict while the Archive one stayed queued.
    func expectResynced(_ backend: IMAPSMTPBackend) async throws {
        let account = IMAPLegacyRecoveryTests.account
        let settled = try await Self.poll {
            try count("folder_sync_state", "folder_id = 'INBOX' AND uid_validity = 778") == 1
        }
        #expect(settled)
        let uidValidity = try await engine.imapHeaderMetadata(folderID: "INBOX", account: account)?.uidValidity
        #expect(uidValidity == nil || uidValidity == 778)
        #expect(try count("folder_sync_state", "folder_id = 'INBOX' AND uid_validity = 777") == 0)
        #expect(try count("message_headers", "folder_id = 'INBOX' AND uid BETWEEN 1 AND 100") == 0)
        #expect(try count("imap_page_windows", "folder_id = 'INBOX' AND page_key = 'before:51'") == 0)
        #expect(try await queue.pending().map(\.id) == [archiveMutation.id])
        let recorded = try await conflicts.conflicts()
        #expect(recorded.map(\.mutation.id) == [inboxMutation.id])
        #expect(recorded.map(\.reason) == [.targetMissing])
        let page = try await backend.messages(in: Self.inbox, pageToken: nil)
        #expect(page.headers.map(\.id) == ["INBOX:101"])
    }

    private func count(_ table: String, _ predicate: String) throws -> Int {
        try helpers.scalar(
            fixture.databaseURL,
            "SELECT COUNT(*) FROM \(table) WHERE account_id = '\(IMAPLegacyRecoveryTests.account.id)' AND \(predicate);"
        )
    }

    /// Polls `condition` until it holds or the deadline passes.
    static func poll(
        timeout: Duration = .seconds(3),
        _ condition: () async throws -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try await condition()
    }

    /// Server double: one UIDVALIDITY shared by SELECT, CONDSTORE and listings.
    /// The n-th INBOX IDLE subscription reports `selections[n]` (the last one
    /// repeats) and moves the server to it; other folders report nothing.
    actor Server {
        private(set) var uidValidity: Int
        private(set) var subscriptions: [String] = []
        private var continuations: [AsyncThrowingStream<IMAPIdleEvent, any Error>.Continuation] = []

        init(uidValidity: Int) {
            self.uidValidity = uidValidity
        }

        func subscribe(folderID: String, selections: [Int]) -> AsyncThrowingStream<IMAPIdleEvent, any Error> {
            let (stream, continuation) = AsyncThrowingStream<IMAPIdleEvent, any Error>.makeStream()
            let inboxSubscriptions = subscriptions.filter { $0 == "INBOX" }.count
            subscriptions.append(folderID)
            if folderID == "INBOX", !selections.isEmpty {
                let selected = selections[min(inboxSubscriptions, selections.count - 1)]
                uidValidity = selected
                continuation.yield(.selected(uidValidity: selected))
            }
            continuations.append(continuation)
            return stream
        }
    }
}
