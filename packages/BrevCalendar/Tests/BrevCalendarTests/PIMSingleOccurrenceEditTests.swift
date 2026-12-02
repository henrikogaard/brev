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
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@Suite("Single-Occurrence Recurring Event Edits")
struct PIMSingleOccurrenceEditTests {
    // MARK: - Doubles

    private final class ScriptedTransport: @unchecked Sendable {
        struct Step {
            let status: Int
            let headers: [String: String]
            let body: Data

            static func response(
                _ status: Int,
                headers: [String: String] = [:],
                body: String = ""
            ) -> Step {
                Step(status: status, headers: headers, body: Data(body.utf8))
            }
        }

        private(set) var requests: [URLRequest] = []
        private var steps: [Step]

        init(steps: [Step]) { self.steps = steps }

        func send(
            _ request: URLRequest
        ) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !steps.isEmpty else {
                throw URLError(.cannotConnectToHost)
            }
            let step = steps.removeFirst()
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: step.status,
                httpVersion: nil,
                headerFields: step.headers
            )!
            return (step.body, response)
        }
    }

    private actor InMemorySourceStore: PIMSourceStore {
        var records: [PIMSource] = []
        func allSources() async throws -> [PIMSource] { records }
        func save(_ source: PIMSource) async throws {
            if let idx = records.firstIndex(where: { $0.id == source.id }) {
                records[idx] = source
            } else {
                records.append(source)
            }
        }

        func deleteSource(id: PIMSource.ID) async throws {
            records.removeAll { $0.id == id }
        }
    }

    private actor InMemoryCredentialStore: CalDAVCredentialStore {
        var map: [String: CalDAVCredential] = [:]
        func credential(for account: String) async throws -> CalDAVCredential? { map[account] }
        func setCredential(_ credential: CalDAVCredential, for account: String) async throws {
            map[account] = credential
        }

        func deleteCredential(for account: String) async throws { map[account] = nil }
    }

    private actor InMemoryLocalDataStore: PIMSourceLocalDataStore {
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
    }

    private actor InMemoryCollectionStore: PIMCollectionStore {
        var records: [PIMSource.ID: [PIMCollection]] = [:]
        func collections(for sourceID: PIMSource.ID) async throws -> [PIMCollection] {
            records[sourceID] ?? []
        }

        func saveCollections(_ collections: [PIMCollection], for sourceID: PIMSource.ID) async throws {
            records[sourceID] = collections
        }

        func deleteCollections(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    private actor InMemoryEventStore: PIMEventStore {
        var records: [String: [PIMEvent]] = [:]
        private func key(_ sourceID: PIMSource.ID, _ collectionID: PIMCollection.ID) -> String {
            "\(sourceID)|\(collectionID)"
        }

        func events(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws -> [PIMEvent] {
            records[key(sourceID, collectionID)] ?? []
        }

        func events(for sourceID: PIMSource.ID) async throws -> [PIMEvent] {
            records.filter { $0.key.hasPrefix("\(sourceID)|") }.flatMap(\.value)
        }

        func saveEvents(_ events: [PIMEvent], for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            records[key(sourceID, collectionID)] = events
        }

        func deleteEvents(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            records[key(sourceID, collectionID)] = nil
        }
    }

    // MARK: - Helpers

    private static let oslo = TimeZone(identifier: "Europe/Oslo")!
    private static let utcZone = TimeZone(identifier: "UTC")!

    private static func date(_ string: String, zone: TimeZone) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: string)!
    }

    private static func makeInterval(_ start: String, _ end: String) -> DateInterval {
        DateInterval(
            start: date(start, zone: utcZone),
            end: date(end, zone: utcZone)
        )
    }

    private static func davSource() -> PIMSource {
        PIMSource(
            id: "dav-src",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Work DAV",
            endpointURL: URL(string: "https://dav.example.com/dav/"),
            credentialAccount: "pim-source-dav-src",
            enabledCapabilities: [.read, .write],
            status: .ready
        )
    }

    private static func googleSource() -> PIMSource {
        PIMSource(
            id: "google-src",
            kind: .calendar,
            provider: .google,
            linkedAccountID: "acct-google",
            displayName: "Work Google",
            enabledCapabilities: [.read, .write],
            status: .ready
        )
    }

    private static func collection(source: PIMSource, key: String) -> PIMCollection {
        PIMCollection(
            id: PIMCollection.makeID(sourceID: source.id, providerKey: key),
            sourceID: source.id,
            kind: .calendar,
            displayName: "Work",
            isReadOnly: false,
            providerKey: key
        )
    }

    private static let sampleMultiComponentICS = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Vendor//Test//EN",
        "BEGIN:VTIMEZONE",
        "TZID:Europe/Oslo",
        "BEGIN:STANDARD",
        "TZOFFSETFROM:+0200",
        "TZOFFSETTO:+0100",
        "DTSTART:19701025T030000",
        "END:STANDARD",
        "END:VTIMEZONE",
        "BEGIN:VEVENT",
        "UID:standup-1@example.com",
        "DTSTAMP:20261001T080000Z",
        "DTSTART;TZID=Europe/Oslo:20261016T090000",
        "DTEND;TZID=Europe/Oslo:20261016T093000",
        "RRULE:FREQ=DAILY;COUNT=5",
        "SUMMARY:Daily Standup",
        "X-CUSTOM-MASTER:keep-master-prop",
        "END:VEVENT",
        "BEGIN:VEVENT",
        "UID:standup-1@example.com",
        "RECURRENCE-ID;TZID=Europe/Oslo:20261017T090000",
        "DTSTAMP:20261001T080500Z",
        "DTSTART;TZID=Europe/Oslo:20261017T140000",
        "DTEND;TZID=Europe/Oslo:20261017T143000",
        "SUMMARY:Moved Saturday",
        "X-CUSTOM-SIBLING:keep-sibling-prop",
        "END:VEVENT",
        "END:VCALENDAR",
    ].joined(separator: "\r\n") + "\r\n"

    // MARK: - CalDAV ICS Serialization

    @Test("CalDAV excludingOccurrence adds EXDATE preserving VTIMEZONE, unknown master fields, and sibling exceptions")
    func caldavExcludingOccurrencePreservesEverything() {
        let parsed = ICSParser.parseEvents(from: Self.sampleMultiComponentICS)
        let master = PIMEvent(
            id: "c1|https://dav.example.com/cal/standup-1.ics",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: "https://dav.example.com/cal/standup-1.ics",
            providerVersion: "\"etag-1\"",
            uid: parsed[0].uid,
            summary: parsed[0].summary,
            start: parsed[0].start,
            end: parsed[0].end,
            isAllDay: parsed[0].isAllDay,
            timeZoneIdentifier: parsed[0].timeZoneIdentifier,
            recurrenceRule: parsed[0].recurrenceRule,
            rawPayload: Self.sampleMultiComponentICS,
            recurrenceDescriptor: parsed[0].recurrenceDescriptor
        )

        let oct18 = Self.date("2026-10-18 09:00", zone: Self.oslo)
        let updatedICS = PIMEventICSWriter.excludingOccurrence(
            originalStart: oct18,
            in: master,
            dtstamp: Self.date("2026-10-10 12:00", zone: Self.utcZone)
        )

        #expect(updatedICS.contains("EXDATE;TZID=Europe/Oslo:20261018T090000"))
        #expect(updatedICS.contains("X-CUSTOM-MASTER:keep-master-prop"))
        #expect(updatedICS.contains("BEGIN:VTIMEZONE"))
        #expect(updatedICS.contains("RECURRENCE-ID;TZID=Europe/Oslo:20261017T090000"))
        #expect(updatedICS.contains("X-CUSTOM-SIBLING:keep-sibling-prop"))
    }

    @Test("CalDAV excludingOccurrence removes a detached exception for that timestamp and adds EXDATE")
    func caldavExcludingExistingDetachedException() {
        let parsed = ICSParser.parseEvents(from: Self.sampleMultiComponentICS)
        let master = PIMEvent(
            id: "c1|https://dav.example.com/cal/standup-1.ics",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: "https://dav.example.com/cal/standup-1.ics",
            uid: parsed[0].uid,
            summary: parsed[0].summary,
            start: parsed[0].start,
            end: parsed[0].end,
            timeZoneIdentifier: parsed[0].timeZoneIdentifier,
            recurrenceRule: parsed[0].recurrenceRule,
            rawPayload: Self.sampleMultiComponentICS,
            recurrenceDescriptor: parsed[0].recurrenceDescriptor
        )

        let oct17 = Self.date("2026-10-17 09:00", zone: Self.oslo)
        let updatedICS = PIMEventICSWriter.excludingOccurrence(
            originalStart: oct17,
            in: master
        )

        #expect(updatedICS.contains("EXDATE;TZID=Europe/Oslo:20261017T090000"))
        #expect(!updatedICS.contains("RECURRENCE-ID;TZID=Europe/Oslo:20261017T090000"))
        #expect(!updatedICS.contains("SUMMARY:Moved Saturday"))
        #expect(updatedICS.contains("X-CUSTOM-MASTER:keep-master-prop"))
    }

    @Test(
        "CalDAV upsertingOccurrenceException inserts detached VEVENT, removes conflicting EXDATE, and preserves siblings and unknown properties"
    )
    func caldavUpsertingExceptionPreservesSiblingsAndUnknownFields() {
        let icsWithExdate = Self.sampleMultiComponentICS.replacingOccurrences(
            of: "X-CUSTOM-MASTER:keep-master-prop",
            with: "EXDATE;TZID=Europe/Oslo:20261018T090000,20261019T090000\r\nX-CUSTOM-MASTER:keep-master-prop"
        )
        let parsed = ICSParser.parseEvents(from: icsWithExdate)
        let master = PIMEvent(
            id: "c1|https://dav.example.com/cal/standup-1.ics",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: "https://dav.example.com/cal/standup-1.ics",
            uid: parsed[0].uid,
            summary: parsed[0].summary,
            start: parsed[0].start,
            end: parsed[0].end,
            timeZoneIdentifier: parsed[0].timeZoneIdentifier,
            recurrenceRule: parsed[0].recurrenceRule,
            rawPayload: icsWithExdate,
            recurrenceDescriptor: parsed[0].recurrenceDescriptor
        )

        // 1. Insert a new exception for Oct 18 (which was in a multi-value EXDATE).
        let oct18 = Self.date("2026-10-18 09:00", zone: Self.oslo)
        let oct18Edit = PIMEvent(
            id: "draft",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: master.providerItemKey,
            uid: master.uid,
            summary: "Sunday Special",
            eventDescription: "One-off agenda",
            location: "Room B",
            start: Self.date("2026-10-18 11:00", zone: Self.oslo),
            end: Self.date("2026-10-18 12:00", zone: Self.oslo),
            timeZoneIdentifier: "Europe/Oslo",
            attendees: [PIMEventPerson(name: "Ada", email: "ada@example.com", rsvp: .accepted)]
        )
        let afterInsert = PIMEventICSWriter.upsertingOccurrenceException(
            oct18Edit,
            originalStart: oct18,
            in: master
        )

        // Conflicting Oct 18 removed from EXDATE, while Oct 19 remains excluded.
        #expect(afterInsert.contains("EXDATE;TZID=Europe/Oslo:20261019T090000"))
        #expect(!afterInsert.contains("EXDATE;TZID=Europe/Oslo:20261018T090000"))
        #expect(afterInsert.contains("RECURRENCE-ID;TZID=Europe/Oslo:20261018T090000"))
        #expect(afterInsert.contains("SUMMARY:Sunday Special"))
        #expect(afterInsert.contains("LOCATION:Room B"))
        #expect(afterInsert.contains("DESCRIPTION:One-off agenda"))
        #expect(afterInsert.contains("ATTENDEE;CN=Ada;PARTSTAT=ACCEPTED:mailto:ada@example.com"))
        // Sibling exception and unknown master property intact.
        #expect(afterInsert.contains("RECURRENCE-ID;TZID=Europe/Oslo:20261017T090000"))
        #expect(afterInsert.contains("X-CUSTOM-SIBLING:keep-sibling-prop"))
        #expect(afterInsert.contains("X-CUSTOM-MASTER:keep-master-prop"))

        // 2. Updating the existing Oct 17 exception preserves its X-CUSTOM-SIBLING property.
        var masterWithAfterInsert = master
        masterWithAfterInsert.rawPayload = afterInsert
        let oct17 = Self.date("2026-10-17 09:00", zone: Self.oslo)
        let oct17Edit = PIMEvent(
            id: "draft",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: master.providerItemKey,
            uid: master.uid,
            summary: "Rescheduled Saturday",
            start: Self.date("2026-10-17 16:00", zone: Self.oslo),
            end: Self.date("2026-10-17 17:00", zone: Self.oslo),
            timeZoneIdentifier: "Europe/Oslo"
        )
        let afterUpdate = PIMEventICSWriter.upsertingOccurrenceException(
            oct17Edit,
            originalStart: oct17,
            in: masterWithAfterInsert
        )

        #expect(afterUpdate.contains("SUMMARY:Rescheduled Saturday"))
        #expect(afterUpdate.contains("X-CUSTOM-SIBLING:keep-sibling-prop"))
        #expect(afterUpdate.contains("SUMMARY:Sunday Special"))
        #expect(ICSParser.parseEvents(from: afterUpdate).count == 3)
    }

    @Test("CalDAV single-occurrence edit and delete round-trip through PIMEventWriteService and PIMOccurrenceProjector")
    func caldavServiceRoundTripProjection() async throws {
        let source = Self.davSource()
        let collection = Self.collection(
            source: source,
            key: "https://dav.example.com/calendars/henrik/work/"
        )
        let href = "https://dav.example.com/calendars/henrik/work/standup-1.ics"

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "henrik@example.com", password: "pw"), for: "pim-source-dav-src")
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore()
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        // Seed cached master + sibling exception from sampleMultiComponentICS.
        let parsed = ICSParser.parseEvents(from: Self.sampleMultiComponentICS)
        let seeded: [PIMEvent] = parsed.map { item in
            PIMEvent(
                id: PIMEvent.makeID(collectionID: collection.id, providerItemKey: href, recurrenceID: item.recurrenceID),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: href,
                providerVersion: "\"etag-1\"",
                uid: item.uid,
                summary: item.summary,
                start: item.start,
                end: item.end,
                isAllDay: item.isAllDay,
                timeZoneIdentifier: item.timeZoneIdentifier,
                recurrenceRule: item.recurrenceRule,
                recurrenceID: item.recurrenceID,
                rawPayload: Self.sampleMultiComponentICS,
                recurrenceDescriptor: item.recurrenceDescriptor
            )
        }
        try await eventStore.saveEvents(seeded, for: source.id, collectionID: collection.id)

        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"etag-2\""]),
            .response(204, headers: ["ETag": "\"etag-3\""]),
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) })
        )

        // 1. Edit single occurrence Oct 18 from 09:00 to 13:00.
        let oct18 = Self.date("2026-10-18 09:00", zone: Self.oslo)
        let edited = try await service.updateOccurrence(
            PIMEvent(
                id: "draft",
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: href,
                summary: "Afternoon Standup",
                start: Self.date("2026-10-18 13:00", zone: Self.oslo),
                end: Self.date("2026-10-18 13:30", zone: Self.oslo),
                timeZoneIdentifier: "Europe/Oslo"
            ),
            originalStart: oct18,
            master: seeded[0],
            in: collection,
            source: source
        )
        #expect(edited.summary == "Afternoon Standup")
        #expect(edited.recurrenceID == oct18)
        #expect(transport.requests[0].httpMethod == "PUT")
        #expect(transport.requests[0].value(forHTTPHeaderField: "If-Match") == "\"etag-1\"")

        // 2. Delete single occurrence Oct 19.
        let oct19 = Self.date("2026-10-19 09:00", zone: Self.oslo)
        try await service.deleteOccurrence(
            originalStart: oct19,
            master: seeded[0],
            in: collection,
            source: source
        )
        #expect(transport.requests[1].httpMethod == "PUT")
        #expect(transport.requests[1].value(forHTTPHeaderField: "If-Match") == "\"etag-2\"")

        // 3. Round-trip through PIMOccurrenceProjector:
        //    Oct 16 (master), Oct 17 (sibling 14:00), Oct 18 (edited 13:00),
        //    Oct 19 (deleted via EXDATE), Oct 20 (master).
        let cachedAfter = try await eventStore.events(for: source.id, collectionID: collection.id)
        let projection = PIMOccurrenceProjector.project(
            cachedAfter,
            in: Self.makeInterval("2026-10-15 00:00", "2026-10-25 00:00")
        )
        #expect(projection.incompleteSeries.isEmpty)
        #expect(
            projection.occurrences.compactMap(\.start) == [
                Self.date("2026-10-16 09:00", zone: Self.oslo),
                Self.date("2026-10-17 14:00", zone: Self.oslo),
                Self.date("2026-10-18 13:00", zone: Self.oslo),
                Self.date("2026-10-20 09:00", zone: Self.oslo),
            ]
        )
        #expect(projection.occurrences[2].event.summary == "Afternoon Standup")
    }

    @Test("CalDAV all-day single-occurrence edit and delete match VALUE=DATE format and project cleanly")
    func caldavAllDaySingleOccurrence() async throws {
        let allDayICS = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Test//Test//EN",
            "BEGIN:VEVENT",
            "UID:allday-1@example.com",
            "DTSTAMP:20261001T000000Z",
            "DTSTART;VALUE=DATE:20261016",
            "DTEND;VALUE=DATE:20261017",
            "RRULE:FREQ=DAILY;COUNT=3",
            "SUMMARY:Focus Day",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n") + "\r\n"

        let parsed = ICSParser.parseEvents(from: allDayICS)[0]
        let master = PIMEvent(
            id: "c1|https://dav.example.com/cal/allday-1.ics",
            sourceID: "dav-src",
            collectionID: "c1",
            providerItemKey: "https://dav.example.com/cal/allday-1.ics",
            uid: parsed.uid,
            summary: parsed.summary,
            start: parsed.start,
            end: parsed.end,
            isAllDay: true,
            recurrenceRule: parsed.recurrenceRule,
            rawPayload: allDayICS,
            recurrenceDescriptor: parsed.recurrenceDescriptor
        )

        let oct17 = Self.date("2026-10-17 00:00", zone: Self.utcZone)
        let deletedICS = PIMEventICSWriter.excludingOccurrence(originalStart: oct17, in: master)
        #expect(deletedICS.contains("EXDATE;VALUE=DATE:20261017"))

        let reparsed = ICSParser.parseEvents(from: deletedICS)[0]
        var updatedMaster = master
        updatedMaster.recurrenceDescriptor = reparsed.recurrenceDescriptor
        let projection = PIMOccurrenceProjector.project(
            [updatedMaster],
            in: Self.makeInterval("2026-10-15 00:00", "2026-10-22 00:00")
        )
        #expect(projection.incompleteSeries.isEmpty)
        #expect(
            projection.occurrences.compactMap(\.start) == [
                Self.date("2026-10-16 00:00", zone: Self.utcZone),
                Self.date("2026-10-18 00:00", zone: Self.utcZone),
            ]
        )
    }

    // MARK: - Google Calendar Single-Occurrence Edits & Deletes

    @Test("Google recurringInstanceID formats timed UTC and all-day instance IDs")
    func googleInstanceIDFormatting() {
        let timed = Self.date("2026-10-18 09:00", zone: Self.oslo) // 07:00Z
        #expect(
            GoogleCalendarEventWriter.recurringInstanceID(
                masterEventID: "evtMaster",
                originalStart: timed,
                isAllDay: false
            ) == "evtMaster_20261018T070000Z"
        )
        let allDay = Self.date("2026-10-18 00:00", zone: Self.utcZone)
        #expect(
            GoogleCalendarEventWriter.recurringInstanceID(
                masterEventID: "evtAllDay",
                originalStart: allDay,
                isAllDay: true
            ) == "evtAllDay_20261018"
        )
    }

    @Test(
        "Google Calendar single-occurrence edit and delete target concrete instance IDs with ETag preconditions and project cleanly"
    )
    func googleServiceRoundTripProjection() async throws {
        let source = Self.googleSource()
        let collection = Self.collection(source: source, key: "primary")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore()
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        let masterStart = Self.date("2026-10-16 09:00", zone: Self.oslo)
        let master = PIMEvent(
            id: PIMEvent.makeID(collectionID: collection.id, providerItemKey: "gmaster"),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: "gmaster",
            providerVersion: "\"g-etag-1\"",
            uid: "gmaster@google.com",
            summary: "Team Sync",
            start: masterStart,
            end: masterStart.addingTimeInterval(1800),
            timeZoneIdentifier: "Europe/Oslo",
            recurrenceRule: ICSParser.RecurrenceRule(frequency: .daily, count: 4),
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: ["FREQ=DAILY;COUNT=4"],
                startBasis: .zoned("Europe/Oslo")
            )
        )
        try await eventStore.saveEvents([master], for: source.id, collectionID: collection.id)

        let transport = ScriptedTransport(steps: [
            // GET concrete instance for Oct 17 returns its own instance ETag (distinct from master's g-etag-1).
            .response(
                200,
                body: #"{"id":"gmaster_20261017T070000Z","etag":"\"inst-etag-1\""}"#
            ),
            // PATCH Oct 17 with If-Match: "inst-etag-1".
            .response(
                200,
                body: #"{"id":"gmaster_20261017T070000Z","etag":"\"inst-etag-2\""}"#
            ),
            // GET concrete instance for Oct 18 returns its own instance ETag.
            .response(
                200,
                body: #"{"id":"gmaster_20261018T070000Z","etag":"\"inst-etag-3\""}"#
            ),
            // DELETE Oct 18 with If-Match: "inst-etag-3".
            .response(204),
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleCalendarEventWriter(transport: { try await transport.send($0) }),
            googleAccessToken: { _ in "access-token" }
        )

        // 1. Edit occurrence #2 (Oct 17 09:00 Oslo = 07:00Z -> moved to 11:00 Oslo).
        let oct17 = Self.date("2026-10-17 09:00", zone: Self.oslo)
        let edited = try await service.updateOccurrence(
            PIMEvent(
                id: "draft",
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: "gmaster",
                summary: "Moved Sync",
                start: Self.date("2026-10-17 11:00", zone: Self.oslo),
                end: Self.date("2026-10-17 11:30", zone: Self.oslo),
                timeZoneIdentifier: "Europe/Oslo"
            ),
            originalStart: oct17,
            master: master,
            in: collection,
            source: source
        )
        #expect(edited.providerItemKey == "gmaster_20261017T070000Z")
        #expect(edited.seriesMasterItemKey == "gmaster")
        #expect(edited.recurrenceID == oct17)
        #expect(transport.requests[0].httpMethod == "GET")
        #expect(
            transport.requests[0].url?.path.hasSuffix("/events/gmaster_20261017T070000Z") == true
        )
        #expect(transport.requests[1].httpMethod == "PATCH")
        #expect(
            transport.requests[1].url?.path.hasSuffix("/events/gmaster_20261017T070000Z") == true
        )
        #expect(transport.requests[1].value(forHTTPHeaderField: "If-Match") == "\"inst-etag-1\"")
        let patchJSON = try #require(
            transport.requests[1].httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(patchJSON["recurrence"] == nil)
        #expect(patchJSON["originalStartTime"] != nil)

        // 2. Delete occurrence #3 (Oct 18 09:00 Oslo = 07:00Z).
        let oct18 = Self.date("2026-10-18 09:00", zone: Self.oslo)
        try await service.deleteOccurrence(
            originalStart: oct18,
            master: master,
            in: collection,
            source: source
        )
        #expect(transport.requests[2].httpMethod == "GET")
        #expect(
            transport.requests[2].url?.path.hasSuffix("/events/gmaster_20261018T070000Z") == true
        )
        #expect(transport.requests[3].httpMethod == "DELETE")
        #expect(
            transport.requests[3].url?.path.hasSuffix("/events/gmaster_20261018T070000Z") == true
        )
        #expect(transport.requests[3].value(forHTTPHeaderField: "If-Match") == "\"inst-etag-3\"")

        // 3. Round-trip through PIMOccurrenceProjector:
        //    Oct 16 (master), Oct 17 (Moved Sync 11:00), Oct 18 (cancelled marker -> hidden), Oct 19 (master).
        let cachedAfter = try await eventStore.events(for: source.id, collectionID: collection.id)
        let projection = PIMOccurrenceProjector.project(
            cachedAfter,
            in: Self.makeInterval("2026-10-15 00:00", "2026-10-25 00:00")
        )
        #expect(projection.incompleteSeries.isEmpty)
        #expect(
            projection.occurrences.compactMap(\.start) == [
                Self.date("2026-10-16 09:00", zone: Self.oslo),
                Self.date("2026-10-17 11:00", zone: Self.oslo),
                Self.date("2026-10-19 09:00", zone: Self.oslo),
            ]
        )
        #expect(projection.occurrences[1].event.summary == "Moved Sync")
    }

    @Test("Google Calendar occurrence conflict retry fetches the fresh concrete instance ETag instead of the master ETag")
    func googleOccurrenceConflictRetryFetchesFreshInstanceETag() async throws {
        let queue = PIMOfflineWriteQueue.inMemory()
        let source = Self.googleSource()
        let collection = Self.collection(source: source, key: "primary")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        let masterStart = Self.date("2026-10-16 09:00", zone: Self.oslo)
        let oct17 = Self.date("2026-10-17 09:00", zone: Self.oslo)
        let master = PIMEvent(
            id: PIMEvent.makeID(collectionID: collection.id, providerItemKey: "gmaster"),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: "gmaster",
            providerVersion: "\"master-etag-1\"",
            uid: "gmaster@google.com",
            summary: "Team Sync",
            start: masterStart,
            end: masterStart.addingTimeInterval(1800),
            timeZoneIdentifier: "Europe/Oslo",
            recurrenceRule: ICSParser.RecurrenceRule(frequency: .daily, count: 4)
        )
        let cachedException = PIMEvent(
            id: PIMEvent.makeID(
                collectionID: collection.id,
                providerItemKey: "gmaster_20261017T070000Z",
                recurrenceID: oct17
            ),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: "gmaster_20261017T070000Z",
            providerVersion: "\"stale-inst-etag\"",
            uid: "gmaster@google.com",
            summary: "Old Title",
            start: Self.date("2026-10-17 10:00", zone: Self.oslo),
            end: Self.date("2026-10-17 10:30", zone: Self.oslo),
            timeZoneIdentifier: "Europe/Oslo",
            recurrenceID: oct17,
            seriesMasterItemKey: "gmaster"
        )
        try await eventStore.saveEvents([master, cachedException], for: source.id, collectionID: collection.id)

        // First replay hits 412 with stale cached instance ETag; conflict retry
        // fetches the concrete instance via GET and PATCHes with its fresh ETag.
        let transport = ScriptedTransport(steps: [
            .response(412),
            .response(
                200,
                body: #"{"id":"gmaster_20261017T070000Z","etag":"\"fresh-inst-etag\""}"#
            ),
            .response(
                200,
                body: #"{"id":"gmaster_20261017T070000Z","etag":"\"updated-inst-etag\""}"#
            ),
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleCalendarEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue,
            googleAccessToken: { _ in "access-token" }
        )
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            eventWriteService: service
        )

        var edit = cachedException
        edit.summary = "Retried Sync"
        try await queue.enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .updateEventOccurrence(
                    exception: edit,
                    originalStart: oct17,
                    master: master,
                    collection: collection
                ),
                localItemID: cachedException.id,
                originLocalItemID: master.id,
                itemTitle: "Retried Sync"
            )
        )

        let first = await replayer.replayPendingWrites(for: source.id)
        #expect(first.conflictCount == 1)
        #expect(transport.requests[0].httpMethod == "PATCH")
        #expect(transport.requests[0].value(forHTTPHeaderField: "If-Match") == "\"stale-inst-etag\"")

        let conflict = try #require(try await queue.conflicts(for: source.id).first)
        let retried = await replayer.retryConflict(id: conflict.id, for: source.id)
        #expect(retried.succeededCount == 1)
        #expect(transport.requests[1].httpMethod == "GET")
        #expect(transport.requests[1].url?.path.hasSuffix("/events/gmaster_20261017T070000Z") == true)
        #expect(transport.requests[2].httpMethod == "PATCH")
        #expect(transport.requests[2].value(forHTTPHeaderField: "If-Match") == "\"fresh-inst-etag\"")
    }
}
