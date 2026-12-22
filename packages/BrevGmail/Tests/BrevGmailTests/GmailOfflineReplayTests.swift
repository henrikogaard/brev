/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 The above copyright notice and this permission notice shall be included in all
 copies or substantial portions of the Software.
 */

import BrevBackend
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail offline mutation replay")
struct GmailOfflineReplayTests {
    @Test("queues only retryable idempotent mutations without content")
    func queuesRetryableMutation() async throws {
        let client = OfflineClient(failure: .transportFailure)
        let queue = InMemoryMutationQueue()
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store, queue: queue)

        try await backend.setRead(false, for: ["m1"])

        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(pending[0].kind == .setRead(false))
        #expect(pending[0].messageIDs == ["m1"])
    }

    @Test("replays mutations in order and removes only confirmed successes")
    func replaysInOrder() async throws {
        let client = OfflineClient()
        let queue = InMemoryMutationQueue()
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store, queue: queue)
        try await queue.enqueue(PendingMutation(kind: .setRead(false), messageIDs: ["m1"]))
        try await queue.enqueue(PendingMutation(kind: .setFlagged(true), messageIDs: ["m1"]))

        await backend.replayOfflineMutations()

        #expect(try await queue.pending().isEmpty)
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == [
            "INBOX",
            "UNREAD",
            "STARRED"
        ])
        #expect(await client.operationOrder() == ["UNREAD", "STARRED"])
    }

    @Test("Offline replay never reinterprets a missing label ID as a name or crosses mailboxes")
    func exactLabelReplay() async throws {
        let client = OfflineClient()
        let queue = InMemoryMutationQueue()
        let store = InMemoryGmailAccountStore()
        let conflicts = InMemoryConflictStore()
        let backend = try await Self.backend(client: client, store: store, queue: queue, conflicts: conflicts)
        let owner = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let other = MailSourceID(accountID: Self.account.id, mailboxID: "other")
        let missing = PendingMutation(kind: .setLabels(["Label_123"], isEnabled: true), sourceID: owner, messageIDs: ["m1"])
        let foreign = PendingMutation(kind: .setLabels(["STARRED"], isEnabled: true), sourceID: other, messageIDs: ["m1"])
        try await queue.enqueue(missing)
        try await queue.enqueue(foreign)
        try await queue.enqueue(PendingMutation(
            kind: .setLabels(["Label_456"], isEnabled: true), sourceID: owner, messageIDs: ["m1"]
        ))

        await backend.replayOfflineMutations()

        #expect(try await queue.pending().isEmpty)
        #expect(await client.operationOrder() == ["Label_456"])
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == ["INBOX", "Label_456"])
        let recorded = try await conflicts.conflicts()
        #expect(Set(recorded.map { $0.mutation.id }) == [missing.id, foreign.id])
        #expect(await backend.replayConflicts(for: other).isEmpty)
        if let conflict = recorded.first { await backend.dismissConflict(id: conflict.id, sourceID: other) }
        await backend.dismissAllConflicts(for: other)
        #expect(await backend.replayConflicts(for: owner).count == 2)
    }

    @Test("permanent authentication failure becomes a conflict and send is never queued")
    func recordsConflictAndExcludesSend() async throws {
        let client = OfflineClient(failure: .reauthenticationRequired)
        let queue = InMemoryMutationQueue()
        let conflicts = InMemoryConflictStore()
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store, queue: queue, conflicts: conflicts)
        try await queue.enqueue(PendingMutation(kind: .setFlagged(true), messageIDs: ["m1"]))

        await backend.replayOfflineMutations()

        #expect(try await queue.pending().isEmpty)
        #expect(try await conflicts.conflicts().count == 1)
        await #expect(throws: DraftValidationError.self) {
            try await backend.send(draft: Draft(id: "draft-1", subject: "No queue"))
        }
        #expect(try await queue.pending().isEmpty)
    }

    @Test("wake and Retry cannot replay the same pending batch concurrently")
    func concurrentReplay() async throws {
        let queue = InMemoryMutationQueue()
        let client = OfflineClient()
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore(), queue: queue)
        try await queue.enqueue(PendingMutation(kind: .setFlagged(true), messageIDs: ["m1"]))
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let (resume, release) = AsyncStream.makeStream(of: Void.self)
        await queue.pauseNextSnapshot {
            signal.finish()
            for await _ in resume {}
        }
        let first = Task { await backend.replayOfflineMutations() }
        for await _ in started {}
        await backend.replayOfflineMutations()
        release.finish()
        await first.value
        #expect(await client.operationOrder() == ["STARRED"])
        #expect(try await queue.pending().isEmpty)
    }

    @Test("a conflict storage failure keeps the rejected change for the next replay")
    func preservesUnrecordedConflict() async throws {
        let queue = InMemoryMutationQueue()
        let conflicts = InMemoryConflictStore()
        let backend = try await Self.backend(
            client: OfflineClient(failure: .reauthenticationRequired),
            store: InMemoryGmailAccountStore(), queue: queue, conflicts: conflicts
        )
        let mutation = PendingMutation(kind: .setFlagged(true), messageIDs: ["m1"])
        try await queue.enqueue(mutation)
        await conflicts.failNextAppend()

        await backend.replayOfflineMutations()
        #expect(try await queue.pending() == [mutation])
        #expect(try await conflicts.conflicts().isEmpty)
        await backend.replayOfflineMutations()
        #expect(try await queue.pending().isEmpty)
        #expect(try await conflicts.conflicts().map(\.mutation) == [mutation])
    }

    @Test("never queues a failed permanent delete as a trash replay")
    func excludesPermanentDeleteFromQueue() async throws {
        let client = OfflineClient(failure: .transportFailure, messageLabels: ["TRASH"])
        let queue = InMemoryMutationQueue()
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(
            client: client,
            store: store,
            queue: queue,
            messageLabels: ["TRASH"],
            grantedScopes: ["https://mail.google.com/"]
        )

        await #expect(throws: GmailAPIError.transportFailure) {
            try await backend.delete(messageIDs: ["m1"])
        }

        #expect(try await queue.pending().isEmpty)
    }

    @Test("scheduled messages and queued changes count as only on this device")
    func countsScheduledMessagesAndQueuedChanges() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-unsynced-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let queue = InMemoryMutationQueue()
        let connected = try await Self.backend(client: OfflineClient(failure: .transportFailure), store: store, queue: queue)
        // Settings asks through the protocol, where a missing implementation answers 0.
        let backend: any MailBackend = connected
        #expect(await backend.unsyncedChangeCount() == 0)

        _ = try await backend.send(draft: Draft(
            id: "later", to: [.init(email: "to@example.org")], subject: "Later",
            scheduledFor: Date().addingTimeInterval(3600)
        ))
        #expect(await backend.unsyncedChangeCount() == 1)
        try await backend.setRead(false, for: ["m1"])
        #expect(await backend.unsyncedChangeCount() == 2)

        // A backend that has not loaded its Outbox yet must not answer from an empty list.
        let starting: any MailBackend = GmailAPIBackend(
            account: Self.account, transport: OfflineClient(), store: store, offlineMutationQueue: queue
        )
        #expect(await starting.unsyncedChangeCount() == 2)

        await connected.discardAllMutations()
        #expect(await backend.unsyncedChangeCount() == 1)
        await connected.disconnect()
    }

    private static let account = BrevAccount(
        id: "gmail-api:offline-subject",
        displayName: "Offline User",
        emailAddress: "offline@example.work",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static func backend(
        client: OfflineClient,
        store: any GmailAccountStore,
        queue: InMemoryMutationQueue,
        conflicts: InMemoryConflictStore = InMemoryConflictStore(),
        messageLabels: [String] = ["INBOX"],
        grantedScopes: Set<String> = []
    ) async throws -> GmailAPIBackend {
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: account.id,
            state: GmailAccountState(accountID: account.id, emailAddress: account.emailAddress, historyID: "h1"),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                GmailLabel(id: "STARRED", name: "Starred", type: "system"),
                GmailLabel(id: "Label_456", name: "Renamed", type: "user"),
                GmailLabel(id: "Label_999", name: "Label_123", type: "user")
            ],
            messages: [GmailMessage(id: "m1", threadID: "t1", labelIDs: messageLabels)]
        ))
        let backend = GmailAPIBackend(
            account: account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: grantedScopes,
            syncReconciler: nil,
            offlineMutationQueue: queue,
            offlineMutationConflictStore: conflicts
        )
        try await backend.connect()
        return backend
    }
}

private actor InMemoryMutationQueue: OfflineMutationQueue {
    private var values: [PendingMutation] = []
    func enqueue(_ mutation: PendingMutation) throws { values.append(mutation) }
    private var gate: (@Sendable () async -> Void)?
    func pauseNextSnapshot(_ action: @escaping @Sendable () async -> Void) { gate = action }
    func pending() async throws -> [PendingMutation] {
        let snapshot = values
        let wait = gate
        gate = nil
        await wait?()
        return snapshot
    }

    func update(_ mutation: PendingMutation) throws {
        if let index = values.firstIndex(where: { $0.id == mutation.id }) { values[index] = mutation }
    }

    func remove(id: UUID) throws { values.removeAll { $0.id == id } }
    func removeAll() throws { values.removeAll() }
}

private actor InMemoryConflictStore: OfflineMutationConflictStore {
    private var values: [MutationConflict] = []
    private var shouldFail = false
    func failNextAppend() { shouldFail = true }
    func append(_ conflicts: [MutationConflict]) throws {
        if shouldFail {
            shouldFail = false
            throw CocoaError(.fileWriteUnknown)
        }
        values.append(contentsOf: conflicts)
    }

    func conflicts() throws -> [MutationConflict] { values }
    func remove(id: UUID) throws { values.removeAll { $0.id == id } }
    func removeAll() throws { values.removeAll() }
}

private actor OfflineClient: GmailAPIClientProtocol, GmailAPITransporting {
    private let failure: GmailAPIError?
    private var order: [String] = []
    private var messageValue: GmailMessage

    init(failure: GmailAPIError? = nil, messageLabels: [String] = ["INBOX"]) {
        self.failure = failure
        messageValue = GmailMessage(id: "m1", threadID: "t1", labelIDs: messageLabels)
    }

    func operationOrder() -> [String] { order }
    func profile() async throws -> GmailProfile { GmailProfile(emailAddress: "offline@example.work", historyID: "h1") }
    func getProfile() async throws -> GmailProfile { try await profile() }
    func listLabels() async throws -> [GmailLabel] { [
        GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
        GmailLabel(id: "STARRED", name: "Starred", type: "system"),
        GmailLabel(id: "Label_456", name: "Renamed", type: "user"),
        GmailLabel(id: "Label_999", name: "Label_123", type: "user")
    ] }
    func getLabel(id: String) async throws -> GmailLabel { GmailLabel(id: id, name: id, type: "system") }
    func listMessages(maxResults: Int, pageToken: String?, labelIDs: [String], query: String?,
                      includeSpamTrash: Bool) async throws -> GmailMessagePage { GmailMessagePage() }
    func listMessages(labelID: String?, query: String?, pageToken: String?,
                      maxResults: Int) async throws -> GmailMessagePage { GmailMessagePage() }
    func getMessage(id: String, format: GmailMessageFormat,
                    metadataHeaders: [String]) async throws -> GmailMessage { messageValue }
    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage { messageValue }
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
    ) async throws -> GmailHistoryPage { GmailHistoryPage() }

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

    func modifyMessageLabels(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws -> GmailMessage {
        if let failure { throw failure }
        order.append(contentsOf: addLabelIDs)
        let labels = Set(messageValue.labelIDs).subtracting(removeLabelIDs).union(addLabelIDs).sorted()
        messageValue = GmailMessage(id: messageValue.id, threadID: messageValue.threadID, labelIDs: labels)
        return messageValue
    }

    func batchModifyMessageLabels(messageIDs: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        if let failure { throw failure }
        _ = try await modifyMessageLabels(id: "m1", addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs)
    }

    func deleteMessage(id: String) async throws {
        if let failure { throw failure }
    }
}
