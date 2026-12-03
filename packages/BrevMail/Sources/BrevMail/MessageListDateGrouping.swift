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
    /// classifying hundreds of headers avoids repeated Calendar boundary lookups.
    private struct ReferenceContext {
        let referenceDate: Date
        let startOfReferenceDay: Date
        let startOfYesterday: Date?
        let startOfReferenceMonth: Date
        let calendar: Calendar
        let todayTitle: String
        let yesterdayTitle: String
        let futureTitle: String
        let thisWeekTitle: String
        let lastWeekTitle: String
        let twoWeeksAgoTitle: String
        let earlierThisMonthTitle: String
        let oneMonthAgoTitle: String
        let oneYearAgoTitle: String

        init(referenceDate: Date, calendar: Calendar) {
            self.referenceDate = referenceDate
            self.calendar = calendar
            let todayStart = calendar.startOfDay(for: referenceDate)
            startOfReferenceDay = todayStart
            startOfYesterday = calendar.date(byAdding: .day, value: -1, to: todayStart)
            startOfReferenceMonth = MessageListDateGrouping.monthStart(for: referenceDate, calendar: calendar)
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
            if calendar.isDate(date, inSameDayAs: referenceDate) {
                return todayTitle
            }
            if let startOfYesterday,
               calendar.isDate(date, inSameDayAs: startOfYesterday) {
                return yesterdayTitle
            }

            let startOfMessageDay = calendar.startOfDay(for: date)
            let dayDelta = calendar.dateComponents([.day], from: startOfMessageDay, to: startOfReferenceDay).day ?? 0

            switch dayDelta {
            case ..<0:
                return futureTitle
            case 2 ... 6:
                return thisWeekTitle
            case 7 ... 13:
                return lastWeekTitle
            case 14 ... 29:
                return twoWeeksAgoTitle
            default:
                return monthTitle(for: date)
            }
        }

        private func monthTitle(for date: Date) -> String {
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
                return String(localized: "\(monthDelta) months ago", bundle: .module)
            default:
                // Past a year, group by years rather than showing absurd month
                // counts like "164 months ago".
                let years = monthDelta / 12
                return years == 1
                    ? oneYearAgoTitle
                    : String(localized: "\(years) years ago", bundle: .module)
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
