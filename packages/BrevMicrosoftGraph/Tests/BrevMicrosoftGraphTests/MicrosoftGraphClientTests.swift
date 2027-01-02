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

private actor MockGraphTransport: MicrosoftGraphHTTPTransport {
    private(set) var recordedRequests: [MicrosoftGraphHTTPRequest] = []
    private var handler: @Sendable (MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse

    init(handler: @escaping @Sendable (MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse {
        recordedRequests.append(request)
        return try await handler(request)
    }
}

private actor SequenceTokenProvider: MicrosoftGraphAccessTokenProvider {
    private var tokens: [String]
    private(set) var forceRefreshCalls = 0

    init(tokens: [String]) {
        self.tokens = tokens
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        if forceRefresh {
            forceRefreshCalls += 1
            if tokens.count > 1 {
                tokens.removeFirst()
            }
        }
        guard let current = tokens.first else {
            throw MicrosoftGraphError.missingAccessToken
        }
        return current
    }
}

private actor RecordedSleeps {
    private(set) var delays: [TimeInterval] = []

    func record(_ delay: TimeInterval) {
        delays.append(delay)
    }
}

@Suite("MicrosoftGraphClient")
struct MicrosoftGraphClientTests {
    private static func jsonResponse(
        _ json: String,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        url: URL = MicrosoftGraphURLValidator.defaultBaseURL
    ) -> MicrosoftGraphHTTPResponse {
        MicrosoftGraphHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: Data(json.utf8),
            finalURL: url
        )
    }

    // MARK: Security & redirect validation

    @Test("rejects non-HTTPS URLs, embedded credentials, and cross-origin pagination links")
    func enforcesStrictHTTPSAndOriginValidation() throws {
        #expect(throws: MicrosoftGraphError.self) {
            _ = try MicrosoftGraphURLValidator.validateHTTPSURL(URL(string: "http://graph.microsoft.com/v1.0/me")!)
        }
        #expect(throws: MicrosoftGraphError.self) {
            _ = try MicrosoftGraphURLValidator.validateHTTPSURL(
                URL(string: "https://user:secret@graph.microsoft.com/v1.0/me")!
            )
        }
        #expect(throws: MicrosoftGraphError.untrustedRedirect) {
            _ = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                "https://evil.example.com/v1.0/me/messages?$skiptoken=abc"
            )
        }
        #expect(throws: MicrosoftGraphError.self) {
            _ = try MicrosoftGraphClient(
                baseURL: URL(string: "http://graph.microsoft.com/v1.0")!,
                transport: MockGraphTransport { _ in Self.jsonResponse("{}") },
                tokenProvider: SequenceTokenProvider(tokens: ["tok"])
            )
        }
    }

    @Test("redirect policy strips Authorization and Cookie cross-origin and rejects insecure or excessive hops")
    func redirectPolicyEnforcesSecurity() throws {
        var original = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me")!)
        original.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        original.setValue("session=xyz", forHTTPHeaderField: "Cookie")

        var crossOrigin = URLRequest(url: URL(string: "https://cdn.example.net/file")!)
        crossOrigin.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        crossOrigin.setValue("session=xyz", forHTTPHeaderField: "Cookie")

        // Disallowed by default for credentialed Graph calls.
        #expect(throws: MicrosoftGraphError.untrustedRedirect) {
            _ = try MicrosoftGraphRedirectPolicy.evaluateRedirect(
                from: original,
                to: crossOrigin,
                redirectCount: 0,
                allowCrossOrigin: false
            )
        }

        // When cross-origin redirects are allowed, Authorization and Cookie MUST be stripped.
        let sanitized = try MicrosoftGraphRedirectPolicy.evaluateRedirect(
            from: original,
            to: crossOrigin,
            redirectCount: 0,
            allowCrossOrigin: true
        )
        #expect(sanitized.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitized.value(forHTTPHeaderField: "Cookie") == nil)

        // Plain HTTP redirect is rejected.
        let insecure = URLRequest(url: URL(string: "http://graph.microsoft.com/v1.0/me")!)
        #expect(throws: MicrosoftGraphError.insecureRedirect) {
            _ = try MicrosoftGraphRedirectPolicy.evaluateRedirect(
                from: original,
                to: insecure,
                redirectCount: 0,
                allowCrossOrigin: true
            )
        }

        // Redirect hop limit is enforced.
        #expect(throws: MicrosoftGraphError.tooManyRedirects) {
            _ = try MicrosoftGraphRedirectPolicy.evaluateRedirect(
                from: original,
                to: original,
                redirectCount: MicrosoftGraphRedirectPolicy.maxRedirects,
                allowCrossOrigin: true
            )
        }
    }

    // MARK: 401 refresh retry & 429 Retry-After

    @Test("automatically refreshes bearer token once on HTTP 401 and retries")
    func refreshesOnceOn401() async throws {
        let tokenProvider = SequenceTokenProvider(tokens: ["expired-tok", "fresh-tok"])
        let transport = MockGraphTransport { request in
            if request.headers["Authorization"] == "Bearer expired-tok" {
                return Self.jsonResponse(
                    #"{"error":{"code":"InvalidAuthenticationToken","message":"Expired"}}"#,
                    statusCode: 401,
                    url: request.url
                )
            }
            return Self.jsonResponse(
                #"{"id":"u1","displayName":"Ada","mail":"ada@contoso.com"}"#,
                statusCode: 200,
                url: request.url
            )
        }

        let client = try MicrosoftGraphClient(transport: transport, tokenProvider: tokenProvider)
        let profile = try await client.fetchProfile(scope: .me)
        #expect(profile.effectiveEmail == "ada@contoso.com")
        #expect(await tokenProvider.forceRefreshCalls == 1)
        let requests = await transport.recordedRequests
        #expect(requests.count == 2)
        #expect(requests[0].headers["Authorization"] == "Bearer expired-tok")
        #expect(requests[1].headers["Authorization"] == "Bearer fresh-tok")
    }

    @Test("honors bounded 429 Retry-After header and retries")
    func boundedRateLimitRetry() async throws {
        let sleeps = RecordedSleeps()
        let attemptBox = ActorCounter()
        let transport = MockGraphTransport { request in
            let attempt = await attemptBox.next()
            if attempt == 1 {
                return Self.jsonResponse(
                    #"{"error":{"code":"ApplicationThrottled","message":"Slow down"}}"#,
                    statusCode: 429,
                    headers: ["Retry-After": "45"],
                    url: request.url
                )
            }
            return Self.jsonResponse(
                #"{"id":"u1","displayName":"Ada","mail":"ada@contoso.com"}"#,
                statusCode: 200,
                url: request.url
            )
        }

        let client = try MicrosoftGraphClient(
            transport: transport,
            tokenProvider: SequenceTokenProvider(tokens: ["tok"]),
            maxRateLimitRetries: 2,
            maxRetryAfterSeconds: 5,
            sleep: { delay in await sleeps.record(delay) }
        )
        let profile = try await client.fetchProfile(scope: .me)
        #expect(profile.id == "u1")
        // Retry-After 45s was clamped to maxRetryAfterSeconds = 5s.
        #expect(await sleeps.delays == [5])
    }

    // MARK: Send delivery outcome

    @Test(
        "a send that fails before dispatch stays a retryable network error",
        arguments: [URLError.Code.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost]
    )
    func preDispatchSendFailureIsRetryable(code: URLError.Code) async throws {
        let (client, transport) = try Self.makeClient { _ in throw URLError(code) }
        await #expect(throws: MicrosoftGraphError.networkFailure) { try await client.sendMail(Self.sendRequest) }
        await #expect(throws: MicrosoftGraphError.networkFailure) { try await client.sendDraft(id: "draft-1") }
        #expect(await transport.recordedRequests.count == 2)
    }

    @Test(
        "a send that loses its response after dispatch has an unknown outcome and is posted once",
        arguments: [URLError.Code.timedOut, .networkConnectionLost, .badServerResponse, .cannotParseResponse, .cancelled]
    )
    func postDispatchSendFailureIsUnknown(code: URLError.Code) async throws {
        let (client, transport) = try Self.makeClient { _ in throw URLError(code) }
        await #expect(throws: MicrosoftGraphError.deliveryOutcomeUnknown) { try await client.sendMail(Self.sendRequest) }
        await #expect(throws: MicrosoftGraphError.deliveryOutcomeUnknown) { try await client.sendDraft(id: "draft-1") }
        #expect(await transport.recordedRequests.count == 2)
        // Requests that do not send mail keep their ordinary network error.
        await #expect(throws: MicrosoftGraphError.networkFailure) { try await client.fetchProfile() }
    }

    @Test("a 5xx or unusable send response is unknown, while a rejection is final")
    func sendResponseClassification() async throws {
        for status in [500, 502, 503, 504] {
            let (client, transport) = try Self.makeClient { request in
                Self.jsonResponse("<html>Bad gateway</html>", statusCode: status, url: request.url)
            }
            await #expect(throws: MicrosoftGraphError.deliveryOutcomeUnknown) { try await client.sendMail(Self.sendRequest) }
            #expect(await transport.recordedRequests.count == 1)
        }
        let (unusable, _) = try Self.makeClient { _ in throw MicrosoftGraphError.invalidResponse }
        await #expect(throws: MicrosoftGraphError.deliveryOutcomeUnknown) { try await unusable.sendMail(Self.sendRequest) }
        let (rejected, _) = try Self.makeClient { request in
            Self.jsonResponse(#"{"error":{"code":"ErrorInvalidRecipients"}}"#, statusCode: 400, url: request.url)
        }
        await #expect(throws: MicrosoftGraphError.httpError(statusCode: 400, code: "ErrorInvalidRecipients", message: nil)) {
            try await rejected.sendMail(Self.sendRequest)
        }
    }

    @Test("the URLSession transport keeps the failure phase a send needs")
    func urlSessionTransportKeepsFailurePhase() async throws {
        for (stub, expected) in [
            (TimedOutURLProtocol.self as AnyClass, MicrosoftGraphError.deliveryOutcomeUnknown),
            (OfflineURLProtocol.self as AnyClass, MicrosoftGraphError.networkFailure),
            (OfflineAfterSendingURLProtocol.self as AnyClass, MicrosoftGraphError.deliveryOutcomeUnknown)
        ] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [stub]
            let client = try MicrosoftGraphClient(
                transport: URLSessionMicrosoftGraphHTTPTransport(configuration: configuration),
                tokenProvider: SequenceTokenProvider(tokens: ["tok"])
            )
            await #expect(throws: expected) { try await client.sendMail(Self.sendRequest) }
        }
    }

    // MARK: Well-known folders

    @Test("resolves a well-known folder by name and reports a missing or forbidden one as absent")
    func wellKnownFolderLookup() async throws {
        let (client, transport) = try Self.makeClient { request in
            switch request.url.lastPathComponent {
            case "deleteditems":
                return Self.jsonResponse(#"{"id":"AAMkAG-trash"}"#, url: request.url)
            case "junkemail":
                return Self.jsonResponse(#"{"error":{"code":"ErrorAccessDenied"}}"#, statusCode: 403, url: request.url)
            default:
                return Self.jsonResponse(#"{"error":{"code":"ErrorFolderNotFound"}}"#, statusCode: 404, url: request.url)
            }
        }
        #expect(try await client.wellKnownFolderID("deleteditems", scope: .me) == "AAMkAG-trash")
        #expect(try await client.wellKnownFolderID("junkemail", scope: .me) == nil)
        #expect(try await client.wellKnownFolderID("archive", scope: .shared(email: "desk@contoso.com")) == nil)
        #expect(await transport.recordedRequests.map(\.url.path) == [
            "/v1.0/me/mailFolders/deleteditems",
            "/v1.0/me/mailFolders/junkemail",
            "/v1.0/users/desk@contoso.com/mailFolders/archive"
        ])
    }

    private static let sendRequest = MicrosoftGraphSendMailRequest(
        message: MicrosoftGraphDraftPayload(
            subject: "Offer",
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>Hi</p>"),
            toRecipients: [MicrosoftGraphRecipient(correspondent: Correspondent(email: "bob@contoso.com"))]
        )
    )

    private static func makeClient(
        handler: @escaping @Sendable (MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse
    ) throws -> (MicrosoftGraphClient, MockGraphTransport) {
        let transport = MockGraphTransport(handler: handler)
        let client = try MicrosoftGraphClient(
            transport: transport,
            tokenProvider: SequenceTokenProvider(tokens: ["tok"]),
            sleep: { _ in }
        )
        return (client, transport)
    }

    // MARK: Pagination, delta sync, MIME $value, attachments, categories, drafts/send, search, shared mailboxes

    @Test("follows @odata.nextLink across pages for folder and message delta sync and handles 410 expiration")
    func paginationAndDeltaSync() async throws {
        let transport = MockGraphTransport { request in
            let url = request.url.absoluteString
            if url.contains("expired-delta") {
                return Self.jsonResponse(
                    #"{"error":{"code":"SyncStateNotFound","message":"Expired"}}"#,
                    statusCode: 410,
                    url: request.url
                )
            }
            if url.contains("mailFolders/delta") && !url.contains("page=2") {
                return Self.jsonResponse(
                    """
                    {
                      "value": [{"id":"inbox","displayName":"Inbox","unreadItemCount":2,"totalItemCount":10}],
                      "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/mailFolders/delta?page=2"
                    }
                    """,
                    url: request.url
                )
            }
            if url.contains("mailFolders/delta?page=2") {
                return Self.jsonResponse(
                    """
                    {
                      "value": [{"id":"old-folder","@removed":{"reason":"deleted"}}],
                      "@odata.deltaLink": "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=f-final"
                    }
                    """,
                    url: request.url
                )
            }
            if url.contains("messages/delta") {
                return Self.jsonResponse(
                    """
                    {
                      "value": [
                        {"id":"m1","conversationId":"c1","parentFolderId":"inbox","subject":"Hello","receivedDateTime":"2026-12-01T10:00:00Z","isRead":false},
                        {"id":"m-gone","@removed":{"reason":"deleted"}}
                      ],
                      "@odata.deltaLink": "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=m-final"
                    }
                    """,
                    url: request.url
                )
            }
            return Self.jsonResponse(#"{"value":[]}"#, url: request.url)
        }

        let client = try MicrosoftGraphClient(
            transport: transport,
            tokenProvider: SequenceTokenProvider(tokens: ["tok"])
        )

        let folderDelta = try await client.deltaFolders(scope: .me)
        #expect(folderDelta.upserted.map(\.id) == ["inbox"])
        #expect(folderDelta.removedIDs == ["old-folder"])
        #expect(folderDelta.deltaLink == "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=f-final")

        let messageDelta = try await client.deltaMessages(folderID: "inbox", scope: .me)
        #expect(messageDelta.upserted.map(\.id) == ["m1"])
        #expect(messageDelta.removedIDs == ["m-gone"])
        #expect(messageDelta.deltaLink?.contains("$deltatoken=m-final") == true)

        await #expect(throws: MicrosoftGraphError.syncTokenExpired) {
            _ = try await client.deltaMessages(
                folderID: "inbox",
                scope: .me,
                deltaLink: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=expired-delta"
            )
        }
    }

    @Test("creates a reply draft from its parent in the right mailbox")
    func createReplyRequest() async throws {
        let (client, transport) = try Self.makeClient { request in
            Self.jsonResponse(#"{"id":"reply-1","isDraft":true}"#, statusCode: 201, url: request.url)
        }
        #expect(try await client.createReply(messageID: "AAMk/1=").id == "reply-1")
        _ = try await client.createReply(messageID: "m1", scope: .shared(email: "team@contoso.com"))
        let requests = await transport.recordedRequests
        #expect(requests.map(\.method) == ["POST", "POST"])
        #expect(requests.map(\.url.absoluteString) == [
            "https://graph.microsoft.com/v1.0/me/messages/AAMk%2F1%3D/createReply",
            "https://graph.microsoft.com/v1.0/users/team%40contoso.com/messages/m1/createReply"
        ])
    }

    @Test("a folder longer than one run stops at the page cap and hands back where to continue")
    func messageDeltaReportsUnfinishedRun() async throws {
        let base = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta"
        let (client, transport) = try Self.makeClient { request in
            let page = request.url.query.flatMap { query in
                query.hasPrefix("page=") ? Int(query.dropFirst("page=".count)) : nil
            } ?? 1
            let link = page < 120
                ? #""@odata.nextLink":"\#(base)?page=\#(page + 1)""#
                : #""@odata.deltaLink":"\#(base)?$deltatoken=done""#
            return Self.jsonResponse(#"{"value":[{"id":"m\#(page)"}],\#(link)}"#, url: request.url)
        }
        let first = try await client.deltaMessages(folderID: "inbox", scope: .me)
        #expect(await transport.recordedRequests.count == 100)
        #expect(first.upserted.count == 100)
        #expect(!first.isComplete)
        #expect(first.nextLink == "\(base)?page=101")
        #expect(first.deltaLink == nil)

        let second = try await client.deltaMessages(folderID: "inbox", scope: .me, deltaLink: first.nextLink)
        #expect(second.upserted.first?.id == "m101")
        #expect(second.upserted.count == 20)
        #expect(second.isComplete)
        #expect(second.deltaLink == "\(base)?$deltatoken=done")
    }

    @Test(
        "downloads raw MIME via $value, manages attachments, Exchange categories, drafts/send, search, and shared mailbox paths"
    )
    func fullEndpointCoverageAndSharedMailboxRouting() async throws {
        let rawMIME = "From: a@contoso.com\r\nSubject: Raw\r\n\r\nRaw body"
        let base64PDF = Data("PDF-BYTES".utf8).base64EncodedString()

        let transport = MockGraphTransport { request in
            let path = request.url.path
            if path.hasSuffix("/$value") {
                return MicrosoftGraphHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "text/plain"],
                    body: Data(rawMIME.utf8),
                    finalURL: request.url
                )
            }
            if path.hasSuffix("/attachments"), request.method == "GET" {
                return Self.jsonResponse(
                    """
                    {
                      "value": [
                        {
                          "@odata.type": "#microsoft.graph.fileAttachment",
                          "id": "att-1",
                          "name": "doc.pdf",
                          "contentType": "application/pdf",
                          "size": 9,
                          "isInline": false,
                          "contentBytes": "\(base64PDF)"
                        }
                      ]
                    }
                    """,
                    url: request.url
                )
            }
            if path.hasSuffix("/outlook/masterCategories"), request.method == "POST" {
                return Self.jsonResponse(
                    #"{"id":"cat-9","displayName":"VIP","color":"preset0"}"#,
                    statusCode: 201,
                    url: request.url
                )
            }
            if path.hasSuffix("/messages"), request.method == "POST" {
                return Self.jsonResponse(
                    #"{"id":"draft-1","subject":"Draft","parentFolderId":"drafts","isDraft":true}"#,
                    statusCode: 201,
                    url: request.url
                )
            }
            if path.hasSuffix("/send") || path.hasSuffix("/sendMail") {
                return MicrosoftGraphHTTPResponse(statusCode: 202, body: Data(), finalURL: request.url)
            }
            if request.url.query?.contains("$search") == true {
                return Self.jsonResponse(
                    #"{"value":[{"id":"hit-1","subject":"Budget","parentFolderId":"inbox","receivedDateTime":"2026-12-01T12:00:00Z"}]}"#,
                    url: request.url
                )
            }
            return Self.jsonResponse(#"{"value":[]}"#, url: request.url)
        }

        let client = try MicrosoftGraphClient(
            transport: transport,
            tokenProvider: SequenceTokenProvider(tokens: ["tok"])
        )
        let sharedScope = try MicrosoftGraphMailboxScope.validatedShared(email: "team+ops@contoso.com")

        let mime = try await client.fetchRawMIME(messageID: "m1", scope: sharedScope)
        #expect(String(data: mime, encoding: .utf8) == rawMIME)

        let attachments = try await client.listAttachments(messageID: "m1", scope: sharedScope)
        #expect(attachments.first?.decodedBytes == Data("PDF-BYTES".utf8))

        let category = try await client.createCategory(displayName: "VIP", colorPreset: "preset0", scope: .me)
        #expect(category.id == "cat-9")

        let draft = try await client.createDraft(
            MicrosoftGraphDraftPayload(
                subject: "Draft",
                body: MicrosoftGraphItemBody(contentType: "html", content: "<p>Hi</p>"),
                toRecipients: [MicrosoftGraphRecipient(correspondent: Correspondent(email: "bob@contoso.com"))]
            ),
            scope: sharedScope
        )
        #expect(draft.id == "draft-1")
        try await client.sendDraft(id: draft.id, scope: sharedScope)

        let hits = try await client.findMessages(.search("budget"), folderID: nil, scope: sharedScope)
        #expect(hits.messages.map(\.id) == ["hit-1"])

        let requests = await transport.recordedRequests
        // Shared mailbox requests MUST route to /v1.0/users/<percent-encoded>/...
        #expect(requests[0].url.absoluteString.contains("/v1.0/users/team%2Bops%40contoso.com/messages/m1/$value"))
        // Search request MUST send ConsistencyLevel: eventual header.
        let searchRequest = try #require(requests.last)
        #expect(searchRequest.headers["ConsistencyLevel"] == "eventual")
        #expect(searchRequest.url.absoluteString.contains("/v1.0/users/team%2Bops%40contoso.com/messages"))
    }
}

private actor ActorCounter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

/// Fails every request with one `URLError`, without touching the network.
private class FailingURLProtocol: URLProtocol {
    class var failureCode: URLError.Code { .unknown }
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(Self.failureCode)) }
    override func stopLoading() {}
}

private final class TimedOutURLProtocol: FailingURLProtocol {
    override class var failureCode: URLError.Code { .timedOut }
}

private class OfflineURLProtocol: FailingURLProtocol {
    override class var failureCode: URLError.Code { .notConnectedToInternet }
}

/// Reports the whole body as sent before the connection goes away.
private final class OfflineAfterSendingURLProtocol: OfflineURLProtocol {
    override func startLoading() {
        if let task {
            task.delegate?.urlSession?(
                .shared, task: task, didSendBodyData: 9, totalBytesSent: 9, totalBytesExpectedToSend: 9
            )
        }
        super.startLoading()
    }
}
