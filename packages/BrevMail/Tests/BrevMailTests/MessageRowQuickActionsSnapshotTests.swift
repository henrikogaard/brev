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

/// Hover quick-triage chrome on macOS message rows. The bar normally needs a
/// live pointer, so these rows force it on with `showsWithoutHover`.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baselines.
@Suite("Message row quick-action snapshots")
@MainActor
struct MessageRowQuickActionsSnapshotTests {
    private static let size = CGSize(width: 420, height: 236)

    @Test("hover bar covers the trailing date, stops before the thread chevron and keeps row text in place",
          arguments: [BrevTheme.brevMonoLight, BrevTheme.brevMonoDark, BrevTheme.brevPaper])
    func hoveredRows(theme: BrevTheme) {
        let now = Date(timeIntervalSince1970: 1_780_220_000)
        let parent = Self.header(id: "parent", thread: "t", sender: "Avery Kim", isRead: false, date: now - 3600)
        let child = Self.header(id: "child", thread: "t", sender: "Jordan Lee", isRead: true, date: now - 7200)
        let selected = Self.header(id: "single", thread: "s", sender: "FINN", isRead: true, date: now - 86400)
        let forced = MessageRowQuickActions(
            actions: MessageRowQuickActions.available(canArchive: true),
            isEnabled: true,
            perform: { _ in },
            showsWithoutHover: true
        )
        let noArchive = MessageRowQuickActions(
            actions: MessageRowQuickActions.available(canArchive: false),
            isEnabled: true,
            perform: { _ in },
            showsWithoutHover: true
        )

        let view = VStack(spacing: 0) {
            Self.row(parent, threadCount: 2, isSelected: false, now: now)
                .withQuickActions(forced)
            ThreadInlineChildRow(
                header: child,
                isSelected: false,
                position: .only,
                showAvatar: true,
                onSelect: {},
                fontFamily: .system,
                textSize: .medium,
                density: .comfortable,
                referenceDate: now,
                quickActions: forced
            )
            Self.row(selected, threadCount: 1, isSelected: true, now: now)
                .withQuickActions(noArchive)
            Spacer(minLength: 0)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(origin: .zero, size: Self.size)

        assertSnapshot(
            of: organizerImage(of: host, size: Self.size),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "hovered-rows-\(theme.id)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func row(_ header: MessageHeader, threadCount: Int, isSelected: Bool, now: Date) -> MessageListRow {
        MessageListRow(
            header: header,
            threadCount: threadCount,
            isSelected: isSelected,
            isChecked: false,
            isInSelectionMode: false,
            isPinned: false,
            isThreadExpanded: threadCount > 1,
            showAvatar: true,
            previewLineCount: 1,
            fontFamily: .system,
            textSize: .medium,
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: nil,
            isBlockedSender: false,
            hasFollowUp: false,
            referenceDate: now,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
    }

    private static func header(id: String, thread: String, sender: String, isRead: Bool, date: Date) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: thread,
            folderID: "inbox",
            from: Correspondent(name: sender, email: "\(id)@example.org"),
            subject: "Quarterly planning notes",
            snippet: "The hover bar sits over the date so this preview line never moves.",
            date: date,
            isRead: isRead
        )
    }
}
#endif
