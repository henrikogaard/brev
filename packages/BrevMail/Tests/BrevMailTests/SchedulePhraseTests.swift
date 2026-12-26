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

@Suite("Typed scheduling for Snooze, Schedule send and Calendar")
struct SchedulePhraseTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }

    // 5 October 2026 is a Monday in Oslo.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func parse(_ text: String, now: Date) -> Date? {
        SchedulePhrase(text, now: now, calendar: calendar).suggestion(at: now)
    }

    @Test("Both languages work independently of the device language")
    func bilingual() {
        let now = date(5, 10)
        #expect(parse("Friday 3pm", now: now) == date(9, 15))
        #expect(parse("i morgen kl 10", now: now) == date(6, 10))
        #expect(parse("  FREDAG   kl. 15.45 ", now: now) == date(9, 15, 45))
        #expect(parse("lørdag klokken 14:05", now: now) == date(10, 14, 5))
        #expect(parse("søndag kl.10", now: now) == date(11, 10))
        #expect(parse("today at 12 PM", now: now) == date(5, 12))
        #expect(parse("tomorrow 12am", now: now) == date(6, 0))
        #expect(parse("i overmorgen 21:55", now: now) == date(7, 21, 55))
        #expect(parse("in 45 minutes", now: now) == date(5, 10, 45))
        #expect(parse("om 2 timer", now: now) == date(5, 12))
    }

    @Test("A named weekday selects its next occurrence, while today never rolls forward")
    func weekdayBoundaries() {
        let now = date(9, 15)
        #expect(parse("Friday 3:01pm", now: now) == date(9, 15, 1))
        #expect(parse("fredag kl 15", now: now) == date(16, 15))
        #expect(parse("Friday 9am", now: now) == date(16, 9))
        #expect(parse("neste fredag kl 16", now: now) == date(16, 16))
        #expect(parse("next Monday at 8am", now: now) == date(12, 8))
        #expect(parse("i dag kl 14", now: now) == nil)
        #expect(parse("today 3pm", now: now) == nil)
    }

    @Test("Incomplete, invalid and conflicting text has no suggestion", arguments: [
        "", "   ", "tomorrow", "friday at", "i dag kl 24", "tomorrow 18:60",
        "Friday 13 pm", "tomorrow at 0am", "fredag kl 15.3", "Friday 3pm CET",
        "tomorrow at 10 or 11", "i morgen kl 10 fredag 11", "in 0 minutes", "om -2 timer",
        "om 999999999999 timer", "next next Friday 3pm"
    ])
    func malformed(_ text: String) {
        #expect(parse(text, now: date(5, 10)) == nil)
    }

    @Test("Oslo clocks skip a spring hour and repeat an autumn hour")
    func daylightSaving() {
        let spring = date(28, 22, month: 3)
        let autumn = date(24, 22)
        #expect(parse("i morgen kl 02:30", now: spring) == nil)
        #expect(parse("tomorrow at 2:30am", now: autumn) == nil)
        #expect(parse("Sunday 2:30am", now: date(18, 10)) == nil)
        #expect(parse("tomorrow at 10", now: spring) == date(29, 10, month: 3))
        #expect(parse("om 5 timer", now: spring) == date(29, 4, month: 3))
    }

    @Test("The proposal does not move or become Send Now while awaiting review")
    func previewExpiration() {
        let proposal = SchedulePhrase("om 30 minutter", now: date(5, 23, 45), calendar: calendar)
        #expect(proposal.suggestion(at: date(6, 0)) == date(6, 0, 15))
        #expect(proposal.suggestion(at: date(6, 0, 15)) == nil)
        #expect(proposal.isPending)
        #expect(SchedulePhrase("not a time").isPending)
        #expect(!SchedulePhrase(" ").isPending)
    }

    @Test("Moving a draft keeps its duration, destination and message fields")
    func prefillEvent() {
        var draft = CalendarEventDraft(start: date(5, 12), duration: 2700)
        draft.summary = "Product review"
        draft.targetCollectionID = "work"
        draft.attendeeEmails = ["ava@example.org"]
        draft.applySuggestedStart(date(9, 15))
        #expect(draft.start == date(9, 15))
        #expect(draft.end == date(9, 15, 45))
        #expect(draft.summary == "Product review")
        #expect(draft.targetCollectionID == "work")
        #expect(draft.attendeeEmails == ["ava@example.org"])
        draft.setAllDay(true, timeZone: calendar.timeZone)
        let allDay = draft
        draft.applySuggestedStart(date(10, 14))
        #expect(draft == allDay)
    }
}
