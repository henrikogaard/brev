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

#if canImport(UIKit)
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// Snapshot coverage for the iPhone message list rows: unread dot, selection circle,
/// compact unified row, accessibility size and the non-interactive date header.
/// Set `RECORD_SNAPSHOTS=YES` to record.
@Suite("Phone message list snapshots")
@MainActor
struct PhoneMessageListSnapshotTests {
    /// Time zone in which the committed phone list baselines below were recorded
    /// (`smallestRows` keeps its own explicit UTC baseline).
    private static let baselineTimeZone = TimeZone(identifier: "Europe/Oslo")!

    private static func header(isRead: Bool) -> MessageHeader {
        MessageHeader(
            id: "m1",
            threadID: "thread-snapshot",
            folderID: "inbox",
            from: Correspondent(name: "Sigrid Moen", email: "sigrid.moen@example.org"),
            to: [Correspondent(name: "Henrik", email: "henrik@ogard.example")],
            subject: "Hytte weekend in Hemsedal",
            snippet: "Booked the cabin for three nights, bring the sleeping bags.",
            date: Date(timeIntervalSince1970: 1_779_960_600),
            isRead: isRead
        )
    }

    private func row(
        isRead: Bool,
        isChecked: Bool = false,
        isInSelectionMode: Bool = false,
        expanded: Bool = false,
        smallest: Bool = false,
        sourceContext: String? = nil
    ) -> some View {
        MessageListRow(
            header: Self.header(isRead: isRead),
            threadCount: expanded ? 3 : 1,
            isSelected: expanded,
            isChecked: isChecked,
            isInSelectionMode: isInSelectionMode,
            isPinned: false,
            isThreadExpanded: expanded,
            showAvatar: true,
            previewLineCount: 1,
            isCompactWidth: true,
            fontFamily: .system,
            textSize: smallest ? .small : .medium,
            density: smallest ? .compact : .comfortable,
            showsAbsoluteArrivalTime: true,
            sourceContext: sourceContext,
            isBlockedSender: false,
            hasFollowUp: false,
            referenceDate: Date(timeIntervalSince1970: 1_780_128_000),
            onActivate: {},
            onToggleCheck: {},
            onToggleThread: {}
        )
    }

    @Test("unread rows show the accent dot and a semibold sender, read rows do not", arguments: [false, true])
    func unreadAndReadRows(dark: Bool) {
        let theme = (dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight).withActionAccent
        let view = VStack(spacing: 0) {
            row(isRead: false)
            row(isRead: true)
        }
        .frame(width: 390, height: 220)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.timeZone, Self.baselineTimeZone)
        assertSnapshot(
            of: host(view, width: 390, height: 220, dark: dark),
            as: .image(size: CGSize(width: 390, height: 220), traits: .init(displayScale: 2)),
            named: dark ? "unread-read-dark" : "unread-read-light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Small compact rows keep subject and preview at cover width", arguments: [false, true])
    func smallestRows(dark: Bool) {
        let theme = (dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight).withActionAccent
        let view = VStack(spacing: 0) {
            row(isRead: false, smallest: true)
            row(isRead: true, smallest: true)
        }
        .frame(width: 320, height: 160)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        assertSnapshot(
            of: host(view, width: 320, height: 160, dark: dark),
            as: .image(size: CGSize(width: 320, height: 160), traits: .init(displayScale: 2)),
            named: dark ? "small-compact-dark" : "small-compact-light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Regular width inbox uses the themed account line and keeps the unread count in narrow columns")
    func regularInboxHeading() {
        for dark in [false, true] {
            let theme = (dark ? BrevTheme.graphite : .paper).withActionAccent
            let view = VStack(spacing: 0) {
                ForEach([220, 96], id: \.self) { width in
                    MailCompactListHeading(
                        title: "Inbox", subtitle: "11 unread · Studio", unreadCount: 11,
                        isCompactWidth: false, maxWidth: CGFloat(width)
                    )
                    .frame(height: 44)
                }
            }
            .frame(width: 240, height: 88)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
            .environment(\.locale, Locale(identifier: "en_US"))
            assertSnapshot(
                of: host(view, width: 240, height: 88, dark: dark),
                as: .image(size: CGSize(width: 240, height: 88), traits: .init(displayScale: 2)),
                named: dark ? "graphite" : "paper",
                record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
            )
        }
    }

    @Test("Regular accessibility headings adapt to the list column and location of Compose")
    func regularAccessibilityHeading() {
        let theme = BrevTheme.graphite.withActionAccent
        let view = VStack(spacing: 0) {
            ForEach([320, 340, 460], id: \.self) { width in
                MailCompactListHeading(
                    title: "Inbox", subtitle: "11 unread · Studio North", unreadCount: 11,
                    isCompactWidth: false,
                    maxWidth: MailRootMessageListTitlePolicy.regularAccessibilityHeadingWidth(
                        columnWidth: CGFloat(width), showsCompose: width != 320
                    )
                )
                .frame(height: 44)
            }
        }
        .frame(width: 240, height: 132)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, .dark)
        .environment(\.horizontalSizeClass, .regular)
        .environment(\.dynamicTypeSize, .accessibility5)
        .environment(\.locale, Locale(identifier: "en_US"))
        assertSnapshot(
            of: host(view, width: 240, height: 132, dark: true),
            as: .image(size: CGSize(width: 240, height: 132), traits: .init(displayScale: 2)),
            named: "graphite",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Portrait Duo keeps the full inbox and account heading below its controls")
    func portraitDrawerHeading() {
        let theme = BrevTheme.graphite.withActionAccent
        let view = VStack(spacing: 0) {
            MailDrawerHeading(title: "Inbox", subtitle: "Alex Lund (private) · 3,937 unread")
            row(isRead: false)
        }
        .frame(width: 401, height: 200, alignment: .top)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, .dark)
        .environment(\.timeZone, Self.baselineTimeZone)
        assertSnapshot(
            of: host(view, width: 401, height: 200, dark: true),
            as: .image(size: CGSize(width: 401, height: 200), traits: .init(displayScale: 2)),
            named: "inbox",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact All Inboxes row drops the repeated account line")
    func compactUnifiedRow() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = row(isRead: false, sourceContext: "Work · henrik@work.example")
            .frame(width: 390, height: 110)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.timeZone, Self.baselineTimeZone)
        assertSnapshot(
            of: host(view, width: 390, height: 110, dark: false),
            as: .image(size: CGSize(width: 390, height: 110), traits: .init(displayScale: 2)),
            named: "unified-compact-row",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("selection mode rows show a scalable circle, ticked and unticked")
    func selectionRows() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = VStack(spacing: 0) {
            row(isRead: false, isChecked: true, isInSelectionMode: true)
            row(isRead: true, isChecked: false, isInSelectionMode: true)
        }
        .frame(width: 390, height: 230)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.timeZone, Self.baselineTimeZone)
        assertSnapshot(
            of: host(view, width: 390, height: 230, dark: false),
            as: .image(size: CGSize(width: 390, height: 230), traits: .init(displayScale: 2)),
            named: "selection-rows",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("every bulk action has an icon and a name, on a phone and in the iPad's list column", arguments: [
        (390, false, true), (390, true, true), (280, false, true), (390, false, false)
    ] as [(CGFloat, Bool, Bool)])
    func selectionActions(width: CGFloat, dark: Bool, hasSelection: Bool) {
        let theme = (dark ? BrevTheme.graphite : BrevTheme.paper).withActionAccent
        let view = MailSelectionActionBar(
            selectionCount: hasSelection ? 2 : 0, isDisabled: false, showsArchive: true, isArchiveEnabled: true,
            canMove: true, onMove: {}, onArchive: {}, onDelete: {}, markMenu: { EmptyView() }
        )
        .frame(width: width, height: 90, alignment: .bottom)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: width, height: 90, dark: dark),
            as: .image(size: CGSize(width: width, height: 90), traits: .init(displayScale: 2)),
            named: "actions-\(Int(width))-\(dark ? "dark" : "light")\(hasSelection ? "" : "-empty")",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Select All and Cancel fit over search results at the smallest and largest widths", arguments: [320, 390] as [CGFloat])
    func selectionOverSearchResults(width: CGFloat) {
        let theme = BrevTheme.paper.withActionAccent
        let view = MailSelectionToolbar(
            selectionCount: 12, allSelected: true, isDisabled: false, onToggleSelectAll: {}, onCancel: {}
        )
        .searchRow
        .padding(.horizontal, BrevSpacing.md)
        .frame(width: width, height: 60)
        .background(theme.bgPrimary.color)
        .tint(theme.accent.color)
        .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: width, height: 60, dark: false),
            as: .image(size: CGSize(width: width, height: 60), traits: .init(displayScale: 2)),
            named: "search-selection-\(Int(width))",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Nested selection distinguishes a checked reply from the open parent", arguments: [false, true])
    func expandedSelection(dark: Bool) {
        let theme = (dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight).withActionAccent
        let reply = Self.header(isRead: false)
        let view = VStack(spacing: 0) {
            row(isRead: true, isInSelectionMode: true, expanded: true)
            ThreadInlineChildRow(
                header: reply, isSelected: false, position: .init(isFirst: true, isLast: false),
                isInSelectionMode: true, isChecked: true, onSelect: {}, referenceDate: reply.date
            )
            ThreadInlineChildRow(
                header: Self.header(isRead: true), isSelected: false, position: .init(isFirst: false, isLast: true),
                isInSelectionMode: true, isChecked: false, onSelect: {}, referenceDate: reply.date
            )
        }
        .frame(width: 320, height: 260)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.timeZone, Self.baselineTimeZone)
        assertSnapshot(
            of: host(view, width: 320, height: 260, dark: dark),
            as: .image(size: CGSize(width: 320, height: 260), traits: .init(displayScale: 2)),
            named: dark ? "nested-selection-dark" : "nested-selection-light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Pinned and dates are plain headings without a disclosure chevron on the phone")
    func dateHeader() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = VStack(spacing: 0) {
            MessageListDateSectionHeader(
                title: "Pinned",
                count: 1,
                isCollapsed: false,
                isCollapsible: false,
                onToggle: {}
            )
            MessageListDateSectionHeader(
                title: "Yesterday",
                count: 2,
                isCollapsed: false,
                isCollapsible: false,
                onToggle: {}
            )
            MessageListDateSectionHeader(
                title: "Yesterday",
                count: 2,
                isCollapsed: false,
                isCollapsible: true,
                onToggle: {}
            )
        }
        .frame(width: 390, height: 100)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: 390, height: 100, dark: false),
            as: .image(size: CGSize(width: 390, height: 100), traits: .init(displayScale: 2)),
            named: "date-header",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("empty state uses the system layout with readable, undimmed colours")
    func emptyState() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = MessageListEmptyStateView(
            status: MessageListStatus(
                title: "No messages",
                icon: "tray",
                subtitle: "This mailbox is empty.",
                actionTitle: "Clear Filters"
            ),
            onAction: {}
        )
        .frame(width: 390, height: 320)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: 390, height: 320, dark: false),
            as: .image(size: CGSize(width: 390, height: 320), traits: .init(displayScale: 2)),
            named: "empty-state",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private func searchFootnote(failed: Bool) -> some View {
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        var progress = MailSearchProgressState()
        let request = progress.begin(sources: [source])
        if failed {
            progress.fail(source: source, request: request)
        } else {
            _ = progress.apply(MailSearchUpdate(headers: [], coverage: .cached), source: source, request: request)
        }
        return MailSearchStatusView(progress: progress, checksAttachments: false, retry: {})
    }

    @Test("search footnote says results are incomplete after a failed server search, without a band")
    func searchFootnoteFailed() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = searchFootnote(failed: true)
            .frame(width: 390, height: 90, alignment: .top)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: 390, height: 90, dark: false),
            as: .image(size: CGSize(width: 390, height: 90), traits: .init(displayScale: 2)),
            named: "search-footnote-failed",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("search footnote while the server is still searching, in the dark")
    func searchFootnoteServerStage() {
        let theme = BrevTheme.brevMonoDark.withActionAccent
        let view = searchFootnote(failed: false)
            .frame(width: 390, height: 90, alignment: .top)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
        assertSnapshot(
            of: host(view, width: 390, height: 90, dark: true),
            as: .image(size: CGSize(width: 390, height: 90), traits: .init(displayScale: 2)),
            named: "search-footnote-server-stage-dark",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private func host(_ view: some View, width: CGFloat, height: CGFloat, dark: Bool) -> UIViewController {
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        return host
    }
}
#endif
