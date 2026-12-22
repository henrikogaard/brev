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

@Suite("PIMOfflineWriteQueue")
struct PIMOfflineWriteQueueTests {
    // MARK: - Doubles

    private final class ScriptedTransport: @unchecked Sendable {
        enum Step {
            case response(Int, headers: [String: String] = [:], body: String = "")
            case error(any Error)
            /// Answers a GET with what an earlier request stored there.
            case stored(byRequest: Int, etag: String)
        }

        private(set) var requests: [URLRequest] = []
        private var steps: [Step]

        init(steps: [Step]) { self.steps = steps }

        func append(_ step: Step) {
            steps.append(step)
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !steps.isEmpty else {
                throw URLError(.notConnectedToInternet)
            }
            switch steps.removeFirst() {
            case .response(let status, let headers, let body):
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: headers
                )!
                return (Data(body.utf8), response)
            case .error(let err):
                throw err
            case .stored(let index, let etag):
                #expect(request.httpMethod == "GET" && request.url == requests[index].url)
                return (requests[index].httpBody ?? Data(), HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": etag]
                )!)
            }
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
        private func key(_ s: PIMSource.ID, _ c: PIMCollection.ID) -> String { "\(s)|\(c)" }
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

    private actor InMemoryContactStore: PIMContactStore {
        var records: [PIMSource.ID: [PIMContact]] = [:]
        func contacts(for sourceID: PIMSource.ID) async throws -> [PIMContact] {
            records[sourceID] ?? []
        }

        func saveContacts(_ contacts: [PIMContact], for sourceID: PIMSource.ID) async throws {
            records[sourceID] = contacts
        }

        func deleteContacts(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    private actor InMemoryTaskStore: PIMTaskStore {
        var records: [String: [PIMTask]] = [:]
        private func key(_ s: PIMSource.ID, _ c: PIMCollection.ID) -> String { "\(s)|\(c)" }
        func tasks(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws -> [PIMTask] {
            records[key(sourceID, collectionID)] ?? []
        }

        func tasks(for sourceID: PIMSource.ID) async throws -> [PIMTask] {
            records.filter { $0.key.hasPrefix("\(sourceID)|") }.flatMap(\.value)
        }

        func saveTasks(_ tasks: [PIMTask], for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            records[key(sourceID, collectionID)] = tasks
        }

        func deleteTasks(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            records[key(sourceID, collectionID)] = nil
        }
    }

    // MARK: - Fixtures

    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private static func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-pim-offline-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func davSource(id: String, kind: PIMSourceKind) -> PIMSource {
        PIMSource(
            id: id,
            kind: kind,
            provider: kind == .contacts ? .cardDAV : .calDAV,
            displayName: id,
            endpointURL: URL(string: "https://dav.example.com/dav/"),
            credentialAccount: "pim-source-\(id)",
            enabledCapabilities: [.read, .write],
            status: .ready,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(source: PIMSource, key: String) -> PIMCollection {
        PIMCollection(
            id: PIMCollection.makeID(sourceID: source.id, providerKey: key),
            sourceID: source.id,
            kind: source.kind,
            displayName: "Main",
            isReadOnly: false,
            providerKey: key,
            updatedAt: fixedNow
        )
    }

    // MARK: - Error classification

    @Test("error classifier queues only offline/transport failures and rejects auth, 400, 412, and read-only errors")
    func errorClassification() {
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.transportFailed))
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMContactWriteService.WriteError.transportFailed))
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMTaskWriteService.WriteError.transportFailed))
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(URLError(.notConnectedToInternet)))
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(URLError(.networkConnectionLost)))
        #expect(PIMOfflineWriteErrorClassifier.shouldQueueOffline(URLError(.timedOut)))

        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.authenticationRequired))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.invalidResponse))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.conflict))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.notWritable))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMEventWriteService.WriteError.missingCredential))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMContactWriteService.WriteError.authenticationRequired))
        #expect(!PIMOfflineWriteErrorClassifier.shouldQueueOffline(PIMTaskWriteService.WriteError.invalidResponse))
    }

    // MARK: - Persistence & per-source isolation

    @Test("file-backed queue persists FIFO pending operations and conflicts across restarts and purges on source removal")
    func persistenceAndSourceRemovalPurge() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let localData = FilePIMSourceLocalDataStore(rootURL: root)
        let queue1 = PIMOfflineWriteQueue(localDataStore: localData, now: { Self.fixedNow })

        let srcA = Self.davSource(id: "src-a", kind: .calendar)
        let srcB = Self.davSource(id: "src-b", kind: .contacts)
        let colA = Self.collection(source: srcA, key: "https://dav.example.com/cal/a/")

        let op1 = PIMOfflineWriteOperation(
            sourceID: srcA.id,
            payload: .createEvent(
                event: PIMEvent(
                    id: "local-1",
                    sourceID: srcA.id,
                    collectionID: colA.id,
                    providerItemKey: "offline-pending-1",
                    summary: "First"
                ),
                collection: colA
            ),
            localItemID: "local-1",
            itemTitle: "First",
            createdAt: Self.fixedNow
        )
        let op2 = PIMOfflineWriteOperation(
            sourceID: srcA.id,
            payload: .createEvent(
                event: PIMEvent(
                    id: "local-2",
                    sourceID: srcA.id,
                    collectionID: colA.id,
                    providerItemKey: "offline-pending-2",
                    summary: "Second"
                ),
                collection: colA
            ),
            localItemID: "local-2",
            itemTitle: "Second",
            createdAt: Self.fixedNow.addingTimeInterval(10)
        )
        let opB = PIMOfflineWriteOperation(
            sourceID: srcB.id,
            payload: .createContact(
                contact: PIMContact(
                    id: "contact-1",
                    sourceID: srcB.id,
                    providerItemKey: "offline-pending-c1",
                    displayName: "Ada Lovelace"
                ),
                collection: nil
            ),
            localItemID: "contact-1",
            itemTitle: "Ada Lovelace",
            createdAt: Self.fixedNow.addingTimeInterval(20)
        )

        try await queue1.enqueue(op1)
        try await queue1.enqueue(op2)
        try await queue1.enqueue(opB)

        // Simulate app restart with a fresh queue instance at the same root.
        let queue2 = PIMOfflineWriteQueue(localDataStore: localData, now: { Self.fixedNow })
        let pendingA = try await queue2.pendingWrites(for: srcA.id)
        let pendingB = try await queue2.pendingWrites(for: srcB.id)
        #expect(pendingA.map(\.id) == [op1.id, op2.id])
        #expect(pendingB.map(\.id) == [opB.id])

        // Removing srcA via PIMSourceCoordinator purges srcA's queue while leaving srcB untouched.
        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(srcA)
        try await sourceStore.save(srcB)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: localData,
            offlineWriteQueue: queue2,
            now: { Self.fixedNow }
        )
        try await coordinator.removeSource(id: srcA.id, deleteCachedContent: false)

        #expect(try await queue2.pendingWrites(for: srcA.id).isEmpty)
        #expect(try await queue2.pendingWrites(for: srcB.id).map(\.id) == [opB.id])
        #expect(!FileManager.default.fileExists(atPath: localData.writeQueueDirectory(for: srcA.id).path))
    }

    @Test("identical event IDs in different calendars keep independent versions after replay and restart")
    func calendarScopedReplay() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = FilePIMSourceLocalDataStore(rootURL: root)
        let queue = PIMOfflineWriteQueue(localDataStore: data)
        let source = Self.davSource(id: "owner", kind: .calendar)
        let first = Self.collection(source: source, key: "work")
        let second = Self.collection(source: source, key: "personal")
        for book in [first, second] {
            let event = PIMEvent(
                id: PIMEvent.makeID(collectionID: book.id, providerItemKey: "same-id"),
                sourceID: source.id, collectionID: book.id, providerItemKey: "same-id",
                providerVersion: book == first ? "work-v1" : "personal-v1", summary: "Meeting"
            )
            try await queue.enqueue(PIMOfflineWriteOperation(
                sourceID: source.id, payload: .updateEvent(event: event, collection: book),
                localItemID: event.id, itemTitle: "Meeting"
            ))
        }
        let result = await queue.replayPendingWrites(for: source.id) { operation, context in
            guard case .updateEvent(let event, let book) = operation.payload else {
                return .deferred(errorMessage: "unexpected operation")
            }
            if book == first { return .succeeded(updatedVersion: "work-v2") }
            #expect(context.updatedVersion == nil)
            #expect(event.providerVersion == "personal-v1")
            return .deferred(errorMessage: "offline")
        }
        #expect(result.succeededCount == 1)
        #expect(result.deferredCount == 1)
        let restarted = PIMOfflineWriteQueue(localDataStore: data)
        let pending = try #require(await restarted.pendingWrites(for: source.id).first)
        guard case .updateEvent(let event, _) = pending.payload else {
            Issue.record("Expected the personal calendar edit")
            return
        }
        #expect(event.providerVersion == "personal-v1")
    }

    // MARK: - Optimistic cache + FIFO replay + re-keying + ETag chaining

    @Test("offline calendar creates queue only for independent events", arguments: [false, true])
    func calendarOfflineCreateAndEditReplay(replacement: Bool) async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let source = Self.davSource(id: "cal-1", kind: .calendar)
        let collection = Self.collection(source: source, key: "https://dav.example.com/cal/work/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-cal-1")
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        // Create fails offline; the subsequent edit of the offline-pending
        // placeholder queues directly without sending a fake href; then
        // reconnect replays create -> edit with chained href + ETag.
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(201, headers: ["ETag": "\"etag-1\""]),
            .stored(byRequest: 1, etag: "\"etag-1\""),
            .response(204, headers: ["ETag": "\"etag-2\""]),
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue,
            now: { Self.fixedNow }
        )

        // 1. Offline create lands optimistically in cache.
        let draft = PIMEvent(
            id: "draft",
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: "draft",
            summary: "Offline Draft",
            start: Self.fixedNow,
            end: Self.fixedNow.addingTimeInterval(1800)
        )
        if replacement {
            await #expect(throws: PIMEventWriteService.WriteError.transportFailed) {
                try await service.createConfirmed(draft, in: collection, source: source)
            }
            #expect(try await queue.pendingWriteCount(for: source.id) == 0)
            #expect(try await eventStore.events(for: source.id, collectionID: collection.id).isEmpty)
            #expect(transport.requests.count == 1)
            return
        }
        let createdOffline = try await service.create(draft, in: collection, source: source)
        #expect(createdOffline.providerItemKey.hasPrefix(PIMOfflineWriteOperation.offlinePendingKeyPrefix))
        #expect(try await eventStore.events(for: source.id, collectionID: collection.id).count == 1)
        #expect(try await queue.pendingWriteCount(for: source.id) == 1)

        // 2. Offline edit of the same pending event also lands optimistically.
        var editedDraft = createdOffline
        editedDraft.summary = "Offline Edited"
        let editedOffline = try await service.update(editedDraft, in: collection, source: source)
        #expect(editedOffline.summary == "Offline Edited")
        #expect(try await queue.pendingWriteCount(for: source.id) == 2)

        // 3. Reconnect replays FIFO: create gets server URL & etag-1, edit uses that URL + If-Match: etag-1!
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            eventWriteService: service
        )
        let summary = await replayer.replayAllPendingWrites()
        #expect(summary == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))
        #expect(try await queue.pendingWriteCount(for: source.id) == 0)

        let replayCreate = transport.requests[1]
        let replayUpdate = transport.requests[3]
        #expect(replayCreate.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(replayUpdate.url == replayCreate.url)
        #expect(replayUpdate.value(forHTTPHeaderField: "If-Match") == "\"etag-1\"")

        let finalEvents = try await eventStore.events(for: source.id, collectionID: collection.id)
        #expect(finalEvents.count == 1)
        #expect(finalEvents[0].summary == "Offline Edited")
        #expect(finalEvents[0].providerVersion == "\"etag-2\"")
    }

    @Test("non-retryable 403 auth and 400 validation errors are never queued offline")
    func nonRetryableErrorsAreNotQueued() async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let source = Self.davSource(id: "cal-err", kind: .calendar)
        let collection = Self.collection(source: source, key: "https://dav.example.com/cal/work/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-cal-err")
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        let transport = ScriptedTransport(steps: [
            .response(403),
            .response(400),
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue
        )
        let draft = PIMEvent(
            id: "draft",
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: "draft",
            summary: "Rejected"
        )

        await #expect(throws: PIMEventWriteService.WriteError.authenticationRequired) {
            try await service.create(draft, in: collection, source: source)
        }
        await #expect(throws: PIMEventWriteService.WriteError.invalidResponse) {
            try await service.create(draft, in: collection, source: source)
        }
        #expect(try await queue.pendingWriteCount(for: source.id) == 0)
        #expect(try await eventStore.events(for: source.id, collectionID: collection.id).isEmpty)
    }

    // MARK: - HTTP 412 conflict surfacing, retry & discard

    @Test("Retry refreshes the ETag only for the original CalDAV event", arguments: [false, true])
    func conflictSurfacingAndRetry(reusedURL: Bool) async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let source = Self.davSource(id: "cal-412", kind: .calendar)
        let collection = Self.collection(source: source, key: "https://dav.example.com/cal/work/")
        let href = "https://dav.example.com/cal/work/ev-1.ics"

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-cal-412")
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        var existing = PIMEvent(
            id: PIMEvent.makeID(collectionID: collection.id, providerItemKey: href),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: href,
            providerVersion: "\"etag-1\"",
            uid: "ev-1@brev",
            summary: "Original",
            start: Self.fixedNow,
            end: Self.fixedNow.addingTimeInterval(3600)
        )
        existing.rawPayload = PIMEventICSWriter.vcalendar(for: existing)
        try await eventStore.saveEvents([existing], for: source.id, collectionID: collection.id)

        let onServer = ScriptedTransport.Step.response(
            200, headers: ["ETag": "\"etag-9\""], body: existing.rawPayload ?? ""
        )
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)), // offline edit
            onServer,
            .response(412), // replay hits remote change
            onServer,
            .response(204, headers: ["ETag": "\"etag-10\""]), // retry with refreshed ETag
        ])
        let service = PIMEventWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue
        )
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            eventWriteService: service
        )

        var edited = existing
        edited.summary = "My Important Local Edit"
        _ = try await service.update(edited, in: collection, source: source)

        // First replay hits HTTP 412 -> moved into conflicts, edit preserved!
        let firstReplay = await replayer.replayPendingWrites(for: source.id)
        #expect(firstReplay == PIMOfflineWriteReplaySummary(succeededCount: 0, deferredCount: 0, conflictCount: 1))
        #expect(try await queue.pendingWriteCount(for: source.id) == 0)
        let conflicts = try await queue.conflicts(for: source.id)
        #expect(conflicts.count == 1)
        #expect(conflicts[0].reason == .preconditionFailed)
        #expect(conflicts[0].operation.itemTitle == "My Important Local Edit")

        // Simulate sync refreshing cached ETag to etag-9.
        var syncedRemote = existing
        if reusedURL { syncedRemote.uid = "replacement@brev" }
        syncedRemote.providerVersion = "\"etag-9\""
        try await eventStore.saveEvents([syncedRemote], for: source.id, collectionID: collection.id)

        let retrySummary = await replayer.retryConflict(id: conflicts[0].id, for: source.id)
        if reusedURL {
            #expect(retrySummary.conflictCount == 1)
            #expect(transport.requests.count == 3)
            let unresolved = try await queue.conflicts(for: source.id)
            #expect(unresolved.first?.operation.itemTitle == "My Important Local Edit")
            #expect(try await eventStore.events(for: source.id, collectionID: collection.id) == [syncedRemote])
            return
        }
        #expect(retrySummary == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 0, conflictCount: 0))
        #expect(try await queue.conflicts(for: source.id).isEmpty)
        #expect(transport.requests[2].value(forHTTPHeaderField: "If-Match") == "\"etag-1\"")
        #expect(transport.requests[4].value(forHTTPHeaderField: "If-Match") == "\"etag-9\"")
        let finalStored = try await eventStore.events(for: source.id, collectionID: collection.id)
        #expect(finalStored.first?.summary == "My Important Local Edit")
        #expect(finalStored.first?.providerVersion == "\"etag-10\"")
    }

    // MARK: - Contacts & Tasks offline queues

    @Test("Contacts and Tasks offline creates/updates/deletes apply optimistically and replay FIFO on reconnect")
    func contactsAndTasksOfflineReplay() async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let contactSource = Self.davSource(id: "card-1", kind: .contacts)
        let taskSource = Self.davSource(id: "task-1", kind: .tasks)
        let contactCol = Self.collection(source: contactSource, key: "https://dav.example.com/books/default/")
        let taskCol = Self.collection(source: taskSource, key: "https://dav.example.com/tasks/default/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(contactSource)
        try await sourceStore.save(taskSource)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-card-1")
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-task-1")
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([contactCol], for: contactSource.id)
        try await collectionStore.saveCollections([taskCol], for: taskSource.id)
        let contactStore = InMemoryContactStore()
        let taskStore = InMemoryTaskStore()

        let contactTransport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(201, headers: ["ETag": "\"c-etag-1\""]),
            .response(204),
        ])
        let taskTransport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(201, headers: ["ETag": "\"t-etag-1\""]),
            .response(204, headers: ["ETag": "\"t-etag-2\""]),
        ])

        let contactService = PIMContactWriteService(
            coordinator: coordinator,
            contactStore: contactStore,
            credentials: creds,
            davWriter: PIMDAVContactWriter(transport: { try await contactTransport.send($0) }),
            offlineQueue: queue,
            now: { Self.fixedNow }
        )
        let taskService = PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: creds,
            davWriter: PIMDAVTaskWriter(transport: { try await taskTransport.send($0) }),
            offlineQueue: queue,
            now: { Self.fixedNow }
        )

        // Contact: create offline, then delete offline.
        let offlineContact = try await contactService.create(
            PIMContact(
                id: "draft",
                sourceID: contactSource.id,
                collectionID: contactCol.id,
                providerItemKey: "draft",
                displayName: "Grace Hopper"
            ),
            in: contactCol,
            source: contactSource
        )
        #expect(try await contactStore.contacts(for: contactSource.id).count == 1)
        try await contactService.delete(offlineContact, source: contactSource)
        #expect(try await contactStore.contacts(for: contactSource.id).isEmpty)

        // Task: create offline, then complete offline.
        var offlineTask = try await taskService.create(
            PIMTask(
                id: "draft",
                sourceID: taskSource.id,
                collectionID: taskCol.id,
                providerItemKey: "draft",
                title: "Ship Wave 2"
            ),
            in: taskCol,
            source: taskSource
        )
        #expect(try await taskStore.tasks(for: taskSource.id, collectionID: taskCol.id).count == 1)
        offlineTask.status = .completed
        offlineTask.completedAt = Self.fixedNow
        _ = try await taskService.update(offlineTask, in: taskCol, source: taskSource)

        #expect(try await queue.totalPendingWriteCount() == 4)

        // Reconnect replays both sources cleanly in FIFO order!
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            contactWriteService: contactService,
            taskWriteService: taskService
        )
        let summary = await replayer.replayAllPendingWrites()
        #expect(summary == PIMOfflineWriteReplaySummary(succeededCount: 4, deferredCount: 0, conflictCount: 0))
        #expect(try await queue.totalPendingWriteCount() == 0)
        #expect(contactTransport.requests[2].httpMethod == "DELETE")
        #expect(contactTransport.requests[2].value(forHTTPHeaderField: "If-Match") == "\"c-etag-1\"")
        #expect(taskTransport.requests[2].httpMethod == "PUT")
        #expect(taskTransport.requests[2].value(forHTTPHeaderField: "If-Match") == "\"t-etag-1\"")
        let finalTasks = try await taskStore.tasks(for: taskSource.id, collectionID: taskCol.id)
        #expect(finalTasks.count == 1)
        #expect(finalTasks[0].status == .completed)
        #expect(finalTasks[0].providerVersion == "\"t-etag-2\"")
    }

    @Test("transient transport failure during replay pauses FIFO order and retries cleanly on next reconnect")
    func replayTransportFailurePreservesFIFO() async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let source = Self.davSource(id: "cal-retry", kind: .calendar)
        let collection = Self.collection(source: source, key: "https://dav.example.com/cal/work/")

        let op1 = PIMOfflineWriteOperation(
            sourceID: source.id,
            payload: .createEvent(
                event: PIMEvent(
                    id: "local-1",
                    sourceID: source.id,
                    collectionID: collection.id,
                    providerItemKey: "offline-pending-1",
                    summary: "First"
                ),
                collection: collection
            ),
            localItemID: "local-1",
            itemTitle: "First",
            createdAt: Self.fixedNow
        )
        let op2 = PIMOfflineWriteOperation(
            sourceID: source.id,
            payload: .createEvent(
                event: PIMEvent(
                    id: "local-2",
                    sourceID: source.id,
                    collectionID: collection.id,
                    providerItemKey: "offline-pending-2",
                    summary: "Second"
                ),
                collection: collection
            ),
            localItemID: "local-2",
            itemTitle: "Second",
            createdAt: Self.fixedNow.addingTimeInterval(5)
        )
        try await queue.enqueue(op1)
        try await queue.enqueue(op2)

        final class ExecutionLog: @unchecked Sendable {
            var attempted: [UUID] = []
        }
        let log = ExecutionLog()

        // Pass 1: op1 fails offline -> op2 must NOT run out of order!
        let pass1 = await queue.replayPendingWrites(for: source.id) { op, _ in
            log.attempted.append(op.id)
            return .deferred(errorMessage: "Offline")
        }
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 0, deferredCount: 1, conflictCount: 0))
        #expect(log.attempted == [op1.id])
        let stillPending = try await queue.pendingWrites(for: source.id)
        #expect(stillPending.map(\.id) == [op1.id, op2.id])
        #expect(stillPending[0].attemptCount == 1)
        #expect(stillPending[0].lastError == "Offline")

        // Pass 2: online -> op1 then op2 run in strict FIFO order.
        let pass2 = await queue.replayPendingWrites(for: source.id) { op, _ in
            log.attempted.append(op.id)
            return .succeeded()
        }
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))
        #expect(log.attempted == [op1.id, op1.id, op2.id])
        #expect(try await queue.pendingWrites(for: source.id).isEmpty)
    }

    @Test("chained server identity and ETag persist on disk when replay defers mid-queue and survive restart")
    func chainedIdentityPersistsAcrossDeferredReplayAndRestart() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = Self.davSource(id: "cal-chain", kind: .calendar)
        let collection = Self.collection(source: source, key: "https://dav.example.com/cal/work/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(.basic(username: "u", password: "p"), for: "pim-source-cal-chain")
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([collection], for: source.id)
        let eventStore = InMemoryEventStore()

        // Step 1: initial create fails offline.
        // Step 2: replay pass 1 create succeeds (201 + etag-1).
        // Step 3: replay pass 1 update defers offline -> pass 1 stops.
        // Steps 4-5: after restart, pass 2 reads the event and the update succeeds (204 + etag-2).
        // Step 6: pass 2 delete succeeds (204).
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(201, headers: ["ETag": "\"etag-1\""]),
            .error(URLError(.networkConnectionLost)),
            .stored(byRequest: 1, etag: "\"etag-1\""),
            .response(204, headers: ["ETag": "\"etag-2\""]),
            .response(204),
        ])

        let queue1 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator1 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue1
        )
        let service1 = PIMEventWriteService(
            coordinator: coordinator1,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue1,
            now: { Self.fixedNow }
        )

        // Queue offline create -> edit -> delete.
        let createdOffline = try await service1.create(
            PIMEvent(
                id: "draft",
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: "draft",
                summary: "Initial",
                start: Self.fixedNow,
                end: Self.fixedNow.addingTimeInterval(1800)
            ),
            in: collection,
            source: source
        )
        var editedOffline = createdOffline
        editedOffline.summary = "Updated"
        let updatedOffline = try await service1.update(editedOffline, in: collection, source: source)
        try await service1.delete(updatedOffline, in: collection, source: source)
        #expect(try await queue1.pendingWriteCount(for: source.id) == 3)

        // Pass 1: create succeeds, update defers offline.
        let replayer1 = PIMOfflineWriteReplayer(
            queue: queue1,
            coordinator: coordinator1,
            eventWriteService: service1
        )
        let pass1 = await replayer1.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        // Simulate full app restart with a brand new queue instance reading pending.json.
        let queue2 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let remaining = try await queue2.pendingWrites(for: source.id)
        #expect(remaining.count == 2)
        let serverHref = try #require(transport.requests[1].url?.absoluteString)
        #expect(remaining[0].payload.targetProviderItemKey == serverHref)
        #expect(remaining[1].payload.targetProviderItemKey == serverHref)
        #expect(!PIMOfflineWriteOperation.isOfflinePendingKey(remaining[0].payload.targetProviderItemKey ?? ""))

        let coordinator2 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue2
        )
        let service2 = PIMEventWriteService(
            coordinator: coordinator2,
            collectionStore: collectionStore,
            eventStore: eventStore,
            credentials: creds,
            davWriter: PIMDAVEventWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue2,
            now: { Self.fixedNow }
        )
        let replayer2 = PIMOfflineWriteReplayer(
            queue: queue2,
            coordinator: coordinator2,
            eventWriteService: service2
        )
        let pass2 = await replayer2.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))
        #expect(try await queue2.pendingWriteCount(for: source.id) == 0)

        let updateReq = transport.requests[4]
        let deleteReq = transport.requests[5]
        #expect(updateReq.httpMethod == "PUT")
        #expect(updateReq.url?.absoluteString == serverHref)
        #expect(updateReq.value(forHTTPHeaderField: "If-Match") == "\"etag-1\"")
        #expect(deleteReq.httpMethod == "DELETE")
        #expect(deleteReq.url?.absoluteString == serverHref)
        #expect(deleteReq.value(forHTTPHeaderField: "If-Match") == "\"etag-2\"")
        #expect(try await eventStore.events(for: source.id, collectionID: collection.id).isEmpty)
    }

    @Test(
        "offline Google task create followed by cross-list move deletes the server-assigned origin key and preserves canonical deadline clear on chained rename"
    )
    func googleOfflineTaskCreateAndCrossListMoveDeletesServerOrigin() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(
            utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0))
        )

        let source = PIMSource(
            id: "gtasks-1",
            kind: .tasks,
            provider: .google,
            linkedAccountID: "acct-google",
            displayName: "Google Tasks",
            enabledCapabilities: [.read, .write],
            status: .ready,
            createdAt: Self.fixedNow,
            updatedAt: Self.fixedNow
        )
        let inboxList = Self.collection(source: source, key: "list-inbox")
        let workList = Self.collection(source: source, key: "list-work")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([inboxList, workList], for: source.id)
        let taskStore = InMemoryTaskStore()

        // Step 1: initial create offline -> error.
        // Step 2: replay pass 1 create succeeds -> server ID "srv-origin-42" (keeps Dec 12 due).
        // Step 3: replay pass 1 cross-list move destination create defers offline.
        // Step 4: replay pass 2 destination create succeeds -> server ID "srv-dest-99" (omits due = canonical clear).
        // Step 5: replay pass 2 origin delete hits "srv-origin-42" -> 204.
        // Step 6: replay pass 2 destination update hits "srv-dest-99" -> 200 (must send "due": null).
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(
                200,
                body: #"{"id":"srv-origin-42","etag":"\"t-1\"","title":"Buy milk","status":"needsAction","due":"2026-12-12T00:00:00.000Z"}"#
            ),
            // A timed-out create would wait for the user instead (PIMLostResponseTests).
            .error(URLError(.notConnectedToInternet)),
            .response(
                200,
                body: #"{"id":"srv-dest-99","etag":"\"t-2\"","title":"Buy milk","status":"needsAction"}"#
            ),
            .response(204),
            .response(
                200,
                body: #"{"id":"srv-dest-99","etag":"\"t-3\"","title":"Buy oat milk","status":"needsAction"}"#
            ),
        ])

        let queue = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let service = PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            taskWriteService: service
        )

        // 1. Create offline in inboxList with a floating Dec 12 due date.
        let offlineCreated = try await service.create(
            PIMTask(
                id: "draft",
                sourceID: source.id,
                collectionID: inboxList.id,
                providerItemKey: "draft",
                title: "Buy milk",
                due: dec12MidnightUTC,
                dueIsDateOnly: true
            ),
            in: inboxList,
            source: source
        )
        // 2. Move offline to workList (queues without bogus network call).
        var movedOffline = try await service.move(
            offlineCreated,
            to: workList,
            in: inboxList,
            source: source
        )
        // 3. Edit moved task title offline in workList without modifying due.
        movedOffline.title = "Buy oat milk"
        _ = try await service.update(movedOffline, in: workList, source: source)
        #expect(try await queue.pendingWriteCount(for: source.id) == 3)

        // Pass 1: origin create succeeds -> cross-list move defers with persisted origin key "srv-origin-42".
        let pass1 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        // Pass 2: cross-list move creates in workList (omitting due) and deletes "srv-origin-42" from inboxList,
        // then updates "srv-dest-99" in workList without restoring the cleared deadline.
        let pass2 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))
        #expect(try await queue.pendingWriteCount(for: source.id) == 0)

        let deleteOriginReq = transport.requests[4]
        #expect(deleteOriginReq.httpMethod == "DELETE")
        #expect(deleteOriginReq.url?.path.hasSuffix("/lists/list-inbox/tasks/srv-origin-42") == true)

        let updateDestReq = transport.requests[5]
        #expect(updateDestReq.httpMethod == "PATCH")
        #expect(updateDestReq.url?.path.hasSuffix("/lists/list-work/tasks/srv-dest-99") == true)
        let patchBody = try #require(
            updateDestReq.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(patchBody["title"] as? String == "Buy oat milk")
        #expect(patchBody["due"] is NSNull)

        #expect(try await taskStore.tasks(for: source.id, collectionID: inboxList.id).isEmpty)
        let workTasks = try await taskStore.tasks(for: source.id, collectionID: workList.id)
        #expect(workTasks.count == 1)
        #expect(workTasks[0].providerItemKey == "srv-dest-99")
        #expect(workTasks[0].uid == "srv-dest-99")
        #expect(workTasks[0].title == "Buy oat milk")
        #expect(workTasks[0].due == nil)
        #expect(workTasks[0].dueIsDateOnly == false)
        #expect(workTasks[0].isDueDateOnly == false)
    }

    @Test(
        "deferred chained rename after cross-list move canonical deadline clear preserves null due across restart"
    )
    func googleOfflineCrossListMoveCanonicalClearSurvivesRestartBeforeRenameReplay() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(
            utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0))
        )

        let source = PIMSource(
            id: "gtasks-restart",
            kind: .tasks,
            provider: .google,
            linkedAccountID: "acct-google",
            displayName: "Google Tasks",
            enabledCapabilities: [.read, .write],
            status: .ready,
            createdAt: Self.fixedNow,
            updatedAt: Self.fixedNow
        )
        let inboxList = Self.collection(source: source, key: "list-inbox")
        let workList = Self.collection(source: source, key: "list-work")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([inboxList, workList], for: source.id)
        let taskStore = InMemoryTaskStore()

        let existing = PIMTask(
            id: PIMTask.makeID(collectionID: inboxList.id, providerItemKey: "srv-orig-1"),
            sourceID: source.id,
            collectionID: inboxList.id,
            providerItemKey: "srv-orig-1",
            providerVersion: "\"v1\"",
            uid: "srv-orig-1",
            title: "Buy milk",
            due: dec12MidnightUTC,
            dueIsDateOnly: true
        )
        try await taskStore.saveTasks([existing], for: source.id, collectionID: inboxList.id)

        // Step 1: initial cross-list move fails offline -> queues.
        // Step 2: replay pass 1 destination create succeeds -> "srv-dest-55" (omits due = canonical clear).
        // Step 3: replay pass 1 origin delete hits "srv-orig-1" -> 204.
        // Step 4: replay pass 1 chained rename defers offline -> queue persists chained key "srv-dest-55".
        // Step 5: after restart (fresh queue/service/replayer), pass 2 rename hits "srv-dest-55" -> must send "due": null.
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(
                200,
                body: #"{"id":"srv-dest-55","etag":"\"d-1\"","title":"Buy milk","status":"needsAction"}"#
            ),
            .response(204),
            .error(URLError(.timedOut)),
            .response(
                200,
                body: #"{"id":"srv-dest-55","etag":"\"d-2\"","title":"Buy soy milk","status":"needsAction"}"#
            ),
        ])

        let queue1 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator1 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue1
        )
        let service1 = PIMTaskWriteService(
            coordinator: coordinator1,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue1,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer1 = PIMOfflineWriteReplayer(
            queue: queue1,
            coordinator: coordinator1,
            taskWriteService: service1
        )

        var movedOffline = try await service1.move(
            existing,
            to: workList,
            in: inboxList,
            source: source
        )
        movedOffline.title = "Buy soy milk"
        _ = try await service1.update(movedOffline, in: workList, source: source)

        let pass1 = await replayer1.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        // Simulate app restart with a freshly loaded queue (context.rekeyedItemKey is nil;
        // only applyingChainedIdentity updated providerItemKey on disk).
        let queue2 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator2 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue2
        )
        let service2 = PIMTaskWriteService(
            coordinator: coordinator2,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue2,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer2 = PIMOfflineWriteReplayer(
            queue: queue2,
            coordinator: coordinator2,
            taskWriteService: service2
        )

        let pass2 = await replayer2.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 0, conflictCount: 0))
        #expect(try await queue2.pendingWriteCount(for: source.id) == 0)

        let finalPatchReq = try #require(transport.requests.last)
        #expect(finalPatchReq.httpMethod == "PATCH")
        #expect(finalPatchReq.url?.path.hasSuffix("/lists/list-work/tasks/srv-dest-55") == true)
        let patchBody = try #require(
            finalPatchReq.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(patchBody["title"] as? String == "Buy soy milk")
        #expect(patchBody["due"] is NSNull)

        let workTasks = try await taskStore.tasks(for: source.id, collectionID: workList.id)
        #expect(workTasks.count == 1)
        #expect(workTasks[0].providerItemKey == "srv-dest-55")
        #expect(workTasks[0].uid == "srv-dest-55")
        #expect(workTasks[0].due == nil)
        #expect(workTasks[0].isDueDateOnly == false)
    }

    @Test(
        "deferred rename after A->B canonical clear still sends null due and canonical UID when offline B->C evicts B from cache"
    )
    func googleOfflineCrossListMoveThenEvictingBToCPreservesClearedDueAndCanonicalUID() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(
            utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0))
        )

        let source = PIMSource(
            id: "gtasks-abc",
            kind: .tasks,
            provider: .google,
            linkedAccountID: "acct-google",
            displayName: "Google Tasks",
            enabledCapabilities: [.read, .write],
            status: .ready,
            createdAt: Self.fixedNow,
            updatedAt: Self.fixedNow
        )
        let listA = Self.collection(source: source, key: "list-a")
        let listB = Self.collection(source: source, key: "list-b")
        let listC = Self.collection(source: source, key: "list-c")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([listA, listB, listC], for: source.id)
        let taskStore = InMemoryTaskStore()

        let existing = PIMTask(
            id: PIMTask.makeID(collectionID: listA.id, providerItemKey: "srv-orig-a"),
            sourceID: source.id,
            collectionID: listA.id,
            providerItemKey: "srv-orig-a",
            providerVersion: "\"a-1\"",
            uid: "srv-orig-a",
            title: "Buy milk",
            due: dec12MidnightUTC,
            dueIsDateOnly: true
        )
        try await taskStore.saveTasks([existing], for: source.id, collectionID: listA.id)

        // Step 0: A->B fails offline -> queues.
        // Step 1: Pass 1 A->B creates "srv-dest-b" in list-b omitting `due` (canonical clear).
        // Step 2: Pass 1 A->B deletes "srv-orig-a" from list-a -> 204.
        // Step 3: Pass 1 deferred rename in list-b times out offline.
        // Step 4: Offline B->C fails offline -> queues and EVICTS list-b from cache.
        // Step 5: Pass 2 rename PATCH hits "srv-dest-b" in list-b -> must send "due": null.
        // Step 6: Pass 2 B->C creates "srv-dest-c" in list-c -> must not restore Dec 12 due.
        // Step 7: Pass 2 B->C deletes "srv-dest-b" from list-b -> 204.
        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(
                200,
                body: #"{"id":"srv-dest-b","etag":"\"b-1\"","title":"Buy milk","status":"needsAction"}"#
            ),
            .response(204),
            .error(URLError(.timedOut)),
            .error(URLError(.notConnectedToInternet)),
            .response(
                200,
                body: #"{"id":"srv-dest-b","etag":"\"b-2\"","title":"Buy oat milk","status":"needsAction"}"#
            ),
            .response(
                200,
                body: #"{"id":"srv-dest-c","etag":"\"c-1\"","title":"Buy oat milk","status":"needsAction"}"#
            ),
            .response(204),
        ])

        let queue1 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator1 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue1
        )
        let service1 = PIMTaskWriteService(
            coordinator: coordinator1,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue1,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer1 = PIMOfflineWriteReplayer(
            queue: queue1,
            coordinator: coordinator1,
            taskWriteService: service1
        )

        var movedB = try await service1.move(existing, to: listB, in: listA, source: source)
        movedB.title = "Buy oat milk"
        _ = try await service1.update(movedB, in: listB, source: source)

        // Pass 1: A->B succeeds with canonical clear; rename in B defers.
        let pass1 = await replayer1.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        // While offline, user moves the task from B -> C, evicting B from the local cache.
        let cachedInB = try #require(try await taskStore.tasks(for: source.id, collectionID: listB.id).first)
        _ = try await service1.move(cachedInB, to: listC, in: listB, source: source)
        #expect(try await taskStore.tasks(for: source.id, collectionID: listB.id).isEmpty)

        // Pass 2 after restart: B's cache is empty when the deferred rename runs.
        let queue2 = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator2 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue2
        )
        let service2 = PIMTaskWriteService(
            coordinator: coordinator2,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue2,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer2 = PIMOfflineWriteReplayer(
            queue: queue2,
            coordinator: coordinator2,
            taskWriteService: service2
        )

        let pass2 = await replayer2.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))
        #expect(try await queue2.pendingWriteCount(for: source.id) == 0)

        let renameReq = transport.requests[5]
        #expect(renameReq.httpMethod == "PATCH")
        #expect(renameReq.url?.path.hasSuffix("/lists/list-b/tasks/srv-dest-b") == true)
        let renameBody = try #require(
            renameReq.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(renameBody["title"] as? String == "Buy oat milk")
        #expect(renameBody["due"] is NSNull)

        let createCReq = transport.requests[6]
        #expect(createCReq.httpMethod == "POST")
        #expect(createCReq.url?.path.hasSuffix("/lists/list-c/tasks") == true)
        let createCBody = try #require(
            createCReq.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(createCBody["title"] as? String == "Buy oat milk")
        #expect(createCBody["due"] == nil || createCBody["due"] is NSNull)

        let deleteBReq = transport.requests[7]
        #expect(deleteBReq.httpMethod == "DELETE")
        #expect(deleteBReq.url?.path.hasSuffix("/lists/list-b/tasks/srv-dest-b") == true)

        #expect(try await taskStore.tasks(for: source.id, collectionID: listA.id).isEmpty)
        #expect(try await taskStore.tasks(for: source.id, collectionID: listB.id).isEmpty)
        let listCTasks = try await taskStore.tasks(for: source.id, collectionID: listC.id)
        #expect(listCTasks.count == 1)
        #expect(listCTasks[0].providerItemKey == "srv-dest-c")
        #expect(listCTasks[0].title == "Buy oat milk")
        #expect(listCTasks[0].due == nil)
    }

    @Test(
        "deferred CalDAV rename after A->B preserves canonical server UID even after offline B->C evicts B from cache"
    )
    func calDAVOfflineCrossListMoveThenEvictingBToCPreservesCanonicalUID() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = Self.davSource(id: "caldav-abc", kind: .tasks)
        let listA = Self.collection(source: source, key: "https://dav.example.com/tasks/a/")
        let listB = Self.collection(source: source, key: "https://dav.example.com/tasks/b/")
        let listC = Self.collection(source: source, key: "https://dav.example.com/tasks/c/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([listA, listB, listC], for: source.id)
        let taskStore = InMemoryTaskStore()
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(
            .basic(username: "alice", password: "secret"),
            for: source.credentialAccount ?? source.id
        )

        var existing = PIMTask(
            id: PIMTask.makeID(collectionID: listA.id, providerItemKey: "https://dav.example.com/tasks/a/orig.ics"),
            sourceID: source.id,
            collectionID: listA.id,
            providerItemKey: "https://dav.example.com/tasks/a/orig.ics",
            providerVersion: "\"a-etag\"",
            uid: "orig@brev",
            title: "Ship report"
        )
        existing.rawPayload = PIMTaskICSWriter.vcalendar(for: existing)
        try await taskStore.saveTasks([existing], for: source.id, collectionID: listA.id)

        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)), // A->B initial offline
            .response(201, headers: ["ETag": "\"b-etag-1\""]), // Pass 1 A->B PUT in B
            .response(204), // Pass 1 A->B DELETE in A
            .error(URLError(.timedOut)), // Pass 1 rename in B defers
            .error(URLError(.notConnectedToInternet)), // Offline B->C evicts B
            .stored(byRequest: 1, etag: "\"b-etag-1\""), // Pass 2 rename reads the task in B
            .response(204, headers: ["ETag": "\"b-etag-2\""]), // Pass 2 rename PUT in B
            .response(201, headers: ["ETag": "\"c-etag-1\""]), // Pass 2 B->C PUT in C
            .response(204), // Pass 2 B->C DELETE in B
        ])

        let queue = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let service = PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: creds,
            davWriter: PIMDAVTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue,
            now: { Self.fixedNow }
        )
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            taskWriteService: service
        )

        var movedB = try await service.move(existing, to: listB, in: listA, source: source)
        let optimisticUID = try #require(movedB.uid)
        movedB.title = "Ship final report"
        _ = try await service.update(movedB, in: listB, source: source)

        let pass1 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        // Extract the canonical UID generated by server create in B.
        let createdInB = try #require(try await taskStore.tasks(for: source.id, collectionID: listB.id).first)
        let canonicalBUID = try #require(createdInB.uid)
        #expect(canonicalBUID != optimisticUID)

        // Move B -> C while offline, evicting B from the local cache.
        _ = try await service.move(createdInB, to: listC, in: listB, source: source)
        #expect(try await taskStore.tasks(for: source.id, collectionID: listB.id).isEmpty)

        // Pass 2: deferred rename PUT in B must still carry canonicalBUID, NOT optimisticUID.
        let pass2 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))

        let renamePUT = transport.requests[6]
        #expect(renamePUT.httpMethod == "PUT")
        let renameICS = try #require(renamePUT.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(renameICS.contains("UID:\(canonicalBUID)"))
        #expect(!renameICS.contains("UID:\(optimisticUID)"))
        #expect(renameICS.contains("SUMMARY:Ship final report"))

        let createCPUT = transport.requests[7]
        #expect(createCPUT.httpMethod == "PUT")
        let createCICS = try #require(createCPUT.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(createCICS.contains("SUMMARY:Ship final report"))
        #expect(!createCICS.contains("SUMMARY:Ship report\r\n"))

        #expect(try await taskStore.tasks(for: source.id, collectionID: listA.id).isEmpty)
        #expect(try await taskStore.tasks(for: source.id, collectionID: listB.id).isEmpty)
        let listCTasks = try await taskStore.tasks(for: source.id, collectionID: listC.id)
        #expect(listCTasks.count == 1)
        #expect(listCTasks[0].title == "Ship final report")
    }

    @Test(
        "explicit title edit during offline B->C move beats an earlier deferred rename in B while preserving canonical null due"
    )
    func googleOfflineCrossListMoveExplicitRenameBeatsEarlierDeferredRename() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(
            utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0))
        )

        let source = PIMSource(
            id: "gtasks-abc-explicit",
            kind: .tasks,
            provider: .google,
            linkedAccountID: "acct-google",
            displayName: "Google Tasks",
            enabledCapabilities: [.read, .write],
            status: .ready,
            createdAt: Self.fixedNow,
            updatedAt: Self.fixedNow
        )
        let listA = Self.collection(source: source, key: "list-a")
        let listB = Self.collection(source: source, key: "list-b")
        let listC = Self.collection(source: source, key: "list-c")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([listA, listB, listC], for: source.id)
        let taskStore = InMemoryTaskStore()

        let existing = PIMTask(
            id: PIMTask.makeID(collectionID: listA.id, providerItemKey: "srv-orig-a"),
            sourceID: source.id,
            collectionID: listA.id,
            providerItemKey: "srv-orig-a",
            providerVersion: "\"a-1\"",
            uid: "srv-orig-a",
            title: "Buy milk",
            due: dec12MidnightUTC,
            dueIsDateOnly: true
        )
        try await taskStore.saveTasks([existing], for: source.id, collectionID: listA.id)

        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)), // A->B queues
            .response(
                200,
                body: #"{"id":"srv-dest-b","etag":"\"b-1\"","title":"Buy milk","status":"needsAction"}"#
            ),
            .response(204),
            .error(URLError(.timedOut)), // Deferred rename in B
            .error(URLError(.notConnectedToInternet)), // Explicit rename + move B->C queues
            .response(
                200,
                body: #"{"id":"srv-dest-b","etag":"\"b-2\"","title":"Buy oat milk","status":"needsAction"}"#
            ),
            .response(
                200,
                body: #"{"id":"srv-dest-c","etag":"\"c-1\"","title":"Buy almond milk","status":"needsAction"}"#
            ),
            .response(204),
        ])

        let queue = PIMOfflineWriteQueue(rootURL: root, now: { Self.fixedNow })
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue
        )
        let service = PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: InMemoryCredentialStore(),
            googleWriter: GoogleTaskWriter(transport: { try await transport.send($0) }),
            offlineQueue: queue,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let replayer = PIMOfflineWriteReplayer(
            queue: queue,
            coordinator: coordinator,
            taskWriteService: service
        )

        var movedB = try await service.move(existing, to: listB, in: listA, source: source)
        movedB.title = "Buy oat milk"
        _ = try await service.update(movedB, in: listB, source: source)

        let pass1 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        var editedMoveToC = try #require(try await taskStore.tasks(for: source.id, collectionID: listB.id).first)
        editedMoveToC.title = "Buy almond milk"
        _ = try await service.move(editedMoveToC, to: listC, in: listB, source: source)

        let pass2 = await replayer.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))

        let createCBody = try #require(
            transport.requests[6].httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
        )
        #expect(createCBody["title"] as? String == "Buy almond milk")
        #expect(createCBody["due"] == nil || createCBody["due"] is NSNull)
        let listCTasks = try await taskStore.tasks(for: source.id, collectionID: listC.id)
        #expect(listCTasks.count == 1)
        #expect(listCTasks[0].title == "Buy almond milk")
        #expect(listCTasks[0].due == nil)
    }

    @Test(
        "explicit status change on offline B->C move after deferred completion keeps completedAt nil and isCompleted false, while pure B->C move preserves completion atomically"
    )
    func calDAVDeferredCompletionFollowedByExplicitInProcessBToCMoveDoesNotRestoreCompletedAt() async throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = Self.davSource(id: "caldav-completion-atomic", kind: .tasks)
        let listA = Self.collection(source: source, key: "https://dav.example.com/tasks/a/")
        let listB = Self.collection(source: source, key: "https://dav.example.com/tasks/b/")
        let listC = Self.collection(source: source, key: "https://dav.example.com/tasks/c/")

        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections([listA, listB, listC], for: source.id)
        let taskStore = InMemoryTaskStore()
        let creds = InMemoryCredentialStore()
        try await creds.setCredential(
            .basic(username: "alice", password: "secret"),
            for: source.credentialAccount ?? source.id
        )

        var existing = PIMTask(
            id: PIMTask.makeID(collectionID: listA.id, providerItemKey: "https://dav.example.com/tasks/a/orig.ics"),
            sourceID: source.id,
            collectionID: listA.id,
            providerItemKey: "https://dav.example.com/tasks/a/orig.ics",
            providerVersion: "\"a-1\"",
            uid: "orig-comp@brev",
            title: "File taxes",
            status: .needsAction
        )
        existing.rawPayload = PIMTaskICSWriter.vcalendar(for: existing)
        try await taskStore.saveTasks([existing], for: source.id, collectionID: listA.id)

        // 1. Explicit status change to `.inProcess` on B->C after deferred completion in B.
        let transport1 = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)), // A->B queues
            .response(201, headers: ["ETag": "\"b-1\""]), // Pass 1 A->B PUT in B
            .response(204), // Pass 1 A->B DELETE in A
            .error(URLError(.timedOut)), // Pass 1 deferred completion in B
            .error(URLError(.notConnectedToInternet)), // Offline explicit `.inProcess` B->C move queues
            .stored(byRequest: 1, etag: "\"b-1\""),
            .response(204, headers: ["ETag": "\"b-2\""]), // Pass 2 completion PUT in B
            .response(201, headers: ["ETag": "\"c-1\""]), // Pass 2 B->C PUT in C
            .response(204), // Pass 2 B->C DELETE in B
        ])
        let queue1 = PIMOfflineWriteQueue(rootURL: root.appendingPathComponent("case1"), now: { Self.fixedNow })
        let coordinator1 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue1
        )
        let service1 = PIMTaskWriteService(
            coordinator: coordinator1,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: creds,
            davWriter: PIMDAVTaskWriter(transport: { try await transport1.send($0) }),
            offlineQueue: queue1,
            now: { Self.fixedNow }
        )
        let replayer1 = PIMOfflineWriteReplayer(
            queue: queue1,
            coordinator: coordinator1,
            taskWriteService: service1
        )

        var movedB = try await service1.move(existing, to: listB, in: listA, source: source)
        movedB.status = .completed
        movedB.completedAt = Self.fixedNow
        _ = try await service1.update(movedB, in: listB, source: source)

        let pass1 = await replayer1.replayPendingWrites(for: source.id)
        #expect(pass1 == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 1, conflictCount: 0))

        var explicitInProcessMove = try #require(
            try await taskStore.tasks(for: source.id, collectionID: listB.id).first
        )
        explicitInProcessMove.status = .inProcess
        explicitInProcessMove.completedAt = nil
        _ = try await service1.move(explicitInProcessMove, to: listC, in: listB, source: source)

        let pass2 = await replayer1.replayPendingWrites(for: source.id)
        #expect(pass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))

        let createCICS = try #require(
            transport1.requests[7].httpBody.flatMap { String(data: $0, encoding: .utf8) }
        )
        #expect(createCICS.contains("STATUS:IN-PROCESS"))
        #expect(!createCICS.contains("COMPLETED:"))
        #expect(!createCICS.contains("PERCENT-COMPLETE:100"))

        let listCTasks = try await taskStore.tasks(for: source.id, collectionID: listC.id)
        #expect(listCTasks.count == 1)
        #expect(listCTasks[0].status == .inProcess)
        #expect(listCTasks[0].completedAt == nil)
        #expect(listCTasks[0].isCompleted == false)

        // 2. Pure B->C move (unchanged status and completedAt) preserves deferred completion atomically.
        try await taskStore.deleteTasks(for: source.id, collectionID: listC.id)
        try await taskStore.saveTasks([existing], for: source.id, collectionID: listA.id)

        let transport2 = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)),
            .response(201, headers: ["ETag": "\"b-1\""]),
            .response(204),
            .error(URLError(.timedOut)),
            .error(URLError(.notConnectedToInternet)),
            .stored(byRequest: 1, etag: "\"b-1\""),
            .response(204, headers: ["ETag": "\"b-2\""]),
            .response(201, headers: ["ETag": "\"c-1\""]),
            .response(204),
        ])
        let queue2 = PIMOfflineWriteQueue(rootURL: root.appendingPathComponent("case2"), now: { Self.fixedNow })
        let coordinator2 = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue2
        )
        let service2 = PIMTaskWriteService(
            coordinator: coordinator2,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: creds,
            davWriter: PIMDAVTaskWriter(transport: { try await transport2.send($0) }),
            offlineQueue: queue2,
            now: { Self.fixedNow }
        )
        let replayer2 = PIMOfflineWriteReplayer(
            queue: queue2,
            coordinator: coordinator2,
            taskWriteService: service2
        )

        var movedB2 = try await service2.move(existing, to: listB, in: listA, source: source)
        movedB2.status = .completed
        movedB2.completedAt = Self.fixedNow
        _ = try await service2.update(movedB2, in: listB, source: source)

        _ = await replayer2.replayPendingWrites(for: source.id)
        let pureMoveToC = try #require(
            try await taskStore.tasks(for: source.id, collectionID: listB.id).first
        )
        _ = try await service2.move(pureMoveToC, to: listC, in: listB, source: source)

        let purePass2 = await replayer2.replayPendingWrites(for: source.id)
        #expect(purePass2 == PIMOfflineWriteReplaySummary(succeededCount: 2, deferredCount: 0, conflictCount: 0))

        let pureCICS = try #require(
            transport2.requests[7].httpBody.flatMap { String(data: $0, encoding: .utf8) }
        )
        #expect(pureCICS.contains("STATUS:COMPLETED"))
        #expect(pureCICS.contains("COMPLETED:"))

        let pureCTasks = try await taskStore.tasks(for: source.id, collectionID: listC.id)
        #expect(pureCTasks.count == 1)
        #expect(pureCTasks[0].status == .completed)
        #expect(pureCTasks[0].completedAt == Self.fixedNow)
        #expect(pureCTasks[0].isCompleted == true)

        // 3. Defense-in-depth: applying only `.completedAt` or only `.status` never splits completion state.
        let completedState = PIMOfflineChainedTaskState(task: pureCTasks[0])
        var splitProbe = existing
        splitProbe.status = .inProcess
        splitProbe.completedAt = nil
        completedState.applying(to: &splitProbe, preservedFields: [.completedAt])
        #expect(splitProbe.status == .inProcess)
        #expect(splitProbe.completedAt == nil)
        #expect(splitProbe.isCompleted == false)
    }
}
