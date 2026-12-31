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
}
