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
import SnapshotTesting
import SwiftUI
import Testing

/// The macOS mail window toolbar (#306 slice 3, #405), rendered in a real window:
/// the list column hosts the mailbox title plus the Search and Filter buttons;
/// the reader column hosts Compose, a primary Reply button with alternate replies, Archive /
/// Delete / Move / Snooze / More, and the AI Sidebar toggle.
/// A narrow window folds overflow actions into AppKit's overflow control.
@Suite("Reader toolbar snapshots", .serialized)
@MainActor
struct ReaderToolbarSnapshotTests {
    @Test("reader toolbar capsules at wide and narrow window widths", arguments: [
        ("wide", CGFloat(1600)), ("narrow", CGFloat(1000)),
        ("wide-dark", CGFloat(1600)), ("narrow-dark", CGFloat(1000)),
    ])
    func toolbar(_ name: String, width: CGFloat) async throws {
        let image = try await Self.renderToolbar(windowWidth: width, dark: name.hasSuffix("-dark"))
        // macOS draws its own layer behind the buttons, and it seems to follow
        // the Mac's Reduce Transparency setting. The wide references come from
        // the CI Mac, where the setting is on, so expect them to fail where it
        // is off. One missing button is too few pixels to fail this comparison.
        assertSnapshot(of: image, as: .image(precision: 0.98, perceptualPrecision: 0.95), named: name,
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("resizing keeps the account cards and restores the preferred inspector", arguments: [true, false])
    func adaptiveInspector(_ compact: Bool) async throws {
        try await Self.waitForTaskPool()
        let suite = "MailInspectorResize-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "mail.aiSidebar.presented")
        defaults.set(MailboxTextSize.large.rawValue, forKey: MailboxViewPreferenceKey.textSize)
        defaults.set((compact ? MailboxListDensity.compact : .comfortable).rawValue, forKey: MailboxViewPreferenceKey.listDensity)
        defaults.set((compact ? WindowTranslucencyMode.solid : .glass).rawValue, forKey: WindowAppearancePreferenceKey.mode)
        let navigation = MailNavigationState()
        let root = BrevMailRootView(
            testingBackend: MockBackend(), navigation: navigation, settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        .brevPreferenceStore(defaults)
        .brevTheme(compact ? .brevMonoDark : .brevPaper)
        .environment(\.locale, .init(identifier: "nb_NO"))
        let host = NSHostingController(rootView: Self.mailWindow(root))
        host.sceneBridgingOptions = [.toolbars]
        let window = UnconstrainedToolbarTestWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1280, height: 720))
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
        defer { window.close() }
        await Self.waitForHeaders(in: navigation, window: window)
        let headers = navigation.currentFolderHeaders
        let header = try #require(headers.first { $0.id == "m18" })
        navigation.selectMessage(header, from: headers)
        // Cross the threshold during the drag before proposing a size below
        // the four-column minimum that AppKit currently imposes on the window.
        for width: CGFloat in [1280, 1080, 1000, 1024, 1100] {
            window.setContentSize(NSSize(width: width, height: 720))
            let title = width < 1100
                ? MailContextColumnVisibility.toolbarLabel
                : String(localized: "Hide AI Sidebar", bundle: .module)
            for _ in 0 ..< 100 where window.toolbar?.items.contains(where: { $0.label == title }) != true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                try await Task.sleep(for: .milliseconds(25))
            }
            await Self.settle(seconds: 0.4)
            window.layoutIfNeeded()
            #expect(window.toolbar?.items.contains { $0.label == title } == true)
            #expect(window.contentView?.bounds.width == width)
            if width >= 1100 {
                let reader = try #require(Self.readerWidth(in: host.view))
                #expect(reader >= 299)
            }
            #expect(navigation.selectedHeader?.id == header.id)
            #expect(defaults.bool(forKey: "mail.aiSidebar.presented"))
            for label in ["(private)", "(work)"] {
                let card = try await MailHostedControl.element(in: window, containing: label, role: .button)
                #expect(card.frame.minX >= window.frame.minX)
                #expect(card.frame.maxX <= window.frame.maxX)
            }
        }

        defaults.set(MailboxReadingPanePlacement.bottom.rawValue, forKey: MailboxViewPreferenceKey.readingPanePlacement)
        await Self.settle(seconds: 0.6)
        #expect(navigation.selectedHeader?.id == header.id)
        #expect(window.toolbar?.items.contains { $0.label == String(localized: "Hide AI Sidebar", bundle: .module) } == true)
        #expect(window.contentView?.bounds.width == 1100)

        navigation.selectAssistantDestination()
        await Self.settle(seconds: 0.6)
        #expect(window.toolbar?.items.contains { $0.label == MailContextColumnVisibility.toolbarLabel } == true)
        #expect(defaults.bool(forKey: "mail.aiSidebar.presented"))
    }

    // Full-height inspectors overlay the trailing safe area of the first
    // split item, so its frame alone overstates usable reading space.
    private static func readerWidth(in view: NSView) -> CGFloat? {
        if let split = view as? NSSplitView,
           let controller = split.delegate as? NSSplitViewController,
           let inspector = controller.splitViewItems.first(where: { $0.behavior == .inspector }),
           !inspector.isCollapsed {
            return split.bounds.width - inspector.viewController.view.frame.width
        }
        for child in view.subviews {
            if let width = readerWidth(in: child) { return width }
        }
        return nil
    }

    // Match the main window. The host's default “Untitled” item changes
    // which actions fit and where AppKit places the overflow control.
    @ViewBuilder
    private static func mailWindow(_ root: some View) -> some View {
        if #available(macOS 15, *) {
            root.toolbar(removing: .title)
        } else {
            root
        }
    }

    /// Hosts the real root view with a mock message open, then crops the
    /// window's titlebar, where SwiftUI bridges the toolbar.
    private static func renderToolbar(windowWidth: CGFloat, dark: Bool) async throws -> NSImage {
        try await waitForTaskPool()
        let suiteName = "ReaderToolbarSnapshotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // Request the inspector at both widths. Narrow windows must still
        // render the three-column toolbar, wide windows the sender tabs.
        defaults.set(true, forKey: "mail.aiSidebar.presented")
        // Keep native backdrop sampling out of the toolbar comparison.
        // The resize test above exercises both solid and glass windows.
        defaults.set(WindowTranslucencyMode.solid.rawValue, forKey: WindowAppearancePreferenceKey.mode)
        let navigation = MailNavigationState()
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let root = BrevMailRootView(
            testingBackend: MockBackend(),
            navigation: navigation,
            settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        .brevTheme(theme)
        .brevPreferenceStore(defaults)
        .environment(\.colorScheme, theme.mode.colorScheme)
        let host = NSHostingController(rootView: Self.mailWindow(root))
        host.sceneBridgingOptions = [.toolbars]
        let window = UnconstrainedToolbarTestWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // The colours don't depend on the screen that is connected.
        window.colorSpace = .sRGB
        window.setContentSize(NSSize(width: windowWidth, height: 720))
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        // Select from the mounted list. Replacing the root while the mailbox
        // was loading could capture the empty reader instead of its actions.
        await waitForHeaders(in: navigation, window: window)
        let headers = navigation.currentFolderHeaders
        let header = try #require(headers.first)
        navigation.selectMessage(header, from: headers)
        await settle(seconds: 1)
        try #require(navigation.selectedHeader?.id == header.id)

        let frameView = try #require(window.contentView?.superview)
        #expect(frameView.bounds.width == windowWidth)
        let toolbarHeight: CGFloat = 52
        let rect = NSRect(x: 0, y: frameView.bounds.height - toolbarHeight,
                          width: frameView.bounds.width, height: toolbarHeight)
        let rep = try #require(frameView.bitmapImageRepForCachingDisplay(in: rect))
        frameView.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }

    /// Waits until Swift's shared task pool answers within a second at the priority
    /// SwiftUI uses for `.task`. On hosted runners, hung Contacts calls can hold its
    /// threads, and then no mailbox loads. A thread can also come free between two
    /// hung calls, so one slow answer is not enough.
    private static func waitForTaskPool() async throws {
        let deadline = ContinuousClock.now + .seconds(180)
        var delay = Duration.seconds(180)
        while delay > .seconds(1) {
            let probe = TaskPoolProbe()
            let start = ContinuousClock.now
            Task.detached(priority: .userInitiated) {
                let ranAt = ContinuousClock.now
                await probe.finish(at: ranAt)
            }
            // Polls, because awaiting the task could raise its priority.
            while probe.ranAt == nil {
                try #require(ContinuousClock.now < deadline, "Swift's shared task pool stayed blocked for 3 minutes")
                try await Task.sleep(for: .milliseconds(50))
            }
            if let ranAt = probe.ranAt { delay = start.duration(to: ranAt) }
        }
    }

    /// Pumps the main run loop and SwiftUI layout while the mailbox loads.
    private static func waitForHeaders(
        in navigation: MailNavigationState,
        window: NSWindow,
        timeoutSeconds: Double = 15
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while navigation.currentFolderHeaders.isEmpty, Date() < deadline {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Lets both the main run loop (SwiftUI transactions, toolbar bridging)
    /// and main-actor tasks (mailbox loading) make progress.
    private static func settle(seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Records when a background task got a thread.
@MainActor
private final class TaskPoolProbe {
    private(set) var ranAt: ContinuousClock.Instant?
    func finish(at instant: ContinuousClock.Instant) { ranAt = instant }
}

/// Preserves requested test window widths (such as 1600 pt) on headless CI VMs
/// whose virtual display is 1024 pt wide.
private final class UnconstrainedToolbarTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
#endif
