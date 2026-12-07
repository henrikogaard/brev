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
@testable import BrevMail
import SwiftUI
import Testing

@Suite("Inline thread list rows")
@MainActor
struct InlineThreadListRowsTests {
    private struct Item: Identifiable { let id: Int }

    @Test("Disclosure preserves parent order and inserts only the other members after each open parent")
    func expandedRows() {
        let parents = (1 ... 4).map(Item.init)
        let members = [1: [8, 1, 7], 2: [2], 4: [4, 9]]
        let list = InlineThreadListRows(items: parents, hasExpandedThreads: true) { item in
            (members[item.id] ?? []).map(Item.init)
        } parentRow: { _ in EmptyView() } childRow: { _ in EmptyView() }

        #expect(list.runs.map(\.id) == [.first, .after(1)])
        #expect(list.runs.map { $0.parents.map(\.id) } == [[1], [2, 3, 4]])
        #expect(list.runs.map { $0.children.map(\.id) } == [[8, 7], [9]])
        #expect(
            list.runs.map { $0.children.map(\.position) } == [
                [
                    InlineThreadChildPosition(isFirst: true, isLast: false),
                    InlineThreadChildPosition(isFirst: false, isLast: true)
                ],
                [
                    InlineThreadChildPosition(isFirst: true, isLast: true)
                ]
            ]
        )
    }

    @Test("A collapsed mailbox does not scan thread membership")
    func collapsedRows() {
        let list = InlineThreadListRows(items: (0 ..< 300).map(Item.init), hasExpandedThreads: false) { _ in
            Issue.record("Unexpected lookup for a collapsed thread")
            return []
        } parentRow: { _ in EmptyView() } childRow: { _ in EmptyView() }

        #expect(list.runs.count == 1)
        #expect(list.runs.first?.parents.count == 300)
    }

    @Test("A native mailbox list can count all rows without constructing every offscreen parent")
    func boundedParentConstruction() throws {
        _ = NSApplication.shared
        let parents = (0 ..< 1200).map(Item.init)
        var constructed = Set<Int>()
        func list(_ items: [Item]) -> some View {
            List {
                InlineThreadListRows(items: items, hasExpandedThreads: true) { item in
                    item.id == 18 ? [item, Item(id: -1), Item(id: -2)] : []
                } parentRow: { item in
                    let _ = constructed.insert(item.id)
                    Text(verbatim: String(item.id)).frame(height: 32)
                        .messageListRowContent(isArrival: item.id == 0)
                        .messageListThemedRowBackground()
                } childRow: { item in
                    Text(verbatim: String(item.id)).frame(height: 24)
                }
            }
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: list(parents))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        let table = try #require(findTable(in: host))
        #expect(table.numberOfRows == parents.count + 2)
        #expect(!constructed.isEmpty)
        #expect(constructed.count < parents.count)

        // AppKit can prepare newly inserted rows. Appending one page must not
        // rebuild the whole previously loaded mailbox to determine its shape.
        let nextPage = (1200 ..< 1250).map(Item.init)
        constructed.removeAll()
        host.rootView = list(parents + nextPage)
        window.displayIfNeeded()
        #expect(table.numberOfRows == parents.count + nextPage.count + 2)
        #expect(constructed.intersection(parents.map(\.id)).count < parents.count)
    }

    private func findTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { findTable(in: $0) }.first
    }
}
#endif
