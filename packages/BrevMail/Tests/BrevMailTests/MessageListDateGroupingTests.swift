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
@testable import BrevMail
import Foundation
import Testing

@Suite("MessageListDateGrouping")
struct MessageListDateGroupingTests {
    @Test("groups received dates into Outlook-style sections")
    func groupsReceivedDatesIntoOutlookStyleSections() {
        let reference = Self.date(year: 2026, month: 5, day: 29, hour: 12)
        let calendar = Calendar(identifier: .gregorian)
        let headers = [
            Self.makeHeader(id: "today", daysBefore: 0, reference: reference, calendar: calendar),
            Self.makeHeader(id: "yesterday", daysBefore: 1, reference: reference, calendar: calendar),
            Self.makeHeader(id: "last-week", daysBefore: 8, reference: reference, calendar: calendar),
            Self.makeHeader(id: "two-weeks", daysBefore: 16, reference: reference, calendar: calendar),
            Self.makeHeader(id: "one-month", daysBefore: 35, reference: reference, calendar: calendar)
        ]

        let sections = MessageListDateGrouping.sections(
            for: headers,
            referenceDate: reference,
            calendar: calendar
        )

        #expect(sections.map(\.title) == [
            "Today",
            "Yesterday",
            "Last week",
            "Two weeks ago",
            "One month ago"
        ])
        #expect(sections.map { $0.headers.map(\.id) } == [
            ["today"],
            ["yesterday"],
            ["last-week"],
            ["two-weeks"],
            ["one-month"]
        ])
    }

    @Test("old dates group into years instead of large month counts")
    func oldDatesGroupIntoYearsInsteadOfLargeMonthCounts() {
        let reference = Self.date(year: 2026, month: 5, day: 29, hour: 12)
        let calendar = Calendar(identifier: .gregorian)
        let headers = [
            Self.makeHeader(id: "five-months", daysBefore: 150, reference: reference, calendar: calendar),
            Self.makeHeader(id: "one-year", daysBefore: 365, reference: reference, calendar: calendar),
            // ~164 months ago — previously rendered as "164 months ago".
            Self.makeHeader(id: "thirteen-years", daysBefore: 5000, reference: reference, calendar: calendar)
        ]

        let sections = MessageListDateGrouping.sections(
            for: headers,
            referenceDate: reference,
            calendar: calendar
        )

        #expect(sections.map(\.title) == ["5 months ago", "One year ago", "13 years ago"])
    }

    @Test("pinned messages are separated into a top section")
    func pinnedMessagesAreSeparatedIntoTopSection() {
        let reference = Self.date(year: 2026, month: 5, day: 29, hour: 12)
        let calendar = Calendar(identifier: .gregorian)
        let today = Self.makeHeader(id: "today", daysBefore: 0, reference: reference, calendar: calendar)
        let olderPinned = Self.makeHeader(id: "older", daysBefore: 16, reference: reference, calendar: calendar)

        let sections = MessageListDateGrouping.sections(
            for: [olderPinned, today],
            pinnedIDs: [olderPinned.id],
            referenceDate: reference,
            calendar: calendar
        )

        #expect(sections.map(\.title) == ["Pinned", "Today"])
        #expect(sections.map { $0.headers.map(\.id) } == [[olderPinned.id], [today.id]])
    }

    @Test("wake date override groups by today without changing the header date")
    func wakeDateOverrideUsesEffectiveDate() {
        let reference = Self.date(year: 2026, month: 5, day: 29, hour: 12)
        let calendar = Calendar(identifier: .gregorian)
        let oldHeader = Self.makeHeader(id: "woken", daysBefore: 16, reference: reference, calendar: calendar)
        let sections = MessageListDateGrouping.sections(
            for: [oldHeader],
            referenceDate: reference,
            calendar: calendar,
            dateOverrides: [oldHeader.id: reference]
        )

        #expect(sections.map(\.title) == ["Today"])
        #expect(oldHeader.date == calendar.date(byAdding: .day, value: -16, to: reference))
    }

    @Test("precomputed boundaries handle DST transitions, month-31 edge, and 20-year-old messages")
    func precomputedBoundariesMatchCalendarAcrossDSTAndLongHistory() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        // March 31 is 2 days after Europe/Oslo spring-forward DST and 30 days after March 1.
        let reference = try #require(DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 3,
            day: 31,
            hour: 12
        ).date)
        let march1 = try #require(DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 3,
            day: 1,
            hour: 12
        ).date)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: reference))
        let twentyYearsAgo = try #require(calendar.date(byAdding: .year, value: -20, to: reference))

        #expect(MessageListDateGrouping.sectionTitle(for: tomorrow, referenceDate: reference, calendar: calendar) == "Future")
        #expect(MessageListDateGrouping
            .sectionTitle(for: march1, referenceDate: reference, calendar: calendar) == "Earlier this month")
        #expect(MessageListDateGrouping
            .sectionTitle(for: twentyYearsAgo, referenceDate: reference, calendar: calendar) == "20 years ago")
    }

    @Test("in-place metadata patch updates read/flag state without rebuilding cached snapshot")
    func inPlaceMetadataPatchSkipsFullRebuild() {
        let reference = Self.date(year: 2026, month: 5, day: 29, hour: 12)
        let calendar = Calendar(identifier: .gregorian)
        let header = MessageHeader(
            id: "m1",
            threadID: "t1",
            folderID: "inbox",
            from: Correspondent(name: "Ada", email: "ada@example.org"),
            subject: "Budget",
            snippet: "Details",
            date: reference,
            isRead: false,
            isFlagged: false
        )
        let cache = MessageListPresentationSnapshotCache()
        let key = MessageListPresentationSnapshotCache.Key(
            groupByThread: true,
            pinnedMessageIDs: [],
            mailboxFilter: .none,
            workflowSourceID: MailSourceID(accountID: "acct", mailboxID: "acct"),
            workflowVisibilityMode: .active,
            workflowState: LocalMessageWorkflowState(),
            sourceID: nil,
            activeInboxCategory: .all,
            inboxClassificationModeRaw: "",
            inboxCategoryOverrideRevision: 0,
            mailboxSortOrder: .newestFirst,
            groupByDate: true,
            collapsedDateSectionIDs: [],
            temporalInvalidationKey: MailboxListTemporalInvalidationKey(
                expiredSnoozeCount: 0,
                lastWeekIncludedCount: 0
            ),
            calendarDay: calendar.startOfDay(for: reference),
            calendarIdentifier: calendar.identifier,
            calendarTimeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: "en_US",
            supportsThreadGrouping: true
        )
        var buildCount = 0
        let original = [header]
        let first = cache.snapshot(for: key, headers: original) {
            buildCount += 1
            return MessageListPresentationSnapshot(
                headers: original,
                pinnedMessageIDs: [],
                groupByDate: true,
                collapsedDateSectionIDs: [],
                referenceDate: reference,
                calendar: calendar,
                groupsThreads: true
            )
        }
        #expect(buildCount == 1)
        #expect(first.unreadHeaderCount == 1)

        var updated = header
        updated.isRead = true
        let newHeaders = [updated]
        cache.patchMetadataInPlace(ids: ["m1"], previousHeaders: original, newHeaders: newHeaders)

        let second = cache.snapshot(for: key, headers: newHeaders) {
            buildCount += 1
            return MessageListPresentationSnapshot(
                headers: newHeaders,
                pinnedMessageIDs: [],
                groupByDate: true,
                collapsedDateSectionIDs: [],
                referenceDate: reference,
                calendar: calendar,
                groupsThreads: true
            )
        }
        #expect(buildCount == 1)
        #expect(second.unreadHeaderCount == 0)
        #expect(second.headers.first?.isRead == true)
        #expect(second.headers.sharesRetainedBuffer(with: newHeaders))
        #expect(second.filteredUngroupedHeaders.sharesRetainedBuffer(with: second.headers))
        #expect(second.navigationHeaders.sharesRetainedBuffer(with: second.headers))
        #expect(first.navigationHeaders.first?.isRead == false)
        #expect(second.dateSections.first?.visibleHeaders.first?.isRead == true)
    }

    private static func makeHeader(
        id: String,
        daysBefore: Int,
        reference: Date,
        calendar: Calendar
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: id,
            folderID: "inbox",
            from: Correspondent(name: "Ada", email: "ada@example.org"),
            subject: id,
            snippet: "",
            date: calendar.date(byAdding: .day, value: -daysBefore, to: reference)!
        )
    }

    private static func date(year: Int, month: Int, day: Int, hour: Int) -> Date {
        DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(identifier: "UTC"),
            year: year,
            month: month,
            day: day,
            hour: hour
        ).date!
    }
}
