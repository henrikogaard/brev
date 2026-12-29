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

@testable import BrevWidgets
import Foundation
import Testing

@Suite("When a message came, in the widget")
struct MailSummaryTimeTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .gmt
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour)) ?? .distantPast
    }

    private static func text(_ date: Date, language: String = "nb_NO") -> String {
        MailSummaryTime.text(for: date, now: Self.date(18, 1), calendar: calendar, locale: Locale(identifier: language))
    }

    @Test("clock for today, then the weekday, and from a week back the date")
    func wording() {
        #expect(Self.text(Self.date(18, 0)) == "00:00")
        // Ten minutes over midnight the evening before is already yesterday.
        #expect(!Self.text(Self.date(17, 23)).contains("23"))
        #expect(Self.text(Self.date(15, 12)).hasPrefix("man"))
        #expect(Self.text(Self.date(9, 12)).hasPrefix("9"))
        #expect(Self.text(Self.date(9, 12), language: "en_US") == "Jun 9")
    }
}
