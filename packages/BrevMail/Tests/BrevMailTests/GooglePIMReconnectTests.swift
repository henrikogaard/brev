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

import BrevBackend
import BrevCalendar
@testable import BrevMail
import Foundation
import Testing

/// Google rejects the account's token, and the user signs in again from Settings. Runs through the
/// session and the services that the app uses, against a stand-in for Google.
@Suite("Google PIM reconnect")
@MainActor
struct GooglePIMReconnectTests {
    @Test(
        "signing in again lets a rejected source sync, with its cache and offline changes intact",
        arguments: PIMSourceKind.allCases
    )
    func reconnect(kind: PIMSourceKind) async throws {
        let fixture = try Fixture()
        defer { fixture.removeFiles() }
        let source = try await fixture.connect(kind)
        await fixture.sync()
        #expect(try await fixture.cachedKeys(source) == ["kept"])

        await fixture.google.revokeToken()
        try await fixture.queueDelete(source)
        await fixture.sync()
        #expect(try await fixture.status(source) == .authenticationRequired)
        #expect(try await fixture.cachedKeys(source) == ["kept"])
        #expect(try await fixture.queue.pendingWriteCount(for: source.id) == 1)

        _ = try await fixture.session.reauthorizeGooglePIMSource(accountID: Fixture.accountID, kind: kind)
        let reconnected = try #require(await fixture.coordinator.source(id: source.id))
        #expect(reconnected.status == .ready)
        #expect(reconnected.statusDetail == nil)
        #expect(reconnected.syncEnabled)
        #expect(reconnected.enabledCapabilities == [.read, .write])

        await fixture.sync()
        #expect(try await fixture.cachedKeys(source) == ["kept", "new"])
        #expect(try await fixture.queue.pendingWriteCount(for: source.id) == 0)
        #expect(await fixture.google.deleted == ["gone"])
        #expect(try await fixture.status(source) == .ready)
    }

    @Test("a sign-in that is canceled leaves the source as it was")
    func canceledReconnect() async throws {
        let fixture = try Fixture()
        defer { fixture.removeFiles() }
        let source = try await fixture.connect(.contacts)
        try await fixture.coordinator.markStatus(.authenticationRequired, for: source.id)

        fixture.signIn.isCanceled = true
        await #expect(throws: GoogleOAuthFlowError.self) {
            try await fixture.session.reauthorizeGooglePIMSource(accountID: Fixture.accountID, kind: .contacts)
        }
        #expect(try await fixture.status(source) == .authenticationRequired)
    }

    @Test("one sign-in covers every Google source of the account that was rejected, and no other source")
    func reconnectAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.removeFiles() }
        let calendar = try await fixture.connect(.calendar)
        let contacts = try await fixture.connect(.contacts)
        let tasks = try await fixture.connect(.tasks)
        let other = try await fixture.coordinator.connectGoogleSource(kind: .contacts, accountID: "other", displayName: "Other")
        for source in [calendar, contacts, other] {
            try await fixture.coordinator.markStatus(.authenticationRequired, for: source.id)
        }
        try await fixture.coordinator.disconnect(sourceID: tasks.id)

        _ = try await fixture.session.reauthorizeGooglePIMSource(accountID: Fixture.accountID, kind: .calendar)
        #expect(try await fixture.status(calendar) == .ready)
        #expect(try await fixture.status(contacts) == .ready)
        #expect(try await fixture.status(tasks) == .disconnected)
        #expect(try await fixture.status(other) == .authenticationRequired)

        _ = try await fixture.session.reauthorizeGooglePIMSource(accountID: Fixture.accountID, kind: .tasks)
        #expect(try await fixture.status(tasks) == .ready)
    }

    // MARK: - Fixture

    /// Answers the calendar, contacts and tasks requests of one account. Only its current token works.
    private actor Google: PIMDAVTransport {
        private var token = "first"
        /// The item that a DELETE named.
        private(set) var deleted: [String] = []

        func revokeToken() { token = "second" }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let isAccepted = request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)"
            let isDelete = request.httpMethod == "DELETE"
            if isAccepted, isDelete, let name = request.url?.lastPathComponent.split(separator: ":").first {
                deleted.append(String(name))
            }
            let id = token == "first" ? "kept" : "new"
            let start = #""start":{"dateTime":"2027-01-15T10:00:00Z"},"end":{"dateTime":"2027-01-15T11:00:00Z"}"#
            let list = #"""
            {"connections":[{"resourceName":"\#(id)","etag":"1","names":[{"displayName":"\#(id)"}]}],
             "items":[{"id":"\#(id)","title":"\#(id)","summary":"\#(id)",\#(start)}],"nextSyncToken":"\#(id)"}
            """#
            let status = isAccepted ? (isDelete ? 204 : 200) : 401
            return (
                Data((status == 200 ? list : "").utf8),
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    /// The token of the account. Signing in replaces it, as the account connector does.
    private final class SignIn: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = "first"
        var isCanceled = false
        var token: String { lock.withLock { stored } }

        func run() throws {
            if isCanceled { throw GoogleOAuthFlowError.userCancelled }
            lock.withLock { stored = "second" }
        }
    }

    private actor EmptyTokenStore: TokenStore {
        func token(for accountID: String) -> Token? { nil }
        func setToken(_ token: Token, for accountID: String) {}
        func clearToken(for accountID: String) {}
    }

    @MainActor
    private struct Fixture {
        static let accountID = "account"

        let google = Google()
        let signIn = SignIn()
        let queue = PIMOfflineWriteQueue.inMemory()
        let coordinator: PIMSourceCoordinator
        let session: AppSession
        private let collections: JSONPIMCollectionStore
        private let events: JSONPIMEventStore
        private let contacts: JSONPIMContactStore
        private let tasks: JSONPIMTaskStore
        private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        init() throws {
            let server = google
            let login = signIn
            let local = FilePIMSourceLocalDataStore(rootURL: root)
            let credentials = InMemoryCalDAVCredentialStore()
            coordinator = PIMSourceCoordinator(
                store: JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json")),
                credentials: credentials, localData: local, offlineWriteQueue: queue
            )
            collections = JSONPIMCollectionStore(localDataStore: local)
            events = JSONPIMEventStore(localDataStore: local)
            contacts = JSONPIMContactStore(localDataStore: local)
            tasks = JSONPIMTaskStore(localDataStore: local)
            let token: @Sendable (String) async throws -> String = { _ in login.token }
            let account = BrevAccount(
                id: Self.accountID, displayName: "Test", emailAddress: "test@example.org",
                backendIdentifier: BrevAccount.gmailAPIBackendIdentifier
            )
            session = AppSession(
                backend: MockBackend(account: account),
                accountStore: InMemoryAccountStore(accounts: [account], current: account),
                tokenStore: EmptyTokenStore(),
                pimSourceCoordinator: coordinator,
                pimEventSyncService: PIMEventSyncService(
                    coordinator: coordinator, collectionStore: collections, eventStore: events,
                    cursorStore: JSONPIMSyncCursorStore(localDataStore: local), credentials: credentials,
                    googleSync: GoogleCalendarEventSync(transport: server), googleAccessToken: token
                ),
                pimContactSyncService: PIMContactSyncService(
                    coordinator: coordinator, collectionStore: collections, contactStore: contacts,
                    cursorStore: JSONPIMContactSyncCursorStore(localDataStore: local), credentials: credentials,
                    googleSync: GooglePeopleContactSync(transport: server), googleAccessToken: token
                ),
                pimTaskSyncService: PIMTaskSyncService(
                    coordinator: coordinator, collectionStore: collections, taskStore: tasks,
                    cursorStore: JSONPIMSyncCursorStore(localDataStore: local), credentials: credentials,
                    googleSync: GoogleTaskSync(transport: server), googleAccessToken: token
                ),
                pimOfflineWriteReplayer: PIMOfflineWriteReplayer(
                    queue: queue, coordinator: coordinator,
                    eventWriteService: PIMEventWriteService(
                        coordinator: coordinator, collectionStore: collections, eventStore: events, credentials: credentials,
                        googleWriter: GoogleCalendarEventWriter(transport: { try await server.send($0) }),
                        offlineQueue: queue, googleAccessToken: token
                    ),
                    contactWriteService: PIMContactWriteService(
                        coordinator: coordinator, contactStore: contacts, credentials: credentials,
                        googleWriter: GooglePeopleContactWriter(transport: { try await server.send($0) }),
                        offlineQueue: queue, googleAccessToken: token
                    ),
                    taskWriteService: PIMTaskWriteService(
                        coordinator: coordinator, collectionStore: collections, taskStore: tasks, credentials: credentials,
                        googleWriter: GoogleTaskWriter(transport: { try await server.send($0) }),
                        offlineQueue: queue, googleAccessToken: token
                    )
                ),
                googlePIMEnablementCoordinator: { _, _, _ in try login.run() }
            )
        }

        func removeFiles() { try? FileManager.default.removeItem(at: root) }

        /// One source of the account, with a collection to sync. It skips the sign-in of a new source.
        func connect(_ kind: PIMSourceKind) async throws -> PIMSource {
            let source = try await coordinator.connectGoogleSource(
                kind: kind, accountID: Self.accountID, displayName: "Test", syncEnabled: true, writeEnabled: true
            )
            if kind != .contacts { try await collections.saveCollections([collection(of: source)], for: source.id) }
            return source
        }

        /// The pass that the app runs on schedule.
        func sync() async { await session.pimSyncScheduler.syncNowAll() }

        func status(_ source: PIMSource) async throws -> PIMSourceStatus? {
            try await coordinator.source(id: source.id)?.status
        }

        func cachedKeys(_ source: PIMSource) async throws -> [String] {
            switch source.kind {
            case .calendar: try await events.events(for: source.id).map(\.providerItemKey).sorted()
            case .contacts: try await contacts.contacts(for: source.id).map(\.providerItemKey).sorted()
            case .tasks: try await tasks.tasks(for: source.id).map(\.providerItemKey).sorted()
            }
        }

        /// The user deleted an item without a connection.
        func queueDelete(_ source: PIMSource) async throws {
            let target = collection(of: source)
            let payload: PIMOfflineWriteOperation.Payload = switch source.kind {
            case .calendar:
                .deleteEvent(event: PIMEvent(
                    id: "gone", sourceID: source.id, collectionID: target.id, providerItemKey: "gone", providerVersion: "1"
                ), collection: target)
            case .contacts:
                .deleteContact(contact: PIMContact(
                    id: "gone", sourceID: source.id, providerItemKey: "people/gone", providerVersion: "1", displayName: "Gone"
                ))
            case .tasks:
                .deleteTask(task: PIMTask(
                    id: "gone", sourceID: source.id, collectionID: target.id, providerItemKey: "gone", providerVersion: "1"
                ), collection: target)
            }
            try await queue.enqueue(PIMOfflineWriteOperation(
                sourceID: source.id, payload: payload, localItemID: "gone", itemTitle: "Gone"
            ))
        }

        private func collection(of source: PIMSource) -> PIMCollection {
            PIMCollection(
                id: "\(source.id)-collection", sourceID: source.id, kind: source.kind, displayName: "Test",
                providerKey: "collection"
            )
        }
    }
}
