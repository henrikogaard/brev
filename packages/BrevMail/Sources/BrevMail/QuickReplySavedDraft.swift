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

/// The account and mailbox that keep a quick reply's draft. Closures, so tests
/// can make one step fail.
struct QuickReplyDraftStore {
    /// The account's current copy of a draft, or `nil` when it has none.
    var storedDraft: @MainActor (Draft.ID) async throws -> Draft?
    /// Writes a draft and returns it as saved.
    var save: @MainActor (Draft) async throws -> Draft
    /// Deletes a draft, its server copy included.
    var discard: @MainActor (Draft) async throws -> Void
    /// Whether the Outbox holds a send of a draft. Changing or deleting that
    /// draft would stop the message the user already sent.
    var isWaitingToSend: @MainActor (Draft.ID) async -> Bool
    /// Whether a composer in any window holds a draft, see `ComposeOpenDrafts`.
    var isOpenInComposer: @MainActor (Draft.ID) -> Bool = { ComposeOpenDrafts.shared.contains($0) }

    init(backend: any MailBackend, sourceID: MailSourceID?) {
        storedDraft = { id in
            guard let sourceID else { return try await backend.draft(for: id) }
            return try await backend.draft(for: id, sourceID: sourceID)
        }
        save = { draft in
            guard let sourceID else { return try await backend.save(draft: draft) }
            return try await backend.save(draft: draft, sourceID: sourceID)
        }
        discard = { draft in
            try await backend.discard(draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: sourceID)
        }
        isWaitingToSend = { id in
            let scheduled = backend.extensionService(ScheduledSendManaging.self)?.pendingScheduledSends() ?? []
            if scheduled.contains(where: { $0.draftID == id }) { return true }
            let queued = await backend.extensionService(OutboxManaging.self)?.pendingMutations() ?? []
            return queued.contains { mutation in
                switch mutation.kind {
                case .send(draft: let draft): draft.id == id
                case .sendStagedDraft(let draftID): draftID == id
                default: false
                }
            }
        }
    }
}

/// The draft one quick reply keeps in Drafts. The user can open that draft from
/// Drafts and edit, send or delete it, here or in another window. So the reply
/// writes to the draft again, or deletes it, only while it is still the reply's
/// alone: `unchangedCopy` decides that for every operation. Gmail and Microsoft
/// Graph keep the remote ID across saves, so it compares the content.
@MainActor
final class QuickReplySavedDraft {
    private struct Version {
        let draft: Draft
        let text: String
    }

    private(set) var id: Draft.ID
    /// The text the draft holds or gets from a save under way; `nil` when its
    /// last save failed.
    var text: String?
    private var saved: Version?
    /// What a failed save tried to write. The account may keep it on this device.
    private var attempted: Version?

    init(id: Draft.ID, text: String? = nil) {
        self.id = id
        self.text = text
    }

    /// The account's copy and its reply text, or `nil` when the draft no longer
    /// holds what the reply wrote, waits to be sent or is open in a composer.
    /// Throws when the account cannot tell.
    func unchangedCopy(in store: QuickReplyDraftStore) async throws -> (draft: Draft, text: String)? {
        let written = [saved, attempted].compactMap(\.self)
        guard !written.isEmpty, await !store.isWaitingToSend(id), let stored = try await store.storedDraft(id),
              // Last, because a composer can open the draft while the account answers.
              !store.isOpenInComposer(id) else { return nil }
        return written.first { $0.draft.hasSameContent(as: stored) }.map { (stored, $0.text) }
    }

    /// The identity to save the reply under: this draft while it is unchanged,
    /// otherwise a new one, so the user's own edits stay as they are.
    func identityForSave(
        in store: QuickReplyDraftStore,
        newDraftID: @MainActor () -> Draft.ID
    ) async -> (id: Draft.ID, remoteID: String?) {
        guard saved != nil || attempted != nil else { return (id, nil) }
        if let copy = try? await unchangedCopy(in: store) { return (id, copy.draft.remoteID) }
        id = newDraftID()
        saved = nil
        attempted = nil
        return (id, nil)
    }

    /// Writes `draft`, which holds `text`, and remembers what was written. When
    /// the server no longer has the draft, for example because it was deleted in
    /// another mail client, the text is written once more as a new one there.
    /// - Parameters:
    ///   - newDraftID: Makes the ID for that new draft.
    ///   - renamed: The same reply under another draft ID, without a server copy.
    func save(
        _ draft: Draft, text: String, in store: QuickReplyDraftStore,
        newDraftID: @MainActor () -> Draft.ID, renamed: @MainActor (Draft.ID) throws -> Draft
    ) async throws -> Draft {
        do {
            return try await write(draft, text: text, in: store)
        } catch MailBackendError.notFound where draft.remoteID != nil {
            var retry = draft
            if let copy = try? await unchangedCopy(in: store), copy.draft.remoteID == nil {
                // The account let go of the server copy and kept the text on this
                // device. A new ID would list the reply twice.
                retry.remoteID = nil
            } else {
                id = newDraftID()
                retry = try renamed(id)
            }
            saved = nil
            return try await write(retry, text: text, in: store)
        }
    }

    private func write(_ draft: Draft, text: String, in store: QuickReplyDraftStore) async throws -> Draft {
        attempted = Version(draft: draft, text: text)
        do {
            let written = try await store.save(draft)
            saved = Version(draft: written, text: text)
            attempted = nil
            self.text = text
            return written
        } catch {
            self.text = nil
            throw error
        }
    }
}

extension Draft {
    /// Whether both hold the same message. The remote ID is left out: some
    /// servers replace it on every save.
    func hasSameContent(as stored: Draft) -> Bool {
        var written = self
        written.remoteID = stored.remoteID
        // Swift equality alone accepts distinct Unicode spellings.
        return written == stored && written.subject.utf16.elementsEqual(stored.subject.utf16)
            && written.htmlBody.utf16.elementsEqual(stored.htmlBody.utf16)
    }
}
