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

@Suite("MessageListThreadKeyboardModel")
struct MessageListThreadKeyboardModelTests {
    /// A row stand-in: `thread` groups rows, and the parent list holds one row per thread.
    private struct Row {
        let id: String
        let thread: String
    }

    private static let solo = Row(id: "solo", thread: "t-solo")
    private static let parent = Row(id: "parent", thread: "t")
    private static let older = Row(id: "older", thread: "t")
    private static let oldest = Row(id: "oldest", thread: "t")
    private static let tail = Row(id: "tail", thread: "t-tail")
    private static let members: [String: [Row]] = [
        "t-solo": [solo],
        "t": [oldest, older, parent],
        "t-tail": [tail],
    ]

    private static func model(
        expanded: Set<String>,
        parents: [Row] = [solo, parent, tail]
    ) -> MessageListThreadKeyboardModel<String> {
        MessageListThreadKeyboardModel.flattened(
            parents: parents,
            expandedThreadKeys: expanded,
            id: \.id,
            threadKey: { (members[$0.thread]?.count ?? 1) > 1 ? $0.thread : nil },
            members: { members[$0] ?? [] }
        )
    }

    @Test("collapsed threads list only their parent rows")
    func collapsedOrder() {
        #expect(Self.model(expanded: []).rows.map(\.id) == ["solo", "parent", "tail"])
    }

    @Test("expanded children follow their parent, oldest first, without repeating the parent")
    func expandedOrder() {
        let model = Self.model(expanded: ["t"])
        #expect(model.rows.map(\.id) == ["solo", "parent", "oldest", "older", "tail"])
        #expect(model.rows.map(\.parentID) == [nil, nil, "parent", "parent", nil])
    }

    @Test("an expanded key for a single-message thread adds no child rows")
    func singleMessageThreadNeverExpands() {
        #expect(Self.model(expanded: ["t-solo", "t-tail"]).rows.map(\.id) == ["solo", "parent", "tail"])
    }

    @Test("down and up step through parents, expanded children and the next thread")
    func stepping() {
        let model = Self.model(expanded: ["t"])
        var visited: [String] = []
        var current: String?
        while let next = model.adjacent(to: current, forward: true) {
            visited.append(next)
            current = next
        }
        #expect(visited == ["solo", "parent", "oldest", "older", "tail"])
        #expect(model.adjacent(to: "tail", forward: true) == nil)
        #expect(model.adjacent(to: "oldest", forward: false) == "parent")
        #expect(model.adjacent(to: "tail", forward: false) == "older")
        #expect(model.adjacent(to: "solo", forward: false) == nil)
    }

    @Test("with no selected row, down starts at the top and up at the bottom")
    func steppingWithoutSelection() {
        let model = Self.model(expanded: [])
        #expect(model.adjacent(to: nil, forward: true) == "solo")
        #expect(model.adjacent(to: nil, forward: false) == "tail")
        #expect(model.adjacent(to: "not-visible", forward: true) == "solo")
        #expect(Self.model(expanded: [], parents: []).adjacent(to: nil, forward: true) == nil)
    }

    @Test("right arrow expands a collapsed multi-message thread")
    func rightExpands() {
        #expect(Self.model(expanded: []).rightArrowAction(from: "parent") == .expand(threadKey: "t"))
    }

    @Test("right arrow does nothing on an expanded parent, a child row or a single message")
    func rightIsNoOpElsewhere() {
        let expanded = Self.model(expanded: ["t"])
        #expect(expanded.rightArrowAction(from: "parent") == nil)
        #expect(expanded.rightArrowAction(from: "older") == nil)
        #expect(expanded.rightArrowAction(from: "solo") == nil)
        #expect(expanded.rightArrowAction(from: nil) == nil)
    }

    @Test("left arrow collapses an expanded parent")
    func leftCollapses() {
        #expect(Self.model(expanded: ["t"]).leftArrowAction(from: "parent") == .collapse(threadKey: "t"))
    }

    @Test("left arrow on a child row moves to its parent")
    func leftMovesToParent() {
        let model = Self.model(expanded: ["t"])
        #expect(model.leftArrowAction(from: "oldest") == .select("parent"))
        #expect(model.leftArrowAction(from: "older") == .select("parent"))
    }

    @Test("left arrow does nothing on a collapsed thread or a single message")
    func leftIsNoOpElsewhere() {
        let model = Self.model(expanded: [])
        #expect(model.leftArrowAction(from: "parent") == nil)
        #expect(model.leftArrowAction(from: "solo") == nil)
        #expect(model.leftArrowAction(from: nil) == nil)
    }

    @Test("Home, End and paging land on visible rows, children included")
    func movementCommands() {
        let model = Self.model(expanded: ["t"])
        #expect(model.target(for: .moveToStart, from: "older") == "solo")
        #expect(model.target(for: .moveToEnd, from: "solo") == "tail")
        #expect(model.target(for: .pageDown, from: "solo") == "tail")
        #expect(model.target(for: .pageUp, from: "older") == "solo")
        #expect(model.target(for: .pageDown, from: nil) == "solo")
        #expect(model.target(for: .deleteSelection, from: "solo") == nil)
    }

    @Test("a duplicate row ID keeps its first position")
    func duplicateIDsKeepFirstPosition() {
        let model = MessageListThreadKeyboardModel<String>(
            rows: [
                .init(id: "a", threadKey: nil, parentID: nil),
                .init(id: "b", threadKey: nil, parentID: nil),
                .init(id: "a", threadKey: nil, parentID: nil),
            ],
            expandedThreadKeys: []
        )
        #expect(model.adjacent(to: "a", forward: true) == "b")
    }

    @Test("only bare left and right arrows map to thread commands")
    func arrowKeyMapping() {
        #expect(MessageListKeyboardNavigation.threadDirection(for: .rightArrow, modifiers: []) == .expand)
        #expect(MessageListKeyboardNavigation.threadDirection(for: .leftArrow, modifiers: [.function]) == .collapse)
        #expect(MessageListKeyboardNavigation.threadDirection(for: .leftArrow, modifiers: [.command]) == nil)
        #expect(MessageListKeyboardNavigation.threadDirection(for: .rightArrow, modifiers: [.shift]) == nil)
        #expect(MessageListKeyboardNavigation.threadDirection(for: .upArrow, modifiers: []) == nil)
    }
}
