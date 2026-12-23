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
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// Browsing-model coverage for the Contacts surface (ADR-0072 #8):
/// cache-only loading, hidden-collection filtering (CardDAV collection
/// and Google groupKeys paths), local search, letter bucketing,
/// staleness, and per-source failure isolation.
@Suite("ContactsBrowsingModel")
@MainActor
struct ContactsBrowsingModelTests {
    // MARK: - In-memory doubles

    private actor SourceStore: PIMSourceStore {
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

    private actor CredentialStore: CalDAVCredentialStore {
        func credential(for account: String) async throws -> CalDAVCredential? {
            nil
        }

        func setCredential(
            _ credential: CalDAVCredential,
            for account: String
        ) async throws {}

        func deleteCredential(for account: String) async throws {}
    }

    private struct StubTransport: PIMDAVTransport {
        let body: String

        func send(
            _ request: URLRequest
        ) async throws -> (Data, HTTPURLResponse) {
            (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 207,
                    httpVersion: nil,
                    headerFields: nil
                )!
            )
        }
    }

    private static let davMultistatus = """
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

    private actor LocalDataStore: PIMSourceLocalDataStore {
        let retainedIDs: [PIMSource.ID]

        init(retainedIDs: [PIMSource.ID] = []) {
            self.retainedIDs = retainedIDs
        }

        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
        func retainedSourceIDs(
            for kind: PIMSourceKind
        ) async throws -> [PIMSource.ID] {
            kind == .contacts ? retainedIDs : []
        }
    }

    private actor CollectionStore: PIMCollectionStore {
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

    private actor ContactStore: PIMContactStore {
        var records: [PIMSource.ID: [PIMContact]] = [:]
        /// Source IDs whose reads should throw — exercises failure
        /// isolation without touching the other sources' caches.
        private var failingSourceIDs: Set<PIMSource.ID> = []

        func failReads(for sourceID: PIMSource.ID) {
            failingSourceIDs.insert(sourceID)
        }

        func contacts(for sourceID: PIMSource.ID) async throws -> [PIMContact] {
            if failingSourceIDs.contains(sourceID) {
                throw CocoaError(.coderReadCorrupt)
            }
            return records[sourceID] ?? []
        }

        func saveContacts(
            _ contacts: [PIMContact],
            for sourceID: PIMSource.ID
        ) async throws {
            records[sourceID] = contacts
        }

        func deleteContacts(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    private actor CursorStore: PIMContactSyncCursorStore {
        func cursor(
            for sourceID: PIMSource.ID,
            scope: String
        ) async throws -> PIMContactSyncCursor? { nil }

        func saveCursor(
            _ cursor: PIMContactSyncCursor,
            for sourceID: PIMSource.ID
        ) async throws {}

        func deleteCursor(
            for sourceID: PIMSource.ID,
            scope: String
        ) async throws {}
    }

    /// Answers every write, and records the requests.
    private actor WriteServer {
        private(set) var requests: [URLRequest] = []

        func send(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            requests.append(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "2"]
            )!
            return (Data(#"{"resourceName":"people/z","etag":"2"}"#.utf8), response)
        }

        func summary() -> [String] {
            requests.map {
                "\($0.httpMethod ?? "") \($0.url?.path ?? "") \($0.value(forHTTPHeaderField: "Authorization") ?? "")"
            }
        }
    }

    // MARK: - Fixtures

    private nonisolated static let fixedNow = Date(
        timeIntervalSince1970: 1_800_000_000
    )

    private static func source(
        id: String,
        kind: PIMSourceKind = .contacts,
        provider: PIMSourceProvider = .cardDAV,
        status: PIMSourceStatus = .ready,
        syncEnabled: Bool = true
    ) -> PIMSource {
        PIMSource(
            id: id,
            kind: kind,
            provider: provider,
            displayName: id,
            syncEnabled: syncEnabled,
            status: status,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(
        id: String,
        sourceID: String,
        isVisible: Bool = true
    ) -> PIMCollection {
        PIMCollection(
            id: id,
            sourceID: sourceID,
            kind: .contacts,
            displayName: id,
            colorHex: nil,
            isReadOnly: false,
            isPrimary: false,
            supportsSyncToken: true,
            providerKey: id,
            providerVersion: nil,
            isVisible: isVisible,
            updatedAt: fixedNow
        )
    }

    private static func contact(
        id: String,
        sourceID: String,
        collectionID: String? = nil,
        displayName: String? = nil,
        groupKeys: [String] = [],
        emails: [PIMContactField] = [],
        syncedAt: Date = fixedNow
    ) -> PIMContact {
        PIMContact(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: id,
            displayName: displayName ?? id,
            emails: emails,
            groupKeys: groupKeys,
            syncedAt: syncedAt
        )
    }

    private func makeModel(
        sources: [PIMSource],
        collections: [PIMSource.ID: [PIMCollection]] = [:],
        contacts: [PIMSource.ID: [PIMContact]] = [:],
        failingSourceIDs: Set<PIMSource.ID> = [],
        retainedSourceIDs: [PIMSource.ID] = [],
        sourceStore: SourceStore = SourceStore(),
        collectionStore: CollectionStore = CollectionStore(),
        contactStore: ContactStore = ContactStore()
    ) async throws -> ContactsBrowsingModel {
        for source in sources {
            try await sourceStore.save(source)
        }
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(retainedIDs: retainedSourceIDs),
            now: { Self.fixedNow }
        )
        for (sourceID, list) in collections {
            try await collectionStore.saveCollections(list, for: sourceID)
        }
        for sourceID in failingSourceIDs {
            await contactStore.failReads(for: sourceID)
        }
        for (sourceID, list) in contacts {
            try await contactStore.saveContacts(list, for: sourceID)
        }
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let contactSyncService = PIMContactSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            contactStore: contactStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        return ContactsBrowsingModel(
            coordinator: coordinator,
            collectionService: collectionService,
            contactSyncService: contactSyncService,
            now: { Self.fixedNow }
        )
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "brev-contacts-retained-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        return url
    }

    // MARK: - Loading

    @Test("load merges cached Google and CardDAV contacts, and an edit goes only to the source that owns the contact")
    func loadMergesSources() async throws {
        var google = Self.source(id: "s1", provider: .google)
        google.linkedAccountID = "google-account"
        google.enabledCapabilities = [.read, .write]
        var dav = Self.source(id: "s2", provider: .cardDAV)
        dav.credentialAccount = "dav-account"
        dav.enabledCapabilities = [.read, .write]
        // A saved contact replaces the cached one by the ID that a sync gives it.
        let zaraKey = "people/z"
        let adaKey = "https://dav.example.org/c2/a.vcf"
        var zara = Self.contact(
            id: PIMContact.makeID(sourceID: "s1", providerItemKey: zaraKey), sourceID: "s1",
            displayName: "Zara"
        )
        var ada = Self.contact(
            id: PIMContact.makeID(sourceID: "s2", providerItemKey: adaKey), sourceID: "s2", collectionID: "c2",
            displayName: "Ada"
        )
        // The same card can be in both address books.
        zara.uid = "shared"
        ada.uid = "shared"
        zara.providerItemKey = zaraKey
        ada.providerItemKey = adaKey
        let sourceStore = SourceStore()
        let collectionStore = CollectionStore()
        let contactStore = ContactStore()
        let model = try await makeModel(
            sources: [google, dav],
            collections: ["s2": [Self.collection(id: "c2", sourceID: "s2")]],
            contacts: ["s1": [zara], "s2": [ada]],
            sourceStore: sourceStore, collectionStore: collectionStore, contactStore: contactStore
        )

        await model.load()

        #expect(model.visibleContacts.map(\.id) == [ada.id, zara.id])
        #expect(model.lastError == nil)
        #expect(model.hasSources)

        let googleServer = WriteServer()
        let davServer = WriteServer()
        let credentials = InMemoryCalDAVCredentialStore()
        try await credentials.setCredential(.bearer(token: "dav"), for: "dav-account")
        let coordinator = PIMSourceCoordinator(store: sourceStore, credentials: credentials, localData: LocalDataStore())
        let editing = ContactsEditingModel(
            writeService: PIMContactWriteService(
                coordinator: coordinator, contactStore: contactStore, credentials: credentials,
                googleWriter: GooglePeopleContactWriter(transport: { await googleServer.send($0) }),
                davWriter: PIMDAVContactWriter(transport: { await davServer.send($0) }),
                googleAccessToken: { $0 }
            ),
            coordinator: coordinator,
            collectionService: PIMCollectionService(coordinator: coordinator, store: collectionStore, credentials: credentials)
        )
        await editing.load()
        var draft = ContactDraft(contact: zara)
        draft.givenName = "Zoe"
        _ = try await editing.save(draft)
        let googleWrites = await googleServer.summary()
        #expect(googleWrites == ["PATCH /v1/people/z:updateContact Bearer google-account"])
        #expect(await davServer.summary().isEmpty)
        #expect(try await contactStore.contacts(for: "s2") == [ada])

        draft = ContactDraft(contact: ada)
        draft.givenName = "Anna"
        _ = try await editing.save(draft)
        #expect(await davServer.summary() == ["PUT /c2/a.vcf Bearer dav"])
        #expect(await googleServer.summary() == googleWrites)

        await model.load()
        #expect(model.visibleContacts.map(\.displayName) == ["Anna", "Zoe"])
        #expect(model.visibleContacts.map(\.sourceID) == ["s2", "s1"])
    }

    @Test("retained contacts load and reveal without an active source")
    func loadRetainedCache() async throws {
        let model = try await makeModel(
            sources: [],
            contacts: [
                "retained": [
                    Self.contact(
                        id: "retained-contact",
                        sourceID: "retained",
                        displayName: "Retained Ada"
                    ),
                ],
            ],
            retainedSourceIDs: ["retained"]
        )

        await model.load()
        #expect(model.retainedSourceIDs == ["retained"])
        #expect(model.hasRetainedCache)
        #expect(model.hasSources)
        #expect(model.sources.isEmpty)
        #expect(model.canSyncAny == false)
        #expect(model.visibleContacts.map(\.id) == ["retained-contact"])

        await model.syncNow(sourceID: "retained")
        #expect(model.lastError == nil)
        await model.revealContact(id: "retained-contact")
        #expect(model.selectedContactID == "retained-contact")
        #expect(model.deepLinkNotice == nil)
    }

    @Test("a deleted retained cache cannot resolve a contact deep link")
    func deletedRetainedCacheMissesDeepLink() async throws {
        let model = try await makeModel(
            sources: [],
            retainedSourceIDs: []
        )

        await model.revealContact(id: "deleted-contact")
        #expect(model.selectedContactID == nil)
        #expect(model.deepLinkNotice != nil)
        #expect(!model.hasSources)
    }

    @Test("coordinator removal leaves readable contacts but not deleted caches")
    func coordinatorRemovalRetainedContacts() async throws {
        let root = try makeTempDir()
        let sourceStore = SourceStore()
        let credentials = CredentialStore()
        let localData = FilePIMSourceLocalDataStore(rootURL: root)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: credentials,
            localData: localData,
            davClient: PIMDAVClient(
                transport: StubTransport(body: Self.davMultistatus)
            ),
            now: { Self.fixedNow }
        )
        let retainedSource = try await coordinator.connectDAVSource(
            kind: .contacts,
            endpoint: .manual(URL(string: "https://dav.example.com/")!),
            displayName: "Retained",
            credential: .bearer(token: "retained")
        )
        let deletedSource = try await coordinator.connectDAVSource(
            kind: .contacts,
            endpoint: .manual(URL(string: "https://dav.example.com/")!),
            displayName: "Deleted",
            credential: .bearer(token: "deleted")
        )
        let contactStore = JSONPIMContactStore(localDataStore: localData)
        try await contactStore.saveContacts(
            [
                Self.contact(
                    id: "retained-exact-id",
                    sourceID: retainedSource.id,
                    displayName: "Retained Ada"
                ),
            ],
            for: retainedSource.id
        )
        try await contactStore.saveContacts(
            [
                Self.contact(
                    id: "deleted-exact-id",
                    sourceID: deletedSource.id,
                    displayName: "Deleted Ada"
                ),
            ],
            for: deletedSource.id
        )

        try await coordinator.removeSource(
            id: retainedSource.id,
            deleteCachedContent: false
        )
        try await coordinator.removeSource(
            id: deletedSource.id,
            deleteCachedContent: true
        )

        let collectionStore = CollectionStore()
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: credentials,
            now: { Self.fixedNow }
        )
        let contactSyncService = PIMContactSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            contactStore: JSONPIMContactStore(localDataStore: localData),
            cursorStore: CursorStore(),
            credentials: credentials,
            now: { Self.fixedNow }
        )
        let model = ContactsBrowsingModel(
            coordinator: coordinator,
            collectionService: collectionService,
            contactSyncService: contactSyncService,
            now: { Self.fixedNow }
        )

        await model.revealContact(id: "retained-exact-id")
        #expect(model.sources.isEmpty)
        #expect(model.retainedSourceIDs == [retainedSource.id])
        #expect(model.hasRetainedCache)
        #expect(model.hasSources)
        #expect(model.canSyncAny == false)
        #expect(model.selectedContactID == "retained-exact-id")
        #expect(model.visibleContacts.map(\.id) == ["retained-exact-id"])
        #expect(model.lastError == nil)

        await model.syncNow(sourceID: retainedSource.id)
        #expect(model.lastError == nil)

        await model.revealContact(id: "deleted-exact-id")
        #expect(model.selectedContactID == nil)
        #expect(model.deepLinkNotice != nil)
    }

    @Test("calendar sources are not loaded into the contacts surface")
    func ignoresCalendarSources() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "addr", kind: .contacts),
                Self.source(
                    id: "cal",
                    kind: .calendar,
                    provider: .calDAV
                ),
            ]
        )

        await model.load()

        #expect(model.sources.map(\.id) == ["addr"])
    }

    @Test("hidden CardDAV collections' contacts stay out of the list")
    func hiddenCollectionsExcluded() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "c1", sourceID: "s1"),
                    Self.collection(
                        id: "c2",
                        sourceID: "s1",
                        isVisible: false
                    ),
                ],
            ],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "shown", sourceID: "s1", collectionID: "c1",
                        displayName: "Shown"
                    ),
                    Self.contact(
                        id: "hidden", sourceID: "s1", collectionID: "c2",
                        displayName: "Hidden"
                    ),
                ],
            ]
        )

        await model.load()

        #expect(model.visibleContacts.map(\.id) == ["shown"])
    }

    @Test("Google group keys resolve inside their account for provenance, hiding and filtering")
    func scopedGoogleGroups() async throws {
        let key = "contactGroups/myContacts"
        var first = Self.collection(id: "s1|\(key)", sourceID: "s1")
        first.providerKey = key
        var second = Self.collection(id: "s2|\(key)", sourceID: "s2", isVisible: false)
        second.providerKey = key
        let alice = Self.contact(id: "alice", sourceID: "s1", groupKeys: [key])
        let bob = Self.contact(id: "bob", sourceID: "s2", groupKeys: [key])
        let model = try await makeModel(
            sources: [Self.source(id: "s1", provider: .google), Self.source(id: "s2", provider: .google)],
            collections: ["s1": [first], "s2": [second]],
            contacts: ["s1": [alice], "s2": [bob]]
        )
        await model.load()
        #expect(model.collection(for: alice)?.id == first.id)
        #expect(model.visibleContacts.map(\.id) == ["alice"])
        model.selectedCollectionID = first.id
        #expect(model.visibleContacts.map(\.id) == ["alice"])
        model.selectedCollectionID = second.id
        #expect(model.visibleContacts.isEmpty)
    }

    @Test("a Google contact hides only when every group is hidden")
    func groupKeysHiddenOnlyWhenAllHidden() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1", provider: .google)],
            collections: [
                "s1": [
                    Self.collection(
                        id: "g1",
                        sourceID: "s1",
                        isVisible: false
                    ),
                    Self.collection(id: "g2", sourceID: "s1"),
                ],
            ],
            contacts: [
                "s1": [
                    // Member of one hidden and one visible group — shows.
                    Self.contact(
                        id: "mixed", sourceID: "s1",
                        displayName: "Mixed",
                        groupKeys: ["g1", "g2"]
                    ),
                    // Member of the hidden group only — hides.
                    Self.contact(
                        id: "allHidden", sourceID: "s1",
                        displayName: "All hidden",
                        groupKeys: ["g1"]
                    ),
                ],
            ]
        )

        await model.load()

        #expect(model.visibleContacts.map(\.id) == ["mixed"])
    }

    @Test("one unreadable source cache keeps the others and reports inline")
    func failureIsolation() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "good"), Self.source(id: "bad"),
            ],
            contacts: [
                "good": [
                    Self.contact(
                        id: "c1", sourceID: "good",
                        displayName: "Kept"
                    ),
                ],
            ],
            failingSourceIDs: ["bad"]
        )

        await model.load()

        #expect(model.visibleContacts.map(\.id) == ["c1"])
        #expect(model.lastError?.contains("bad") == true)
    }

    // MARK: - Search + group filter

    @Test("search matches name, organization, and email locally")
    func searchFilters() async throws {
        var byOrg = Self.contact(
            id: "c2", sourceID: "s1", displayName: "Bo"
        )
        byOrg.organization = "Ogard Labs"
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "c1", sourceID: "s1", displayName: "Ada",
                        emails: [
                            PIMContactField(
                                label: "work",
                                value: "ada@example.com"
                            ),
                        ]
                    ),
                    byOrg,
                ],
            ]
        )
        await model.load()

        model.searchText = "ada@"
        #expect(model.visibleContacts.map(\.id) == ["c1"])

        model.searchText = "OGARD"
        #expect(model.visibleContacts.map(\.id) == ["c2"])

        model.searchText = "   "
        #expect(model.visibleContacts.count == 2)
    }

    @Test("the group filter matches collectionID or groupKeys")
    func groupFilter() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "book", sourceID: "s1"),
                    Self.collection(id: "team", sourceID: "s1"),
                ],
            ],
            contacts: [
                "s1": [
                    // CardDAV record bound to the book collection.
                    Self.contact(
                        id: "dav", sourceID: "s1", collectionID: "book",
                        displayName: "Dav"
                    ),
                    // Google record carrying the team group key.
                    Self.contact(
                        id: "goog", sourceID: "s1",
                        displayName: "Goog",
                        groupKeys: ["team"]
                    ),
                ],
            ]
        )
        await model.load()

        model.selectedCollectionID = "team"
        #expect(model.visibleContacts.map(\.id) == ["goog"])

        model.selectedCollectionID = "book"
        #expect(model.visibleContacts.map(\.id) == ["dav"])

        model.selectedCollectionID = nil
        #expect(model.visibleContacts.count == 2)
    }

    // MARK: - Letter bucketing

    @Test("contacts bucket by initial letter; non-letters trail under #")
    func letterBucketing() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "b", sourceID: "s1", displayName: "Bo"
                    ),
                    Self.contact(
                        id: "a", sourceID: "s1", displayName: "Ada"
                    ),
                    Self.contact(
                        id: "num", sourceID: "s1", displayName: "3M"
                    ),
                ],
            ]
        )

        await model.load()

        #expect(model.sections.map(\.letter) == ["A", "B", "#"])
        #expect(model.sections[0].contacts.map(\.id) == ["a"])
        #expect(model.sections[2].contacts.map(\.id) == ["num"])
    }

    // MARK: - Staleness

    @Test("failed, disconnected and auth-required sources read as stale")
    func staleSources() async throws {
        let model = try await makeModel(
            sources: [
                Self.source(id: "ok", status: .ready),
                Self.source(id: "broken", status: .failed),
                Self.source(id: "auth", status: .authenticationRequired),
                Self.source(id: "off", status: .disconnected),
                Self.source(id: "partial", status: .permissionLimited),
            ]
        )

        await model.load()

        #expect(
            model.staleSources.map(\.id).sorted()
                == ["auth", "broken", "off"]
        )
    }

    @Test("lastSyncAt is the newest cache write")
    func lastSyncAt() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "old", sourceID: "s1",
                        syncedAt: Date(timeIntervalSince1970: 100)
                    ),
                    Self.contact(
                        id: "new", sourceID: "s1",
                        syncedAt: Date(timeIntervalSince1970: 200)
                    ),
                ],
            ]
        )

        await model.load()

        #expect(
            model.lastSyncAt == Date(timeIntervalSince1970: 200)
        )
    }

    // MARK: - Sync gating + selection

    @Test("sync gating follows the service's syncable statuses")
    func canSyncNow() async throws {
        let model = try await makeModel(sources: [])
        let ready = Self.source(id: "r", status: .ready)
        let failed = Self.source(id: "f", status: .failed)
        let connecting = Self.source(id: "c", status: .connecting)
        let auth = Self.source(id: "a", status: .authenticationRequired)

        #expect(model.canSyncNow(ready))
        #expect(model.canSyncNow(failed))
        #expect(!model.canSyncNow(connecting))
        #expect(!model.canSyncNow(auth))
    }

    @Test("a reload drops a selection whose contact left the cache")
    func reconcileSelection() async throws {
        let contactStore = ContactStore()
        let source = Self.source(id: "s1")
        let sourceStore = SourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let contactSyncService = PIMContactSyncService(
            coordinator: coordinator,
            collectionStore: CollectionStore(),
            contactStore: contactStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let model = ContactsBrowsingModel(
            coordinator: coordinator,
            contactSyncService: contactSyncService,
            now: { Self.fixedNow }
        )
        try await contactStore.saveContacts(
            [Self.contact(id: "c1", sourceID: "s1", displayName: "Ada")],
            for: "s1"
        )
        await model.load()
        model.selectedContactID = "c1"

        // The next generation no longer contains the contact — the
        // selection must clear rather than point at a dead record.
        try await contactStore.saveContacts([], for: "s1")
        await model.load()

        #expect(model.selectedContactID == nil)
    }

    // MARK: - Deep links

    @Test("revealContact selects the record and clears the filters")
    func revealContactSelects() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "c1", sourceID: "s1"),
                    Self.collection(id: "c2", sourceID: "s1"),
                ],
            ],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "ct1", sourceID: "s1", collectionID: "c2",
                        displayName: "Ada"
                    ),
                ],
            ]
        )
        await model.load()
        model.searchText = "unrelated"
        model.selectedCollectionID = "c1"

        await model.revealContact(id: "ct1")

        #expect(model.selectedContactID == "ct1")
        #expect(model.searchText == "")
        #expect(model.selectedCollectionID == nil)
        #expect(model.deepLinkNotice == nil)
    }

    @Test("revealContact on a missing record clears the selection and reports")
    func revealContactMiss() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "ct1", sourceID: "s1", displayName: "Ada"
                    ),
                ],
            ]
        )
        await model.load()
        model.selectedContactID = "ct1"

        await model.revealContact(id: "gone")

        #expect(model.selectedContactID == nil)
        #expect(model.deepLinkNotice != nil)
    }

    @Test("revealContact loads the cache when the window is cold")
    func revealContactColdLoad() async throws {
        let model = try await makeModel(
            sources: [Self.source(id: "s1")],
            contacts: [
                "s1": [
                    Self.contact(
                        id: "ct1", sourceID: "s1", displayName: "Ada"
                    ),
                ],
            ]
        )
        // No explicit load() — the reveal must load before it judges
        // a hit or a miss.
        await model.revealContact(id: "ct1")

        #expect(model.selectedContactID == "ct1")
        #expect(model.deepLinkNotice == nil)
    }
}
