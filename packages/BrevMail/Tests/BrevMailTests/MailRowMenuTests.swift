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

@Suite("Row menus", .serialized, .enabled(if: MailRowMenuClicks.isNeeded))
@MainActor
struct MailRowMenuTests {
    @Test("a plain click leaves the row's menu unbuilt, a right-click on it still gets all of it")
    func plainClickBuildsNothing() async throws {
        let rows = HostedRows()
        defer { rows.close() }
        try await rows.settle()

        for row in 0 ..< 3 {
            rows.send(.leftMouseDown, to: row)
            #expect(rows.menuTitles(of: row) == [MailRowMenuHold.itemTitle], "row \(row)")
            await rows.finishEvent()
        }
        #expect(rows.built == [])

        // A changed list must not build the menus of the rows clicked so far.
        rows.state.revision += 1
        try await rows.settle()
        #expect(rows.built == [])

        rows.send(.rightMouseDown, to: 1)
        #expect(rows.menuTitles(of: 1) == ["Archive 1", "Delete 1"])
        #expect(rows.built.allSatisfy { $0 == 1 })
        #expect(rows.menuTitles(of: 4) == ["Archive 4", "Delete 4"])
    }

    /// Control-Return and the accessibility tools' "show menu" open the menu without an event the app sees first.
    @Test("a clicked row's menu is filled when it opens without a mouse event")
    func opensWithoutMouse() async throws {
        let rows = HostedRows()
        defer { rows.close() }
        try await rows.settle()
        for row in 1 ... 2 {
            rows.send(.leftMouseDown, to: row)
            _ = rows.menuTitles(of: row)
            await rows.finishEvent()
        }

        let menu = try #require(rows.menu(of: 1))
        #expect(menu.items.map(\.title) == [MailRowMenuHold.itemTitle])
        // What AppKit posts when a menu opens. Opening it for real would put it on the screen.
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(menu.items.map(\.title) == ["Archive 1", "Delete 1"])
        #expect(rows.built.allSatisfy { $0 == 1 })

        let archive = try #require(menu.items.first)
        let action = try #require(archive.action)
        NSApplication.shared.sendAction(action, to: archive.target, from: archive)
        #expect(rows.archived == [1])
        // The next time it is an ordinary menu.
        #expect(rows.menuTitles(of: 1) == ["Archive 1", "Delete 1"])
    }

    @Test("a Control-click gets the menu")
    func controlClick() async throws {
        let rows = HostedRows()
        defer { rows.close() }
        try await rows.settle()
        rows.send(.leftMouseDown, to: 2, modifiers: .control)
        #expect(rows.menuTitles(of: 2) == ["Archive 2", "Delete 2"])
    }
}

@MainActor
@Observable
private final class RowsState {
    var revision = 0
}

@MainActor
private final class HostedRows {
    let state = RowsState()
    var built: [Int] = []
    var archived: [Int] = []
    private let window: NSWindow

    init() {
        window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RowsView(rows: self))
        window.orderBack(nil)
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func settle() async throws {
        for _ in 0 ..< 100 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let table, table.numberOfRows == 6, table.view(atColumn: 0, row: 5, makeIfNecessary: false) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(table?.numberOfRows == 6)
        await finishEvent()
    }

    /// What the event monitor does before AppKit hands the event to the row. No event is sent, so no menu opens.
    func send(_ type: NSEvent.EventType, to row: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard let table else { return }
        let frame = table.rect(ofRow: row)
        let location = table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        MailRowMenuClicks.shared.willHandle(event)
    }

    func finishEvent() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The menu the row hands AppKit.
    func menu(of row: Int) -> NSMenu? {
        table?.view(atColumn: 0, row: row, makeIfNecessary: false).flatMap { MailRowMenuClicks.menu(in: $0) }
    }

    func menuTitles(of row: Int) -> [String] {
        menu(of: row)?.items.map(\.title) ?? []
    }

    private var table: NSTableView? {
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        return window.contentView.flatMap { table(in: $0) }
    }
}

private struct RowsView: View {
    let rows: HostedRows

    var body: some View {
        let revision = rows.state.revision
        List(0 ..< 6, id: \.self) { row in
            Text(verbatim: "Row \(row), \(revision)")
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .contentShape(Rectangle())
                .mailRowMenu {
                    let _ = rows.built.append(row)
                    Button("Archive \(row)") { rows.archived.append(row) }
                    Button("Delete \(row)") {}
                }
        }
    }
}
#endif
