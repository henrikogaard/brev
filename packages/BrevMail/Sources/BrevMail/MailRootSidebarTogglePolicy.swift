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

    /// Use an explicit desktop state so the sidebar toggle does not depend
    /// on how a particular SwiftUI version compares automatic visibility.
    static let initialVisibility = NavigationSplitViewVisibility.all

    /// A fresh iPad window should show the inbox beside the empty reader.
    /// Compact phones and the Duo use their existing system or hinge route.
    static func initialVisibility(for idiom: MailWindowIdiom) -> NavigationSplitViewVisibility {
        idiom == .pad ? .doubleColumn : .automatic
    }

    /// Whether an open sidebar lies over the messages instead of beside them. A
    /// balanced iPad split view has room for all three columns only in landscape.
    static func sidebarCoversMessages(in containerSize: CGSize) -> Bool {
        containerSize.width > 0 && containerSize.width < containerSize.height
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

    /// Which column's toolbar shows the toggle: the leftmost one on screen.
    static func host(
        for visibility: NavigationSplitViewVisibility,
        columnCount: Int,
        isAssistantSelected: Bool
    ) -> MailRootSidebarToggleHost {
        guard isSidebarHidden(visibility, columnCount: columnCount) else { return .sidebar }
        if columnCount == 3 {
            return visibility == .detailOnly ? .reader : .list
        }
        // Two columns: the Assistant, or the list with the reader below it.
        return isAssistantSelected ? .assistant : .list
    }

    /// Carries "mailboxes hidden" across a change between the two- and
    /// three-column layouts. Detail-only in two columns would otherwise
    /// become reader-only in three, and double-column in three would show
    /// the mailboxes again in two.
    static func normalized(
        _ visibility: NavigationSplitViewVisibility,
        fromColumnCount oldCount: Int,
        toColumnCount newCount: Int
    ) -> NavigationSplitViewVisibility {
        if oldCount == 2, newCount == 3, visibility == .detailOnly {
            return .doubleColumn
        }
        if oldCount == 3, newCount == 2, visibility == .doubleColumn {
            return .detailOnly
        }
        return visibility
    }

    /// The button's label and tooltip.
    static func title(isSidebarHidden: Bool) -> String {
        isSidebarHidden
            ? String(localized: "Show Sidebar", bundle: .module)
            : String(localized: "Hide Sidebar", bundle: .module)
    }
}

/// The column whose toolbar section holds the mailbox-sidebar toggle.
enum MailRootSidebarToggleHost: Equatable, Sendable {
    case sidebar
    case list
    case reader
    case assistant
}
