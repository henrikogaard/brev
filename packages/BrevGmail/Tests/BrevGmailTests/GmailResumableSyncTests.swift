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

@Suite("Gmail sync that continues where it was")
struct GmailResumableSyncTests {
    @Test("a sync that Gmail stops keeps what it got, and the next one fetches only the rest", arguments: [false, true])
    func interruptedDelta(sqlite: Bool) async throws {
        let server = SyncServer()
        await server.deliver(250)
        let store = try await Self.store(sqlite: sqlite)
        let reconciler = Self.reconciler(server, store: store)

        await server.setAllowance(120)
        await #expect(throws: GmailSyncError.self) { _ = try await reconciler.deltaSync() }

        #expect(try await store.messages(accountID: "acct").count == 120)
        #expect(try await store.accountState(accountID: "acct")?.historyID == "1")

        await server.setAllowance(nil)
        let outcome = try await reconciler.deltaSyncWithProvenance()

        #expect(try await store.messages(accountID: "acct").count == 250)
        #expect(outcome.state.historyID == "251")
        #expect(outcome.freshDeliveryIDs.count == 250)
        let served = await server.served
        #expect(served.count == 250)
        #expect(Set(served).count == 250)
    }

    @Test("the newest mail comes first and is there before the rest")
    func newestFirst() async throws {
        let server = SyncServer()
        await server.deliver(250)
        let store = try await Self.store(sqlite: false)
        let parts = Parts()

        _ = try await Self.reconciler(server, store: store).deltaSyncWithProvenance(
            beforeCommit: { _ in },
            didSavePart: { fresh in
                await parts.add(fresh)
            }
        )

        #expect(await server.served.first == SyncServer.id(250))
        #expect(await server.served.last == SyncServer.id(1))
        // The start, then two parts of 100. The last 50 come with the new position.
        let sizes = await parts.sets.map(\.count)
        #expect(sizes == [0, 100, 100])
        #expect(await parts.sets[1].contains(SyncServer.id(250)))
    }

    @Test("a new label on mail that is here costs no fetch")
    func labelsAreApplied() async throws {
        let server = SyncServer()
        let store = try await Self.store(sqlite: true, messages: [
            GmailMessage(id: "read", labelIDs: ["INBOX", "UNREAD"], snippet: "Kept text"),
            GmailMessage(id: "archived", labelIDs: ["INBOX"]),
            GmailMessage(id: "unclear", labelIDs: ["INBOX", "STARRED"])
        ])
        await server.append(GmailHistory(id: "2", labelsRemoved: [
            .init(message: .init(id: "read", labelIDs: ["INBOX"]), labelIDs: ["UNREAD"]),
            // Gmail leaves the list out when no label is left.
            .init(message: .init(id: "archived"), labelIDs: ["INBOX"]),
            // Nothing tells whether the star is still there.
            .init(message: .init(id: "unclear"), labelIDs: ["INBOX"]),
            .init(message: .init(id: "elsewhere"), labelIDs: ["INBOX"])
        ]))
        await server.setMessage(GmailMessage(id: "unclear", labelIDs: ["STARRED"]))

        _ = try await Self.reconciler(server, store: store).deltaSync()

        #expect(await server.served == ["unclear"])
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "read") == ["INBOX"])
        #expect(try await store.message(accountID: "acct", messageID: "read")?.snippet == "Kept text")
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "archived").isEmpty)
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "unclear") == ["STARRED"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "2")
    }

    @Test("a label that was deleted since doesn't stop the sync")
    func deletedLabel() async throws {
        let server = SyncServer()
        let store = try await Self.store(sqlite: true, messages: [GmailMessage(id: "m", labelIDs: ["INBOX"])])
        await server.append(GmailHistory(id: "2", labelsAdded: [
            .init(message: .init(id: "m", labelIDs: ["INBOX", "Label_gone"]), labelIDs: ["Label_gone"])
        ]))

        _ = try await Self.reconciler(server, store: store).deltaSync()

        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "m") == ["INBOX"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "2")
    }

    @Test("more new mail than five minutes of quota starts over from the newest")
    func hugeBacklog() async throws {
        let server = SyncServer()
        await server.deliver(1001)
        let store = try await Self.store(sqlite: false)
        await #expect(throws: GmailSyncError.historyEventLimitExceeded(limit: 1000)) {
            _ = try await Self.reconciler(server, store: store).deltaSync()
        }
        #expect(await server.served.isEmpty)
    }

    @Test("a first sync that Gmail stops continues with the messages it misses")
    func interruptedFullSync() async throws {
        let server = SyncServer()
        await server.deliver(250)
        let store = InMemoryGmailAccountStore()
        let reconciler = Self.reconciler(server, store: store)

        await server.setAllowance(150)
        await #expect(throws: GmailSyncError.self) { _ = try await reconciler.fullSync() }
        // Mail that arrives in between comes with the next delta, so the position may not move past it.
        await server.deliver(1)
        await server.setAllowance(nil)
        let state = try await reconciler.fullSync()

        #expect(state.historyID == "251")
        #expect(await server.served.count == 250)
        #expect(try await store.messages(accountID: "acct").count == 250)
        _ = try await reconciler.deltaSync()
        #expect(try await store.messages(accountID: "acct").count == 251)
    }

    @Test("while it catches up, the account says so and new mail appears part by part")
    func healthWhileCatchingUp() async throws {
        let server = SyncServer()
        await server.deliver(250)
        let store = try await Self.store(sqlite: false)
        let account = BrevAccount(id: "acct", displayName: "Me", emailAddress: "user@example.com")
        let transport = GmailAPITransport(accessTokenProvider: NoToken())
        let backend = GmailAPIBackend(
            account: account, transport: transport, store: store, client: server,
            syncReconciler: Self.reconciler(server, store: store)
        )
        let source = MailSourceID(accountID: "acct", mailboxID: "acct")
        let events = backend.subscribeToChanges()
        await server.holdAfter(100)
        try await backend.connect()

        var iterator = events.makeAsyncIterator()
        let first = await iterator.next()
        guard case .messagesAdded(folderID: "INBOX", messageIDs: let ids) = first else {
            Issue.record("Expected the first part, got \(String(describing: first))")
            return
        }
        #expect(ids.count == 100)
        let during = await backend.syncHealth(for: source)
        #expect(during.state == .syncing)
        #expect(during.lastErrorDescription == nil)

        await server.release()
        await backend.initialSyncSettled()
        #expect(await backend.syncHealth(for: source).state == .healthy)
        #expect(try await store.messages(accountID: "acct").count == 250)
        await backend.disconnect()
    }

    private static func reconciler(_ server: SyncServer, store: any GmailAccountStore) -> GmailSyncReconciler {
        GmailSyncReconciler(client: server, store: store, accountID: "acct")
    }

    private static func store(sqlite: Bool, messages: [GmailMessage] = []) async throws -> any GmailReadCacheStore {
        let store: any GmailReadCacheStore = if sqlite {
            try SQLiteGmailAccountStore(
                databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            )
        } else {
            InMemoryGmailAccountStore()
        }
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "1"),
            labels: SyncServer.labels, messages: messages
        ))
        return store
    }
}

private struct NoToken: GmailAccessTokenProvider {
    func accessToken() async throws -> String { throw GmailAPIError.transportFailure }
}

private actor Parts {
    private(set) var sets: [Set<String>] = []
    func add(_ part: Set<String>) { sets.append(part) }
}

/// A Gmail account that can stop answering after some messages, as the real one does when the quota is spent.
private actor SyncServer: GmailAPIClientProtocol {
    static let labels = ["INBOX", "UNREAD", "STARRED"].map { GmailLabel(id: $0, name: $0.capitalized, type: "system") }
    static func id(_ number: Int) -> String { String(format: "18c%08x", number) }

    private var messages: [String: GmailMessage] = [:]
    private var arrived: [String] = []
    private var history: [GmailHistory] = []
    /// Every message that was handed out, in order.
    private(set) var served: [String] = []
    private var allowance: Int?
    private var holdsAfter: Int?
    private var held: [CheckedContinuation<Void, Never>] = []

    /// New mail. The position moves by one for each.
    func deliver(_ count: Int) {
        for _ in 0 ..< count {
            let id = Self.id(arrived.count + 1)
            arrived.append(id)
            messages[id] = GmailMessage(id: id, labelIDs: ["INBOX", "UNREAD"])
            history.append(GmailHistory(id: "\(history.count + 2)", messagesAdded: [.init(message: .init(id: id))]))
        }
    }

    func append(_ event: GmailHistory) { history.append(event) }
    func setMessage(_ message: GmailMessage) { messages[message.id] = message }
    /// How many messages Gmail still hands out.
    func setAllowance(_ count: Int?) { allowance = count }
    func holdAfter(_ count: Int) { holdsAfter = count }
    func release() {
        holdsAfter = nil
        held.forEach { $0.resume() }
        held = []
    }

    func getProfile() -> GmailProfile { GmailProfile(emailAddress: "user@example.com", historyID: "\(history.count + 1)") }
    func listLabels() -> [GmailLabel] { Self.labels }
    func getLabel(id: String) -> GmailLabel {
        GmailLabel(id: id, name: id.capitalized, type: "system", messagesTotal: arrived.count, messagesUnread: 0)
    }

    func listMessages(maxResults: Int, pageToken: String?, labelIDs _: [String], query _: String?,
                      includeSpamTrash _: Bool) -> GmailMessagePage {
        let start = pageToken.flatMap(Int.init) ?? 0
        let all = Array(arrived.reversed())
        let page = all.dropFirst(start).prefix(maxResults)
        let next = start + page.count
        return GmailMessagePage(messages: page.map { .init(id: $0) }, nextPageToken: next < all.count ? "\(next)" : nil)
    }

    func getMessage(id: String, format _: GmailMessageFormat, metadataHeaders _: [String]) throws -> GmailMessage {
        if allowance == 0 { throw GmailAPIError.quotaExceeded(reason: .rateLimitExceeded, retryAfter: nil) }
        allowance = allowance.map { $0 - 1 }
        served.append(id)
        guard let message = messages[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return message
    }

    func getMessages(ids: [String], format: GmailMessageFormat, metadataHeaders: [String],
                     maxConcurrentRequests _: Int) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        if let holdsAfter, served.count >= holdsAfter { await withCheckedContinuation { held.append($0) } }
        var result: [String: Result<GmailMessage, GmailAPIError>] = [:]
        for id in ids {
            do {
                result[id] = try .success(getMessage(id: id, format: format, metadataHeaders: metadataHeaders))
            } catch let error as GmailAPIError {
                result[id] = .failure(error)
            }
        }
        return result
    }

    func getAttachment(messageID: String, attachmentID: String) -> GmailAttachment {
        GmailAttachment(id: attachmentID, messageID: messageID)
    }

    func listHistory(startHistoryID: String, maxResults: Int, pageToken: String?, labelID _: String?,
                     historyTypes _: [GmailHistoryType]) -> GmailHistoryPage {
        let start = pageToken.flatMap(Int.init) ?? ((Int(startHistoryID) ?? 1) - 1)
        let page = history.dropFirst(start).prefix(maxResults)
        let next = start + page.count
        return GmailHistoryPage(
            history: Array(page), nextPageToken: next < history.count ? "\(next)" : nil, historyID: "\(history.count + 1)"
        )
    }
}
