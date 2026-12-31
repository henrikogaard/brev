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

/// In-process JMAP server that keeps real mailbox memberships, so a test can check what is left
/// on the server rather than which patch was sent.
actor FakeJMAPServer {
    static let sessionURL = URL(string: "https://jmap.example.org/jmap/session")!
    /// Another address of the same session, as RFC 8620 section 2.2 describes.
    static let wellKnownURL = URL(string: "https://example.org/.well-known/jmap")!

    static let account = BrevAccount(
        id: BrevAccount.jmapAccountID(forEmailAddress: "kari@example.org"),
        displayName: "Kari",
        emailAddress: "kari@example.org",
        backendIdentifier: BrevAccount.jmapBackendIdentifier,
        backendDisplayName: BrevAccount.jmapBackendDisplayName
    )
    static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
    static let inbox = Folder(id: "mb-inbox", name: "Inbox", role: .inbox)
    static let drafts = Folder(id: "mb-drafts", name: "Drafts", role: .drafts)
    static let sent = Folder(id: "mb-sent", name: "Sent", role: .sent)
    static let trash = Folder(id: "mb-trash", name: "Trash", role: .trash)
    static let archive = Folder(id: "mb-archive", name: "Archive", role: .archive)

    /// Advertised as `maxObjectsInGet` and `maxObjectsInSet`.
    private static let maxObjects = 500

    private let accountID: String
    private var mailboxRoles: [String]
    /// Mailboxes added after the first state, `s1`.
    private var addedMailboxes = 0
    /// Answers every `*/changes` call with `cannotCalculateChanges`.
    private var forgetsStates = false
    private(set) var emails: [String: [String: JMAPJSONValue]] = [:] {
        didSet { emailState += 1 }
    }

    /// Account-wide `Email` state, so mail arriving anywhere changes it.
    private var emailState = 0
    /// The state in which each email, also a deleted one, was created and last changed.
    private var history: [String: (created: Int, changed: Int)] = [:]
    /// Files by blob ID. An attachment gets a new ID in every email, which goes away with that email.
    private var blobs: [String: Data] = [:]
    private(set) var calls: [JMAPInvocation] = []
    /// Applied before the server acts on a request, to model a request that never arrives.
    private var requestFailure: (@Sendable (JMAPRequest) throws -> Void)?
    /// Applied after the server has acted, to model a lost or damaged reply.
    private var replyFailure: (@Sendable (JMAPRequest, JMAPHTTPResponse) throws -> JMAPHTTPResponse)?
    /// Runs while a matching call is on its way to the server, once for each of `interruptionsLeft`.
    private var interruption: (matches: @Sendable (JMAPInvocation) -> Bool, action: @Sendable () async throws -> Void)?
    private var interruptionsLeft = 0
    /// What a lagging query index still lists in each mailbox, and how many more queries it answers.
    private var frozenIndex: (idsByMailbox: [String: [String]], answersLeft: Int)?
    /// The most IDs one `Email/query` returns, whatever the client asks for.
    private let queryPageLimit: Int
    private var queriedIDs: [String] = []
    /// Leaves `state` out of `Email/get`, which RFC 8620 does not allow.
    private var omitsEmailState = false
    /// Emails the server refuses to change or delete.
    private var lockedIDs: Set<String> = []
    /// `SetError` type for every submission, which then delivers nothing.
    private var submissionRejection: String?
    private var identities = [(id: "id-1", email: "kari@example.org")]
    private var nextID = 1

    /// Delayed sends are offered only by a server with a mailbox for them.
    init(
        accountID: String = "u1",
        mailboxRoles: [String] = ["inbox", "drafts", "sent", "trash"],
        queryPageLimit: Int = .max
    ) {
        self.accountID = accountID
        self.mailboxRoles = mailboxRoles
        self.queryPageLimit = queryPageLimit
    }

    var submissions: [JMAPInvocation] { calls.filter { $0.name == "EmailSubmission/set" } }

    /// IDs in every destroy that reached the server, including one refused with `stateMismatch`.
    var destroyedIDs: [String] {
        calls.filter { $0.name == "Email/set" }.flatMap(Self.destroyIDs)
    }

    private static func destroyIDs(in call: JMAPInvocation) -> [String] { destroyIDs(in: call.arguments) }

    private static func destroyIDs(in arguments: [String: JMAPJSONValue]) -> [String] {
        guard case .array(let ids) = arguments["destroy"] else { return [] }
        return ids.compactMap(\.stringValue)
    }

    func failRequests(_ failure: (@Sendable (JMAPRequest) throws -> Void)?) { requestFailure = failure }

    func lock(ids: Set<String>) { lockedIDs = ids }

    func rejectSubmissions(type: String) { submissionRejection = type }

    func alterReplies(_ failure: (@Sendable (JMAPRequest, JMAPHTTPResponse) throws -> JMAPHTTPResponse)?) {
        replyFailure = failure
    }

    func interruptDestroys(_ count: Int = 1, with action: @escaping @Sendable () async throws -> Void) {
        interruption = ({ $0.arguments["destroy"] != nil }, action)
        interruptionsLeft = count
    }

    /// Runs `action` while the next new email is on its way to the server.
    func interruptNextCreate(with action: @escaping @Sendable () async throws -> Void) {
        interruption = ({ $0.arguments["create"] != nil }, action)
        interruptionsLeft = 1
    }

    /// Runs `action` while the next read of named emails is on its way to the server.
    func interruptNextRead(with action: @escaping @Sendable () async throws -> Void) {
        interruption = ({ $0.name == "Email/get" && $0.arguments["ids"] != nil }, action)
        interruptionsLeft = 1
    }

    /// Runs `action` before the server answers a request for a later page of a query.
    func interruptLaterPages(_ count: Int = 1, with action: @escaping @Sendable () async throws -> Void) {
        interruption = ({ $0.name == "Email/query" && $0.arguments["position"] != .int(0) }, action)
        interruptionsLeft = count
    }

    /// Models a query index that lags behind every later change. It fails after ten queries, so a client
    /// that never stops fails its test.
    func freezeQueryIndex() {
        let mailboxIDs = mailboxRoles.map { "mb-\($0)" }
        frozenIndex = (Dictionary(uniqueKeysWithValues: mailboxIDs.map { ($0, emailIDs(in: $0)) }), 10)
    }

    func omitEmailState() { omitsEmailState = true }

    func addMailbox(role: String) {
        mailboxRoles.append(role)
        addedMailboxes += 1
    }

    func forgetStates(_ forgets: Bool) { forgetsStates = forgets }

    func addIdentity(id: String, email: String) { identities.append((id, email)) }

    func replaceIdentities(_ identities: [(id: String, email: String)]) { self.identities = identities }

    private func emailIDs(in mailbox: String) -> [String] {
        emails.keys.sorted().filter { mailboxes(of: $0)?.contains(mailbox) == true }
    }

    func mailboxes(of id: String) -> Set<String>? {
        emails[id].map { Set($0["mailboxIds"]?.objectValue?.keys.map { $0 } ?? []) }
    }

    func seed(
        id: String,
        in mailboxes: [String],
        subject: String = "Faktura",
        receivedAt: String = "2026-12-20T09:00:00Z"
    ) {
        emails[id] = [
            "id": .string(id),
            "threadId": .string("t-\(id)"),
            "mailboxIds": .object(Dictionary(uniqueKeysWithValues: mailboxes.map { ($0, .bool(true)) })),
            "receivedAt": .string(receivedAt),
            "from": .array([.object(["email": .string("post@example.net")])]),
            "subject": .string(subject)
        ]
        recordChange(of: id)
    }

    /// Gives an email a text, a file and a raw source.
    func setContent(of id: String, html: String, file: Data) {
        blobs["raw-\(id)"] = Data(html.utf8)
        blobs["file-\(id)"] = file
        emails[id]?["blobId"] = .string("raw-\(id)")
        emails[id]?["bodyValues"] = .object(["html": .object(["value": .string(html)])])
        emails[id]?["htmlBody"] = .array([.object(["partId": .string("html"), "type": .string("text/html")])])
        emails[id]?["attachments"] = .array([.object([
            "partId": .string("2"), "blobId": .string("file-\(id)"), "type": .string("text/plain"),
            "name": .string("\(id).txt"), "size": .int(file.count)
        ])])
    }

    /// Files an email somewhere else, as webmail or another device would.
    func refile(id: String, in mailboxes: [String]) {
        emails[id]?["mailboxIds"] = .object(Dictionary(uniqueKeysWithValues: mailboxes.map { ($0, .bool(true)) }))
        recordChange(of: id)
    }

    func markRead(id: String) {
        emails[id]?["keywords"] = .object(["$seen": .bool(true)])
        recordChange(of: id)
    }

    /// Sends a draft, as webmail would: the same email ID moves to Sent and loses `$draft`.
    func sendElsewhere(id: String) {
        refile(id: id, in: ["mb-sent"])
        emails[id]?["keywords"] = .object(["$seen": .bool(true)])
        recordChange(of: id)
    }

    /// Edits a draft, as webmail would. The text of an email never changes, so the edit is a new email.
    @discardableResult
    func editElsewhere(id: String, html: String) -> String {
        let newID = makeID("email")
        var email = emails[id] ?? [:]
        email["id"] = .string(newID)
        email["bodyValues"] = .object(["html": .object(["value": .string(html)])])
        email["htmlBody"] = .array([.object(["partId": .string("html"), "type": .string("text/html")])])
        email["textBody"] = nil
        email["attachments"] = storeParts(of: email, emailID: newID)
        emails[newID] = email
        recordChange(of: newID)
        remove(id: id)
        return newID
    }

    /// Deletes an email permanently, as another device would.
    func remove(id: String) {
        emails[id] = nil
        blobs = blobs.filter { !$0.key.hasPrefix("part-\(id)-") }
        recordChange(of: id)
    }

    /// Deletes uploads that no email refers to, as RFC 8620 section 6 lets the server do at any time.
    func expireUploads() { blobs = blobs.filter { !$0.key.hasPrefix("blob-") } }

    /// The HTML text of every email in `mailbox`.
    func htmlBodies(in mailbox: String) -> [String] {
        emailIDs(in: mailbox).map {
            emails[$0]?["bodyValues"]?.objectValue?["html"]?.objectValue?["value"]?.stringValue ?? ""
        }
    }

    /// The files of an email, or `nil` when the server has lost one of them.
    func attachmentData(of id: String) -> [Data]? {
        guard case .array(let parts)? = emails[id]?["attachments"] else { return [] }
        let files = parts.compactMap { blobs[$0.objectValue?["blobId"]?.stringValue ?? ""] }
        return files.count == parts.count ? files : nil
    }

    private func recordChange(of id: String) {
        history[id] = (created: history[id]?.created ?? emailState, changed: emailState)
    }

    private func storeParts(of email: [String: JMAPJSONValue], emailID: String) -> JMAPJSONValue? {
        guard case .array(let parts)? = email["attachments"] else { return nil }
        return .array(parts.enumerated().map { index, part in
            var part = part.objectValue ?? [:]
            let blobID = "part-\(emailID)-\(index)"
            blobs[blobID] = blobs[part["blobId"]?.stringValue ?? ""]
            part["blobId"] = .string(blobID)
            return .object(part)
        })
    }

    nonisolated func makeBackend(
        store: (any JMAPAccountStore)? = nil,
        sessionURL: URL = FakeJMAPServer.sessionURL,
        maxCachedBytes: Int = 16 * 1024 * 1024
    ) -> JMAPBackend {
        JMAPBackend(
            account: Self.account,
            sessionURL: sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "test-token"),
            transport: MockJMAPHTTPTransport { try await self.serve($0) },
            store: store,
            maxBodyBytes: maxCachedBytes,
            maxRawSourceBytes: maxCachedBytes
        )
    }

    private func serve(_ request: JMAPHTTPRequest) async throws -> JMAPHTTPResponse {
        if interruptionsLeft > 0, let interruption,
           let decoded = try? JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data()),
           decoded.methodCalls.contains(where: interruption.matches) {
            interruptionsLeft -= 1
            try await interruption.action()
        }
        return try respond(to: request)
    }

    func respond(to request: JMAPHTTPRequest) throws -> JMAPHTTPResponse {
        if request.url == Self.sessionURL || request.url == Self.wellKnownURL {
            return JMAPHTTPResponse(statusCode: 200, body: sessionJSON, finalURL: request.url)
        }
        if request.url.path.hasPrefix("/jmap/upload/") {
            let upload = JMAPBlobUploadResponse(
                accountId: accountID, blobId: makeID("blob"), type: "text/plain", size: request.body?.count ?? 0
            )
            blobs[upload.blobId] = request.body ?? Data()
            return try JMAPHTTPResponse(statusCode: 201, body: JSONEncoder().encode(upload), finalURL: request.url)
        }
        if request.url.path.hasPrefix("/jmap/download/") {
            let blob = blobs[request.url.pathComponents.dropLast().last ?? ""]
            return JMAPHTTPResponse(statusCode: blob == nil ? 404 : 200, body: blob ?? Data(), finalURL: request.url)
        }
        let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
        try requestFailure?(decoded)
        calls.append(contentsOf: decoded.methodCalls)
        var createdIDs: [String: String] = [:]
        let responses = decoded.methodCalls.flatMap { perform($0, createdIDs: &createdIDs) }
        let reply = try JMAPHTTPResponse(
            statusCode: 200,
            body: JSONEncoder().encode(JMAPResponse(methodResponses: responses, sessionState: "s1")),
            finalURL: request.url
        )
        do {
            return try replyFailure?(decoded, reply) ?? reply
        } catch {
            throw ReplyFailure(underlying: error)
        }
    }

    /// A connection that fails after the server has read the whole request.
    struct ReplyFailure: Error {
        let underlying: any Error
    }

    private func makeID(_ prefix: String) -> String {
        defer { nextID += 1 }
        return "\(prefix)-\(nextID)"
    }

    private func perform(_ call: JMAPInvocation, createdIDs: inout [String: String]) -> [JMAPInvocation] {
        var arguments: [String: JMAPJSONValue] = ["accountId": .string(accountID), "state": .string("s1")]
        switch call.name {
        case "Mailbox/get":
            arguments["state"] = .string("s\(1 + addedMailboxes)")
            arguments["list"] = .array(mailboxRoles.map {
                .object(["id": .string("mb-\($0)"), "name": .string($0.capitalized), "role": .string($0)])
            })
        case "Identity/get":
            arguments["list"] = .array(identities.map {
                .object(["id": .string($0.id), "name": .string("Kari"), "email": .string($0.email)])
            })
        case "Mailbox/changes":
            guard !forgetsStates else { return [Self.error("cannotCalculateChanges", for: call)] }
            let since = call.arguments["sinceState"]?.stringValue ?? ""
            let added = mailboxRoles.suffix(addedMailboxes).dropFirst((Int(since.dropFirst()) ?? 1) - 1)
            arguments.merge(Self.changes(
                from: since, to: "s\(1 + addedMailboxes)", created: added.map { "mb-\($0)" }
            )) { _, new in new }
        case "Email/changes":
            guard !forgetsStates else { return [Self.error("cannotCalculateChanges", for: call)] }
            let since = call.arguments["sinceState"]?.stringValue ?? ""
            let seen = Int(since.dropFirst()) ?? 0
            let changed = history.filter { $0.value.changed > seen }
            let (existing, deleted) = (changed.filter { emails[$0.key] != nil }, changed.filter { emails[$0.key] == nil })
            arguments.merge(Self.changes(
                from: since,
                to: "e\(emailState)",
                created: existing.filter { $0.value.created > seen }.keys.sorted(),
                updated: existing.filter { $0.value.created <= seen }.keys.sorted(),
                destroyed: deleted.filter { $0.value.created <= seen }.keys.sorted()
            )) { _, new in new }
        case "Email/query":
            let mailbox = call.arguments["filter"]?.objectValue?["inMailbox"]?.stringValue ?? ""
            var ids = emailIDs(in: mailbox)
            if let frozenIndex {
                guard frozenIndex.answersLeft > 0 else { return [Self.error("limit", for: call)] }
                self.frozenIndex?.answersLeft -= 1
                ids = frozenIndex.idsByMailbox[mailbox] ?? []
            }
            let position = min(call.arguments["position"]?.intValue ?? 0, ids.count)
            let limit = min(call.arguments["limit"]?.intValue ?? .max, queryPageLimit)
            queriedIDs = Array(ids.dropFirst(position).prefix(limit))
            arguments["ids"] = .array(queriedIDs.map { .string($0) })
            arguments["position"] = .int(position)
            if call.arguments["calculateTotal"] == .bool(true) { arguments["total"] = .int(ids.count) }
        case "Email/get":
            arguments["state"] = omitsEmailState ? nil : .string("e\(emailState)")
            // Without `ids` the call refers back to the query before it.
            var ids = queriedIDs
            if case .array(let requested) = call.arguments["ids"] { ids = requested.compactMap(\.stringValue) }
            guard ids.count <= Self.maxObjects else { return [Self.error("requestTooLarge", for: call)] }
            arguments["list"] = .array(ids.compactMap { emails[$0].map { .object($0) } })
            arguments["notFound"] = .array(ids.filter { emails[$0] == nil }.map { .string($0) })
        case "Email/set":
            if let expected = call.arguments["ifInState"]?.stringValue, expected != "e\(emailState)" {
                return [Self.error("stateMismatch", for: call)]
            }
            let changes = (call.arguments["update"]?.objectValue?.count ?? 0) + Self.destroyIDs(in: call).count
            guard changes <= Self.maxObjects else { return [Self.error("requestTooLarge", for: call)] }
            arguments.merge(setEmails(call.arguments, createdIDs: &createdIDs)) { _, new in new }
        case "EmailSubmission/set":
            let submission = call.arguments["create"]?.objectValue?["send"]?.objectValue
            let reference = submission?["emailId"]?.stringValue?.dropFirst() ?? ""
            guard submissionRejection == nil, let emailID = createdIDs[String(reference)],
                  let patch = call.arguments["onSuccessUpdateEmail"]?.objectValue?["#send"]?.objectValue
            else {
                arguments["notCreated"] = .object([
                    "send": .object(["type": .string(submissionRejection ?? "invalidProperties")])
                ])
                break
            }
            arguments["created"] = .object(["send": .object(["id": .string(makeID("sub"))])])
            apply(patch, to: emailID)
            return [
                JMAPInvocation(name: call.name, arguments: arguments, callID: call.callID),
                JMAPInvocation(
                    name: "Email/set",
                    arguments: ["accountId": .string(accountID), "updated": .object([emailID: .null])],
                    callID: call.callID
                )
            ]
        default:
            return [Self.error("unknownMethod", for: call)]
        }
        return [JMAPInvocation(name: call.name, arguments: arguments, callID: call.callID)]
    }

    private static func changes(
        from oldState: String,
        to newState: String,
        created: [String] = [],
        updated: [String] = [],
        destroyed: [String] = []
    ) -> [String: JMAPJSONValue] {
        [
            "oldState": .string(oldState),
            "newState": .string(newState),
            "hasMoreChanges": .bool(false),
            "created": .array(created.map { .string($0) }),
            "updated": .array(updated.map { .string($0) }),
            "destroyed": .array(destroyed.map { .string($0) })
        ]
    }

    private static func error(_ type: String, for call: JMAPInvocation) -> JMAPInvocation {
        JMAPInvocation(name: "error", arguments: ["type": .string(type)], callID: call.callID)
    }

    private func setEmails(
        _ call: [String: JMAPJSONValue],
        createdIDs: inout [String: String]
    ) -> [String: JMAPJSONValue] {
        var created: [String: JMAPJSONValue] = [:]
        var notCreated: [String: JMAPJSONValue] = [:]
        for (creationID, value) in call["create"]?.objectValue ?? [:] {
            var email = value.objectValue ?? [:]
            if case .array(let parts)? = email["attachments"],
               parts.contains(where: { blobs[$0.objectValue?["blobId"]?.stringValue ?? ""] == nil }) {
                notCreated[creationID] = .object(["type": .string("blobNotFound")])
                continue
            }
            let id = makeID("email")
            email["id"] = .string(id)
            email["threadId"] = .string("t-\(id)")
            email["receivedAt"] = .string("2026-12-21T09:00:00Z")
            email["attachments"] = storeParts(of: email, emailID: id)
            email["hasAttachment"] = .bool(email["attachments"] != nil)
            emails[id] = email
            recordChange(of: id)
            createdIDs[creationID] = id
            created[creationID] = .object(["id": .string(id), "threadId": .string("t-\(id)")])
        }
        var updated: [String: JMAPJSONValue] = [:]
        var notUpdated: [String: JMAPJSONValue] = [:]
        for (id, patch) in call["update"]?.objectValue ?? [:] {
            guard emails[id] != nil else {
                notUpdated[id] = Self.notFound
                continue
            }
            guard !lockedIDs.contains(id) else {
                notUpdated[id] = Self.forbidden
                continue
            }
            apply(patch.objectValue ?? [:], to: id)
            updated[id] = .null
        }
        var destroyed: [JMAPJSONValue] = []
        var notDestroyed: [String: JMAPJSONValue] = [:]
        for id in Self.destroyIDs(in: call) {
            guard emails[id] != nil else {
                notDestroyed[id] = Self.notFound
                continue
            }
            guard !lockedIDs.contains(id) else {
                notDestroyed[id] = Self.forbidden
                continue
            }
            remove(id: id)
            destroyed.append(.string(id))
        }
        return [
            "created": .object(created), "updated": .object(updated), "destroyed": .array(destroyed),
            "notCreated": .object(notCreated), "notUpdated": .object(notUpdated), "notDestroyed": .object(notDestroyed)
        ]
    }

    private static let notFound: JMAPJSONValue = .object(["type": .string("notFound")])
    private static let forbidden: JMAPJSONValue = .object(["type": .string("forbidden")])

    private func apply(_ patch: [String: JMAPJSONValue], to id: String) {
        for (path, value) in patch {
            let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                emails[id]?[path] = value
                continue
            }
            var nested = emails[id]?[parts[0]]?.objectValue ?? [:]
            nested[parts[1]] = value == .null ? nil : value
            emails[id]?[parts[0]] = .object(nested)
        }
        recordChange(of: id)
    }

    private var sessionJSON: Data {
        let delayedSend = #"{ "maxDelayedSend": 604800, "submissionExtensions": { "FUTURERELEASE": [] } }"#
        let submission = mailboxRoles.contains("scheduled") ? delayedSend : "{}"
        return Data("""
        {
          "capabilities": {
            "urn:ietf:params:jmap:core": { "maxObjectsInGet": \(Self.maxObjects), "maxObjectsInSet": \(Self.maxObjects) },
            "urn:ietf:params:jmap:mail": {},
            "urn:ietf:params:jmap:submission": {}
          },
          "accounts": {
            "\(accountID)": {
              "name": "kari@example.org",
              "isPersonal": true,
              "isReadOnly": false,
              "accountCapabilities": {
                "urn:ietf:params:jmap:mail": {},
                "urn:ietf:params:jmap:submission": \(submission)
              }
            }
          },
          "primaryAccounts": {
            "urn:ietf:params:jmap:mail": "\(accountID)", "urn:ietf:params:jmap:submission": "\(accountID)"
          },
          "username": "kari@example.org",
          "apiUrl": "https://jmap.example.org/jmap/api/",
          "downloadUrl": "https://jmap.example.org/jmap/download/{accountId}/{blobId}/{name}?accept={type}",
          "uploadUrl": "https://jmap.example.org/jmap/upload/{accountId}/",
          "state": "s1"
        }
        """.utf8)
    }
}

/// Serves `FakeJMAPServer` to the production `URLSession` transport without opening a socket.
final class FakeJMAPURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (JMAPHTTPRequest) async throws -> JMAPHTTPResponse

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]

    /// Returns the production transport wired to `server`.
    static func makeTransport(for server: FakeJMAPServer) -> URLSessionJMAPHTTPTransport {
        let key = UUID().uuidString
        lock.withLock { handlers[key] = { try await server.respond(to: $0) } }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeJMAPURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Fake-JMAP-Server": key]
        return URLSessionJMAPHTTPTransport(configuration: configuration)
    }

    override static func canInit(with _: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "X-Fake-JMAP-Server") ?? ""
        guard let url = request.url, let handler = Self.lock.withLock({ Self.handlers[key] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let forwarded = JMAPHTTPRequest(url: url, method: request.httpMethod ?? "GET", body: Self.body(of: request))
        Task {
            do {
                let reply = try await handler(forwarded)
                let response = HTTPURLResponse(url: url, statusCode: reply.statusCode, httpVersion: nil, headerFields: nil)
                if let response {
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                }
                client?.urlProtocol(self, didLoad: reply.body)
                client?.urlProtocolDidFinishLoading(self)
            } catch let failure as FakeJMAPServer.ReplyFailure {
                if let task {
                    let size = Int64(forwarded.body?.count ?? 0)
                    task.delegate?.urlSession?(
                        .shared, task: task, didSendBodyData: size, totalBytesSent: size, totalBytesExpectedToSend: size
                    )
                }
                client?.urlProtocol(self, didFailWithError: failure.underlying)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data? {
        guard let stream = request.httpBodyStream else { return request.httpBody }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[0 ..< count])
        }
    }
}
