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

/// Snapshot coverage for the selected inline thread-child row.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Thread inline child row snapshots")
@MainActor
struct ThreadInlineChildRowSnapshotTests {
    @Test("selected child row renders as an inset rounded tile")
    func selectedChildRow() {
        let theme = BrevTheme.brevPaper
        let header = MessageHeader(
            id: "inbox:thread-child",
            threadID: "thread-1",
            folderID: "inbox",
            from: Correspondent(name: "Avery Kim", email: "avery@example.org"),
            subject: "Project update",
            snippet: "The selected child row keeps the same inset selection treatment.",
            date: Date(timeIntervalSince1970: 1_779_960_600),
            isRead: true
        )
        // Pinned "now" so the relative date label cannot drift as wall-clock
        // time passes the fixture date, which used to fail this test daily.
        let view = ThreadInlineChildRow(
            header: header,
            isSelected: true,
            onSelect: {},
            referenceDate: header.date.addingTimeInterval(15 * 86400)
        )
        .frame(width: 360, height: 72)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 72)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 72)),
            named: "selected-child",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("expanded thread visually nests children beneath the parent and separates the next thread",
          arguments: [BrevTheme.brevMonoGrey, BrevTheme.brevMonoLight])
    func expandedThreadStack(theme: BrevTheme) {
        let pinnedNow = Date(timeIntervalSince1970: 1_780_220_000)
        let messageDate = pinnedNow.addingTimeInterval(-3 * 86400)
        let parent = MessageHeader(
            id: "inbox:hcl-parent",
            threadID: "thread-hcl",
            folderID: "inbox",
            from: Correspondent(name: "HCL-051229", email: "hcl@example.org"),
            subject: "Fibaro System - Notification of the battery status",
            snippet: "Warning, device Brannvarsler in room Bad has a low battery.",
            date: messageDate,
            isRead: false
        )
        let firstChild = MessageHeader(
            id: "inbox:hcl-child-1",
            threadID: "thread-hcl",
            folderID: "inbox",
            from: Correspondent(name: "HCL-051229", email: "hcl@example.org"),
            subject: parent.subject,
            snippet: "Warning, device Temperatursensor in room Bad has a low battery.",
            date: messageDate.addingTimeInterval(-300),
            isRead: false
        )
        let secondChild = MessageHeader(
            id: "inbox:hcl-child-2",
            threadID: "thread-hcl",
            folderID: "inbox",
            from: Correspondent(name: "HCL-051229", email: "hcl@example.org"),
            subject: parent.subject,
            snippet: "Warning, device Varmesensor in room Bad has a low battery.",
            date: messageDate.addingTimeInterval(-600),
            isRead: false
        )
        let nextThread = MessageHeader(
            id: "inbox:finn-next",
            threadID: "thread-finn",
            folderID: "inbox",
            from: Correspondent(name: "FINN", email: "finn@example.org"),
            subject: "Nye annonser: guideline",
            snippet: "3 nye treff på ditt lagrede søk i dag.",
            date: messageDate.addingTimeInterval(-900),
            isRead: true
        )

        let view = VStack(spacing: 0) {
            MessageListRow(
                header: parent,
                threadCount: 3,
                isSelected: false,
                isChecked: false,
                isInSelectionMode: false,
                isPinned: false,
                isThreadExpanded: true,
                showAvatar: true,
                previewLineCount: 1,
                fontFamily: .system,
                textSize: .medium,
                density: .compact,
                showsAbsoluteArrivalTime: false,
                sourceContext: nil,
                isBlockedSender: false,
                hasFollowUp: false,
                referenceDate: pinnedNow,
                onActivate: {},
                onToggleCheck: {},
                onToggleThread: {}
            )
            ThreadInlineChildRow(
                header: firstChild,
                isSelected: true,
                position: InlineThreadChildPosition(isFirst: true, isLast: false),
                showAvatar: true,
                onSelect: {},
                fontFamily: .system,
                textSize: .medium,
                density: .compact,
                referenceDate: pinnedNow
            )
            ThreadInlineChildRow(
                header: secondChild,
                isSelected: false,
                position: InlineThreadChildPosition(isFirst: false, isLast: true),
                showAvatar: true,
                onSelect: {},
                fontFamily: .system,
                textSize: .medium,
                density: .compact,
                referenceDate: pinnedNow
            )
            MessageListRow(
                header: nextThread,
                threadCount: 1,
                isSelected: false,
                isChecked: false,
                isInSelectionMode: false,
                isPinned: false,
                isThreadExpanded: false,
                showAvatar: true,
                previewLineCount: 1,
                fontFamily: .system,
                textSize: .medium,
                density: .compact,
                showsAbsoluteArrivalTime: false,
                sourceContext: nil,
                isBlockedSender: false,
                hasFollowUp: false,
                referenceDate: pinnedNow,
                onActivate: {},
                onToggleCheck: {},
                onToggleThread: {}
            )
            Spacer(minLength: 0)
        }
        .frame(width: 400, height: 248)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 400, height: 248)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 400, height: 248)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "expanded-thread-\(theme.id)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
