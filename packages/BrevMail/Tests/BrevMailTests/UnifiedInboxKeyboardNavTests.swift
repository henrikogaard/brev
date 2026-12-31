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
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevSettings
import BrevThemes
import Combine
import Foundation
import SwiftUI
import Testing

@Suite("Unified inbox keyboard navigation sequence")
struct UnifiedInboxKeyboardNavTests {
    @Test("expanded thread children splice in after their parent")
    func expandedThreadChildrenInterleave() {
        let source = MailSourceID(accountID: "account", mailboxID: "inbox")
        let solo = Self.item(id: "solo", threadID: "t-solo", sourceID: source)
        let parent = Self.item(id: "parent", threadID: "t-parent", sourceID: source)
        let child = Self.item(id: "child", threadID: "t-parent", sourceID: source)
        let tail = Self.item(id: "tail", threadID: "t-tail", sourceID: source)

        let sequence = UnifiedInboxListView.keyboardNavigableSequence(
            parents: [solo, parent, tail],
            members: { $0 == UnifiedInboxThreadGrouping.key(for: parent) ? [parent, child] : [] },
            expandedThreadKeys: [UnifiedInboxThreadGrouping.key(for: parent)]
        )

        #expect(sequence.map(\.id) == [solo.id, parent.id, child.id, tail.id])
    }

    @Test("collapsed threads contribute only their parent row")
    func collapsedThreadsSkipChildren() {
        let source = MailSourceID(accountID: "account", mailboxID: "inbox")
        let parent = Self.item(id: "parent", threadID: "t-parent", sourceID: source)
        let child = Self.item(id: "child", threadID: "t-parent", sourceID: source)

        let sequence = UnifiedInboxListView.keyboardNavigableSequence(
            parents: [parent],
            members: { $0 == UnifiedInboxThreadGrouping.key(for: parent) ? [parent, child] : [] },
            expandedThreadKeys: []
        )

        #expect(sequence.map(\.id) == [parent.id])
    }

    @Test("the parent row itself is never duplicated by its thread bucket")
    func parentIsNotDuplicatedFromThreadBucket() {
        let source = MailSourceID(accountID: "account", mailboxID: "inbox")
        let parent = Self.item(id: "parent", threadID: "t-parent", sourceID: source)

        let sequence = UnifiedInboxListView.keyboardNavigableSequence(
            parents: [parent],
            members: { $0 == UnifiedInboxThreadGrouping.key(for: parent) ? [parent] : [] },
            expandedThreadKeys: [UnifiedInboxThreadGrouping.key(for: parent)]
        )

        #expect(sequence.map(\.id) == [parent.id])
    }

    @Test("reader J and K use the merged timeline even when two sources share the same message ID")
    @MainActor
    func readerStepsAcrossAccounts() {
        let first = Self.item(id: "42", threadID: "a", sourceID: .init(accountID: "one", mailboxID: "a"))
        let second = Self.item(id: "42", threadID: "b", sourceID: .init(accountID: "two", mailboxID: "b"))
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [first, second], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: []
        )
        let order = snapshot.keyboardOrder(expandedThreadKeys: [])
        let navigation = MailNavigationState()
        navigation.selectUnifiedInbox()
        navigation.selectMessage(first.header, in: first.sourceID, headers: [first.header])
        let subscription = navigation.unifiedReaderStep.sink { forward in
            let row = snapshot.selectedRowID(selectedMessageID: navigation.selectedMessageID,
                                             selectedSourceID: navigation.selectedSourceID, expandedThreadIDs: [])
            if let next = order.adjacent(to: row, forward: forward) {
                navigation.selectMessage(next.header, in: next.sourceID, headers: [next.header])
            }
        }
        defer { subscription.cancel() }
        for (key, current, expected) in [(MailSingleKeyShortcut.next, first, second), (.previous, second, first)] {
            #expect(key.performInReader(navigation: navigation, header: current.header, sourceID: current.sourceID) { _, _ in
                false
            })
            #expect(navigation.selectedSourceID == expected.sourceID)
            #expect(navigation.currentFolderHeaders == [expected.header])
        }
    }

    @Test("10,000 rows use one index for the entire keyboard walk")
    @MainActor
    func largeKeyboardOrder() {
        let source = MailSourceID(accountID: "account", mailboxID: "inbox")
        let rows = (0 ..< 10000).map { Self.item(id: String($0), threadID: String($0), sourceID: source) }
        let presentation = UnifiedInboxPresentationSnapshot(
            visibleItems: rows, pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: []
        )
        let order = presentation.keyboardOrder(expandedThreadKeys: [])
        let start = ContinuousClock.now
        var visited = 0
        var selected: String?
        while let next = presentation.keyboardOrder(expandedThreadKeys: []).adjacent(to: selected, forward: true) {
            selected = presentation.selectedRowID(selectedMessageID: next.header.id, selectedSourceID: next.sourceID,
                                                  expandedThreadIDs: [])
            visited += 1
            if visited > rows.count { break }
        }
        let elapsed = start.duration(to: .now)
        print("Unified keyboard index, \(visited) forward steps in \(elapsed)")
        #expect(visited == 10000)
        #expect(selected == rows.last?.id)
        #expect(order === presentation.keyboardOrder(expandedThreadKeys: []))
        #expect(order.adjacent(to: rows[0].id, forward: false) == nil)
        #expect(order.adjacent(to: nil, forward: false) == rows.last)
    }

    @Test("keyboard order follows actual date, filter and expanded thread visibility")
    @MainActor
    func keyboardVisibility() {
        let source = MailSourceID(accountID: "account", mailboxID: "inbox")
        let pinned = Self.item(id: "pinned", threadID: "other", sourceID: source)
        let parent = Self.item(id: "shown", threadID: "t", sourceID: source)
        let filtered = Self.item(id: "hidden", threadID: "t", sourceID: source)
        let child = Self.item(id: "child", threadID: "t", sourceID: source)
        let key = UnifiedInboxThreadGrouping.key(for: parent)
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [pinned, parent], pinnedMessageIDs: [pinned.pinID], groupByDate: true,
            collapsedDateSectionIDs: ["Pinned"], threadCounts: [key: 2],
            sourceItems: [pinned, parent, child, filtered], eligibleItems: [pinned, parent, child]
        )
        let collapsed = snapshot.keyboardOrder(expandedThreadKeys: [])
        #expect(collapsed.adjacent(to: nil, forward: true) == parent)
        #expect(collapsed.adjacent(to: parent.id, forward: true) == nil)
        let expanded = snapshot.keyboardOrder(expandedThreadKeys: [key])
        #expect(expanded !== collapsed)
        #expect(expanded.adjacent(to: parent.id, forward: true) == child)
        #expect(expanded.adjacent(to: child.id, forward: true) == nil)
        #expect(expanded.item(for: filtered.id) == nil)
        #expect(expanded.item(for: pinned.id) == nil)
        let ungrouped = UnifiedInboxPresentationSnapshot(
            visibleItems: [parent, child], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: []
        )
        #expect(ungrouped.keyboardOrder(expandedThreadKeys: [key]).adjacent(to: child.id, forward: true) == nil)
    }

    private static func item(
        id: String,
        threadID: String,
        sourceID: MailSourceID
    ) -> UnifiedInboxItem {
        UnifiedInboxItem(
            sourceID: sourceID,
            folder: Folder(id: "inbox", name: "Inbox", role: .inbox),
            header: MessageHeader(
                id: id,
                threadID: threadID,
                folderID: "inbox",
                from: Correspondent(name: "Ada", email: "ada@example.org"),
                subject: "Subject",
                snippet: "",
                date: Date(timeIntervalSince1970: 0),
                isRead: false
            ),
            sourceTitle: "Mailbox",
            sourceSubtitle: "mailbox@example.org",
            archiveFolder: nil
        )
    }
}

@Suite("Unified inbox hosted keyboard navigation", .serialized)
@MainActor
struct UnifiedInboxKeyboardNavHostedTests {
    @Test("opening All Inboxes focuses the list and Down arrow selects the first row instead of focusing search")
    func downArrowWithNothingSelectedSelectsFirstRow() async throws {
        let suiteName = "UnifiedInboxKeyboardNavHosted-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let navigation = MailNavigationState()
        let rootView = BrevMailRootView(
            testingBackend: MockBackend(),
            navigation: navigation,
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            onChangeTheme: { _ in }
        )
        .brevTheme(.brevMonoDark)
        .brevPreferenceStore(defaults)

        let host = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        await Self.waitUntil(in: window) {
            navigation.selectedMessageID != nil && Self.firstView(of: NSSearchField.self, in: host.view) != nil
        }

        // Mirror clicking "All Inboxes" in FolderSidebar: select unified inbox and hand focus to the list.
        window.makeKeyAndOrderFront(nil)
        navigation.selectUnifiedInbox()
        navigation.requestMessageListFocus()

        _ = try await MailHostedControl.element(in: window, containing: "Stavanger rollout")
        await Self.waitUntil(in: window, maxSteps: 120) {
            !navigation.hasPendingMessageListFocusRequest
        }
        await Self.settle(in: window, steps: 6)

        let searchField = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        #expect(navigation.isUnifiedInboxSelected)
        #expect(!navigation.hasPendingMessageListFocusRequest)
        #expect(navigation.selectedMessageID == nil)
        #expect(!Self.isSearchFieldFocused(searchField, in: window))

        window.makeKeyAndOrderFront(nil)
        try Self.sendDownArrow(to: window)
        await Self.waitUntil(in: window, maxSteps: 120) {
            navigation.selectedMessageID != nil
        }

        #expect(navigation.isUnifiedInboxSelected)
        #expect(navigation.selectedMessageID != nil)
        #expect(navigation.selectedHeader?.subject.localizedCaseInsensitiveContains("Stavanger") == true)
        #expect(!Self.isSearchFieldFocused(searchField, in: window))
    }

    @Test("an already-handled focus request does not steal focus back from the search field when results return")
    func searchFieldKeepsFocusWhenResultsReturn() async throws {
        let suiteName = "UnifiedInboxKeyboardNavSearch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let navigation = MailNavigationState()
        let rootView = BrevMailRootView(
            testingBackend: MockBackend(),
            navigation: navigation,
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            onChangeTheme: { _ in }
        )
        .brevTheme(.brevMonoDark)
        .brevPreferenceStore(defaults)

        let host = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        await Self.waitUntil(in: window) {
            navigation.selectedMessageID != nil && Self.firstView(of: NSSearchField.self, in: host.view) != nil
        }

        window.makeKeyAndOrderFront(nil)
        navigation.selectUnifiedInbox()
        navigation.requestMessageListFocus()
        _ = try await MailHostedControl.element(in: window, containing: "Stavanger rollout")
        await Self.waitUntil(in: window, maxSteps: 120) {
            !navigation.hasPendingMessageListFocusRequest
        }
        await Self.settle(in: window, steps: 6)

        let searchField = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        window.makeKeyAndOrderFront(nil)
        navigation.requestSearchFocus()
        await Self.waitUntil(in: window, maxSteps: 120) {
            Self.isSearchFieldFocused(searchField, in: window)
        }
        #expect(Self.isSearchFieldFocused(searchField, in: window))

        // Filter to zero results (unmounts the List branch), then clear so rows return.
        searchField.stringValue = "zzzz-no-such-message-9999"
        searchField.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: searchField)
        )
        await Self.waitUntil(in: window, maxSteps: 80) {
            MailHostedControl.find(in: host.view, containing: "Stavanger rollout") == nil
        }

        searchField.stringValue = ""
        searchField.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: searchField)
        )
        _ = try await MailHostedControl.element(in: window, containing: "Stavanger rollout")
        await Self.settle(in: window, steps: 6)

        #expect(Self.isSearchFieldFocused(searchField, in: window))
    }

    private static func isSearchFieldFocused(_ field: NSSearchField, in window: NSWindow) -> Bool {
        if window.firstResponder === field { return true }
        if let editor = field.currentEditor(), window.firstResponder === editor { return true }
        return false
    }

    private static func sendDownArrow(to window: NSWindow) throws {
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: down,
            charactersIgnoringModifiers: down,
            isARepeat: false,
            keyCode: 125
        ))
        window.sendEvent(event)
    }

    private static func waitUntil(
        in window: NSWindow,
        maxSteps: Int = 80,
        condition: () -> Bool
    ) async {
        for _ in 0 ..< maxSteps {
            window.layoutIfNeeded()
            if condition() { return }
            RunLoop.main.run(mode: .default, before: .distantPast)
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func settle(in window: NSWindow, steps: Int) async {
        for _ in 0 ..< steps {
            window.layoutIfNeeded()
            RunLoop.main.run(mode: .default, before: .distantPast)
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func firstView<T: NSView>(of type: T.Type, in root: NSView?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = firstView(of: type, in: subview) { return found }
        }
        return nil
    }
}
#endif
