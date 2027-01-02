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
import Foundation
import Testing

/// Draft mapping coverage for the event editor (ADR-0072 #7):
/// event-to-form round-trips, recurrence mapping, validation, and
/// provider-identity preservation.
@Suite("CalendarEventDraft")
struct CalendarEventDraftTests {
    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private static func event(
        recurrenceRule: ICSParser.RecurrenceRule? = nil
    ) -> PIMEvent {
        PIMEvent(
            id: "e1",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "g-1",
            providerVersion: "\"v3\"",
            uid: "uid-e1@brev",
            summary: "Design review",
            eventDescription: "Bring sketches",
            location: "Oslo",
            start: fixedNow,
            end: fixedNow.addingTimeInterval(3600),
            isAllDay: false,
            timeZoneIdentifier: "Europe/Oslo",
            status: .confirmed,
            organizer: PIMEventPerson(
                name: "Boss",
                email: "boss@example.com",
                rsvp: .accepted
            ),
            attendees: [
                PIMEventPerson(
                    name: "Ana",
                    email: "ana@example.com",
                    rsvp: .accepted
                ),
            ],
            reminders: [PIMEventReminder(minutesBefore: 10, method: .alert)],
            conferenceURL: "https://meet.example.com/x",
            recurrenceRule: recurrenceRule,
            providerUpdatedAt: fixedNow,
            syncedAt: fixedNow
        )
    }

    @Test("init(event:) maps every editable field")
    func initFromEvent() {
        let draft = CalendarEventDraft(event: Self.event())

        #expect(draft.isEditing)
        #expect(draft.summary == "Design review")
        #expect(draft.notes == "Bring sketches")
        #expect(draft.location == "Oslo")
        #expect(draft.timeZoneIdentifier == "Europe/Oslo")
        #expect(draft.reminderMinutes == [10])
        #expect(draft.attendeeEmails == ["ana@example.com"])
        #expect(draft.targetCollectionID == "c1")
        #expect(!draft.repeats)
    }

    @Test("makeEvent preserves provider identity and attendee RSVP")
    func makeEventPreservesIdentity() {
        var draft = CalendarEventDraft(event: Self.event())
        draft.summary = "Renamed"
        draft.attendeeEmails = ["ana@example.com", "new@example.com"]

        let event = draft.makeEvent(sourceID: "s1", collectionID: "c1")

        #expect(event.providerItemKey == "g-1")
        #expect(event.providerVersion == "\"v3\"")
        #expect(event.uid == "uid-e1@brev")
        #expect(event.conferenceURL == "https://meet.example.com/x")
        #expect(event.organizer?.email == "boss@example.com")
        #expect(event.summary == "Renamed")
        #expect(
            event.attendees.first { $0.email == "ana@example.com" }?.rsvp
                == .accepted
        )
        #expect(
            event.attendees.first { $0.email == "new@example.com" }?.rsvp
                == .needsAction
        )
    }

    @Test("makeEvent maps a Meet create intent to a pending conference")
    func makeEventConferenceIntent() {
        var draft = CalendarEventDraft(
            start: Self.fixedNow,
            duration: 3600
        )
        draft.requestsConference = true

        let event = draft.makeEvent(sourceID: "s1", collectionID: "c1")

        #expect(event.conference?.kind == .meet)
        #expect(event.conference?.status == .pending)
        #expect(event.conference?.isCreationRequest == true)
    }

    @Test("init(event:) preserves the synced conference over the intent flag")
    func editPreservesConference() {
        var event = Self.event()
        event.conference = PIMConference(
            kind: .other,
            name: "Zoom",
            joinURL: "https://zoom.us/j/9",
            status: .success
        )
        var draft = CalendarEventDraft(event: event)
        draft.requestsConference = true

        let rebuilt = draft.makeEvent(
            sourceID: "s1",
            collectionID: "c1"
        )

        // The synced conference survives the edit — the intent flag
        // only applies when no conference exists.
        #expect(rebuilt.conference?.joinURL == "https://zoom.us/j/9")
        #expect(rebuilt.conference?.isCreationRequest == false)
    }

    @Test("a create draft produces a record without provider identity")
    func createDraft() {
        var draft = CalendarEventDraft(start: Self.fixedNow)
        draft.summary = "New"
        draft.attendeeEmails = ["  spaced@example.com  ", ""]

        let event = draft.makeEvent(sourceID: "s1", collectionID: "c1")

        #expect(!draft.isEditing)
        #expect(event.providerItemKey == "draft")
        #expect(event.uid == nil)
        #expect(event.attendees.map(\.email) == ["spaced@example.com"])
    }

    @Test("recurrenceRule maps frequency, interval, weekdays, and end")
    func recurrenceMapping() {
        var draft = CalendarEventDraft(start: Self.fixedNow)
        draft.repeatFrequency = .weekly
        draft.repeatInterval = 2
        draft.repeatWeekdays = [.monday, .wednesday]
        draft.repeatEnd = .afterCount
        draft.repeatCount = 6

        let rule = draft.recurrenceRule

        #expect(rule?.frequency == .weekly)
        #expect(rule?.interval == 2)
        #expect(rule?.count == 6)
        // The event starts on a Friday, so that day is one of them too.
        #expect(Set(rule?.byDay ?? []) == [.monday, .wednesday, .friday])
    }

    @Test("init(event:) maps an existing RRULE back into the form")
    func recurrenceRoundTrip() {
        let until = Self.fixedNow.addingTimeInterval(86400 * 30)
        let event = Self.event(
            recurrenceRule: ICSParser.RecurrenceRule(
                frequency: .monthly,
                interval: 3,
                count: nil,
                until: until,
                byDay: nil
            )
        )

        let draft = CalendarEventDraft(event: event)

        #expect(draft.repeatFrequency == .monthly)
        #expect(draft.repeatInterval == 3)
        #expect(draft.repeatEnd == .onDate)
        #expect(draft.repeatUntil == until)
    }

    @Test("All-day editor displays the last included date and saves the exclusive end")
    func allDayEditor() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let time = try #require(local.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 23)))
        var draft = CalendarEventDraft(start: time)
        draft.setAllDay(true, timeZone: local.timeZone)
        var utc = local
        utc.timeZone = .gmt
        #expect(utc.component(.day, from: draft.start) == 8)
        #expect(utc.component(.hour, from: draft.start) == 0)
        #expect(draft.lastDay == draft.start)
        #expect(utc.component(.day, from: draft.end) == 9)
        draft.lastDay = draft.start.addingTimeInterval(86400)
        #expect(utc.component(.day, from: draft.end) == 10)
        draft.setAllDay(false, timeZone: local.timeZone)
        #expect(local.component(.day, from: draft.start) == 8)
        #expect(local.component(.day, from: draft.end) == 10)
    }

    @Test("All-day dates without an end occupy one day, including later occurrences")
    func implicitAllDayEnd() {
        var event = Self.event()
        let date = Date(timeIntervalSince1970: 20000 * 86400)
        event.start = date
        event.end = nil
        event.isAllDay = true
        let draft = CalendarEventDraft(event: event)
        #expect(draft.makeEvent(sourceID: "s1", collectionID: "c1").end == date.addingTimeInterval(86400))

        let nextWeek = date.addingTimeInterval(7 * 86400)
        let occurrence = PIMEventOccurrence(
            id: "next", event: event, originalStart: nextWeek,
            start: nextWeek, end: nil, occurrenceIndex: 1
        )
        let later = CalendarEventDraft(occurrence: occurrence)
        #expect(later.end == nextWeek.addingTimeInterval(86400))
    }

    @Test("Toggling All Day twice without changing dates preserves the event and recurrence times")
    func roundTripAllDay() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Oslo"))
        var draft = CalendarEventDraft(start: Self.fixedNow)
        draft.repeatUntil = Self.fixedNow.addingTimeInterval(604_800)
        let original = draft
        draft.setAllDay(true, timeZone: zone)
        draft.setAllDay(false, timeZone: zone)
        #expect(draft == original)
    }

    private static func date(_ day: Int, _ hour: Int) throws -> Date {
        try #require(Calendar(identifier: .gregorian).date(from: DateComponents(
            timeZone: .gmt, year: 2027, month: 2, day: day, hour: hour
        )))
    }

    @Test("Moving the start keeps the length of the event", arguments: [false, true])
    func movingStartKeepsLength(isAllDay: Bool) throws {
        var draft = try CalendarEventDraft(start: Self.date(1, 0), duration: 2 * 86400)
        draft.isAllDay = isAllDay
        try draft.moveStart(to: Self.date(5, 0))
        #expect(try draft.end == Self.date(7, 0))
        try draft.moveStart(to: Self.date(2, 0))
        #expect(try draft.end == Self.date(4, 0))
    }

    @Test("A weekly series includes the weekday it starts on, also after the start moves")
    func weeklyIncludesStart() throws {
        // February 1, 2027 is a Monday.
        var draft = try CalendarEventDraft(start: Self.date(1, 9))
        draft.timeZoneIdentifier = "GMT"
        draft.repeatFrequency = .weekly
        #expect(draft.recurrenceRule?.byDay == nil)
        draft.repeatWeekdays = [.thursday]
        #expect(draft.recurrenceRule?.byDay == [.monday, .thursday])
        draft.repeatWeekdays = [.monday, .thursday]
        try draft.moveStart(to: Self.date(2, 9))
        #expect(draft.recurrenceRule?.byDay == [.thursday, .tuesday])
    }

    @Test("Moving a synced weekly series moves all its weekdays, and an untouched rule stays as it is")
    func movingSeries() throws {
        var event = Self.event(recurrenceRule: ICSParser.RecurrenceRule(
            frequency: .weekly, interval: 1, count: nil, until: nil, byDay: [.wednesday, .sunday]
        ))
        event.start = try Self.date(1, 9)
        event.timeZoneIdentifier = "GMT"
        var draft = CalendarEventDraft(event: event)
        #expect(Set(draft.recurrenceRule?.byDay ?? []) == [.wednesday, .sunday])
        try draft.moveStart(to: Self.date(2, 9))
        #expect(Set(draft.recurrenceRule?.byDay ?? []) == [.monday, .tuesday, .thursday])
    }

    @Test("The last day of a series is part of it when the event starts later than before")
    func lastDayIsIncluded() throws {
        var draft = try CalendarEventDraft(start: Self.date(1, 9))
        draft.summary = "Standup"
        draft.timeZoneIdentifier = "GMT"
        draft.repeatFrequency = .daily
        draft.repeatEnd = .onDate
        try draft.moveStart(to: Self.date(1, 15))
        #expect(draft.isValid)
        draft.repeatUntil = try Self.date(5, 9)
        #expect(try draft.recurrenceRule?.until == Self.date(5, 15))

        // A synced series keeps the end it has, and its last day when the time changes.
        for (until, moved) in try [(Self.date(5, 9), Self.date(5, 15)), (Self.date(5, 8), Self.date(5, 8))] {
            var event = Self.event(recurrenceRule: ICSParser.RecurrenceRule(
                frequency: .daily, interval: 1, count: nil, until: until, byDay: nil
            ))
            event.start = try Self.date(1, 9)
            event.timeZoneIdentifier = "GMT"
            var edited = CalendarEventDraft(event: event)
            #expect(edited.recurrenceRule?.until == until)
            try edited.moveStart(to: Self.date(1, 15))
            #expect(edited.recurrenceRule?.until == moved)
        }
    }

    @Test("isValid requires a title and a sane range")
    func validation() {
        var draft = CalendarEventDraft(start: Self.fixedNow)
        #expect(!draft.isValid)

        draft.summary = "  "
        #expect(!draft.isValid)

        draft.summary = "Ok"
        #expect(draft.isValid)

        draft.end = draft.start.addingTimeInterval(-60)
        #expect(!draft.isValid)
    }
}
