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

/// The editor and the real write service together: choosing another calendar must never lose
/// a part of a repeating event.
@Suite("CalendarEventMove")
@MainActor
struct CalendarEventMoveTests {
    private nonisolated static let original = """
    BEGIN:VCALENDAR\r
    VERSION:2.0\r
    PRODID:-//Vendor//Calendar 4.2//EN\r
    BEGIN:VEVENT\r
    UID:standup@example.com\r
    DTSTAMP:20261001T080000Z\r
    SUMMARY:Standup\r
    DTSTART:20261201T090000Z\r
    DTEND:20261201T093000Z\r
    RRULE:FREQ=DAILY\r
    EXDATE:20261203T090000Z\r
    X-VENDOR-ROOM:Attic\r
    END:VEVENT\r
    BEGIN:VEVENT\r
    UID:standup@example.com\r
    DTSTAMP:20261001T080000Z\r
    RECURRENCE-ID:20261204T090000Z\r
    SUMMARY:Standup with cake\r
    DTSTART:20261204T100000Z\r
    DTEND:20261204T110000Z\r
    END:VEVENT\r
    END:VCALENDAR\r

    """

    @Test("moving a repeating event to another calendar keeps changed and excluded dates")
    func moveSeries() async throws {
        let server = DAVServer()
        let href = "https://dav.example.com/home/standup.ics"
        await server.store(Self.original, at: href)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let localData = FilePIMSourceLocalDataStore(rootURL: root)
        let source = PIMSource(
            id: "calendar", kind: .calendar, provider: .calDAV, displayName: "Calendar",
            credentialAccount: "calendar", enabledCapabilities: [.read, .write], status: .ready
        )
        let calendars = ["home", "work"].map { name in
            PIMCollection(
                id: name, sourceID: source.id, kind: .calendar, displayName: name,
                providerKey: "https://dav.example.com/\(name)/"
            )
        }
        let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
        try await sources.save(source)
        let collections = JSONPIMCollectionStore(localDataStore: localData)
        try await collections.saveCollections(calendars, for: source.id)
        let events = JSONPIMEventStore(localDataStore: localData)
        let records = ICSParser.parseEvents(from: Self.original).map { parsed in
            PIMEvent(
                id: "\(href)|\(parsed.recurrenceID?.timeIntervalSince1970 ?? 0)",
                sourceID: source.id, collectionID: "home", providerItemKey: href, providerVersion: "\"v1\"",
                uid: parsed.uid, summary: parsed.summary, start: parsed.start, end: parsed.end,
                recurrenceRule: parsed.recurrenceRule, recurrenceID: parsed.recurrenceID, rawPayload: Self.original
            )
        }
        try await events.saveEvents(records, for: source.id, collectionID: "home")
        let coordinator = PIMSourceCoordinator(store: sources, credentials: Credentials(), localData: localData)
        let model = CalendarEditingModel(
            writeService: PIMEventWriteService(
                coordinator: coordinator, collectionStore: collections, eventStore: events,
                credentials: Credentials(),
                davWriter: PIMDAVEventWriter(transport: { await server.send($0) }),
                offlineQueue: .inMemory()
            ),
            coordinator: coordinator,
            collectionService: PIMCollectionService(
                coordinator: coordinator, store: collections, credentials: Credentials()
            )
        )
        await model.load()

        var draft = CalendarEventDraft(event: records[0])
        draft.targetCollectionID = "work"
        draft.summary = "Morning standup"
        let moved = try await model.save(draft, scope: .series)

        #expect(moved.collectionID == "work")
        let stored = await server.resources
        #expect(stored.keys.sorted().map { $0.contains("/work/") } == [true])
        let kept = { (body: String) in
            body.components(separatedBy: "\r\n").filter { !$0.hasPrefix("DTSTAMP") }
        }
        #expect(try kept(#require(stored.values.first)) == kept(
            Self.original.replacingOccurrences(of: "SUMMARY:Standup\r", with: "SUMMARY:Morning standup\r")
        ))
        #expect(try await events.events(for: source.id, collectionID: "home").isEmpty)
        #expect(try await events.events(for: source.id, collectionID: "work").map(\.summary)
            == ["Morning standup", "Standup with cake"])
    }

    /// Stores what it is sent, as long as the preconditions hold.
    private actor DAVServer {
        private(set) var resources: [String: String] = [:]
        private var versions: [String: Int] = [:]

        func store(_ body: String, at href: String) {
            resources[href] = body
            versions[href, default: 0] += 1
        }

        func send(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            let href = request.url!.absoluteString
            let etag = resources[href] == nil ? nil : versions[href].map { "\"v\($0)\"" }
            let match = request.value(forHTTPHeaderField: "If-Match")
            let refused = (match != nil && match != etag)
                || (request.value(forHTTPHeaderField: "If-None-Match") != nil && etag != nil)
            if refused { return answer(request, 412) }
            switch request.httpMethod {
            case "PUT": store(String(decoding: request.httpBody ?? Data(), as: UTF8.self), at: href)
            case "DELETE": resources[href] = nil
            default: return answer(request, etag == nil ? 404 : 200, Data((resources[href] ?? "").utf8), etag)
            }
            return answer(request, 204, Data(), versions[href].map { "\"v\($0)\"" })
        }

        private func answer(
            _ request: URLRequest, _ status: Int, _ body: Data = Data(), _ etag: String? = nil
        ) -> (Data, HTTPURLResponse) {
            (body, HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: etag.map { ["ETag": $0] } ?? [:]
            )!)
        }
    }

    private struct Credentials: CalDAVCredentialStore {
        func credential(for account: String) async throws -> CalDAVCredential? { .bearer(token: "synthetic") }
        func setCredential(_ credential: CalDAVCredential, for account: String) async throws {}
        func deleteCredential(for account: String) async throws {}
    }
}
