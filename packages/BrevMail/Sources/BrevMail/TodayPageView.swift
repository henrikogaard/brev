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
    #if os(macOS)
    @AppStorage(MailKeyboardPreferences.singleKeyShortcuts) private var showsKeyHints = true
    #endif
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    private var calendarClock = CalendarDisplayClock()
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28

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

    private enum Section: Int, Identifiable {
        case waitingOnYou, youreWaitingOn
        var id: Int { rawValue }
    }

    @State private var expandedSection: Section?
    @State private var isShowingQuickSweepSheet = false
    @State private var selectedSweepCategories: Set<QuickSweepCategory> = [
        .expiredSignIn,
        .resolvedAlerts,
        .unreadPromotions
    ]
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
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let activeSignInCode {
                    if usesFixedClock {
                        if !SignInCodePresentationFormat.isProbablyExpired(
                            sentAt: activeSignInCode.sentAt,
                            now: now
                        ) {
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
                header
                if let digest {
                    if !digest.briefing.schedule.isEmpty {
                        scheduleCard(digest.briefing.schedule)
                    }
                    if !digest.briefing.alerts.isEmpty {
                        alertsSection(digest.briefing.alerts)
                    }
                    if !digest.waitingOnYou.isEmpty {
                        section(
                            group: .waitingOnYou, title: String(localized: "Waiting on you", bundle: .module),
                            count: digest.waitingOnYouCount,
                            rows: digest.waitingOnYou
                        )
                    }
                    if !digest.youreWaitingOn.isEmpty {
                        section(
                            group: .youreWaitingOn, title: String(localized: "You're waiting on", bundle: .module),
                            count: digest.youreWaitingOnCount,
                            rows: digest.youreWaitingOn
                        )
                    }
                    if !digest.briefing.memoryContext.isEmpty {
                        memoryContextStrip(digest.briefing.memoryContext)
                    }
                    if !digest.briefing.quickSweep.isEmpty, onSweep != nil {
                        quickSweepBanner(digest.briefing.quickSweep)
                    }
                }
                #if os(macOS)
                if showsKeyHints {
                    Text(verbatim: MailSingleKeyShortcut.legend)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #endif
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(BrevSpacing.lg)
            .frame(maxWidth: .infinity)
        }
        .background {
            if !reduceTransparency, contrast == .standard {
                RadialGradient(
                    colors: [theme.accent.color.opacity(theme.mode == .dark ? 0.16 : 0.10), Color.clear],
                    center: .bottomTrailing, startRadius: 0, endRadius: 510
                )
                .allowsHitTesting(false)
            }
        }
        #if os(macOS)
        .background(TodaySheetDismissalObserver(onDismiss: openPendingRow))
        #endif
        .sheet(item: $expandedSection, onDismiss: {
            #if os(iOS)
            openPendingRow()
            #endif
        }) { section in
            let waiting = section == .waitingOnYou
            let rows = (waiting ? digest?.waitingOnYou : digest?.youreWaitingOn) ?? []
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                HStack {
                    Text(waiting ? String(localized: "Waiting on you", bundle: .module)
                        : String(localized: "You're waiting on", bundle: .module))
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer()
                    Button(String(localized: "Done", bundle: .module)) { expandedSection = nil }
                        .keyboardShortcut(.cancelAction)
                }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(rows) { row in
                            rowView(row) {
                                guard expandedSection == section else { return }
                                pendingOpenRow = row
                                expandedSection = nil
                            }
                        }
                    }
                }
            }
            .padding(BrevSpacing.lg)
            #if os(macOS)
                .frame(minWidth: 400, minHeight: 320)
            #endif
                .brevSheetAppearance(theme)
        }
        .sheet(isPresented: $isShowingQuickSweepSheet) {
            if let sweep = digest?.briefing.quickSweep {
                #if os(iOS)
                ScrollView { quickSweepReviewSheet(sweep) }
                    .brevSheetAppearance(theme)
                #else
                quickSweepReviewSheet(sweep)
                #endif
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

    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            let dateLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xs))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: BrevSpacing.sm))
            dateLayout {
                Text(now, format: .dateTime.weekday(.wide))
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                Text(now, format: .dateTime.day().month(.abbreviated))
                    .textCase(.uppercase)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if let profileName {
                Text(verbatim: profileName)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.sm) { actions }.fixedSize()
                VStack(alignment: .leading, spacing: BrevSpacing.xs) { actions }
            }
            #if os(iOS)
            .buttonStyle(.plain)
            #endif
            if refreshing, digest == nil || digest?.incomplete == true {
                ProgressView(String(localized: "Loading mailboxes…", bundle: .module)).controlSize(.small)
            } else if digest?.incomplete == true {
                HStack {
                    Text("Some mailboxes couldn’t refresh.", bundle: .module)
                    Button(String(localized: "Try Again", bundle: .module)) { followUpRefreshRevision &+= 1 }
                }
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            }
            if let digest, !digest.incomplete {
                Text(verbatim: digest.isEmpty
                    ? TodayGreeting.text(period: TodayGreeting.period(at: now),
                                         firstName: displayName.flatMap(TodayGreeting.firstName(from:)))
                    : Self.summary(digest))
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if digest?.isEmpty == true, digest?.incomplete == false {
                Text("You’re all caught up. New mail and upcoming plans will appear here.", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let brief = dailyBriefLine?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(verbatim: brief)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let attribution = dailyBriefAttribution, !attribution.isEmpty {
                        HStack(spacing: BrevSpacing.xs) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(theme.accent.color)
                                .accessibilityHidden(true)
                            Text(verbatim: attribution)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textTertiary.color)
                        }
                    }
                }
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: BrevRadius.md)
                        .fill(theme.bgSecondary.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BrevRadius.md)
                        .strokeBorder(theme.border.color, lineWidth: 0.5)
                )
            }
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
        #if os(macOS)
        BrevButton(verbatim: title, systemImage: icon, style: .secondary, action: action)
        #else
        Button(action: action) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: icon).foregroundStyle(theme.accent.color)
                Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
            }
            .brevFont(.callout)
            .fontWeight(.medium)
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
            .background(theme.bgTertiary.color, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        #endif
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

    private func section(group: Section, title: String, count: Int, rows: [TodayDigest.Row]) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: group == .waitingOnYou ? "arrowshape.turn.up.left" : "clock")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .brevFont(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                Text(verbatim: "\(count)")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            #if os(iOS)
            let limit = 3
            #else
            let limit = TodayDigestBuilder.rowLimit
            #endif
            ForEach(rows.prefix(limit)) { row in
                rowView(row) { onOpen(row) }
            }
            if rows.count > limit {
                Group {
                    #if os(macOS)
                    BrevButton("Show all \(count)", style: .tertiary, size: .compact, bundle: .module) {
                        expandedSection = group
                    }
                    // The label starts where the avatars do; the button's own padding hangs outside.
                    .padding(.leading, -BrevSpacing.sm)
                    #else
                    Button {
                        expandedSection = group
                    } label: {
                        Text("Show all \(count)", bundle: .module)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    #endif
                }
                .accessibilityLabel(Text("\(title), Show all \(count)", bundle: .module))
            }
        }
    }

    private func reviewSweep() {
        selectedSweepCategories = [.expiredSignIn, .resolvedAlerts, .unreadPromotions]
        isShowingQuickSweepSheet = true
    }

    private func openPendingRow() {
        guard let row = pendingOpenRow else { return }
        pendingOpenRow = nil
        onOpen(row)
    }

    private func rowView(_ row: TodayDigest.Row, onSelect: @escaping () -> Void) -> some View {
        let person = row.person
        return Button(action: onSelect) {
            HStack(spacing: BrevSpacing.md) {
                Text(verbatim: InitialsAvatar.initials(displayName: person.name, email: person.email))
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: avatarSize, height: avatarSize)
                    .background(Circle().fill(theme.bgTertiary.color))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: person.name ?? person.email)
                        .brevFont(.body)
                        .fontWeight(row.header.isRead ? .regular : .semibold)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    Text(verbatim: row.header.subject)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    if typeSize.isAccessibilitySize { rowTime(row.dueAt ?? row.header.date) }
                }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: BrevSpacing.sm)
                    rowTime(row.dueAt ?? row.header.date)
                }
            }
            .padding(.vertical, BrevSpacing.xs)
            .padding(.horizontal, BrevSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                selection == row.id ? theme.selection.color : Color.clear,
                in: RoundedRectangle(cornerRadius: BrevRadius.md)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TodayRowButtonStyle())
        .accessibilityAddTraits(selection == row.id ? .isSelected : [])
        .accessibilityValue(row.header.isRead ? "" : String(localized: "Unread", bundle: .module))
        .accessibilityHint(String(localized: "Opens the conversation", bundle: .module))
    }

    private func rowTime(_ date: Date) -> some View {
        Text(verbatim: Self.timeText(date, now: now, locale: locale))
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .monospacedDigit()
            .fixedSize()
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

    // MARK: - Proactive Briefing Sections

    private func memoryContextStrip(_ items: [ProactiveMemoryContextItem]) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            ForEach(items) { item in
                HStack(spacing: BrevSpacing.xs) {
                    Image(systemName: item.category == .schedulingPreferences ? "clock" : "bookmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.accent.color)
                        .accessibilityHidden(true)
                    Text(verbatim: item.fact)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, 4)
                .background(Capsule().fill(theme.bgSecondary.color))
                .overlay(Capsule().strokeBorder(theme.border.color, lineWidth: 0.5))
            }
        }
    }

    private func scheduleLink(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.accent.color)
        .accessibilityLabel(Text(verbatim: label))
        .help(label)
    }

    private func upcomingEvents(in schedule: ProactiveScheduleBriefing, at date: Date) -> [ProactiveScheduleItem] {
        let remaining = schedule.todayEvents.filter { $0.isAllDay || $0.end > date }
        let joinable = remaining.filter { $0.meeting?.isAvailable(at: date) == true }
        #if os(iOS)
        // Prefer a call the user can join even when another event is still in progress.
        if onOpenCalendar != nil {
            if !joinable.isEmpty { return Array(joinable.prefix(4)) }
            if let next = remaining.first(where: { !$0.isAllDay }) ?? remaining.first { return [next] }
        }
        #endif
        let ids = Set(joinable.map(\.id))
        return Array((joinable + remaining.filter { !ids.contains($0.id) }).prefix(4))
    }

    private func eventRows(_ schedule: ProactiveScheduleBriefing, at date: Date) -> some View {
        ForEach(upcomingEvents(in: schedule, at: date)) { item in
            let meeting = item.meeting.flatMap { $0.isAvailable(at: date) ? $0 : nil }
            HStack(spacing: BrevSpacing.sm) {
                Capsule()
                    .fill(item.hasConflict ? theme.warning.color : theme.accent.color)
                    .frame(width: 3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .brevFont(.callout)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    Text(verbatim: [eventTimeLabel(item), meeting?.host ?? item.location ?? item.calendarName]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .monospacedDigit()
                }
                Spacer(minLength: BrevSpacing.xs)
                if let meeting {
                    Button {
                        guard meeting.isAvailable(at: usesFixedClock ? now : .now) else { return }
                        openURL(meeting.url)
                    } label: {
                        Label(String(localized: "Join", bundle: .module), systemImage: "video")
                            .brevFont(.callout)
                            .foregroundStyle(theme.accent.color)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityLabel(Text("Join \(item.title) on \(meeting.host)", bundle: .module))
                    .help(meeting.host)
                }
                if item.hasConflict {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.warning.color)
                        .accessibilityLabel(Text("Scheduling conflict", bundle: .module))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44)
        }
    }

    private func scheduleCard(_ schedule: ProactiveScheduleBriefing) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack {
                Text("Today's schedule", bundle: .module)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let onOpenCalendar {
                    scheduleLink("calendar", label: String(localized: "Open Calendar", bundle: .module), action: onOpenCalendar)
                }
                if let onOpenTasks, !schedule.dueTasks.isEmpty {
                    scheduleLink("checklist", label: String(localized: "Tasks", bundle: .module), action: onOpenTasks)
                }
            }

            if !schedule.conflicts.isEmpty || !schedule.inviteCollisions.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    ForEach(schedule.conflicts.prefix(3)) { conflict in
                        HStack(alignment: .top, spacing: BrevSpacing.sm) {
                            Image(systemName: conflict.kind == .duplicateBooking
                                ? "square.on.square.badge.person.crop"
                                : "exclamationmark.triangle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.warning.color)
                                .padding(.top, 2)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: conflictHeadline(conflict))
                                    .brevFont(.callout)
                                    .fontWeight(.medium)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(2)
                                Text(verbatim: conflictTimeRange(conflict.overlapInterval))
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.horizontal, BrevSpacing.sm)
                        .padding(.vertical, BrevSpacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: BrevRadius.sm)
                                .fill(theme.warning.color.opacity(0.12))
                        )
                    }
                    ForEach(schedule.inviteCollisions.prefix(2)) { item in
                        Button {
                            onOpen(TodayDigest.Row(
                                sourceID: item.sourceID,
                                header: item.header,
                                dueAt: nil,
                                person: item.header.from
                            ))
                        } label: {
                            HStack(alignment: .top, spacing: BrevSpacing.sm) {
                                Image(systemName: "calendar.badge.exclamationmark")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.warning.color)
                                    .padding(.top, 2)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        String(
                                            format: String(
                                                localized: "Invite \"%@\" collides with %@",
                                                bundle: .module,
                                                locale: locale
                                            ),
                                            item.inviteTitle,
                                            item.collision.occurrence.event.summary
                                                ?? String(localized: "Untitled event", bundle: .module, locale: locale)
                                        )
                                    )
                                    .brevFont(.callout)
                                    .fontWeight(.medium)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(2)
                                    Text(verbatim: conflictTimeRange(item.collision.overlapInterval))
                                        .brevFont(.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .monospacedDigit()
                                }
                            }
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.vertical, BrevSpacing.xs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: BrevRadius.sm)
                                    .fill(theme.warning.color.opacity(0.12))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !schedule.todayEvents.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    if usesFixedClock {
                        eventRows(schedule, at: now)
                    } else {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            eventRows(schedule, at: context.date)
                        }
                    }
                }
            }

            if !schedule.dueTasks.isEmpty {
                if !schedule.todayEvents.isEmpty || !schedule.conflicts.isEmpty {
                    Rectangle()
                        .fill(BrevSeparator.color(for: theme))
                        .frame(height: 0.5)
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    ForEach(schedule.dueTasks.prefix(3)) { task in
                        HStack(spacing: BrevSpacing.sm) {
                            Image(systemName: "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(task.isOverdue ? theme.danger.color : theme.textSecondary.color)
                                .accessibilityHidden(true)
                            Text(verbatim: task.title)
                                .brevFont(.callout)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                            Spacer(minLength: BrevSpacing.xs)
                            if let dueText = Self.taskDueText(task, now: now, locale: locale) {
                                Text(verbatim: dueText)
                                    .brevFont(.caption)
                                    .foregroundStyle(task.isOverdue ? theme.danger.color : theme.textTertiary.color)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.bottom, BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }

    private func alertsSection(_ alerts: [ProactiveAlertItem]) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.xs) {
                Text("Needs attention", bundle: .module)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                Text(verbatim: "\(alerts.count)")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ForEach(alerts) { alert in
                let tint = alertTint(for: alert.kind)
                Button {
                    onOpen(TodayDigest.Row(
                        sourceID: alert.sourceID,
                        header: alert.header,
                        person: alert.header.from
                    ))
                } label: {
                    HStack(spacing: BrevSpacing.md) {
                        Image(systemName: alert.kind.systemImage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(tint)
                            .frame(width: avatarSize, height: avatarSize)
                            .background(Circle().fill(tint.opacity(0.14)))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: alert.header.from.name ?? alert.header.from.email)
                                .brevFont(.body)
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            Text(verbatim: alert.header.subject)
                                .brevFont(.callout)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            Text(verbatim: alert.reasonLabel)
                                .brevFont(.caption)
                                .foregroundStyle(tint)
                            if typeSize.isAccessibilitySize { rowTime(alert.header.date) }
                        }
                        if !typeSize.isAccessibilitySize {
                            Spacer(minLength: BrevSpacing.sm)
                            rowTime(alert.header.date)
                        }
                    }
                    .padding(.vertical, BrevSpacing.xs)
                    .padding(.horizontal, BrevSpacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(
                        selection == SourceMessageID(sourceID: alert.sourceID, messageID: alert.header.id)
                            ? theme.selection.color : Color.clear,
                        in: RoundedRectangle(cornerRadius: BrevRadius.md)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(TodayRowButtonStyle())
            }
        }
    }

    private func quickSweepBanner(_ sweep: QuickSweepSummary) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Quick sweep available", bundle: .module)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                if let summary = sweep.compactSummaryLine() {
                    Text(verbatim: summary)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: BrevSpacing.sm)
            #if os(macOS)
            BrevButton("Review sweep…", style: .secondary, size: .compact, bundle: .module, action: reviewSweep)
            #else
            Button(String(localized: "Review sweep…", bundle: .module), action: reviewSweep)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(theme.accent.color)
            #endif
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }

    private func quickSweepReviewSheet(_ sweep: QuickSweepSummary) -> some View {
        let selectedItems = sweep.allItems.filter { selectedSweepCategories.contains($0.category) }
        return VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack {
                Text("Quick sweep", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) {
                    isShowingQuickSweepSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }
            Text(
                "Choose which low-priority messages to clean up. You can undo right after.",
                bundle: .module
            )
            .brevFont(.callout)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                if !sweep.expiredSignInItems.isEmpty {
                    quickSweepCategoryToggle(.expiredSignIn, items: sweep.expiredSignInItems)
                }
                if !sweep.resolvedAlertItems.isEmpty {
                    quickSweepCategoryToggle(.resolvedAlerts, items: sweep.resolvedAlertItems)
                }
                if !sweep.unreadPromotionItems.isEmpty {
                    quickSweepCategoryToggle(.unreadPromotions, items: sweep.unreadPromotionItems)
                }
            }

            #if os(iOS)
            let actionLayout = AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.sm))
            #else
            let actionLayout = AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
            #endif
            actionLayout {
                #if os(macOS)
                Spacer()
                #endif
                Button(String(localized: "Move \(selectedItems.count) to Trash", bundle: .module)) {
                    isShowingQuickSweepSheet = false
                    onSweep?(QuickSweepAction(disposition: .moveToTrash, items: selectedItems))
                }
                .buttonStyle(.bordered)
                .disabled(selectedItems.isEmpty)

                Button(String(localized: "Archive \(selectedItems.count)", bundle: .module)) {
                    isShowingQuickSweepSheet = false
                    onSweep?(QuickSweepAction(disposition: .archive, items: selectedItems))
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent.color)
                .disabled(selectedItems.isEmpty)
            }
        }
        .padding(BrevSpacing.lg)
        #if os(macOS)
            .frame(minWidth: 420)
            .brevSheetAppearance(theme)
        #endif
    }

    private func quickSweepCategoryToggle(
        _ category: QuickSweepCategory,
        items: [QuickSweepMessageRef]
    ) -> some View {
        let isIncluded = Binding<Bool>(
            get: { selectedSweepCategories.contains(category) },
            set: { included in
                if included {
                    selectedSweepCategories.insert(category)
                } else {
                    selectedSweepCategories.remove(category)
                }
            }
        )
        return Toggle(isOn: isIncluded) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(category.title) (\(items.count))")
                    .brevFont(.callout)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                if let sample = items.first {
                    Text(verbatim: sample.header.subject)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
            }
        }
        #if os(macOS)
        .toggleStyle(.checkbox)
        #endif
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

    private func conflictHeadline(_ conflict: CalendarConflict) -> String {
        let first = conflict.primary.event.summary ?? String(localized: "Untitled event", bundle: .module)
        let second = conflict.secondary.event.summary ?? String(localized: "Untitled event", bundle: .module)
        switch conflict.kind {
        case .duplicateBooking:
            return String(localized: "Duplicate booking: \(first)", bundle: .module)
        case .overlap:
            return String(localized: "Overlap: \(first) & \(second)", bundle: .module)
        }
    }

    private func conflictTimeRange(_ interval: DateInterval) -> String {
        eventTimeRange(start: interval.start, end: interval.end)
    }

    private func eventTimeRange(start: Date, end: Date) -> String {
        let style = CalendarGridLayout.displayStyle(.dateTime.hour().minute(), calendar: calendarClock.displayCalendar)
        return "\(start.formatted(style))–\(end.formatted(style))"
    }

    private func eventTimeLabel(_ item: ProactiveScheduleItem) -> String {
        if item.isAllDay {
            return String(localized: "All day", bundle: .module)
        }
        return eventTimeRange(start: item.start, end: item.end)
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

/// A quiet hover/press fill for Today rows.
private struct TodayRowButtonStyle: ButtonStyle {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.md)
                    .fill(theme.bgTertiary.color.opacity(configuration.isPressed ? 1 : isHovered ? 0.6 : 0))
            )
            .onHover { isHovered = $0 }
    }
}
