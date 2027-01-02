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

import BrevBackend
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail runtime sync")
struct GmailRuntimeSyncTests {
    @Test("an empty Gmail history pass never reads all cached messages")
    func emptyHistoryReadCost() async throws {
        let store = ObservedRuntimeStore()
        let client = RuntimeClient(emptyHistory: true)
        let backend = Self.backend(client: client, store: store)
        try await backend.connect()
        let scans = await store.fullScans
        try await backend.refreshMailbox(for: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id))
        #expect(await store.fullScans == scans)
        await backend.disconnect()
    }

    @Test("a late store read after disconnect cannot publish the completed sync")
    func disconnectWhilePublishing() async throws {
        let store = ObservedRuntimeStore()
        let backend = Self.backend(client: RuntimeClient(), store: store)
        try await backend.connect()
        let paused = await store.pauseAfterNextCommit()
        let refresh = Task { try await backend.refreshMailbox(for: MailSourceID(
            accountID: Self.account.id,
            mailboxID: Self.account.id
        )) }
        for await _ in paused {
            break
        }
        await backend.disconnect()
        await store.resume()
        await #expect(throws: CancellationError.self) { try await refresh.value }
        await #expect(throws: MailBackendError.self) { try await backend.folders() }
    }

    @Test("connect runs a bounded full sync when no history cursor exists")
    func connectRunsFullSync() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        let backend = Self.backend(client: client, store: store)

        try await backend.connect()

        #expect(try await store.accountState(accountID: Self.account.id)?.historyID == "h1")
        #expect(try await store.messages(accountID: Self.account.id).map(\.id) == ["m1"])
        #expect(await client.fullListCalls() == 1)
    }

    @Test("a genuinely complete full sync keeps a known empty label local")
    func knownEmptyLabel() async throws {
        let client = RuntimeClient(emptyHistory: true)
        let backend = Self.backend(client: client, store: InMemoryGmailAccountStore())
        try await backend.connect()
        let folder = Folder(id: "STARRED", name: "Starred", role: .starred)
        let availability = try #require(backend.extensionService(MailboxAvailabilityProviding.self))
        #expect(!availability.hasIncompleteCache(in: folder))
        for _ in 0 ..< 3 {
            let page = try await backend.messages(in: folder, pageToken: nil)
            #expect(page.headers.isEmpty)
            #expect(page.nextPageToken == nil)
        }
        #expect(await client.folderListCalls == 0)
    }

    @Test("delta history changes commit and emit bounded MailBackend events")
    func deltaSyncEmitsEvents() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        await client.setDelta(message: Self.message(labels: ["INBOX", "STARRED"]))
        let backend = Self.backend(client: client, store: store)
        let stream = backend.subscribeToChanges()
        let eventTask = Task { var iterator = stream.makeAsyncIterator(); return await iterator.next() }

        try await backend.connect()

        let receivedEvent = await eventTask.value
        let event = try #require(receivedEvent)
        guard case .messagesUpdated(_, let messageIDs) = event else {
            Issue.record("Expected a committed messagesUpdated event")
            return
        }
        #expect(messageIDs == ["m1"])
        #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1") == ["INBOX", "STARRED"])
        #expect(await client.historyCalls() == 1)
    }

    @Test("the summary-scan diff emits the same event as the decode-based diff")
    func sqliteDiffMatchesDecodedDiff() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-runtime-sync-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let client = RuntimeClient()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        await client.setDelta(message: Self.message(labels: ["INBOX", "STARRED"]))
        let backend = Self.backend(client: client, store: store)
        let stream = backend.subscribeToChanges()
        let eventTask = Task { var iterator = stream.makeAsyncIterator(); return await iterator.next() }

        try await backend.connect()

        let receivedEvent = await eventTask.value
        let event = try #require(receivedEvent)
        guard case .messagesUpdated(let folderID, let messageIDs) = event else {
            Issue.record("Expected a committed messagesUpdated event")
            return
        }
        #expect(folderID == "INBOX")
        #expect(messageIDs == ["m1"])
        #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1") == ["INBOX", "STARRED"])
        await backend.disconnect()
    }

    @Test("a Gmail account connects and syncs again when its local encryption key is gone")
    func replacedEncryptionKeyConnectsAndSyncs() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-new-key-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("gmail.sqlite")
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: keyA)
            try await store.replaceSnapshot(GmailAccountSnapshot(
                accountID: Self.account.id,
                state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
                labels: Self.labels,
                messages: [Self.message(labels: ["INBOX"])]
            ))
        }
        let client = RuntimeClient()
        let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: keyB)
        let backend = Self.backend(client: client, store: store)

        try await backend.connect()
        await backend.initialSyncSettled()

        #expect(try await store.messages(accountID: Self.account.id).map(\.snippet) == ["Runtime"])
        #expect(try await store.accountState(accountID: Self.account.id)?.historyID == "h1")
        #expect(try await backend.folders().contains { $0.role == .inbox })
        #expect(await client.fullListCalls() == 1)
        #expect(await client.historyCalls() == 0)
        await backend.disconnect()
    }

    @Test("archiving via another client publishes both the updated label and the Inbox removal")
    func archiveDeltaRemovesInboxRow() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        await client.setDelta(message: Self.message(labels: ["STARRED"]))
        let backend = Self.backend(client: client, store: store)
        let stream = backend.subscribeToChanges()
        try await backend.connect()
        await backend.initialSyncSettled()
        await backend.disconnect()

        var removed: [String] = []
        var updated: [String] = []
        for await event in stream {
            switch event {
            case .messagesRemoved("INBOX", let ids): removed.append(contentsOf: ids)
            case .messagesUpdated(_, let ids): updated.append(contentsOf: ids)
            default: break
            }
        }
        #expect(removed == ["m1"])
        #expect(updated == ["m1"])
    }

    @Test("deleting via another client takes the message out of the lists of labels it keeps")
    func trashDeltaRemovesLabelRows() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX", "STARRED", "UNREAD"])]
        ))
        await client.setDelta(message: Self.message(labels: ["STARRED", "UNREAD", "TRASH"]))
        let backend = Self.backend(client: client, store: store)
        let stream = backend.subscribeToChanges()
        try await backend.connect()
        await backend.initialSyncSettled()
        await backend.disconnect()

        var removed: [String: [String]] = [:]
        for await event in stream {
            if case .messagesRemoved(let folderID, let ids) = event { removed[folderID, default: []] += ids }
        }
        #expect(removed == ["INBOX": ["m1"], "STARRED": ["m1"], "ALL_MAIL": ["m1"]])
    }

    @Test("expired history cursor performs one full reconciliation")
    func expiredCursorFallsBackToFullSync() async throws {
        let client = RuntimeClient(historyExpired: true)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "expired"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        let backend = Self.backend(client: client, store: store)

        try await backend.connect()
        // Warm-cache connect returns after the cached hydrate; the reconcile
        // completes on the background pass.
        await backend.initialSyncSettled()

        #expect(try await store.accountState(accountID: Self.account.id)?.historyID == "h1")
        #expect(await client.historyCalls() == 1)
        #expect(await client.fullListCalls() == 1)
    }

    @Test("more waiting changes than one pass takes start over from the newest mail", arguments: GmailBacklog.allCases)
    func backlogFallsBackToFullSync(_ backlog: GmailBacklog) async throws {
        let client = RuntimeClient(backlog: backlog)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: []
        ))
        let backend = Self.backend(client: client, store: store)
        try await backend.connect()
        await backend.initialSyncSettled()

        #expect(try await store.accountState(accountID: Self.account.id)?.historyID == "h1")
        #expect(try await store.messages(accountID: Self.account.id).map(\.id) == ["m1"])

        // The next pass reads only what is new since then.
        let calls = await client.historyCalls()
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        try await backend.refreshMailbox(for: source)
        #expect(await client.historyCalls() == calls + 1)
        #expect(await client.fullListCalls() == 1)
        let health = try #require(backend.extensionService(SyncHealthReporting.self))
        #expect(await health.syncHealth(for: source).state == .healthy)
        await backend.disconnect()
    }

    @Test("cancellation does not advance the persisted cursor")
    func cancellationDoesNotAdvanceCursor() async throws {
        let client = RuntimeClient(cancelFullSync: true)
        let store = InMemoryGmailAccountStore()
        let backend = Self.backend(client: client, store: store)

        await #expect(throws: CancellationError.self) {
            try await backend.connect()
        }
        #expect(try await store.accountState(accountID: Self.account.id) == nil)
    }

    @Test("background refresh and sync health use the same reconciler")
    func backgroundRefreshAndHealth() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        let backend = Self.backend(client: client, store: store)
        try await backend.connect()
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let refresh = try #require(backend.extensionService(MailboxBackgroundRefreshing.self))
        try await refresh.refreshMailbox(for: source)
        let health = try #require(backend.extensionService(SyncHealthReporting.self))
        #expect(await health.syncHealth(for: source).state == .healthy)
    }

    @Test("a rejected credential reports authentication-required sync health")
    func reauthFailureReportsAuthenticationRequiredHealth() async throws {
        let client = RuntimeClient(failWithReauth: true)
        let store = InMemoryGmailAccountStore()
        let backend = Self.backend(client: client, store: store)
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let health = try #require(backend.extensionService(SyncHealthReporting.self))

        try? await backend.connect()
        await backend.initialSyncSettled()

        let snapshot = await health.syncHealth(for: source)
        #expect(snapshot.state == .authenticationRequired)
    }

    private static let account = BrevAccount(
        id: "gmail-api:runtime-subject",
        displayName: "Runtime User",
        emailAddress: "runtime@example.work",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static let labels = [
        GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
        GmailLabel(id: "STARRED", name: "Starred", type: "system")
    ]

    private static func message(labels: [String]) -> GmailMessage {
        GmailMessage(id: "m1", threadID: "t1", labelIDs: labels, snippet: "Runtime")
    }

    @Test("live sync polls history.list automatically while subscribed and stops on disconnect")
    func liveSyncPollsHistoryAutomaticallyAndStopsOnDisconnect() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        await client.setDelta(message: Self.message(labels: ["INBOX", "STARRED"]))

        let liveConfig = GmailLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 0.05,
            doorbellCompanionInterval: 60,
            wakeCoalesceDelay: 0,
            isAutomaticModeEnabled: { true },
            isInstantPushEnabled: { false }
        )
        let backend = Self.backend(client: client, store: store, liveSyncConfiguration: liveConfig)
        try await backend.connect()
        await backend.initialSyncSettled()
        let baselineHistoryCalls = await client.historyCalls()

        let stream = backend.subscribeToChanges()
        let consumer = Task {
            for await _ in stream {}
        }
        // A busy CI machine can start the first poll late, so wait for it instead of a fixed time.
        let deadline = ContinuousClock.now + .seconds(10)
        while await client.historyCalls() <= baselineHistoryCalls, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let afterPollCalls = await client.historyCalls()
        #expect(afterPollCalls > baselineHistoryCalls)

        await backend.disconnect()
        consumer.cancel()
        let callsAtDisconnect = await client.historyCalls()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await client.historyCalls() == callsAtDisconnect)
    }

    @Test("live sync stays idle when fetch schedule is manual")
    func liveSyncRespectsManualSchedule() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        let liveConfig = GmailLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 0.05,
            isAutomaticModeEnabled: { false },
            isInstantPushEnabled: { true }
        )
        let backend = Self.backend(client: client, store: store, liveSyncConfiguration: liveConfig)
        try await backend.connect()
        await backend.initialSyncSettled()
        let baseline = await client.historyCalls()

        let stream = backend.subscribeToChanges()
        let consumer = Task {
            for await _ in stream {}
        }
        try await Task.sleep(for: .milliseconds(160))
        #expect(await client.historyCalls() == baseline)
        consumer.cancel()
        await backend.disconnect()
    }

    @Test("opt-in IMAP IDLE doorbell wake triggers immediate history reconcile")
    func doorbellWakeTriggersImmediateReconcile() async throws {
        let client = RuntimeClient()
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "h0"),
            labels: Self.labels,
            messages: [Self.message(labels: ["INBOX"])]
        ))
        let doorbell = StubGmailWakeDoorbell()
        let liveConfig = GmailLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 60,
            doorbellCompanionInterval: 60,
            wakeCoalesceDelay: 0.01,
            isAutomaticModeEnabled: { true },
            isInstantPushEnabled: { true },
            doorbellFactory: { doorbell }
        )
        let backend = Self.backend(client: client, store: store, liveSyncConfiguration: liveConfig)
        try await backend.connect()
        await backend.initialSyncSettled()
        let baseline = await client.historyCalls()

        let stream = backend.subscribeToChanges()
        let consumer = Task {
            for await _ in stream {}
        }
        // A busy CI machine can be late to listen and to react, so wait for both instead of a fixed time.
        let deadline = ContinuousClock.now + .seconds(10)
        while !doorbell.isHeard, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        doorbell.triggerWake()
        while await client.historyCalls() <= baseline, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.historyCalls() > baseline)

        consumer.cancel()
        doorbell.finish()
        await backend.disconnect()
    }

    @Test("IMAP IDLE doorbell parser encodes XOAUTH2 and detects mailbox notices cleanly")
    func imapIdleParserBehavior() {
        let encoded = GmailIMAPIdleResponseParser.xoauth2InitialResponse(
            email: "henrik@ogard.no",
            accessToken: "ya29.test-token"
        )
        let decoded = Data(base64Encoded: encoded).flatMap { String(data: $0, encoding: .utf8) }
        #expect(decoded == "user=henrik@ogard.no\u{01}auth=Bearer ya29.test-token\u{01}\u{01}")

        #expect(GmailIMAPIdleResponseParser.isMailboxChangeNotice("* 42 EXISTS"))
        #expect(GmailIMAPIdleResponseParser.isMailboxChangeNotice("* 7 EXPUNGE"))
        #expect(GmailIMAPIdleResponseParser.isMailboxChangeNotice("* 12 FETCH (FLAGS (\\Seen))"))
        #expect(!GmailIMAPIdleResponseParser.isMailboxChangeNotice("* OK Still here"))
        #expect(!GmailIMAPIdleResponseParser.isMailboxChangeNotice("* BYE LOGOUT Requested"))
        #expect(GmailIMAPIdleResponseParser.isIdleContinuation("+ idling"))
        #expect(GmailIMAPIdleResponseParser.taggedStatus(for: "A1 OK Success", tag: "A1") == .ok)
        #expect(GmailIMAPIdleResponseParser.taggedStatus(for: "A1 NO [ALERT] IMAP access is disabled", tag: "A1") == .no)
        #expect(GmailIMAPIdleResponseParser.indicatesIMAPDisabled("A1 NO [ALERT] Your domain administrator has disabled IMAP"))
        #expect(!GmailIMAPIdleResponseParser.indicatesIMAPDisabled("A1 NO Temporary system error"))
    }

    private static func backend(
        client: RuntimeClient,
        store: any GmailAccountStore,
        liveSyncConfiguration: GmailLiveSyncConfiguration = .disabled
    ) -> GmailAPIBackend {
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: account.id)
        return GmailAPIBackend(
            account: account,
            transport: client,
            store: store,
            client: client,
            syncReconciler: reconciler,
            liveSyncConfiguration: liveSyncConfiguration
        )
    }
}

private final class StubGmailWakeDoorbell: GmailLiveWakeDoorbell, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Void>.Continuation?

    /// Whether somebody listens. A wake before that is lost.
    var isHeard: Bool { lock.withLock { continuation != nil } }

    func wakeEvents() -> AsyncStream<Void> {
        AsyncStream { continuation in
            self.lock.withLock { self.continuation = continuation }
        }
    }

    func triggerWake() {
        lock.withLock { _ = continuation?.yield(()) }
    }

    func finish() {
        lock.withLock {
            continuation?.finish()
            continuation = nil
        }
    }
}

/// How the changes since the last sync are too many for one pass.
enum GmailBacklog: CaseIterable {
    case pages, changes
}

private actor RuntimeClient: GmailAPIClientProtocol, GmailAPITransporting {
    private var deltaMessage: GmailMessage?
    private let emptyHistory: Bool
    private let backlog: GmailBacklog?
    private let historyExpired: Bool
    private let cancelFullSync: Bool
    private let failWithReauth: Bool
    private var fullCalls = 0
    private var historyCallsValue = 0

    init(emptyHistory: Bool = false, backlog: GmailBacklog? = nil, historyExpired: Bool = false,
         cancelFullSync: Bool = false, failWithReauth: Bool = false) {
        self.emptyHistory = emptyHistory
        self.backlog = backlog
        self.historyExpired = historyExpired
        self.cancelFullSync = cancelFullSync
        self.failWithReauth = failWithReauth
    }

    func setDelta(message: GmailMessage) { deltaMessage = message }
    func fullListCalls() -> Int { fullCalls }
    func historyCalls() -> Int { historyCallsValue }

    func profile() async throws -> GmailProfile { GmailProfile(emailAddress: "runtime@example.work", historyID: "h1") }
    func getProfile() async throws -> GmailProfile { try await profile() }
    func listLabels() async throws -> [GmailLabel] {
        [GmailLabel(id: "INBOX", name: "Inbox", type: "system"), GmailLabel(id: "STARRED", name: "Starred", type: "system")]
    }

    func getLabel(id: String) async throws -> GmailLabel { try #require(try await (listLabels()).first { $0.id == id }) }
    func listMessages(maxResults: Int, pageToken: String?, labelIDs: [String], query: String?,
                      includeSpamTrash: Bool) async throws -> GmailMessagePage {
        fullCalls += 1
        if cancelFullSync { throw CancellationError() }
        if failWithReauth { throw GmailAPIError.reauthenticationRequired }
        return GmailMessagePage(messages: [GmailMessageReference(id: "m1", threadID: "t1")])
    }

    private(set) var folderListCalls = 0
    func listMessages(labelID: String?, query: String?, pageToken: String?, maxResults: Int) async throws -> GmailMessagePage {
        folderListCalls += 1
        return GmailMessagePage()
    }

    func getMessage(id: String, format: GmailMessageFormat, metadataHeaders: [String]) async throws -> GmailMessage {
        deltaMessage ?? GmailMessage(id: id, threadID: "t1", labelIDs: ["INBOX"], snippet: "Runtime")
    }

    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage { try await getMessage(
        id: messageID,
        format: format,
        metadataHeaders: []
    ) }
    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment { GmailAttachment(
        id: attachmentID,
        data: ""
    ) }
    func listHistory(
        startHistoryID: String,
        maxResults: Int,
        pageToken: String?,
        labelID: String?,
        historyTypes: [GmailHistoryType]
    ) async throws -> GmailHistoryPage {
        historyCallsValue += 1
        if let backlog, startHistoryID == "h0" {
            switch backlog {
            case .pages: return GmailHistoryPage(history: [], nextPageToken: "page-\(historyCallsValue)", historyID: "h1")
            case .changes: return GmailHistoryPage(history: (0 ... 10000).map { GmailHistory(id: "\($0)") }, historyID: "h1")
            }
        }
        if emptyHistory || backlog != nil { return GmailHistoryPage(history: [], historyID: "h1") }
        if historyExpired { throw GmailAPIError.httpFailure(statusCode: 404) }
        let message = deltaMessage ?? GmailMessage(id: "m1", threadID: "t1", labelIDs: ["INBOX", "STARRED"], snippet: "Runtime")
        return GmailHistoryPage(
            history: [GmailHistory(
                id: "h1",
                labelsAdded: [GmailHistoryLabelChange(message: GmailMessageReference(id: message.id), labelIDs: ["STARRED"])]
            )],
            historyID: "h1"
        )
    }

    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }
}

private actor ObservedRuntimeStore: GmailAccountStore {
    private let base = InMemoryGmailAccountStore()
    private(set) var fullScans = 0
    private var entered: AsyncStream<Void>.Continuation?
    private var committed = false
    private var gate: CheckedContinuation<Void, Never>?

    func pauseAfterNextCommit() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        entered = continuation
        committed = false
        return stream
    }

    func resume() { gate?.resume(); gate = nil }
    func removeAccount(accountID: String) async throws { try await base.removeAccount(accountID: accountID) }
    func accountState(accountID: String) async throws -> GmailAccountState? { try await base.accountState(accountID: accountID) }
    func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws { try await base.replaceSnapshot(snapshot) }
    func apply(_ delta: GmailStoreDelta) async throws { try await base.apply(delta); committed = true }
    func messages(accountID: String) async throws -> [GmailMessage] {
        fullScans += 1
        return try await base.messages(accountID: accountID)
    }

    func message(accountID: String, messageID: String) async throws -> GmailMessage? {
        try await base.message(accountID: accountID, messageID: messageID)
    }

    func labels(accountID: String) async throws -> [GmailLabel] {
        if committed, let entered {
            self.entered = nil
            await withCheckedContinuation {
                gate = $0
                entered.yield(())
                entered.finish()
            }
        }
        return try await base.labels(accountID: accountID)
    }

    func messageLabelIDs(accountID: String, messageID: String) async throws -> [String] {
        try await base.messageLabelIDs(accountID: accountID, messageID: messageID)
    }
}
