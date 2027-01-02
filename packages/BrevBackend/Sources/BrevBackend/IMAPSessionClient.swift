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

import CryptoKit
import Foundation

public protocol IMAPSessionTransport: Sendable {
    func connect(to server: MailServerSettings) async throws
    func upgradeToTLS(server: MailServerSettings) async throws
    func readLine() async throws -> String
    func readData(maxLength: Int) async throws -> Data
    /// Returns a line that has already arrived, or `nil` when the next one must be waited for.
    func bufferedLine() async -> String?
    /// Returns up to `maxLength` bytes that have already arrived, or `nil` when there are none.
    func bufferedData(maxLength: Int) async -> Data?
    func writeLine(_ line: String) async throws
    func writeData(_ data: Data) async throws
    func disconnect() async
}

public extension IMAPSessionTransport {
    /// Transports without a readable buffer always go through `readLine()`.
    func bufferedLine() async -> String? {
        nil
    }

    /// Transports without a readable buffer always go through `readData(maxLength:)`.
    func bufferedData(maxLength: Int) async -> Data? {
        _ = maxLength
        return nil
    }

    func upgradeToTLS(server: MailServerSettings) async throws {
        _ = server
        throw IMAPClientError.unsupportedTLSMode(.startTLS)
    }

    func writeData(_ data: Data) async throws {
        _ = data
        throw IMAPClientError.transport("IMAP transport does not support raw data writes.")
    }

    func readData(maxLength: Int) async throws -> Data {
        _ = maxLength
        throw IMAPClientError.transport("IMAP transport does not support raw data reads.")
    }
}

/// The connection failed after COPY was sent, so the server may have copied the
/// messages. Repeating the command could duplicate them.
public struct IMAPCopyOutcomeUnknownError: Error, Equatable, LocalizedError, Sendable {
    public init() {}

    public var errorDescription: String? {
        String(
            localized: "The messages may already have been copied. Check the destination folder before copying them again.",
            bundle: .module
        )
    }
}

public enum IMAPClientError: Error, Equatable, LocalizedError, Sendable {
    case invalidServerKind(MailServerProtocolKind)
    case unsupportedTLSMode(MailServerTLSMode)
    case unsupportedSearchCriterion(String)
    case connectionRejected(String)
    case authenticationFailed(String)
    /// Provider refused the session because too many IMAP connections are open.
    /// Distinct from credential failure so callers can retry after cooldown.
    case connectionLimitExceeded(String)
    case commandFailed(command: String, response: String)
    /// The server does not provide a safe implementation for a requested command.
    case commandNotSupported(command: String, response: String)
    case malformedResponse(String)
    case transport(String)
    /// Server sent `* BYE` — the connection was closed gracefully by the server.
    /// Distinct from a transport error so callers can apply immediate-reconnect policy.
    case serverBye(reason: String)
    /// Server replied `NO` to IDLE — mailbox does not support IDLE for this session.
    /// Callers should fall back to polling rather than retrying IDLE.
    case idleNotSupported(response: String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerKind:
            String(localized: "These settings aren't for an incoming mail server (IMAP).", bundle: .module)
        case .unsupportedTLSMode:
            String(localized: "Brev can't use the connection security chosen for this mail server.", bundle: .module)
        case .unsupportedSearchCriterion:
            String(localized: "The mail server can't search for this.", bundle: .module)
        case .connectionRejected(let response):
            String(localized: "The incoming mail server turned down the connection. (\(response))", bundle: .module)
        case .authenticationFailed:
            String(localized: "The incoming mail server didn't accept your sign-in.", bundle: .module)
        case .connectionLimitExceeded:
            String(
                localized: "Too many apps or devices are connected to this mailbox. Wait a moment and try again.",
                bundle: .module
            )
        case .commandFailed(let command, let response):
            String(localized: "The mail server answered with an error. (\(command): \(response))", bundle: .module)
        case .commandNotSupported(let command, let response):
            String(localized: "The mail server doesn't support this. (\(command): \(response))", bundle: .module)
        case .malformedResponse(let response):
            String(localized: "Brev couldn't read the mail server's answer. (\(response))", bundle: .module)
        case .transport(let message):
            String(
                localized: "Couldn't reach the mail server. Check your internet connection and try again. (\(message))",
                bundle: .module
            )
        case .serverBye(let reason):
            String(localized: "The mail server closed the connection. (\(reason))", bundle: .module)
        case .idleNotSupported(let response):
            String(localized: "The mail server can't tell Brev about new mail right away. (\(response))", bundle: .module)
        }
    }

    /// Returns `true` when an IMAP server response indicates a concurrent-session
    /// / connection-slot limit rather than bad credentials.
    public static func isConnectionLimitResponse(_ response: String) -> Bool {
        let uppercased = response.uppercased()
        // Gmail
        if uppercased.contains("TOO MANY SIMULTANEOUS CONNECTIONS") {
            return true
        }
        // Generic / provider variants
        if uppercased.contains("TOO MANY CONNECTIONS") {
            return true
        }
        if uppercased.contains("MAXIMUM NUMBER OF CONNECTIONS") {
            return true
        }
        if uppercased.contains("CONNECTION LIMIT") {
            return true
        }
        if uppercased.contains("CONNECTIONLIMIT") {
            return true
        }
        if uppercased.contains("MAX CONNECTIONS") {
            return true
        }
        if uppercased.contains("EXCEEDED THE CONNECTION") {
            return true
        }
        if uppercased.contains("TOO MANY OPEN CONNECTIONS") {
            return true
        }
        // Common IMAP response-code style
        if uppercased.contains("[UNAVAILABLE]") && uppercased.contains("CONNECTION") {
            return true
        }
        return false
    }

    /// Suggested cooldown before retrying after a connection-limit response.
    public static let connectionLimitRetryCooldownNanoseconds: UInt64 = 45_000_000_000

    /// Maps a tagged `NO` login/authenticate response to the most specific client error.
    static func authenticationOrConnectionLimitFailed(_ response: String) -> IMAPClientError {
        if isConnectionLimitResponse(response) {
            return .connectionLimitExceeded(response)
        }
        return .authenticationFailed(response)
    }
}

public struct IMAPAppendResult: Sendable, Hashable {
    public let uidValidity: Int?
    public let uid: Int?

    public init(uidValidity: Int? = nil, uid: Int? = nil) {
        self.uidValidity = uidValidity
        self.uid = uid
    }

    static func parse(from taggedResponse: String) -> IMAPAppendResult {
        // Search and slice the same string (see parseRawFlags): `uppercased()`
        // can change UTF-8 length, so indices from it must not slice the original.
        guard let markerRange = taggedResponse.range(of: "[APPENDUID ", options: .caseInsensitive) else {
            return IMAPAppendResult()
        }
        let payloadStart = markerRange.upperBound
        guard let payloadEnd = taggedResponse[payloadStart...].firstIndex(of: "]") else {
            return IMAPAppendResult()
        }
        let payload = taggedResponse[payloadStart ..< payloadEnd]
        let tokens = payload.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 2 else {
            return IMAPAppendResult()
        }
        return IMAPAppendResult(
            uidValidity: Int(tokens[0]),
            uid: Int(tokens[1])
        )
    }
}

struct IMAPLineBuffer: Sendable {
    /// Consumed bytes stay in place until at least this many can be dropped at once.
    private static let compactionThreshold = 64 * 1024

    private var storage = Data()
    /// Offset of the first byte that is not consumed yet.
    private var readOffset = 0
    /// Offset up to which there is no line terminator, so a long line that
    /// arrives in many reads is searched only once.
    private var searchOffset = 0

    /// Bytes buffered but not yet consumed as a line. Lets the reader bound
    /// memory when a server streams without a line terminator (MailTransportLimits).
    var pendingByteCount: Int { storage.count - readOffset }

    mutating func append(_ data: Data) {
        storage.append(data)
    }

    /// Returns the next complete line, or `nil` when more bytes are needed.
    /// Bytes that are not UTF-8 are replaced, because a dropped line would look
    /// the same as a missing one and leave the reader waiting for the server.
    mutating func takeLine() -> String? {
        guard let terminator = nextTerminator() else {
            searchOffset = storage.count
            return nil
        }
        let line = storage.withUnsafeBytes { bytes in
            String(decoding: bytes[readOffset ..< terminator.lowerBound], as: UTF8.self)
        }
        consume(through: terminator.upperBound)
        return line
    }

    mutating func takeData(maxLength: Int) -> Data? {
        guard maxLength > 0, pendingByteCount > 0 else { return nil }
        let end = readOffset + min(maxLength, pendingByteCount)
        let data = storage.withUnsafeBytes { Data($0[readOffset ..< end]) }
        consume(through: end)
        return data
    }

    /// The first CRLF, or the first bare LF when no CRLF has arrived.
    private func nextTerminator() -> Range<Int>? {
        storage.withUnsafeBytes { bytes -> Range<Int>? in
            guard let base = bytes.baseAddress else { return nil }
            var bareLineFeed: Int?
            var cursor = max(readOffset, searchOffset)
            while cursor < bytes.count,
                  let match = memchr(base + cursor, 10, bytes.count - cursor) {
                let index = UnsafeRawPointer(match) - base
                if index > readOffset, bytes[index - 1] == 13 {
                    return index - 1 ..< index + 1
                }
                bareLineFeed = bareLineFeed ?? index
                cursor = index + 1
            }
            return bareLineFeed.map { $0 ..< $0 + 1 }
        }
    }

    private mutating func consume(through offset: Int) {
        readOffset = offset
        if readOffset == storage.count {
            if storage.count > Self.compactionThreshold {
                storage = Data()
            } else {
                storage.removeAll(keepingCapacity: true)
            }
            readOffset = 0
        } else if readOffset >= Self.compactionThreshold, readOffset >= storage.count / 2 {
            storage.removeSubrange(storage.startIndex ..< storage.startIndex + readOffset)
            readOffset = 0
        }
        searchOffset = readOffset
    }
}

enum IMAPMailboxNameCodec {
    static func decode(_ value: String) -> String {
        var result = ""
        var index = value.startIndex

        while index < value.endIndex {
            guard value[index] == "&" else {
                result.append(value[index])
                value.formIndex(after: &index)
                continue
            }

            let sequenceStart = index
            let encodedStart = value.index(after: index)
            guard let end = value[encodedStart...].firstIndex(of: "-") else {
                result.append(value[index])
                value.formIndex(after: &index)
                continue
            }

            if encodedStart == end {
                result.append("&")
            } else {
                let encoded = String(value[encodedStart ..< end])
                result += decodeShiftedSequence(encoded)
                    ?? String(value[sequenceStart ... end])
            }
            index = value.index(after: end)
        }

        return result
    }

    static func encode(_ value: String) -> String {
        var result = ""
        var shifted = ""

        func flushShifted() {
            guard !shifted.isEmpty else { return }
            result += "&\(encodeShiftedSequence(shifted))-"
            shifted = ""
        }

        for character in value {
            if isDirectASCII(character) {
                flushShifted()
                if character == "&" {
                    result += "&-"
                } else {
                    result.append(character)
                }
            } else {
                shifted.append(character)
            }
        }
        flushShifted()
        return result
    }

    private static func decodeShiftedSequence(_ value: String) -> String? {
        var base64 = value.replacingOccurrences(of: ",", with: "/")
        while !base64.count.isMultiple(of: 4) {
            base64.append("=")
        }
        guard let data = Data(base64Encoded: base64),
              let decoded = String(data: data, encoding: .utf16BigEndian)
        else {
            return nil
        }
        return decoded
    }

    private static func encodeShiftedSequence(_ value: String) -> String {
        let data = value.data(using: .utf16BigEndian) ?? Data()
        return data.base64EncodedString()
            .replacingOccurrences(of: "/", with: ",")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func isDirectASCII(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first
        else {
            return false
        }
        return scalar.value >= 0x20 && scalar.value <= 0x7E
    }
}

public struct IMAPFolderListing: Sendable, Hashable {
    public let path: String
    public let displayName: String
    public let delimiter: String
    public let flags: Set<String>
    public let role: FolderRole
    /// Populated only when the listing was fetched with unread counts
    /// (`loginAndListFolders(..., includingUnreadCounts: true)`); zero otherwise.
    public let totalCount: Int
    public let unreadCount: Int

    public init(
        path: String,
        displayName: String,
        delimiter: String,
        flags: Set<String>,
        role: FolderRole,
        totalCount: Int = 0,
        unreadCount: Int = 0
    ) {
        self.path = path
        self.displayName = displayName
        self.delimiter = delimiter
        self.flags = flags
        self.role = role
        self.totalCount = totalCount
        self.unreadCount = unreadCount
    }

    /// A copy of this listing carrying server-reported STATUS counts.
    func withCounts(totalCount: Int, unreadCount: Int) -> IMAPFolderListing {
        IMAPFolderListing(
            path: path,
            displayName: displayName,
            delimiter: delimiter,
            flags: flags,
            role: role,
            totalCount: totalCount,
            unreadCount: unreadCount
        )
    }

    public static func parse(_ line: String) -> IMAPFolderListing? {
        guard line.hasPrefix("* "),
              line.range(of: " LIST ", options: .caseInsensitive) != nil
        else { return nil }
        guard let flagsOpen = line.firstIndex(of: "("),
              let flagsClose = line[flagsOpen...].firstIndex(of: ")")
        else {
            return nil
        }

        let flags = parseFlags(String(line[line.index(after: flagsOpen) ..< flagsClose]))
        var index = line.index(after: flagsClose)
        guard let delimiter = parseToken(in: line, from: &index),
              let path = parseToken(in: line, from: &index)
        else {
            return nil
        }
        let normalizedDelimiter = delimiter.uppercased() == "NIL" ? "" : delimiter
        let decodedPath = IMAPMailboxNameCodec.decode(path)
        return IMAPFolderListing(
            path: decodedPath,
            displayName: displayName(for: decodedPath, delimiter: normalizedDelimiter),
            delimiter: normalizedDelimiter,
            flags: flags,
            role: role(for: decodedPath, flags: flags)
        )
    }

    private static func parseFlags(_ rawFlags: String) -> Set<String> {
        Set(rawFlags.split(whereSeparator: \.isWhitespace).map { flag in
            flag.trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
                .lowercased()
        })
    }

    fileprivate static func parseToken(in line: String, from index: inout String.Index) -> String? {
        skipSpaces(in: line, from: &index)
        guard index < line.endIndex else { return nil }

        if line[index] == "\"" {
            line.formIndex(after: &index)
            var value = ""
            while index < line.endIndex {
                let character = line[index]
                line.formIndex(after: &index)
                if character == "\"" {
                    return value
                }
                if character == "\\", index < line.endIndex {
                    value.append(line[index])
                    line.formIndex(after: &index)
                } else {
                    value.append(character)
                }
            }
            return nil
        }

        let start = index
        while index < line.endIndex, !line[index].isWhitespace {
            line.formIndex(after: &index)
        }
        return String(line[start ..< index])
    }

    private static func skipSpaces(in line: String, from index: inout String.Index) {
        while index < line.endIndex, line[index].isWhitespace {
            line.formIndex(after: &index)
        }
    }

    private static func displayName(for path: String, delimiter: String) -> String {
        guard !delimiter.isEmpty else { return path }
        return path.components(separatedBy: delimiter).last ?? path
    }

    // Provider folder names by role (lower-cased). The IMAP special-use
    // attribute (RFC 6154, e.g. `\Sent`) is matched first; these cover servers
    // that don't advertise special-use, where role detection by name is the
    // only signal. Missing the Sent folder here means the Sent copy is never
    // filed (#194) — Gmail's "Sent Mail" and Outlook's "Sent Items" both used
    // to fall through to `.custom`.
    static let sentFolderNames: Set<String> = ["sent", "sent mail", "sent messages", "sent items", "sendt e-post", "sendt"]
    static let draftsFolderNames: Set<String> = ["drafts", "draft", "utkast"]
    static let englishTrashFolderNames: Set<String> = ["trash", "deleted messages", "deleted items", "deleted", "bin"]
    static let trashFolderNames: Set<String> = englishTrashFolderNames.union([
        // Norwegian and Danish
        "papirkurv", "papirkorg", "slettet", "slettede", "slettede elementer", "slettede meldinger",
        "slettet post", "slettede beskeder", "sletta element",
        // Swedish
        "papperskorg", "papperskorgen", "borttaget", "borttagna objekt", "borttagna meddelanden",
        // German
        "papierkorb", "gelöscht", "gelöschte elemente", "gelöschte objekte", "gelöschte nachrichten",
    ])
    // "Søppel" is left out: clients use it for both Junk and Trash.
    static let englishJunkFolderNames: Set<String> = ["junk", "spam", "junk e-mail", "junk email", "bulk mail"]
    static let junkFolderNames: Set<String> = englishJunkFolderNames.union([
        // Norwegian and Danish
        "søppelpost", "søppel-e-post", "nettsøppel", "uønsket e-post", "uønsket epost", "uønsket post", "uønsket mail",
        // Swedish
        "skräppost", "skräp",
        // German
        "junk-e-mail", "junk-mail", "spamverdacht", "spam-verdacht",
    ])
    static let archiveFolderNames: Set<String> = ["archive", "archives", "arkiv"]
    static let allMailFolderNames: Set<String> = [
        "all mail", "all messages", "all",
    ]

    /// Trash and Junk are one folder each, so deleted and junk mail has one place to go. The folder the
    /// server flags wins, then the English names, then the first translated name.
    static func isPrimary(_ listing: IMAPFolderListing, in listings: [IMAPFolderListing]) -> Bool {
        let flag: String
        let englishNames: Set<String>
        switch listing.role {
        case .trash: (flag, englishNames) = ("trash", englishTrashFolderNames)
        case .spam: (flag, englishNames) = ("junk", englishJunkFolderNames)
        default: return true
        }
        let candidates = listings.filter { $0.role == listing.role }
        let primary = candidates.first { $0.flags.contains(flag) }
            ?? candidates.first { englishNames.contains(nameComponents(of: $0.path).last ?? "") }
            ?? candidates.first
        return primary?.path == listing.path
    }

    private static func nameComponents(of path: String) -> [String] {
        path.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "/."))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func role(for path: String, flags: Set<String>) -> FolderRole {
        let lowercasedPath = path.lowercased()
        let components = nameComponents(of: path)
        let lastComponent = components.last ?? lowercasedPath
        // Name-based fallback matching should only promote top-level folders
        // (or immediate children of `INBOX` / `[Gmail]`), never deep custom
        // subfolders such as `Arkiv/Archive` unless the server advertised the
        // RFC 6154 special-use flag explicitly.
        let allowsNameFallback = components.count <= 1
            ||
            (components
                .count == 2 && (components[0] == "inbox" || components[0] == "[gmail]" || components[0] == "[google mail]"))

        if lowercasedPath == "inbox" { return .inbox }
        if flags.contains("sent") || (allowsNameFallback && sentFolderNames.contains(lastComponent)) { return .sent }
        if flags.contains("drafts") || (allowsNameFallback && draftsFolderNames.contains(lastComponent)) { return .drafts }
        if flags.contains("trash") || (allowsNameFallback && trashFolderNames.contains(lastComponent)) { return .trash }
        if flags.contains("junk") || (allowsNameFallback && junkFolderNames.contains(lastComponent)) { return .spam }
        if flags.contains("archive") || (allowsNameFallback && archiveFolderNames.contains(lastComponent)) { return .archive }
        if flags.contains("all") || (allowsNameFallback && allMailFolderNames.contains(lastComponent)) { return .allMail }
        if flags.contains("starred") || (allowsNameFallback && lastComponent == "starred") { return .starred }
        // Gmail's \Important is a message label, not a mailbox role. Keep the
        // listing custom so the label remains available through X-GM-LABELS
        // without inventing a folder semantic that the UI cannot act on.
        return .custom
    }
}

/// The IMAP extension atoms a server advertised (RFC 3501 §7.2.1). Captured from
/// the greeting and from what the server sends while signing in. Brev asks for the
/// list itself only before it would refuse a targeted expunge.
public struct IMAPServerCapabilities: Sendable, Hashable {
    /// Upper-cased capability atoms, e.g. `IMAP4REV1`, `CONDSTORE`, `X-GM-EXT-1`.
    public let atoms: Set<String>

    public init(atoms: Set<String> = []) {
        self.atoms = atoms
    }

    /// Case-insensitive membership test.
    public func contains(_ atom: String) -> Bool {
        atoms.contains(atom.uppercased())
    }

    /// `X-GM-EXT-1`: Gmail's IMAP extensions (`X-GM-LABELS`, `X-GM-THRID`,
    /// `X-GM-MSGID`, `X-GM-RAW`).
    public var supportsGmailExtensions: Bool {
        contains("X-GM-EXT-1")
    }

    /// `UIDPLUS`: the RFC 4315 capability required for UID-targeted expunge.
    public var supportsUIDPlus: Bool {
        contains("UIDPLUS")
    }

    /// `CONDSTORE`: the RFC 4551 capability for mod-sequence delta sync.
    /// Servers without it reject `SELECT ... (CONDSTORE)`, so callers must
    /// omit the modifier.
    public var supportsCONDSTORE: Bool {
        contains("CONDSTORE")
    }

    /// Parses one response line. Recognises `* CAPABILITY …`, and the
    /// `[CAPABILITY …]` response code on `* OK` or a tagged `OK`.
    /// Returns nil for any other line.
    public static func parse(responseLine line: String) -> IMAPServerCapabilities? {
        let uppercased = line.uppercased()
        if let range = uppercased.range(of: "* CAPABILITY ", options: .anchored) {
            return IMAPServerCapabilities(atoms: atoms(in: uppercased[range.upperBound...]))
        }
        guard let codeStart = uppercased.range(of: "[CAPABILITY "),
              let codeEnd = uppercased[codeStart.upperBound...].firstIndex(of: "]")
        else {
            return nil
        }
        // Only trust the response code on a status line, never inside FETCH data.
        let prefix = uppercased[..<codeStart.lowerBound]
        guard prefix.hasPrefix("* OK ") || prefix.range(of: #"^[A-Z0-9]+ OK "#, options: .regularExpression) != nil else {
            return nil
        }
        return IMAPServerCapabilities(atoms: atoms(in: uppercased[codeStart.upperBound ..< codeEnd]))
    }

    private static func atoms(in text: Substring) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}

public struct IMAPMessageListing: Sendable, Hashable {
    private static let maximumSnippetCharacters = 500

    public let uid: Int
    public let messageID: String
    /// RFC 5322 `In-Reply-To` from the ENVELOPE, when the message has one.
    /// Brev derives conversations from this link; see ADR-0052.
    public let inReplyTo: String?
    /// Ancestor identifiers from the RFC 5322 `References` field, fetched via
    /// `BODY.PEEK[HEADER.FIELDS (REFERENCES)]` (ADR-0074). `nil` means the
    /// attribute was absent from the FETCH response; an empty array means the
    /// field is known absent. Elements are bare identifier tokens.
    public let references: [String]?
    /// RFC 5322 `Reply-To` recipients advertised by the ENVELOPE.
    public let replyTo: [Correspondent]
    public let subject: String
    public let snippet: String
    public let from: Correspondent
    public let to: [Correspondent]
    public let cc: [Correspondent]
    public let bcc: [Correspondent]
    public let date: Date
    /// Server-recorded receive timestamp from IMAP `INTERNALDATE`, when returned.
    /// Kept separate from `date` (the sender's RFC 5322 `Date:` header used for display).
    public let internalDate: Date?
    public let isRead: Bool
    public let isFlagged: Bool
    public let isAnswered: Bool
    /// Gmail `X-GM-LABELS` values in server order, decoded from modified
    /// UTF-7. System labels keep their backslash prefix (`\Inbox`). Empty
    /// when the server did not return the attribute.
    public let labels: [String]

    public init(
        uid: Int,
        messageID: String,
        inReplyTo: String? = nil,
        references: [String]? = nil,
        replyTo: [Correspondent] = [],
        subject: String,
        snippet: String = "",
        from: Correspondent,
        to: [Correspondent],
        cc: [Correspondent],
        bcc: [Correspondent],
        date: Date,
        internalDate: Date? = nil,
        isRead: Bool,
        isFlagged: Bool,
        isAnswered: Bool,
        labels: [String] = []
    ) {
        self.uid = uid
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.replyTo = replyTo
        self.subject = subject
        self.snippet = snippet
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.date = date
        self.internalDate = internalDate
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.isAnswered = isAnswered
        self.labels = labels
    }

    public static func parse(_ line: String) -> IMAPMessageListing? {
        guard line.hasPrefix("* "),
              line.range(of: " FETCH ", options: .caseInsensitive) != nil,
              let uid = parseUID(in: line),
              let flags = parseFlags(in: line),
              let envelope = parseEnvelope(in: line)
        else {
            return nil
        }

        return IMAPMessageListing(
            uid: uid,
            messageID: envelope.messageID,
            inReplyTo: envelope.inReplyTo,
            references: parseReferences(in: line),
            replyTo: envelope.replyTo,
            subject: envelope.subject,
            snippet: parseSnippet(in: line, subject: envelope.subject),
            from: envelope.from.first ?? Correspondent(email: "unknown"),
            to: envelope.to,
            cc: envelope.cc,
            bcc: envelope.bcc,
            date: envelope.date,
            internalDate: parseInternalDate(in: line),
            isRead: flags.contains("seen"),
            isFlagged: flags.contains("flagged"),
            isAnswered: flags.contains("answered"),
            labels: parseGmailLabels(in: line)
        )
    }

    private static func parseSnippet(in line: String, subject: String) -> String {
        guard let valueStart = bodyTextValueStart(in: line) else { return "" }
        var parser = IMAPSExpressionParser(String(line[valueStart...]))
        guard let value = parser.parseValue(),
              let rawSnippet = value.stringValue else {
            return ""
        }
        return normalizedSnippet(rawSnippet, subject: subject)
    }

    private static func bodyTextValueStart(in line: String) -> String.Index? {
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }

            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }

            if isAttributeBoundary(before: index, in: line),
               let valueStart = bodyTextValueStart(startingAt: index, in: line) {
                return valueStart
            }

            line.formIndex(after: &index)
        }
        return nil
    }

    private static func bodyTextValueStart(
        startingAt index: String.Index,
        in line: String
    ) -> String.Index? {
        for label in ["BODY.PEEK[TEXT]", "BODY[TEXT]"] {
            guard let range = line[index...].range(
                of: label,
                options: [.anchored, .caseInsensitive]
            ) else {
                continue
            }

            var valueIndex = range.upperBound
            if valueIndex < line.endIndex, line[valueIndex] == "<" {
                guard let closeIndex = line[valueIndex...].firstIndex(of: ">") else {
                    return nil
                }
                valueIndex = line.index(after: closeIndex)
            }
            guard valueIndex == line.endIndex || line[valueIndex].isWhitespace else {
                return nil
            }
            while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                line.formIndex(after: &valueIndex)
            }
            return valueIndex < line.endIndex ? valueIndex : nil
        }
        return nil
    }

    /// Parses the `HEADER.FIELDS (REFERENCES)` section value returned with the
    /// listing fetch. `nil` means the attribute was absent or its value was
    /// malformed (so a refresh preserves previously stored References); an
    /// empty array means the References field is known absent. Literals are
    /// already resolved into quoted strings by the time the line is parsed.
    private static func parseReferences(in line: String) -> [String]? {
        guard let valueStart = headerFieldsValueStart(named: "REFERENCES", in: line) else { return nil }
        var parser = IMAPSExpressionParser(String(line[valueStart...]))
        switch parser.parseValue() {
        case .string(let block):
            return referencesIdentifiers(in: block)
        case .nilValue:
            return []
        default:
            return nil
        }
    }

    /// Index just past a `BODY[HEADER.FIELDS (…)]`/`BODY.PEEK[…]` section label
    /// whose field list contains `name`, matched at an attribute boundary
    /// outside quoted strings. Mirrors `bodyTextValueStart`.
    private static func headerFieldsValueStart(named name: String, in line: String) -> String.Index? {
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }

            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }

            if isAttributeBoundary(before: index, in: line),
               let valueStart = headerFieldsValueStart(startingAt: index, named: name, in: line) {
                return valueStart
            }

            line.formIndex(after: &index)
        }
        return nil
    }

    private static func headerFieldsValueStart(
        startingAt index: String.Index,
        named name: String,
        in line: String
    ) -> String.Index? {
        for label in ["BODY.PEEK[", "BODY["] {
            guard line[index...].range(of: label, options: [.anchored, .caseInsensitive]) != nil else {
                continue
            }
            var cursor = line.index(index, offsetBy: label.count)
            guard let fieldsRange = line[cursor...].range(
                of: "HEADER.FIELDS",
                options: [.anchored, .caseInsensitive]
            ) else { continue }
            cursor = fieldsRange.upperBound
            while cursor < line.endIndex, line[cursor].isWhitespace {
                line.formIndex(after: &cursor)
            }
            guard cursor < line.endIndex, line[cursor] == "(",
                  let closeParen = line[cursor...].firstIndex(of: ")") else { continue }
            let fieldList = line[line.index(after: cursor) ..< closeParen]
            guard fieldList.split(whereSeparator: \.isWhitespace).contains(where: {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    .caseInsensitiveCompare(name) == .orderedSame
            }) else { continue }
            var valueIndex = line.index(after: closeParen)
            guard valueIndex < line.endIndex, line[valueIndex] == "]" else { continue }
            line.formIndex(after: &valueIndex)
            if valueIndex < line.endIndex, line[valueIndex] == "<" {
                guard let closeIndex = line[valueIndex...].firstIndex(of: ">") else { continue }
                valueIndex = line.index(after: closeIndex)
            }
            guard valueIndex == line.endIndex || line[valueIndex].isWhitespace else { continue }
            while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                line.formIndex(after: &valueIndex)
            }
            return valueIndex < line.endIndex ? valueIndex : nil
        }
        return nil
    }

    /// Extracts verifiable ancestor identifiers from a `HEADER.FIELDS` header
    /// block. A block without a `References` field means the field is known
    /// absent. A block the strict parser cannot read yields only the balanced
    /// `<…>` tokens that still verify individually, or `nil` when none do.
    private static func referencesIdentifiers(in block: String) -> [String]? {
        guard let value = IMAPDateParser.headerValue(named: "References", in: block) else { return [] }
        if let identifiers = try? ConversationMembershipResolver.identifiers(in: value) {
            return identifiers
        }
        var salvaged: [String] = []
        var remaining = value[...]
        while let open = remaining.firstIndex(of: "<") {
            guard let close = remaining[remaining.index(after: open)...].firstIndex(of: ">") else { break }
            if let identifiers = try? ConversationMembershipResolver
                .identifiers(in: String(remaining[open ... close])) {
                salvaged.append(contentsOf: identifiers)
            }
            remaining = remaining[remaining.index(after: close)...]
        }
        return salvaged.isEmpty ? nil : Array(Set(salvaged)).sorted()
    }

    private static func normalizedSnippet(_ rawSnippet: String, subject: String) -> String {
        // Listing peeks are raw BODY[TEXT] bytes — often still quoted-printable.
        let decodedSnippet = IMAPListingSnippetTransferEncoding.decodeIfNeeded(rawSnippet)
        // Framing before markup: part-header lines can carry angle brackets
        // (Content-ID) that the tag strip would otherwise mangle.
        let withoutMIMEFraming = strippingMIMEFraming(decodedSnippet, subject: subject)
        // A base64 body part decodes into markup the next step strips.
        let withoutEncodedRuns = SnippetBase64RunDecoder.decodingBase64Runs(in: withoutMIMEFraming)
        let withoutHTMLMarkup = strippingHTMLMarkup(withoutEncodedRuns)
        // Template merge tags (*|SUBJECT|*) are unexpanded artifacts,
        // never prose.
        let withoutMergeTags = withoutHTMLMarkup.replacingOccurrences(
            of: #"\*\|[A-Za-z0-9_:]+\|\*"#,
            with: " ",
            options: .regularExpression
        )
        let withoutCommonEntities = withoutMergeTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        let collapsed = withoutCommonEntities
            .replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maximumSnippetCharacters else { return collapsed }
        return String(collapsed.prefix(maximumSnippetCharacters))
    }

    private static let skippedMIMEHeaderPrefixes = [
        "content-type:",
        "content-transfer-encoding:",
        "content-disposition:",
        "content-id:",
        "content-description:",
        "mime-version:",
    ]

    /// Drops boundary markers, part headers (including their RFC 2045 folded
    /// continuation lines, which start with whitespace), and the stock
    /// multipart preamble.
    private static func strippingMIMEFraming(_ text: String, subject: String) -> String {
        var keptLines: [String] = []
        var isInsideSkippedHeader = false
        var hasSeenProse = false
        // Normalize CRLF first: splitting on `.newlines` treats it as two
        // separators, and the empty artifact between them would end a folded
        // header one line early.
        let normalizedText = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalizedText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lowercased = trimmed.lowercased()
            if skippedMIMEHeaderPrefixes.contains(where: { lowercased.hasPrefix($0) }) {
                isInsideSkippedHeader = true
                continue
            }
            if isInsideSkippedHeader, line.first == " " || line.first == "\t" {
                continue
            }
            isInsideSkippedHeader = false
            if trimmed.hasPrefix("--") {
                continue
            }
            if lowercased.hasPrefix("this is a multi-part message in mime format") {
                continue
            }
            if trimmed.isEmpty {
                continue
            }
            // Newsletters open with branding link rows and a line repeating
            // the subject before any prose; a preview should start where the
            // prose does.
            if !hasSeenProse, isLeadingNoiseLine(trimmed, subject: subject) {
                continue
            }
            hasSeenProse = true
            keptLines.append(trimmed)
        }
        return keptLines.joined(separator: " ")
    }

    /// A leading line is noise when it echoes the subject, or when it is
    /// made of links (bare URLs, `Brand (url)`, markdown `[label](url)`)
    /// with at most a couple of words left once the links are removed. A
    /// line that never contained a link is prose no matter how short —
    /// "Hi Henrik," must survive.
    private static func isLeadingNoiseLine(_ line: String, subject: String) -> Bool {
        let trimmedSubject = subject.trimmingCharacters(in: .whitespaces)
        if !trimmedSubject.isEmpty,
           line.compare(trimmedSubject, options: .caseInsensitive) == .orderedSame {
            return true
        }
        let withoutLinks = line
            .replacingOccurrences(
                of: #"\[[^\[\]]*\]\(\s*[^)\s]+\s*\)"#,
                with: " ",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\(?https?://\S+\)?"#,
                with: " ",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\*\|[A-Za-z0-9_:]+\|\*"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard withoutLinks != line else { return false }
        let remainingWords = withoutLinks
            .split(whereSeparator: \.isWhitespace)
            .count
        return remainingWords <= 2
    }

    /// Strips tags plus the two things a plain tag strip leaves behind:
    /// style/script content (not prose) and a final tag the byte-limited
    /// peek cut in half, which then has no closing bracket to match.
    private static func strippingHTMLMarkup(_ text: String) -> String {
        HTMLTextStripper.stripMarkup(text)
    }

    private static func parseUID(in line: String) -> Int? {
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }

            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }

            if isAttributeBoundary(before: index, in: line),
               let range = line[index...].range(
                   of: "UID",
                   options: [.anchored, .caseInsensitive]
               ) {
                var valueIndex = range.upperBound
                if valueIndex < line.endIndex,
                   !line[valueIndex].isWhitespace {
                    line.formIndex(after: &index)
                    continue
                }
                while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                    line.formIndex(after: &valueIndex)
                }
                let start = valueIndex
                while valueIndex < line.endIndex, line[valueIndex].isNumber {
                    line.formIndex(after: &valueIndex)
                }
                guard start < valueIndex else { return nil }
                return Int(line[start ..< valueIndex])
            }

            line.formIndex(after: &index)
        }
        return nil
    }

    private static func isAttributeBoundary(before index: String.Index, in line: String) -> Bool {
        guard index > line.startIndex else { return true }
        let previousIndex = line.index(before: index)
        return line[previousIndex].isWhitespace || line[previousIndex] == "("
    }

    /// Parses `X-GM-LABELS (…)`. Items are atoms or quoted strings; quoted
    /// values are unescaped and every label is decoded from modified UTF-7.
    static func parseGmailLabels(in line: String) -> [String] {
        guard let start = attributeListStart(named: "X-GM-LABELS", in: line) else { return [] }
        var parser = IMAPSExpressionParser("(" + String(line[start...]))
        guard case .list(let values)? = parser.parseValue() else { return [] }
        return values.compactMap { value -> String? in
            switch value {
            case .atom(let atom):
                return IMAPMailboxNameCodec.decode(atom)
            case .string(let string):
                return IMAPMailboxNameCodec.decode(string)
            case .nilValue, .list:
                return nil
            }
        }
    }

    private static func parseInternalDate(in line: String) -> Date? {
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }
            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }
            if isAttributeBoundary(before: index, in: line),
               let range = line[index...].range(
                   of: "INTERNALDATE",
                   options: [.anchored, .caseInsensitive]
               ) {
                var valueIndex = range.upperBound
                guard valueIndex < line.endIndex, line[valueIndex].isWhitespace else {
                    line.formIndex(after: &index)
                    continue
                }
                while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                    line.formIndex(after: &valueIndex)
                }
                guard valueIndex < line.endIndex else { return nil }
                var parser = IMAPSExpressionParser(String(line[valueIndex...]))
                guard let value = parser.parseValue()?.stringValue else { return nil }
                return IMAPDateParser.internalDate(from: value)
            }
            line.formIndex(after: &index)
        }
        return nil
    }

    private static func parseFlags(in line: String) -> Set<String>? {
        guard var index = attributeListStart(named: "FLAGS", in: line) else { return nil }
        let start = index
        while index < line.endIndex, line[index] != ")" {
            line.formIndex(after: &index)
        }
        guard index < line.endIndex else { return nil }
        return Set(line[start ..< index].split(whereSeparator: \.isWhitespace).map { flag in
            flag.trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
                .lowercased()
        })
    }

    /// Index just past the `(` opening the parenthesised value of the fetch
    /// attribute `name` (matched at an attribute boundary, outside quotes).
    private static func attributeListStart(named name: String, in line: String) -> String.Index? {
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }

            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }

            if isAttributeBoundary(before: index, in: line),
               let range = line[index...].range(
                   of: name,
                   options: [.anchored, .caseInsensitive]
               ) {
                var valueIndex = range.upperBound
                if valueIndex < line.endIndex,
                   !line[valueIndex].isWhitespace,
                   line[valueIndex] != "(" {
                    line.formIndex(after: &index)
                    continue
                }
                while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                    line.formIndex(after: &valueIndex)
                }
                guard valueIndex < line.endIndex, line[valueIndex] == "(" else {
                    return nil
                }
                return line.index(after: valueIndex)
            }

            line.formIndex(after: &index)
        }
        return nil
    }

    private static func parseEnvelope(in line: String) -> IMAPEnvelope? {
        guard let range = line.range(of: "ENVELOPE ", options: .caseInsensitive) else { return nil }
        var parser = IMAPSExpressionParser(String(line[range.upperBound...]))
        guard let value = parser.parseValue(),
              case .list(let envelope) = value,
              envelope.count >= 10
        else {
            return nil
        }

        let dateString = envelope[0].stringValue
        let subject = envelope[1].stringValue.map(decodeEnvelopeHeaderString) ?? ""
        let from = correspondents(from: envelope[2])
        let replyTo = correspondents(from: envelope[4])
        let to = correspondents(from: envelope[5])
        let cc = correspondents(from: envelope[6])
        let bcc = correspondents(from: envelope[7])
        // RFC 3501 orders the envelope fields date, subject, from, sender,
        // reply-to, to, cc, bcc, in-reply-to, message-id — so the reply link
        // Brev threads on is already in every FETCH response (ADR-0052).
        let inReplyTo = envelope[8].stringValue.map(unfoldHeaderValue)
        let messageID = envelope[9].stringValue ?? "uid-message"
        return IMAPEnvelope(
            date: IMAPDateParser.date(from: dateString) ?? Date.distantPast,
            subject: subject,
            from: from,
            replyTo: replyTo,
            to: to,
            cc: cc,
            bcc: bcc,
            inReplyTo: inReplyTo,
            messageID: messageID
        )
    }

    private static func correspondents(from value: IMAPSExpressionValue) -> [Correspondent] {
        guard case .list(let addresses) = value else { return [] }
        return addresses.compactMap { address in
            guard case .list(let parts) = address,
                  parts.count >= 4,
                  let mailbox = parts[2].stringValue,
                  let host = parts[3].stringValue,
                  !mailbox.isEmpty,
                  !host.isEmpty
            else {
                return nil
            }
            let name = parts[0].stringValue.map(decodeEnvelopeHeaderString)
            return Correspondent(
                name: name?.isEmpty == false ? name : nil,
                email: "\(mailbox)@\(host)"
            )
        }
    }

    private static func decodeEnvelopeHeaderString(_ value: String) -> String {
        RFC2047HeaderDecoder.decode(unfoldHeaderValue(value))
    }

    private static func unfoldHeaderValue(_ value: String) -> String {
        value
            .replacingOccurrences(
                of: #"\r\n[ \t]*|\r[ \t]*|\n[ \t]*"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct IMAPMessageListingPage: Sendable, Hashable {
    public let messages: [IMAPMessageListing]
    public let uidValidity: Int?
    /// CONDSTORE HIGHESTMODSEQ from the SELECT response, if the server
    /// supports CONDSTORE. Propagated to the header cache for delta-sync.
    public let highestModSeq: UInt64?
    public let nextPageToken: String?
    /// True when the server advertised `X-GM-EXT-1`, so `messages[*].labels`
    /// reflect Gmail labels and the backend may advertise `.labels`.
    public let supportsGmailLabels: Bool

    public init(
        messages: [IMAPMessageListing],
        uidValidity: Int? = nil,
        highestModSeq: UInt64? = nil,
        nextPageToken: String? = nil,
        supportsGmailLabels: Bool = false
    ) {
        self.messages = messages
        self.uidValidity = uidValidity
        self.highestModSeq = highestModSeq
        self.nextPageToken = nextPageToken
        self.supportsGmailLabels = supportsGmailLabels
    }
}

public struct IMAPSelectedMailbox: Sendable, Hashable {
    public let uidValidity: Int?
    /// The HIGHESTMODSEQ value from the SELECT OK response (RFC 4551 CONDSTORE).
    /// Nil when the server does not advertise CONDSTORE support.
    public let highestModSeq: UInt64?

    public init(uidValidity: Int? = nil, highestModSeq: UInt64? = nil) {
        self.uidValidity = uidValidity
        self.highestModSeq = highestModSeq
    }

    static func parse(from responses: [String]) -> IMAPSelectedMailbox {
        var uidValidity: Int?
        var highestModSeq: UInt64?
        for response in responses {
            if uidValidity == nil, let parsed = parseUIDValidity(from: response) {
                uidValidity = parsed
            }
            if highestModSeq == nil, let parsed = parseHighestModSeq(from: response) {
                highestModSeq = parsed
            }
        }
        return IMAPSelectedMailbox(uidValidity: uidValidity, highestModSeq: highestModSeq)
    }

    private static func parseUIDValidity(from response: String) -> Int? {
        // Search and slice the same string (see parseRawFlags): indices from
        // `response.uppercased()` could point past `response`'s end and trap.
        guard let markerRange = response.range(of: "[UIDVALIDITY ", options: .caseInsensitive) else {
            return nil
        }
        let payloadStart = markerRange.upperBound
        guard let payloadEnd = response[payloadStart...].firstIndex(of: "]") else {
            return nil
        }
        let value = response[payloadStart ..< payloadEnd]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(value)
    }

    private static func parseHighestModSeq(from response: String) -> UInt64? {
        // Search and slice the same string (see parseRawFlags).
        guard let markerRange = response.range(of: "[HIGHESTMODSEQ ", options: .caseInsensitive) else {
            return nil
        }
        let payloadStart = markerRange.upperBound
        guard let payloadEnd = response[payloadStart...].firstIndex(of: "]") else {
            return nil
        }
        let value = response[payloadStart ..< payloadEnd]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return UInt64(value)
    }
}

/// Raw source for rendering and byte-preserving message export.
public struct IMAPMessageSource: Sendable, Hashable, Codable {
    public let uid: Int
    private let content: Content

    private enum Content: Sendable, Hashable {
        case bytes(Data)
        case legacyText(String)
    }

    /// Decoded source for the existing renderer and header parser.
    public var rawMessage: String {
        switch content {
        case .bytes(let data): IMAPMessageBodyParser().rawMessageString(from: data)
        case .legacyText(let text): text
        }
    }

    /// Original RFC message bytes; legacy text caches cannot prove byte fidelity.
    public var rawMessageData: Data? {
        guard case .bytes(let data) = content else { return nil }
        return data
    }

    /// Creates source reconstructed as text, suitable for rendering.
    public init(uid: Int, rawMessage: String) {
        self.uid = uid
        content = .legacyText(rawMessage)
    }

    /// Retains the original literal bytes without converting MIME encodings.
    public init(uid: Int, rawMessageData: Data) {
        self.uid = uid
        content = .bytes(rawMessageData)
    }

    private enum CodingKeys: String, CodingKey { case uid, rawMessage, rawMessageData }

    /// Reads original-byte caches and legacy text-only source files.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        uid = try values.decode(Int.self, forKey: .uid)
        if let data = try values.decodeIfPresent(Data.self, forKey: .rawMessageData) {
            content = .bytes(data)
        } else {
            content = try .legacyText(values.decode(String.self, forKey: .rawMessage))
        }
    }

    /// Stores one representation, preserving original bytes when known.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(uid, forKey: .uid)
        switch content {
        case .bytes(let data): try values.encode(data, forKey: .rawMessageData)
        case .legacyText(let text): try values.encode(text, forKey: .rawMessage)
        }
    }

    public static func parse(
        _ responses: [String],
        uid: Int
    ) -> IMAPMessageSource? {
        guard let fetchIndex = responses.firstIndex(where: { response in
            return response.range(of: " FETCH ", options: .caseInsensitive) != nil
                && response.range(of: "UID \(uid)", options: .caseInsensitive) != nil
                && IMAPRawMessageFetchLabel.isPresent(in: response)
        }) else {
            return nil
        }

        var literalLines = Array(responses[(fetchIndex + 1)...])
        if literalLines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == ")" {
            literalLines.removeLast()
        }
        let rawMessage = literalLines.joined(separator: "\n")
        guard !rawMessage.isEmpty else { return nil }
        return IMAPMessageSource(uid: uid, rawMessage: rawMessage)
    }
}

private enum IMAPRawMessageFetchLabel {
    static func isPresent(in line: String) -> Bool {
        let uppercased = line.uppercased()
        return uppercased.contains("BODY[]")
            || uppercased.contains("BODY.PEEK[]")
            || containsFullRFC822Label(in: uppercased)
    }

    private static func containsFullRFC822Label(in uppercased: String) -> Bool {
        var searchStart = uppercased.startIndex
        while let range = uppercased[searchStart...].range(of: "RFC822") {
            if hasFetchAttributeBoundary(before: range.lowerBound, in: uppercased),
               hasFetchAttributeTerminator(after: range.upperBound, in: uppercased) {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    private static func hasFetchAttributeBoundary(
        before index: String.Index,
        in line: String
    ) -> Bool {
        guard index > line.startIndex else { return true }
        let previous = line[line.index(before: index)]
        return previous.isWhitespace || previous == "("
    }

    private static func hasFetchAttributeTerminator(
        after index: String.Index,
        in line: String
    ) -> Bool {
        guard index < line.endIndex else { return true }
        let next = line[index]
        return next.isWhitespace || next == "{" || next == ")"
    }
}

public enum IMAPIdleEvent: Sendable, Hashable {
    case exists(count: Int)
    case recent(count: Int)
    case expunged(sequenceNumber: Int)
    case flagsChanged(sequenceNumber: Int)
    /// Reported once per IDLE session after `SELECT` and before `IDLE`, with
    /// the mailbox's current UIDVALIDITY, so the watcher can detect a mailbox
    /// whose UIDs were reassigned. Never produced by `parse(_:)`.
    case selected(uidValidity: Int?)

    public static func parse(_ line: String) -> IMAPIdleEvent? {
        guard line.hasPrefix("* ") else { return nil }
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count >= 3,
              let number = Int(parts[1])
        else {
            return nil
        }

        let response = parts[2].uppercased()
        if response == "EXISTS" {
            return .exists(count: number)
        }
        if response == "RECENT" {
            return .recent(count: number)
        }
        if response == "EXPUNGE" {
            return .expunged(sequenceNumber: number)
        }
        if response == "FETCH", line.uppercased().contains("FLAGS") {
            return .flagsChanged(sequenceNumber: number)
        }
        return nil
    }
}

public enum IMAPSystemFlag: Sendable, Hashable {
    case seen
    case flagged
    case deleted
    case draft

    var commandToken: String {
        switch self {
        case .seen:
            "\\Seen"
        case .flagged:
            "\\Flagged"
        case .deleted:
            "\\Deleted"
        case .draft:
            "\\Draft"
        }
    }
}

public enum IMAPMessageKeyword: Sendable, Hashable {
    case junk
    case notJunk

    var commandToken: String {
        switch self {
        case .junk:
            "$Junk"
        case .notJunk:
            "$NotJunk"
        }
    }
}

enum IMAPSessionOperationClass: Int, Comparable, Sendable {
    case background
    case standard
    case foreground

    static func < (lhs: IMAPSessionOperationClass, rhs: IMAPSessionOperationClass) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum IMAPSessionOperationScheduling {
    static func operationClass(for priority: TaskPriority) -> IMAPSessionOperationClass {
        if priority >= .userInitiated {
            return .foreground
        }
        if priority <= .utility {
            return .background
        }
        return .standard
    }

    static func nextIndex(in queued: [IMAPSessionOperationClass]) -> Int? {
        guard var selectedIndex = queued.indices.first else { return nil }
        for index in queued.indices.dropFirst() where queued[index] > queued[selectedIndex] {
            selectedIndex = index
        }
        return selectedIndex
    }
}

/// One element of a SEARCH command. `.atom` is a verbatim keyword or
/// token (`ALL`, `SEEN`, `TEXT`, `OR`, `SINCE 01-Jan-2024`, …);
/// `.astring` is a user-supplied value that is quoted when ASCII and
/// sent as an RFC 3501 synchronizing literal when it carries non-ASCII
/// octets (so accented/non-Latin terms search correctly — see
/// `IMAPSessionClient.executeSearch`).
enum IMAPSearchToken: Hashable, Sendable {
    case atom(String)
    case astring(String)
}

public actor IMAPSessionClient {
    private static let messageListingPreviewByteLimit = 1024
    /// Search pages stay bounded so attachment filtering never turns one IMAP
    /// response into an unbounded fetch window.
    private static let maximumSearchPageSize = 50

    private struct AuthenticatedSessionIdentity: Equatable, Sendable {
        let configuration: IMAPAccountConfiguration
        let incomingUsername: String
        let outgoingUsername: String
        let authentication: MailServerAuthentication
        /// A one-way digest lets the client detect a rotated access token
        /// without retaining the bearer secret in reusable-session state.
        let secretDigest: Data

        init(configuration: IMAPAccountConfiguration, credential: MailAccountCredential) {
            self.configuration = configuration
            incomingUsername = credential.incomingUsername
            outgoingUsername = credential.outgoingUsername
            authentication = credential.authentication
            secretDigest = Data(SHA256.hash(data: Data(credential.secret.utf8)))
        }
    }

    private struct SelectedMailboxState: Sendable {
        let folderPath: String
        let mailbox: IMAPSelectedMailbox
    }

    /// The mailbox account that the saved UID lists belong to. The password or
    /// token is left out, because a refreshed token opens the same mailbox.
    private struct UIDSnapshotOwner: Equatable, Sendable {
        let configuration: IMAPAccountConfiguration
        let incomingUsername: String
    }

    private let transport: any IMAPSessionTransport
    private let responseTimeoutNanoseconds: UInt64?
    /// Maximum lifetime of one IDLE command. Servers commonly require the
    /// command to be refreshed before roughly 30 minutes; keeping a slightly
    /// shorter bound also prevents a stale reader from surviving indefinitely.
    private let idleMaximumDurationNanoseconds: UInt64?
    private let reusesAuthenticatedSession: Bool
    private var authenticatedSessionIdentity: AuthenticatedSessionIdentity?
    private var selectedMailboxState: SelectedMailboxState?
    /// UID lists of the folder and search traversals in progress. They outlive
    /// a reconnect, since UIDs stay valid for as long as UIDVALIDITY does.
    private var uidSnapshots = IMAPUIDSnapshotCache()
    private var uidSnapshotOwner: UIDSnapshotOwner?
    /// Set when the server answered `BAD` to a FETCH of several body sections.
    private var rejectsCombinedFetch = false
    /// Lease for the active IDLE stream; stale cancellation must not tear down
    /// a newer stream using the same transport.
    private var idleSessionGeneration = 0
    /// Capabilities the current (or most recent) session's server advertised.
    private var serverCapabilities = IMAPServerCapabilities()
    private var sessionTagCounter = 1
    private var sessionOperationInProgress = false
    private struct SessionOperationWaiter {
        let operationClass: IMAPSessionOperationClass
        let continuation: CheckedContinuation<Void, Never>
    }

    private var sessionOperationWaiters: [SessionOperationWaiter] = []

    public init(
        transport: any IMAPSessionTransport,
        responseTimeoutNanoseconds: UInt64? = 60_000_000_000,
        idleMaximumDurationNanoseconds: UInt64? = 29 * 60 * 1_000_000_000,
        reusesAuthenticatedSession: Bool = false
    ) {
        self.transport = transport
        self.responseTimeoutNanoseconds = responseTimeoutNanoseconds
        self.idleMaximumDurationNanoseconds = idleMaximumDurationNanoseconds
        self.reusesAuthenticatedSession = reusesAuthenticatedSession
    }

    /// Closes the current authenticated session and clears selected-mailbox state.
    public func disconnect() async {
        await acquireSessionOperation(.foreground)
        defer { releaseSessionOperation() }
        uidSnapshots.removeAll()
        await resetAuthenticatedSession()
    }

    /// Capabilities advertised by the server during the most recent login.
    public func advertisedServerCapabilities() -> IMAPServerCapabilities {
        serverCapabilities
    }

    private func noteServerCapabilities(fromResponseLine line: String) {
        if let parsed = IMAPServerCapabilities.parse(responseLine: line) {
            serverCapabilities = parsed
        }
    }

    private func withAuthenticatedSession<Result: Sendable>(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        retriesAfterDisconnect: Bool = true,
        operationClass: IMAPSessionOperationClass? = nil,
        operation: (inout Int) async throws -> Result
    ) async throws -> Result {
        // One command session per account serializes every operation; log the
        // queue wait so sync/foreground contention is measurable separately
        // from network time.
        let queuedAt = Date()
        await acquireSessionOperation(operationClass)
        let queueWaitMilliseconds = MailPerformanceDiagnostics.durationMilliseconds(since: queuedAt)
        if queueWaitMilliseconds > 0 {
            MailPerformanceDiagnostics.logSessionQueueWait(durationMilliseconds: queueWaitMilliseconds)
        }
        defer { releaseSessionOperation() }

        let maximumAttempts = reusesAuthenticatedSession && retriesAfterDisconnect ? 2 : 1
        for attempt in 0 ..< maximumAttempts {
            var tagCounter = sessionTagCounter
            do {
                tagCounter = try await prepareAuthenticatedSession(
                    configuration: configuration,
                    credential: credential
                )
                let result = try await operation(&tagCounter)
                if reusesAuthenticatedSession {
                    sessionTagCounter = tagCounter
                }
                return result
            } catch {
                if reusesAuthenticatedSession {
                    sessionTagCounter = tagCounter
                }
                let isReconnectable = Self.isReconnectableSessionError(error)
                let shouldRetry = reusesAuthenticatedSession
                    && retriesAfterDisconnect
                    && attempt + 1 < maximumAttempts
                    && isReconnectable
                if shouldRetry {
                    await resetAuthenticatedSession()
                    continue
                }
                if reusesAuthenticatedSession, isReconnectable {
                    await resetAuthenticatedSession()
                }
                throw error
            }
        }

        throw IMAPClientError.transport("IMAP session retry ended unexpectedly.")
    }

    private func prepareAuthenticatedSession(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential
    ) async throws -> Int {
        let identity = AuthenticatedSessionIdentity(
            configuration: configuration,
            credential: credential
        )
        if reusesAuthenticatedSession,
           authenticatedSessionIdentity == identity {
            return sessionTagCounter
        }

        if reusesAuthenticatedSession,
           authenticatedSessionIdentity != nil {
            await resetAuthenticatedSession()
        } else if reusesAuthenticatedSession {
            selectedMailboxState = nil
            sessionTagCounter = 1
        }
        let snapshotOwner = UIDSnapshotOwner(
            configuration: configuration,
            incomingUsername: credential.incomingUsername
        )
        if uidSnapshotOwner != snapshotOwner {
            uidSnapshots.removeAll()
            uidSnapshotOwner = snapshotOwner
        }
        var tagCounter = 1
        try await connectAndLogin(
            configuration: configuration,
            credential: credential,
            tagCounter: &tagCounter
        )
        if reusesAuthenticatedSession {
            authenticatedSessionIdentity = identity
            selectedMailboxState = nil
            sessionTagCounter = tagCounter
        }
        return tagCounter
    }

    private func resetAuthenticatedSession() async {
        authenticatedSessionIdentity = nil
        selectedMailboxState = nil
        serverCapabilities = IMAPServerCapabilities()
        sessionTagCounter = 1
        await transport.disconnect()
    }

    /// Clears reusable-session bookkeeping after a bounded read has already
    /// closed the transport.
    private func invalidateAuthenticatedSessionAfterTransportClose(generation: Int) {
        guard generation == idleSessionGeneration else { return }
        authenticatedSessionIdentity = nil
        selectedMailboxState = nil
        serverCapabilities = IMAPServerCapabilities()
        sessionTagCounter = 1
    }

    private func acquireSessionOperation(_ requestedClass: IMAPSessionOperationClass? = nil) async {
        if !sessionOperationInProgress {
            sessionOperationInProgress = true
            return
        }
        let operationClass = requestedClass
            ?? IMAPSessionOperationScheduling.operationClass(for: Task.currentPriority)
        await withCheckedContinuation { continuation in
            sessionOperationWaiters.append(SessionOperationWaiter(
                operationClass: operationClass,
                continuation: continuation
            ))
        }
    }

    private func releaseSessionOperation() {
        if sessionOperationWaiters.isEmpty {
            sessionOperationInProgress = false
        } else {
            let priorities = sessionOperationWaiters.map(\.operationClass)
            guard let index = IMAPSessionOperationScheduling.nextIndex(in: priorities) else {
                sessionOperationInProgress = false
                return
            }
            sessionOperationWaiters.remove(at: index).continuation.resume()
        }
    }

    private static func isReconnectableSessionError(_ error: any Error) -> Bool {
        guard let error = error as? IMAPClientError else { return false }
        switch error {
        case .transport, .serverBye, .connectionRejected:
            return true
        default:
            return false
        }
    }

    public func loginAndListFolders(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        includingUnreadCounts: Bool = false
    ) async throws -> [IMAPFolderListing] {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential
        ) { tagCounter in
            let listResponses = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "LIST",
                command: #"LIST "" "*""#
            )
            let listings = listResponses.compactMap(IMAPFolderListing.parse)
            guard includingUnreadCounts else { return listings }
            return await withFolderCounts(listings: listings, tagCounter: &tagCounter)
        }
    }

    /// Fetches `STATUS (MESSAGES UNSEEN)` for every selectable listing.
    ///
    /// A refused or failed STATUS leaves that folder's counts at zero —
    /// counts are a progressive enhancement over the listing itself.
    private func withFolderCounts(
        listings: [IMAPFolderListing],
        tagCounter: inout Int
    ) async -> [IMAPFolderListing] {
        var updated: [IMAPFolderListing] = []
        for listing in listings {
            guard !listing.flags.contains("noselect") else {
                updated.append(listing)
                continue
            }
            let responses = try? await execute(
                tag: nextTag(&tagCounter),
                commandName: "STATUS",
                command: "STATUS \(Self.quotedMailboxName(listing.path)) (MESSAGES UNSEEN)"
            )
            // The response window belongs to this folder's STATUS command,
            // so the counts pair with the requested path — no need to match
            // the server's (possibly re-encoded) mailbox name.
            if let counts = responses?.compactMap({ Self.parseStatusCounts(in: $0) }).first {
                updated.append(listing.withCounts(
                    totalCount: counts.messages,
                    unreadCount: counts.unseen
                ))
            } else {
                updated.append(listing)
            }
        }
        return updated
    }

    /// Parses `* STATUS <mailbox> (MESSAGES n UNSEEN n)`; attribute order
    /// is server-chosen.
    static func parseStatusCounts(in line: String) -> (messages: Int, unseen: Int)? {
        guard line.hasPrefix("* "),
              line.range(of: " STATUS ", options: .caseInsensitive) != nil,
              let attributesOpen = line.lastIndex(of: "("),
              let attributesClose = line[attributesOpen...].firstIndex(of: ")")
        else {
            return nil
        }
        let tokens = line[line.index(after: attributesOpen) ..< attributesClose]
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        var messages = 0
        var unseen = 0
        for (name, value) in zip(tokens, tokens.dropFirst()) {
            switch name.uppercased() {
            case "MESSAGES":
                messages = Int(value) ?? 0
            case "UNSEEN":
                unseen = Int(value) ?? 0
            default:
                break
            }
        }
        return (messages: messages, unseen: unseen)
    }

    public func loginAndCreateFolder(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            try await createFolder(folderPath: folderPath, tagCounter: &tagCounter)
        }
    }

    private func createFolder(folderPath: String, tagCounter: inout Int) async throws {
        _ = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "CREATE",
            command: "CREATE \(Self.quotedMailboxName(folderPath))"
        )
    }

    /// Creates a folder and returns its UIDVALIDITY only if STATUS confirms it is empty.
    /// A failed verification leaves the newly created folder in place.
    public func loginAndCreateEmptyFolder(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String
    ) async throws -> Int {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        return try await withAuthenticatedSession(
            configuration: configuration, credential: credential, retriesAfterDisconnect: false
        ) { tagCounter in
            try await createFolder(folderPath: folderPath, tagCounter: &tagCounter)
            return try await verifyEmptyFolder(folderPath: folderPath, tagCounter: &tagCounter)
        }
    }

    // Sidebar STATUS counts tolerate missing data and FETCH can drop malformed
    // listings. Neither is evidence that a destructive folder command is safe.
    @discardableResult
    private func verifyEmptyFolder(
        folderPath: String, tagCounter: inout Int, expectedUIDValidity: Int? = nil
    ) async throws -> Int {
        let responses = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "STATUS",
            command: "STATUS \(Self.quotedMailboxName(folderPath)) (MESSAGES UIDVALIDITY)",
            includeTaggedResponse: true
        )
        guard responses.count == 2, let line = responses.first,
              responses.last?.split(separator: " ").dropFirst().first?.uppercased() == "OK",
              let validity = Self.emptyFolderUIDValidity(in: line, folderPath: folderPath),
              expectedUIDValidity == nil || expectedUIDValidity == validity
        else {
            throw IMAPClientError.commandFailed(command: "STATUS", response: "Could not verify an empty, unchanged mailbox.")
        }
        return validity
    }

    private static func emptyFolderUIDValidity(in line: String, folderPath: String) -> Int? {
        let prefix = "* STATUS "
        guard line.prefix(prefix.count).uppercased() == prefix else { return nil }
        var index = line.index(line.startIndex, offsetBy: prefix.count)
        guard IMAPFolderListing.parseToken(in: line, from: &index) == IMAPMailboxNameCodec.encode(folderPath),
              line[index...].hasPrefix(" ("), line.hasSuffix(")")
        else { return nil }
        let fields = line[index...].dropFirst(2).dropLast().split(separator: " ")
        guard fields.count == 4 else { return nil }
        let generation: Substring
        switch (fields[0].uppercased(), fields[2].uppercased()) {
        case ("MESSAGES", "UIDVALIDITY") where fields[1] == "0": generation = fields[3]
        case ("UIDVALIDITY", "MESSAGES") where fields[3] == "0": generation = fields[1]
        default: return nil
        }
        guard generation.allSatisfy(\.isNumber), let value = UInt32(generation), value > 0 else { return nil }
        return Int(value)
    }

    /// When a generation is supplied, require a fresh zero count in that generation just before RENAME.
    public func loginAndRenameFolder(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        newFolderPath: String,
        expectedEmptyUIDValidity: Int? = nil
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard folderPath != newFolderPath else { return }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            if let expectedEmptyUIDValidity {
                try await verifyEmptyFolder(
                    folderPath: folderPath, tagCounter: &tagCounter, expectedUIDValidity: expectedEmptyUIDValidity
                )
            }
            _ = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "RENAME",
                command: "RENAME \(Self.quotedMailboxName(folderPath)) \(Self.quotedMailboxName(newFolderPath))"
            )
            if selectedMailboxState?.folderPath == folderPath {
                selectedMailboxState = nil
            }
        }
    }

    /// When a generation is supplied, require a fresh zero count in that generation just before DELETE.
    public func loginAndDeleteFolder(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        expectedEmptyUIDValidity: Int? = nil
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            if let expectedEmptyUIDValidity {
                try await verifyEmptyFolder(
                    folderPath: folderPath, tagCounter: &tagCounter, expectedUIDValidity: expectedEmptyUIDValidity
                )
            }
            _ = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "DELETE",
                command: "DELETE \(Self.quotedMailboxName(folderPath))"
            )
            if selectedMailboxState?.folderPath == folderPath {
                selectedMailboxState = nil
            }
        }
    }

    public func loginAndListMessages(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        pageToken: String? = nil,
        limit: Int = 50
    ) async throws -> IMAPMessageListingPage {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard limit > 0 else {
            return IMAPMessageListingPage(messages: [])
        }

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential
        ) { tagCounter in
            let selectedMailbox = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            return try await searchMessagePage(
                folderPath: folderPath,
                criteria: [.atom("ALL")],
                pageToken: pageToken,
                limit: limit,
                uidValidity: selectedMailbox.uidValidity,
                highestModSeq: selectedMailbox.highestModSeq,
                tagCounter: &tagCounter
            )
        }
    }

    public func loginAndSearchMessages(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        query: SearchQuery,
        limit: Int = 50
    ) async throws -> [IMAPMessageListing] {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard limit > 0 else { return [] }

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            let page = try await searchMessagePage(
                folderPath: folderPath,
                criteria: Self.searchTokens(for: query),
                pageToken: nil,
                limit: limit,
                uidValidity: nil,
                tagCounter: &tagCounter
            )
            return page.messages
        }
    }

    /// Searches one bounded UID page, preserving a cursor for older matches.
    /// The cursor is intentionally server-independent (`before:<uid>`), so any
    /// client can go on from it. The matching UIDs are kept between pages when
    /// possible (`IMAPUIDSnapshotCache`), but a page never depends on them.
    public func loginAndSearchMessagePage(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        query: SearchQuery,
        pageToken: String? = nil,
        limit: Int = 50
    ) async throws -> IMAPMessageListingPage {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard limit > 0 else { return IMAPMessageListingPage(messages: []) }
        let boundedLimit = min(limit, Self.maximumSearchPageSize)

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential
        ) { tagCounter in
            let selectedMailbox = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            return try await searchMessagePage(
                folderPath: folderPath,
                criteria: Self.searchTokens(for: query),
                pageToken: pageToken,
                limit: boundedLimit,
                uidValidity: selectedMailbox.uidValidity,
                highestModSeq: selectedMailbox.highestModSeq,
                tagCounter: &tagCounter
            )
        }
    }

    private func searchMessagePage(
        folderPath: String,
        criteria: [IMAPSearchToken],
        pageToken: String?,
        limit: Int,
        uidValidity: Int?,
        highestModSeq: UInt64? = nil,
        includeSnippet: Bool = true,
        tagCounter: inout Int
    ) async throws -> IMAPMessageListingPage {
        try Task.checkCancellation()
        let boundary = try pageToken.map(Self.pageBoundary(from:))
        let snapshotKey = uidValidity.map {
            IMAPUIDSnapshotCache.Key(folderPath: folderPath, uidValidity: $0, criteria: criteria)
        }
        let supportsGmailLabels = serverCapabilities.supportsGmailExtensions
        if let snapshotKey {
            uidSnapshots.removeOtherGenerations(than: snapshotKey)
            if boundary == nil { uidSnapshots.remove(snapshotKey) }
        }

        while true {
            let saved = snapshotKey.flatMap { key in
                boundary.flatMap { uidSnapshots.page(for: key, before: $0, limit: limit) }
            }
            let page: IMAPUIDSnapshotCache.Page
            if let saved {
                page = saved
            } else {
                page = try await searchUIDPage(
                    criteria: criteria,
                    before: boundary,
                    limit: limit,
                    snapshotKey: snapshotKey,
                    tagCounter: &tagCounter
                )
            }
            guard let oldestUID = page.uids.first else {
                return IMAPMessageListingPage(
                    messages: [],
                    highestModSeq: highestModSeq,
                    supportsGmailLabels: supportsGmailLabels
                )
            }

            try Task.checkCancellation()
            let messages = try await fetchMessageListings(
                uids: page.uids,
                includeSnippet: includeSnippet,
                tagCounter: &tagCounter
            )
            if messages.isEmpty, saved != nil, let snapshotKey {
                // Everything on this page is gone from the server since the
                // UIDs were listed. Ask again rather than show an empty page.
                uidSnapshots.remove(snapshotKey)
                continue
            }
            // Counted from the UIDs that were asked for, so messages deleted in
            // the meantime neither end the traversal early nor repeat a page.
            return IMAPMessageListingPage(
                messages: messages,
                uidValidity: uidValidity,
                highestModSeq: highestModSeq,
                nextPageToken: page.hasOlder ? Self.pageToken(before: oldestUID) : nil,
                supportsGmailLabels: supportsGmailLabels
            )
        }
    }

    /// Asks the server for the matching UIDs below `boundary` (all of them
    /// without one) and saves the list for the pages that follow.
    private func searchUIDPage(
        criteria: [IMAPSearchToken],
        before boundary: Int?,
        limit: Int,
        snapshotKey: IMAPUIDSnapshotCache.Key?,
        tagCounter: inout Int
    ) async throws -> IMAPUIDSnapshotCache.Page {
        var tokens = criteria
        if let boundary {
            guard boundary > 1 else { return IMAPUIDSnapshotCache.Page(uids: [], hasOlder: false) }
            tokens = [.atom("UID 1:\(boundary - 1)")] + criteria.filter { $0 != .atom("ALL") }
        }
        let responses = try await executeSearch(tokens: tokens, tag: nextTag(&tagCounter))
        var uids = Self.messageUIDs(from: responses).sorted()
        if let boundary { uids.removeAll { $0 >= boundary } }
        let page = IMAPUIDSnapshotCache.Page(uids: Array(uids.suffix(limit)), hasOlder: uids.count > limit)
        if page.hasOlder, let snapshotKey {
            uidSnapshots.store(uids, below: boundary, for: snapshotKey)
        }
        return page
    }

    /// Searches one folder for messages that cite any of the given reply
    /// identifiers in Message-ID, In-Reply-To or References, then fetches the
    /// matching listing metadata (ADR-0074 related-header discovery).
    ///
    /// HEADER search is a substring candidate search — callers must verify the
    /// exact linkage locally before treating a hit as a conversation member.
    /// Identifiers are message metadata, not user text; they are transmitted
    /// as search-key strings (literals when non-ASCII) by `executeSearch`.
    public func loginAndSearchRelatedHeaders(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        identifiers: [String],
        limit: Int = 200,
        pageToken: String? = nil
    ) async throws -> IMAPMessageListingPage {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        let criteria = Self.relatedHeaderSearchCriteria(identifiers: identifiers)
        guard limit > 0, !criteria.isEmpty else {
            return IMAPMessageListingPage(messages: [])
        }
        let boundedLimit = min(limit, Self.maximumSearchPageSize)
        return try await withAuthenticatedSession(
            configuration: configuration, credential: credential
        ) { tagCounter in
            let selectedMailbox = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            return try await searchMessagePage(
                folderPath: folderPath,
                criteria: criteria,
                pageToken: pageToken,
                limit: boundedLimit,
                uidValidity: selectedMailbox.uidValidity,
                highestModSeq: selectedMailbox.highestModSeq,
                includeSnippet: false,
                tagCounter: &tagCounter
            )
        }
    }

    /// Builds `UID SEARCH` criteria matching messages whose Message-ID,
    /// In-Reply-To or References field cites one of the given identifiers.
    /// IMAP OR is binary, so disjuncts are nested left-associatively.
    /// An empty identifier set yields no criteria — callers must not substitute
    /// `ALL`, which would search every message in the folder.
    private static func relatedHeaderSearchCriteria(identifiers: [String]) -> [IMAPSearchToken] {
        var disjuncts: [[IMAPSearchToken]] = []
        for identifier in identifiers {
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for field in ["Message-ID", "In-Reply-To", "References"] {
                disjuncts.append([.atom("HEADER"), .astring(field), .astring(trimmed)])
            }
        }
        guard var combined = disjuncts.first else { return [] }
        for disjunct in disjuncts.dropFirst() {
            combined = [.atom("OR")] + combined + disjunct
        }
        return combined
    }

    /// Send a `UID SEARCH` built from structured tokens and return its
    /// untagged responses.
    ///
    /// RFC 3501: SEARCH defaults to US-ASCII, so a non-ASCII term requires
    /// a `CHARSET UTF-8` declaration *and* must be transmitted as a
    /// synchronizing literal (`{n}` + continuation + raw octets) — a quoted
    /// string with 8-bit bytes is rejected (`BAD`/`BADCHARSET`) or
    /// mis-searched by strict servers (e.g. Dovecot). When every value is
    /// ASCII this collapses to a single `writeLine` whose bytes are
    /// identical to the previous quoted-string form, so the common path is
    /// unchanged.
    private func executeSearch(
        tokens: [IMAPSearchToken],
        tag: String
    ) async throws -> [String] {
        let needsCharset = tokens.contains { token in
            if case .astring(let value) = token {
                return !value.unicodeScalars.allSatisfy(\.isASCII)
            }
            return false
        }

        var pending = "\(tag) UID SEARCH"
        if needsCharset {
            pending += " CHARSET UTF-8"
        }

        for token in tokens {
            switch token {
            case .atom(let text):
                pending += " \(text)"
            case .astring(let value):
                if value.unicodeScalars.allSatisfy(\.isASCII) {
                    pending += try " \(Self.quoted(value))"
                } else {
                    // Emit a synchronizing literal: flush the line so far with
                    // the `{byteCount}` marker, wait for the server's `+`
                    // continuation, write the raw UTF-8 octets, then keep
                    // appending the rest of the command on the same logical line.
                    let octets = Data(value.utf8)
                    pending += " {\(octets.count)}"
                    try await transport.writeLine(pending)
                    try await readLiteralContinuation(tag: tag, commandName: "UID SEARCH")
                    try await transport.writeData(octets)
                    pending = ""
                }
            }
        }

        try await transport.writeLine(pending)
        return try await readTaggedResponses(tag: tag, commandName: "UID SEARCH")
    }

    private func fetchMessageSource(
        uid: Int,
        tagCounter: inout Int
    ) async throws -> IMAPMessageSource {
        let tag = nextTag(&tagCounter)
        try await transport.writeLine("\(tag) UID FETCH \(uid) (BODY.PEEK[])")

        var fetchResponses: [String] = []
        while true {
            let line = try await readLine(commandName: "UID FETCH")
            if line.hasPrefix("\(tag) ") {
                try Self.validateTaggedResponse(line, tag: tag, commandName: "UID FETCH")
                guard let source = IMAPMessageSource.parse(fetchResponses, uid: uid) else {
                    throw IMAPClientError.malformedResponse(fetchResponses.joined(separator: "\n"))
                }
                return source
            }

            if let literalByteCount = Self.bodyLiteralByteCount(in: line, uid: uid) {
                let prefixUIDs = Self.fetchUIDValues(in: line)
                let literal = try await readLiteralData(
                    byteCount: literalByteCount,
                    commandName: "UID FETCH"
                )
                try await readFetchLiteralCompletion(
                    tag: tag,
                    uid: uid,
                    prefixUIDs: prefixUIDs
                )
                guard !literal.isEmpty else {
                    throw IMAPClientError.malformedResponse(line)
                }
                return IMAPMessageSource(uid: uid, rawMessageData: literal)
            }

            fetchResponses.append(line)
        }
    }

    private func fetchMessageBody(
        messageID: MessageHeader.ID,
        uid: Int,
        tagCounter: inout Int
    ) async throws -> MessageBody {
        let combined = try await fetchMessageItems(
            sections: ["HEADER"],
            includingStructure: true,
            uid: uid,
            tagCounter: &tagCounter
        )
        var structureResponses = combined.responses
        if !structureResponses.contains(where: { $0.range(of: "BODYSTRUCTURE", options: .caseInsensitive) != nil }) {
            structureResponses = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "UID FETCH BODYSTRUCTURE",
                command: "UID FETCH \(uid) (BODYSTRUCTURE)"
            )
        }
        guard let plan = IMAPBodyStructurePlan.parse(fetchResponses: structureResponses, uid: uid) else {
            throw IMAPClientError.malformedResponse(structureResponses.joined(separator: "\n"))
        }

        let headerData: Data
        if let data = combined.sections["HEADER"] {
            headerData = data
        } else {
            headerData = try await fetchMessagePartData(uid: uid, section: "HEADER", tagCounter: &tagCounter)
        }
        let textParts = [plan.plainTextPart, plan.htmlPart, plan.readReceiptPart].compactMap(\.self)
        // One part gains nothing from the combined form, and has the same fallback.
        let partData = textParts.count > 1
            ? try await fetchMessageItems(
                sections: textParts.map(\.section),
                includingStructure: false,
                uid: uid,
                tagCounter: &tagCounter
            ).sections
            : [:]
        let parser = IMAPMessageBodyParser()
        let plainBody: MessageBody?
        if let part = plan.plainTextPart {
            plainBody = try await fetchAndDecodeStructuredPart(
                part,
                fetched: partData,
                uid: uid,
                parser: parser,
                tagCounter: &tagCounter
            )
        } else {
            plainBody = nil
        }
        let htmlBody: MessageBody?
        if let part = plan.htmlPart {
            htmlBody = try await fetchAndDecodeStructuredPart(
                part,
                fetched: partData,
                uid: uid,
                parser: parser,
                tagCounter: &tagCounter
            )
        } else {
            htmlBody = nil
        }
        let receiptBody: MessageBody?
        if let part = plan.readReceiptPart {
            receiptBody = try await fetchAndDecodeStructuredPart(
                part,
                fetched: partData,
                uid: uid,
                parser: parser,
                tagCounter: &tagCounter
            )
        } else {
            receiptBody = nil
        }
        let attachments = plan.attachments.enumerated().map { index, part in
            let reference = IMAPMessagePartReference(
                messageID: messageID,
                section: part.section,
                transferEncoding: part.transferEncoding
            )
            return Attachment(
                id: "\(messageID):attachment:\(index + 1)",
                name: part.name ?? "Attachment \(index + 1)",
                mimeType: part.mimeType,
                sizeBytes: part.sizeBytes,
                isInline: part.isInline,
                contentID: part.contentID,
                resource: reference.resource
            )
        }
        return parser.structuredBody(
            messageID: messageID,
            headerBlock: parser.rawMessageString(from: headerData),
            plainText: plainBody?.plainText,
            html: htmlBody?.html,
            attachments: attachments,
            readReceiptNotification: receiptBody?.readReceiptNotification
        )
    }

    private func fetchAndDecodeStructuredPart(
        _ part: IMAPBodyStructurePart,
        fetched: [String: Data],
        uid: Int,
        parser: IMAPMessageBodyParser,
        tagCounter: inout Int
    ) async throws -> MessageBody {
        if let data = fetched[part.section] {
            return parser.decodedStructuredPart(data, part: part)
        }
        let data = try await fetchMessagePartData(
            uid: uid,
            section: part.section,
            tagCounter: &tagCounter
        )
        return parser.decodedStructuredPart(data, part: part)
    }

    /// What one FETCH returned for a message. `responses` has the text of the
    /// responses without section contents.
    private struct FetchedMessageItems {
        var responses: [String] = []
        var sections: [String: Data] = [:]
    }

    /// Fetches several items of one message in a single round trip. Contents are
    /// matched to the `BODY[<section>]` label the server gave them, since it may
    /// answer in any order, in several responses and with other updates between.
    /// Anything the server left out is missing from the result, and so is
    /// everything when it refuses the command. The caller then asks separately.
    private func fetchMessageItems(
        sections: [String],
        includingStructure: Bool,
        uid: Int,
        tagCounter: inout Int
    ) async throws -> FetchedMessageItems {
        var fetched = FetchedMessageItems()
        guard !rejectsCombinedFetch else { return fetched }
        let items = (includingStructure ? ["BODYSTRUCTURE"] : []) + sections.map { "BODY.PEEK[\($0)]" }
        let tag = nextTag(&tagCounter)
        try await transport.writeLine("\(tag) UID FETCH \(uid) (\(items.joined(separator: " ")))")
        while true {
            let line = try await readLine(commandName: "UID FETCH")
            if line.hasPrefix("\(tag) ") {
                do {
                    try Self.validateTaggedResponse(line, tag: tag, commandName: "UID FETCH")
                } catch IMAPClientError.commandFailed {
                    // NO can be about this one message. BAD means the server
                    // does not take the combined form at all.
                    rejectsCombinedFetch = line.split(separator: " ").dropFirst().first?.uppercased() == "BAD"
                    return FetchedMessageItems()
                }
                return fetched
            }
            var contents: [String: Data] = [:]
            let response = try await readResponseLineResolvingLiterals(line, commandName: "UID FETCH") { prefix, data in
                guard let label = Self.trailingSectionLabel(in: prefix) else {
                    return prefix + Self.responseLiteralToken(String(decoding: data, as: UTF8.self))
                }
                contents[label.section] = data
                return String(prefix[..<label.start])
            }
            let responseUIDs = Self.fetchUIDValues(in: response)
            guard response.hasPrefix("* "),
                  response.range(of: " FETCH ", options: .caseInsensitive) != nil,
                  !responseUIDs.isEmpty,
                  responseUIDs.allSatisfy({ $0 == uid })
            else { continue }
            contents.merge(Self.inlineSections(in: response)) { literal, _ in literal }
            fetched.responses.append(response)
            fetched.sections.merge(contents) { first, _ in first }
        }
    }

    private func fetchMessagePartData(
        uid: Int,
        section: String,
        tagCounter: inout Int
    ) async throws -> Data {
        let tag = nextTag(&tagCounter)
        try await transport.writeLine("\(tag) UID FETCH \(uid) (BODY.PEEK[\(section)])")
        while true {
            let line = try await readLine(commandName: "UID FETCH")
            if line.hasPrefix("\(tag) ") {
                try Self.validateTaggedResponse(line, tag: tag, commandName: "UID FETCH")
                throw IMAPClientError.malformedResponse(line)
            }
            guard let literalByteCount = Self.fetchLiteralByteCount(in: line, uid: uid) else {
                continue
            }
            let literal = try await readLiteralData(
                byteCount: literalByteCount,
                commandName: "UID FETCH"
            )
            try await readFetchLiteralCompletion(
                tag: tag,
                uid: uid,
                prefixUIDs: Self.fetchUIDValues(in: line)
            )
            return literal
        }
    }

    /// The `BODY[<section>]` label right before a literal, if the literal has one.
    private static func trailingSectionLabel(in prefix: String) -> (section: String, start: String.Index)? {
        // `~` marks a binary literal, and `<0>` the start of a partial section.
        guard let range = prefix.range(
            of: #"BODY(\.PEEK)?\[[^\]"]*\](<\d+>)?\s*~?$"#,
            options: [.regularExpression, .caseInsensitive]
        ), isFetchAttributeBoundary(before: range.lowerBound, in: prefix) else { return nil }
        return sectionName(in: prefix[range]).map { ($0, range.lowerBound) }
    }

    private static func sectionName(in label: Substring) -> String? {
        guard let open = label.firstIndex(of: "["), let close = label.firstIndex(of: "]") else { return nil }
        return label[label.index(after: open) ..< close].uppercased()
    }

    /// Sections sent as `NIL` or as a quoted string instead of a literal.
    private static func inlineSections(in response: String) -> [String: Data] {
        let label = #"BODY(\.PEEK)?\["#
        guard response.range(of: label, options: [.regularExpression, .caseInsensitive]) != nil else { return [:] }
        var sections: [String: Data] = [:]
        var isInsideQuotedString = false
        var index = response.startIndex
        while index < response.endIndex {
            let character = response[index]
            if isInsideQuotedString, character == "\\" {
                response.formIndex(after: &index)
                guard index < response.endIndex else { break }
            } else if character == "\"" {
                isInsideQuotedString.toggle()
            } else if !isInsideQuotedString,
                      character == "B" || character == "b",
                      isFetchAttributeBoundary(before: index, in: response),
                      let range = response[index...].range(
                          of: label + #"[^\]"]*\](<\d+>)?\s+"#,
                          options: [.regularExpression, .caseInsensitive, .anchored]
                      ),
                      let section = sectionName(in: response[range]) {
                var parser = IMAPSExpressionParser(String(response[range.upperBound...]))
                switch parser.parseValue() {
                case .nilValue: sections[section] = Data()
                case .string(let value): sections[section] = Data(value.utf8)
                default: break
                }
                index = range.upperBound
                continue
            }
            response.formIndex(after: &index)
        }
        return sections
    }

    private func readLiteralData(
        byteCount: Int,
        commandName: String
    ) async throws -> Data {
        var remaining = byteCount
        var data = Data()
        while remaining > 0 {
            let chunk = try await readData(maxLength: remaining, commandName: commandName)
            guard !chunk.isEmpty else {
                throw IMAPClientError.transport("Connection closed while reading IMAP literal.")
            }
            let consumed = min(chunk.count, remaining)
            data.append(chunk.prefix(consumed))
            remaining -= consumed
        }
        return data
    }

    private func readFetchLiteralCompletion(
        tag: String,
        uid: Int,
        prefixUIDs: [Int]
    ) async throws {
        // Exchange may emit UID on the continuation line after the literal.
        // Only metadata before the FETCH close marker belongs to this response;
        // later untagged responses must not satisfy UID validation.
        var trailingResponses: [String] = []
        var fetchContinuationOpen = true
        while true {
            let line = try await readLine(commandName: "UID FETCH")
            if line.hasPrefix("\(tag) ") {
                try Self.validateTaggedResponse(line, tag: tag, commandName: "UID FETCH")
                let responseUIDs = prefixUIDs
                    + trailingResponses.flatMap(Self.fetchUIDValues(in:))
                guard !fetchContinuationOpen,
                      !responseUIDs.isEmpty,
                      responseUIDs.allSatisfy({ $0 == uid })
                else {
                    throw IMAPClientError.malformedResponse(
                        trailingResponses.joined(separator: "\n")
                    )
                }
                return
            }
            guard fetchContinuationOpen else {
                continue
            }
            guard !line.hasPrefix("* ") else {
                throw IMAPClientError.malformedResponse(line)
            }
            trailingResponses.append(line)
            fetchContinuationOpen = !line
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .hasSuffix(")")
        }
    }

    public func loginAndFetchMessageSource(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uid: Int
    ) async throws -> IMAPMessageSource {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            operationClass: .foreground
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            return try await fetchMessageSource(uid: uid, tagCounter: &tagCounter)
        }
    }

    public func loginAndFetchMessageBody(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        messageID: MessageHeader.ID,
        folderPath: String,
        uid: Int
    ) async throws -> MessageBody {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            operationClass: .foreground
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            return try await fetchMessageBody(
                messageID: messageID,
                uid: uid,
                tagCounter: &tagCounter
            )
        }
    }

    public func loginAndFetchMessagePart(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uid: Int,
        section: String,
        transferEncoding: String
    ) async throws -> Data {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            operationClass: .foreground
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            let data = try await fetchMessagePartData(
                uid: uid,
                section: section,
                tagCounter: &tagCounter
            )
            return try Self.decodeTransferEncoding(data, encoding: transferEncoding)
        }
    }

    /// With an expected UIDVALIDITY, reselect and check the mailbox before changing flags.
    public func loginAndSetMessageFlag(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uids: [Int],
        flag: IMAPSystemFlag,
        isEnabled: Bool,
        expectedUIDValidity: Int? = nil
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty else { return }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter, expectedUIDValidity: expectedUIDValidity)
            try await storeFlag(
                uids: uids,
                flag: flag,
                isEnabled: isEnabled,
                tagCounter: &tagCounter
            )
        }
    }

    public func loginAndSetMessageKeyword(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uids: [Int],
        keyword: IMAPMessageKeyword,
        isEnabled: Bool
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty else { return }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            try await storeKeyword(
                uids: uids,
                keyword: keyword,
                isEnabled: isEnabled,
                tagCounter: &tagCounter
            )
        }
    }

    /// Adds or removes Gmail labels with `UID STORE ±X-GM-LABELS`. Callers must
    /// only invoke this against servers advertising `X-GM-EXT-1`.
    public func loginAndSetMessageLabels(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uids: [Int],
        labels: [String],
        isEnabled: Bool
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty, !labels.isEmpty else { return }
        let command = try Self.storeLabelsCommand(uids: uids, labels: labels, isEnabled: isEnabled)

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter)
            _ = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "UID STORE",
                command: command
            )
        }
    }

    /// Renders `UID STORE <set> ±X-GM-LABELS (<labels>)`. System labels
    /// (`\Inbox`, `\Starred`, …) go out as backslash atoms; user labels are
    /// quoted modified-UTF-7 mailbox names, mirroring how Gmail lists them.
    static func storeLabelsCommand(uids: [Int], labels: [String], isEnabled: Bool) throws -> String {
        let operation = isEnabled ? "+X-GM-LABELS" : "-X-GM-LABELS"
        let tokens = try labels.map { label -> String in
            if label.hasPrefix("\\"), label.dropFirst().allSatisfy(\.isLetter) {
                return label
            }
            return try quotedMailboxName(label)
        }
        return "UID STORE \(uidSet(uids)) \(operation) (\(tokens.joined(separator: " ")))"
    }

    /// Moves messages and retains provider-assigned destination identities for Undo.
    public func loginAndMoveMessagesWithResult(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        sourceFolderPath: String,
        uids: [Int],
        destinationFolderPath: String,
        expectedSourceUIDValidity: Int? = nil
    ) async throws -> IMAPMoveResult {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty, sourceFolderPath != destinationFolderPath else { return IMAPMoveResult() }
        return try await withAuthenticatedSession(
            configuration: configuration, credential: credential, retriesAfterDisconnect: false
        ) { tagCounter in
            let selected = try await select(folderPath: sourceFolderPath, tagCounter: &tagCounter,
                                            force: expectedSourceUIDValidity != nil)
            if let expectedSourceUIDValidity, selected.uidValidity != expectedSourceUIDValidity {
                throw MailBackendError.backendSpecific(message: String(
                    localized: "The mailbox changed on the server. Refresh it before you undo the move.", bundle: .module
                ))
            }
            try Task.checkCancellation()
            do {
                let responses = try await execute(
                    tag: nextTag(&tagCounter), commandName: "UID MOVE",
                    command: "UID MOVE \(Self.uidSet(uids)) \(Self.quotedMailboxName(destinationFolderPath))",
                    includeTaggedResponse: true
                )
                return IMAPMoveResult.parse(responses: responses, requestedUIDs: uids)
            } catch IMAPClientError.commandFailed(_, let response)
                where response.split(separator: " ").dropFirst().first?.uppercased() == "BAD" {
                    // A NO may follow a partial MOVE (RFC 6851). Only unsupported
                    // command syntax may fall back to COPY, avoiding duplicate mail.
                    return try await copyThenDeleteMessages(
                        uids: uids, destinationFolderPath: destinationFolderPath, tagCounter: &tagCounter
                    )
                }
        }
    }

    /// Moves messages while preserving the existing caller contract.
    public func loginAndMoveMessages(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        sourceFolderPath: String,
        uids: [Int],
        destinationFolderPath: String
    ) async throws {
        _ = try await loginAndMoveMessagesWithResult(
            configuration: configuration, credential: credential, sourceFolderPath: sourceFolderPath,
            uids: uids, destinationFolderPath: destinationFolderPath
        )
    }

    /// Throws ``IMAPCopyOutcomeUnknownError`` if the server got the command but its answer was lost.
    public func loginAndCopyMessages(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        sourceFolderPath: String,
        uids: [Int],
        destinationFolderPath: String
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty, sourceFolderPath != destinationFolderPath else { return }

        var didSendCopy = false
        do {
            try await withAuthenticatedSession(
                configuration: configuration,
                credential: credential,
                retriesAfterDisconnect: false
            ) { tagCounter in
                _ = try await select(folderPath: sourceFolderPath, tagCounter: &tagCounter)
                didSendCopy = true
                try await copyMessages(
                    uids: uids,
                    destinationFolderPath: destinationFolderPath,
                    tagCounter: &tagCounter
                )
            }
        } catch {
            // RFC 3501 requires a refused COPY to leave the destination unchanged.
            if case IMAPClientError.commandFailed = error { throw error }
            throw didSendCopy ? IMAPCopyOutcomeUnknownError() : error
        }
    }

    /// With an expected UIDVALIDITY, reselect and check the mailbox before marking or expunging UIDs.
    public func loginAndPermanentlyDeleteMessages(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        uids: [Int],
        expectedUIDValidity: Int? = nil
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        guard !uids.isEmpty else { return }

        try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            _ = try await select(folderPath: folderPath, tagCounter: &tagCounter, expectedUIDValidity: expectedUIDValidity)
            try await requireTargetedExpungeSupport(tagCounter: &tagCounter)
            try await storeFlag(
                uids: uids,
                flag: .deleted,
                isEnabled: true,
                tagCounter: &tagCounter
            )
            try await expungeDeletedMessages(uids: uids, tagCounter: &tagCounter)
        }
    }

    @discardableResult
    public func loginAndAppendMessage(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        messageData: Data,
        flags: Set<IMAPSystemFlag> = [.seen]
    ) async throws -> IMAPAppendResult {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential,
            retriesAfterDisconnect: false
        ) { tagCounter in
            try await appendMessage(
                folderPath: folderPath,
                messageData: messageData,
                flags: flags,
                tagCounter: &tagCounter
            )
        }
    }

    public func loginAndIdleEvents(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        stopAfterEventCount: Int? = nil
    ) async -> AsyncThrowingStream<IMAPIdleEvent, any Error> {
        // Folder switches replace the dedicated IDLE lease. Close the old
        // transport and await its socket teardown before allowing a new stream
        // to authenticate, otherwise the old blocked reader could consume the
        // new session's protocol bytes.
        if idleSessionGeneration != 0 {
            idleSessionGeneration &+= 1
            await resetAuthenticatedSession()
        }
        idleSessionGeneration &+= 1
        let generation = idleSessionGeneration
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await runIdleSession(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderPath,
                        stopAfterEventCount: stopAfterEventCount,
                        generation: generation,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    // A timed-out/cancelled IDLE read closes the transport to
                    // prevent an orphan reader from consuming future protocol
                    // bytes. Clear the cached session identity as well so the
                    // next subscription performs a fresh connect/login.
                    if case IMAPClientError.transport(let message) = error,
                       message.hasPrefix("Timed out waiting for IMAP") {
                        invalidateAuthenticatedSessionAfterTransportClose(generation: generation)
                    } else {
                        await self.teardownIdleSession(generation: generation)
                    }
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
                Task { await self.cancelIdleSession(generation: generation) }
            }
        }
    }

    private func cancelIdleSession(generation: Int) async {
        guard generation == idleSessionGeneration else { return }
        await teardownIdleSession(generation: generation)
    }

    private func teardownIdleSession(generation: Int) async {
        guard generation == idleSessionGeneration else { return }
        idleSessionGeneration &+= 1
        await resetAuthenticatedSession()
    }

    private func connectAndLogin(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        tagCounter: inout Int
    ) async throws {
        // Validate before opening any socket so callers never see a partial connection.
        try Self.validateLoginCredential(credential)

        try await transport.connect(to: configuration.incoming)
        let greeting = try await readLine(commandName: "CONNECT")
        guard greeting.uppercased().hasPrefix("* OK") else {
            throw IMAPClientError.connectionRejected(greeting)
        }
        noteServerCapabilities(fromResponseLine: greeting)

        if configuration.incoming.tlsMode == .startTLS {
            // Verify the server actually advertises STARTTLS before issuing it.
            // A server that does not offer STARTTLS may be a stripping attacker;
            // refuse to fall through to a plaintext LOGIN. Mirrors the SMTP path.
            let capabilityResponses = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "CAPABILITY",
                command: "CAPABILITY"
            )
            guard Self.responseAdvertisesSTARTTLS(capabilityResponses) else {
                throw IMAPClientError.unsupportedTLSMode(.startTLS)
            }
            _ = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "STARTTLS",
                command: "STARTTLS"
            )
            try await transport.upgradeToTLS(server: configuration.incoming)
        }

        switch credential.authentication {
        case .xoauth2:
            let sasl = XOAuth2SASLEncoder.encode(
                email: credential.incomingUsername,
                accessToken: credential.secret
            )
            try await authenticateXOAuth2(sasl: sasl, tagCounter: &tagCounter)
        case .password, .appPassword, .encryptedPassword:
            _ = try await execute(
                tag: nextTag(&tagCounter),
                commandName: "LOGIN",
                command: "LOGIN \(Self.quoted(credential.incomingUsername)) \(Self.quoted(credential.secret))"
            )
        case .none:
            // Refuse to send a LOGIN command without an authentication method.
            throw IMAPClientError.authenticationFailed(
                "IMAP login requires an authentication method."
            )
        }
    }

    /// Returns `true` if any untagged `CAPABILITY` response advertises STARTTLS.
    private static func responseAdvertisesSTARTTLS(_ responses: [String]) -> Bool {
        responses.contains { line in
            guard line.range(of: "CAPABILITY", options: .caseInsensitive) != nil else {
                return false
            }
            return line.uppercased()
                .split(whereSeparator: \.isWhitespace)
                .contains("STARTTLS")
        }
    }

    /// Issues `AUTHENTICATE XOAUTH2 <sasl>` and handles the optional `+` error
    /// challenge that servers send before returning `NO`.
    private func authenticateXOAuth2(sasl: String, tagCounter: inout Int) async throws {
        let tag = nextTag(&tagCounter)
        try await transport.writeLine("\(tag) AUTHENTICATE XOAUTH2 \(sasl)")

        while true {
            let line = try await readLine(commandName: "AUTHENTICATE XOAUTH2")
            if line.hasPrefix("\(tag) ") {
                let response = line.dropFirst(tag.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if response.hasPrefix("OK") {
                    noteServerCapabilities(fromResponseLine: line)
                    return
                }
                throw IMAPClientError.authenticationOrConnectionLimitFailed(line)
            }
            if line.hasPrefix("+ ") {
                // Server sent a base64-encoded error JSON — respond with an empty
                // string to let the server surface the tagged NO response.
                try await transport.writeLine("")
                continue
            }
            // Gmail lists what it offers after sign-in in an untagged line, not in the tagged OK.
            noteServerCapabilities(fromResponseLine: line)
        }
    }

    private static func validateLoginCredential(
        _ credential: MailAccountCredential
    ) throws {
        guard !containsNUL(credential.incomingUsername),
              !containsNUL(credential.secret)
        else {
            throw IMAPClientError.malformedResponse(
                "IMAP credentials cannot contain NUL characters."
            )
        }
    }

    private static func containsNUL(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value == 0 }
    }

    private func execute(
        tag: String,
        commandName: String,
        command: String,
        includeTaggedResponse: Bool = false
    ) async throws -> [String] {
        try await transport.writeLine("\(tag) \(command)")
        return try await readTaggedResponses(tag: tag, commandName: commandName, includeTaggedResponse: includeTaggedResponse)
    }

    private func readTaggedResponses(
        tag: String,
        commandName: String,
        includeTaggedResponse: Bool = false
    ) async throws -> [String] {
        var untaggedResponses: [String] = []

        while true {
            let line = try await readResponseLineResolvingLiterals(
                readLine(commandName: commandName),
                commandName: commandName
            ) { prefix, data in
                prefix + Self.responseLiteralToken(String(decoding: data, as: UTF8.self))
            }
            guard line.hasPrefix("\(tag) ") else {
                if commandName == "CAPABILITY" || commandName == "LOGIN" {
                    noteServerCapabilities(fromResponseLine: line)
                }
                untaggedResponses.append(line)
                continue
            }

            let response = line.dropFirst(tag.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let uppercasedResponse = response.uppercased()
            if uppercasedResponse.hasPrefix("OK") {
                if commandName == "LOGIN" {
                    noteServerCapabilities(fromResponseLine: line)
                }
                return includeTaggedResponse ? untaggedResponses + [line] : untaggedResponses
            }
            if commandName == "LOGIN",
               uppercasedResponse.hasPrefix("NO")
               || uppercasedResponse.contains("AUTHENTICATION") {
                throw IMAPClientError.authenticationOrConnectionLimitFailed(line)
            }
            throw IMAPClientError.commandFailed(command: commandName, response: line)
        }
    }

    /// Reads the literals that `line` announces and the text after them.
    /// `replacing` gets the text before a literal and its bytes, and returns
    /// what stands for both in the result.
    private func readResponseLineResolvingLiterals(
        _ line: String,
        commandName: String,
        replacing: (_ prefix: String, _ literal: Data) -> String
    ) async throws -> String {
        // Resolve chained literals iteratively (not recursively) and bound the
        // total: each literal is individually capped by `trailingLiteral`, but a
        // single logical line may carry many of them. Without an aggregate cap a
        // server could chain thousands of near-cap literals (OOM) or millions of
        // zero-byte literals (unbounded recursion/iteration).
        var current = line
        var cumulativeLiteralBytes = 0
        var literalCount = 0
        while let literal = Self.trailingLiteral(in: current) {
            literalCount += 1
            guard literalCount <= Self.maxLiteralsPerResponseLine else {
                throw IMAPClientError.malformedResponse(
                    "IMAP response line contains too many literals."
                )
            }
            cumulativeLiteralBytes += literal.byteCount
            guard cumulativeLiteralBytes <= Self.maxLiteralByteCount else {
                throw IMAPClientError.malformedResponse(
                    "IMAP response line literals exceeded the maximum aggregate length."
                )
            }

            let prefix = String(current[..<literal.range.lowerBound])
            let literalData = try await readLiteralData(
                byteCount: literal.byteCount,
                commandName: commandName
            )
            let resolved = replacing(prefix, literalData)
            current = try await resolved + readLine(commandName: commandName)
        }
        return current
    }

    private func readLine(
        commandName: String,
        timeoutNanoseconds: UInt64? = nil,
        teardownGeneration: Int? = nil
    ) async throws -> String {
        // A line in memory cannot stall, so it needs no timer. The timer starts
        // as soon as a response has to wait for the server.
        if let line = await transport.bufferedLine() {
            return line
        }
        return try await withResponseTimeout(
            commandName: commandName,
            timeoutNanoseconds: timeoutNanoseconds,
            teardownGeneration: teardownGeneration
        ) {
            try await self.transport.readLine()
        }
    }

    private func readData(
        maxLength: Int,
        commandName: String
    ) async throws -> Data {
        if let data = await transport.bufferedData(maxLength: maxLength) {
            return data
        }
        return try await withResponseTimeout(commandName: commandName) {
            try await self.transport.readData(maxLength: maxLength)
        }
    }

    private func withResponseTimeout<T: Sendable>(
        commandName: String,
        timeoutNanoseconds: UInt64? = nil,
        teardownGeneration: Int? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timeoutNanoseconds = timeoutNanoseconds ?? responseTimeoutNanoseconds
        guard let timeoutNanoseconds else {
            return try await operation()
        }

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask {
                    try await operation()
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    throw IMAPClientError.transport(
                        "Timed out waiting for IMAP \(commandName) response."
                    )
                }

                do {
                    guard let result = try await group.next() else {
                        throw IMAPClientError.transport(
                            "Timed out waiting for IMAP \(commandName) response."
                        )
                    }
                    group.cancelAll()
                    return result
                } catch {
                    // Cancelling a Swift task does not necessarily interrupt a
                    // socket read. Close the transport before leaving the task
                    // group so an orphan reader cannot consume the next
                    // command's protocol bytes and desynchronise the session.
                    if case IMAPClientError.transport(let message) = error,
                       message.hasPrefix("Timed out waiting for IMAP") {
                        await self.disconnectTransportIfCurrent(generation: teardownGeneration)
                    }
                    group.cancelAll()
                    throw error
                }
            }
        } onCancel: {
            Task { await self.disconnectTransportIfCurrent(generation: teardownGeneration) }
        }
    }

    private func disconnectTransportIfCurrent(generation: Int?) async {
        if let generation {
            guard generation == idleSessionGeneration else { return }
            await transport.disconnect()
            return
        }
        // A command-session read torn down out of band takes the shared
        // authenticated session with it. Clearing only the socket left
        // `authenticatedSessionIdentity` set, so the next operation skipped
        // login and issued commands on a dead transport — every message open
        // that cancelled background work poisoned the following body fetch.
        await resetAuthenticatedSession()
    }

    private func runIdleSession(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        stopAfterEventCount: Int?,
        generation: Int,
        continuation: AsyncThrowingStream<IMAPIdleEvent, any Error>.Continuation
    ) async throws {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }

        var tagCounter = 1
        try await connectAndLogin(
            configuration: configuration,
            credential: credential,
            tagCounter: &tagCounter
        )
        // Always send SELECT, even if a reused session has this mailbox
        // cached: the watcher relies on the reported UIDVALIDITY to notice a
        // mailbox whose UIDs were reassigned.
        let selectedMailbox = try await select(folderPath: folderPath, tagCounter: &tagCounter, force: true)
        continuation.yield(.selected(uidValidity: selectedMailbox.uidValidity))

        let tag = nextTag(&tagCounter)
        try await transport.writeLine("\(tag) IDLE")
        try await readIdleContinuation(tag: tag, generation: generation)

        var emittedEvents = 0
        let idleDeadline = idleMaximumDurationNanoseconds.map {
            DispatchTime.now().uptimeNanoseconds + $0
        }
        while !Task.isCancelled {
            let timeoutNanoseconds = idleDeadline.map { deadline in
                max(1, deadline > DispatchTime.now().uptimeNanoseconds
                    ? deadline - DispatchTime.now().uptimeNanoseconds
                    : 1)
            }
            let line = try await readLine(
                commandName: "IDLE",
                timeoutNanoseconds: timeoutNanoseconds,
                teardownGeneration: generation
            )
            if line.hasPrefix("\(tag) ") {
                try Self.validateTaggedResponse(line, tag: tag, commandName: "IDLE")
                return
            }
            guard let event = IMAPIdleEvent.parse(line) else { continue }
            continuation.yield(event)
            emittedEvents += 1

            if let stopAfterEventCount,
               emittedEvents >= stopAfterEventCount {
                try await transport.writeLine("DONE")
                _ = try await readTaggedResponses(tag: tag, commandName: "IDLE")
                return
            }
        }

        try? await transport.writeLine("DONE")
    }

    private func readIdleContinuation(tag: String, generation: Int) async throws {
        while true {
            let line = try await readLine(
                commandName: "IDLE",
                teardownGeneration: generation
            )
            if line.hasPrefix("+") {
                return
            }
            if line.hasPrefix("*") {
                continue
            }
            if line.hasPrefix("\(tag) ") {
                let response = line.dropFirst(tag.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if response.hasPrefix("NO") {
                    throw IMAPClientError.idleNotSupported(response: line)
                }
                try Self.validateTaggedResponse(line, tag: tag, commandName: "IDLE")
                throw IMAPClientError.commandFailed(command: "IDLE", response: line)
            }
            throw IMAPClientError.malformedResponse(line)
        }
    }

    private static func validateTaggedResponse(
        _ line: String,
        tag: String,
        commandName: String
    ) throws {
        let response = line.dropFirst(tag.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if response.hasPrefix("OK") {
            return
        }
        throw IMAPClientError.commandFailed(command: commandName, response: line)
    }

    private func appendMessage(
        folderPath: String,
        messageData: Data,
        flags: Set<IMAPSystemFlag>,
        tagCounter: inout Int
    ) async throws -> IMAPAppendResult {
        // Strict IMAP servers (e.g. Fastmail) reject bare LF/CR in APPEND
        // literals. Normalize here so Sent-copy, drafts, and local fixtures
        // built with Swift multiline strings still APPEND cleanly.
        let wireMessageData = MIMEWireEncoding.crlfNormalizedMessageData(messageData)
        let tag = nextTag(&tagCounter)
        let flagTokens = flags
            .map(\.commandToken)
            .sorted()
            .joined(separator: " ")
        let flagsClause = flagTokens.isEmpty ? "" : " (\(flagTokens))"
        try await transport.writeLine(
            "\(tag) APPEND \(Self.quotedMailboxName(folderPath))\(flagsClause) {\(wireMessageData.count)}"
        )
        try await readLiteralContinuation(tag: tag, commandName: "APPEND")
        try await transport.writeData(wireMessageData)
        try await transport.writeData(Data("\r\n".utf8))
        let taggedResponse = try await readAppendTaggedResponse(tag: tag)
        return IMAPAppendResult.parse(from: taggedResponse)
    }

    private func readAppendTaggedResponse(tag: String) async throws -> String {
        while true {
            let line = try await readLine(commandName: "APPEND")
            guard line.hasPrefix("\(tag) ") else {
                continue
            }
            let response = line.dropFirst(tag.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            if response.hasPrefix("OK") {
                return line
            }
            throw IMAPClientError.commandFailed(command: "APPEND", response: line)
        }
    }

    private func readLiteralContinuation(
        tag: String,
        commandName: String
    ) async throws {
        while true {
            let line = try await readLine(commandName: commandName)
            if line.hasPrefix("+") {
                return
            }
            if line.hasPrefix("*") {
                continue
            }
            if line.hasPrefix("\(tag) ") {
                throw IMAPClientError.commandFailed(command: commandName, response: line)
            }
            throw IMAPClientError.malformedResponse(line)
        }
    }

    private func select(
        folderPath: String,
        tagCounter: inout Int,
        force: Bool = false,
        expectedUIDValidity: Int? = nil
    ) async throws -> IMAPSelectedMailbox {
        if reusesAuthenticatedSession, !force, expectedUIDValidity == nil,
           let selectedMailboxState,
           selectedMailboxState.folderPath == folderPath {
            return selectedMailboxState.mailbox
        }
        let condstoreModifier = serverCapabilities.supportsCONDSTORE ? " (CONDSTORE)" : ""
        let responses = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "SELECT",
            command: "SELECT \(Self.quotedMailboxName(folderPath))\(condstoreModifier)"
        )
        let selectedMailbox = IMAPSelectedMailbox.parse(from: responses)
        if let expectedUIDValidity, expectedUIDValidity <= 0 || selectedMailbox.uidValidity != expectedUIDValidity {
            selectedMailboxState = nil
            throw IMAPClientError.commandFailed(command: "SELECT", response: "Mailbox UIDVALIDITY changed or was unavailable.")
        }
        if reusesAuthenticatedSession {
            selectedMailboxState = SelectedMailboxState(
                folderPath: folderPath,
                mailbox: selectedMailbox
            )
        }
        return selectedMailbox
    }

    private func storeFlag(
        uids: [Int],
        flag: IMAPSystemFlag,
        isEnabled: Bool,
        tagCounter: inout Int
    ) async throws {
        let operation = isEnabled ? "+FLAGS.SILENT" : "-FLAGS.SILENT"
        _ = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID STORE",
            command: "UID STORE \(Self.uidSet(uids)) \(operation) (\(flag.commandToken))"
        )
    }

    private func storeKeyword(
        uids: [Int],
        keyword: IMAPMessageKeyword,
        isEnabled: Bool,
        tagCounter: inout Int
    ) async throws {
        let operation = isEnabled ? "+FLAGS.SILENT" : "-FLAGS.SILENT"
        _ = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID STORE",
            command: "UID STORE \(Self.uidSet(uids)) \(operation) (\(keyword.commandToken))"
        )
    }

    private func copyThenDeleteMessages(
        uids: [Int], destinationFolderPath: String, tagCounter: inout Int
    ) async throws -> IMAPMoveResult {
        try Task.checkCancellation()
        try await requireTargetedExpungeSupport(tagCounter: &tagCounter)
        let responses = try await execute(
            tag: nextTag(&tagCounter), commandName: "UID COPY",
            command: "UID COPY \(Self.uidSet(uids)) \(Self.quotedMailboxName(destinationFolderPath))",
            includeTaggedResponse: true
        )
        try Task.checkCancellation()
        try await storeFlag(uids: uids, flag: .deleted, isEnabled: true, tagCounter: &tagCounter)
        try Task.checkCancellation()
        try await expungeDeletedMessages(uids: uids, tagCounter: &tagCounter)
        return IMAPMoveResult.parse(responses: responses, requestedUIDs: uids)
    }

    private func copyMessages(
        uids: [Int],
        destinationFolderPath: String,
        tagCounter: inout Int
    ) async throws {
        _ = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID COPY",
            command: "UID COPY \(Self.uidSet(uids)) \(Self.quotedMailboxName(destinationFolderPath))"
        )
    }

    private func expungeDeletedMessages(
        uids: [Int],
        tagCounter: inout Int
    ) async throws {
        try await requireTargetedExpungeSupport(tagCounter: &tagCounter)
        _ = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID EXPUNGE",
            command: "UID EXPUNGE \(Self.uidSet(uids))"
        )
    }

    /// Plain EXPUNGE can delete unrelated messages that already carry
    /// `\\Deleted`. Refuse to use it unless the server advertises UIDPLUS.
    /// Servers may offer it only after sign-in without saying so, so ask before refusing.
    private func requireTargetedExpungeSupport(tagCounter: inout Int) async throws {
        if !serverCapabilities.supportsUIDPlus {
            _ = try await execute(tag: nextTag(&tagCounter), commandName: "CAPABILITY", command: "CAPABILITY")
        }
        guard serverCapabilities.supportsUIDPlus else {
            throw IMAPClientError.commandNotSupported(
                command: "UID EXPUNGE",
                response: "Server did not advertise UIDPLUS."
            )
        }
    }

    private func fetchMessageListings(
        uids: [Int],
        includeSnippet: Bool = true,
        tagCounter: inout Int
    ) async throws -> [IMAPMessageListing] {
        // X-GM-LABELS is only valid on servers advertising X-GM-EXT-1; others
        // reject the whole FETCH, so it is added strictly behind the capability.
        let labelAttribute = serverCapabilities.supportsGmailExtensions ? " X-GM-LABELS" : ""
        // References rides along on the listing fetch so cached headers can
        // join conversations that lack In-Reply-To (ADR-0074). Related-header
        // discovery passes includeSnippet: false so its candidate fetch stays
        // inside §4's enumerated metadata set — no body bytes at all.
        let snippetAttribute = includeSnippet
            ? " BODY.PEEK[TEXT]<0.\(Self.messageListingPreviewByteLimit)>"
            : ""
        let fetchResponses = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID FETCH",
            command: "UID FETCH \(uids.map(String.init).joined(separator: ",")) "
                + "(FLAGS INTERNALDATE ENVELOPE\(labelAttribute)\(snippetAttribute) "
                + "BODY.PEEK[HEADER.FIELDS (REFERENCES)])"
        )
        return fetchResponses
            .compactMap(IMAPMessageListing.parse)
            .sorted { lhs, rhs in
                if lhs.date == rhs.date {
                    return lhs.uid > rhs.uid
                }
                return lhs.date > rhs.date
            }
    }

    private func nextTag(_ counter: inout Int) -> String {
        defer { counter += 1 }
        return String(format: "A%04d", counter)
    }

    private static func messageUIDs(from responses: [String]) -> [Int] {
        responses
            .flatMap { response -> [Int] in
                guard let searchRange = response.range(
                    of: "* SEARCH",
                    options: [.anchored, .caseInsensitive]
                ) else {
                    return []
                }
                return response
                    .suffix(from: searchRange.upperBound)
                    .split(whereSeparator: \.isWhitespace)
                    .compactMap { Int($0) }
            }
    }

    private static func bodyLiteralByteCount(in line: String, uid: Int) -> Int? {
        guard line.hasPrefix("* "),
              line.range(of: " FETCH ", options: .caseInsensitive) != nil,
              isRawMessageFetchLine(line),
              line.hasSuffix("}"),
              let openBrace = line.lastIndex(of: "{")
        else {
            return nil
        }

        let fetchUIDs = fetchUIDValues(in: line)
        guard fetchUIDs.isEmpty || fetchUIDs.allSatisfy({ $0 == uid }) else {
            return nil
        }

        let countStart = line.index(after: openBrace)
        let countEnd = line.index(before: line.endIndex)
        guard countStart < countEnd else { return nil }
        guard let count = Int(line[countStart ..< countEnd]),
              count >= 0,
              count <= maxLiteralByteCount
        else {
            return nil
        }
        return count
    }

    private static func fetchLiteralByteCount(in line: String, uid: Int) -> Int? {
        guard line.hasPrefix("* "),
              line.range(of: " FETCH ", options: .caseInsensitive) != nil,
              line.range(of: "BODY[", options: .caseInsensitive) != nil,
              line.hasSuffix("}"),
              let openBrace = line.lastIndex(of: "{")
        else { return nil }

        let fetchUIDs = fetchUIDValues(in: line)
        guard fetchUIDs.isEmpty || fetchUIDs.allSatisfy({ $0 == uid }) else {
            return nil
        }

        let countStart = line.index(after: openBrace)
        let countEnd = line.index(before: line.endIndex)
        guard countStart < countEnd,
              let count = Int(line[countStart ..< countEnd]),
              count >= 0,
              count <= maxLiteralByteCount
        else { return nil }
        return count
    }

    private static func decodeTransferEncoding(_ data: Data, encoding: String) throws -> Data {
        switch encoding.lowercased() {
        case "base64":
            let compact = String(decoding: data, as: UTF8.self)
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            guard let decoded = Data(base64Encoded: compact) else {
                throw IMAPClientError.malformedResponse("Invalid base64 message part.")
            }
            return decoded
        case "quoted-printable":
            return MIMEQuotedPrintableDecoder.decode(String(decoding: data, as: UTF8.self))
        default:
            return data
        }
    }

    private static func fetchUIDValues(in line: String) -> [Int] {
        var values: [Int] = []
        var index = line.startIndex
        var isInsideQuotedString = false
        var isEscaped = false
        while index < line.endIndex {
            let character = line[index]
            if isInsideQuotedString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideQuotedString = false
                }
                line.formIndex(after: &index)
                continue
            }

            if character == "\"" {
                isInsideQuotedString = true
                line.formIndex(after: &index)
                continue
            }

            if isFetchAttributeBoundary(before: index, in: line),
               let range = line[index...].range(
                   of: "UID",
                   options: [.anchored, .caseInsensitive]
               ) {
                var valueIndex = range.upperBound
                if valueIndex < line.endIndex,
                   !line[valueIndex].isWhitespace {
                    line.formIndex(after: &index)
                    continue
                }
                while valueIndex < line.endIndex, line[valueIndex].isWhitespace {
                    line.formIndex(after: &valueIndex)
                }
                let start = valueIndex
                while valueIndex < line.endIndex, line[valueIndex].isNumber {
                    line.formIndex(after: &valueIndex)
                }
                guard start < valueIndex,
                      let value = Int(line[start ..< valueIndex]),
                      valueIndex == line.endIndex
                      || line[valueIndex].isWhitespace
                      || line[valueIndex] == ")"
                else {
                    line.formIndex(after: &index)
                    continue
                }
                values.append(value)
                index = valueIndex
                continue
            }

            line.formIndex(after: &index)
        }
        return values
    }

    private static func isFetchAttributeBoundary(
        before index: String.Index,
        in line: String
    ) -> Bool {
        guard index > line.startIndex else { return true }
        let previousIndex = line.index(before: index)
        return line[previousIndex].isWhitespace || line[previousIndex] == "("
    }

    private static func isRawMessageFetchLine(_ line: String) -> Bool {
        IMAPRawMessageFetchLabel.isPresent(in: line)
    }

    /// Upper bound on an IMAP literal byte count. A literal announces how many
    /// bytes the client must then read; an absurd value (a buggy or hostile
    /// server sending `{999999999999}` and streaming data) would otherwise make
    /// `readLiteralData` accumulate unbounded memory. 512 MiB is far above any
    /// realistic message/attachment yet bounds the read.
    static let maxLiteralByteCount = 512 * 1024 * 1024

    /// Upper bound on the number of chained literals resolved within a single
    /// logical response line. Real IMAP lines carry at most a few dozen; this
    /// stops a server from spinning the resolver with a flood of tiny literals.
    static let maxLiteralsPerResponseLine = 65536

    static func trailingLiteral(in line: String) -> (range: Range<String.Index>, byteCount: Int)? {
        guard line.hasSuffix("}"),
              let openBrace = line.lastIndex(of: "{")
        else {
            return nil
        }

        let countStart = line.index(after: openBrace)
        let countEnd = line.index(before: line.endIndex)
        guard countStart < countEnd else { return nil }
        var countText = String(line[countStart ..< countEnd])
        if countText.last == "+" {
            countText.removeLast()
        }
        guard let byteCount = Int(countText),
              byteCount >= 0,
              byteCount <= maxLiteralByteCount
        else {
            return nil
        }
        return (openBrace ..< line.endIndex, byteCount)
    }

    /// The page token for messages with a UID below `uid`.
    static func pageToken(before uid: Int) -> String {
        "before:\(uid)"
    }

    private static func pageBoundary(from pageToken: String) throws -> Int {
        guard pageToken.hasPrefix("before:"),
              let boundary = Int(pageToken.dropFirst("before:".count))
        else {
            throw IMAPClientError.malformedResponse("Invalid IMAP page token: \(pageToken)")
        }
        return boundary
    }

    private static func searchTokens(for query: SearchQuery) throws -> [IMAPSearchToken] {
        if query.hasAttachments != nil {
            throw IMAPClientError.unsupportedSearchCriterion("attachment predicates")
        }

        var tokens: [IMAPSearchToken] = []
        appendTextTokens(query.text, to: &tokens)
        appendValueKey("FROM", value: query.from, to: &tokens)
        appendRecipientTokens(query.to, to: &tokens)
        appendReadTokens(query.isUnread, to: &tokens)
        appendFlaggedTokens(query.isFlagged, to: &tokens)
        appendValueKey("SUBJECT", value: query.subject, to: &tokens)
        appendDateTokens(query.dateRange, to: &tokens)
        return tokens.isEmpty ? [.atom("ALL")] : tokens
    }

    private static func appendTextTokens(
        _ value: String,
        to tokens: inout [IMAPSearchToken]
    ) {
        let terms = SearchPhrases.terms(in: value)
        guard !terms.isEmpty else { return }
        for term in terms {
            tokens.append(.atom("TEXT"))
            tokens.append(.astring(term))
        }
    }

    private static func appendValueKey(
        _ key: String,
        value: String?,
        to tokens: inout [IMAPSearchToken]
    ) {
        let normalized = value?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return }
        tokens.append(.atom(key))
        tokens.append(.astring(normalized))
    }

    private static func appendRecipientTokens(
        _ value: String?,
        to tokens: inout [IMAPSearchToken]
    ) {
        let normalized = value?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return }
        tokens.append(.atom("OR"))
        tokens.append(.atom("OR"))
        tokens.append(.atom("TO"))
        tokens.append(.astring(normalized))
        tokens.append(.atom("CC"))
        tokens.append(.astring(normalized))
        tokens.append(.atom("BCC"))
        tokens.append(.astring(normalized))
    }

    private static func appendReadTokens(
        _ isUnread: Bool?,
        to tokens: inout [IMAPSearchToken]
    ) {
        guard let isUnread else { return }
        tokens.append(.atom(isUnread ? "UNSEEN" : "SEEN"))
    }

    private static func appendFlaggedTokens(
        _ isFlagged: Bool?,
        to tokens: inout [IMAPSearchToken]
    ) {
        guard let isFlagged else { return }
        tokens.append(.atom(isFlagged ? "FLAGGED" : "UNFLAGGED"))
    }

    private static func appendDateTokens(
        _ range: ClosedRange<Date>?,
        to tokens: inout [IMAPSearchToken]
    ) {
        guard let range else { return }
        tokens.append(.atom("SINCE \(imapSearchDate(range.lowerBound))"))
        let exclusiveUpperBound = Calendar(identifier: .gregorian)
            .date(byAdding: .day, value: 1, to: range.upperBound) ?? range.upperBound
        tokens.append(.atom("BEFORE \(imapSearchDate(exclusiveUpperBound))"))
    }

    private static func imapSearchDate(_ date: Date) -> String {
        searchDateFormatter.string(from: date)
    }

    private static let searchDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "dd-MMM-yyyy"
        return formatter
    }()

    private static func uidSet(_ uids: [Int]) -> String {
        uids.map(String.init).joined(separator: ",")
    }

    private static func quoted(_ value: String) throws -> String {
        guard value.rangeOfCharacter(from: .newlines) == nil else {
            throw IMAPClientError.malformedResponse(
                "IMAP quoted strings cannot contain line breaks."
            )
        }

        var escaped = ""
        for character in value {
            switch character {
            case "\\":
                escaped.append("\\\\")
            case "\"":
                escaped.append("\\\"")
            default:
                escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }

    private static func responseLiteralToken(_ value: String) -> String {
        var escaped = ""
        for character in value {
            switch character {
            case "\\":
                escaped.append("\\\\")
            case "\"":
                escaped.append("\\\"")
            default:
                escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }

    private static func quotedMailboxName(_ value: String) throws -> String {
        try quoted(IMAPMailboxNameCodec.encode(value))
    }

    // MARK: - CONDSTORE (RFC 4551) delta-sync

    /// Connects, logs in, and performs a CONDSTORE delta sync for a folder.
    ///
    /// Selects the mailbox with `(CONDSTORE)` to get the current `HIGHESTMODSEQ`.
    /// If `sinceModSeq` equals the new value, returns immediately with empty
    /// changes — nothing changed since the last sync. Otherwise issues a
    /// `UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE sinceModSeq)` to retrieve
    /// changed messages and returns both the new modseq and the changes.
    ///
    /// When `sinceModSeq` is nil (first sync), returns the current modseq with
    /// empty changes so callers can seed the cache watermark.
    public func loginAndCONDSTORESync(
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        folderPath: String,
        since sinceModSeq: UInt64?
    ) async throws -> (highestModSeq: UInt64?, uidValidity: Int?, changes: [(uid: Int, flags: [String])]) {
        guard configuration.incoming.kind == .imap else {
            throw IMAPClientError.invalidServerKind(configuration.incoming.kind)
        }
        return try await withAuthenticatedSession(
            configuration: configuration,
            credential: credential
        ) { tagCounter in
            let selected = try await selectCONDSTORE(folderPath: folderPath, tagCounter: &tagCounter)
            // UIDVALIDITY is returned alongside the modseq so the caller can detect a
            // mailbox renumber even when HIGHESTMODSEQ is unchanged.
            guard let newModSeq = selected.highestModSeq else {
                return (nil, selected.uidValidity, [])
            }
            // Nothing changed — skip the fetch
            if let since = sinceModSeq, since == newModSeq {
                return (newModSeq, selected.uidValidity, [])
            }
            // First sync or modseq advanced — fetch changed messages
            guard let since = sinceModSeq else {
                return (newModSeq, selected.uidValidity, [])
            }
            let changes = try await fetchChangedMessages(since: since, tagCounter: &tagCounter)
            return (newModSeq, selected.uidValidity, changes)
        }
    }

    private func selectCONDSTORE(folderPath: String, tagCounter: inout Int) async throws -> IMAPSelectedMailbox {
        let condstoreModifier = serverCapabilities.supportsCONDSTORE ? " (CONDSTORE)" : ""
        let responses = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "SELECT",
            command: "SELECT \(Self.quotedMailboxName(folderPath))\(condstoreModifier)"
        )
        let selectedMailbox = IMAPSelectedMailbox.parse(from: responses)
        if reusesAuthenticatedSession {
            selectedMailboxState = SelectedMailboxState(
                folderPath: folderPath,
                mailbox: selectedMailbox
            )
        }
        return selectedMailbox
    }

    private func fetchChangedMessages(since modSeq: UInt64, tagCounter: inout Int) async throws -> [(uid: Int, flags: [String])] {
        let responses = try await execute(
            tag: nextTag(&tagCounter),
            commandName: "UID FETCH",
            command: "UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE \(modSeq))"
        )
        return responses.compactMap { Self.parseChangedMessageEntry(from: $0) }
    }

    // Internal (not private) so the delta-sync flag parse — a server-controlled,
    // crash-sensitive path — can be regression-tested directly.
    static func parseChangedMessageEntry(from line: String) -> (uid: Int, flags: [String])? {
        guard line.hasPrefix("* "),
              line.range(of: " FETCH ", options: .caseInsensitive) != nil,
              let uid = parseFetchUID(in: line)
        else {
            return nil
        }
        return (uid: uid, flags: parseRawFlags(in: line))
    }

    private static func parseFetchUID(in line: String) -> Int? {
        let uppercased = line.uppercased()
        var searchFrom = uppercased.startIndex
        while let range = uppercased[searchFrom...].range(of: "UID ") {
            let before = range.lowerBound
            if before > uppercased.startIndex {
                let prev = uppercased[uppercased.index(before: before)]
                guard prev.isWhitespace || prev == "(" else {
                    searchFrom = range.upperBound
                    continue
                }
            }
            var valueIndex = range.upperBound
            let numStart = valueIndex
            while valueIndex < uppercased.endIndex, uppercased[valueIndex].isNumber {
                uppercased.formIndex(after: &valueIndex)
            }
            if numStart < valueIndex, let uid = Int(uppercased[numStart ..< valueIndex]) {
                return uid
            }
            searchFrom = range.upperBound
        }
        return nil
    }

    private static func parseRawFlags(in line: String) -> [String] {
        // Search and slice the SAME string. Computing the marker range on
        // `line.uppercased()` and then slicing `line` is unsafe: `uppercased()`
        // can change a string's UTF-8 length (e.g. U+0250 'ɐ' → 'Ɐ' is 2→3
        // bytes), so a `String.Index` from the uppercased copy can point past
        // `line`'s end and trap. IMAP FLAGS keyword atoms and X-GM-LABELS are
        // server-controlled, so a hostile/buggy server could crash delta-sync.
        // A case-insensitive search on `line` keeps the indices and the slice in
        // one string and preserves the flags' original case.
        guard let flagsRange = line.range(of: "FLAGS (", options: .caseInsensitive) else { return [] }
        let start = flagsRange.upperBound
        guard let end = line[start...].firstIndex(of: ")") else { return [] }
        return String(line[start ..< end])
            .split(whereSeparator: \.isWhitespace)
            .map { String($0) }
    }
}

private struct IMAPEnvelope {
    let date: Date
    let subject: String
    let from: [Correspondent]
    let replyTo: [Correspondent]
    let to: [Correspondent]
    let cc: [Correspondent]
    let bcc: [Correspondent]
    let inReplyTo: String?
    let messageID: String
}

enum IMAPDateParser {
    private static let formats = [
        "EEE, d MMM yyyy HH:mm:ss Z",
        "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z",
        "d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm zzz",
        "d MMM yyyy HH:mm zzz",
        // Zone-less dates are malformed per RFC 5322 but appear in the
        // wild; tried last after every zone-bearing form. The formatter's
        // UTC time zone is assumed, which beats dropping the date.
        "EEE, d MMM yyyy HH:mm:ss",
        "d MMM yyyy HH:mm:ss",
        "EEE, d MMM yyyy HH:mm",
        "d MMM yyyy HH:mm"
    ]

    // Date headers are parsed for every envelope in a FETCH response. Keep
    // configured formatters around instead of rebuilding and mutating one for
    // every candidate. Foundation's configured DateFormatter instances are
    // safe for concurrent reads on the modern 64-bit platforms Brev supports.
    private static let formatterLock = NSLock()
    private nonisolated(unsafe) static var formatterCache: [String: DateFormatter] = [:]

    private static let internalDateFormats = [
        "d-MMM-yyyy HH:mm:ss Z",
        "d-MMM-yyyy HH:mm:ss zzz"
    ]

    static func internalDate(from value: String?) -> Date? {
        guard let value else { return nil }
        if let fast = parseInternalDateFast(value) {
            return fast
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for format in internalDateFormats {
            if let date = formatter(for: format).date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    static func date(from value: String?) -> Date? {
        guard let value else { return nil }
        if let fast = parseRFC5322Fast(value) {
            return fast
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var candidates = [trimmed]
        let withoutTrailingComments = strippingTrailingComments(from: trimmed)
        if withoutTrailingComments != trimmed {
            candidates.append(withoutTrailingComments)
        }

        for candidate in candidates {
            for format in formats {
                if let date = formatter(for: format).date(from: candidate) {
                    return date
                }
            }
        }
        return nil
    }

    /// Lock-free ASCII parser for IMAP `INTERNALDATE` (`"27-Dec-2026 14:35:10 +0100"` or `GMT`/`UTC`/`UT`).
    /// Falls back to `nil` (so `DateFormatter` handles named zones or exotic variants identically).
    private static func parseInternalDateFast(_ raw: String) -> Date? {
        if let result = raw.utf8.withContiguousStorageIfAvailable({ parseInternalDateBytes($0) }) {
            return result
        }
        let copied = Array(raw.utf8)
        return copied.withUnsafeBufferPointer { parseInternalDateBytes($0) }
    }

    /// Lock-free ASCII parser for RFC 5322 `Date` headers, including optional weekday verification,
    /// optional seconds, `±HHMM`/`GMT`/`UTC`/`UT`/zone-less offsets, and trailing `(...)` comments.
    /// Falls back to `nil` for named zones (e.g. `PST`, `CET`) or unusual inputs so `DateFormatter` runs.
    private static func parseRFC5322Fast(_ raw: String) -> Date? {
        if let result = raw.utf8.withContiguousStorageIfAvailable({ parseRFC5322Bytes($0) }) {
            return result
        }
        let copied = Array(raw.utf8)
        return copied.withUnsafeBufferPointer { parseRFC5322Bytes($0) }
    }

    private static func parseInternalDateBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        var start = 0
        var end = bytes.count
        trimASCIIWhitespace(bytes, start: &start, end: &end)
        guard end - start >= 20 else { return nil }

        var index = start
        guard let day = parseDigits(bytes, index: &index, end: end, minDigits: 1, maxDigits: 2),
              index < end, bytes[index] == 0x2D /* '-' */
        else { return nil }
        index += 1
        guard let month = parseMonth(bytes, index: &index, end: end),
              index < end, bytes[index] == 0x2D /* '-' */
        else { return nil }
        index += 1
        guard let year = parseDigits(bytes, index: &index, end: end, minDigits: 4, maxDigits: 4),
              (1600 ... 9999).contains(year),
              day >= 1, day <= daysInMonth(year: year, month: month),
              skipASCIISpaces(bytes, index: &index, end: end) > 0
        else { return nil }

        guard let hour = parseDigits(bytes, index: &index, end: end, minDigits: 1, maxDigits: 2),
              (0 ... 23).contains(hour),
              index < end, bytes[index] == 0x3A /* ':' */
        else { return nil }
        index += 1
        guard let minute = parseDigits(bytes, index: &index, end: end, minDigits: 2, maxDigits: 2),
              (0 ... 59).contains(minute),
              index < end, bytes[index] == 0x3A /* ':' */
        else { return nil }
        index += 1
        guard let second = parseDigits(bytes, index: &index, end: end, minDigits: 2, maxDigits: 2),
              (0 ... 59).contains(second),
              skipASCIISpaces(bytes, index: &index, end: end) > 0,
              let tzOffset = parseTimeZoneOffset(bytes, index: &index, end: end),
              index == end
        else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let epochSeconds = Int64(days) * 86400 + Int64(hour * 3600 + minute * 60 + second - tzOffset)
        return Date(timeIntervalSince1970: TimeInterval(epochSeconds))
    }

    private static func parseRFC5322Bytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        var start = 0
        var end = bytes.count
        trimASCIIWhitespace(bytes, start: &start, end: &end)
        guard end - start >= 15 else { return nil }

        // Strip trailing parenthesized comments such as " (UTC)" or " (CEST)" without copying.
        while end > start, bytes[end - 1] == 0x29 /* ')' */ {
            var openIndex = end - 2
            var foundOpen = false
            while openIndex >= start {
                if bytes[openIndex] == 0x28 /* '(' */ {
                    foundOpen = true
                    break
                }
                openIndex -= 1
            }
            guard foundOpen else { break }
            var candidateEnd = openIndex
            trimTrailingASCIIWhitespace(bytes, start: start, end: &candidateEnd)
            guard candidateEnd > start else { break }
            end = candidateEnd
        }

        var index = start
        var expectedWeekday: Int?
        if end - index >= 4, bytes[index + 3] == 0x2C /* ',' */ {
            guard let weekday = parseWeekday(bytes, index: &index, end: end) else { return nil }
            expectedWeekday = weekday
            index += 1 // skip ','
            _ = skipASCIISpaces(bytes, index: &index, end: end)
        }

        guard let day = parseDigits(bytes, index: &index, end: end, minDigits: 1, maxDigits: 2),
              skipASCIISpaces(bytes, index: &index, end: end) > 0,
              let month = parseMonth(bytes, index: &index, end: end),
              skipASCIISpaces(bytes, index: &index, end: end) > 0,
              let year = parseDigits(bytes, index: &index, end: end, minDigits: 4, maxDigits: 4),
              (1600 ... 9999).contains(year),
              day >= 1, day <= daysInMonth(year: year, month: month),
              skipASCIISpaces(bytes, index: &index, end: end) > 0
        else { return nil }

        guard let hour = parseDigits(bytes, index: &index, end: end, minDigits: 1, maxDigits: 2),
              (0 ... 23).contains(hour),
              index < end, bytes[index] == 0x3A /* ':' */
        else { return nil }
        index += 1
        guard let minute = parseDigits(bytes, index: &index, end: end, minDigits: 2, maxDigits: 2),
              (0 ... 59).contains(minute)
        else { return nil }

        var second = 0
        if index < end, bytes[index] == 0x3A /* ':' */ {
            index += 1
            guard let parsedSecond = parseDigits(bytes, index: &index, end: end, minDigits: 2, maxDigits: 2),
                  (0 ... 59).contains(parsedSecond)
            else { return nil }
            second = parsedSecond
        }

        let tzOffset: Int
        if index == end {
            tzOffset = 0
        } else {
            guard skipASCIISpaces(bytes, index: &index, end: end) > 0,
                  let parsedOffset = parseTimeZoneOffset(bytes, index: &index, end: end),
                  index == end
            else { return nil }
            tzOffset = parsedOffset
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        if let expectedWeekday {
            let actualWeekday = ((days + 4) % 7 + 7) % 7
            guard actualWeekday == expectedWeekday else { return nil }
        }
        let epochSeconds = Int64(days) * 86400 + Int64(hour * 3600 + minute * 60 + second - tzOffset)
        return Date(timeIntervalSince1970: TimeInterval(epochSeconds))
    }

    private static func trimASCIIWhitespace(_ bytes: UnsafeBufferPointer<UInt8>, start: inout Int, end: inout Int) {
        while start < end, isASCIIWhitespace(bytes[start]) {
            start += 1
        }
        trimTrailingASCIIWhitespace(bytes, start: start, end: &end)
    }

    private static func trimTrailingASCIIWhitespace(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: inout Int) {
        while end > start, isASCIIWhitespace(bytes[end - 1]) {
            end -= 1
        }
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func skipASCIISpaces(_ bytes: UnsafeBufferPointer<UInt8>, index: inout Int, end: Int) -> Int {
        let initial = index
        while index < end, bytes[index] == 0x20 || bytes[index] == 0x09 {
            index += 1
        }
        return index - initial
    }

    private static func parseDigits(
        _ bytes: UnsafeBufferPointer<UInt8>,
        index: inout Int,
        end: Int,
        minDigits: Int,
        maxDigits: Int
    ) -> Int? {
        var value = 0
        var count = 0
        while index < end, count < maxDigits {
            let byte = bytes[index]
            guard byte >= 0x30, byte <= 0x39 else { break }
            value = value * 10 + Int(byte - 0x30)
            index += 1
            count += 1
        }
        guard count >= minDigits else { return nil }
        // Do not consume a prefix of a longer digit run (e.g. 5-digit year or 3-digit minute).
        if index < end, bytes[index] >= 0x30, bytes[index] <= 0x39 {
            return nil
        }
        return value
    }

    private static func parseWeekday(_ bytes: UnsafeBufferPointer<UInt8>, index: inout Int, end: Int) -> Int? {
        guard index + 3 <= end else { return nil }
        let b0 = bytes[index] | 0x20
        let b1 = bytes[index + 1] | 0x20
        let b2 = bytes[index + 2] | 0x20
        let key = (UInt32(b0) << 16) | (UInt32(b1) << 8) | UInt32(b2)
        let weekday: Int
        switch key {
        case 0x73756E: weekday = 0 // sun
        case 0x6D6F6E: weekday = 1 // mon
        case 0x747565: weekday = 2 // tue
        case 0x776564: weekday = 3 // wed
        case 0x746875: weekday = 4 // thu
        case 0x667269: weekday = 5 // fri
        case 0x736174: weekday = 6 // sat
        default: return nil
        }
        index += 3
        return weekday
    }

    private static func parseMonth(_ bytes: UnsafeBufferPointer<UInt8>, index: inout Int, end: Int) -> Int? {
        guard index + 3 <= end else { return nil }
        let b0 = bytes[index] | 0x20
        let b1 = bytes[index + 1] | 0x20
        let b2 = bytes[index + 2] | 0x20
        let key = (UInt32(b0) << 16) | (UInt32(b1) << 8) | UInt32(b2)
        let month: Int
        switch key {
        case 0x6A616E: month = 1 // jan
        case 0x666562: month = 2 // feb
        case 0x6D6172: month = 3 // mar
        case 0x617072: month = 4 // apr
        case 0x6D6179: month = 5 // may
        case 0x6A756E: month = 6 // jun
        case 0x6A756C: month = 7 // jul
        case 0x617567: month = 8 // aug
        case 0x736570: month = 9 // sep
        case 0x6F6374: month = 10 // oct
        case 0x6E6F76: month = 11 // nov
        case 0x646563: month = 12 // dec
        default: return nil
        }
        index += 3
        return month
    }

    private static func parseTimeZoneOffset(_ bytes: UnsafeBufferPointer<UInt8>, index: inout Int, end: Int) -> Int? {
        let remaining = end - index
        if remaining == 5, bytes[index] == 0x2B || bytes[index] == 0x2D {
            let sign = bytes[index] == 0x2B ? 1 : -1
            index += 1
            guard let hours = parseFixedTwoDigits(bytes, index: &index, end: end),
                  (0 ... 23).contains(hours),
                  let minutes = parseFixedTwoDigits(bytes, index: &index, end: end),
                  (0 ... 59).contains(minutes)
            else { return nil }
            return sign * (hours * 3600 + minutes * 60)
        }
        if remaining == 3 {
            let isGMT = bytes[index] == 0x47 && bytes[index + 1] == 0x4D && bytes[index + 2] == 0x54
            let isUTC = bytes[index] == 0x55 && bytes[index + 1] == 0x54 && bytes[index + 2] == 0x43
            if isGMT || isUTC {
                index += 3
                return 0
            }
        } else if remaining == 2, bytes[index] == 0x55, bytes[index + 1] == 0x54 { // UT
            index += 2
            return 0
        }
        return nil
    }

    private static func parseFixedTwoDigits(_ bytes: UnsafeBufferPointer<UInt8>, index: inout Int, end: Int) -> Int? {
        guard index + 2 <= end else { return nil }
        let d0 = bytes[index]
        let d1 = bytes[index + 1]
        guard d0 >= 0x30, d0 <= 0x39, d1 >= 0x30, d1 <= 0x39 else { return nil }
        index += 2
        return Int(d0 - 0x30) * 10 + Int(d1 - 0x30)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return isLeap ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant civil-from-days algorithm (proleptic Gregorian calendar, days since 1970-01-01).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func formatter(for format: String) -> DateFormatter {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let cached = formatterCache[format] {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        formatterCache[format] = formatter
        return formatter
    }

    static func dateHeader(from rawMessage: String) -> Date? {
        guard let value = headerValue(named: "Date", in: rawMessage) else { return nil }
        return date(from: value)
    }

    private static func strippingTrailingComments(from value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix(")") {
            guard let opening = result.lastIndex(of: "(") else { break }
            let prefix = result[..<opening].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty else { break }
            result = String(prefix)
        }
        return result
    }

    /// Returns the first occurrence of the named header field, unfolded.
    /// Shared with `IMAPMessageListing`'s `HEADER.FIELDS` section parsing.
    static func headerValue(named name: String, in rawMessage: String) -> String? {
        let normalized = rawMessage
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let expectedName = name.lowercased()
        var activeName: String?
        var activeValue = ""

        func matchingActiveValue() -> String? {
            guard activeName?.lowercased() == expectedName else { return nil }
            return activeValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                return matchingActiveValue()
            }
            if line.first == " " || line.first == "\t" {
                if activeName != nil {
                    activeValue += " " + line.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                continue
            }
            if let value = matchingActiveValue() {
                return value
            }
            guard let separator = line.firstIndex(of: ":") else {
                activeName = nil
                activeValue = ""
                continue
            }
            activeName = String(line[..<separator])
            let valueStart = line.index(after: separator)
            activeValue = String(line[valueStart...])
        }

        return matchingActiveValue()
    }
}

enum IMAPSExpressionValue: Equatable {
    case string(String)
    case atom(String)
    case nilValue
    case list([IMAPSExpressionValue])

    var stringValue: String? {
        switch self {
        case .string(let value), .atom(let value):
            value
        case .nilValue, .list:
            nil
        }
    }
}

struct IMAPSExpressionParser {
    /// Upper bound on parenthesis nesting. Real IMAP ENVELOPE/BODYSTRUCTURE
    /// S-expressions are only a handful of levels deep; this guards against a
    /// malicious server sending `(((((…` to overflow the parser's stack.
    private static let maxNestingDepth = 64

    private let text: String
    private var index: String.Index

    init(_ text: String) {
        self.text = text
        index = text.startIndex
    }

    mutating func parseValue() -> IMAPSExpressionValue? {
        parseValue(depth: 0)
    }

    private mutating func parseValue(depth: Int) -> IMAPSExpressionValue? {
        skipSpaces()
        guard index < text.endIndex else { return nil }
        if text[index] == "(" {
            return parseList(depth: depth)
        }
        if text[index] == "\"" {
            return parseQuotedString().map(IMAPSExpressionValue.string)
        }
        return parseAtom()
    }

    private mutating func parseList(depth: Int) -> IMAPSExpressionValue? {
        // Treat over-deep nesting as malformed rather than recursing into a crash.
        guard depth < Self.maxNestingDepth else { return nil }
        guard index < text.endIndex, text[index] == "(" else { return nil }
        text.formIndex(after: &index)
        var values: [IMAPSExpressionValue] = []
        while index < text.endIndex {
            skipSpaces()
            guard index < text.endIndex else { return nil }
            if text[index] == ")" {
                text.formIndex(after: &index)
                return .list(values)
            }
            guard let value = parseValue(depth: depth + 1) else { return nil }
            values.append(value)
        }
        return nil
    }

    private mutating func parseQuotedString() -> String? {
        guard index < text.endIndex, text[index] == "\"" else { return nil }
        text.formIndex(after: &index)
        var value = ""
        while index < text.endIndex {
            let character = text[index]
            text.formIndex(after: &index)
            if character == "\"" {
                return value
            }
            if character == "\\", index < text.endIndex {
                value.append(text[index])
                text.formIndex(after: &index)
            } else {
                value.append(character)
            }
        }
        return nil
    }

    private mutating func parseAtom() -> IMAPSExpressionValue? {
        let start = index
        while index < text.endIndex,
              !text[index].isWhitespace,
              text[index] != "(",
              text[index] != ")" {
            text.formIndex(after: &index)
        }
        guard start < index else { return nil }
        let atom = String(text[start ..< index])
        if atom.uppercased() == "NIL" {
            return .nilValue
        }
        return .atom(atom)
    }

    private mutating func skipSpaces() {
        while index < text.endIndex, text[index].isWhitespace {
            text.formIndex(after: &index)
        }
    }
}

/// Decodes long base64 runs that appear where prose should be: an encoded
/// body part captured by the listing peek, either freshly fetched or cached
/// by an older build. Groups of consecutive base64-looking tokens (wrapped
/// encoder lines joined by spaces) are decoded as one unit. Short runs (hex
/// digests, tokens) and runs that do not decode to clean UTF-8 text stay
/// untouched.
public enum SnippetBase64RunDecoder {
    private static let minimumCombinedLength = 64

    private static let minimumFirstTokenLength = 16
    private static let runRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9+/]{16,}={0,2}(?:\s+[A-Za-z0-9+/]{8,}={0,2})*"#
    )

    /// Replaces every qualifying base64 run in `text` with its decoded text.
    public static func decodingBase64Runs(in text: String) -> String {
        guard mayHoldRun(text), let regex = runRegex else { return text }
        let nsText = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let run = nsText.substring(with: match.range)
            result += decodedRun(run) ?? run
            cursor = match.range.location + match.range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }

    /// Whether `text` is long enough and has a token that can start a run.
    /// Ordinary prose has none, and is spared the regular expression.
    private static func mayHoldRun(_ text: String) -> Bool {
        guard text.utf8.count >= minimumCombinedLength else { return false }
        var tokenLength = 0
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "a") ... UInt8(ascii: "z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"):
                tokenLength += 1
                if tokenLength == minimumFirstTokenLength { return true }
            default:
                tokenLength = 0
            }
        }
        return false
    }

    private static func decodedRun(_ run: String) -> String? {
        let joined = run.components(separatedBy: .whitespacesAndNewlines).joined()
        guard joined.count >= minimumCombinedLength else { return nil }
        let aligned = String(joined.prefix(joined.count - joined.count % 4))
        guard let data = Data(base64Encoded: aligned),
              let decoded = String(data: data, encoding: .utf8),
              isMostlyText(decoded) else {
            return nil
        }
        return decoded
    }

    /// Random bytes that happen to be valid UTF-8 are still control-heavy;
    /// real text (prose or HTML) is not.
    private static func isMostlyText(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty else { return false }
        let textual = scalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" || scalar == "\r" { return true }
            return scalar.properties.generalCategory != .control
        }.count
        return Double(textual) / Double(scalars.count) >= 0.95
    }
}
