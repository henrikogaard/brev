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
import BrevCalendar
import BrevSettings
import Foundation
import Observation

/// A timed entry is still useful when it has no video link or is too early to join.
struct BackgroundMailMeeting: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var join: MeetingShortcut?

    static func project(_ snapshot: MailboxToolCalendarSnapshot, in interval: DateInterval) async -> [Self] {
        PIMOccurrenceProjector.project(snapshot.events, in: interval).occurrences.compactMap { occurrence in
            let event = occurrence.event
            guard !event.isAllDay, event.status != .cancelled,
                  let start = occurrence.start, let end = occurrence.end, start < end,
                  !MeetingShortcut.declined(event, by: snapshot.userEmails) else { return nil }
            return Self(
                id: occurrence.id, title: event.summary ?? String(localized: "Untitled event", bundle: .module),
                start: start, end: end, join: MeetingShortcut(occurrence: occurrence, userEmails: snapshot.userEmails)
            )
        }
    }

    /// Keep a call starting just after midnight reachable during its five-minute lead-in.
    static func visible(_ candidates: [Self], at date: Date, dayEnd: Date) -> [Self] {
        var joinable: [Self] = []
        var upcoming: [Self] = []
        for var meeting in candidates where meeting.end > date {
            if meeting.join?.isAvailable(at: date) == true {
                joinable.append(meeting)
            } else if meeting.start > date, meeting.start < dayEnd {
                meeting.join = nil
                upcoming.append(meeting)
            }
        }
        return Array((joinable + upcoming).prefix(4))
    }
}

/// The menu follows the main window's profile. Background refreshes can update
/// existing inboxes but must never add an account hidden by the user.
@MainActor
@Observable
final class BackgroundMailMenu {
    struct Inbox: Identifiable, Equatable, Sendable {
        let id: MailSourceID
        let address: String
        let unread: Int?

        init?(_ section: MailSourceSection, settings: NotificationSettings) {
            guard let inbox = section.folders.first(where: { $0.role == .inbox }) else { return nil }
            id = section.id
            address = section.mailbox.email.isEmpty ? section.title : section.mailbox.email
            let selected = settings.badgePolicy != .selectedSources
                || settings.accountOverride(for: section.account.id).badgeEnabled
            unread = settings.badgeEnabled && settings.badgePolicy != .off && selected ? inbox.unreadCount : nil
        }
    }

    enum Request: Equatable {
        case inbox(MailSourceID)
        case newMessage
        case composeFrom(MailSourceID)

        var source: MailSourceID? {
            switch self {
            case .inbox(let source), .composeFrom(let source): source
            case .newMessage: nil
            }
        }
    }

    private(set) var inboxes: [Inbox] = []
    private(set) var meetings: [BackgroundMailMeeting] = []
    private(set) var showsCounts = false
    var pendingRequest: Request?
    var calendarProvider: (@MainActor () async -> MailboxToolCalendarSnapshot)?
    private var calendarAllowed = false
    private var calendarActive = false
    @ObservationIgnored private var meetingTask: Task<Void, Never>?
    @ObservationIgnored private var changesTask: Task<Void, Never>?

    func update(sections: [MailSourceSection], settings: NotificationSettings, allowsCalendar: Bool) {
        let rows = sections.compactMap { Inbox($0, settings: settings) }
        if rows != inboxes { inboxes = rows }
        showsCounts = settings.badgeEnabled && settings.badgePolicy != .off
        if calendarAllowed != allowsCalendar {
            calendarAllowed = allowsCalendar
            reloadMeetings()
        }
    }

    func refreshCounts(from sections: [MailSourceSection], settings: NotificationSettings) {
        let updated = sections.compactMap { Inbox($0, settings: settings) }
        inboxes = inboxes.map { previous in updated.first { $0.id == previous.id } ?? previous }
    }

    func removeAccount(_ id: BrevAccount.ID) {
        inboxes.removeAll { $0.id.accountID == id }
        if pendingRequest?.source?.accountID == id { pendingRequest = nil }
        if inboxes.isEmpty {
            pendingRequest = nil
            calendarAllowed = false
            reloadMeetings()
        }
    }

    /// Resolve against live visible folders after a closed window has reloaded.
    func takeTarget(in sections: [MailSourceSection]) -> SourceFolderID? {
        guard let pendingInbox = pendingRequest?.source, !sections.isEmpty else { return nil }
        pendingRequest = nil
        guard let source = sections.first(where: { $0.id == pendingInbox }),
              let folder = source.folders.first(where: { $0.role == .inbox }) else { return nil }
        return SourceFolderID(sourceID: source.id, folderID: folder.id)
    }

    func setActive(_ active: Bool) {
        guard calendarActive != active else { return }
        calendarActive = active
        changesTask?.cancel()
        if active {
            changesTask = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .pimEventsCacheDidChange) {
                    guard !Task.isCancelled, let self else { return }
                    reloadMeetings()
                }
            }
        }
        reloadMeetings()
    }

    /// Refresh today's agenda at midnight and at each action boundary,
    /// without polling calendar services while the window is closed.
    private func reloadMeetings() {
        meetingTask?.cancel()
        meetings = []
        guard calendarActive, calendarAllowed, let calendarProvider else { return }
        meetingTask = Task { [weak self] in
            while !Task.isCancelled {
                let now = Date()
                let horizon = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)
                let snapshot = await calendarProvider()
                guard !Task.isCancelled else { return }
                let interval = DateInterval(start: now, end: horizon.addingTimeInterval(MeetingShortcut.leadTime))
                let candidates = await BackgroundMailMeeting.project(snapshot, in: interval)
                guard !Task.isCancelled else { return }
                while Date() < horizon {
                    let date = Date()
                    self?.meetings = BackgroundMailMeeting.visible(candidates, at: date, dayEnd: horizon)
                    let transition = candidates.flatMap { [$0.join?.availableFrom ?? $0.start, $0.end] }
                        .filter { $0 > date && $0 < horizon }.min() ?? horizon
                    do {
                        try await Task.sleep(for: .seconds(transition.timeIntervalSince(date)))
                    } catch {
                        return
                    }
                }
            }
        }
    }

    deinit {
        meetingTask?.cancel()
        changesTask?.cancel()
    }
}
#endif
