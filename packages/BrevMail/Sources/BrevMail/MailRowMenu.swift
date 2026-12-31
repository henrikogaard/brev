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

import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// A right-click menu for a row of a `List` whose rows are clicked to select them. Use it instead of `contextMenu`.
    ///
    /// On macOS 27 AppKit asks the row under every mouse-down for its menu. SwiftUI then builds all of it, symbols
    /// and submenus included, and builds it again whenever the list changes. For a message row that took longer
    /// than selecting the message, and more so for every row clicked before it.
    func mailRowMenu(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        contextMenu { MailRowMenu(content: content) }
    }
}

/// A row's menu. When only a plain click asked for it, one untitled item stands in for it.
private struct MailRowMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content
    #if os(macOS)
    @State private var hold = MailRowMenuHold()
    #endif

    var body: some View {
        #if os(macOS)
        if hold.isHeld() {
            Button { MailRowMenuClicks.shared.release(hold) } label: { Text(verbatim: MailRowMenuHold.itemTitle) }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

#if os(macOS)
/// Whether one row's menu is held back.
@MainActor
@Observable
final class MailRowMenuHold {
    /// The stand-in's title: a character that takes no room and is in no other menu.
    static let itemTitle = "\u{2060}"

    /// Changes when the menu may be built after all, so SwiftUI asks for it again.
    private var releases = 0
    @ObservationIgnored private var held = false
    @ObservationIgnored private var isBuilt = false

    /// Asked while SwiftUI makes the menu.
    func isHeld() -> Bool {
        _ = releases
        if !held, !isBuilt {
            held = MailRowMenuClicks.shared.hold(self)
            isBuilt = !held
        }
        return held
    }

    /// Lets the next request build the menu.
    func release() {
        guard held else { return }
        held = false
        isBuilt = true
        releases += 1
    }
}

/// Tells a click that can open a menu from one that cannot. The left button without Control cannot; everything
/// else can: the right button, the keyboard and the accessibility tools.
@MainActor
final class MailRowMenuClicks {
    static let shared = MailRowMenuClicks()

    /// The plain click that asks for the menu was seen on macOS 27. macOS 15 doesn't fill a menu in time once it
    /// was held back, so older systems get the whole menu.
    nonisolated static var isNeeded: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    private var monitor: Any?
    private var opening: Any?
    /// The clicked row, while AppKit handles a plain mouse-down.
    private weak var plainClickRow: NSTableRowView?
    private let held = NSMapTable<NSTableRowView, NSHashTable<MailRowMenuHold>>.weakToStrongObjects()
    private weak var releasedRow: NSTableRowView?

    private init() {
        guard Self.isNeeded else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.willHandle(event) }
            return event
        }
        opening = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { self?.willShow(menu) }
        }
    }

    func willHandle(_ event: NSEvent) {
        guard let row = Self.row(at: event) else { return }
        if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            // Whoever uses these gets the system's own menu from the start.
            let workspace = NSWorkspace.shared
            guard !workspace.isVoiceOverEnabled, !workspace.isSwitchControlEnabled else { return }
            plainClickRow = row
            DispatchQueue.main.async { self.plainClickRow = nil }
        } else {
            release(row)
        }
    }

    /// Fills a menu that is held back, now that it opens. The keyboard and the accessibility tools ask for it
    /// without an event that comes by here.
    private func willShow(_ menu: NSMenu) {
        guard menu.items.count == 1, let item = menu.items.first, item.title == MailRowMenuHold.itemTitle,
              let action = item.action else { return }
        // Only the item knows which row it is from.
        NSApplication.shared.sendAction(action, to: item.target, from: item)
        guard let row = releasedRow, let full = Self.menu(in: row) else { return }
        let items = full.items
        full.removeAllItems()
        menu.items = items
    }

    /// Lets the row with this menu build it.
    fileprivate func release(_ hold: MailRowMenuHold) {
        releasedRow = nil
        for case let row as NSTableRowView in held.keyEnumerator().allObjects
            where held.object(forKey: row)?.contains(hold) == true {
            release(row)
            releasedRow = row
        }
    }

    private func release(_ row: NSTableRowView) {
        guard let holds = held.object(forKey: row)?.allObjects, !holds.isEmpty else { return }
        held.removeObject(forKey: row)
        for hold in holds {
            hold.release()
        }
        // AppKit asks for the menu next. SwiftUI only takes the change in with a layout pass.
        row.layoutSubtreeIfNeeded()
    }

    /// Holds a menu back if a plain click is what asked for it.
    fileprivate func hold(_ hold: MailRowMenuHold) -> Bool {
        guard let plainClickRow else { return false }
        let holds = held.object(forKey: plainClickRow) ?? .weakObjects()
        holds.add(hold)
        held.setObject(holds, forKey: plainClickRow)
        return true
    }

    /// The list row under the pointer.
    private static func row(at event: NSEvent) -> NSTableRowView? {
        guard let content = event.window?.contentView else { return nil }
        var view = (content.superview ?? content).hitTest(event.locationInWindow)
        while let candidate = view, !(candidate is NSTableRowView) {
            view = candidate.superview
        }
        return view as? NSTableRowView
    }

    /// The menu a row hands AppKit.
    static func menu(in view: NSView) -> NSMenu? {
        view.menu ?? view.subviews.lazy.compactMap { menu(in: $0) }.first
    }
}
#endif
