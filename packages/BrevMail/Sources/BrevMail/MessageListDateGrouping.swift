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

import BrevBackend
import Foundation

struct MessageListDateSection: Identifiable, Equatable {
    let title: String
    let headers: [MessageHeader]

    var id: String { title }
}

enum MessageListDateGrouping {
    /// Precomputed reference boundaries hoisted once per grouping pass so
    /// classifying thousands of headers compares `TimeInterval` thresholds
    /// instead of calling `Calendar` boundary APIs and `String(localized:)`
    /// per row.
    private final class ReferenceContext {
        let startOfReferenceMonth: Date
        let calendar: Calendar
        let startOfTomorrowTime: TimeInterval
        let startOfTodayTime: TimeInterval
        let startOfYesterdayTime: TimeInterval
        let startOfThisWeekTime: TimeInterval
        let startOfLastWeekTime: TimeInterval
        let startOfTwoWeeksAgoTime: TimeInterval
        /// Descending `(startTime, monthDelta)` pairs for months `0...11` ago.
        let recentMonthThresholds: [(start: TimeInterval, delta: Int)]
        /// Descending `(startTime, years)` pairs for years `1...15` ago.
        let recentYearThresholds: [(start: TimeInterval, years: Int)]
        let todayTitle: String
        let yesterdayTitle: String
        let futureTitle: String
        let thisWeekTitle: String
        let lastWeekTitle: String
        let twoWeeksAgoTitle: String
        let earlierThisMonthTitle: String
        let oneMonthAgoTitle: String
        let oneYearAgoTitle: String
        private var cachedMonthsAgoTitles: [Int: String] = [:]
        private var cachedYearsAgoTitles: [Int: String] = [:]

        init(referenceDate: Date, calendar: Calendar) {
            self.calendar = calendar
            let todayStart = calendar.startOfDay(for: referenceDate)
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart)
                ?? todayStart.addingTimeInterval(86400)
            let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
                ?? todayStart.addingTimeInterval(-86400)
            let thisWeekStart = calendar.date(byAdding: .day, value: -6, to: todayStart)
                ?? todayStart.addingTimeInterval(-6 * 86400)
            let lastWeekStart = calendar.date(byAdding: .day, value: -13, to: todayStart)
                ?? todayStart.addingTimeInterval(-13 * 86400)
            let twoWeeksAgoStart = calendar.date(byAdding: .day, value: -29, to: todayStart)
                ?? todayStart.addingTimeInterval(-29 * 86400)

            startOfTomorrowTime = tomorrowStart.timeIntervalSinceReferenceDate
            startOfTodayTime = todayStart.timeIntervalSinceReferenceDate
            startOfYesterdayTime = yesterdayStart.timeIntervalSinceReferenceDate
            startOfThisWeekTime = thisWeekStart.timeIntervalSinceReferenceDate
            startOfLastWeekTime = lastWeekStart.timeIntervalSinceReferenceDate
            startOfTwoWeeksAgoTime = twoWeeksAgoStart.timeIntervalSinceReferenceDate

            let referenceMonthStart = MessageListDateGrouping.monthStart(for: referenceDate, calendar: calendar)
            startOfReferenceMonth = referenceMonthStart

            var months: [(TimeInterval, Int)] = []
            months.reserveCapacity(12)
            for delta in 0 ... 11 {
                if let boundary = calendar.date(byAdding: .month, value: -delta, to: referenceMonthStart) {
                    months.append((boundary.timeIntervalSinceReferenceDate, delta))
                }
            }
            recentMonthThresholds = months

            var years: [(TimeInterval, Int)] = []
            years.reserveCapacity(15)
            for year in 1 ... 15 {
                if let boundary = calendar.date(byAdding: .month, value: -(year * 12 + 11), to: referenceMonthStart) {
                    years.append((boundary.timeIntervalSinceReferenceDate, year))
                }
            }
            recentYearThresholds = years

            todayTitle = String(localized: "Today", bundle: .module)
            yesterdayTitle = String(localized: "Yesterday", bundle: .module)
            futureTitle = String(localized: "Future", bundle: .module)
            thisWeekTitle = String(localized: "This week", bundle: .module)
            lastWeekTitle = String(localized: "Last week", bundle: .module)
            twoWeeksAgoTitle = String(localized: "Two weeks ago", bundle: .module)
            earlierThisMonthTitle = String(localized: "Earlier this month", bundle: .module)
            oneMonthAgoTitle = String(localized: "One month ago", bundle: .module)
            oneYearAgoTitle = String(localized: "One year ago", bundle: .module)
        }

        func sectionTitle(for date: Date) -> String {
            let timestamp = date.timeIntervalSinceReferenceDate
            if timestamp >= startOfTodayTime {
                return timestamp < startOfTomorrowTime ? todayTitle : futureTitle
            }
            if timestamp >= startOfYesterdayTime {
                return yesterdayTitle
            }
            if timestamp >= startOfThisWeekTime {
                return thisWeekTitle
            }
            if timestamp >= startOfLastWeekTime {
                return lastWeekTitle
            }
            if timestamp >= startOfTwoWeeksAgoTime {
                return twoWeeksAgoTitle
            }
            return monthTitle(for: date, timestamp: timestamp)
        }

        private func monthTitle(for date: Date, timestamp: TimeInterval) -> String {
            for (boundary, monthDelta) in recentMonthThresholds where timestamp >= boundary {
                switch monthDelta {
                case 0:
                    return earlierThisMonthTitle
                case 1:
                    return oneMonthAgoTitle
                default:
                    if let cached = cachedMonthsAgoTitles[monthDelta] {
                        return cached
                    }
                    let formatted = String(localized: "\(monthDelta) months ago", bundle: .module)
                    cachedMonthsAgoTitles[monthDelta] = formatted
                    return formatted
                }
            }

            for (boundary, years) in recentYearThresholds where timestamp >= boundary {
                if years == 1 {
                    return oneYearAgoTitle
                }
                if let cached = cachedYearsAgoTitles[years] {
                    return cached
                }
                let formatted = String(localized: "\(years) years ago", bundle: .module)
                cachedYearsAgoTitles[years] = formatted
                return formatted
            }

            let startOfMessageMonth = MessageListDateGrouping.monthStart(for: date, calendar: calendar)
            let monthDelta = calendar.dateComponents([.month], from: startOfMessageMonth, to: startOfReferenceMonth).month ?? 0
            switch monthDelta {
            case ..<0:
                return futureTitle
            case 0:
                return earlierThisMonthTitle
            case 1:
                return oneMonthAgoTitle
            case 2 ... 11:
                if let cached = cachedMonthsAgoTitles[monthDelta] {
                    return cached
                }
                let formatted = String(localized: "\(monthDelta) months ago", bundle: .module)
                cachedMonthsAgoTitles[monthDelta] = formatted
                return formatted
            default:
                // Past a year, group by years rather than showing absurd month
                // counts like "164 months ago".
                let years = monthDelta / 12
                if years == 1 {
                    return oneYearAgoTitle
                }
                if let cached = cachedYearsAgoTitles[years] {
                    return cached
                }
                let formatted = String(localized: "\(years) years ago", bundle: .module)
                cachedYearsAgoTitles[years] = formatted
                return formatted
            }
        }
    }

    static func sections(
        for headers: [MessageHeader],
        pinnedIDs: Set<MessageHeader.ID> = [],
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        dateOverrides: [MessageHeader.ID: Date] = [:]
    ) -> [MessageListDateSection] {
        var sections: [MessageListDateSection] = []
        let pinned = headers.filter { pinnedIDs.contains($0.id) }
        if !pinned.isEmpty {
            sections.append(MessageListDateSection(
                title: String(localized: "Pinned", bundle: .module),
                headers: pinned
            ))
        }

        let context = ReferenceContext(referenceDate: referenceDate, calendar: calendar)
        var currentTitle: String?
        var currentHeaders: [MessageHeader] = []
        for header in headers where !pinnedIDs.contains(header.id) {
            let title = context.sectionTitle(for: dateOverrides[header.id] ?? header.date)
            if currentTitle == title {
                currentHeaders.append(header)
            } else {
                appendSection(title: currentTitle, headers: currentHeaders, to: &sections)
                currentTitle = title
                currentHeaders = [header]
            }
        }
        appendSection(title: currentTitle, headers: currentHeaders, to: &sections)
        return sections
    }

    private static func appendSection(
        title: String?,
        headers: [MessageHeader],
        to sections: inout [MessageListDateSection]
    ) {
        guard let title, !headers.isEmpty else { return }
        sections.append(MessageListDateSection(title: title, headers: headers))
    }

    static func sectionTitle(
        for date: Date,
        referenceDate: Date,
        calendar: Calendar
    ) -> String {
        ReferenceContext(referenceDate: referenceDate, calendar: calendar)
            .sectionTitle(for: date)
    }

    private static func monthStart(for date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }
}
