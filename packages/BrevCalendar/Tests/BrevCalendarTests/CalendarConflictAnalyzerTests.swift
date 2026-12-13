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

@testable import BrevCalendar
import Foundation
import Testing

@Suite("CalendarConflictAnalyzer")
struct CalendarConflictAnalyzerTests {
    // Monday 2026-06-15 00:00:00 UTC.
    private let dayStart = Date(timeIntervalSince1970: 1_781_481_600)

    private func date(hours: Double, dayOffset: Int = 0) -> Date {
        dayStart.addingTimeInterval(TimeInterval(dayOffset * 86400) + hours * 3600)
    }

    private func makeEvent(
        id: String,
        sourceID: String = "src-work",
        collectionID: String = "cal-work",
        uid: String? = nil,
        summary: String?,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        status: PIMEventStatus = .confirmed,
        attendees: [PIMEventPerson] = []
    ) -> PIMEvent {
        PIMEvent(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: id,
            uid: uid,
            summary: summary,
            start: start,
            end: end,
            isAllDay: isAllDay,
            status: status,
            attendees: attendees
        )
    }

    @Test("detects hard overlaps between distinct busy meetings and ignores back-to-back events")
    func detectsHardOverlaps() {
        let interval = DateInterval(start: dayStart, end: dayStart.addingTimeInterval(86400))
        let events = [
            makeEvent(id: "e1", summary: "Design Review", start: date(hours: 10), end: date(hours: 11)),
            makeEvent(id: "e2", summary: "Client Sync", start: date(hours: 10.5), end: date(hours: 11.5)),
            makeEvent(id: "e3", summary: "Lunch", start: date(hours: 11.5), end: date(hours: 12.5))
        ]

        let report = CalendarConflictAnalyzer.analyze(events: events, in: interval)

        #expect(report.overlaps.count == 1)
        #expect(report.duplicates.isEmpty)
        let conflict = report.overlaps[0]
        #expect(conflict.kind == .overlap)
        #expect(conflict.overlapInterval == DateInterval(start: date(hours: 10.5), end: date(hours: 11)))
        #expect(!conflict.isCrossCalendar)
    }

    @Test("detects duplicate bookings across calendars by matching normalized title or UID")
    func detectsDuplicateBookings() {
        let interval = DateInterval(start: dayStart, end: dayStart.addingTimeInterval(86400))
        let events = [
            makeEvent(
                id: "work-1",
                sourceID: "src-work",
                collectionID: "cal-work",
                uid: "shared-uid-1",
                summary: "Q4 Planning",
                start: date(hours: 14),
                end: date(hours: 15)
            ),
            makeEvent(
                id: "personal-1",
                sourceID: "src-personal",
                collectionID: "cal-personal",
                uid: "different-uid",
                summary: "Invitation:  q4   planning ",
                start: date(hours: 14),
                end: date(hours: 15)
            )
        ]

        let report = CalendarConflictAnalyzer.analyze(events: events, in: interval)

        #expect(report.duplicates.count == 1)
        #expect(report.overlaps.isEmpty)
        let duplicate = report.duplicates[0]
        #expect(duplicate.kind == .duplicateBooking)
        #expect(duplicate.isCrossCalendar)
    }

    @Test("ignores cancelled, all-day, and user-declined events when computing conflicts")
    func ignoresCancelledAllDayAndDeclined() {
        let interval = DateInterval(start: dayStart, end: dayStart.addingTimeInterval(86400))
        let events = [
            makeEvent(id: "busy", summary: "1:1", start: date(hours: 10), end: date(hours: 11)),
            makeEvent(id: "cancelled", summary: "Old Sync", start: date(hours: 10), end: date(hours: 11), status: .cancelled),
            makeEvent(id: "allday", summary: "Public Holiday", start: dayStart, end: date(hours: 24), isAllDay: true),
            makeEvent(
                id: "declined",
                summary: "Optional Webinar",
                start: date(hours: 10),
                end: date(hours: 11),
                attendees: [PIMEventPerson(name: "Henrik", email: "henrik@example.org", rsvp: .declined)]
            )
        ]

        let report = CalendarConflictAnalyzer.analyze(
            events: events,
            in: interval,
            userEmails: ["HENRIK@example.org"]
        )

        #expect(report.allConflicts.isEmpty)
    }

    @Test("checks incoming ICS invite against projected calendar busy slots")
    func checksInviteCollisions() {
        let existing = [
            makeEvent(id: "standup", summary: "Team Standup", start: date(hours: 14), end: date(hours: 14.5))
        ]
        let invite = ICSParser.ParsedEvent(
            uid: "invite-1",
            summary: "Vendor Intro",
            description: nil,
            location: nil,
            start: date(hours: 14),
            end: date(hours: 15),
            isAllDay: false,
            organizer: nil,
            attendees: []
        )

        let collisions = CalendarConflictAnalyzer.inviteCollisions(for: invite, against: existing)

        #expect(collisions.count == 1)
        #expect(collisions[0].occurrence.event.id == "standup")
        #expect(collisions[0].overlapInterval == DateInterval(start: date(hours: 14), end: date(hours: 14.5)))
        #expect(!collisions[0].isDuplicate)
    }

    @Test("computes free meeting slots respecting working hours, busy blocks, and buffers")
    func computesFreeMeetingSlots() {
        let interval = DateInterval(start: date(hours: 8), end: date(hours: 18))
        let busy = [
            makeEvent(id: "m1", summary: "Morning Block", start: date(hours: 9), end: date(hours: 11)),
            makeEvent(id: "m2", summary: "Midday", start: date(hours: 12), end: date(hours: 13))
        ]
        let hours = CalendarWorkingHours(
            startHour: 9,
            startMinute: 0,
            endHour: 17,
            endMinute: 0,
            weekdays: [2, 3, 4, 5, 6],
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        let slots = CalendarConflictAnalyzer.findFreeSlots(
            events: busy,
            in: interval,
            duration: 1800,
            workingHours: hours,
            bufferMinutes: 0,
            maxSuggestions: 3,
            granularity: 1800
        )

        #expect(slots.count == 3)
        #expect(slots[0] == MeetingTimeSlot(start: date(hours: 11), end: date(hours: 11.5)))
        #expect(slots[1] == MeetingTimeSlot(start: date(hours: 11.5), end: date(hours: 12)))
        #expect(slots[2] == MeetingTimeSlot(start: date(hours: 13), end: date(hours: 13.5)))

        let bufferedSlots = CalendarConflictAnalyzer.findFreeSlots(
            events: busy,
            in: interval,
            duration: 1800,
            workingHours: hours,
            bufferMinutes: 15,
            maxSuggestions: 2,
            granularity: 1800
        )
        // With a 15-minute buffer on both sides, 11:00–12:00 shrinks to 11:15–11:45 (aligned 30m grid can't fit before 11:30),
        // so the first aligned 30-minute slot after the 12:00–13:00 meeting (+15m buffer = 13:15 -> aligned 13:30) is
        // 13:30–14:00.
        #expect(bufferedSlots.first == MeetingTimeSlot(start: date(hours: 13.5), end: date(hours: 14)))
    }

    @Test("suppresses unreliable free-slot suggestions and reports incomplete coverage for unprojected recurring meetings")
    func suppressesFreeSlotsOnIncompleteBusyRecurrenceSeries() {
        let interval = DateInterval(start: date(hours: 8), end: date(hours: 18))
        let hours = CalendarWorkingHours(
            startHour: 9,
            startMinute: 0,
            endHour: 17,
            endMinute: 0,
            weekdays: [2, 3, 4, 5, 6],
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        // Legacy weekly meeting starting 7 days earlier with recurrenceRule but missing descriptor:
        // PIMOccurrenceProjector cannot expand its instance on dayOffset 0 (09:00–10:00).
        let unprojectedWeekly = PIMEvent(
            id: "weekly-standup",
            sourceID: "src-work",
            collectionID: "cal-work",
            providerItemKey: "weekly-standup",
            summary: "Weekly Standup",
            start: date(hours: 9, dayOffset: -7),
            end: date(hours: 10, dayOffset: -7),
            isAllDay: false,
            status: .confirmed,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY;BYDAY=MO")
        )

        let report = CalendarConflictAnalyzer.analyzeFreeSlots(
            events: [unprojectedWeekly],
            in: interval,
            duration: 1800,
            workingHours: hours
        )
        #expect(!report.isComplete)
        #expect(report.incompleteSeries.count == 1)
        #expect(report.incompleteSeries.first?.event.id == "weekly-standup")
        #expect(report.slots.isEmpty)

        // Convenience API also fails closed so callers never suggest 09:00–09:30 over the weekly meeting.
        let slots = CalendarConflictAnalyzer.findFreeSlots(
            events: [unprojectedWeekly],
            in: interval,
            duration: 1800,
            workingHours: hours
        )
        #expect(slots.isEmpty)

        // Non-busy or future-starting incomplete series must not block free-slot computation.
        let cancelledWeekly = PIMEvent(
            id: "weekly-cancelled",
            sourceID: "src-work",
            collectionID: "cal-work",
            providerItemKey: "weekly-cancelled",
            summary: "Cancelled Weekly",
            start: date(hours: 9, dayOffset: -7),
            end: date(hours: 10, dayOffset: -7),
            isAllDay: false,
            status: .cancelled,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY")
        )
        let futureWeekly = PIMEvent(
            id: "weekly-future",
            sourceID: "src-work",
            collectionID: "cal-work",
            providerItemKey: "weekly-future",
            summary: "Future Weekly",
            start: date(hours: 9, dayOffset: 7),
            end: date(hours: 10, dayOffset: 7),
            isAllDay: false,
            status: .confirmed,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY")
        )
        let cleanReport = CalendarConflictAnalyzer.analyzeFreeSlots(
            events: [cancelledWeekly, futureWeekly],
            in: interval,
            duration: 1800,
            workingHours: hours
        )
        #expect(cleanReport.isComplete)
        #expect(cleanReport.incompleteSeries.isEmpty)
        #expect(!cleanReport.slots.isEmpty)
    }

    @Test("analyzeFreeSlots clamps extreme bufferMinutes without overflowing arithmetic")
    func analyzeFreeSlotsClampsExtremeBufferWithoutOverflow() {
        let interval = DateInterval(start: date(hours: 9), end: date(hours: 17))
        let hours = CalendarWorkingHours(
            startHour: 9,
            startMinute: 0,
            endHour: 17,
            endMinute: 0,
            weekdays: [2, 3, 4, 5, 6],
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        let hugeBufferReport = CalendarConflictAnalyzer.analyzeFreeSlots(
            events: [],
            in: interval,
            duration: 1800,
            workingHours: hours,
            bufferMinutes: Int.max
        )
        #expect(hugeBufferReport.isComplete)
        #expect(!hugeBufferReport.slots.isEmpty)

        let negativeBufferReport = CalendarConflictAnalyzer.analyzeFreeSlots(
            events: [],
            in: interval,
            duration: 1800,
            workingHours: hours,
            bufferMinutes: Int.min
        )
        #expect(negativeBufferReport.isComplete)
        #expect(!negativeBufferReport.slots.isEmpty)
    }
}
