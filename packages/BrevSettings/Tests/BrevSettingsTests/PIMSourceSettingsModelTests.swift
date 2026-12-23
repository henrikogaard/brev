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
@testable import BrevSettings
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@Suite("PIMSourceSettingsModel", .serialized)
struct PIMSourceSettingsModelTests {
    // MARK: - Doubles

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

        func setCredential(_ credential: CalDAVCredential, for account: String) async throws {
            credentials[account] = credential
        }

        func deleteCredential(for account: String) async throws {
            credentials[account] = nil
        }
    }

    private actor InMemoryLocalDataStore: PIMSourceLocalDataStore {
        enum Call: Equatable {
            case deleteSyncAndDrafts(PIMSource.ID)
            case deleteCache(PIMSource.ID)
            case markDisconnected(PIMSource.ID)
        }

        private(set) var calls: [Call] = []

        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {
            calls.append(.deleteSyncAndDrafts(sourceID))
        }

        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {
            calls.append(.deleteCache(sourceID))
        }

        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {
            calls.append(.markDisconnected(sourceID))
        }
    }

    private actor InMemoryCollectionStore: PIMCollectionStore {
        var records: [PIMSource.ID: [PIMCollection]] = [:]

        func collections(for sourceID: PIMSource.ID) async throws -> [PIMCollection] {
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

    private struct StubTransport: PIMDAVTransport {
        let handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            try handler(request)
        }
    }

    private static let multistatus = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:">
      <d:response>
        <d:href>/dav/</d:href>
        <d:propstat>
          <d:prop>
            <d:current-user-principal>
              <d:href>/principals/user/henrik/</d:href>
            </d:current-user-principal>
          </d:prop>
          <d:status>HTTP/1.1 200 OK</d:status>
        </d:propstat>
      </d:response>
    </d:multistatus>
    """

    private static func response(
        _ status: Int,
        url: URL,
        body: String = ""
    ) -> (Data, HTTPURLResponse) {
        (
            Data(body.utf8),
            HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
        )
    }

    // MARK: - Helpers

    @MainActor
    private func makeModel(
        store: InMemorySourceStore = InMemorySourceStore(),
        credentials: InMemoryCredentialStore = InMemoryCredentialStore(),
        localData: InMemoryLocalDataStore = InMemoryLocalDataStore(),
        transport: StubTransport? = nil,
        collectionStore: InMemoryCollectionStore? = nil,
        collectionTransport: StubTransport? = nil,
        coordinator: PIMSourceCoordinator? = nil,
        googleWriteFeatureHandler: ((BrevAccount.ID, PIMSourceKind) async throws -> Void)? = nil,
        googleFeatureHandler: ((BrevAccount.ID, PIMSourceKind, Bool) async throws -> Void)? = nil,
        googleReauthorizeHandler: ((BrevAccount.ID, PIMSourceKind) async throws -> Void)? = nil
    ) -> PIMSourceSettingsModel {
        let client = PIMDAVClient(
            transport: transport ?? StubTransport { request in
                Self.response(207, url: request.url!, body: Self.multistatus)
            }
        )
        let coordinator = coordinator ?? PIMSourceCoordinator(
            store: store,
            credentials: credentials,
            localData: localData,
            davClient: client
        )
        // A collection service is wired when the test provides either a
        // store to inspect or a transport to script; otherwise the model
        // exercises the no-collections path.
        let collectionService: PIMCollectionService? =
            (collectionStore != nil || collectionTransport != nil)
                ? PIMCollectionService(
                    coordinator: coordinator,
                    store: collectionStore ?? InMemoryCollectionStore(),
                    credentials: credentials,
                    davDiscovery: PIMDAVCollectionDiscovery(
                        transport: collectionTransport ?? StubTransport { request in
                            Self.response(207, url: request.url!, body: "")
                        }
                    )
                )
                : nil
        return PIMSourceSettingsModel(
            coordinator: coordinator,
            collectionService: collectionService,
            googleFeatureHandler: googleFeatureHandler,
            googleWriteFeatureHandler: googleWriteFeatureHandler,
            googleReauthorizeHandler: googleReauthorizeHandler
        )
    }

    private static func source(
        id: String,
        status: PIMSourceStatus = .ready,
        syncEnabled: Bool = false,
        provider: PIMSourceProvider = .calDAV
    ) -> PIMSource {
        PIMSource(
            id: id,
            kind: .calendar,
            provider: provider,
            linkedAccountID: provider == .google ? "acct-1" : nil,
            displayName: "Source (id)",
            endpointURL: URL(string: "https://dav.example.com/")!,
            credentialAccount: "pim-source-(id)",
            syncEnabled: syncEnabled,
            status: status
        )
    }

    // MARK: - Tests

    @Test("load populates sources from the coordinator")
    @MainActor
    func loadPopulatesSources() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        try await store.save(Self.source(id: "b"))
        let model = makeModel(store: store)

        await model.load()

        #expect(model.sources.map(\.id) == ["a", "b"])
        #expect(model.lastError == nil)
    }

    @Test("unsynced changes count waiting and rejected edits in the given sources")
    @MainActor
    func countsUnsyncedChanges() async throws {
        let queue = PIMOfflineWriteQueue.inMemory()
        let coordinator = PIMSourceCoordinator(
            store: InMemorySourceStore(),
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            offlineWriteQueue: queue,
            davClient: PIMDAVClient(transport: StubTransport { Self.response(207, url: $0.url!) })
        )
        let collection = PIMCollection(
            id: "work-calendar", sourceID: "work", kind: .calendar, displayName: "Work", providerKey: "/cal/work/"
        )
        func change(_ sourceID: PIMSource.ID, _ uid: String) -> PIMOfflineWriteOperation {
            let event = PIMEvent(
                id: uid, sourceID: sourceID, collectionID: collection.id, providerItemKey: "/cal/work/\(uid).ics"
            )
            return PIMOfflineWriteOperation(
                sourceID: sourceID,
                payload: .updateEvent(event: event, collection: collection),
                localItemID: event.id,
                itemTitle: "Standup"
            )
        }
        try await queue.enqueue(change("work", "standup"))
        try await queue.enqueue(change("work", "retro"))
        try await queue.enqueue(change("home", "dentist"))
        try await queue.recordConflict(PIMOfflineWriteConflict(
            operation: change("work", "budget"),
            reason: .rejectedByServer,
            message: "Rejected"
        ))
        let model = makeModel(coordinator: coordinator)

        #expect(await model.unsyncedChangeCount(for: ["work"]) == 3)
        #expect(await model.unsyncedChangeCount(for: ["work", "home"]) == 4)
        #expect(await model.unsyncedChangeCount(for: []) == 0)
    }

    @Test("observeSourceChanges reloads after a background status write")
    @MainActor
    func observeSourceChangesReloads() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let coordinator = PIMSourceCoordinator(
            store: store,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore()
        )
        let model = makeModel(store: store, coordinator: coordinator)
        await model.load()
        #expect(model.sources.first?.status == .ready)

        let observer = Task { await model.observeSourceChanges() }
        defer { observer.cancel() }
        // Give the stream a turn to subscribe before mutating.
        await Task.yield()

        try await coordinator.markStatus(
            .failed,
            for: "a",
            detail: "sync failed"
        )

        // The broadcaster yields, then load() re-reads the source —
        // poll briefly rather than assume a fixed scheduling order.
        for _ in 0 ..< 20 where model.sources.first?.status != .failed {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.sources.first?.status == .failed)
        #expect(model.sources.first?.statusDetail == "sync failed")
    }

    @Test("setSyncEnabled persists the opt-in and refreshes the list")
    @MainActor
    func setSyncEnabledPersistsOptIn() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let model = makeModel(store: store)
        await model.load()

        await model.setSyncEnabled(true, for: "a")

        #expect(model.sources.first?.syncEnabled == true)
    }

    @Test("setWriteEnabled flips the capability on a DAV source locally")
    @MainActor
    func setWriteEnabledDAV() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let model = makeModel(store: store)
        await model.load()

        await model.setWriteEnabled(true, for: "a")

        #expect(
            model.sources.first?.enabledCapabilities.contains(.write)
                == true
        )
        #expect(model.isWriteEnabled(sourceID: "a"))

        await model.setWriteEnabled(false, for: "a")

        #expect(!model.isWriteEnabled(sourceID: "a"))
        #expect(
            model.sources.first?.enabledCapabilities.contains(.read)
                == true
        )
    }

    @Test("enabling write on a Google source routes through the write handler")
    @MainActor
    func setWriteEnabledGoogleUsesHandler() async throws {
        let store = InMemorySourceStore()
        try await store.save(
            Self.source(id: "g", provider: .google)
        )
        let coordinator = PIMSourceCoordinator(
            store: store,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore()
        )
        var calls: [(accountID: String, kind: PIMSourceKind)] = []
        let model = makeModel(
            store: store,
            coordinator: coordinator,
            googleWriteFeatureHandler: { accountID, kind in
                calls.append((accountID, kind))
                // The session handler re-authorizes then flips the
                // capability through the coordinator — the double does
                // the same so the coordinator's cache stays authoritative.
                try await coordinator.setWriteEnabled(true, for: "g")
            }
        )
        await model.load()

        await model.setWriteEnabled(true, for: "g")

        #expect(calls.count == 1)
        #expect(calls.first?.accountID == "acct-1")
        #expect(calls.first?.kind == .calendar)
        #expect(model.isWriteEnabled(sourceID: "g"))
    }

    @Test("enabling write on Google without a handler surfaces an error")
    @MainActor
    func setWriteEnabledGoogleWithoutHandler() async throws {
        let store = InMemorySourceStore()
        try await store.save(
            Self.source(id: "g", provider: .google)
        )
        let model = makeModel(store: store)
        await model.load()

        await model.setWriteEnabled(true, for: "g")

        #expect(model.lastError != nil)
        #expect(!model.isWriteEnabled(sourceID: "g"))
    }

    @Test("disabling write on Google stays local and skips the handler")
    @MainActor
    func setWriteDisabledGoogleSkipsHandler() async throws {
        let store = InMemorySourceStore()
        var google = Self.source(id: "g", provider: .google)
        google.enabledCapabilities = [.read, .write]
        try await store.save(google)
        let model = makeModel(
            store: store,
            googleWriteFeatureHandler: { _, _ in
                Issue.record("write handler must not run on disable")
            }
        )
        await model.load()

        await model.setWriteEnabled(false, for: "g")

        #expect(!model.isWriteEnabled(sourceID: "g"))
        #expect(model.lastError == nil)
    }

    @Test("canToggleWrite gates on kind, provider, and status")
    @MainActor
    func canToggleWriteGating() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "cal"))
        try await store.save(
            Self.source(id: "g", provider: .google)
        )
        var contacts = Self.source(id: "card")
        contacts.kind = .contacts
        contacts.provider = .cardDAV
        try await store.save(contacts)
        var googleContacts = Self.source(id: "gcard", provider: .google)
        googleContacts.kind = .contacts
        try await store.save(googleContacts)
        var tasks = Self.source(id: "davtasks")
        tasks.kind = .tasks
        try await store.save(tasks)
        var googleTasks = Self.source(id: "gtasks", provider: .google)
        googleTasks.kind = .tasks
        try await store.save(googleTasks)
        var calendarOnCardDAV = Self.source(id: "wrongpair")
        calendarOnCardDAV.provider = .cardDAV
        try await store.save(calendarOnCardDAV)
        try await store.save(
            Self.source(id: "off", status: .disconnected)
        )
        let model = makeModel(store: store)
        await model.load()

        #expect(model.canToggleWrite(sourceID: "cal"))
        #expect(model.canToggleWrite(sourceID: "g"))
        // Contacts authoring landed with #9 — CardDAV and Google
        // contacts sources offer the toggle too.
        #expect(model.canToggleWrite(sourceID: "card"))
        #expect(model.canToggleWrite(sourceID: "gcard"))
        // Task authoring (#12): CalDAV VTODO and Google Tasks sources.
        #expect(model.canToggleWrite(sourceID: "davtasks"))
        #expect(model.canToggleWrite(sourceID: "gtasks"))
        // A calendar kind on a CardDAV provider is not a valid pair.
        #expect(!model.canToggleWrite(sourceID: "wrongpair"))
        #expect(!model.canToggleWrite(sourceID: "off"))
    }

    @Test("disconnect keeps the source but marks it disconnected")
    @MainActor
    func disconnectMarksSource() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let model = makeModel(store: store)
        await model.load()

        await model.disconnect(sourceID: "a")

        #expect(model.sources.first?.status == .disconnected)
        #expect(model.sources.count == 1)
    }

    @Test("removing with a kept cache marks it disconnected; deleting clears it")
    @MainActor
    func removalCacheChoices() async throws {
        let store = InMemorySourceStore()
        let localData = InMemoryLocalDataStore()
        try await store.save(Self.source(id: "a"))
        try await store.save(Self.source(id: "b"))
        let model = makeModel(store: store, localData: localData)
        await model.load()

        await model.remove(sourceID: "a", deleteCachedContent: false)
        await model.remove(sourceID: "b", deleteCachedContent: true)

        #expect(model.sources.isEmpty)
        let calls = await localData.calls
        #expect(calls.contains(.deleteSyncAndDrafts("a")))
        #expect(calls.contains(.markDisconnected("a")))
        #expect(!calls.contains(.deleteCache("a")))
        #expect(calls.contains(.deleteCache("b")))
    }

    @Test("DAV setup offers editing for every service and honors read-only", arguments: PIMDAVConnectForm.SourceKind.allCases)
    @MainActor
    func connectDAVStoresReadySource(kind: PIMDAVConnectForm.SourceKind) async {
        let model = makeModel()
        var form = PIMDAVConnectForm()
        form.kind = kind
        #expect(form.allowEditing)
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "token"

        let connected = await model.connectDAV(form)

        #expect(connected)
        #expect(model.sources.count == 1)
        #expect(model.sources.first?.status == .ready)
        #expect(model.sources.first?.syncEnabled == true)
        #expect(model.sources.first?.enabledCapabilities == [.read, .write])

        let readOnly = makeModel()
        form.allowEditing = false
        #expect(await readOnly.connectDAV(form, linkedAccountID: "mail"))
        #expect(readOnly.sources.first?.enabledCapabilities == [.read])
        form.allowEditing = true
        #expect(await readOnly.connectDAV(form, linkedAccountID: "mail"))
        #expect(readOnly.sources.count == 1)
        #expect(readOnly.sources.first?.enabledCapabilities == [.read])
    }

    @Test("connectDAV surfaces an actionable error and stores nothing on failure")
    @MainActor
    func connectDAVSurfacesErrorOnFailure() async {
        let transport = StubTransport { request in
            Self.response(401, url: request.url!)
        }
        let model = makeModel(transport: transport)
        var form = PIMDAVConnectForm()
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "bad-token"

        let connected = await model.connectDAV(form)

        #expect(!connected)
        #expect(model.sources.isEmpty)
        #expect(model.lastError != nil)
    }

    @Test("connectDAV does nothing when the form is invalid")
    @MainActor
    func connectDAVRejectsInvalidForm() async {
        let model = makeModel()
        let form = PIMDAVConnectForm()

        let connected = await model.connectDAV(form)

        #expect(!connected)
        #expect(model.sources.isEmpty)
    }

    @Test("reconnect validates the new credential before clearing the error state")
    @MainActor
    func reconnectClearsAuthenticationRequired() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a", status: .authenticationRequired))
        let model = makeModel(store: store)
        await model.load()

        var form = PIMDAVConnectForm()
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "fresh-token"

        let reconnected = await model.reconnect(sourceID: "a", form: form)

        #expect(reconnected)
        #expect(model.sources.first?.status == .ready)
        #expect(model.sources.first?.syncEnabled == false)
    }

    @Test("a rejected reconnect keeps the authentication-required state")
    @MainActor
    func rejectedReconnectKeepsState() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a", status: .authenticationRequired))
        let transport = StubTransport { request in
            Self.response(401, url: request.url!)
        }
        let model = makeModel(store: store, transport: transport)
        await model.load()

        var form = PIMDAVConnectForm()
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "still-bad"

        let reconnected = await model.reconnect(sourceID: "a", form: form)

        #expect(!reconnected)
        #expect(model.sources.first?.status == .authenticationRequired)
        #expect(model.lastError != nil)
    }

    @Test("Google feature enablement is unavailable without a session handler")
    @MainActor
    func googleFeatureUnavailableWithoutHandler() async {
        let model = makeModel()

        #expect(!model.canEnableGoogleFeatures)
        let enabled = await model.enableGoogleFeature(accountID: "acct-1", kind: .calendar)

        #expect(!enabled)
        #expect(model.pendingGoogleAccountID == nil)
    }

    @Test("Google setup retries a cancellation but leaves an existing paused source untouched")
    @MainActor
    func googleSetupPreservesUserChoices() async throws {
        let coordinator = PIMSourceCoordinator(
            store: InMemorySourceStore(),
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore()
        )
        var attempts = 0
        let model = makeModel(
            coordinator: coordinator,
            googleFeatureHandler: { accountID, kind, allowEditing in
                attempts += 1
                if attempts == 1 { throw CancellationError() }
                _ = try await coordinator.connectGoogleSource(
                    kind: kind, accountID: accountID, displayName: "Test", syncEnabled: true, writeEnabled: allowEditing
                )
            }
        )

        let cancelled = await model.enableGoogleFeature(accountID: "acct-1", kind: .calendar)
        #expect(!cancelled)
        #expect(model.lastError == nil)
        #expect(try await coordinator.allSources().isEmpty)
        let enabled = await model.enableGoogleFeature(accountID: "acct-1", kind: .calendar)
        #expect(enabled)
        let source = try #require(model.sources.first)
        #expect(source.kind == .calendar)
        #expect(source.linkedAccountID == "acct-1")
        #expect(source.syncEnabled)
        #expect(source.enabledCapabilities == [.read, .write])

        await model.setWriteEnabled(false, for: source.id)
        await model.setSyncEnabled(false, for: source.id)
        await model.enableGoogleFeature(accountID: "acct-1", kind: .calendar)
        #expect(attempts == 2)
        #expect(model.sources.count == 1)
        #expect(model.sources.first?.enabledCapabilities == [.read])
        #expect(model.sources.first?.syncEnabled == false)
        #expect(model.pendingGoogleAccountID == nil)
    }

    @Test("a declined Google authorization surfaces an inline error")
    @MainActor
    func googleEnablementFailureSurfacesError() async {
        struct Declined: LocalizedError {
            var errorDescription: String? { "Authorization was declined." }
        }
        let model = makeModel(
            googleFeatureHandler: { _, _, _ in throw Declined() }
        )

        let enabled = await model.enableGoogleFeature(accountID: "acct-1", kind: .contacts)

        #expect(!enabled)
        #expect(model.lastError == "Authorization was declined.")
        #expect(model.pendingGoogleAccountID == nil)
    }

    @Test("reconnectGoogle routes a Google source through the OAuth handler")
    @MainActor
    func reconnectGoogleUsesOAuthHandler() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(
            id: "gcal",
            status: .authenticationRequired,
            provider: .google
        ))
        var calls: [(accountID: String, kind: PIMSourceKind)] = []
        let model = makeModel(
            store: store,
            googleReauthorizeHandler: { accountID, kind in
                calls.append((accountID, kind))
            }
        )
        await model.load()

        let reconnected = await model.reconnectGoogle(sourceID: "gcal")

        #expect(reconnected)
        #expect(calls.count == 1)
        #expect(calls.first?.accountID == "acct-1")
        #expect(calls.first?.kind == .calendar)
    }

    @Test("reconnectGoogle refuses a DAV source")
    @MainActor
    func reconnectGoogleRejectsDAVSource() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "dav-1", status: .authenticationRequired))
        var calls = 0
        let model = makeModel(
            store: store,
            googleReauthorizeHandler: { _, _ in calls += 1 }
        )
        await model.load()

        let reconnected = await model.reconnectGoogle(sourceID: "dav-1")

        #expect(!reconnected)
        #expect(calls == 0)
    }

    @Test("reconnect presents the credential sheet for a DAV source")
    @MainActor
    func reconnectPresentsSheetForDAV() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "dav-1", status: .authenticationRequired))
        let model = makeModel(store: store)
        await model.load()

        await model.reconnect("dav-1")

        #expect(model.credentialSheetSource?.id == "dav-1")
    }

    @Test("reconnect runs the OAuth reauthorization for a Google source")
    @MainActor
    func reconnectReauthorizesGoogle() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(
            id: "gcal",
            status: .authenticationRequired,
            provider: .google
        ))
        var calls = 0
        let model = makeModel(
            store: store,
            googleReauthorizeHandler: { _, _ in calls += 1 }
        )
        await model.load()

        await model.reconnect("gcal")

        #expect(calls == 1)
        #expect(model.credentialSheetSource == nil)
    }

    // MARK: - Collections

    private static let homeSetResponse = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav">
      <d:response>
        <d:href>/principals/user/henrik/</d:href>
        <d:propstat>
          <d:prop>
            <cal:calendar-home-set><d:href>/calendars/henrik/</d:href></cal:calendar-home-set>
          </d:prop>
          <d:status>HTTP/1.1 200 OK</d:status>
        </d:propstat>
      </d:response>
    </d:multistatus>
    """

    private static let collectionListingResponse = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav">
      <d:response>
        <d:href>/calendars/henrik/personal/</d:href>
        <d:propstat>
          <d:prop>
            <d:resourcetype><d:collection/><cal:calendar/></d:resourcetype>
            <d:displayname>Personal</d:displayname>
          </d:prop>
          <d:status>HTTP/1.1 200 OK</d:status>
        </d:propstat>
      </d:response>
    </d:multistatus>
    """

    /// Two-step scripted transport: home-set answer, then the Depth:1
    /// listing.
    private static func collectionDiscoveryTransport() -> StubTransport {
        StubTransport { request in
            let body = request.value(forHTTPHeaderField: "Depth") == "1"
                ? Self.collectionListingResponse : Self.homeSetResponse
            return Self.response(207, url: request.url!, body: body)
        }
    }

    @Test("load lists cached collections under their source")
    @MainActor
    func loadListsCollections() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections(
            [
                PIMCollection(
                    id: "a|/cal/a/",
                    sourceID: "a",
                    kind: .calendar,
                    displayName: "Personal",
                    providerKey: "/cal/a/"
                )
            ],
            for: "a"
        )
        let model = makeModel(
            store: store,
            collectionStore: collectionStore
        )

        await model.load()

        #expect(model.canManageCollections)
        #expect(model.collectionsBySource["a"]?.count == 1)
        #expect(
            model.collectionsBySource["a"]?.first?.displayName == "Personal"
        )
    }

    @Test("DAV setup syncs the discovered calendar immediately and keeps a failed first read retryable")
    @MainActor
    func davSetupStartsInitialSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let localData = FilePIMSourceLocalDataStore(rootURL: root)
        let credentials = InMemoryCredentialStore()
        let collections = InMemoryCollectionStore()
        let coordinator = PIMSourceCoordinator(
            store: InMemorySourceStore(),
            credentials: credentials,
            localData: localData,
            davClient: PIMDAVClient(transport: StubTransport { request in
                Self.response(207, url: request.url!, body: Self.multistatus)
            })
        )
        let model = PIMSourceSettingsModel(
            coordinator: coordinator,
            collectionService: PIMCollectionService(
                coordinator: coordinator, store: collections, credentials: credentials,
                davDiscovery: PIMDAVCollectionDiscovery(transport: Self.collectionDiscoveryTransport())
            ),
            eventSyncService: PIMEventSyncService(
                coordinator: coordinator,
                collectionStore: collections,
                eventStore: JSONPIMEventStore(localDataStore: localData),
                cursorStore: JSONPIMSyncCursorStore(localDataStore: localData),
                credentials: credentials,
                davSync: PIMDAVEventSync(transport: StubTransport { request in
                    #expect(request.httpMethod == "REPORT")
                    return Self.response(503, url: request.url!)
                })
            )
        )
        var form = PIMDAVConnectForm()
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "test"
        let connected = await model.connectDAV(form, linkedAccountID: "mail")
        #expect(connected)
        let source = try #require(model.sources.first)
        #expect(source.linkedAccountID == "mail")
        #expect(source.syncEnabled)
        #expect(source.enabledCapabilities == [.read, .write])
        #expect(source.status == .failed)
        #expect(model.lastError != nil)
        #expect(model.pendingSourceID == nil)
    }

    @Test("connectDAV discovers collections right after connecting")
    @MainActor
    func connectDiscoversCollections() async {
        let collectionStore = InMemoryCollectionStore()
        let model = makeModel(
            collectionStore: collectionStore,
            collectionTransport: Self.collectionDiscoveryTransport()
        )
        var form = PIMDAVConnectForm()
        form.endpointMode = .manual
        form.address = "https://dav.example.com/"
        form.credentialMode = .bearerToken
        form.bearerToken = "token"

        let connected = await model.connectDAV(form)

        #expect(connected)
        let sourceID = model.sources.first?.id
        #expect(sourceID != nil)
        #expect(model.collectionsBySource[sourceID ?? ""]?.count == 1)
        #expect(
            model.collectionsBySource[sourceID ?? ""]?.first?.displayName
                == "Personal"
        )
    }

    @Test("a failed collection refresh keeps the cached list and surfaces an error")
    @MainActor
    func refreshFailureKeepsCollections() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections(
            [
                PIMCollection(
                    id: "a|/cal/a/",
                    sourceID: "a",
                    kind: .calendar,
                    displayName: "Personal",
                    providerKey: "/cal/a/"
                )
            ],
            for: "a"
        )
        let model = makeModel(
            store: store,
            collectionStore: collectionStore,
            collectionTransport: StubTransport { request in
                Self.response(401, url: request.url!)
            }
        )
        await model.load()

        await model.refreshCollections(sourceID: "a")

        #expect(model.lastError != nil)
        #expect(model.collectionsBySource["a"]?.count == 1)
    }

    @Test("toggling collection visibility persists through the service")
    @MainActor
    func toggleCollectionVisibility() async throws {
        let store = InMemorySourceStore()
        try await store.save(Self.source(id: "a"))
        let collectionStore = InMemoryCollectionStore()
        try await collectionStore.saveCollections(
            [
                PIMCollection(
                    id: "a|/cal/a/",
                    sourceID: "a",
                    kind: .calendar,
                    displayName: "Personal",
                    providerKey: "/cal/a/"
                )
            ],
            for: "a"
        )
        let model = makeModel(
            store: store,
            collectionStore: collectionStore
        )
        await model.load()

        await model.setCollectionVisible(
            false,
            collectionID: "a|/cal/a/",
            sourceID: "a"
        )

        #expect(
            model.collectionsBySource["a"]?.first?.isVisible == false
        )
        let stored = await collectionStore.records["a"]
        #expect(stored?.first?.isVisible == false)
    }
}
