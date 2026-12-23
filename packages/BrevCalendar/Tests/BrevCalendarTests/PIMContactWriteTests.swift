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

@Suite("PIMContactWrite")
struct PIMContactWriteTests {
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

        init(steps: [Step]) { self.steps = steps }

        func send(
            _ request: URLRequest
        ) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !steps.isEmpty else {
                throw URLError(.cannotConnectToHost)
            }
            let step = steps.removeFirst()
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

    private actor InMemoryContactStore: PIMContactStore {
        var records: [PIMSource.ID: [PIMContact]] = [:]

        func contacts(for sourceID: PIMSource.ID) async throws -> [PIMContact] {
            records[sourceID] ?? []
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

    // MARK: - Fixtures

    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private static func source(
        provider: PIMSourceProvider = .cardDAV,
        write: Bool = true,
        credentialAccount: String? = "dav-acct"
    ) -> PIMSource {
        PIMSource(
            id: "pim-test",
            kind: .contacts,
            provider: provider,
            linkedAccountID: provider == .google ? "acct-1" : nil,
            displayName: "Test",
            credentialAccount: provider == .cardDAV
                ? credentialAccount : nil,
            enabledCapabilities: write ? [.read, .write] : [.read],
            status: .ready,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(
        id: String = "book1",
        sourceID: String = "pim-test",
        providerKey: String = "https://dav.example.com/contacts/henrik/book/",
        isReadOnly: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: id,
            sourceID: sourceID,
            kind: .contacts,
            displayName: id,
            colorHex: nil,
            isReadOnly: isReadOnly,
            isPrimary: true,
            supportsSyncToken: true,
            providerKey: providerKey,
            providerVersion: nil,
            isVisible: true,
            updatedAt: fixedNow
        )
    }

    private static func contact(
        sourceID: String = "pim-test",
        providerItemKey: String = "https://dav.example.com/contacts/henrik/book/c-1.vcf",
        etag: String? = "\"v1\"",
        uid: String? = "uid-c@brev",
        rawPayload: String? = nil
    ) -> PIMContact {
        PIMContact(
            id: PIMContact.makeID(
                sourceID: sourceID,
                providerItemKey: providerItemKey
            ),
            sourceID: sourceID,
            collectionID: "book1",
            providerItemKey: providerItemKey,
            providerVersion: etag,
            uid: uid,
            displayName: "Henrik Ogard",
            givenName: "Henrik",
            familyName: "Ogard",
            emails: [PIMContactField(label: "work", value: "h@example.com")],
            rawPayload: rawPayload,
            syncedAt: fixedNow
        )
    }

    private func makeService(
        source: PIMSource,
        googleTransport: ScriptedTransport? = nil,
        davTransport: ScriptedTransport? = nil,
        contactStore: InMemoryContactStore = InMemoryContactStore(),
        offlineQueue: PIMOfflineWriteQueue? = nil
    ) async throws -> PIMContactWriteService {
        let sourceStore = InMemorySourceStore()
        try await sourceStore.save(source)
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: InMemoryCredentialStore(),
            localData: InMemoryLocalDataStore(),
            now: { Self.fixedNow }
        )
        let credentials = InMemoryCredentialStore()
        if let account = source.credentialAccount {
            try await credentials.setCredential(
                .basic(username: "u", password: "p"),
                for: account
            )
        }
        return PIMContactWriteService(
            coordinator: coordinator,
            contactStore: contactStore,
            credentials: credentials,
            googleWriter: GooglePeopleContactWriter { request in
                guard let googleTransport else {
                    throw URLError(.cannotConnectToHost)
                }
                return try await googleTransport.send(request)
            },
            davWriter: PIMDAVContactWriter { request in
                guard let davTransport else {
                    throw URLError(.cannotConnectToHost)
                }
                return try await davTransport.send(request)
            },
            offlineQueue: offlineQueue,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
    }

    // MARK: - vCard writer

    @Test("vCard emits structured name, labeled fields, and REV")
    func vcardEmission() {
        var contact = Self.contact()
        contact.nickname = "HK"
        contact.phones = [PIMContactField(label: "cell", value: "+47 999")]
        contact.addresses = [PIMContactAddress(
            label: "home",
            street: "Gate 1",
            city: "Oslo",
            postalCode: "0150",
            country: "Norway"
        )]
        contact.groupKeys = ["Friends"]
        let vcard = PIMVCardWriter.vcard(
            for: contact,
            revisedAt: Self.fixedNow
        )
        #expect(vcard.contains("BEGIN:VCARD"))
        #expect(vcard.contains("VERSION:3.0"))
        #expect(vcard.contains("UID:uid-c@brev"))
        #expect(vcard.contains("FN:Henrik Ogard"))
        #expect(vcard.contains("N:Ogard;Henrik;;;"))
        #expect(vcard.contains("NICKNAME:HK"))
        #expect(vcard.contains("EMAIL;TYPE=work:h@example.com"))
        #expect(vcard.contains("TEL;TYPE=cell:+47 999"))
        #expect(vcard.contains("ADR;TYPE=home:;;Gate 1;Oslo;;0150;Norway"))
        #expect(vcard.contains("CATEGORIES:Friends"))
        #expect(vcard.contains("REV:2027-01-"))
        #expect(vcard.hasSuffix("END:VCARD\r\n"))
    }

    @Test("vCard escapes TEXT separators and folds at 75 octets")
    func vcardEscaping() {
        var contact = Self.contact()
        contact.note = "Line one\nLine two, with; separators \\ and more"
        let vcard = PIMVCardWriter.vcard(
            for: contact,
            revisedAt: Self.fixedNow
        )
        for line in vcard.components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 75)
        }
        let parsed = PIMVCardParser.parse(vcard)
        #expect(parsed?.note == contact.note)
    }

    @Test("mergedVCard preserves unknown properties and regenerates managed ones")
    func vcardMerge() {
        let raw = [
            "BEGIN:VCARD",
            "VERSION:4.0",
            "UID:uid-c@brev",
            "FN:Old Name",
            "BDAY:1990-04-12",
            "X-SOCIALPROFILE;TYPE=twitter:https://x.com/h",
            "END:VCARD",
        ].joined(separator: "\r\n")
        var contact = Self.contact(rawPayload: raw)
        contact.displayName = "New Name"
        contact.dates = [
            PIMContactDate(
                label: "birthday",
                year: 1990,
                month: 4,
                day: 12
            ),
        ]
        let merged = PIMVCardWriter.mergedVCard(
            for: contact,
            revisedAt: Self.fixedNow
        )
        #expect(merged.contains("VERSION:4.0"))
        // BDAY is managed — regenerated from the model, same value.
        #expect(merged.contains("BDAY:1990-04-12"))
        #expect(merged.contains("X-SOCIALPROFILE;TYPE=twitter:https://x.com/h"))
        #expect(merged.contains("FN:New Name"))
        #expect(!merged.contains("FN:Old Name"))
    }

    // MARK: - Google writer

    @Test("Google create POSTs the mapped person to people:createContact")
    func googleCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e1\""}"#),
        ])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        var contact = Self.contact(providerItemKey: "", etag: nil)
        contact.groupKeys = ["contactGroups/friends", "contactGroups/myContacts"]
        let result = try await writer.create(contact, accessToken: "token")
        #expect(result.resourceName == "people/c1")
        #expect(result.etag == "\"e1\"")
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(
            request.url?.absoluteString
                == "https://people.googleapis.com/v1/people:createContact"
        )
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        let names = try #require(json["names"] as? [[String: Any]])
        #expect(names.first?["givenName"] as? String == "Henrik")
        #expect(names.first?["familyName"] as? String == "Ogard")
        let emails = try #require(json["emailAddresses"] as? [[String: Any]])
        #expect(emails.first?["value"] as? String == "h@example.com")
        #expect(emails.first?["type"] as? String == "work")
        // myContacts is implicit — never sent back.
        let memberships = try #require(
            json["memberships"] as? [[String: Any]]
        )
        #expect(memberships.count == 1)
        #expect(json["etag"] == nil)
    }

    @Test("Google update PATCHes with updatePersonFields and the etag")
    func googleUpdate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e2\""}"#),
        ])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        let contact = Self.contact(
            providerItemKey: "people/c1",
            etag: "\"e1\""
        )
        let result = try await writer.update(contact, accessToken: "token")
        #expect(result.etag == "\"e2\"")
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PATCH")
        #expect(
            request.url?.absoluteString.contains(
                "people/c1:updateContact?updatePersonFields="
            ) == true
        )
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(json["etag"] as? String == "\"e1\"")
        // Photos are never in the writable mask — sync keeps URL refs.
        #expect(
            request.url?.absoluteString.contains("photos") == false
        )
    }

    @Test("Google update sends the groups of an existing contact when one has changed")
    func googleUpdateGroups() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e2\""}"#),
        ])
        let writer = GooglePeopleContactWriter(transport: { try await transport.send($0) })
        var contact = Self.contact(
            providerItemKey: "people/c1",
            rawPayload: #"{"memberships":[{"contactGroupMembership":{"contactGroupResourceName":"contactGroups/myContacts"}},"#
                + #"{"contactGroupMembership":{"contactGroupResourceName":"contactGroups/friends"}}]}"#
        )
        contact.groupKeys = ["contactGroups/myContacts", "contactGroups/family"]
        _ = try await writer.update(contact, accessToken: "token")

        let request = try #require(transport.requests.first)
        #expect(request.url?.query()?.contains("memberships") == true)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["memberships"] as? [[String: [String: String]]] == [
            ["contactGroupMembership": ["contactGroupResourceName": "contactGroups/myContacts"]],
            ["contactGroupMembership": ["contactGroupResourceName": "contactGroups/family"]],
        ])
    }

    @Test("Google update maps a 400 FAILED_PRECONDITION to conflict")
    func googleUpdateConflict() async throws {
        let transport = ScriptedTransport(steps: [
            .response(400, body: #"{"error":{"status":"FAILED_PRECONDITION"}}"#),
            .response(400, body: #"{"error":{"status":"INVALID_ARGUMENT"}}"#),
        ])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        let contact = Self.contact(providerItemKey: "people/c1")
        await #expect(
            throws: GooglePeopleContactWriter.WriteError.conflict
        ) {
            try await writer.update(contact, accessToken: "token")
        }
        await #expect(
            throws: PIMWriteInterruption.rejected(reason: "INVALID_ARGUMENT")
        ) {
            try await writer.update(contact, accessToken: "token")
        }
    }

    @Test("Google delete accepts 404")
    func googleDelete() async throws {
        let transport = ScriptedTransport(steps: [.response(404)])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        try await writer.delete(
            Self.contact(providerItemKey: "people/c1"),
            accessToken: "token"
        )
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(
            request.url?.absoluteString
                == "https://people.googleapis.com/v1/people/c1:deleteContact"
        )
    }

    // MARK: - CardDAV writer

    @Test("CardDAV create PUTs vCard with If-None-Match to the UID resource")
    func davCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-1\""]),
        ])
        let writer = PIMDAVContactWriter(
            transport: { try await transport.send($0) }
        )
        let result = try await writer.create(
            Self.contact(),
            vcard: "BEGIN:VCARD\r\nEND:VCARD\r\n",
            in: Self.collection(),
            credential: .basic(username: "u", password: "p")
        )
        #expect(result.etag == "\"dav-1\"")
        #expect(
            result.resourceURL.absoluteString
                == "https://dav.example.com/contacts/henrik/book/uid-c-brev.vcf"
        )
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(
            request.value(forHTTPHeaderField: "Content-Type")
                == "text/vcard; charset=utf-8"
        )
    }

    @Test("CardDAV update PUTs to the stored href with If-Match")
    func davUpdate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, headers: ["ETag": "\"dav-2\""]),
        ])
        let writer = PIMDAVContactWriter(
            transport: { try await transport.send($0) }
        )
        let result = try await writer.update(
            Self.contact(etag: "\"dav-1\""),
            vcard: "BEGIN:VCARD\r\nEND:VCARD\r\n",
            credential: .basic(username: "u", password: "p")
        )
        #expect(result.etag == "\"dav-2\"")
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/contacts/henrik/book/c-1.vcf"
        )
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"dav-1\"")
    }

    @Test("CardDAV delete accepts 404 and maps 412 to conflict")
    func davDelete() async throws {
        let transport = ScriptedTransport(steps: [
            .response(404),
            .response(412),
        ])
        let writer = PIMDAVContactWriter(
            transport: { try await transport.send($0) }
        )
        try await writer.delete(
            Self.contact(),
            credential: .basic(username: "u", password: "p")
        )
        await #expect(
            throws: PIMDAVContactWriter.WriteError.conflict
        ) {
            try await writer.delete(
                Self.contact(),
                credential: .basic(username: "u", password: "p")
            )
        }
    }

    // MARK: - Service

    @Test("canWrite gates on kind, capability, provider, and read-only")
    func canWriteGating() async throws {
        let service = try await makeService(source: Self.source())
        var disconnected = Self.source()
        disconnected.status = .disconnected
        #expect(!service.canWrite(source: disconnected, collection: Self.collection()))
        #expect(
            service.canWrite(
                source: Self.source(),
                collection: Self.collection()
            )
        )
        #expect(
            !service.canWrite(
                source: Self.source(write: false),
                collection: Self.collection()
            )
        )
        #expect(
            !service.canWrite(
                source: Self.source(),
                collection: Self.collection(isReadOnly: true)
            )
        )
        #expect(
            !service.canWrite(
                source: Self.source(provider: .calDAV),
                collection: Self.collection()
            )
        )
        #expect(
            service.canWrite(
                source: Self.source(provider: .google),
                collection: nil
            )
        )
    }

    @Test("Google create lands the chosen group as a membership and caches")
    func serviceGoogleCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c9","etag":"\"e9\""}"#),
        ])
        let store = InMemoryContactStore()
        let service = try await makeService(
            source: Self.source(provider: .google),
            googleTransport: transport,
            contactStore: store
        )
        let group = Self.collection(
            id: "friends",
            providerKey: "contactGroups/friends"
        )
        var draft = Self.contact(
            providerItemKey: "draft",
            etag: nil,
            uid: nil
        )
        draft.collectionID = nil
        let saved = try await service.create(
            draft,
            in: group,
            source: Self.source(provider: .google)
        )
        #expect(saved.providerItemKey == "people/c9")
        #expect(saved.groupKeys.contains("contactGroups/friends"))
        #expect(saved.uid?.hasSuffix("@brev") == true)
        let cached = try await store.contacts(for: "pim-test")
        #expect(cached.count == 1)
        #expect(cached.first?.providerItemKey == "people/c9")
    }

    @Test("a pending CardDAV creation cannot authorize removing the original")
    func pendingContactCreation() async throws {
        let transport = ScriptedTransport(steps: [.response(202)])
        let writer = PIMDAVContactWriter(transport: { try await transport.send($0) })
        await #expect(throws: PIMDAVContactWriter.WriteError.invalidResponse) {
            try await writer.create(Self.contact(), vcard: "BEGIN:VCARD\r\nEND:VCARD\r\n", in: Self.collection(),
                                    credential: .bearer(token: "pw"))
        }
        #expect(transport.requests.count == 1)
    }

    @Test("moving a contact requires a completed copy and a conditional delete", arguments: [0, 202, 204, 412])
    func moveContact(status: Int) async throws {
        let source = Self.source()
        let store = InMemoryContactStore()
        let queue = PIMOfflineWriteQueue.inMemory()
        let original = Self.contact(rawPayload: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-c@brev\r\nX-KEEP:yes\r\nEND:VCARD\r\n")
        try await store.saveContacts([original], for: source.id)
        var edited = original
        edited.displayName = "New Name"
        let target = Self.collection(id: "book2", providerKey: "https://dav.example.com/contacts/henrik/other/")
        let transport = ScriptedTransport(steps: status == 0 ? [] : [
            .response(status == 202 ? 202 : 201, headers: ["ETag": "\"v2\""]), .response(status),
        ])
        let service = try await makeService(source: source, davTransport: transport, contactStore: store, offlineQueue: queue)
        do {
            let moved = try await service.move(edited, from: Self.collection(), to: target, source: source)
            #expect(status == 204)
            #expect(moved.collectionID == target.id)
            #expect(moved.uid == original.uid)
        } catch {
            #expect(status != 204)
        }
        let cached = try await store.contacts(for: source.id)
        #expect(cached.contains(original) == (status != 204))
        #expect(cached.count == (status == 412 ? 2 : 1))
        #expect(try await queue.pendingWriteCount(for: source.id) == 0)
        let put = try #require(transport.requests.first)
        #expect(put.httpMethod == "PUT")
        #expect(put.value(forHTTPHeaderField: "If-None-Match") == "*")
        let body = try String(decoding: #require(put.httpBody), as: UTF8.self)
        #expect(body.contains("X-KEEP:yes"))
        #expect(body.contains("FN:New Name"))
        if status == 0 || status == 202 {
            #expect(transport.requests.count == 1)
        } else {
            let delete = try #require(transport.requests.last)
            #expect(delete.httpMethod == "DELETE")
            #expect(delete.url?.absoluteString == original.providerItemKey)
            #expect(delete.value(forHTTPHeaderField: "If-Match") == original.providerVersion)
        }
    }

    @Test("contact moves stop before PUT for stale or queued changes", arguments: [false, true])
    func rejectUnconfirmedMove(queued: Bool) async throws {
        let source = Self.source()
        let store = InMemoryContactStore()
        let queue = PIMOfflineWriteQueue.inMemory()
        let original = Self.contact()
        let cached = queued ? original : Self.contact(etag: "new-version")
        try await store.saveContacts([cached], for: source.id)
        if queued {
            try await queue.enqueue(PIMOfflineWriteOperation(
                sourceID: source.id, payload: .updateContact(contact: cached),
                localItemID: cached.id, itemTitle: cached.displayName
            ))
        }
        let target = Self.collection(id: "book2", providerKey: "https://dav.example.com/contacts/henrik/other/")
        let transport = ScriptedTransport(steps: [])
        let service = try await makeService(source: source, davTransport: transport, contactStore: store, offlineQueue: queue)
        await #expect(throws: PIMContactWriteService.WriteError.conflict) {
            try await service.move(original, from: Self.collection(), to: target, source: source)
        }
        #expect(transport.requests.isEmpty)
        #expect(try await store.contacts(for: source.id) == [cached])
        #expect(try await queue.pendingWriteCount(for: source.id) == (queued ? 1 : 0))
    }

    @Test("CardDAV create PUTs and caches the provider identity")
    func serviceDavCreate() async throws {
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-9\""]),
        ])
        let store = InMemoryContactStore()
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        var draft = Self.contact(
            providerItemKey: "draft",
            etag: nil,
            uid: nil
        )
        let saved = try await service.create(
            draft,
            in: Self.collection(),
            source: Self.source()
        )
        #expect(
            saved.providerItemKey.hasSuffix(".vcf")
        )
        #expect(saved.providerVersion == "\"dav-9\"")
        #expect(saved.collectionID == "book1")
        let request = try #require(transport.requests.first)
        let body = try String(
            decoding: #require(request.httpBody),
            as: UTF8.self
        )
        #expect(body.contains("FN:Henrik Ogard"))
        #expect(body.contains("UID:"))
    }

    @Test("CardDAV update merges into the raw payload and stores the new etag")
    func serviceDavUpdate() async throws {
        let raw = [
            "BEGIN:VCARD",
            "VERSION:4.0",
            "UID:uid-c@brev",
            "FN:Old",
            "BDAY:1990-04-12",
            "END:VCARD",
        ].joined(separator: "\r\n")
        let transport = ScriptedTransport(steps: [
            .response(200, headers: ["ETag": "\"dav-2\""]),
        ])
        let store = InMemoryContactStore()
        try await store.saveContacts(
            [Self.contact(rawPayload: raw)],
            for: "pim-test"
        )
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        var edit = Self.contact(rawPayload: raw)
        edit.displayName = "New"
        edit.dates = [
            PIMContactDate(
                label: "birthday",
                year: 1990,
                month: 4,
                day: 12
            ),
        ]
        let saved = try await service.update(edit, source: Self.source())
        #expect(saved.providerVersion == "\"dav-2\"")
        let request = try #require(transport.requests.first)
        let body = try String(
            decoding: #require(request.httpBody),
            as: UTF8.self
        )
        #expect(body.contains("FN:New"))
        #expect(body.contains("BDAY:1990-04-12"))
        #expect(body.contains("VERSION:4.0"))
        // The merged payload becomes the new rawPayload so the next
        // sync still round-trips the unknown fields.
        #expect(saved.rawPayload?.contains("BDAY") == true)
    }

    @Test("delete removes the contact remotely and from the cache")
    func serviceDelete() async throws {
        let transport = ScriptedTransport(steps: [.response(204)])
        let store = InMemoryContactStore()
        try await store.saveContacts([Self.contact()], for: "pim-test")
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        try await service.delete(Self.contact(), source: Self.source())
        let cached = try await store.contacts(for: "pim-test")
        #expect(cached.isEmpty)
    }

    @Test("a stale delete cannot follow a copied UID into another address book")
    func deleteAfterAddressBookMove() async throws {
        let original = Self.contact()
        var copy = Self.contact(providerItemKey: "https://dav.example.com/contacts/henrik/other/c-1.vcf", etag: "\"copy\"")
        copy.collectionID = "book2"
        let transport = ScriptedTransport(steps: [.response(204)])
        let store = InMemoryContactStore()
        try await store.saveContacts([copy], for: original.sourceID)
        let service = try await makeService(source: Self.source(), davTransport: transport, contactStore: store)

        try await service.delete(original, source: Self.source())

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == original.providerItemKey)
        #expect(request.value(forHTTPHeaderField: "If-Match") == original.providerVersion)
        #expect(try await store.contacts(for: original.sourceID) == [copy])
    }

    @Test("a reused CardDAV href cannot overwrite or delete a different person", arguments: [
        ("old", "new"), ("old", nil), (nil, "new"), (nil, nil)
    ] as [(String?, String?)])
    func rejectReusedHref(uids: (String?, String?)) async throws {
        let original = Self.contact(uid: uids.0)
        let replacement = Self.contact(etag: "\"new\"", uid: uids.1)
        let transport = ScriptedTransport(steps: [.response(204), .response(204)])
        let store = InMemoryContactStore()
        try await store.saveContacts([replacement], for: replacement.sourceID)
        let service = try await makeService(source: Self.source(), davTransport: transport, contactStore: store)
        await #expect(throws: PIMContactWriteService.WriteError.conflict) {
            try await service.update(original, source: Self.source())
        }
        await #expect(throws: PIMContactWriteService.WriteError.conflict) {
            try await service.delete(original, source: Self.source())
        }
        #expect(transport.requests.isEmpty)
        #expect(try await store.contacts(for: replacement.sourceID) == [replacement])
    }

    @Test("contacts and address books must belong to the source doing the write")
    func foreignContactAndBook() async throws {
        let transport = ScriptedTransport(steps: [.response(201), .response(204), .response(204)])
        let source = Self.source()
        let service = try await makeService(source: source, davTransport: transport)
        let other = Self.contact(sourceID: "other")
        var calendar = Self.collection()
        calendar.kind = .calendar
        #expect(!service.canWrite(source: source, collection: Self.collection(sourceID: "other")))
        #expect(!service.canWrite(source: source, collection: calendar))
        await #expect(throws: PIMContactWriteService.WriteError.notWritable) {
            try await service.create(other, in: Self.collection(), source: source)
        }
        await #expect(throws: PIMContactWriteService.WriteError.notWritable) {
            try await service.update(other, source: source)
        }
        await #expect(throws: PIMContactWriteService.WriteError.notWritable) {
            try await service.delete(other, source: source)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("offline writes reject foreign contacts and reused hrefs even on retry", arguments: [false, true])
    func replayChecksIdentity(retry: Bool) async throws {
        let source = Self.source()
        let original = Self.contact()
        let transport = ScriptedTransport(steps: [])
        let store = InMemoryContactStore()
        try await store.saveContacts([Self.contact(uid: "new-person")], for: source.id)
        let service = try await makeService(source: source, davTransport: transport, contactStore: store)
        let context = PIMOfflineWriteReplayContext(resolveLatestPrecondition: retry)
        for item in [original, Self.contact(sourceID: "other")] {
            let operation = PIMOfflineWriteOperation(
                sourceID: source.id, payload: .deleteContact(contact: item), localItemID: item.id, itemTitle: item.displayName
            )
            let outcome = await service.replayOperation(operation, context: context)
            guard case .conflicted(let reason, _) = outcome else {
                Issue.record("Expected a conflict before contacting the provider")
                continue
            }
            #expect(reason == (item.sourceID == source.id ? .preconditionFailed : .rejectedByServer))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("update sends the synced etag when the caller's copy is stale")
    func serviceUpdateRebasesStaleEtag() async throws {
        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"dav-3\""]),
        ])
        let store = InMemoryContactStore()
        let raw = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uid-c@brev\r\nFN:Old\r\nX-OTHER:latest\r\nEND:VCARD\r\n"
        try await store.saveContacts(
            [Self.contact(etag: "\"dav-2\"", rawPayload: raw)],
            for: "pim-test"
        )
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        // The caller holds the pre-sync copy — like a draft captured
        // before a remote bump. The write must carry the synced etag.
        var edit = Self.contact(etag: "\"dav-1\"", rawPayload: raw.replacingOccurrences(of: "latest", with: "obsolete"))
        edit.displayName = "Edited"
        let saved = try await service.update(edit, source: Self.source())
        #expect(saved.providerVersion == "\"dav-3\"")
        let request = try #require(transport.requests.first)
        let body = try String(decoding: #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("FN:Edited"))
        #expect(body.contains("X-OTHER:latest"))
        #expect(!body.contains("obsolete"))
        #expect(
            request.value(forHTTPHeaderField: "If-Match") == "\"dav-2\""
        )
    }

    @Test("update re-keys a draft whose href the server renamed")
    func serviceUpdateRekeysRenamedHref() async throws {
        let transport = ScriptedTransport(steps: [
            .response(204, headers: ["ETag": "\"dav-3\""]),
        ])
        let store = InMemoryContactStore()
        // Sync already merged the rename: the cache holds only the
        // live href. The caller's copy still points at the dead one.
        let live = Self.contact(
            providerItemKey:
            "https://dav.example.com/contacts/henrik/book/c-1-v2.vcf",
            etag: "\"dav-2\""
        )
        try await store.saveContacts([live], for: "pim-test")
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        let stale = Self.contact(
            providerItemKey:
            "https://dav.example.com/contacts/henrik/book/c-1.vcf",
            etag: "\"dav-1\""
        )
        let saved = try await service.update(
            stale,
            source: Self.source()
        )
        #expect(saved.id == live.id)
        #expect(saved.providerVersion == "\"dav-3\"")
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/contacts/henrik/book/c-1-v2.vcf"
        )
        #expect(
            request.value(forHTTPHeaderField: "If-Match") == "\"dav-2\""
        )
        let cached = try await store.contacts(for: "pim-test")
        #expect(cached.map(\.id) == [live.id])
    }

    @Test("delete re-targets a renamed href and clears the record")
    func serviceDeleteRekeysRenamedHref() async throws {
        let transport = ScriptedTransport(steps: [.response(204)])
        let store = InMemoryContactStore()
        let live = Self.contact(
            providerItemKey:
            "https://dav.example.com/contacts/henrik/book/c-1-v2.vcf",
            etag: "\"dav-2\""
        )
        try await store.saveContacts([live], for: "pim-test")
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        let stale = Self.contact(
            providerItemKey:
            "https://dav.example.com/contacts/henrik/book/c-1.vcf",
            etag: "\"dav-1\""
        )
        try await service.delete(stale, source: Self.source())
        let request = try #require(transport.requests.first)
        #expect(
            request.url?.absoluteString
                == "https://dav.example.com/contacts/henrik/book/c-1-v2.vcf"
        )
        #expect(
            request.value(forHTTPHeaderField: "If-Match") == "\"dav-2\""
        )
        let cached = try await store.contacts(for: "pim-test")
        #expect(cached.isEmpty)
    }

    @Test("writes on a read-enabled source throw notWritable")
    func serviceReadOnly() async throws {
        let service = try await makeService(
            source: Self.source(write: false)
        )
        await #expect(
            throws: PIMContactWriteService.WriteError.notWritable
        ) {
            try await service.create(
                Self.contact(),
                in: Self.collection(),
                source: Self.source(write: false)
            )
        }
    }

    // MARK: - Photos, dates, URLs

    /// A minimal JPEG header — enough for the writer's media sniffing.
    private static let jpegData = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
    ])

    @Test("vCard emits inline photo, dates, and URLs")
    func vcardPhotoDatesUrls() {
        var contact = Self.contact()
        contact.photoData = Self.jpegData
        contact.dates = [
            PIMContactDate(
                label: "birthday", year: nil, month: 4, day: 12
            ),
            PIMContactDate(
                label: "anniversary", year: 2015, month: 6, day: 1
            ),
            PIMContactDate(
                label: "nameday", year: 2020, month: 2, day: 29
            ),
        ]
        contact.urls = [
            PIMContactField(label: "home", value: "https://h.example.com"),
        ]
        let vcard = PIMVCardWriter.vcard(
            for: contact,
            revisedAt: Self.fixedNow
        )
        // vCard 3 spelling: TYPE + ENCODING=b, base64 payload folded.
        #expect(vcard.contains("PHOTO;TYPE=JPEG;ENCODING=b:"))
        #expect(vcard.contains("BDAY:--04-12"))
        // v3 has no ANNIVERSARY — it lands as the X-ABDATE extension.
        #expect(vcard.contains("X-ABDATE;TYPE=ANNIVERSARY:2015-06-01"))
        #expect(vcard.contains("X-ABDATE;TYPE=NAMEDAY:2020-02-29"))
        #expect(vcard.contains("URL;TYPE=home:https://h.example.com"))
        // The emitted card parses back with every new field intact.
        let parsed = try? #require(PIMVCardParser.parse(vcard))
        #expect(parsed?.photoData == Self.jpegData)
        #expect(parsed?.dates.count == 3)
        #expect(parsed?.urls.first?.value == "https://h.example.com")
    }

    @Test("vCard emits URI photo when no bytes, nothing when empty")
    func vcardPhotoUriAndAbsent() {
        var byURL = Self.contact()
        byURL.photoURL = "https://example.com/photo.jpg"
        let uriCard = PIMVCardWriter.vcard(
            for: byURL,
            revisedAt: Self.fixedNow
        )
        #expect(uriCard.contains("PHOTO;VALUE=URI:https://example.com/photo.jpg"))
        let plain = PIMVCardWriter.vcard(
            for: Self.contact(),
            revisedAt: Self.fixedNow
        )
        #expect(!plain.contains("PHOTO"))
    }

    @Test("mergedVCard keeps unknown fields while swapping PHOTO bytes")
    func vcardMergePreservesUnknownWithPhoto() {
        let raw = [
            "BEGIN:VCARD",
            "VERSION:4.0",
            "UID:uid-c@brev",
            "FN:Henrik Ogard",
            "PHOTO:https://old.example.com/p.jpg",
            "X-FOO-PARAM;THING=1:kept",
            "END:VCARD",
        ].joined(separator: "\r\n")
        var contact = Self.contact(rawPayload: raw)
        contact.photoData = Self.jpegData
        let merged = PIMVCardWriter.mergedVCard(
            for: contact,
            revisedAt: Self.fixedNow
        )
        #expect(merged.contains("X-FOO-PARAM;THING=1:kept"))
        // v4 spelling: a data-URI photo replaces the old URI reference.
        #expect(
            merged.contains("PHOTO:data:image/jpeg;base64,")
        )
        #expect(!merged.contains("PHOTO:https://old.example.com"))
    }

    @Test("vCard parser reads BDAY, ANNIVERSARY, X-ABDATE, URL, PHOTO")
    func vcardParserNewFields() {
        let raw = [
            "BEGIN:VCARD",
            "VERSION:3.0",
            "FN:Henrik Ogard",
            "BDAY:--04-12",
            "ANNIVERSARY:2015-06-01",
            "X-ABDATE;TYPE=nameday:2020-02-29",
            "URL;TYPE=home:https://h.example.com",
            "PHOTO;TYPE=JPEG;ENCODING=b:"
                + Self.jpegData.base64EncodedString(),
            "END:VCARD",
        ].joined(separator: "\r\n")
        let parsed = try? #require(PIMVCardParser.parse(raw))
        #expect(parsed?.photoData == Self.jpegData)
        #expect(parsed?.dates.count == 3)
        #expect(
            parsed?.dates.contains(PIMContactDate(
                label: "birthday", year: nil, month: 4, day: 12
            )) == true
        )
        #expect(
            parsed?.dates.contains(PIMContactDate(
                label: "anniversary", year: 2015, month: 6, day: 1
            )) == true
        )
        #expect(
            parsed?.dates.contains(PIMContactDate(
                label: "nameday", year: 2020, month: 2, day: 29
            )) == true
        )
        #expect(
            parsed?.urls
                == [PIMContactField(
                    label: "home",
                    value: "https://h.example.com"
                )]
        )
    }

    @Test("Google photo calls hit the dedicated endpoints with bytes")
    func googlePhotoEndpoints() async throws {
        let transport = ScriptedTransport(steps: [
            .response(
                200,
                body: Self.photoAnswer("people/c1", etag: "e2", photo: #"{"url":"https://lh3.example.com/p.jpg"}"#)
            ),
            .response(
                200,
                body: Self.photoAnswer(
                    "people/c1", etag: "e3", photo: #"{"url":"https://www.gstatic.com/default.jpg","default":true}"#
                )
            ),
        ])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        let contact = Self.contact(providerItemKey: "people/c1")
        let uploaded = try await writer.updatePhoto(
            contact,
            photoData: Self.jpegData,
            accessToken: "token"
        )
        #expect(uploaded?.providerVersion == "\"e2\"")
        #expect(uploaded?.photoURL == "https://lh3.example.com/p.jpg")
        let upload = try #require(transport.requests.first)
        #expect(upload.httpMethod == "PATCH")
        #expect(
            upload.url?.absoluteString
                == "https://people.googleapis.com/v1/people/c1:updateContactPhoto"
        )
        let body = try #require(upload.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(
            json["photoBytes"] as? String
                == Self.jpegData.base64EncodedString()
        )
        // Without this Google leaves the person out of the answer.
        #expect((json["personFields"] as? String)?.contains("photos,memberships,metadata") == true)
        let removed = try await writer.deletePhoto(
            contact,
            accessToken: "token"
        )
        #expect(removed?.providerVersion == "\"e3\"")
        // A default-only photo list resolves to no photo.
        #expect(removed?.photoURL == nil)
        let deletion = try #require(transport.requests.last)
        #expect(deletion.httpMethod == "DELETE")
        #expect(deletion.httpBody == nil)
        let address = try #require(deletion.url?.absoluteString)
        #expect(address.hasPrefix("https://people.googleapis.com/v1/people/c1:deleteContactPhoto?personFields="))
        #expect(address.contains("photos,memberships,metadata"))
    }

    @Test("A photo change that Google accepts without a person is a success", arguments: ["{}", ""])
    func googlePhotoWithoutPerson(body: String) async throws {
        let writer = GooglePeopleContactWriter(transport: { request in
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let contact = Self.contact(providerItemKey: "people/c1")
        #expect(try await writer.updatePhoto(contact, photoData: Self.jpegData, accessToken: "token") == nil)
        #expect(try await writer.deletePhoto(contact, accessToken: "token") == nil)
    }

    /// Google's answer to a photo change that asked for the person.
    private static func photoAnswer(_ resourceName: String, etag: String, photo: String? = nil) -> String {
        #"{"person":{"resourceName":"\#(resourceName)","etag":"\"\#(etag)\"","names":[{"displayName":"Henrik Ogard"}],"#
            + #""photos":[\#(photo ?? "")]}}"#
    }

    @Test("Google updatePersonFields includes birthdays, events, urls")
    func googleUpdateMaskAndBody() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e2\""}"#),
        ])
        let writer = GooglePeopleContactWriter(
            transport: { try await transport.send($0) }
        )
        var contact = Self.contact(providerItemKey: "people/c1")
        contact.dates = [
            PIMContactDate(
                label: nil, year: 1990, month: 4, day: 12
            ),
            PIMContactDate(
                label: "anniversary", year: 2015, month: 6, day: 1
            ),
            PIMContactDate(
                label: "Nameday", year: nil, month: 2, day: 29
            ),
        ]
        contact.urls = [
            PIMContactField(label: "home", value: "https://h.example.com"),
        ]
        _ = try await writer.update(contact, accessToken: "token")
        let request = try #require(transport.requests.first)
        let mask = try #require(
            request.url?.absoluteString
        )
        #expect(mask.contains("birthdays"))
        #expect(mask.contains("events"))
        #expect(mask.contains("urls"))
        // Photos never ride the fields mask.
        #expect(!mask.contains("photos"))
        let body = try #require(request.httpBody)
        let json = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        let birthdays = try #require(
            json["birthdays"] as? [[String: Any]]
        )
        let date = try #require(
            birthdays.first?["date"] as? [String: Any]
        )
        #expect(date["year"] as? Int == 1990)
        #expect(date["month"] as? Int == 4)
        let events = try #require(json["events"] as? [[String: Any]])
        #expect(events.count == 2)
        let anniversary = events.first { $0["type"] as? String == "anniversary" }
        #expect(anniversary != nil)
        // An event has no other field for a label of the user's own.
        #expect(events.contains { $0["type"] as? String == "Nameday" })
        #expect(events.allSatisfy { Set($0.keys) == ["date", "type"] })
        let urls = try #require(json["urls"] as? [[String: Any]])
        #expect(urls.first?["value"] as? String == "https://h.example.com")
        #expect(urls.first?["type"] as? String == "home")
    }

    @Test("service create uploads the picked photo through updateContactPhoto")
    func serviceGoogleCreateWithPhoto() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c9","etag":"\"e9\""}"#),
            .response(
                200,
                body: Self.photoAnswer("people/c9", etag: "e10", photo: #"{"url":"https://lh3.example.com/p.jpg"}"#)
            ),
        ])
        let store = InMemoryContactStore()
        let service = try await makeService(
            source: Self.source(provider: .google),
            googleTransport: transport,
            contactStore: store
        )
        var draft = Self.contact(
            providerItemKey: "draft",
            etag: nil,
            uid: nil
        )
        draft.collectionID = nil
        draft.photoData = Self.jpegData
        let saved = try await service.create(
            draft,
            in: nil,
            source: Self.source(provider: .google)
        )
        #expect(saved.providerVersion == "\"e10\"")
        #expect(saved.photoURL == "https://lh3.example.com/p.jpg")
        #expect(saved.photoData == Self.jpegData)
        #expect(transport.requests.count == 2)
        #expect(
            transport.requests.last?.url?.absoluteString
                == "https://people.googleapis.com/v1/people/c9:updateContactPhoto"
        )
    }

    @Test("service update replaces and removes photos on Google")
    func serviceGooglePhotoUpdateAndRemoval() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e2\""}"#),
            .response(
                200,
                body: Self.photoAnswer("people/c1", etag: "e3", photo: #"{"url":"https://lh3.example.com/new.jpg"}"#)
            ),
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e4\""}"#),
            .response(
                200,
                body: Self.photoAnswer("people/c1", etag: "e5")
            ),
        ])
        let store = InMemoryContactStore()
        var stored = Self.contact(providerItemKey: "people/c1")
        stored.photoURL = "https://lh3.example.com/old.jpg"
        try await store.saveContacts([stored], for: "pim-test")
        let service = try await makeService(
            source: Self.source(provider: .google),
            googleTransport: transport,
            contactStore: store
        )
        // Replace: photoData set → updateContact then updateContactPhoto.
        var replacing = stored
        replacing.photoData = Self.jpegData
        let saved = try await service.update(
            replacing,
            source: Self.source(provider: .google)
        )
        #expect(saved.photoURL == "https://lh3.example.com/new.jpg")
        #expect(saved.providerVersion == "\"e3\"")
        #expect(
            transport.requests.last?.url?.absoluteString.contains(
                ":updateContactPhoto"
            ) == true
        )
        // Remove: photo fields cleared on a record that had a photo →
        // updateContact then deleteContactPhoto.
        var removing = saved
        removing.photoData = nil
        removing.photoURL = nil
        let cleared = try await service.update(
            removing,
            source: Self.source(provider: .google)
        )
        #expect(cleared.photoURL == nil)
        #expect(cleared.photoData == nil)
        #expect(cleared.providerVersion == "\"e5\"")
        #expect(
            transport.requests.last?.url?.absoluteString.contains(
                ":deleteContactPhoto"
            ) == true
        )
    }

    @Test("service sends no photo call when a photo-free contact edits")
    func serviceGoogleNoPhotoNoCall() async throws {
        let transport = ScriptedTransport(steps: [
            .response(200, body: #"{"resourceName":"people/c1","etag":"\"e2\""}"#),
        ])
        let store = InMemoryContactStore()
        let stored = Self.contact(providerItemKey: "people/c1")
        try await store.saveContacts([stored], for: "pim-test")
        let service = try await makeService(
            source: Self.source(provider: .google),
            googleTransport: transport,
            contactStore: store
        )
        var edit = stored
        edit.nickname = "HK"
        _ = try await service.update(
            edit,
            source: Self.source(provider: .google)
        )
        // Only the field update — no photo endpoint touched.
        #expect(transport.requests.count == 1)
    }

    @Test("CardDAV service round-trips photo bytes inside the vCard")
    func serviceDavPhotoRoundTrip() async throws {
        let transport = ScriptedTransport(steps: [
            .response(201, headers: ["ETag": "\"dav-1\""]),
            .response(200, headers: ["ETag": "\"dav-2\""]),
        ])
        let store = InMemoryContactStore()
        let service = try await makeService(
            source: Self.source(),
            davTransport: transport,
            contactStore: store
        )
        var draft = Self.contact(
            providerItemKey: "draft",
            etag: nil,
            uid: nil
        )
        draft.photoData = Self.jpegData
        let saved = try await service.create(
            draft,
            in: Self.collection(),
            source: Self.source()
        )
        let createBody = try String(
            decoding: #require(transport.requests.first?.httpBody),
            as: UTF8.self
        )
        #expect(createBody.contains("PHOTO;TYPE=JPEG;ENCODING=b:"))
        #expect(saved.photoData == Self.jpegData)
        // Removing the photo regenerates PHOTO out of the merged card.
        var removing = saved
        removing.rawPayload = saved.rawPayload ?? createBody
        removing.photoData = nil
        removing.photoURL = nil
        _ = try await service.update(
            removing,
            source: Self.source()
        )
        let updateBody = try String(
            decoding: #require(transport.requests.last?.httpBody),
            as: UTF8.self
        )
        #expect(!updateBody.contains("PHOTO"))
        #expect(updateBody.contains("FN:Henrik Ogard"))
    }
}
