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

@Suite("Join a cached meeting")
struct MeetingShortcutTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ url: String? = nil) -> PIMEvent {
        PIMEvent(id: "call", sourceID: "s", collectionID: "work", providerItemKey: "key", summary: "Planning",
                 start: now.addingTimeInterval(300), end: now.addingTimeInterval(1800), conferenceURL: url)
    }

    private func shortcut(_ event: PIMEvent) -> MeetingShortcut? {
        MeetingShortcut(occurrence: PIMEventOccurrence(
            id: event.id, event: event, originalStart: event.start, start: event.start, end: event.end, occurrenceIndex: nil
        ), userEmails: ["me@example.org"])
    }

    @Test("Home and the menu share the same join action and five-minute boundary")
    func scheduleAndMenu() async throws {
        var call = event()
        call.conference = PIMConference(kind: .meet, joinURL: "https://meet.google.com/abc-defg-hij")
        let snapshot = MailboxToolCalendarSnapshot(events: [call])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [], calendarSnapshot: snapshot, memoryEntries: [], vipSenders: [], myAddresses: [],
            now: now, calendar: calendar, classify: { _, _ in .primary }
        )
        let action = try #require(briefing.schedule.todayEvents.first?.meeting)
        #if os(macOS)
        let menu = await BackgroundMailMeeting.project(snapshot, in: DateInterval(start: now, duration: 3600))
        #expect(menu.compactMap(\.join) == [action])
        #endif
        #expect(action.host == "meet.google.com")
        #expect(!action.isAvailable(at: now.addingTimeInterval(-1)))
        #expect(action.isAvailable(at: now))
        #expect(action.isAvailable(at: action.start))
        #expect(!action.isAvailable(at: action.end))
    }

    @Test("Only a recognized HTTPS conference destination is promoted", arguments: [
        "http://meet.google.com/room", "javascript:alert(1)", "file:///tmp/room",
        "https://meet.google.com.example.org/room", "https://zoom.us@other.test/meeting",
        "https://name:pass@meet.google.com/room", "https://meet.google.com:8080/room",
        "https://otherzoom.us/j/12345", "https://zoom.us/", "https://localhost/room"
    ])
    func rejectsUnsafeLinks(url: String) {
        #expect(shortcut(event(url)) == nil)
    }

    @Test("Respect the conference state, event cancellation and the user's own RSVP")
    func eligibility() {
        let url = "https://us02web.zoom.us/j/1234?pwd=example"
        var call = event()
        call.location = url
        call.eventDescription = url
        #expect(shortcut(call) == nil)
        call.conferenceURL = url
        #expect(shortcut(call)?.url.absoluteString == url)
        call.attendees = [.init(email: "other@example.org", rsvp: .declined)]
        #expect(shortcut(call) != nil)
        call.attendees = [.init(email: "ME@example.org", rsvp: .declined)]
        #expect(shortcut(call) == nil)
        call.attendees = []
        call.status = .cancelled
        #expect(shortcut(call) == nil)
        call.status = .confirmed
        call.isAllDay = true
        #expect(shortcut(call) == nil)
        call.isAllDay = false
        call.conference = PIMConference(kind: .other, joinURL: url, status: .pending)
        #expect(shortcut(call) == nil)
        call.conference?.status = .failure
        #expect(shortcut(call) == nil)
    }
}

/// Shared light/dark snapshot fixture with a fixed local clock.
func snapshotMeeting(title: String, start: Date, end: Date, conflict: Bool = false) -> ProactiveScheduleItem {
    let call = PIMEvent(id: "e1", sourceID: "s1", collectionID: "work", providerItemKey: "e1",
                        summary: title, start: start, end: end, conferenceURL: "https://meet.google.com/abc-defg-hij")
    let occurrence = PIMEventOccurrence(id: call.id, event: call, originalStart: start, start: start,
                                        end: end, occurrenceIndex: nil)
    var item = ProactiveScheduleItem(id: call.id, eventID: call.id, calendarName: "Work", title: title,
                                     start: start, end: end, isAllDay: false, location: nil, hasConflict: conflict)
    item.meeting = MeetingShortcut(occurrence: occurrence, userEmails: [])
    return item
}
