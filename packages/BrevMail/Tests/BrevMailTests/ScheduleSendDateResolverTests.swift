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

@Suite("ScheduleSendDateResolver")
struct ScheduleSendDateResolverTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let mondayMorningUTC: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 8
        components.hour = 9
        components.minute = 0
        return utc.date(from: components) ?? Date(timeIntervalSince1970: 1_750_000_000)
    }()

    @Test("Matching instants appear once, including Sunday across daylight saving")
    func uniqueQuickPicks() throws {
        var calendar = Self.utc
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        for month in [3, 10] {
            let sunday = try #require(calendar.date(from: DateComponents(
                year: 2026,
                month: month,
                day: month == 3 ? 29 : 25,
                hour: 1
            )))
            let options = ScheduleSendDateResolver.options(now: sunday, calendar: calendar)
            #expect(options == [.inOneHour, .tonightEight, .tomorrowNine])
            let monday = try #require(calendar.date(byAdding: .day, value: 1, to: sunday))
            #expect(ScheduleSendDateResolver.options(now: monday, calendar: calendar) == ScheduleSendDateResolver.Option.allCases)
        }
        let evening = try #require(Self.utc.date(bySettingHour: 19, minute: 0, second: 0, of: Self.mondayMorningUTC))
        let picks = ScheduleSendDateResolver.options(now: evening, calendar: Self.utc)
        #expect(picks.contains(.inOneHour))
        #expect(!picks.contains(.tonightEight))
    }

    @Test("the times are listed in the order they come, whenever the sheet opens")
    func soonestFirst() {
        for hour in 0 ..< 24 * 7 {
            let now = Self.mondayMorningUTC.addingTimeInterval(Double(hour) * 3600 + 1800)
            let dates = ScheduleSendDateResolver.choices(now: now, calendar: Self.utc).map(\.date)
            #expect(dates == dates.sorted(), "at \(now)")
        }
    }

    @Test("a row names the day and leaves the hour to the reader's own format")
    func rowsNameTheDay() {
        let choices = ScheduleSendDateResolver.choices(now: Self.mondayMorningUTC, calendar: Self.utc)
        #expect(choices.map(\.title) == ["In 1 hour", "This evening", "Tomorrow morning", "Next Monday"])
        #expect(choices.allSatisfy { $0.title.rangeOfCharacter(from: .decimalDigits) == nil || $0.id == "inOneHour" })
        #expect(choices.allSatisfy { $0.date > Self.mondayMorningUTC })
    }

    @Test("a date of your own starts at the time the message has, or tomorrow morning")
    func initialCustomDate() {
        let now = Self.mondayMorningUTC
        let tomorrow = ScheduleSendDateResolver.date(for: .tomorrowNine, now: now, calendar: Self.utc)
        func initial(_ scheduled: Date?) -> Date {
            ScheduleSendDateResolver.initialCustomDate(scheduled: scheduled, now: now, calendar: Self.utc)
        }
        #expect(initial(nil) == tomorrow)
        #expect(initial(now.addingTimeInterval(7200)) == now.addingTimeInterval(7200))
        // A time that has passed can't be chosen again.
        #expect(initial(now.addingTimeInterval(-60)) == tomorrow)
    }

    @Test("in one hour adds exactly sixty minutes")
    func inOneHourAddsSixtyMinutes() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let result = ScheduleSendDateResolver.date(for: .inOneHour, now: now)
        #expect(result == now.addingTimeInterval(60 * 60))
    }

    @Test("The Schedule button has a Norwegian confirmation label")
    func scheduleConfirmation() throws {
        let catalog = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let entry = try #require(catalog["Schedule"] as? [String: Any])
        let languages = try #require(entry["localizations"] as? [String: Any])
        let nb = try #require(languages["nb"] as? [String: Any])
        #expect((nb["stringUnit"] as? [String: Any])?["value"] as? String == "Planlegg")
    }

    @Test("tonight eight returns later of today 8pm or tomorrow 8pm")
    func tonightEightRespectsTimeOfDay() {
        let morning = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 8))!
        let morningResult = ScheduleSendDateResolver.date(for: .tonightEight, now: morning, calendar: Self.utc)
        let option = ScheduleSendDateResolver.Option.tonightEight
        #expect(option.title(now: morning, calendar: Self.utc) == "This evening")
        #expect(morningResult == Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 20, minute: 0)))

        let lateEvening = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 22))!
        let lateResult = ScheduleSendDateResolver.date(for: .tonightEight, now: lateEvening, calendar: Self.utc)
        #expect(option.title(now: lateEvening, calendar: Self.utc) == "Tomorrow evening")
        #expect(lateResult == Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 9, hour: 20, minute: 0)))
    }

    @Test("tomorrow nine returns next day 9am")
    func tomorrowNineReturnsNextDayNineAM() {
        let now = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 15))!
        let result = ScheduleSendDateResolver.date(for: .tomorrowNine, now: now, calendar: Self.utc)
        #expect(result == Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 9, hour: 9, minute: 0)))
    }

    @Test("next Monday from a Sunday lands on the upcoming Monday")
    func nextMondayFromSunday() {
        let sunday = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 7, hour: 12))!
        let result = ScheduleSendDateResolver.date(for: .nextMonday, now: sunday, calendar: Self.utc)
        let expected = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9, minute: 0))
        #expect(result == expected)
    }

    @Test("next Monday from a Monday jumps a full week forward")
    func nextMondayFromMonday() {
        let mondayNoon = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 12))!
        let result = ScheduleSendDateResolver.date(for: .nextMonday, now: mondayNoon, calendar: Self.utc)
        let expected = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9, minute: 0))
        #expect(result == expected)
    }

    @Test("formatted schedule date includes date and time")
    func formattedScheduleDateIncludesDateAndTime() {
        let date = Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9, minute: 0))!
        let formatted = ScheduleSendDateResolver.formattedScheduleDate(date, calendar: Self.utc)
        #expect(!formatted.isEmpty)
        #expect(formatted.contains("8") || formatted.contains("08"))
    }

    @Test("the date reads in the time zone and language it is given, not the computer's")
    func formattedScheduleDateFollowsCalendarAndLocale() throws {
        let nine = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9)))
        var tokyo = Self.utc
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let norwegian = Locale(identifier: "nb_NO")
        let inUTC = ScheduleSendDateResolver.formattedScheduleDate(nine, calendar: Self.utc, locale: norwegian)
        let inTokyo = ScheduleSendDateResolver.formattedScheduleDate(nine, calendar: tokyo, locale: norwegian)
        #expect(inUTC.contains("09:00"))
        #expect(inTokyo.contains("18:00"))
        #expect(inUTC.contains("juni"))
    }

    @Test("the question before Brev quits says how many messages wait to be sent")
    func quitWarning() {
        #expect(ScheduleSendReliabilityPresentation.quitWarningMessage(waitingCount: 0) == nil)
        let one = ScheduleSendReliabilityPresentation.quitWarningMessage(waitingCount: 1)
        #expect(one?.hasPrefix("A message is waiting to be sent.") == true)
        let many = ScheduleSendReliabilityPresentation.quitWarningMessage(waitingCount: 3)
        #expect(many?.hasPrefix("3 messages are waiting to be sent.") == true)
    }

    @Test("scheduled send notice surfaces fully quit behavior")
    func scheduledSendNoticeSurfacesFullyQuitBehavior() {
        #expect(ScheduleSendReliabilityPresentation.localDeliveryNotice.contains("must be open"))
        #expect(ScheduleSendReliabilityPresentation.localDeliveryNotice.contains("next time you open Brev"))
    }
}
