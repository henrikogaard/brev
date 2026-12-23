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

#if os(macOS)
import AppKit
import SwiftUI
#endif
import BrevCalendar
@testable import BrevMail
import Foundation
import Testing

/// Authoring-model coverage for the Calendar surface (ADR-0072 #7):
/// writable-target resolution, create/update/delete dispatch, the
/// move and future-scope paths, and error surfacing.
@Suite("CalendarEditingModel")
@MainActor
struct CalendarEditingModelTests {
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
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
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

    /// Records every mutation the model dispatches; canWrite mirrors
    /// the real service's capability + read-only rule.
    private final class RecordingWriter: CalendarEventWriting,
        @unchecked Sendable {
        enum Call: Equatable {
            case create(PIMEvent, PIMCollection.ID)
            case update(PIMEvent, PIMCollection.ID)
            case delete(PIMEvent, PIMCollection.ID)
            case updateOccurrence(PIMEvent, Date, PIMEvent, PIMCollection.ID)
            case deleteOccurrence(Date, PIMEvent, PIMCollection.ID)
            case move(PIMEvent, from: PIMCollection.ID, to: PIMCollection.ID)
        }

        private(set) var calls: [Call] = []
        /// The questions about single dates, and the answer to them.
        private(set) var checks: [(series: PIMEvent, split: Date?)] = []
        var undoesDates = false
        var rejectCreate = false
        var moveError: PIMEventWriteService.WriteError?
        var offlineWriteQueue: PIMOfflineWriteQueue?
        var onReplay: (@Sendable (PIMSource.ID) async -> PIMOfflineWriteReplaySummary)?

        func canWrite(
            source: PIMSource,
            collection: PIMCollection
        ) -> Bool {
            source.enabledCapabilities.contains(.write)
                && !collection.isReadOnly
        }

        func undoesSingleDates(
            saving event: PIMEvent, from split: Date?, in _: PIMCollection, source _: PIMSource
        ) async -> Bool {
            checks.append((event, split))
            return undoesDates
        }

        func create(
            _ event: PIMEvent,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMEvent {
            calls.append(.create(event, collection.id))
            if rejectCreate { throw PIMEventWriteService.WriteError.conflict }
            return event
        }

        func update(
            _ event: PIMEvent,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMEvent {
            calls.append(.update(event, collection.id))
            return event
        }

        func delete(
            _ event: PIMEvent,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws {
            calls.append(.delete(event, collection.id))
        }

        func move(
            _ event: PIMEvent,
            from origin: PIMCollection,
            source: PIMSource,
            to target: PIMCollection,
            targetSource: PIMSource
        ) async throws -> PIMEvent {
            calls.append(.move(event, from: origin.id, to: target.id))
            if let moveError { throw moveError }
            return event
        }

        func updateOccurrence(
            _ exception: PIMEvent,
            originalStart: Date,
            master: PIMEvent,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMEvent {
            calls.append(.updateOccurrence(exception, originalStart, master, collection.id))
            return exception
        }

        func deleteOccurrence(
            originalStart: Date,
            master: PIMEvent,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws {
            calls.append(.deleteOccurrence(originalStart, master, collection.id))
        }

        func replayPendingWrites(
            for sourceID: PIMSource.ID
        ) async -> PIMOfflineWriteReplaySummary {
            await onReplay?(sourceID) ?? PIMOfflineWriteReplaySummary()
        }

        func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary {
            await onReplay?("s1") ?? PIMOfflineWriteReplaySummary()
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
        writable: Bool = true
    ) -> PIMSource {
        PIMSource(
            id: id,
            kind: kind,
            provider: provider,
            displayName: id,
            enabledCapabilities: writable ? [.read, .write] : [.read],
            status: .ready,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(
        id: String,
        sourceID: String,
        isReadOnly: Bool = false,
        isPrimary: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: id,
            sourceID: sourceID,
            kind: .calendar,
            displayName: id,
            colorHex: nil,
            isReadOnly: isReadOnly,
            isPrimary: isPrimary,
            supportsSyncToken: true,
            providerKey: id,
            providerVersion: nil,
            isVisible: true,
            updatedAt: fixedNow
        )
    }

    private static func event(
        id: String = "e1",
        sourceID: String = "s1",
        collectionID: String = "c1",
        recurrenceRule: ICSParser.RecurrenceRule? = nil
    ) -> PIMEvent {
        PIMEvent(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: id,
            uid: "uid-\(id)@brev",
            summary: "Standup",
            start: fixedNow,
            end: fixedNow.addingTimeInterval(1800),
            recurrenceRule: recurrenceRule,
            syncedAt: fixedNow
        )
    }

    private static func dailyRule() -> ICSParser.RecurrenceRule {
        ICSParser.RecurrenceRule(
            frequency: .daily,
            interval: 1,
            count: nil,
            until: nil,
            byDay: nil
        )
    }

    private func makeModel(
        sources: [PIMSource],
        collections: [PIMSource.ID: [PIMCollection]] = [:],
        writer: RecordingWriter? = nil
    ) async throws -> (CalendarEditingModel, RecordingWriter) {
        let sourceStore = SourceStore()
        for source in sources {
            try await sourceStore.save(source)
        }
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let collectionStore = CollectionStore()
        for (sourceID, list) in collections {
            try await collectionStore.saveCollections(list, for: sourceID)
        }
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let recording = writer ?? RecordingWriter()
        let model = CalendarEditingModel(
            writeService: recording,
            coordinator: coordinator,
            collectionService: collectionService,
            now: { Self.fixedNow }
        )
        return (model, recording)
    }

    // MARK: - Target resolution

    @Test("load keeps only writable calendar collections")
    func loadFiltersTargets() async throws {
        let (model, _) = try await makeModel(
            sources: [
                Self.source(id: "writable"),
                Self.source(id: "readonly-source", writable: false),
                Self.source(id: "contacts", kind: .contacts),
            ],
            collections: [
                "writable": [
                    Self.collection(id: "open", sourceID: "writable"),
                    Self.collection(id: "foreign", sourceID: "elsewhere"),
                    Self.collection(
                        id: "locked",
                        sourceID: "writable",
                        isReadOnly: true
                    ),
                ],
                "readonly-source": [
                    Self.collection(id: "ro", sourceID: "readonly-source"),
                ],
                "contacts": [
                    Self.collection(id: "addr", sourceID: "contacts"),
                ],
            ]
        )

        await model.load()

        #expect(model.targets.map(\.collection.id) == ["open"])
        #expect(model.defaultTarget?.collection.id == "open")
    }

    @Test("defaultTarget prefers the primary collection")
    func defaultTargetPrefersPrimary() async throws {
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "other", sourceID: "s1"),
                    Self.collection(
                        id: "main",
                        sourceID: "s1",
                        isPrimary: true
                    ),
                ],
            ]
        )

        await model.load()

        #expect(model.defaultTarget?.collection.id == "main")
    }

    @Test("canEdit and needsScopeChoice reflect the loaded targets")
    func editability() async throws {
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()

        #expect(model.canEdit(Self.event(collectionID: "c1")))
        #expect(!model.canEdit(Self.event(collectionID: "elsewhere")))
        #expect(!model.needsScopeChoice(for: Self.event()))
        #expect(
            model.needsScopeChoice(
                for: Self.event(recurrenceRule: Self.dailyRule())
            )
        )
    }

    // MARK: - Mutations

    @Test("save creates a new event in the chosen target")
    func saveCreates() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = CalendarEventDraft(start: Self.fixedNow)
        draft.summary = "Planning"
        draft.targetCollectionID = "c1"

        let saved = try await model.save(draft)

        #expect(saved.summary == "Planning")
        guard case .create(let event, let collectionID) = writer.calls.first
        else {
            Issue.record("expected a single create call")
            return
        }
        #expect(collectionID == "c1")
        #expect(writer.calls.count == 1)
        #expect(event.summary == "Planning")
    }

    @Test("save updates an existing event in place")
    func saveUpdates() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = CalendarEventDraft(
            event: Self.event(collectionID: "c1")
        )
        draft.summary = "Renamed"

        _ = try await model.save(draft)

        guard case .update(let event, let collectionID) = writer.calls.first
        else {
            Issue.record("expected a single update call")
            return
        }
        #expect(collectionID == "c1")
        #expect(event.summary == "Renamed")
        #expect(writer.calls.count == 1)
    }

    @Test("another calendar moves the event as it is stored, with the edit", arguments: [nil, CalendarRecurringEditScope.series])
    func saveMoves(scope: CalendarRecurringEditScope?) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1"), Self.source(id: "g1", provider: .google)],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
                "g1": [Self.collection(id: "gc1", sourceID: "g1")],
            ]
        )
        await model.load()
        var event = Self.event(collectionID: "c1", recurrenceRule: scope == nil ? nil : Self.dailyRule())
        event.providerVersion = "version-1"
        event.rawPayload = "BEGIN:VCALENDAR"
        event.conference = PIMConference(kind: .other, name: "Zoom", joinURL: "https://zoom.us/j/9", status: .success)
        var draft = CalendarEventDraft(event: event)
        draft.targetCollectionID = "gc1"
        draft.summary = "Renamed"

        _ = try await model.save(draft, scope: scope)

        guard case .move(let moved, let origin, let target) = writer.calls.first, writer.calls.count == 1 else {
            Issue.record("expected one move, and no create or delete of its own")
            return
        }
        #expect(origin == "c1")
        #expect(target == "gc1")
        // The writer needs all of this to carry over what the draft does not show.
        #expect(moved.sourceID == "s1")
        #expect(moved.collectionID == "c1")
        #expect(moved.providerItemKey == "e1")
        #expect(moved.providerVersion == "version-1")
        #expect(moved.uid == "uid-e1@brev")
        #expect(moved.rawPayload == "BEGIN:VCALENDAR")
        #expect(moved.conference == event.conference)
        #expect(moved.summary == "Renamed")
    }

    @Test("a refused move changes nothing and says why")
    func refusedMove() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [
                Self.collection(id: "c1", sourceID: "s1"), Self.collection(id: "c2", sourceID: "s1"),
            ]]
        )
        await model.load()
        writer.moveError = .moveLosesOccurrences
        var draft = CalendarEventDraft(event: Self.event(collectionID: "c1", recurrenceRule: Self.dailyRule()))
        draft.targetCollectionID = "c2"
        await #expect(throws: PIMEventWriteService.WriteError.moveLosesOccurrences) {
            try await model.save(draft, scope: .series)
        }
        #expect(writer.calls.count == 1)
        #expect(model.lastError?.contains("changed or deleted") == true)
    }

    @Test("future scope at the first occurrence updates the original series")
    func saveFutureScopeAtFirstOccurrence() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        var original = Self.event(
            collectionID: "c1",
            recurrenceRule: ICSParser.RecurrenceRule(
                frequency: .daily, interval: 1, count: 5, until: nil, byDay: nil
            )
        )
        original.providerVersion = "version-1"
        var draft = CalendarEventDraft(event: original)
        draft.summary = "Edited series"

        let saved = try await model.save(draft, scope: .future)

        #expect(writer.calls.count == 1)
        guard case .update(let updated, let collection) = writer.calls.first else {
            Issue.record("expected one update, not a split")
            return
        }
        #expect(collection == original.collectionID)
        #expect(updated.uid == original.uid)
        #expect(updated.providerItemKey == original.providerItemKey)
        #expect(updated.providerVersion == original.providerVersion)
        #expect(updated.start == original.start)
        #expect(updated.recurrenceRule == original.recurrenceRule)
        #expect(updated.summary == "Edited series")
        #expect(saved.id == updated.id)
    }

    @Test("future edits keep the original series until the replacement is saved", arguments: [false, true])
    func saveFutureScope(rejected: Bool) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = CalendarEventDraft(
            event: Self.event(
                collectionID: "c1",
                recurrenceRule: Self.dailyRule()
            )
        )
        draft.summary = "New time"
        draft.start = Self.fixedNow.addingTimeInterval(3 * 86400)
        draft.end = draft.start.addingTimeInterval(1800)

        if rejected {
            writer.rejectCreate = true
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                _ = try await model.save(draft, scope: .future)
            }
            try #require(writer.calls.count == 1)
            guard case .create = writer.calls[0] else {
                Issue.record("Edited the original before creating the series")
                return
            }
            return
        }
        _ = try await model.save(draft, scope: .future)

        try #require(writer.calls.count == 2)
        guard case .create(let newSeries, let newCollection) = writer.calls[0],
              case .update(let truncated, _) = writer.calls[1]
        else {
            Issue.record("expected create(series) then update(master)")
            return
        }
        // The master ends the day before the edited occurrence.
        let expectedUntil = Calendar.current.date(
            byAdding: .day,
            value: -1,
            to: draft.start
        )
        #expect(truncated.recurrenceRule?.until == expectedUntil)
        #expect(truncated.recurrenceRule?.count == nil)
        #expect(truncated.start == Self.fixedNow)
        #expect(truncated.summary == "Standup")
        #expect(newCollection == "c1")
        #expect(newSeries.summary == "New time")
        #expect(newSeries.start == draft.start)
        #expect(newSeries.uid == nil)
        #expect(newSeries.providerItemKey == "draft")
    }

    @Test("delete removes a non-recurring event outright")
    func deleteSeries() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()

        try await model.delete(Self.event(collectionID: "c1"))

        guard case .delete(_, let collectionID) = writer.calls.first
        else {
            Issue.record("expected a single delete call")
            return
        }
        #expect(collectionID == "c1")
        #expect(writer.calls.count == 1)
    }

    @Test("future delete truncates the master instead of removing it")
    func deleteFuture() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        let master = Self.series(start: Self.fixedNow, rule: "FREQ=DAILY")

        try await model.delete(
            master,
            occurrence: Self.occurrence(2, of: master),
            scope: .future
        )

        guard case .update(let truncated, _) = writer.calls.first
        else {
            Issue.record("expected a truncating update call")
            return
        }
        #expect(Self.starts(of: truncated) == [0, 1].map { Self.day($0) })
        #expect(writer.calls.count == 1)
    }

    @Test("future delete at the first occurrence deletes the series", arguments: [false, true])
    func deleteFutureFromFirst(earlierSlotExcluded: Bool) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        // Deleting the first occurrence on its own leaves only an EXDATE
        // before the second, so nothing survives from there either.
        let master = Self.series(
            start: Self.fixedNow,
            rule: "FREQ=DAILY;COUNT=5",
            excluding: earlierSlotExcluded ? [0] : []
        )
        let first = try #require(Self.project(master).first)

        try await model.delete(master, occurrence: first, scope: .future)

        #expect(first.start == Self.day(earlierSlotExcluded ? 1 : 0))
        #expect(writer.calls == [.delete(master, "c1")])
    }

    @Test("splitting a counted series keeps its total", arguments: [
        (split: 2, excluded: [Int](), kept: [0, 1], added: [2, 3, 4]),
        // An EXDATE slot still uses one of the five repeats.
        (split: 2, excluded: [1], kept: [0], added: [2, 3, 4]),
        (split: 4, excluded: [], kept: [0, 1, 2, 3], added: [4]),
    ])
    func splitCountedSeries(split: Int, excluded: [Int], kept: [Int], added: [Int]) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        let master = Self.series(
            start: Self.fixedNow,
            rule: "FREQ=DAILY;COUNT=5",
            excluding: excluded
        )
        var draft = try CalendarEventDraft(occurrence: Self.occurrence(split, of: master))
        draft.summary = "Renamed"

        _ = try await model.save(draft, scope: .future)

        try #require(writer.calls.count == 2)
        guard case .create(let newSeries, _) = writer.calls[0],
              case .update(let truncated, _) = writer.calls[1]
        else {
            Issue.record("expected create(series) then update(master)")
            return
        }
        #expect(Self.starts(of: truncated) == kept.map { Self.day($0) })
        #expect(Self.starts(of: newSeries) == added.map { Self.day($0) })
    }

    @Test("a repeat count changed in the editor applies to the new series as entered")
    func splitWithEditedCount() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        let master = Self.series(start: Self.fixedNow, rule: "FREQ=DAILY;COUNT=5")
        var draft = try CalendarEventDraft(occurrence: Self.occurrence(2, of: master))
        draft.repeatCount = 8

        _ = try await model.save(draft, scope: .future)

        guard case .create(let newSeries, _) = writer.calls.first else {
            Issue.record("expected the new series first")
            return
        }
        #expect(newSeries.recurrenceRule?.count == 8)
    }

    @Test("splitting after only excluded slots removes the empty original")
    func splitWithNothingBefore() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        let master = Self.series(
            start: Self.fixedNow,
            rule: "FREQ=DAILY;COUNT=5",
            excluding: [0]
        )
        let draft = try CalendarEventDraft(occurrence: Self.occurrence(1, of: master))

        let created = try await model.save(draft, scope: .future)

        #expect(created.recurrenceRule?.count == 4)
        #expect(writer.calls == [.create(created, "c1"), .delete(master, "c1")])
    }

    /// The day before each split has 25 hours, first in the US and then in
    /// Europe. Local arithmetic on a UTC-midnight date lands a day early.
    @Test("all-day series keep the day before the split across a clock change", arguments: [
        "2026-10-31T00:00:00Z",
        "2026-10-24T00:00:00Z",
    ])
    func splitAllDaySeries(start: String) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        let firstDay = try Date(start, strategy: .iso8601)
        let master = Self.series(start: firstDay, rule: "FREQ=DAILY;COUNT=5", isAllDay: true)
        let third = try Self.occurrence(2, of: master)

        _ = try await model.save(CalendarEventDraft(occurrence: third), scope: .future)
        try await model.delete(master, occurrence: third, scope: .future)

        try #require(writer.calls.count == 3)
        guard case .create(let newSeries, _) = writer.calls[0],
              case .update(let split, _) = writer.calls[1],
              case .update(let truncated, _) = writer.calls[2]
        else {
            Issue.record("expected create, update, then a truncating update")
            return
        }
        #expect(Self.starts(of: newSeries) == [2, 3, 4].map { Self.day($0, from: firstDay) })
        #expect(Self.starts(of: split) == [0, 1].map { Self.day($0, from: firstDay) })
        #expect(Self.starts(of: truncated) == [0, 1].map { Self.day($0, from: firstDay) })
    }

    // MARK: - Single dates that a save undoes

    @Test("a save can tell first whether it undoes single dates, for the series as it will be", arguments: [
        (2, .series, nil), (2, .future, 2), (0, .future, nil)
    ] as [(slot: Int, scope: CalendarRecurringEditScope, split: Int?)], [false, true])
    func asksAboutSingleDates(edit: (slot: Int, scope: CalendarRecurringEditScope, split: Int?), undoes: Bool) async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")], collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()
        writer.undoesDates = undoes
        let series = Self.series(start: Self.fixedNow, rule: "FREQ=DAILY")
        var draft = try CalendarEventDraft(occurrence: Self.occurrence(edit.slot, of: series))
        draft.start += 1800
        draft.end += 3600

        #expect(await model.undoesSingleDates(saving: draft, scope: edit.scope) == undoes)
        let check = try #require(writer.checks.first)
        #expect(writer.checks.count == 1)
        #expect(check.series.id == PIMEvent.makeID(
            collectionID: "c1", providerItemKey: series.providerItemKey, recurrenceID: nil
        ))
        #expect(check.series.start == Self.fixedNow + 1800)
        #expect(check.series.end == Self.fixedNow + 5400)
        #expect(check.split == edit.split.map { Self.day($0) })
        #expect(writer.calls.isEmpty)
        #expect(!model.isSaving)
    }

    @Test("a save that changes one date, or refuses to lose any, asks nothing about single dates")
    func asksNothingAboutSingleDates() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1"), Self.source(id: "s2")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")], "s2": [Self.collection(id: "c2", sourceID: "s2")],
            ]
        )
        await model.load()
        writer.undoesDates = true
        let series = Self.series(start: Self.fixedNow, rule: "FREQ=DAILY")
        var draft = try CalendarEventDraft(occurrence: Self.occurrence(2, of: series))
        draft.start += 1800
        for scope in [nil, CalendarRecurringEditScope.thisOccurrence] {
            #expect(await !model.undoesSingleDates(saving: draft, scope: scope))
        }
        // Another account gets the series with all its dates or not at all. A new series starts without them there too.
        draft.targetCollectionID = "c2"
        #expect(await !model.undoesSingleDates(saving: draft, scope: .series))
        #expect(writer.checks.isEmpty)
        #expect(await model.undoesSingleDates(saving: draft, scope: .future))
    }

    #if os(macOS)
    /// Presses the real buttons, whose waits need the main actor. GitHub therefore runs this suite after the parallel
    /// tests, see `main_actor_suites` in build.yml.
    @Suite("Calendar event editor dialogs")
    @MainActor
    struct EditorDialogTests {
        private typealias Fixture = CalendarEditingModelTests

        /// Shows the editor in a sheet, as the calendar does.
        private struct EditorHost: View {
            let model: CalendarEditingModel
            let occurrence: PIMEventOccurrence
            @State private var isEditing = true

            var body: some View {
                Color.clear.frame(width: 600, height: 700).sheet(isPresented: $isEditing) {
                    CalendarEventEditorView(editing: model, occurrence: occurrence)
                }
            }
        }

        @Test("the editor asks before a save that undoes single dates", .timeLimit(.minutes(1)))
        func asksAboutSingleDates() async throws {
            let (model, writer) = try await Fixture().makeModel(
                sources: [Fixture.source(id: "s1")],
                collections: ["s1": [Fixture.collection(id: "c1", sourceID: "s1")]]
            )
            await model.load()
            writer.undoesDates = true
            let occurrence = try Fixture.occurrence(2, of: Fixture.series(start: Fixture.fixedNow, rule: "FREQ=DAILY"))
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: EditorHost(model: model, occurrence: occurrence)
            ))
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(CGPoint(x: -4000, y: 0))
            window.orderBack(nil)
            defer { window.close() }

            let warning = String(localized: "Changes to Single Dates Can Be Lost", bundle: .module)
            let editor = try await sheet(on: window, showing: "Standup")
            for answer in ["Cancel", "Save Anyway"] as [String.LocalizationValue] {
                #expect(writer.calls.isEmpty)
                try await press(String(localized: "Save", bundle: .module), in: editor)
                let scope = CalendarRecurringEditScope.series.title
                try await press(scope, in: sheet(on: editor, showing: scope))
                try await press(String(localized: answer, bundle: .module), in: sheet(on: editor, showing: warning))
                try await waitForNoSheet(on: editor)
            }
            try await waitForNoSheet(on: window)
            #expect(writer.checks.count == 2)
            #expect(writer.calls.count == 1)
        }

        private func sheet(on window: NSWindow, showing text: String) async throws -> NSWindow {
            for _ in 0 ..< 200 {
                if let sheet = window.attachedSheet, MailHostedControl.find(in: sheet.contentView, containing: text) != nil {
                    return sheet
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            return try #require(nil as NSWindow?, "No sheet shows “\(text)”")
        }

        private func press(_ label: String, in sheet: NSWindow) async throws {
            // AppKit can return false as a sheet closes.
            _ = try await MailHostedControl.element(in: sheet, containing: label, role: .button).press()
        }

        private func waitForNoSheet(on window: NSWindow) async throws {
            for _ in 0 ..< 200 where window.attachedSheet != nil {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(window.attachedSheet == nil)
        }
    }
    #endif

    // MARK: - Series fixtures

    private static func day(_ offset: Int, from start: Date = fixedNow) -> Date {
        start.addingTimeInterval(TimeInterval(offset) * 86400)
    }

    /// A synced daily series carrying the lossless metadata a provider sends.
    private static func series(
        start: Date,
        rule: String,
        excluding excluded: [Int] = [],
        isAllDay: Bool = false
    ) -> PIMEvent {
        let basis: PIMRecurrenceDescriptor.StartBasis = isAllDay ? .dateOnly : .utc
        return PIMEvent(
            id: "series",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "https://dav.example.com/calendars/work/series.ics",
            providerVersion: "\"etag-1\"",
            uid: "series@example.com",
            summary: "Standup",
            start: start,
            end: start.addingTimeInterval(isAllDay ? 86400 : 1800),
            isAllDay: isAllDay,
            recurrenceRule: ICSParser.parseRecurrenceRule(rule),
            syncedAt: fixedNow,
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: [rule],
                hasExDate: !excluded.isEmpty,
                exdates: excluded.map {
                    PIMEventICSWriter.exdateDescriptorBody(for: day($0, from: start), basis: basis)
                },
                startBasis: basis
            )
        )
    }

    /// Projects the series as stored after the write service rebuilds its RRULE.
    private static func project(_ event: PIMEvent) -> [PIMEventOccurrence] {
        var stored = event
        if let rule = event.recurrenceRule {
            stored.recurrenceDescriptor?.rrules = [
                PIMEventICSWriter.rruleValue(for: rule, isAllDay: event.isAllDay),
            ]
        }
        return PIMOccurrenceProjector.project(
            [stored],
            in: DateInterval(start: day(-10, from: event.start ?? fixedNow), duration: 60 * 86400)
        ).occurrences
    }

    private static func starts(of event: PIMEvent) -> [Date] {
        project(event).compactMap(\.start)
    }

    /// The projected row for one daily slot, as the calendar presents it.
    private static func occurrence(_ slot: Int, of event: PIMEvent) throws -> PIMEventOccurrence {
        try #require(project(event).first { $0.start == day(slot, from: event.start ?? fixedNow) })
    }

    @Test("Moving one occurrence requires its original calendar to remain writable")
    func occurrenceMoveRequiresWritableOrigin() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1"), Self.source(id: "s2")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1", isReadOnly: true)],
                "s2": [Self.collection(id: "c2", sourceID: "s2")],
            ]
        )
        await model.load()
        for collectionID in ["c1", "missing"] {
            let master = Self.event(collectionID: collectionID, recurrenceRule: Self.dailyRule())
            var draft = CalendarEventDraft(event: master)
            draft.targetCollectionID = "c2"
            await #expect(throws: PIMEventWriteService.WriteError.notWritable) {
                try await model.save(draft, scope: .thisOccurrence)
            }
        }
        #expect(writer.calls.isEmpty)
    }

    @Test("An event cannot be edited or deleted through a different source")
    func mutationsRequireOriginalSource() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s2")],
            collections: ["s2": [Self.collection(id: "c1", sourceID: "s2")]]
        )
        await model.load()
        let event = Self.event(sourceID: "s1", collectionID: "c1")
        #expect(!model.canEdit(event))
        await #expect(throws: PIMEventWriteService.WriteError.notWritable) {
            try await model.save(CalendarEventDraft(event: event))
        }
        await #expect(throws: PIMEventWriteService.WriteError.notWritable) {
            try await model.delete(event)
        }
        #expect(writer.calls.isEmpty)
    }

    @Test("An explicit occurrence move creates a standalone event before deleting the original occurrence")
    func occurrenceMoveUsesBothWritableSources() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1"), Self.source(id: "s2", provider: .google)],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
                "s2": [Self.collection(id: "c2", sourceID: "s2")],
            ]
        )
        await model.load()
        let master = Self.event(recurrenceRule: Self.dailyRule())
        var draft = CalendarEventDraft(event: master)
        draft.targetCollectionID = "c2"
        let created = try await model.save(draft, scope: .thisOccurrence)
        #expect(created.sourceID == "s2")
        #expect(created.recurrenceRule == nil)
        #expect(created.providerItemKey == "draft")
        #expect(writer.calls == [
            .create(created, "c2"),
            .deleteOccurrence(Self.fixedNow, master, "c1"),
        ])
    }

    // MARK: - Errors

    @Test("save without a writable target surfaces notWritable")
    func saveRequiresTarget() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "c1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = CalendarEventDraft(start: Self.fixedNow)
        draft.summary = "Nowhere"
        draft.targetCollectionID = "missing"

        await #expect(
            throws: PIMEventWriteService.WriteError.notWritable
        ) {
            try await model.save(draft)
        }
        #expect(writer.calls.isEmpty)
        #expect(model.lastError != nil)
    }

    @Test("a model without a write service cannot author")
    func noWriteService() async throws {
        let sourceStore = SourceStore()
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let model = CalendarEditingModel(
            writeService: nil,
            coordinator: coordinator,
            collectionService: nil,
            now: { Self.fixedNow }
        )

        #expect(!model.canAuthor)
        await model.load()
        #expect(model.targets.isEmpty)
    }

    // MARK: - Single-occurrence recurring edits & deletes

    @Test("availableScopes offers single occurrence, future, and series for masters and single occurrence only for exceptions")
    func recurringAvailableScopes() async throws {
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        let master = Self.event(collectionID: "c1", recurrenceRule: Self.dailyRule())
        var exception = Self.event(id: "exc", collectionID: "c1")
        exception.recurrenceID = Self.fixedNow.addingTimeInterval(86400)

        #expect(model.availableScopes(for: master) == [.thisOccurrence, .future, .series])
        #expect(model.availableScopes(for: exception) == [.thisOccurrence])
        #expect(model.availableScopes(for: Self.event(collectionID: "c1")).isEmpty)
        #expect(!CalendarRecurringEditScope.thisOccurrence.title.isEmpty)
    }

    @Test("save with thisOccurrence dispatches updateOccurrence preserving original occurrence start")
    func saveThisOccurrenceScope() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()

        let master = Self.event(collectionID: "c1", recurrenceRule: Self.dailyRule())
        let thirdStart = Self.fixedNow.addingTimeInterval(2 * 86400)
        let third = PIMEventOccurrence(
            id: "\(master.id)|occ|\(Int(thirdStart.timeIntervalSince1970))",
            event: master,
            originalStart: thirdStart,
            start: thirdStart,
            end: thirdStart.addingTimeInterval(1800),
            occurrenceIndex: 2
        )

        var draft = CalendarEventDraft(occurrence: third)
        draft.summary = "One-off Standup"
        draft.start = thirdStart.addingTimeInterval(7200)
        draft.end = draft.start.addingTimeInterval(1800)

        _ = try await model.save(draft, scope: .thisOccurrence)

        guard case .updateOccurrence(let exception, let originalStart, let passedMaster, let colID) = writer.calls.first
        else {
            Issue.record("expected updateOccurrence call")
            return
        }
        #expect(writer.calls.count == 1)
        #expect(colID == "c1")
        #expect(originalStart == thirdStart)
        #expect(passedMaster.id == master.id)
        #expect(exception.summary == "One-off Standup")
        #expect(exception.start == thirdStart.addingTimeInterval(7200))
        #expect(exception.recurrenceRule == nil)
        #expect(exception.recurrenceID == thirdStart)
    }

    @Test("save with series scope from a later occurrence preserves the master start date and applies time delta")
    func saveSeriesScopeFromLaterOccurrence() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()

        let master = Self.event(collectionID: "c1", recurrenceRule: Self.dailyRule())
        let thirdStart = Self.fixedNow.addingTimeInterval(2 * 86400)
        let third = PIMEventOccurrence(
            id: "\(master.id)|occ|\(Int(thirdStart.timeIntervalSince1970))",
            event: master,
            originalStart: thirdStart,
            start: thirdStart,
            end: thirdStart.addingTimeInterval(1800),
            occurrenceIndex: 2
        )

        var draft = CalendarEventDraft(occurrence: third)
        draft.summary = "Renamed Series"
        draft.start = thirdStart.addingTimeInterval(1800) // shifted +30m
        draft.end = draft.start.addingTimeInterval(3600) // duration 1h

        _ = try await model.save(draft, scope: .series)

        guard case .update(let updated, _) = writer.calls.first else {
            Issue.record("expected update call for whole series")
            return
        }
        #expect(updated.summary == "Renamed Series")
        #expect(updated.start == Self.fixedNow.addingTimeInterval(1800))
        #expect(updated.end == Self.fixedNow.addingTimeInterval(5400))
    }

    @Test("delete with thisOccurrence dispatches deleteOccurrence using the selected occurrence boundary")
    func deleteThisOccurrenceScope() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "c1", sourceID: "s1")]]
        )
        await model.load()

        let master = Self.event(collectionID: "c1", recurrenceRule: Self.dailyRule())
        let secondStart = Self.fixedNow.addingTimeInterval(86400)
        let second = PIMEventOccurrence(
            id: "\(master.id)|occ|\(Int(secondStart.timeIntervalSince1970))",
            event: master,
            originalStart: secondStart,
            start: secondStart,
            end: secondStart.addingTimeInterval(1800),
            occurrenceIndex: 1
        )

        try await model.delete(master, occurrence: second, scope: .thisOccurrence)

        guard case .deleteOccurrence(let originalStart, let passedMaster, let colID) = writer.calls.first
        else {
            Issue.record("expected deleteOccurrence call")
            return
        }
        #expect(writer.calls.count == 1)
        #expect(colID == "c1")
        #expect(originalStart == secondStart)
        #expect(passedMaster.id == master.id)
    }

    // MARK: - Offline write queue state

    @Test("offline queue counts, pending item badges, and conflict retry/discard surface through CalendarEditingModel")
    func offlineQueueStateSurfacing() async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let writer = RecordingWriter()
        writer.offlineWriteQueue = queue
        let col = Self.collection(id: "c1", sourceID: "s1")
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [col]],
            writer: writer
        )

        let pendingOp = PIMOfflineWriteOperation(
            sourceID: "s1",
            payload: .createEvent(
                event: Self.event(id: "offline-ev", sourceID: "s1", collectionID: "c1"),
                collection: col
            ),
            localItemID: "offline-ev",
            itemTitle: "Offline Standup",
            createdAt: Self.fixedNow
        )
        let conflictOp = PIMOfflineWriteOperation(
            sourceID: "s1",
            payload: .updateEvent(
                event: Self.event(id: "conflicted-ev", sourceID: "s1", collectionID: "c1"),
                collection: col
            ),
            localItemID: "conflicted-ev",
            itemTitle: "Conflicted Event",
            createdAt: Self.fixedNow
        )
        try await queue.enqueue(pendingOp)
        try await queue.recordConflict(
            PIMOfflineWriteConflict(
                operation: conflictOp,
                reason: .preconditionFailed,
                message: "Changed on server",
                detectedAt: Self.fixedNow
            )
        )

        await model.load()

        #expect(model.pendingWriteCount == 1)
        #expect(model.hasPendingWrites)
        #expect(model.isPendingSync("offline-ev"))
        #expect(!model.isPendingSync("other-ev"))
        #expect(model.conflicts.count == 1)
        #expect(model.hasConflicts)

        await model.discardConflict(model.conflicts[0], restoringWith: nil)
        #expect(model.conflicts.isEmpty)
        #expect(!model.hasConflicts)
    }
}
