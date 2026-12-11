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
            as: .image(size: CGSize(width: 520, height: 240)),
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
            as: .image(size: CGSize(width: 680, height: 480)),
            named: mailChromeSnapshotName(dark ? "dark" : "light"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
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
            as: .image(size: CGSize(width: width, height: 480)),
            named: mailChromeSnapshotName(name),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never
        )
    }
}
#endif
