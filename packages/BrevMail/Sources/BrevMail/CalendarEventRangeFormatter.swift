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

import Foundation

/// Formats an event's start–end range for display in the reader's calendar
/// invite card. Shared by the single-message and threaded readers so the two
/// surfaces can't drift apart.
enum CalendarEventRangeFormatter {
    /// A human-readable range string for a parsed calendar event.
    ///
    /// All-day events carry a floating `VALUE=DATE` that `ICSParser` pins to
    /// midnight UTC. They are therefore rendered in UTC, otherwise a viewer west
    /// of UTC would see the date a day early (an all-day "Jun 15" showing as
    /// "Jun 14"). Timed events render in the viewer's current zone as usual.
    ///
    /// - Parameters:
    ///   - start: Event start instant.
    ///   - end: Optional event end instant.
    ///   - isAllDay: Whether the event is an all-day (`VALUE=DATE`) event.
    ///   - separator: The glyph placed between two days, e.g. an en dash. The system writes the hours of one day.
    ///   - calendar: Calendar, locale and time zone used to display timed events.
    static func string(
        start: Date,
        end: Date?,
        isAllDay: Bool,
        separator: String,
        calendar: Calendar = .current
    ) -> String {
        if isAllDay {
            var utc = calendar
            utc.timeZone = .gmt
            let style = CalendarGridLayout.displayStyle(.dateTime.weekday(.wide).month().day().year(), calendar: utc)
            let first = start.formatted(style)
            // VALUE=DATE DTEND is the first day outside the event.
            guard let end, let last = utc.date(byAdding: .day, value: -1, to: end),
                  last > start else { return first }
            return "\(first) \(separator) \(last.formatted(style))"
        }
        let style = CalendarGridLayout.displayStyle(.dateTime.weekday(.wide).month().day().hour().minute(), calendar: calendar)
        guard let end, end > start else { return start.formatted(style) }
        guard calendar.isDate(start, inSameDayAs: end) else {
            return "\(start.formatted(style)) \(separator) \(end.formatted(style))"
        }
        // “Thursday, Jun 4, 9:00 – 9:30 AM”, as the system writes it.
        var range = Date.IntervalFormatStyle().weekday(.wide).month().day().hour().minute()
        range.calendar = calendar
        range.timeZone = calendar.timeZone
        range.locale = calendar.locale ?? .current
        return (start ..< end).formatted(range)
    }
}
