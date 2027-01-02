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
    @Test("Compact search keeps its query while the editor and placeholder resize")
    func compactSearchSizing() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = MessageListSearchField(text: .constant("Oslo"), prompt: "Search")
            .frame(width: 300)
            .brevPreferenceStore(defaults)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.layoutIfNeeded()
        let field = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        #expect(field.bounds.height == 40)
        defaults.set("compact", forKey: MailboxViewPreferenceKey.listDensity)
        let compact = MailListTypography(density: .compact)
        for size in [MailboxTextSize.medium, .small, .large] {
            defaults.set(size.rawValue, forKey: MailboxViewPreferenceKey.textSize)
            let expected = compact.sender(size)
            await Self.waitUntil(in: window) { field.bounds.height == 32 && field.font?.pointSize == expected }
            #expect(field.bounds.height == 32)
            #expect(field.font?.pointSize == expected)
            let prompt = try #require(field.placeholderAttributedString)
            #expect(prompt.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == field.font)
            #expect(field.stringValue == "Oslo")
        }
        defaults.set("comfortable", forKey: MailboxViewPreferenceKey.listDensity)
        await Self.waitUntil(in: window) { field.bounds.height == 40 }
        #expect(field.bounds.height == 40)
        #expect(field.font?.pointSize == 15)
    }

    @Test("Escape invokes onCancel only when the macOS search field is already empty")
    func escapeCancelsOnlyWhenEmpty() throws {
        var text = "peanuts"
        var cancelCount = 0
        let view = MessageListSearchField(
            text: Binding(get: { text }, set: { text = $0 }),
            prompt: "Search",
            onCancel: { cancelCount += 1 }
        )
        .frame(width: 280, height: 40)

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 280, height: 40)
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

    @Test("Clearing search keeps rows in place until the outside click has been delivered")
    func outsideClickFinishesBeforeCollapse() async throws {
        var ended = false
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            MessageListSearchField(text: .constant(""), prompt: "Search", onEndEditing: { ended = true })
            Color.clear.frame(height: 100)
        }.frame(width: 300))
        let window = NSWindow(
            contentRect: CGRect(x: -10000, y: -10000, width: 300, height: 140),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.firstView(of: NSSearchField.self, in: host))
        let point = CGPoint(x: 120, y: field.convert(field.bounds, to: nil).minY - 40)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            NSApp.sendEvent(event)
            if type == .leftMouseDown {
                #expect(!ended)
            }
        }
        await Self.waitUntil(in: window) { ended }
        #expect(ended)
    }

    @Test("in-pane search starts visible, collapses on Escape and reopens inside the mail list column")
    func inPaneSearchBarMountsOverMailListColumn() async throws {
        let suiteName = "MacListSearchBar-\(UUID().uuidString)"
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
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }

        await Self.waitUntil(in: window) {
            !Self.splitViewSeparatorIndices(in: window.toolbar?.items ?? []).isEmpty
                && Self.sortedMailColumns(in: host.view).count >= 3
        }

        let initialField = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        #expect(initialField.stringValue.isEmpty)
        #expect(initialField.bounds.height == 40)
        #expect(initialField.toolTip == String(localized: "Search, like “from Maya last week”", bundle: .module))
        navigation.selectUnifiedInbox()
        let inbox = String(localized: "Search inbox", bundle: .module)
        await Self.waitUntil(in: window) {
            initialField.placeholderAttributedString?.string == inbox
        }
        let placeholder = try #require(initialField.placeholderAttributedString)
        #expect(placeholder.string == inbox)
        #expect(placeholder.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == initialField.font)
        let cell = try #require(initialField.cell as? NSSearchFieldCell)
        let magnifier = try #require(cell.searchButtonCell?.image)
        #expect(magnifier.size.height >= 18)
        let handled = initialField.delegate?.control?(
            initialField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(handled == true)
        await Self.waitUntil(in: window) {
            Self.firstView(of: NSSearchField.self, in: host.view) == nil
        }
        #expect(Self.firstView(of: NSSearchField.self, in: host.view) == nil)

        // Verify Search lives in the mail list toolbar section (strictly to the
        // left of the list|reader divider) and never in the reader toolbar
        // section. macOS 15 omits the leading sidebar tracking separator from
        // toolbar.items when hosted in NSHostingController, while macOS 26
        // includes it; matching the first separator after the list controls
        // covers both releases consistently.
        let toolbarItems = window.toolbar?.items ?? []
        let separatorIndices = Self.splitViewSeparatorIndices(in: toolbarItems)
        let listControlsIndex = try #require(toolbarItems.firstIndex { item in
            Self.containsSearchAccessibilityElement(in: item.view)
                || item.label.localizedCaseInsensitiveContains("search")
                || (item.toolTip ?? "").localizedCaseInsensitiveContains("search")
        })
        let listReaderSeparatorIndex = try #require(separatorIndices.first { $0 > listControlsIndex })
        let readerAndInspectorItems = toolbarItems[(listReaderSeparatorIndex + 1)...]
        #expect(!readerAndInspectorItems.contains { item in
            Self.containsSearchAccessibilityElement(in: item.view)
                || item.label.localizedCaseInsensitiveContains("search")
                || (item.toolTip ?? "").localizedCaseInsensitiveContains("search")
        })

        // Open the collapsible bar through the Edit > Search Mail command path
        // (avoiding synthetic NSEvent mouse clicks that enter modal AppKit tracking
        // loops on headless macOS CI runners).
        navigation.requestSearchFocus()

        await Self.waitUntil(in: window) {
            Self.firstView(of: NSSearchField.self, in: host.view) != nil
        }

        let searchField = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        let fieldFrameInWindow = searchField.convert(searchField.bounds, to: nil)
        let columnsAfterOpen = Self.sortedMailColumns(in: host.view)
        #expect(columnsAfterOpen.count >= 3)
        if columnsAfterOpen.count >= 3 {
            let sidebarFrame = columnsAfterOpen[0].convert(columnsAfterOpen[0].bounds, to: nil)
            let listColumnFrame = columnsAfterOpen[1].convert(columnsAfterOpen[1].bounds, to: nil)
            let readerColumnFrame = columnsAfterOpen[2].convert(columnsAfterOpen[2].bounds, to: nil)
            #expect(fieldFrameInWindow.minX >= sidebarFrame.maxX - 2)
            #expect(fieldFrameInWindow.maxX <= listColumnFrame.maxX + 2)
            #expect(fieldFrameInWindow.maxX <= readerColumnFrame.minX + 2)
        }

        // Type a query into the field and verify the bar stays open and updates state.
        searchField.stringValue = "Hemsedal"
        searchField.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: searchField)
        )
        await Self.waitUntil(in: window) {
            navigation.searchText == "Hemsedal"
        }

        #expect(navigation.searchText == "Hemsedal")
        #expect(Self.firstView(of: NSSearchField.self, in: host.view) != nil)
    }

    @Test("Standalone browsers fill the workspace and return to three columns for mail")
    func browserColumns() async throws {
        let suiteName = "BrowserColumns-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let navigation = MailNavigationState()
        let root = BrevMailRootView(testingBackend: MockBackend(), navigation: navigation,
                                    settingsStore: SettingsPersistenceStore(defaults: defaults), onChangeTheme: { _ in })
            .brevTheme(.brevMonoDark).brevPreferenceStore(defaults)
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        await Self.waitUntil(in: window) { Self.sortedMailColumns(in: host.view).count == 3 }
        navigation.selectAllAttachmentsSmartView()
        await Self.waitUntil(in: window) { Self.sortedMailColumns(in: host.view).count == 2 }
        let field = try #require(Self.firstView(of: NSSearchField.self, in: host.view))
        #expect(field.bounds.height == 32)
        #expect(field.bounds.width > 600)
        navigation.selectSubscriptionsSmartView()
        await Self.waitUntil(in: window) {
            Self.firstView(of: NSSearchField.self, in: host.view) == nil
                && Self.sortedMailColumns(in: host.view).count == 2
        }
        #expect(Self.firstView(of: NSSearchField.self, in: host.view) == nil)
        #expect(Self.sortedMailColumns(in: host.view).count == 2)
        navigation.selectSnoozedSmartView()
        await Self.waitUntil(in: window) { Self.sortedMailColumns(in: host.view).count == 3 }
        #expect(Self.sortedMailColumns(in: host.view).count == 3)
        _ = try await MailHostedControl.element(in: window, containing: "Snooze a message to keep it here")
        #expect(MailHostedControl.find(in: host.view, containing: "No message selected") == nil)
        #expect(MailHostedControl.find(in: host.view, containing: "Choose a conversation from the list") == nil)
    }

    @Test("Mail settles after its window was resized in Calendar", arguments: [(960, 1440), (1440, 960)] as [(CGFloat, CGFloat)])
    func resizedOutsideMail(before: CGFloat, after: CGFloat) async throws {
        let suiteName = "ResizedOutsideMail-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let navigation = MailNavigationState()
        let route = BrevWorkspaceRoute()
        let workspace = BrevWorkspace(
            route: route, selection: Binding(get: { route.section }, set: { route.open($0) }),
            organizer: { _ in AnyView(Color.clear) }
        )
        let root = BrevMailRootView(testingBackend: MockBackend(), navigation: navigation,
                                    settingsStore: SettingsPersistenceStore(defaults: defaults), onChangeTheme: { _ in })
            .environment(\.brevWorkspace, workspace)
            .brevTheme(.brevMonoDark).brevPreferenceStore(defaults)
        let host = NSHostingController(rootView: root)
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: before, height: 740))
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        await Self
            .waitUntil(in: window) { Self.sortedMailColumns(in: host.view).count == 3 && navigation.selectedMessageID != nil }
        #expect(navigation.selectedMessageID != nil)
        route.open(.calendar)
        await Self.waitUntil(in: window) { Self.sortedMailColumns(in: host.view).isEmpty }
        window.setContentSize(NSSize(width: after, height: 740))
        try await Task.sleep(for: .milliseconds(200))
        route.open(.mail)
        await Self.waitUntil(in: window) { Self.sortedMailColumns(in: host.view).count >= 3 }
        try await Task.sleep(for: .milliseconds(700))

        // The AI Sidebar changed mode while the columns were being built. The system reported
        // that as the user's own choice, and in the app the two kept undoing each other.
        #expect(defaults.object(forKey: "mail.aiSidebar.presented") == nil)
    }

    @Test("Mailboxes that finish loading leave Subscriptions and the assistant open", arguments: [
        MailNavigationState.subscriptionsSmartViewFolderID, MailNavigationState.assistantDestinationFolderID
    ])
    func lateMailboxLoadKeepsDestination(folderID: String) async throws {
        let suiteName = "LateMailboxLoad-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let navigation = MailNavigationState()
        let backend = HeldMailboxesBackend()
        let root = BrevMailRootView(testingBackend: backend, navigation: navigation,
                                    settingsStore: SettingsPersistenceStore(defaults: defaults), onChangeTheme: { _ in })
            .brevTheme(.brevMonoDark).brevPreferenceStore(defaults)
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        await Self.waitUntil(in: window) { backend.isWaiting }
        #expect(backend.isWaiting)
        navigation.selectSmartView(folderID: folderID)
        backend.release()
        await Self.waitUntil(in: window) { backend.folderLoads > 0 }
        #expect(backend.folderLoads > 0)
        // Give the loaded mailboxes time to reach the view.
        await Self.waitUntil(in: window, maxSteps: 25) { navigation.browsingFolderID != folderID }
        #expect(navigation.browsingFolderID == folderID)
        #expect(Self.sortedMailColumns(in: host.view).count == 2)
    }

    private static func waitUntil(
        in window: NSWindow,
        maxSteps: Int = 80,
        condition: () -> Bool
    ) async {
        for _ in 0 ..< maxSteps {
            window.layoutIfNeeded()
            if condition() {
                return
            }
            // Flush one non-blocking RunLoop turn then suspend off @MainActor so
            // sibling Swift Concurrency tests on @MainActor are never starved.
            flushMainRunLoopOnce()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func flushMainRunLoopOnce() {
        RunLoop.main.run(mode: .default, before: .distantPast)
    }

    private static func splitViewSeparatorIndices(in items: [NSToolbarItem]) -> [Int] {
        items.enumerated().compactMap { index, item in
            let raw = item.itemIdentifier.rawValue
            let isSeparator = item is NSTrackingSeparatorToolbarItem
                || raw.localizedCaseInsensitiveContains("splitViewSeparator")
                || raw.localizedCaseInsensitiveContains("trackingSeparator")
            return isSeparator ? index : nil
        }
    }

    private static func sortedMailColumns(in root: NSView?) -> [NSView] {
        guard let splitView = mailColumnsSplitView(in: root) else { return [] }
        // Sort by trailing edge because macOS 26 floats the sidebar wrapper at
        // minX = 0 over the list column wrapper whose frame also begins at 0.
        return splitView.subviews
            .filter { $0.frame.width > 120 && $0.frame.height > 400 }
            .sorted { $0.frame.maxX < $1.frame.maxX }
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
}

/// Holds the first mailbox load until the test releases it.
@MainActor
private final class HeldMailboxesBackend: MailBackend {
    nonisolated let account = BrevAccount.preview
    nonisolated let capabilities: BackendCapabilities = []
    private(set) var folderLoads = 0
    private var isReleased = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var isWaiting: Bool { !waiting.isEmpty }

    func release() {
        isReleased = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func mailboxes() async throws -> [Mailbox] {
        if !isReleased { await withCheckedContinuation { waiting.append($0) } }
        return [Mailbox(id: account.id, email: account.emailAddress, displayName: account.displayName, isPrimary: true)]
    }

    func folders() async throws -> [Folder] {
        folderLoads += 1
        return MockBackend.previewFolders
    }

    func connect() async throws {}
    func disconnect() async {}
    func refresh(folder _: Folder) async throws {}
    func messages(in _: Folder, pageToken _: String?) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        ([], nil)
    }

    func body(for messageID: String) async throws -> MessageBody { MessageBody(messageID: messageID) }
    func setRead(_: Bool, for _: [String]) async throws {}
    func setFlagged(_: Bool, for _: [String]) async throws {}
    func move(messageIDs _: [String], to _: Folder) async throws {}
    func delete(messageIDs _: [String]) async throws {}
    func save(draft: Draft) async throws -> Draft { draft }
    func discard(draftID _: String) async throws {}
    func send(draft _: Draft) async throws -> SendResult { SendResult(sentMessageID: "sent") }
    func search(_: SearchQuery) async throws -> [MessageHeader] { [] }
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        throw MailBackendError.notFound(id: attachmentID)
    }

    func replyToCalendarInvite(messageID _: String, response _: AttendeeState) async throws {}
    nonisolated func subscribeToChanges() -> AsyncStream<MailEvent> { AsyncStream { $0.finish() } }
}
#endif
