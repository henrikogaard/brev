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

@Suite("PIMEventWrite")
struct PIMEventWriteTests {
    // MARK: - Doubles

    /// Records requests and answers with scripted status/body pairs.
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
            if let index = records.firstIndex(where: { $0.id == source.id }) {
                records[index] = source
            } else {
                records.append(source)
            }
        }

        func deleteSource(id: PIMSource.ID) async throws {
            records.removeAll { $0.id == id }
        }
    }

    private actor InMemoryCredentialStore: CalDAVCredentialStore {
        var credentials: [String: CalDAVCredential] = [:]

        func credential(for account: String) async throws -> CalDAVCredential? {
            credentials[account]
        }

        func setCredential(
            _ credential: CalDAVCredential,
            for account: String
        ) async throws {
            credentials[account] = credential
        }

        func deleteCredential(for account: String) async throws {
            credentials[account] = nil
        }
    }

    private actor InMemoryLocalDataStore: PIMSourceLocalDataStore {
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
    }

    private actor InMemoryCollectionStore: PIMCollectionStore {
        var records: [PIMSource.ID: [PIMCollection]] = [:]

        func collections(
            for sourceID: PIMSource.ID
        ) async throws -> [PIMCollection] {
            records[sourceID] ?? []
        }

        func saveCollections(
            _ collections: [PIMCollection],
            for sourceID: PIMSource.ID
        ) async throws {
            records[sourceID] = collections
        }

        func deleteCollections(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    private actor InMemoryEventStore: PIMEventStore {
        var records: [String: [PIMEvent]] = [:]
        private func key(
            _ sourceID: PIMSource.ID,
            _ collectionID: PIMCollection.ID
        ) -> String { "\(sourceID)|\(collectionID)" }

        func events(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws -> [PIMEvent] {
            records[key(sourceID, collectionID)] ?? []
        }

        func events(for sourceID: PIMSource.ID) async throws -> [PIMEvent] {
            records
                .filter { $0.key.hasPrefix("\(sourceID)|") }
                .flatMap(\.value)
        }

        func saveEvents(
            _ events: [PIMEvent],
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws {
            records[key(sourceID, collectionID)] = events
        }

        func deleteEvents(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws {
            records[key(sourceID, collectionID)] = nil
        }
    }

    // MARK: - Fixtures

    private static func source(
        provider: PIMSourceProvider = .calDAV,
        write: Bool = true,
        status: PIMSourceStatus = .ready
    ) -> PIMSource {
        PIMSource(
            id: "pim-test",
            kind: provider == .cardDAV ? .contacts : .calendar,
            provider: provider,
            linkedAccountID: provider == .google ? "acct-1" : nil,
            displayName: "Test",
            endpointURL: provider == .google
                ? nil
                : URL(string: "https://dav.example.com/dav/"),
            credentialAccount: provider == .google ? nil : "pim-source-pim-test",
            enabledCapabilities: write ? [.read, .write] : [.read],
            status: status
        )
    }

    private static func collection(
        sourceID: PIMSource.ID = "pim-test",
        providerKey: String = "https://dav.example.com/calendars/henrik/work/",
        isReadOnly: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: PIMCollection.makeID(
                sourceID: sourceID,
                providerKey: providerKey
            ),
            sourceID: sourceID,
            kind: .calendar,
            displayName: "Work",
            isReadOnly: isReadOnly,
            providerKey: providerKey
        )
    }

    private static func event(
        collectionID: PIMCollection.ID,
        providerItemKey: String = "event-1",
        etag: String? = nil,
        uid: String? = nil,
        summary: String? = "Design review",
        start: Date? = nil,
        end: Date? = nil,
        isAllDay: Bool = false,
        timeZoneIdentifier: String? = nil
    ) -> PIMEvent {
        var event = PIMEvent(
            id: PIMEvent.makeID(
                collectionID: collectionID,
                providerItemKey: providerItemKey
            ),
            sourceID: "pim-test",
            collectionID: collectionID,
            providerItemKey: providerItemKey,
            providerVersion: etag,
            uid: uid,
            summary: summary,
            start: start,
            end: end,
            isAllDay: isAllDay,
            timeZoneIdentifier: timeZoneIdentifier
        )
        // A cached CalDAV event always keeps the object it was read from.
        if providerItemKey.hasPrefix("https://") { event.rawPayload = PIMEventICSWriter.vcalendar(for: event) }
        return event
    }

    private static func makeService(
        sourceStore: InMemorySourceStore,
        collectionStore: InMemoryCollectionStore,
        eventStore: InMemoryEventStore,
        credentials: InMemoryCredentialStore,
        googleTransport: ScriptedTransport,
        davTransport: ScriptedTransport,
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil
    ) -> PIMEventWriteService {
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: credentials,
            localData: InMemoryLocalDataStore()
        )
        return PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleWriter: GoogleCalendarEventWriter(
                transport: { try await googleTransport.send($0) }
            ),
            davWriter: PIMDAVEventWriter(
                transport: { try await davTransport.send($0) }
            ),
            googleAccessToken: googleAccessToken,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }

    // MARK: - ICS writer

    @Test("Timed events serialize with TZID and escaped text")
    func icsWriterTimedEvent() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-1@brev",
            summary: "Design, review; v2",
            start: start,
            end: end,
            timeZoneIdentifier: "Europe/Oslo"
        )
        event.eventDescription = "Line one\nLine two"
        event.location = "Office"
        let ics = PIMEventICSWriter.vcalendar(
            for: event,
            dtstamp: start
        )
        #expect(ics.contains("UID:uid-1@brev"))
        #expect(ics.contains("DTSTART;TZID=Europe/Oslo:"))
        #expect(ics.contains("DTEND;TZID=Europe/Oslo:"))
        #expect(ics.contains("SUMMARY:Design\\, review\\; v2"))
        #expect(ics.contains("DESCRIPTION:Line one\\nLine two"))
        #expect(ics.contains("LOCATION:Office"))
        #expect(ics.hasSuffix("\r\n"))
        #expect(!ics.contains("\n") || ics.contains("\r\n"))
    }

    @Test("All-day events serialize as VALUE=DATE in UTC")
    func icsWriterAllDay() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = Date(timeIntervalSince1970: 1_800_086_400)
        let event = Self.event(
            collectionID: "c1",
            uid: "uid-2@brev",
            start: start,
            end: end,
            isAllDay: true
        )
        let ics = PIMEventICSWriter.vcalendar(for: event, dtstamp: start)
        #expect(ics.contains("DTSTART;VALUE=DATE:"))
        #expect(ics.contains("DTEND;VALUE=DATE:"))
        #expect(!ics.contains("TZID"))
    }

    @Test("Recurrence, attendees, and reminders serialize")
    func icsWriterRecurrenceAndPeople() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-3@brev",
            start: start
        )
        event.recurrenceRule = ICSParser.RecurrenceRule(
            frequency: .weekly,
            interval: 2,
            count: 8,
            byDay: [.monday, .wednesday]
        )
        event.organizer = PIMEventPerson(
            name: "Henrik",
            email: "henrik@example.com",
            rsvp: .accepted
        )
        event.attendees = [
            PIMEventPerson(
                name: nil,
                email: "guest@example.com",
                rsvp: .needsAction
            ),
        ]
        event.reminders = [PIMEventReminder(minutesBefore: 15, method: .alert)]
        let ics = PIMEventICSWriter.vcalendar(for: event, dtstamp: start)
        #expect(ics.contains("RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=8;BYDAY=MO,WE"))
        #expect(ics.contains("ORGANIZER;CN=Henrik;PARTSTAT=ACCEPTED:mailto:henrik@example.com"))
        #expect(ics.contains("ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:guest@example.com"))
        #expect(ics.contains("BEGIN:VALARM"))
        #expect(ics.contains("TRIGGER:-PT15M"))
    }

    @Test("A URI organizer serializes without mailto and parses back")
    func icsWriterURIOrganizer() {
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-org@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.organizer = PIMEventPerson(
            email: "https://dav.example.com/principals/u1/"
        )
        event.attendees = [
            PIMEventPerson(email: "guest@example.com", rsvp: .needsAction),
        ]
        let ics = PIMEventICSWriter.vcalendar(
            for: event,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(
            ics.contains(
                "ORGANIZER:https://dav.example.com/principals/u1/"
            )
        )
        #expect(ics.contains("ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:guest@example.com"))
        let parsed = ICSParser.parseFirstEvent(from: ics)
        #expect(
            parsed?.organizer?.email
                == "https://dav.example.com/principals/u1/"
        )
    }

    @Test("Lines fold at 75 octets without splitting UTF-8")
    func icsWriterFolding() {
        let longSummary = String(repeating: "æ", count: 60)
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-4@brev",
            summary: longSummary,
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let ics = PIMEventICSWriter.vcalendar(
            for: event,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        for line in ics.components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 75)
        }
        // Round-trip: unfolding must recover the original summary.
        let parsed = ICSParser.parseFirstEvent(from: ics)
        #expect(parsed?.summary == longSummary)
    }

    @Test("Emitted VEVENT round-trips through ICSParser")
    func icsWriterRoundTrip() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-5@brev",
            summary: "Round trip",
            start: start,
            end: end
        )
        event.location = "Room 4"
        let ics = PIMEventICSWriter.vcalendar(for: event, dtstamp: start)
        let parsed = ICSParser.parseFirstEvent(from: ics)
        #expect(parsed?.uid == "uid-5@brev")
        #expect(parsed?.summary == "Round trip")
        #expect(parsed?.location == "Room 4")
        #expect(parsed?.start != nil)
    }

    @Test("A synced conference emits CONFERENCE;VALUE=URI with its label")
    func icsWriterConference() {
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-conf@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.conference = PIMConference(
            kind: .other,
            name: "Zoom room",
            joinURL: "https://zoom.us/j/42"
        )
        event.conferenceURL = "https://zoom.us/j/42"
        let ics = PIMEventICSWriter.vcalendar(
            for: event,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(
            ics.contains(
                "CONFERENCE;VALUE=URI;LABEL=Zoom room:https://zoom.us/j/42"
            )
        )
        // The flat URL line is skipped when it duplicates the
        // conference join link.
        #expect(!ics.contains("URL:https://zoom.us/j/42"))
        let parsed = ICSParser.parseFirstEvent(from: ics)
        #expect(parsed?.conferenceURL == "https://zoom.us/j/42")
        #expect(parsed?.conferenceLabel == "Zoom room")
    }

    // MARK: - Google writer

    @Test("Google insert POSTs the mapped body to the collection events URL")
    func googleInsert() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v1\""}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-g@brev",
            start: start,
            timeZoneIdentifier: "Europe/Oslo"
        )
        event.attendees = [
            PIMEventPerson(
                name: "Guest",
                email: "guest@example.com",
                rsvp: .accepted
            ),
        ]
        event.reminders = [PIMEventReminder(minutesBefore: 10, method: .alert)]
        let result = try await writer.insert(
            event,
            into: collection,
            accessToken: "token"
        )
        #expect(result.eventID == "g-1")
        #expect(result.etag == "\"v1\"")
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(
            request.url?.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events?sendUpdates=all"
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(json["summary"] as? String == "Design review")
        #expect(json["iCalUID"] as? String == "uid-g@brev")
        let startDict = try #require(json["start"] as? [String: Any])
        #expect(startDict["timeZone"] as? String == "Europe/Oslo")
        let attendees = try #require(json["attendees"] as? [[String: Any]])
        #expect(attendees.first?["responseStatus"] as? String == "accepted")
        let reminders = try #require(json["reminders"] as? [String: Any])
        #expect(reminders["useDefault"] as? Bool == false)
    }

    @Test("a floating recurring Google insert is pinned to the device zone")
    func googleFloatingRecurrenceGetsTimeZone() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-2","etag":"\"v1\""}"#),
            .response(200, body: #"{"id":"g-3","etag":"\"v1\""}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) },
            localTimeZone: { TimeZone(identifier: "Europe/Oslo")! }
        )
        let collection = PIMCollection(
            id: "c1", sourceID: "pim-test", kind: .calendar,
            displayName: "Work", providerKey: "primary"
        )
        var recurring = Self.event(
            collectionID: "c1", uid: "uid-r@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        recurring.recurrenceRule = ICSParser.RecurrenceRule(frequency: .daily, count: 5)
        recurring.end = Date(timeIntervalSince1970: 1_800_003_600)
        _ = try await writer.insert(recurring, into: collection, accessToken: "token")
        let single = Self.event(
            collectionID: "c1", uid: "uid-s@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        _ = try await writer.insert(single, into: collection, accessToken: "token")

        func startDict(_ index: Int) throws -> [String: Any] {
            let body = try #require(transport.requests[index].httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try #require(json["start"] as? [String: Any])
        }
        #expect(try startDict(0)["timeZone"] as? String == "Europe/Oslo")
        let endBody = try #require(transport.requests[0].httpBody)
        let endJSON = try #require(JSONSerialization.jsonObject(with: endBody) as? [String: Any])
        #expect((endJSON["end"] as? [String: Any])?["timeZone"] as? String == "Europe/Oslo")
        // A floating single event keeps Google's own zone handling.
        #expect(try startDict(1)["timeZone"] == nil)
    }

    @Test("Google patch sends the cached etag as If-Match")
    func googlePatchPrecondition() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v2\""}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        let event = Self.event(
            collectionID: "c1",
            providerItemKey: "g-1",
            etag: "\"v1\""
        )
        let result = try await writer.patch(
            event,
            in: collection,
            accessToken: "token"
        )
        #expect(result.etag == "\"v2\"")
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PATCH")
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
    }

    // MARK: - Google edits

    /// Something the editor can take away from an event.
    enum GoogleField: String, CaseIterable, Sendable {
        case location, description, attendees, reminders, attachments

        func clear(_ event: inout PIMEvent) {
            switch self {
            case .location: event.location = nil
            case .description: event.eventDescription = nil
            case .attendees: event.attendees = []
            case .reminders: event.reminders = []
            case .attachments: event.attachments = []
            }
        }

        func isEmpty(in event: PIMEvent) -> Bool {
            switch self {
            case .location: event.location == nil
            case .description: event.eventDescription == nil
            case .attendees: event.attendees.isEmpty
            case .reminders: event.reminders.isEmpty
            case .attachments: event.attachments.isEmpty
            }
        }

        var cleared: NSObject {
            switch self {
            case .location, .description: NSNull()
            case .attendees, .attachments: NSArray()
            case .reminders: ["useDefault": false, "overrides": [Any]()] as NSDictionary
            }
        }
    }

    @Test("clearing a field of a Google event is sent, and nothing else is", arguments: GoogleField.allCases, [false, true])
    func googleClearsField(field: GoogleField, offline: Bool) async throws {
        let calendar = try await GoogleCalendar(Self.googleRecord)
        calendar.google.isOffline = offline
        let saved = try await calendar.edit(field.clear)
        #expect(field.isEmpty(in: saved))
        try await calendar.reconnect()

        let patch = try #require(calendar.google.patches.first)
        #expect(patch.body as NSDictionary == [field.rawValue: field.cleared])
        #expect(patch.query == ["sendUpdates=all"] + (field == .attachments ? ["supportsAttachments=true"] : []))
        #expect(calendar.google.patches.count == 1)
        #expect(try await field.isEmpty(in: calendar.cached()))
        try await calendar.sync()
        #expect(try await field.isEmpty(in: calendar.cached()))
    }

    @Test("what was added and cleared before a sync is cleared in Google too", arguments: [false, true])
    func googleClearsUnsyncedField(offline: Bool) async throws {
        let calendar = try await GoogleCalendar(#"{"id":"g-1","status":"confirmed","summary":"Planning"}"#)
        calendar.google.isOffline = offline
        try await calendar.edit { $0.location = "Room 4" }
        try await calendar.edit { $0.location = nil }
        try await calendar.reconnect()
        #expect(calendar.google.patches.map { $0.body as NSDictionary } == [["location": "Room 4"], ["location": NSNull()]])
        #expect(calendar.google.record["location"] == nil)
    }

    @Test("a new Google event can lose a field before it has been synced", arguments: [false, true])
    func googleClearsFieldOfNewEvent(offline: Bool) async throws {
        let calendar = try await GoogleCalendar(nil)
        calendar.google.isOffline = offline
        var event = Self.event(collectionID: calendar.collection.id, providerItemKey: "draft", uid: "new@example.com")
        event.location = "Room 4"
        _ = try await calendar.service.create(event, in: calendar.collection, source: calendar.source)
        try await calendar.edit { $0.location = nil }
        try await calendar.reconnect()
        #expect(calendar.google.patches.map { $0.body as NSDictionary } == [["location": NSNull()]])
        #expect(calendar.google.record["summary"] as? String == "Design review")
        #expect(calendar.google.record["location"] == nil)
    }

    @Test("a field that Brev does not know is never cleared")
    func googleKeepsUnknownFields() async throws {
        let calendar = try await GoogleCalendar(Self.googleRecord)
        // A cached event from before Brev kept Google's own record.
        var event = try await calendar.cached()
        event.rawPayload = nil
        GoogleField.allCases.forEach { $0.clear(&event) }
        try await calendar.store.saveEvents([event], for: calendar.source.id, collectionID: calendar.collection.id)
        try await calendar.edit { $0.summary = "Retrospective" }
        let sent = try #require(calendar.google.patches.first).body
        #expect(Set(sent.keys).isDisjoint(with: GoogleField.allCases.map(\.rawValue)))
        #expect(calendar.google.record["location"] as? String == "Room 4")
    }

    @Test("guests and files that Brev cannot show stay when the others are removed")
    func googleKeepsHiddenEntries() async throws {
        let calendar = try await GoogleCalendar(#"""
        {"id":"g-1","status":"confirmed","summary":"Planning","attendeesOmitted":true,
         "attendees":[{"email":"guest@example.com","responseStatus":"accepted"},{"id":"17","displayName":"Room 4"}],
         "attachments":[{"fileUrl":"https://drive.google.com/file/d/1/view"},{"fileId":"2","title":"Budget"}]}
        """#)
        try await calendar.edit { event in
            event.attendees = []
            event.attachments = []
        }
        let sent = try #require(calendar.google.patches.first).body
        #expect(sent["attendees"] as? NSArray == [["id": "17", "displayName": "Room 4"]])
        #expect(sent["attendeesOmitted"] as? Bool == true)
        #expect(sent["attachments"] as? NSArray == [["fileId": "2", "title": "Budget"]])
    }

    @Test("a Google event keeps the details of guests, reminders and files that stay")
    func googleKeepsEntryDetails() async throws {
        let calendar = try await GoogleCalendar(Self.googleRecord)
        try await calendar.edit { event in
            event.attendees.append(PIMEventPerson(email: "new@example.com", rsvp: .needsAction))
            // The editor knows a reminder only by its time.
            event.reminders = [PIMEventReminder(minutesBefore: 10), PIMEventReminder(minutesBefore: 30)]
            event.attachments.append(PIMEventAttachment(url: "https://drive.google.com/file/d/2/view", title: "Budget"))
        }
        let patch = try #require(calendar.google.patches.first)
        #expect(patch.query.contains("supportsAttachments=true"))
        #expect(patch.body as NSDictionary == [
            "attendees": [
                ["email": "guest@example.com", "responseStatus": "accepted", "optional": true],
                ["email": "new@example.com", "responseStatus": "needsAction"],
            ],
            "reminders": [
                "useDefault": false,
                "overrides": [["method": "popup", "minutes": 10], ["method": "email", "minutes": 30]],
            ] as [String: Any],
            "attachments": [
                ["fileUrl": "https://drive.google.com/file/d/1/view", "title": "Agenda", "fileId": "1"],
                ["fileUrl": "https://drive.google.com/file/d/2/view", "title": "Budget"],
            ],
        ] as NSDictionary)
    }

    @Test(
        "a Google event keeps the default reminder of its calendar when something else changes",
        arguments: [false, true], [false, true]
    )
    func googleKeepsDefaultReminder(inEditor: Bool, offline: Bool) async throws {
        let calendar = try await GoogleCalendar(#"""
        {"id":"g-1","status":"confirmed","summary":"Planning","reminders":{"useDefault":true},
         "attendees":[{"email":"me@example.com","responseStatus":"needsAction"}]}
        """#)
        calendar.google.isOffline = offline
        try await calendar.edit { event in
            event.attendees[0].rsvp = .accepted
            // The editor shows only reminders with a time of their own.
            if inEditor { event.reminders = [] }
        }
        try await calendar.reconnect()
        #expect(try #require(calendar.google.patches.first).body["reminders"] == nil)
        #expect(try await calendar.cached().reminders == [PIMEventReminder(minutesBefore: nil)])

        try await calendar.edit { $0.reminders = [PIMEventReminder(minutesBefore: 10)] }
        #expect(calendar.google.record["reminders"] as? NSDictionary == [
            "useDefault": false, "overrides": [["method": "popup", "minutes": 10] as [String: Any]],
        ] as NSDictionary)
    }

    @Test("an open editor does not undo what another device changed in the meantime", arguments: [false, true])
    func googleKeepsNewerFields(offline: Bool) async throws {
        let calendar = try await GoogleCalendar(Self.googleRecord)
        var draft = try await calendar.cached()
        calendar.google.record["location"] = "Room 7"
        calendar.google.record["description"] = nil
        try await calendar.sync()
        calendar.google.isOffline = offline
        draft.summary = "Retrospective"
        let saved = try await calendar.service.update(draft, in: calendar.collection, source: calendar.source)
        try await calendar.reconnect()
        #expect(calendar.google.patches.map { $0.body as NSDictionary } == [["summary": "Retrospective"]])
        for event in try await [saved, calendar.cached()] {
            #expect(event.summary == "Retrospective")
            #expect(event.location == "Room 7")
            #expect(event.eventDescription == nil)
        }
    }

    @Test("a timed Google event becomes an all-day one, and back")
    func googleChangesKindOfTime() async throws {
        let calendar = try await GoogleCalendar(Self.googleRecord)
        let timed = try await calendar.cached()
        try await calendar.edit { event in
            event.isAllDay = true
            event.start = Date(timeIntervalSince1970: 1_793_664_000)
            event.end = Date(timeIntervalSince1970: 1_793_750_400)
        }
        #expect(calendar.google.record["start"] as? NSDictionary == ["date": "2026-11-03"])
        #expect(calendar.google.record["end"] as? NSDictionary == ["date": "2026-11-04"])
        try await calendar.edit { event in
            event.isAllDay = false
            event.start = timed.start
            event.end = timed.end
        }
        #expect(calendar.google.record["start"] as? NSDictionary == [
            "dateTime": "2026-11-03T17:00:00Z", "timeZone": "Europe/Oslo",
        ])
    }

    @Test("a Google event without a time zone gets one when it starts to repeat", arguments: [false, true], [false, true])
    func googleRepeatNeedsTimeZone(isSynced: Bool, offline: Bool) async throws {
        let calendar = try await GoogleCalendar(isSynced ? #"""
        {"id":"g-1","status":"confirmed","summary":"Planning",
         "start":{"dateTime":"2026-11-03T18:00:00+01:00"},"end":{"dateTime":"2026-11-03T19:00:00+01:00"}}
        """# : nil)
        if !isSynced {
            let start = Date(timeIntervalSince1970: 1_793_725_200)
            let event = Self.event(
                collectionID: calendar.collection.id, providerItemKey: "draft", uid: "new@example.com",
                start: start, end: start + 3600
            )
            _ = try await calendar.service.create(event, in: calendar.collection, source: calendar.source)
        }
        calendar.google.isOffline = offline
        try await calendar.edit { $0.recurrenceRule = .init(frequency: .daily, count: 4) }
        try await calendar.edit { $0.summary = "Retrospective" }
        // Google refuses the change without a zone, and Brev then holds it as a conflict.
        try await calendar.reconnect()
        for key in ["start", "end"] {
            #expect((calendar.google.record[key] as? [String: Any])?["timeZone"] as? String == TimeZone.current.identifier)
        }
        #expect(calendar.google.record["recurrence"] as? [String] == ["RRULE:FREQ=DAILY;COUNT=4"])
        // The times are sent only once.
        #expect(calendar.google.patches.map { Set($0.body.keys) } == [["recurrence", "start", "end"], ["summary"]])
    }

    @Test("clearing the place of one date in a Google series is sent for that date only", arguments: [false, true])
    func googleClearsFieldOfOccurrence(offline: Bool) async throws {
        var record = Self.googleRecord
        record.replace(#""status""#, with: #""recurrence":["RRULE:FREQ=DAILY;COUNT=4"],"status""#)
        let calendar = try await GoogleCalendar(record)
        calendar.google.isOffline = offline
        let series = try await calendar.cached()
        let start = try #require(series.start) + 86400
        var occurrence = series
        occurrence.start = start
        occurrence.end = start + 3600
        occurrence.recurrenceID = start
        occurrence.recurrenceRule = nil
        for (place, sent) in [(nil, NSNull()), ("Room 7", "Room 7" as NSString)] as [(String?, NSObject)] {
            occurrence.location = place
            occurrence = try await calendar.service.updateOccurrence(
                occurrence, originalStart: start, master: series, in: calendar.collection, source: calendar.source
            )
            #expect(occurrence.location == place)
            #expect(occurrence.reminders == series.reminders)
            calendar.google.isOffline = false
            _ = await calendar.service.replayPendingWrites(for: calendar.source.id)
            #expect(calendar.google.patches.last?.body as NSDictionary? == [
                "location": sent, "originalStartTime": ["dateTime": "2026-11-04T17:00:00Z", "timeZone": "Europe/Oslo"],
            ])
        }
    }

    private static let googleRecord = #"""
    {"id":"g-1","status":"confirmed","iCalUID":"g-1@google.com","summary":"Planning","location":"Room 4",
     "description":"Bring notes","transparency":"transparent",
     "organizer":{"email":"me@example.com","self":true},
     "start":{"dateTime":"2026-11-03T18:00:00+01:00","timeZone":"Europe/Oslo"},
     "end":{"dateTime":"2026-11-03T19:00:00+01:00","timeZone":"Europe/Oslo"},
     "attendees":[{"email":"guest@example.com","responseStatus":"accepted","optional":true}],
     "reminders":{"useDefault":false,"overrides":[{"method":"email","minutes":30}]},
     "attachments":[{"fileUrl":"https://drive.google.com/file/d/1/view","title":"Agenda","fileId":"1"}]}
    """#

    /// One event in Google. A PATCH changes only the fields it names, also inside a time, and null clears one.
    /// A timed event that repeats needs a time zone.
    private final class GoogleEvent: PIMDAVTransport, @unchecked Sendable {
        var record: [String: Any]
        var isOffline = false
        private(set) var patches: [(body: [String: Any], query: [String])] = []
        private var revision = 0

        init(_ record: [String: Any]) { self.record = record }

        private static func merge(_ changes: [String: Any], into fields: [String: Any]) -> [String: Any] {
            var fields = fields
            for (key, value) in changes {
                if let part = value as? [String: Any] {
                    fields[key] = merge(part, into: fields[key] as? [String: Any] ?? [:])
                } else {
                    fields[key] = value is NSNull ? nil : value
                }
            }
            return fields
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard !isOffline, let url = request.url else { throw URLError(.notConnectedToInternet) }
            let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] ?? [:] }
            // A date of the series is an event of its own, which the tests only change.
            let isOccurrence = url.lastPathComponent.contains("_")
            if let body {
                revision += 1
                if request.httpMethod == "PATCH" { patches.append((body, url.query?.components(separatedBy: "&") ?? [])) }
                let changed = isOccurrence ? record : Self.merge(body, into: record)
                if changed["recurrence"] != nil, let start = changed["start"] as? [String: Any],
                   start["dateTime"] != nil, start["timeZone"] == nil {
                    return ServerRefusal.google(400, reason: "required").answer(to: request)
                }
                record = changed
            }
            var answer = record.merging(["id": isOccurrence ? url.lastPathComponent : "g-1", "etag": "r\(revision)"]) { $1 }
            if body == nil, url.lastPathComponent == "events" { answer = record.isEmpty ? [:] : ["items": [answer]] }
            return try (JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil
            )!)
        }
    }

    /// A calendar in Brev with that event in it.
    private struct GoogleCalendar {
        let google: GoogleEvent
        let source = PIMEventWriteTests.source(provider: .google)
        let collection = PIMEventWriteTests.collection(providerKey: "primary")
        let store = InMemoryEventStore()
        let service: PIMEventWriteService

        init(_ record: String?) async throws {
            let object = try record.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:] }
            let google = GoogleEvent(object ?? [:])
            self.google = google
            let (sources, credentials) = (InMemorySourceStore(), InMemoryCredentialStore())
            try await sources.save(source)
            service = PIMEventWriteService(
                coordinator: PIMSourceCoordinator(
                    store: sources, credentials: credentials, localData: InMemoryLocalDataStore()
                ),
                collectionStore: InMemoryCollectionStore(), eventStore: store, credentials: credentials,
                googleWriter: GoogleCalendarEventWriter(transport: { try await google.send($0) }),
                offlineQueue: .inMemory(), googleAccessToken: { _ in "synthetic" }
            )
            if record != nil { try await sync() }
        }

        func sync() async throws {
            let found = try await GoogleCalendarEventSync(transport: google).syncCollection(
                collection, source: source, cursorToken: nil, windowStart: .distantPast, windowEnd: .distantFuture,
                accessToken: "synthetic"
            )
            try await store.saveEvents(found.events, for: source.id, collectionID: collection.id)
        }

        func cached() async throws -> PIMEvent {
            try #require(await store.events(for: source.id, collectionID: collection.id).first)
        }

        @discardableResult
        func edit(_ change: (inout PIMEvent) -> Void) async throws -> PIMEvent {
            var event = try await cached()
            change(&event)
            return try await service.update(event, in: collection, source: source)
        }

        /// Sends what waited while Google could not be reached.
        func reconnect() async throws {
            google.isOffline = false
            #expect(await service.replayPendingWrites(for: source.id).conflictCount == 0)
        }
    }

    // MARK: - Google video calls

    @Test("Google insert with a Meet request sends conferenceDataVersion and a fresh requestId")
    func googleInsertConferenceRequest() async throws {
        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-1","etag":"\"v1\"","conferenceData":{"conferenceSolution":{"key":{"type":"hangoutsMeet"},"name":"Google Meet"},"status":{"statusCode":"pending"}}}"#
            ),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-g@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.conference = PIMConference(
            kind: .meet,
            status: .pending,
            isCreationRequest: true
        )

        let result = try await writer.insert(
            event,
            into: collection,
            accessToken: "token"
        )

        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events?sendUpdates=all&conferenceDataVersion=1"
        )
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        let conferenceData = try #require(
            json["conferenceData"] as? [String: Any]
        )
        let createRequest = try #require(
            conferenceData["createRequest"] as? [String: Any]
        )
        // A fresh requestId per call — Meet codes are never reused.
        let requestId = try #require(createRequest["requestId"] as? String)
        #expect(UUID(uuidString: requestId) != nil)
        let key = try #require(
            createRequest["conferenceSolutionKey"] as? [String: Any]
        )
        #expect(key["type"] as? String == "hangoutsMeet")
        // The provider's pending conference lands on the result.
        #expect(result.conference?.status == .pending)
        #expect(result.conference?.kind == .meet)
        #expect(result.conference?.name == "Google Meet")
    }

    @Test("Google patch with a Meet request adds the conference to an existing event")
    func googlePatchConferenceRequest() async throws {
        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-1","etag":"\"v2\"","conferenceData":{"conferenceSolution":{"key":{"type":"hangoutsMeet"},"name":"Google Meet"},"status":{"statusCode":"success"},"entryPoints":[{"entryPointType":"video","uri":"https://meet.google.com/new"}]}}"#
            ),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        var event = Self.event(
            collectionID: "c1",
            providerItemKey: "g-1",
            etag: "\"v1\""
        )
        event.conference = PIMConference(
            kind: .meet,
            status: .pending,
            isCreationRequest: true
        )

        let result = try await writer.patch(
            event,
            in: collection,
            accessToken: "token"
        )

        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events/g-1?sendUpdates=all&conferenceDataVersion=1"
        )
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(json["conferenceData"] != nil)
        // The ready conference replaces the pending intent.
        #expect(result.conference?.status == .success)
        #expect(
            result.conference?.joinURL == "https://meet.google.com/new"
        )
    }

    @Test("Google writes without a conference intent omit conferenceData")
    func googleWriteWithoutConference() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v1\""}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        let event = Self.event(
            collectionID: "c1",
            uid: "uid-g@brev"
        )
        _ = try await writer.insert(
            event,
            into: collection,
            accessToken: "token"
        )
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events?sendUpdates=all"
        )
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(json["conferenceData"] == nil)
    }

    @Test("Google delete accepts 404 and maps 412 to conflict")
    func googleDeleteAndConflict() async throws {
        let transport = ScriptedTransport(steps: [
            .response(404),
            .response(412), .response(200, body: #"{"id":"g-1","status":"confirmed"}"#),
            // Another device deleted the event, and its ETag changed with that.
            .response(412), .response(200, body: #"{"id":"g-1","status":"cancelled"}"#),
            .response(412), .response(404),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        let event = Self.event(
            collectionID: "c1",
            providerItemKey: "g-1",
            etag: "\"v1\""
        )
        try await writer.delete(
            event,
            in: collection,
            accessToken: "token"
        )
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events/g-1?sendUpdates=all"
        )
        await #expect(throws: GoogleCalendarEventWriter.WriteError.conflict) {
            try await writer.delete(
                event,
                in: collection,
                accessToken: "token"
            )
        }
        try await writer.delete(event, in: collection, accessToken: "token")
        try await writer.deleteInstance(instanceID: "g-1", etag: "\"v1\"", in: collection, accessToken: "token")
    }

    // MARK: - DAV writer

    @Test("a pending provider create cannot authorize removing the source event")
    func pendingCreateIsNotConfirmed() async {
        let collection = Self.collection()
        let event = Self.event(collectionID: collection.id, uid: "pending@brev")
        let transport = ScriptedTransport(steps: [
            .response(202),
            .response(202, body: #"{"id":"pending"}"#),
        ])
        let dav = PIMDAVEventWriter(transport: { try await transport.send($0) })
        await #expect(throws: PIMDAVEventWriter.WriteError.invalidResponse) {
            try await dav.create(event, ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n", in: collection,
                                 credential: .basic(username: "u", password: "p"))
        }
        let google = GoogleCalendarEventWriter(transport: { try await transport.send($0) })
        await #expect(throws: GoogleCalendarEventWriter.WriteError.invalidResponse) {
            try await google.insert(event, into: collection, accessToken: "token")
        }
        #expect(transport.requests.count == 2)
    }

    @Test("DAV create PUTs ICS to the UID resource with If-None-Match")
    func davCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-1\""]),
        ])
        let writer = PIMDAVEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let event = Self.event(
            collectionID: collection.id,
            uid: "uid-dav@brev"
        )
        let result = try await writer.create(
            event,
            ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n",
            in: collection,
            credential: .basic(username: "u", password: "p")
        )
        #expect(result.etag == "\"dav-1\"")
        // CalDAVWriteTarget.sanitize maps @ to - in the resource name.
        #expect(
            result.resourceURL.absoluteString
                == "https://dav.example.com/calendars/henrik/work/uid-dav-brev.ics"
        )
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(
            request.value(forHTTPHeaderField: "Content-Type")
                == "text/calendar; charset=utf-8"
        )
    }

    @Test("DAV update sends If-Match and maps 412 to conflict")
    func davUpdateConflict() async throws {
        let transport = ScriptedTransport(steps: [
            .response(412),
        ])
        let writer = PIMDAVEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let event = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/uid-dav-brev.ics",
            etag: "\"old\"",
            uid: "uid-dav@brev"
        )
        await #expect(throws: PIMDAVEventWriter.WriteError.conflict) {
            try await writer.update(
                event,
                ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n",
                in: collection,
                credential: .basic(username: "u", password: "p")
            )
        }
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"old\"")
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/work/uid-dav-brev.ics"
        )
    }

    @Test("DAV update/delete target the stored href, not the uid convention")
    func davUpdateTargetsStoredHref() async throws {
        // Servers may store a resource under any href — the
        // `{sanitized-uid}.ics` name is only a create convention. After
        // a server-side rename the cached href must win or every write
        // lands on a dead path and 412s forever.
        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"v2\""]),
            .response(204),
        ])
        let writer = PIMDAVEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let event = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/server-named.ics",
            etag: "\"v1\"",
            uid: "uid-dav@brev"
        )
        let result = try await writer.update(
            event,
            ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n",
            in: collection,
            credential: .basic(username: "u", password: "p")
        )
        #expect(
            result.resourceURL.absoluteString
                == "https://dav.example.com/calendars/henrik/work/server-named.ics"
        )
        try await writer.delete(
            event,
            in: collection,
            credential: .basic(username: "u", password: "p")
        )
        for request in transport.requests {
            #expect(
                request.url?.absoluteString
                    == "https://dav.example.com/calendars/henrik/work/server-named.ics"
            )
        }
    }

    @Test("DAV delete tolerates a missing resource")
    func davDelete() async throws {
        let transport = ScriptedTransport(steps: [
            .response(404),
        ])
        let writer = PIMDAVEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let event = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/uid-dav-brev.ics",
            uid: "uid-dav@brev"
        )
        try await writer.delete(
            event,
            in: collection,
            credential: .basic(username: "u", password: "p")
        )
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/work/uid-dav-brev.ics"
        )
    }

    // MARK: - Service capability gating

    @Test("canWrite requires the write capability and a writable collection")
    func canWriteGating() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: [])
        )
        let writable = Self.source(write: true)
        let readOnlySource = Self.source(write: false)
        let collection = Self.collection()
        let lockedCollection = Self.collection(
            providerKey: "https://dav.example.com/calendars/henrik/shared/",
            isReadOnly: true
        )
        var disconnected = writable
        disconnected.status = .disconnected
        #expect(!service.canWrite(source: disconnected, collection: Self.collection()))
        #expect(
            await service.canWrite(source: writable, collection: collection)
        )
        #expect(
            await service.canWrite(
                source: readOnlySource,
                collection: collection
            ) == false
        )
        #expect(
            await service.canWrite(
                source: writable,
                collection: lockedCollection
            ) == false
        )
        #expect(
            await service.canWrite(
                source: Self.source(provider: .cardDAV),
                collection: collection
            ) == false
        )
    }

    @Test("create on CalDAV PUTs ICS and caches the provider identity")
    func createOnDAV() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"new-etag\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let draft = Self.event(
            collectionID: collection.id,
            providerItemKey: "draft",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let created = try await service.create(
            draft,
            in: collection,
            source: source
        )
        #expect(created.uid != nil)
        #expect(created.providerVersion == "\"new-etag\"")
        #expect(created.providerItemKey.hasSuffix(".ics"))
        #expect(
            created.id
                == PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: created.providerItemKey
                )
        )
        let cached = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.count == 1)
        #expect(cached.first?.id == created.id)
        let request = try #require(davTransport.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
    }

    @Test("create on Google resolves the linked account token")
    func createOnGoogle() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let googleTransport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-new","etag":"\"e1\""}"#),
        ])
        var tokenAccount: String?
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: googleTransport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { accountID in
                tokenAccount = accountID
                return "google-token"
            }
        )
        let source = Self.source(provider: .google, write: true)
        try await sourceStore.save(source)
        let collection = Self.collection(providerKey: "primary")
        try await collectionStore.saveCollections([collection], for: source.id)
        let draft = Self.event(
            collectionID: collection.id,
            providerItemKey: "draft",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let created = try await service.create(
            draft,
            in: collection,
            source: source
        )
        #expect(tokenAccount == "acct-1")
        #expect(created.providerItemKey == "g-new")
        #expect(created.providerVersion == "\"e1\"")
    }

    @Test("create on Google stores the provider's pending conference")
    func createOnGoogleWithConference() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let googleTransport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-new","etag":"\"e1\"","conferenceData":{"conferenceSolution":{"key":{"type":"hangoutsMeet"},"name":"Google Meet"},"status":{"statusCode":"pending"}}}"#
            ),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: googleTransport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "google-token" }
        )
        let source = Self.source(provider: .google, write: true)
        try await sourceStore.save(source)
        let collection = Self.collection(providerKey: "primary")
        try await collectionStore.saveCollections([collection], for: source.id)
        var draft = Self.event(
            collectionID: collection.id,
            providerItemKey: "draft",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        draft.conference = PIMConference(
            kind: .meet,
            status: .pending,
            isCreationRequest: true
        )

        let created = try await service.create(
            draft,
            in: collection,
            source: source
        )

        // The pending conference is stored — the next sync resolves it
        // to success with entry points.
        #expect(created.conference?.status == .pending)
        #expect(created.conference?.isCreationRequest == false)
        #expect(created.conference?.name == "Google Meet")
        let request = try #require(googleTransport.requests.first)
        #expect(
            request.url?.query?.contains("conferenceDataVersion=1")
                == true
        )
    }

    @Test("create on CalDAV drops a Meet create intent and keeps a synced link")
    func createOnDAVDropsConferenceIntent() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"new-etag\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        var draft = Self.event(
            collectionID: collection.id,
            providerItemKey: "draft",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        draft.conference = PIMConference(
            kind: .meet,
            status: .pending,
            isCreationRequest: true
        )

        let created = try await service.create(
            draft,
            in: collection,
            source: source
        )

        // CalDAV cannot create conferences — the intent is dropped
        // rather than stored as a phantom pending record.
        #expect(created.conference == nil)
        let request = try #require(davTransport.requests.first)
        let ics = try String(
            data: #require(request.httpBody),
            encoding: .utf8
        ) ?? ""
        #expect(!ics.contains("CONFERENCE"))
    }

    @Test("update on CalDAV sends the stored etag and records the new one")
    func updateOnDAV() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(200, headers: ["ETag": "\"v2\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let existing = Self.event(
            collectionID: collection.id,
            providerItemKey: "https://dav.example.com/calendars/henrik/work/e1.ics",
            etag: "\"v1\"",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [existing],
            for: source.id,
            collectionID: collection.id
        )
        let updated = try await service.update(
            existing,
            in: collection,
            source: source
        )
        #expect(updated.providerVersion == "\"v2\"")
        let request = try #require(davTransport.requests.first)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/work/e1.ics"
        )
    }

    @Test("delete removes the cached record after the remote delete")
    func deleteRemovesCache() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(204),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let existing = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/e1.ics",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [existing],
            for: source.id,
            collectionID: collection.id
        )
        try await service.delete(
            existing,
            in: collection,
            source: source
        )
        let request = try #require(davTransport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/work/e1.ics"
        )
        let cached = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.isEmpty)
    }

    @Test("writes on a read-enabled source throw notWritable")
    func writeWithoutCapability() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: [])
        )
        let source = Self.source(write: false)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        let draft = Self.event(collectionID: collection.id)
        await #expect(
            throws: PIMEventWriteService.WriteError.notWritable
        ) {
            try await service.create(draft, in: collection, source: source)
        }
        await #expect(
            throws: PIMEventWriteService.WriteError.notWritable
        ) {
            try await service.update(draft, in: collection, source: source)
        }
        await #expect(
            throws: PIMEventWriteService.WriteError.notWritable
        ) {
            try await service.delete(draft, in: collection, source: source)
        }
    }

    @Test("a remote conflict surfaces as WriteError.conflict")
    func conflictMapping() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(412),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let existing = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/e1.ics",
            etag: "\"v1\"",
            uid: "e1@brev"
        )
        await #expect(
            throws: PIMEventWriteService.WriteError.conflict
        ) {
            try await service.update(
                existing,
                in: collection,
                source: source
            )
        }
    }

    @Test("update sends the synced etag when the caller's copy is stale")
    func updateRebasesOntoSyncedEtag() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"v3\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let href = "https://dav.example.com/calendars/henrik/work/e1.ics"
        let synced = Self.event(
            collectionID: collection.id,
            providerItemKey: href,
            etag: "\"v2\"",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        // The caller holds the pre-sync copy — a draft opened before a
        // remote bump. The write must carry the synced etag, not the
        // frozen one.
        var stale = synced
        stale.providerVersion = "\"v1\""
        let updated = try await service.update(
            stale,
            in: collection,
            source: source
        )
        #expect(updated.providerVersion == "\"v3\"")
        let request = try #require(davTransport.requests.first)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v2\"")
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/work/e1.ics"
        )
    }

    @Test("update re-keys a draft whose href the server renamed")
    func updateRekeysRenamedHref() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"v3\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        // Sync already merged the rename: the cache holds only the
        // live href. The caller's copy still points at the dead one.
        let liveHref =
            "https://dav.example.com/calendars/henrik/work/e1-v2.ics"
        let synced = Self.event(
            collectionID: collection.id,
            providerItemKey: liveHref,
            etag: "\"v2\"",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let stale = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/e1.ics",
            etag: "\"v1\"",
            uid: "e1@brev"
        )
        let updated = try await service.update(
            stale,
            in: collection,
            source: source
        )
        #expect(updated.id == synced.id)
        #expect(updated.providerVersion == "\"v3\"")
        let request = try #require(davTransport.requests.first)
        #expect(request.url?.absoluteString == liveHref)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v2\"")
        let cached = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.map(\.id) == [synced.id])
    }

    @Test("a cached record that is itself stale still surfaces conflict")
    func conflictWhenCacheIsStale() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(412),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        // Sync has not seen the remote bump — the re-resolution keeps
        // the cached (stale) etag, so the 412 still surfaces instead
        // of silently overwriting.
        let existing = Self.event(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/work/e1.ics",
            etag: "\"v1\"",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [existing],
            for: source.id,
            collectionID: collection.id
        )
        await #expect(
            throws: PIMEventWriteService.WriteError.conflict
        ) {
            try await service.update(
                existing,
                in: collection,
                source: source
            )
        }
        let request = try #require(davTransport.requests.first)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
    }

    @Test("CalDAV follows renamed events but rejects reused URLs", arguments: [false, true], [false, true])
    func deleteRekeysRenamedHref(reusedURL: Bool, queued: Bool) async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(204),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "u", password: "p"),
            for: "pim-source-pim-test"
        )
        let liveHref =
            "https://dav.example.com/calendars/henrik/work/e1-v2.ics"
        let synced = Self.event(
            collectionID: collection.id,
            providerItemKey: liveHref,
            etag: "\"v2\"",
            uid: "e1@brev"
        )
        try await eventStore.saveEvents(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let stale = Self.event(
            collectionID: collection.id,
            providerItemKey: reusedURL ? liveHref : "https://dav.example.com/calendars/henrik/work/e1.ics",
            etag: "\"v1\"",
            uid: reusedURL ? "old@brev" : "e1@brev"
        )
        func replayDelete(_ item: PIMEvent) async -> PIMOfflineWriteReplayOutcome {
            let operation = PIMOfflineWriteOperation(
                sourceID: source.id, payload: .deleteEvent(event: item, collection: collection),
                localItemID: item.id, itemTitle: "Queued delete"
            )
            return await service.replayOperation(operation, context: .init())
        }
        if queued {
            let occurrence = PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .deleteEventOccurrence(
                    originalStart: Date(timeIntervalSince1970: 100), master: stale, collection: collection
                ),
                localItemID: stale.id, itemTitle: "Queued occurrence"
            )
            guard case .conflicted(.preconditionFailed, _) = await service.replayOperation(occurrence, context: .init()) else {
                Issue.record("Expected an occurrence conflict")
                return
            }
            guard case .conflicted(.preconditionFailed, _) = await replayDelete(stale) else {
                Issue.record("Expected a precondition conflict")
                return
            }
            #expect(davTransport.requests.isEmpty)
        }
        if reusedURL {
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await service.delete(stale, in: collection, source: source)
            }
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await service.update(stale, in: collection, source: source)
            }
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await service.deleteOccurrence(
                    originalStart: Date(timeIntervalSince1970: 100), master: stale, in: collection, source: source
                )
            }
            var detached = stale
            detached.recurrenceID = Date(timeIntervalSince1970: 100)
            detached.providerVersion = nil
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await service.delete(detached, in: collection, source: source)
            }
            #expect(davTransport.requests.isEmpty)
            let cached = try await eventStore.events(for: source.id, collectionID: collection.id)
            #expect(cached == [synced])
            return
        }
        if queued {
            var sameVersion = stale
            sameVersion.providerVersion = synced.providerVersion
            #expect(await replayDelete(sameVersion) == .succeeded())
        } else {
            try await service.delete(stale, in: collection, source: source)
        }
        let request = try #require(davTransport.requests.first)
        #expect(request.url?.absoluteString == liveHref)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v2\"")
        let cached = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.isEmpty)
    }

    // MARK: - DAV organizer attribution

    @Test("DAV create claims the mailbox-shaped username as ORGANIZER")
    func davCreateInjectsOrganizer() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-1\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "henrik@example.com", password: "p"),
            for: "pim-source-pim-test"
        )
        var draft = Self.event(collectionID: collection.id)
        draft.attendees = [
            PIMEventPerson(email: "guest@example.com", rsvp: .needsAction),
        ]
        let stored = try await service.create(
            draft,
            in: collection,
            source: source
        )
        #expect(stored.organizer?.email == "henrik@example.com")
        let request = try #require(davTransport.requests.first)
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("ORGANIZER:mailto:henrik@example.com"))
    }

    @Test("DAV update falls back to the source principal URL as ORGANIZER")
    func davUpdateOrganizerPrincipalURL() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"v2\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        var source = Self.source(write: true)
        source.principalURL = URL(
            string: "https://dav.example.com/principals/u1/"
        )
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        // Bearer credentials carry no username — the principal URL is
        // the only stable DAV identity left.
        try await credentials.setCredential(
            .bearer(token: "t"),
            for: "pim-source-pim-test"
        )
        let href =
            "https://dav.example.com/calendars/henrik/work/e-org.ics"
        var synced = Self.event(
            collectionID: collection.id,
            providerItemKey: href,
            etag: "\"v1\"",
            uid: "e-org@brev"
        )
        synced.attendees = [
            PIMEventPerson(email: "guest@example.com", rsvp: .needsAction),
        ]
        try await eventStore.saveEvents(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let updated = try await service.update(
            synced,
            in: collection,
            source: source
        )
        #expect(
            updated.organizer?.email
                == "https://dav.example.com/principals/u1/"
        )
        let request = try #require(davTransport.requests.first)
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(
            body.contains(
                "ORGANIZER:https://dav.example.com/principals/u1/"
            )
        )
    }

    @Test("DAV writes without attendees add no ORGANIZER")
    func davWriteNoAttendeesNoOrganizer() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let eventStore = InMemoryEventStore()
        let credentials = InMemoryCredentialStore()
        let davTransport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-1\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: davTransport
        )
        let source = Self.source(write: true)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            .basic(username: "henrik@example.com", password: "p"),
            for: "pim-source-pim-test"
        )
        let stored = try await service.create(
            Self.event(collectionID: collection.id),
            in: collection,
            source: source
        )
        #expect(stored.organizer == nil)
        let request = try #require(davTransport.requests.first)
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(!body.contains("ORGANIZER"))
    }

    // MARK: - Coordinator capability

    // MARK: - Event attachments (#14)

    @Test("ICS writer emits ATTACH;VALUE=URI with FMTTYPE and X-FILENAME")
    func icsWriterAttachments() {
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-att@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.attachments = [
            PIMEventAttachment(
                url: "https://drive.google.com/file/d/abc123/view",
                title: "Deck, v2",
                mimeType: "application/pdf"
            )
        ]
        let ics = PIMEventICSWriter.vcalendar(for: event)
        // Long ATTACH lines fold at 75 octets — unfold before matching.
        let unfolded = ics.replacingOccurrences(of: "\r\n ", with: "")
        #expect(
            unfolded.contains(
                "ATTACH;VALUE=URI;FMTTYPE=application/pdf;X-FILENAME=Deck\\, v2:"
                    + "https://drive.google.com/file/d/abc123/view"
            )
        )
    }

    @Test("ICS writer and parser round-trip link attachments")
    func icsAttachmentRoundTrip() {
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-att2@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.attachments = [
            PIMEventAttachment(
                url: "https://drive.google.com/file/d/xyz/view",
                title: "Notes",
                mimeType: "text/plain"
            )
        ]
        let ics = PIMEventICSWriter.vcalendar(for: event)
        let parsed = ICSParser.parseEvents(from: ics)
        #expect(parsed.count == 1)
        #expect(parsed.first?.attachments.count == 1)
        #expect(
            parsed.first?.attachments.first?.url
                == "https://drive.google.com/file/d/xyz/view"
        )
        #expect(parsed.first?.attachments.first?.title == "Notes")
        #expect(parsed.first?.attachments.first?.mimeType == "text/plain")
    }

    @Test("Google insert sends attachments with supportsAttachments=true")
    func googleInsertAttachments() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-9","etag":"v1"}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        var event = Self.event(
            collectionID: "c1",
            uid: "uid-attg@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        event.attachments = [
            PIMEventAttachment(
                url: "https://drive.google.com/file/d/abc123/view",
                title: "Deck",
                mimeType: "application/pdf",
                iconURL: "https://drive.google.com/icon.png"
            )
        ]
        // Isolate: the body alone must serialize.
        let bodyData = try writer.body(for: event)
        let bodyObj = try JSONSerialization.jsonObject(with: bodyData)
            as? [String: Any]
        #expect((bodyObj?["attachments"] as? [[String: Any]])?.count == 1)
        _ = try await writer.insert(
            event,
            into: collection,
            accessToken: "token"
        )
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString.contains(
                "supportsAttachments=true"
            ) == true
        )
        let body = try JSONSerialization.jsonObject(
            with: request.httpBody ?? Data()
        ) as? [String: Any]
        let attachments = body?["attachments"] as? [[String: Any]]
        #expect(attachments?.count == 1)
        #expect(
            attachments?.first?["fileUrl"] as? String
                == "https://drive.google.com/file/d/abc123/view"
        )
        #expect(attachments?.first?["title"] as? String == "Deck")
        #expect(
            attachments?.first?["mimeType"] as? String == "application/pdf"
        )
        #expect(
            attachments?.first?["iconLink"] as? String
                == "https://drive.google.com/icon.png"
        )
    }

    @Test("Google insert without attachments omits supportsAttachments")
    func googleInsertNoAttachments() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-10"}"#),
        ])
        let writer = GoogleCalendarEventWriter(
            transport: { try await transport.send($0) }
        )
        let collection = PIMCollection(
            id: "c1",
            sourceID: "pim-test",
            kind: .calendar,
            displayName: "Work",
            providerKey: "primary"
        )
        let event = Self.event(
            collectionID: "c1",
            uid: "uid-noatt@brev",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        _ = try await writer.insert(
            event,
            into: collection,
            accessToken: "token"
        )
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString.contains("supportsAttachments")
                == false
        )
    }

    @Test("setWriteEnabled toggles the write capability")
    func setWriteEnabled() async throws {
        let sourceStore = InMemorySourceStore()
        let credentials = InMemoryCredentialStore()
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: credentials,
            localData: InMemoryLocalDataStore()
        )
        var source = Self.source(write: false)
        try await sourceStore.save(source)
        source = try await coordinator.setWriteEnabled(
            true,
            for: source.id
        )
        #expect(source.enabledCapabilities.contains(.write))
        source = try await coordinator.setWriteEnabled(
            false,
            for: source.id
        )
        #expect(!source.enabledCapabilities.contains(.write))
        #expect(source.enabledCapabilities.contains(.read))
    }
}
