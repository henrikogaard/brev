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
import BrevBackend
import BrevDesign
import BrevSettings
import SwiftUI

/// Immutable snapshot of the background-mail status shown in the menu bar
/// item (ADR-0075). Built from `BackgroundMailCoordinator` values only, so
/// the menu content is provider-neutral and snapshot-testable.
public struct BackgroundMailStatusPresentation: Equatable, Sendable {
    public var unreadCount: Int
    public var lastSuccessfulRefresh: Date?
    public var lastFailureSummary: String?
    public var isRefreshing: Bool
    public var isManualSchedule: Bool
    var timeLocale: Locale = .autoupdatingCurrent
    var showsCounts = true
    var inboxes: [BackgroundMailMenu.Inbox] = []
    var meetings: [BackgroundMailMeeting] = []

    public init(
        unreadCount: Int = 0,
        lastSuccessfulRefresh: Date? = nil,
        lastFailureSummary: String? = nil,
        isRefreshing: Bool = false,
        isManualSchedule: Bool = false
    ) {
        self.unreadCount = unreadCount
        self.lastSuccessfulRefresh = lastSuccessfulRefresh
        self.lastFailureSummary = lastFailureSummary
        self.isRefreshing = isRefreshing
        self.isManualSchedule = isManualSchedule
    }

    @MainActor
    public init(coordinator: BackgroundMailCoordinator) {
        self.init(
            unreadCount: coordinator.menuUnreadCount,
            lastSuccessfulRefresh: coordinator.lastSuccessfulRefresh,
            lastFailureSummary: coordinator.lastFailureSummary,
            isRefreshing: coordinator.isRefreshing,
            isManualSchedule: coordinator.isManualSchedule
        )
        timeLocale = CalendarClockFormat.displayLocale()
        showsCounts = coordinator.menu.showsCounts
        inboxes = coordinator.menu.inboxes
        meetings = coordinator.menu.meetings
    }

    /// Single status line: in-flight check wins, then failures, then the
    /// manual-cadence disclosure, then the last check time.
    public var statusLine: String {
        if isRefreshing {
            return String(localized: "Checking…", bundle: .module)
        }
        if let lastFailureSummary {
            return String(localized: "The last check failed.", bundle: .module).explained(by: lastFailureSummary)
        }
        if isManualSchedule {
            return String(localized: "Automatic checking is off", bundle: .module)
        }
        if let lastSuccessfulRefresh {
            let time = lastSuccessfulRefresh.formatted(.dateTime.hour().minute().locale(timeLocale))
            return String(localized: "Last checked \(time)", bundle: .module)
        }
        return String(localized: "Not checked yet", bundle: .module)
    }

    /// Unread-count line, pluralized through the string catalog.
    public var unreadLine: String {
        String(localized: "\(unreadCount) unread", bundle: .module)
    }
}

/// Menu content for the macOS menu-bar extra (ADR-0075). Actions are
/// closures so the view stays platform- and app-agnostic.
public struct BackgroundMailStatusView: View {
    @Environment(\.openURL) private var openURL
    private let presentation: BackgroundMailStatusPresentation
    private let onOpenInbox: ((MailSourceID) -> Void)?
    private let onNewMessage: ((MailSourceID?) -> Void)?
    private let onCheckNow: () -> Void
    private let onOpenBrev: () -> Void
    private let onQuitBrev: () -> Void

    public init(
        presentation: BackgroundMailStatusPresentation,
        onOpenInbox: ((MailSourceID) -> Void)? = nil,
        onNewMessage: ((MailSourceID?) -> Void)? = nil,
        onCheckNow: @escaping () -> Void,
        onOpenBrev: @escaping () -> Void,
        onQuitBrev: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.onOpenInbox = onOpenInbox
        self.onNewMessage = onNewMessage
        self.onCheckNow = onCheckNow
        self.onOpenBrev = onOpenBrev
        self.onQuitBrev = onQuitBrev
    }

    public var body: some View {
        Text(presentation.statusLine)
        if presentation.showsCounts {
            Text(presentation.unreadLine)
        }
        if let onOpenInbox, !presentation.inboxes.isEmpty {
            Divider()
            ForEach(presentation.inboxes) { inbox in
                Button {
                    onOpenInbox(inbox.id)
                } label: {
                    if let unread = inbox.unread {
                        let count = String(localized: "\(unread) unread", bundle: .module)
                        Text(verbatim: "\(inbox.address) · \(count)")
                    } else {
                        Text(verbatim: inbox.address)
                    }
                }
            }
        }
        if !presentation.meetings.isEmpty {
            Divider()
            ForEach(presentation.meetings) { meeting in
                let time = meeting.start.formatted(.dateTime.hour().minute().locale(presentation.timeLocale))
                let title = String(meeting.title.prefix(42))
                if let shortcut = meeting.join {
                    Button {
                        guard shortcut.isAvailable(at: .now) else { return }
                        openURL(shortcut.url)
                    } label: {
                        let join = String(localized: "Join \(title) on \(shortcut.host)", bundle: .module)
                        Text(verbatim: "\(time) · \(join)")
                    }
                } else {
                    Text(verbatim: "\(time) · \(title)")
                }
            }
        }
        Divider()
        if let onNewMessage {
            Button(String(localized: "New Message", bundle: .module)) { onNewMessage(nil) }
            if presentation.inboxes.count > 1 {
                Menu(String(localized: "New Message From", bundle: .module)) {
                    ForEach(presentation.inboxes) { inbox in
                        Button { onNewMessage(inbox.id) } label: { Text(verbatim: inbox.address) }
                    }
                }
            }
        }
        Button(String(localized: "Check Now", bundle: .module), action: onCheckNow)
        Button(String(localized: "Open Brev", bundle: .module), action: onOpenBrev)
        Divider()
        Button(String(localized: "Quit Brev", bundle: .module), action: onQuitBrev)
    }
}
#endif
