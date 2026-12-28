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

import BrevAvatars
import BrevBackend
import BrevCalendar
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

/// The reader's empty state (#292): a calm overview of what needs you and
/// what you are waiting on, in place of "No message selected".
struct TodayPageView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    /// The user's display name, for the greeting.
    let displayName: String?
    /// Changes whenever the cached mail behind the digest may have changed.
    let refreshKey: Int
    /// Reads the digest from the local cache; nil keeps the current one.
    let load: (@escaping @MainActor @Sendable (TodayDigest) -> Void) async -> TodayDigest?
    /// Opens one conversation in the reader.
    let onOpen: (TodayDigest.Row) -> Void
    /// Opens the assistant or its provider setup.
    let onAsk: (() -> Void)?
    let onOpenInbox: (() -> Void)?
    let onOpenTasks: (() -> Void)?
    let profileName: String?
    let selection: SourceMessageID?
    /// Starts sequential triage mode (#293); nil hides the button.
    let onStartTriage: (() -> Void)?
    /// Opens the Calendar view when schedule items or conflicts are shown.
    let onOpenCalendar: (() -> Void)?
    /// Executes a user-confirmed reversible Quick Sweep action via `UndoQueue`.
    let onSweep: ((QuickSweepAction) -> Void)?
    /// Optional zero-network on-device 1–2 sentence Daily Brief line.
    let dailyBriefLine: String?
    /// Optional attribution label for `dailyBriefLine` (e.g. "On this Mac").
    let dailyBriefAttribution: String?
    /// Optional newest non-expired sign-in code for opted-in accounts (#239).
    let activeSignInCode: SignInCodeSurfaceMatch?
    /// The moment the page describes; fixed in snapshot tests.
    let now: Date
    /// True when the caller supplied a fixed reference date (e.g. snapshots).
    private let usesFixedClock: Bool

    /// The two lists of conversations.
    private enum ConversationGroup: Int, Identifiable {
        case waitingOnYou, youreWaitingOn

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .waitingOnYou: String(localized: "Waiting on you", bundle: .module)
            case .youreWaitingOn: String(localized: "You're waiting on", bundle: .module)
            }
        }

        var systemImage: String {
            switch self {
            case .waitingOnYou: "arrowshape.turn.up.left"
            case .youreWaitingOn: "clock"
            }
        }
    }

    @State private var expandedGroup: ConversationGroup?
    @State private var isCleaningUp = false
    @State private var pendingOpenRow: TodayDigest.Row?
    @State private var digest: TodayDigest?
    @State private var refreshing = false
    @State private var followUpRefreshRevision = 0

    /// - Parameter preloaded: A digest to show before `load` returns
    ///   (snapshot tests); nil shows the greeting alone until then.
    init(
        displayName: String?,
        refreshKey: Int,
        load: @escaping (@escaping @MainActor @Sendable (TodayDigest) -> Void) async -> TodayDigest?,
        onOpen: @escaping (TodayDigest.Row) -> Void,
        onAsk: (() -> Void)?,
        onOpenInbox: (() -> Void)? = nil,
        profileName: String? = nil,
        selection: SourceMessageID? = nil,
        onStartTriage: (() -> Void)? = nil,
        onOpenCalendar: (() -> Void)? = nil,
        onOpenTasks: (() -> Void)? = nil,
        onSweep: ((QuickSweepAction) -> Void)? = nil,
        dailyBriefLine: String? = nil,
        dailyBriefAttribution: String? = nil,
        activeSignInCode: SignInCodeSurfaceMatch? = nil,
        now: Date? = nil,
        preloaded: TodayDigest? = nil
    ) {
        self.displayName = displayName
        self.refreshKey = refreshKey
        self.load = load
        self.onOpen = onOpen
        self.onAsk = onAsk
        self.onOpenInbox = onOpenInbox
        self.profileName = profileName
        self.selection = selection
        self.onOpenTasks = onOpenTasks
        self.onStartTriage = onStartTriage
        self.onOpenCalendar = onOpenCalendar
        self.onSweep = onSweep
        self.dailyBriefLine = dailyBriefLine
        self.dailyBriefAttribution = dailyBriefAttribution
        self.activeSignInCode = activeSignInCode
        self.now = now ?? .now
        usesFixedClock = now != nil
        _digest = State(initialValue: preloaded)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.sectionSpacing) {
                codeCard
                header
                if let digest { sections(digest) }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(BrevSpacing.lg)
            .frame(maxWidth: .infinity)
        }
        #if os(macOS)
        .background(TodaySheetDismissalObserver(onDismiss: openPendingRow))
        #endif
        .sheet(item: $expandedGroup, onDismiss: {
            #if os(iOS)
            openPendingRow()
            #endif
        }) { group in
            TodayConversationsSheet(
                title: group.title, systemImage: group.systemImage, rows: rows(in: group), now: now,
                onSelect: { row in
                    guard expandedGroup == group else { return }
                    pendingOpenRow = row
                    expandedGroup = nil
                },
                onClose: { expandedGroup = nil }
            )
        }
        .sheet(isPresented: $isCleaningUp) {
            if let summary = digest?.briefing.quickSweep {
                TodayCleanUpSheet(
                    summary: summary,
                    onSweep: { onSweep?($0) },
                    onClose: { isCleaningUp = false }
                )
            }
        }
        .scrollContentBackground(.hidden)
        .task(id: "\(refreshKey)-\(followUpRefreshRevision)") {
            refreshing = true
            let hasPrevious = digest != nil
            let loaded = await load { partial in
                if !Task.isCancelled, !hasPrevious { digest = partial }
            }
            guard !Task.isCancelled else { return }
            refreshing = false
            if let loaded, !loaded.incomplete || !loaded.isEmpty || digest == nil { digest = loaded }
            if loaded?.incomplete == true { digest?.incomplete = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in
            followUpRefreshRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevNoReplyFollowUpCacheDidChange)) { _ in
            followUpRefreshRevision &+= 1
        }
    }

    // On iPhone the heading of the next group brings its own space.
    #if os(macOS)
    private static let sectionSpacing = BrevSpacing.lg
    #else
    private static let sectionSpacing = BrevSpacing.sm
    #endif

    // MARK: - Top of the page

    @ViewBuilder
    private var codeCard: some View {
        if let activeSignInCode {
            if usesFixedClock {
                if !SignInCodePresentationFormat.isProbablyExpired(sentAt: activeSignInCode.sentAt, now: now) {
                    TodaySignInCodeCard(match: activeSignInCode)
                }
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if !SignInCodePresentationFormat.isProbablyExpired(
                        sentAt: activeSignInCode.sentAt,
                        now: context.date
                    ) {
                        TodaySignInCodeCard(match: activeSignInCode)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                dateTitle
                if let digest, !digest.incomplete {
                    Text(verbatim: digest.isEmpty
                        ? TodayGreeting.text(period: TodayGreeting.period(at: now),
                                             firstName: displayName.flatMap(TodayGreeting.firstName(from:)))
                        : Self.summary(digest))
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if digest.isEmpty {
                        Text("You're all caught up. New mail and upcoming plans will appear here.", bundle: .module)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            loadingState
            FlowLayout(spacing: BrevSpacing.sm) { actions }
            dailyBrief
        }
    }

    private var dateTitle: some View {
        let day = Self.dateTitle(now, locale: locale)
        let weekday = Text(verbatim: day.weekday)
            .font(.system(.largeTitle, design: .serif, weight: .medium))
            .foregroundStyle(theme.textPrimary.color)
        let profile = profileName.map { Text(verbatim: $0) }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                weekday
                FactPair(first: Text(verbatim: day.date), second: profile).fixedSize()
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                    weekday
                    Text(verbatim: day.date).fixedSize()
                }
                profile
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                weekday
                Text(verbatim: day.date)
                profile
            }
        }
        .brevFont(.title)
        .fontWeight(.regular)
        .foregroundStyle(theme.textSecondary.color)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The weekday, with a capital letter as in any other title, and the date.
    static func dateTitle(_ date: Date, locale: Locale) -> (weekday: String, date: String) {
        let weekday = date.formatted(.dateTime.weekday(.wide).locale(locale))
        return (
            weekday.prefix(1).uppercased(with: locale) + weekday.dropFirst(),
            date.formatted(.dateTime.day().month(.wide).locale(locale))
        )
    }

    @ViewBuilder
    private var loadingState: some View {
        if refreshing, digest == nil || digest?.incomplete == true {
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Loading mailboxes…", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
        } else if digest?.incomplete == true {
            BrevInlineStatus(
                message: String(localized: "Some mailboxes couldn't be updated.", bundle: .module),
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { followUpRefreshRevision &+= 1 }
            )
            .brevInlineStatusPlacement(.form)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let onAsk {
            shortcut(String(localized: "Ask Brev", bundle: .module), icon: "sparkles", action: onAsk)
                .accessibilityIdentifier("today.ask")
        }
        if let onOpenInbox {
            shortcut(String(localized: "Inbox", bundle: .module), icon: "tray", action: onOpenInbox)
                .accessibilityIdentifier("today.inbox")
        }
        if let onStartTriage {
            shortcut(String(localized: "Start Triage", bundle: .module), icon: "tray.full", action: onStartTriage)
                .accessibilityIdentifier("today.startTriage")
        }
    }

    private func shortcut(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        BrevButton(verbatim: title, systemImage: icon, style: .secondary, size: .compact, action: action)
            .fixedSize()
    }

    /// One or two sentences about the day, written on this device.
    @ViewBuilder
    private var dailyBrief: some View {
        if let brief = dailyBriefLine?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text(verbatim: brief)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let attribution = dailyBriefAttribution, !attribution.isEmpty {
                    Label {
                        Text(verbatim: attribution)
                    } icon: {
                        Image(systemName: "sparkles").accessibilityHidden(true)
                    }
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .brevQuietSurface(cornerRadius: BrevRadius.lg)
        }
    }

    /// A brief count of replies and unread updates.
    static func summary(_ digest: TodayDigest) -> String {
        let people = digest.waitingOnYouCount == 0
            ? String(localized: "No replies waiting.", bundle: .module)
            : String(localized: "\(digest.waitingOnYouCount) conversations need a reply.", bundle: .module)
        guard digest.unreadUpdatesCount > 0 else { return people }
        return people + " "
            + String(localized: "\(digest.unreadUpdatesCount) updates are unread.", bundle: .module)
    }

    // MARK: - Groups

    @ViewBuilder
    private func sections(_ digest: TodayDigest) -> some View {
        let schedule = digest.briefing.schedule
        TodayScheduleSection(
            schedule: schedule,
            fixedNow: usesFixedClock ? now : nil,
            onOpenCalendar: onOpenCalendar,
            onOpenInvite: { invite in
                onOpen(TodayDigest.Row(sourceID: invite.sourceID, header: invite.header, person: invite.header.from))
            }
        )
        if !schedule.dueTasks.isEmpty {
            TodayTasksSection(tasks: schedule.dueTasks, now: now, onOpenTasks: onOpenTasks)
        }
        if !digest.briefing.alerts.isEmpty {
            alerts(digest.briefing.alerts)
        }
        conversations(.waitingOnYou, count: digest.waitingOnYouCount)
        conversations(.youreWaitingOn, count: digest.youreWaitingOnCount)
        if !digest.briefing.quickSweep.isEmpty, onSweep != nil {
            cleanUp(digest.briefing.quickSweep)
        }
        if !digest.briefing.memoryContext.isEmpty {
            memory(digest.briefing.memoryContext)
        }
    }

    private func rows(in group: ConversationGroup) -> [TodayDigest.Row] {
        (group == .waitingOnYou ? digest?.waitingOnYou : digest?.youreWaitingOn) ?? []
    }

    @ViewBuilder
    private func conversations(_ group: ConversationGroup, count: Int) -> some View {
        #if os(iOS)
        let limit = 3
        #else
        let limit = TodayDigestBuilder.rowLimit
        #endif
        let rows = rows(in: group)
        if !rows.isEmpty {
            TodaySection(
                group.title, count: count,
                link: rows.count <= limit ? nil : TodaySectionLink(
                    title: String(localized: "Show All", bundle: .module),
                    spokenTitle: String(localized: "\(group.title), Show all \(count)", bundle: .module),
                    action: { expandedGroup = group }
                )
            ) {
                TodayRows(items: Array(rows.prefix(limit))) { row in
                    TodayConversationRow(row: row, now: now, isSelected: selection == row.id, onSelect: onOpen)
                }
            }
        }
    }

    private func alerts(_ alerts: [ProactiveAlertItem]) -> some View {
        TodaySection(String(localized: "Needs attention", bundle: .module), count: alerts.count) {
            TodayRows(items: alerts) { alert in
                Button {
                    onOpen(TodayDigest.Row(sourceID: alert.sourceID, header: alert.header, person: alert.header.from))
                } label: {
                    TodayRow(
                        title: alert.header.from.displayName, isStrong: !alert.header.isRead,
                        detail: Text(verbatim: alert.reasonLabel).foregroundColor(alertTint(for: alert.kind))
                            + Text(verbatim: " · ") + Text(verbatim: alert.header.subject),
                        lineLimit: 2
                    ) {
                        TodayRowSymbol(systemImage: alert.kind.systemImage, tint: alertTint(for: alert.kind))
                    } accessory: {
                        TodayRowTime(text: Self.timeText(alert.header.date, now: now, locale: locale))
                    }
                }
                .buttonStyle(TodayRowButtonStyle(isSelected: selection == alert.id))
                .accessibilityAddTraits(selection == alert.id ? .isSelected : [])
                .accessibilityHint(Text("Opens the conversation", bundle: .module))
            }
        }
    }

    private func cleanUp(_ summary: QuickSweepSummary) -> some View {
        TodaySection(String(localized: "Ready to clean up", bundle: .module), count: summary.totalCount) {
            TodayRow(title: summary.compactSummaryLine() ?? "", lineLimit: 3) {
                TodayRowSymbol(systemImage: "archivebox")
            } accessory: {
                BrevButton("Review…", style: .secondary, size: .compact, bundle: .module) { isCleaningUp = true }
                    .fixedSize()
            }
        }
    }

    /// Facts the user asked Brev to remember that matter today.
    private func memory(_ items: [ProactiveMemoryContextItem]) -> some View {
        TodaySection(String(localized: "Keep in mind", bundle: .module)) {
            TodayRows(items: items) { item in
                TodayRow(title: item.fact, lineLimit: 4) {
                    TodayRowSymbol(systemImage: item.category == .schedulingPreferences ? "clock" : "bookmark")
                } accessory: {}
                    .accessibilityElement(children: .combine)
            }
        }
    }

    private func openPendingRow() {
        guard let row = pendingOpenRow else { return }
        pendingOpenRow = nil
        onOpen(row)
    }

    /// Time for today, day and month otherwise.
    static func timeText(_ date: Date, now: Date, locale: Locale, calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now)
            ? date.formatted(.dateTime.hour().minute().locale(locale))
            : date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    }

    /// Formats a task's due date: floating date-only tasks render their UTC calendar day
    /// without shifting into local time, while timed tasks use `timeText`.
    static func taskDueText(
        _ task: ProactiveTaskItem,
        now: Date,
        locale: Locale,
        calendar: Calendar = .current
    ) -> String? {
        guard let due = task.due else { return nil }
        if task.dueIsDateOnly {
            var style = Date.FormatStyle.dateTime.day().month(.abbreviated).locale(locale)
            style.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            return due.formatted(style)
        }
        return timeText(due, now: now, locale: locale, calendar: calendar)
    }

    private func alertTint(for kind: ProactiveAlertKind) -> Color {
        switch kind {
        case .billingFailure:
            return theme.danger.color
        case .opsFailure:
            return theme.warning.color
        case .securityAlert:
            return theme.info.color
        }
    }
}

/// One conversation on the Today page or in one of its full lists.
struct TodayConversationRow: View {
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var pictureSize = TodayRowMetrics.pictureSize

    let row: TodayDigest.Row
    let now: Date
    var isSelected = false
    let onSelect: (TodayDigest.Row) -> Void

    var body: some View {
        Button { onSelect(row) } label: {
            TodayRow(
                title: row.person.displayName, isStrong: !row.header.isRead,
                detail: Text(verbatim: row.header.subject)
            ) {
                BrevAvatarView(email: row.person.email, displayName: row.person.name, size: pictureSize)
                    .accessibilityHidden(true)
            } accessory: {
                TodayRowTime(text: TodayPageView.timeText(row.dueAt ?? row.header.date, now: now, locale: locale))
            }
        }
        .buttonStyle(TodayRowButtonStyle(isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(row.header.isRead ? "" : String(localized: "Unread", bundle: .module))
        .accessibilityHint(Text("Opens the conversation", bundle: .module))
    }
}

#if os(macOS)
/// SwiftUI's onDismiss can run while the AppKit sheet is still attached to its window.
private struct TodaySheetDismissalObserver: NSViewRepresentable {
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) { view.onDismiss = onDismiss }

    final class ObserverView: NSView {
        var onDismiss: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(sheetEnded), name: NSWindow.didEndSheetNotification, object: window)
            }
        }

        @objc private func sheetEnded(_ notification: Notification) { onDismiss?() }
    }
}
#endif
