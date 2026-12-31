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

/// Gmail's REST API for a mailbox of plain messages, below the real client and transport. It counts HTTP requests.
actor BulkMailServer: GmailAPIHTTPExecutor {
    enum Outcome: Sendable {
        /// Gmail refuses the request with this status.
        case refuse(Int)
        /// Gmail does what was asked, but the answer never arrives.
        case loseAnswer
        /// The request never leaves the device.
        case offline
    }

    private(set) var labels: [String: Set<String>]
    /// The requests so far, such as `trash`, `batchModify` and `get`. A multipart batch counts as one `batch`.
    private(set) var requests: [String] = []
    /// The most `trash` and `untrash` requests open at once.
    private(set) var maximumConcurrency = 0
    private let latency: Duration
    private var active = 0
    private var outcomes: [String: Outcome] = [:]
    private var omitsLabels = false

    init(labels: [String: Set<String>], latency: Duration = .zero) {
        self.labels = labels
        self.latency = latency
    }

    /// Decides the outcome of `action`, for one message or for every request.
    func set(_ outcome: Outcome?, for action: String, id: String = "") { outcomes[action + id] = outcome }
    func setOmitsLabels(_ value: Bool) { omitsLabels = value }
    func addLabels(_ added: [String], to ids: [String]) { ids.forEach { labels[$0]?.formUnion(added) } }
    func resetRequests() { requests = [] }
    func count(of action: String) -> Int { requests.count { $0 == action } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let path = request.url?.path ?? ""
        if path.hasSuffix("trash") { active += 1 }
        defer { if path.hasSuffix("trash") { active -= 1 } }
        maximumConcurrency = max(maximumConcurrency, active)
        try await Task.sleep(for: max(latency, .milliseconds(1)))
        if path.hasPrefix("/batch") {
            requests.append("batch")
            let parts = GmailBatchFetchTests.batchIDs(in: request).enumerated().map { index, id in
                GmailBatchFetchTests.part(id: "response-item-\(index)", status: 200, body: json(id, withLabels: true))
            }
            return try reply(request, body: GmailBatchFetchTests.multipart("R", parts: parts, newline: "\r\n"),
                             type: "multipart/mixed; boundary=R")
        }
        // "/gmail/v1/users/me/messages/m1/trash" → ["messages", "m1", "trash"]
        let parts = path.split(separator: "/").dropFirst(4).map(String.init)
        guard parts.first == "messages", parts.count > 1 else { return try other(request, resource: parts.last ?? "") }
        let action = parts[1] == "batchModify" ? parts[1] : parts.count > 2 ? parts[2] : request.httpMethod == "DELETE"
            ? "delete" : "get"
        requests.append(action)
        let change = try request.httpBody.map { try JSONDecoder().decode(Change.self, from: $0) }
        let ids = change?.ids ?? [parts[1]]
        let outcome = ids.lazy.compactMap { self.outcomes[action + $0] }.first ?? outcomes[action]
        switch outcome {
        case .refuse(let status): return try reply(request, status: status)
        case .offline: throw URLError(.notConnectedToInternet)
        case .loseAnswer, nil: break
        }
        for id in ids {
            switch action {
            case "trash": labels[id]?.insert("TRASH"); labels[id]?.remove("INBOX")
            case "untrash": labels[id]?.remove("TRASH")
            case "delete": labels[id] = nil
            case "modify", "batchModify":
                labels[id]?.subtract(change?.removeLabelIds ?? [])
                labels[id]?.formUnion(change?.addLabelIds ?? [])
            default: break
            }
        }
        if case .loseAnswer = outcome { throw URLError(.networkConnectionLost) }
        if action == "batchModify" || action == "delete" { return try reply(request, status: 204) }
        guard labels[ids[0]] != nil else { return try reply(request, status: 404) }
        return try reply(request, body: Data(json(ids[0], withLabels: action == "get" || !omitsLabels).utf8))
    }

    private struct Change: Decodable {
        var ids: [String]?
        var addLabelIds: [String]?
        var removeLabelIds: [String]?
    }

    private func other(_ request: URLRequest, resource: String) throws -> (Data, URLResponse) {
        let body = switch resource {
        case "profile": #"{"emailAddress":"bulk@example.com","historyId":"1"}"#
        case "labels": "{\"labels\":[" + BulkMailbox.labels.map { #"{"id":"\#($0)","name":"\#($0)"}"# }.joined(separator: ",") + "]}"
        default: "{}"
        }
        return try reply(request, body: Data(body.utf8))
    }

    private func json(_ id: String, withLabels: Bool) -> String {
        let names = (labels[id] ?? []).sorted().map { "\"\($0)\"" }.joined(separator: ",")
        return "{\"id\":\"\(id)\",\"threadId\":\"\(id)\"" + (withLabels ? ",\"labelIds\":[\(names)]}" : "}")
    }

    private func reply(_ request: URLRequest, status: Int = 200, body: Data = Data(),
                       type: String = "application/json") throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        return try (body, #require(HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]
        )))
    }
}

/// A connected Gmail account with a stored database in front of a `BulkMailServer`.
struct BulkMailbox: Sendable {
    static let account = BrevAccount(
        id: "gmail-api:bulk", displayName: "Bulk", emailAddress: "bulk@example.com",
        backendIdentifier: "gmail-api", backendDisplayName: "Gmail"
    )
    static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    static let trash = Folder(id: "TRASH", name: "Trash", role: .trash)
    static let work = Folder(id: "work", name: "Work", role: .custom)
    static let labels = ["INBOX", "UNREAD", "STARRED", "TRASH", "SPAM", "work"]
    static let source = MailSourceID(accountID: account.id, mailboxID: account.id)

    let server: BulkMailServer
    let store: SQLiteGmailAccountStore
    let queue = PendingChanges()
    let conflicts = RefusedChanges()
    let backend: GmailAPIBackend
    let ids: [String]
    private let directory: URL

    init(count: Int, labels: Set<String> = ["INBOX", "UNREAD"], queues: Bool = true,
         latency: Duration = .zero) async throws {
        let ids = (0 ..< count).map { String(format: "m%04d", $0) }
        self.ids = ids
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("brev-bulk-\(UUID().uuidString)")
        store = try SQLiteGmailAccountStore(databaseURL: directory.appendingPathComponent("gmail.sqlite"))
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: Self.labels.map { GmailLabel(id: $0, name: $0) },
            messages: ids.map { GmailMessage(id: $0, threadID: $0, labelIDs: labels.sorted(), snippet: "Kept") }
        ))
        server = BulkMailServer(labels: Dictionary(uniqueKeysWithValues: ids.map { ($0, labels) }), latency: latency)
        let client = GmailAPIClient(transport: GmailAPITransport(accessTokenProvider: BulkToken(), httpExecutor: server))
        backend = GmailAPIBackend(
            account: Self.account, transport: client, store: store, client: client,
            grantedScopes: ["https://mail.google.com/"], syncReconciler: nil,
            offlineMutationQueue: queues ? queue : nil, offlineMutationConflictStore: conflicts
        )
        try await backend.connect()
        await server.resetRequests()
    }

    /// Another app changes labels, which this device does not hear about.
    func modifyElsewhere(_ ids: [String], add: [String]) async { await server.addLabels(add, to: ids) }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func labels(_ id: String) async throws -> Set<String> {
        try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: id))
    }

    /// The messages whose stored labels differ from Gmail's.
    func outdatedIDs() async throws -> [String] {
        let gmail = await server.labels
        var outdated: [String] = []
        for id in ids where try await labels(id) != gmail[id] ?? [] {
            outdated.append(id)
        }
        return outdated
    }

    struct BulkToken: GmailAccessTokenProvider {
        func accessToken() async throws -> String { "token" }
    }
}
