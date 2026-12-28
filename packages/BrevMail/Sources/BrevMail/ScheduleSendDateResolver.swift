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

/// Pure date math for the compose "Schedule Send" sheet.
///
/// Calendar is injected so tests can pin a specific date; the default
/// uses the user's current calendar so "Tonight 8pm" lands on the
/// right day in the right timezone.
enum ScheduleSendDateResolver {
    /// The ready-made times in the schedule sheet.
    enum Option: String, CaseIterable, Identifiable, Sendable {
        case inOneHour
        case tonightEight
        case tomorrowNine
        case nextMonday

        var id: String { rawValue }

        /// Names the day. The row shows the hour in the reader's own format.
        func title(now: Date, calendar: Calendar) -> String {
            switch self {
            case .inOneHour: String(localized: "In 1 hour", bundle: .module)
            case .tonightEight:
                if calendar.isDate(eveningAnchor(now: now, calendar: calendar), inSameDayAs: now) {
                    String(localized: "This evening", bundle: .module)
                } else {
                    String(localized: "Tomorrow evening", bundle: .module)
                }
            case .tomorrowNine: String(localized: "Tomorrow morning", bundle: .module)
            case .nextMonday: String(localized: "Next Monday", bundle: .module)
            }
        }

        /// System symbol used in the row.
        var symbolName: String {
            switch self {
            case .inOneHour: "clock"
            case .tonightEight: "moon"
            case .tomorrowNine: "sunrise"
            case .nextMonday: "calendar.badge.plus"
            }
        }
    }

    /// The ready-made times, soonest first. Two names for the same time appear once,
    /// under the first name.
    static func options(now: Date, calendar: Calendar) -> [Option] {
        var times = Set<Date>()
        let unique = Option.allCases.filter { times.insert(date(for: $0, now: now, calendar: calendar)).inserted }
        return unique.sorted { first, second in
            date(for: first, now: now, calendar: calendar) < date(for: second, now: now, calendar: calendar)
        }
    }

    /// The rows of the schedule sheet.
    static func choices(now: Date, calendar: Calendar) -> [TimeChoice] {
        options(now: now, calendar: calendar).map { option in
            TimeChoice(
                id: option.id,
                title: option.title(now: now, calendar: calendar),
                symbolName: option.symbolName,
                date: date(for: option, now: now, calendar: calendar)
            )
        }
    }

    /// Where the date of your own starts: the time the message has, or tomorrow
    /// morning when it has none or that time has passed.
    static func initialCustomDate(scheduled: Date?, now: Date, calendar: Calendar) -> Date {
        if let scheduled, scheduled > now { return scheduled }
        return date(for: .tomorrowNine, now: now, calendar: calendar)
    }

    /// Resolves a ready-made time to a date in the supplied calendar.
    static func date(
        for option: Option,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        switch option {
        case .inOneHour:
            return now.addingTimeInterval(60 * 60)
        case .tonightEight:
            return eveningAnchor(now: now, calendar: calendar)
        case .tomorrowNine:
            return morningAnchor(now: now, calendar: calendar, dayOffset: 1)
        case .nextMonday:
            return nextMondayMorning(now: now, calendar: calendar)
        }
    }

    /// Returns the next 8:00 PM strictly in the future relative to
    /// `now`. If 8 PM has already passed today, rolls over to
    /// tomorrow at 8 PM.
    private static func eveningAnchor(
        now: Date,
        calendar: Calendar
    ) -> Date {
        let components = calendar.dateComponents([.year, .month, .day], from: now)
        guard let startOfDay = calendar.date(from: components),
              let eveningStart = calendar.date(
                  bySettingHour: 20,
                  minute: 0,
                  second: 0,
                  of: startOfDay
              ) else {
            return now.addingTimeInterval(60 * 60)
        }
        if eveningStart > now {
            return eveningStart
        }
        return calendar.date(byAdding: .day, value: 1, to: eveningStart) ?? eveningStart
    }

    /// Returns the 9:00 AM of `now + dayOffset` days. Negative or
    /// zero offsets are normalized to "next available morning".
    private static func morningAnchor(
        now: Date,
        calendar: Calendar,
        dayOffset: Int
    ) -> Date {
        let base = calendar.date(byAdding: .day, value: dayOffset, to: now) ?? now
        let components = calendar.dateComponents([.year, .month, .day], from: base)
        return calendar.date(
            bySettingHour: 9,
            minute: 0,
            second: 0,
            of: calendar.date(from: components) ?? base
        ) ?? base
    }

    /// Returns 9:00 AM of the *next* Monday strictly in the future.
    /// If today is Monday, jumps to the following Monday so we never
    /// schedule "now or earlier".
    private static func nextMondayMorning(
        now: Date,
        calendar: Calendar
    ) -> Date {
        let weekday = calendar.component(.weekday, from: now)
        let daysUntilMonday: Int
        if weekday == Self.mondayWeekday {
            daysUntilMonday = 7
        } else {
            daysUntilMonday = (Self.mondayWeekday - weekday + 7) % 7
        }
        let target = calendar.date(byAdding: .day, value: max(daysUntilMonday, 1), to: now) ?? now
        let components = calendar.dateComponents([.year, .month, .day], from: target)
        return calendar.date(
            bySettingHour: 9,
            minute: 0,
            second: 0,
            of: calendar.date(from: components) ?? target
        ) ?? target
    }

    /// Foundation's weekday numbering is Sunday = 1, Monday = 2.
    private static let mondayWeekday = 2

    /// Lightweight formatter for the line that says when a message is sent.
    /// A date formatter does not take its time zone from the calendar.
    static func formattedScheduleDate(
        _ date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Copy shared by the schedule-send sheet and the app-level quit warning.
public enum ScheduleSendReliabilityPresentation {
    static let localDeliveryNotice = String(
        localized: "Brev must be open to send it. If Brev is closed at that time, the message is sent the next time you open Brev.",
        bundle: .module
    )

    /// What the question before Brev quits says about scheduled mail, or `nil` when none is waiting.
    /// - Parameter waitingCount: Messages that Brev sends by itself when their time comes.
    public static func quitWarningMessage(waitingCount: Int) -> String? {
        guard waitingCount > 0 else { return nil }
        if waitingCount == 1 {
            return String(
                localized: "A message is waiting to be sent. Brev must be open to send it. Otherwise it is sent the next time you open Brev.",
                bundle: .module
            )
        }
        return String(
            localized: "\(waitingCount) messages are waiting to be sent. Brev must be open to send them. Otherwise they are sent the next time you open Brev.",
            bundle: .module
        )
    }
}
