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
import Observation
import SwiftUI
import Testing

@Suite("List row selection")
@MainActor
struct ListRowSelectionTests {
    @Test("changing a collapsed representative or clicking a visible row never pulls the viewport away")
    func revealIntent() {
        typealias Selection = ListRowSelectionTracking<String>.Selection
        let state = ListRowSelection<String>()
        let old = Selection(messageID: "one", rowID: "one")
        let reply = Selection(messageID: "one", rowID: "new-reply")
        let next = Selection(messageID: "two", rowID: "two")
        #expect(!state.shouldReveal(from: old, to: reply))
        state.suppressReveal(of: "two", in: nil)
        #expect(!state.shouldReveal(from: reply, to: next))
        state.suppressReveal(of: "two", in: nil)
        #expect(state.shouldReveal(from: next, to: old))
        #expect(state.shouldReveal(from: old, to: next))
    }

    @Test("transient row flags stay bounded even after visiting thousands of rows")
    func releasedRows() {
        let state = ListRowSelection<Int>()
        let first = state.flag(for: 0)
        for id in 1 ... 10000 {
            _ = state.flag(for: id)
        }
        #expect(state.flagCount < 256)
        #expect(state.flag(for: 0) === first)
        state.select(9000)
        #expect(state.flag(for: 9000).isSelected)
    }

    @Test("a row created after the selection was set starts selected")
    func flagCreatedAfterSelectionStartsSelected() {
        let selection = ListRowSelection<String>()
        selection.select("b")
        #expect(selection.flag(for: "a").isSelected == false)
        #expect(selection.flag(for: "b").isSelected)
    }

    @Test("moving the selection notifies only the rows that gained or lost it")
    func movingSelectionNotifiesOnlyTwoRows() {
        let selection = ListRowSelection<String>()
        let rows = ["a", "b", "c", "d"].map { selection.flag(for: $0) }
        selection.select("a")
        var notified: Set<Int> = []
        for (index, row) in rows.enumerated() {
            withObservationTracking { _ = row.isSelected } onChange: { notified.insert(index) }
        }
        selection.select("b")
        #expect(notified == [0, 1])
        #expect(rows.map(\.isSelected) == [false, true, false, false])
    }

    @Test("selecting the selected row again notifies nobody")
    func reselectingIsSilent() {
        let selection = ListRowSelection<String>()
        let row = selection.flag(for: "a")
        selection.select("a")
        var notified = false
        withObservationTracking { _ = row.isSelected } onChange: { notified = true }
        selection.select("a")
        #expect(notified == false)
    }

    @Test("clearing the selection deselects the previous row")
    func clearingDeselects() {
        let selection = ListRowSelection<String>()
        let row = selection.flag(for: "a")
        selection.select("a")
        selection.select(nil)
        #expect(row.isSelected == false)
        #expect(selection.selectedID == nil)
    }

    @Test("pruning keeps the rows still listed and the selected row")
    func pruningKeepsListedAndSelectedRows() {
        let selection = ListRowSelection<String>()
        let kept = selection.flag(for: "a")
        let selected = selection.flag(for: "b")
        _ = selection.flag(for: "gone")
        selection.select("b")
        selection.prune(keeping: ["a"])
        #expect(selection.flag(for: "a") === kept)
        #expect(selection.flag(for: "b") === selected)
        #expect(selection.flagCount == 2)
    }
}

#if os(macOS)
/// Hosts a list whose rows read `ListRowSelection` flags, counting body runs.
@Suite("List row selection in a hosted list", .serialized)
@MainActor
struct ListRowSelectionHostedTests {
    @Test("a selection step re-renders the two rows involved, not the list")
    func selectionStepRerendersOnlyTwoRows() async throws {
        let list = HostedSelectionList(ids: ["a", "b", "c", "d"])
        defer { list.close() }
        list.navigation.selectedMessageID = "a"
        await list.settle()
        #expect(list.log.selected == ["a"])

        list.log.reset()
        list.navigation.selectedMessageID = "b"
        await list.settle()

        #expect(list.log.listBodies == 0)
        #expect(list.log.rowBodies.keys.sorted() == ["a", "b"])
        #expect(list.log.selected == ["b"])
        #expect(list.log.changes == [.init(messageID: "b", rowID: "b")])
    }

    @Test("the list's focus outline does not re-render the list on a selection step")
    func focusOutlineKeepsSelectionStepLocal() async throws {
        let list = HostedSelectionList(ids: ["a", "b", "c"], focusOutline: true)
        defer { list.close() }
        list.navigation.selectedMessageID = "a"
        await list.settle()

        list.log.reset()
        list.navigation.selectedMessageID = "b"
        await list.settle()

        #expect(list.log.listBodies == 0)
        #expect(list.log.rowBodies.keys.sorted() == ["a", "b"])
    }

    @Test("a read change from the reader re-renders neither the list nor its rows")
    func readStateChangeKeepsListBodyStill() async throws {
        let list = HostedSelectionList(ids: ["a", "b"], observesReadState: true)
        defer { list.close() }
        list.navigation.selectedMessageID = "a"
        await list.settle()

        list.log.reset()
        list.navigation.recordLocalReadChange(
            folderID: "inbox", sourceID: nil, messageIDs: ["a"], isRead: true, unreadDelta: -1
        )
        await list.settle()

        #expect(list.log.listBodies == 0)
        #expect(list.log.rowBodies.isEmpty)
        #expect(list.log.readChanges == [["a"]])
    }

    @Test("a row that starts selected is drawn selected")
    func initialSelectionIsDrawn() async throws {
        let navigation = MailNavigationState()
        navigation.selectedMessageID = "c"
        let list = HostedSelectionList(ids: ["a", "b", "c"], navigation: navigation)
        defer { list.close() }
        await list.settle()
        #expect(list.log.selected == ["c"])
        #expect(list.log.changes.isEmpty)
    }

    @Test("a selection the list does not show deselects every row")
    func unknownSelectionClearsRows() async throws {
        let list = HostedSelectionList(ids: ["a", "b"])
        defer { list.close() }
        list.navigation.selectedMessageID = "a"
        await list.settle()
        list.navigation.selectedMessageID = "elsewhere"
        await list.settle()
        #expect(list.log.selected.isEmpty)
    }
}

@MainActor
private final class SelectionRenderLog {
    var listBodies = 0
    var rowBodies: [String: Int] = [:]
    var rowStates: [String: Bool] = [:]
    var changes: [ListRowSelectionTracking<String>.Selection] = []
    var readChanges: [[String]] = []

    var selected: Set<String> { Set(rowStates.filter(\.value).keys) }

    func reset() {
        listBodies = 0
        rowBodies = [:]
        changes = []
        readChanges = []
    }
}

private struct SelectionList: View {
    let ids: [String]
    let navigation: MailNavigationState
    let selection: ListRowSelection<String>
    let log: SelectionRenderLog
    var focusOutline = false
    var observesReadState = false

    var body: some View {
        log.listBodies += 1
        let list = VStack {
            ForEach(ids, id: \.self) { id in
                ListRowSelectionReader(flag: selection.flag(for: id)) { isSelected in
                    SelectionRow(id: id, isSelected: isSelected, log: log)
                }
            }
        }
        .modifier(ListRowSelectionTracking(
            navigation: navigation,
            selection: selection,
            // Only listed messages have a row.
            resolveRowID: { messageID, _ in messageID.flatMap { ids.contains($0) ? $0 : nil } },
            onChange: { _, new in log.changes.append(new) }
        ))
        // Applied in this body, as `MessageListView` applies them in its own.
        return Group {
            if focusOutline {
                list.mailPaneFocus(true, navigation: navigation)
            } else if observesReadState {
                list.onNavigationChange(of: \.lastLocalReadStateMutation, in: navigation) { mutation in
                    log.readChanges.append(mutation?.messageIDs ?? [])
                }
            } else {
                list
            }
        }
    }
}

private struct SelectionRow: View {
    let id: String
    let isSelected: Bool
    let log: SelectionRenderLog

    var body: some View {
        log.rowBodies[id, default: 0] += 1
        log.rowStates[id] = isSelected
        return Text(verbatim: isSelected ? "[\(id)]" : id)
    }
}

@MainActor
private struct HostedSelectionList {
    let navigation: MailNavigationState
    let log = SelectionRenderLog()
    private let window: NSWindow

    init(
        ids: [String],
        navigation: MailNavigationState? = nil,
        focusOutline: Bool = false,
        observesReadState: Bool = false
    ) {
        let navigation = navigation ?? MailNavigationState()
        self.navigation = navigation
        let host = NSHostingView(rootView: SelectionList(
            ids: ids, navigation: navigation, selection: ListRowSelection(), log: log,
            focusOutline: focusOutline, observesReadState: observesReadState
        ))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
    }

    func close() { window.close() }

    /// Lets SwiftUI apply the change and run its `onChange` actions.
    func settle() async {
        for _ in 0 ..< 10 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            await Task.yield()
        }
    }
}
#endif
