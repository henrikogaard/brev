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
    @Test("a fresh iPad shows the inbox beside the reader and a phone follows its compact route")
    func mobileInitialVisibility() {
        #expect(MailRootSidebarTogglePolicy.initialVisibility(for: .pad) == .doubleColumn)
        #expect(MailRootSidebarTogglePolicy.initialVisibility(for: .phone) == .automatic)
    }

    @Test("an open sidebar lies over the messages in portrait only")
    func sidebarCoversMessages() {
        #expect(MailRootSidebarTogglePolicy.sidebarCoversMessages(in: CGSize(width: 834, height: 1194)))
        #expect(!MailRootSidebarTogglePolicy.sidebarCoversMessages(in: CGSize(width: 1194, height: 834)))
        #expect(!MailRootSidebarTogglePolicy.sidebarCoversMessages(in: .zero), "The window has no size yet")
    }

    #if os(macOS)
    @Test("macOS starts with every column explicitly shown")
    func initialVisibility() {
        #expect(MailRootSidebarTogglePolicy.initialVisibility == .all)
        #expect(!MailRootSidebarTogglePolicy.isSidebarHidden(MailRootSidebarTogglePolicy.initialVisibility, columnCount: 3))
    }
    #endif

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

    @Test("the toggle sits in the leftmost visible column")
    func toggleHost() {
        #expect(MailRootSidebarTogglePolicy.host(for: .all, columnCount: 3, isAssistantSelected: false) == .sidebar)
        #expect(MailRootSidebarTogglePolicy.host(for: .doubleColumn, columnCount: 3, isAssistantSelected: false) == .list)
        #expect(MailRootSidebarTogglePolicy.host(for: .detailOnly, columnCount: 3, isAssistantSelected: false) == .reader)
        #expect(MailRootSidebarTogglePolicy.host(for: .all, columnCount: 2, isAssistantSelected: false) == .sidebar)
        #expect(MailRootSidebarTogglePolicy.host(for: .detailOnly, columnCount: 2, isAssistantSelected: false) == .list)
        #expect(MailRootSidebarTogglePolicy.host(for: .detailOnly, columnCount: 2, isAssistantSelected: true) == .assistant)
    }

    @Test("hidden mailboxes stay hidden, with the list showing, when the window changes layout")
    func layoutChangesKeepTheHiddenState() {
        // Assistant or reader-below (two columns) to the side-by-side mail view.
        #expect(MailRootSidebarTogglePolicy.normalized(.detailOnly, fromColumnCount: 2, toColumnCount: 3) == .doubleColumn)
        #expect(MailRootSidebarTogglePolicy.normalized(.all, fromColumnCount: 2, toColumnCount: 3) == .all)
        // And back.
        #expect(MailRootSidebarTogglePolicy.normalized(.doubleColumn, fromColumnCount: 3, toColumnCount: 2) == .detailOnly)
        #expect(MailRootSidebarTogglePolicy.normalized(.all, fromColumnCount: 3, toColumnCount: 2) == .all)
        #expect(MailRootSidebarTogglePolicy.normalized(.detailOnly, fromColumnCount: 3, toColumnCount: 3) == .detailOnly)
    }
}
