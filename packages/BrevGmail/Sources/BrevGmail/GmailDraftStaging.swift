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

/// A draft stored on this device, with what Brev knows about its copy in Gmail.
///
/// A stored draft is in one of three states. It may also be scheduled, and Outbox then lists it.
/// - Only on this device: no `remoteID`. Drafts lists it by its local ID.
/// - Synced: Gmail has exactly this text in the version `messageID`, and Drafts lists that version.
/// - Unsynced edit: Gmail has an older text in the version `messageID`, and Drafts lists that version. Until it is
///   cached, Drafts lists the draft by its local ID.
///
/// The extra values sit beside the draft's own keys in the same JSON object. Builds without them still read the
/// draft, and drop them when they save it.
public struct GmailStagedDraft: Codable, Sendable, Equatable {
    /// The newest text saved in Brev. Its `remoteID` is `nil` while Gmail has no copy of the draft.
    public var draft: Draft
    /// ID of the message in the Gmail draft that this text builds on. It is new after every save, in any app, so
    /// another ID in Gmail means another version.
    public var messageID: String?
    /// The texts Brev gave the Gmail draft, newest last: the one Gmail confirmed, and those whose answer was lost.
    /// `nil` for a draft stored by an earlier build.
    public var serverTexts: [GmailServerText]?
    /// Whether this is a version from Gmail that Brev opened and never saved.
    public var isServerCopy: Bool
    /// Whether Gmail may lack this text or one of its files. Always `true` without a Gmail draft.
    public var isUnsynced: Bool
    /// The ID of a Gmail draft that is gone and may have been sent, until the user has been told.
    public var lostRemoteID: String?
    /// Whether Brev asked Gmail to send this message without a Gmail draft and does not know what came of it, until
    /// the user has been told.
    public var mayBeSent: Bool
    /// When the draft was stored, or `nil` for a draft stored by an earlier build.
    public var savedAt: Date?

    /// Creates a staged draft record.
    public init(
        draft: Draft,
        messageID: String? = nil,
        serverTexts: [GmailServerText]? = nil,
        isServerCopy: Bool = false,
        isUnsynced: Bool = false,
        lostRemoteID: String? = nil,
        mayBeSent: Bool = false,
        savedAt: Date? = nil
    ) {
        self.draft = draft
        self.messageID = messageID
        self.serverTexts = serverTexts
        self.isServerCopy = isServerCopy
        self.isUnsynced = isUnsynced || draft.remoteID == nil
        self.lostRemoteID = lostRemoteID
        self.mayBeSent = mayBeSent
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey {
        case messageID = "gmailMessageID"
        case serverTexts = "gmailServerTexts"
        case isServerCopy = "gmailIsServerCopy"
        case isUnsynced = "gmailIsUnsynced"
        case lostRemoteID = "gmailLostRemoteID"
        case mayBeSent = "gmailMayBeSent"
        case savedAt = "gmailSavedAt"
    }

    /// Reads the draft and the values stored beside it.
    public init(from decoder: any Decoder) throws {
        draft = try Draft(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.decodeIfPresent(String.self, forKey: .messageID)
        serverTexts = try container.decodeIfPresent([GmailServerText].self, forKey: .serverTexts)
        isServerCopy = try container.decodeIfPresent(Bool.self, forKey: .isServerCopy) ?? false
        // Builds without this value did not record a failed edit, so only a draft without a Gmail ID is certain.
        isUnsynced = try container.decodeIfPresent(Bool.self, forKey: .isUnsynced) ?? (draft.remoteID == nil)
        lostRemoteID = try container.decodeIfPresent(String.self, forKey: .lostRemoteID)
        mayBeSent = try container.decodeIfPresent(Bool.self, forKey: .mayBeSent) ?? false
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
    }

    /// Writes the draft and the values stored beside it.
    public func encode(to encoder: any Encoder) throws {
        try draft.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(messageID, forKey: .messageID)
        try container.encodeIfPresent(serverTexts, forKey: .serverTexts)
        if isServerCopy { try container.encode(true, forKey: .isServerCopy) }
        try container.encode(isUnsynced, forKey: .isUnsynced)
        try container.encodeIfPresent(lostRemoteID, forKey: .lostRemoteID)
        if mayBeSent { try container.encode(true, forKey: .mayBeSent) }
        try container.encodeIfPresent(savedAt, forKey: .savedAt)
    }

    /// Whether a file fits beside the stored ones, given with their sizes. Files of other drafts that Gmail has too do
    /// not count, so a draft that was only opened or saved never keeps a new message from getting its file.
    static func hasRoom(
        for file: GmailStagedAttachment, among sizes: [String: Int], limit: Int, records: () throws -> [Self]
    ) rethrows -> Bool {
        // The same file under another draft takes no more room.
        if let old = sizes[file.id], old >= file.data.count { return true }
        let others = sizes.filter { $0.key != file.id }
        let room = limit - file.data.count
        if others.values.reduce(0, +) <= room { return true }
        let synced = try records().filter {
            !$0.isUnsynced && $0.draft.id != file.draftID && $0.draft.remoteID != file.draftID
        }
        let inGmail = Set(synced.flatMap(\.draft.attachmentIDs))
        return others.filter { !inGmail.contains($0.key) }.values.reduce(0, +) <= room
    }

    /// Another text for the same Gmail draft and schedule. Gmail may lack it.
    func holding(_ text: Draft) -> Self {
        var record = self
        record.draft = text
        record.draft.remoteID = draft.remoteID
        record.draft.scheduledFor = draft.scheduledFor
        record.isUnsynced = true
        return record
    }

    /// The same text as a draft that exists only on this device.
    func withoutServerCopy(lost lostID: String? = nil) -> Self {
        var record = self
        record.draft.remoteID = nil
        record.messageID = nil
        record.serverTexts = []
        record.isServerCopy = false
        record.isUnsynced = true
        record.lostRemoteID = lostID ?? lostRemoteID
        return record
    }
}

extension Draft {
    /// Whether two drafts hold exactly the same message, whatever Gmail draft or delivery time each has. Swift
    /// alone treats different Unicode spellings as equal.
    func hasSameContent(as other: Draft) -> Bool {
        var other = other
        other.remoteID = remoteID
        other.scheduledFor = scheduledFor
        return self == other && subject.utf8.elementsEqual(other.subject.utf8)
            && htmlBody.utf8.elementsEqual(other.htmlBody.utf8)
    }
}

/// An attachment staged locally until Gmail receives the complete MIME draft.
public struct GmailStagedAttachment: Sendable, Hashable, Codable {
    /// Stable staging identifier included in the draft's attachment list.
    public let id: String
    /// Stable local ID or the confirmed Gmail draft ID used at upload.
    public let draftID: String
    /// Display filename.
    public let filename: String
    /// MIME content type.
    public let mimeType: String
    /// Raw attachment bytes.
    public let data: Data
    /// Whether the MIME part is inline.
    public let isInline: Bool
    /// RFC 2392 Content-ID without angle brackets.
    public let contentID: String?

    /// Creates a staged Gmail attachment.
    public init(
        id: String,
        draftID: String,
        filename: String,
        mimeType: String,
        data: Data,
        isInline: Bool = false,
        contentID: String? = nil
    ) {
        self.id = id
        self.draftID = draftID
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
        self.isInline = isInline
        self.contentID = contentID
    }

    /// The file as part of an outgoing message.
    var part: MIMEMessageAttachment {
        MIMEMessageAttachment(id: id, filename: filename, mimeType: mimeType, data: data, isInline: isInline,
                              contentID: contentID)
    }

    /// The same file as part of another draft.
    func owned(by draftID: String) -> Self {
        Self(id: id, draftID: draftID, filename: filename, mimeType: mimeType, data: data, isInline: isInline,
             contentID: contentID)
    }
}

/// Errors from the explicitly bounded in-memory Gmail draft staging seam.
public enum GmailDraftStagingError: Error, Sendable, Equatable, LocalizedError {
    /// The aggregate staged bytes would exceed the configured bound.
    case capacityExceeded(limit: Int)
    /// A required draft or attachment identifier was empty.
    case invalidIdentifier

    public var errorDescription: String? {
        switch self {
        case .capacityExceeded(let limit):
            return String(localized: "Gmail draft attachments exceed the local staging limit of \(limit) bytes.", bundle: .module)
        case .invalidIdentifier:
            return String(localized: "The Gmail draft staging identifier is invalid.", bundle: .module)
        }
    }
}

/// Stores local Gmail drafts and MIME attachments until a write operation.
public protocol GmailDraftStagingStore: Sendable {
    /// Returns a stored draft by local or remote ID.
    func stagedDraft(accountID: String, draftID: String) async throws -> GmailStagedDraft?
    /// Persists a draft under its local and remote IDs.
    func setStagedDraft(_ record: GmailStagedDraft, accountID: String) async throws
    /// Persists a draft together with all its files, or nothing. Only the files of this draft count toward the byte cap.
    func setStagedDraft(_ record: GmailStagedDraft, files: [GmailStagedAttachment], accountID: String) async throws
    /// Returns every stored draft that can be read.
    func stagedDrafts(accountID: String) async throws -> [GmailStagedDraft]
    /// Returns the local IDs of the drafts with text or files that Gmail may lack, also those that cannot be read.
    func unsyncedDraftIDs(accountID: String) async throws -> Set<String>
    /// Returns one staged attachment.
    func attachment(accountID: String, attachmentID: String) async throws -> GmailStagedAttachment?
    /// Stores one staged attachment or throws when the byte cap is exceeded. Files of other drafts that Gmail has too
    /// do not count.
    func setAttachment(_ attachment: GmailStagedAttachment, accountID: String) async throws
    /// Removes a draft and all attachments owned by it.
    func removeDraft(accountID: String, draftID: String) async throws
    /// Clears all staging records for an account.
    func clear(accountID: String) async throws
}

public extension GmailDraftStagingStore {
    /// Returns the text of a stored draft by local or remote ID.
    func draft(accountID: String, draftID: String) async throws -> Draft? {
        try await stagedDraft(accountID: accountID, draftID: draftID)?.draft
    }

    /// Persists a draft that Gmail has exactly like this, or one without a Gmail ID.
    func setDraft(_ draft: Draft, accountID: String) async throws {
        try await setStagedDraft(GmailStagedDraft(draft: draft), accountID: accountID)
    }
}

/// Explicitly bounded in-memory staging for Gmail compose attachments.
public actor InMemoryGmailDraftStagingStore: GmailDraftStagingStore {
    private let maxBytes: Int
    private var drafts: [String: [String: GmailStagedDraft]] = [:]
    private var attachments: [String: [String: GmailStagedAttachment]] = [:]

    /// Creates staging with a 25 MiB aggregate attachment limit by default.
    public init(maxBytes: Int = 25 * 1024 * 1024) {
        self.maxBytes = max(1, maxBytes)
    }

    public func stagedDraft(accountID: String, draftID: String) -> GmailStagedDraft? {
        drafts[accountID]?[draftID]
    }

    public func setStagedDraft(_ record: GmailStagedDraft, accountID: String) {
        var accountDrafts = (drafts[accountID] ?? [:]).filter { $0.value.draft.id != record.draft.id }
        accountDrafts[record.draft.id] = record
        if let remoteID = record.draft.remoteID { accountDrafts[remoteID] = record }
        drafts[accountID] = accountDrafts
    }

    public func setStagedDraft(_ record: GmailStagedDraft, files: [GmailStagedAttachment], accountID: String) throws {
        guard files.allSatisfy({ !$0.id.isEmpty && !$0.draftID.isEmpty }) else {
            throw GmailDraftStagingError.invalidIdentifier
        }
        guard files.reduce(0, { $0 + $1.data.count }) <= maxBytes else {
            throw GmailDraftStagingError.capacityExceeded(limit: maxBytes)
        }
        for file in files {
            attachments[accountID, default: [:]][file.id] = file
        }
        setStagedDraft(record, accountID: accountID)
    }

    public func stagedDrafts(accountID: String) -> [GmailStagedDraft] {
        (drafts[accountID] ?? [:]).filter { $0.key == $0.value.draft.id }.map(\.value)
    }

    public func unsyncedDraftIDs(accountID: String) -> Set<String> {
        Set(stagedDrafts(accountID: accountID).filter(\.isUnsynced).map(\.draft.id))
    }

    /// Returns the text of a stored draft by local or remote ID.
    public func draft(accountID: String, draftID: String) async -> Draft? {
        stagedDraft(accountID: accountID, draftID: draftID)?.draft
    }

    /// Persists a draft that Gmail has exactly like this, or one without a Gmail ID.
    public func setDraft(_ draft: Draft, accountID: String) async {
        setStagedDraft(GmailStagedDraft(draft: draft), accountID: accountID)
    }

    public func attachment(accountID: String, attachmentID: String) -> GmailStagedAttachment? {
        attachments[accountID]?[attachmentID]
    }

    public func setAttachment(_ attachment: GmailStagedAttachment, accountID: String) throws {
        guard !attachment.id.isEmpty, !attachment.draftID.isEmpty else {
            throw GmailDraftStagingError.invalidIdentifier
        }
        let sizes = (attachments[accountID] ?? [:]).mapValues(\.data.count)
        guard GmailStagedDraft.hasRoom(for: attachment, among: sizes, limit: maxBytes, records: {
            stagedDrafts(accountID: accountID)
        }) else { throw GmailDraftStagingError.capacityExceeded(limit: maxBytes) }
        attachments[accountID, default: [:]][attachment.id] = attachment
    }

    public func removeDraft(accountID: String, draftID: String) {
        let accountDrafts = drafts[accountID] ?? [:]
        let stored = accountDrafts[draftID]
        let IDs = Set([draftID, stored?.draft.id, stored?.draft.remoteID].compactMap { $0 })
        drafts[accountID] = accountDrafts.filter { !IDs.contains($0.key) && !IDs.contains($0.value.draft.id) }
        attachments[accountID] = attachments[accountID]?.filter { !IDs.contains($0.value.draftID) }
    }

    public func clear(accountID: String) {
        drafts[accountID] = nil
        attachments[accountID] = nil
    }
}
