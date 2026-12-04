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

@testable import BrevMail
import SwiftUI
import Testing

@Suite("Mail window sidebar toggle (#405)")
struct MailRootSidebarTogglePolicyTests {
    @Test("macOS starts with every column explicitly shown, since SwiftUI equates automatic with double-column")
    func initialVisibility() {
        // The reason for the explicit start: SwiftUI's own equality.
        #expect(NavigationSplitViewVisibility.automatic == .doubleColumn)
        #if os(macOS)
        #expect(MailRootSidebarTogglePolicy.initialVisibility == .all)
        #expect(!MailRootSidebarTogglePolicy.isSidebarHidden(MailRootSidebarTogglePolicy.initialVisibility, columnCount: 3))
        #endif
    }

    @Test("in the three-column window only detail-only and double-column hide the mailboxes")
    func threeColumnHiddenStates() {
        #expect(!MailRootSidebarTogglePolicy.isSidebarHidden(.all, columnCount: 3))
        #expect(MailRootSidebarTogglePolicy.isSidebarHidden(.doubleColumn, columnCount: 3))
        #expect(MailRootSidebarTogglePolicy.isSidebarHidden(.detailOnly, columnCount: 3))
    }

    @Test("in the two-column window double-column still shows the mailboxes")
    func twoColumnHiddenStates() {
        #expect(!MailRootSidebarTogglePolicy.isSidebarHidden(.all, columnCount: 2))
        #expect(!MailRootSidebarTogglePolicy.isSidebarHidden(.doubleColumn, columnCount: 2))
        #expect(MailRootSidebarTogglePolicy.isSidebarHidden(.detailOnly, columnCount: 2))
    }

    @Test("toggling hides the mailboxes and keeps the list, then brings every column back")
    func toggling() {
        #expect(MailRootSidebarTogglePolicy.toggled(.all, columnCount: 3) == .doubleColumn)
        #expect(MailRootSidebarTogglePolicy.toggled(.doubleColumn, columnCount: 3) == .all)
        #expect(MailRootSidebarTogglePolicy.toggled(.all, columnCount: 2) == .detailOnly)
        #expect(MailRootSidebarTogglePolicy.toggled(.detailOnly, columnCount: 2) == .all)
    }

    @Test("the reading pane below the list and the Assistant use two columns")
    func columnCounts() {
        #expect(MailRootSidebarTogglePolicy.columnCount(isAssistantSelected: false, readingPane: .splitDetailColumn) == 3)
        #expect(MailRootSidebarTogglePolicy.columnCount(isAssistantSelected: false, readingPane: .bottomStack) == 2)
        #expect(MailRootSidebarTogglePolicy.columnCount(isAssistantSelected: true, readingPane: .splitDetailColumn) == 2)
    }
}
