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
import BrevCalendar
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

/// Arrow keys in the calendar agenda and the task list. The window is never shown, and the key
/// events go straight to it.
@Suite("PIM keyboard navigation", .serialized)
@MainActor
struct PIMKeyboardNavigationTests {
    @Observable
    final class Selection {
        var id: String?
    }

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the arrow keys move through the calendar agenda and across its days")
    func agenda() async throws {
        let days = [["e1", "e2"], ["e3"]].enumerated().map { index, ids in
            CalendarBrowsingModel.DaySection(
                id: "day-\(index)", day: Self.start.addingTimeInterval(Double(index) * 86400),
                events: ids.map(Self.occurrence)
            )
        }
        let selection = Selection()
        try await expectArrowKeys(toMove: selection, through: ["e1", "e2", "e3"]) {
            CalendarAgendaView(days: days, selectedOccurrenceID: Bindable(selection).id, now: Self.start)
        }
    }

    @Test("the arrow keys move through the task list and across its groups")
    func tasks() async throws {
        let sections = [["t1", "t2"], ["t3"]].enumerated().map { index, ids in
            TasksBrowsingModel.ListSection(id: "group-\(index)", title: "Group \(index)", tasks: ids.map(Self.task))
        }
        let selection = Selection()
        try await expectArrowKeys(toMove: selection, through: sections.flatMap { $0.tasks.map(\.rowID) }) {
            TasksListView(sections: sections, selectedTaskID: Bindable(selection).id, now: Self.start)
        }
    }

    private static func occurrence(_ id: String) -> PIMEventOccurrence {
        let event = PIMEvent(id: id, sourceID: "s", collectionID: "c", providerItemKey: id, summary: id, start: start)
        return PIMEventOccurrence(id: id, event: event, originalStart: nil, start: start, end: nil, occurrenceIndex: nil)
    }

    private static func task(_ id: String) -> PIMTask {
        PIMTask(id: id, sourceID: "s", collectionID: "c", providerItemKey: id, title: id)
    }

    private func expectArrowKeys(
        toMove selection: Selection,
        through ids: [String],
        @ViewBuilder in list: () -> some View
    ) async throws {
        let host = NSHostingView(rootView: list().brevTheme(.brevMonoDark))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle(window)
        let tableView = try #require(Self.table(in: host))
        #expect(window.makeFirstResponder(tableView))
        await settle(window)

        var visited: [String?] = []
        for _ in ids {
            try await press(NSDownArrowFunctionKey, in: window)
            visited.append(selection.id)
        }
        #expect(visited == ids)
        // The last row is the end.
        try await press(NSDownArrowFunctionKey, in: window)
        #expect(selection.id == ids.last)

        visited = []
        for _ in ids.dropLast() {
            try await press(NSUpArrowFunctionKey, in: window)
            visited.append(selection.id)
        }
        #expect(visited == ids.dropLast().reversed())
        #expect(!window.isVisible)
    }

    private static func table(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    private func press(_ key: Int, in window: NSWindow) async throws {
        let scalar = try #require(UnicodeScalar(key))
        let characters = String(scalar)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: key == NSDownArrowFunctionKey ? 125 : 126
        ))
        window.sendEvent(event)
        await settle(window)
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0 ..< 8 {
            window.layoutIfNeeded()
            RunLoop.main.run(mode: .default, before: .distantPast)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
#endif
