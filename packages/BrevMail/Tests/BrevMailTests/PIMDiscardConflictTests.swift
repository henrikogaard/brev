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

/// Discard must undo a rejected offline change in the cache as well as in the
/// queue. Each test syncs from a server, changes an item offline, lets the
/// server refuse the change and compares the cache after Discard.
@Suite("PIM discard restores the server copy")
@MainActor
struct PIMDiscardConflictTests {
    enum Provider: CaseIterable {
        case google, dav
    }

    enum Change: CaseIterable {
        case create, edit, delete
    }

    // MARK: - Server

    /// Answers reads and refuses every write, until told to accept changes to the Google contact.
    private actor Server: PIMDAVTransport {
        enum Writes {
            case refused, photoLost, accepted
        }

        private let kind: PIMSourceKind
        private var isOnline = true
        private var hasItem = true
        private var writes = Writes.refused
        /// The contact photo that was uploaded.
        private(set) var photo: Data?

        init(kind: PIMSourceKind) {
            self.kind = kind
        }

        func setOnline(_ online: Bool) { isOnline = online }

        func removeItem() { hasItem = false }

        func setWrites(_ writes: Writes) { self.writes = writes }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard isOnline else { throw URLError(.notConnectedToInternet) }
            let url = try #require(request.url)
            switch request.httpMethod {
            case "GET":
                return respond(url, google(url))
            case "REPORT":
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                return respond(url, (207, multistatus(for: body)))
            case "PATCH" where writes != .refused:
                let person = Self.googleItem[kind] ?? ""
                guard url.lastPathComponent.hasSuffix("ContactPhoto") else { return respond(url, (200, person)) }
                if writes == .photoLost { throw URLError(.timedOut) }
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                photo = (body?["photoBytes"] as? String).flatMap { Data(base64Encoded: $0) }
                return respond(url, (200, #"{"person":\#(person)}"#))
            default:
                return respond(url, (400, #"{"error":{"code":400,"message":"Rejected"}}"#))
            }
        }

        private func respond(_ url: URL, _ reply: (Int, String)) -> (Data, HTTPURLResponse) {
            (Data(reply.1.utf8), HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: nil, headerFields: nil)!)
        }

        private func google(_ url: URL) -> (Int, String) {
            let query = url.query ?? ""
            // An incremental feed never repeats an unchanged item.
            let isIncremental = query.contains("syncToken=") || query.contains("updatedMin=")
            let items = hasItem && !isIncremental ? Self.googleItem[kind] ?? "" : ""
            switch url.lastPathComponent {
            case "events", "tasks":
                return (200, #"{"items":[\#(items)],"nextSyncToken":"next"}"#)
            case "connections":
                return (200, #"{"connections":[\#(items)],"nextSyncToken":"next"}"#)
            default:
                return hasItem ? (200, Self.googleItem[kind] ?? "") : (404, "{}")
            }
        }

        private func multistatus(for body: String) -> String {
            let isIncremental = body.contains("sync-token>") && !body.contains("<d:sync-token></d:sync-token>")
            var responses = ""
            if hasItem, !isIncremental {
                let element = kind == .contacts ? "address-data" : "calendar-data"
                responses = """
                <d:response><d:href>\(Self.href)</d:href><d:propstat><d:prop><d:getetag>"v1"</d:getetag>\
                <c:\(element)>\(Self.davItem[kind] ?? "")</c:\(element)></d:prop>\
                <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
                """
            } else if !hasItem, body.contains("multiget") {
                responses = """
                <d:response><d:href>\(Self.href)</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
                """
            }
            let namespace = kind == .contacts ? "carddav" : "caldav"
            return """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:\(namespace)">\(responses)\
            <d:sync-token>next</d:sync-token></d:multistatus>
            """
        }

        static let href = "https://dav.example.com/home/work/item-1"

        private static let googleItem: [PIMSourceKind: String] = [
            .calendar: #"""
            {"id":"item-1","etag":"\"v1\"","status":"confirmed","iCalUID":"item-1@google.com",
             "summary":"Budget review","start":{"dateTime":"2027-01-15T09:00:00Z"},
             "end":{"dateTime":"2027-01-15T10:00:00Z"}}
            """#,
            .tasks: #"""
            {"id":"item-1","etag":"\"v1\"","title":"Send the budget","status":"needsAction",
             "position":"00000000000000000001","updated":"2027-01-10T08:00:00.000Z"}
            """#,
            .contacts: #"""
            {"resourceName":"people/item-1","etag":"v1",
             "names":[{"displayName":"Ada Lovelace","givenName":"Ada","familyName":"Lovelace"}],
             "emailAddresses":[{"value":"ada@example.com"}]}
            """#,
        ]

        private static let davItem: [PIMSourceKind: String] = [
            .calendar: """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VEVENT
            UID:item-1@example.com
            DTSTAMP:20270101T080000Z
            DTSTART:20270115T090000Z
            DTEND:20270115T100000Z
            SUMMARY:Budget review
            END:VEVENT
            END:VCALENDAR
            """,
            .tasks: """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VTODO
            UID:item-1@example.com
            DTSTAMP:20270101T080000Z
            SUMMARY:Send the budget
            STATUS:NEEDS-ACTION
            END:VTODO
            END:VCALENDAR
            """,
            .contacts: """
            BEGIN:VCARD
            VERSION:3.0
            UID:item-1@example.com
            FN:Ada Lovelace
            N:Lovelace;Ada;;;
            EMAIL:ada@example.com
            END:VCARD
            """,
        ]
    }

    // MARK: - Session

    /// One connected source with the app's file-backed stores.
    private struct Session {
        let server: Server
        let root: URL
        let files: FilePIMSourceLocalDataStore
        let queue = PIMOfflineWriteQueue.inMemory()
        let credentials = InMemoryCalDAVCredentialStore()
        let coordinator: PIMSourceCoordinator
        let collections: JSONPIMCollectionStore
        let source: PIMSource
        let collection: PIMCollection
        let archive: PIMCollection

        init(kind: PIMSourceKind, provider: Provider) async throws {
            server = Server(kind: kind)
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("brev-discard-\(UUID().uuidString)", isDirectory: true)
            files = FilePIMSourceLocalDataStore(rootURL: root.appendingPathComponent("sources", isDirectory: true))
            collections = JSONPIMCollectionStore(localDataStore: files)
            source = PIMSource(
                id: "source",
                kind: kind,
                provider: provider == .google ? .google : (kind == .contacts ? .cardDAV : .calDAV),
                linkedAccountID: provider == .google ? "account" : nil,
                displayName: "Work",
                credentialAccount: provider == .google ? nil : "credential",
                enabledCapabilities: [.read, .write],
                status: .ready
            )
            func list(_ name: String) -> PIMCollection {
                let key = provider == .google ? name : "https://dav.example.com/home/\(name)/"
                return PIMCollection(
                    id: PIMCollection.makeID(sourceID: "source", providerKey: key),
                    sourceID: "source",
                    kind: kind,
                    displayName: name,
                    colorHex: nil,
                    isReadOnly: false,
                    isPrimary: name == "work",
                    supportsSyncToken: true,
                    providerKey: key,
                    providerVersion: nil,
                    // Only the first list has the server's item.
                    isVisible: name == "work"
                )
            }
            collection = list("work")
            archive = list("archive")
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            try await credentials.setCredential(.bearer(token: "token"), for: "credential")
            try await collections.saveCollections([collection, archive], for: source.id)
            coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: files)
        }

        var transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) {
            { [server] in try await server.send($0) }
        }

        func removeFiles() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Events

    @Test("events", arguments: Provider.allCases, Change.allCases)
    func discardEvent(provider: Provider, change: Change) async throws {
        let session = try await Session(kind: .calendar, provider: provider)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.events(for: session.source.id)
        var event = try #require(synced.first)

        await session.server.setOnline(false)
        switch change {
        case .create:
            event = PIMEvent(
                id: "draft", sourceID: session.source.id, collectionID: session.collection.id,
                providerItemKey: "draft", summary: "Lunch", start: event.start, end: event.end
            )
            try await writer.create(event, in: session.collection, source: session.source)
        case .edit:
            event.summary = "Budget review, moved"
            try await writer.update(event, in: session.collection, source: session.source)
        case .delete:
            try await writer.delete(event, in: session.collection, source: session.source)
        }
        #expect(try await store.events(for: session.source.id).map(\.unstamped) != synced.map(\.unstamped))

        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.events(for: session.source.id).map(\.unstamped) == synced.map(\.unstamped))
        #expect(model.conflicts.isEmpty)
        #expect(model.lastError == nil)
    }

    @Test("a discarded occurrence comes back without its marker")
    func discardOccurrenceDelete() async throws {
        let session = try await Session(kind: .calendar, provider: .google)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.events(for: session.source.id)
        let event = try #require(synced.first)

        await session.server.setOnline(false)
        try await writer.deleteOccurrence(
            originalStart: #require(event.start),
            master: event,
            in: session.collection,
            source: session.source
        )
        #expect(try await store.events(for: session.source.id).contains { $0.status == .cancelled })

        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.events(for: session.source.id).map(\.unstamped) == synced.map(\.unstamped))
    }

    @Test("discarding without a connection keeps the change and says why")
    func discardOffline() async throws {
        let session = try await Session(kind: .calendar, provider: .dav)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        var event = try #require(try await store.events(for: session.source.id).first)
        await session.server.setOnline(false)
        event.summary = "Budget review, moved"
        try await writer.update(event, in: session.collection, source: session.source)
        let edited = try await store.events(for: session.source.id)
        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        let conflict = try #require(model.conflicts.first)

        await session.server.setOnline(false)
        await model.discardConflict(conflict, restoringWith: sync)

        #expect(model.conflicts == [conflict])
        #expect(model.lastError?.contains("could not be discarded") == true)
        #expect(try await store.events(for: session.source.id) == edited)

        await session.server.setOnline(true)
        await model.discardConflict(conflict, restoringWith: sync)
        #expect(model.conflicts.isEmpty)
        #expect(model.lastError == nil)
        #expect(try await store.events(for: session.source.id).map(\.summary) == ["Budget review"])
    }

    @Test("an edited event that is gone from the server is removed", arguments: Provider.allCases)
    func discardEditOfRemovedEvent(provider: Provider) async throws {
        let session = try await Session(kind: .calendar, provider: provider)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        var event = try #require(try await store.events(for: session.source.id).first)
        await session.server.setOnline(false)
        event.summary = "Budget review, moved"
        try await writer.update(event, in: session.collection, source: session.source)
        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        await session.server.removeItem()

        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.events(for: session.source.id).isEmpty)
        #expect(model.conflicts.isEmpty)
    }

    @Test("other unsent events stay in the calendar")
    func discardKeepsOtherPendingEvents() async throws {
        let session = try await Session(kind: .calendar, provider: .google)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        var event = try #require(try await store.events(for: session.source.id).first)
        await session.server.setOnline(false)
        event.summary = "Budget review, moved"
        try await writer.update(event, in: session.collection, source: session.source)
        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        await session.server.setOnline(false)
        try await writer.create(
            PIMEvent(
                id: "draft", sourceID: session.source.id, collectionID: session.collection.id,
                providerItemKey: "draft", summary: "Lunch", start: event.start, end: event.end
            ),
            in: session.collection,
            source: session.source
        )
        await session.server.setOnline(true)

        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await Set(store.events(for: session.source.id).map(\.summary)) == ["Budget review", "Lunch"])
        #expect(model.pendingWriteCount == 1)
    }

    @Test("a discarded new series takes its changed occurrences with it")
    func discardSeriesWithChangedOccurrences() async throws {
        let session = try await Session(kind: .calendar, provider: .google)
        defer { session.removeFiles() }
        let (store, sync, writer) = eventServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.events(for: session.source.id)
        let start = try #require(synced.first?.start)
        func draft(_ summary: String, repeats: Bool = false) -> PIMEvent {
            PIMEvent(
                id: summary, sourceID: session.source.id, collectionID: session.collection.id,
                providerItemKey: "draft", summary: summary, start: start, end: start.addingTimeInterval(3600),
                recurrenceRule: repeats ? ICSParser.RecurrenceRule(frequency: .daily) : nil
            )
        }
        await session.server.setOnline(false)
        let series = try await writer.create(draft("Lunch", repeats: true), in: session.collection, source: session.source)
        var moved = series
        moved.summary = "Moved lunch"
        try await writer.updateOccurrence(
            moved, originalStart: start.addingTimeInterval(86400), master: series,
            in: session.collection, source: session.source
        )
        try await writer.deleteOccurrence(
            originalStart: start.addingTimeInterval(2 * 86400), master: series,
            in: session.collection, source: session.source
        )
        let model = CalendarEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        // Another unsent event must stay.
        await session.server.setOnline(false)
        let other = try await writer.create(draft("Dinner"), in: session.collection, source: session.source)
        await session.server.setOnline(true)

        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        let remaining = try await store.events(for: session.source.id)
        #expect(Set(remaining.map(\.id)) == Set(synced.map(\.id) + [other.id]))
        #expect(model.conflicts.isEmpty)
        #expect(model.pendingWriteCount == 1)
    }

    private func eventServices(
        _ session: Session
    ) -> (JSONPIMEventStore, PIMEventSyncService, PIMEventWriteService) {
        let store = JSONPIMEventStore(localDataStore: session.files)
        return (
            store,
            PIMEventSyncService(
                coordinator: session.coordinator,
                collectionStore: session.collections,
                eventStore: store,
                cursorStore: JSONPIMSyncCursorStore(localDataStore: session.files),
                credentials: session.credentials,
                googleSync: GoogleCalendarEventSync(transport: session.server),
                davSync: PIMDAVEventSync(transport: session.server),
                googleAccessToken: { _ in "token" }
            ),
            PIMEventWriteService(
                coordinator: session.coordinator,
                collectionStore: session.collections,
                eventStore: store,
                credentials: session.credentials,
                googleWriter: GoogleCalendarEventWriter(transport: session.transport),
                davWriter: PIMDAVEventWriter(transport: session.transport),
                offlineQueue: session.queue,
                googleAccessToken: { _ in "token" }
            )
        )
    }

    // MARK: - Contacts

    @Test("contacts", arguments: Provider.allCases, Change.allCases)
    func discardContact(provider: Provider, change: Change) async throws {
        let session = try await Session(kind: .contacts, provider: provider)
        defer { session.removeFiles() }
        let (store, sync, writer) = contactServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.contacts(for: session.source.id)
        var contact = try #require(synced.first)

        await session.server.setOnline(false)
        switch change {
        case .create:
            contact = PIMContact(
                id: "draft", sourceID: session.source.id,
                collectionID: provider == .google ? nil : session.collection.id,
                providerItemKey: "draft", displayName: "Grace Hopper", givenName: "Grace", familyName: "Hopper"
            )
            try await writer.create(
                contact,
                in: provider == .google ? nil : session.collection,
                source: session.source
            )
        case .edit:
            contact.note = "Met at the conference"
            try await writer.update(contact, source: session.source)
        case .delete:
            try await writer.delete(contact, source: session.source)
        }
        #expect(try await store.contacts(for: session.source.id).map(\.unstamped) != synced.map(\.unstamped))

        let model = ContactsEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.contacts(for: session.source.id).map(\.unstamped) == synced.map(\.unstamped))
        #expect(model.conflicts.isEmpty)
        #expect(model.lastError == nil)
    }

    @Test("discarding an older change keeps a contact photo that waits")
    func discardKeepsWaitingPhoto() async throws {
        let session = try await Session(kind: .contacts, provider: .google)
        defer { session.removeFiles() }
        let (store, sync, writer) = contactServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        var contact = try #require(try await store.contacts(for: session.source.id).first)
        await session.server.setOnline(false)
        contact.note = "Met at the conference"
        try await writer.update(contact, source: session.source)
        let model = ContactsEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        await session.server.setWrites(.photoLost)
        contact.photoData = Data([1, 2, 3])
        try await writer.update(contact, source: session.source)

        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        let restored = try #require(try await store.contacts(for: session.source.id).first)
        #expect(restored.note == nil)
        #expect(restored.photoData == contact.photoData)
        #expect(model.pendingWriteCount == 1)
        await session.server.setWrites(.accepted)
        await model.replayPendingWrites()
        #expect(await session.server.photo == contact.photoData)
        #expect(model.pendingWriteCount == 0)
        #expect(model.conflicts.isEmpty)
    }

    private func contactServices(
        _ session: Session
    ) -> (JSONPIMContactStore, PIMContactSyncService, PIMContactWriteService) {
        let store = JSONPIMContactStore(localDataStore: session.files)
        return (
            store,
            PIMContactSyncService(
                coordinator: session.coordinator,
                collectionStore: session.collections,
                contactStore: store,
                cursorStore: JSONPIMContactSyncCursorStore(localDataStore: session.files),
                credentials: session.credentials,
                googleSync: GooglePeopleContactSync(transport: session.server),
                davSync: PIMDAVContactSync(transport: session.server),
                googleAccessToken: { _ in "token" }
            ),
            PIMContactWriteService(
                coordinator: session.coordinator,
                contactStore: store,
                credentials: session.credentials,
                googleWriter: GooglePeopleContactWriter(transport: session.transport),
                davWriter: PIMDAVContactWriter(transport: session.transport),
                offlineQueue: session.queue,
                googleAccessToken: { _ in "token" }
            )
        )
    }

    // MARK: - Tasks

    @Test("tasks", arguments: Provider.allCases, Change.allCases)
    func discardTask(provider: Provider, change: Change) async throws {
        let session = try await Session(kind: .tasks, provider: provider)
        defer { session.removeFiles() }
        let (store, sync, writer) = taskServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.tasks(for: session.source.id)
        var task = try #require(synced.first)

        await session.server.setOnline(false)
        switch change {
        case .create:
            task = PIMTask(
                id: "draft", sourceID: session.source.id, collectionID: session.collection.id,
                providerItemKey: "draft", title: "Book a room"
            )
            try await writer.create(task, in: session.collection, source: session.source)
        case .edit:
            task.title = "Send the final budget"
            try await writer.update(task, in: session.collection, source: session.source)
        case .delete:
            try await writer.delete(task, in: session.collection, source: session.source)
        }
        #expect(try await store.tasks(for: session.source.id).map(\.unstamped) != synced.map(\.unstamped))

        let model = TasksEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.tasks(for: session.source.id).map(\.unstamped) == synced.map(\.unstamped))
        #expect(model.conflicts.isEmpty)
        #expect(model.lastError == nil)
    }

    @Test("a discarded move returns the task to its original list")
    func discardTaskMove() async throws {
        let session = try await Session(kind: .tasks, provider: .google)
        defer { session.removeFiles() }
        let (store, sync, writer) = taskServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.tasks(for: session.source.id)
        await session.server.setOnline(false)
        try await writer.move(
            #require(synced.first),
            to: session.archive,
            in: session.collection,
            source: session.source
        )
        #expect(try await store.tasks(for: session.source.id).map(\.collectionID) == [session.archive.id])

        let model = TasksEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        #expect(try await store.tasks(for: session.source.id).map(\.unstamped) == synced.map(\.unstamped))
        #expect(model.conflicts.isEmpty)
    }

    @Test("a discarded new task is gone from the list it was moved to", arguments: Provider.allCases)
    func discardMovedNewTask(provider: Provider) async throws {
        let session = try await Session(kind: .tasks, provider: provider)
        defer { session.removeFiles() }
        let (store, sync, writer) = taskServices(session)
        try await sync.syncNow(sourceID: session.source.id)
        let synced = try await store.tasks(for: session.source.id)
        func draft(_ title: String, in list: PIMCollection) -> PIMTask {
            PIMTask(id: title, sourceID: session.source.id, collectionID: list.id, providerItemKey: "draft", title: title)
        }
        await session.server.setOnline(false)
        let created = try await writer.create(
            draft("Book a room", in: session.collection), in: session.collection, source: session.source
        )
        var moved = try await writer.move(
            created, to: session.archive, in: session.collection, source: session.source
        )
        moved.notes = "For ten people"
        try await writer.update(moved, in: session.archive, source: session.source)
        let model = TasksEditingModel(writeService: writer, coordinator: session.coordinator)
        await session.server.setOnline(true)
        await model.replayPendingWrites()
        // Another unsent task in the same list must stay.
        await session.server.setOnline(false)
        let other = try await writer.create(
            draft("Order food", in: session.archive), in: session.archive, source: session.source
        )
        await session.server.setOnline(true)

        try await model.discardConflict(#require(model.conflicts.first), restoringWith: sync)

        let remaining = try await store.tasks(for: session.source.id)
        #expect(Set(remaining.map(\.id)) == Set(synced.map(\.id) + [other.id]))
        #expect(model.conflicts.isEmpty)
        #expect(model.pendingWriteCount == 1)
    }

    private func taskServices(
        _ session: Session
    ) -> (JSONPIMTaskStore, PIMTaskSyncService, PIMTaskWriteService) {
        let store = JSONPIMTaskStore(localDataStore: session.files)
        return (
            store,
            PIMTaskSyncService(
                coordinator: session.coordinator,
                collectionStore: session.collections,
                taskStore: store,
                cursorStore: JSONPIMSyncCursorStore(localDataStore: session.files),
                credentials: session.credentials,
                googleSync: GoogleTaskSync(transport: session.server),
                davSync: PIMDAVTaskSync(transport: session.server),
                googleAccessToken: { _ in "token" }
            ),
            PIMTaskWriteService(
                coordinator: session.coordinator,
                collectionStore: session.collections,
                taskStore: store,
                credentials: session.credentials,
                googleWriter: GoogleTaskWriter(transport: session.transport),
                davWriter: PIMDAVTaskWriter(transport: session.transport),
                offlineQueue: session.queue,
                googleAccessToken: { _ in "token" }
            )
        )
    }
}

/// Reading an item again changes only the time it was cached and the key
/// order of its stored JSON.
private extension PIMEvent {
    var unstamped: PIMEvent {
        var copy = self
        copy.syncedAt = .distantPast
        copy.rawPayload = copy.rawPayload.map { String($0.sorted()) }
        return copy
    }
}

private extension PIMContact {
    var unstamped: PIMContact {
        var copy = self
        copy.syncedAt = .distantPast
        copy.rawPayload = copy.rawPayload.map { String($0.sorted()) }
        return copy
    }
}

private extension PIMTask {
    var unstamped: PIMTask {
        var copy = self
        copy.syncedAt = .distantPast
        copy.rawPayload = copy.rawPayload.map { String($0.sorted()) }
        return copy
    }
}
