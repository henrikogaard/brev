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

/// Why a draft was not opened: another composer has it.
struct ComposeDraftInUseError: LocalizedError, Equatable {
    /// The other window is closed already, but its last save or send still runs.
    let isFinishing: Bool

    var errorDescription: String? {
        isFinishing
            ? String(localized: "Brev is still saving or sending this draft. Try again in a moment.", bundle: .module)
            : String(localized: "This draft is already open in another window.", bundle: .module)
    }
}

/// What the list of open drafts asks a composer.
protocol ComposeDraftHolder: AnyObject {
    /// The composer's window is closed. Its last save or send may still run.
    var isEditorGone: Bool { get }
    /// Shows the composer's window, where the platform makes that simple.
    @MainActor
    func bringForward()
}

/// The drafts that are open in a composer, in any window. A draft is open in
/// one composer at a time, so two windows never write over each other.
///
/// A composer registers when it appears and leaves when it can no longer write
/// to its draft. It is held weakly, so a window or scene that the system
/// discards without telling its views leaves too.
@MainActor
final class ComposeOpenDrafts {
    static let shared = ComposeOpenDrafts()

    /// A draft's ID on the server. A draft that exists only there gets a new
    /// local ID each time it is opened, so this is what two windows share.
    struct ServerID: Hashable {
        let sourceID: MailSourceID
        let remoteID: Draft.ID
    }

    private struct Entry {
        weak var composer: AnyObject?
        let draftID: Draft.ID
        /// Every ID the server gave the draft since it was opened. A list that
        /// was not refreshed yet can still show an earlier one.
        var serverIDs: Set<ServerID>
    }

    private var entries: [Entry] = []

    /// Registers the draft `composer` now holds, in place of an earlier one.
    func open(_ draftID: Draft.ID, serverID: ServerID? = nil, in composer: AnyObject) {
        close(composer)
        entries.append(Entry(composer: composer, draftID: draftID, serverIDs: Set([serverID].compactMap(\.self))))
    }

    /// Like `open`, but throws and registers nothing while another composer has the draft.
    func claim(_ draftID: Draft.ID, serverID: ServerID?, for composer: AnyObject) throws {
        if let holder = holder(of: draftID, serverID: serverID, besides: composer) {
            throw ComposeDraftInUseError(isFinishing: holder.isFinishing)
        }
        open(draftID, serverID: serverID, in: composer)
    }

    /// For a window that was asked to open a draft. When a composer has the
    /// draft, its window comes forward and the returned error says so.
    func showHolder(of draftID: Draft.ID, serverID: ServerID?) -> ComposeDraftInUseError? {
        guard let holder = holder(of: draftID, serverID: serverID) else { return nil }
        if !holder.isFinishing { (holder.composer as? any ComposeDraftHolder)?.bringForward() }
        return ComposeDraftInUseError(isFinishing: holder.isFinishing)
    }

    /// A save gave the draft in `composer` this ID.
    func didSave(as serverID: ServerID?, in composer: AnyObject) {
        guard let serverID, let index = entries.firstIndex(where: { $0.composer === composer }) else { return }
        entries[index].serverIDs.insert(serverID)
    }

    /// Call when `composer` can no longer write to its draft.
    func close(_ composer: AnyObject) {
        entries.removeAll { $0.composer == nil || $0.composer === composer }
    }

    /// Whether a composer in any window holds this draft.
    func contains(_ draftID: Draft.ID) -> Bool {
        holder(of: draftID, serverID: nil) != nil
    }

    private func holder(
        of draftID: Draft.ID, serverID: ServerID?, besides composer: AnyObject? = nil
    ) -> (composer: AnyObject, isFinishing: Bool)? {
        for entry in entries where entry.draftID == draftID || serverID.map(entry.serverIDs.contains) == true {
            guard let holder = entry.composer, holder !== composer else { continue }
            return (holder, (holder as? any ComposeDraftHolder)?.isEditorGone == true)
        }
        return nil
    }
}
