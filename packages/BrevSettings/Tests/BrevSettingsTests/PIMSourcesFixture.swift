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

/// Seeded Google calendar + contacts sources and a DAV calendar, so the
/// settings show source switches and a long contact-group list.
@MainActor
enum PIMSourcesFixture {
    actor SourceStore: PIMSourceStore {
        var records: [PIMSource]
        init(_ records: [PIMSource]) { self.records = records }
        func allSources() async throws -> [PIMSource] { records }
        func save(_ source: PIMSource) async throws {}
        func deleteSource(id: PIMSource.ID) async throws {}
    }

    actor CollectionStore: PIMCollectionStore {
        var records: [PIMSource.ID: [PIMCollection]]
        init(_ records: [PIMSource.ID: [PIMCollection]]) { self.records = records }
        func collections(for sourceID: PIMSource.ID) async throws -> [PIMCollection] { records[sourceID] ?? [] }
        func saveCollections(_ collections: [PIMCollection], for sourceID: PIMSource.ID) async throws {}
        func deleteCollections(for sourceID: PIMSource.ID) async throws {}
    }

    struct LocalData: PIMSourceLocalDataStore {
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
    }

    /// - Parameter accountID: The mail account the Google sources belong to.
    static func services(
        accountID: BrevAccount.ID = "demo", email: String = "henrik@ogard.example"
    ) -> (coordinator: PIMSourceCoordinator, collections: PIMCollectionService) {
        let sources = [
            PIMSource(id: "g-cal", kind: .calendar, provider: .google, linkedAccountID: accountID,
                      displayName: email, syncEnabled: true, status: .ready),
            PIMSource(id: "g-con", kind: .contacts, provider: .google, linkedAccountID: accountID,
                      displayName: email, status: .ready),
            PIMSource(id: "dav", kind: .calendar, provider: .calDAV, displayName: "dav.example.com",
                      endpointURL: URL(string: "https://dav.example.com/"), status: .ready)
        ]
        func collection(_ id: String, _ source: String, _ kind: PIMSourceKind, _ name: String,
                        primary: Bool = false, readOnly: Bool = false, color: String? = nil) -> PIMCollection {
            PIMCollection(id: id, sourceID: source, kind: kind, displayName: name, colorHex: color,
                          isReadOnly: readOnly, isPrimary: primary, providerKey: id)
        }
        let groups = ["All contacts", "Blocked", "Family", "Coworkers", "Chat contacts", "Starred", "Friends"]
        let collections: [PIMSource.ID: [PIMCollection]] = [
            "g-cal": [collection("c1", "g-cal", .calendar, email, primary: true, color: "#4FC3F7")],
            "g-con": [collection("my", "g-con", .contacts, "My contacts", primary: true, readOnly: true)]
                + groups.map { collection($0, "g-con", .contacts, $0, readOnly: true) },
            "dav": [collection("qa", "dav", .calendar, "QA Calendar", color: "#E57373")]
        ]
        let credentials = InMemoryCalDAVCredentialStore()
        let coordinator = PIMSourceCoordinator(
            store: SourceStore(sources),
            credentials: credentials,
            localData: LocalData()
        )
        return (coordinator, PIMCollectionService(
            coordinator: coordinator,
            store: CollectionStore(collections),
            credentials: credentials
        ))
    }

    static func model() async throws -> PIMSourceSettingsModel {
        let sample = services()
        let model = PIMSourceSettingsModel(coordinator: sample.coordinator, collectionService: sample.collections)
        await model.load()
        return model
    }
}
