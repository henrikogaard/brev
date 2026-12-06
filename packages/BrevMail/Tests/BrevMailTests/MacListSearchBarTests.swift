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
import SwiftUI
import Testing

@Suite("MacListSearchBar", .serialized)
@MainActor
struct MacListSearchBarTests {
    @Test("Escape invokes onCancel only when the macOS search field is already empty")
    func escapeCancelsOnlyWhenEmpty() throws {
        var text = "peanuts"
        var cancelCount = 0
        let view = MessageListSearchField(
            text: Binding(get: { text }, set: { text = $0 }),
            prompt: "Search",
            onCancel: { cancelCount += 1 }
        )
        .frame(width: 280, height: 28)

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 280, height: 28)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        let field = try #require(Self.firstView(of: NSSearchField.self, in: host))
        let delegate = try #require(field.delegate)
        let dummyTextView = NSTextView()

        // Non-empty field: leave Escape to AppKit's native clear behavior.
        let handledNonEmpty = delegate.control?(
            field,
            textView: dummyTextView,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        ) ?? false
        #expect(!handledNonEmpty)
        #expect(cancelCount == 0)

        // Empty field: Escape collapses the in-pane search bar.
        field.stringValue = ""
        let handledEmpty = delegate.control?(
            field,
            textView: dummyTextView,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        ) ?? false
        #expect(handledEmpty)
        #expect(cancelCount == 1)
    }

    @Test("in-pane search bar stays hidden at rest and mounts inside the mail list column when active")
    func inPaneSearchBarMountsOverMailListColumn() async throws {
        let suiteName = "MacListSearchBar-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let rootView = BrevMailRootView(
            backend: MockBackend(),
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            onChangeTheme: { _ in }
        )
        .brevTheme(.brevMonoDark)
        .defaultAppStorage(defaults)

        let host = NSHostingController(rootView: rootView)
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }

        await Self.settleLayout()

        // At rest (no query, not toggled open): no NSSearchField is mounted in the window.
        #expect(Self.firstView(of: NSSearchField.self, in: host.view) == nil)

        // Verify Search lives in the mail list toolbar section (between the
        // sidebar|list divider and the list|reader divider) and never in the
        // reader toolbar section.
        let toolbarItems = window.toolbar?.items ?? []
        let separatorIndices = toolbarItems.enumerated().compactMap { index, item in
            item.itemIdentifier.rawValue.contains("splitViewSeparator") ? index : nil
        }
        #expect(separatorIndices.count >= 2)
        let listControlsIndex = try #require(toolbarItems.firstIndex { item in
            Self.containsSearchAccessibilityElement(in: item.view)
                || item.label.localizedCaseInsensitiveContains("search")
                || (item.toolTip ?? "").localizedCaseInsensitiveContains("search")
        })
        if separatorIndices.count >= 2 {
            #expect(listControlsIndex > separatorIndices[0])
            #expect(listControlsIndex < separatorIndices[1])
            // Ensure no Search item remains in the reader toolbar section.
            let readerItems = toolbarItems[(separatorIndices[1] + 1)...]
            #expect(!readerItems.contains { item in
                item.label.localizedCaseInsensitiveContains("search")
                    || (item.toolTip ?? "").localizedCaseInsensitiveContains("search")
            })
        }

        // Click the leading half of the Search + Filter cluster (where Search sits).
        let searchItem = toolbarItems[listControlsIndex]
        let pressed = Self.clickToolbarItemView(searchItem.view, xFraction: 0.25)
        #expect(pressed)

        await Self.settleLayout()

        let searchField = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        let fieldFrameInWindow = searchField.convert(searchField.bounds, to: nil)
        let splitView = try #require(Self.mailColumnsSplitView(in: host.view))
        // Sort by trailing edge because macOS 26 floats the sidebar wrapper at
        // minX = 0 over the list column wrapper whose frame also begins at 0.
        let sortedColumns = splitView.subviews
            .filter { $0.frame.width > 120 && $0.frame.height > 400 }
            .sorted { $0.frame.maxX < $1.frame.maxX }
        #expect(sortedColumns.count >= 3)
        if sortedColumns.count >= 3 {
            let sidebarFrame = sortedColumns[0].convert(sortedColumns[0].bounds, to: nil)
            let listColumnFrame = sortedColumns[1].convert(sortedColumns[1].bounds, to: nil)
            let readerColumnFrame = sortedColumns[2].convert(sortedColumns[2].bounds, to: nil)
            #expect(fieldFrameInWindow.minX >= sidebarFrame.maxX - 2)
            #expect(fieldFrameInWindow.maxX <= listColumnFrame.maxX + 2)
            #expect(fieldFrameInWindow.maxX <= readerColumnFrame.minX + 2)
        }

        // Type a query into the field and verify the bar stays open and displays results.
        searchField.stringValue = "Hemsedal"
        searchField.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: searchField)
        )
        await Self.settleLayout(steps: 35)

        #expect(Self.firstView(of: NSSearchField.self, in: host.view) != nil)
    }

    private static func settleLayout(steps: Int = 25) async {
        for _ in 0 ..< steps {
            pumpMainRunLoopStep()
            await Task.yield()
        }
    }

    private static func pumpMainRunLoopStep() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    private static func firstView<T: NSView>(of type: T.Type, in root: NSView?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = firstView(of: type, in: subview) {
                return found
            }
        }
        return nil
    }

    private static func mailColumnsSplitView(in root: NSView?) -> NSSplitView? {
        guard let root else { return nil }
        var candidates: [NSSplitView] = []
        func walk(_ view: NSView) {
            if let split = view as? NSSplitView {
                candidates.append(split)
            }
            for child in view.subviews {
                walk(child)
            }
        }
        walk(root)
        return candidates.max { lhs, rhs in
            let lhsCount = lhs.subviews.filter { $0.frame.width > 120 && $0.frame.height > 400 }.count
            let rhsCount = rhs.subviews.filter { $0.frame.width > 120 && $0.frame.height > 400 }.count
            return lhsCount < rhsCount
        }
    }

    private static func containsSearchAccessibilityElement(in root: NSView?) -> Bool {
        guard let root else { return false }
        var queue: [AnyObject] = [root]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if let element = current as? NSAccessibilityProtocol {
                let label = element.accessibilityLabel() ?? ""
                let title = element.accessibilityTitle() ?? ""
                let help = element.accessibilityHelp() ?? ""
                if label.localizedCaseInsensitiveContains("search")
                    || title.localizedCaseInsensitiveContains("search")
                    || help.localizedCaseInsensitiveContains("search") {
                    return true
                }
                if let children = element.accessibilityChildren() {
                    queue.append(contentsOf: children.compactMap { $0 as AnyObject })
                }
            }
            if let view = current as? NSView {
                queue.append(contentsOf: view.subviews)
            }
        }
        return false
    }

    private static func clickToolbarItemView(_ view: NSView?, xFraction: CGFloat = 0.5) -> Bool {
        guard let view, let targetWindow = view.window else { return false }
        let point = NSPoint(x: view.bounds.minX + view.bounds.width * xFraction, y: view.bounds.midY)
        let centerInWindow = view.convert(point, to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: centerInWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: targetWindow.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ),
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: targetWindow.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            ) else {
            return false
        }
        targetWindow.sendEvent(down)
        targetWindow.sendEvent(up)
        return true
    }
}
#endif
