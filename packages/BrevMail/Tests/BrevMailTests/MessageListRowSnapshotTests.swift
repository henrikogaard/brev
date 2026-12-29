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

/// Snapshot coverage for the top-level macOS message-list row.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Message list row snapshots")
@MainActor
struct MessageListRowSnapshotTests {
    @Test("The Delete button delivers the presented message after dismissal")
    func confirmDelete() async throws {
        let state = MessageListDialogState()
        let header = MessageHeader(id: "target", threadID: "conversation", folderID: "inbox",
                                   from: Correspondent(email: "sender@example.org"), subject: "Report",
                                   snippet: "", date: .distantPast)
        var confirmed: [MessageHeader.ID] = []
        let view = MessageListDialogsHost(
            dialogState: state, allFolders: [], workflowSourceID: nil,
            resolveHeader: { $0 == header.id ? header : nil },
            bulkDeleteConfirmation: { MailDeleteConfirmation() }, onConfirmDelete: { message in
                Task { @MainActor in
                    await Task.yield()
                    confirmed.append(message.id)
                }
            }, onConfirmBulkPermanentDelete: {}, onConfirmBlockSender: { _ in }, onConfirmSnooze: { _ in },
            onConfirmNewLabel: { _, _ in }
        ).frame(width: 400, height: 300)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        state.pendingDeleteHeaderID = header.id
        for _ in 0 ..< 100 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let sheet = try #require(window.attachedSheet)
        let button = try await MailHostedControl.element(in: sheet, containing: "Delete", role: .button)
        // AppKit can return false as the alert closes. Verify delivery and dismissal directly.
        _ = button.press()
        for _ in 0 ..< 100 where window.attachedSheet != nil || confirmed.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(window.attachedSheet == nil)
        #expect(state.pendingDeleteHeaderID == nil)
        #expect(confirmed == [header.id])
    }

    @Test("category tabs use plain labels and a pill selection", arguments: [false, true])
    func categoryTabs(dark: Bool) {
        let theme = dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight
        let view = InboxCategoryBar(activeCategory: .constant(.primary))
            .frame(width: 520, height: 34)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 520, height: 34)),
            named: dark ? "category-tabs-dark" : "category-tabs-light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// Every category stays in reach in a narrow list: the names go, never the tabs.
    @Test("narrow category tabs drop names before tabs", arguments: [380, 220])
    func narrowCategoryTabs(width: Int) {
        let theme = BrevTheme.brevMonoLight
        let size = CGSize(width: width, height: 34)
        let view = InboxCategoryBar(activeCategory: .constant(.promotions))
            .frame(width: size.width, height: size.height)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, .light)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size),
            named: "category-tabs-\(width)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("mailbox header shows title and account context")
    func mailboxHeader() {
        let theme = BrevTheme.brevSlate
        let view = MailListTitle(title: "Inbox", context: "Personal")
            .frame(width: 360, height: 56)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)

        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 56)),
            named: "mailbox-title",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("read message row keeps the sender above a quieter subject")
    func readMessageSender() {
        let theme = BrevTheme.brevSlate
        let header = MessageHeader(
            id: "inbox:sender-emphasis",
            threadID: "thread-sender-emphasis",
            folderID: "inbox",
            from: Correspondent(name: "Henrik Øgård", email: "henrik@example.org"),
            subject: "Thread list typography",
            snippet: "The revised notes are ready for your next review.",
            date: .distantPast,
            isRead: true
        )
        let view = MessageListRow(
            header: header,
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
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: nil,
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 360, height: 84)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 84)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 84)),
            named: mailChromeSnapshotName("read-subject-emphasis"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// ADR-0078 §5: an attachment-only search hit renders "Found in <name>"
    /// beneath the subject.
    @Test("search hit from attachment content shows the match badge")
    func attachmentMatchBadge() {
        let theme = BrevTheme.brevSlate
        let header = MessageHeader(
            id: "inbox:attachment-match",
            threadID: "thread-attachment-match",
            folderID: "inbox",
            from: Correspondent(name: "Ingrid Sæther", email: "ingrid@example.org"),
            subject: "Q3 paperwork",
            snippet: "The badge reports the matched attachment, not the subject.",
            date: .distantPast,
            isRead: true
        )
        let view = MessageListRow(
            header: header,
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
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: nil,
            matchedAttachmentName: "ledger-2026.pdf",
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 360, height: 96)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 96)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 96)),
            named: mailChromeSnapshotName("attachment-match-badge"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// Reproduces the narrow-column case ADR-0023 flags as a truncation risk:
    /// the widest absolute arrival label, a long sender, and a thread badge all
    /// competing inside the 280-point minimum message-list width. The timestamp
    /// must stay on one line, moving below the sender when necessary.
    @Test("narrow rows keep the arrival timestamp on a single line")
    func narrowRowKeepsTimestampOnOneLine() {
        let theme = BrevTheme.brevSlate
        let header = MessageHeader(
            id: "inbox:narrow-timestamp",
            threadID: "thread-narrow-timestamp",
            folderID: "inbox",
            from: Correspondent(name: "Marcus Rodriguez-Whitfield", email: "marcus@example.org"),
            subject: "Re: Friday standup notes and the mailbox overview review",
            snippet: "Can we pull the UI polish forward so it lands with the sync work?",
            date: Self.differentYearDate,
            isRead: false
        )
        let view = MessageListRow(
            header: header,
            threadCount: 4,
            isSelected: false,
            isChecked: false,
            isInSelectionMode: false,
            isPinned: false,
            isThreadExpanded: false,
            showAvatar: true,
            previewLineCount: 1,
            fontFamily: .system,
            textSize: .medium,
            density: .comfortable,
            showsAbsoluteArrivalTime: true,
            sourceContext: nil,
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 280, height: 100)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 280, height: 100)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 280, height: 100)),
            named: mailChromeSnapshotName("narrow-single-line-timestamp"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// Unread rows must differ from read rows by more than the 8-point dot: the
    /// subject carries weight and primary colour so the state survives a glance.
    @Test("unread rows emphasise the subject alongside the dot")
    func unreadRowEmphasisesSubject() {
        assertRow(named: "unread-subject-emphasis", isRead: false, isSelected: false)
    }

    /// Selected rows tint with the accent while the window is active, instead of
    /// the neutral fill macOS reserves for inactive windows.
    @Test("selected rows keep opaque contrast in an active window")
    func selectedRowTintsWithAccent() {
        assertRow(named: "selected-accent-tint", isRead: true, isSelected: true)
    }

    /// Gmail-labelled rows show user labels as chips under the subject and
    /// collapse the remainder into "+N"; system labels never render.
    @Test("labelled rows show user label chips with overflow")
    func labelledRowShowsChips() {
        let theme = BrevTheme.brevSlate
        let header = MessageHeader(
            id: "inbox:gmail-labels",
            threadID: "thread-gmail-labels",
            folderID: "inbox",
            from: Correspondent(name: "Priya Sharma", email: "priya@example.org"),
            subject: "Mailbox overview review",
            snippet: "Done — ready for your pass whenever you have a moment.",
            date: .distantPast,
            isRead: true,
            labels: ["\\Inbox", "Work", "Receipts/2026", "\\Important", "Travel"]
        )
        let view = MessageListRow(
            header: header,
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
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: nil,
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 360, height: 100)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 100)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 100)),
            named: mailChromeSnapshotName("gmail-label-chips"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact rows keep sender, subject and one preview without label clutter")
    func compactRowKeepsPrimaryMailIdentity() {
        let theme = BrevTheme.brevSlate
        let header = MessageHeader(
            id: "inbox:compact-row",
            threadID: "thread-compact-row",
            folderID: "inbox",
            from: Correspondent(name: "Marcus Rodriguez-Whitfield", email: "marcus@example.org"),
            subject: "Friday standup notes and the mailbox overview review",
            snippet: "One preview line stays visible; provider labels stay hidden on a compact phone row.",
            date: .distantPast,
            isRead: false,
            isFlagged: true,
            hasAttachments: true,
            labels: ["Work", "Receipts/2026", "Travel"]
        )
        let view = MessageListRow(
            header: header,
            threadCount: 2,
            isSelected: false,
            isChecked: false,
            isInSelectionMode: false,
            isPinned: false,
            isThreadExpanded: false,
            showAvatar: true,
            // This fixed-height reference shows the phone's one-line default.
            // Two lines need a taller row now that the list reserves their space.
            previewLineCount: 1,
            isCompactWidth: true,
            fontFamily: .system,
            textSize: .medium,
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: "All Inboxes",
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 320, height: 112)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 112)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 320, height: 112)),
            named: mailChromeSnapshotName("compact-primary-hierarchy"),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Mono Grey captures unread, selected, inactive and disabled rows", arguments: [0, 1, 2, 3])
    func monoGreyStates(variant: Int) {
        assertRowState(named: "mono-grey-\(variant)", isRead: variant != 0, isSelected: variant != 0,
                       theme: .brevMonoGrey, active: variant != 2, enabled: variant != 3, testName: #function)
    }

    private func assertRow(named name: String, isRead: Bool, isSelected: Bool) {
        // Existing reference filenames include this helper's signature.
        assertRowState(named: name, isRead: isRead, isSelected: isSelected,
                       theme: .brevSlate, active: true, enabled: true, testName: #function)
    }

    private func assertRowState(named name: String, isRead: Bool, isSelected: Bool,
                                theme: BrevTheme, active: Bool, enabled: Bool, testName: String) {
        let header = MessageHeader(
            id: "inbox:\(name)",
            threadID: "thread-\(name)",
            folderID: "inbox",
            from: Correspondent(name: "Priya Sharma", email: "priya@example.org"),
            subject: "Mailbox overview review",
            snippet: "Done — ready for your pass whenever you have a moment.",
            date: .distantPast,
            isRead: isRead
        )
        let view = MessageListRow(
            header: header,
            threadCount: 1,
            isSelected: isSelected,
            isChecked: false,
            isInSelectionMode: false,
            isPinned: false,
            isThreadExpanded: false,
            showAvatar: true,
            previewLineCount: 1,
            fontFamily: .system,
            textSize: .medium,
            density: .comfortable,
            showsAbsoluteArrivalTime: false,
            sourceContext: nil,
            isBlockedSender: false,
            hasFollowUp: false,
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
        .frame(width: 360, height: 84)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.controlActiveState, active ? .active : .inactive)
        .disabled(!enabled)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 84)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 360, height: 84)),
            named: mailChromeSnapshotName(name),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : .never,
            testName: testName
        )
    }

    /// Mid-year 2025 in UTC so the absolute label deterministically renders its
    /// longest form (date, year, and time) in every plausible test time zone,
    /// and stays in a prior year relative to any future test run.
    private static let differentYearDate = DateComponents(
        calendar: Calendar(identifier: .gregorian),
        timeZone: TimeZone(identifier: "UTC"),
        year: 2025,
        month: 6,
        day: 15,
        hour: 12,
        minute: 0
    ).date!
}
#endif
