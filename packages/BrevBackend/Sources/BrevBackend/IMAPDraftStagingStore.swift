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

import Foundation

public struct IMAPDraftStagedAttachment: Sendable, Hashable, Codable {
    public let id: String
    public let draftID: String
    public let filename: String
    public let mimeType: String
    public let data: Data
    /// Inline (body-referenced) part: emitted with Content-Disposition: inline and a Content-ID.
    public let isInline: Bool
    /// RFC 2392 Content-ID (no angle brackets), required when `isInline` is true.
    public let contentID: String?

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

    // Custom decoder so records persisted before `isInline`/`contentID` were
    // added still decode without failing on `keyNotFound`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        draftID = try c.decode(String.self, forKey: .draftID)
        filename = try c.decode(String.self, forKey: .filename)
        mimeType = try c.decode(String.self, forKey: .mimeType)
        data = try c.decode(Data.self, forKey: .data)
        isInline = try c.decodeIfPresent(Bool.self, forKey: .isInline) ?? false
        contentID = try c.decodeIfPresent(String.self, forKey: .contentID)
    }
}

/// What Brev knows about the server copy of a staged draft. It is stored beside
/// the draft and not in it, because queued and scheduled sends recognize their
/// message by a digest of the whole `Draft`.
public struct IMAPDraftServerState: Sendable, Hashable, Codable {
    /// UIDVALIDITY of the folder that gave the draft its UID. Nil when unknown,
    /// as in records from earlier versions.
    public var uidValidity: Int?
    /// The stored text has not reached the server.
    public var isUnsynced: Bool
    /// A UID the draft let go of because it no longer names its server copy.
    /// An editor that is still open can submit it again.
    public var formerRemoteID: Draft.ID?

    /// Creates the state of a draft's server copy.
    public init(uidValidity: Int? = nil, isUnsynced: Bool = false, formerRemoteID: Draft.ID? = nil) {
        self.uidValidity = uidValidity
        self.isUnsynced = isUnsynced
        self.formerRemoteID = formerRemoteID
    }
}

/// A canonical local draft with the time it was last written.
public struct IMAPLocalDraft: Sendable, Hashable {
    public let draft: Draft
    public let savedAt: Date
    /// What is known about the draft's server copy.
    public let server: IMAPDraftServerState

    public init(draft: Draft, savedAt: Date, server: IMAPDraftServerState = IMAPDraftServerState()) {
        self.draft = draft
        self.savedAt = savedAt
        self.server = server
    }
}

/// Every `uidValidity` argument is the UIDVALIDITY that the draft's `remoteID`
/// belongs to. Nil keeps what the store already knows about that UID.
public protocol IMAPDraftStagingStore: Sendable {
    /// Looks up a draft by local ID, or by a UID that still names its server copy.
    func draft(accountID: BrevAccount.ID, draftID: Draft.ID) async -> Draft?
    /// What is known about the server copy of the draft that `draft(accountID:draftID:)` returns.
    func serverState(accountID: BrevAccount.ID, draftID: Draft.ID) async -> IMAPDraftServerState?
    func setDraft(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) async
    /// Lists each draft once, by its local ID. Superseded server aliases are skipped.
    func localDrafts(accountID: BrevAccount.ID) async -> [IMAPLocalDraft]
    /// Stage an edit before its upload. Returns false if another editor saved a
    /// newer server revision or owns the UID, or if the edit could not be written.
    func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) async -> Bool
    /// Compare and stage an uploaded revision. Returns false if the draft changed meanwhile.
    func replaceDraft(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) async -> Bool
    /// Stage a failed send only if no other editor has changed the draft or claimed its UID.
    func stageForRetry(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) async -> Bool
    /// Tells the store which UIDVALIDITY a folder has. With `previous`, the folder was renumbered:
    /// its older UIDs stop finding drafts, because the server can give them to other messages.
    func recordUIDValidity(
        _ current: Int, replacing previous: Int?, folderID: Folder.ID, accountID: BrevAccount.ID
    ) async
    /// Lets go of a UID that no longer names the draft's server copy and keeps the text as unsynced.
    /// Returns false if the draft changed or `isBusy` holds when the store gets to it.
    func releaseUID(of draft: Draft, accountID: BrevAccount.ID, unless isBusy: @Sendable () -> Bool) async -> Bool
    func attachment(accountID: BrevAccount.ID, attachmentID: String) async -> IMAPDraftStagedAttachment?
    func setAttachment(_ attachment: IMAPDraftStagedAttachment, accountID: BrevAccount.ID) async
    func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) async
    /// Compare and remove in one operation. A nil snapshot permits only unattached staging cleanup.
    func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) async throws
    func clear(accountID: BrevAccount.ID) async
}

public extension IMAPDraftStagingStore {
    /// Stores a draft without saying which UIDVALIDITY its UID belongs to.
    func setDraft(_ draft: Draft, accountID: BrevAccount.ID) async {
        await setDraft(draft, accountID: accountID, uidValidity: nil)
    }

    func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) async -> Bool {
        await stageForRetry(
            draft, accountID: accountID, ifMatching: self.draft(accountID: accountID, draftID: draft.id),
            uidValidity: uidValidity
        )
    }

    func replaceDraft(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) async -> Bool {
        guard await sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), expected) else { return false }
        await setDraft(draft, accountID: accountID, uidValidity: uidValidity)
        return true
    }
}

/// Earlier versions stored listing-only placeholders under the server UID.
/// They hold no body, so they never count as a saved local edit.
func isIMAPListingPlaceholder(_ draft: Draft) -> Bool {
    guard let remoteID = draft.remoteID, let reference = try? IMAPSMTPBackend.messageReference(from: remoteID) else {
        return false
    }
    return draft.id == "remote-\(reference.uid)-\(reference.folderID)" && draft == Draft(
        id: draft.id, remoteID: remoteID, to: draft.to, cc: draft.cc, bcc: draft.bcc, subject: draft.subject
    )
}

/// Swift String equality folds canonically equivalent spellings. Staging must
/// preserve the literal editor content even when two edits look identical.
func sameIMAPDraft(_ lhs: Draft?, _ rhs: Draft?) -> Bool {
    guard let lhs, let rhs else { return lhs == nil && rhs == nil }
    return lhs == rhs && lhs.htmlBody.utf8.elementsEqual(rhs.htmlBody.utf8) && lhs.subject.utf8.elementsEqual(rhs.subject.utf8)
}

/// Check the snapshot and UID owner in the same actor turn as removal.
/// `uid` is the UID that finds the draft, if it has one.
func validateIMAPDraftRemoval(
    draftID: Draft.ID,
    expected: Draft?,
    uid: Draft.ID?,
    lookup: (Draft.ID) -> Draft?
) throws {
    guard sameIMAPDraft(lookup(draftID), expected) else { throw MailBackendError.notFound(id: draftID) }
    if let uid, let owner = lookup(uid), !sameIMAPDraft(owner, expected) {
        throw MailBackendError.notFound(id: draftID)
    }
}

/// A stored draft and what is known about its server copy.
///
/// The file is the draft's own JSON with one more key. Files from earlier
/// versions lack the key, and those versions ignore it.
struct IMAPStagedDraft: Sendable, Codable {
    var draft: Draft
    var server = IMAPDraftServerState()

    private enum CodingKeys: String, CodingKey {
        case server = "brevServerState"
    }

    init(_ draft: Draft, server: IMAPDraftServerState = IMAPDraftServerState()) {
        self.draft = draft
        self.server = server
    }

    init(from decoder: any Decoder) throws {
        draft = try Draft(from: decoder)
        // Unreadable server state must never cost the user the text.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        server = (try? container.decode(IMAPDraftServerState.self, forKey: .server)) ?? IMAPDraftServerState()
    }

    func encode(to encoder: any Encoder) throws {
        try draft.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(server, forKey: .server)
    }

    var folderID: Folder.ID? {
        draft.remoteID.flatMap { (try? IMAPSMTPBackend.messageReference(from: $0))?.folderID }
    }
}

/// The rules both stores share. A record is kept under its local ID, and that
/// copy is the truth. While the UID still names its server copy, the record is
/// also kept under the UID. That copy only leads to the local ID, because a write
/// that stopped halfway, or an earlier version, can leave an older text there.
private protocol IMAPStagedDraftStorage: Actor {
    var uidValidityByFolder: [BrevAccount.ID: [Folder.ID: Int]] { get set }
    func read(_ key: Draft.ID, accountID: BrevAccount.ID) -> IMAPStagedDraft?
    /// Writing with `keepsDate` leaves the time of the last save alone. Returns false on a full disk.
    @discardableResult
    func write(_ record: IMAPStagedDraft, key: Draft.ID, accountID: BrevAccount.ID, keepsDate: Bool) -> Bool
    func delete(_ key: Draft.ID, accountID: BrevAccount.ID)
    func keys(accountID: BrevAccount.ID) -> [Draft.ID]
    func attachment(accountID: BrevAccount.ID, attachmentID: String) -> IMAPDraftStagedAttachment?
    func setAttachment(_ attachment: IMAPDraftStagedAttachment, accountID: BrevAccount.ID)
    func removeAttachments(accountID: BrevAccount.ID, draftIDs: Set<Draft.ID>)
}

private extension IMAPStagedDraftStorage {
    /// The UID that finds this record, unless the folder has been renumbered since.
    func indexedUID(_ record: IMAPStagedDraft, accountID: BrevAccount.ID) -> Draft.ID? {
        guard let folderID = record.folderID, let own = record.server.uidValidity,
              let current = uidValidityByFolder[accountID]?[folderID], own != current
        else { return record.draft.remoteID }
        return nil
    }

    func find(_ key: Draft.ID, accountID: BrevAccount.ID) -> IMAPStagedDraft? {
        let record = read(key, accountID: accountID)
        if record?.draft.id == key { return record }
        let indexed = record.flatMap { indexedUID($0, accountID: accountID) == nil ? nil : $0 }
        // A listing placeholder is still under the UID when the app stopped before it wrote an edit there.
        if let indexed, !isIMAPListingPlaceholder(indexed.draft), let current = read(indexed.draft.id, accountID: accountID),
           indexedUID(current, accountID: accountID) == key { return current }
        // An older copy still proves who owns the files that were uploaded under this UID.
        return findUnindexed(key, accountID: accountID) ?? indexed
    }

    /// The draft whose UID was never written to the index, because the disk was full or the app stopped.
    /// An edit that exists only here comes first. Listing placeholders hold no text, so they never count.
    func findUnindexed(_ uid: Draft.ID, accountID: BrevAccount.ID) -> IMAPStagedDraft? {
        guard isServerReference(uid) else { return nil }
        var synced: IMAPStagedDraft?
        for key in keys(accountID: accountID) where !isServerReference(key) {
            guard let record = read(key, accountID: accountID), record.draft.id == key,
                  indexedUID(record, accountID: accountID) == uid, !needsIndex(record),
                  !isIMAPListingPlaceholder(record.draft) else { continue }
            if record.server.isUnsynced { return record }
            synced = record
        }
        return synced
    }

    /// Whether only the file under the UID shows that the record still has it. Records from earlier versions
    /// do not say which numbering their UID is from, and a renumbering removes that file.
    func needsIndex(_ record: IMAPStagedDraft) -> Bool {
        record.server.uidValidity == nil && !record.server.isUnsynced
    }

    func isServerReference(_ key: Draft.ID) -> Bool { (try? IMAPSMTPBackend.messageReference(from: key)) != nil }

    /// The draft whose server copy this UID names now. Older copies and listing placeholders own nothing.
    func owner(of uid: Draft.ID, accountID: BrevAccount.ID) -> Draft.ID? {
        guard let found = find(uid, accountID: accountID)?.draft, !isIMAPListingPlaceholder(found) else { return nil }
        let current = read(found.id, accountID: accountID)?.draft ?? found
        return current.remoteID == uid ? current.id : nil
    }

    /// Returns false if the text could not be written. Then what was stored before is untouched.
    @discardableResult
    func store(_ record: IMAPStagedDraft, accountID: BrevAccount.ID) -> Bool {
        guard write(record, key: record.draft.id, accountID: accountID, keepsDate: false) else { return false }
        guard let uid = indexedUID(record, accountID: accountID), uid != record.draft.id else { return true }
        // Another draft's older copy may still lead to files that were uploaded under this UID.
        if let old = read(uid, accountID: accountID), old.draft.id != record.draft.id,
           !dropIndex(uid, accountID: accountID) { return true }
        write(record, key: uid, accountID: accountID, keepsDate: false)
        return true
    }

    /// Removes a UID from the index. Files uploaded under it move to the draft's local ID, which proves
    /// their owner when the UID belongs to another message. Returns false, and keeps the UID, if a file
    /// could not be moved.
    @discardableResult
    func dropIndex(_ uid: Draft.ID, accountID: BrevAccount.ID) -> Bool {
        guard let record = read(uid, accountID: accountID), record.draft.id != uid else { return true }
        let localID = record.draft.id
        // The older copy under the UID can lack files that were added after it.
        let attachmentIDs = record.draft.attachmentIDs + (read(localID, accountID: accountID)?.draft.attachmentIDs ?? [])
        for id in Set(attachmentIDs) {
            guard let file = attachment(accountID: accountID, attachmentID: id), file.draftID == uid else { continue }
            setAttachment(
                IMAPDraftStagedAttachment(
                    id: file.id, draftID: localID, filename: file.filename, mimeType: file.mimeType,
                    data: file.data, isInline: file.isInline, contentID: file.contentID
                ),
                accountID: accountID
            )
            guard attachment(accountID: accountID, attachmentID: id)?.draftID == localID else { return false }
        }
        delete(uid, accountID: accountID)
        return true
    }

    /// The record for a local write. It is unsynced unless the server already has the same content.
    func localRecord(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) -> IMAPStagedDraft {
        let current = read(draft.id, accountID: accountID)
        var server = current?.server ?? IMAPDraftServerState()
        if current?.draft.remoteID != draft.remoteID { server.uidValidity = nil }
        server.uidValidity = server.uidValidity ?? uidValidity
        // The server never sees a delivery time, so setting one is not an edit.
        var unscheduled = draft
        unscheduled.scheduledFor = current?.draft.scheduledFor
        server.isUnsynced = server.isUnsynced || !sameIMAPDraft(current?.draft, unscheduled)
        return IMAPStagedDraft(draft, server: server)
    }

    func stageLocally(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?, ifMatching expected: Draft?) -> Bool {
        sameIMAPDraft(read(draft.id, accountID: accountID)?.draft, expected)
            && stageEdit(draft, accountID: accountID, uidValidity: uidValidity)
    }

    func stageEdit(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) -> Bool {
        let current = read(draft.id, accountID: accountID)?.draft
        guard current == nil || current?.remoteID == draft.remoteID else { return false }
        let record = localRecord(draft, accountID: accountID, uidValidity: uidValidity)
        if let uid = indexedUID(record, accountID: accountID), let owner = owner(of: uid, accountID: accountID),
           owner != draft.id { return false }
        return store(record, accountID: accountID)
    }

    /// The server has this text. If it cannot be written here, the older copy goes, so that it is
    /// neither shown nor taken for another editor's work.
    func storeUploaded(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?, ifMatching expected: Draft?) -> Bool {
        let current = read(draft.id, accountID: accountID)
        guard sameIMAPDraft(current?.draft, expected) else { return false }
        let former = current?.server.formerRemoteID
        let record = IMAPStagedDraft(draft, server: IMAPDraftServerState(
            uidValidity: uidValidity, formerRemoteID: former == draft.remoteID ? nil : former
        ))
        if !store(record, accountID: accountID) {
            if let uid = current?.draft.remoteID, read(uid, accountID: accountID)?.draft.id == draft.id {
                dropIndex(uid, accountID: accountID)
            }
            delete(draft.id, accountID: accountID)
        }
        return true
    }

    func release(_ draft: Draft, accountID: BrevAccount.ID, unless isBusy: () -> Bool) -> Bool {
        guard !isBusy(), let uid = draft.remoteID, var record = read(draft.id, accountID: accountID),
              sameIMAPDraft(record.draft, draft) else { return false }
        record.draft.remoteID = nil
        record.server = IMAPDraftServerState(isUnsynced: true, formerRemoteID: uid)
        write(record, key: draft.id, accountID: accountID, keepsDate: true)
        guard sameIMAPDraft(read(draft.id, accountID: accountID)?.draft, record.draft) else { return false }
        if read(uid, accountID: accountID)?.draft.id == draft.id { dropIndex(uid, accountID: accountID) }
        return true
    }

    func noteUIDValidity(_ current: Int, replacing previous: Int?, folderID: Folder.ID, accountID: BrevAccount.ID) {
        let isKnown = uidValidityByFolder[accountID]?[folderID] == current
        uidValidityByFolder[accountID, default: [:]][folderID] = current
        guard !isKnown || previous != nil else { return }
        let keys = keys(accountID: accountID)
        let uids = Set(keys.filter { (try? IMAPSMTPBackend.messageReference(from: $0))?.folderID == folderID })
        guard previous != nil || !uids.isEmpty else { return }
        for key in keys {
            guard var record = read(key, accountID: accountID), record.folderID == folderID else { continue }
            if record.server.uidValidity == nil {
                // Records from earlier versions do not say which numbering they used. It was the last one Brev saw,
                // unless the file under the UID is missing.
                let isIndexed = record.draft.remoteID.flatMap { read($0, accountID: accountID) }?.draft.id == record.draft.id
                guard previous != nil || isIndexed || !needsIndex(record) else { continue }
                record.server.uidValidity = previous ?? current
                write(record, key: key, accountID: accountID, keepsDate: true)
            }
            if uids.contains(key), record.server.uidValidity != current { dropIndex(key, accountID: accountID) }
        }
    }

    func removeValidated(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) throws {
        let record = find(draftID, accountID: accountID)
        try validateIMAPDraftRemoval(
            draftID: draftID, expected: expected, uid: record.flatMap { indexedUID($0, accountID: accountID) }
        ) { find($0, accountID: accountID)?.draft }
        remove(accountID: accountID, draftID: draftID)
    }

    func remove(accountID: BrevAccount.ID, draftID: Draft.ID) {
        var ids: Set<Draft.ID> = [draftID]
        if let stored = find(draftID, accountID: accountID) {
            ids.insert(stored.draft.id)
            if let uid = indexedUID(stored, accountID: accountID),
               (read(uid, accountID: accountID)?.draft.id ?? stored.draft.id) == stored.draft.id { ids.insert(uid) }
        } else if !dropIndex(draftID, accountID: accountID) {
            // The UID still leads to a draft from before the folder was renumbered. That draft stays.
            return
        }
        for id in ids {
            delete(id, accountID: accountID)
        }
        removeAttachments(accountID: accountID, draftIDs: ids)
    }
}

public actor InMemoryIMAPDraftStagingStore: IMAPDraftStagingStore, IMAPStagedDraftStorage {
    fileprivate var uidValidityByFolder: [BrevAccount.ID: [Folder.ID: Int]] = [:]
    private var savedAtByIDByAccount: [BrevAccount.ID: [Draft.ID: Date]] = [:]
    private var recordsByIDByAccount: [BrevAccount.ID: [Draft.ID: IMAPStagedDraft]]
    private var attachmentsByIDByAccount: [BrevAccount.ID: [String: IMAPDraftStagedAttachment]]

    public init(
        draftsByIDByAccount: [BrevAccount.ID: [Draft.ID: Draft]] = [:],
        attachmentsByIDByAccount: [BrevAccount.ID: [String: IMAPDraftStagedAttachment]] = [:]
    ) {
        recordsByIDByAccount = draftsByIDByAccount.mapValues { $0.mapValues { IMAPStagedDraft($0) } }
        self.attachmentsByIDByAccount = attachmentsByIDByAccount
    }

    public func draft(accountID: BrevAccount.ID, draftID: Draft.ID) -> Draft? {
        find(draftID, accountID: accountID)?.draft
    }

    public func serverState(accountID: BrevAccount.ID, draftID: Draft.ID) -> IMAPDraftServerState? {
        find(draftID, accountID: accountID)?.server
    }

    /// Compare and stage in one actor turn, preserving concurrent edits.
    public func stageForRetry(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) -> Bool {
        stageLocally(draft, accountID: accountID, uidValidity: uidValidity, ifMatching: expected)
    }

    public func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) -> Bool {
        stageEdit(draft, accountID: accountID, uidValidity: uidValidity)
    }

    public func replaceDraft(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) -> Bool {
        storeUploaded(draft, accountID: accountID, uidValidity: uidValidity, ifMatching: expected)
    }

    public func recordUIDValidity(
        _ current: Int, replacing previous: Int?, folderID: Folder.ID, accountID: BrevAccount.ID
    ) {
        noteUIDValidity(current, replacing: previous, folderID: folderID, accountID: accountID)
    }

    public func releaseUID(of draft: Draft, accountID: BrevAccount.ID, unless isBusy: @Sendable () -> Bool) -> Bool {
        release(draft, accountID: accountID, unless: isBusy)
    }

    public func localDrafts(accountID: BrevAccount.ID) -> [IMAPLocalDraft] {
        (recordsByIDByAccount[accountID] ?? [:]).compactMap { key, record in
            guard key == record.draft.id else { return nil }
            return IMAPLocalDraft(
                draft: record.draft, savedAt: savedAtByIDByAccount[accountID]?[key] ?? .distantPast, server: record.server
            )
        }
    }

    public func setDraft(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) {
        store(localRecord(draft, accountID: accountID, uidValidity: uidValidity), accountID: accountID)
    }

    public func attachment(
        accountID: BrevAccount.ID,
        attachmentID: String
    ) -> IMAPDraftStagedAttachment? {
        attachmentsByIDByAccount[accountID]?[attachmentID]
    }

    public func setAttachment(
        _ attachment: IMAPDraftStagedAttachment,
        accountID: BrevAccount.ID
    ) {
        var attachments = attachmentsByIDByAccount[accountID] ?? [:]
        attachments[attachment.id] = attachment
        attachmentsByIDByAccount[accountID] = attachments
    }

    /// Keep edits and their attachments if a save completed during the remote delete.
    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) throws {
        try removeValidated(accountID: accountID, draftID: draftID, ifMatching: expected)
    }

    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) {
        remove(accountID: accountID, draftID: draftID)
    }

    public func clear(accountID: BrevAccount.ID) {
        recordsByIDByAccount.removeValue(forKey: accountID)
        savedAtByIDByAccount.removeValue(forKey: accountID)
        attachmentsByIDByAccount.removeValue(forKey: accountID)
        uidValidityByFolder.removeValue(forKey: accountID)
    }

    fileprivate func read(_ key: Draft.ID, accountID: BrevAccount.ID) -> IMAPStagedDraft? {
        recordsByIDByAccount[accountID]?[key]
    }

    fileprivate func write(_ record: IMAPStagedDraft, key: Draft.ID, accountID: BrevAccount.ID, keepsDate: Bool) -> Bool {
        recordsByIDByAccount[accountID, default: [:]][key] = record
        if !keepsDate { savedAtByIDByAccount[accountID, default: [:]][key] = Date() }
        return true
    }

    fileprivate func delete(_ key: Draft.ID, accountID: BrevAccount.ID) {
        recordsByIDByAccount[accountID]?.removeValue(forKey: key)
    }

    fileprivate func keys(accountID: BrevAccount.ID) -> [Draft.ID] {
        (recordsByIDByAccount[accountID] ?? [:]).map(\.key)
    }

    fileprivate func removeAttachments(accountID: BrevAccount.ID, draftIDs: Set<Draft.ID>) {
        attachmentsByIDByAccount[accountID] = attachmentsByIDByAccount[accountID]?.filter { _, attachment in
            !draftIDs.contains(attachment.draftID)
        }
    }
}

public actor FileIMAPDraftStagingStore: IMAPDraftStagingStore, IMAPStagedDraftStorage {
    fileprivate var uidValidityByFolder: [BrevAccount.ID: [Folder.ID: Int]] = [:]
    private let rootDirectory: URL
    private let writeFile: @Sendable (Data, URL) throws -> Void

    public init(rootDirectory: URL) {
        self.init(rootDirectory: rootDirectory) { try $0.write(to: $1, options: .atomic) }
    }

    /// Lets a test refuse writes, as a full disk does.
    init(rootDirectory: URL, writeFile: @escaping @Sendable (Data, URL) throws -> Void) {
        self.rootDirectory = rootDirectory
        self.writeFile = writeFile
    }

    public func draft(accountID: BrevAccount.ID, draftID: Draft.ID) -> Draft? {
        find(draftID, accountID: accountID)?.draft
    }

    public func serverState(accountID: BrevAccount.ID, draftID: Draft.ID) -> IMAPDraftServerState? {
        find(draftID, accountID: accountID)?.server
    }

    /// Compare and stage in one actor turn, preserving concurrent edits.
    public func stageForRetry(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) -> Bool {
        stageLocally(draft, accountID: accountID, uidValidity: uidValidity, ifMatching: expected)
    }

    public func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) -> Bool {
        stageEdit(draft, accountID: accountID, uidValidity: uidValidity)
    }

    public func replaceDraft(
        _ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?, uidValidity: Int?
    ) -> Bool {
        storeUploaded(draft, accountID: accountID, uidValidity: uidValidity, ifMatching: expected)
    }

    public func recordUIDValidity(
        _ current: Int, replacing previous: Int?, folderID: Folder.ID, accountID: BrevAccount.ID
    ) {
        noteUIDValidity(current, replacing: previous, folderID: folderID, accountID: accountID)
    }

    public func releaseUID(of draft: Draft, accountID: BrevAccount.ID, unless isBusy: @Sendable () -> Bool) -> Bool {
        release(draft, accountID: accountID, unless: isBusy)
    }

    public func localDrafts(accountID: BrevAccount.ID) -> [IMAPLocalDraft] {
        keys(accountID: accountID).compactMap { draftID in
            // Every upload leaves an alias named after its UID. Skip those without reading them.
            guard (try? IMAPSMTPBackend.messageReference(from: draftID)) == nil,
                  let record = read(draftID, accountID: accountID), record.draft.id == draftID
            else { return nil }
            let savedAt = modificationDate(of: draftURL(accountID: accountID, draftID: draftID))
            return IMAPLocalDraft(draft: record.draft, savedAt: savedAt ?? .distantPast, server: record.server)
        }
    }

    public func setDraft(_ draft: Draft, accountID: BrevAccount.ID, uidValidity: Int?) {
        store(localRecord(draft, accountID: accountID, uidValidity: uidValidity), accountID: accountID)
    }

    public func attachment(
        accountID: BrevAccount.ID,
        attachmentID: String
    ) -> IMAPDraftStagedAttachment? {
        let url = attachmentURL(accountID: accountID, attachmentID: attachmentID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(IMAPDraftStagedAttachment.self, from: data)
    }

    public func setAttachment(
        _ attachment: IMAPDraftStagedAttachment,
        accountID: BrevAccount.ID
    ) {
        let url = attachmentURL(accountID: accountID, attachmentID: attachment.id)
        do {
            try FileManager.default.createDirectory(
                at: attachmentsDirectory(accountID: accountID),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(attachment)
            try writeFile(data, url)
        } catch {
            return
        }
    }

    /// Keep edits and their attachments if a save completed during the remote delete.
    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) throws {
        try removeValidated(accountID: accountID, draftID: draftID, ifMatching: expected)
    }

    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) {
        remove(accountID: accountID, draftID: draftID)
    }

    public func clear(accountID: BrevAccount.ID) {
        uidValidityByFolder.removeValue(forKey: accountID)
        try? FileManager.default.removeItem(at: accountDirectory(accountID: accountID))
    }

    fileprivate func read(_ key: Draft.ID, accountID: BrevAccount.ID) -> IMAPStagedDraft? {
        let url = draftURL(accountID: accountID, draftID: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(IMAPStagedDraft.self, from: data)
    }

    fileprivate func write(_ record: IMAPStagedDraft, key: Draft.ID, accountID: BrevAccount.ID, keepsDate: Bool) -> Bool {
        let url = draftURL(accountID: accountID, draftID: key)
        let savedAt = keepsDate ? modificationDate(of: url) : nil
        do {
            try FileManager.default.createDirectory(
                at: draftsDirectory(accountID: accountID),
                withIntermediateDirectories: true
            )
            try writeFile(JSONEncoder().encode(record), url)
        } catch {
            return false
        }
        if let savedAt { try? FileManager.default.setAttributes([.modificationDate: savedAt], ofItemAtPath: url.path) }
        return true
    }

    fileprivate func delete(_ key: Draft.ID, accountID: BrevAccount.ID) {
        try? FileManager.default.removeItem(at: draftURL(accountID: accountID, draftID: key))
    }

    fileprivate func keys(accountID: BrevAccount.ID) -> [Draft.ID] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: draftsDirectory(accountID: accountID), includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return urls.compactMap { Self.value(fromFileKey: $0.deletingPathExtension().lastPathComponent) }
    }

    fileprivate func removeAttachments(accountID: BrevAccount.ID, draftIDs: Set<Draft.ID>) {
        let directory = attachmentsDirectory(accountID: accountID)
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return
        }

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true,
                  let data = try? Data(contentsOf: url),
                  let attachment = try? JSONDecoder().decode(IMAPDraftStagedAttachment.self, from: data),
                  draftIDs.contains(attachment.draftID)
            else {
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func modificationDate(of url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func draftURL(accountID: BrevAccount.ID, draftID: Draft.ID) -> URL {
        draftsDirectory(accountID: accountID)
            .appendingPathComponent("\(Self.fileKey(draftID)).json", isDirectory: false)
    }

    private func attachmentURL(
        accountID: BrevAccount.ID,
        attachmentID: String
    ) -> URL {
        attachmentsDirectory(accountID: accountID)
            .appendingPathComponent("\(Self.fileKey(attachmentID)).json", isDirectory: false)
    }

    private func draftsDirectory(accountID: BrevAccount.ID) -> URL {
        accountDirectory(accountID: accountID)
            .appendingPathComponent("drafts", isDirectory: true)
    }

    private func attachmentsDirectory(accountID: BrevAccount.ID) -> URL {
        accountDirectory(accountID: accountID)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    private func accountDirectory(accountID: BrevAccount.ID) -> URL {
        rootDirectory.appendingPathComponent(Self.fileKey(accountID), isDirectory: true)
    }

    private static func fileKey(_ value: String) -> String {
        guard !value.isEmpty else { return "_" }
        return value.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private static func value(fromFileKey key: String) -> String? {
        var bytes: [UInt8] = []
        var rest = key[...]
        while !rest.isEmpty {
            guard rest.count >= 2, let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}
