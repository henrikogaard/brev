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

import BrevCalendar
@testable import BrevMail
import BrevSettings
import Foundation
import SwiftUI
import Testing

/// Presentation contracts for the iOS PIM covers (audit findings P1-P4):
/// the empty-state Settings destination, month-cell and event accessibility
/// text, calendar navigation labels and task row accessibility.
///
/// Runtime lookups assert English: CI copies the string catalog without
/// compiling it, so plural and `nb` forms are checked in the catalog source.
@Suite("PIM native chrome presentation")
struct PIMNativeChromePresentationTests {
    #if os(iOS)
    @Test("Duo shares the system edge, a wide iPad reserves space and other windows use the bottom row")
    func workspacePlacement() {
        func placement(_ width: CGFloat, _ height: CGFloat, pad: Bool = false,
                       division: MailPaneDivisionOrientation? = nil) -> WorkspaceDockPlacement {
            WorkspaceDockPlacement.resolve(size: CGSize(width: width, height: height), isPad: pad, division: division)
        }
        #expect(placement(867, 629, division: .vertical) == .systemEdge)
        #expect(placement(669, 906, division: .horizontal) == .bottom)
        #expect(placement(1194, 834, pad: true) == .side)
        #expect(placement(834, 1194, pad: true) == .bottom)
        #expect(placement(660, 550, pad: true) == .bottom)
        #expect(placement(867, 350) == .bottom)
        #expect(placement(867, 600, division: .vertical) == .bottom)
        #expect(placement(867, 350, division: .vertical) == .bottom)
        #expect(placement(1100, 250, pad: true) == .bottom)
    }

    @Test("New Message sits beside the dock everywhere except on the Duo's system edge")
    func dockActionPlacement() {
        #expect(WorkspaceDockAction.fits(.bottom))
        #expect(WorkspaceDockAction.fits(.side))
        #expect(!WorkspaceDockAction.fits(.systemEdge))
    }

    @Test("Every section button offers an enlarged label at large text sizes")
    @MainActor
    func sectionButtonsShowLargeContent() {
        // Only a held finger opens the viewer, so check that the buttons carry the modifier.
        let body = BrevSectionSwitcher(selection: .constant(.mail)).body
        #expect(String(reflecting: type(of: body)).contains("LargeContentView"))
        let action = WorkspaceDockAction(title: "Compose", symbol: "square.and.pencil", isEnabled: true, perform: {})
        #expect(String(reflecting: type(of: WorkspaceDockButton(action: action).body)).contains("LargeContentView"))
    }
    #endif

    @Test("The main switcher includes Mail and every organizer in the same order")
    func workspaceDestinations() {
        #expect(BrevSection.allCases == [.mail, .calendar, .contacts, .tasks])
        #expect(BrevSection(link: .event(id: "event")) == .calendar)
        #expect(BrevSection(link: .contact(id: "person")) == .contacts)
        #expect(BrevSection(link: .task(id: "task")) == .tasks)
    }

    @Test("Reopening a selected organizer row after Back shows its detail again")
    @MainActor
    func reopenSelection() {
        var id: String? = "event"
        var column = NavigationSplitViewColumn.sidebar
        let selection = Binding(get: { id }, set: { id = $0 })
            .showingPIMDetail(in: Binding(get: { column }, set: { column = $0 }))
        selection.wrappedValue = "event"
        #expect(column == .detail)
        column = .sidebar
        selection.wrappedValue = nil
        #expect(id == nil)
        #expect(column == .sidebar)
        selection.wrappedValue = "other"
        #expect(id == "other")
        #expect(column == .detail)
    }

    @Test("An incoming section change waits until the open editor closes")
    @MainActor
    func editorDefersNavigation() {
        let route = BrevWorkspaceRoute()
        route.open(.contacts)
        route.isEditing = true
        route.open(.mail)
        #expect(route.section == .contacts)
        route.isEditing = false
        #expect(route.section == .mail)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 2
        return calendar
    }

    /// 2026-10-14 (a Wednesday) at 09:00 UTC.
    private static let day = calendar.date(
        from: DateComponents(year: 2026, month: 10, day: 14, hour: 9)
    )!

    private static func event(
        _ id: String,
        _ summary: String?,
        hour: Int = 9,
        minutes: Int = 60,
        isAllDay: Bool = false,
        location: String? = nil
    ) -> PIMEvent {
        let start = calendar.date(
            from: DateComponents(year: 2026, month: 10, day: 14, hour: hour)
        )!
        return PIMEvent(
            id: id,
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: id,
            summary: summary,
            location: location,
            start: start,
            end: start.addingTimeInterval(TimeInterval(minutes * 60)),
            isAllDay: isAllDay,
            syncedAt: start
        )
    }

    private static func task(
        due: Date? = nil,
        status: PIMTaskStatus = .needsAction,
        title: String? = "Buy milk",
        notes: String? = nil
    ) -> PIMTask {
        PIMTask(
            id: "t1",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t1",
            title: title,
            notes: notes,
            due: due,
            status: status
        )
    }

    // MARK: Empty states (P1)

    @Test("every PIM empty state opens Calendar & Contacts settings")
    func emptyStateDestination() {
        #expect(PIMNoSourcesPresentation.settingsSection == .calendarContacts)
    }

    @Test("empty-state copy is specific to each PIM surface")
    func emptyStateCopyIsSurfaceSpecific() {
        for kind in PIMNoSourcesPresentation.Kind.allCases {
            let expected: PIMNoSourcesPresentation.Copy
            switch kind {
            case .calendar:
                expected = .init(
                    title: "No Calendars",
                    message: "Connect a calendar account to see your events here.",
                    actionTitle: "Connect a Calendar…"
                )
            case .contacts:
                expected = .init(
                    title: "No Address Books",
                    message: "Connect a contacts account to see people here.",
                    actionTitle: "Connect Contacts…"
                )
            case .tasks:
                expected = .init(
                    title: "No Task Lists",
                    message: "Connect an account with task lists to see your tasks here.",
                    actionTitle: "Connect Task Lists…"
                )
            }

            let copy = PIMNoSourcesPresentation.copy(for: kind)

            #expect(copy == expected)
            #expect(!copy.message.contains("Settings →"))
        }
    }

    // MARK: Calendar navigation (P2)

    @Test("previous and next labels name the step for each layout")
    func navigationLabels() {
        #expect(CalendarNavigationPresentation.previousLabel(for: .day) == "Previous Day")
        #expect(CalendarNavigationPresentation.previousLabel(for: .week) == "Previous Week")
        #expect(CalendarNavigationPresentation.previousLabel(for: .month) == "Previous Month")
        #expect(CalendarNavigationPresentation.nextLabel(for: .day) == "Next Day")
        #expect(CalendarNavigationPresentation.nextLabel(for: .week) == "Next Week")
        #expect(CalendarNavigationPresentation.nextLabel(for: .month) == "Next Month")
        #expect(CalendarNavigationPresentation.previousLabel(for: .agenda) == "Previous")
        #expect(CalendarNavigationPresentation.nextLabel(for: .agenda) == "Next")
    }

    @Test("Only intentional horizontal swipes step the focused days, mirrored in right-to-left layouts")
    func focusSwipe() {
        func step(_ x: CGFloat, _ y: CGFloat, rtl: Bool = false) -> Int? {
            CalendarNavigationPresentation.dayStep(translation: CGSize(width: x, height: y), rightToLeft: rtl)
        }
        #expect(step(10, 3) == nil)
        #expect(step(-90, 72) == nil)
        #expect(step(-50, 5) == 1)
        #expect(step(44, -4) == -1)
        #expect(step(44, 0, rtl: true) == 1)
    }

    @Test("Week keeps the chosen day visible without squeezing seven columns into a phone")
    func weekWindow() {
        func window(_ focus: Int, _ width: CGFloat, large: Bool = false) -> Range<Int> {
            CalendarNavigationPresentation.weekWindow(count: 7, focus: focus, width: width, largeText: large)
        }
        #expect(window(0, 382) == 0 ..< 3)
        #expect(window(3, 402) == 2 ..< 5)
        #expect(window(6, 402) == 4 ..< 7)
        #expect(window(6, 382, large: true) == 6 ..< 7)
        #expect(window(3, 867) == 0 ..< 7)
        for width in [CGFloat(320), 382, 669, 834, 1194] {
            for index in 0 ..< 7 {
                #expect(window(index, width).contains(index))
            }
        }
    }

    @Test("the minimum control size meets the 44 pt touch target")
    func minimumControlSize() {
        #expect(CalendarNavigationPresentation.minimumControlSize >= 44)
    }

    // MARK: Month cells (P3)

    /// Raw (non-projected) occurrence row for the presentation
    /// helpers (ADR-0089).
    private static func occurrence(
        _ event: PIMEvent
    ) -> PIMEventOccurrence {
        PIMEventOccurrence(
            id: event.id,
            event: event,
            originalStart: event.start,
            start: event.start,
            end: event.end,
            occurrenceIndex: nil
        )
    }

    @Test("a month cell label names the day, the event count and the titles")
    func monthCellLabelListsEvents() {
        let events = [
            Self.event("e1", "Standup"),
            Self.event("e2", "Review", hour: 11),
            Self.event("e3", "Lunch", hour: 12)
        ]
        let label = CalendarMonthCellPresentation.accessibilityLabel(
            day: Self.day, events: events.map(Self.occurrence), isToday: false, calendar: Self.calendar
        )
        #expect(label == "Wednesday, October 14, 3 events: Standup, Review, Lunch")
    }

    @Test("a month cell label reaches events beyond the visible titles")
    func monthCellLabelCountsOverflow() {
        let events = (1 ... 5).map { Self.event("e\($0)", "Event \($0)", hour: 8 + $0) }
        let label = CalendarMonthCellPresentation.accessibilityLabel(
            day: Self.day, events: events.map(Self.occurrence), isToday: false, calendar: Self.calendar
        )
        #expect(label == "Wednesday, October 14, 5 events: Event 1, Event 2, Event 3, +2 more")
    }

    @Test("a month cell label says so for a day without events and for today")
    func monthCellLabelEmptyAndToday() {
        let empty = CalendarMonthCellPresentation.accessibilityLabel(
            day: Self.day, events: [].map(Self.occurrence), isToday: false, calendar: Self.calendar
        )
        let today = CalendarMonthCellPresentation.accessibilityLabel(
            day: Self.day, events: [].map(Self.occurrence), isToday: true, calendar: Self.calendar
        )
        #expect(empty == "Wednesday, October 14, No events")
        #expect(today == "Today, Wednesday, October 14, No events")
    }

    @Test("untitled events read as the placeholder title in a month cell")
    func monthCellLabelUntitled() {
        let label = CalendarMonthCellPresentation.accessibilityLabel(
            day: Self.day,
            events: [Self.event("e1", nil), Self.event("e2", "Standup")].map(Self.occurrence),
            isToday: false,
            calendar: Self.calendar
        )
        #expect(label.hasSuffix("(No title), Standup"))
    }

    @Test("a month cell shows at most three dots and flags the overflow")
    func monthCellDots() {
        #expect(CalendarMonthCellPresentation.dotCount(forEventCount: 0) == 0)
        #expect(CalendarMonthCellPresentation.dotCount(forEventCount: 2) == 2)
        #expect(CalendarMonthCellPresentation.dotCount(forEventCount: 9) == 3)
        #expect(!CalendarMonthCellPresentation.hasOverflow(eventCount: 3))
        #expect(CalendarMonthCellPresentation.hasOverflow(eventCount: 4))
    }

    @Test("an event count is plural in the catalog for en and nb")
    func eventCountPlural() throws {
        for language in ["en", "nb"] {
            let forms = try LocalizationCatalogTestSupport.pluralForms(key: "%lld events", language: language)
            #expect(forms["one"]?.contains("%lld") == true)
            #expect(forms["other"]?.contains("%lld") == true)
        }
        #expect(CalendarMonthCellPresentation.eventCountText(3) == "3 events")
    }

    // MARK: Event blocks (P3)

    @Test("an event block label carries the title and the time range")
    func eventBlockLabel() {
        let event = Self.event("e1", "Standup", hour: 9, minutes: 30)
        let label = CalendarEventPresentation.accessibilityLabel(for: Self.occurrence(event), calendar: Self.calendar)
        let time = CalendarEventPresentation.agendaTimeText(for: Self.occurrence(event), calendar: Self.calendar)
        #expect(label == "Standup, \(time)")
    }

    @Test("an all-day event label says all day and keeps the location")
    func eventBlockLabelAllDayWithLocation() {
        let label = CalendarEventPresentation.accessibilityLabel(
            for: Self.occurrence(
                Self.event("e1", "Offsite", isAllDay: true, location: "Oslo")
            ),
            calendar: Self.calendar
        )
        #expect(label == "Offsite, All day, Oslo")
    }

    // MARK: Tasks (P4)

    @Test("the completion toggle is labelled Completed and reads No while the task is open")
    func taskToggleOpen() {
        #expect(TaskRowPresentation.toggleLabel() == "Completed")
        #expect(TaskRowPresentation.toggleValue(for: Self.task()) == "No")
    }

    @Test("a completed task row toggle reads Yes")
    func taskToggleCompleted() {
        #expect(TaskRowPresentation.toggleValue(for: Self.task(status: .completed)) == "Yes")
    }

    @Test("overdue is a word, not only a colour, and never applies to completed tasks")
    func overdueIsText() {
        let now = Self.day
        let yesterday = now.addingTimeInterval(-86400)
        #expect(TaskRowPresentation.isOverdue(Self.task(due: yesterday), now: now))
        #expect(!TaskRowPresentation.isOverdue(Self.task(due: yesterday, status: .completed), now: now))
        #expect(!TaskRowPresentation.isOverdue(Self.task(due: now.addingTimeInterval(3600)), now: now))
        #expect(!TaskRowPresentation.isOverdue(Self.task(), now: now))
        #expect(TaskRowPresentation.overdueText() == "Overdue")
    }

    @Test("the row label speaks list, due date, overdue and read-only, keeping notes in detail")
    func rowLabel() {
        let now = Self.day
        let yesterday = now.addingTimeInterval(-86400)
        let label = TaskRowPresentation.rowLabel(
            for: Self.task(due: yesterday, notes: "2 litres"),
            now: now,
            calendar: Self.calendar,
            listTitle: "Groceries",
            readOnly: true
        )
        #expect(label.hasPrefix("Buy milk, Groceries, Due "))
        #expect(label.contains("9:00"))
        #expect(!label.contains("2 litres"))
        #expect(label.hasSuffix(", Overdue, Read-only"))
    }

    @Test("undated tasks speak their due status, including those with placeholder titles")
    func rowLabelBare() {
        let now = Self.day
        #expect(TaskRowPresentation.rowLabel(for: Self.task(), now: now, calendar: Self.calendar) == "Buy milk, No date")
        #expect(
            TaskRowPresentation.rowLabel(for: Self.task(title: nil), now: now, calendar: Self.calendar)
                == "Untitled task, No date"
        )
        #expect(TaskRowPresentation.dateColumn(for: Self.task(), now: now, calendar: Self.calendar) == "No date")
        #expect(TaskRowPresentation
            .dateColumn(for: Self.task(status: .completed), now: now, calendar: Self.calendar) == "Completed")
    }

    @Test("Today's timed deadlines use the display calendar’s clock on screen and in speech")
    func timedTaskClock() {
        let now = Self.day
        let task = Self.task(due: now)
        for (locale, time) in [("en_US", "9:00"), ("en_GB", "09:00")] {
            var calendar = Self.calendar
            calendar.locale = Locale(identifier: locale)
            #expect(TaskRowPresentation.dateColumn(for: task, now: now, calendar: calendar).hasPrefix(time))
            #expect(TaskRowPresentation.rowLabel(for: task, now: now, calendar: calendar).contains(time))
        }
    }

    @Test("floating date-only tasks avoid false overdue in Oslo and previous-day display west of UTC")
    func floatingDateOnlyTaskPresentationAcrossTimeZones() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        let floatingTask = PIMTask(
            id: "g-1",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "g-1",
            title: "File expense report",
            due: dec12MidnightUTC,
            dueIsDateOnly: true,
            status: .needsAction
        )
        #expect(TaskRowPresentation.dateColumn(for: floatingTask, now: dec12MidnightUTC, calendar: utc) == "Today")
        let legacyFloatingTask = PIMTask(
            id: "g-legacy",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "g-legacy",
            title: "Legacy Google task",
            due: dec12MidnightUTC,
            dueIsDateOnly: false,
            status: .needsAction,
            rawPayload: #"{"id":"g-legacy","title":"Legacy Google task","due":"2026-12-12T00:00:00.000Z"}"#
        )

        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        oslo.locale = Locale(identifier: "en_US")
        let osloDec12_1500 = try #require(oslo.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 15)))
        let osloDec13_0030 = try #require(oslo.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 30)))

        #expect(!TaskRowPresentation.isOverdue(floatingTask, now: osloDec12_1500, calendar: oslo))
        #expect(!TaskRowPresentation.isOverdue(legacyFloatingTask, now: osloDec12_1500, calendar: oslo))
        #expect(TaskRowPresentation.isOverdue(floatingTask, now: osloDec13_0030, calendar: oslo))

        var la = Calendar(identifier: .gregorian)
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        la.locale = Locale(identifier: "en_US")
        let laDec12_1700 = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17)))
        let laDec13_0030 = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 30)))

        #expect(!TaskRowPresentation.isOverdue(floatingTask, now: laDec12_1700, calendar: la))
        #expect(TaskRowPresentation.isOverdue(floatingTask, now: laDec13_0030, calendar: la))
        let laDueText = try #require(TaskRowPresentation.dueText(for: floatingTask, calendar: la))
        #expect(laDueText.contains("12"))
        #expect(!laDueText.contains("11"))
        let laLabel = TaskRowPresentation.rowLabel(for: floatingTask, now: laDec12_1700, calendar: la)
        #expect(laLabel.contains("12"))
        #expect(!laLabel.contains("Overdue"))

        // Timed task at Dec 12 16:00 PST (= Dec 13 00:00 UTC) stays timed.
        let dec13MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0)))
        let timedTask = PIMTask(
            id: "t-timed",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t-timed",
            title: "4 PM PST deadline",
            due: dec13MidnightUTC,
            dueIsDateOnly: false,
            status: .needsAction
        )
        let laDec12_1500 = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 15)))
        #expect(!TaskRowPresentation.isOverdue(timedTask, now: laDec12_1500, calendar: la))
        #expect(TaskRowPresentation.isOverdue(timedTask, now: laDec12_1700, calendar: la))
        let timedDueText = try #require(TaskRowPresentation.dueText(for: timedTask, calendar: la))
        #expect(timedDueText.contains("12"))
        la.locale = Locale(identifier: "en_GB")
        #expect(TaskRowPresentation.dateColumn(for: timedTask, now: laDec12_1700, calendar: la) == "16:00")
    }

    // MARK: Catalog

    @Test("new PIM chrome strings carry a Norwegian translation")
    func newStringsAreTranslated() throws {
        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let keys = [
            "No Calendars",
            "Connect a calendar account to see your events here.",
            "Connect a Calendar…",
            "No Address Books",
            "Connect a contacts account to see people here.",
            "Connect Contacts…",
            "No Task Lists",
            "Connect an account with task lists to see your tasks here.",
            "Connect Task Lists…",
            "Show full month", "Show selected week",
            "Previous Day", "Previous Week", "Previous Month",
            "Next Day", "Next Week", "Next Month",
            "No", "Overdue", "Due %@",
            "Delete this task?"
        ]
        for key in keys {
            let entry = strings[key] as? [String: Any]
            let localizations = entry?["localizations"] as? [String: Any]
            let nb = (localizations?["nb"] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect((nb?["value"] as? String)?.isEmpty == false, "missing nb for \(key)")
        }
    }
}
