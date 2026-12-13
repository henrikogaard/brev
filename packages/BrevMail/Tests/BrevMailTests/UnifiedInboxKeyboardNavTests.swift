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
import BrevBackend
@testable import BrevMail
import Combine
import Foundation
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
            itemsByThreadKey: [UnifiedInboxThreadGrouping.key(for: parent): [parent, child]],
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
            itemsByThreadKey: [UnifiedInboxThreadGrouping.key(for: parent): [parent, child]],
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
            itemsByThreadKey: [UnifiedInboxThreadGrouping.key(for: parent): [parent]],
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
#endif
