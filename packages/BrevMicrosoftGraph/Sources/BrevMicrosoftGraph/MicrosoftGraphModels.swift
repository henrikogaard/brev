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

// MARK: - Mailbox scope

/// Identifies whether a Microsoft Graph call targets the signed-in primary mailbox (`/me`)
/// or an explicitly added shared/delegated mailbox (`/users/{mailbox}`).
public enum MicrosoftGraphMailboxScope: Sendable, Hashable, Codable {
    /// The signed-in user's primary mailbox (`/me/...`).
    case me
    /// A shared or delegated mailbox addressed by email/UPN (`/users/{mailbox}/...`).
    case shared(email: String)

    /// Stable local persistence key used to partition SQLite cache tables per mailbox.
    public var mailboxKey: String {
        switch self {
        case .me:
            return "me"
        case .shared(let email):
            return "shared:\(Self.normalizeEmail(email))"
        }
    }

    /// Validates and normalizes a shared mailbox address before building a Graph path.
    public static func validatedShared(email: String) throws -> MicrosoftGraphMailboxScope {
        let normalized = normalizeEmail(email)
        guard !normalized.isEmpty,
              normalized.contains("@"),
              !normalized.hasPrefix("@"),
              !normalized.hasSuffix("@"),
              !normalized.contains(where: { $0.isWhitespace || $0.isNewline }),
              !normalized.contains("/"),
              !normalized.contains("\\"),
              !normalized.contains("?"),
              !normalized.contains("#"),
              !normalized.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            throw MicrosoftGraphError.invalidMailboxAddress(email)
        }
        return .shared(email: normalized)
    }

    /// Normalizes a mailbox email/UPN for stable comparisons and SQLite keying.
    public static func normalizeEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Errors

/// Errors raised by `MicrosoftGraphClient`, `MicrosoftGraphURLValidator`, and `MicrosoftGraphBackend`.
public enum MicrosoftGraphError: Error, Sendable, Equatable, LocalizedError, IMAPFallbackEligibleError {
    /// A Graph request or pagination URL failed strict HTTPS/origin validation.
    case invalidURL(String)
    /// A redirect targeted a non-HTTPS or credential-bearing URL.
    case insecureRedirect
    /// A credentialed request attempted to redirect across origins.
    case untrustedRedirect
    /// A request exceeded the HTTP redirect hop cap.
    case tooManyRedirects
    /// No bearer token is stored or available for the account.
    case missingAccessToken
    /// Microsoft Graph rejected the access token even after refresh, or the refresh grant expired.
    case reauthenticationRequired
    /// Microsoft Graph denied access (`403 Forbidden`), e.g. missing consent or tenant policy block.
    case forbidden(code: String?, message: String?)
    /// The requested Graph folder, message, attachment, category, or shared mailbox does not exist.
    case notFound(String)
    /// Microsoft Graph throttled the request (`429 Too Many Requests`).
    case rateLimited(retryAfter: TimeInterval?)
    /// Microsoft Graph returned a 5xx server error.
    case serverError(statusCode: Int, code: String?)
    /// Microsoft Graph returned an unexpected HTTP status.
    case httpError(statusCode: Int, code: String?, message: String?)
    /// The HTTP response body could not be decoded as expected Graph JSON or raw MIME.
    case invalidResponse
    /// A transport-level connectivity failure occurred.
    case networkFailure
    /// A send was dispatched but not confirmed. The mail may have been delivered, so it must not be resent automatically.
    case deliveryOutcomeUnknown
    /// The supplied shared mailbox email address is malformed.
    case invalidMailboxAddress(String)
    /// The stored `@odata.deltaLink` expired (`410 Gone`) and requires a fresh full sync.
    case syncTokenExpired
    /// The local SQLite cache reported a persistence error.
    case storeFailure(String)

    /// Indicates whether a native Graph setup failure may fall back explicitly to Microsoft IMAP/XOAUTH2.
    public var isIMAPFallbackEligible: Bool {
        switch self {
        case .forbidden:
            return true
        default:
            return false
        }
    }

    /// Safe user-facing localized error description.
    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Brev couldn't ask Microsoft 365 for this. Try again.", bundle: .module)
        case .insecureRedirect:
            return String(localized: "Microsoft 365 sent Brev on to an address that isn't secure.", bundle: .module)
        case .untrustedRedirect:
            return String(localized: "Microsoft 365 sent Brev on to another server.", bundle: .module)
        case .tooManyRedirects:
            return String(localized: "Microsoft 365 kept sending Brev on to new addresses.", bundle: .module)
        case .missingAccessToken:
            return String(
                localized: "Brev can't use your Microsoft 365 sign-in right now. Sign in to the account again in Settings → Accounts.",
                bundle: .module
            )
        case .reauthenticationRequired:
            return String(localized: "Your Microsoft 365 sign-in has expired. Sign in again to continue.", bundle: .module)
        case .forbidden(_, let message):
            if let message, !message.isEmpty {
                return message
            }
            return String(localized: "Microsoft 365 doesn't allow this in this mailbox.", bundle: .module)
        case .notFound:
            return String(localized: "Brev can't find this any more. It may have been moved or deleted.", bundle: .module)
        case .rateLimited(let retryAfter):
            if let retryAfter {
                return String(
                    localized: "Microsoft 365 asked Brev to wait. Try again in \(Int(retryAfter.rounded())) seconds.",
                    bundle: .module
                )
            }
            return String(localized: "Microsoft 365 asked Brev to wait. Try again later.", bundle: .module)
        case .serverError(let statusCode, _):
            return String(localized: "Microsoft 365 isn't available right now (error \(statusCode)).", bundle: .module)
        case .httpError(let statusCode, _, _):
            return String(localized: "Microsoft 365 refused the request (error \(statusCode)).", bundle: .module)
        case .invalidResponse:
            return String(localized: "Microsoft 365 sent an answer Brev couldn't read.", bundle: .module)
        case .networkFailure:
            return String(localized: "Brev couldn't reach Microsoft 365. Check the connection.", bundle: .module)
        case .deliveryOutcomeUnknown:
            return String(
                localized: "The message may already be sent, but Microsoft 365 never confirmed it. Look in Sent before you try again.",
                bundle: .module
            )
        case .invalidMailboxAddress:
            return String(localized: "Enter a valid address for the shared mailbox.", bundle: .module)
        case .syncTokenExpired:
            return String(localized: "Brev has to get this mailbox again. Refresh it.", bundle: .module)
        case .storeFailure:
            return String(
                localized: "Brev couldn't save mail on this device. Check that there is free space, and try again.",
                bundle: .module
            )
        }
    }
}

// MARK: - Date parsing

/// Thread-safe ISO 8601 timestamp parser/formatter for Microsoft Graph date fields.
public enum MicrosoftGraphDateParser {
    /// Parses a Graph ISO 8601 timestamp with or without fractional seconds.
    public static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let date = ISO8601Time.date(from: trimmed) {
            return date
        }

        // Microsoft Graph occasionally returns 7-digit fractional seconds (.1234567Z)
        // which older Foundation ISO8601DateFormatter builds reject if >3 fractional digits.
        return truncateFractionalSecondsToMilliseconds(trimmed).flatMap(ISO8601Time.date)
    }

    /// Formats a `Date` as an ISO 8601 UTC timestamp string suitable for Graph queries.
    public static func format(_ date: Date) -> String {
        ISO8601Time.string(from: date)
    }

    private static func truncateFractionalSecondsToMilliseconds(_ value: String) -> String? {
        guard let dotIndex = value.firstIndex(of: ".") else { return nil }
        let afterDot = value.index(after: dotIndex)
        var fractionEnd = afterDot
        while fractionEnd < value.endIndex, value[fractionEnd].isNumber {
            fractionEnd = value.index(after: fractionEnd)
        }
        let fraction = value[afterDot ..< fractionEnd]
        guard fraction.count > 3 else { return nil }
        let ms = fraction.prefix(3)
        return String(value[..<afterDot]) + String(ms) + String(value[fractionEnd...])
    }
}

// MARK: - Graph API error envelope

/// Structured Microsoft Graph error response envelope (`{"error": {"code": ..., "message": ...}}`).
public struct MicrosoftGraphAPIErrorEnvelope: Sendable, Hashable, Codable {
    /// Nested Graph error details.
    public struct Body: Sendable, Hashable, Codable {
        /// Machine-readable Graph error code (e.g. `InvalidAuthenticationToken`, `ErrorAccessDenied`, `SyncStateNotFound`).
        public let code: String?
        /// Human-readable diagnostic message from Graph.
        public let message: String?

        /// Creates a Graph error body.
        public init(code: String? = nil, message: String? = nil) {
            self.code = code
            self.message = message
        }
    }

    /// Top-level error payload.
    public let error: Body?

    /// Creates a Graph error envelope.
    public init(error: Body?) {
        self.error = error
    }
}

// MARK: - Delta removed marker

/// Marker attached to deleted items in Microsoft Graph `/delta` responses (`@removed`).
public struct MicrosoftGraphRemovedMarker: Sendable, Hashable, Codable {
    /// Reason reported by Graph (`"deleted"` or `"changed"`).
    public let reason: String?

    /// Creates a removed marker.
    public init(reason: String? = nil) {
        self.reason = reason
    }
}

// MARK: - Paged & delta response

/// Generic Microsoft Graph collection response with `@odata.nextLink` and `@odata.deltaLink`.
public struct MicrosoftGraphPagedResponse<Element: Sendable & Codable>: Sendable, Codable {
    /// Items in the current page.
    public let value: [Element]
    /// Continuation URL for the next page, when present.
    public let nextLink: String?
    /// Delta token URL returned on the final page of a `/delta` call.
    public let deltaLink: String?

    /// Creates a Graph collection page.
    public init(
        value: [Element],
        nextLink: String? = nil,
        deltaLink: String? = nil
    ) {
        self.value = value
        self.nextLink = nextLink
        self.deltaLink = deltaLink
    }

    private enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
        case deltaLink = "@odata.deltaLink"
    }

    /// Decodes a Graph collection page, defaulting absent `value` arrays to empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent([Element].self, forKey: .value) ?? []
        nextLink = try container.decodeIfPresent(String.self, forKey: .nextLink)
        deltaLink = try container.decodeIfPresent(String.self, forKey: .deltaLink)
    }
}

// MARK: - User profile

/// Microsoft Graph user profile (`GET /me` or `GET /users/{mailbox}`).
public struct MicrosoftGraphUserProfile: Sendable, Hashable, Codable {
    /// Stable Entra object identifier.
    public let id: String
    /// User display name.
    public let displayName: String?
    /// Primary SMTP address when populated.
    public let mail: String?
    /// User principal name (UPN), used as fallback email when `mail` is absent.
    public let userPrincipalName: String?

    /// Creates a Graph user profile.
    public init(
        id: String,
        displayName: String? = nil,
        mail: String? = nil,
        userPrincipalName: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.mail = mail
        self.userPrincipalName = userPrincipalName
    }

    /// Effective normalized email address derived from `mail` or `userPrincipalName`.
    public var effectiveEmail: String? {
        if let mail = mail?.trimmingCharacters(in: .whitespacesAndNewlines), !mail.isEmpty {
            return mail
        }
        if let upn = userPrincipalName?.trimmingCharacters(in: .whitespacesAndNewlines), !upn.isEmpty {
            return upn
        }
        return nil
    }
}

// MARK: - Mail folders

/// Microsoft Graph `mailFolder` resource.
public struct MicrosoftGraphMailFolder: Sendable, Hashable, Codable, Identifiable {
    /// Stable Graph folder identifier.
    public let id: String
    /// Folder display name.
    public let displayName: String?
    /// Parent folder identifier, when nested.
    public let parentFolderId: String?
    /// Number of child folders.
    public let childFolderCount: Int?
    /// Number of unread messages in the folder.
    public let unreadItemCount: Int?
    /// Total message count in the folder.
    public let totalItemCount: Int?
    /// Whether Exchange marks the folder hidden.
    public let isHidden: Bool?
    /// Optional Exchange well-known folder name (`inbox`, `sentitems`, `drafts`, `deleteditems`, `junkemail`, `archive`).
    public let wellKnownName: String?
    /// Present on deleted folder tombstones in `mailFolders/delta`.
    public let removed: MicrosoftGraphRemovedMarker?

    /// Creates a Graph mail folder model.
    public init(
        id: String,
        displayName: String? = nil,
        parentFolderId: String? = nil,
        childFolderCount: Int? = nil,
        unreadItemCount: Int? = nil,
        totalItemCount: Int? = nil,
        isHidden: Bool? = nil,
        wellKnownName: String? = nil,
        removed: MicrosoftGraphRemovedMarker? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.parentFolderId = parentFolderId
        self.childFolderCount = childFolderCount
        self.unreadItemCount = unreadItemCount
        self.totalItemCount = totalItemCount
        self.isHidden = isHidden
        self.wellKnownName = wellKnownName
        self.removed = removed
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case parentFolderId
        case childFolderCount
        case unreadItemCount
        case totalItemCount
        case isHidden
        case wellKnownName
        case removed = "@removed"
    }

    /// Maps Exchange well-known names and standard folder titles onto Brev's semantic `FolderRole`.
    public var folderRole: FolderRole {
        if let wellKnown = wellKnownName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let mapped = Self.role(forWellKnownName: wellKnown) {
            return mapped
        }
        if let mappedID = Self.role(forWellKnownName: id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return mappedID
        }
        let normalizedName = (displayName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalizedName {
        case "inbox", "innboks":
            return .inbox
        case "sent items", "sent", "sendte elementer":
            return .sent
        case "drafts", "utkast", "kladd":
            return .drafts
        case "deleted items", "trash", "slettede elementer":
            return .trash
        case "junk email", "junk", "spam", "søppelpost":
            return .spam
        case "archive", "arkiv":
            return .archive
        default:
            return .custom
        }
    }

    /// Converts this Graph folder into Brev's provider-neutral `Folder` domain model.
    public func toDomainFolder(knownFolderIDs: Set<String> = []) -> Folder {
        let resolvedParentID: String? = if let parentFolderId, knownFolderIDs.contains(parentFolderId) {
            parentFolderId
        } else {
            nil
        }
        return Folder(
            id: id,
            name: displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? (displayName ?? id)
                : id,
            role: folderRole,
            parentID: resolvedParentID,
            unreadCount: max(0, unreadItemCount ?? 0),
            totalCount: max(0, totalItemCount ?? 0)
        )
    }

    /// Well-known names Brev resolves to folder IDs, because display names follow the mailbox language.
    public static let wellKnownNames = ["inbox", "sentitems", "drafts", "deleteditems", "junkemail", "archive"]

    /// Maps a Microsoft Graph well-known folder name to `FolderRole`.
    public static func role(forWellKnownName name: String) -> FolderRole? {
        switch name {
        case "inbox":
            return .inbox
        case "sentitems":
            return .sent
        case "drafts":
            return .drafts
        case "deleteditems":
            return .trash
        case "junkemail":
            return .spam
        case "archive":
            return .archive
        default:
            return nil
        }
    }
}

extension Folder {
    /// Applies resolved well-known folder IDs, which outrank localized or user-chosen display names.
    ///
    /// A folder that only looks like a role by name becomes `.custom` once another folder owns that role.
    func applyingWellKnownFolderIDs(_ folderIDsByName: [String: String]) -> Folder {
        var resolvedRole = role
        for (name, folderID) in folderIDsByName {
            guard let knownRole = MicrosoftGraphMailFolder.role(forWellKnownName: name) else { continue }
            if folderID == id {
                resolvedRole = knownRole
                break
            }
            if knownRole == role {
                resolvedRole = .custom
            }
        }
        return Folder(
            id: id,
            name: name,
            role: resolvedRole,
            parentID: parentID,
            unreadCount: unreadCount,
            totalCount: totalCount
        )
    }
}

// MARK: - Recipients, body, flags, headers, attachments

/// Microsoft Graph `emailAddress` value.
public struct MicrosoftGraphEmailAddress: Sendable, Hashable, Codable {
    /// Display name when provided.
    public let name: String?
    /// Email address.
    public let address: String?

    /// Creates an email address value.
    public init(name: String? = nil, address: String? = nil) {
        self.name = name
        self.address = address
    }

    /// Converts to Brev's `Correspondent` model.
    public func toCorrespondent() -> Correspondent {
        let trimmedAddress = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName: String? = if let trimmedName, !trimmedName.isEmpty, trimmedName != trimmedAddress {
            trimmedName
        } else {
            nil
        }
        return Correspondent(name: effectiveName, email: trimmedAddress)
    }
}

/// Microsoft Graph `recipient` wrapper (`{"emailAddress": {...}}`).
public struct MicrosoftGraphRecipient: Sendable, Hashable, Codable {
    /// Wrapped email address.
    public let emailAddress: MicrosoftGraphEmailAddress

    /// Creates a recipient wrapper.
    public init(emailAddress: MicrosoftGraphEmailAddress) {
        self.emailAddress = emailAddress
    }

    /// Creates a Graph recipient from a Brev `Correspondent`.
    public init(correspondent: Correspondent) {
        emailAddress = MicrosoftGraphEmailAddress(
            name: correspondent.name,
            address: correspondent.email
        )
    }
}

/// Microsoft Graph `itemBody` resource.
public struct MicrosoftGraphItemBody: Sendable, Hashable, Codable {
    /// Body content type (`"html"` or `"text"`).
    public let contentType: String
    /// Body payload string.
    public let content: String

    /// Creates an item body.
    public init(contentType: String, content: String) {
        self.contentType = contentType
        self.content = content
    }
}

/// Microsoft Graph `followupFlag` resource.
public struct MicrosoftGraphFollowupFlag: Sendable, Hashable, Codable {
    /// Flag state (`"notFlagged"`, `"flagged"`, `"complete"`).
    public let flagStatus: String?

    /// Creates a follow-up flag.
    public init(flagStatus: String?) {
        self.flagStatus = flagStatus
    }

    /// Whether the message is actively flagged.
    public var isFlagged: Bool {
        flagStatus?.lowercased() == "flagged"
    }
}

/// Single RFC 5322 header exposed in Graph's `internetMessageHeaders` collection.
public struct MicrosoftGraphInternetMessageHeader: Sendable, Hashable, Codable {
    /// Header name (e.g. `In-Reply-To`, `References`, `List-Unsubscribe`).
    public let name: String
    /// Header value.
    public let value: String

    /// Creates an internet message header entry.
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// Microsoft Graph `attachment` resource (supporting `fileAttachment`, inline CIDs, etc.).
public struct MicrosoftGraphAttachment: Sendable, Hashable, Codable, Identifiable {
    /// OData attachment subtype (`#microsoft.graph.fileAttachment`, etc.).
    public let odataType: String?
    /// Graph attachment identifier.
    public let id: String
    /// Attachment filename.
    public let name: String?
    /// MIME content type.
    public let contentType: String?
    /// Attachment size in bytes.
    public let size: Int?
    /// Whether the attachment is inline (e.g. referenced via `cid:` in HTML).
    public let isInline: Bool?
    /// Content-ID used by inline `cid:` HTML references.
    public let contentId: String?
    /// Base64-encoded file payload for `fileAttachment`.
    public let contentBytes: String?

    /// Creates a Graph attachment model.
    public init(
        odataType: String? = "#microsoft.graph.fileAttachment",
        id: String,
        name: String? = nil,
        contentType: String? = nil,
        size: Int? = nil,
        isInline: Bool? = nil,
        contentId: String? = nil,
        contentBytes: String? = nil
    ) {
        self.odataType = odataType
        self.id = id
        self.name = name
        self.contentType = contentType
        self.size = size
        self.isInline = isInline
        self.contentId = contentId
        self.contentBytes = contentBytes
    }

    private enum CodingKeys: String, CodingKey {
        case odataType = "@odata.type"
        case id
        case name
        case contentType
        case size
        case isInline
        case contentId
        case contentBytes
    }

    /// Decodes `contentBytes` from base64 when present.
    public var decodedBytes: Data? {
        guard let contentBytes, !contentBytes.isEmpty else { return nil }
        return Data(base64Encoded: contentBytes, options: .ignoreUnknownCharacters)
    }

    /// Converts to Brev's `Attachment` domain model, embedding `(messageID, attachmentID)` in `resource`.
    public func toDomainAttachment(messageID: String) -> Attachment {
        let normalizedCID = contentId?
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        let effectiveCID = (normalizedCID?.isEmpty == false) ? normalizedCID : nil
        return Attachment(
            id: id,
            name: name?.isEmpty == false ? (name ?? id) : id,
            mimeType: contentType?.isEmpty == false ? (contentType ?? "application/octet-stream") : "application/octet-stream",
            sizeBytes: max(0, size ?? decodedBytes?.count ?? 0),
            isInline: isInline ?? false,
            contentID: effectiveCID,
            resource: Self.encodeResource(messageID: messageID, attachmentID: id)
        )
    }

    /// Encodes a `(messageID, attachmentID)` pair into `Attachment.resource`.
    public static func encodeResource(messageID: String, attachmentID: String) -> String {
        "\(messageID)\u{1F}\(attachmentID)"
    }

    /// Decodes a `(messageID, attachmentID)` pair from `Attachment.resource`.
    public static func decodeResource(_ resource: String?) -> (messageID: String, attachmentID: String)? {
        guard let resource else { return nil }
        let parts = resource.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }
}

// MARK: - Message

/// Microsoft Graph `message` resource.
public struct MicrosoftGraphMessage: Sendable, Hashable, Codable, Identifiable {
    /// Stable Graph message identifier (note: changes when moved between Exchange folders).
    public let id: String
    /// Exchange conversation identifier used for server-side threading.
    public let conversationId: String?
    /// Owning Graph mail folder identifier.
    public let parentFolderId: String?
    /// Message subject line.
    public let subject: String?
    /// Short body preview snippet.
    public let bodyPreview: String?
    /// ISO 8601 received timestamp.
    public let receivedDateTime: String?
    /// ISO 8601 sent timestamp.
    public let sentDateTime: String?
    /// ISO 8601 creation timestamp.
    public let createdDateTime: String?
    /// ISO 8601 last-modified timestamp.
    public let lastModifiedDateTime: String?
    /// Version of the message. Exchange assigns a new one on every change.
    public internal(set) var changeKey: String?
    /// Read status flag.
    public let isRead: Bool?
    /// Draft marker.
    public let isDraft: Bool?
    /// Whether non-inline attachments are present.
    public let hasAttachments: Bool?
    /// Follow-up flag state.
    public let flag: MicrosoftGraphFollowupFlag?
    /// Primary sender (`From`).
    public let from: MicrosoftGraphRecipient?
    /// Transport sender fallback when `from` is omitted.
    public let sender: MicrosoftGraphRecipient?
    /// `Reply-To` recipients.
    public let replyTo: [MicrosoftGraphRecipient]?
    /// `To` recipients.
    public let toRecipients: [MicrosoftGraphRecipient]?
    /// `Cc` recipients.
    public let ccRecipients: [MicrosoftGraphRecipient]?
    /// `Bcc` recipients.
    public let bccRecipients: [MicrosoftGraphRecipient]?
    /// RFC 5322 `Message-ID` header value.
    public let internetMessageId: String?
    /// Raw RFC 5322 headers when requested via `$select=internetMessageHeaders`.
    public let internetMessageHeaders: [MicrosoftGraphInternetMessageHeader]?
    /// Exchange categories assigned to the message.
    public let categories: [String]?
    /// Full message body when fetched.
    public let body: MicrosoftGraphItemBody?
    /// Attachments when expanded or attached separately.
    public let attachments: [MicrosoftGraphAttachment]?
    /// Present on deleted message tombstones in `messages/delta`.
    public let removed: MicrosoftGraphRemovedMarker?
    /// Header fields a `messages/delta` item left out because they did not change. Empty for every other source,
    /// and never contains a field that Graph sent as `null` or empty.
    var omittedHeaderFields: Set<CodingKeys> = []

    /// Creates a Graph message model.
    public init(
        id: String,
        conversationId: String? = nil,
        parentFolderId: String? = nil,
        subject: String? = nil,
        bodyPreview: String? = nil,
        receivedDateTime: String? = nil,
        sentDateTime: String? = nil,
        createdDateTime: String? = nil,
        lastModifiedDateTime: String? = nil,
        changeKey: String? = nil,
        isRead: Bool? = nil,
        isDraft: Bool? = nil,
        hasAttachments: Bool? = nil,
        flag: MicrosoftGraphFollowupFlag? = nil,
        from: MicrosoftGraphRecipient? = nil,
        sender: MicrosoftGraphRecipient? = nil,
        replyTo: [MicrosoftGraphRecipient]? = nil,
        toRecipients: [MicrosoftGraphRecipient]? = nil,
        ccRecipients: [MicrosoftGraphRecipient]? = nil,
        bccRecipients: [MicrosoftGraphRecipient]? = nil,
        internetMessageId: String? = nil,
        internetMessageHeaders: [MicrosoftGraphInternetMessageHeader]? = nil,
        categories: [String]? = nil,
        body: MicrosoftGraphItemBody? = nil,
        attachments: [MicrosoftGraphAttachment]? = nil,
        removed: MicrosoftGraphRemovedMarker? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.parentFolderId = parentFolderId
        self.subject = subject
        self.bodyPreview = bodyPreview
        self.receivedDateTime = receivedDateTime
        self.sentDateTime = sentDateTime
        self.createdDateTime = createdDateTime
        self.lastModifiedDateTime = lastModifiedDateTime
        self.changeKey = changeKey
        self.isRead = isRead
        self.isDraft = isDraft
        self.hasAttachments = hasAttachments
        self.flag = flag
        self.from = from
        self.sender = sender
        self.replyTo = replyTo
        self.toRecipients = toRecipients
        self.ccRecipients = ccRecipients
        self.bccRecipients = bccRecipients
        self.internetMessageId = internetMessageId
        self.internetMessageHeaders = internetMessageHeaders
        self.categories = categories
        self.body = body
        self.attachments = attachments
        self.removed = removed
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationId
        case parentFolderId
        case subject
        case bodyPreview
        case receivedDateTime
        case sentDateTime
        case createdDateTime
        case lastModifiedDateTime
        case changeKey
        case isRead
        case isDraft
        case hasAttachments
        case flag
        case from
        case sender
        case replyTo
        case toRecipients
        case ccRecipients
        case bccRecipients
        case internetMessageId
        case internetMessageHeaders
        case categories
        case body
        case attachments
        case removed = "@removed"
    }

    /// Best-available message timestamp (`receivedDateTime`, falling back to `sentDateTime`/`createdDateTime`).
    public var effectiveDate: Date {
        MicrosoftGraphDateParser.parse(receivedDateTime)
            ?? MicrosoftGraphDateParser.parse(sentDateTime)
            ?? MicrosoftGraphDateParser.parse(createdDateTime)
            ?? MicrosoftGraphDateParser.parse(lastModifiedDateTime)
            ?? Date(timeIntervalSince1970: 0)
    }

    /// Looks up a header value case-insensitively in `internetMessageHeaders`.
    public func internetHeaderValue(named name: String) -> String? {
        internetMessageHeaders?.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        })?.value
    }

    /// Converts this Graph message into Brev's provider-neutral `MessageHeader`.
    public func toMessageHeader(fallbackFolderID: String) -> MessageHeader {
        let resolvedFolderID = parentFolderId?.isEmpty == false ? (parentFolderId ?? fallbackFolderID) : fallbackFolderID
        let resolvedThreadID = conversationId?.isEmpty == false ? (conversationId ?? id) : id
        let resolvedFrom = (from ?? sender)?.emailAddress.toCorrespondent() ?? Correspondent(email: "")
        let parsedMessageID = Self.stripAngleBrackets(internetMessageId)
        let parsedInReplyTo = Self.stripAngleBrackets(internetHeaderValue(named: "In-Reply-To"))
        let parsedReferences: [String]? = internetHeaderValue(named: "References").map { raw in
            Self.parseReferences(raw)
        }
        let receivedDate = MicrosoftGraphDateParser.parse(receivedDateTime)
        return MessageHeader(
            id: id,
            threadID: resolvedThreadID,
            folderID: resolvedFolderID,
            from: resolvedFrom,
            replyTo: (replyTo ?? []).map { $0.emailAddress.toCorrespondent() },
            to: (toRecipients ?? []).map { $0.emailAddress.toCorrespondent() },
            cc: (ccRecipients ?? []).map { $0.emailAddress.toCorrespondent() },
            bcc: (bccRecipients ?? []).map { $0.emailAddress.toCorrespondent() },
            subject: subject ?? "",
            snippet: bodyPreview ?? "",
            date: effectiveDate,
            internalDate: receivedDate,
            isRead: isRead ?? false,
            isFlagged: flag?.isFlagged ?? false,
            isAnswered: false,
            isForwarded: false,
            hasAttachments: hasAttachments ?? false,
            flagColor: nil,
            messageID: parsedMessageID,
            inReplyTo: parsedInReplyTo,
            references: parsedReferences,
            labels: categories ?? []
        )
    }

    /// Whether a delta item lacks the fields that Graph includes with every complete message.
    var isPartial: Bool {
        !omittedHeaderFields.isDisjoint(with: [.conversationId, .parentFolderId, .receivedDateTime])
    }

    /// Converts a delta item, taking the fields it left out from the cached header.
    func toMessageHeader(fallbackFolderID: String, keeping cached: MessageHeader?) -> MessageHeader {
        let fresh = toMessageHeader(fallbackFolderID: fallbackFolderID)
        guard let cached, !omittedHeaderFields.isEmpty else { return fresh }
        func value<Value>(_ field: CodingKeys, _ keyPath: KeyPath<MessageHeader, Value>) -> Value {
            omittedHeaderFields.contains(field) ? cached[keyPath: keyPath] : fresh[keyPath: keyPath]
        }
        return MessageHeader(
            id: id,
            threadID: value(.conversationId, \.threadID),
            folderID: fresh.folderID,
            from: value(.from, \.from),
            replyTo: value(.replyTo, \.replyTo),
            to: value(.toRecipients, \.to),
            cc: value(.ccRecipients, \.cc),
            bcc: value(.bccRecipients, \.bcc),
            subject: value(.subject, \.subject),
            snippet: value(.bodyPreview, \.snippet),
            date: value(.receivedDateTime, \.date),
            internalDate: value(.receivedDateTime, \.internalDate),
            isRead: value(.isRead, \.isRead),
            isFlagged: value(.flag, \.isFlagged),
            isAnswered: cached.isAnswered,
            isForwarded: cached.isForwarded,
            hasAttachments: value(.hasAttachments, \.hasAttachments),
            flagColor: cached.flagColor,
            messageID: value(.internetMessageId, \.messageID),
            inReplyTo: fresh.inReplyTo ?? cached.inReplyTo,
            references: fresh.references ?? cached.references,
            labels: value(.categories, \.labels)
        )
    }

    /// Converts this Graph message plus fetched attachments into Brev's `MessageBody`, resolving inline `cid:` images.
    public func toMessageBody(fetchedAttachments: [MicrosoftGraphAttachment]? = nil) -> MessageBody {
        let allAttachments = fetchedAttachments ?? attachments ?? []
        let domainAttachments = allAttachments.map { $0.toDomainAttachment(messageID: id) }

        var htmlBody: String?
        var plainBody: String?
        if let body {
            if body.contentType.lowercased() == "html" {
                htmlBody = Self.inlineCIDImages(in: body.content, attachments: allAttachments)
                plainBody = (try? HTMLTextStripper.visibleText(from: Data(body.content.utf8))) ?? bodyPreview
            } else {
                plainBody = body.content
            }
        } else if let preview = bodyPreview, !preview.isEmpty {
            plainBody = preview
        }

        let unsubscribe = ListUnsubscribeOptions.parse(
            listUnsubscribe: internetHeaderValue(named: "List-Unsubscribe"),
            listUnsubscribePost: internetHeaderValue(named: "List-Unsubscribe-Post")
        )
        let isBulk = ListUnsubscribeOptions.isBulkPrecedence(
            precedence: internetHeaderValue(named: "Precedence"),
            autoSubmitted: internetHeaderValue(named: "Auto-Submitted")
        )
        let readReceipt = internetHeaderValue(named: "Disposition-Notification-To")
            .flatMap { value -> ReadReceiptRequest? in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : ReadReceiptRequest(notificationTo: trimmed)
            }
        let authResults = internetHeaderValue(named: "Authentication-Results")

        return MessageBody(
            messageID: id,
            html: htmlBody,
            plainText: plainBody,
            attachments: domainAttachments,
            listUnsubscribe: unsubscribe.methods.isEmpty ? nil : unsubscribe,
            isBulkPrecedence: isBulk,
            readReceiptRequest: readReceipt,
            readReceiptNotification: nil,
            authenticationResults: authResults
        )
    }

    /// Replaces `cid:` image references in HTML with inline `data:` URIs when inline file bytes are present.
    public static func inlineCIDImages(
        in html: String,
        attachments: [MicrosoftGraphAttachment]
    ) -> String {
        var resolved = html
        for attachment in attachments {
            guard attachment.isInline == true,
                  let rawCID = attachment.contentId?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n")),
                  !rawCID.isEmpty,
                  let base64 = attachment.contentBytes?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !base64.isEmpty
            else {
                continue
            }
            let mimeType = attachment.contentType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "application/octet-stream"
            let cleanBase64 = base64.components(separatedBy: .whitespacesAndNewlines).joined()
            let dataURI = "data:\(mimeType);base64,\(cleanBase64)"
            resolved = resolved.replacingOccurrences(
                of: "cid:\(rawCID)",
                with: dataURI,
                options: .caseInsensitive
            )
        }
        return resolved
    }

    private static func stripAngleBrackets(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseReferences(_ raw: String) -> [String] {
        raw.split(whereSeparator: \.isWhitespace)
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Exchange categories

/// Microsoft Graph `outlookCategory` (`GET/POST/PATCH/DELETE /outlook/masterCategories`).
public struct MicrosoftGraphOutlookCategory: Sendable, Hashable, Codable, Identifiable {
    /// Stable Exchange category GUID.
    public let id: String
    /// Category display name (this string is stored on `message.categories`).
    public let displayName: String
    /// Exchange preset color token (`preset0`...`preset24` or `none`).
    public let color: String?

    /// Creates an Exchange category model.
    public init(id: String, displayName: String, color: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.color = color
    }

    /// Maps this Exchange category to Brev's provider-neutral `ProviderLabel`.
    public func toProviderLabel() -> ProviderLabel {
        ProviderLabel(
            id: id,
            name: displayName,
            parentID: nil,
            kind: .user,
            visibility: .default,
            color: Self.providerColor(forPreset: color),
            counts: nil,
            allowedOperations: [
                .delete,
                .setColor,
                .applyToMessages,
                .removeFromMessages
            ]
        )
    }

    /// Maps Exchange preset names (`preset0`..`preset24`) to representative hex swatch pairs.
    public static func providerColor(forPreset preset: String?) -> ProviderLabelColor? {
        guard let preset = preset?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let hex = presetToHex[preset]
        else {
            return nil
        }
        return ProviderLabelColor(foregroundHex: "#FFFFFF", backgroundHex: hex)
    }

    /// Maps a `ProviderLabelColor` background hex to the nearest Exchange preset token (`preset0`..`preset24`).
    public static func presetName(for color: ProviderLabelColor?) -> String {
        guard let bg = color?.backgroundHex?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else {
            return "none"
        }
        if let exact = presetToHex.first(where: { $0.value.uppercased() == bg })?.key {
            return exact
        }
        return "preset7"
    }

    private static let presetToHex: [String: String] = [
        "preset0": "#D13438",
        "preset1": "#CA5010",
        "preset2": "#8E562E",
        "preset3": "#FCE100",
        "preset4": "#498205",
        "preset5": "#038387",
        "preset6": "#4F6BED",
        "preset7": "#0078D4",
        "preset8": "#8764B8",
        "preset9": "#C239B3",
        "preset10": "#7A7574",
        "preset11": "#5D5A58",
        "preset12": "#9A9A9A",
        "preset13": "#484644",
        "preset14": "#323130",
        "preset15": "#A4262C",
        "preset16": "#986F0B",
        "preset17": "#797775",
        "preset18": "#986F0B",
        "preset19": "#0B6A0B",
        "preset20": "#005B70",
        "preset21": "#004E8C",
        "preset22": "#00188F",
        "preset23": "#5C2D91",
        "preset24": "#750B1C"
    ]
}

// MARK: - Write request payloads

/// Patch payload for `PATCH /messages/{id}` (read, flag, categories, or draft updates).
public struct MicrosoftGraphMessagePatch: Sendable, Hashable, Codable {
    /// Updated read state.
    public let isRead: Bool?
    /// Updated follow-up flag state.
    public let flag: MicrosoftGraphFollowupFlag?
    /// Replacement Exchange category list.
    public let categories: [String]?
    /// Updated subject line (drafts).
    public let subject: String?
    /// Updated body (drafts).
    public let body: MicrosoftGraphItemBody?
    /// Updated `To` recipients (drafts).
    public let toRecipients: [MicrosoftGraphRecipient]?
    /// Updated `Cc` recipients (drafts).
    public let ccRecipients: [MicrosoftGraphRecipient]?
    /// Updated `Bcc` recipients (drafts).
    public let bccRecipients: [MicrosoftGraphRecipient]?

    /// Creates a message patch payload.
    public init(
        isRead: Bool? = nil,
        flag: MicrosoftGraphFollowupFlag? = nil,
        categories: [String]? = nil,
        subject: String? = nil,
        body: MicrosoftGraphItemBody? = nil,
        toRecipients: [MicrosoftGraphRecipient]? = nil,
        ccRecipients: [MicrosoftGraphRecipient]? = nil,
        bccRecipients: [MicrosoftGraphRecipient]? = nil
    ) {
        self.isRead = isRead
        self.flag = flag
        self.categories = categories
        self.subject = subject
        self.body = body
        self.toRecipients = toRecipients
        self.ccRecipients = ccRecipients
        self.bccRecipients = bccRecipients
    }
}

/// File attachment upload payload (`#microsoft.graph.fileAttachment`).
public struct MicrosoftGraphFileAttachmentUpload: Sendable, Hashable, Codable {
    /// OData attachment subtype (`#microsoft.graph.fileAttachment`).
    public let odataType: String
    /// Display filename.
    public let name: String
    /// MIME content type.
    public let contentType: String
    /// Base64-encoded file bytes.
    public let contentBytes: String
    /// Whether this attachment is inline.
    public let isInline: Bool?
    /// Optional RFC 2392 Content-ID for inline `cid:` images.
    public let contentId: String?

    /// Creates a file attachment upload payload.
    public init(
        name: String,
        contentType: String,
        data: Data,
        isInline: Bool = false,
        contentId: String? = nil
    ) {
        odataType = "#microsoft.graph.fileAttachment"
        self.name = name
        self.contentType = contentType
        contentBytes = data.base64EncodedString()
        self.isInline = isInline ? true : nil
        self.contentId = contentId
    }

    private enum CodingKeys: String, CodingKey {
        case odataType = "@odata.type"
        case name
        case contentType
        case contentBytes
        case isInline
        case contentId
    }
}

/// Message body payload used for `POST /messages` (create draft) and `POST /sendMail`.
public struct MicrosoftGraphDraftPayload: Sendable, Hashable, Codable {
    /// Subject line.
    public let subject: String
    /// HTML or text body.
    public let body: MicrosoftGraphItemBody
    /// `To` recipients.
    public let toRecipients: [MicrosoftGraphRecipient]
    /// `Cc` recipients.
    public let ccRecipients: [MicrosoftGraphRecipient]
    /// `Bcc` recipients.
    public let bccRecipients: [MicrosoftGraphRecipient]
    /// Reply threading data for a new draft. Graph's `internetMessageHeaders` only accepts custom `x-` names, so
    /// `In-Reply-To` and `References` must be set as Outlook properties.
    public let singleValueExtendedProperties: [MicrosoftGraphExtendedProperty]?
    /// Optional inline/file attachments (supported inline in `sendMail` or draft creation).
    public let attachments: [MicrosoftGraphFileAttachmentUpload]?

    /// Creates a draft or sendMail message payload.
    public init(
        subject: String,
        body: MicrosoftGraphItemBody,
        toRecipients: [MicrosoftGraphRecipient] = [],
        ccRecipients: [MicrosoftGraphRecipient] = [],
        bccRecipients: [MicrosoftGraphRecipient] = [],
        singleValueExtendedProperties: [MicrosoftGraphExtendedProperty]? = nil,
        attachments: [MicrosoftGraphFileAttachmentUpload]? = nil
    ) {
        self.subject = subject
        self.body = body
        self.toRecipients = toRecipients
        self.ccRecipients = ccRecipients
        self.bccRecipients = bccRecipients
        self.singleValueExtendedProperties = singleValueExtendedProperties
        self.attachments = attachments
    }
}

/// Single-value extended property, addressed by its Outlook property tag.
public struct MicrosoftGraphExtendedProperty: Sendable, Hashable, Codable {
    /// Property type and tag, for example `"String 0x1042"`.
    public let id: String
    /// Property value.
    public let value: String

    /// Creates an extended property.
    public init(id: String, value: String) {
        self.id = id
        self.value = value
    }

    /// `PidTagInReplyToId`, which Exchange writes as the `In-Reply-To` header.
    static func inReplyTo(_ messageID: String) -> Self { Self(id: "String 0x1042", value: messageID) }

    /// `PidTagInternetReferences`, which Exchange writes as the `References` header.
    static func references(_ messageIDs: String) -> Self { Self(id: "String 0x1039", value: messageIDs) }
}

/// Request body for `POST /sendMail`.
public struct MicrosoftGraphSendMailRequest: Sendable, Hashable, Codable {
    /// Outbound message content.
    public let message: MicrosoftGraphDraftPayload
    /// Whether Exchange should save a copy in Sent Items.
    public let saveToSentItems: Bool

    /// Creates a `sendMail` request body.
    public init(message: MicrosoftGraphDraftPayload, saveToSentItems: Bool = true) {
        self.message = message
        self.saveToSentItems = saveToSentItems
    }
}

/// Request body for `POST /mailFolders` and `PATCH /mailFolders/{id}`.
public struct MicrosoftGraphFolderWriteRequest: Sendable, Hashable, Codable {
    /// Folder display name.
    public let displayName: String

    /// Creates a folder create/rename request body.
    public init(displayName: String) {
        self.displayName = displayName
    }
}

/// Request body for `POST /messages/{id}/move` and `POST /messages/{id}/copy`.
public struct MicrosoftGraphMoveCopyRequest: Sendable, Hashable, Codable {
    /// Destination Graph folder identifier.
    public let destinationId: String

    /// Creates a move/copy destination payload.
    public init(destinationId: String) {
        self.destinationId = destinationId
    }
}

/// Request body for `POST /outlook/masterCategories` and `PATCH /outlook/masterCategories/{id}`.
public struct MicrosoftGraphCategoryWriteRequest: Sendable, Hashable, Codable {
    /// Category display name (required on create, omitted on color-only PATCH).
    public let displayName: String?
    /// Preset color name (`preset0`..`preset24` or `none`).
    public let color: String?

    /// Creates an Exchange category write request.
    public init(displayName: String? = nil, color: String? = nil) {
        self.displayName = displayName
        self.color = color
    }
}

// MARK: - Delta results & persisted account metadata

/// Result of a `mailFolders/delta` synchronization pass.
public struct MicrosoftGraphFolderDeltaResult: Sendable, Equatable {
    /// Added or updated folders.
    public let upserted: [MicrosoftGraphMailFolder]
    /// Folder IDs deleted since the previous delta token.
    public let removedIDs: [String]
    /// New `@odata.deltaLink` to persist for the next incremental pass.
    public let deltaLink: String?
    /// Page to continue from when the run stopped at the page cap before Graph returned a delta link.
    public let nextLink: String?

    /// Whether Graph listed everything. An unfinished run must not be used to remove cached folders.
    public var isComplete: Bool { nextLink == nil }

    /// Creates a folder delta result.
    public init(
        upserted: [MicrosoftGraphMailFolder],
        removedIDs: [String],
        deltaLink: String?,
        nextLink: String? = nil
    ) {
        self.upserted = upserted
        self.removedIDs = removedIDs
        self.deltaLink = deltaLink
        self.nextLink = nextLink
    }
}

/// How Graph looks for messages. It cannot combine the two in one request.
public enum MicrosoftGraphMessageQuery: Sendable, Equatable {
    /// A text search in Keyword Query Language.
    case search(String)
    /// OData conditions that must all be true. An empty list matches every message.
    case filter([String])

    var queryItems: [URLQueryItem] {
        switch self {
        case .search(let query):
            let escaped = query
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return [URLQueryItem(name: "$search", value: "\"\(escaped)\"")]
        case .filter(let conditions):
            // Graph sorts by a property only when the filter starts with it.
            return [
                URLQueryItem(
                    name: "$filter",
                    value: (["receivedDateTime ge 1900-01-01T00:00:00Z"] + conditions).joined(separator: " and ")
                ),
                URLQueryItem(name: "$orderby", value: "receivedDateTime desc")
            ]
        }
    }
}

/// Decodes a `messages/delta` item. Graph may send only the changed fields, so this records which are missing.
struct MicrosoftGraphMessageDeltaItem: Sendable, Codable {
    let message: MicrosoftGraphMessage

    private static let headerFields: Set<MicrosoftGraphMessage.CodingKeys> = [
        .conversationId, .parentFolderId, .subject, .bodyPreview, .receivedDateTime, .isRead, .hasAttachments, .flag,
        .from, .replyTo, .toRecipients, .ccRecipients, .bccRecipients, .internetMessageId, .categories
    ]

    init(from decoder: any Decoder) throws {
        var message = try MicrosoftGraphMessage(from: decoder)
        let container = try decoder.container(keyedBy: MicrosoftGraphMessage.CodingKeys.self)
        message.omittedHeaderFields = Self.headerFields.filter { !container.contains($0) }
        self.message = message
    }

    func encode(to encoder: any Encoder) throws {
        try message.encode(to: encoder)
    }
}

/// Result of a `messages/delta` synchronization pass.
public struct MicrosoftGraphMessageDeltaResult: Sendable, Equatable {
    /// Added or updated messages.
    public let upserted: [MicrosoftGraphMessage]
    /// Message IDs removed from the folder since the previous delta token.
    public let removedIDs: [String]
    /// New `@odata.deltaLink` to persist for the next incremental pass.
    public let deltaLink: String?
    /// Page to continue from when the run stopped at the page cap before Graph returned a delta link.
    public let nextLink: String?

    /// Whether Graph listed everything. An unfinished run must not be used to prune cached mail.
    public var isComplete: Bool { nextLink == nil }

    /// Creates a message delta result.
    public init(
        upserted: [MicrosoftGraphMessage],
        removedIDs: [String],
        deltaLink: String?,
        nextLink: String? = nil
    ) {
        self.upserted = upserted
        self.removedIDs = removedIDs
        self.deltaLink = deltaLink
        self.nextLink = nextLink
    }
}

/// Persisted metadata for an explicitly added shared or delegated Microsoft 365 mailbox.
public struct MicrosoftGraphSharedMailboxRecord: Sendable, Hashable, Codable, Identifiable {
    /// Stable local identifier (`shared:<normalizedEmail>`).
    public var id: String { MicrosoftGraphMailboxScope.shared(email: email).mailboxKey }
    /// Normalized shared mailbox email/UPN.
    public let email: String
    /// User-visible mailbox display name.
    public let displayName: String
    /// Timestamp when the shared mailbox was added locally.
    public let addedAt: Date

    /// Creates a shared mailbox record.
    public init(email: String, displayName: String, addedAt: Date = Date()) {
        let normalized = MicrosoftGraphMailboxScope.normalizeEmail(email)
        self.email = normalized
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = trimmedName.isEmpty ? normalized : trimmedName
        self.addedAt = addedAt
    }
}

/// Non-secret account configuration persisted for restoring a native Microsoft Graph account.
///
/// OAuth access and refresh tokens are never stored here; they live exclusively in `TokenStore` (Keychain).
public struct MicrosoftGraphAccountConfiguration: Sendable, Hashable, Codable {
    /// Stable Brev account identifier (`microsoft-graph:<email>`).
    public let accountID: String
    /// Primary mailbox email address.
    public let emailAddress: String
    /// Display name for the account.
    public let displayName: String
    /// Optional Entra subject (`oid`/`sub`).
    public let subject: String?
    /// Optional Entra tenant ID (`tid`).
    public let tenantID: String?
    /// Granted delegated Graph OAuth scopes.
    public let grantedScopes: Set<String>
    /// Shared/delegated mailboxes attached to this account.
    public let sharedMailboxes: [MicrosoftGraphSharedMailboxRecord]

    /// Creates a non-secret Microsoft Graph account configuration.
    public init(
        accountID: String,
        emailAddress: String,
        displayName: String,
        subject: String? = nil,
        tenantID: String? = nil,
        grantedScopes: Set<String> = [],
        sharedMailboxes: [MicrosoftGraphSharedMailboxRecord] = []
    ) {
        self.accountID = accountID
        self.emailAddress = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = trimmedDisplay.isEmpty ? self.emailAddress : trimmedDisplay
        self.subject = subject
        self.tenantID = tenantID
        self.grantedScopes = grantedScopes
        self.sharedMailboxes = sharedMailboxes
    }
}
