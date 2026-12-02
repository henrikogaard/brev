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

    // MARK: - Optimistic cache + FIFO replay + re-keying + ETag chaining

    @Test("offline Calendar create then edit applies optimistically and replays FIFO with key and ETag chaining")
    func calendarOfflineCreateAndEditReplay() async throws {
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
        let replayUpdate = transport.requests[2]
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

    @Test("HTTP 412 during replay surfaces conflict without discarding user edit and succeeds after ETag refresh and retry")
    func conflictSurfacingAndRetry() async throws {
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

        let existing = PIMEvent(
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
        try await eventStore.saveEvents([existing], for: source.id, collectionID: collection.id)

        let transport = ScriptedTransport(steps: [
            .error(URLError(.notConnectedToInternet)), // offline edit
            .response(412), // replay hits remote change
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
        syncedRemote.providerVersion = "\"etag-9\""
        try await eventStore.saveEvents([syncedRemote], for: source.id, collectionID: collection.id)

        // User taps Retry -> re-resolves etag-9 from cache and commits!
        let retrySummary = await replayer.retryConflict(id: conflicts[0].id, for: source.id)
        #expect(retrySummary == PIMOfflineWriteReplaySummary(succeededCount: 1, deferredCount: 0, conflictCount: 0))
        #expect(try await queue.conflicts(for: source.id).isEmpty)
        #expect(transport.requests[2].value(forHTTPHeaderField: "If-Match") == "\"etag-9\"")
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
}
