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
/// The extra values sit beside the draft's own keys in the same JSON object. Builds without them still read the
/// draft, and drop them when they save it.
public struct GmailStagedDraft: Codable, Sendable, Equatable {
    /// The newest text saved in Brev. Its `remoteID` is `nil` while Gmail has no copy of the draft.
    public var draft: Draft
    /// ID of the message in the Gmail draft when Brev last saved or looked it up. Drafts lists the draft by this
    /// ID, which is new after every save.
    public var messageID: String?
    /// Whether Gmail may lack this text or one of its files. Always `true` without a Gmail draft.
    public var isUnsynced: Bool
    /// The ID of a Gmail draft that is gone and may have been sent, until the user has been told.
    public var lostRemoteID: String?
    /// When the draft was stored, or `nil` for a draft stored by an earlier build.
    public var savedAt: Date?

    /// Creates a staged draft record.
    public init(
        draft: Draft,
        messageID: String? = nil,
        isUnsynced: Bool = false,
        lostRemoteID: String? = nil,
        savedAt: Date? = nil
    ) {
        self.draft = draft
        self.messageID = messageID
        self.isUnsynced = isUnsynced || draft.remoteID == nil
        self.lostRemoteID = lostRemoteID
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey {
        case messageID = "gmailMessageID"
        case isUnsynced = "gmailIsUnsynced"
        case lostRemoteID = "gmailLostRemoteID"
        case savedAt = "gmailSavedAt"
    }

    /// Reads the draft and the values stored beside it.
    public init(from decoder: any Decoder) throws {
        draft = try Draft(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.decodeIfPresent(String.self, forKey: .messageID)
        // Builds without this value did not record a failed edit, so only a draft without a Gmail ID is certain.
        isUnsynced = try container.decodeIfPresent(Bool.self, forKey: .isUnsynced) ?? (draft.remoteID == nil)
        lostRemoteID = try container.decodeIfPresent(String.self, forKey: .lostRemoteID)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
    }

    /// Writes the draft and the values stored beside it.
    public func encode(to encoder: any Encoder) throws {
        try draft.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(messageID, forKey: .messageID)
        try container.encode(isUnsynced, forKey: .isUnsynced)
        try container.encodeIfPresent(lostRemoteID, forKey: .lostRemoteID)
        try container.encodeIfPresent(savedAt, forKey: .savedAt)
    }

    /// The same text as a draft that exists only on this device.
    func withoutServerCopy(lost lostID: String? = nil) -> Self {
        var record = self
        record.draft.remoteID = nil
        record.messageID = nil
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
    /// Returns every stored draft that can be read.
    func stagedDrafts(accountID: String) async throws -> [GmailStagedDraft]
    /// Returns the local IDs of the drafts with text or files that Gmail may lack, also those that cannot be read.
    func unsyncedDraftIDs(accountID: String) async throws -> Set<String>
    /// Returns one staged attachment.
    func attachment(accountID: String, attachmentID: String) async throws -> GmailStagedAttachment?
    /// Stores one staged attachment or throws when the byte cap is exceeded.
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
    private var byteCounts: [String: Int] = [:]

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
        let oldSize = attachments[accountID]?[attachment.id]?.data.count ?? 0
        let nextCount = (byteCounts[accountID] ?? 0) - oldSize + attachment.data.count
        guard nextCount <= maxBytes else {
            throw GmailDraftStagingError.capacityExceeded(limit: maxBytes)
        }
        attachments[accountID, default: [:]][attachment.id] = attachment
        byteCounts[accountID] = nextCount
    }

    public func removeDraft(accountID: String, draftID: String) {
        let accountDrafts = drafts[accountID] ?? [:]
        let stored = accountDrafts[draftID]
        let IDs = Set([draftID, stored?.draft.id, stored?.draft.remoteID].compactMap { $0 })
        drafts[accountID] = accountDrafts.filter { !IDs.contains($0.key) && !IDs.contains($0.value.draft.id) }
        let owned = attachments[accountID]?.filter { IDs.contains($0.value.draftID) } ?? [:]
        byteCounts[accountID] = max(0, (byteCounts[accountID] ?? 0) - owned.values.reduce(0) { $0 + $1.data.count })
        attachments[accountID] = attachments[accountID]?.filter { !IDs.contains($0.value.draftID) }
    }

    public func clear(accountID: String) {
        drafts[accountID] = nil
        attachments[accountID] = nil
        byteCounts[accountID] = nil
    }
}
