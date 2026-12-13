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
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28

    /// The user's display name, for the greeting.
    let displayName: String?
    /// Changes whenever the cached mail behind the digest may have changed.
    let refreshKey: Int
    /// Reads the digest from the local cache; nil keeps the current one.
    let load: (@escaping @MainActor @Sendable (TodayDigest) -> Void) async -> TodayDigest?
    /// Opens one conversation in the reader.
    let onOpen: (TodayDigest.Row) -> Void
    /// Opens the assistant; nil hides the button (no AI configured).
    let onAsk: (() -> Void)?
    /// Starts sequential triage mode (#293); nil hides the button.
    let onStartTriage: (() -> Void)?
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
        onStartTriage: (() -> Void)? = nil,
        activeSignInCode: SignInCodeSurfaceMatch? = nil,
        now: Date? = nil,
        preloaded: TodayDigest? = nil
    ) {
        self.displayName = displayName
        self.refreshKey = refreshKey
        self.load = load
        self.onOpen = onOpen
        self.onAsk = onAsk
        self.onStartTriage = onStartTriage
        self.activeSignInCode = activeSignInCode
        self.now = now ?? .now
        usesFixedClock = now != nil
        _digest = State(initialValue: preloaded)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.xl) {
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
                }
                #if os(macOS)
                if showsKeyHints {
                    Text(verbatim: MailSingleKeyShortcut.legend)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #endif
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, BrevSpacing.xl)
            .padding(.vertical, BrevSpacing.xxl)
            .frame(maxWidth: .infinity)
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
            Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale)).uppercased(with: locale))
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textTertiary.color)
            Text(verbatim: TodayGreeting.text(
                period: TodayGreeting.period(at: now),
                firstName: displayName.flatMap(TodayGreeting.firstName(from:))
            ))
            .brevFont(.largeTitle)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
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
                Text(verbatim: Self.summary(digest))
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if onAsk != nil || onStartTriage != nil {
                HStack(spacing: BrevSpacing.sm) {
                    if let onStartTriage {
                        Button(action: onStartTriage) {
                            Label {
                                Text("Start Triage", bundle: .module)
                            } icon: {
                                Image(systemName: "tray.full")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .tint(theme.accent.color)
                        .accessibilityIdentifier("today.startTriage")
                    }
                    if let onAsk {
                        Button(action: onAsk) {
                            Label {
                                Text("Ask about my mail", bundle: .module)
                            } icon: {
                                Image(systemName: "sparkles")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .tint(theme.accent.color)
                    }
                }
                .padding(.top, BrevSpacing.sm)
            }
        }
    }

    /// One sentence about the day, e.g. "3 conversations from people need
    /// you. 12 updates are unread."
    static func summary(_ digest: TodayDigest) -> String {
        let people = digest.waitingOnYouCount == 0
            ? String(localized: "Nothing from people needs you.", bundle: .module)
            : String(localized: "\(digest.waitingOnYouCount) conversations from people need you.", bundle: .module)
        guard digest.unreadUpdatesCount > 0 else { return people }
        return people + " "
            + String(localized: "\(digest.unreadUpdatesCount) updates are unread.", bundle: .module)
    }

    private func section(group: Section, title: String, count: Int, rows: [TodayDigest.Row]) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.xs) {
                Text(verbatim: title)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                Text(verbatim: "\(count)")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(rows.prefix(TodayDigestBuilder.rowLimit)) { row in
                rowView(row) { onOpen(row) }
            }
            if rows.count > TodayDigestBuilder.rowLimit {
                Button(String(localized: "Show all \(count)", bundle: .module)) { expandedSection = group }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("\(title), Show all \(count)", bundle: .module))
            }
        }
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
                        .lineLimit(1)
                    Text(verbatim: row.header.subject)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: BrevSpacing.sm)
                Text(verbatim: Self.timeText(row.dueAt ?? row.header.date, now: now, locale: locale))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .monospacedDigit()
            }
            .padding(.vertical, BrevSpacing.xs)
            .padding(.horizontal, BrevSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TodayRowButtonStyle())
        .accessibilityValue(row.header.isRead ? "" : String(localized: "Unread", bundle: .module))
        .accessibilityHint(String(localized: "Opens the conversation", bundle: .module))
    }

    /// Time for today, day and month otherwise.
    static func timeText(_ date: Date, now: Date, locale: Locale, calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now)
            ? date.formatted(.dateTime.hour().minute().locale(locale))
            : date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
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
