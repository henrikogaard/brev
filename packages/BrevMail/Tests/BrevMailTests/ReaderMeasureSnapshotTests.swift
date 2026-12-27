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
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

// The two supported renderers rasterize text and native glyphs differently.
// Keep strict pixel comparisons for the fixtures where that difference is visible.
func mailChromeSnapshotName(_ name: String) -> String {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 ? "macOS26-" + name : name
}

@Suite("Reader measure snapshots")
@MainActor
struct ReaderMeasureSnapshotTests {
    private struct Workspace: View {
        let navigation: MailNavigationState
        let measure: (CGFloat) -> Void
        @State private var visibility = NavigationSplitViewVisibility.all

        var body: some View {
            NavigationSplitView(columnVisibility: $visibility) {
                Color.clear.navigationSplitViewColumnWidth(190)
            } content: {
                Color.clear.navigationSplitViewColumnWidth(250)
            } detail: {
                Color.clear
                    .background(ReaderListCollapse(focused: navigation.isReadingFocused))
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measure($0) }
            }
            .modifier(ReaderFocusVisibility(visibility: $visibility, focused: navigation.isReadingFocused, columns: 3))
            .frame(width: 1060, height: 600)
        }
    }

    @Test("Focus uses the full split width and restores both mail columns")
    func workspaceFocus() async throws {
        let navigation = MailNavigationState(selectedMessageID: "order")
        var width: CGFloat = 0
        let host = NSHostingController(rootView: Workspace(navigation: navigation) { width = $0 })
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0 ..< 100 where !(500 ... 700).contains(width) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let initial = width
        #expect((500 ... 700).contains(initial))
        navigation.isReadingFocused = true
        for _ in 0 ..< 100 where width < 1050 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(width >= 1050)
        navigation.isReadingFocused = false
        for _ in 0 ..< 100 where abs(width - initial) > 1 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(abs(width - initial) <= 1)
    }

    @Test("Reader controls reveal history, open Find and restore the workspace")
    func focusReading() async throws {
        let navigation = MailNavigationState(selectedMessageID: "invoice")
        navigation.isReadingFocused = true
        let style = MessageBodyStyle.resolve(theme: .brevMonoDark, fontFamily: .system, textSize: .medium,
                                             renderingMode: .dark, bodyInsetPoints: 0)
        let text = "Your order is on its way.\n\nDelivery is scheduled for Monday.\n\n"
            + String(repeating: "> An earlier reply in the conversation.\n", count: 8)
        var reported: [ReaderMatchGroup] = []
        let view = ScrollView {
            PlainReaderBody(text: text, revision: 1, style: style)
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onPreferenceChange(ReaderMatchPreference.self) { reported = $0 }
        .modifier(ReaderTools(navigation: navigation, initialQuery: "earlier"))
        .frame(width: 460, height: 400)
        .background(BrevTheme.brevMonoDark.bgPrimary.color)
        .brevTheme(.brevMonoDark).environment(\.colorScheme, .dark)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        // Find depends on SwiftUI appearance tasks. Give the host a display
        // pass on screen without making the test window key.
        window.center()
        window.orderFront(nil)
        window.display()
        defer { window.close() }
        let reveal = try await MailHostedControl.element(in: window, containing: "Show quoted text", role: .button)
        #expect(reveal.press())
        let hide = try await MailHostedControl.element(in: window, containing: "Hide quoted text", role: .button)
        #expect(hide.press())
        let find = try await MailHostedControl.element(in: window, containing: "Find in Message", role: .button)
        #expect(find.press())
        let done = try await MailHostedControl.element(in: window, containing: "Done", role: .button)
        #expect(navigation.isFindingInMessage)
        // Seed the same state the field edits. A non-key test window
        // cannot reliably dispatch field-editor events on macOS 26.
        func findField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { findField(in: $0) }.first
        }
        let field = try #require(findField(in: host.view))
        #expect(field.stringValue == "earlier")
        // Let the reader finish unfolding and matching before walking the
        // accessibility tree. Check the body and the toolbar independently.
        let deadline = ContinuousClock.now + .seconds(5)
        while ReaderMatchList(query: "earlier", groups: reported) == nil, ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(reported.map(\.count) == [0, 8])
        let next = try await MailHostedControl.element(in: window, containing: "Next match", role: .button)
        let previous = try await MailHostedControl.element(in: window, containing: "Previous match", role: .button)
        let count = try await MailHostedControl.element(in: window, containing: "1 of 8")
        #expect(count.frame.maxX <= previous.frame.minX)
        #expect(previous.frame.maxX <= next.frame.minX)
        #expect(next.press())
        _ = try await MailHostedControl.element(in: window, containing: "2 of 8")
        #expect(previous.press())
        _ = try await MailHostedControl.element(in: window, containing: "1 of 8")
        #expect(done.press())
        let exit = try await MailHostedControl.element(in: window, containing: "Exit Focus Reading", role: .button)
        #expect(exit.press())
        #expect(!navigation.isFindingInMessage)
        #expect(!navigation.isReadingFocused)
    }

    @Test("Flagged empty state and account retry remain readable in both appearances", arguments: [false, true])
    func emptyFlaggedFolder(dark: Bool) {
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = HStack(spacing: 0) {
            VStack(alignment: .leading) {
                Spacer()
                MailSyncRetryNotice(notice: .init(
                    phase: .recoverableFailure, title: "Sync interrupted", message: "Provider is temporarily unavailable.",
                    style: .warning, showsDeterminateProgress: false, progressCompleted: nil, progressTotal: nil,
                    progressFraction: nil, action: .retry, accessibilityLabel: "Sync interrupted."
                ), accountName: "inbox@example.test", onRetry: {})
                    .padding(12)
            }
            .frame(width: 208, alignment: .leading)
            Divider()
            MessageListEmptyStateView(status: MessageListPresentation.emptyStatus(searchText: "", folderRole: .starred))
        }
        .frame(width: 520, height: 240)
        .background(theme.bgPrimary.color).brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 520, height: 240)),
            named: mailChromeSnapshotName(dark ? "dark" : "light"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
    }

    @Test("the desktop reader aligns sender, warning and quoted text", arguments: [false, true])
    func messageWithReplyAddressWarning(dark: Bool) {
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let header = MessageHeader(
            id: "order", threadID: "order", folderID: "inbox",
            from: Correspondent(name: "Paper Shop", email: "orders@paper.example"),
            replyTo: [Correspondent(email: "orders@different.example")],
            to: [Correspondent(email: "reader@example.test")],
            subject: "Order confirmation", snippet: "Your notebook is on its way.",
            date: .distantPast, isRead: true
        )
        let body = MessageBody(messageID: header.id, plainText: """
        Your notebook is on its way.

        The package contains one ruled notebook and a set of refill pages.
        You can reply with your order number if you need a copy of the receipt.

        > Please include the refill pages.
        """)
        let view = MessageDetailView(backend: MockBackend(), header: header, preloadedBody: body)
            .frame(width: 680, height: 480)
            .background(theme.bgPrimary.color).brevTheme(theme)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 680, height: 480)),
            named: mailChromeSnapshotName(dark ? "dark" : "light"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
    }

    @Test("a narrow reader shortens the date before a long sender name")
    func narrowSenderRow() {
        let theme = BrevTheme.brevMonoLight
        let sent = Date(timeIntervalSince1970: 1_781_092_800) // June 10, 2026, midday
        let header = MessageHeader(
            id: "garage", threadID: "garage", folderID: "inbox",
            from: Correspondent(name: "Harbour View Residents", email: "board@harbourview-residents.example"),
            to: [Correspondent(email: "reader@example.test")],
            subject: "Garage door remotes", snippet: "Bring your remote.",
            date: sent, isRead: true
        )
        let body = MessageBody(messageID: header.id, plainText: "Bring your remote to the meeting on Thursday.")
        let view = MessageDetailView(backend: MockBackend(), header: header, preloadedBody: body)
            .environment(\.messageReaderReferenceDate, sent.addingTimeInterval(30 * 86400))
            .frame(width: 520, height: 220)
            .background(theme.bgPrimary.color).brevTheme(theme)
            .environment(\.colorScheme, .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 520, height: 220)),
            named: "light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
    }

    @Test("The actual plain reader stops widening at the font-scaled reading measure", arguments: [false, true])
    func plainBodyMeasure(compact: Bool) {
        let text = String(repeating: "A line of text that wraps across a wide mailbox. ", count: 30)
        for scale: CGFloat in [1, 1.5] {
            let style = MessageBodyStyle.resolve(theme: .brevMonoLight, fontFamily: .system, textSize: .medium,
                                                 renderingMode: .original, bodyInsetPoints: 0, bodyScale: scale)
            func height(at width: CGFloat) -> CGFloat {
                let body = PlainReaderBody(text: text, revision: 1, style: style, compactSpacing: compact)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .brevTheme(.brevMonoLight)
                return NSHostingView(rootView: body).fittingSize.height
            }
            let atLimit = height(at: style.maximumReadingWidth)
            #expect(height(at: 320) > atLimit)
            #expect(height(at: 1400) == atLimit)
        }
    }

    @Test("plain reading column stays leading aligned at narrow/wide widths and scaled typography", arguments: [0, 1, 2, 3])
    func readingColumn(variant: Int) {
        let name = ["narrow-light", "wide-light", "wide-dark", "scaled-typography"][variant]
        let width: CGFloat = variant == 0 ? 320 : 1200
        let dark = variant == 2
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let style = MessageBodyStyle.resolve(theme: theme, fontFamily: .system, textSize: .medium,
                                             renderingMode: .original, bodyInsetPoints: 0, bodyScale: variant == 3 ? 2 : 1)
        let text = String(
            repeating: "A clear reading column keeps each line comfortable without changing the sender's words. ",
            count: 10
        )
        let view = ScrollView {
            Text(text).font(style.swiftUIBodyFont).foregroundStyle(theme.textPrimary.color)
                .modifier(MessageReadingColumn(style: style)).padding(24)
        }
        .frame(width: width, height: 480)
        .background(theme.bgPrimary.color).brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: width, height: 480)),
            named: mailChromeSnapshotName(name),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
    }
}
#endif
