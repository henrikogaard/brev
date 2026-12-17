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

/// Grid math for the Calendar day/week/month layouts (ADR-0072 #6).
///
/// Pure functions over `PIMEvent` so the views stay thin and every rule
/// is testable without rendering. Two coverage rules matter:
///
/// - All-day events carry a floating `VALUE=DATE` pinned to midnight UTC
///   with an *exclusive* DTEND — a one-day event stores end = start + 1
///   day. Coverage is computed in UTC so a viewer west of UTC never sees
///   the event a day early.
/// - Timed events cover every local day their [start, end) interval
///   intersects, so a multi-day event appears on each day it touches and
///   an event ending exactly at midnight does not bleed into that day.
public enum CalendarGridLayout {
    /// One cell in the month grid — a real day plus its position
    /// relative to the displayed month.
    public struct MonthDay: Identifiable, Hashable, Sendable {
        public let id: String
        /// Start-of-day in the display zone.
        public let day: Date
        /// False for leading/trailing cells borrowed from adjacent
        /// months — the view dims them.
        public let inMonth: Bool

        public init(day: Date, inMonth: Bool) {
            id = String(day.timeIntervalSince1970)
            self.day = day
            self.inMonth = inMonth
        }
    }

    /// A timed event assigned to a horizontal lane inside a day column.
    /// `lane` / `laneCount` position the block when events overlap.
    public struct LanePlacement: Identifiable, Hashable, Sendable {
        /// The projected or raw occurrence row backing the block.
        public let occurrence: PIMEventOccurrence
        /// Minutes from the day's midnight to the event's visible start
        /// (clamped to the day boundary for spanning events).
        public let startMinute: Double
        /// Visible length in minutes, clamped to the day boundary.
        public let durationMinutes: Double
        /// Zero-based lane index within the overlap group.
        public let lane: Int
        /// Total lanes in the event's overlap group (1 = no overlap).
        /// Assigned when the sweep closes the group.
        public var laneCount: Int

        public var id: PIMEventOccurrence.ID { occurrence.id }

        public init(
            occurrence: PIMEventOccurrence,
            startMinute: Double,
            durationMinutes: Double,
            lane: Int,
            laneCount: Int
        ) {
            self.occurrence = occurrence
            self.startMinute = startMinute
            self.durationMinutes = durationMinutes
            self.lane = lane
            self.laneCount = laneCount
        }
    }

    /// Start near the selected meeting, retaining an hour of context where possible.
    static func initialHour(in placements: [LanePlacement], selected: PIMEventOccurrence.ID?) -> Int {
        let start = placements.first { $0.id == selected }?.startMinute ?? placements.map(\.startMinute).min() ?? 0
        return max(0, Int(start / 60) - 1)
    }

    // MARK: - Day coverage

    /// Whether an occurrence should render on the given day
    /// (start-of-day in the display zone). Undated rows cover no day.
    public static func coversDay(
        _ occurrence: PIMEventOccurrence,
        day: Date,
        calendar: Calendar
    ) -> Bool {
        guard let start = occurrence.start else { return false }
        var zone = calendar
        let dayStart: Date
        if occurrence.event.isAllDay {
            dayStart = CalendarEventPresentation.floatingDay(day, from: calendar.timeZone, to: .gmt)
            zone.timeZone = .gmt
        } else {
            dayStart = calendar.startOfDay(for: day)
        }
        guard let dayEnd = zone.date(
            byAdding: .day,
            value: 1,
            to: dayStart
        ) else { return false }
        let eventEnd = occurrence.end ?? start
        // A missing DTEND still occupies its start date, including midnight.
        if eventEnd == start { return start >= dayStart && start < dayEnd }
        // Half-open interval intersection: [start, end) ∩ [day, day+1).
        return start < dayEnd && eventEnd > dayStart
    }

    /// The occurrences covering one day, display-sorted: all-day rows
    /// first, then timed rows by start.
    public static func events(
        _ occurrences: [PIMEventOccurrence],
        onDay day: Date,
        calendar: Calendar
    ) -> [PIMEventOccurrence] {
        occurrences
            .filter { coversDay($0, day: day, calendar: calendar) }
            .sorted { lhs, rhs in
                if lhs.event.isAllDay != rhs.event.isAllDay {
                    return lhs.event.isAllDay
                }
                return (lhs.start ?? .distantPast)
                    < (rhs.start ?? .distantPast)
            }
    }

    /// The all-day occurrences covering one day — the day/week views
    /// pin these to a strip above the hour lanes.
    public static func allDayEvents(
        _ occurrences: [PIMEventOccurrence],
        onDay day: Date,
        calendar: Calendar
    ) -> [PIMEventOccurrence] {
        events(occurrences, onDay: day, calendar: calendar)
            .filter { $0.event.isAllDay }
    }

    // MARK: - Week

    /// The seven day-starts of the week containing `day`, honoring the
    /// calendar's first-weekday setting.
    public static func weekDays(
        containing day: Date,
        calendar: Calendar
    ) -> [Date] {
        let start = calendar.startOfDay(for: day)
        // weekday is 1-based Sunday-first; shift so firstWeekday is 0.
        let weekday = calendar.component(.weekday, from: start)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        guard let weekStart = calendar.date(
            byAdding: .day,
            value: -offset,
            to: start
        ) else { return [start] }
        return (0 ..< 7).compactMap {
            calendar.date(byAdding: .day, value: $0, to: weekStart)
        }
    }

    // MARK: - Month

    /// The month grid's cells: complete weeks covering the month
    /// containing `day`, padded with adjacent-month days so every row
    /// has seven cells.
    public static func monthDays(
        containing day: Date,
        calendar: Calendar
    ) -> [MonthDay] {
        guard let monthInterval = calendar.dateInterval(
            of: .month,
            for: day
        ) else { return [] }
        let firstWeek = weekDays(
            containing: monthInterval.start,
            calendar: calendar
        )
        guard let gridStart = firstWeek.first else { return [] }
        var cells: [MonthDay] = []
        var cursor = gridStart
        // Walk complete weeks until the grid covers the month's end.
        while cursor < monthInterval.end || cells.count % 7 != 0 {
            cells.append(
                MonthDay(
                    day: cursor,
                    inMonth: cursor >= monthInterval.start && cursor < monthInterval.end
                )
            )
            guard let next = calendar.date(
                byAdding: .day,
                value: 1,
                to: cursor
            ) else { break }
            cursor = next
        }
        return cells
    }

    /// The month grid shaped as weeks of seven cells.
    public static func monthWeeks(
        containing day: Date,
        calendar: Calendar
    ) -> [[MonthDay]] {
        let days = monthDays(containing: day, calendar: calendar)
        return stride(from: 0, to: days.count, by: 7).map {
            Array(days[$0 ..< min($0 + 7, days.count)])
        }
    }

    // MARK: - Timed lanes

    /// Lane assignments for one day's timed events, clipped to the day
    /// boundary so spanning events render as continuing blocks.
    ///
    /// Overlapping events share a group; each takes its own lane and the
    /// group's lane count so the view can split the column width.
    public static func timedLanes(
        _ occurrences: [PIMEventOccurrence],
        onDay day: Date,
        calendar: Calendar
    ) -> [LanePlacement] {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(
            byAdding: .day,
            value: 1,
            to: dayStart
        ) else { return [] }
        let timed = occurrences.filter {
            !$0.event.isAllDay && coversDay($0, day: day, calendar: calendar)
        }
        // Match the fixed 24-hour ruler. Two occurrences of a repeated hour
        // share a vertical position and must occupy separate horizontal lanes.
        func minute(_ date: Date) -> Double {
            if date == dayEnd { return 1440 }
            let time = calendar.dateComponents([.hour, .minute, .second], from: date)
            return Double((time.hour ?? 0) * 60 + (time.minute ?? 0)) + Double(time.second ?? 0) / 60
        }
        struct Clip {
            let occurrence: PIMEventOccurrence
            let start: Double
            let end: Double
        }
        var clips: [Clip] = timed.compactMap { occurrence in
            guard let start = occurrence.start else { return nil }
            let clipStart = max(start, dayStart)
            let clipEnd = min(occurrence.end ?? start, dayEnd)
            // Zero-length and inverted events still get a minimum
            // visible block rather than vanishing.
            let first = minute(clipStart)
            let last = minute(clipEnd)
            let duration = last > first ? last - first : max(1, clipEnd.timeIntervalSince(clipStart) / 60)
            return Clip(
                occurrence: occurrence,
                start: first,
                end: min(1440, first + duration)
            )
        }
        clips.sort { $0.start < $1.start }

        // Sweep-line: events overlapping the open lanes' latest end join
        // the group; a gap closes the group and assigns lane counts.
        var placements: [LanePlacement] = []
        var laneEnds: [Double] = []
        var group: [Int] = [] // indices into placements

        func closeGroup() {
            let count = laneEnds.count
            for index in group {
                placements[index].laneCount = count
            }
            laneEnds = []
            group = []
        }

        for clip in clips {
            // A start at or after every lane's end opens a fresh group.
            if let latestEnd = laneEnds.max(), clip.start >= latestEnd {
                closeGroup()
            }
            let lane: Int
            if let free = laneEnds.firstIndex(where: { clip.start >= $0 }) {
                lane = free
                laneEnds[free] = clip.end
            } else {
                lane = laneEnds.count
                laneEnds.append(clip.end)
            }
            placements.append(
                LanePlacement(
                    occurrence: clip.occurrence,
                    startMinute: clip.start,
                    durationMinutes: clip.end - clip.start,
                    lane: lane,
                    laneCount: 0 // assigned when the group closes
                )
            )
            group.append(placements.count - 1)
        }
        closeGroup()
        return placements
    }

    // MARK: - Display calendar

    /// The ruler shows wall-clock slots, even on a day with a DST transition.
    static func hourLabel(_ hour: Int, calendar: Calendar) -> String {
        var style = displayStyle(.dateTime.hour(), calendar: calendar)
        style.timeZone = .gmt
        return Date(timeIntervalSinceReferenceDate: TimeInterval(hour * 3600)).formatted(style)
    }

    /// Format in the same calendar and time zone used to place events.
    static func displayStyle(
        _ style: Date.FormatStyle,
        calendar: Calendar
    ) -> Date.FormatStyle {
        var styled = style
        styled.locale = calendar.locale ?? .current
        styled.calendar = calendar
        styled.timeZone = calendar.timeZone
        return styled
    }

    /// Toolbar title for the agenda's bounded 30-day window:
    /// "Oct 16 – Nov 14".
    public static func agendaTitle(
        covering interval: DateInterval,
        calendar: Calendar
    ) -> String {
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let last = calendar.date(
            byAdding: .day,
            value: -1,
            to: interval.end
        ) ?? interval.end
        let startText = interval.start.formatted(
            displayStyle(style, calendar: calendar)
        )
        let endText = last.formatted(
            displayStyle(style, calendar: calendar)
        )
        return "\(startText) – \(endText)"
    }

    /// Toolbar title for the day view: "Tuesday, September 22".
    public static func dayTitle(
        for day: Date,
        calendar: Calendar
    ) -> String {
        day.formatted(
            displayStyle(
                .dateTime.weekday(.wide).month(.wide).day(),
                calendar: calendar
            )
        )
    }

    /// Toolbar title for the week view: "Sep 21 – 27, 2026".
    public static func weekTitle(
        containing day: Date,
        calendar: Calendar
    ) -> String {
        let days = weekDays(containing: day, calendar: calendar)
        guard let first = days.first, let last = days.last else {
            return dayTitle(for: day, calendar: calendar)
        }
        let startText = first.formatted(
            displayStyle(
                .dateTime.month(.abbreviated).day(),
                calendar: calendar
            )
        )
        let endText = last.formatted(
            displayStyle(
                .dateTime.month(.abbreviated).day().year(),
                calendar: calendar
            )
        )
        return "\(startText) – \(endText)"
    }

    /// Toolbar title for the month view: "September 2026".
    public static func monthTitle(
        containing day: Date,
        calendar: Calendar
    ) -> String {
        day.formatted(
            displayStyle(
                .dateTime.month(.wide).year(),
                calendar: calendar
            )
        )
    }
}
