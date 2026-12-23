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

/// The drafts of one JMAP account that Brev has opened or written, with their files. Held in memory only.
///
/// The text of an email never changes, so every save of a draft, in any app, is a new email with a new ID. One
/// record per draft holds the newest text and the server version it was written from. Everything else follows
/// from two questions:
///
/// - Does the version hold the newest text? If not, the text is **unsaved** and counts as such.
/// - Is the version in Drafts? If so, its row opens the newest text. If not, unsaved text gets a row of its own,
///   and text without changes has nothing more to show.
///
/// Rules for what can happen to a draft:
///
/// - Save and send store the text here first, so it survives a failure.
/// - A finished save makes its email the version of whatever text is the newest by then.
/// - Moving the version to Trash in Brev hides unsaved text until the version is moved back. Editing the draft
///   again, or deleting the version permanently, ends that.
/// - A version that another app has replaced, sent or deleted is never opened or removed.
/// - The next send stops once when the message may already have been sent: a version is gone, the draft was sent
///   from another window, or another window has saved it since.
/// - Discard, a permanent delete and a successful send forget the draft, unless newer text has arrived.
final class JMAPDraftStaging: @unchecked Sendable {
    /// A file or inline image of a draft.
    struct File: Sendable {
        let id: String
        let draftID: String
        let filename: String
        let mimeType: String
        let data: Data
        let contentID: String?
        var uploadedBlobID: String?
    }

    /// Where the server has a version of a draft.
    enum Place: Sendable {
        case drafts
        /// Still an unsent draft, but in another mailbox, such as Trash.
        case elsewhere
        /// Replaced, sent or deleted.
        case gone
    }

    /// One attempt to save or send a draft.
    struct Attempt: Sendable {
        let draftID: Draft.ID
        let revision: Int
        /// The version this text was written from, which it replaces if that still is a draft in Drafts.
        let versionID: String?
    }

    private struct Record {
        /// The newest text. Its `remoteID` is the version it was written from.
        var text: Draft
        /// What that version says, when Brev knows it.
        var version: Draft?
        /// Identifies `text`. Grows with every save and send.
        var revision: Int
        /// The `revision` that `version` was saved from.
        var savedRevision = 0
        var stagedAt: Date
        /// The person moved the version to Trash in Brev.
        var isTrashed = false

        var isUnsaved: Bool { version.map { !$0.hasSameContent(as: text) } ?? true }
    }

    private let lock = NSLock()
    private var records: [Draft.ID: Record] = [:]
    private var files: [String: File] = [:]
    /// Versions last seen anywhere but in Drafts.
    private var absentVersions: [String: Place] = [:]
    /// Drafts whose next send must stop once, also when their text has been deleted since. A version ID here
    /// stands for every draft that is written from it.
    private var possiblySent: Set<String> = []
    /// Versions on the server of an earlier sign-in, which an open composer can still refer to.
    private var foreignVersions: [Draft.ID: String] = [:]
    private var lastRevision = 0

    // MARK: - Reading

    /// How many drafts have text that is not on the server.
    var unsavedCount: Int {
        lock.withLock { records.values.filter { $0.isUnsaved && !$0.isTrashed }.count }
    }

    /// Unsaved text without a version in Drafts, newest first.
    func deviceOnlyDrafts() -> [(draft: Draft, stagedAt: Date)] {
        lock.withLock {
            records.values.filter(isDeviceOnly).map { (current($0), $0.stagedAt) }.sorted { $0.1 > $1.1 }
        }
    }

    /// The versions in Drafts whose rows stand for unsaved text.
    func versionsWithUnsavedText() -> Set<String> {
        lock.withLock {
            Set(records.values.filter { $0.isUnsaved && !$0.isTrashed }.compactMap { current($0).remoteID })
        }
    }

    /// The newest text of the draft with this local ID or server version.
    /// - Returns: `nil` when there is none, or when it is an unchanged copy of a version that is gone.
    func draft(for id: String) -> (text: Draft, isUnsaved: Bool)? {
        lock.withLock {
            guard let record = record(for: id) else { return nil }
            guard record.isUnsaved else {
                return absentVersions[record.text.remoteID ?? ""] == .gone ? nil : (record.text, false)
            }
            let text = current(record)
            // Text with a row of its own does not answer for a version that is now in Trash or Sent.
            return id == text.id || id == text.remoteID ? (text, true) : nil
        }
    }

    /// The files of `draft`. Throws `notFound` when it is not the newest text, or with the ID of a missing file.
    func files(of draft: Draft) throws -> [File] {
        guard lock.withLock({ records[draft.id]?.text.hasSameContent(as: draft) == true }) else {
            throw MailBackendError.notFound(id: draft.id)
        }
        return try files(draft.attachmentIDs).map { file in
            guard file.draftID == draft.id else { throw MailBackendError.notFound(id: file.id) }
            return file
        }
    }

    /// Throws `notFound` with the ID of a missing file.
    func files(_ ids: [String]) throws -> [File] {
        try lock.withLock {
            try ids.map { id in
                guard let file = files[id] else { throw MailBackendError.notFound(id: id) }
                return file
            }
        }
    }

    // MARK: - Saving and sending

    func add(_ file: File) {
        lock.withLock { files[file.id] = file }
    }

    /// - Parameter blobID: `nil` when the server no longer has the upload.
    func setBlob(_ blobID: String?, of fileIDs: [String]) {
        lock.withLock {
            for id in fileIDs {
                files[id]?.uploadedBlobID = blobID
            }
        }
    }

    /// Stores the text of a save or send before anything is requested.
    func begin(_ draft: Draft, at date: Date) -> Attempt {
        lock.withLock {
            var text = draft
            if text.remoteID?.isEmpty == true || text.remoteID == foreignVersions[draft.id] { text.remoteID = nil }
            lastRevision += 1
            var record = records[draft.id] ?? Record(text: text, revision: 0, stagedAt: date)
            record.text = text
            if let newestID = record.version?.remoteID, newestID != text.remoteID {
                // Another window has saved the draft since this one opened it.
                if absentVersions[newestID] == nil { possiblySent.insert(draft.id) }
                record.version = nil
            }
            record.revision = lastRevision
            record.stagedAt = date
            record.isTrashed = false
            records[draft.id] = record
            return Attempt(draftID: draft.id, revision: lastRevision, versionID: text.remoteID)
        }
    }

    /// Records that the server stored the text of `attempt` as the email `id`.
    /// - Returns: The draft as saved.
    func finish(_ attempt: Attempt, of draft: Draft, as id: String, threadID: String?) -> Draft {
        lock.withLock {
            var version = draft
            version.remoteID = id
            version.threadID = threadID ?? draft.threadID
            guard var record = records[draft.id], attempt.revision > record.savedRevision else { return version }
            if record.revision == attempt.revision {
                record.text = version
            } else {
                record.text.remoteID = id
                record.text.threadID = version.threadID
            }
            record.version = version
            record.savedRevision = attempt.revision
            record.isTrashed = false
            records[draft.id] = record
            return version
        }
    }

    /// Whether to stop before sending a draft, because an earlier version of it may have been sent.
    ///
    /// Answers `true` only once, so that sending again is a choice.
    func stops(_ attempt: Attempt) -> Bool {
        lock.withLock {
            let reasons = possiblySent.intersection([attempt.draftID, attempt.versionID ?? attempt.draftID])
            possiblySent.subtract(reasons)
            return !reasons.isEmpty
        }
    }

    /// Stores a draft read from the server, unless it has been opened or saved meanwhile.
    func open(_ draft: Draft, files opened: [File], at date: Date) -> Draft {
        lock.withLock {
            if let record = record(for: draft.remoteID ?? ""), !isDeviceOnly(record) { return record.text }
            for file in opened {
                files[file.id] = file
            }
            records[draft.id] = Record(text: draft, version: draft, revision: 0, stagedAt: date)
            return draft
        }
    }

    // MARK: - Removing

    /// The revisions of some drafts, by local ID or server version. Taken before the server is asked to remove
    /// them, so that text which arrives meanwhile is kept.
    func revisions(of ids: [String]) -> [Draft.ID: Int] {
        let ids = Set(ids)
        return lock.withLock {
            records.filter { ids.contains($0.key) || ids.contains($0.value.text.remoteID ?? "") }.mapValues(\.revision)
        }
    }

    /// Lets unsaved text follow its version, which the person moved to Trash or deleted.
    func trash(_ revisions: [Draft.ID: Int], versions: [String]) {
        let versions = Set(versions)
        lock.withLock {
            for (id, revision) in revisions {
                // Text with a row of its own stays when its earlier version is deleted from Trash.
                guard let record = records[id], record.revision == revision,
                      versions.contains(current(record).remoteID ?? "") else { continue }
                records[id]?.isTrashed = true
            }
        }
    }

    /// Deletes what a finished send delivered. Newer text stays, but another window must not send the draft again
    /// without a warning.
    func sent(_ attempt: Attempt) {
        forget(attempt.draftID, revision: attempt.revision)
        lock.withLock {
            if let versionID = attempt.versionID { possiblySent.formUnion([attempt.draftID, versionID]) }
            if records[attempt.draftID] != nil { possiblySent.insert(attempt.draftID) }
        }
    }

    /// Deletes the text and files of a draft that its composer discarded.
    /// - Parameter revision: The text to delete, or `nil` when there were only files. Other text is kept.
    func forget(_ draftID: Draft.ID, revision: Int?) {
        lock.withLock {
            guard records[draftID]?.revision == revision else { return }
            records[draftID] = nil
            files = files.filter { $0.value.draftID != draftID }
        }
    }

    /// Deletes the text of drafts that the person removed from a list. A composer can still have one of them open,
    /// so the files stay until Brev quits.
    func forgetText(_ revisions: [Draft.ID: Int]) {
        lock.withLock {
            for (id, revision) in revisions where records[id]?.revision == revision {
                records[id] = nil
            }
        }
    }

    /// The version to delete from the server when a composer discards its draft.
    ///
    /// Throws `notFound` when another composer has saved the draft since, or when the version belongs to
    /// another draft on this device.
    func versionToDiscard(_ draftID: Draft.ID, confirmedID: String?) throws -> String? {
        try lock.withLock {
            let confirmedID = confirmedID == foreignVersions[draftID] ? nil : confirmedID
            let isConfirmed = if let record = records[draftID] {
                confirmedID == record.text.remoteID || confirmedID == current(record).remoteID
            } else {
                confirmedID == nil || record(for: confirmedID ?? "") == nil
            }
            guard isConfirmed else { throw MailBackendError.notFound(id: draftID) }
            return confirmedID
        }
    }

    // MARK: - What the server has

    /// Applies where the server has some emails now.
    /// - Returns: Whether the drafts in `deviceOnlyDrafts` have changed.
    @discardableResult
    func see(_ places: [String: Place]) -> Bool {
        lock.withLock {
            let before = Set(records.values.filter(isDeviceOnly).map(\.text.id))
            let versions = Set(records.values.compactMap(\.text.remoteID))
            for (draftID, record) in records {
                guard let id = record.text.remoteID, let place = places[id] else { continue }
                switch place {
                case .drafts:
                    records[draftID]?.isTrashed = false
                case .elsewhere:
                    break
                case .gone:
                    if absentVersions[id] != .gone { possiblySent.insert(draftID) }
                    if record.isTrashed { records[draftID] = nil }
                }
            }
            for (id, place) in places where place == .drafts || versions.contains(id) {
                absentVersions[id] = place == .drafts ? nil : place
            }
            return before != Set(records.values.filter(isDeviceOnly).map(\.text.id))
        }
    }

    /// A finished save found that the version it was written from was gone already.
    func earlierVersionWasGone(_ attempt: Attempt) {
        lock.withLock {
            guard let id = attempt.versionID, absentVersions[id] != .gone else { return }
            absentVersions[id] = .gone
            possiblySent.insert(attempt.draftID)
        }
    }

    // MARK: - Signing in again

    /// Uploads files again after a new sign-in, because the server may have dropped a blob that no email uses.
    func forgetUploads() {
        lock.withLock { files = files.mapValues(Self.withoutUpload) }
    }

    /// Takes unsaved text and all files from an account on another server, where its versions mean nothing.
    func takeUnsavedDrafts(from other: JMAPDraftStaging) {
        let (otherRecords, otherFiles, otherSent) = other.lock.withLock { (other.records, other.files, other.possiblySent) }
        lock.withLock {
            possiblySent.formUnion(otherSent)
            for (id, record) in otherRecords {
                foreignVersions[id] = record.text.remoteID
                guard record.isUnsaved, !record.isTrashed else { continue }
                var text = record.text
                text.remoteID = nil
                text.threadID = nil
                lastRevision += 1
                records[id] = Record(text: text, revision: lastRevision, stagedAt: record.stagedAt)
            }
            files.merge(otherFiles.mapValues(Self.withoutUpload)) { own, _ in own }
        }
    }

    // MARK: - Call with `lock` held

    private func record(for id: String) -> Record? {
        if let record = records[id] { return record }
        let sameVersion = records.values.filter { $0.text.remoteID == id }
        return sameVersion.first(where: \.isUnsaved) ?? sameVersion.first
    }

    /// The newest text. It keeps its version only while that is in Drafts, or in Trash together with the text.
    private func current(_ record: Record) -> Draft {
        var text = record.text
        if absentVersions[text.remoteID ?? ""] != nil, !record.isTrashed { text.remoteID = nil }
        return text
    }

    private func isDeviceOnly(_ record: Record) -> Bool {
        record.isUnsaved && !record.isTrashed && current(record).remoteID == nil
    }

    private static func withoutUpload(_ file: File) -> File {
        var file = file
        file.uploadedBlobID = nil
        return file
    }
}

private extension Draft {
    /// Whether the server would store the same message for both. IDs that the server gives, and fields that only
    /// Brev uses, are left out. Swift alone treats different Unicode spellings as equal.
    func hasSameContent(as other: Draft) -> Bool {
        identityID == other.identityID
            && inReplyToMessageID == other.inReplyToMessageID
            && to == other.to && cc == other.cc && bcc == other.bcc
            && attachmentIDs == other.attachmentIDs
            && subject.utf8.elementsEqual(other.subject.utf8)
            && htmlBody.utf8.elementsEqual(other.htmlBody.utf8)
    }
}
