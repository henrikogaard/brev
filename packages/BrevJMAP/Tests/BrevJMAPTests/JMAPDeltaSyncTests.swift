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
@testable import BrevJMAP
import Foundation
import Testing

@Suite("JMAP delta sync")
struct JMAPDeltaSyncTests {
    private static let accountID = FakeJMAPServer.account.id

    private static func connected(
        to server: FakeJMAPServer, store: (any JMAPAccountStore)?, loading folders: [Folder] = [FakeJMAPServer.inbox]
    ) async throws -> JMAPBackend {
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        for folder in folders {
            _ = try await backend.messages(in: folder, pageToken: nil)
        }
        return backend
    }

    /// The events up to the end of the next refresh that succeeds.
    private static func events(in stream: AsyncStream<MailEvent>) async -> [MailEvent] {
        var events: [MailEvent] = []
        for await event in stream {
            if case .folderRefreshed = event { break }
            events.append(event)
        }
        return events
    }

    @Test("changes whose write failed come back, with their events, in the next sync")
    func failedWriteIsRetried() async throws {
        let server = FakeJMAPServer()
        for id in ["read", "deleted", "kept"] {
            await server.seed(id: id, in: ["mb-inbox"])
        }
        let base = try SQLiteJMAPAccountStore.inMemory()
        let store = ForwardingJMAPStore(base)
        let backend = try await Self.connected(to: server, store: store)
        let state = try #require(backend.currentEmailState)
        await server.markRead(id: "read")
        await server.remove(id: "deleted")
        await server.seed(id: "new", in: ["mb-inbox"])
        let stream = backend.subscribeToChanges()

        store.failNext(.emailChanges)
        await #expect(throws: ForwardingJMAPStore.WriteFailure.self) {
            try await backend.refresh(folder: FakeJMAPServer.inbox)
        }
        #expect(backend.currentEmailState == state)
        #expect(Set(backend.loadedMessageIDs(in: "mb-inbox")) == ["read", "deleted", "kept"])
        #expect(await backend.freshDeliveryMessageIDs(since: .distantPast).isEmpty)
        // Opening another folder also stores the state of the account.
        _ = try await backend.messages(in: FakeJMAPServer.sent, pageToken: nil)
        #expect(try await base.accountState(accountID: Self.accountID)?.emailState == state)

        try await backend.refresh(folder: FakeJMAPServer.inbox)

        #expect(await Set(Self.events(in: stream)) == [
            .messagesRemoved(folderID: "mb-inbox", messageIDs: ["deleted"]),
            .messagesAdded(folderID: "mb-inbox", messageIDs: ["new"]),
            .messagesUpdated(folderID: "mb-inbox", messageIDs: ["read"])
        ])
        let rows = try await base.headers(accountID: Self.accountID, folderID: "mb-inbox")
        #expect(Set(rows.map(\.id)) == ["read", "kept", "new"])
        #expect(rows.first { $0.id == "read" }?.isRead == true)
        #expect(await backend.freshDeliveryMessageIDs(since: .distantPast) == ["new"])
        #expect(backend.currentEmailState != state)
        #expect(try await base.accountState(accountID: Self.accountID)?.emailState == backend.currentEmailState)
    }

    @Test("a mailbox whose write failed comes back in the next sync", arguments: [false, true])
    func failedMailboxWriteIsRetried(reloadsAll: Bool) async throws {
        let server = FakeJMAPServer()
        let base = try SQLiteJMAPAccountStore.inMemory()
        let store = ForwardingJMAPStore(base)
        let backend = try await Self.connected(to: server, store: store)
        await server.addMailbox(role: "archive")
        await server.forgetStates(reloadsAll)

        store.failNext(reloadsAll ? .replaceMailboxes : .mailboxChanges)
        await #expect(throws: ForwardingJMAPStore.WriteFailure.self) {
            try await backend.refresh(folder: FakeJMAPServer.inbox)
        }
        #expect(backend.currentMailboxState == "s1")
        #expect(try await base.accountState(accountID: Self.accountID)?.mailboxState == "s1")

        try await backend.refresh(folder: FakeJMAPServer.inbox)

        #expect(backend.currentMailboxState == "s2")
        #expect(try await backend.folders().contains { $0.id == "mb-archive" })
        #expect(try await base.mailboxes(accountID: Self.accountID).contains { $0.id == "mb-archive" })
    }

    @Test("old rows never stay behind a new state when starting over fails halfway",
          arguments: [ForwardingJMAPStore.Write.clearHeaders, .folderHeaders])
    func failedRebuildIsRetried(write: ForwardingJMAPStore.Write) async throws {
        let server = FakeJMAPServer()
        await server.seed(id: "stale", in: ["mb-sent"])
        await server.seed(id: "kept", in: ["mb-inbox"])
        let base = try SQLiteJMAPAccountStore.inMemory()
        let store = ForwardingJMAPStore(base)
        let backend = try await Self.connected(
            to: server, store: store, loading: [FakeJMAPServer.sent, FakeJMAPServer.inbox]
        )
        await server.remove(id: "stale")
        await server.forgetStates(true)

        store.failNext(write)
        await #expect(throws: ForwardingJMAPStore.WriteFailure.self) {
            try await backend.refresh(folder: FakeJMAPServer.inbox)
        }
        try await backend.refresh(folder: FakeJMAPServer.inbox)

        #expect(try await base.headers(accountID: Self.accountID, folderID: "mb-sent").isEmpty)
        #expect(try await base.headers(accountID: Self.accountID, folderID: "mb-inbox").map(\.id) == ["kept"])
    }

    @Test("a sync that starts during another one goes on from where that one ends")
    func syncsRunInOrder() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = try await Self.connected(to: server, store: store)
        await server.seed(id: "first", in: ["mb-inbox"])
        let second = Mutex<Task<Void, any Error>?>(nil)
        await server.interruptNextRead {
            await server.seed(id: "second", in: ["mb-inbox"])
            second.set(Task { try await backend.refresh(folder: FakeJMAPServer.inbox) })
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        try await backend.refresh(folder: FakeJMAPServer.inbox)
        try await second.get()?.value

        let starts = await server.calls.filter { $0.name == "Email/changes" }
            .compactMap { $0.arguments["sinceState"]?.stringValue }
        #expect(starts.count == 2)
        #expect(Set(starts).count == 2)
        #expect(Set(backend.loadedMessageIDs(in: "mb-inbox")) == ["first", "second"])
        #expect(try await store.accountState(accountID: Self.accountID)?.emailState == backend.currentEmailState)
    }

    @Test("a waiting operation can be cancelled without holding up the next one", .timeLimit(.minutes(1)))
    func cancelledWaitLeavesTheQueue() async throws {
        let queue = JMAPSerialQueue()
        let order = Mutex<[Int]>([])
        let next = try await queue.run {
            let cancelled = Task { try await queue.run { order.update { $0.append(1) } } }
            let next = Task { try await queue.run { order.update { $0.append(2) } } }
            try await Task.sleep(nanoseconds: 20_000_000)
            cancelled.cancel()
            await #expect(throws: CancellationError.self) { try await cancelled.value }
            order.update { $0.append(0) }
            return next
        }
        try await next.value
        try await queue.run { order.update { $0.append(3) } }
        #expect(order.get() == [0, 2, 3])
    }

    @Test("a sync files every email under exactly its mailboxes and reports each row once", arguments: [false, true])
    func filesMultipleMailboxes(hasStore: Bool) async throws {
        let server = FakeJMAPServer(mailboxRoles: ["inbox", "drafts", "sent", "trash", "archive"])
        for (index, id) in ["a", "b", "c", "d", "e"].enumerated() {
            await server.seed(id: id, in: ["mb-inbox"], receivedAt: "2026-12-20T09:0\(9 - index):00Z")
        }
        await server.seed(id: "both", in: ["mb-inbox", "mb-archive"], receivedAt: "2026-12-20T09:00:00Z")
        let backend = try await Self.connected(
            to: server, store: hasStore ? SQLiteJMAPAccountStore.inMemory() : nil,
            loading: [FakeJMAPServer.inbox, FakeJMAPServer.archive]
        )
        let stream = backend.subscribeToChanges()
        await server.refile(id: "a", in: ["mb-inbox", "mb-archive"])
        await server.refile(id: "b", in: ["mb-archive"])
        await server.markRead(id: "both")
        await server.markRead(id: "c")
        await server.remove(id: "d")
        await server.refile(id: "e", in: [])
        // As old as "c", so its place depends on what came first.
        await server.seed(id: "n1", in: ["mb-inbox", "mb-sent"], receivedAt: "2026-12-20T09:07:00Z")
        await server.seed(id: "n2", in: ["mb-inbox"], receivedAt: "2026-12-20T09:30:00Z")

        try await backend.refresh(folder: FakeJMAPServer.inbox)

        var changes: [String: [String]] = [:]
        for event in await Self.events(in: stream) {
            switch event {
            case .messagesAdded(let folder, let ids): changes["+\(folder)", default: []] += ids.sorted()
            case .messagesUpdated(let folder, let ids): changes["=\(folder)", default: []] += ids.sorted()
            case .messagesRemoved(let folder, let ids): changes["-\(folder)", default: []] += ids.sorted()
            default: Issue.record("\(event)")
            }
        }
        #expect(changes == [
            "+mb-inbox": ["n1", "n2"], "=mb-inbox": ["both", "c"], "-mb-inbox": ["b", "d", "e"],
            "+mb-archive": ["a", "b"], "=mb-archive": ["both"], "+mb-sent": ["n1"]
        ])
        #expect(backend.loadedMessageIDs(in: "mb-inbox") == ["n2", "a", "n1", "c", "both"])
        #expect(backend.loadedMessageIDs(in: "mb-archive") == ["a", "b", "both"])
        #expect(backend.loadedMessageIDs(in: "mb-sent") == ["n1"])
    }
}

/// A value shared between tasks.
private final class Mutex<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&value) } }
}
