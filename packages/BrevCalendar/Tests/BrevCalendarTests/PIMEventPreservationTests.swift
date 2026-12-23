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

/// Edits to an event must reach the server without touching what Brev does not model.
@Suite("PIMEventPreservation")
struct PIMEventPreservationTests {
    private static let master = [
        "BEGIN:VEVENT",
        "UID:board@example.com",
        "DTSTAMP:20261001T080000Z",
        "SUMMARY;LANGUAGE=en:Board meeting",
        "DTSTART;TZID=Europe/Oslo:20261013T090000",
        "DTEND;TZID=Europe/London:20261013T090000",
        "RRULE:FREQ=MONTHLY;BYDAY=2TU;WKST=MO",
        "EXDATE;TZID=Europe/Oslo:20261208T090000",
        "RDATE;TZID=Europe/Oslo:20261020T090000,20270119T090000",
        "SEQUENCE:3",
        "ORGANIZER;CN=Kari;SENT-BY=\"mailto:desk@example.com\":mailto:kari@example.com",
        "ATTENDEE;CN=\"Ola, N\";ROLE=CHAIR;PARTSTAT=NEEDS-ACTION:mailto:o@example.com",
        "ATTENDEE;CUTYPE=ROOM;PARTSTAT=ACCEPTED:mailto:room@example.com",
        "X-FOO;X-BAR=\"a:b;c\":A value that another client folded at",
        "  its own width",
        "BEGIN:VALARM",
        "ACTION:DISPLAY",
        "DESCRIPTION:Bring the minutes",
        "TRIGGER:-PT15M",
        "END:VALARM",
        "END:VEVENT",
    ]

    /// November starts later than usual.
    private static let november = [
        "BEGIN:VEVENT",
        "UID:board@example.com",
        "DTSTAMP:20261001T080000Z",
        "RECURRENCE-ID;TZID=Europe/Oslo:20261110T090000",
        "SUMMARY:Board meeting and dinner",
        "DTSTART;TZID=Europe/Oslo:20261110T130000",
        "DURATION:PT2H",
        "ATTENDEE;PARTSTAT=TENTATIVE:mailto:o@example.com",
        "X-FOO:November only",
        "END:VEVENT",
    ]

    private static let january = [
        "BEGIN:VEVENT",
        "UID:board@example.com",
        "DTSTAMP:20261001T080000Z",
        "RECURRENCE-ID;TZID=Europe/Oslo:20270112T090000",
        "SUMMARY:Board meeting, new year",
        "DTSTART;TZID=Europe/Oslo:20270112T090000",
        "DTEND;TZID=Europe/Oslo:20270112T100000",
        "END:VEVENT",
    ]

    /// A series from another client, stored by an earlier Brev with a METHOD.
    private static let original = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Vendor//Calendar 4.2//EN",
        "METHOD:PUBLISH",
        "BEGIN:VTIMEZONE",
        "TZID:Europe/Oslo",
        "X-LIC-LOCATION:Europe/Oslo",
        "BEGIN:STANDARD",
        "TZOFFSETFROM:+0200",
        "TZOFFSETTO:+0100",
        "DTSTART:19701025T030000",
        "END:STANDARD",
        "END:VTIMEZONE",
    ] + master + november + january + ["END:VCALENDAR"]

    /// The same calendar for a guest who was invited to two of the dates, and not to the series.
    private static let invitations = Array(original.prefix(13)) + november + january + ["END:VCALENDAR"]

    private static let now = Date(timeIntervalSince1970: 1_792_500_000) // 2026-10-20T12:40:00Z

    @Test("a title edit keeps exceptions, dates, time zones, the full rule and unknown properties")
    func titleEdit() async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached()
        event.summary = "Board, extended"
        // The editor shows a monthly rule without its weekday.
        event.recurrenceRule = .init(frequency: .monthly, interval: 1, count: nil, until: nil, byDay: nil)
        let saved = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "SUMMARY;LANGUAGE=en:Board meeting": ["SUMMARY:Board\\, extended"],
        ]))
        #expect(saved.summary == "Board, extended")
        #expect(saved.recurrenceDescriptor?.rrules == ["FREQ=MONTHLY;BYDAY=2TU;WKST=MO"])
        #expect(try await fixture.cachedEvents().compactMap(\.recurrenceID).count == 2)
    }

    @Test("an RSVP changes one parameter, on the series or on a changed occurrence", arguments: [false, true])
    func rsvp(onOccurrence: Bool) async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached(at: onOccurrence ? 1 : 0)
        event.attendees[0].rsvp = .accepted
        let saved = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited(onOccurrence ? [
            "ATTENDEE;PARTSTAT=TENTATIVE:mailto:o@example.com": ["ATTENDEE;PARTSTAT=ACCEPTED:mailto:o@example.com"],
        ] : [
            "ATTENDEE;CN=\"Ola, N\";ROLE=CHAIR;PARTSTAT=NEEDS-ACTION:mailto:o@example.com":
                ["ATTENDEE;CN=\"Ola, N\";ROLE=CHAIR;PARTSTAT=ACCEPTED:mailto:o@example.com"],
        ], revising: onOccurrence ? 1 : 0))
        #expect(saved.recurrenceID == event.recurrenceID)
        #expect(saved.attendees[0].rsvp == .accepted)
    }

    @Test("ending a series early keeps the rest of its rule and drops only later occurrences")
    func futureTruncation() async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached()
        // The day before the January meeting, as "This and Future" sets it.
        let end = try #require(ISO8601DateFormatter().date(from: "2027-01-11T08:00:00Z"))
        event.recurrenceRule = .init(frequency: .monthly, interval: 1, count: nil, until: end, byDay: [.tuesday])
        _ = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        var expected = Self.edited([
            "RRULE:FREQ=MONTHLY;BYDAY=2TU;WKST=MO": ["RRULE:FREQ=MONTHLY;BYDAY=2TU;WKST=MO;UNTIL=20270111T080000Z"],
            "RDATE;TZID=Europe/Oslo:20261020T090000,20270119T090000": ["RDATE;TZID=Europe/Oslo:20261020T090000"],
        ])
        expected.removeSubrange((expected.count - 1 - Self.january.count) ..< (expected.count - 1))
        #expect(try await fixture.lastBody() == expected)
        #expect(try await fixture.cachedEvents().count == 2)
    }

    @Test("moving a series moves the dates that name its occurrences")
    func startShift() async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached()
        event.start = event.start?.addingTimeInterval(3600)
        event.end = event.end?.addingTimeInterval(3600)
        _ = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "DTSTART;TZID=Europe/Oslo:20261013T090000": ["DTSTART;TZID=Europe/Oslo:20261013T100000"],
            "DTEND;TZID=Europe/London:20261013T090000": ["DTEND;TZID=Europe/London:20261013T100000"],
            "EXDATE;TZID=Europe/Oslo:20261208T090000": ["EXDATE;TZID=Europe/Oslo:20261208T100000"],
            "RDATE;TZID=Europe/Oslo:20261020T090000,20270119T090000":
                ["RDATE;TZID=Europe/Oslo:20261020T100000,20270119T100000"],
            "RECURRENCE-ID;TZID=Europe/Oslo:20261110T090000": ["RECURRENCE-ID;TZID=Europe/Oslo:20261110T100000"],
            "RECURRENCE-ID;TZID=Europe/Oslo:20270112T090000": ["RECURRENCE-ID;TZID=Europe/Oslo:20270112T100000"],
        ]))
    }

    @Test("editing the repeat settings changes only the edited parts, and turning repeat off removes the rest")
    func repeatEdits() async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached()
        event.recurrenceRule = .init(frequency: .monthly, interval: 2, count: 6, until: nil, byDay: nil)
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "RRULE:FREQ=MONTHLY;BYDAY=2TU;WKST=MO": ["RRULE:FREQ=MONTHLY;BYDAY=2TU;WKST=MO;INTERVAL=2;COUNT=6"],
        ]))
        event.recurrenceRule = .init(frequency: .weekly, interval: 1, count: nil, until: nil, byDay: [.tuesday])
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody().contains("RRULE:FREQ=WEEKLY;BYDAY=TU"))

        event.recurrenceRule = nil
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        let body = try await fixture.lastBody()
        #expect(!body.contains { $0.hasPrefix("RRULE") || $0.hasPrefix("EXDATE") || $0.hasPrefix("RDATE") })
        #expect(body.filter { $0 == "BEGIN:VEVENT" }.count == 1)
        #expect(body.contains("  its own width"))
        #expect(event.recurrenceRule == nil && event.recurrenceDescriptor == nil)
    }

    @Test("guests, reminders and links change one at a time")
    func collections() async throws {
        let single = Self.original.filter { !$0.hasPrefix("RRULE") && !$0.hasPrefix("EXDATE") && !$0.hasPrefix("RDATE") }
            .dropLast(1 + Self.november.count + Self.january.count) + ["END:VCALENDAR"]
        let fixture = try await Fixture(original: Array(single))
        var event = try await fixture.cached()
        event.attendees.removeLast()
        event.attendees.append(.init(name: "Per", email: "per@example.com", rsvp: .needsAction))
        event.reminders = [.init(minutesBefore: 15, method: .alert), .init(minutesBefore: 60, method: .alert)]
        event.attachments = [.init(url: "https://example.com/agenda.pdf")]
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "ATTENDEE;CUTYPE=ROOM;PARTSTAT=ACCEPTED:mailto:room@example.com": [],
            "  its own width": [
                "  its own width", "ATTENDEE;CN=Per;PARTSTAT=NEEDS-ACTION:mailto:per@example.com",
                "ATTACH;VALUE=URI:https://example.com/agenda.pdf",
            ],
            "END:VALARM": ["END:VALARM", "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT60M", "END:VALARM"],
        ], in: Array(single)))
        event.reminders = []
        _ = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await !fixture.lastBody().contains("BEGIN:VALARM"))
    }

    @Test("offline edits replay into the stored series")
    func offlineReplay() async throws {
        let fixture = try await Fixture(original: Self.original)
        await fixture.server.goOffline(true)
        var event = try await fixture.cached()
        event.summary = "First title"
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.cachedEvents().count == 3)
        event.summary = "Board meeting"
        event.location = "Oslo"
        _ = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        await fixture.server.goOffline(false)
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.lastBody() == Self.edited([
            "SUMMARY;LANGUAGE=en:Board meeting": ["SUMMARY:Board meeting"],
            "  its own width": ["  its own width", "LOCATION:Oslo"],
        ]))
    }

    /// What Brev may no longer find in the object it is about to replace.
    enum Missing: CaseIterable {
        /// The cache has the occurrence at another time, as after travel with a time that has no zone.
        case occurrence, series
    }

    @Test("an event that Brev cannot find in the stored object never replaces it", arguments: Missing.allCases, [false, true])
    func unknownEvent(missing: Missing, offline: Bool) async throws {
        let fixture = try await Fixture(original: missing == .series ? Self.invitations : Self.original)
        var records = try await fixture.cachedEvents()
        for index in records.indices where missing == .occurrence {
            if let date = records[index].recurrenceID {
                records[index] = Self.copy(of: records[index], recurrenceID: date + 6 * 3600)
            }
        }
        try await fixture.store.saveEvents(records, for: fixture.source.id, collectionID: fixture.collection.id)
        await fixture.server.goOffline(offline)

        var event = try await fixture.cached(at: missing == .occurrence ? 1 : 0)
        event.summary = "Edited"
        if missing == .series { event.recurrenceID = nil }
        await #expect(throws: PIMEventWriteService.WriteError.conflict) {
            try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        }
        if missing == .occurrence {
            let date = try #require(await fixture.cached(at: 1).recurrenceID)
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await fixture.service.updateOccurrence(
                    event, originalStart: date, master: event, in: fixture.collection, source: fixture.source
                )
            }
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await fixture.service.deleteOccurrence(
                    originalStart: date, master: event, in: fixture.collection, source: fixture.source
                )
            }
        }
        #expect(await fixture.server.bodies.isEmpty)
        #expect(await fixture.server.resources.count == 1)
        #expect(try await fixture.cachedEvents() == records)
    }

    @Test("an edit without a copy of the stored object reads it first", arguments: [false, true])
    func missingObject(changedOnServer: Bool) async throws {
        let fixture = try await Fixture(original: Self.original)
        var event = try await fixture.cached()
        event.rawPayload = nil
        try await fixture.store.saveEvents([event], for: fixture.source.id, collectionID: fixture.collection.id)
        event.summary = "Board"
        if changedOnServer {
            _ = await fixture.server.store(Self.original.joined(separator: "\r\n") + "\r\n", at: href)
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
            }
            #expect(await fixture.server.bodies.isEmpty)
        } else {
            _ = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
            #expect(try await fixture.lastBody() == Self.edited([
                "SUMMARY;LANGUAGE=en:Board meeting": ["SUMMARY:Board"],
            ]))
            #expect(try await fixture.cachedEvents().count == 3)
        }
    }

    @Test("a guest invited to two dates of a series changes one without touching the other")
    func invitationsToOccurrences() async throws {
        let fixture = try await Fixture(original: Self.invitations)
        var event = try await fixture.cached()
        let (november, january) = try await (#require(event.recurrenceID), #require(fixture.cached(at: 1).recurrenceID))
        event.summary = "Board, extended"
        _ = try await fixture.service.updateOccurrence(
            event, originalStart: november, master: event, in: fixture.collection, source: fixture.source
        )
        var body = try await fixture.lastBody()
        #expect(body.contains("SUMMARY:Board\\, extended"))
        #expect(body.contains("X-LIC-LOCATION:Europe/Oslo"))
        #expect(body.suffix(Self.january.count + 1) == Self.january + ["END:VCALENDAR"])
        #expect(ICSParser.parseEvents(from: body.joined(separator: "\r\n")).map(\.recurrenceID) == [november, january])

        try await fixture.service.deleteOccurrence(
            originalStart: november, master: fixture.cached(), in: fixture.collection, source: fixture.source
        )
        body = try await fixture.lastBody()
        #expect(body.suffix(Self.january.count + 1) == Self.january + ["END:VCALENDAR"])
        #expect(try await fixture.cachedEvents().map(\.recurrenceID) == [january])

        // A calendar object without an event is not allowed, so the last one takes the object with it.
        try await fixture.service.deleteOccurrence(
            originalStart: january, master: fixture.cached(), in: fixture.collection, source: fixture.source
        )
        #expect(await fixture.server.resources.isEmpty)
        #expect(await fixture.server.bodies.count == 2)
        #expect(try await fixture.cachedEvents().isEmpty)
    }

    // MARK: - Google

    @Test("a Google title edit leaves the repeat rule out, and a changed rule keeps its other parts")
    func googleRecurrence() async throws {
        let fixture = try await Fixture(google: #"""
        {"id":"g-1","etag":"\"v1\"","iCalUID":"board@google.com","summary":"Board meeting",
         "start":{"dateTime":"2026-10-13T09:00:00+02:00","timeZone":"Europe/Oslo"},
         "end":{"dateTime":"2026-10-13T10:00:00+02:00","timeZone":"Europe/Oslo"},
         "recurrence":["RRULE:FREQ=MONTHLY;BYDAY=2TU","EXDATE;TZID=Europe/Oslo:20261208T090000",
                       "RDATE;TZID=Europe/Oslo:20261020T090000"]}
        """#)
        var event = try await fixture.cached()
        event.summary = "Board"
        event.recurrenceRule = .init(frequency: .monthly, interval: 1, count: nil, until: nil, byDay: nil)
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastJSON()["summary"] as? String == "Board")
        #expect(try await fixture.lastJSON()["recurrence"] == nil)

        event.recurrenceRule = .init(frequency: .monthly, interval: 2, count: nil, until: nil, byDay: nil)
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await fixture.lastJSON()["recurrence"] as? [String] == [
            "RRULE:FREQ=MONTHLY;BYDAY=2TU;INTERVAL=2", "EXDATE;TZID=Europe/Oslo:20261208T090000",
            "RDATE;TZID=Europe/Oslo:20261020T090000",
        ])
        // The saved rule is what the next edit starts from.
        event.recurrenceRule = .init(frequency: .monthly, interval: 1, count: nil, until: nil, byDay: nil)
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await (fixture.lastJSON()["recurrence"] as? [String])?.first == "RRULE:FREQ=MONTHLY;BYDAY=2TU")

        event.recurrenceRule = nil
        event = try await fixture.service.update(event, in: fixture.collection, source: fixture.source)
        #expect(try await (fixture.lastJSON()["recurrence"] as? [String])?.isEmpty == true)
        #expect(event.recurrenceDescriptor == nil)
    }

    // MARK: - Expectations

    /// The original with some lines replaced, no METHOD, and a new DTSTAMP in the edited event.
    private static func edited(
        _ changes: [String: [String]], in lines: [String] = original, revising position: Int = 0
    ) -> [String] {
        var events = -1
        return lines.flatMap { line -> [String] in
            if line == "BEGIN:VEVENT" { events += 1 }
            if line.hasPrefix("METHOD") { return [] }
            if line.hasPrefix("DTSTAMP"), events == position { return ["DTSTAMP:20261020T124000Z"] }
            return changes[line] ?? [line]
        }
    }

    /// The same record with another recurrence ID, which is part of its cache ID.
    private static func copy(of event: PIMEvent, recurrenceID: Date) -> PIMEvent {
        PIMEvent(
            id: PIMEvent.makeID(
                collectionID: event.collectionID, providerItemKey: event.providerItemKey, recurrenceID: recurrenceID
            ),
            sourceID: event.sourceID, collectionID: event.collectionID, providerItemKey: event.providerItemKey,
            providerVersion: event.providerVersion, uid: event.uid, summary: event.summary, start: event.start,
            end: event.end, timeZoneIdentifier: event.timeZoneIdentifier, attendees: event.attendees,
            recurrenceID: recurrenceID, rawPayload: event.rawPayload, syncedAt: event.syncedAt
        )
    }

    private struct Fixture {
        let server = DAVMemoryServer()
        let source: PIMSource
        let collection: PIMCollection
        let store: JSONPIMEventStore
        let service: PIMEventWriteService

        init(original: [String]) async throws {
            try await self.init(provider: .calDAV)
            let etag = await server.store(original.joined(separator: "\r\n") + "\r\n", at: href)
            // XML drops the CR of each line on the way through a sync.
            let records = PIMEventWriteService.mapDAVCalendarData(
                original.joined(separator: "\n"), href: href, etag: etag,
                collection: collection, source: source, syncedAt: now
            )
            try await store.saveEvents(records, for: source.id, collectionID: collection.id)
        }

        init(google json: String) async throws {
            try await self.init(provider: .google)
            let page = Data(#"{"items":[\#(json)],"nextSyncToken":"t"}"#.utf8)
            let result = try await GoogleCalendarEventSync(transport: OnePage(body: page)).syncCollection(
                collection, source: source, cursorToken: nil, windowStart: .distantPast, windowEnd: .distantFuture,
                accessToken: "synthetic"
            )
            try await store.saveEvents(result.events, for: source.id, collectionID: collection.id)
        }

        private init(provider: PIMSourceProvider) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            source = PIMSource(
                id: "calendar", kind: .calendar, provider: provider, linkedAccountID: "account",
                displayName: "Calendar", credentialAccount: "calendar",
                enabledCapabilities: [.read, .write], status: .ready
            )
            let key = provider == .calDAV ? "https://dav.example.com/calendars/home/" : "primary"
            collection = PIMCollection(
                id: PIMCollection.makeID(sourceID: "calendar", providerKey: key),
                sourceID: "calendar", kind: .calendar, displayName: "Home", providerKey: key
            )
            store = JSONPIMEventStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let server = server
            service = PIMEventWriteService(
                coordinator: PIMSourceCoordinator(
                    store: sources, credentials: SyntheticDAVCredentials(), localData: localData
                ),
                collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                eventStore: store,
                credentials: SyntheticDAVCredentials(),
                googleWriter: GoogleCalendarEventWriter(transport: { request in
                    var request = request
                    request.setValue(nil, forHTTPHeaderField: "If-Match")
                    _ = try await server.send(request)
                    let body = Data(#"{"id":"g-1","etag":"\"v2\""}"#.utf8)
                    return (body, HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
                    )!)
                }),
                davWriter: PIMDAVEventWriter(transport: { try await server.send($0) }),
                offlineQueue: PIMOfflineWriteQueue.inMemory(),
                googleAccessToken: { _ in "synthetic" },
                now: { PIMEventPreservationTests.now }
            )
        }

        func cachedEvents() async throws -> [PIMEvent] {
            try await store.events(for: source.id, collectionID: collection.id)
        }

        /// The series, or one of its changed occurrences in date order.
        func cached(at position: Int = 0) async throws -> PIMEvent {
            try await cachedEvents().sorted {
                ($0.recurrenceID ?? .distantPast) < ($1.recurrenceID ?? .distantPast)
            }[position]
        }

        func lastBody() async throws -> [String] {
            try #require(await server.bodies.last).components(separatedBy: "\r\n").dropLast()
        }

        func lastJSON() async throws -> [String: Any] {
            let body = try #require(await server.bodies.last)
            return try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        }
    }
}

private struct OnePage: PIMDAVTransport {
    let body: Data

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private let href = "https://dav.example.com/calendars/home/board.ics"
