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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Something in today's schedule, in the order it is shown.
enum TodayScheduleEntry: Identifiable, Equatable {
    case conflict(CalendarConflict)
    case invite(ProactiveInviteCollisionItem)
    case event(ProactiveScheduleItem)
    /// Events that are left out.
    case more(Int)

    var id: String {
        switch self {
        case .conflict(let conflict): "conflict-\(conflict.id)"
        case .invite(let invite): "invite-\(invite.header.id)-\(invite.inviteTitle)"
        case .event(let event): "event-\(event.id)"
        case .more: "more"
        }
    }

    /// What overlaps first, then what is left of the day.
    /// - Parameter nextOnly: Shows calls that can be joined now, or else just the
    ///   next event. For Home on iPhone, where the calendar is one tap away.
    static func entries(
        for schedule: ProactiveScheduleBriefing,
        at date: Date,
        nextOnly: Bool = false
    ) -> [TodayScheduleEntry] {
        let remaining = schedule.todayEvents.filter { $0.isAllDay || $0.end > date }
        let shown = events(from: remaining, at: date, nextOnly: nextOnly)
        var entries = schedule.conflicts.prefix(3).map(TodayScheduleEntry.conflict)
        entries += schedule.inviteCollisions.prefix(2).map(TodayScheduleEntry.invite)
        entries += shown.map(TodayScheduleEntry.event)
        if remaining.count > shown.count { entries.append(.more(remaining.count - shown.count)) }
        return entries
    }

    private static func events(
        from remaining: [ProactiveScheduleItem],
        at date: Date,
        nextOnly: Bool
    ) -> [ProactiveScheduleItem] {
        let joinable = remaining.filter { $0.meeting?.isAvailable(at: date) == true }
        if nextOnly {
            if !joinable.isEmpty { return Array(joinable.prefix(4)) }
            if let next = remaining.first(where: { !$0.isAllDay }) ?? remaining.first { return [next] }
        }
        let ids = Set(joinable.map(\.id))
        return Array((joinable + remaining.filter { !ids.contains($0.id) }).prefix(4))
    }
}

/// Today's events, with anything that overlaps on top.
struct TodayScheduleSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    private var calendarClock = CalendarDisplayClock()

    let schedule: ProactiveScheduleBriefing
    /// Set in snapshot tests. Otherwise the section follows the clock.
    let fixedNow: Date?
    let onOpenCalendar: (() -> Void)?
    let onOpenInvite: (ProactiveInviteCollisionItem) -> Void

    /// Creates the section.
    init(
        schedule: ProactiveScheduleBriefing,
        fixedNow: Date?,
        onOpenCalendar: (() -> Void)?,
        onOpenInvite: @escaping (ProactiveInviteCollisionItem) -> Void
    ) {
        self.schedule = schedule
        self.fixedNow = fixedNow
        self.onOpenCalendar = onOpenCalendar
        self.onOpenInvite = onOpenInvite
    }

    var body: some View {
        if let fixedNow {
            section(at: fixedNow)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                section(at: context.date)
            }
        }
    }

    @ViewBuilder
    private func section(at date: Date) -> some View {
        #if os(iOS)
        let entries = TodayScheduleEntry.entries(for: schedule, at: date, nextOnly: onOpenCalendar != nil)
        #else
        let entries = TodayScheduleEntry.entries(for: schedule, at: date)
        #endif
        if !entries.isEmpty {
            TodaySection(
                String(localized: "today.schedule.title", defaultValue: "Schedule", bundle: .module),
                link: onOpenCalendar.map {
                    TodaySectionLink(title: String(localized: "Open Calendar", bundle: .module), action: $0)
                }
            ) {
                TodayRows(items: entries) { row($0, at: date) }
            }
        }
    }

    @ViewBuilder
    private func row(_ entry: TodayScheduleEntry, at date: Date) -> some View {
        switch entry {
        case .conflict(let conflict):
            TodayRow(title: Self.headline(conflict), isStrong: true, detail: hours(conflict.overlapInterval), lineLimit: 2) {
                TodayRowSymbol(systemImage: "exclamationmark.triangle", tint: theme.warning.color)
            } accessory: {}
                .accessibilityElement(children: .combine)
        case .invite(let invite):
            Button { onOpenInvite(invite) } label: {
                TodayRow(
                    title: Self.headline(invite), isStrong: true, detail: hours(invite.collision.overlapInterval),
                    lineLimit: 2
                ) {
                    TodayRowSymbol(systemImage: "envelope.badge", tint: theme.warning.color)
                } accessory: {}
            }
            .buttonStyle(TodayRowButtonStyle())
            .accessibilityHint(Text("Opens the conversation", bundle: .module))
        case .event(let event):
            eventRow(event, at: date)
        case .more(let count):
            // An empty picture keeps the text in line with the rows above.
            TodayRow(title: "", detail: Text("and \(count) more", bundle: .module)) { Color.clear } accessory: {}
        }
    }

    private func eventRow(_ event: ProactiveScheduleItem, at date: Date) -> some View {
        let meeting = event.meeting.flatMap { $0.isAvailable(at: date) ? $0 : nil }
        let time = event.isAllDay
            ? String(localized: "All day", bundle: .module)
            : hoursText(DateInterval(start: event.start, end: max(event.start, event.end)))
        let place = meeting?.host ?? event.location ?? event.calendarName
        return TodayRow(
            title: event.title,
            detail: Text(verbatim: time),
            secondDetail: place.isEmpty ? nil : Text(verbatim: place),
            lineLimit: 2
        ) {
            TodayRowSymbol(systemImage: event.meeting == nil ? "calendar" : "video")
        } accessory: {
            if let meeting {
                BrevButton("Join", size: .compact, bundle: .module) {
                    guard meeting.isAvailable(at: fixedNow ?? .now) else { return }
                    openURL(meeting.url)
                }
                .fixedSize()
                .accessibilityLabel(Text("Join \(event.title) on \(meeting.host)", bundle: .module))
                .help(meeting.host)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func hours(_ interval: DateInterval) -> Text {
        Text(verbatim: hoursText(interval))
    }

    private func hoursText(_ interval: DateInterval) -> String {
        CalendarEventPresentation.hours(
            start: interval.start, end: interval.end, calendar: calendarClock.displayCalendar
        )
    }

    /// Which events are in each other's way.
    static func headline(_ conflict: CalendarConflict) -> String {
        let first = title(conflict.primary.event.summary)
        switch conflict.kind {
        case .duplicateBooking:
            return String(localized: "\(first) is booked twice", bundle: .module)
        case .overlap:
            let second = title(conflict.secondary.event.summary)
            return String(localized: "\(first) and \(second) overlap", bundle: .module)
        }
    }

    /// Which event an unanswered invite is in the way of.
    static func headline(_ invite: ProactiveInviteCollisionItem) -> String {
        let event = title(invite.collision.occurrence.event.summary)
        return String(localized: "The invitation “\(invite.inviteTitle)” overlaps with \(event)", bundle: .module)
    }

    private static func title(_ summary: String?) -> String {
        guard let summary, !summary.isEmpty else { return String(localized: "Untitled event", bundle: .module) }
        return summary
    }
}

/// Tasks that are due today, or were due before.
struct TodayTasksSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    let tasks: [ProactiveTaskItem]
    let now: Date
    let onOpenTasks: (() -> Void)?

    private let limit = 3

    var body: some View {
        TodaySection(
            String(localized: "Tasks due", bundle: .module),
            count: tasks.count,
            link: onOpenTasks.map {
                TodaySectionLink(title: String(localized: "Open Tasks", bundle: .module), action: $0)
            }
        ) {
            TodayRows(items: Array(tasks.prefix(limit))) { task in
                TodayRow(
                    title: task.title, detail: detail(task),
                    secondDetail: task.isOverdue && !task.listName.isEmpty ? Text(verbatim: task.listName) : nil,
                    lineLimit: 2
                ) {
                    TodayRowSymbol(systemImage: "checklist", tint: task.isOverdue ? theme.danger.color : nil)
                } accessory: {
                    if let due = TodayPageView.taskDueText(task, now: now, locale: locale) {
                        TodayRowTime(text: due)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func detail(_ task: ProactiveTaskItem) -> Text? {
        if task.isOverdue { return Text("Overdue", bundle: .module).foregroundColor(theme.danger.color) }
        return task.listName.isEmpty ? nil : Text(verbatim: task.listName)
    }
}
