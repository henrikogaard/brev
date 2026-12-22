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

/// A canonical local draft with the time it was last written.
public struct IMAPLocalDraft: Sendable, Hashable {
    public let draft: Draft
    public let savedAt: Date

    public init(draft: Draft, savedAt: Date) {
        self.draft = draft
        self.savedAt = savedAt
    }
}

public protocol IMAPDraftStagingStore: Sendable {
    func draft(accountID: BrevAccount.ID, draftID: Draft.ID) async -> Draft?
    func setDraft(_ draft: Draft, accountID: BrevAccount.ID) async
    /// Lists each draft once, by its local ID. Superseded server aliases are skipped.
    func localDrafts(accountID: BrevAccount.ID) async -> [IMAPLocalDraft]
    /// Stage an edit before its upload. Returns false if another editor saved a
    /// newer server revision or owns the UID.
    func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID) async -> Bool
    /// Compare and stage an uploaded revision. Returns false if the draft changed meanwhile.
    func replaceDraft(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) async -> Bool
    /// Stage a failed send only if no other editor has changed the draft or claimed its UID.
    func stageForRetry(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) async -> Bool
    func attachment(accountID: BrevAccount.ID, attachmentID: String) async -> IMAPDraftStagedAttachment?
    func setAttachment(_ attachment: IMAPDraftStagedAttachment, accountID: BrevAccount.ID) async
    func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) async
    /// Compare and remove in one operation. A nil snapshot permits only unattached staging cleanup.
    func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) async throws
    func clear(accountID: BrevAccount.ID) async
}

public extension IMAPDraftStagingStore {
    func localDrafts(accountID _: BrevAccount.ID) async -> [IMAPLocalDraft] { [] }

    func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID) async -> Bool {
        await stageForRetry(draft, accountID: accountID, ifMatching: self.draft(accountID: accountID, draftID: draft.id))
    }

    func replaceDraft(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) async -> Bool {
        guard await sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), expected) else { return false }
        await setDraft(draft, accountID: accountID)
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
func validateIMAPDraftRemoval(
    draftID: Draft.ID,
    expected: Draft?,
    lookup: (Draft.ID) -> Draft?
) throws {
    guard sameIMAPDraft(lookup(draftID), expected) else { throw MailBackendError.notFound(id: draftID) }
    if let remoteID = expected?.remoteID, let owner = lookup(remoteID), !sameIMAPDraft(owner, expected) {
        throw MailBackendError.notFound(id: draftID)
    }
}

private func canStageRetry(_ draft: Draft, expected: Draft?, lookup: (Draft.ID) -> Draft?) -> Bool {
    guard sameIMAPDraft(lookup(draft.id), expected),
          expected == nil || expected?.remoteID == draft.remoteID
    else { return false }
    if let uid = draft.remoteID, let owner = lookup(uid) { return sameIMAPDraft(owner, expected) }
    return true
}

private func canStageBeforeUpload(_ draft: Draft, lookup: (Draft.ID) -> Draft?) -> Bool {
    let current = lookup(draft.id)
    guard current == nil || current?.remoteID == draft.remoteID else { return false }
    guard let uid = draft.remoteID, let owner = lookup(uid) else { return true }
    return sameIMAPDraft(owner, current) || isIMAPListingPlaceholder(owner)
}

public actor InMemoryIMAPDraftStagingStore: IMAPDraftStagingStore {
    private var savedAtByIDByAccount: [BrevAccount.ID: [Draft.ID: Date]] = [:]
    private var draftsByIDByAccount: [BrevAccount.ID: [Draft.ID: Draft]]
    private var attachmentsByIDByAccount: [BrevAccount.ID: [String: IMAPDraftStagedAttachment]]

    public init(
        draftsByIDByAccount: [BrevAccount.ID: [Draft.ID: Draft]] = [:],
        attachmentsByIDByAccount: [BrevAccount.ID: [String: IMAPDraftStagedAttachment]] = [:]
    ) {
        self.draftsByIDByAccount = draftsByIDByAccount
        self.attachmentsByIDByAccount = attachmentsByIDByAccount
    }

    public func draft(accountID: BrevAccount.ID, draftID: Draft.ID) -> Draft? {
        draftsByIDByAccount[accountID]?[draftID]
    }

    /// Compare and stage in one actor turn, preserving concurrent edits.
    public func stageForRetry(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) -> Bool {
        guard canStageRetry(draft, expected: expected, lookup: { self.draft(accountID: accountID, draftID: $0) }) else {
            return false
        }
        setDraft(draft, accountID: accountID)
        return sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), draft)
    }

    public func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID) -> Bool {
        guard canStageBeforeUpload(draft, lookup: { self.draft(accountID: accountID, draftID: $0) }) else { return false }
        setDraft(draft, accountID: accountID)
        return true
    }

    public func replaceDraft(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) -> Bool {
        guard sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), expected) else { return false }
        setDraft(draft, accountID: accountID)
        return true
    }

    public func localDrafts(accountID: BrevAccount.ID) -> [IMAPLocalDraft] {
        (draftsByIDByAccount[accountID] ?? [:]).compactMap { key, draft in
            guard key == draft.id else { return nil }
            return IMAPLocalDraft(draft: draft, savedAt: savedAtByIDByAccount[accountID]?[key] ?? .distantPast)
        }
    }

    public func setDraft(_ draft: Draft, accountID: BrevAccount.ID) {
        savedAtByIDByAccount[accountID, default: [:]][draft.id] = Date()
        var drafts = draftsByIDByAccount[accountID] ?? [:]
        drafts[draft.id] = draft
        if let remoteID = draft.remoteID {
            drafts[remoteID] = draft
        }
        draftsByIDByAccount[accountID] = drafts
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
        try validateIMAPDraftRemoval(draftID: draftID, expected: expected) {
            draft(accountID: accountID, draftID: $0)
        }
        removeDraft(accountID: accountID, draftID: draftID)
    }

    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) {
        let storedDraft = draftsByIDByAccount[accountID]?[draftID]
        let idsToRemove = Set([draftID, storedDraft?.id, storedDraft?.remoteID].compactMap { $0 })
        for id in idsToRemove {
            draftsByIDByAccount[accountID]?.removeValue(forKey: id)
        }
        attachmentsByIDByAccount[accountID] = attachmentsByIDByAccount[accountID]?.filter { _, attachment in
            !idsToRemove.contains(attachment.draftID)
        }
    }

    public func clear(accountID: BrevAccount.ID) {
        draftsByIDByAccount.removeValue(forKey: accountID)
        savedAtByIDByAccount.removeValue(forKey: accountID)
        attachmentsByIDByAccount.removeValue(forKey: accountID)
    }
}

public actor FileIMAPDraftStagingStore: IMAPDraftStagingStore {
    private let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    public func draft(accountID: BrevAccount.ID, draftID: Draft.ID) -> Draft? {
        let url = draftURL(accountID: accountID, draftID: draftID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Draft.self, from: data)
    }

    /// Compare and stage in one actor turn, preserving concurrent edits.
    public func stageForRetry(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) -> Bool {
        guard canStageRetry(draft, expected: expected, lookup: { self.draft(accountID: accountID, draftID: $0) }) else {
            return false
        }
        setDraft(draft, accountID: accountID)
        return sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), draft)
    }

    public func stageBeforeUpload(_ draft: Draft, accountID: BrevAccount.ID) -> Bool {
        guard canStageBeforeUpload(draft, lookup: { self.draft(accountID: accountID, draftID: $0) }) else { return false }
        setDraft(draft, accountID: accountID)
        return true
    }

    public func replaceDraft(_ draft: Draft, accountID: BrevAccount.ID, ifMatching expected: Draft?) -> Bool {
        guard sameIMAPDraft(self.draft(accountID: accountID, draftID: draft.id), expected) else { return false }
        setDraft(draft, accountID: accountID)
        return true
    }

    public func localDrafts(accountID: BrevAccount.ID) -> [IMAPLocalDraft] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: draftsDirectory(accountID: accountID),
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return urls.compactMap { url in
            // Every upload leaves an alias named after its UID. Skip those without reading them.
            guard let draftID = Self.value(fromFileKey: url.deletingPathExtension().lastPathComponent),
                  (try? IMAPSMTPBackend.messageReference(from: draftID)) == nil,
                  let draft = draft(accountID: accountID, draftID: draftID), draft.id == draftID
            else { return nil }
            let savedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return IMAPLocalDraft(draft: draft, savedAt: savedAt ?? .distantPast)
        }
    }

    public func setDraft(_ draft: Draft, accountID: BrevAccount.ID) {
        let urls = draftStorageURLs(accountID: accountID, draft: draft)
        do {
            try FileManager.default.createDirectory(
                at: draftsDirectory(accountID: accountID),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(draft)
            for url in urls {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            return
        }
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
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
    }

    /// Keep edits and their attachments if a save completed during the remote delete.
    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID, ifMatching expected: Draft?) throws {
        try validateIMAPDraftRemoval(draftID: draftID, expected: expected) {
            draft(accountID: accountID, draftID: $0)
        }
        removeDraft(accountID: accountID, draftID: draftID)
    }

    public func removeDraft(accountID: BrevAccount.ID, draftID: Draft.ID) {
        let storedDraft = draft(accountID: accountID, draftID: draftID)
        let idsToRemove = Set([draftID, storedDraft?.id, storedDraft?.remoteID].compactMap { $0 })
        for id in idsToRemove {
            try? FileManager.default.removeItem(at: draftURL(accountID: accountID, draftID: id))
        }
        removeAttachments(accountID: accountID, draftIDs: idsToRemove)
    }

    public func clear(accountID: BrevAccount.ID) {
        try? FileManager.default.removeItem(at: accountDirectory(accountID: accountID))
    }

    private func removeAttachments(accountID: BrevAccount.ID, draftIDs: Set<Draft.ID>) {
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

    private func draftStorageURLs(accountID: BrevAccount.ID, draft: Draft) -> [URL] {
        var ids = [draft.id]
        if let remoteID = draft.remoteID {
            ids.append(remoteID)
        }
        return Set(ids).map { draftURL(accountID: accountID, draftID: $0) }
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
