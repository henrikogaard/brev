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

/// The address of the server, the user name and the password.
private let settings = ["URL", "USER", "PASSWORD"].compactMap { name in
    ProcessInfo.processInfo.environment["BREV_DAV_SERVER_" + name].flatMap { $0.isEmpty ? nil : $0 }
}

/// Runs the DAV code against a server that is not Brev's own stub, such as Radicale. Run it by hand with an account
/// that already has an address book and a calendar for events and tasks:
///
///     export BREV_DAV_SERVER_URL=http://127.0.0.1:5232 BREV_DAV_SERVER_USER=me BREV_DAV_SERVER_PASSWORD=...
///     swift test --package-path packages/BrevCalendar --filter PIMDAVServer
///
/// The tests use the first calendar and the first address book that are not read-only, and delete the items they made.
/// "Another client" is a plain request to the same server. A server on another machine also needs
/// `BREV_DAV_SERVER_ALLOW_REMOTE=1`.
@Suite(
    "PIMDAVServer", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: settings.count == 3, "Needs BREV_DAV_SERVER_URL, BREV_DAV_SERVER_USER and BREV_DAV_SERVER_PASSWORD")
)
struct PIMDAVServerTests {
    private typealias Client = PIMDAVStubServerTests.Client<Server>

    @Test("a wrong password is reported as one, and the right one finds the calendar and the address book")
    func connect() async throws {
        let server = try Server()
        var found: [String] = []
        for kind in [PIMSourceKind.calendar, .contacts] {
            await #expect(throws: PIMDAVConnectError.authenticationRequired) {
                try await Client(server, kind, password: UUID().uuidString)
            }
            let client = try await Client(server, kind)
            found.append(client.main.providerKey)
        }
        #expect(found[0] != found[1])
    }

    @Test("a source works again once the right password follows a wrong one")
    func reconnect() async throws {
        try await withClient(.calendar) { client in
            let (coordinator, source, user) = (client.coordinator, client.source, client.server.user)
            try await coordinator.markStatus(.authenticationRequired, for: source.id)
            await #expect(throws: PIMDAVConnectError.authenticationRequired) {
                try await coordinator.reconnect(
                    sourceID: source.id, credential: .basic(username: user, password: UUID().uuidString)
                )
            }
            _ = try await coordinator.reconnect(
                sourceID: source.id, credential: .basic(username: user, password: client.server.password)
            )
            _ = try await client.sync()
        }
    }

    @Test("an event is created, edited, protected against another client and deleted")
    func event() async throws {
        try await withClient(.calendar) { client in
            let server = client.server
            let (uid, href) = try await server.newItem(in: client.main)
            var draft = client.event()
            draft.uid = uid
            _ = try await client.events.create(draft, in: client.main, source: client.source)
            #expect(try await server.get(href).contains("SUMMARY:Lunch"))

            try await server.replace("END:VEVENT", with: "COLOR:turquoise\r\nX-BREV-TEST:kept\r\nEND:VEVENT", at: href)
            var event = try #require(await client.syncedEvents(uid).first)
            #expect(event.providerItemKey == href)
            event.summary = "Late lunch"
            event = try await client.events.update(event, in: client.main, source: client.source)
            for line in ["SUMMARY:Late lunch", "COLOR:turquoise", "X-BREV-TEST:kept"] {
                #expect(try await server.get(href).contains(line))
            }

            try await server.replace("Late lunch", with: "Their lunch", at: href)
            event.summary = "My lunch"
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await client.events.update(event, in: client.main, source: client.source)
            }
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await client.events.delete(event, in: client.main, source: client.source)
            }
            #expect(try await server.get(href).contains("SUMMARY:Their lunch"))

            event = try #require(await client.syncedEvents(uid).first)
            #expect(event.summary == "Their lunch")
            try await client.events.delete(event, in: client.main, source: client.source)
            #expect(try await server.send("GET", href).status == 404)
        }
    }

    @Test("editing a series keeps the changed occurrence and the alarm another client set")
    func series() async throws {
        try await withClient(.calendar) { client in
            let server = client.server
            let (uid, href) = try await server.newItem(in: client.main)
            let series = PIMDAVStubServerTests.series.replacingOccurrences(of: "standup@example.com", with: uid)
            try await server.put(series, at: href)
            var master = try #require(await client.syncedEvents(uid).first { $0.recurrenceID == nil })
            master.summary = "Daily standup"
            _ = try await client.events.update(master, in: client.main, source: client.source)

            for line in [
                "SUMMARY:Daily standup", "RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=20", "TRIGGER:-PT10M",
                "SUMMARY:Standup with guests", "RECURRENCE-ID:20270106T080000Z", "DTSTART:20270106T090000Z",
            ] {
                #expect(try await server.get(href).contains(line))
            }
            let events = try await client.syncedEvents(uid)
            #expect(events.map { $0.summary ?? "" }.sorted() == ["Daily standup", "Standup with guests"])
        }
    }

    @Test("a contact is created, edited, protected against another client and deleted")
    func contact() async throws {
        try await withClient(.contacts) { client in
            let server = client.server
            let (uid, href) = try await server.newItem(in: client.main)
            func synced() async throws -> PIMContact {
                _ = try await client.sync()
                return try #require(await client.contactStore.contacts(for: client.source.id).first { $0.uid == uid })
            }
            var draft = client.contact()
            draft.uid = uid
            _ = try await client.contacts.create(draft, in: client.main, source: client.source)
            #expect(try await server.get(href).contains("N:Nordmann;Kari"))

            try await server.replace("END:VCARD", with: "X-BREV-TEST:kept\r\nEND:VCARD", at: href)
            var contact = try await synced()
            #expect(contact.providerItemKey == href)
            contact.familyName = "Hansen"
            contact = try await client.contacts.update(contact, source: client.source)
            for line in ["N:Hansen;Kari", "X-BREV-TEST:kept"] {
                #expect(try await server.get(href).contains(line))
            }

            try await server.replace("Hansen", with: "Olsen", at: href)
            contact.familyName = "Berg"
            await #expect(throws: PIMContactWriteService.WriteError.conflict) {
                try await client.contacts.update(contact, source: client.source)
            }
            #expect(try await server.get(href).contains("N:Olsen;Kari"))

            contact = try await synced()
            #expect(contact.familyName == "Olsen")
            try await client.contacts.delete(contact, source: client.source)
            #expect(try await server.send("GET", href).status == 404)
        }
    }

    @Test("a task is created, edited, completed and deleted")
    func task() async throws {
        try await withClient(.tasks) { client in
            let server = client.server
            let (uid, href) = try await server.newItem(in: client.main)
            func synced() async throws -> PIMTask {
                _ = try await client.sync()
                return try #require(await client.taskStore.tasks(for: client.source.id).first { $0.uid == uid })
            }
            var draft = client.task()
            draft.uid = uid
            _ = try await client.tasks.create(draft, in: client.main, source: client.source)
            #expect(try await server.get(href).contains("SUMMARY:Buy milk"))

            var task = try await synced()
            #expect(task.providerItemKey == href)
            task.title = "Buy oat milk"
            task.due = Date(timeIntervalSince1970: 1_800_000_000)
            _ = try await client.tasks.update(task, in: client.main, source: client.source)
            for line in ["SUMMARY:Buy oat milk", "DUE:20270115T080000Z"] {
                #expect(try await server.get(href).contains(line))
            }

            task = try await synced()
            task.status = .completed
            task.completedAt = task.due
            _ = try await client.tasks.update(task, in: client.main, source: client.source)
            for line in ["STATUS:COMPLETED", "COMPLETED:20270115T080000Z", "SUMMARY:Buy oat milk"] {
                #expect(try await server.get(href).contains(line))
            }

            task = try await synced()
            #expect(task.status == .completed)
            try await client.tasks.delete(task, in: client.main, source: client.source)
            #expect(try await server.send("GET", href).status == 404)
        }
    }

    @Test(
        "the next sync brings only what another client changed and deleted",
        arguments: [PIMSourceKind.calendar, .tasks, .contacts]
    )
    func changesByAnotherClient(kind: PIMSourceKind) async throws {
        try await withClient(kind) { client in
            let server = client.server
            let items = try await client.addItems(["Kept", "Old name", "Unwanted"])
            _ = try await client.sync()
            var titles = try await client.titles()
            #expect(items.map { titles[$0] } == ["Kept", "Old name", "Unwanted"])
            #expect(try await client.syncToken() != nil || !client.main.supportsSyncToken)

            try await server.replace("Old name", with: "New name", at: items[1])
            #expect(try await server.send("DELETE", items[2]).status < 300)
            let counts = try await client.sync()
            #expect(counts.changed == 1)
            #expect(counts.removed == 1)
            titles[items[1]] = "New name"
            titles[items[2]] = nil
            #expect(try await client.titles() == titles)
        }
    }

    @Test(
        "a full sync after a lost sync position keeps every item",
        arguments: [PIMSourceKind.calendar, .tasks, .contacts]
    )
    func lostPosition(kind: PIMSourceKind) async throws {
        try await withClient(kind) { client in
            let items = try await client.addItems(["One", "Two", "Three"])
            _ = try await client.sync()
            let titles = try await client.titles()
            #expect(items.map { titles[$0] } == ["One", "Two", "Three"])

            guard let token = try await client.syncToken(), let name = token.split(separator: "/").last else {
                // Without sync-collection there is no position to lose. Every sync lists the whole collection.
                #expect(!client.main.supportsSyncToken)
                return
            }
            // It has the form of the server's own positions, but the server does not know it.
            let unknown = token.dropLast(name.count) + String(repeating: "0", count: name.count)
            try await client.setSyncToken(String(unknown))
            #expect(try await client.sync().changed >= titles.count)
            #expect(try await client.titles() == titles)
            #expect(try await client.syncToken() != String(unknown))
        }
    }

    // MARK: - Fixture

    /// Runs `body`, and then deletes what it made, also when it failed.
    private func withClient(_ kind: PIMSourceKind, _ body: (Client) async throws -> Void) async throws {
        let client = try await Client(Server(), kind)
        var failure: (any Error)?
        do { try await body(client) } catch { failure = error }
        // The time limit cancels the test. A task of its own still gets to run.
        await Task {
            await client.server.deleteItems()
            try? await client.coordinator.removeSource(id: client.source.id, deleteCachedContent: true)
        }.value
        if let failure { throw failure }
    }

    /// The server, and another client of it.
    fileprivate actor Server: PIMDAVTestServer {
        nonisolated let url: URL
        nonisolated let user = settings[1]
        nonisolated let password = settings[2]
        private var items: [String] = []
        private let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            return URLSession(configuration: configuration)
        }()

        init() throws {
            // A failed `#require` prints its parts, and `settings` holds the password.
            let address = settings[0]
            url = try #require(URL(string: address))
            let isLocal = ["127.0.0.1", "localhost"].contains(url.host())
            let allowsRemote = ProcessInfo.processInfo.environment["BREV_DAV_SERVER_ALLOW_REMOTE"] == "1"
            try #require(isLocal || allowsRemote, "Only BREV_DAV_SERVER_ALLOW_REMOTE=1 lets these tests write to another machine")
        }

        /// A new UID and the address Brev gives such an item. `deleteItems` deletes it.
        func newItem(in collection: PIMCollection) throws -> (uid: String, href: String) {
            let uid = "brev-test-" + UUID().uuidString
            let href = try collection.kind == .contacts
                ? PIMDAVContactWriter.resourceURL(forUID: uid, collection: collection).absoluteString
                : PIMDAVEventWriter.resourceURL(forUID: uid, collection: collection).absoluteString
            items.append(href)
            return (uid, href)
        }

        func deleteItems() async {
            for href in items {
                let status = try? await send("DELETE", href).status
                if ![200, 204, 404].contains(status) { Issue.record("Still on the server: \(href)") }
            }
        }

        func get(_ href: String) async throws -> String {
            let (status, body) = try await send("GET", href)
            try #require(status == 200)
            return body
        }

        func put(_ body: String, at href: String) async throws {
            let status = try await send("PUT", href, body: body).status
            try #require((200 ..< 300).contains(status))
        }

        func replace(_ text: String, with replacement: String, at href: String) async throws {
            try await put(get(href).replacingOccurrences(of: text, with: replacement), at: href)
        }

        func send(_ method: String, _ href: String, body: String? = nil) async throws -> (status: Int, body: String) {
            var request = try URLRequest(url: #require(URL(string: href)))
            request.httpMethod = method
            request.httpBody = body.map { Data($0.utf8) }
            request.setValue(
                CalDAVCredential.basic(username: user, password: password).authorizationHeaderValue,
                forHTTPHeaderField: "Authorization"
            )
            if body != nil {
                let type = href.hasSuffix(".vcf") ? "text/vcard" : "text/calendar"
                request.setValue(type + "; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await session.data(for: request)
            let status = try #require(response as? HTTPURLResponse).statusCode
            return (status, String(decoding: data, as: UTF8.self))
        }
    }
}

private extension PIMDAVStubServerTests.Client where Server == PIMDAVServerTests.Server {
    /// Syncs, and counts the records that came and the items that went away.
    func sync() async throws -> (changed: Int, removed: Int) {
        let counts: (Int, Int)
        let failures: [String]
        switch source.kind {
        case .calendar:
            let summary = try await eventSync.syncNow(sourceID: source.id)
            (counts, failures) = ((summary.upsertedEvents, summary.removedEvents), summary.failures.map(\.message))
        case .tasks:
            let summary = try await taskSync.syncNow(sourceID: source.id)
            (counts, failures) = ((summary.upsertedTasks, summary.removedTasks), summary.failures.map(\.message))
        case .contacts:
            let summary = try await contactSync.syncNow(sourceID: source.id)
            (counts, failures) = ((summary.upsertedContacts, summary.removedContacts), summary.failures.map(\.message))
        }
        try #require(failures.isEmpty)
        return counts
    }

    /// Syncs, and returns the event with this UID and its changed occurrences.
    func syncedEvents(_ uid: String) async throws -> [PIMEvent] {
        _ = try await sync()
        return try await eventStore.events(for: source.id, collectionID: main.id).filter { $0.uid == uid }
    }

    /// What Brev shows for each item in the calendar or address book, by address.
    func titles() async throws -> [String: String] {
        let items: [(String, String)] = switch source.kind {
        case .calendar:
            try await eventStore.events(for: source.id, collectionID: main.id).map { ($0.providerItemKey, $0.summary ?? "") }
        case .tasks:
            try await taskStore.tasks(for: source.id, collectionID: main.id).map { ($0.providerItemKey, $0.title ?? "") }
        case .contacts:
            try await contactStore.contacts(for: source.id).filter { $0.collectionID == main.id }
                .map { ($0.providerItemKey, $0.displayName) }
        }
        return Dictionary(items, uniquingKeysWith: { first, _ in first })
    }

    /// Adds one item for each title, as another client, and returns their addresses.
    func addItems(_ titles: [String]) async throws -> [String] {
        var hrefs: [String] = []
        for title in titles {
            let (uid, href) = try await server.newItem(in: main)
            let lines = switch source.kind {
            case .calendar:
                [
                    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Other client//EN", "BEGIN:VEVENT", "UID:" + uid,
                    "DTSTAMP:20270101T080000Z", "DTSTART:20270104T080000Z", "DTEND:20270104T090000Z", "SUMMARY:" + title,
                    "END:VEVENT", "END:VCALENDAR",
                ]
            case .tasks:
                [
                    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Other client//EN", "BEGIN:VTODO", "UID:" + uid,
                    "DTSTAMP:20270101T080000Z", "SUMMARY:" + title, "END:VTODO", "END:VCALENDAR",
                ]
            case .contacts:
                ["BEGIN:VCARD", "VERSION:3.0", "UID:" + uid, "FN:" + title, "N:" + title + ";;;;", "END:VCARD"]
            }
            try await server.put(lines.joined(separator: "\r\n") + "\r\n", at: href)
            hrefs.append(href)
        }
        return hrefs
    }

    func syncToken() async throws -> String? {
        if source.kind == .contacts {
            return try await JSONPIMContactSyncCursorStore(localDataStore: localData)
                .cursor(for: source.id, scope: main.id)?.token
        }
        return try await JSONPIMSyncCursorStore(localDataStore: localData).cursor(for: source.id, collectionID: main.id)?.token
    }

    func setSyncToken(_ token: String) async throws {
        if source.kind == .contacts {
            try await JSONPIMContactSyncCursorStore(localDataStore: localData)
                .saveCursor(PIMContactSyncCursor(scope: main.id, token: token), for: source.id)
        } else {
            try await JSONPIMSyncCursorStore(localDataStore: localData)
                .saveCursor(PIMSyncCursor(collectionID: main.id, token: token), for: source.id)
        }
    }
}
#endif
