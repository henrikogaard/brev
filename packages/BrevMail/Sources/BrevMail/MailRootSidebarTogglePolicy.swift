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

import SwiftUI

/// Brev's own mailbox-sidebar toggle in the macOS 26 toolbar (#405).
///
/// SwiftUI's built-in toggle is a system toolbar item, and macOS 26 draws it in
/// a Liquid Glass circle that the rest of Brev's flat toolbar no longer has.
/// Brev removes that item and shows this one instead: in the sidebar's toolbar
/// section while the mailboxes are visible, and at the leading edge of the next
/// column while they are hidden, as the system item does.
enum MailRootSidebarTogglePolicy {
    /// The SF Symbol the system toggle uses.
    static let symbolName = "sidebar.left"

    /// How many columns the mail window's split view has: the reader below the
    /// list and the Assistant both leave two.
    static func columnCount(isAssistantSelected: Bool, readingPane: MailRootReadingPanePresentation) -> Int {
        isAssistantSelected || readingPane == .bottomStack ? 2 : 3
    }

    /// Where the split view starts. macOS uses `.all` rather than `.automatic`
    /// because SwiftUI stores `.automatic` as a flagged `.doubleColumn` and its
    /// `==` ignores the flag, so `.automatic == .doubleColumn` and the toggle
    /// could not tell "showing everything" from "mailboxes hidden". On macOS
    /// `.automatic` shows every column anyway; iOS keeps it for compact widths.
    static var initialVisibility: NavigationSplitViewVisibility {
        #if os(macOS)
        .all
        #else
        .automatic
        #endif
    }

    /// Whether `visibility` hides the mailbox sidebar. Expects an explicit
    /// value (see `initialVisibility`).
    static func isSidebarHidden(_ visibility: NavigationSplitViewVisibility, columnCount: Int) -> Bool {
        if visibility == .detailOnly {
            return true
        }
        // With three columns, double-column means list and reader.
        return visibility == .doubleColumn && columnCount == 3
    }

    /// The visibility after one press: hide only the mailboxes, or bring every
    /// column back.
    static func toggled(_ visibility: NavigationSplitViewVisibility, columnCount: Int) -> NavigationSplitViewVisibility {
        if isSidebarHidden(visibility, columnCount: columnCount) {
            return .all
        }
        return columnCount == 3 ? .doubleColumn : .detailOnly
    }

    /// The button's label and tooltip.
    static func title(isSidebarHidden: Bool) -> String {
        isSidebarHidden
            ? String(localized: "Show Sidebar", bundle: .module)
            : String(localized: "Hide Sidebar", bundle: .module)
    }
}
