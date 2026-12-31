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

/// Syncing every source at once in Calendar, Contacts and Tasks, and how often that reads the cache.
@Suite("PIM browsing sync")
@MainActor
struct PIMBrowsingSyncTests {
    // MARK: - Doubles

    /// Holds one item per source, and counts the reads of whole sources.
    private actor ItemStore: PIMEventStore, PIMTaskStore, PIMContactStore {
        private(set) var sourceReads = 0
        private var title = "Old"
        private var holdsNextRead = false
        private var heldRead: CheckedContinuation<Void, Never>?

        var isHoldingRead: Bool { heldRead != nil }

        func setTitle(_ title: String) { self.title = title }
        func holdNextRead() { holdsNextRead = true }
        func releaseRead() { heldRead?.resume() }

        /// The title when the read began, like a slow read of a file that changes meanwhile.
        private func read() async -> String {
            sourceReads += 1
            let title = title
            if holdsNextRead {
                holdsNextRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            return title
        }

        func events(for sourceID: PIMSource.ID) async throws -> [PIMEvent] {
            await [PIMEvent(
                id: "\(sourceID)-item", sourceID: sourceID, collectionID: "c", providerItemKey: "1", summary: read(),
                start: Date(timeIntervalSince1970: 1_800_000_000)
            )]
        }

        func tasks(for sourceID: PIMSource.ID) async throws -> [PIMTask] {
            await [PIMTask(
                id: "\(sourceID)-item", sourceID: sourceID, collectionID: "c", providerItemKey: "1", title: read(),
                status: .needsAction
            )]
        }

        func contacts(for sourceID: PIMSource.ID) async throws -> [PIMContact] {
            await [PIMContact(id: "\(sourceID)-item", sourceID: sourceID, providerItemKey: "1", displayName: read())]
        }

        func events(for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws -> [PIMEvent] { [] }
        func tasks(for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws -> [PIMTask] { [] }
        func saveEvents(_: [PIMEvent], for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws {}
        func saveTasks(_: [PIMTask], for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws {}
        func saveContacts(_: [PIMContact], for _: PIMSource.ID) async throws {}
        func deleteEvents(for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws {}
        func deleteTasks(for _: PIMSource.ID, collectionID _: PIMCollection.ID) async throws {}
        func deleteContacts(for _: PIMSource.ID) async throws {}
    }

    /// Records how many syncs run at the same time.
    private actor Gauge {
        private(set) var started: [String] = []
        private(set) var peak = 0
        private var running = 0

        func begin(_ id: String) {
            started.append(id)
            running += 1
            peak = max(peak, running)
        }

        func end() { running -= 1 }
    }

    // MARK: - Fixtures

    private nonisolated static let sourceIDs = ["s1", "s2", "s3", "s4", "s5"]

    private struct Session {
        let store = ItemStore()
        let localData: FilePIMSourceLocalDataStore
        let coordinator: PIMSourceCoordinator
        let collections: JSONPIMCollectionStore
        let credentials = InMemoryCalDAVCredentialStore()

        init(kind: PIMSourceKind, root: URL) async throws {
            localData = FilePIMSourceLocalDataStore(rootURL: root)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            for (index, id) in sourceIDs.enumerated() {
                let created = Date(timeIntervalSince1970: TimeInterval(index))
                try await sources.save(PIMSource(
                    id: id, kind: kind, provider: kind == .contacts ? .cardDAV : .calDAV, displayName: id,
                    status: .ready, createdAt: created, updatedAt: created
                ))
            }
            coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: localData)
            collections = JSONPIMCollectionStore(localDataStore: localData)
        }

        var collectionService: PIMCollectionService {
            PIMCollectionService(coordinator: coordinator, store: collections, credentials: credentials)
        }

        @MainActor var calendar: CalendarBrowsingModel {
            CalendarBrowsingModel(
                coordinator: coordinator, collectionService: collectionService,
                eventSyncService: PIMEventSyncService(
                    coordinator: coordinator, collectionStore: collections, eventStore: store,
                    cursorStore: JSONPIMSyncCursorStore(localDataStore: localData), credentials: credentials
                ),
                now: { Date(timeIntervalSince1970: 1_800_000_000) }
            )
        }

        @MainActor var contacts: ContactsBrowsingModel {
            ContactsBrowsingModel(
                coordinator: coordinator, collectionService: collectionService,
                contactSyncService: PIMContactSyncService(
                    coordinator: coordinator, collectionStore: collections, contactStore: store,
                    cursorStore: JSONPIMContactSyncCursorStore(localDataStore: localData), credentials: credentials
                )
            )
        }

        @MainActor var tasks: TasksBrowsingModel {
            TasksBrowsingModel(
                coordinator: coordinator, collectionService: collectionService,
                taskSyncService: PIMTaskSyncService(
                    coordinator: coordinator, collectionStore: collections, taskStore: store,
                    cursorStore: JSONPIMSyncCursorStore(localDataStore: localData), credentials: credentials
                )
            )
        }
    }

    private static func withSession(_ kind: PIMSourceKind, _ body: (Session) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-pim-browsing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(Session(kind: kind, root: root))
    }

    // MARK: - Tests

    @Test("a pass syncs every source, a few at a time, and keeps each failure")
    func boundedPass() async {
        let ids = (0 ..< 10).map { "source-\($0)" }
        let gauge = Gauge()
        var finished: [String] = []
        let reasons = await PIMSyncPass.run(ids) { id in
            await gauge.begin(id)
            try? await Task.sleep(for: .milliseconds(10))
            await gauge.end()
            if id == "source-1" { throw PIMEventSyncServiceError.sourceNotReady }
            return id == "source-2" ? "Partial" : nil
        } finished: { finished.append($0) }

        #expect(await gauge.started.sorted() == ids)
        #expect(await gauge.peak <= PIMSyncPass.maximumConcurrentSources)
        #expect(await gauge.peak > 1)
        #expect(finished.sorted() == ids)
        #expect(reasons == [
            "source-1": PIMEventSyncServiceError.sourceNotReady.localizedDescription, "source-2": "Partial",
        ])
    }

    @Test("Sync All in Calendar reads each source once, and keeps the selection and an earlier source's failure")
    func calendarSyncAll() async throws {
        try await Self.withSession(.calendar) { session in
            let model = session.calendar
            // Its calendar list can't be read, so the sync stops before the source can save a reason.
            let broken = await session.collections.fileURL(for: "s2")
            try FileManager.default.createDirectory(
                at: broken.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("broken".utf8).write(to: broken)
            await model.load()
            #expect(await session.store.sourceReads == 5)
            model.selectedOccurrenceID = "s3-item"
            await session.store.setTitle("New")

            await model.syncAll()

            #expect(await session.store.sourceReads == 10)
            #expect(model.events.map(\.summary) == Array(repeating: "New", count: 5))
            #expect(model.selectedOccurrenceID == "s3-item")
            #expect(model.lastError?.contains("s2") == true)
            #expect(model.syncingSourceIDs.isEmpty)
        }
    }

    @Test("Sync All in Contacts reads each source once")
    func contactsSyncAll() async throws {
        try await Self.withSession(.contacts) { session in
            let model = session.contacts
            await model.load()
            model.selectedContactID = "s3-item"
            await session.store.setTitle("New")

            await model.syncAll()

            #expect(await session.store.sourceReads == 10)
            #expect(model.visibleContacts.map(\.displayName) == Array(repeating: "New", count: 5))
            model.searchText = "old"
            #expect(model.visibleContacts.isEmpty)
            model.searchText = " NEW "
            #expect(model.visibleContacts.count == 5)
            #expect(model.selectedContactID == "s3-item")
            #expect(model.lastError == nil)
            #expect(model.syncingSourceIDs.isEmpty)
        }
    }

    @Test("Sync All in Tasks reads each source once")
    func tasksSyncAll() async throws {
        try await Self.withSession(.tasks) { session in
            let model = session.tasks
            await model.load()
            model.selectedTaskID = "s3-item"
            await session.store.setTitle("New")

            await model.syncAll()

            #expect(await session.store.sourceReads == 10)
            #expect(model.visibleTasks.map(\.title) == Array(repeating: "New", count: 5))
            #expect(model.selectedTaskID == "s3-item")
            #expect(model.lastError == nil)
            #expect(model.syncingSourceIDs.isEmpty)
        }
    }

    @Test("a slow load does not put older items back")
    func slowLoadKeepsNewerItems() async throws {
        func overlap(_ store: ItemStore, _ load: @escaping @MainActor () async -> Void) async {
            await store.holdNextRead()
            let slow = Task { await load() }
            while await !store.isHoldingRead {
                await Task.yield()
            }
            await store.setTitle("New")
            await load()
            await store.releaseRead()
            await slow.value
        }
        try await Self.withSession(.calendar) { session in
            let model = session.calendar
            await overlap(session.store) { await model.load() }
            #expect(model.events.map(\.summary) == Array(repeating: "New", count: 5))
        }
        try await Self.withSession(.contacts) { session in
            let model = session.contacts
            await overlap(session.store) { await model.load() }
            #expect(model.visibleContacts.map(\.displayName) == Array(repeating: "New", count: 5))
        }
    }
}
