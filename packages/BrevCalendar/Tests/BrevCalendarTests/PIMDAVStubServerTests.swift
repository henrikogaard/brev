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
#if os(macOS)
@testable import BrevCalendar
import Foundation
import Testing

/// Runs the DAV code over real sockets against `scripts/stub-dav-server.py`. Opt in, since it needs Python:
///
///     BREV_DAV_STUB=1 swift test --package-path packages/BrevCalendar --filter PIMDAVStubServer
@Suite(
    "PIMDAVStubServer", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: ProcessInfo.processInfo.environment["BREV_DAV_STUB"] == "1")
)
struct PIMDAVStubServerTests {
    @Test("a wrong password is reported as one, and discovery finds every calendar")
    func connect() async throws {
        let server = try StubServer()
        await #expect(throws: PIMDAVConnectError.authenticationRequired) {
            try await Client(server, .calendar, password: "wrong")
        }
        let client = try await Client(server, .calendar)
        #expect(client.collections.map(\.displayName).sorted() == ["Stub Calendar", "work"])
    }

    @Test("a source works again once the right password follows a wrong one")
    func reconnect() async throws {
        let client = try await Client(StubServer(), .calendar)
        let coordinator = client.coordinator
        try await coordinator.markStatus(.authenticationRequired, for: client.source.id)
        await #expect(throws: PIMDAVConnectError.authenticationRequired) {
            try await coordinator.reconnect(
                sourceID: client.source.id, credential: .basic(username: "user", password: "wrong")
            )
        }
        #expect(try await coordinator.source(id: client.source.id)?.status == .authenticationRequired)
        let source = try await coordinator.reconnect(
            sourceID: client.source.id, credential: .basic(username: "user", password: "synthetic")
        )
        #expect(source.status == .ready)
        #expect(source.enabledCapabilities == client.source.enabledCapabilities)
        _ = try await client.events.create(client.event(), in: client.main, source: source)
        #expect(try await client.syncedEvents().map(\.summary) == ["Lunch"])
    }

    @Test("a secure address of a server without TLS fails within 15 seconds")
    func noTLS() async throws {
        let server = try StubServer()
        let address = server.url.absoluteString.replacingOccurrences(of: "http://", with: "https://")
        let started = ContinuousClock.now
        await #expect(throws: PIMDAVConnectError.tlsValidationFailed) {
            try await PIMDAVClient().validate(
                endpoint: .manual(#require(URL(string: address))), kind: .calendar,
                credential: .basic(username: "user", password: "synthetic")
            )
        }
        #expect(started.duration(to: .now) < .seconds(15))
        #expect(try await !server.get("/__control/log").contains("PROPFIND"))
    }

    @Test("an event is created, edited, protected against another client and deleted")
    func event() async throws {
        let client = try await Client(StubServer(), .calendar)
        _ = try await client.events.create(client.event(), in: client.main, source: client.source)
        var event = try #require(await client.syncedEvents().first)
        #expect(event.summary == "Lunch")
        event.summary = "Late lunch"
        event = try await client.events.update(event, in: client.main, source: client.source)

        let path = try #require(URL(string: event.providerItemKey)).path
        let theirs = try await client.server.get(path).replacingOccurrences(of: "Late lunch", with: "Their lunch")
        try await client.server.control("add", ["href": path, "body": theirs])
        event.summary = "My lunch"
        await #expect(throws: PIMEventWriteService.WriteError.conflict) {
            try await client.events.update(event, in: client.main, source: client.source)
        }
        event = try #require(await client.syncedEvents().first)
        #expect(event.summary == "Their lunch")
        try await client.events.delete(event, in: client.main, source: client.source)
        #expect(try await client.server.get(path) == "not found\n")
    }

    @Test("editing a series keeps the changed occurrence and the alarm another client set")
    func series() async throws {
        let client = try await Client(StubServer(), .calendar)
        let path = "/cal/u/main/standup.ics"
        try await client.server.control("add", ["href": path, "body": Self.series])
        let events = try await client.syncedEvents()
        var master = try #require(events.first { $0.recurrenceID == nil })
        master.summary = "Daily standup"
        _ = try await client.events.update(master, in: client.main, source: client.source)
        #expect(try await client.server.get(path).contains("SUMMARY:Daily standup"))
        for line in ["SUMMARY:Standup with guests", "RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=20", "TRIGGER:-PT10M"] {
            #expect(try await client.server.get(path).contains(line))
        }
        #expect(try await client.syncedEvents().count == events.count)
    }

    @Test("a task moves to another list, and a contact is created, edited and deleted")
    func taskAndContact() async throws {
        let server = try StubServer()
        let client = try await Client(server, .tasks)
        let task = try await client.tasks.create(client.task(), in: client.main, source: client.source)
        let work = try #require(client.collections.first { $0.displayName == "work" })
        _ = try await client.tasks.move(task, to: work, in: client.main, source: client.source)
        _ = try await client.taskSync.syncNow(sourceID: client.source.id)
        #expect(try await client.taskStore.tasks(for: client.source.id).map(\.collectionID) == [work.id])

        let book = try await Client(server, .contacts)
        var contact = try await book.contacts.create(book.contact(), in: book.main, source: book.source)
        contact.familyName = "Hansen"
        contact = try await book.contacts.update(contact, source: book.source)
        _ = try await book.contactSync.syncNow(sourceID: book.source.id)
        #expect(try await book.contactStore.contacts(for: book.source.id).map(\.familyName) == ["Hansen"])
        try await book.contacts.delete(contact, source: book.source)
        #expect(try await server.itemCount(in: "/card/u/main/") == 0)
    }

    @Test("an expired sync cursor leads to a full sync")
    func expiredCursor() async throws {
        let client = try await Client(StubServer(), .calendar)
        #expect(try await client.syncedEvents().isEmpty)
        try await client.server.control("expire-sync")
        try await client.server.control("add", ["href": "/cal/u/main/standup.ics", "body": Self.series])
        #expect(try await !client.syncedEvents().isEmpty)
    }

    @Test("a create with a lost answer is saved once", arguments: [PIMSourceKind.calendar, .tasks, .contacts])
    func lostResponse(kind: PIMSourceKind) async throws {
        let client = try await Client(StubServer(), kind)
        try await client.server.control("drop-next")
        switch kind {
        case .calendar: _ = try await client.events.create(client.event(), in: client.main, source: client.source)
        case .tasks: _ = try await client.tasks.create(client.task(), in: client.main, source: client.source)
        case .contacts: _ = try await client.contacts.create(client.contact(), in: client.main, source: client.source)
        }
        switch kind {
        case .calendar: _ = await client.events.replayPendingWrites(for: client.source.id)
        case .tasks: _ = await client.tasks.replayPendingWrites(for: client.source.id)
        case .contacts: _ = await client.contacts.replayPendingWrites(for: client.source.id)
        }
        #expect(try await client.queue.allPendingWrites().isEmpty)
        #expect(try await client.queue.allConflicts().isEmpty)
        #expect(try await client.server.itemCount(in: kind == .contacts ? "/card/u/main/" : "/cal/u/main/") == 1)
        #expect(try await client.server.get("/__control/log").contains("(dropped)"))
    }

    // MARK: - Fixture

    static let series = """
    BEGIN:VCALENDAR
    VERSION:2.0
    PRODID:-//Other client//EN
    BEGIN:VEVENT
    UID:standup@example.com
    DTSTAMP:20270101T080000Z
    DTSTART:20270104T080000Z
    DTEND:20270104T081500Z
    RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=20
    SUMMARY:Standup
    BEGIN:VALARM
    ACTION:DISPLAY
    DESCRIPTION:Standup
    TRIGGER:-PT10M
    END:VALARM
    END:VEVENT
    BEGIN:VEVENT
    UID:standup@example.com
    DTSTAMP:20270101T080000Z
    RECURRENCE-ID:20270106T080000Z
    DTSTART:20270106T090000Z
    DTEND:20270106T091500Z
    SUMMARY:Standup with guests
    END:VEVENT
    END:VCALENDAR

    """.replacingOccurrences(of: "\n", with: "\r\n")

    /// The stub on a free loopback port, stopped with the last reference.
    private final class StubServer: PIMDAVTestServer, @unchecked Sendable {
        let url: URL
        let user = "user"
        let password = "synthetic"
        private let process = Process()
        private let session = URLSession(configuration: .ephemeral)

        init() throws {
            let script = (0 ..< 5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
                .appendingPathComponent("scripts/stub-dav-server.py")
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [
                "python3", script.path, "--port", "0", "--auth", "user:synthetic", "--extra-calendar", "work",
            ]
            process.standardOutput = output
            try process.run()
            let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            // The stub logs every request. A full pipe would stop it.
            output.fileHandleForReading.readabilityHandler = { _ = $0.availableData }
            let address = line.split(whereSeparator: \.isWhitespace).last { $0.hasPrefix("http://127.0.0.1:") }
            url = try #require(address.flatMap { URL(string: String($0)) })
        }

        deinit { process.terminate() }

        func control(_ name: String, _ body: [String: String] = [:]) async throws {
            var request = URLRequest(url: url.appendingPathComponent("__control/" + name))
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await session.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
        }

        func get(_ path: String) async throws -> String {
            try await String(decoding: send("GET", path), as: UTF8.self)
        }

        func itemCount(in collection: String) async throws -> Int {
            let body = try await String(decoding: send("PROPFIND", collection), as: UTF8.self)
            // The first response describes the collection itself.
            return body.components(separatedBy: "<d:response>").count - 2
        }

        private func send(_ method: String, _ path: String) async throws -> Data {
            var request = URLRequest(url: url.appendingPathComponent(path))
            if path.hasSuffix("/") { request.url = URL(string: url.absoluteString + path) }
            request.httpMethod = method
            request.setValue("1", forHTTPHeaderField: "Depth")
            request.setValue(
                CalDAVCredential.basic(username: "user", password: "synthetic").authorizationHeaderValue,
                forHTTPHeaderField: "Authorization"
            )
            return try await session.data(for: request).0
        }
    }

    /// One connected source with the transports the app uses.
    struct Client<Server: PIMDAVTestServer> {
        let server: Server
        let localData: FilePIMSourceLocalDataStore
        let queue = PIMOfflineWriteQueue.inMemory()
        let coordinator: PIMSourceCoordinator
        let source: PIMSource
        let collections: [PIMCollection]
        let main: PIMCollection
        let eventStore: JSONPIMEventStore
        let taskStore: JSONPIMTaskStore
        let contactStore: JSONPIMContactStore
        let events: PIMEventWriteService
        let tasks: PIMTaskWriteService
        let contacts: PIMContactWriteService
        let eventSync: PIMEventSyncService
        let taskSync: PIMTaskSyncService
        let contactSync: PIMContactSyncService

        init(_ server: Server, _ kind: PIMSourceKind, password: String? = nil) async throws {
            self.server = server
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            localData = FilePIMSourceLocalDataStore(rootURL: root)
            let credentials = InMemoryCalDAVCredentialStore()
            coordinator = PIMSourceCoordinator(
                store: JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json")),
                credentials: credentials, localData: localData, offlineWriteQueue: queue
            )
            source = try await coordinator.connectDAVSource(
                kind: kind, endpoint: .manual(server.url), displayName: "Stub",
                credential: .basic(username: server.user, password: password ?? server.password),
                syncEnabled: true, writeEnabled: true
            )
            let store = JSONPIMCollectionStore(localDataStore: localData)
            collections = try await PIMCollectionService(coordinator: coordinator, store: store, credentials: credentials)
                .refreshCollections(for: source.id)
            main = try #require(collections.first { !$0.isReadOnly })
            eventStore = JSONPIMEventStore(localDataStore: localData)
            taskStore = JSONPIMTaskStore(localDataStore: localData)
            contactStore = JSONPIMContactStore(localDataStore: localData)
            events = PIMEventWriteService(
                coordinator: coordinator, collectionStore: store, eventStore: eventStore, credentials: credentials,
                offlineQueue: queue
            )
            tasks = PIMTaskWriteService(
                coordinator: coordinator, collectionStore: store, taskStore: taskStore, credentials: credentials,
                offlineQueue: queue
            )
            contacts = PIMContactWriteService(
                coordinator: coordinator, contactStore: contactStore, credentials: credentials, offlineQueue: queue
            )
            eventSync = PIMEventSyncService(
                coordinator: coordinator, collectionStore: store, eventStore: eventStore,
                cursorStore: JSONPIMSyncCursorStore(localDataStore: localData), credentials: credentials
            )
            taskSync = PIMTaskSyncService(
                coordinator: coordinator, collectionStore: store, taskStore: taskStore,
                cursorStore: JSONPIMSyncCursorStore(localDataStore: localData), credentials: credentials
            )
            contactSync = PIMContactSyncService(
                coordinator: coordinator, collectionStore: store, contactStore: contactStore,
                cursorStore: JSONPIMContactSyncCursorStore(localDataStore: localData), credentials: credentials
            )
        }

        func syncedEvents() async throws -> [PIMEvent] {
            _ = try await eventSync.syncNow(sourceID: source.id)
            return try await eventStore.events(for: source.id, collectionID: main.id)
        }

        func event() -> PIMEvent {
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            return PIMEvent(
                id: "draft", sourceID: source.id, collectionID: main.id, providerItemKey: "draft",
                summary: "Lunch", start: start, end: start.addingTimeInterval(3600)
            )
        }

        func task() -> PIMTask {
            PIMTask(id: "draft", sourceID: source.id, collectionID: main.id, providerItemKey: "draft", title: "Buy milk")
        }

        func contact() -> PIMContact {
            PIMContact(
                id: "draft", sourceID: source.id, collectionID: main.id, providerItemKey: "draft",
                displayName: "Kari Nordmann", givenName: "Kari", familyName: "Nordmann"
            )
        }
    }
}

/// A server for `PIMDAVStubServerTests.Client`, and an account on it.
protocol PIMDAVTestServer {
    var url: URL { get }
    var user: String { get }
    var password: String { get }
}
#endif
