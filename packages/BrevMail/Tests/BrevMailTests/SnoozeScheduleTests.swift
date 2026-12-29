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

@testable import BrevMail
import Foundation
import Testing

@Suite("SnoozeSchedule")
struct SnoozeScheduleTests {
    private static let en = Locale(identifier: "en_US")
    private static let nb = Locale(identifier: "nb_NO")

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(
            year: 2026, month: 10, day: day, hour: hour, minute: minute
        )) ?? .distantPast
    }

    // 2026-10-05 is a Monday, so 08 is Thursday, 09 Friday, 10 Saturday, 11 Sunday.
    private func wake(_ option: SnoozeQuickOption, now: Date) -> Date? {
        option.wakeDate(now: now, calendar: Self.calendar)
    }

    @Test("Monday morning offers every option with the expected times")
    func mondayMorningOffersEverything() {
        let now = Self.date(5, 10)
        let suggestions = SnoozeSchedule.suggestions(now: now, calendar: Self.calendar)

        #expect(suggestions.map(\.option) == [
            .laterToday, .thisEvening, .tomorrowMorning, .thisWeekend, .nextWeek
        ])
        #expect(suggestions.map(\.wakeDate) == [
            Self.date(5, 13), Self.date(5, 18), Self.date(6, 9), Self.date(10, 9), Self.date(12, 9)
        ])
    }

    @Test("This evening is offered strictly before 17:00")
    func eveningCutoff() {
        #expect(wake(.thisEvening, now: Self.date(5, 16, 59)) == Self.date(5, 18))
        #expect(wake(.thisEvening, now: Self.date(5, 17)) == nil)
        #expect(wake(.thisEvening, now: Self.date(5, 23)) == nil)
    }

    @Test("This weekend is Saturday 09:00 and only offered Monday to Thursday")
    func weekendWindow() {
        #expect(wake(.thisWeekend, now: Self.date(5, 10)) == Self.date(10, 9))
        #expect(wake(.thisWeekend, now: Self.date(8, 22)) == Self.date(10, 9))
        #expect(wake(.thisWeekend, now: Self.date(9, 10)) == nil)
        #expect(wake(.thisWeekend, now: Self.date(10, 10)) == nil)
        #expect(wake(.thisWeekend, now: Self.date(11, 10)) == nil)
    }

    @Test("Friday evening drops the weekend and a late evening drops this evening")
    func fridayLateShrinksTheList() {
        let suggestions = SnoozeSchedule.suggestions(now: Self.date(9, 20), calendar: Self.calendar)

        #expect(suggestions.map(\.option) == [.laterToday, .tomorrowMorning, .nextWeek])
        #expect(suggestions.map(\.wakeDate) == [
            Self.date(9, 23), Self.date(10, 9), Self.date(16, 9)
        ])
    }

    @Test("Later today is only offered while it is still today")
    func laterTodayStaysToday() {
        #expect(wake(.laterToday, now: Self.date(5, 20, 59)) == Self.date(5, 23, 59))
        #expect(wake(.laterToday, now: Self.date(5, 21)) == nil)
        let suggestions = SnoozeSchedule.suggestions(now: Self.date(5, 23), calendar: Self.calendar)
        #expect(suggestions.map(\.option) == [.tomorrowMorning, .thisWeekend, .nextWeek])
    }

    @Test("Later today gives way when This evening comes first")
    func laterTodayComesBeforeThisEvening() {
        #expect(wake(.laterToday, now: Self.date(5, 14, 59)) == Self.date(5, 17, 59))
        #expect(wake(.laterToday, now: Self.date(5, 15)) == nil)
        #expect(wake(.laterToday, now: Self.date(5, 16, 59)) == nil)
        #expect(wake(.laterToday, now: Self.date(5, 17)) == Self.date(5, 20))
    }

    @Test("the times are listed in the order they come, whenever the sheet opens")
    func soonestFirst() {
        for hour in 0 ..< 24 * 7 {
            let now = Self.date(5, 0).addingTimeInterval(Double(hour) * 3600 + 1800)
            let dates = SnoozeSchedule.suggestions(now: now, calendar: Self.calendar).map(\.wakeDate)
            #expect(dates == dates.sorted(), "at \(now)")
        }
    }

    @Test("the times are made again once one of them has passed")
    @MainActor
    func passedTimesLeave() {
        let opened = Self.date(5, 16, 58)
        let choices = { SnoozeSchedule.choices(now: $0, calendar: Self.calendar) }
        #expect(TimeChoiceSheet.moment(after: opened, now: Self.date(5, 17, 30), choices: choices) == opened)

        let evening = Self.date(5, 18)
        #expect(TimeChoiceSheet.moment(after: opened, now: evening, choices: choices) == evening)
        #expect(choices(opened).contains { $0.date == evening })
        #expect(choices(evening).allSatisfy { $0.date > evening })
    }

    @Test("A custom wake must lie in the future")
    func customWakeValidity() {
        let now = Self.date(5, 10)

        #expect(SnoozeSchedule.isValidCustomWake(Self.date(5, 10, 1), now: now))
        #expect(!SnoozeSchedule.isValidCustomWake(now, now: now))
        #expect(!SnoozeSchedule.isValidCustomWake(Self.date(5, 9), now: now))
    }

    @Test("Compact labels show the time alone for today and tomorrow, then weekday, then date")
    func compactLabels() {
        let now = Self.date(5, 10)
        func label(_ date: Date, _ locale: Locale = Self.en) -> String {
            SnoozeSchedule.label(
                for: date, now: now, calendar: Self.calendar, locale: locale, style: .compact
            )
        }

        #expect(!label(Self.date(5, 18)).contains("Today"))
        #expect(label(Self.date(5, 18)).hasPrefix("6:00"))
        #expect(label(Self.date(6, 9)).hasPrefix("9:00"))
        #expect(label(Self.date(10, 9)).hasPrefix("Sat"))
        #expect(!label(Self.date(10, 9)).contains("Oct"))
        #expect(label(Self.date(12, 9)).contains("Oct"))
        #expect(label(Self.date(12, 9)).contains("12"))
        // The relative words come from the string catalog (app language), not the
        // injected locale; the time and weekday follow the locale.
        #expect(label(Self.date(6, 9), Self.nb).contains("09:00"))
        #expect(label(Self.date(10, 9), Self.nb).contains("09:00"))
    }

    @Test("Spoken labels spell the weekday out")
    func spokenLabels() {
        let now = Self.date(5, 10)
        func label(_ date: Date, _ locale: Locale = Self.en) -> String {
            SnoozeSchedule.label(
                for: date, now: now, calendar: Self.calendar, locale: locale, style: .spoken
            )
        }

        #expect(label(Self.date(5, 18)).hasPrefix("Today"))
        #expect(label(Self.date(6, 9)).hasPrefix("Tuesday"))
        #expect(label(Self.date(10, 9)).hasPrefix("Saturday"))
        #expect(label(Self.date(12, 9)).hasPrefix("Monday"))
        #expect(label(Self.date(12, 9)).contains("October"))
        #expect(label(Self.date(6, 9), Self.nb).lowercased().hasPrefix("tirsdag"))
    }
}
