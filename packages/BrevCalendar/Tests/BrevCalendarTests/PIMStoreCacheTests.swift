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

/// Reuse of decoded records, and syncs that change nothing.
@Suite("PIM store caching")
struct PIMStoreCacheTests {
    // MARK: - Doubles

    /// Gives the same answer to every request. `whileWaiting` runs before each one.
    private struct Transport: PIMDAVTransport {
        let body: String
        var whileWaiting: @Sendable () async throws -> Void = {}

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            try await whileWaiting()
            return (
                Data(body.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 207, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    /// Counts the notifications posted by this test. Other tests run at the same time and post the same
    /// names, but observers without a queue run in the task that posts.
    private final class NotificationCounter: @unchecked Sendable {
        @TaskLocal static var current: NotificationCounter?

        private let lock = NSLock()
        private var count = 0

        var value: Int { lock.withLock { count } }

        func observing(_ name: Notification.Name, _ body: () async throws -> Void) async rethrows {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [self] _ in
                guard Self.current === self else { return }
                lock.withLock { count += 1 }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            try await Self.$current.withValue(self, operation: body)
        }
    }

    // MARK: - Fixtures

    private static let sourceID = "pim-test"

    private static func withLocalData(
        _ body: (FilePIMSourceLocalDataStore) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-pim-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(FilePIMSourceLocalDataStore(rootURL: root))
    }

    private static func collection(_ name: String, kind: PIMSourceKind) -> PIMCollection {
        let key = "https://dav.example.com/\(name)/"
        return PIMCollection(
            id: PIMCollection.makeID(sourceID: sourceID, providerKey: key), sourceID: sourceID, kind: kind,
            displayName: name, supportsSyncToken: true, providerKey: key
        )
    }

    private static func event(_ key: String, in collectionID: String, summary: String = "Event") -> PIMEvent {
        PIMEvent(
            id: PIMEvent.makeID(collectionID: collectionID, providerItemKey: key), sourceID: sourceID,
            collectionID: collectionID, providerItemKey: key, summary: summary
        )
    }

    private static func task(_ key: String, in collectionID: String, title: String = "Task") -> PIMTask {
        PIMTask(
            id: PIMTask.makeID(collectionID: collectionID, providerItemKey: key), sourceID: sourceID,
            collectionID: collectionID, providerItemKey: key, title: title, status: .needsAction
        )
    }

    private static func contact(_ key: String, in collectionID: String, name: String = "Person") -> PIMContact {
        PIMContact(
            id: PIMContact.makeID(sourceID: sourceID, providerItemKey: key), sourceID: sourceID,
            collectionID: collectionID, providerItemKey: key, displayName: name
        )
    }

    /// An answer that no item has changed since the last sync.
    private static let unchangedReport = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:"><d:sync-token>next</d:sync-token></d:multistatus>
    """

    /// A connected DAV source with a saved credential and these collections.
    private struct Session {
        let coordinator: PIMSourceCoordinator
        let collectionStore: JSONPIMCollectionStore
        let credentials = InMemoryCalDAVCredentialStore()

        init(
            kind: PIMSourceKind, collections: [PIMCollection], localData: FilePIMSourceLocalDataStore
        ) async throws {
            let sources = JSONPIMSourceStore(fileURL: localData.directory(for: "registry").appendingPathExtension("json"))
            try await sources.save(PIMSource(
                id: sourceID, kind: kind, provider: kind == .contacts ? .cardDAV : .calDAV, displayName: "Test",
                endpointURL: URL(string: "https://dav.example.com/"), credentialAccount: "dav", status: .ready
            ))
            try await credentials.setCredential(.bearer(token: "token"), for: "dav")
            coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: localData)
            collectionStore = JSONPIMCollectionStore(localDataStore: localData)
            try await collectionStore.saveCollections(collections, for: sourceID)
        }
    }

    private static func fileNumber(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    }

    // MARK: - Decoded records

    @Test("Records are decoded once, and again only when the file has changed")
    func decodesOncePerFileVersion() async throws {
        try await Self.withLocalData { localData in
            let url = localData.cacheDirectory(for: Self.sourceID).appendingPathComponent("numbers.json")
            var cache = PIMFileRecordCache<Int>()
            var decodes = 0
            func read() throws -> [Int] {
                try cache.records(at: url) { data in
                    decodes += 1
                    return try JSONDecoder().decode([Int].self, from: data)
                }
            }
            #expect(try read().isEmpty)

            try cache.write(JSONEncoder().encode([1]), of: [1], to: url)
            #expect(try read() == [1])
            #expect(decodes == 0)

            // Same size, written by someone else.
            try JSONEncoder().encode([2]).write(to: url, options: .atomic)
            #expect(try read() == [2])
            #expect(try read() == [2])
            #expect(decodes == 1)

            try Data("broken".utf8).write(to: url, options: .atomic)
            #expect(throws: DecodingError.self) { try read() }
            #expect(throws: DecodingError.self) { try read() }

            try FileManager.default.removeItem(at: url)
            #expect(try read().isEmpty)
        }
    }

    @Test("Stores notice another instance's changes, a removed source and an unreadable file")
    func storesFollowTheFiles() async throws {
        try await Self.withLocalData { localData in
            let id = Self.sourceID
            let events = JSONPIMEventStore(localDataStore: localData)
            let tasks = JSONPIMTaskStore(localDataStore: localData)
            let contacts = JSONPIMContactStore(localDataStore: localData)
            for list in ["a", "b"] {
                try await events.saveEvents([Self.event("1", in: list)], for: id, collectionID: list)
                try await tasks.saveTasks([Self.task("1", in: list)], for: id, collectionID: list)
            }
            try await contacts.saveContacts([Self.contact("1", in: "a")], for: id)
            #expect(try await events.events(for: id).count == 2)
            #expect(try await tasks.tasks(for: id).count == 2)
            #expect(try await contacts.contacts(for: id).count == 1)

            try await JSONPIMEventStore(localDataStore: localData)
                .saveEvents([Self.event("1", in: "a", summary: "Moved")], for: id, collectionID: "a")
            try await JSONPIMTaskStore(localDataStore: localData)
                .saveTasks([Self.task("1", in: "a", title: "Moved")], for: id, collectionID: "a")
            try await JSONPIMContactStore(localDataStore: localData)
                .saveContacts([Self.contact("1", in: "a", name: "Moved")], for: id)
            #expect(try await Set(events.events(for: id).map(\.summary)) == ["Moved", "Event"])
            #expect(try await events.events(for: id, collectionID: "a").map(\.summary) == ["Moved"])
            #expect(try await Set(tasks.tasks(for: id).map(\.title)) == ["Moved", "Task"])
            #expect(try await contacts.contacts(for: id).map(\.displayName) == ["Moved"])

            let broken = Data("broken".utf8)
            try await broken.write(to: events.fileURL(for: id, collectionID: "a"))
            try await broken.write(to: tasks.fileURL(for: id, collectionID: "a"))
            try await broken.write(to: contacts.fileURL(for: id))
            await #expect(throws: PIMEventStoreError.unreadableStore) { try await events.events(for: id) }
            await #expect(throws: PIMTaskStoreError.unreadableStore) { try await tasks.tasks(for: id) }
            await #expect(throws: PIMContactStoreError.unreadableStore) { try await contacts.contacts(for: id) }
            #expect(try await events.events(for: id, collectionID: "b").count == 1)

            try await localData.deleteCachedContent(for: id)
            #expect(try await events.events(for: id).isEmpty)
            #expect(try await events.events(for: id, collectionID: "b").isEmpty)
            #expect(try await tasks.tasks(for: id).isEmpty)
            #expect(try await contacts.contacts(for: id).isEmpty)
        }
    }

    // MARK: - Syncs without changes

    @Test("An unchanged contact sync moves the cursor without writing the contacts or notifying")
    func unchangedContactSync() async throws {
        try await Self.withLocalData { localData in
            let books = [Self.collection("one", kind: .contacts), Self.collection("two", kind: .contacts)]
            let session = try await Session(kind: .contacts, collections: books, localData: localData)
            let store = JSONPIMContactStore(localDataStore: localData)
            let cursors = JSONPIMContactSyncCursorStore(localDataStore: localData)
            let service = PIMContactSyncService(
                coordinator: session.coordinator, collectionStore: session.collectionStore, contactStore: store,
                cursorStore: cursors, credentials: session.credentials,
                davSync: PIMDAVContactSync(transport: Transport(body: Self.unchangedReport))
            )
            // The first sync leaves a file even though the address books are empty.
            _ = try await service.syncNow(sourceID: Self.sourceID)
            let url = await store.fileURL(for: Self.sourceID)
            #expect(FileManager.default.fileExists(atPath: url.path))

            let saved = books.map { Self.contact($0.id + "1.vcf", in: $0.id) }
            try await store.saveContacts(saved, for: Self.sourceID)
            for book in books {
                try await cursors.saveCursor(.init(scope: book.id, token: "old"), for: Self.sourceID)
            }
            let file = try Self.fileNumber(url)
            let notifications = NotificationCounter()
            try await notifications.observing(.pimContactsCacheDidChange) {
                let summary = try await service.syncNow(sourceID: Self.sourceID)
                #expect(summary.syncedScopes == 2)
            }
            #expect(notifications.value == 0)
            #expect(try Self.fileNumber(url) == file)
            #expect(try await store.contacts(for: Self.sourceID) == saved)
            for book in books {
                #expect(try await cursors.cursor(for: Self.sourceID, scope: book.id)?.token == "next")
            }
        }
    }

    @Test("An unchanged event sync writes nothing, and keeps an edit saved while it waited")
    func unchangedEventSync() async throws {
        try await Self.withLocalData { localData in
            let calendar = Self.collection("work", kind: .calendar)
            let session = try await Session(kind: .calendar, collections: [calendar], localData: localData)
            let store = JSONPIMEventStore(localDataStore: localData)
            let cursors = JSONPIMSyncCursorStore(localDataStore: localData)
            func service(_ transport: Transport) -> PIMEventSyncService {
                PIMEventSyncService(
                    coordinator: session.coordinator, collectionStore: session.collectionStore, eventStore: store,
                    cursorStore: cursors, credentials: session.credentials, davSync: PIMDAVEventSync(transport: transport)
                )
            }
            _ = try await service(Transport(body: Self.unchangedReport)).syncNow(sourceID: Self.sourceID)
            let url = await store.fileURL(for: Self.sourceID, collectionID: calendar.id)
            #expect(FileManager.default.fileExists(atPath: url.path))

            let keys = ["1", "2"].map { calendar.providerKey + $0 + ".ics" }
            let saved = keys.map { Self.event($0, in: calendar.id) }
            try await store.saveEvents(saved, for: Self.sourceID, collectionID: calendar.id)
            let file = try Self.fileNumber(url)
            let notifications = NotificationCounter()
            try await notifications.observing(.pimEventsCacheDidChange) {
                _ = try await service(Transport(body: Self.unchangedReport)).syncNow(sourceID: Self.sourceID)
            }
            #expect(notifications.value == 0)
            #expect(try Self.fileNumber(url) == file)

            // The server removes one event while the other is edited here.
            let removal = Self.unchangedReport.replacingOccurrences(of: "<d:sync-token>", with: """
            <d:response><d:href>\(keys[1])</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
            <d:sync-token>
            """)
            let edited = Self.event(keys[0], in: calendar.id, summary: "Edited")
            _ = try await service(Transport(body: removal) {
                try await store.saveEvents([edited, saved[1]], for: Self.sourceID, collectionID: calendar.id)
            }).syncNow(sourceID: Self.sourceID)
            #expect(try await store.events(for: Self.sourceID).map(\.summary) == ["Edited"])
        }
    }

    @Test("An unchanged task sync writes nothing, and keeps an edit saved while it waited")
    func unchangedTaskSync() async throws {
        try await Self.withLocalData { localData in
            let list = Self.collection("todo", kind: .tasks)
            let session = try await Session(kind: .tasks, collections: [list], localData: localData)
            let store = JSONPIMTaskStore(localDataStore: localData)
            let cursors = JSONPIMSyncCursorStore(localDataStore: localData)
            func service(_ transport: Transport) -> PIMTaskSyncService {
                PIMTaskSyncService(
                    coordinator: session.coordinator, collectionStore: session.collectionStore, taskStore: store,
                    cursorStore: cursors, credentials: session.credentials, davSync: PIMDAVTaskSync(transport: transport)
                )
            }
            _ = try await service(Transport(body: Self.unchangedReport)).syncNow(sourceID: Self.sourceID)
            let url = await store.fileURL(for: Self.sourceID, collectionID: list.id)
            #expect(FileManager.default.fileExists(atPath: url.path))

            let keys = ["1", "2"].map { list.providerKey + $0 + ".ics" }
            let saved = keys.map { Self.task($0, in: list.id) }
            try await store.saveTasks(saved, for: Self.sourceID, collectionID: list.id)
            let file = try Self.fileNumber(url)
            let notifications = NotificationCounter()
            try await notifications.observing(.pimTasksCacheDidChange) {
                _ = try await service(Transport(body: Self.unchangedReport)).syncNow(sourceID: Self.sourceID)
            }
            #expect(notifications.value == 0)
            #expect(try Self.fileNumber(url) == file)

            let removal = Self.unchangedReport.replacingOccurrences(of: "<d:sync-token>", with: """
            <d:response><d:href>\(keys[1])</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
            <d:sync-token>
            """)
            let edited = Self.task(keys[0], in: list.id, title: "Edited")
            _ = try await service(Transport(body: removal) {
                try await store.saveTasks([edited, saved[1]], for: Self.sourceID, collectionID: list.id)
            }).syncNow(sourceID: Self.sourceID)
            #expect(try await store.tasks(for: Self.sourceID).map(\.title) == ["Edited"])
        }
    }

    // MARK: - Changes during a sync

    @Test("A full sync keeps what was created, edited or deleted here while it waited, and what waits to be sent")
    func fullSyncKeepsLocalChanges() async throws {
        try await Self.withLocalData { localData in
            let calendar = Self.collection("work", kind: .calendar)
            let session = try await Session(kind: .calendar, collections: [calendar], localData: localData)
            let store = JSONPIMEventStore(localDataStore: localData)
            let pending = Self.event(
                PIMOfflineWriteOperation.makeOfflinePendingKey(operationID: UUID()), in: calendar.id, summary: "Waiting"
            )
            let gone = Self.event(calendar.providerKey + "gone.ics", in: calendar.id, summary: "Gone on the server")
            let created = Self.event(calendar.providerKey + "new.ics", in: calendar.id, summary: "New")
            try await store.saveEvents([pending, gone], for: Self.sourceID, collectionID: calendar.id)
            let service = PIMEventSyncService(
                coordinator: session.coordinator, collectionStore: session.collectionStore, eventStore: store,
                cursorStore: JSONPIMSyncCursorStore(localDataStore: localData), credentials: session.credentials,
                davSync: PIMDAVEventSync(transport: Transport(body: Self.unchangedReport) {
                    try await store.saveEvents([pending, gone, created], for: Self.sourceID, collectionID: calendar.id)
                })
            )
            #expect(try await service.syncNow(sourceID: Self.sourceID).failures.isEmpty)
            #expect(try await Set(store.events(for: Self.sourceID).map(\.summary)) == ["Waiting", "New"])
        }
    }

    @Test("The next sync asks again for an item that changed here and on the server at the same time")
    func conflictingAnswerKeepsTheCursor() async throws {
        try await Self.withLocalData { localData in
            let list = Self.collection("todo", kind: .tasks)
            let session = try await Session(kind: .tasks, collections: [list], localData: localData)
            let store = JSONPIMTaskStore(localDataStore: localData)
            let cursors = JSONPIMSyncCursorStore(localDataStore: localData)
            let key = list.providerKey + "1.ics"
            try await store.saveTasks([Self.task(key, in: list.id)], for: Self.sourceID, collectionID: list.id)
            try await cursors.saveCursor(.init(collectionID: list.id, token: "old"), for: Self.sourceID)
            let removal = Self.unchangedReport.replacingOccurrences(of: "<d:sync-token>", with: """
            <d:response><d:href>\(key)</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
            <d:sync-token>
            """)
            let edited = Self.task(key, in: list.id, title: "Edited")
            let service = PIMTaskSyncService(
                coordinator: session.coordinator, collectionStore: session.collectionStore, taskStore: store,
                cursorStore: cursors, credentials: session.credentials,
                davSync: PIMDAVTaskSync(transport: Transport(body: removal) {
                    try await store.saveTasks([edited], for: Self.sourceID, collectionID: list.id)
                })
            )
            _ = try await service.syncNow(sourceID: Self.sourceID)
            #expect(try await store.tasks(for: Self.sourceID).map(\.title) == ["Edited"])
            #expect(try await cursors.cursor(for: Self.sourceID, collectionID: list.id)?.token == "old")
            // Nothing changes here during the second sync, so the server decides.
            _ = try await service.syncNow(sourceID: Self.sourceID)
            #expect(try await store.tasks(for: Self.sourceID).isEmpty)
        }
    }

    @Test("A sync stores nothing for a source that is removed while it waits")
    func removedSourceStaysRemoved() async throws {
        try await Self.withLocalData { localData in
            let book = Self.collection("one", kind: .contacts)
            let session = try await Session(kind: .contacts, collections: [book], localData: localData)
            let store = JSONPIMContactStore(localDataStore: localData)
            let cursors = JSONPIMContactSyncCursorStore(localDataStore: localData)
            let service = PIMContactSyncService(
                coordinator: session.coordinator, collectionStore: session.collectionStore, contactStore: store,
                cursorStore: cursors, credentials: session.credentials,
                davSync: PIMDAVContactSync(transport: Transport(body: Self.unchangedReport) {
                    try await session.coordinator.removeSource(id: Self.sourceID, deleteCachedContent: true)
                })
            )
            _ = try await service.syncNow(sourceID: Self.sourceID)
            #expect(try await session.coordinator.allSources().isEmpty)
            #expect(await !FileManager.default.fileExists(atPath: store.fileURL(for: Self.sourceID).path))
            #expect(try await cursors.cursor(for: Self.sourceID, scope: book.id) == nil)
        }
    }

    @Test("A change that cannot be queued does not stay in the calendar", arguments: ["create", "update", "delete"])
    func unqueuedChangeIsNotShown(change: String) async throws {
        try await Self.withLocalData { localData in
            let calendar = Self.collection("work", kind: .calendar)
            let session = try await Session(kind: .calendar, collections: [calendar], localData: localData)
            let store = JSONPIMEventStore(localDataStore: localData)
            let saved = Self.event(calendar.providerKey + "1.ics", in: calendar.id, summary: "Saved")
            try await store.saveEvents([saved], for: Self.sourceID, collectionID: calendar.id)
            let source = try await session.coordinator.setWriteEnabled(true, for: Self.sourceID)
            let service = PIMEventWriteService(
                coordinator: session.coordinator, collectionStore: session.collectionStore, eventStore: store,
                credentials: session.credentials,
                davWriter: PIMDAVEventWriter(transport: { _ in throw URLError(.notConnectedToInternet) }),
                offlineQueue: PIMOfflineWriteQueue(
                    rootURL: localData.directory(for: "queue"),
                    willChangeFile: { _ in throw CocoaError(.fileWriteOutOfSpace) }
                )
            )
            await #expect(throws: (any Error).self) {
                switch change {
                case "create":
                    try await service.create(
                        Self.event("new", in: calendar.id, summary: "New"), in: calendar, source: source
                    )
                case "update":
                    var edited = saved
                    edited.summary = "Edited"
                    try await service.update(edited, in: calendar, source: source)
                default:
                    try await service.delete(saved, in: calendar, source: source)
                }
            }
            #expect(try await store.events(for: Self.sourceID) == [saved])
        }
    }

    @Test("Leaving or returning to a connected state notifies, and a busy observer gets one tick for several changes")
    func statusNotifications() async throws {
        try await Self.withLocalData { localData in
            let session = try await Session(kind: .contacts, collections: [], localData: localData)
            let notifications = NotificationCounter()
            var ticks = session.coordinator.changes().makeAsyncIterator()
            try await notifications.observing(.pimContactsCacheDidChange) {
                for status in [PIMSourceStatus.syncing, .failed, .ready] {
                    try await session.coordinator.markStatus(status, for: Self.sourceID)
                }
                #expect(notifications.value == 0)
                try await session.coordinator.disconnect(sourceID: Self.sourceID)
                #expect(notifications.value == 1)
                try await session.coordinator.markStatus(.ready, for: Self.sourceID)
                #expect(notifications.value == 2)
            }
            #expect(await ticks.next() != nil)
            let extra = Task { await ticks.next() }
            try await Task.sleep(for: .milliseconds(50))
            extra.cancel()
            #expect(await extra.value == nil)
        }
    }
}
