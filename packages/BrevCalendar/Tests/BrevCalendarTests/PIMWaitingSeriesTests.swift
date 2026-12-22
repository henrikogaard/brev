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

/// A change to one occurrence must reach the server after the series it belongs to, and hit that occurrence.
@Suite("PIMWaitingSeries")
struct PIMWaitingSeriesTests {
    private static let start = Date(timeIntervalSince1970: 1_792_500_000) // 2026-10-20T12:40:00Z
    private static let day: TimeInterval = 24 * 3600

    /// Why the new series is still waiting when the user changes an occurrence.
    enum Reason: CaseIterable {
        case offline, busyServer
    }

    @Test("changes to occurrences of a new series are sent after it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], Reason.allCases)
    func occurrencesOfNewSeries(provider: PIMSourceProvider, reason: Reason) async throws {
        let fixture = try await Fixture(provider)
        if reason == .offline { await fixture.goOffline(true) }
        if reason == .busyServer { await fixture.refuseNext(ServerRefusal(status: 429)) }
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        // The user selects an occurrence of the cached series, and the server answers again by now.
        try await fixture.editOccurrence(of: series, day: 1)
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + 2 * Self.day, master: series, in: fixture.list, source: fixture.source
        )
        #expect(try await fixture.queue.allPendingWrites().count == 3)
        #expect(try await fixture.shown() == ["Standup", "Demo", "Standup"])

        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 3)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverEdited() == [Self.start + Self.day])
        #expect(try await fixture.serverDeleted() == [Self.start + 2 * Self.day])
        #expect(try await fixture.shown() == ["Standup", "Demo", "Standup"])
        // Nothing keeps a temporary key.
        #expect(try await fixture.cached().allSatisfy {
            !PIMOfflineWriteOperation.isOfflinePendingKey($0.providerItemKey)
        })
    }

    @Test("a changed occurrence can be changed again before and after its series is sent", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [false, true])
    func secondChange(provider: PIMSourceProvider, sentInBetween: Bool) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        if sentInBetween {
            await fixture.goOffline(false)
            // The series gets through, and the changed occurrence does not.
            await fixture.refuse(after: provider == .google ? 2 : 1, ServerRefusal(status: 503))
            #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).deferredCount == 1)
            if provider == .calDAV {
                // One object has one version. Without it, a write would replace the object unchecked.
                #expect(try await Set(fixture.cached().map(\.providerVersion)) == ["\"v1\""])
            }
        }
        // The calendar offers a changed occurrence as an item of its own.
        let changed = try #require(await fixture.cached().first { $0.recurrenceID != nil })
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + Self.day, master: changed, in: fixture.list, source: fixture.source
        )
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)

        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day])
        #expect(try await fixture.shown() == ["Standup", "Standup", "Standup"])
    }

    @Test("an occurrence of a series that was moved offline is deleted after the move", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func occurrenceOfMovedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        var series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        series.start = series.start?.addingTimeInterval(3600)
        series.end = series.end?.addingTimeInterval(3600)
        series = try await fixture.events.update(series, in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + Self.day + 3600, master: series, in: fixture.list, source: fixture.source
        )
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day + 3600])
        #expect(try await fixture.shown() == ["Standup", "Standup", "Standup"])
    }

    @Test("a change queued while its series was being sent finds the series", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func missedKey(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        // The answer to the create came just before this was queued, so it still names the temporary key.
        let late = PIMOfflineWriteOperation(
            sourceID: fixture.source.id,
            payload: .deleteEventOccurrence(
                originalStart: Self.start + Self.day, master: series, collection: fixture.list
            ),
            localItemID: series.id, itemTitle: "Standup"
        )
        try await fixture.queue.enqueue(late)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day])

        // With no series to find, the change is kept for the user instead.
        try await fixture.store.saveEvents([], for: fixture.source.id, collectionID: fixture.list.id)
        try await fixture.queue.enqueue(late)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
    }

    @Test("changes to occurrences go away with a new series the user discards", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func discardedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.refuseNext(ServerRefusal(status: 429))
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        await fixture.refuseNext(ServerRefusal(status: 400))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        // The change waits for the user's decision about the series.
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.discardConflict(id: conflict.id, for: fixture.source.id)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id) == PIMOfflineWriteReplaySummary())
        #expect(try await fixture.serverEdited().isEmpty)
    }

    @Test("changes that wait for a series do not stop the user from deleting it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func deletedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        var series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        series.location = "Oslo"
        series = try await fixture.events.update(series, in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        await fixture.goOffline(false)
        // Only the series itself gets through.
        await fixture.refuse(after: provider == .google ? 2 : 1, ServerRefusal(status: 503))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        await fixture.goOffline(true)
        series = try #require(await fixture.cached().first { $0.recurrenceID == nil })
        try await fixture.events.delete(series, in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)

        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(await fixture.dav.resources.isEmpty)
        #expect(await fixture.google.cancelled == (provider == .google ? ["g1"] : []))
    }

    // MARK: - Fixture

    /// The part of the Google Calendar API that a series needs. An event ID it does not know gets a 404.
    private actor GoogleServer {
        /// The series by ID, as they were sent.
        private(set) var series: [String: [String: Any]] = [:]
        private(set) var edited: Set<String> = []
        private(set) var cancelled: Set<String> = []
        private var etags: [String: String] = [:]
        private var revision = 0
        private var offline = false
        private var refusals: [Int: ServerRefusal] = [:]

        func goOffline(_ value: Bool) { offline = value }
        func refuse(after requests: Int, _ refusal: ServerRefusal) { refusals[requests] = refusal }

        private func nextETag(for id: String) -> String {
            revision += 1
            etags[id] = "\"r\(revision)\""
            return "\"r\(revision)\""
        }

        /// An instance ID is the ID of the series and the start that the series gives the occurrence, in UTC.
        private func isKnown(_ id: String) -> Bool {
            if series[id] != nil { return true }
            let parts = id.components(separatedBy: "_")
            guard parts.count == 2, let start = series[parts[0]]?["start"] as? [String: Any],
                  let time = (start["dateTime"] as? String).flatMap(ISO8601DateFormatter().date(from:)) else { return false }
            return parts[1].suffix(8) == PIMEventICSWriter.utcStamp(time).suffix(8)
        }

        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            let refusal = refusals[0]
            refusals = refusals.reduce(into: [:]) { if $1.key > 0 { $0[$1.key - 1] = $1.value } }
            if let refusal { return refusal.answer(to: request) }

            let url = request.url!
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            func answer(_ status: Int, _ object: [String: Any] = [:]) throws -> (Data, HTTPURLResponse) {
                try (JSONSerialization.data(withJSONObject: object), HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil
                )!)
            }
            let id = url.lastPathComponent
            if id == "events" {
                guard request.httpMethod == "POST" else {
                    return try answer(200, ["items": series.values.filter { $0["iCalUID"] as? String == uid(in: url) }])
                }
                let new = "g\(series.count + 1)"
                series[new] = body.merging(["id": new, "etag": nextETag(for: new)]) { $1 }
                return try answer(200, series[new] ?? [:])
            }
            guard isKnown(id) else { return try answer(404) }
            let etag = etags[id] ?? nextETag(for: id)
            if let match = request.value(forHTTPHeaderField: "If-Match"), match != etag { return try answer(412) }
            switch request.httpMethod {
            case "PATCH":
                if series[id] == nil { edited.insert(id) } else { series[id]?.merge(body) { $1 } }
                return try answer(200, ["id": id, "etag": nextETag(for: id)])
            case "DELETE":
                guard cancelled.insert(id).inserted else { return try answer(410) }
                return try answer(204)
            default:
                return try answer(200, ["id": id, "etag": etag])
            }
        }

        private func uid(in url: URL) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "iCalUID" }?.value
        }
    }

    private struct Fixture {
        let dav = DAVMemoryServer()
        let google = GoogleServer()
        let queue = PIMOfflineWriteQueue.inMemory()
        let source: PIMSource
        let list: PIMCollection
        let store: JSONPIMEventStore
        let events: PIMEventWriteService

        init(_ provider: PIMSourceProvider) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            source = PIMSource(
                id: "calendar", kind: .calendar, provider: provider, linkedAccountID: "account",
                displayName: "Calendar", credentialAccount: "calendar",
                enabledCapabilities: [.read, .write], status: .ready
            )
            let key = provider == .calDAV ? "https://dav.example.com/calendars/home/" : "primary"
            list = PIMCollection(
                id: PIMCollection.makeID(sourceID: "calendar", providerKey: key),
                sourceID: "calendar", kind: .calendar, displayName: "Home", providerKey: key
            )
            store = JSONPIMEventStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let (dav, google) = (dav, google)
            events = PIMEventWriteService(
                coordinator: PIMSourceCoordinator(
                    store: sources, credentials: SyntheticDAVCredentials(), localData: localData
                ),
                collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                eventStore: store,
                credentials: SyntheticDAVCredentials(),
                googleWriter: GoogleCalendarEventWriter(transport: { try await google.send($0) }),
                davWriter: PIMDAVEventWriter(transport: { try await dav.send($0) }),
                offlineQueue: queue,
                googleAccessToken: { _ in "synthetic" }
            )
        }

        func series() -> PIMEvent {
            PIMEvent(
                id: "draft", sourceID: source.id, collectionID: list.id, providerItemKey: "draft",
                uid: "standup@example.com", summary: "Standup",
                start: PIMWaitingSeriesTests.start, end: PIMWaitingSeriesTests.start + 1800,
                timeZoneIdentifier: "Europe/Oslo", recurrenceRule: .init(frequency: .daily, count: 4)
            )
        }

        /// Renames one occurrence, the way the event editor saves it.
        func editOccurrence(of series: PIMEvent, day: Int) async throws {
            let originalStart = PIMWaitingSeriesTests.start + TimeInterval(day) * PIMWaitingSeriesTests.day
            var occurrence = series
            occurrence.summary = "Demo"
            occurrence.start = originalStart
            occurrence.end = originalStart + 1800
            occurrence.recurrenceRule = nil
            occurrence.recurrenceDescriptor = nil
            occurrence.recurrenceID = originalStart
            _ = try await events.updateOccurrence(
                occurrence, originalStart: originalStart, master: series, in: list, source: source
            )
        }

        func goOffline(_ value: Bool) async {
            await google.goOffline(value)
            await dav.goOffline(value)
        }

        func refuseNext(_ refusal: ServerRefusal) async { await refuse(after: 0, refusal) }

        /// Refuses one request after letting some through.
        func refuse(after requests: Int, _ refusal: ServerRefusal) async {
            if source.provider == .google {
                await google.refuse(after: requests, refusal)
            } else {
                await dav.refuse(after: requests, refusal)
            }
        }

        func cached() async throws -> [PIMEvent] {
            try await store.events(for: source.id, collectionID: list.id)
        }

        /// The titles that the calendar shows, in order.
        func shown() async throws -> [String?] {
            let window = DateInterval(start: PIMWaitingSeriesTests.start - 3600, duration: 10 * PIMWaitingSeriesTests.day)
            let projection = try await PIMOccurrenceProjector.project(cached(), in: window)
            #expect(projection.incompleteSeries.isEmpty)
            return projection.occurrences.map(\.event.summary)
        }

        /// The original starts of the occurrences that were changed on the server.
        func serverEdited() async throws -> [Date] {
            if source.provider == .google { return try await dates(google.edited) }
            return await dav.resources.values.flatMap { ICSParser.parseEvents(from: $0.body) }.compactMap(\.recurrenceID)
        }

        /// The original starts of the occurrences that were deleted on the server.
        func serverDeleted() async throws -> [Date] {
            if source.provider == .google { return try await dates(google.cancelled) }
            return await dav.resources.values.flatMap { $0.body.components(separatedBy: "\r\n") }
                .filter { $0.hasPrefix("EXDATE;TZID=Europe/Oslo:") }
                .compactMap { line in
                    PIMEventICSWriter.parseICSDate(
                        String(line.dropFirst("EXDATE;TZID=Europe/Oslo:".count)),
                        isAllDay: false, tzid: "Europe/Oslo", tzOffsets: [:]
                    )
                }
        }

        private func dates(_ instances: Set<String>) throws -> [Date] {
            try instances.sorted().map { id in
                try #require(PIMEventICSWriter.parseICSDate(
                    String(id.suffix(16)), isAllDay: false, tzid: nil, tzOffsets: [:]
                ))
            }
        }
    }
}
