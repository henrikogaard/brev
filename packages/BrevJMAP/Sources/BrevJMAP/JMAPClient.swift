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
import Foundation

/// RFC 8620 / RFC 8621 batched JSON API client over an injectable `JMAPHTTPTransport`.
public struct JMAPClient: Sendable {
    /// Standard property list fetched for message list headers.
    public static let headerProperties: [String] = [
        "id",
        "blobId",
        "threadId",
        "mailboxIds",
        "keywords",
        "size",
        "receivedAt",
        "sentAt",
        "messageId",
        "inReplyTo",
        "references",
        "from",
        "to",
        "cc",
        "bcc",
        "replyTo",
        "subject",
        "hasAttachment",
        "preview"
    ]

    /// Standard property list fetched for full message bodies, attachments, and security/unsubscribe headers.
    public static let bodyProperties: [String] = [
        "id",
        "blobId",
        "threadId",
        "mailboxIds",
        "keywords",
        "size",
        "receivedAt",
        "sentAt",
        "from",
        "to",
        "cc",
        "bcc",
        "replyTo",
        "subject",
        "hasAttachment",
        "preview",
        "bodyStructure",
        "bodyValues",
        "textBody",
        "htmlBody",
        "attachments",
        "headers"
    ]

    /// Standard property list fetched when reconstructing a remote JMAP draft for editing.
    public static let draftProperties: [String] = bodyProperties + [
        "inReplyTo",
        "references"
    ]

    private let transport: any JMAPHTTPTransport
    private let tokenProvider: any JMAPAccessTokenProvider

    /// Creates a JMAP API client backed by `transport` and `tokenProvider`.
    public init(
        transport: any JMAPHTTPTransport = URLSessionJMAPHTTPTransport.shared,
        tokenProvider: any JMAPAccessTokenProvider
    ) {
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    /// Executes an arbitrary batched `JMAPRequest` against `session.apiUrl`.
    public func execute(
        _ request: JMAPRequest,
        session: JMAPSession
    ) async throws -> JMAPResponse {
        try await perform(makeHTTPRequest(for: request, session: session))
    }

    private func makeHTTPRequest(for request: JMAPRequest, session: JMAPSession) async throws -> JMAPHTTPRequest {
        let token = try await tokenProvider.bearerToken()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(request)
        return JMAPHTTPRequest(
            url: session.apiUrl,
            method: "POST",
            headers: [
                "Authorization": "Bearer \(token)",
                "Content-Type": "application/json",
                "Accept": "application/json"
            ],
            body: payload,
            allowCrossOriginRedirects: false
        )
    }

    private func perform(_ httpRequest: JMAPHTTPRequest) async throws -> JMAPResponse {
        let response = try await transport.send(httpRequest)
        try JMAPSessionClient.validateHTTPStatus(response)
        do {
            return try JSONDecoder().decode(JMAPResponse.self, from: response.body)
        } catch {
            throw JMAPError.invalidResponse
        }
    }

    // MARK: - Initial Bootstrap

    /// Fetches mailboxes and sending identities in a single batched JMAP round-trip.
    public func fetchInitialState(
        session: JMAPSession,
        accountId: String
    ) async throws -> (mailboxes: JMAPGetResponse<JMAPMailbox>, identities: JMAPGetResponse<JMAPIdentity>?) {
        var using = [JMAPCapability.core, JMAPCapability.mail]
        var calls: [JMAPInvocation] = [
            JMAPInvocation(
                name: "Mailbox/get",
                arguments: ["accountId": .string(accountId)],
                callID: "m0"
            )
        ]
        let fetchIdentities = session.supportsSubmission(forAccountID: accountId)
        if fetchIdentities {
            using.append(JMAPCapability.submission)
            calls.append(
                JMAPInvocation(
                    name: "Identity/get",
                    arguments: ["accountId": .string(accountId)],
                    callID: "i0"
                )
            )
        }
        let response = try await execute(JMAPRequest(using: using, methodCalls: calls), session: session)
        let mailboxInvocation = try response.response(forCallID: "m0")
        let mailboxes = try mailboxInvocation.decodeArguments(JMAPGetResponse<JMAPMailbox>.self)

        var identities: JMAPGetResponse<JMAPIdentity>?
        if fetchIdentities {
            if let identityInvocation = try? response.response(forCallID: "i0") {
                identities = try? identityInvocation.decodeArguments(JMAPGetResponse<JMAPIdentity>.self)
            }
        }
        return (mailboxes, identities)
    }

    // MARK: - Mailboxes

    /// Fetches mailboxes (`Mailbox/get`).
    public func getMailboxes(
        session: JMAPSession,
        accountId: String,
        ids: [String]? = nil
    ) async throws -> JMAPGetResponse<JMAPMailbox> {
        var arguments: [String: JMAPJSONValue] = ["accountId": .string(accountId)]
        if let ids {
            arguments["ids"] = .array(ids.map { .string($0) })
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Mailbox/get", arguments: arguments, callID: "m0")]
            ),
            session: session
        )
        return try response.response(forCallID: "m0").decodeArguments(JMAPGetResponse<JMAPMailbox>.self)
    }

    /// Queries incremental mailbox changes (`Mailbox/changes`).
    public func mailboxChanges(
        session: JMAPSession,
        accountId: String,
        sinceState: String,
        maxChanges: Int? = nil
    ) async throws -> JMAPChangesResponse {
        var arguments: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "sinceState": .string(sinceState)
        ]
        if let maxChanges {
            arguments["maxChanges"] = .int(maxChanges)
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Mailbox/changes", arguments: arguments, callID: "mc0")]
            ),
            session: session
        )
        return try response.response(forCallID: "mc0").decodeArguments(JMAPChangesResponse.self)
    }

    /// Creates, updates, or destroys mailboxes (`Mailbox/set`).
    public func setMailboxes(
        session: JMAPSession,
        accountId: String,
        create: [String: [String: JMAPJSONValue]]? = nil,
        update: [String: [String: JMAPJSONValue]]? = nil,
        destroy: [String]? = nil
    ) async throws -> JMAPSetResponse {
        var arguments: [String: JMAPJSONValue] = ["accountId": .string(accountId)]
        if let create {
            arguments["create"] = .object(create.mapValues { .object($0) })
        }
        if let update {
            arguments["update"] = .object(update.mapValues { .object($0) })
        }
        if let destroy {
            arguments["destroy"] = .array(destroy.map { .string($0) })
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Mailbox/set", arguments: arguments, callID: "ms0")]
            ),
            session: session
        )
        let result = try response.response(forCallID: "ms0").decodeArguments(JMAPSetResponse.self)
        try validateSetResponse(result)
        return result
    }

    // MARK: - Emails

    /// Executes a single-round-trip batched `Email/query` + `Email/get` using `#ids` (`JMAPResultReference`).
    public func queryAndGetEmails(
        session: JMAPSession,
        accountId: String,
        filter: [String: JMAPJSONValue]? = nil,
        sort: [[String: JMAPJSONValue]] = [
            ["property": .string("receivedAt"), "isAscending": .bool(false)]
        ],
        position: Int = 0,
        limit: Int = 50,
        properties: [String] = JMAPClient.headerProperties
    ) async throws -> (query: JMAPQueryResponse, get: JMAPGetResponse<JMAPEmail>) {
        var queryArgs: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "sort": .array(sort.map { .object($0) }),
            "position": .int(max(0, position)),
            "limit": .int(max(1, limit)),
            "calculateTotal": .bool(true)
        ]
        if let filter, !filter.isEmpty {
            queryArgs["filter"] = .object(filter)
        }
        let idsRef = JMAPResultReference(resultOf: "q0", name: "Email/query", path: "/ids")
        let getArgs: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "#ids": idsRef.jsonValue,
            "properties": .array(properties.map { .string($0) })
        ]
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [
                    JMAPInvocation(name: "Email/query", arguments: queryArgs, callID: "q0"),
                    JMAPInvocation(name: "Email/get", arguments: getArgs, callID: "g0")
                ]
            ),
            session: session
        )
        let query = try response.response(forCallID: "q0").decodeArguments(JMAPQueryResponse.self)
        let get = try response.response(forCallID: "g0").decodeArguments(JMAPGetResponse<JMAPEmail>.self)
        return (query, get)
    }

    /// Queries email identifiers only (`Email/query`).
    public func queryEmailIDs(
        session: JMAPSession,
        accountId: String,
        filter: [String: JMAPJSONValue]? = nil,
        position: Int = 0,
        limit: Int = 500
    ) async throws -> JMAPQueryResponse {
        var queryArgs: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "position": .int(max(0, position)),
            "limit": .int(max(1, limit))
        ]
        if let filter, !filter.isEmpty {
            queryArgs["filter"] = .object(filter)
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Email/query", arguments: queryArgs, callID: "q0")]
            ),
            session: session
        )
        return try response.response(forCallID: "q0").decodeArguments(JMAPQueryResponse.self)
    }

    /// Lists every email in `mailboxID` as one consistent list.
    ///
    /// Each page starts with the last ID of the page before. If another ID is there, the list moved between
    /// the two requests and an email may have been skipped, so the reading starts over. The list is complete
    /// only when the server has nothing after its last ID. After three attempts this throws
    /// `accountKeptChanging`.
    func listEmailIDs(session: JMAPSession, accountId: String, mailboxID: String) async throws -> [String] {
        func page(at position: Int) async throws -> [String] {
            try Task.checkCancellation()
            return try await queryEmailIDs(
                session: session,
                accountId: accountId,
                filter: ["inMailbox": .string(mailboxID)],
                position: position
            ).ids
        }
        for _ in 0 ..< 3 {
            var ids = try await page(at: 0)
            guard !ids.isEmpty else { return [] }
            while true {
                let next = try await page(at: ids.count - 1)
                guard next.first == ids.last else { break }
                if next.count == 1 {
                    guard try await page(at: ids.count).isEmpty else { break }
                    return ids
                }
                ids += next.dropFirst()
            }
        }
        throw JMAPError.accountKeptChanging
    }

    /// Fetches full or partial `Email` objects (`Email/get`).
    public func getEmails(
        session: JMAPSession,
        accountId: String,
        ids: [String],
        properties: [String] = JMAPClient.bodyProperties,
        fetchTextBodyValues: Bool = false,
        fetchHTMLBodyValues: Bool = false,
        maxBodyValueBytes: Int? = nil
    ) async throws -> JMAPGetResponse<JMAPEmail> {
        var arguments: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "ids": .array(ids.map { .string($0) }),
            "properties": .array(properties.map { .string($0) })
        ]
        if fetchTextBodyValues {
            arguments["fetchTextBodyValues"] = .bool(true)
        }
        if fetchHTMLBodyValues {
            arguments["fetchHTMLBodyValues"] = .bool(true)
        }
        if let maxBodyValueBytes {
            arguments["maxBodyValueBytes"] = .int(maxBodyValueBytes)
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Email/get", arguments: arguments, callID: "g0")]
            ),
            session: session
        )
        return try response.response(forCallID: "g0").decodeArguments(JMAPGetResponse<JMAPEmail>.self)
    }

    /// Queries incremental email state changes (`Email/changes`).
    public func emailChanges(
        session: JMAPSession,
        accountId: String,
        sinceState: String,
        maxChanges: Int? = nil
    ) async throws -> JMAPChangesResponse {
        var arguments: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "sinceState": .string(sinceState)
        ]
        if let maxChanges {
            arguments["maxChanges"] = .int(maxChanges)
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Email/changes", arguments: arguments, callID: "ec0")]
            ),
            session: session
        )
        return try response.response(forCallID: "ec0").decodeArguments(JMAPChangesResponse.self)
    }

    /// Creates, updates, or destroys emails (`Email/set`).
    ///
    /// Pass `validateResult: false` when the caller needs to inspect partial `destroyed`/`notDestroyed`
    /// results before surfacing errors. With `ifInState` the server changes nothing, and answers
    /// `stateMismatch`, unless its `Email` state is still the given one. Destroy through `removeEmails`.
    public func setEmails(
        session: JMAPSession,
        accountId: String,
        create: [String: [String: JMAPJSONValue]]? = nil,
        update: [String: [String: JMAPJSONValue]]? = nil,
        destroy: [String]? = nil,
        ifInState: String? = nil,
        validateResult: Bool = true
    ) async throws -> JMAPSetResponse {
        var arguments: [String: JMAPJSONValue] = ["accountId": .string(accountId)]
        if let ifInState {
            arguments["ifInState"] = .string(ifInState)
        }
        if let create, !create.isEmpty {
            arguments["create"] = .object(create.mapValues { .object($0) })
        }
        if let update, !update.isEmpty {
            arguments["update"] = .object(update.mapValues { .object($0) })
        }
        if let destroy, !destroy.isEmpty {
            arguments["destroy"] = .array(destroy.map { .string($0) })
        }
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail],
                methodCalls: [JMAPInvocation(name: "Email/set", arguments: arguments, callID: "es0")]
            ),
            session: session
        )
        let result = try response.response(forCallID: "es0").decodeArguments(JMAPSetResponse.self)
        if validateResult {
            try validateSetResponse(result)
        }
        return result
    }

    /// What to do with an email, decided from where the server files it now.
    enum EmailRemoval: Sendable {
        case destroy
        case takeOut(mailboxID: String)
        case keep
    }

    /// What the server holds after `removeEmails`.
    struct EmailRemovalResult: Sendable {
        /// Emails that no longer exist.
        var goneIDs: [String] = []
        /// The part of `goneIDs` that did not exist to begin with.
        var missingIDs: [String] = []
        /// Emails taken out of one mailbox, with the mailboxes they are still in.
        var takenOut: [JMAPEmail] = []
        /// Emails left as they were.
        var kept: [JMAPEmail] = []
        /// The first change the server refused.
        var failure: JMAPError?
    }

    /// Reads `ids` and then removes only what `decide` allows. Every email Brev destroys goes through here.
    ///
    /// One email ID covers every mailbox, so a remembered ID may by now be a restored or sent message. The
    /// change is tied to the `Email` state of the read. If anything in the account has changed since, the
    /// server refuses it and the emails are read again. After three refusals this throws
    /// `accountKeptChanging`, and nothing in `ids` has been changed.
    ///
    /// A server that gives no state, against RFC 8620, cannot make that check. The change is then sent right
    /// after the read without it, because nothing could be deleted on such an account otherwise.
    func removeEmails(
        session: JMAPSession,
        accountId: String,
        ids: [String],
        decide: @Sendable (JMAPEmail) -> EmailRemoval
    ) async throws -> EmailRemovalResult {
        let requested = Set(ids)
        for _ in 0 ..< 3 {
            let current = try await getEmails(
                session: session,
                accountId: accountId,
                ids: ids,
                properties: Self.headerProperties
            )
            guard requested.isSubset(of: current.list.map(\.id) + current.notFound) else {
                throw JMAPError.invalidResponse
            }
            let missingIDs = current.notFound.filter(requested.contains)
            var result = EmailRemovalResult(goneIDs: missingIDs, missingIDs: missingIDs)
            var destroyIDs: [String] = []
            var updates: [String: [String: JMAPJSONValue]] = [:]
            for var email in current.list where requested.contains(email.id) {
                switch decide(email) {
                case .destroy:
                    destroyIDs.append(email.id)
                case .takeOut(let mailboxID):
                    updates[email.id] = ["mailboxIds/\(mailboxID)": .null]
                    email.mailboxIds[mailboxID] = nil
                    result.takenOut.append(email)
                case .keep:
                    result.kept.append(email)
                }
            }
            guard !destroyIDs.isEmpty || !updates.isEmpty else { return result }

            let response: JMAPSetResponse
            do {
                response = try await setEmails(
                    session: session,
                    accountId: accountId,
                    update: updates,
                    destroy: destroyIDs,
                    ifInState: current.state.isEmpty ? nil : current.state,
                    validateResult: false
                )
            } catch JMAPError.methodError(type: "stateMismatch", description: _) {
                continue
            }
            let destroyed = Set(response.destroyed ?? [])
            let goneIDs = destroyIDs.filter {
                destroyed.contains($0) || response.notDestroyed?[$0]?.type == "notFound"
            }
            result.goneIDs += goneIDs
            result.takenOut.removeAll { response.notUpdated?[$0.id] != nil }
            if goneIDs.count < destroyIDs.count || result.takenOut.count < updates.count {
                result.failure = Self.firstSetError(in: response) ?? .invalidResponse
            }
            return result
        }
        throw JMAPError.accountKeptChanging
    }

    /// Fetches sending identities (`Identity/get`).
    public func getIdentities(
        session: JMAPSession,
        accountId: String
    ) async throws -> JMAPGetResponse<JMAPIdentity> {
        let response = try await execute(
            JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.submission],
                methodCalls: [
                    JMAPInvocation(
                        name: "Identity/get",
                        arguments: ["accountId": .string(accountId)],
                        callID: "i0"
                    )
                ]
            ),
            session: session
        )
        return try response.response(forCallID: "i0").decodeArguments(JMAPGetResponse<JMAPIdentity>.self)
    }

    /// Creates an outbound email and submits it in a single batched `Email/set` + `EmailSubmission/set` request.
    ///
    /// When `sendAt` is supplied for RFC 8621 server-side delayed sending, emits `sendAt` (UTC RFC 3339) and
    /// `undoStatus: "pending"` on the `EmailSubmission` object (plus `HOLDUNTIL` on `envelope.mailFrom.parameters`
    /// when the server advertises SMTP `FUTURERELEASE` in `submissionExtensions`).
    /// Leaves any previously saved draft untouched until submission is confirmed; if `EmailSubmission/set`
    /// fails after `Email/set` created a staging copy, best-effort destroys the staging copy before rethrowing.
    /// Once `EmailSubmission/set` succeeds, any subsequent error or `notUpdated` failure for the implicit
    /// `onSuccessUpdateEmail` move is reported via `onSuccessUpdateFailed` without failing delivery.
    /// Throws `JMAPError.deliveryOutcomeUnknown`, and leaves the created email alone, when the request
    /// was dispatched but the server neither confirmed nor rejected the submission.
    public func createAndSubmitEmail(
        session: JMAPSession,
        accountId: String,
        creationID: String = "draft",
        emailObject: [String: JMAPJSONValue],
        identityId: String,
        mailFrom: String,
        rcptTo: [String],
        sendAt: Date? = nil,
        onSuccessUpdateEmail: [String: JMAPJSONValue]
    ) async throws -> (
        emailSet: JMAPSetResponse,
        submissionSet: JMAPSetResponse,
        onSuccessEmailSet: JMAPSetResponse?,
        onSuccessUpdateFailed: Bool
    ) {
        let emailSetArgs: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "create": .object([creationID: .object(emailObject)])
        ]

        var mailFromObject: [String: JMAPJSONValue] = ["email": .string(mailFrom)]
        if let sendAt {
            guard session.supportsFutureRelease(forAccountID: accountId) else {
                throw JMAPError.delayedSendUnsupported
            }
            mailFromObject["parameters"] = .object([
                "HOLDUNTIL": .string(JMAPDateCoding.formatUTC(sendAt))
            ])
        }

        // RFC 8621 §7 defines `sendAt` and `undoStatus` as server-set on creation;
        // delayed delivery is requested strictly via SMTP FUTURERELEASE (`HOLDUNTIL`).
        let submissionObject: [String: JMAPJSONValue] = [
            "identityId": .string(identityId),
            "emailId": .string("#\(creationID)"),
            "envelope": .object([
                "mailFrom": .object(mailFromObject),
                "rcptTo": .array(rcptTo.map { .object(["email": .string($0)]) })
            ])
        ]
        let submissionArgs: [String: JMAPJSONValue] = [
            "accountId": .string(accountId),
            "create": .object(["send": .object(submissionObject)]),
            "onSuccessUpdateEmail": .object([
                "#send": .object(onSuccessUpdateEmail)
            ])
        ]

        let httpRequest = try await makeHTTPRequest(
            for: JMAPRequest(
                using: [JMAPCapability.core, JMAPCapability.mail, JMAPCapability.submission],
                methodCalls: [
                    JMAPInvocation(name: "Email/set", arguments: emailSetArgs, callID: "es0"),
                    JMAPInvocation(name: "EmailSubmission/set", arguments: submissionArgs, callID: "sub0")
                ]
            ),
            session: session
        )
        // Past this point even a cancellation can follow an accepted submission.
        try Task.checkCancellation()
        let response: JMAPResponse
        let emailSet: JMAPSetResponse
        do {
            response = try await perform(httpRequest)
            emailSet = try response.response(forCallID: "es0").decodeArguments(JMAPSetResponse.self)
            try validateSetResponse(emailSet)
        } catch {
            throw Self.submissionFailure(for: error)
        }
        let createdEmailID = emailSet.created?[creationID]?["id"]?.stringValue

        // Inspect `sub0` response tuples strictly in wire order so an error on the implicit
        // `onSuccessUpdateEmail` tuple NEVER causes a confirmed submission to throw or delete
        // the submitted email copy.
        let rawSubResponses = response.methodResponses.filter { $0.callID == "sub0" }
        let submissionIndex: Int
        let submissionSet: JMAPSetResponse
        do {
            guard !rawSubResponses.isEmpty else {
                throw JMAPError.invalidResponse
            }
            var matchedIndex: Int?
            for (index, invocation) in rawSubResponses.enumerated() {
                if invocation.name == "error" {
                    let type = invocation.arguments["type"]?.stringValue ?? "unknown"
                    let description = invocation.arguments["description"]?.stringValue
                    if type == "cannotCalculateChanges" {
                        throw JMAPError.cannotCalculateChanges
                    }
                    throw JMAPError.methodError(type: type, description: description)
                }
                if invocation.name == "EmailSubmission/set" {
                    matchedIndex = index
                    break
                }
            }
            guard let resolvedIndex = matchedIndex else {
                throw JMAPError.invalidResponse
            }
            submissionIndex = resolvedIndex
            submissionSet = try rawSubResponses[resolvedIndex].decodeArguments(JMAPSetResponse.self)
            try validateSetResponse(submissionSet)
            guard submissionSet.created?["send"] != nil else {
                throw JMAPError.invalidResponse
            }
        } catch {
            let failure = Self.submissionFailure(for: error)
            // Submission itself failed after Email/set created a staging copy — clean up the orphan copy
            // without touching any previously saved draft so retries stay clean. With an unknown outcome
            // the copy may be the delivered message.
            if failure != .deliveryOutcomeUnknown, let createdEmailID, !createdEmailID.isEmpty {
                _ = try? await removeEmails(session: session, accountId: accountId, ids: [createdEmailID]) {
                    $0.keywords["$draft"] == true ? .destroy : .keep
                }
            }
            throw failure
        }

        // RFC 8621 §7.3: onSuccessUpdateEmail produces an implicit Email/set (or error) tuple after
        // EmailSubmission/set under the same callID. Treat any failure here as non-fatal.
        let trailingResponses = rawSubResponses.dropFirst(submissionIndex + 1)
        var onSuccessEmailSet: JMAPSetResponse?
        var onSuccessUpdateFailed = false
        for invocation in trailingResponses {
            if invocation.name == "error" {
                onSuccessUpdateFailed = true
            } else if invocation.name == "Email/set" {
                if let decoded = try? invocation.decodeArguments(JMAPSetResponse.self) {
                    onSuccessEmailSet = decoded
                    if decoded.notUpdated?.isEmpty == false || decoded.notDestroyed?.isEmpty == false {
                        onSuccessUpdateFailed = true
                    }
                } else {
                    onSuccessUpdateFailed = true
                }
            }
        }

        return (emailSet, submissionSet, onSuccessEmailSet, onSuccessUpdateFailed)
    }

    // MARK: - Blobs (Upload & Download)

    /// Uploads binary attachment bytes to the session's `uploadUrl` (RFC 8620 §6.1).
    public func uploadBlob(
        session: JMAPSession,
        accountId: String,
        data: Data,
        mimeType: String
    ) async throws -> JMAPBlobUploadResponse {
        if let maxSize = session.maxSizeUpload, data.count > maxSize {
            throw JMAPError.uploadTooLarge(limit: maxSize)
        }
        let uploadURL: URL
        do {
            uploadURL = try JMAPURLValidator.expandURITemplate(
                session.uploadUrl,
                parameters: ["accountId": accountId]
            )
        } catch {
            throw JMAPError.invalidUploadURL
        }
        let token = try await tokenProvider.bearerToken()
        let request = JMAPHTTPRequest(
            url: uploadURL,
            method: "POST",
            headers: [
                "Authorization": "Bearer \(token)",
                "Content-Type": mimeType,
                "Accept": "application/json"
            ],
            body: data,
            allowCrossOriginRedirects: false
        )
        let response = try await transport.send(request)
        try JMAPSessionClient.validateHTTPStatus(response)
        do {
            return try JSONDecoder().decode(JMAPBlobUploadResponse.self, from: response.body)
        } catch {
            throw JMAPError.invalidResponse
        }
    }

    /// Downloads raw message or attachment bytes using RFC 8620 §6.2 `downloadUrl` template expansion.
    public func downloadBlob(
        session: JMAPSession,
        accountId: String,
        blobId: String,
        name: String,
        mimeType: String
    ) async throws -> Data {
        let downloadURL: URL
        do {
            downloadURL = try JMAPURLValidator.expandURITemplate(
                session.downloadUrl,
                parameters: [
                    "accountId": accountId,
                    "blobId": blobId,
                    "name": name,
                    "type": mimeType
                ]
            )
        } catch {
            throw JMAPError.invalidDownloadURL
        }
        let token = try await tokenProvider.bearerToken()
        let request = JMAPHTTPRequest(
            url: downloadURL,
            method: "GET",
            headers: [
                "Authorization": "Bearer \(token)",
                "Accept": "*/*"
            ]
        )
        let response = try await transport.send(request)
        try JMAPSessionClient.validateHTTPStatus(response)
        return response.body
    }

    // MARK: - EventSource

    /// Opens an RFC 8620 §7.3 `EventSource` SSE stream for live `StateChange` notifications.
    public func openEventSource(
        session: JMAPSession,
        types: String = "Email,Mailbox",
        closeAfter: String = "no",
        ping: Int = 30
    ) async throws -> AsyncThrowingStream<JMAPEventSourceEvent, Error> {
        guard let template = session.eventSourceUrl, !template.isEmpty else {
            throw JMAPError.invalidResponse
        }
        let eventURL = try JMAPURLValidator.expandURITemplate(
            template,
            parameters: [
                "types": types,
                "closeafter": closeAfter,
                "ping": String(ping)
            ]
        )
        let token = try await tokenProvider.bearerToken()
        let request = JMAPHTTPRequest(
            url: eventURL,
            method: "GET",
            headers: [
                "Authorization": "Bearer \(token)",
                "Accept": "text/event-stream",
                "Cache-Control": "no-cache"
            ],
            allowCrossOriginRedirects: false
        )
        return try await transport.openEventStream(request)
    }

    // MARK: - Helpers

    /// Returns the first typed error inside a `*/set` response, or `nil` when all operations succeeded.
    public static func firstSetError(in response: JMAPSetResponse) -> JMAPError? {
        if let failure = response.notCreated?.values.first {
            return .methodError(type: failure.type, description: failure.description)
        }
        if let failure = response.notUpdated?.values.first {
            if failure.type == "notFound" {
                return .notFound(id: response.notUpdated?.keys.first ?? "")
            }
            return .methodError(type: failure.type, description: failure.description)
        }
        if let failure = response.notDestroyed?.values.first {
            if failure.type == "notFound" {
                return .notFound(id: response.notDestroyed?.keys.first ?? "")
            }
            return .methodError(type: failure.type, description: failure.description)
        }
        return nil
    }

    /// Once a submission is dispatched, only an explicit rejection or a failure to reach the server
    /// proves that nothing was delivered.
    private static func submissionFailure(for error: any Error) -> JMAPError {
        switch error as? JMAPError {
        case nil, .responseLost, .serverError, .invalidResponse, .methodError(type: "serverPartialFail", _):
            .deliveryOutcomeUnknown
        case let known?:
            known
        }
    }

    private func validateSetResponse(_ response: JMAPSetResponse) throws {
        if let error = Self.firstSetError(in: response) {
            throw error
        }
    }
}
