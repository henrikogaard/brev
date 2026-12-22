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

/// The drafts that are open in a composer, in any window. Their latest edits
/// may not be saved yet, so nothing else may write to them or delete them.
///
/// A composer registers when it appears and leaves once it is gone and its last
/// save finished. It is held weakly, so a window or scene that iOS discards
/// without telling its views leaves too.
@MainActor
final class ComposeOpenDrafts {
    static let shared = ComposeOpenDrafts()

    private struct Entry {
        weak var composer: AnyObject?
        let draftID: Draft.ID
    }

    private var entries: [Entry] = []

    /// Registers the draft `composer` now holds, in place of an earlier one.
    func open(_ draftID: Draft.ID, in composer: AnyObject) {
        close(composer)
        entries.append(Entry(composer: composer, draftID: draftID))
    }

    /// Call when `composer` can no longer write to its draft.
    func close(_ composer: AnyObject) {
        entries.removeAll { $0.composer == nil || $0.composer === composer }
    }

    /// Whether a composer in any window holds this draft.
    func contains(_ draftID: Draft.ID) -> Bool {
        entries.contains { $0.draftID == draftID && $0.composer != nil }
    }
}
