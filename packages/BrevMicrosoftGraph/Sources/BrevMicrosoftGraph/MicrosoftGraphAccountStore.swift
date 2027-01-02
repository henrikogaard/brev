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

/// Errors raised by `SQLiteMicrosoftGraphAccountStore`.
public enum MicrosoftGraphAccountStoreError: Error, Sendable, Equatable, LocalizedError {
    /// SQLite could not open or create the cache file.
    case openFailed
    /// The database file was written by a newer schema version and is refused without wiping.
    case unsupportedFutureSchemaVersion(found: Int, supported: Int)
    /// Schema creation or migration failed.
    case migrationFailed
    /// A SQLite statement failed to prepare, bind, step, or commit.
    case databaseFailure
    /// A stored JSON blob could not be decoded.
    case malformedStoredRecord
    /// An empty or control-character identifier was rejected.
    case invalidIdentifier

    /// Safe user-facing localized error description.
    public var errorDescription: String? {
        switch self {
        case .openFailed, .migrationFailed:
            return String(
                localized: "Brev couldn't open the mail saved on this device. Restart Brev and try again.",
                bundle: .module
            )
        case .unsupportedFutureSchemaVersion:
            return String(
                localized: "The mail on this device was saved by a newer version of Brev. Update Brev to open it.",
                bundle: .module
            )
        case .databaseFailure:
            return String(
                localized: "Brev couldn't save mail on this device. Check that there is free space, and try again.",
                bundle: .module
            )
        case .malformedStoredRecord, .invalidIdentifier:
            return String(localized: "Some of the mail saved on this device can't be read.", bundle: .module)
        }
    }
}

/// Locally staged draft attachment persisted across saves and app restarts so
/// `LocalDraftAttachmentProviding` can restore drafts without network access.
public struct MicrosoftGraphStagedAttachment: Codable, Sendable, Equatable {
    /// Stable local attachment identifier returned to the composer.
    public let id: String
    /// Canonical local draft identifier (or initial upload draft ID).
    public var draftID: String
    /// Graph server attachment identifier once uploaded to a remote draft.
    public var remoteAttachmentID: String?
    /// Attachment filename.
    public let filename: String
    /// Attachment MIME type.
    public let mimeType: String
    /// Raw attachment payload bytes.
    public let data: Data
    /// Whether this attachment is an inline `cid:` image.
    public var isInline: Bool
    /// Content-ID for inline attachments, if present.
    public var contentID: String?

    /// Creates a staged draft attachment record.
    public init(
        id: String,
        draftID: String,
        remoteAttachmentID: String? = nil,
        filename: String,
        mimeType: String,
        data: Data,
        isInline: Bool,
        contentID: String?
    ) {
        self.id = id
        self.draftID = draftID
        self.remoteAttachmentID = remoteAttachmentID
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
        self.isInline = isInline
        self.contentID = contentID
    }
}

/// A draft stored on this device, with what Brev knows about its server copy.
///
/// The extra values sit beside the draft's own keys in the same JSON object. Builds without them still read the
/// draft, and drop them when they save it.
public struct MicrosoftGraphStagedDraft: Codable, Sendable, Equatable {
    /// The newest text saved in Brev. Its `remoteID` is `nil` while the draft exists only on this device.
    public var draft: Draft
    /// Version of the server copy that Brev last wrote or read, or `nil` when Brev does not know it.
    public var changeKey: String?
    /// Digest of the text the server copy has, followed by the one Brev tried to give it without hearing whether
    /// that arrived. `nil` when Brev does not know the text. See `MicrosoftGraphDraftText`.
    public var serverTexts: [String]?
    /// Whether the server copy may still have the images that Graph put in a new reply, which Brev has not
    /// removed yet.
    var hasCopiedImages = false
    /// Server IDs of inline files that the text does not show, which Brev lists as attachments. Mail apps may not
    /// list such a file, so the first edited save replaces it with an ordinary one.
    var hiddenFileIDs: [String]?
    /// Whether the server may lack this text or one of its files. Always `true` without a server copy.
    public var isUnsynced: Bool
    /// The ID of a server copy that is gone and may have been sent, until the user has been told.
    public var lostRemoteID: String?
    /// When the draft was stored, or `nil` for a draft stored by an earlier build.
    public var savedAt: Date?

    /// Creates a staged draft record.
    public init(
        draft: Draft,
        changeKey: String? = nil,
        serverTexts: [String]? = nil,
        isUnsynced: Bool = false,
        lostRemoteID: String? = nil,
        savedAt: Date? = nil
    ) {
        self.draft = draft
        self.changeKey = changeKey
        self.serverTexts = serverTexts
        self.isUnsynced = isUnsynced || draft.remoteID == nil
        self.lostRemoteID = lostRemoteID
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey {
        case changeKey = "graphChangeKey"
        case serverTexts = "graphServerTexts"
        case hasCopiedImages = "graphHasCopiedImages"
        case hiddenFileIDs = "graphHiddenFileIDs"
        case isUnsynced = "graphIsUnsynced"
        case lostRemoteID = "graphLostRemoteID"
        case savedAt = "graphSavedAt"
    }

    /// Reads the draft and the values stored beside it.
    public init(from decoder: any Decoder) throws {
        draft = try Draft(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        changeKey = try container.decodeIfPresent(String.self, forKey: .changeKey)
        serverTexts = try container.decodeIfPresent([String].self, forKey: .serverTexts)
        hasCopiedImages = try container.decodeIfPresent(Bool.self, forKey: .hasCopiedImages) ?? false
        hiddenFileIDs = try container.decodeIfPresent([String].self, forKey: .hiddenFileIDs)
        // Builds without this value stored a server draft only after the server had it.
        isUnsynced = try container.decodeIfPresent(Bool.self, forKey: .isUnsynced) ?? (draft.remoteID == nil)
        lostRemoteID = try container.decodeIfPresent(String.self, forKey: .lostRemoteID)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
    }

    /// Writes the draft and the values stored beside it.
    public func encode(to encoder: any Encoder) throws {
        try draft.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(changeKey, forKey: .changeKey)
        try container.encodeIfPresent(serverTexts, forKey: .serverTexts)
        if hasCopiedImages { try container.encode(true, forKey: .hasCopiedImages) }
        try container.encodeIfPresent(hiddenFileIDs, forKey: .hiddenFileIDs)
        try container.encode(isUnsynced, forKey: .isUnsynced)
        try container.encodeIfPresent(lostRemoteID, forKey: .lostRemoteID)
        try container.encodeIfPresent(savedAt, forKey: .savedAt)
    }

    /// Digests of the texts that the server copy may have from Brev, or `nil` when Brev cannot tell.
    var knownServerTexts: [String]? {
        serverTexts ?? (isUnsynced ? nil : [MicrosoftGraphDraftText.digest(of: draft)])
    }

    /// The same text as a draft that exists only on this device.
    func withoutServerCopy(lost lostID: String? = nil) -> Self {
        var record = self
        record.draft.remoteID = nil
        record.changeKey = nil
        record.serverTexts = nil
        record.hasCopiedImages = false
        record.isUnsynced = true
        record.lostRemoteID = lostID ?? lostRemoteID
        return record
    }
}

extension Draft {
    /// Whether two drafts hold exactly the same content, whatever server draft each belongs to. Swift alone
    /// treats different Unicode spellings as equal.
    func hasSameContent(as other: Draft) -> Bool {
        var other = other
        other.remoteID = remoteID
        return self == other && subject.utf8.elementsEqual(other.subject.utf8)
            && htmlBody.utf8.elementsEqual(other.htmlBody.utf8)
    }
}

/// Persistent local cache contract for Microsoft Graph accounts (primary and shared mailboxes).
///
/// Stores mail folders, message headers, parsed bodies, original RFC 822 MIME bytes, downloaded
/// attachments, delta tokens, Exchange categories, and shared-mailbox metadata. Never stores
/// OAuth access or refresh tokens.
public protocol MicrosoftGraphAccountStore: Sendable {
    // MARK: Folders

    /// Lists all cached folders for one account and mailbox scope.
    func folders(accountID: String, mailboxKey: String) async throws -> [Folder]

    /// Upserts folders for one account and mailbox scope.
    func upsertFolders(_ folders: [Folder], accountID: String, mailboxKey: String) async throws

    /// Replaces the entire cached folder list for one account and mailbox scope.
    func replaceFolders(_ folders: [Folder], accountID: String, mailboxKey: String) async throws

    /// Removes deleted folders (and their cached message delta links) for one account and mailbox scope.
    func removeFolders(ids: [String], accountID: String, mailboxKey: String) async throws

    /// Reads the resolved folder IDs, keyed by Exchange well-known folder name.
    func wellKnownFolderIDs(accountID: String, mailboxKey: String) async throws -> [String: String]

    /// Persists the folder ID that Graph resolved for one Exchange well-known folder name.
    func setWellKnownFolderID(_ folderID: String, name: String, accountID: String, mailboxKey: String) async throws

    // MARK: Messages

    /// Upserts message headers into the local index for one account and mailbox scope.
    func upsertMessages(_ headers: [MessageHeader], accountID: String, mailboxKey: String) async throws

    /// Removes messages (and associated cached bodies/raw sources) by ID.
    func removeMessages(ids: [String], accountID: String, mailboxKey: String) async throws

    /// Looks up one cached message header by ID.
    func message(accountID: String, mailboxKey: String, messageID: String) async throws -> MessageHeader?

    /// Reads only the cached headers named by a delta page.
    func messages(accountID: String, mailboxKey: String, ids: Set<String>) async throws -> [MessageHeader]

    /// Returns at most `limit` newest cached headers in `folderID`, optionally bounded by `since`,
    /// backed by the composite folder index without scanning unrelated folders.
    func boundedMessages(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        since: Date?,
        limit: Int
    ) async throws -> [MessageHeader]

    /// Returns one offset-paginated slice of cached headers in `folderID`, newest first.
    func messagesPage(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        offset: Int,
        limit: Int
    ) async throws -> [MessageHeader]

    /// Returns all cached headers sharing `conversationID`, ordered oldest-first for conversation rendering.
    func conversationMessages(
        accountID: String,
        mailboxKey: String,
        conversationID: String
    ) async throws -> [MessageHeader]

    /// Runs an offline `.cacheOnly` search across locally cached headers matching `query`.
    func searchCachedMessages(
        accountID: String,
        mailboxKey: String,
        query: SearchQuery,
        limit: Int
    ) async throws -> [MessageHeader]

    /// Updates read state locally for `messageIDs`.
    func updateMessageRead(
        accountID: String,
        mailboxKey: String,
        messageIDs: [String],
        isRead: Bool
    ) async throws

    /// Updates flag state locally for `messageIDs`.
    func updateMessageFlagged(
        accountID: String,
        mailboxKey: String,
        messageIDs: [String],
        isFlagged: Bool
    ) async throws

    /// Updates Exchange categories (`MessageHeader.labels`) locally for one message.
    func updateMessageCategories(
        accountID: String,
        mailboxKey: String,
        messageID: String,
        categories: [String]
    ) async throws

    /// Replaces moved message records in one step (Exchange assigns a new message ID on folder move). The new
    /// headers are keyed by the old message IDs.
    func moveMessagesLocally(
        _ newHeaders: [String: MessageHeader],
        accountID: String,
        mailboxKey: String
    ) async throws

    // MARK: Bodies, raw MIME & attachments

    /// Returns a cached parsed `MessageBody`, or `nil` on a cache miss.
    func cachedBody(accountID: String, mailboxKey: String, messageID: String) async throws -> MessageBody?

    /// Persists a parsed `MessageBody`.
    func storeBody(_ body: MessageBody, accountID: String, mailboxKey: String) async throws

    /// Returns cached original RFC 822 MIME bytes, or `nil` on a cache miss.
    func cachedRawMessageData(accountID: String, mailboxKey: String, messageID: String) async throws -> Data?

    /// Persists original RFC 822 MIME bytes.
    func storeRawMessageData(_ data: Data, accountID: String, mailboxKey: String, messageID: String) async throws

    /// Returns cached attachment bytes, or `nil` on a cache miss.
    func cachedAttachment(accountID: String, mailboxKey: String, attachmentID: String) async throws -> Data?

    /// Persists downloaded attachment bytes.
    func storeAttachment(_ data: Data, accountID: String, mailboxKey: String, attachmentID: String) async throws

    /// Evicts cached bodies in `folderID` according to retention policy while keeping pinned message IDs.
    func evictBodies(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        olderThan cutoff: Date?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<String>
    ) async throws

    /// Enumerates attachment-bearing cached messages in `folderIDs` without any network access.
    func cachedAttachmentMessages(
        accountID: String,
        mailboxKey: String,
        folderIDs: Set<String>
    ) async throws -> [CachedAttachmentMessage]

    // MARK: Delta links

    /// Reads the persisted `mailFolders/delta` link for one mailbox scope.
    func folderDeltaLink(accountID: String, mailboxKey: String) async throws -> String?

    /// Persists or clears (`nil`) the `mailFolders/delta` link for one mailbox scope.
    func setFolderDeltaLink(_ deltaLink: String?, accountID: String, mailboxKey: String) async throws

    /// Reads the persisted `messages/delta` link for one folder. During an unfinished run this is the next page.
    func messageDeltaLink(accountID: String, mailboxKey: String, folderID: String) async throws -> String?

    /// Persists or clears (`nil`) the `messages/delta` link for one folder.
    func setMessageDeltaLink(_ deltaLink: String?, accountID: String, mailboxKey: String, folderID: String) async throws

    /// Reads the messages that were cached before an unfinished full sync of `folderID` and that Graph has not
    /// listed yet, or `nil` when no full sync is unfinished.
    func unlistedMessageIDs(accountID: String, mailboxKey: String, folderID: String) async throws -> Set<String>?

    /// Persists the messages an unfinished full sync has not listed yet, or clears them (`nil`) when it finishes.
    func setUnlistedMessageIDs(
        _ messageIDs: Set<String>?,
        accountID: String,
        mailboxKey: String,
        folderID: String
    ) async throws

    // MARK: Exchange categories

    /// Lists cached Exchange master categories for one mailbox scope.
    func categories(accountID: String, mailboxKey: String) async throws -> [MicrosoftGraphOutlookCategory]

    /// Replaces cached Exchange master categories for one mailbox scope.
    func replaceCategories(
        _ categories: [MicrosoftGraphOutlookCategory],
        accountID: String,
        mailboxKey: String
    ) async throws

    /// Upserts one Exchange master category.
    func upsertCategory(
        _ category: MicrosoftGraphOutlookCategory,
        accountID: String,
        mailboxKey: String
    ) async throws

    /// Deletes one Exchange master category from local cache.
    func removeCategory(id: String, accountID: String, mailboxKey: String) async throws

    // MARK: Staged drafts & attachments (for local restoration across restarts)

    /// Persists a canonical staged draft keyed by its remote draft ID and local ID. Before Graph assigns a
    /// remote ID the local ID is used for both. When another draft with unsynced text already uses the same
    /// remote ID, that text is kept as a draft on this device.
    func upsertStagedDraft(_ record: MicrosoftGraphStagedDraft, accountID: String, mailboxKey: String) async throws

    /// Changes one staged draft, found by its remote or local draft ID, in a single step, so text that another
    /// window stores at the same time is never lost. `change` gets the stored record and returns what to keep,
    /// or `nil` to remove the record. Returns the record before and after the change.
    @discardableResult
    func changeStagedDraft(
        idOrRemoteID: String,
        accountID: String,
        mailboxKey: String,
        _ change: @Sendable (MicrosoftGraphStagedDraft) -> MicrosoftGraphStagedDraft?
    ) async throws -> (before: MicrosoftGraphStagedDraft?, after: MicrosoftGraphStagedDraft?)

    /// Looks up a persisted staged draft by either its remote draft ID or local draft ID.
    func stagedDraftRecord(
        idOrRemoteID: String,
        accountID: String,
        mailboxKey: String
    ) async throws -> MicrosoftGraphStagedDraft?

    /// The remote and local IDs of every staged draft in one mailbox.
    func stagedDraftIDs(accountID: String, mailboxKey: String) async throws -> Set<String>

    /// Lists the staged drafts of one mailbox that have no server copy, newest first. Unreadable rows are left out.
    func localOnlyDrafts(accountID: String, mailboxKey: String) async throws -> [MicrosoftGraphStagedDraft]

    /// Lists the staged drafts of one mailbox that have a server copy but hold text or files it may lack.
    /// Unreadable rows are left out.
    func unsyncedServerDrafts(accountID: String, mailboxKey: String) async throws -> [MicrosoftGraphStagedDraft]

    /// Counts the staged drafts in every mailbox of `accountID` with text or files that the server may lack.
    func unsyncedDraftCount(accountID: String) async throws -> Int

    /// Persists or updates one locally staged draft attachment payload.
    func upsertStagedAttachment(
        _ attachment: MicrosoftGraphStagedAttachment,
        accountID: String,
        mailboxKey: String
    ) async throws

    /// Reads one locally staged draft attachment by its stable local attachment ID.
    func stagedAttachment(
        id: String,
        accountID: String,
        mailboxKey: String
    ) async throws -> MicrosoftGraphStagedAttachment?

    /// Lists all locally staged attachments belonging to any draft ID in `draftIDs`.
    func stagedAttachments(
        forDraftIDs draftIDs: Set<String>,
        accountID: String,
        mailboxKey: String
    ) async throws -> [MicrosoftGraphStagedAttachment]

    /// Removes locally staged attachments by their local attachment IDs.
    func removeStagedAttachments(ids: [String], accountID: String, mailboxKey: String) async throws

    /// Removes all locally staged attachments belonging to any draft ID in `draftIDs`.
    func removeStagedAttachments(
        forDraftIDs draftIDs: Set<String>,
        accountID: String,
        mailboxKey: String
    ) async throws

    // MARK: Shared mailboxes & account lifecycle

    /// Lists persisted shared mailboxes attached to `accountID`.
    func sharedMailboxes(accountID: String) async throws -> [MicrosoftGraphSharedMailboxRecord]

    /// Persists or updates one shared mailbox record for `accountID`.
    func upsertSharedMailbox(_ record: MicrosoftGraphSharedMailboxRecord, accountID: String) async throws

    /// Removes one shared mailbox record and purges all cached data owned by that shared mailbox.
    func removeSharedMailbox(email: String, accountID: String) async throws

    /// Atomically purges all cached records (primary and shared mailboxes) owned by `accountID`.
    func removeAccount(accountID: String) async throws
}

public extension MicrosoftGraphAccountStore {
    /// Looks up the draft of a staged record by either its remote draft ID or local draft ID.
    func stagedDraft(idOrRemoteID: String, accountID: String, mailboxKey: String) async throws -> Draft? {
        try await stagedDraftRecord(idOrRemoteID: idOrRemoteID, accountID: accountID, mailboxKey: mailboxKey)?.draft
    }

    /// Provides individual indexed reads for stores without a bulk lookup.
    func messages(accountID: String, mailboxKey: String, ids: Set<String>) async throws -> [MessageHeader] {
        var headers: [MessageHeader] = []
        for id in ids {
            if let header = try await message(accountID: accountID, mailboxKey: mailboxKey, messageID: id) {
                headers.append(header)
            }
        }
        return headers
    }
}
