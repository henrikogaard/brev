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

@Suite("Today's sections")
@MainActor
struct TodaySectionsTests {
    private static let noon = Date(timeIntervalSince1970: 1_797_000_000)

    private static func event(_ id: String, from start: Double, to end: Double, allDay: Bool = false) -> ProactiveScheduleItem {
        ProactiveScheduleItem(
            id: id, eventID: id, calendarName: "Work", title: id,
            start: noon.addingTimeInterval(start * 3600), end: noon.addingTimeInterval(end * 3600),
            isAllDay: allDay, location: nil, hasConflict: false
        )
    }

    private static func schedule(_ events: [ProactiveScheduleItem]) -> ProactiveScheduleBriefing {
        ProactiveScheduleBriefing(todayEvents: events, conflicts: [], dueTasks: [])
    }

    @Test("the schedule shows what is left of the day and counts the events it leaves out")
    func scheduleCountsWhatItLeavesOut() {
        let schedule = Self.schedule([
            Self.event("breakfast", from: -4, to: -3),
            Self.event("trip", from: -12, to: 12, allDay: true),
            Self.event("a", from: 1, to: 2), Self.event("b", from: 2, to: 3),
            Self.event("c", from: 3, to: 4), Self.event("d", from: 4, to: 5), Self.event("e", from: 5, to: 6),
        ])

        let entries = TodayScheduleEntry.entries(for: schedule, at: Self.noon)
        #expect(entries.map(\.id) == ["event-trip", "event-a", "event-b", "event-c", "more"])
        #expect(entries.last == .more(2))
    }

    @Test("Home on iPhone shows only the next event")
    func homeShowsTheNextEvent() {
        let schedule = Self.schedule([
            Self.event("trip", from: -12, to: 12, allDay: true),
            Self.event("next", from: 1, to: 2), Self.event("later", from: 2, to: 3),
        ])

        let entries = TodayScheduleEntry.entries(for: schedule, at: Self.noon, nextOnly: true)
        #expect(entries.map(\.id) == ["event-next", "more"])
        #expect(entries.last == .more(2))
        // Nothing is left out when the day has one event.
        let one = Self.schedule([Self.event("next", from: 1, to: 2)])
        #expect(TodayScheduleEntry.entries(for: one, at: Self.noon, nextOnly: true).map(\.id) == ["event-next"])
        #expect(TodayScheduleEntry.entries(for: .empty, at: Self.noon).isEmpty)
    }

    @Test("a clean-up names each sender once and leaves out kinds without mail")
    func cleanUpNamesTheSenders() {
        func message(_ id: String, _ sender: String, _ category: QuickSweepCategory) -> QuickSweepMessageRef {
            QuickSweepMessageRef(
                sourceID: MailSourceID(accountID: "account", mailboxID: "mailbox"),
                header: MessageHeader(
                    id: id, threadID: id, folderID: "inbox",
                    from: Correspondent(name: sender, email: "\(sender.lowercased())@example.com"),
                    subject: "Hello", snippet: "", date: Self.noon
                ),
                category: category
            )
        }
        let groups = TodayCleanUpSheet.groups(QuickSweepSummary(
            expiredSignInItems: [message("1", "Bank", .expiredSignIn)],
            resolvedAlertItems: [],
            unreadPromotionItems: [
                message("2", "Shop", .unreadPromotions), message("3", "Travel", .unreadPromotions),
                message("4", "Shop", .unreadPromotions),
            ]
        ))

        #expect(groups.map(\.category) == [.expiredSignIn, .unreadPromotions])
        #expect(groups.map(\.senders) == ["Bank", "Shop, Travel"])
        #expect(TodayCleanUpSheet.groups(.empty).isEmpty)
    }

    @Test("the weekday starts with a capital letter in every language")
    func weekdayStartsWithACapitalLetter() {
        let english = TodayPageView.dateTitle(Self.noon, locale: Locale(identifier: "en_US"))
        let norwegian = TodayPageView.dateTitle(Self.noon, locale: Locale(identifier: "nb_NO"))

        #expect(english.weekday.first?.isUppercase == true)
        #expect(norwegian.weekday.first?.isUppercase == true)
        #expect(norwegian.weekday.lowercased().hasSuffix("dag"))
        #expect(norwegian.date != english.date)
    }
}
