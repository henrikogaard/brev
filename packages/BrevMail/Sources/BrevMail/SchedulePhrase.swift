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

/// A typed time is a proposal. Keep the preview fixed while the user reviews it,
/// even if the sheet stays open past midnight or the phrase is relative to now.
struct SchedulePhrase {
    let text: String
    private let date: Date?

    init(_ text: String = "", now: Date = Date(), calendar: Calendar = .current) {
        self.text = text
        date = Self.parse(text, now: now, calendar: calendar)
    }

    var isPending: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func suggestion(at now: Date) -> Date? {
        guard let date, date > now else { return nil }
        return date
    }

    private static func parse(_ text: String, now: Date, calendar: Calendar) -> Date? {
        guard !text.isEmpty, text.utf8.count <= 128 else { return nil }
        let phrase = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let relative = phrase.wholeMatch(of: #/(?:in|om) ([0-9]{1,3}) (minutes?|minutt(?:er)?|min|hours?|timer?)/#) {
            guard let amount = Int(relative.1), amount > 0 else { return nil }
            let unit: Calendar.Component = relative.2.hasPrefix("min") ? .minute : .hour
            return calendar.date(byAdding: unit, value: amount, to: now)
        }

        // Only consume a complete day and clock expression. In particular,
        // do not silently discard a second time or a zone we don't understand.
        guard let match = phrase.wholeMatch(of: #/(.+?) (?:at |kl\.? ?|klokken )?([0-9]{1,2})(?:[:.]([0-9]{2}))?(?: ?(am|pm))?/#),
              var hour = Int(match.2) else { return nil }
        let minute = match.3.flatMap { Int($0) } ?? 0
        if let meridiem = match.4 {
            guard (1 ... 12).contains(hour) else { return nil }
            hour = (hour % 12) + (meridiem == "pm" ? 12 : 0)
        }
        guard hour < 24, minute < 60 else { return nil }

        let day = String(match.1)
        let offset: Int
        switch day {
        case "today", "i dag", "idag": offset = 0
        case "tomorrow", "i morgen", "imorgen": offset = 1
        case "day after tomorrow", "i overmorgen", "overmorgen": offset = 2
        default:
            let hourNow = calendar.component(.hour, from: now)
            let laterToday = hour > hourNow || (hour == hourNow && minute > calendar.component(.minute, from: now))
            guard let days = weekdayOffset(day, from: calendar.component(.weekday, from: now), laterToday: laterToday)
            else { return nil }
            offset = days
        }
        guard let target = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
        // Reject both skipped and repeated wall times at a DST transition.
        func resolve(_ policy: Calendar.RepeatedTimePolicy) -> Date? {
            calendar.date(
                bySettingHour: hour, minute: minute, second: 0, of: target,
                matchingPolicy: .strict, repeatedTimePolicy: policy
            )
        }
        guard let date = resolve(.first), calendar.isDate(date, inSameDayAs: target),
              date == resolve(.last) else { return nil }
        return date
    }

    private static let weekdays = [
        "sunday": 1, "søndag": 1, "monday": 2, "mandag": 2, "tuesday": 3, "tirsdag": 3,
        "wednesday": 4, "onsdag": 4, "thursday": 5, "torsdag": 5, "friday": 6, "fredag": 6,
        "saturday": 7, "lørdag": 7
    ]

    private static func weekdayOffset(_ day: String, from today: Int, laterToday: Bool) -> Int? {
        let parts = day.split(separator: " ")
        guard let name = parts.last, let weekday = weekdays[String(name)] else { return nil }
        let next = parts.count == 2 && (parts.first == "next" || parts.first == "neste")
        guard parts.count == 1 || next else { return nil }
        let offset = (weekday - today + 7) % 7
        return offset == 0 && (next || !laterToday) ? 7 : offset
    }
}
