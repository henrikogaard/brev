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

// Different dates can share an elapsed-time bucket. Keep other examples from
// incrementing its hit count between a cache lookup and the exact assertion.
@Suite("MessageListDatePresentation", .serialized)
struct MessageListDatePresentationTests {
    @Test("Norwegian elapsed dates use the same positive age in parent and reply rows")
    func norwegianElapsedDatesAreConsistent() {
        let now = Self.date(year: 2026, month: 9, day: 29, hour: 12, minute: 0)
        let past = now.addingTimeInterval(-10800)
        let standard = MessageListDatePresentation.label(for: past, showsAbsoluteArrivalTime: false,
                                                         referenceDate: now, calendar: Self.calendar,
                                                         locale: Locale(identifier: "nb_NO"))
        let compact = MessageListDatePresentation.label(for: past, showsAbsoluteArrivalTime: false,
                                                        relativeStyle: .compact, referenceDate: now, calendar: Self.calendar,
                                                        locale: Locale(identifier: "nb_NO"))
        #expect(standard == compact)
        #expect(!standard.contains("-"))
        #expect(!standard.contains("−"))
    }

    @Test("absolute arrival labels show time for messages received today")
    func absoluteArrivalLabelsShowTimeForMessagesReceivedToday() {
        let label = MessageListDatePresentation.label(
            for: Self.date(year: 2026, month: 6, day: 3, hour: 9, minute: 5),
            showsAbsoluteArrivalTime: true,
            referenceDate: Self.date(year: 2026, month: 6, day: 3, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )

        #expect(label == "9:05 AM")
    }

    @Test("absolute arrival labels include date and time for messages not received today")
    func absoluteArrivalLabelsIncludeDateAndTimeForMessagesNotReceivedToday() {
        let label = MessageListDatePresentation.label(
            for: Self.date(year: 2026, month: 6, day: 2, hour: 20, minute: 30),
            showsAbsoluteArrivalTime: true,
            referenceDate: Self.date(year: 2026, month: 6, day: 3, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )

        #expect(label == "Jun 2, 8:30 PM")
    }

    @Test("absolute arrival labels include year for messages from another year")
    func absoluteArrivalLabelsIncludeYearForMessagesFromAnotherYear() {
        let label = MessageListDatePresentation.label(
            for: Self.date(year: 2025, month: 12, day: 31, hour: 23, minute: 59),
            showsAbsoluteArrivalTime: true,
            referenceDate: Self.date(year: 2026, month: 6, day: 3, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )

        #expect(label == "Dec 31, 2025, 11:59 PM")
    }

    @Test("sentinel dates show unknown date instead of relative age")
    func sentinelDatesShowUnknownDateInsteadOfRelativeAge() {
        let relativeLabel = MessageListDatePresentation.label(
            for: Date.distantPast,
            showsAbsoluteArrivalTime: false,
            referenceDate: Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        let absoluteLabel = MessageListDatePresentation.label(
            for: Date.distantPast,
            showsAbsoluteArrivalTime: true,
            referenceDate: Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )

        #expect(relativeLabel == "Unknown date")
        #expect(absoluteLabel == "Unknown date")
    }

    @Test("calendar labels show the time today, Yesterday, the weekday this week, then a date (#405)")
    func calendarLabelsReadLikeAClock() {
        // Monday 8 June 2026, noon UTC.
        let now = Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0)
        func label(_ date: Date, locale: Locale = Self.locale) -> String {
            MessageListDatePresentation.label(
                for: date,
                showsAbsoluteArrivalTime: false,
                relativeStyle: .calendar,
                referenceDate: now,
                calendar: Self.calendar,
                locale: locale,
                timeZone: Self.timeZone
            )
        }

        #expect(label(Self.date(year: 2026, month: 6, day: 8, hour: 9, minute: 5)) == "9:05 AM")
        #expect(label(Self.date(year: 2026, month: 6, day: 7, hour: 23, minute: 0)) == "Yesterday")
        #expect(label(Self.date(year: 2026, month: 6, day: 4, hour: 8, minute: 0)) == "Thu")
        #expect(label(Self.date(year: 2026, month: 5, day: 20, hour: 8, minute: 0)) == "May 20")
        #expect(label(Self.date(year: 2025, month: 12, day: 3, hour: 8, minute: 0)) == "12/3/25")
        #expect(!label(
            Self.date(year: 2026, month: 6, day: 8, hour: 9, minute: 5),
            locale: Locale(identifier: "nb_NO")
        ).contains("t"))
    }

    @Test("calendar labels are spoken as the full arrival time (#405)")
    func calendarLabelsSpeakTheArrivalTime() {
        let now = Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0)
        let spoken = MessageListDatePresentation.accessibilityLabel(
            for: Self.date(year: 2026, month: 6, day: 4, hour: 8, minute: 0),
            showsAbsoluteArrivalTime: false,
            relativeStyle: .calendar,
            referenceDate: now,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #expect(spoken == "Jun 4, 8:00 AM")
    }

    @Test("compact relative labels preserve sender space in narrow rows")
    func compactRelativeLabelsPreserveSenderSpaceInNarrowRows() {
        let referenceDate = Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0)

        #expect(MessageListDatePresentation.label(
            for: Self.date(year: 2026, month: 6, day: 8, hour: 10, minute: 0),
            showsAbsoluteArrivalTime: false,
            relativeStyle: .compact,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        ) == "2h")
        #expect(MessageListDatePresentation.label(
            for: Self.date(year: 2026, month: 6, day: 6, hour: 12, minute: 0),
            showsAbsoluteArrivalTime: false,
            relativeStyle: .compact,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        ) == "2d")
    }

    @Test("compact relative labels use a floored reference and hit the cache within its second")
    func compactRelativeLabelsUseFlooredReferenceAndCacheHits() {
        let referenceDate = Self.date(year: 2031, month: 2, day: 4, hour: 5, minute: 6)
        let flooredReferenceDate = Date(
            timeIntervalSinceReferenceDate: referenceDate.timeIntervalSinceReferenceDate.rounded(.down)
        )
        let referenceDates = [
            referenceDate.addingTimeInterval(0.2),
            referenceDate.addingTimeInterval(0.7)
        ]
        let dates = [
            flooredReferenceDate,
            flooredReferenceDate.addingTimeInterval(-120),
            flooredReferenceDate.addingTimeInterval(60)
        ]

        for locale in [Locale(identifier: "en"), Locale(identifier: "nb")] {
            for date in dates {
                let first = MessageListDatePresentation.compactRelativeLabel(
                    for: date,
                    referenceDate: referenceDates[0],
                    calendar: Self.calendar,
                    locale: locale
                )
                #expect(first == MessageListDatePresentation.compactRelativeLabelUncached(
                    for: date,
                    referenceDate: flooredReferenceDate,
                    calendar: Self.calendar,
                    locale: locale
                ))

                #if DEBUG
                let hitsBeforeSecondCall = MessageListDatePresentation.compactRelativeLabelCacheHitCountForTesting(
                    for: date,
                    referenceDate: referenceDates[1],
                    calendar: Self.calendar,
                    locale: locale
                )
                #endif
                let second = MessageListDatePresentation.compactRelativeLabel(
                    for: date,
                    referenceDate: referenceDates[1],
                    calendar: Self.calendar,
                    locale: locale
                )
                #expect(second == first)
                #if DEBUG
                #expect(
                    MessageListDatePresentation.compactRelativeLabelCacheHitCountForTesting(
                        for: date,
                        referenceDate: referenceDates[1],
                        calendar: Self.calendar,
                        locale: locale
                    ) == hitsBeforeSecondCall + 1
                )
                #endif
            }
        }
    }

    @Test("compact style never shortens the absolute-time preference")
    func compactStyleNeverShortensAbsoluteTimePreference() {
        let label = MessageListDatePresentation.label(
            for: Self.date(year: 2025, month: 12, day: 31, hour: 23, minute: 59),
            showsAbsoluteArrivalTime: true,
            relativeStyle: .compact,
            referenceDate: Self.date(year: 2026, month: 6, day: 3, hour: 12, minute: 0),
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )

        #expect(label == "Dec 31, 2025, 11:59 PM")
    }

    @Test("VoiceOver reads elapsed time in words instead of the abbreviated visible label")
    func accessibilityLabelSpellsOutElapsedTime() {
        let referenceDate = Self.date(year: 2026, month: 6, day: 8, hour: 12, minute: 0)
        func spoken(_ date: Date) -> String {
            MessageListDatePresentation.accessibilityLabel(
                for: date,
                showsAbsoluteArrivalTime: false,
                referenceDate: referenceDate,
                calendar: Self.calendar,
                locale: Self.locale,
                timeZone: Self.timeZone
            )
        }

        #expect(spoken(referenceDate.addingTimeInterval(-25 * 60)) == "25 minutes ago")
        #expect(spoken(referenceDate.addingTimeInterval(-2 * 3600)) == "2 hours ago")
        #expect(spoken(referenceDate.addingTimeInterval(-2 * 86400)) == "2 days ago")
    }

    @Test("VoiceOver keeps the absolute label when the user prefers absolute times")
    func accessibilityLabelKeepsAbsoluteTimes() {
        let date = Self.date(year: 2026, month: 6, day: 2, hour: 20, minute: 30)
        let referenceDate = Self.date(year: 2026, month: 6, day: 3, hour: 12, minute: 0)
        #expect(MessageListDatePresentation.accessibilityLabel(
            for: date,
            showsAbsoluteArrivalTime: true,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        ) == "Jun 2, 8:30 PM")
        #expect(MessageListDatePresentation.accessibilityLabel(
            for: Date.distantPast,
            showsAbsoluteArrivalTime: false,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        ) == "Unknown date")
    }

    @Test("calendar and absolute row labels hit the bounded cache on repeat renders")
    func calendarAndAbsoluteLabelsHitCache() {
        let referenceDate = Self.date(year: 2033, month: 6, day: 15, hour: 14, minute: 30)
        let messageDate = Self.date(year: 2033, month: 6, day: 12, hour: 9, minute: 45)

        let firstCalendar = MessageListDatePresentation.label(
            for: messageDate,
            showsAbsoluteArrivalTime: false,
            relativeStyle: .calendar,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #if DEBUG
        let calendarHitsBefore = MessageListDatePresentation.calendarLabelCacheHitCountForTesting(
            for: messageDate,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone,
            isAbsolute: false
        )
        #endif
        let secondCalendar = MessageListDatePresentation.label(
            for: messageDate,
            showsAbsoluteArrivalTime: false,
            relativeStyle: .calendar,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #expect(firstCalendar == secondCalendar)
        #if DEBUG
        #expect(MessageListDatePresentation.calendarLabelCacheHitCountForTesting(
            for: messageDate,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone,
            isAbsolute: false
        ) == calendarHitsBefore + 1)
        #endif

        let firstAbsolute = MessageListDatePresentation.accessibilityLabel(
            for: messageDate,
            showsAbsoluteArrivalTime: false,
            relativeStyle: .calendar,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #if DEBUG
        let absoluteHitsBefore = MessageListDatePresentation.calendarLabelCacheHitCountForTesting(
            for: messageDate,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone,
            isAbsolute: true
        )
        #endif
        let secondAbsolute = MessageListDatePresentation.accessibilityLabel(
            for: messageDate,
            showsAbsoluteArrivalTime: false,
            relativeStyle: .calendar,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #expect(firstAbsolute == secondAbsolute)
        #if DEBUG
        #expect(MessageListDatePresentation.calendarLabelCacheHitCountForTesting(
            for: messageDate,
            referenceDate: referenceDate,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone,
            isAbsolute: true
        ) == absoluteHitsBefore + 1)
        #endif
    }

    @Test("spoken and compact relative labels hit quantized age-bucket caches across seconds")
    func relativeLabelCachesHitAcrossQuantizedAgeBuckets() {
        let baseRef = Self.date(year: 2033, month: 4, day: 10, hour: 12, minute: 0)
        let fiveMinutesAgo = baseRef.addingTimeInterval(-5 * 60)
        let twoHoursAgo = baseRef.addingTimeInterval(-2 * 3600)
        let threeDaysAgo = baseRef.addingTimeInterval(-3 * 86400)

        let pairs: [(date: Date, laterRef: Date, expectedSpoken: String)] = [
            (fiveMinutesAgo, baseRef.addingTimeInterval(25), "5 minutes ago"),
            (twoHoursAgo, baseRef.addingTimeInterval(20 * 60), "2 hours ago"),
            (threeDaysAgo, baseRef.addingTimeInterval(6 * 3600), "3 days ago"),
        ]

        for entry in pairs {
            let firstCompact = MessageListDatePresentation.compactRelativeLabel(
                for: entry.date,
                referenceDate: baseRef,
                calendar: Self.calendar,
                locale: Self.locale
            )
            #if DEBUG
            let compactHitsBefore = MessageListDatePresentation.compactRelativeLabelCacheHitCountForTesting(
                for: entry.date,
                referenceDate: entry.laterRef,
                calendar: Self.calendar,
                locale: Self.locale
            )
            #endif
            let secondCompact = MessageListDatePresentation.compactRelativeLabel(
                for: entry.date,
                referenceDate: entry.laterRef,
                calendar: Self.calendar,
                locale: Self.locale
            )
            #expect(secondCompact == firstCompact)
            #if DEBUG
            #expect(
                MessageListDatePresentation.compactRelativeLabelCacheHitCountForTesting(
                    for: entry.date,
                    referenceDate: entry.laterRef,
                    calendar: Self.calendar,
                    locale: Self.locale
                ) == compactHitsBefore + 1
            )
            #endif

            let firstSpoken = MessageListDatePresentation.accessibilityLabel(
                for: entry.date,
                showsAbsoluteArrivalTime: false,
                referenceDate: baseRef,
                calendar: Self.calendar,
                locale: Self.locale,
                timeZone: Self.timeZone
            )
            #expect(firstSpoken == entry.expectedSpoken)
            #if DEBUG
            let spokenHitsBefore = MessageListDatePresentation.spokenRelativeLabelCacheHitCountForTesting(
                for: entry.date,
                referenceDate: entry.laterRef,
                calendar: Self.calendar,
                locale: Self.locale
            )
            #endif
            let secondSpoken = MessageListDatePresentation.accessibilityLabel(
                for: entry.date,
                showsAbsoluteArrivalTime: false,
                referenceDate: entry.laterRef,
                calendar: Self.calendar,
                locale: Self.locale,
                timeZone: Self.timeZone
            )
            #expect(secondSpoken == firstSpoken)
            #if DEBUG
            #expect(
                MessageListDatePresentation.spokenRelativeLabelCacheHitCountForTesting(
                    for: entry.date,
                    referenceDate: entry.laterRef,
                    calendar: Self.calendar,
                    locale: Self.locale
                ) == spokenHitsBefore + 1
            )
            #endif
        }
    }

    @Test("spoken relative labels do not share cache buckets across half-unit rounding boundaries")
    func spokenRelativeLabelsSeparateRoundingBoundaries() {
        let ref = Self.date(year: 2034, month: 5, day: 12, hour: 12, minute: 0)
        let fiveMinOneSec = ref.addingTimeInterval(-(5 * 60 + 1))
        let fiveMinFiftyNineSec = ref.addingTimeInterval(-(5 * 60 + 59))

        let first = MessageListDatePresentation.accessibilityLabel(
            for: fiveMinOneSec,
            showsAbsoluteArrivalTime: false,
            referenceDate: ref,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #if DEBUG
        let hitsBeforeSecond = MessageListDatePresentation.spokenRelativeLabelCacheHitCountForTesting(
            for: fiveMinFiftyNineSec,
            referenceDate: ref,
            calendar: Self.calendar,
            locale: Self.locale
        )
        #endif
        let second = MessageListDatePresentation.accessibilityLabel(
            for: fiveMinFiftyNineSec,
            showsAbsoluteArrivalTime: false,
            referenceDate: ref,
            calendar: Self.calendar,
            locale: Self.locale,
            timeZone: Self.timeZone
        )
        #expect(!first.isEmpty)
        #expect(!second.isEmpty)
        let uncachedFormatter = RelativeDateTimeFormatter()
        uncachedFormatter.unitsStyle = .full
        uncachedFormatter.locale = Self.locale
        uncachedFormatter.calendar = Self.calendar
        #expect(first == uncachedFormatter.localizedString(for: fiveMinOneSec, relativeTo: ref))
        #expect(second == uncachedFormatter.localizedString(for: fiveMinFiftyNineSec, relativeTo: ref))
        for offsetDays in [7, 8, 30] {
            let candidate = ref.addingTimeInterval(-Double(offsetDays) * 86400)
            let spoken = MessageListDatePresentation.accessibilityLabel(
                for: candidate,
                showsAbsoluteArrivalTime: false,
                referenceDate: ref,
                calendar: Self.calendar,
                locale: Self.locale,
                timeZone: Self.timeZone
            )
            #expect(spoken == uncachedFormatter.localizedString(for: candidate, relativeTo: ref))
        }
        #if DEBUG
        #expect(
            MessageListDatePresentation.spokenRelativeLabelCacheHitCountForTesting(
                for: fiveMinFiftyNineSec,
                referenceDate: ref,
                calendar: Self.calendar,
                locale: Self.locale
            ) == hitsBeforeSecond
        )
        #endif
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let timeZone = TimeZone(identifier: "UTC")!

    private static func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int
    ) -> Date {
        DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ).date!
    }
}
