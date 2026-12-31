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

/// Supplies a current access token for one Gmail API request.
public protocol GmailAccessTokenProvider: Sendable {
    /// Returns a current bearer token, refreshing it when the provider needs to.
    func accessToken() async throws -> String
}

/// Executes an HTTP request without imposing a concrete networking stack on
/// `GmailAPITransport`.
public protocol GmailAPIHTTPExecutor: Sendable {
    /// Executes `request` and returns its bytes and URL response.
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// Identifies whether a transport error happened before dispatch or after the
/// provider may have accepted a request.
public enum GmailAPIRequestFailurePhase: Error, Sendable, Equatable {
    /// DNS, offline, or request-construction failure before bytes were sent.
    case preDispatch
    /// The request was dispatched, but no response was delivered.
    case postDispatch
}

/// Strict RFC 3986 component encoding shared by the Gmail REST clients.
enum GmailAPIPathComponentEncoder {
    static func encode(_ value: String) -> String {
        // Keep opaque provider IDs from becoming URL dot-segments even when a
        // caller constructs a low-level request directly.
        if value == "." { return "%2E" }
        if value == ".." { return "%2E%2E" }
        return value.utf8.reduce(into: String()) { result, byte in
            if isUnreserved(byte) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
            || (byte >= 0x30 && byte <= 0x39)
            || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
    }
}

/// High-level Gmail operations required by the Gmail API backend.
public protocol GmailAPITransporting: Sendable {
    /// Earliest permitted request after an account-wide provider pause.
    var retryAvailableAt: Date? { get }
    /// Returns the authenticated mailbox profile.
    func profile() async throws -> GmailProfile
    /// Returns the current system and user label catalog.
    func listLabels() async throws -> [GmailLabel]
    /// Lists messages by a Gmail label and/or Gmail search query.
    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage

    /// Lists messages with Gmail's explicit spam/trash inclusion switch.
    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage
    /// Loads one account-wide Gmail message.
    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage
    /// Loads one account-wide Gmail message, requesting only the listed
    /// headers when `format` is `.metadata`.
    func getMessage(messageID: String, format: GmailMessageFormat, metadataHeaders: [String]) async throws -> GmailMessage
    /// Loads many messages, returning per-ID results. Implementations may batch
    /// requests; the default fetches each ID with `getMessage`.
    func getMessages(
        messageIDs: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>]
    /// Loads one thread in metadata format, returning only the requested
    /// headers (ADR-0074 related-header discovery). Implementations must not
    /// upgrade to a body/full format — discovery is metadata-only.
    func getThread(threadID: String, metadataHeaders: [String]) async throws -> GmailThread
    /// Loads one attachment payload.
    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment
    /// Creates a Gmail draft from raw MIME source.
    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft
    /// Replaces a Gmail draft's raw MIME source.
    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft
    /// Lists Gmail drafts with their message identifiers.
    func listDrafts(maxResults: Int, pageToken: String?) async throws -> GmailDraftPage
    /// Looks up a Gmail draft and the message it holds, without the message's content.
    func getDraft(id: String) async throws -> GmailDraft
    /// Deletes a Gmail draft.
    func deleteDraft(id: String) async throws
    /// Sends an existing Gmail draft.
    func sendDraft(id: String) async throws -> GmailMessage
    /// Sends the current composer content and consumes the saved draft in one request.
    func sendDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailMessage
    /// Sends raw MIME through Gmail.
    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage
    /// Lists send-as aliases and signatures.
    func listSendAs() async throws -> [GmailSendAs]
}

public extension GmailAPITransporting {
    /// A transport that cannot send edits must never deliver the older saved message.
    func sendDraft(id _: String, rawMIME _: String, threadID _: String?) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    /// Custom transports default to no provider pause.
    var retryAvailableAt: Date? { nil }

    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage {
        _ = includeSpamTrash
        return try await listMessages(
            labelID: labelID,
            query: query,
            pageToken: pageToken,
            maxResults: maxResults
        )
    }

    func getMessage(messageID: String, format: GmailMessageFormat, metadataHeaders: [String]) async throws -> GmailMessage {
        try await getMessage(messageID: messageID, format: format)
    }

    func getMessages(
        messageIDs: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        try await gmailFetchIndividually(ids: messageIDs, maxConcurrent: maxConcurrentRequests) { id in
            try await getMessage(messageID: id, format: format, metadataHeaders: metadataHeaders)
        }
    }
}

/// The HTTP verb and path/query used by a Gmail API request.
public struct GmailAPIRequest: Sendable, Equatable {
    /// Supported Gmail API HTTP methods.
    public enum Method: String, Sendable, Equatable {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case patch = "PATCH"
        case delete = "DELETE"
    }

    /// HTTP method for the request.
    public let method: Method
    /// Path relative to `https://gmail.googleapis.com/gmail/v1`.
    public let path: String
    /// Query parameters encoded by `URLComponents`.
    public let queryItems: [URLQueryItem]
    /// Optional request body. Callers own the MIME/JSON encoding.
    public let body: Data?
    /// Additional headers. Authorization is owned by the transport.
    public let headers: [String: String]

    /// Creates a Gmail API request.
    public init(
        method: Method,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:]
    ) {
        self.method = method
        self.path = path
        self.queryItems = queryItems
        self.body = body
        self.headers = headers
    }
}

/// Limits and endpoint configuration for the Gmail REST transport.
public struct GmailAPITransportConfiguration: Sendable, Equatable {
    /// Gmail's REST API root for user-scoped requests.
    public var baseURL: URL
    /// Maximum size of ordinary responses and error bodies.
    public var maxResponseBytes: Int
    /// Allows a 25 MiB attachment plus base64 expansion and the surrounding JSON.
    public var maxAttachmentResponseBytes: Int
    /// Maximum number of attempts for idempotent transient failures.
    public var maxRetryAttempts: Int
    /// Initial exponential backoff delay in seconds.
    public var retryBaseDelay: TimeInterval
    /// Maximum in-request wait. Longer provider delays defer work to a later sync.
    public var retryMaxDelay: TimeInterval
    /// Minimum spacing between consecutive HTTP batch requests. Gmail also limits how
    /// many requests one user has open at once, and it runs the parts of a batch side by side.
    public var minBatchInterval: TimeInterval

    /// Creates transport configuration.
    public init(
        baseURL: URL = URL(string: "https://gmail.googleapis.com/gmail/v1")!,
        maxResponseBytes: Int? = nil,
        maxAttachmentResponseBytes: Int? = nil,
        maxRetryAttempts: Int = 3,
        retryBaseDelay: TimeInterval = 0.5,
        retryMaxDelay: TimeInterval = 30,
        minBatchInterval: TimeInterval = 0.6
    ) {
        self.baseURL = baseURL
        self.maxResponseBytes = max(1, maxResponseBytes ?? 4 * 1024 * 1024)
        // An explicit global limit continues to constrain attachments unless overridden.
        self.maxAttachmentResponseBytes = max(1, maxAttachmentResponseBytes ?? maxResponseBytes ?? 36 * 1024 * 1024)
        self.maxRetryAttempts = max(1, maxRetryAttempts)
        self.retryBaseDelay = max(0, retryBaseDelay)
        self.retryMaxDelay = max(0, retryMaxDelay)
        self.minBatchInterval = max(0, minBatchInterval)
    }
}

/// Allowlisted Gmail quota reasons safe to retain in local diagnostics.
public enum GmailAPIQuotaReason: String, Sendable, Equatable {
    /// The Google Cloud project's daily Gmail API quota is exhausted.
    case dailyLimitExceeded
    /// Gmail's shared request-rate limit is exhausted.
    case rateLimitExceeded
    /// The signed-in user's Gmail request-rate limit is exhausted.
    case userRateLimitExceeded
    /// Gmail returned its generic quota exhaustion reason.
    case quotaExceeded
}

/// Safe classification of a Gmail API transport failure.
public enum GmailAPIError: Error, Sendable, Equatable, LocalizedError, IMAPFallbackEligibleError {
    /// No access token was available for the request.
    case missingAccessToken
    /// The configured endpoint or request path could not form a URL.
    case invalidRequest
    /// The server response was not an HTTP response.
    case invalidResponse
    /// The response body exceeded the configured safety limit.
    case responseTooLarge(limit: Int)
    /// Google rejected the credential and the account must authenticate again.
    case reauthenticationRequired
    /// Workspace administrator policy prevents this operation.
    case domainPolicy
    /// The access token did not include a Gmail scope required by the request.
    case insufficientPermissions
    /// The Gmail API is unavailable for the configured Google Cloud project.
    case apiAccessNotConfigured
    /// Google denied the request without a more specific safe reason.
    case forbidden
    /// The request can be retried after the provider's transient failure clears.
    case retryable(statusCode: Int, retryAfter: TimeInterval?)
    /// Gmail rejected the request for one allowlisted quota reason.
    case quotaExceeded(reason: GmailAPIQuotaReason, retryAfter: TimeInterval?)
    /// A non-retryable HTTP response without exposing provider response content.
    case httpFailure(statusCode: Int)
    /// The response was HTTP 200 but could not be decoded as the requested model.
    case malformedResponse
    /// The URL session failed before a provider response was received.
    case transportFailure
    /// A send request was dispatched but its response was lost; delivery is
    /// unknown and the caller must not retry automatically.
    case ambiguousSendOutcome
    /// A draft create/update was dispatched but its response was lost; the
    /// caller must preserve local staging and ask the user to reconcile it.
    case ambiguousDraftWriteOutcome

    /// Whether the caller should obtain a new Google authorization.
    public var requiresReauthentication: Bool {
        if case .reauthenticationRequired = self { return true }
        return false
    }

    /// Whether a bounded retry policy may retry the request.
    public var isRetryable: Bool {
        if case .retryable = self { return true }
        if case .quotaExceeded(let reason, _) = self { return reason != .dailyLimitExceeded }
        if case .transportFailure = self { return true }
        return false
    }

    /// Provider-supplied delay for a transient response.
    public var retryAfter: TimeInterval? {
        if case .retryable(_, let retryAfter) = self { return retryAfter }
        if case .quotaExceeded(_, let retryAfter) = self { return retryAfter }
        return nil
    }

    /// Whether Workspace administrator policy blocked the request.
    public var isDomainPolicy: Bool {
        if case .domainPolicy = self { return true }
        return false
    }

    /// Whether Google IMAP/XOAUTH2 is an explicit viable fallback for this
    /// native API failure.
    public var isIMAPFallbackEligible: Bool {
        switch self {
        case .domainPolicy, .apiAccessNotConfigured, .forbidden, .transportFailure, .invalidResponse:
            true
        case .httpFailure(let statusCode):
            statusCode == 403 || statusCode == 404
        default:
            false
        }
    }

    /// Whether a send may have reached Gmail even though its response was lost.
    public var isAmbiguousSend: Bool {
        if case .ambiguousSendOutcome = self { return true }
        return false
    }

    /// Whether a draft write may have reached Gmail without confirmation.
    public var isAmbiguousDraftWrite: Bool {
        if case .ambiguousDraftWriteOutcome = self { return true }
        return false
    }

    /// A redacted, user-safe description. Provider bodies and tokens are never
    /// included.
    public var errorDescription: String? {
        switch self {
        case .missingAccessToken: return String(
                localized: "Brev can't use your Google sign-in right now. Sign in to the account again in Settings → Accounts.",
                bundle: .module
            )
        case .invalidRequest: return String(localized: "Brev couldn't ask Gmail for this. Try again.", bundle: .module)
        case .invalidResponse: return String(localized: "Gmail sent an answer Brev couldn't read.", bundle: .module)
        case .responseTooLarge(let limit): return String(
                localized: "Gmail sent more than Brev can take in (limit \(limit) bytes).",
                bundle: .module
            )
        case .reauthenticationRequired: return String(
                localized: "Google no longer gives Brev access. Sign in to the account again in Settings → Accounts.",
                bundle: .module
            )
        case .domainPolicy: return String(
                localized: "Your organization doesn't allow Brev to use Gmail. Ask the administrator.",
                bundle: .module
            )
        case .insufficientPermissions: return String(
                localized: "Google didn't give Brev access to your mail. Sign in again and allow it.",
                bundle: .module
            )
        case .apiAccessNotConfigured: return String(
                localized: "Gmail isn't turned on for this version of Brev.",
                bundle: .module
            )
        case .forbidden: return String(
                localized: "Google refused to give Brev access to Gmail.",
                bundle: .module
            )
        case .retryable(statusCode: 429, _), .quotaExceeded(.rateLimitExceeded, _), .quotaExceeded(.userRateLimitExceeded, _),
             .quotaExceeded(.quotaExceeded, _): return String(
                localized: "Gmail is getting too many requests from Brev right now.",
                bundle: .module
            )
        case .quotaExceeded(.dailyLimitExceeded, _): return String(
                localized: "Brev has reached Gmail's limit for today.",
                bundle: .module
            )
        case .retryable(let statusCode, _): return String(
                localized: "Gmail isn't available right now (error \(statusCode)).",
                bundle: .module
            )
        case .httpFailure(let statusCode): return String(
                localized: "Gmail refused the request (error \(statusCode)).",
                bundle: .module
            )
        case .malformedResponse: return String(localized: "Gmail sent an answer Brev couldn't read.", bundle: .module)
        case .transportFailure: return String(localized: "Brev couldn't reach Gmail. Check the connection.", bundle: .module)
        case .ambiguousSendOutcome: return String(
                localized: "The message may already be sent, but Gmail never confirmed it. Look in Sent before you try again.",
                bundle: .module
            )
        case .ambiguousDraftWriteOutcome: return String(
                localized: "The draft may be saved, but Gmail never confirmed it.",
                bundle: .module
            )
        }
    }
}

/// URLSession-backed HTTP executor used by the production transport.
public final class URLSessionGmailAPIHTTPExecutor: GmailAPIHTTPExecutor, @unchecked Sendable {
    private let session: URLSession

    /// Creates an executor backed by `session`.
    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Executes a request through URLSession.
    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.dataReportingLostAnswer(for: request)
    }
}

/// Small, dependency-injected Gmail REST transport.
public final class GmailAPITransport: GmailAPITransporting, @unchecked Sendable {
    private let accessTokenProvider: any GmailAccessTokenProvider
    private let httpExecutor: any GmailAPIHTTPExecutor
    private let configuration: GmailAPITransportConfiguration
    private let now: @Sendable () -> Date
    private let pauseLock = NSLock()
    private var pause: (until: Date, error: GmailAPIError)?
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let jitter: @Sendable (TimeInterval) -> TimeInterval
    /// What this account has spent of Gmail's quota. All its clients share this transport.
    private let quota = GmailQuotaWindow()

    /// Creates a transport with injected credentials and HTTP execution.
    public init(
        accessTokenProvider: any GmailAccessTokenProvider,
        httpExecutor: any GmailAPIHTTPExecutor = URLSessionGmailAPIHTTPExecutor(),
        configuration: GmailAPITransportConfiguration = .init(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        jitter: @escaping @Sendable (TimeInterval) -> TimeInterval = { upperBound in
            guard upperBound > 0 else { return 0 }
            return Double.random(in: 0 ... upperBound)
        }
    ) {
        self.accessTokenProvider = accessTokenProvider
        self.httpExecutor = httpExecutor
        self.configuration = configuration
        self.now = now
        self.sleep = sleep
        self.jitter = jitter
    }

    /// Resolves a request against the Gmail API root without fetching it.
    public func url(for request: GmailAPIRequest) throws -> URL {
        let normalizedPath = request.path.hasPrefix("/") ? request.path : "/" + request.path
        guard var components = URLComponents(
            url: configuration.baseURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw GmailAPIError.invalidRequest
        }
        let prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = "/" + prefix + normalizedPath
        components.queryItems = nil
        if !request.queryItems.isEmpty {
            components.percentEncodedQuery = request.queryItems.map { item in
                let name = Self.percentEncodeQueryComponent(item.name)
                let value = Self.percentEncodeQueryComponent(item.value ?? "")
                return "\(name)=\(value)"
            }.joined(separator: "&")
        }
        guard let url = components.url else { throw GmailAPIError.invalidRequest }
        return url
    }

    /// Sends `request` and decodes a bounded JSON response.
    public func send<Response: Decodable>(
        _ request: GmailAPIRequest,
        decoding type: Response.Type
    ) async throws -> Response {
        let data = try await perform(request)
        guard !data.isEmpty else { throw GmailAPIError.malformedResponse }
        return try Self.decode(type, from: data)
    }

    /// Sends `request` and decodes its JSON response, or returns `empty` when Gmail
    /// answers with no body. Some list endpoints answer an empty list with
    /// `204 No Content` instead of `{}`; filters do (seen live on 2026-12-15).
    func send<Response: Decodable>(
        _ request: GmailAPIRequest,
        decoding type: Response.Type,
        ifEmpty empty: Response
    ) async throws -> Response {
        let data = try await perform(request)
        guard !data.isEmpty else { return empty }
        return try Self.decode(type, from: data)
    }

    private static func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GmailAPIError.malformedResponse
        }
    }

    /// Sends a request whose successful response has no JSON body, such as a
    /// Gmail delete or batch-modify operation.
    public func send(_ request: GmailAPIRequest) async throws {
        _ = try await perform(request)
    }

    /// The account connector gives all Gmail clients for one account the same transport.
    public var retryAvailableAt: Date? { activePause?.until }

    var batchMinInterval: TimeInterval { configuration.minBatchInterval }
    var batchRetryBaseDelay: TimeInterval { configuration.retryBaseDelay }
    var batchRetryMaxDelay: TimeInterval { configuration.retryMaxDelay }

    func currentDate() -> Date { now() }

    func activePauseError() -> GmailAPIError? { activePause?.error }

    func recordRateLimitPause(delay: TimeInterval, error: GmailAPIError) {
        deferRequests(for: delay, error: error)
    }

    func sleepForBackoff(_ seconds: TimeInterval) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        try await sleep(UInt64(seconds * 1_000_000_000))
    }

    private var activePause: (until: Date, error: GmailAPIError)? {
        let instant = now()
        return pauseLock.withLock {
            guard let pause, pause.until > instant else { return nil }
            return pause
        }
    }

    @discardableResult
    private func deferRequests(for delay: TimeInterval, error: GmailAPIError) -> Date? {
        guard delay > 0 else { return nil }
        let until = now().addingTimeInterval(delay)
        pauseLock.withLock {
            if let pause, pause.until >= until { return }
            pause = (until, error)
        }
        return until
    }

    private func clearOwnPauseIfMatching(_ ownUntil: Date) {
        pauseLock.withLock {
            if let pause, pause.until == ownUntil {
                self.pause = nil
            }
        }
    }

    /// Units this account has spent in the last minute.
    var spentQuotaUnits: Int { quota.total(at: now()) }

    /// Waits until `units` fit in what the current task may spend. Opening, sending and changing a message
    /// never waits here: Gmail decides about those.
    private func reserveQuota(_ units: Int, isList: Bool = false) async throws {
        let ceiling: Int = switch GmailRequestPriority.current {
        case .background: GmailQuotaWindow.backgroundCeiling
        case .userInitiated: isList ? GmailQuotaWindow.listCeiling : .max
        }
        // Others can take the units that this task waited for. It goes ahead after a few tries.
        for _ in 0 ..< 8 {
            guard let wait = quota.reserve(units, below: ceiling, at: now()) else { return }
            try await sleep(UInt64(max(0.05, wait) * 1_000_000_000))
            try Task.checkCancellation()
            if let pause = activePause { throw pause.error }
        }
        quota.record(units, at: now())
    }

    /// Sends one multipart request to Gmail's HTTP batch endpoint (the REST
    /// base path prefixed with `/batch`, same host). It makes a single attempt
    /// and does not retry: callers fall back to single requests, which carry
    /// retry and re-authentication handling. A paused account sends nothing.
    /// Gmail charges `quotaUnits`, the sum of the parts.
    func sendBatch(body: Data, boundary: String, quotaUnits: Int) async throws -> (data: Data, boundary: String) {
        if let pause = activePause { throw pause.error }
        try await reserveQuota(quotaUnits, isList: true)
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https" else { throw GmailAPIError.invalidRequest }
        components.percentEncodedPath = "/batch" + components.percentEncodedPath
        guard let url = components.url else { throw GmailAPIError.invalidRequest }
        let token: String
        do {
            token = try await accessTokenProvider.accessToken()
        } catch let error as GmailAPIError {
            throw error
        } catch {
            throw GmailAPIError.missingAccessToken
        }
        guard !token.isEmpty else { throw GmailAPIError.missingAccessToken }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = GmailAPIRequest.Method.post.rawValue
        urlRequest.httpBody = body
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("multipart/mixed; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        try Task.checkCancellation()
        let result: (Data, URLResponse)
        do {
            result = try await httpExecutor.data(for: urlRequest)
        } catch {
            throw GmailAPIError.transportFailure
        }
        guard let response = result.1 as? HTTPURLResponse else { throw GmailAPIError.invalidResponse }
        guard result.0.count <= configuration.maxResponseBytes else {
            throw GmailAPIError.responseTooLarge(limit: configuration.maxResponseBytes)
        }
        guard (200 ..< 300).contains(response.statusCode) else {
            let error = classify(response: response, body: result.0)
            let providerDelay = error.retryAfter ?? 0
            if case .quotaExceeded(.dailyLimitExceeded, _) = error {
                deferRequests(for: providerDelay > 0 ? providerDelay : 3600, error: error)
                throw error
            }
            let limited = response.statusCode == 429 || (response.statusCode == 403 && error.isRetryable)
            deferRequests(for: providerDelay > 0 ? providerDelay : (limited ? 30 : 0), error: error)
            throw error
        }
        guard let responseBoundary = GmailBatchMultipart.boundary(
            fromContentType: response.value(forHTTPHeaderField: "Content-Type")
        ) else { throw GmailAPIError.malformedResponse }
        return (result.0, responseBoundary)
    }

    /// Builds the origin-form request target (path and query) for a GET sent inside a batch part.
    func batchRequestTarget(for request: GmailAPIRequest) throws -> String {
        guard let components = try URLComponents(url: url(for: request), resolvingAgainstBaseURL: false) else {
            throw GmailAPIError.invalidRequest
        }
        return components.percentEncodedPath + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    func attachmentBody(for request: GmailAPIRequest) async throws -> GmailMessageBody {
        let data = try await perform(request, isAttachment: true)
        return try Self.decode(GmailMessageBody.self, from: data)
    }

    private func perform(_ request: GmailAPIRequest, isAttachment: Bool = false) async throws -> Data {
        if let pause = activePause { throw pause.error }
        let quotaUnits = GmailQuotaCost.units(for: request)
        try await reserveQuota(quotaUnits)
        let token: String
        do {
            token = try await accessTokenProvider.accessToken()
        } catch let error as GmailAPIError {
            throw error
        } catch {
            throw GmailAPIError.missingAccessToken
        }
        guard !token.isEmpty else { throw GmailAPIError.missingAccessToken }

        let urlRequest = try makeURLRequest(for: request, accessToken: token)
        let canRetry = Self.isIdempotent(request)
        var attempt = 0
        var ownRetryPauseUntil: Date?
        while true {
            try Task.checkCancellation()
            if let pause = activePause, ownRetryPauseUntil.map({ pause.until > $0 }) ?? true {
                throw pause.error
            }
            attempt += 1
            // Gmail charges for a refused request too.
            if attempt > 1 { quota.record(quotaUnits, at: now()) }
            let result: (Data, URLResponse)
            do {
                result = try await httpExecutor.data(for: urlRequest)
            } catch {
                if Self.mayHaveReachedGmail(error) {
                    if Self.isSendRequest(request) { throw GmailAPIError.ambiguousSendOutcome }
                    if Self.isDraftWriteRequest(request) { throw GmailAPIError.ambiguousDraftWriteOutcome }
                }
                throw GmailAPIError.transportFailure
            }

            guard let response = result.1 as? HTTPURLResponse else {
                if Self.isSendRequest(request) { throw GmailAPIError.ambiguousSendOutcome }
                throw GmailAPIError.invalidResponse
            }
            let success = (200 ..< 300).contains(response.statusCode)
            let limit = isAttachment && success ? configuration.maxAttachmentResponseBytes : configuration.maxResponseBytes
            // A gateway can fail after Gmail accepted the message.
            let mayBeSent = Self.isSendRequest(request) && (success || response.statusCode >= 500)
            if mayBeSent, response.statusCode == 202 || result.0.count > limit {
                throw GmailAPIError.ambiguousSendOutcome
            }
            guard result.0.count <= limit else { throw GmailAPIError.responseTooLarge(limit: limit) }
            if success {
                if let ownRetryPauseUntil {
                    clearOwnPauseIfMatching(ownRetryPauseUntil)
                }
                return result.0
            }
            let error = classify(response: response, body: result.0)
            let providerDelay = error.retryAfter ?? 0
            if case .quotaExceeded(.dailyLimitExceeded, _) = error {
                // A daily limit cannot recover within this request. Without a
                // server deadline, permit an hourly probe in case quota changes.
                deferRequests(for: providerDelay > 0 ? providerDelay : 3600, error: error)
                throw error
            }
            let limited = response.statusCode == 429 || (response.statusCode == 403 && error.isRetryable)
            let maxInRequestWait = min(2, configuration.retryMaxDelay)
            guard canRetry, error.isRetryable, attempt < configuration.maxRetryAttempts,
                  providerDelay <= maxInRequestWait else {
                deferRequests(for: providerDelay > 0 ? providerDelay : (limited ? 30 : 0), error: error)
                if mayBeSent { throw GmailAPIError.ambiguousSendOutcome }
                throw error
            }
            let exponential = configuration.retryBaseDelay * pow(2, Double(attempt - 1))
            // Equal jitter keeps per-second rate-limit retries spaced past the
            // exhausted 1-second quota window while spreading concurrent callers.
            let rawDelay = limited ? exponential * 0.5 + jitter(exponential * 0.5) : jitter(exponential)
            let jitteredExponential = min(configuration.retryMaxDelay, max(0, rawDelay))
            let delay = max(min(maxInRequestWait, jitteredExponential), providerDelay)
            if limited || providerDelay > 0 {
                ownRetryPauseUntil = deferRequests(for: delay, error: error)
            } else {
                ownRetryPauseUntil = nil
            }
            if delay > 0 {
                try await sleep(UInt64(delay * 1_000_000_000))
            } else {
                try Task.checkCancellation()
            }
        }
    }

    public func profile() async throws -> GmailProfile {
        try await send(
            GmailAPIRequest(method: .get, path: "/users/me/profile"),
            decoding: GmailProfile.self
        )
    }

    public func listLabels() async throws -> [GmailLabel] {
        let response = try await send(
            GmailAPIRequest(method: .get, path: "/users/me/labels"),
            decoding: GmailLabelListResponse.self
        )
        return response.labels
    }

    public func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage {
        try await listMessages(
            labelID: labelID,
            query: query,
            pageToken: pageToken,
            maxResults: maxResults,
            includeSpamTrash: false
        )
    }

    public func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage {
        var queryItems = [URLQueryItem(name: "maxResults", value: "\(max(1, min(maxResults, 500)))")]
        if let labelID {
            queryItems.append(URLQueryItem(name: "labelIds", value: labelID))
        }
        if let query, !query.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if let pageToken {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        if includeSpamTrash {
            queryItems.append(URLQueryItem(name: "includeSpamTrash", value: "true"))
        }
        return try await send(
            GmailAPIRequest(
                method: .get,
                path: "/users/me/messages",
                queryItems: queryItems
            ),
            decoding: GmailMessagePage.self
        )
    }

    public func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage {
        try await getMessage(messageID: messageID, format: format, metadataHeaders: [])
    }

    public func getMessage(messageID: String, format: GmailMessageFormat,
                           metadataHeaders: [String]) async throws -> GmailMessage {
        guard !messageID.isEmpty, messageID != ".", messageID != ".." else {
            throw GmailAPIError.invalidRequest
        }
        var queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
        queryItems += metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        return try await send(
            GmailAPIRequest(
                method: .get,
                path: "/users/me/messages/\(Self.pathComponent(messageID))",
                queryItems: queryItems
            ),
            decoding: GmailMessage.self
        )
    }

    public func getThread(threadID: String, metadataHeaders: [String] = []) async throws -> GmailThread {
        guard !threadID.isEmpty, threadID != ".", threadID != ".." else {
            throw GmailAPIError.invalidRequest
        }
        var queryItems = [URLQueryItem(name: "format", value: GmailMessageFormat.metadata.rawValue)]
        queryItems += metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        return try await send(
            GmailAPIRequest(
                method: .get,
                path: "/users/me/threads/\(Self.pathComponent(threadID))",
                queryItems: queryItems
            ),
            decoding: GmailThread.self
        )
    }

    public func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        try await GmailAPIClient(transport: self).getAttachment(messageID: messageID, attachmentID: attachmentID)
    }

    /// Builds an authenticated request. The access token is intentionally kept
    /// local to this method and is never included in diagnostics.
    public func makeURLRequest(for request: GmailAPIRequest, accessToken: String) throws -> URLRequest {
        guard !accessToken.isEmpty else { throw GmailAPIError.missingAccessToken }
        var urlRequest = try URLRequest(url: url(for: request))
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        urlRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        for (name, value) in request.headers where name.caseInsensitiveCompare("authorization") != .orderedSame {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if request.body != nil, urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return urlRequest
    }

    private func classify(response: HTTPURLResponse, body: Data) -> GmailAPIError {
        let providerError = parseProviderError(from: body)
        if response.statusCode == 401 {
            return .reauthenticationRequired
        }
        if response.statusCode == 403 {
            if let reason = providerError.reason.flatMap(GmailAPIQuotaReason.init(rawValue:)) {
                return .quotaExceeded(reason: reason, retryAfter: retryAfter(from: response))
            }
            switch providerError.reason {
            case "domainPolicy": return .domainPolicy
            case "insufficientPermissions": return .insufficientPermissions
            case "accessNotConfigured": return .apiAccessNotConfigured
            case "forbidden": return .forbidden
            default: break
            }
        }
        if response.statusCode == 429 || (500 ... 599).contains(response.statusCode) {
            return .retryable(statusCode: response.statusCode, retryAfter: retryAfter(from: response))
        }
        return .httpFailure(statusCode: response.statusCode)
    }

    private func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        return Self.parseRetryAfter(value, now: now())
    }

    static func parseRetryAfter(_ value: String, now: Date) -> TimeInterval? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = TimeInterval(trimmed), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: trimmed) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }

    private func parseProviderError(from body: Data) -> (reason: String?, code: Int?) {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any]
        else { return (nil, nil) }
        let code = error["code"] as? Int
        let errors = error["errors"] as? [[String: Any]]
        let reason = errors?.compactMap { $0["reason"] as? String }.first
        return (reason, code)
    }

    private static func percentEncodeQueryComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~:@")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func pathComponent(_ value: String) -> String {
        GmailAPIPathComponentEncoder.encode(value)
    }

    /// Failures that happen before Gmail can act on a request. Any other one leaves the outcome open.
    private static let undispatchedErrorCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
        .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
        .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection,
        .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
        .clientCertificateRequired, .clientCertificateRejected
    ]

    private static func mayHaveReachedGmail(_ error: any Error) -> Bool {
        switch error {
        case let phase as GmailAPIRequestFailurePhase: phase == .postDispatch
        case let error as URLError: !undispatchedErrorCodes.contains(error.code)
        default: true
        }
    }

    private static func isSendRequest(_ request: GmailAPIRequest) -> Bool {
        request.method == .post
            && (request.path.hasSuffix("/messages/send") || request.path.hasSuffix("/drafts/send"))
    }

    private static func isDraftWriteRequest(_ request: GmailAPIRequest) -> Bool {
        (request.method == .post && request.path.hasSuffix("/drafts"))
            || (request.method == .put && request.path.contains("/drafts/"))
    }

    private static func isIdempotent(_ request: GmailAPIRequest) -> Bool {
        switch request.method {
        case .get, .put, .delete: return true
        case .post, .patch: return false
        }
    }
}

// The connector gives the backend this transport, and the backend saves drafts,
// sends mail and reads send-as aliases through it. Without these members the
// protocol's defaults answered every one of those calls with `invalidRequest`.
// The typed client already builds the requests, so the transport delegates to it.
public extension GmailAPITransport {
    /// Loads many messages through Gmail's HTTP batch endpoint.
    func getMessages(
        messageIDs: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        try await GmailAPIClient(transport: self).getMessages(
            ids: messageIDs,
            format: format,
            metadataHeaders: metadataHeaders,
            maxConcurrentRequests: maxConcurrentRequests
        )
    }

    /// Creates a Gmail draft from raw MIME source.
    func createDraft(rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        try await GmailAPIClient(transport: self).createDraft(rawMIME: rawMIME, threadID: threadID)
    }

    /// Replaces a Gmail draft's raw MIME source.
    func updateDraft(id: String, rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        try await GmailAPIClient(transport: self).updateDraft(id: id, rawMIME: rawMIME, threadID: threadID)
    }

    /// Lists Gmail drafts with their message identifiers.
    func listDrafts(maxResults: Int, pageToken: String?) async throws -> GmailDraftPage {
        try await GmailAPIClient(transport: self).listDrafts(maxResults: maxResults, pageToken: pageToken)
    }

    /// Looks up a Gmail draft and the message it holds, without the message's content.
    func getDraft(id: String) async throws -> GmailDraft {
        try await GmailAPIClient(transport: self).getDraft(id: id)
    }

    /// Deletes a Gmail draft.
    func deleteDraft(id: String) async throws {
        try await GmailAPIClient(transport: self).deleteDraft(id: id)
    }

    /// Sends an existing Gmail draft.
    func sendDraft(id: String) async throws -> GmailMessage {
        try await GmailAPIClient(transport: self).sendDraft(id: id)
    }

    /// Sends a saved draft with the final recipients, body and attachments.
    func sendDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailMessage {
        try await GmailAPIClient(transport: self).sendDraft(id: id, rawMIME: rawMIME, threadID: threadID)
    }

    /// Sends raw MIME through Gmail.
    func sendMessage(rawMIME: String, threadID: String? = nil) async throws -> GmailMessage {
        try await GmailAPIClient(transport: self).sendMessage(rawMIME: rawMIME, threadID: threadID)
    }

    /// Lists send-as aliases and signatures.
    func listSendAs() async throws -> [GmailSendAs] {
        try await GmailAPIClient(transport: self).listSendAs()
    }
}

private struct GmailLabelListResponse: Decodable {
    let labels: [GmailLabel]

    private enum CodingKeys: String, CodingKey { case labels }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        labels = try container.decodeIfPresent([GmailLabel].self, forKey: .labels) ?? []
    }
}
