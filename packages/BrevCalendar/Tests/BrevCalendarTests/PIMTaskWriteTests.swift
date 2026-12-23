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

@Suite("PIMTaskWrite")
struct PIMTaskWriteTests {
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
        var duringDelete: (() async throws -> Void)?

        init(steps: [Step]) { self.steps = steps }

        func send(
            _ request: URLRequest
        ) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !steps.isEmpty else {
                throw URLError(.cannotConnectToHost)
            }
            let step = steps.removeFirst()
            if request.httpMethod == "DELETE" { try await duringDelete?() }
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

    private actor InMemoryTaskStore: PIMTaskStore {
        var records: [String: [PIMTask]] = [:]
        private func key(
            _ sourceID: PIMSource.ID,
            _ collectionID: PIMCollection.ID
        ) -> String { "\(sourceID)|\(collectionID)" }

        func tasks(
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws -> [PIMTask] {
            records[key(sourceID, collectionID)] ?? []
        }

        func tasks(for sourceID: PIMSource.ID) async throws -> [PIMTask] {
            records
                .filter { $0.key.hasPrefix("\(sourceID)|") }
                .flatMap(\.value)
        }

        func saveTasks(
            _ tasks: [PIMTask],
            for sourceID: PIMSource.ID,
            collectionID: PIMCollection.ID
        ) async throws {
            records[key(sourceID, collectionID)] = tasks
        }

        func deleteTasks(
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
            kind: provider == .cardDAV ? .contacts : .tasks,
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
        providerKey: String = "https://dav.example.com/calendars/henrik/tasks/",
        isReadOnly: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: PIMCollection.makeID(
                sourceID: sourceID,
                providerKey: providerKey
            ),
            sourceID: sourceID,
            kind: .tasks,
            displayName: "Tasks",
            isReadOnly: isReadOnly,
            providerKey: providerKey
        )
    }

    private static func task(
        collectionID: PIMCollection.ID,
        providerItemKey: String = "task-1",
        etag: String? = nil,
        uid: String? = nil,
        title: String? = "Buy milk",
        status: PIMTaskStatus = .needsAction
    ) -> PIMTask {
        var task = PIMTask(
            id: PIMTask.makeID(
                collectionID: collectionID,
                providerItemKey: providerItemKey
            ),
            sourceID: "pim-test",
            collectionID: collectionID,
            providerItemKey: providerItemKey,
            providerVersion: etag,
            uid: uid,
            title: title,
            status: status
        )
        // A cached CalDAV task always keeps the object it was read from.
        if providerItemKey.hasPrefix("https://") { task.rawPayload = PIMTaskICSWriter.vcalendar(for: task) }
        return task
    }

    private static func makeService(
        sourceStore: InMemorySourceStore,
        collectionStore: InMemoryCollectionStore,
        taskStore: InMemoryTaskStore,
        credentials: InMemoryCredentialStore,
        googleTransport: ScriptedTransport,
        davTransport: ScriptedTransport,
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil
    ) -> PIMTaskWriteService {
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: credentials,
            localData: InMemoryLocalDataStore()
        )
        return PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleWriter: GoogleTaskWriter(
                transport: { try await googleTransport.send($0) }
            ),
            davWriter: PIMDAVTaskWriter(
                transport: { try await davTransport.send($0) }
            ),
            googleAccessToken: googleAccessToken,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }

    // MARK: - ICS writer

    @Test("VTODO serializes owned fields and escapes text")
    func icsWriterFields() {
        var task = Self.task(
            collectionID: "c1",
            uid: "uid-1@brev",
            title: "Buy, milk; 2%"
        )
        task.notes = "Line one\nLine two"
        task.due = Date(timeIntervalSince1970: 1_800_000_000)
        task.position = "42"
        task.parentKey = "parent-uid-1"
        task.links = ["https://example.com/spec"]
        task.providerUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let ics = PIMTaskICSWriter.vcalendar(
            for: task,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(ics.contains("BEGIN:VTODO"))
        #expect(ics.contains("UID:uid-1@brev"))
        #expect(ics.contains("SUMMARY:Buy\\, milk\\; 2%"))
        #expect(ics.contains("DESCRIPTION:Line one\\nLine two"))
        #expect(ics.contains("DUE:20270115T080000Z"))
        #expect(ics.contains("STATUS:NEEDS-ACTION"))
        #expect(ics.contains("X-APPLE-SORT-ORDER:42"))
        #expect(ics.contains("RELATED-TO;RELTYPE=PARENT:parent-uid-1"))
        #expect(ics.contains("URL:https://example.com/spec"))
        #expect(ics.contains("LAST-MODIFIED:20231114T221320Z"))
        #expect(ics.hasSuffix("\r\n"))
    }

    @Test("Completed tasks emit COMPLETED + PERCENT-COMPLETE:100")
    func icsWriterCompleted() {
        var task = Self.task(
            collectionID: "c1",
            uid: "uid-2@brev",
            status: .completed
        )
        task.completedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let ics = PIMTaskICSWriter.vcalendar(
            for: task,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(ics.contains("STATUS:COMPLETED"))
        #expect(ics.contains("PERCENT-COMPLETE:100"))
        #expect(ics.contains("COMPLETED:20270115T080000Z"))
    }

    @Test("Emitted VTODO round-trips through ICSParser.parseTasks")
    func icsWriterRoundTrip() {
        var task = Self.task(
            collectionID: "c1",
            uid: "uid-3@brev",
            title: "Round trip",
            status: .inProcess
        )
        task.notes = "Notes"
        task.due = Date(timeIntervalSince1970: 1_800_000_000)
        task.position = "7"
        task.parentKey = "parent-uid-3"
        task.links = ["https://example.com/a", "https://example.com/b"]
        let ics = PIMTaskICSWriter.vcalendar(
            for: task,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let parsed = ICSParser.parseTasks(from: ics)
        #expect(parsed.count == 1)
        #expect(parsed.first?.uid == "uid-3@brev")
        #expect(parsed.first?.summary == "Round trip")
        #expect(parsed.first?.description == "Notes")
        #expect(parsed.first?.due == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(parsed.first?.status == "IN-PROCESS")
        #expect(parsed.first?.sortOrder == "7")
        #expect(parsed.first?.parentUID == "parent-uid-3")
        #expect(
            parsed.first?.links
                == ["https://example.com/a", "https://example.com/b"]
        )
    }

    // MARK: - Google writer

    @Test("a pending task creation cannot authorize removing the original")
    func pendingTaskCreation() async throws {
        let transport = ScriptedTransport(steps: [
            .response(202),
            .response(202, body: #"{"id":"pending"}"#),
        ])
        let collection = Self.collection()
        let task = Self.task(collectionID: collection.id)
        let dav = PIMDAVTaskWriter(transport: { try await transport.send($0) })
        await #expect(throws: PIMDAVTaskWriter.WriteError.invalidResponse) {
            try await dav.create(
                task, ics: PIMTaskICSWriter.vcalendar(for: task), in: collection, credential: .bearer(token: "pw")
            )
        }
        let google = GoogleTaskWriter(transport: { try await transport.send($0) })
        await #expect(throws: GoogleTaskWriter.WriteError.invalidResponse) {
            try await google.insert(task, into: Self.collection(providerKey: "list-1"), accessToken: "token")
        }
        #expect(transport.requests.count == 2)
    }

    @Test("Google insert POSTs the mapped body to the list tasks URL")
    func googleInsert() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v1\"","position":"00000000000000000001"}"#),
        ])
        let writer = GoogleTaskWriter(
            transport: { try await transport.send($0) }
        )
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        var task = Self.task(collectionID: collection.id, title: "Write spec")
        task.due = Date(timeIntervalSince1970: 1_800_000_000)
        task.notes = "Details"

        let result = try await writer.insert(
            task,
            into: collection,
            accessToken: "token"
        )

        #expect(result.taskID == "g-1")
        #expect(result.etag == "\"v1\"")
        #expect(result.item?.position == "00000000000000000001")
        let request = transport.requests.first
        #expect(request?.httpMethod == "POST")
        #expect(
            request?.url?.absoluteString
                == "https://tasks.googleapis.com/tasks/v1/lists/list-1/tasks"
        )
        let body = request?.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        #expect(body?["title"] as? String == "Write spec")
        #expect(body?["notes"] as? String == "Details")
        #expect(body?["status"] as? String == "needsAction")
        #expect(body?["due"] as? String == "2027-01-15T08:00:00.000Z")
    }

    @Test("Google patch sends If-Match and clears nil fields as null")
    func googlePatch() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v2\""}"#),
        ])
        let writer = GoogleTaskWriter(
            transport: { try await transport.send($0) }
        )
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey: "g-1",
            etag: "\"v1\""
        )

        _ = try await writer.patch(
            task,
            in: collection,
            accessToken: "token"
        )

        let request = transport.requests.first
        #expect(request?.httpMethod == "PATCH")
        #expect(request?.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
        #expect(
            request?.url?.absoluteString
                == "https://tasks.googleapis.com/tasks/v1/lists/list-1/tasks/g-1"
        )
        let body = request?.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        // Cleared fields ride as JSON null so PATCH removes them.
        #expect(body?["notes"] is NSNull)
        #expect(body?["due"] is NSNull)
    }

    @Test("Google delete treats 404 as already deleted")
    func googleDelete404() async throws {
        let transport = ScriptedTransport(steps: [
            .response(404),
        ])
        let writer = GoogleTaskWriter(
            transport: { try await transport.send($0) }
        )
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey: "g-1",
            etag: "\"v1\""
        )

        try await writer.delete(task, in: collection, accessToken: "token")

        let request = transport.requests.first
        #expect(request?.httpMethod == "DELETE")
        #expect(request?.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
    }

    @Test("Google move POSTs to the move endpoint with parent/previous")
    func googleMove() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-1","etag":"\"v2\"","position":"00000000000000000002","parent":"g-parent"}"#),
        ])
        let writer = GoogleTaskWriter(
            transport: { try await transport.send($0) }
        )
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey: "g-1"
        )

        let result = try await writer.move(
            task,
            in: collection,
            parent: "g-parent",
            previous: "g-prev",
            accessToken: "token"
        )

        #expect(result.item?.parent == "g-parent")
        #expect(result.item?.position == "00000000000000000002")
        let request = transport.requests.first
        #expect(request?.httpMethod == "POST")
        let url = request?.url?.absoluteString ?? ""
        #expect(url.contains("/tasks/g-1/move"))
        #expect(url.contains("parent=g-parent"))
        #expect(url.contains("previous=g-prev"))
    }

    @Test("Google 401 maps to authenticationRequired, 412 to conflict")
    func googleErrorMapping() async throws {
        for (status, expected) in [
            (401, GoogleTaskWriter.WriteError.authenticationRequired),
            (403, GoogleTaskWriter.WriteError.authenticationRequired),
            (412, GoogleTaskWriter.WriteError.conflict),
            (507, GoogleTaskWriter.WriteError.invalidResponse),
        ] {
            let transport = ScriptedTransport(steps: [.response(status)])
            let writer = GoogleTaskWriter(
                transport: { try await transport.send($0) }
            )
            var collection = Self.collection(providerKey: "list-1")
            collection.kind = .tasks
            let task = Self.task(collectionID: collection.id)
            do {
                _ = try await writer.patch(
                    task,
                    in: collection,
                    accessToken: "token"
                )
                Issue.record("expected \(expected) for status \(status)")
            } catch let error as GoogleTaskWriter.WriteError {
                #expect(error == expected)
            }
        }
    }

    // MARK: - DAV writer

    @Test("DAV create PUTs VTODO with If-None-Match at the uid URL")
    func davCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"e1\""]),
        ])
        let writer = PIMDAVTaskWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let task = Self.task(
            collectionID: collection.id,
            uid: "uid-dav-1@brev"
        )
        let ics = PIMTaskICSWriter.vcalendar(for: task)

        let result = try await writer.create(
            task,
            ics: ics,
            in: collection,
            credential: .bearer(token: "pw")
        )

        #expect(result.etag == "\"e1\"")
        #expect(
            result.resourceURL.absoluteString
                == "https://dav.example.com/calendars/henrik/tasks/uid-dav-1-brev.ics"
        )
        let request = transport.requests.first
        #expect(request?.httpMethod == "PUT")
        #expect(request?.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(
            request?.value(forHTTPHeaderField: "Content-Type")
                == "text/calendar; charset=utf-8"
        )
    }

    @Test("DAV update PUTs to the stored href with If-Match")
    func davUpdate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, headers: ["ETag": "\"e2\""]),
        ])
        let writer = PIMDAVTaskWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/tasks/t1.ics",
            etag: "\"e1\"",
            uid: "uid-dav-2@brev"
        )

        let result = try await writer.update(
            task,
            ics: PIMTaskICSWriter.vcalendar(for: task),
            in: collection,
            credential: .bearer(token: "pw")
        )

        #expect(result.etag == "\"e2\"")
        let request = transport.requests.first
        #expect(request?.httpMethod == "PUT")
        #expect(request?.value(forHTTPHeaderField: "If-Match") == "\"e1\"")
        #expect(
            request?.url?.absoluteString
                == "https://dav.example.com/calendars/henrik/tasks/t1.ics"
        )
    }

    @Test("DAV delete targets the stored href and accepts 404")
    func davDelete() async throws {
        let transport = ScriptedTransport(steps: [.response(404)])
        let writer = PIMDAVTaskWriter(
            transport: { try await transport.send($0) }
        )
        let collection = Self.collection()
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/tasks/t1.ics",
            etag: "\"e1\""
        )

        try await writer.delete(
            task,
            in: collection,
            credential: .bearer(token: "pw")
        )

        let request = transport.requests.first
        #expect(request?.httpMethod == "DELETE")
        #expect(request?.value(forHTTPHeaderField: "If-Match") == "\"e1\"")
    }

    // MARK: - Service: capability gating

    @Test("Writes refuse sources without the write capability")
    func serviceNotWritableWithoutCapability() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(write: false)
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: [])
        )

        do {
            _ = try await service.create(
                Self.task(collectionID: collection.id),
                in: collection,
                source: source
            )
            Issue.record("expected notWritable")
        } catch let error as PIMTaskWriteService.WriteError {
            #expect(error == .notWritable)
        }
        let writable = try await service.writableCollections(
            for: source.id
        )
        #expect(writable.isEmpty)
    }

    @Test("Writes refuse read-only collections and CardDAV sources")
    func serviceNotWritableCollectionAndProvider() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let readOnly = Self.collection(isReadOnly: true)
        try await collectionStore.saveCollections(
            [readOnly],
            for: source.id
        )
        let cardSource = Self.source(provider: .cardDAV)
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: [])
        )

        var disconnected = source
        disconnected.status = .disconnected
        #expect(!service.canWrite(source: disconnected, collection: Self.collection()))
        #expect(
            !service.canWrite(source: source, collection: readOnly)
        )
        #expect(
            !service.canWrite(source: cardSource, collection: readOnly)
        )
    }

    // MARK: - Service: Google writes

    @Test("Google create stores the provider-assigned record")
    func serviceGoogleCreate() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-9","etag":"\"v1\"","position":"00000000000000000001"}"#
            ),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: transport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        let stored = try await service.create(
            Self.task(collectionID: collection.id, title: "New"),
            in: collection,
            source: source
        )

        #expect(stored.providerItemKey == "g-9")
        #expect(stored.providerVersion == "\"v1\"")
        #expect(stored.position == "00000000000000000001")
        let cached = try await taskStore.tasks(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.count == 1)
        #expect(cached.first?.providerItemKey == "g-9")
    }

    @Test("Google create without a token provider fails as missingCredential")
    func serviceGoogleMissingCredential() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: [])
        )

        do {
            _ = try await service.create(
                Self.task(collectionID: collection.id),
                in: collection,
                source: source
            )
            Issue.record("expected missingCredential")
        } catch let error as PIMTaskWriteService.WriteError {
            #expect(error == .missingCredential)
        }
    }

    // MARK: - Service: DAV writes

    @Test("DAV create generates a UID and stores the resource href")
    func serviceDAVCreate() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"e1\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )

        let stored = try await service.create(
            Self.task(collectionID: collection.id, title: "New"),
            in: collection,
            source: source
        )

        #expect(stored.uid != nil)
        #expect(stored.uid?.hasSuffix("@brev") == true)
        #expect(stored.providerItemKey.hasPrefix(collection.providerKey))
        #expect(stored.providerItemKey.hasSuffix(".ics"))
        #expect(stored.providerVersion == "\"e1\"")
        let body = transport.requests.first?.httpBody.flatMap {
            String(data: $0, encoding: .utf8)
        }
        #expect(body?.contains("BEGIN:VTODO") == true)
        #expect(body?.contains("SUMMARY:New") == true)
    }

    @Test("DAV delete removes the cached record")
    func serviceDAVDelete() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/tasks/t1.ics",
            etag: "\"e1\""
        )
        try await taskStore.saveTasks(
            [task],
            for: source.id,
            collectionID: collection.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        let transport = ScriptedTransport(steps: [.response(204)])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )

        try await service.delete(task, in: collection, source: source)

        let cached = try await taskStore.tasks(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.isEmpty)
    }

    @Test("update sends the synced etag when the caller's copy is stale")
    func serviceUpdateRebasesStaleEtag() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        let href =
            "https://dav.example.com/calendars/henrik/tasks/t1.ics"
        let synced = Self.task(
            collectionID: collection.id,
            providerItemKey: href,
            etag: "\"e2\"",
            uid: "t1@brev"
        )
        try await taskStore.saveTasks(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"e3\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )
        // The caller holds the pre-sync copy — like a list row opened
        // before a remote bump. The write must carry the synced etag.
        var stale = synced
        stale.providerVersion = "\"e1\""
        let saved = try await service.update(
            stale,
            in: collection,
            source: source
        )
        #expect(saved.providerVersion == "\"e3\"")
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"e2\"")
    }

    @Test("update re-keys a draft whose href the server renamed")
    func serviceUpdateRekeysRenamedHref() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        // Sync already merged the rename: the cache holds only the
        // live href. The caller's copy still points at the dead one.
        let liveHref =
            "https://dav.example.com/calendars/henrik/tasks/t1-v2.ics"
        let synced = Self.task(
            collectionID: collection.id,
            providerItemKey: liveHref,
            etag: "\"e2\"",
            uid: "t1@brev"
        )
        try await taskStore.saveTasks(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"e3\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )
        let stale = Self.task(
            collectionID: collection.id,
            providerItemKey:
            "https://dav.example.com/calendars/henrik/tasks/t1.ics",
            etag: "\"e1\"",
            uid: "t1@brev"
        )
        let saved = try await service.update(
            stale,
            in: collection,
            source: source
        )
        #expect(saved.id == synced.id)
        #expect(saved.providerVersion == "\"e3\"")
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == liveHref)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"e2\"")
        let cached = try await taskStore.tasks(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.map(\.id) == [synced.id])
    }

    @Test("CalDAV follows renamed tasks but rejects reused URLs", arguments: [false, true], [false, true])
    func serviceDeleteRekeysRenamedHref(reusedURL: Bool, queued: Bool) async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections(
            [collection],
            for: source.id
        )
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )
        let liveHref =
            "https://dav.example.com/calendars/henrik/tasks/t1-v2.ics"
        let synced = Self.task(
            collectionID: collection.id,
            providerItemKey: liveHref,
            etag: "\"e2\"",
            uid: "t1@brev"
        )
        try await taskStore.saveTasks(
            [synced],
            for: source.id,
            collectionID: collection.id
        )
        let transport = ScriptedTransport(steps: [.response(204)])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )
        let stale = Self.task(
            collectionID: collection.id,
            providerItemKey: reusedURL ? liveHref : "https://dav.example.com/calendars/henrik/tasks/t1.ics",
            etag: "\"e1\"",
            uid: reusedURL ? "old@brev" : "t1@brev"
        )
        func replayDelete(_ item: PIMTask) async -> PIMOfflineWriteReplayOutcome {
            let operation = PIMOfflineWriteOperation(
                sourceID: source.id, payload: .deleteTask(task: item, collection: collection),
                localItemID: item.id, itemTitle: "Queued delete"
            )
            return await service.replayOperation(operation, context: .init())
        }
        if queued {
            guard case .conflicted(.preconditionFailed, _) = await replayDelete(stale) else {
                Issue.record("Expected a precondition conflict")
                return
            }
            #expect(transport.requests.isEmpty)
        }
        if reusedURL {
            await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
                try await service.delete(stale, in: collection, source: source)
            }
            await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
                try await service.update(stale, in: collection, source: source)
            }
            #expect(transport.requests.isEmpty)
            let cached = try await taskStore.tasks(for: source.id, collectionID: collection.id)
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
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == liveHref)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"e2\"")
        let cached = try await taskStore.tasks(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.isEmpty)
    }

    // MARK: - Service: cross-collection move

    @Test("Cross-collection move deletes only the copied version", arguments: [false, true])
    func serviceCrossCollectionMove(replaced: Bool) async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        var origin = Self.collection(providerKey: "list-a")
        origin.kind = .tasks
        var target = Self.collection(providerKey: "list-b")
        target.kind = .tasks
        let task = Self.task(
            collectionID: origin.id,
            providerItemKey: "g-1",
            etag: "\"v1\"",
            title: "Move me"
        )
        try await taskStore.saveTasks(
            [task],
            for: source.id,
            collectionID: origin.id
        )
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-2","etag":"\"v1\""}"#),
            .response(204),
        ])
        if replaced {
            transport.duringDelete = {
                var replacement = task
                replacement.providerVersion = "new"
                try await taskStore.saveTasks([replacement], for: source.id, collectionID: origin.id)
            }
        }
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: transport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        let moved = try await service.move(
            task,
            to: target,
            in: origin,
            source: source
        )

        #expect(moved.providerItemKey == "g-2")
        #expect(moved.collectionID == target.id)
        let targetCached = try await taskStore.tasks(
            for: source.id,
            collectionID: target.id
        )
        let originCached = try await taskStore.tasks(
            for: source.id,
            collectionID: origin.id
        )
        #expect(targetCached.count == 1)
        #expect(originCached.compactMap(\.providerVersion) == (replaced ? ["new"] : []))
        // A stale editor must not recreate the task after a successful move.
        await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
            try await service.move(task, to: target, in: origin, source: source)
        }
        // Insert then delete, in that order.
        #expect(transport.requests.count == 2)
        #expect(transport.requests[0].httpMethod == "POST")
        #expect(
            transport.requests[0].url?.absoluteString
                == "https://tasks.googleapis.com/tasks/v1/lists/list-b/tasks"
        )
        #expect(transport.requests[1].httpMethod == "DELETE")
    }

    @Test("moving a stale or unversioned task never submits a copy or deletes the source",
          arguments: ["new", "", "*", nil] as [String?], [false, true])
    func staleTaskMove(version: String?, replay: Bool) async throws {
        let sourceStore = InMemorySourceStore()
        let taskStore = InMemoryTaskStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        let origin = Self.collection(providerKey: "list-a")
        let target = Self.collection(providerKey: "list-b")
        let task = Self.task(collectionID: origin.id, providerItemKey: "g-1",
                             etag: version == "new" ? "old" : version, title: "Old title")
        var synced = task
        synced.title = "New title"
        synced.providerVersion = version
        try await taskStore.saveTasks([synced], for: source.id, collectionID: origin.id)
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-2","etag":"v1"}"#), .response(204),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore, collectionStore: InMemoryCollectionStore(), taskStore: taskStore,
            credentials: InMemoryCredentialStore(), googleTransport: transport, davTransport: transport,
            googleAccessToken: { _ in "token" }
        )
        if replay {
            let operation = PIMOfflineWriteOperation(
                sourceID: source.id, payload: .moveTaskCollection(task: task, to: target, from: origin),
                localItemID: "pending", originLocalItemID: task.id, itemTitle: "Move task"
            )
            for retry in [false, true] {
                let context = PIMOfflineWriteReplayContext(resolveLatestPrecondition: retry)
                guard case .conflicted(.preconditionFailed, _) = await service.replayOperation(operation, context: context) else {
                    Issue.record("Expected a conflict")
                    return
                }
            }
        } else {
            await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
                try await service.move(task, to: target, in: origin, source: source)
            }
        }
        #expect(transport.requests.isEmpty)
        #expect(try await taskStore.tasks(for: source.id, collectionID: origin.id) == [synced])
        #expect(try await taskStore.tasks(for: source.id, collectionID: target.id).isEmpty)
    }

    @Test("retrying a copied task after restart can only delete the original version", arguments: [false, true])
    func resumeTaskMove(changed: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceStore = InMemorySourceStore()
        let taskStore = InMemoryTaskStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        let origin = Self.collection(providerKey: "list-a")
        let target = Self.collection(providerKey: "list-b")
        let task = Self.task(collectionID: origin.id, providerItemKey: "g-1", etag: "original")
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"id":"g-2","etag":"copied"}"#), .response(412), .response(204),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore, collectionStore: InMemoryCollectionStore(), taskStore: taskStore,
            credentials: InMemoryCredentialStore(), googleTransport: transport, davTransport: transport,
            googleAccessToken: { _ in "token" }
        )
        let queue = PIMOfflineWriteQueue(rootURL: root)
        try await queue.enqueue(PIMOfflineWriteOperation(
            sourceID: source.id, payload: .moveTaskCollection(task: task, to: target, from: origin),
            localItemID: "pending", originLocalItemID: task.id, itemTitle: "Move task"
        ))
        let first = await queue.replayPendingWrites(for: source.id) { op, context in
            await service.replayOperation(op, context: context)
        }
        #expect(first.conflictCount == 1)
        let reopened = PIMOfflineWriteQueue(rootURL: root)
        let conflict = try #require(await reopened.conflicts(for: source.id).first)
        if changed {
            var newer = task
            newer.providerVersion = "edited"
            try await taskStore.saveTasks([newer], for: source.id, collectionID: origin.id)
        }
        try await reopened.requeueConflict(id: conflict.id, for: source.id)
        let second = await reopened.replayPendingWrites(for: source.id) { op, context in
            await service.replayOperation(op, context: context)
        }
        #expect(second.conflictCount == (changed ? 1 : 0))
        #expect(transport.requests.map(\.httpMethod) == (changed ? ["POST", "DELETE"] : ["POST", "DELETE", "DELETE"]))
        #expect(transport.requests.last?.value(forHTTPHeaderField: "If-Match") == "original")
        #expect(try await taskStore.tasks(for: source.id, collectionID: target.id).count == 1)
    }

    @Test("A foreign task list is rejected before provider access, including during replay")
    func rejectForeignTaskList() async throws {
        let sourceStore = InMemorySourceStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        let origin = Self.collection(providerKey: "list-a")
        let foreign = Self.collection(sourceID: "foreign", providerKey: "list-b")
        let task = Self.task(collectionID: origin.id)
        let transport = ScriptedTransport(steps: [])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: InMemoryCollectionStore(),
            taskStore: InMemoryTaskStore(),
            credentials: InMemoryCredentialStore(),
            googleTransport: transport,
            davTransport: transport,
            googleAccessToken: { _ in "token" }
        )
        #expect(!service.canWrite(source: source, collection: foreign))
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await service.move(task, to: foreign, in: origin, source: source)
        }
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await service.update(Self.task(collectionID: "wrong"), in: origin, source: source)
        }
        let operation = PIMOfflineWriteOperation(
            sourceID: source.id,
            payload: .moveTaskCollection(task: task, to: foreign, from: origin),
            localItemID: "pending",
            originLocalItemID: task.id,
            itemTitle: "Synthetic"
        )
        let outcome = await service.replayOperation(operation, context: PIMOfflineWriteReplayContext())
        guard case .conflicted(.rejectedByServer, _) = outcome else {
            Issue.record("Expected rejected replay")
            return
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("Cross-collection move into a read-only list refuses")
    func serviceCrossCollectionMoveReadOnly() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        var origin = Self.collection(providerKey: "list-a")
        origin.kind = .tasks
        var target = Self.collection(
            providerKey: "list-b",
            isReadOnly: true
        )
        target.kind = .tasks
        let task = Self.task(
            collectionID: origin.id,
            providerItemKey: "g-1"
        )
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        do {
            _ = try await service.move(
                task,
                to: target,
                in: origin,
                source: source
            )
            Issue.record("expected notWritable")
        } catch let error as PIMTaskWriteService.WriteError {
            #expect(error == .notWritable)
        }
    }

    @Test("In-list move routes Google through tasks.move")
    func serviceInListMoveGoogle() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        let task = Self.task(
            collectionID: collection.id,
            providerItemKey: "g-1",
            etag: "\"v1\""
        )
        try await taskStore.saveTasks(
            [task],
            for: source.id,
            collectionID: collection.id
        )
        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-1","etag":"\"v2\"","position":"00000000000000000003","parent":"g-p"}"#
            ),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: transport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        let moved = try await service.move(
            task,
            in: collection,
            source: source,
            parent: "g-p",
            previous: nil
        )

        #expect(moved.providerVersion == "\"v2\"")
        #expect(moved.parentKey == "g-p")
        #expect(moved.position == "00000000000000000003")
        #expect(
            transport.requests.first?.url?.absoluteString
                .contains("/tasks/g-1/move") == true
        )
        let cached = try await taskStore.tasks(
            for: source.id,
            collectionID: collection.id
        )
        #expect(cached.first?.parentKey == "g-p")
    }

    @Test("Renaming a legacy floating CalDAV task preserves VALUE=DATE in PIMTaskICSWriter and cache")
    func legacyFloatingCalDAVRenamePreservesDateOnly() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source()
        try await sourceStore.save(source)
        let collection = Self.collection()
        try await collectionStore.saveCollections([collection], for: source.id)
        try await credentials.setCredential(
            CalDAVCredential.bearer(token: "pw"),
            for: "pim-source-pim-test"
        )

        let legacyICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VTODO
        UID:legacy-float-1
        SUMMARY:Original floating task
        DUE;VALUE=DATE:20261212
        STATUS:NEEDS-ACTION
        END:VTODO
        END:VCALENDAR
        """
        let parsed = try #require(ICSParser.parseTasks(from: legacyICS).first)
        let href = "https://dav.example.com/calendars/henrik/tasks/legacy-float-1.ics"
        var legacyTask = PIMTask(
            id: PIMTask.makeID(collectionID: collection.id, providerItemKey: href),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: href,
            providerVersion: "\"e1\"",
            uid: "legacy-float-1",
            title: "Original floating task",
            due: parsed.due,
            dueIsDateOnly: false,
            status: .needsAction,
            rawPayload: legacyICS
        )
        try await taskStore.saveTasks([legacyTask], for: source.id, collectionID: collection.id)

        // Direct ICS serialization must consult isDueDateOnly fallback.
        legacyTask.title = "Renamed floating task"
        let directICS = PIMTaskICSWriter.vcalendar(
            for: legacyTask,
            dtstamp: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(directICS.contains("DUE;VALUE=DATE:20261212"))
        #expect(!directICS.contains("DUE:20261212T000000Z"))

        let transport = ScriptedTransport(steps: [
            .response(200, headers: ["ETag": "\"e2\""]),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: ScriptedTransport(steps: []),
            davTransport: transport
        )

        let saved = try await service.update(legacyTask, in: collection, source: source)
        let uploadedICS = transport.requests.first?.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        #expect(uploadedICS?.contains("DUE;VALUE=DATE:20261212") == true)
        #expect(uploadedICS?.contains("DUE:20261212T000000Z") == false)
        #expect(saved.dueIsDateOnly == true)
        #expect(saved.isDueDateOnly == true)
        let cached = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        #expect(cached.first?.dueIsDateOnly == true)
        #expect(cached.first?.isDueDateOnly == true)
    }

    @Test("Google insert and patch adopt canonical midnight-UTC due dates and date-only semantics")
    func serviceGoogleCanonicalDateOnlyDueOnInsertAndPatch() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        try await collectionStore.saveCollections([collection], for: source.id)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12NoonUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12)))
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))
        let dec13AfternoonUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15)))
        let dec13MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0)))

        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-due","etag":"\"v1\"","title":"Submit VAT","due":"2026-12-12T00:00:00.000Z","position":"0001"}"#
            ),
            .response(
                200,
                body: #"{"id":"g-due","etag":"\"v2\"","title":"Submit VAT","due":"2026-12-13T00:00:00.000Z","position":"0001"}"#
            ),
            .response(
                200,
                body: #"{"id":"g-due","etag":"\"v3\"","title":"Submit VAT","position":"0001"}"#
            ),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: transport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        var draft = Self.task(collectionID: collection.id, title: "Submit VAT")
        draft.due = dec12NoonUTC
        draft.dueIsDateOnly = false

        let created = try await service.create(draft, in: collection, source: source)
        #expect(created.due == dec12MidnightUTC)
        #expect(created.dueIsDateOnly == true)
        #expect(created.isDueDateOnly == true)

        var patchTarget = created
        patchTarget.due = dec13AfternoonUTC
        patchTarget.dueIsDateOnly = false
        let patched = try await service.update(patchTarget, in: collection, source: source)
        #expect(patched.due == dec13MidnightUTC)
        #expect(patched.dueIsDateOnly == true)
        #expect(patched.isDueDateOnly == true)

        var clearDueTarget = patched
        clearDueTarget.due = nil
        clearDueTarget.dueIsDateOnly = false
        let cleared = try await service.update(clearDueTarget, in: collection, source: source)
        #expect(cleared.due == nil)
        #expect(cleared.dueIsDateOnly == false)
        #expect(cleared.isDueDateOnly == false)
    }

    @Test(
        "Google writes preserve selected local calendar day in PST across online, offline create/patch/move, and cross-list move"
    )
    func serviceGooglePreservesLocalCalendarDayWestOfUTC() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        var listA = Self.collection(providerKey: "list-a")
        listA.kind = .tasks
        var listB = Self.collection(providerKey: "list-b")
        listB.kind = .tasks
        try await collectionStore.saveCollections([listA, listB], for: source.id)

        let laTZ = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var la = Calendar(identifier: .gregorian)
        la.timeZone = laTZ
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // Dec 12 17:00 PST == Dec 13 01:00 UTC — must encode as Dec 12, never Dec 13.
        let dec12At1700PST = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17)))
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        let offlineQueue = PIMOfflineWriteQueue.inMemory(now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let offlineService = PIMTaskWriteService(
            coordinator: PIMSourceCoordinator(
                store: sourceStore,
                credentials: credentials,
                localData: InMemoryLocalDataStore(),
                offlineWriteQueue: offlineQueue
            ),
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleWriter: GoogleTaskWriter(transport: { _ in throw URLError(.notConnectedToInternet) }),
            davWriter: PIMDAVTaskWriter(transport: { _ in fatalError("unexpected DAV") }),
            offlineQueue: offlineQueue,
            googleAccessToken: { _ in "token" },
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            localTimeZone: { laTZ }
        )

        // 1. Offline create with Dec 12 17:00 PST -> Dec 12 midnight UTC (not Dec 13).
        var newTask = Self.task(collectionID: listA.id, title: "PST create")
        newTask.due = dec12At1700PST
        newTask.dueIsDateOnly = false
        let offlineCreated = try await offlineService.create(newTask, in: listA, source: source)
        #expect(offlineCreated.due == dec12MidnightUTC)
        #expect(offlineCreated.dueIsDateOnly == true)

        // 2. Offline in-list move on pending key with Dec 12 17:00 PST -> Dec 12 midnight UTC.
        var pendingMoveInput = offlineCreated
        pendingMoveInput.due = dec12At1700PST
        pendingMoveInput.dueIsDateOnly = false
        let offlinePendingMoved = try await offlineService.move(
            pendingMoveInput,
            in: listA,
            source: source,
            parent: "g-parent",
            previous: nil
        )
        #expect(offlinePendingMoved.due == dec12MidnightUTC)
        #expect(offlinePendingMoved.dueIsDateOnly == true)

        // 3. Offline patch & offline in-list move & offline cross-list move on synced task (transport error catch).
        let syncedTask = PIMTask(
            id: PIMTask.makeID(collectionID: listA.id, providerItemKey: "g-synced"),
            sourceID: source.id,
            collectionID: listA.id,
            providerItemKey: "g-synced",
            providerVersion: "\"v1\"",
            uid: "g-synced",
            title: "Synced task",
            due: dec12At1700PST,
            dueIsDateOnly: false,
            status: .needsAction
        )
        try await taskStore.saveTasks([syncedTask], for: source.id, collectionID: listA.id)

        let offlinePatched = try await offlineService.update(syncedTask, in: listA, source: source)
        #expect(offlinePatched.due == dec12MidnightUTC)
        #expect(offlinePatched.dueIsDateOnly == true)

        let offlineCatchMoved = try await offlineService.move(
            syncedTask,
            in: listA,
            source: source,
            parent: "g-parent-2",
            previous: nil
        )
        #expect(offlineCatchMoved.due == dec12MidnightUTC)
        #expect(offlineCatchMoved.dueIsDateOnly == true)

        let offlineCrossMoved = try await offlineService.move(
            syncedTask,
            to: listB,
            in: listA,
            source: source
        )
        #expect(offlineCrossMoved.due == dec12MidnightUTC)
        #expect(offlineCrossMoved.dueIsDateOnly == true)

        let queuedOps = try await offlineQueue.allPendingWrites()
        #expect(queuedOps.count == 5)
        for op in queuedOps {
            switch op.payload {
            case .createTask(let task, _), .updateTask(let task, _), .moveTask(let task, _, _, _),
                 .moveTaskCollection(let task, _, _):
                #expect(task.due == dec12MidnightUTC)
                #expect(task.dueIsDateOnly == true)
            default:
                break
            }
        }

        // 4. Online Google insert sends Dec 12 (not Dec 13), and renaming an existing floating Dec 12 task keeps Dec 12 in PST.
        let onlineTransport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-online","etag":"\"v1\"","title":"PST online","due":"2026-12-12T00:00:00.000Z"}"#
            ),
            .response(
                200,
                body: #"{"id":"g-online","etag":"\"v2\"","title":"PST renamed","due":"2026-12-12T00:00:00.000Z"}"#
            ),
        ])
        let onlineService = PIMTaskWriteService(
            coordinator: PIMSourceCoordinator(
                store: sourceStore,
                credentials: credentials,
                localData: InMemoryLocalDataStore()
            ),
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleWriter: GoogleTaskWriter(transport: { try await onlineTransport.send($0) }),
            davWriter: PIMDAVTaskWriter(transport: { _ in fatalError("unexpected DAV") }),
            googleAccessToken: { _ in "token" },
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            localTimeZone: { laTZ }
        )
        let onlineCreated = try await onlineService.create(newTask, in: listA, source: source)
        let insertBody = onlineTransport.requests.first?.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        #expect(insertBody?["due"] as? String == "2026-12-12T00:00:00.000Z")
        #expect(onlineCreated.due == dec12MidnightUTC)
        #expect(onlineCreated.dueIsDateOnly == true)

        var renameTask = onlineCreated
        renameTask.title = "PST renamed"
        let onlineRenamed = try await onlineService.update(renameTask, in: listA, source: source)
        let patchBody = onlineTransport.requests.last?.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        #expect(patchBody?["due"] as? String == "2026-12-12T00:00:00.000Z")
        #expect(onlineRenamed.due == dec12MidnightUTC)
        #expect(onlineRenamed.dueIsDateOnly == true)
    }

    @Test("Google in-list move adopts canonical midnight-UTC due, dueIsDateOnly, and fresh rawPayload")
    func serviceGoogleInListMoveAdoptsCanonicalDueAndPayload() async throws {
        let sourceStore = InMemorySourceStore()
        let collectionStore = InMemoryCollectionStore()
        let taskStore = InMemoryTaskStore()
        let credentials = InMemoryCredentialStore()
        let source = Self.source(provider: .google)
        try await sourceStore.save(source)
        var collection = Self.collection(providerKey: "list-1")
        collection.kind = .tasks
        try await collectionStore.saveCollections([collection], for: source.id)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12NoonUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12)))
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        var task = Self.task(collectionID: collection.id, providerItemKey: "g-move-1", etag: "\"v1\"")
        task.due = dec12NoonUTC
        task.dueIsDateOnly = false
        task.rawPayload = #"{"id":"g-move-1","title":"Stale"}"#
        try await taskStore.saveTasks([task], for: source.id, collectionID: collection.id)

        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: #"{"id":"g-move-1","etag":"\"v2\"","title":"Buy milk","due":"2026-12-12T00:00:00.000Z","position":"0002","parent":"g-p"}"#
            ),
        ])
        let service = Self.makeService(
            sourceStore: sourceStore,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: credentials,
            googleTransport: transport,
            davTransport: ScriptedTransport(steps: []),
            googleAccessToken: { _ in "token" }
        )

        let moved = try await service.move(
            task,
            in: collection,
            source: source,
            parent: "g-p",
            previous: nil
        )
        #expect(moved.due == dec12MidnightUTC)
        #expect(moved.dueIsDateOnly == true)
        #expect(moved.isDueDateOnly == true)
        #expect(moved.rawPayload?.contains("2026-12-12T00:00:00.000Z") == true)
        let cached = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        #expect(cached.first?.due == dec12MidnightUTC)
        #expect(cached.first?.dueIsDateOnly == true)
        #expect(cached.first?.rawPayload?.contains("2026-12-12T00:00:00.000Z") == true)
    }

    @Test(
        "Google in-list move omitting due clears obsolete deadline online and on offline replay, and follow-up rename sends null due"
    )
    func serviceGoogleInListMoveOmittingDueClearsObsoleteDeadline() async throws {
        for tzID in ["America/Los_Angeles", "Europe/Oslo"] {
            let tz = try #require(TimeZone(identifier: tzID))
            let sourceStore = InMemorySourceStore()
            let collectionStore = InMemoryCollectionStore()
            let taskStore = InMemoryTaskStore()
            let credentials = InMemoryCredentialStore()
            let source = Self.source(provider: .google)
            try await sourceStore.save(source)
            var collection = Self.collection(providerKey: "list-1")
            collection.kind = .tasks
            try await collectionStore.saveCollections([collection], for: source.id)

            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

            var task = Self.task(collectionID: collection.id, providerItemKey: "g-clear", etag: "\"v1\"")
            task.due = dec12MidnightUTC
            task.dueIsDateOnly = true
            task.rawPayload = #"{"id":"g-clear","title":"Buy milk","due":"2026-12-12T00:00:00.000Z"}"#
            try await taskStore.saveTasks([task], for: source.id, collectionID: collection.id)

            // 1. Online move whose canonical Google Task response omits `due`, followed by rename.
            let onlineTransport = ScriptedTransport(steps: [
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v2\"","title":"Buy milk","position":"0002","parent":"g-p"}"#
                ),
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v3\"","title":"Buy oat milk","position":"0002","parent":"g-p"}"#
                ),
            ])
            let onlineService = PIMTaskWriteService(
                coordinator: PIMSourceCoordinator(
                    store: sourceStore,
                    credentials: credentials,
                    localData: InMemoryLocalDataStore()
                ),
                collectionStore: collectionStore,
                taskStore: taskStore,
                credentials: credentials,
                googleWriter: GoogleTaskWriter(transport: { try await onlineTransport.send($0) }),
                davWriter: PIMDAVTaskWriter(transport: { _ in fatalError("unexpected DAV") }),
                googleAccessToken: { _ in "token" },
                now: { Date(timeIntervalSince1970: 1_800_000_000) },
                localTimeZone: { tz }
            )
            let moved = try await onlineService.move(
                task,
                in: collection,
                source: source,
                parent: "g-p",
                previous: nil
            )
            #expect(moved.due == nil)
            #expect(moved.dueIsDateOnly == false)
            #expect(moved.isDueDateOnly == false)

            var renamed = moved
            renamed.title = "Buy oat milk"
            let savedRename = try await onlineService.update(renamed, in: collection, source: source)
            #expect(savedRename.due == nil)
            #expect(savedRename.dueIsDateOnly == false)
            let patchBody = onlineTransport.requests.last?.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            #expect(patchBody?["due"] is NSNull)

            // 2. Offline move + offline title-only rename queued before reconnecting:
            //    move response omits `due`, and replayed rename must send `"due": null` (never restoring Dec 12).
            try await taskStore.saveTasks([task], for: source.id, collectionID: collection.id)
            let queue = PIMOfflineWriteQueue.inMemory(now: { Date(timeIntervalSince1970: 1_800_000_000) })
            let offlineCoordinator = PIMSourceCoordinator(
                store: sourceStore,
                credentials: credentials,
                localData: InMemoryLocalDataStore(),
                offlineWriteQueue: queue
            )
            let replayTransport = ScriptedTransport(steps: [
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v4\"","title":"Buy milk","position":"0003","parent":"g-p2"}"#
                ),
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v5\"","title":"Buy almond milk","position":"0003","parent":"g-p2"}"#
                ),
            ])
            let offlineToggle = OfflineFlag()
            let replayService = PIMTaskWriteService(
                coordinator: offlineCoordinator,
                collectionStore: collectionStore,
                taskStore: taskStore,
                credentials: credentials,
                googleWriter: GoogleTaskWriter(transport: { req in
                    if offlineToggle.isOffline {
                        throw URLError(.notConnectedToInternet)
                    }
                    return try await replayTransport.send(req)
                }),
                davWriter: PIMDAVTaskWriter(transport: { _ in fatalError("unexpected DAV") }),
                offlineQueue: queue,
                googleAccessToken: { _ in "token" },
                now: { Date(timeIntervalSince1970: 1_800_000_000) },
                localTimeZone: { tz }
            )
            let offlineMoved = try await replayService.move(
                task,
                in: collection,
                source: source,
                parent: "g-p2",
                previous: nil
            )
            var offlineRenamed = offlineMoved
            offlineRenamed.title = "Buy almond milk"
            _ = try await replayService.update(offlineRenamed, in: collection, source: source)

            offlineToggle.setOffline(false)
            let replayer = PIMOfflineWriteReplayer(
                queue: queue,
                coordinator: offlineCoordinator,
                taskWriteService: replayService
            )
            _ = await replayer.replayAllPendingWrites()
            #expect(replayTransport.requests.count == 2)
            let replayedPatchBody = replayTransport.requests.last?.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            #expect(replayedPatchBody?["title"] as? String == "Buy almond milk")
            #expect(replayedPatchBody?["due"] is NSNull)
            let replayedCached = try await taskStore.tasks(for: source.id, collectionID: collection.id)
            #expect(replayedCached.first?.title == "Buy almond milk")
            #expect(replayedCached.first?.due == nil)
            #expect(replayedCached.first?.dueIsDateOnly == false)
            #expect(replayedCached.first?.isDueDateOnly == false)

            // 3. Offline move + explicit deadline edit queued before reconnecting:
            //    even when move omits `due`, the explicit user deadline edit still sends the new date.
            try await taskStore.saveTasks([task], for: source.id, collectionID: collection.id)
            let dec15MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
            let editQueue = PIMOfflineWriteQueue.inMemory(now: { Date(timeIntervalSince1970: 1_800_000_000) })
            let editCoordinator = PIMSourceCoordinator(
                store: sourceStore,
                credentials: credentials,
                localData: InMemoryLocalDataStore(),
                offlineWriteQueue: editQueue
            )
            let editTransport = ScriptedTransport(steps: [
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v6\"","title":"Buy milk","position":"0004","parent":"g-p3"}"#
                ),
                .response(
                    200,
                    body: #"{"id":"g-clear","etag":"\"v7\"","title":"Buy milk","due":"2026-12-15T00:00:00.000Z","position":"0004","parent":"g-p3"}"#
                ),
            ])
            let editOfflineToggle = OfflineFlag()
            let editService = PIMTaskWriteService(
                coordinator: editCoordinator,
                collectionStore: collectionStore,
                taskStore: taskStore,
                credentials: credentials,
                googleWriter: GoogleTaskWriter(transport: { req in
                    if editOfflineToggle.isOffline {
                        throw URLError(.notConnectedToInternet)
                    }
                    return try await editTransport.send(req)
                }),
                davWriter: PIMDAVTaskWriter(transport: { _ in fatalError("unexpected DAV") }),
                offlineQueue: editQueue,
                googleAccessToken: { _ in "token" },
                now: { Date(timeIntervalSince1970: 1_800_000_000) },
                localTimeZone: { tz }
            )
            let movedForEdit = try await editService.move(
                task,
                in: collection,
                source: source,
                parent: "g-p3",
                previous: nil
            )
            var explicitDueEdit = movedForEdit
            explicitDueEdit.due = dec15MidnightUTC
            explicitDueEdit.dueIsDateOnly = true
            _ = try await editService.update(explicitDueEdit, in: collection, source: source)

            editOfflineToggle.setOffline(false)
            let editReplayer = PIMOfflineWriteReplayer(
                queue: editQueue,
                coordinator: editCoordinator,
                taskWriteService: editService
            )
            _ = await editReplayer.replayAllPendingWrites()
            let explicitPatchBody = editTransport.requests.last?.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            #expect(explicitPatchBody?["due"] as? String == "2026-12-15T00:00:00.000Z")
            let editedCached = try await taskStore.tasks(for: source.id, collectionID: collection.id)
            #expect(editedCached.first?.due == dec15MidnightUTC)
            #expect(editedCached.first?.dueIsDateOnly == true)
        }
    }

    @Test(
        "PIMTask equality and hashing compare effective isDueDateOnly across legacy payloads, explicit timed copies, and Codable round-trips"
    )
    func taskEqualityAndHashReflectEffectiveDueDateOnlySemantics() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))
        let syncedAt = Date(timeIntervalSince1970: 1_800_000_000)

        let vtodoRaw = """
        BEGIN:VCALENDAR\r
        VERSION:2.0\r
        BEGIN:VTODO\r
        UID:legacy-vtodo-1\r
        SUMMARY:VAT filing\r
        DUE;VALUE=DATE:20261212\r
        END:VTODO\r
        END:VCALENDAR
        """
        let googleRaw = #"{"id":"g-legacy","title":"VAT filing","due":"2026-12-12T00:00:00.000Z"}"#

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for (uid, rawPayload) in [("legacy-vtodo-1", vtodoRaw), ("g-legacy", googleRaw)] {
            // Simulate a legacy cached task decoded without the `dueIsDateOnly` JSON key.
            let legacyJSON: [String: Any] = [
                "id": "col|\(uid)",
                "sourceID": "src-1",
                "collectionID": "col",
                "providerItemKey": uid,
                "uid": uid,
                "title": "VAT filing",
                "due": dec12MidnightUTC.timeIntervalSinceReferenceDate,
                "status": "needsAction",
                "links": [],
                "rawPayload": rawPayload,
                "syncedAt": syncedAt.timeIntervalSinceReferenceDate,
            ]
            let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
            let legacy = try decoder.decode(PIMTask.self, from: legacyData)
            #expect(legacy.dueIsDateOnly == false)
            #expect(legacy.isDueDateOnly == true)

            // Explicitly convert to a timed task at the exact same UTC midnight instant.
            var timed = legacy
            timed.dueIsDateOnly = false
            #expect(timed.isDueDateOnly == false)

            // Effective deadline semantics differ -> must NOT compare equal.
            #expect(legacy != timed)
            #expect(Set([legacy, timed]).count == 2)

            // Encoding and decoding the legacy floating task must preserve equality and hash.
            let roundTrippedLegacy = try decoder.decode(PIMTask.self, from: encoder.encode(legacy))
            #expect(roundTrippedLegacy.isDueDateOnly == true)
            #expect(roundTrippedLegacy == legacy)
            #expect(roundTrippedLegacy.hashValue == legacy.hashValue)
            #expect(roundTrippedLegacy != timed)

            // Encoding and decoding the explicitly timed task must preserve equality and hash.
            let roundTrippedTimed = try decoder.decode(PIMTask.self, from: encoder.encode(timed))
            #expect(roundTrippedTimed.isDueDateOnly == false)
            #expect(roundTrippedTimed == timed)
            #expect(roundTrippedTimed.hashValue == timed.hashValue)
            #expect(roundTrippedTimed != legacy)
        }
    }

    private final class OfflineFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var offline = true

        var isOffline: Bool {
            lock.withLock { offline }
        }

        func setOffline(_ value: Bool) {
            lock.withLock { offline = value }
        }
    }
}
