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
import SwiftUI
#endif
@testable import BrevMail
import Testing

/// Pins the help-window shortcut inventory against the real command
/// registrations in `MailCommands`, `BrevMailCommands` (macOS),
/// `MailUndoCommands`, and the compose window. If a registration changes, the
/// matching expectation here must change with it — the help panel is otherwise
/// invisible drift.
@Suite("MailKeyboardShortcutInventory")
struct MailKeyboardShortcutInventoryTests {
    @Test("every section has a title and at least one fully-formed entry")
    func sectionsAreWellFormed() {
        let sections = MailKeyboardShortcutInventory.sections

        #expect(!sections.isEmpty)
        for section in sections {
            #expect(!section.title.isEmpty)
            #expect(!section.entries.isEmpty, "section \(section.title) is empty")
            for entry in section.entries {
                #expect(!entry.action.isEmpty)
                #expect(!entry.shortcut.isEmpty, "\(entry.action) has no shortcut")
            }
        }
    }

    @Test("no action is listed twice across the inventory")
    func actionsAreUnique() {
        let actions = MailKeyboardShortcutInventory.sections
            .flatMap(\.entries)
            .map(\.action)

        #expect(Set(actions).count == actions.count)
    }

    @Test("registered shortcuts are listed with their real bindings")
    func inventoryMatchesRegistrations() {
        let entries = MailKeyboardShortcutInventory.sections.flatMap(\.entries)

        func entry(_ action: String) -> MailKeyboardShortcut? {
            entries.first { $0.action == action }
        }

        // MailCommands (both platforms).
        #expect(entry("New Message")?.shortcut == "⌘N")
        #expect(entry("Reply")?.shortcut == "⌘R")
        #expect(entry("Reply All")?.shortcut == "⌘⇧R")
        #expect(entry("Forward")?.shortcut == "⌘⇧F")
        #expect(entry("Forward")?.alternates == "⌘F")
        #expect(entry("Archive")?.shortcut == "⌘E")
        #expect(entry("Delete")?.shortcut == "⌘⌫")
        #expect(entry("Toggle Read / Unread")?.shortcut == "⌘⇧U")
        #expect(entry("Toggle Read / Unread")?.alternates == "⌘U")
        #expect(entry("Flag / Unflag")?.shortcut == "⌘⇧L")
        #expect(entry("Flag / Unflag")?.alternates == "⌘S")
        #expect(entry("Report Spam")?.shortcut == "⌘⇧J")
        #expect(entry("Previous Message")?.shortcut == "⌘↑")
        #expect(entry("Previous Message")?.alternates == "⌘[")
        #expect(entry("Next Message")?.shortcut == "⌘↓")
        #expect(entry("Next Message")?.alternates == "⌘]")
        #expect(entry("Focus Search")?.shortcut == "⌘/")
        #expect(entry("Get New Mail")?.shortcut == "⌘⌥R")
        #expect(entry("Message Viewer")?.shortcut == "⌘0")

        // iPad preserves native text Undo/Redo and gives mail Undo a distinct chord.
        #if os(macOS)
        #expect(entry("Undo Mail Action")?.shortcut == "⌘Z")
        #else
        #expect(entry("Undo Mail Action")?.shortcut == "⌘⌥Z")
        #endif
        #expect(entry("Undo Mail Action")?.isMacOSOnly == false)

        // Compose window.
        #expect(entry("Send")?.shortcut == "⌘↵")
        #if os(macOS)
        #expect(entry("Cancel / Close Compose")?.shortcut == "⌘W")
        #else
        #expect(entry("Cancel / Close Compose")?.shortcut == "Escape")
        #endif
    }

    #if os(macOS)
    /// Every item with a shortcut in the menu AppKit gets from SwiftUI, submenus included.
    @available(macOS 14.4, *)
    @MainActor
    private func shortcuts(in content: some View) -> [(title: String, keys: Set<Character>)] {
        func shortcuts(in menu: NSMenu) -> [(title: String, keys: Set<Character>)] {
            menu.update()
            return menu.items.flatMap { item -> [(title: String, keys: Set<Character>)] in
                if let submenu = item.submenu { return shortcuts(in: submenu) }
                guard let character = item.keyEquivalent.first else { return [] }
                let names: [Character: Character] = ["\u{F700}": "↑", "\u{F701}": "↓", "\u{8}": "⌫", "\u{7F}": "⌫"]
                var keys: Set<Character> = [names[character] ?? Character(character.uppercased())]
                let modifiers: [(NSEvent.ModifierFlags, Character)] = [
                    (.command, "⌘"), (.shift, "⇧"), (.option, "⌥"), (.control, "⌃"),
                ]
                for (flag, name) in modifiers where item.keyEquivalentModifierMask.contains(flag) {
                    keys.insert(name)
                }
                return [(item.title, keys)]
            }
        }
        return shortcuts(in: NSHostingMenu(rootView: content))
    }

    /// The menu is the real one without a selected message. It has no Report Junk then, and the items that the
    /// app target, the Undo menu, the compose window and the message list add are not in it.
    @available(macOS 14.4, *)
    @Test("the menu and the list have the same shortcuts for the same actions")
    @MainActor
    func menuMatchesInventory() throws {
        let commands = MailCommands()
        let menu = shortcuts(in: commands.newItemItems) + shortcuts(in: commands.printItems)
            + shortcuts(in: commands.pasteboardItems) + shortcuts(in: commands.messageMenuItems)
            + shortcuts(in: commands.viewMenuItems)
        let sections = MailKeyboardShortcutInventory.sections
        let listed = sections.flatMap(\.entries).flatMap { entry in
            [entry.shortcut, entry.alternates].compactMap { $0 }.map { (action: entry.action, keys: Set($0)) }
        }
        let titles = ["Mark as Read": "Toggle Read / Unread", "Mark as Unread": "Toggle Read / Unread", "Flag": "Flag / Unflag"]
        for item in menu {
            let action = titles[item.title] ?? item.title
            #expect(
                listed.contains { $0.action == action && $0.keys == item.keys },
                "\(item.title) \(String(item.keys.sorted())) is not in the list"
            )
        }

        let elsewhere: Set = [
            "Send", "Cancel / Close Compose", "Report Spam", "Undo Mail Action", "Redo",
            "Search Mail", "Command Palette…", "Import Mail…", "Export Mail…", "Settings", "Message Viewer",
        ]
        let messageList = try #require(sections.first { $0.title == "Message List" }).entries.map(\.action)
        for entry in listed where !elsewhere.contains(entry.action) {
            guard entry.action == "Select All Messages" || !messageList.contains(entry.action) else { continue }
            #expect(menu.contains { $0.keys == entry.keys }, "\(entry.action) is not in the menu")
        }
        #expect(menu.count == Set(menu.map { String($0.keys.sorted()) }).count, "SwiftUI drops a shortcut used twice.")
    }
    #endif

    @Test("message-list keys are listed as macOS-only bare keys")
    func messageListKeysAreListed() {
        let entries = MailKeyboardShortcutInventory.sections.flatMap(\.entries)

        func entry(_ action: String) -> MailKeyboardShortcut? {
            entries.first { $0.action == action }
        }

        #if os(macOS)
        let expectedPlatformEntry: Bool? = true
        #else
        let expectedPlatformEntry: Bool? = nil
        #endif
        let expectations: [(String, String)] = [
            ("Delete Selected Messages", "⌫"),
            ("Select All Messages", "⌘A"),
            ("Extend Selection Up", "⇧↑"),
            ("Extend Selection Down", "⇧↓"),
            ("Clear Selection", "Escape"),
            ("Expand Conversation", "→"),
            ("Collapse Conversation or Go to First Message", "←"),
            ("First Message", "Home"),
            ("Last Message", "End"),
            ("Up One Page", "Page Up"),
            ("Down One Page", "Page Down"),
        ]
        for (action, shortcut) in expectations {
            #expect(entry(action)?.shortcut == shortcut)
            #expect(entry(action)?.isMacOSOnly == expectedPlatformEntry)
        }
    }

    @Test("macOS-only entries match registrations gated behind macOS commands")
    func macOSOnlyEntriesMatchGatedRegistrations() {
        let entries = MailKeyboardShortcutInventory.sections.flatMap(\.entries)

        func isMacOSOnly(_ action: String) -> Bool? {
            entries.first { $0.action == action }?.isMacOSOnly
        }

        // Registered only in BrevMailCommands (macOS app target) or behind
        // `#if os(macOS)` in MailCommands.
        #if os(macOS)
        let expectedPlatformEntry: Bool? = true
        #else
        let expectedPlatformEntry: Bool? = nil
        #endif
        #expect(isMacOSOnly("Search Mail") == expectedPlatformEntry)
        #expect(isMacOSOnly("Command Palette…") == expectedPlatformEntry)
        #expect(isMacOSOnly("Print…") == expectedPlatformEntry)
        #expect(isMacOSOnly("Export as PDF…") == expectedPlatformEntry)
        #expect(isMacOSOnly("Import Mail…") == expectedPlatformEntry)
        #expect(isMacOSOnly("Export Mail…") == expectedPlatformEntry)
        #expect(isMacOSOnly("AI Sidebar") == expectedPlatformEntry)
        #expect(isMacOSOnly("Redo") == false)

        // Settings (⌘,) is registered by the macOS app only.
        #expect(isMacOSOnly("Settings") == expectedPlatformEntry)
        #expect(isMacOSOnly("Message Viewer") == expectedPlatformEntry)
    }
}
