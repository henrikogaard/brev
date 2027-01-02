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

// MARK: - HTTP transport primitives

/// Value-type HTTP request passed through `MicrosoftGraphHTTPTransport`.
public struct MicrosoftGraphHTTPRequest: Sendable, Equatable {
    /// Strict HTTPS target URL.
    public let url: URL
    /// HTTP verb (`GET`, `POST`, `PATCH`, `DELETE`).
    public let method: String
    /// HTTP request headers.
    public let headers: [String: String]
    /// Optional HTTP request body bytes.
    public let body: Data?
    /// Whether cross-origin redirects are permitted (with credentials stripped).
    /// Defaults to `false` for credentialed Microsoft Graph API calls.
    public let allowCrossOriginRedirects: Bool

    /// Creates a Microsoft Graph HTTP request descriptor.
    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        allowCrossOriginRedirects: Bool = false
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.allowCrossOriginRedirects = allowCrossOriginRedirects
    }
}

/// Value-type HTTP response returned by `MicrosoftGraphHTTPTransport`.
public struct MicrosoftGraphHTTPResponse: Sendable, Equatable {
    /// HTTP status code.
    public let statusCode: Int
    /// Case-preserving HTTP response headers.
    public let headers: [String: String]
    /// Raw response body bytes.
    public let body: Data
    /// Final resolved URL after any safe redirects.
    public let finalURL: URL

    /// Creates a Microsoft Graph HTTP response value.
    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data,
        finalURL: URL
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.finalURL = finalURL
    }

    /// Reads a response header case-insensitively.
    public func headerValue(for name: String) -> String? {
        headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    }

    /// Parses a `Retry-After` header value in seconds (integer seconds or HTTP-date).
    public func retryAfterSeconds(now: Date = Date()) -> TimeInterval? {
        guard let raw = headerValue(for: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }
}

/// Injectable HTTPS transport seam for `MicrosoftGraphClient`.
public protocol MicrosoftGraphHTTPTransport: Sendable {
    /// Executes a single HTTPS request and returns its status, headers, and body.
    ///
    /// Connection failures are thrown as a `URLError`. When the whole request had left, it says that the
    /// connection was lost, so the client can tell whether a send failed before or after dispatch.
    func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse
}

/// Supplies and refreshes OAuth bearer tokens for one Microsoft Graph account.
public protocol MicrosoftGraphAccessTokenProvider: Sendable {
    /// Returns a current access token; when `forceRefresh` is `true`, refreshes via the token endpoint.
    func accessToken(forceRefresh: Bool) async throws -> String
}

// MARK: - URL & redirect security

/// Strict HTTPS, origin, credential, and path-segment validator for Microsoft Graph v1.0 requests.
public enum MicrosoftGraphURLValidator {
    /// Canonical Microsoft Graph v1.0 base URL.
    public static let defaultBaseURL: URL = {
        guard let url = URL(string: "https://graph.microsoft.com/v1.0") else {
            preconditionFailure("Static Microsoft Graph base URL must remain valid")
        }
        return url
    }()

    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Validates that `url` uses strict `https://`, has a non-empty host, and carries no embedded user/password.
    public static func validateHTTPSURL(_ url: URL) throws -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw MicrosoftGraphError.invalidURL("malformed URL")
        }
        guard components.scheme?.lowercased() == "https" else {
            throw MicrosoftGraphError.invalidURL("URL must use https://")
        }
        guard let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            throw MicrosoftGraphError.invalidURL("URL must include a host")
        }
        guard components.user == nil, components.password == nil else {
            throw MicrosoftGraphError.invalidURL("URL must not embed credentials")
        }
        return url
    }

    /// Validates a pagination/delta URL (`@odata.nextLink` / `@odata.deltaLink`), requiring strict HTTPS
    /// and the exact same `(scheme, host, port)` origin as the configured Graph API endpoint.
    public static func validateGraphEndpointURL(
        _ rawURL: String,
        expectedOriginURL: URL = defaultBaseURL
    ) throws -> URL {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw MicrosoftGraphError.invalidURL("malformed Graph link")
        }
        let validated = try validateHTTPSURL(url)
        guard isSameOrigin(validated, expectedOriginURL) else {
            throw MicrosoftGraphError.untrustedRedirect
        }
        return validated
    }

    /// Canonical `(scheme, lowercased host, effective port)` origin string for redirect comparison.
    public static func origin(for url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let defaultPort = (scheme == "https") ? 443 : (scheme == "http" ? 80 : nil)
        let effectivePort = url.port ?? defaultPort
        if let effectivePort {
            return "\(scheme)://\(host):\(effectivePort)"
        }
        return "\(scheme)://\(host)"
    }

    /// Returns whether two URLs share the exact same scheme, lowercased host, and effective port.
    public static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        origin(for: lhs) == origin(for: rhs)
    }

    /// Percent-encodes one URI path segment using RFC 3986 unreserved characters only.
    public static func percentEncodePathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? value
    }
}

/// Evaluates HTTP redirects for Microsoft Graph requests: enforces HTTPS, rejects embedded credentials,
/// caps hops, and strips `Authorization` and `Cookie` headers on any cross-origin redirect.
public enum MicrosoftGraphRedirectPolicy {
    /// Maximum allowed redirect hops for a single Graph request.
    public static let maxRedirects = 5

    /// Validates and sanitizes a redirected `URLRequest`.
    ///
    /// - Parameters:
    ///   - originalRequest: The request prior to redirection.
    ///   - proposedRequest: The system-proposed redirected request.
    ///   - redirectCount: Number of redirects already followed for this task.
    ///   - allowCrossOrigin: When `false`, cross-origin redirects throw `MicrosoftGraphError.untrustedRedirect`.
    public static func evaluateRedirect(
        from originalRequest: URLRequest,
        to proposedRequest: URLRequest,
        redirectCount: Int,
        allowCrossOrigin: Bool = false
    ) throws -> URLRequest {
        guard redirectCount < maxRedirects else {
            throw MicrosoftGraphError.tooManyRedirects
        }
        guard let targetURL = proposedRequest.url else {
            throw MicrosoftGraphError.insecureRedirect
        }
        do {
            _ = try MicrosoftGraphURLValidator.validateHTTPSURL(targetURL)
        } catch {
            throw MicrosoftGraphError.insecureRedirect
        }
        var sanitized = proposedRequest
        if let originalURL = originalRequest.url,
           !MicrosoftGraphURLValidator.isSameOrigin(originalURL, targetURL) {
            guard allowCrossOrigin else {
                throw MicrosoftGraphError.untrustedRedirect
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        return sanitized
    }
}

/// Production `URLSession`-backed `MicrosoftGraphHTTPTransport` enforcing strict HTTPS and safe redirects.
public final class URLSessionMicrosoftGraphHTTPTransport: NSObject, MicrosoftGraphHTTPTransport, @unchecked Sendable {
    /// Shared production transport instance.
    public static let shared = URLSessionMicrosoftGraphHTTPTransport()

    private let lock = NSLock()
    private var redirectCounts: [Int: Int] = [:]
    private var redirectErrors: [Int: MicrosoftGraphError] = [:]
    private var session: URLSession!
    private var strictOriginSession: URLSession!

    /// Creates a transport with dedicated ephemeral `URLSession`s (cookies disabled).
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        super.init()
        let copy = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        copy.httpShouldSetCookies = false
        copy.httpCookieAcceptPolicy = .never
        copy.timeoutIntervalForRequest = 30
        copy.timeoutIntervalForResource = 120
        let strictCopy = copy.copy() as? URLSessionConfiguration ?? .ephemeral
        session = URLSession(configuration: copy, delegate: self, delegateQueue: nil)
        strictOriginSession = URLSession(configuration: strictCopy, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.invalidateAndCancel()
        strictOriginSession?.invalidateAndCancel()
    }

    /// Executes a single HTTPS request with strict URL validation and redirect enforcement.
    public func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse {
        let validatedURL = try MicrosoftGraphURLValidator.validateHTTPSURL(request.url)
        var urlRequest = URLRequest(url: validatedURL)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }

        let targetSession: URLSession = request.allowCrossOriginRedirects ? session : strictOriginSession
        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await targetSession.dataReportingLostAnswer(for: urlRequest)
        } catch {
            if let captured = takeLastRedirectError() {
                throw captured
            }
            throw error
        }

        if let captured = takeLastRedirectError() {
            throw captured
        }
        guard let http = rawResponse as? HTTPURLResponse,
              let finalURL = http.url
        else {
            throw MicrosoftGraphError.invalidResponse
        }
        _ = try MicrosoftGraphURLValidator.validateHTTPSURL(finalURL)
        if !request.allowCrossOriginRedirects,
           !MicrosoftGraphURLValidator.isSameOrigin(validatedURL, finalURL) {
            throw MicrosoftGraphError.untrustedRedirect
        }

        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return MicrosoftGraphHTTPResponse(
            statusCode: http.statusCode,
            headers: headers,
            body: data,
            finalURL: finalURL
        )
    }

    private func takeLastRedirectError() -> MicrosoftGraphError? {
        lock.withLock {
            guard let firstKey = redirectErrors.keys.first else { return nil }
            return redirectErrors.removeValue(forKey: firstKey)
        }
    }
}

extension URLSessionMicrosoftGraphHTTPTransport: URLSessionTaskDelegate {
    public func urlSession(
        _ urlSession: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let taskID = task.taskIdentifier
        let currentCount = lock.withLock { redirectCounts[taskID] ?? 0 }
        let allowCrossOrigin = (urlSession !== strictOriginSession)
        do {
            let sourceRequest = task.currentRequest ?? task.originalRequest ?? request
            let nextRequest = try MicrosoftGraphRedirectPolicy.evaluateRedirect(
                from: sourceRequest,
                to: request,
                redirectCount: currentCount,
                allowCrossOrigin: allowCrossOrigin
            )
            lock.withLock {
                redirectCounts[taskID] = currentCount + 1
            }
            completionHandler(nextRequest)
        } catch let error as MicrosoftGraphError {
            lock.withLock {
                redirectErrors[taskID] = error
            }
            completionHandler(nil)
            task.cancel()
        } catch {
            lock.withLock {
                redirectErrors[taskID] = .insecureRedirect
            }
            completionHandler(nil)
            task.cancel()
        }
    }

    public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError _: Error?) {
        let taskID = task.taskIdentifier
        lock.withLock {
            _ = redirectCounts.removeValue(forKey: taskID)
        }
    }
}

// MARK: - Client protocol

/// Typed Microsoft Graph v1.0 mail client interface for production and mocked tests.
public protocol MicrosoftGraphClientProtocol: Sendable {
    /// Fetches profile metadata for the target mailbox scope (`/me` or `/users/{mailbox}`).
    func fetchProfile(scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphUserProfile

    /// Lists all mail folders for `scope`, following `@odata.nextLink` pages.
    func listFolders(scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphMailFolder]

    /// Synchronizes mail folders incrementally via `mailFolders/delta` or a persisted `@odata.deltaLink`.
    func deltaFolders(
        scope: MicrosoftGraphMailboxScope,
        deltaLink: String?
    ) async throws -> MicrosoftGraphFolderDeltaResult

    /// Resolves a well-known folder name (`deleteditems`, `inbox`, ...) to its folder ID in any mailbox language.
    /// Returns `nil` when the mailbox has no such folder or the user cannot open it.
    func wellKnownFolderID(_ name: String, scope: MicrosoftGraphMailboxScope) async throws -> String?

    /// Creates a top-level or nested child mail folder.
    func createFolder(
        name: String,
        parentID: String?,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMailFolder

    /// Renames an existing mail folder.
    func renameFolder(
        id: String,
        name: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMailFolder

    /// Deletes a mail folder.
    func deleteFolder(id: String, scope: MicrosoftGraphMailboxScope) async throws

    /// Lists one page of message headers in `folderID`, ordered newest-first.
    func listMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope,
        pageSize: Int,
        nextLink: String?
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?)

    /// Synchronizes messages in `folderID` via `messages/delta` or a persisted `@odata.deltaLink`.
    func deltaMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope,
        deltaLink: String?,
        pageSize: Int
    ) async throws -> MicrosoftGraphMessageDeltaResult

    /// Fetches a single message (optionally including full body and internet message headers).
    func fetchMessage(
        id: String,
        scope: MicrosoftGraphMailboxScope,
        includeBody: Bool
    ) async throws -> MicrosoftGraphMessage

    /// Downloads the original RFC 822 MIME source via `/messages/{id}/$value`.
    func fetchRawMIME(
        messageID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Data

    /// Lists all attachments on a message, following `@odata.nextLink` pagination.
    func listAttachments(
        messageID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> [MicrosoftGraphAttachment]

    /// Fetches one attachment (including `contentBytes` for file attachments).
    func fetchAttachment(
        messageID: String,
        attachmentID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphAttachment

    /// Applies a partial `PATCH` update to a message (read, flag, categories, or draft content).
    @discardableResult
    func updateMessage(
        id: String,
        patch: MicrosoftGraphMessagePatch,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage

    /// Moves a message to `destinationFolderID` and returns the moved message (carrying its new Exchange ID).
    func moveMessage(
        id: String,
        destinationFolderID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage

    /// Copies a message to `destinationFolderID` and returns the copied message.
    func copyMessage(
        id: String,
        destinationFolderID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage

    /// Permanently deletes a message.
    func deleteMessage(id: String, scope: MicrosoftGraphMailboxScope) async throws

    /// Applies one change to several messages and returns one outcome per message, in the order of `messageIDs`.
    /// A message that fails does not stop the others. The IDs must be unique.
    func changeMessages(
        _ messageIDs: [String],
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope
    ) async -> [MicrosoftGraphMessageChangeOutcome]

    /// Creates a draft message via `POST /messages`.
    func createDraft(
        _ payload: MicrosoftGraphDraftPayload,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage

    /// Creates a draft reply to an existing message via `POST /messages/{id}/createReply`.
    func createReply(messageID: String, scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage

    /// Updates an existing draft message via `PATCH /messages/{id}`.
    func updateDraft(
        id: String,
        payload: MicrosoftGraphDraftPayload,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage

    /// Uploads a file attachment to an existing draft message.
    func addAttachment(
        messageID: String,
        attachment: MicrosoftGraphFileAttachmentUpload,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphAttachment

    /// Removes an attachment from a draft message.
    func deleteAttachment(
        messageID: String,
        attachmentID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws

    /// Sends an existing draft via `POST /messages/{id}/send`.
    func sendDraft(id: String, scope: MicrosoftGraphMailboxScope) async throws

    /// Composes and sends a message directly via `POST /sendMail`.
    func sendMail(
        _ request: MicrosoftGraphSendMailRequest,
        scope: MicrosoftGraphMailboxScope
    ) async throws

    /// Returns one page of the messages that match `query`, or the page behind a validated `@odata.nextLink`.
    func findMessages(
        _ query: MicrosoftGraphMessageQuery,
        folderID: String?,
        scope: MicrosoftGraphMailboxScope,
        pageSize: Int,
        nextLink: String?
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?)

    /// Lists Exchange master categories (`GET /outlook/masterCategories`).
    func listCategories(scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphOutlookCategory]

    /// Creates an Exchange master category (`POST /outlook/masterCategories`).
    func createCategory(
        displayName: String,
        colorPreset: String?,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphOutlookCategory

    /// Updates an Exchange master category's color preset (`PATCH /outlook/masterCategories/{id}`).
    func updateCategory(
        id: String,
        colorPreset: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphOutlookCategory

    /// Deletes an Exchange master category (`DELETE /outlook/masterCategories/{id}`).
    func deleteCategory(id: String, scope: MicrosoftGraphMailboxScope) async throws
}

/// One change that `MicrosoftGraphClientProtocol.changeMessages` applies to every message it is given.
public enum MicrosoftGraphMessageChange: Sendable, Equatable {
    /// A partial `PATCH` update.
    case update(MicrosoftGraphMessagePatch)
    /// A move to the folder, which gives the message a new Exchange ID.
    case move(destinationFolderID: String)
    /// A copy to the folder.
    case copy(destinationFolderID: String)
    /// A permanent delete.
    case delete
}

/// The moved or copied message, `nil` after an update or a delete, or why the message was not changed.
public typealias MicrosoftGraphMessageChangeOutcome = Result<MicrosoftGraphMessage?, any Error>

public extension MicrosoftGraphClientProtocol {
    /// Provides one request per message for clients without batching.
    func changeMessages(
        _ messageIDs: [String],
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope
    ) async -> [MicrosoftGraphMessageChangeOutcome] {
        var outcomes: [MicrosoftGraphMessageChangeOutcome] = []
        for id in messageIDs {
            await outcomes.append(changeMessage(id, change, scope: scope))
        }
        return outcomes
    }

    /// Applies `change` to one message in a request of its own.
    internal func changeMessage(
        _ id: String,
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope
    ) async -> MicrosoftGraphMessageChangeOutcome {
        do {
            switch change {
            case .update(let patch):
                try await updateMessage(id: id, patch: patch, scope: scope)
                return .success(nil)
            case .move(let folderID):
                return try await .success(moveMessage(id: id, destinationFolderID: folderID, scope: scope))
            case .copy(let folderID):
                return try await .success(copyMessage(id: id, destinationFolderID: folderID, scope: scope))
            case .delete:
                try await deleteMessage(id: id, scope: scope)
                return .success(nil)
            }
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - Graph REST client

/// Strict-HTTPS Microsoft Graph v1.0 REST client with bearer refresh retry, bounded 429 backoff,
/// pagination, delta sync, Exchange categories, MIME `$value`, drafts/send, search, and shared-mailbox routing.
public final class MicrosoftGraphClient: MicrosoftGraphClientProtocol, Sendable {
    private static let messageHeaderSelectFields = [
        "id",
        "conversationId",
        "parentFolderId",
        "subject",
        "bodyPreview",
        "receivedDateTime",
        "sentDateTime",
        "createdDateTime",
        "lastModifiedDateTime",
        "isRead",
        "isDraft",
        "hasAttachments",
        "flag",
        "from",
        "sender",
        "replyTo",
        "toRecipients",
        "ccRecipients",
        "bccRecipients",
        "internetMessageId",
        "categories"
    ].joined(separator: ",")

    private static let messageBodySelectFields = messageHeaderSelectFields + ",body,internetMessageHeaders"
    private static let maxPaginationPages = 100
    /// The most requests Graph accepts in one JSON batch.
    static let maxBatchSize = 20

    private let baseURL: URL
    private let transport: any MicrosoftGraphHTTPTransport
    private let tokenProvider: any MicrosoftGraphAccessTokenProvider
    private let maxRateLimitRetries: Int
    private let maxRetryAfterSeconds: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// Creates a Microsoft Graph v1.0 client.
    ///
    /// - Parameters:
    ///   - baseURL: Graph API base URL (defaults to `https://graph.microsoft.com/v1.0`).
    ///   - transport: Injectable HTTPS transport (defaults to `URLSessionMicrosoftGraphHTTPTransport.shared`).
    ///   - tokenProvider: Bearer token supplier supporting forced refresh on HTTP 401.
    ///   - maxRateLimitRetries: Maximum retries on HTTP 429 responses (default 3).
    ///   - maxRetryAfterSeconds: Upper clamp on a single `Retry-After` sleep duration (default 15s).
    ///   - sleep: Async sleep seam injectable by unit tests.
    public init(
        baseURL: URL = MicrosoftGraphURLValidator.defaultBaseURL,
        transport: any MicrosoftGraphHTTPTransport = URLSessionMicrosoftGraphHTTPTransport.shared,
        tokenProvider: any MicrosoftGraphAccessTokenProvider,
        maxRateLimitRetries: Int = 3,
        maxRetryAfterSeconds: TimeInterval = 15,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            let nanoseconds = UInt64(min(seconds, 60) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    ) throws {
        self.baseURL = try MicrosoftGraphURLValidator.validateHTTPSURL(baseURL)
        self.transport = transport
        self.tokenProvider = tokenProvider
        self.maxRateLimitRetries = max(0, maxRateLimitRetries)
        self.maxRetryAfterSeconds = max(0, maxRetryAfterSeconds)
        self.sleep = sleep
    }

    // MARK: Profile

    /// Fetches profile metadata for the target mailbox scope (`/me` or `/users/{mailbox}`).
    public func fetchProfile(scope: MicrosoftGraphMailboxScope = .me) async throws -> MicrosoftGraphUserProfile {
        let path = try scopePathPrefix(for: scope)
        let url = try endpointURL(
            path: path,
            queryItems: [URLQueryItem(name: "$select", value: "id,displayName,mail,userPrincipalName")]
        )
        return try await sendJSON(url: url, method: "GET")
    }

    // MARK: Folders

    /// Lists all mail folders for `scope`, following `@odata.nextLink` pagination.
    public func listFolders(scope: MicrosoftGraphMailboxScope = .me) async throws -> [MicrosoftGraphMailFolder] {
        let prefix = try scopePathPrefix(for: scope)
        let initialURL = try endpointURL(
            path: "\(prefix)/mailFolders",
            queryItems: [
                URLQueryItem(name: "$top", value: "100"),
                URLQueryItem(name: "includeHiddenFolders", value: "false")
            ]
        )
        return try await collectAllPages(initialURL: initialURL)
    }

    /// Synchronizes mail folders via `mailFolders/delta` or a persisted `@odata.deltaLink`.
    public func deltaFolders(
        scope: MicrosoftGraphMailboxScope = .me,
        deltaLink: String? = nil
    ) async throws -> MicrosoftGraphFolderDeltaResult {
        let initialURL: URL
        if let deltaLink, !deltaLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            initialURL = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                deltaLink,
                expectedOriginURL: baseURL
            )
        } else {
            let prefix = try scopePathPrefix(for: scope)
            initialURL = try endpointURL(
                path: "\(prefix)/mailFolders/delta",
                queryItems: [URLQueryItem(name: "$top", value: "100")]
            )
        }

        var upserted: [MicrosoftGraphMailFolder] = []
        var removedIDs: [String] = []
        var nextURL: URL? = initialURL
        var finalDeltaLink: String?
        var pageCount = 0

        while let currentURL = nextURL, pageCount < Self.maxPaginationPages {
            pageCount += 1
            let page: MicrosoftGraphPagedResponse<MicrosoftGraphMailFolder> = try await sendJSON(
                url: currentURL,
                method: "GET"
            )
            for item in page.value {
                if item.removed != nil {
                    removedIDs.append(item.id)
                } else {
                    upserted.append(item)
                }
            }
            if let rawNext = page.nextLink, !rawNext.isEmpty {
                nextURL = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                    rawNext,
                    expectedOriginURL: baseURL
                )
            } else {
                nextURL = nil
                if let rawDelta = page.deltaLink, !rawDelta.isEmpty {
                    _ = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                        rawDelta,
                        expectedOriginURL: baseURL
                    )
                    finalDeltaLink = rawDelta
                }
            }
        }
        return MicrosoftGraphFolderDeltaResult(
            upserted: upserted,
            removedIDs: removedIDs,
            deltaLink: finalDeltaLink,
            nextLink: nextURL?.absoluteString
        )
    }

    /// Resolves a well-known folder name to its folder ID, or `nil` when it is missing or not accessible.
    ///
    /// Graph v1.0 returns display names in the mailbox language and no well-known name, so the name has
    /// to be resolved through the request path.
    public func wellKnownFolderID(
        _ name: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> String? {
        let prefix = try scopePathPrefix(for: scope)
        let encodedName = MicrosoftGraphURLValidator.percentEncodePathSegment(name)
        let url = try endpointURL(
            path: "\(prefix)/mailFolders/\(encodedName)",
            queryItems: [URLQueryItem(name: "$select", value: "id")]
        )
        do {
            let folder: MicrosoftGraphMailFolder = try await sendJSON(url: url, method: "GET")
            return folder.id
        } catch MicrosoftGraphError.notFound, MicrosoftGraphError.forbidden {
            return nil
        }
    }

    /// Creates a top-level or nested child mail folder.
    public func createFolder(
        name: String,
        parentID: String? = nil,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMailFolder {
        let prefix = try scopePathPrefix(for: scope)
        let path = if let parentID, !parentID.isEmpty {
            "\(prefix)/mailFolders/\(MicrosoftGraphURLValidator.percentEncodePathSegment(parentID))/childFolders"
        } else {
            "\(prefix)/mailFolders"
        }
        let url = try endpointURL(path: path)
        let body = try JSONEncoder().encode(MicrosoftGraphFolderWriteRequest(displayName: name))
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Renames an existing mail folder.
    public func renameFolder(
        id: String,
        name: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMailFolder {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/mailFolders/\(encodedID)")
        let body = try JSONEncoder().encode(MicrosoftGraphFolderWriteRequest(displayName: name))
        return try await sendJSON(url: url, method: "PATCH", body: body)
    }

    /// Deletes an existing mail folder.
    public func deleteFolder(
        id: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/mailFolders/\(encodedID)")
        _ = try await performAuthenticatedRequest(url: url, method: "DELETE")
    }

    // MARK: Messages

    /// Lists one page of messages in `folderID` ordered newest-first, or follows a validated `@odata.nextLink`.
    public func listMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope = .me,
        pageSize: Int = 50,
        nextLink: String? = nil
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
        let url: URL
        if let nextLink, !nextLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            url = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                nextLink,
                expectedOriginURL: baseURL
            )
        } else {
            let prefix = try scopePathPrefix(for: scope)
            let encodedFolder = MicrosoftGraphURLValidator.percentEncodePathSegment(folderID)
            let clampedSize = max(1, min(pageSize, 100))
            url = try endpointURL(
                path: "\(prefix)/mailFolders/\(encodedFolder)/messages",
                queryItems: [
                    URLQueryItem(name: "$select", value: Self.messageHeaderSelectFields),
                    URLQueryItem(name: "$orderby", value: "receivedDateTime desc"),
                    URLQueryItem(name: "$top", value: "\(clampedSize)")
                ]
            )
        }
        let page: MicrosoftGraphPagedResponse<MicrosoftGraphMessage> = try await sendJSON(url: url, method: "GET")
        var validatedNextLink: String?
        if let rawNext = page.nextLink, !rawNext.isEmpty {
            _ = try MicrosoftGraphURLValidator.validateGraphEndpointURL(rawNext, expectedOriginURL: baseURL)
            validatedNextLink = rawNext
        }
        return (page.value, validatedNextLink)
    }

    /// Synchronizes messages in `folderID` via `messages/delta` or a persisted `@odata.deltaLink`.
    public func deltaMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope = .me,
        deltaLink: String? = nil,
        pageSize: Int = 50
    ) async throws -> MicrosoftGraphMessageDeltaResult {
        let initialURL: URL
        if let deltaLink, !deltaLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            initialURL = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                deltaLink,
                expectedOriginURL: baseURL
            )
        } else {
            let prefix = try scopePathPrefix(for: scope)
            let encodedFolder = MicrosoftGraphURLValidator.percentEncodePathSegment(folderID)
            let clampedSize = max(1, min(pageSize, 100))
            initialURL = try endpointURL(
                path: "\(prefix)/mailFolders/\(encodedFolder)/messages/delta",
                queryItems: [
                    URLQueryItem(name: "$select", value: Self.messageHeaderSelectFields),
                    URLQueryItem(name: "$top", value: "\(clampedSize)")
                ]
            )
        }

        var upserted: [MicrosoftGraphMessage] = []
        var removedIDs: [String] = []
        var nextURL: URL? = initialURL
        var finalDeltaLink: String?
        var pageCount = 0

        while let currentURL = nextURL, pageCount < Self.maxPaginationPages {
            pageCount += 1
            let page: MicrosoftGraphPagedResponse<MicrosoftGraphMessageDeltaItem> = try await sendJSON(
                url: currentURL,
                method: "GET"
            )
            for item in page.value.map(\.message) {
                if item.removed != nil {
                    removedIDs.append(item.id)
                } else {
                    upserted.append(item)
                }
            }
            if let rawNext = page.nextLink, !rawNext.isEmpty {
                nextURL = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                    rawNext,
                    expectedOriginURL: baseURL
                )
            } else {
                nextURL = nil
                if let rawDelta = page.deltaLink, !rawDelta.isEmpty {
                    _ = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                        rawDelta,
                        expectedOriginURL: baseURL
                    )
                    finalDeltaLink = rawDelta
                }
            }
        }
        return MicrosoftGraphMessageDeltaResult(
            upserted: upserted,
            removedIDs: removedIDs,
            deltaLink: finalDeltaLink,
            nextLink: nextURL?.absoluteString
        )
    }

    /// Fetches a single message (including body and RFC 5322 headers when `includeBody` is `true`).
    public func fetchMessage(
        id: String,
        scope: MicrosoftGraphMailboxScope = .me,
        includeBody: Bool = true
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        // Only here: in a delta query, the version would report every message again on any change.
        let select = (includeBody ? Self.messageBodySelectFields : Self.messageHeaderSelectFields) + ",changeKey"
        let url = try endpointURL(
            path: "\(prefix)/messages/\(encodedID)",
            queryItems: [URLQueryItem(name: "$select", value: select)]
        )
        return try await sendJSON(url: url, method: "GET")
    }

    /// Downloads original RFC 822 MIME bytes via `/messages/{id}/$value`.
    public func fetchRawMIME(
        messageID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> Data {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/$value")
        let response = try await performAuthenticatedRequest(
            url: url,
            method: "GET",
            extraHeaders: ["Accept": "text/plain, message/rfc822, */*"]
        )
        return response.body
    }

    /// Lists all attachments on a message, following `@odata.nextLink` pages.
    public func listAttachments(
        messageID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> [MicrosoftGraphAttachment] {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/attachments")
        return try await collectAllPages(initialURL: url)
    }

    /// Fetches one attachment resource (including base64 `contentBytes` for file attachments).
    public func fetchAttachment(
        messageID: String,
        attachmentID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphAttachment {
        let prefix = try scopePathPrefix(for: scope)
        let encodedMsg = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let encodedAtt = MicrosoftGraphURLValidator.percentEncodePathSegment(attachmentID)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedMsg)/attachments/\(encodedAtt)")
        return try await sendJSON(url: url, method: "GET")
    }

    /// Applies a `PATCH` mutation to a message (read, flag, categories, or draft edits).
    @discardableResult
    public func updateMessage(
        id: String,
        patch: MicrosoftGraphMessagePatch,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)")
        let body = try JSONEncoder().encode(patch)
        return try await sendJSON(url: url, method: "PATCH", body: body)
    }

    /// Moves a message to `destinationFolderID` and returns the moved Graph message.
    public func moveMessage(
        id: String,
        destinationFolderID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/move")
        let body = try JSONEncoder().encode(MicrosoftGraphMoveCopyRequest(destinationId: destinationFolderID))
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Copies a message to `destinationFolderID` and returns the copied Graph message.
    public func copyMessage(
        id: String,
        destinationFolderID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/copy")
        let body = try JSONEncoder().encode(MicrosoftGraphMoveCopyRequest(destinationId: destinationFolderID))
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Permanently deletes a message.
    public func deleteMessage(
        id: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)")
        _ = try await performAuthenticatedRequest(url: url, method: "DELETE")
    }

    /// Applies one change to several messages through JSON batching (`POST /$batch`), at most 20 per request.
    /// The batches run one after another, because Exchange runs only four requests per mailbox at a time.
    public func changeMessages(
        _ messageIDs: [String],
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope = .me
    ) async -> [MicrosoftGraphMessageChangeOutcome] {
        var outcomes: [MicrosoftGraphMessageChangeOutcome] = []
        for start in stride(from: 0, to: messageIDs.count, by: Self.maxBatchSize) {
            let batch = Array(messageIDs[start ..< min(start + Self.maxBatchSize, messageIDs.count)])
            if batch.count == 1 {
                await outcomes.append(changeMessage(batch[0], change, scope: scope))
            } else {
                await outcomes.append(contentsOf: sendBatch(batch, change, scope: scope))
            }
        }
        return outcomes
    }

    // MARK: Drafts & send

    /// Creates a draft message via `POST /messages`.
    public func createDraft(
        _ payload: MicrosoftGraphDraftPayload,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let url = try endpointURL(path: "\(prefix)/messages")
        let body = try JSONEncoder().encode(payload)
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Creates a draft reply that Graph links to its parent. The draft holds Graph's own quoted text and
    /// recipients until `updateDraft` replaces them.
    public func createReply(
        messageID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        return try await sendJSON(url: endpointURL(path: "\(prefix)/messages/\(encodedID)/createReply"), method: "POST")
    }

    /// Updates an existing draft message via `PATCH /messages/{id}`.
    public func updateDraft(
        id: String,
        payload: MicrosoftGraphDraftPayload,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphMessage {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)")
        let patch = MicrosoftGraphMessagePatch(
            subject: payload.subject,
            body: payload.body,
            toRecipients: payload.toRecipients,
            ccRecipients: payload.ccRecipients,
            bccRecipients: payload.bccRecipients
        )
        let body = try JSONEncoder().encode(patch)
        return try await sendJSON(url: url, method: "PATCH", body: body)
    }

    /// Uploads a file attachment onto an existing draft message.
    public func addAttachment(
        messageID: String,
        attachment: MicrosoftGraphFileAttachmentUpload,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphAttachment {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/attachments")
        let body = try JSONEncoder().encode(attachment)
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Deletes an attachment from an existing draft message.
    public func deleteAttachment(
        messageID: String,
        attachmentID: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let encodedMsg = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let encodedAtt = MicrosoftGraphURLValidator.percentEncodePathSegment(attachmentID)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedMsg)/attachments/\(encodedAtt)")
        _ = try await performAuthenticatedRequest(url: url, method: "DELETE")
    }

    /// Sends an existing draft via `POST /messages/{id}/send`.
    public func sendDraft(
        id: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/messages/\(encodedID)/send")
        _ = try await performAuthenticatedRequest(url: url, method: "POST", sendsMail: true)
    }

    /// Composes and sends a message directly via `POST /sendMail`.
    public func sendMail(
        _ request: MicrosoftGraphSendMailRequest,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let url = try endpointURL(path: "\(prefix)/sendMail")
        let body = try JSONEncoder().encode(request)
        _ = try await performAuthenticatedRequest(
            url: url,
            method: "POST",
            extraHeaders: ["Content-Type": "application/json"],
            body: body,
            sendsMail: true
        )
    }

    // MARK: Search

    /// Returns one page of the messages that match `query`, newest first for a filter and in Graph's own order for
    /// a text search, or the page behind a validated `@odata.nextLink`.
    public func findMessages(
        _ query: MicrosoftGraphMessageQuery,
        folderID: String? = nil,
        scope: MicrosoftGraphMailboxScope = .me,
        pageSize: Int = 50,
        nextLink: String? = nil
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
        let url: URL
        if let nextLink, !nextLink.isEmpty {
            url = try MicrosoftGraphURLValidator.validateGraphEndpointURL(nextLink, expectedOriginURL: baseURL)
        } else {
            let prefix = try scopePathPrefix(for: scope)
            let path = if let folderID, !folderID.isEmpty {
                "\(prefix)/mailFolders/\(MicrosoftGraphURLValidator.percentEncodePathSegment(folderID))/messages"
            } else {
                "\(prefix)/messages"
            }
            url = try endpointURL(path: path, queryItems: query.queryItems + [
                URLQueryItem(name: "$select", value: Self.messageHeaderSelectFields),
                URLQueryItem(name: "$top", value: "\(max(1, min(pageSize, 100)))")
            ])
        }
        let page: MicrosoftGraphPagedResponse<MicrosoftGraphMessage> = try await sendJSON(
            url: url,
            method: "GET",
            extraHeaders: ["ConsistencyLevel": "eventual"]
        )
        guard let rawNext = page.nextLink, !rawNext.isEmpty else { return (page.value, nil) }
        _ = try MicrosoftGraphURLValidator.validateGraphEndpointURL(rawNext, expectedOriginURL: baseURL)
        return (page.value, rawNext)
    }

    // MARK: Exchange categories

    /// Lists Exchange master categories (`GET /outlook/masterCategories`).
    public func listCategories(
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> [MicrosoftGraphOutlookCategory] {
        let prefix = try scopePathPrefix(for: scope)
        let url = try endpointURL(path: "\(prefix)/outlook/masterCategories")
        return try await collectAllPages(initialURL: url)
    }

    /// Creates an Exchange master category (`POST /outlook/masterCategories`).
    public func createCategory(
        displayName: String,
        colorPreset: String? = nil,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphOutlookCategory {
        let prefix = try scopePathPrefix(for: scope)
        let url = try endpointURL(path: "\(prefix)/outlook/masterCategories")
        let body = try JSONEncoder().encode(
            MicrosoftGraphCategoryWriteRequest(displayName: displayName, color: colorPreset ?? "preset7")
        )
        return try await sendJSON(url: url, method: "POST", body: body)
    }

    /// Updates an Exchange master category's color preset (`PATCH /outlook/masterCategories/{id}`).
    public func updateCategory(
        id: String,
        colorPreset: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws -> MicrosoftGraphOutlookCategory {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/outlook/masterCategories/\(encodedID)")
        let body = try JSONEncoder().encode(
            MicrosoftGraphCategoryWriteRequest(displayName: nil, color: colorPreset)
        )
        return try await sendJSON(url: url, method: "PATCH", body: body)
    }

    /// Deletes an Exchange master category (`DELETE /outlook/masterCategories/{id}`).
    public func deleteCategory(
        id: String,
        scope: MicrosoftGraphMailboxScope = .me
    ) async throws {
        let prefix = try scopePathPrefix(for: scope)
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(id)
        let url = try endpointURL(path: "\(prefix)/outlook/masterCategories/\(encodedID)")
        _ = try await performAuthenticatedRequest(url: url, method: "DELETE")
    }

    // MARK: Internal helpers

    private func scopePathPrefix(for scope: MicrosoftGraphMailboxScope) throws -> String {
        switch scope {
        case .me:
            return "/me"
        case .shared(let email):
            let validated = try MicrosoftGraphMailboxScope.validatedShared(email: email)
            guard case .shared(let normalized) = validated else {
                throw MicrosoftGraphError.invalidMailboxAddress(email)
            }
            return "/users/\(MicrosoftGraphURLValidator.percentEncodePathSegment(normalized))"
        }
    }

    private func endpointURL(
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else {
            throw MicrosoftGraphError.invalidURL("invalid base URL")
        }
        let basePath = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast())
            : components.percentEncodedPath
        let normalizedSuffix = path.hasPrefix("/") ? path : "/\(path)"
        components.percentEncodedPath = basePath + normalizedSuffix
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw MicrosoftGraphError.invalidURL("could not assemble Graph endpoint URL")
        }
        return try MicrosoftGraphURLValidator.validateHTTPSURL(url)
    }

    private func collectAllPages<Element: Sendable & Codable>(
        initialURL: URL
    ) async throws -> [Element] {
        var collected: [Element] = []
        var nextURL: URL? = initialURL
        var pageCount = 0
        while let currentURL = nextURL, pageCount < Self.maxPaginationPages {
            pageCount += 1
            let page: MicrosoftGraphPagedResponse<Element> = try await sendJSON(url: currentURL, method: "GET")
            collected.append(contentsOf: page.value)
            if let rawNext = page.nextLink, !rawNext.isEmpty {
                nextURL = try MicrosoftGraphURLValidator.validateGraphEndpointURL(
                    rawNext,
                    expectedOriginURL: baseURL
                )
            } else {
                nextURL = nil
            }
        }
        return collected
    }

    private func sendJSON<Response: Decodable>(
        url: URL,
        method: String,
        extraHeaders: [String: String] = [:],
        body: Data? = nil
    ) async throws -> Response {
        var headers = extraHeaders
        headers["Accept"] = "application/json"
        if body != nil {
            headers["Content-Type"] = "application/json"
        }
        let response = try await performAuthenticatedRequest(
            url: url,
            method: method,
            extraHeaders: headers,
            body: body
        )
        do {
            return try JSONDecoder().decode(Response.self, from: response.body)
        } catch {
            throw MicrosoftGraphError.invalidResponse
        }
    }

    private func performAuthenticatedRequest(
        url: URL,
        method: String,
        extraHeaders: [String: String] = [:],
        body: Data? = nil,
        sendsMail: Bool = false
    ) async throws -> MicrosoftGraphHTTPResponse {
        let validatedURL = try MicrosoftGraphURLValidator.validateHTTPSURL(url)
        var didRefreshAfter401 = false
        var rateLimitAttempt = 0
        var accessToken = try await fetchAccessToken(forceRefresh: false)

        while true {
            var headers = extraHeaders
            headers["Authorization"] = "Bearer \(accessToken)"
            let request = MicrosoftGraphHTTPRequest(
                url: validatedURL,
                method: method,
                headers: headers,
                body: body,
                allowCrossOriginRedirects: false
            )
            if sendsMail { try Task.checkCancellation() }
            let response: MicrosoftGraphHTTPResponse
            do {
                response = try await transport.send(request)
            } catch {
                throw Self.mapTransportFailure(error, sendsMail: sendsMail)
            }

            if (200 ... 299).contains(response.statusCode) {
                return response
            }

            if response.statusCode == 401, !didRefreshAfter401 {
                didRefreshAfter401 = true
                accessToken = try await fetchAccessToken(forceRefresh: true)
                continue
            }

            if response.statusCode == 429 {
                let retryAfter = response.retryAfterSeconds()
                if rateLimitAttempt < maxRateLimitRetries {
                    let backoff = retryAfter ?? TimeInterval(1 << rateLimitAttempt)
                    let boundedDelay = min(max(0, backoff), maxRetryAfterSeconds)
                    rateLimitAttempt += 1
                    try await sleep(boundedDelay)
                    continue
                }
                throw MicrosoftGraphError.rateLimited(retryAfter: retryAfter)
            }

            if sendsMail, (500 ... 599).contains(response.statusCode) {
                // A gateway can fail after Exchange accepted the message.
                throw MicrosoftGraphError.deliveryOutcomeUnknown
            }
            throw mapErrorResponse(response, requestedURL: validatedURL)
        }
    }

    /// Sends one JSON batch. Graph answers 200 for the batch itself and gives every message its own status, so
    /// expired tokens and throttling are handled per message, by sending only those messages again.
    private func sendBatch(
        _ messageIDs: [String],
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope
    ) async -> [MicrosoftGraphMessageChangeOutcome] {
        var outcomes: [Int: MicrosoftGraphMessageChangeOutcome] = [:]
        var pending = Array(messageIDs.indices)
        var didRefreshAfter401 = false
        var rateLimitAttempt = 0
        do {
            let requests = try messageIDs.map { try batchedRequest(for: $0, change, scope: scope) }
            while !pending.isEmpty {
                let responses = try await exchangeBatch(pending.map { ($0, requests[$0]) })
                var expired: [Int] = []
                var throttled: [Int] = []
                var longestRetryAfter: TimeInterval?
                for index in pending {
                    guard let response = responses[index] else {
                        outcomes[index] = .failure(MicrosoftGraphError.invalidResponse)
                        continue
                    }
                    if response.statusCode == 401, !didRefreshAfter401 {
                        expired.append(index)
                    } else if response.statusCode == 429, rateLimitAttempt < maxRateLimitRetries {
                        throttled.append(index)
                        longestRetryAfter = [longestRetryAfter, response.retryAfterSeconds()].compactMap(\.self).max()
                    } else {
                        outcomes[index] = batchedOutcome(of: change, response, requestedURL: requests[index].url)
                    }
                }
                if !expired.isEmpty {
                    didRefreshAfter401 = true
                    _ = try await fetchAccessToken(forceRefresh: true)
                }
                if !throttled.isEmpty {
                    let backoff = longestRetryAfter ?? TimeInterval(1 << rateLimitAttempt)
                    rateLimitAttempt += 1
                    try await sleep(min(max(0, backoff), maxRetryAfterSeconds))
                }
                pending = expired + throttled
            }
        } catch {
            // Messages that already have an answer keep it.
            for index in messageIDs.indices where outcomes[index] == nil {
                outcomes[index] = .failure(error)
            }
        }
        return messageIDs.indices.map { outcomes[$0] ?? .failure(MicrosoftGraphError.invalidResponse) }
    }

    private func batchedRequest(
        for messageID: String,
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope
    ) throws -> MicrosoftGraphHTTPRequest {
        let encodedID = MicrosoftGraphURLValidator.percentEncodePathSegment(messageID)
        let path = try "\(scopePathPrefix(for: scope))/messages/\(encodedID)"
        let headers = ["Accept": "application/json", "Content-Type": "application/json"]
        switch change {
        case .update(let patch):
            return try MicrosoftGraphHTTPRequest(
                url: endpointURL(path: path), method: "PATCH", headers: headers, body: JSONEncoder().encode(patch)
            )
        case .move(let folderID), .copy(let folderID):
            let action = if case .move = change { "move" } else { "copy" }
            return try MicrosoftGraphHTTPRequest(
                url: endpointURL(path: "\(path)/\(action)"), method: "POST", headers: headers,
                body: JSONEncoder().encode(MicrosoftGraphMoveCopyRequest(destinationId: folderID))
            )
        case .delete:
            return try MicrosoftGraphHTTPRequest(url: endpointURL(path: path), method: "DELETE")
        }
    }

    /// Posts `requests` as one batch and returns the answers by index. Graph may answer in any order.
    private func exchangeBatch(
        _ requests: [(index: Int, request: MicrosoftGraphHTTPRequest)]
    ) async throws -> [Int: MicrosoftGraphHTTPResponse] {
        // URLs inside a batch are relative to the API version.
        let versionPath = try endpointURL(path: "/").path(percentEncoded: true)
        let items: [[String: Any]] = try requests.map { index, request in
            var item: [String: Any] = [
                "id": String(index),
                "method": request.method,
                "url": "/" + request.url.path(percentEncoded: true).dropFirst(versionPath.count)
            ]
            if let body = request.body {
                item["headers"] = request.headers
                item["body"] = try JSONSerialization.jsonObject(with: body)
            }
            return item
        }
        let answer = try await performAuthenticatedRequest(
            url: endpointURL(path: "/$batch"),
            method: "POST",
            extraHeaders: ["Accept": "application/json", "Content-Type": "application/json"],
            body: JSONSerialization.data(withJSONObject: ["requests": items])
        )
        guard let envelope = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any],
              let answers = envelope["responses"] as? [[String: Any]]
        else { throw MicrosoftGraphError.invalidResponse }
        let urls = Dictionary(requests.map { ($0.index, $0.request.url) }, uniquingKeysWith: { first, _ in first })
        var responses: [Int: MicrosoftGraphHTTPResponse] = [:]
        for answer in answers {
            guard let index = (answer["id"] as? String).flatMap(Int.init), let url = urls[index],
                  let status = answer["status"] as? Int else { continue }
            let headers = (answer["headers"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
            let body = try (answer["body"] as? [String: Any]).map { try JSONSerialization.data(withJSONObject: $0) }
            responses[index] = MicrosoftGraphHTTPResponse(
                statusCode: status, headers: headers, body: body ?? Data(), finalURL: url
            )
        }
        return responses
    }

    private func batchedOutcome(
        of change: MicrosoftGraphMessageChange,
        _ response: MicrosoftGraphHTTPResponse,
        requestedURL: URL
    ) -> MicrosoftGraphMessageChangeOutcome {
        guard (200 ... 299).contains(response.statusCode) else {
            return .failure(mapErrorResponse(response, requestedURL: requestedURL))
        }
        switch change {
        case .update, .delete:
            return .success(nil)
        case .move, .copy:
            guard let message = try? JSONDecoder().decode(MicrosoftGraphMessage.self, from: response.body) else {
                return .failure(MicrosoftGraphError.invalidResponse)
            }
            return .success(message)
        }
    }

    /// Connection failures that happen before any request bytes reach Microsoft 365.
    private static let preDispatchFailureCodes: Set<URLError.Code> = [
        .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection,
        .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
        .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
        .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
        .clientCertificateRequired, .clientCertificateRejected
    ]

    /// Maps a failed exchange. A send is retryable only when it provably never left the device.
    private static func mapTransportFailure(_ error: any Error, sendsMail: Bool) -> any Error {
        if sendsMail {
            switch error {
            case let urlError as URLError where preDispatchFailureCodes.contains(urlError.code):
                return MicrosoftGraphError.networkFailure
            case MicrosoftGraphError.invalidURL, MicrosoftGraphError.insecureRedirect,
                 MicrosoftGraphError.untrustedRedirect, MicrosoftGraphError.tooManyRedirects:
                // The request was not sent, or the server answered with a redirect instead of accepting it.
                return error
            default:
                return MicrosoftGraphError.deliveryOutcomeUnknown
            }
        }
        if error is MicrosoftGraphError || error is CancellationError {
            return error
        }
        return MicrosoftGraphError.networkFailure
    }

    private func fetchAccessToken(forceRefresh: Bool) async throws -> String {
        let token: String
        do {
            token = try await tokenProvider.accessToken(forceRefresh: forceRefresh)
        } catch let error as MicrosoftGraphError {
            throw error
        } catch {
            throw MicrosoftGraphError.reauthenticationRequired
        }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MicrosoftGraphError.missingAccessToken
        }
        return trimmed
    }

    private func mapErrorResponse(
        _ response: MicrosoftGraphHTTPResponse,
        requestedURL: URL
    ) -> MicrosoftGraphError {
        let envelope = try? JSONDecoder().decode(MicrosoftGraphAPIErrorEnvelope.self, from: response.body)
        let code = envelope?.error?.code
        let message = envelope?.error?.message
        switch response.statusCode {
        case 401:
            return .reauthenticationRequired
        case 403:
            return .forbidden(code: code, message: message)
        case 404:
            return .notFound(requestedURL.path)
        case 410:
            return .syncTokenExpired
        case 429:
            return .rateLimited(retryAfter: response.retryAfterSeconds())
        case 500 ... 599:
            return .serverError(statusCode: response.statusCode, code: code)
        default:
            if let code, code.caseInsensitiveCompare("SyncStateNotFound") == .orderedSame {
                return .syncTokenExpired
            }
            return .httpError(statusCode: response.statusCode, code: code, message: message)
        }
    }
}
