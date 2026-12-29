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

/// What the detail pane of Calendar, Contacts and Tasks shows before anything
/// is selected, on the Mac and on a wide iPad: a short overview at the place
/// where the details will be.
struct PIMOverview<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    var subtitle: String?
    /// Title of the button that makes a new item; nil when nothing can be made here.
    var newTitle: String?
    var onNew: () -> Void = {}
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: title)
                        .brevFont(.title)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(verbatim: subtitle)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                content()
                if let newTitle {
                    BrevButton(verbatim: newTitle, systemImage: "plus", style: .secondary, action: onNew)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(BrevSpacing.xl)
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }
}

/// A small heading over a group in an overview.
private struct PIMOverviewHeading: View {
    @Environment(\.brevTheme) private var theme
    let title: String

    var body: some View {
        Text(verbatim: title)
            .brevFont(.caption, desktopSize: 12)
            .fontWeight(.semibold)
            .foregroundStyle(theme.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The chosen day's events, then the next ones.
struct CalendarDayOverview: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let day: Date
    /// Nil when a list beside the overview already shows them.
    let events: [PIMEventOccurrence]?
    /// The first events after the day, within the dates the calendar shows.
    let upcoming: [PIMEventOccurrence]
    let collectionFor: (PIMEvent) -> PIMCollection?
    var now = Date()
    var onNewEvent: (() -> Void)?
    let onSelect: (PIMEventOccurrence.ID) -> Void

    var body: some View {
        PIMOverview(
            title: CalendarEventPresentation.daySectionTitle(for: day, calendar: calendar, now: now),
            subtitle: fullDate,
            newTitle: onNewEvent == nil ? nil : String(localized: "New Event", bundle: .module),
            onNew: { onNewEvent?() }
        ) {
            if let events, !events.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    ForEach(events) { row($0) }
                }
            } else {
                Text(verbatim: events == nil
                    ? String(localized: "Select an event to see its details.", bundle: .module)
                    : String(localized: "Nothing planned", bundle: .module))
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if !upcoming.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    PIMOverviewHeading(title: String(localized: "Coming up", bundle: .module))
                    ForEach(upcoming) { occurrence in
                        VStack(alignment: .leading, spacing: 0) {
                            if let start = CalendarEventPresentation.dayStart(for: occurrence, calendar: calendar) {
                                Text(verbatim: CalendarEventPresentation.daySectionTitle(
                                    for: start, calendar: calendar, now: now
                                ))
                                .brevFont(.caption, desktopSize: 12)
                                .foregroundStyle(theme.textSecondary.color)
                            }
                            row(occurrence)
                        }
                    }
                }
            }
        }
    }

    /// The full date, unless the title already is one.
    private var fullDate: String? {
        let isNear = [0, 1].contains { offset in
            calendar.date(byAdding: .day, value: offset, to: now).map { calendar.isDate(day, inSameDayAs: $0) } ?? false
        }
        return isNear ? CalendarGridLayout.dayTitle(for: day, calendar: calendar) : nil
    }

    private func row(_ occurrence: PIMEventOccurrence) -> some View {
        Button {
            onSelect(occurrence.id)
        } label: {
            CalendarEventRowView(occurrence: occurrence, collection: collectionFor(occurrence.event))
        }
        .brevPlainButtonStyle()
        .accessibilityHint(String(localized: "Shows the details", bundle: .module))
    }
}

/// How many open tasks are late, due today, later or without a date.
struct TasksOverview: View {
    /// Open tasks by when they are due.
    struct Counts: Equatable {
        var overdue = 0
        var today = 0
        var upcoming = 0
        var undated = 0

        init(tasks: [PIMTask], now: Date, calendar: Calendar) {
            for task in tasks {
                switch TaskRowPresentation.dueGroup(for: task, now: now, calendar: calendar) {
                case .today:
                    if TaskRowPresentation.isOverdue(task, now: now, calendar: calendar) {
                        overdue += 1
                    } else {
                        today += 1
                    }
                case .upcoming: upcoming += 1
                case .undated: undated += 1
                case .completed: break
                }
            }
        }

        var isEmpty: Bool { overdue + today + upcoming + undated == 0 }
    }

    @Environment(\.brevTheme) private var theme

    let title: String
    let counts: Counts
    var onNewTask: (() -> Void)?

    var body: some View {
        PIMOverview(
            title: title,
            subtitle: counts.isEmpty ? nil : String(localized: "Pick a task from the list.", bundle: .module),
            newTitle: onNewTask == nil ? nil : String(localized: "New Task", bundle: .module),
            onNew: { onNewTask?() }
        ) {
            if counts.isEmpty {
                Text("No open tasks", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                Grid(alignment: .leading, horizontalSpacing: BrevSpacing.lg, verticalSpacing: BrevSpacing.sm) {
                    row(TaskRowPresentation.overdueText(), "exclamationmark.circle", counts.overdue, isLate: true)
                    row(String(localized: "Due today", bundle: .module), "calendar", counts.today)
                    row(TaskRowPresentation.DueGroup.upcoming.title, "calendar.badge.clock", counts.upcoming)
                    row(TaskRowPresentation.DueGroup.undated.title, "tray", counts.undated)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ title: String, _ symbol: String, _ count: Int, isLate: Bool = false) -> some View {
        if count > 0 {
            GridRow {
                Label {
                    Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
                } icon: {
                    Image(systemName: symbol)
                        .foregroundStyle(isLate ? theme.danger.color : theme.textSecondary.color)
                        .frame(width: 18)
                }
                Text(count, format: .number)
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(isLate ? theme.danger.color : theme.textPrimary.color)
                    .gridColumnAlignment(.trailing)
            }
            .brevFont(.body)
            .accessibilityElement(children: .combine)
        }
    }
}

/// How many contacts there are, and whose birthday is next.
struct ContactsOverview: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let title: String
    let count: Int
    let birthdays: [ContactPresentation.UpcomingBirthday]
    var now = Date()
    var onNewContact: (() -> Void)?
    let onSelect: (PIMContact.ID) -> Void

    var body: some View {
        PIMOverview(
            title: title,
            subtitle: count == 0 ? nil : String(localized: "Pick a contact from the list.", bundle: .module),
            newTitle: onNewContact == nil ? nil : String(localized: "New Contact", bundle: .module),
            onNew: { onNewContact?() }
        ) {
            if !birthdays.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    PIMOverviewHeading(title: String(localized: "Upcoming birthdays", bundle: .module))
                    ForEach(birthdays) { birthday in
                        Button {
                            onSelect(birthday.contact.id)
                        } label: {
                            HStack(spacing: BrevSpacing.md) {
                                ContactMonogram(contact: birthday.contact, diameter: 32)
                                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                    Text(verbatim: birthday.contact.displayName)
                                        .brevFont(.body)
                                        .foregroundStyle(theme.textPrimary.color)
                                    Text(verbatim: CalendarEventPresentation.daySectionTitle(
                                        for: birthday.day, calendar: calendar, now: now
                                    ))
                                    .brevFont(.caption, desktopSize: 12)
                                    .foregroundStyle(theme.textSecondary.color)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .brevPlainButtonStyle()
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(String(localized: "Shows the details", bundle: .module))
                    }
                }
            }
        }
    }
}

extension ContactPresentation {
    /// A contact and the date of the next birthday.
    struct UpcomingBirthday: Identifiable, Equatable {
        let contact: PIMContact
        let day: Date

        var id: PIMContact.ID { contact.id }
    }

    /// The first birthdays within a month, today included. Birthdays are dates in
    /// the Gregorian calendar. Someone born on February 29 is listed on March 1
    /// in other years.
    static func upcomingBirthdays(
        in contacts: [PIMContact],
        now: Date,
        timeZone: TimeZone,
        days: Int = 30,
        limit: Int = 5
    ) -> [UpcomingBirthday] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Look up each contact in the coming dates, so a large directory stays quick.
        var coming: [Int: Date] = [:]
        for offset in 0 ... days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let month = parts.month, let dayOfMonth = parts.day else { continue }
            coming[month * 100 + dayOfMonth] = day
            if month == 3, dayOfMonth == 1, let year = parts.year, !isLeapYear(year) {
                coming[229] = day
            }
        }
        let upcoming = contacts.compactMap { contact -> UpcomingBirthday? in
            guard let date = contact.dates.first(where: { ($0.label ?? "birthday").lowercased() == "birthday" }),
                  let day = coming[date.month * 100 + date.day] else { return nil }
            return UpcomingBirthday(contact: contact, day: day)
        }
        return Array(upcoming.sorted {
            $0.day == $1.day
                ? $0.contact.displayName.localizedStandardCompare($1.contact.displayName) == .orderedAscending
                : $0.day < $1.day
        }.prefix(limit))
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }
}
