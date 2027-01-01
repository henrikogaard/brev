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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// Answers like Microsoft Graph for one small mailbox, including `$batch`, so tests can count real requests.
private actor BatchingServer: MicrosoftGraphHTTPTransport, MicrosoftGraphAccessTokenProvider {
    struct Item: Sendable {
        let method: String
        let path: String
        let body: String?
        let headers: [String: String]
    }

    /// One request to the server: the items of a batch, or a request of its own.
    struct Call: Sendable {
        let isBatch: Bool
        let items: [Item]
        let headers: [String: String]
    }

    private(set) var calls: [Call] = []
    private(set) var sleeps: [TimeInterval] = []
    private(set) var refreshes = 0
    private var folders: [String: String]
    /// Answers for the next requests about a message, instead of the change it asks for.
    private var queued: [String: [(status: Int, headers: [String: Any])]] = [:]
    private var unanswered: Set<String> = []
    private var offlineAfter: Int?
    private var moves = 0

    init(_ folders: [String: String] = [:]) {
        self.folders = folders
    }

    func answer(_ id: String, with statuses: Int..., headers: [String: Any] = [:]) {
        queued[id] = statuses.map { ($0, headers) }
    }

    func answerNothing(for id: String) { unanswered.insert(id) }

    /// Loses the connection after this many more requests.
    func goOffline(after requests: Int) { offlineAfter = calls.count + requests }

    func goOnline() { offlineAfter = nil }

    func forgetCalls() { calls = [] }

    func messages(in folder: String) -> Int { folders.values.count { $0 == folder } }

    func sleep(_ seconds: TimeInterval) { sleeps.append(seconds) }

    func accessToken(forceRefresh: Bool) async throws -> String {
        if forceRefresh { refreshes += 1 }
        return "token-\(refreshes)"
    }

    func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse {
        let path = String(request.url.path(percentEncoded: true).dropFirst("/v1.0".count))
        if let offlineAfter, calls.count >= offlineAfter { throw URLError(.networkConnectionLost) }
        guard path == "/$batch" else {
            let item = Item(
                method: request.method, path: path, body: request.body.map { String(decoding: $0, as: UTF8.self) },
                headers: request.headers
            )
            calls.append(Call(isBatch: false, items: [item], headers: request.headers))
            let answer = answer(to: item)
            return try Self.response(answer.status, answer.body, request.url)
        }
        let json = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: [[String: Any]]])
        let requests = try #require(json["requests"])
        #expect(requests.count <= 20)
        var items: [Item] = []
        var answers: [[String: Any]] = []
        for entry in requests {
            let body = try (entry["body"] as? [String: Any]).map {
                try String(decoding: JSONSerialization.data(withJSONObject: $0), as: UTF8.self)
            }
            let item = try Item(
                method: #require(entry["method"] as? String), path: #require(entry["url"] as? String), body: body,
                headers: entry["headers"] as? [String: String] ?? [:]
            )
            items.append(item)
            if unanswered.contains(Self.messageID(in: item.path)) { continue }
            let answer = answer(to: item)
            var reply: [String: Any] = ["id": entry["id"] ?? "", "status": answer.status, "headers": answer.headers]
            reply["body"] = answer.body
            answers.append(reply)
        }
        calls.append(Call(isBatch: true, items: items, headers: request.headers))
        // Graph does not promise to answer in the order of the requests.
        return try Self.response(200, ["responses": Array(answers.reversed())], request.url)
    }

    private static func response(_ status: Int, _ body: Any?, _ url: URL) throws -> MicrosoftGraphHTTPResponse {
        try MicrosoftGraphHTTPResponse(
            statusCode: status, body: body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data(), finalURL: url
        )
    }

    private static func messageID(in path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "messages"), index + 1 < parts.count else { return "" }
        return parts[index + 1].removingPercentEncoding ?? ""
    }

    private func answer(to item: Item) -> (status: Int, headers: [String: Any], body: Any?) {
        let id = Self.messageID(in: item.path)
        guard !id.isEmpty else { return mailbox(item.path) }
        if var next = queued[id], !next.isEmpty {
            let answer = next.removeFirst()
            queued[id] = next
            return (answer.status, answer.headers, ["error": ["code": "Code\(answer.status)", "message": "No"]])
        }
        guard let folder = folders[id] else { return (404, [:], ["error": ["code": "ErrorItemNotFound"]]) }
        let destination = item.body.flatMap { try? JSONDecoder().decode(MicrosoftGraphMoveCopyRequest.self, from: Data($0.utf8)) }
        switch (item.method, item.path.split(separator: "/").last) {
        case ("DELETE", _):
            folders[id] = nil
            return (204, [:], nil)
        case ("POST", let action?):
            moves += 1
            let newID = "\(action)-\(moves)-of-\(id)"
            if action == "move" { folders[id] = nil }
            folders[newID] = destination?.destinationId
            return (201, [:], Self.message(newID, in: destination?.destinationId ?? ""))
        default:
            return (200, [:], Self.message(id, in: folder))
        }
    }

    private static func message(_ id: String, in folder: String) -> [String: Any] {
        ["id": id, "parentFolderId": folder, "subject": "Subject", "receivedDateTime": "2026-12-01T10:00:00Z",
         "changeKey": "after-\(id)"]
    }

    private func mailbox(_ path: String) -> (status: Int, headers: [String: Any], body: Any?) {
        let known = ["inbox": "inbox", "deleteditems": "trash", "archive": "archive", "drafts": "drafts"]
        if path == "/me" { return (200, [:], ["id": "me", "mail": "me@contoso.com"]) }
        if path == "/me/mailFolders/delta" {
            return (200, [:], ["value": known.values.sorted().map { ["id": $0, "displayName": $0] }])
        }
        if path == "/me/outlook/masterCategories" { return (200, [:], ["value": [Any]()]) }
        guard let id = known[String(path.split(separator: "/").last ?? "")] else { return (404, [:], nil) }
        return (200, [:], ["id": id])
    }
}

@Suite("Microsoft Graph batches")
struct MicrosoftGraphBatchTests {
    private static func ids(_ count: Int) -> [String] {
        (0 ..< count).map { "m\($0)=" }
    }

    private static func makeClient(_ server: BatchingServer, retries: Int = 3) throws -> MicrosoftGraphClient {
        try MicrosoftGraphClient(
            transport: server, tokenProvider: server, maxRateLimitRetries: retries,
            sleep: { await server.sleep($0) }
        )
    }

    private static func error(_ outcome: MicrosoftGraphMessageChangeOutcome) -> MicrosoftGraphError? {
        guard case .failure(let error) = outcome else { return nil }
        return error as? MicrosoftGraphError
    }

    // MARK: Client

    @Test("45 changes take three requests, in the right mailbox, and each answer finds its message")
    func batchesOfTwenty() async throws {
        let ids = Self.ids(45)
        let server = BatchingServer(Dictionary(uniqueKeysWithValues: ids.map { ($0, "inbox") }))
        let outcomes = try await Self.makeClient(server).changeMessages(
            ids, .move(destinationFolderID: "archive"), scope: .shared(email: "support@contoso.com")
        )
        #expect(outcomes.count == 45)
        for (id, outcome) in zip(ids, outcomes) {
            #expect(try outcome.get()?.id.hasSuffix("-of-\(id)") == true)
        }
        let calls = await server.calls
        #expect(calls.map(\.isBatch) == [true, true, true])
        #expect(calls.map(\.items.count) == [20, 20, 5])
        #expect(calls[0].headers["Authorization"] == "Bearer token-0")
        let first = calls[0].items[0]
        #expect(first.method == "POST")
        #expect(first.path == "/users/support%40contoso.com/messages/m0%3D/move")
        #expect(first.body == #"{"destinationId":"archive"}"#)
        #expect(first.headers["Content-Type"] == "application/json")
        #expect(first.headers["Authorization"] == nil)
    }

    @Test("one message uses an ordinary request")
    func singleMessageIsNotBatched() async throws {
        let server = BatchingServer(["a": "inbox"])
        let outcomes = try await Self.makeClient(server).changeMessages(["a"], .delete, scope: .me)
        #expect(try outcomes.map { try $0.get() } == [nil])
        #expect(await server.calls.map(\.isBatch) == [false])
        #expect(await server.calls.first?.items.first?.path == "/me/messages/a")
    }

    @Test("throttled messages wait for the longest Retry-After and are the only ones sent again")
    func throttledItemsAreRetried() async throws {
        let server = BatchingServer(["a": "inbox", "b": "inbox", "c": "inbox", "d": "inbox"])
        await server.answer("b", with: 429, headers: ["Retry-After": "4"])
        await server.answer("c", with: 429, headers: ["retry-after": 9])
        await server.answer("d", with: 403)
        let outcomes = try await Self.makeClient(server).changeMessages(
            ["a", "b", "c", "d", "gone"], .update(MicrosoftGraphMessagePatch(isRead: true)), scope: .me
        )
        #expect(outcomes.map(Self.error) == [
            nil, nil, nil, .forbidden(code: "Code403", message: "No"), .notFound("/v1.0/me/messages/gone")
        ])
        #expect(await server.calls.map { $0.items.map(\.path) } == [
            ["a", "b", "c", "d", "gone"].map { "/me/messages/\($0)" }, ["/me/messages/b", "/me/messages/c"]
        ])
        #expect(await server.sleeps == [9])
    }

    @Test("a message that stays throttled fails alone, and one without an answer is not taken for done")
    func exhaustedRetriesAndMissingAnswers() async throws {
        let server = BatchingServer(["a": "inbox", "b": "inbox", "c": "inbox"])
        await server.answer("b", with: 429, 429, headers: ["Retry-After": "60"])
        await server.answerNothing(for: "c")
        let outcomes = try await Self.makeClient(server, retries: 1).changeMessages(["a", "b", "c"], .delete, scope: .me)
        #expect(outcomes.map(Self.error) == [nil, .rateLimited(retryAfter: 60), .invalidResponse])
        #expect(await server.sleeps == [15])
        #expect(await server.calls.count == 2)
    }

    @Test("an expired token is refreshed once for the messages that need it")
    func expiredTokenIsRefreshedOnce() async throws {
        let server = BatchingServer(["a": "inbox", "b": "inbox", "c": "inbox"])
        await server.answer("b", with: 401)
        await server.answer("c", with: 401, 401)
        let outcomes = try await Self.makeClient(server).changeMessages(["a", "b", "c"], .delete, scope: .me)
        #expect(outcomes.map(Self.error) == [nil, nil, .reauthenticationRequired])
        #expect(await server.refreshes == 1)
        #expect(await server.calls.map(\.items.count) == [3, 2])
        #expect(await server.calls.last?.headers["Authorization"] == "Bearer token-1")
    }

    @Test("messages that were confirmed stay confirmed when the connection is lost during a retry")
    func lostConnectionKeepsAnswers() async throws {
        let server = BatchingServer(["a": "inbox", "b": "inbox"])
        await server.answer("b", with: 429)
        await server.goOffline(after: 1)
        let outcomes = try await Self.makeClient(server).changeMessages(["a", "b"], .delete, scope: .me)
        #expect(outcomes.map(Self.error) == [nil, .networkFailure])
    }

    // MARK: Backend

    private struct Fixture {
        let server: BatchingServer
        let store: SQLiteMicrosoftGraphAccountStore
        let backend: MicrosoftGraphBackend
        let source: MailSourceID

        func cached(in folder: String) async throws -> [MessageHeader] {
            try await store.boundedMessages(
                accountID: source.accountID, mailboxKey: "me", folderID: folder, since: nil, limit: .max
            )
        }

        func folder(_ id: String) async throws -> Folder {
            try #require(try await backend.folders().first { $0.id == id })
        }

        /// Disconnects and returns what the backend told its subscriber, with the IDs in each event sorted.
        func events(_ stream: AsyncStream<MailEvent>) async -> [MailEvent] {
            await backend.disconnect()
            var events: [MailEvent] = []
            for await event in stream {
                switch event {
                case .messagesUpdated(let folder, let ids): events.append(.messagesUpdated(
                        folderID: folder,
                        messageIDs: ids.sorted()
                    ))
                case .messagesAdded(let folder, let ids): events.append(.messagesAdded(
                        folderID: folder,
                        messageIDs: ids.sorted()
                    ))
                case .messagesRemoved(let folder, let ids): events.append(.messagesRemoved(
                        folderID: folder,
                        messageIDs: ids.sorted()
                    ))
                default: break
                }
            }
            return events
        }
    }

    private static func header(_ id: String, in folder: String) -> MessageHeader {
        MessageHeader(
            id: id, threadID: id, folderID: folder, from: Correspondent(email: "a@contoso.com"), subject: "Subject",
            snippet: "", date: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private static func makeFixture(_ ids: [String], in folder: String = "inbox") async throws -> Fixture {
        let server = BatchingServer(Dictionary(uniqueKeysWithValues: ids.map { ($0, folder) }))
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let account = BrevAccount(
            id: "microsoft-graph:me@contoso.com", displayName: "Me", emailAddress: "me@contoso.com",
            backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier, backendDisplayName: "Microsoft 365"
        )
        let backend = try MicrosoftGraphBackend(account: account, client: makeClient(server, retries: 0), store: store)
        try await backend.connect()
        try await store.upsertMessages(ids.map { header($0, in: folder) }, accountID: account.id, mailboxKey: "me")
        await server.forgetCalls()
        return Fixture(
            server: server, store: store, backend: backend,
            source: MailSourceID(accountID: account.id, mailboxID: account.id)
        )
    }

    private static func thrown(_ operation: () async throws -> Void) async -> (any Error)? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }

    private static func isNotFound(_ error: (any Error)?) -> Bool {
        if case MailBackendError.notFound? = error { true } else { false }
    }

    @Test("marking 45 messages takes three requests and reaches every row")
    func bulkUpdateRequestCount() async throws {
        let ids = Self.ids(45)
        let fixture = try await Self.makeFixture(ids)
        try await fixture.backend.setRead(true, for: ids + ids, sourceID: fixture.source)
        #expect(await fixture.server.calls.count == 3)
        #expect(try await fixture.cached(in: "inbox").count(where: \.isRead) == 45)
    }

    @Test("messages the server changed are shown as changed when others fail", arguments: [true, false])
    func partialUpdateIsRecorded(setsRead: Bool) async throws {
        let ids = Self.ids(45)
        let fixture = try await Self.makeFixture(ids)
        let stream = fixture.backend.subscribeToChanges()
        await fixture.server.answer(ids[25], with: 404)
        let error = await Self.thrown {
            if setsRead {
                try await fixture.backend.setRead(true, for: ids, sourceID: fixture.source)
            } else {
                try await fixture.backend.setFlagged(true, for: ids, sourceID: fixture.source)
            }
        }
        // The rest of the second batch has reached the server. The third is not sent.
        let expected = Array(ids[..<25] + ids[26 ..< 40])
        let partial = try #require(error as? PartialMutationError)
        #expect(partial.completedMessageIDs == expected)
        #expect(Self.isNotFound(partial.underlying))
        #expect(await fixture.server.calls.count == 2)
        let changed = try await fixture.cached(in: "inbox").filter { setsRead ? $0.isRead : $0.isFlagged }
        #expect(Set(changed.map(\.id)) == Set(expected))
        #expect(await fixture.events(stream) == [.messagesUpdated(folderID: "inbox", messageIDs: expected.sorted())])
    }

    @Test("a change that reaches no message throws the plain error and changes nothing here")
    func failureWithoutChangesIsPlain() async throws {
        let ids = Self.ids(3)
        let fixture = try await Self.makeFixture(ids)
        let stream = fixture.backend.subscribeToChanges()
        let archive = try await fixture.folder("archive")
        await fixture.server.goOffline(after: 0)
        let operations: [() async throws -> Void] = [
            { try await fixture.backend.setRead(true, for: ids, sourceID: fixture.source) },
            { try await fixture.backend.copy(messageIDs: ids, to: archive, sourceID: fixture.source) },
            { try await fixture.backend.move(messageIDs: ids, to: archive, sourceID: fixture.source) },
            { try await fixture.backend.delete(messageIDs: ids, sourceID: fixture.source) }
        ]
        for operation in operations {
            let error = await Self.thrown(operation)
            #expect((error as? MailBackendError)?.isNetwork == true)
        }
        #expect(try await fixture.cached(in: "inbox").allSatisfy { !$0.isRead })
        #expect(await fixture.events(stream).isEmpty)
    }

    @Test("a draft staged on this device keeps its own requests, so its version stays known")
    func stagedDraftIsUpdatedAlone() async throws {
        let ids = Self.ids(3) + ["draft"]
        let fixture = try await Self.makeFixture(ids)
        var draft = Draft(id: "local", to: [], subject: "Subject", htmlBody: "")
        draft.remoteID = "draft"
        try await fixture.store.upsertStagedDraft(
            MicrosoftGraphStagedDraft(draft: draft, changeKey: "after-draft"),
            accountID: fixture.source.accountID, mailboxKey: "me"
        )
        try await fixture.backend.setFlagged(true, for: ids, sourceID: fixture.source)
        let calls = await fixture.server.calls
        #expect(calls.map(\.isBatch) == [true, false, false])
        #expect(calls.dropFirst().map { $0.items[0].method } == ["GET", "PATCH"])
        #expect(try await fixture.cached(in: "inbox").count(where: \.isFlagged) == 4)
    }

    @Test("copies made before a failure are stored and reported")
    func partialCopyIsRecorded() async throws {
        let fixture = try await Self.makeFixture(["a", "b", "c"])
        let archive = try await fixture.folder("archive")
        let stream = fixture.backend.subscribeToChanges()
        await fixture.server.answer("b", with: 503)
        let error = await Self.thrown {
            try await fixture.backend.copy(messageIDs: ["a", "b", "c"], to: archive, sourceID: fixture.source)
        }
        #expect((error as? PartialMutationError)?.completedMessageIDs == ["a", "c"])
        #expect(await fixture.server.calls.count == 1)
        let copies = try await fixture.cached(in: "archive").map(\.id).sorted()
        #expect(copies.count == 2)
        #expect(await fixture.events(stream) == [.messagesAdded(folderID: "archive", messageIDs: copies)])
    }

    @Test("a move of 45 messages takes three requests, and a retry after a failure finishes it")
    func partialMoveAndRetry() async throws {
        let ids = Self.ids(45)
        let fixture = try await Self.makeFixture(ids)
        let archive = try await fixture.folder("archive")
        await fixture.server.goOffline(after: 2)
        let error = await Self.thrown {
            try await fixture.backend.move(messageIDs: ids, to: archive, sourceID: fixture.source)
        }
        #expect((error as? PartialMutationError)?.completedMessageIDs == Array(ids[..<40]))
        #expect(try await fixture.cached(in: "inbox").count == 5)
        #expect(try await fixture.cached(in: "archive").count == 40)

        await fixture.server.goOnline()
        await fixture.server.forgetCalls()
        let inbox = try await fixture.folder("inbox")
        let undo = try #require(try await fixture.backend.moveWithUndo(
            messageIDs: ids, from: inbox, to: archive, sourceID: fixture.source
        ))
        #expect(await fixture.server.calls.count == 3)
        #expect(try await fixture.cached(in: "archive").count == 45)
        #expect(await fixture.server.messages(in: "archive") == 45)

        #expect(try await Set(undo.restore().keys) == Set(ids))
        #expect(try await fixture.cached(in: "inbox").count == 45)
        #expect(await fixture.server.messages(in: "inbox") == 45)
    }

    @Test("a selection from Inbox and Trash moves the first and deletes the second, one request each")
    func mixedDelete() async throws {
        let fixture = try await Self.makeFixture(["a", "b"])
        for id in ["old1", "old2"] {
            try await fixture.store.upsertMessages(
                [Self.header(id, in: "trash")], accountID: fixture.source.accountID, mailboxKey: "me"
            )
        }
        let stream = fixture.backend.subscribeToChanges()
        // The server no longer has the two in Trash, which is what a delete wants.
        try await fixture.backend.delete(messageIDs: ["old1", "a", "old2", "b"], sourceID: fixture.source)
        #expect(await fixture.server.calls.map { $0.items.map(\.method) } == [["POST", "POST"], ["DELETE", "DELETE"]])
        #expect(try await fixture.cached(in: "inbox").isEmpty)
        let inTrash = try await fixture.cached(in: "trash").map(\.id).sorted()
        #expect(inTrash.count == 2 && inTrash.allSatisfy { $0.hasPrefix("move-") })
        let events = await fixture.events(stream)
        #expect(events.count == 3)
        #expect(events.contains(.messagesRemoved(folderID: "inbox", messageIDs: ["a", "b"])))
        #expect(events.contains(.messagesRemoved(folderID: "trash", messageIDs: ["old1", "old2"])))
        #expect(events.contains(.messagesAdded(folderID: "trash", messageIDs: inTrash)))
    }

    @Test("labels set before a failure are reported")
    func partialLabelChangeIsReported() async throws {
        let fixture = try await Self.makeFixture(["a", "b", "c"])
        let stream = fixture.backend.subscribeToChanges()
        await fixture.server.answer("b", with: 503)
        let error = await Self.thrown {
            try await fixture.backend.setLabels(["Projects"], isEnabled: true, for: ["a", "b", "c"], sourceID: fixture.source)
        }
        #expect((error as? PartialMutationError)?.completedMessageIDs == ["a"])
        #expect(try await fixture.cached(in: "inbox").filter { $0.labels == ["Projects"] }.map(\.id) == ["a"])
        #expect(await fixture.events(stream) == [.messagesUpdated(folderID: "inbox", messageIDs: ["a"])])
    }

    @Test("cached headers are looked up together, only in their folder, with drafts on this device")
    func batchedCachedHeaders() async throws {
        let fixture = try await Self.makeFixture(["a", "b"])
        try await fixture.store.upsertStagedDraft(
            MicrosoftGraphStagedDraft(draft: Draft(id: "local", to: [], subject: "Mine", htmlBody: "")),
            accountID: fixture.source.accountID, mailboxKey: "me"
        )
        let service = try #require(fixture.backend.extensionService(CachedMessageHeaderProviding.self))
        for folder in ["inbox", "archive", "drafts"] {
            let ids = ["a", "b", "local", "missing"]
            var oneByOne: [String: MessageHeader] = [:]
            for id in ids {
                oneByOne[id] = await service.cachedMessageHeader(messageID: id, folderID: folder)
            }
            let together = await service.cachedMessageHeaders(messageIDs: ids, folderID: folder)
            #expect(together.mapValues(\.subject) == oneByOne.mapValues(\.subject))
            #expect(together.count == ["inbox": 2, "archive": 0, "drafts": 1][folder])
        }
        #expect(await fixture.server.calls.isEmpty)
    }
}
