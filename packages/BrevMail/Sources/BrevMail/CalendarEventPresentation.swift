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
import Foundation

/// Presentation strings for cached calendar events (ADR-0072 browsing).
///
/// Pure functions over `PIMEvent` so the agenda and detail surfaces share
/// one formatting contract and stay testable without rendering a view.
/// All-day events carry a floating `VALUE=DATE` that the sync layer pins to
/// midnight UTC. Match its calendar date to the viewer's local day boundary.
public enum CalendarEventPresentation {
    /// Carry a date between storage and display without converting it as an instant.
    static func floatingDay(_ date: Date, from source: TimeZone, to destination: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        calendar.timeZone = destination
        return calendar.date(from: day) ?? calendar.startOfDay(for: date)
    }

    private static func dayStart(_ start: Date?, isAllDay: Bool, calendar: Calendar) -> Date? {
        guard let start else { return nil }
        return isAllDay
            ? floatingDay(start, from: .gmt, to: calendar.timeZone)
            : calendar.startOfDay(for: start)
    }

    /// The day an event buckets under in the agenda — the viewer's local
    /// day for timed events, the literal UTC date for all-day events.
    public static func dayStart(
        for event: PIMEvent,
        calendar: Calendar
    ) -> Date? {
        dayStart(event.start, isAllDay: event.isAllDay, calendar: calendar)
    }

    /// The day an occurrence buckets under — same rule as the
    /// event-based variant, reading the occurrence's displayed bounds
    /// (ADR-0089).
    public static func dayStart(
        for occurrence: PIMEventOccurrence,
        calendar: Calendar
    ) -> Date? {
        dayStart(occurrence.start, isAllDay: occurrence.event.isAllDay, calendar: calendar)
    }

    /// Compact row text for an occurrence row: "All day",
    /// "9:00 – 10:30", or a start-only time when the record carries no
    /// end. Reads the occurrence's bounds, not the master's.
    public static func agendaTimeText(
        for occurrence: PIMEventOccurrence,
        calendar: Calendar
    ) -> String {
        let times = agendaTimes(for: occurrence, calendar: calendar)
        guard let end = times.end else { return times.start }
        return "\(times.start) – \(end)"
    }

    /// Keep the two labels separate so the row never has to split a localized range.
    static func agendaTimes(
        for occurrence: PIMEventOccurrence,
        calendar: Calendar
    ) -> (start: String, end: String?) {
        if occurrence.event.isAllDay {
            return (String(localized: "All day", bundle: .module), nil)
        }
        guard let start = occurrence.start else {
            return (String(localized: "No time", bundle: .module), nil)
        }
        let style = CalendarGridLayout.displayStyle(.dateTime.hour().minute(), calendar: calendar)
        let end = occurrence.end.flatMap { calendar.isDate(start, inSameDayAs: $0) ? $0.formatted(style) : nil }
        return (start.formatted(style), end)
    }

    /// VoiceOver label for a grid occurrence block or chip: title, time
    /// range and location, e.g. "Standup, 9:00 – 9:30, Room 4".
    public static func accessibilityLabel(
        for occurrence: PIMEventOccurrence,
        calendar: Calendar
    ) -> String {
        var parts = [
            occurrence.event.summary ?? untitledTitle(),
            agendaTimeText(for: occurrence, calendar: calendar)
        ]
        if let location = occurrence.event.location, !location.isEmpty {
            parts.append(location)
        }
        return parts.joined(separator: ", ")
    }

    /// Section header for an agenda day bucket: "Today", "Tomorrow",
    /// or the localized weekday + date for anything further out.
    public static func daySectionTitle(
        for day: Date,
        calendar: Calendar,
        now: Date
    ) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return String(localized: "Today", bundle: .module)
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(day, inSameDayAs: tomorrow) {
            return String(localized: "Tomorrow", bundle: .module)
        }
        return day.formatted(CalendarGridLayout.displayStyle(.dateTime.weekday(.wide).month().day(), calendar: calendar))
    }

    /// Long-form range for the detail header, e.g.
    /// "Tuesday, September 22, 2026, 9:00 AM – 10:30 AM" or the all-day
    /// date. Multi-day timed events render start and end in full.
    public static func detailRangeText(for event: PIMEvent, calendar: Calendar = .current) -> String {
        guard let start = event.start else {
            return String(localized: "No scheduled time", bundle: .module)
        }
        return CalendarEventRangeFormatter.string(
            start: start,
            end: event.end,
            isAllDay: event.isAllDay,
            separator: "–",
            calendar: calendar
        )
    }

    /// Long-form range for the detail header of an occurrence row —
    /// the projected bounds, not the master's stored ones (ADR-0089).
    public static func detailRangeText(
        for occurrence: PIMEventOccurrence,
        calendar: Calendar = .current
    ) -> String {
        guard let start = occurrence.start else {
            return String(
                localized: "No scheduled time",
                bundle: .module
            )
        }
        return CalendarEventRangeFormatter.string(
            start: start,
            end: occurrence.end,
            isAllDay: occurrence.event.isAllDay,
            separator: "–",
            calendar: calendar
        )
    }

    /// The day and the hours on lines of their own, for the top of the event's page.
    /// An event that ends on another day has both ends in full on the first line.
    static func detailTimes(
        start: Date?, end: Date?, isAllDay: Bool, calendar: Calendar
    ) -> (day: String, hours: String?) {
        guard let start else { return (String(localized: "No scheduled time", bundle: .module), nil) }
        if isAllDay {
            return (
                CalendarEventRangeFormatter.string(
                    start: start, end: end, isAllDay: true, separator: "–", calendar: calendar
                ),
                String(localized: "All day", bundle: .module)
            )
        }
        if let end, !calendar.isDate(start, inSameDayAs: end) {
            return (
                CalendarEventRangeFormatter.string(
                    start: start, end: end, isAllDay: false, separator: "–", calendar: calendar
                ),
                nil
            )
        }
        let day = start.formatted(CalendarGridLayout.displayStyle(
            .dateTime.weekday(.wide).month(.wide).day().year(), calendar: calendar
        ))
        return (day, hours(start: start, end: end, calendar: calendar))
    }

    /// Where and when it is for people in the event's own time zone, when that isn't this one.
    static func elsewhere(event: PIMEvent, occurrence: PIMEventOccurrence?, calendar: Calendar) -> String? {
        guard !event.isAllDay, let identifier = event.timeZoneIdentifier, let zone = TimeZone(identifier: identifier),
              let start = occurrence.map(\.start) ?? event.start,
              zone.secondsFromGMT(for: start) != calendar.timeZone.secondsFromGMT(for: start) else { return nil }
        var there = calendar
        there.timeZone = zone
        let end = occurrence.map(\.end) ?? event.end
        return "\(TimeZonePresentation.title(for: identifier, at: start)), \(hours(start: start, end: end, calendar: there))"
    }

    /// “2:00 – 3:30 PM”, or just the start when there is no end.
    static func hours(start: Date, end: Date?, calendar: Calendar) -> String {
        guard let end, end > start else {
            return start.formatted(CalendarGridLayout.displayStyle(.dateTime.hour().minute(), calendar: calendar))
        }
        var style = Date.IntervalFormatStyle().hour().minute()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = calendar.locale ?? .current
        return (start ..< end).formatted(style)
    }

    /// Human-readable repeat rule: "Every 2 weeks on Monday and Friday",
    /// "Daily", "Monthly, until June 1, 2027". Falls back to a plain
    /// frequency word when the rule carries no modifiers.
    public static func recurrenceSummary(
        for rule: ICSParser.RecurrenceRule,
        calendar: Calendar
    ) -> String {
        var parts = [frequencyText(rule.frequency, interval: rule.interval)]
        if let byDay = rule.byDay, !byDay.isEmpty {
            let names = byDay
                .sorted { weekdayIndex($0) < weekdayIndex($1) }
                .map(weekdayName)
            parts.append(
                String(
                    localized: "on \(names.formatted(.list(type: .and)))",
                    bundle: .module
                )
            )
        }
        if let until = rule.until {
            parts.append(
                String(
                    localized: "until \(until.formatted(.dateTime.month().day().year()))",
                    bundle: .module
                )
            )
        } else if let count = rule.count {
            parts.append(
                count == 1
                    ? String(localized: "1 time", bundle: .module)
                    : String(localized: "\(count) times", bundle: .module)
            )
        }
        return parts.joined(separator: " ")
    }

    /// Whole phrases, because "every" follows the word after it in Norwegian and other languages.
    static func frequencyText(_ frequency: ICSParser.Frequency, interval: Int) -> String {
        guard interval > 1 else {
            return switch frequency {
            case .daily: String(localized: "Every day", bundle: .module)
            case .weekly: String(localized: "Every week", bundle: .module)
            case .monthly: String(localized: "Every month", bundle: .module)
            case .yearly: String(localized: "Every year", bundle: .module)
            }
        }
        return switch frequency {
        case .daily: String(localized: "Every \(interval) days", bundle: .module)
        case .weekly: String(localized: "Every \(interval) weeks", bundle: .module)
        case .monthly: String(localized: "Every \(interval) months", bundle: .module)
        case .yearly: String(localized: "Every \(interval) years", bundle: .module)
        }
    }

    /// The answer of an attendee.
    public static func rsvpText(for rsvp: PIMEventPerson.RSVP) -> String {
        switch rsvp {
        case .accepted:
            String(localized: "Accepted", bundle: .module)
        case .declined:
            String(localized: "Declined", bundle: .module)
        case .tentative:
            String(localized: "Maybe", bundle: .module)
        case .needsAction:
            String(localized: "No reply", bundle: .module)
        case .delegated:
            String(localized: "Delegated", bundle: .module)
        case .unknown:
            String(localized: "No reply", bundle: .module)
        }
    }

    /// Reminder row text: "15 minutes before" or the provider default.
    public static func reminderText(for reminder: PIMEventReminder) -> String {
        guard let minutes = reminder.minutesBefore else {
            return String(localized: "Default reminder", bundle: .module)
        }
        if minutes == 0 {
            return String(localized: "At start", bundle: .module)
        }
        // Singular and plural are separate keys chosen here: SwiftPM test
        // builds on older toolchains do not resolve catalog plural variations.
        if minutes < 60 {
            return minutesBeforeText(minutes)
        }
        if minutes < 60 * 24, minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1
                ? String(localized: "1 hour before", bundle: .module)
                : String(localized: "\(hours) hours before", bundle: .module)
        }
        if minutes % (60 * 24) == 0 {
            let days = minutes / (60 * 24)
            return days == 1
                ? String(localized: "1 day before", bundle: .module)
                : String(localized: "\(days) days before", bundle: .module)
        }
        return minutesBeforeText(minutes)
    }

    private static func minutesBeforeText(_ minutes: Int) -> String {
        minutes == 1
            ? String(localized: "1 minute before", bundle: .module)
            : String(localized: "\(minutes) minutes before", bundle: .module)
    }

    /// Status badge for cancelled/tentative events; nil for confirmed.
    public static func statusText(for status: PIMEventStatus) -> String? {
        switch status {
        case .confirmed: nil
        case .tentative:
            String(localized: "Tentative", bundle: .module)
        case .cancelled:
            String(localized: "Cancelled", bundle: .module)
        }
    }

    /// The local-only search corpus for an event — title, location,
    /// description, organizer and attendee names and addresses. Provider
    /// payloads are never searched here; the cache fields are.
    public static func searchableText(of event: PIMEvent) -> String {
        var fields: [String] = []
        if let summary = event.summary { fields.append(summary) }
        if let location = event.location { fields.append(location) }
        if let description = event.eventDescription {
            fields.append(description)
        }
        if let organizer = event.organizer {
            fields.append(organizer.email)
            if let name = organizer.name { fields.append(name) }
        }
        for attendee in event.attendees {
            fields.append(attendee.email)
            if let name = attendee.name { fields.append(name) }
        }
        return fields.joined(separator: "\n")
    }

    /// Whether an event matches a trimmed, case- and diacritic-insensitive
    /// query across the cached fields.
    public static func matches(_ event: PIMEvent, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return searchableText(of: event).range(
            of: trimmed,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) != nil
    }

    /// Whether the row is a projected occurrence past the series
    /// start — single-occurrence mutation is unavailable there
    /// (ADR-0089 §4).
    public static func isLaterOccurrence(
        _ occurrence: PIMEventOccurrence
    ) -> Bool {
        (occurrence.occurrenceIndex ?? 0) > 0
    }

    /// The detail-pane note for a selected later occurrence: mutation
    /// of a single later date is unavailable (ADR-0089 §4).
    public static func laterOccurrenceNote() -> String {
        String(
            localized:
            "Changing a single later date of a repeating event isn't available yet. Select the first date to change the whole series.",
            bundle: .module
        )
    }

    /// The detail-pane note for a series that cannot be fully
    /// projected (unsupported rule, exceptions, or bounds reached).
    public static func incompleteSeriesNote() -> String {
        String(
            localized:
            "Brev can't show every date of this repeating event yet.",
            bundle: .module
        )
    }

    /// The display name used when an event carries no summary.
    public static func untitledTitle() -> String {
        String(localized: "(No title)", bundle: .module)
    }

    private static func weekdayName(
        _ weekday: ICSParser.Weekday
    ) -> String {
        // Localized standalone weekday names, ordered Monday-first to
        // match the RFC 5545 BYDAY vocabulary.
        let symbols = Calendar.current.standaloneWeekdaySymbols
        return symbols[weekdayIndex(weekday)]
    }

    /// Sunday-first index matching `Calendar.standaloneWeekdaySymbols`.
    private static func weekdayIndex(_ weekday: ICSParser.Weekday) -> Int {
        switch weekday {
        case .sunday: return 0
        case .monday: return 1
        case .tuesday: return 2
        case .wednesday: return 3
        case .thursday: return 4
        case .friday: return 5
        case .saturday: return 6
        }
    }
}
