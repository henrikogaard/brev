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
#if os(macOS)
import AppKit
import BrevThemes
import SwiftUI
#endif

/// Browsing-model coverage for the Calendar surface (ADR-0072 #6):
/// cache-only loading, hidden-collection filtering, local search, day
/// bucketing, staleness, and per-source failure isolation.
@Suite("CalendarBrowsingModel")
@MainActor
struct CalendarBrowsingModelTests {
    // MARK: - In-memory doubles

    private actor SourceStore: PIMSourceStore {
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

    private actor CredentialStore: CalDAVCredentialStore {
        func credential(for account: String) async throws -> CalDAVCredential? {
            nil
        }

        func setCredential(
            _ credential: CalDAVCredential,
            for account: String
        ) async throws {}

        func deleteCredential(for account: String) async throws {}
    }

    private actor LocalDataStore: PIMSourceLocalDataStore {
        let retainedIDs: [PIMSource.ID]

        init(retainedIDs: [PIMSource.ID] = []) {
            self.retainedIDs = retainedIDs
        }

        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
        func retainedSourceIDs(
            for kind: PIMSourceKind
        ) async throws -> [PIMSource.ID] {
            kind == .calendar ? retainedIDs : []
        }
    }

    private actor CollectionStore: PIMCollectionStore {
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

    private actor EventStore: PIMEventStore {
        var records: [String: [PIMEvent]] = [:]
        /// Source IDs whose reads should throw — exercises failure
        /// isolation without touching the other sources' caches.
        private var failingSourceIDs: Set<PIMSource.ID> = []

        func failReads(for sourceID: PIMSource.ID) {
            failingSourceIDs.insert(sourceID)
        }

        private func key(
            _ sourceID: PIMSource.ID,
            _ collectionID: PIMCollection.ID
        ) -> String { "\(sourceID)|\(collectionID)" }

        func events(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws -> [PIMEvent] {
            if failingSourceIDs.contains(sourceID) {
                throw CocoaError(.coderReadCorrupt)
            }
            return records[key(sourceID, collectionID)] ?? []
        }

        func events(for sourceID: PIMSource.ID) async throws -> [PIMEvent] {
            if failingSourceIDs.contains(sourceID) {
                throw CocoaError(.coderReadCorrupt)
            }
            return records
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

    private actor CursorStore: PIMSyncCursorStore {
        func cursor(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws -> PIMSyncCursor? { nil }

        func saveCursor(
            _ cursor: PIMSyncCursor,
            for sourceID: PIMSource.ID
        ) async throws {}

        func deleteCursor(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws {}
    }

    /// Answers every write, and records the requests.
    private actor WriteServer {
        private(set) var requests: [URLRequest] = []

        func send(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            requests.append(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "2"]
            )!
            return (Data(#"{"id":"e1","etag":"2"}"#.utf8), response)
        }

        func summary() -> [String] {
            requests.map {
                "\($0.httpMethod ?? "") \($0.url?.path ?? "") \($0.value(forHTTPHeaderField: "Authorization") ?? "")"
            }
        }
    }

    // MARK: - Fixtures

    private nonisolated static let fixedNow = Date(
        timeIntervalSince1970: 1_800_000_000
    )

    private static func source(
        id: String,
        kind: PIMSourceKind = .calendar,
        provider: PIMSourceProvider = .calDAV,
        status: PIMSourceStatus = .ready,
        syncEnabled: Bool = true
    ) -> PIMSource {
        PIMSource(
            id: id,
            kind: kind,
            provider: provider,
            displayName: id,
            syncEnabled: syncEnabled,
            status: status,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(
        id: String,
        sourceID: String,
        isVisible: Bool = true
    ) -> PIMCollection {
        PIMCollection(
            id: id,
            sourceID: sourceID,
            kind: .calendar,
            displayName: id,
            colorHex: nil,
            isReadOnly: false,
            isPrimary: false,
            supportsSyncToken: true,
            providerKey: id,
            providerVersion: nil,
            isVisible: isVisible,
            updatedAt: fixedNow
        )
    }

    private static func event(
        id: String,
        sourceID: String,
        collectionID: String,
        summary: String? = nil,
        location: String? = nil,
        start: Date? = nil,
        end: Date? = nil,
        isAllDay: Bool = false,
        syncedAt: Date = fixedNow
    ) -> PIMEvent {
        PIMEvent(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: id,
            summary: summary,
            location: location,
            start: start,
            end: end,
            isAllDay: isAllDay,
            syncedAt: syncedAt
        )
    }

    private func makeModel(
        sources: [PIMSource],
        collections: [PIMSource.ID: [PIMCollection]] = [:],
        events: [String: [PIMEvent]] = [:],
        failingSourceIDs: Set<PIMSource.ID> = [],
        retainedSourceIDs: [PIMSource.ID] = [],
        timeZone: TimeZone = .gmt,
        sourceStore: SourceStore = SourceStore(),
        collectionStore: CollectionStore = CollectionStore(),
        eventStore: EventStore = EventStore()
    ) async throws -> CalendarBrowsingModel {
        for source in sources {
            try await sourceStore.save(source)
        }
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(retainedIDs: retainedSourceIDs),
            now: { Self.fixedNow }
        )
        for (sourceID, list) in collections {
            try await collectionStore.saveCollections(list, for: sourceID)
        }
        for sourceID in failingSourceIDs {
            await eventStore.failReads(for: sourceID)
        }
        for (key, list) in events {
            let parts = key.split(separator: "|").map(String.init)
            try await eventStore.saveEvents(
                list,
                for: parts[0],
                collectionID: parts[1]
            )
        }
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let eventSyncService = PIMEventSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        return CalendarBrowsingModel(
            coordinator: coordinator,
            collectionService: collectionService,
            eventSyncService: eventSyncService,
            now: { Self.fixedNow },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = timeZone
                return calendar
            }()
        )
    }

    #if os(macOS)
    @Test("the seven-day grid keeps at least 60% at 1024 pt and above while leaving room for details")
    func calendarAtSmallDesktopWidth() {
        for width: CGFloat in [1024, 1280, 1800] {
            let grid = PIMColumnLayout.calendarGrid.widths(in: width)
            #expect(grid.minimum >= width * 0.60)
            #expect(grid.minimum <= grid.ideal)
            #expect(grid.ideal <= grid.maximum)
            #expect(grid.maximum <= width - 320)
        }
    }

    @Test("Agenda, contacts and tasks share the same list and detail boundary")
    func organizerListGeometry() {
        for width: CGFloat in [760, 1024, 1440, 1800] {
            let agenda = PIMColumnLayout.agenda.widths(in: width)
            #expect(PIMColumnLayout.contacts.widths(in: width) == agenda)
            #expect(PIMColumnLayout.tasks.widths(in: width) == agenda)
            #expect(agenda.ideal <= width - 360)
            #expect(agenda.minimum <= agenda.ideal)
            #expect(agenda.ideal <= agenda.maximum)
            #expect(agenda.ideal <= 480)
            #expect(agenda.maximum <= 560)
        }
    }

    @Test("Switching from agenda to month expands the calendar and leaves event details visible")
    func calendarWindowLayout() async throws {
        let events = (0 ..< 16).map { index in
            Self.event(
                id: "e\(index)", sourceID: "s", collectionID: "c",
                summary: index.isMultiple(of: 3) ? "Project review" : "Team meeting",
                start: Self.fixedNow.addingTimeInterval(Double(index - 8) * 86400)
            )
        }
        let model = try await makeModel(
            sources: [Self.source(id: "s")],
            collections: ["s": [Self.collection(id: "c", sourceID: "s")]],
            events: ["s|c": events]
        )
        await model.load()
        model.selectedOccurrenceID = "e8"
        let route = BrevWorkspaceRoute()
        let workspace = BrevWorkspace(route: route, selection: .constant(.calendar)) { _ in AnyView(EmptyView()) }
        let view = CalendarRootView(model: model)
            .environment(\.brevWorkspace, workspace)
            .workspaceDock(selection: workspace.selection, width: MailPaneColumnWidthPolicy.macSidebar.ideal)
            .brevTheme(.brevMonoDark)
            .environment(\.colorScheme, .dark)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1800, height: 900))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        func split(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap { split(in: $0) }.first
        }
        window.layoutIfNeeded()
        let splitView = try #require(split(in: host.view))
        // The calendars come first, then the agenda or the month.
        try #require(splitView.arrangedSubviews.count == 3)
        let sidebar = splitView.arrangedSubviews[0]
        let first = splitView.arrangedSubviews[1]
        let width = host.view.frame.width
        let agenda = first.frame.width
        model.viewMode = .month
        let timeout = ContinuousClock.now + .seconds(3)
        repeat {
            try await Task.sleep(for: .milliseconds(25))
            window.layoutIfNeeded()
        } while first.frame.width <= agenda && ContinuousClock.now < timeout
        #expect(first.frame.width > agenda)
        #expect(first.frame.width >= (width - sidebar.frame.width) * 0.60)
        #expect(width - first.frame.width >= 320)
        #expect(model.selectedOccurrenceID == "e8")
        window.setContentSize(NSSize(width: 820, height: 560))
        let narrowed = ContinuousClock.now + .seconds(3)
        repeat {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        } while first.frame.width >= 510 && ContinuousClock.now < narrowed
        #expect(host.view.frame.width <= 820)
        #expect(first.frame.width >= 300)
        #expect(first.frame.width < 510)
    }
    #endif

    // MARK: - Loading

    @Test("load merges cached Google and CalDAV events, and an edit goes only to the source that owns the event")
    func loadMergesSources() async throws {
        var google = Self.source(id: "s1", provider: .google)
        google.linkedAccountID = "google-account"
        google.enabledCapabilities = [.read, .write]
        var dav = Self.source(id: "s2", provider: .calDAV)
        dav.credentialAccount = "dav-account"
        dav.enabledCapabilities = [.read, .write]
        // A saved event replaces the cached one by the ID that a sync gives it.
        let earlyKey = "e1"
        let lateKey = "https://dav.example.org/c2/e2.ics"
        var early = Self.event(
            id: PIMEvent.makeID(collectionID: "c1", providerItemKey: earlyKey), sourceID: "s1", collectionID: "c1",
            summary: "Early",
            start: Date(timeIntervalSince1970: 1_800_000_000)
        )
        var late = Self.event(
            id: PIMEvent.makeID(collectionID: "c2", providerItemKey: lateKey), sourceID: "s2", collectionID: "c2",
            summary: "Late",
            start: Date(timeIntervalSince1970: 1_800_100_000)
        )
        // The same invitation can be in both calendars.
        early.uid = "shared"
        late.uid = "shared"
        early.providerItemKey = earlyKey
        late.providerItemKey = lateKey
        late.rawPayload = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//EN", "BEGIN:VEVENT", "UID:shared", "DTSTAMP:20270101T000000Z",
            "DTSTART:20270116T114640Z", "SUMMARY:Late", "END:VEVENT", "END:VCALENDAR", "",
        ].joined(separator: "\r\n")
        let sourceStore = SourceStore()
        let collectionStore = CollectionStore()
        let eventStore = EventStore()
        let model = try await makeModel(
            sources: [google, dav],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
                "s2": [Self.collection(id: "c2", sourceID: "s2")],
            ],
            events: ["s1|c1": [early], "s2|c2": [late]],
            sourceStore: sourceStore, collectionStore: collectionStore, eventStore: eventStore
        )

        await model.load()

        #expect(model.visibleOccurrences.map(\.id) == [early.id, late.id])
        #expect(model.lastError == nil)
        #expect(model.hasSources)

        let googleServer = WriteServer()
        let davServer = WriteServer()
        let credentials = InMemoryCalDAVCredentialStore()
        try await credentials.setCredential(.bearer(token: "dav"), for: "dav-account")
        let coordinator = PIMSourceCoordinator(store: sourceStore, credentials: credentials, localData: LocalDataStore())
        let editing = CalendarEditingModel(
            writeService: PIMEventWriteService(
                coordinator: coordinator, collectionStore: collectionStore, eventStore: eventStore, credentials: credentials,
                googleWriter: GoogleCalendarEventWriter(transport: { await googleServer.send($0) }),
                davWriter: PIMDAVEventWriter(transport: { await davServer.send($0) }),
                googleAccessToken: { $0 }
            ),
            coordinator: coordinator,
            collectionService: PIMCollectionService(coordinator: coordinator, store: collectionStore, credentials: credentials)
        )
        await editing.load()
        var draft = CalendarEventDraft(event: early)
        draft.summary = "Early, moved"
        try await editing.save(draft)
        let googleWrites = await googleServer.summary()
        #expect(googleWrites == ["PATCH /calendar/v3/calendars/c1/events/e1 Bearer google-account"])
        #expect(await davServer.summary().isEmpty)
        #expect(try await eventStore.events(for: "s2") == [late])

        draft = CalendarEventDraft(event: late)
        draft.summary = "Late, moved"
        try await editing.save(draft)
        #expect(await davServer.summary() == ["PUT /c2/e2.ics Bearer dav"])
        #expect(await googleServer.summary() == googleWrites)

        await model.load()
        #expect(model.visibleOccurrences.map(\.event.summary) == ["Early, moved", "Late, moved"])
        #expect(model.visibleOccurrences.map(\.event.sourceID) == ["s1", "s2"])
    }

    @Test("retained events load and reveal without an active source")
    func loadRetainedCache() async throws {
        let model = try await makeModel(
            sources: [],
            events: [
                "retained|c1": [
                    Self.event(
                        id: "retained-event",
                        sourceID: "retained",
                        collectionID: "c1",
                        summary: "Retained event"
                    ),
                ],
            ],
            retainedSourceIDs: ["retained"]
        )

        await model.load()
        #expect(model.retainedSourceIDs == ["retained"])
        #expect(model.hasRetainedCache)
        #expect(model.hasSources)
        #expect(model.sources.isEmpty)
        #expect(model.canSyncAny == false)
        #expect(model.visibleOccurrences.map(\.id) == ["retained-event"])

        await model.syncNow(sourceID: "retained")
        #expect(model.lastError == nil)
        await model.revealEvent(id: "retained-event")
        #expect(model.selectedOccurrenceID == "retained-event")
        #expect(model.deepLinkNotice == nil)
    }

    @Test("contacts sources are not loaded into the calendar surface")
    func ignoresContactsSources() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "cal", kind: .calendar),
                Self.source(
                    id: "addr",
                    kind: .contacts,
                    provider: .cardDAV
                ),
            ]
        )

        await model.load()

        #expect(model.sources.map(\.id) == ["cal"])
    }

    @Test("hidden collections' events stay out of the agenda")
    func hiddenCollectionsExcluded() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "c1", sourceID: "s1"),
                    Self.collection(
                        id: "c2",
                        sourceID: "s1",
                        isVisible: false
                    ),
                ],
            ],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "shown", sourceID: "s1", collectionID: "c1",
                        summary: "Shown",
                        start: Self.fixedNow
                    ),
                ],
                "s1|c2": [
                    Self.event(
                        id: "hidden", sourceID: "s1", collectionID: "c2",
                        summary: "Hidden",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )

        await model.load()

        #expect(model.visibleOccurrences.map(\.id) == ["shown"])
    }

    @Test("one unreadable source cache keeps the others and reports inline")
    func failureIsolation() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "good"), Self.source(id: "bad"),
            ],
            events: [
                "good|c1": [
                    Self.event(
                        id: "e1", sourceID: "good", collectionID: "c1",
                        summary: "Kept",
                        start: Self.fixedNow
                    ),
                ],
            ],
            failingSourceIDs: ["bad"]
        )

        await model.load()

        #expect(model.visibleOccurrences.map(\.id) == ["e1"])
        #expect(model.lastError?.contains("bad") == true)
    }

    @Test("a failed sync still says why once the list has reloaded")
    func failedSyncKeepsItsReason() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()

        // The account has no saved sign-in, so nothing leaves this device.
        await model.syncNow(sourceID: "s1")

        let failures = PIMProblem.syncFailures(of: model.sources, lastSyncAt: model.lastSyncAt)
        #expect(failures.count == 1)
        #expect(failures.first?.hasPrefix("Couldn't sync s1. ") == true)
    }

    // MARK: - Search

    @Test("search matches title, location, and attendee fields locally")
    func searchFilters() async throws {
        var withAttendee = Self.event(
            id: "e2", sourceID: "s1", collectionID: "c1",
            summary: "Standup",
            start: Self.fixedNow
        )
        withAttendee.attendees = [
            PIMEventPerson(name: "Ada Lovelace", email: "ada@example.com")
        ]
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "e1", sourceID: "s1", collectionID: "c1",
                        summary: "Dentist",
                        location: "Oslo clinic",
                        start: Self.fixedNow
                    ),
                    withAttendee,
                ],
            ]
        )
        await model.load()

        model.searchText = "dentist"
        #expect(model.visibleOccurrences.map(\.id) == ["e1"])

        model.searchText = "OSLO"
        #expect(model.visibleOccurrences.map(\.id) == ["e1"])

        model.searchText = "ada@"
        #expect(model.visibleOccurrences.map(\.id) == ["e2"])

        model.searchText = "   "
        #expect(model.visibleOccurrences.count == 2)
    }

    // MARK: - Day bucketing

    @Test("Agenda, grids and deep links share one local date for timed and all-day events",
          arguments: ["Europe/Oslo", "America/Los_Angeles"])
    func floatingEventDisplay(zone: String) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        var utc = calendar
        utc.timeZone = .gmt
        let thursday = DateComponents(year: 2026, month: 12, day: 17)
        let localDay = try #require(calendar.date(from: thursday))
        let storedDay = try #require(utc.date(from: thursday))
        var floating = Self.event(id: "all", sourceID: "s", collectionID: "c", start: storedDay, isAllDay: true)
        floating.end = utc.date(byAdding: .day, value: 1, to: storedDay)
        let timed = Self.event(id: "timed", sourceID: "s", collectionID: "c", start: localDay.addingTimeInterval(60))
        let model = try await makeModel(
            sources: [Self.source(id: "s")], events: ["s|c": [timed, floating]], timeZone: calendar.timeZone
        )

        await model.revealEvent(id: floating.id)
        #expect(model.selectedDay == localDay)
        #expect(model.selectedOccurrence?.start == storedDay)
        #expect(model.days.map(\.day) == [localDay])
        #expect(model.days.first?.events.map(\.id) == ["all", "timed"])
        model.viewMode = .week
        #expect(model.selectedWeekDays.filter { !model.allDayEvents(onDay: $0).isEmpty } == [localDay])
        model.viewMode = .month
        let days = model.selectedMonthWeeks.flatMap { $0 }.map(\.day)
        #expect(days.filter { !model.allDayEvents(onDay: $0).isEmpty } == [localDay])
        model.viewMode = .day
        #expect(model.allDayEvents(onDay: localDay).map(\.id) == ["all"])
        #expect(model.selectedOccurrence?.id == floating.id)
        model.goToNext()
        #expect(model.visibleOccurrences.isEmpty)
        #expect(model.selectedOccurrence == nil)
    }

    @Test("Day projection uses local boundaries for timed events and UTC dates for all-day occurrences",
          arguments: [("Europe/Oslo", 3, 29), ("America/Los_Angeles", 11, 1)])
    func floatingProjectionEdges(zone: String, month: Int, day: Int) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        var utc = calendar
        utc.timeZone = .gmt
        let components = DateComponents(year: 2026, month: month, day: day)
        let localDay = try #require(calendar.date(from: components))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: localDay))
        let storedDay = try #require(utc.date(from: components))
        let yesterday = try #require(utc.date(byAdding: .day, value: -1, to: storedDay))
        var series = Self.seriesMaster(id: "series", sourceID: "s", collectionID: "c", start: yesterday)
        series.isAllDay = true
        series.end = storedDay
        series.recurrenceDescriptor = PIMRecurrenceDescriptor(rrules: ["FREQ=DAILY;COUNT=5"], startBasis: .dateOnly)
        let single = Self.event(id: "single", sourceID: "s", collectionID: "c", start: storedDay, isAllDay: true)
        let late = Self.event(id: "late", sourceID: "s", collectionID: "c", start: tomorrow.addingTimeInterval(-60))
        let next = Self.event(id: "next", sourceID: "s", collectionID: "c", start: tomorrow)
        let model = try await makeModel(
            sources: [Self.source(id: "s")], events: ["s|c": [series, single, late, next]], timeZone: calendar.timeZone
        )
        await model.load()
        model.viewMode = .day
        model.selectDay(localDay)
        #expect(model.projection.interval == DateInterval(start: localDay, end: tomorrow))
        let rows = model.visibleOccurrences
        #expect(rows.count == 3)
        #expect(rows.contains { $0.id == "late" })
        let allDay = model.allDayEvents(onDay: localDay)
        #expect(allDay.map(\.start) == [storedDay, storedDay])
        #expect(allDay.contains { $0.id == "single" })
        #expect(allDay.contains { $0.occurrenceIndex == 1 && $0.originalStart == storedDay })
    }

    @Test("events bucket by local day; undated events trail last")
    func dayBucketing() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let dayOne = calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 1, hour: 9)
        )!
        let dayTwo = calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 2, hour: 9)
        )!
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "later", sourceID: "s1", collectionID: "c1",
                        summary: "Day two", start: dayTwo
                    ),
                    Self.event(
                        id: "earlier", sourceID: "s1", collectionID: "c1",
                        summary: "Day one", start: dayOne
                    ),
                    Self.event(
                        id: "undated", sourceID: "s1", collectionID: "c1",
                        summary: "No date"
                    ),
                ],
            ]
        )

        await model.load()
        // The agenda's bounded window starts at the anchor day.
        model.selectDay(dayOne)

        #expect(model.days.count == 3)
        #expect(model.days[0].events.map(\.id) == ["earlier"])
        #expect(model.days[1].events.map(\.id) == ["later"])
        #expect(model.days[2].id == "undated")
        #expect(model.days[2].day == nil)
    }

    @Test("the agenda starts at the selected day and lists running events there")
    func agendaStartsAtSelectedDay() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Tuesday to Thursday of one week.
        let dates = try [29, 30, 31].map {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: $0, hour: 9)))
        }
        let thursday = calendar.startOfDay(for: dates[2])
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "past", sourceID: "s1", collectionID: "c1",
                        start: dates[0], end: dates[0].addingTimeInterval(3600)
                    ),
                    Self.event(
                        id: "running", sourceID: "s1", collectionID: "c1",
                        start: dates[1], end: dates[2].addingTimeInterval(7200)
                    ),
                    Self.event(
                        id: "today", sourceID: "s1", collectionID: "c1",
                        start: dates[2], end: dates[2].addingTimeInterval(3600)
                    ),
                ],
            ]
        )

        await model.load()
        model.selectDay(dates[2])

        #expect(model.days.map(\.day) == [thursday])
        #expect(model.days.first?.events.map(\.id) == ["running", "today"])
        #if os(macOS)
        // The week beside the agenda still shows the days before.
        #expect(model.events(onDay: dates[0]).map(\.id) == ["past"])
        #expect(model.events(onDay: dates[1]).map(\.id) == ["running"])
        #endif
    }

    // MARK: - Staleness

    @Test("failed, disconnected and auth-required sources read as stale")
    func staleSources() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "ok", status: .ready),
                Self.source(id: "broken", status: .failed),
                Self.source(id: "auth", status: .authenticationRequired),
                Self.source(id: "off", status: .disconnected),
                Self.source(id: "partial", status: .permissionLimited),
            ]
        )

        await model.load()

        #expect(
            model.staleSources.map(\.id).sorted()
                == ["auth", "broken", "off"]
        )
    }

    @Test("lastSyncAt is the newest cache write")
    func lastSyncAt() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "old", sourceID: "s1", collectionID: "c1",
                        start: Self.fixedNow,
                        syncedAt: Date(timeIntervalSince1970: 100)
                    ),
                    Self.event(
                        id: "new", sourceID: "s1", collectionID: "c1",
                        start: Self.fixedNow,
                        syncedAt: Date(timeIntervalSince1970: 200)
                    ),
                ],
            ]
        )

        await model.load()

        #expect(
            model.lastSyncAt == Date(timeIntervalSince1970: 200)
        )
    }

    // MARK: - Sync gating + selection

    @Test("sync gating follows the service's syncable statuses")
    func canSyncNow() async throws {
        let model = try await makeModel(sources: [])
        let ready = Self.source(id: "r", status: .ready)
        let failed = Self.source(id: "f", status: .failed)
        let connecting = Self.source(id: "c", status: .connecting)
        let auth = Self.source(id: "a", status: .authenticationRequired)

        #expect(model.canSyncNow(ready))
        #expect(model.canSyncNow(failed))
        #expect(!model.canSyncNow(connecting))
        #expect(!model.canSyncNow(auth))
    }

    @Test("a reload drops a selection whose event left the cache")
    func reconcileSelection() async throws {
        let eventStore = EventStore()
        let source = Self.source(id: "s1")
        let sourceStore = SourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let eventSyncService = PIMEventSyncService(
            coordinator: coordinator,
            collectionStore: CollectionStore(),
            eventStore: eventStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let model = CalendarBrowsingModel(
            coordinator: coordinator,
            eventSyncService: eventSyncService,
            now: { Self.fixedNow }
        )
        try await eventStore.saveEvents(
            [
                Self.event(
                    id: "e1", sourceID: "s1", collectionID: "c1",
                    start: Self.fixedNow
                ),
            ],
            for: "s1",
            collectionID: "c1"
        )
        await model.load()
        model.selectedOccurrenceID = "e1"

        // The next generation no longer contains the event — the
        // selection must clear rather than point at a dead record.
        try await eventStore.saveEvents([], for: "s1", collectionID: "c1")
        await model.load()

        #expect(model.selectedOccurrenceID == nil)
    }

    // MARK: - Grid navigation

    @Test("A multi-day selection survives the DST weekend up to its exclusive end")
    func spanningSelection() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var oslo = utc
        oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let start = try #require(utc.date(from: DateComponents(year: 2026, month: 3, day: 28)))
        var event = Self.event(id: "trip", sourceID: "s", collectionID: "c", start: start, isAllDay: true)
        event.end = utc.date(byAdding: .day, value: 3, to: start)
        let model = try await makeModel(
            sources: [Self.source(id: "s")], events: ["s|c": [event]], timeZone: oslo.timeZone
        )
        await model.revealEvent(id: event.id)
        model.viewMode = .month
        let sunday = try #require(oslo.date(from: DateComponents(year: 2026, month: 3, day: 29)))
        model.selectDay(sunday)
        model.viewMode = .day
        #expect(model.selectedOccurrence?.event == event)
        model.goToNext()
        #expect(oslo.component(.day, from: model.selectedDay) == 30)
        #expect(model.selectedOccurrence?.id == event.id)
        model.goToNext()
        #expect(model.selectedOccurrenceID == nil)
        #expect(model.events(onDay: model.selectedDay).isEmpty)
    }

    @Test("the anchor starts on today and moves per the active mode")
    func dateNavigation() async throws {
        let model = try await makeModel(sources: [])
        // The model's injected calendar is UTC; fixedNow lands mid-day.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let todayStart = utc.startOfDay(for: Self.fixedNow)

        #expect(model.selectedDay == todayStart)
        // Every mode navigates now — the agenda steps a 30-day window.
        #expect(model.showsDateNavigation)
        model.goToNext()
        #expect(
            model.selectedDay == todayStart.addingTimeInterval(
                30 * 86400
            )
        )
        model.viewMode = .agenda
        model.goToPrevious()
        #expect(model.selectedDay == todayStart)

        model.viewMode = .day
        #expect(model.showsDateNavigation)
        model.goToNext()
        #expect(
            model.selectedDay == todayStart.addingTimeInterval(86400)
        )

        model.viewMode = .week
        model.goToToday()
        model.goToNext()
        #expect(
            model.selectedDay == todayStart.addingTimeInterval(
                7 * 86400
            )
        )

        model.viewMode = .month
        model.goToToday()
        model.goToPrevious()
        let month = utc.component(
            .month,
            from: model.selectedDay
        )
        let nowMonth = utc.component(
            .month,
            from: Self.fixedNow
        )
        #expect(month == nowMonth - 1 || (nowMonth == 1 && month == 12))
    }

    @Test("selectDay lands on the day's start in the display zone")
    func selectDay() async throws {
        let model = try await makeModel(sources: [])
        let afternoon = Self.fixedNow.addingTimeInterval(5 * 3600)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!

        model.selectDay(afternoon)

        #expect(model.selectedDay == utc.startOfDay(for: afternoon))
    }

    @Test("events(onDay:) applies the hidden-collection and search filters")
    func eventsOnDayFilters() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "c1", sourceID: "s1"),
                    Self.collection(
                        id: "c2",
                        sourceID: "s1",
                        isVisible: false
                    ),
                ],
            ],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "shown", sourceID: "s1", collectionID: "c1",
                        summary: "Shown",
                        start: Self.fixedNow
                    ),
                ],
                "s1|c2": [
                    Self.event(
                        id: "hidden", sourceID: "s1", collectionID: "c2",
                        summary: "Hidden",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )
        await model.load()

        #expect(
            model.events(onDay: Self.fixedNow).map(\.id) == ["shown"]
        )

        model.searchText = "shown"
        #expect(
            model.events(onDay: Self.fixedNow).map(\.id) == ["shown"]
        )
        model.searchText = "nothing-matches"
        #expect(model.events(onDay: Self.fixedNow).isEmpty)
    }

    // MARK: - Deep links

    @Test("revealEvent selects the record and anchors the day")
    func revealEventSelects() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "e1", sourceID: "s1", collectionID: "c1",
                        summary: "Target",
                        start: Self.fixedNow
                    ),
                    Self.event(
                        id: "e2", sourceID: "s1", collectionID: "c1",
                        summary: "Other",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )
        await model.load()
        model.searchText = "unrelated"

        await model.revealEvent(id: "e1")

        #expect(model.selectedOccurrenceID == "e1")
        #expect(model.searchText == "")
        #expect(model.deepLinkNotice == nil)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(
            model.selectedDay == utc.startOfDay(for: Self.fixedNow)
        )
    }

    @Test("revealEvent on a missing record clears the selection and reports")
    func revealEventMiss() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "e1", sourceID: "s1", collectionID: "c1",
                        summary: "Target",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )
        await model.load()
        model.selectedOccurrenceID = "e1"

        await model.revealEvent(id: "gone")

        #expect(model.selectedOccurrenceID == nil)
        #expect(model.deepLinkNotice != nil)
    }

    @Test("a deep-link miss notice clears on dismiss, navigation, and a new selection")
    func deepLinkNoticeClears() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "e1", sourceID: "s1", collectionID: "c1",
                        summary: "Target",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )
        await model.load()

        await model.revealEvent(id: "gone")
        model.dismissDeepLinkNotice()
        #expect(model.deepLinkNotice == nil)

        await model.revealEvent(id: "gone")
        model.goToNext()
        #expect(model.deepLinkNotice == nil)

        await model.revealEvent(id: "gone")
        model.viewMode = .week
        #expect(model.deepLinkNotice == nil)

        await model.revealEvent(id: "gone")
        model.goToToday()
        model.selectedOccurrenceID = "e1"
        #expect(model.deepLinkNotice == nil)
    }

    @Test("revealEvent loads the cache when the window is cold")
    func revealEventColdLoad() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: [
                "s1|c1": [
                    Self.event(
                        id: "e1", sourceID: "s1", collectionID: "c1",
                        summary: "Target",
                        start: Self.fixedNow
                    ),
                ],
            ]
        )
        // No explicit load() — the reveal must load before it judges
        // a hit or a miss.
        await model.revealEvent(id: "e1")

        #expect(model.selectedOccurrenceID == "e1")
        #expect(model.deepLinkNotice == nil)
    }
}

// MARK: - Occurrence projection (ADR-0089)

extension CalendarBrowsingModelTests {
    /// A daily COUNT=5 series master starting 2026-10-16 09:00 UTC.
    private static func seriesMaster(
        id: String,
        sourceID: String,
        collectionID: String,
        start: Date
    ) -> PIMEvent {
        PIMEvent(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: id,
            summary: "Daily sync",
            start: start,
            end: start.addingTimeInterval(3600),
            recurrenceRule: ICSParser.parseRecurrenceRule(
                "FREQ=DAILY;COUNT=5"
            ),
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: ["FREQ=DAILY;COUNT=5"],
                startBasis: .utc
            )
        )
    }

    private static var oct16: Date {
        Date(timeIntervalSince1970: 1_792_141_200) // 2026-10-16 09:00 UTC
    }

    @Test("a COUNT=5 series projects into day, agenda and month surfaces")
    func seriesProjectsAcrossModes() async throws {
        let master = Self.seriesMaster(
            id: "m1", sourceID: "s1", collectionID: "c1",
            start: Self.oct16
        )
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: ["s1|c1": [master]]
        )
        await model.load()

        // Day view on Oct 18 — the reported empty day — shows an
        // occurrence of the master.
        model.viewMode = .day
        model.selectDay(Self.oct16.addingTimeInterval(2 * 86400))
        let dayRows = model.events(onDay: model.selectedDay)
        #expect(dayRows.count == 1)
        #expect(dayRows[0].event.id == "m1")
        #expect(dayRows[0].occurrenceIndex == 2)
        #expect(dayRows[0].id != "m1")

        // Agenda: five day sections from Oct 16.
        model.viewMode = .agenda
        model.selectDay(Self.oct16)
        #expect(model.days.count == 5)
        #expect(
            model.days.map { $0.events.map(\.occurrenceIndex) }
                == [[0], [1], [2], [3], [4]]
        )

        // Month: five cells carry the series.
        model.viewMode = .month
        let covered = model.selectedMonthWeeks.flatMap { $0 }
            .filter { !model.events(onDay: $0.day).isEmpty }
        #expect(covered.count == 5)
    }

    @Test("an open date of a series shows its own version once it has one", arguments: ["google", "caldav", "cancelled"])
    func changedOccurrenceReplacesTheOpenOne(kind: String) async throws {
        let eventStore = EventStore()
        let master = Self.seriesMaster(id: "m1", sourceID: "s1", collectionID: "c1", start: Self.oct16)
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]],
            events: ["s1|c1": [master]],
            eventStore: eventStore
        )
        await model.load()
        model.viewMode = .agenda
        model.selectDay(Self.oct16)
        let third = try #require(model.visibleOccurrences.first { $0.occurrenceIndex == 2 })
        model.selectedOccurrenceID = third.id

        let start = try #require(third.originalStart)
        let changed = PIMEvent(
            id: "m1-third",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: kind == "caldav" ? "m1" : "m1_third",
            summary: "Daily sync, moved",
            start: start.addingTimeInterval(1800),
            end: start.addingTimeInterval(5400),
            status: kind == "cancelled" ? .cancelled : .confirmed,
            recurrenceID: start,
            seriesMasterItemKey: kind == "caldav" ? nil : "m1"
        )
        try await eventStore.saveEvents([master, changed], for: "s1", collectionID: "c1")
        await model.load()

        if kind == "cancelled" {
            #expect(model.selectedOccurrence == nil)
        } else {
            #expect(model.selectedOccurrenceID == changed.id)
            #expect(model.selectedOccurrence?.event.summary == "Daily sync, moved")
            #expect(model.selectedOccurrence?.start == changed.start)
        }
    }

    @Test("a later occurrence keeps its identity only while it remains in the navigated period")
    func laterOccurrenceSelection() async throws {
        let eventStore = EventStore()
        let source = Self.source(id: "s1")
        let sourceStore = SourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let eventSyncService = PIMEventSyncService(
            coordinator: coordinator,
            collectionStore: CollectionStore(),
            eventStore: eventStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let model = CalendarBrowsingModel(
            coordinator: coordinator,
            eventSyncService: eventSyncService,
            now: { Self.fixedNow },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "UTC")!
                return calendar
            }()
        )
        let master = Self.seriesMaster(
            id: "m1", sourceID: "s1", collectionID: "c1",
            start: Self.oct16
        )
        try await eventStore.saveEvents(
            [master],
            for: "s1",
            collectionID: "c1"
        )
        await model.load()
        model.viewMode = .agenda
        model.selectDay(Self.oct16)

        let third = try #require(
            model.visibleOccurrences.first { $0.occurrenceIndex == 2 }
        )
        model.selectedOccurrenceID = third.id

        // The selection names the third occurrence but carries the
        // authoritative master — never a synthesized record.
        #expect(
            model.selectedOccurrence?.originalStart
                == Self.oct16.addingTimeInterval(2 * 86400)
        )
        #expect(model.selectedOccurrence?.event == master)

        model.selectDay(Self.oct16.addingTimeInterval(2 * 86400))
        model.viewMode = .day
        #expect(model.selectedOccurrence?.id == third.id)
        model.goToPrevious()
        #expect(model.selectedOccurrenceID == nil)
        #expect(model.selectedOccurrence == nil)

        model.goToNext()
        model.selectedOccurrenceID = third.id
        model.goToToday()
        #expect(model.selectedOccurrence == nil)

        model.selectDay(Self.oct16)
        model.viewMode = .month
        model.selectedOccurrenceID = third.id
        model.selectDay(Self.oct16)
        #expect(model.selectedOccurrence == nil)

        // A reload without the record clears the selection.
        model.selectedOccurrenceID = third.id
        try await eventStore.saveEvents([], for: "s1", collectionID: "c1")
        await model.load()
        #expect(model.selectedOccurrenceID == nil)
        #expect(model.selectedOccurrence == nil)
    }

    @Test("a deep link to a series master selects the first occurrence")
    func revealMasterSelectsIndex0() async throws {
        let master = Self.seriesMaster(
            id: "m1", sourceID: "s1", collectionID: "c1",
            start: Self.oct16
        )
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: ["s1|c1": [master]]
        )
        await model.revealEvent(id: "m1")

        #expect(model.selectedOccurrence?.occurrenceIndex == 0)
        #expect(model.selectedOccurrence?.event.id == "m1")
        #expect(model.selectedOccurrence?.originalStart == Self.oct16)
        #expect(model.deepLinkNotice == nil)
    }

    @Test("later-occurrence selection gates mutation and explains itself")
    func laterOccurrenceGating() async throws {
        let master = Self.seriesMaster(
            id: "m1", sourceID: "s1", collectionID: "c1",
            start: Self.oct16
        )
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            events: ["s1|c1": [master]]
        )
        await model.load()
        model.viewMode = .agenda
        model.selectDay(Self.oct16)

        let third = try #require(
            model.visibleOccurrences.first { $0.occurrenceIndex == 2 }
        )
        let first = try #require(
            model.visibleOccurrences.first { $0.occurrenceIndex == 0 }
        )
        model.selectedOccurrenceID = third.id

        // Edit/Delete gating keys off isLaterOccurrence; the detail
        // pane explains via the shared localized notes, and any editor
        // path still receives the authoritative master record.
        #expect(CalendarEventPresentation.isLaterOccurrence(third))
        #expect(!CalendarEventPresentation.isLaterOccurrence(first))
        #expect(model.selectedOccurrence?.event == master)
        #expect(
            !CalendarEventPresentation.laterOccurrenceNote().isEmpty
        )
        #expect(
            !CalendarEventPresentation.incompleteSeriesNote().isEmpty
        )
        #expect(model.incompleteSeriesReason(for: master) == nil)
    }

    @Test("the agenda title names the bounded 30-day window")
    func agendaRangeTitle() async throws {
        let model = try await makeModel(sources: [])
        model.viewMode = .agenda
        model.selectDay(Self.oct16)
        // Day numbers only — month names localize.
        #expect(model.rangeTitle.contains("16"))
        #expect(model.rangeTitle.contains("14"))
        #expect(model.rangeTitle.contains("–"))
    }
}
