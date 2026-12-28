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

#if os(macOS)
import AppKit
#endif
@testable import BrevMail
import SwiftUI
import Testing

@Suite("MailContextColumnVisibility")
struct MailContextColumnVisibilityTests {
    @Test("a saved inspector preference follows the selected sender and keeps mailbox chat accessible")
    func visibilityTracksContext() {
        #expect(!MailContextColumnVisibility.isPresented(requested: false, showsChat: false, hasMessage: true))
        #expect(!MailContextColumnVisibility.isPresented(requested: true, showsChat: false, hasMessage: false))
        #expect(MailContextColumnVisibility.isPresented(requested: true, showsChat: false, hasMessage: true))
        #expect(MailContextColumnVisibility.isPresented(requested: true, showsChat: true, hasMessage: false))
    }

    @Test("the inspector only yields space when all three mail columns are visible")
    func narrowLayout() {
        #expect(MailContextColumnVisibility.needsOverlay(columnCount: 3, sidebarHidden: false))
        #expect(!MailContextColumnVisibility.needsOverlay(columnCount: 2, sidebarHidden: false))
        #expect(!MailContextColumnVisibility.needsOverlay(columnCount: 3, sidebarHidden: true))
        for width: CGFloat in [1000, 1024] {
            #expect(MailContextColumnVisibility.isNarrow(width: width))
        }
        for width: CGFloat in [1100, 1200, 1280, 1440] {
            #expect(!MailContextColumnVisibility.isNarrow(width: width))
        }
    }

    @Test("mail context width on macOS matches inspector budgets")
    func mailContextWidthOnMacOS() {
        let width = MailPaneColumnWidthPolicy.mailContext(platform: MailPanePlatform.macOS)
        #expect(width?.minimum == 240)
        #expect(width?.ideal == 300)
        #expect(width?.maximum == 420)
    }

    @Test("mail context width is nil on iPhone")
    func mailContextWidthNilOnIPhone() {
        #expect(MailPaneColumnWidthPolicy.mailContext(platform: MailPanePlatform.iPhone) == nil)
    }

    @Test("mail context width is nil on iPad")
    func mailContextWidthNilOnIPad() {
        #expect(MailPaneColumnWidthPolicy.mailContext(platform: MailPanePlatform.iPad) == nil)
    }

    @Test("keyboard shortcut chord is command-option-i")
    func keyboardShortcutChord() {
        #expect(MailContextColumnVisibility.keyboardShortcutKey == "i")
        #expect(MailContextColumnVisibility.keyboardShortcutModifiers == EventModifiers.command.union(.option))
    }

    @Test("AI Sidebar command label reflects inspector visibility")
    func aiSidebarCommandLabelReflectsInspectorVisibility() {
        let hidden = MailContextColumnAction(isPresented: false) {}
        let shown = MailContextColumnAction(isPresented: true) {}

        #expect(hidden.label == MailContextColumnVisibility.toolbarLabel)
        #expect(hidden.label == "AI Sidebar")
        #expect(shown.label == "Hide AI Sidebar")
        // The column prints `toolbarLabel` at its own top, so the idle panel
        // below it has to name the missing state instead of repeating it.
        #expect(MailContextColumnVisibility.idleTitle == "No message selected")
        #expect(MailContextColumnVisibility.idleTitle != MailContextColumnVisibility.toolbarLabel)
        #expect(MailContextColumnVisibility.toolbarSymbolName == "sidebar.right")
    }

    #if os(macOS)
    @Test("the AI Sidebar opens on the sender, with Mailbox chat as the second tab (#405)")
    func aiSidebarTabs() {
        #expect(MailContextColumnTab.allCases == [.sender, .chat])
        #expect(MailContextColumnTab(rawValue: "chat") == .chat)
    }

    @Test("VoiceOver can tell what is in the AI Sidebar apart")
    @MainActor
    func partsKeepTheirNames() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let column = MailContextColumn(onOpenSettings: {}, tabSelection: .constant(.chat))
        window.contentView = NSHostingView(rootView: column.brevTheme(.brevPaper))
        _ = try await MailHostedControl.element(in: window, containing: "Set Up Provider", role: .button)
    }
    #endif

    @MainActor
    @Test("mail context command toggle respects availability")
    func mailContextCommandToggleRespectsAvailability() {
        var invocations = 0
        let available = MailContextColumnAction(isAvailable: true) {
            invocations += 1
        }
        let blocked = MailContextColumnAction(isAvailable: false) {
            invocations += 1
        }

        available.toggle()
        blocked.toggle()

        #expect(invocations == 1)
    }
}
