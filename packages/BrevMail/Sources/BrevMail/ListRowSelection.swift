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
import Observation
import SwiftUI

/// One list row's selected state, observed only by that row.
@Observable
@MainActor
final class ListRowSelectionFlag {
    fileprivate(set) var isSelected: Bool

    init(isSelected: Bool) {
        self.isSelected = isSelected
    }
}

/// A list's selection, split into one observable flag per row (#269).
///
/// A list body that reads the selected message re-runs on every selection
/// step, which re-diffs every row and reconfigures every visible table cell.
/// Rows read their own flag instead, and a step changes only two flags.
@MainActor
final class ListRowSelection<ID: Hashable> {
    private var flags: [ID: ListRowSelectionFlag] = [:]
    private(set) var selectedID: ID?

    var flagCount: Int { flags.count }

    /// Returns the row's flag, creating it with the current selection.
    ///
    /// Creating a flag publishes nothing, so a list body may call this.
    func flag(for id: ID) -> ListRowSelectionFlag {
        if let flag = flags[id] { return flag }
        let flag = ListRowSelectionFlag(isSelected: id == selectedID)
        flags[id] = flag
        return flag
    }

    /// Moves the selection to `id`, changing only the old and the new row's flag.
    func select(_ id: ID?) {
        guard id != selectedID else { return }
        if let selectedID { flags[selectedID]?.isSelected = false }
        selectedID = id
        if let id { flags[id]?.isSelected = true }
    }

    /// Drops the flags of rows that are no longer listed. The selected row's
    /// flag stays, so a row that comes back still shows the selection.
    func prune(keeping ids: Set<ID>) {
        flags = flags.filter { ids.contains($0.key) || $0.key == selectedID }
    }
}

/// Renders one list row from its own selection flag.
///
/// The row builder runs in this view's body, so the flag read invalidates only
/// this row. When the list itself re-renders, the row is rebuilt as before.
struct ListRowSelectionReader<Content: View>: View {
    let flag: ListRowSelectionFlag
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(flag.isSelected)
    }
}

/// Keeps a list's row flags in step with the navigation selection (#269).
///
/// It reads the selection in its own body, so a selection step re-runs this
/// modifier and the rows whose flags change, not the list it is applied to.
struct ListRowSelectionTracking<ID: Hashable>: ViewModifier {
    /// The selected message and the row that shows it.
    struct Selection: Equatable {
        let messageID: MessageHeader.ID?
        let rowID: ID?
    }

    let navigation: MailNavigationState
    let selection: ListRowSelection<ID>
    /// Maps the selected message to its visible row, such as a collapsed thread's parent.
    let resolveRowID: (MessageHeader.ID?, MailSourceID?) -> ID?
    /// Runs after the flags move, with the previous and the new selection.
    let onChange: (_ old: Selection, _ new: Selection) -> Void

    func body(content: Content) -> some View {
        let messageID = navigation.selectedMessageID
        let current = Selection(messageID: messageID, rowID: resolveRowID(messageID, navigation.selectedSourceID))
        content.onChange(of: current, initial: true) { old, new in
            selection.select(new.rowID)
            if old != new {
                onChange(old, new)
            }
        }
    }
}
