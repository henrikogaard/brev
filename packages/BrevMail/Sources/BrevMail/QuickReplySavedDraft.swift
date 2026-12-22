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
    /// The draft open in the full composer. Its latest edits may not be saved
    /// yet, so the quick reply must not write to that draft.
    var openDraftID: Draft.ID?

    init(backend: any MailBackend, sourceID: MailSourceID?, openDraftID: Draft.ID? = nil) {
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
        self.openDraftID = openDraftID
    }
}

/// The draft one quick reply keeps in Drafts. The user can open that draft from
/// Drafts and edit, send or delete it. Gmail and Microsoft Graph keep its remote
/// ID across saves, so the reply compares the content before it writes to the
/// draft again or deletes it.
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
    /// holds what the reply wrote. Throws when the account cannot tell.
    func unchangedCopy(in store: QuickReplyDraftStore) async throws -> (draft: Draft, text: String)? {
        let written = [saved, attempted].compactMap(\.self)
        guard !written.isEmpty, store.openDraftID != id, let stored = try await store.storedDraft(id) else { return nil }
        return written.first { Self.hasSameContent($0.draft, stored) }.map { (stored, $0.text) }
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

    /// Writes `draft`, which holds `text`, and remembers what was written.
    func save(_ draft: Draft, text: String, in store: QuickReplyDraftStore) async throws -> Draft {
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

    /// The remote ID is left out: some servers replace it on every save.
    private static func hasSameContent(_ written: Draft, _ stored: Draft) -> Bool {
        var written = written
        written.remoteID = stored.remoteID
        // Swift equality alone accepts distinct Unicode spellings.
        return written == stored && written.subject.utf16.elementsEqual(stored.subject.utf16)
            && written.htmlBody.utf16.elementsEqual(stored.htmlBody.utf16)
    }
}
