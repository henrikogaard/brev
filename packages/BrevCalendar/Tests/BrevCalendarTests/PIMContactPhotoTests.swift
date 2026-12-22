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
import Testing

/// Google takes the photo of a contact in a request of its own, without an ETag. It must reach the
/// server also when it comes later than the other fields, and never hide or undo another change.
@Suite("PIMContactPhoto")
struct PIMContactPhotoTests {
    private static let old = Data([1])
    private static let new = Data([9])

    // MARK: - Accepted, removed and refused photos

    @Test("a photo change that Google accepts is done", arguments: [nil, new])
    func accepted(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Self.old)
        try await fixture.choosePhoto(choice)
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
        let contact = try await fixture.cached()
        #expect(contact.photoData == choice)
        #expect(await contact.photoURL == fixture.server.photoURL)

        // The new ETag is known, so the next edit is not refused.
        try await fixture.edit { $0.note = "Met in Oslo" }
        #expect(await fixture.server.note == "Met in Oslo")
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo removed offline is removed on the server")
    func removedOffline() async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(nil)
        await fixture.server.goOffline(false)

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        #expect(await fixture.server.photo == nil)
        try await fixture.expectNothingWaiting()
        try await fixture.sync()
        #expect(try await fixture.cached().photoURL == nil)
    }

    @Test("a photo change that fails is sent again without the saved fields", arguments: [nil, new], [false, true])
    func failed(choice: Data?, syncFirst: Bool) async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.edit {
            $0.familyName = "Hansen"
            $0.choosePhoto(choice)
        }
        #expect(await fixture.server.requests == ["updateContact"])
        #expect(try await fixture.queue.allPendingWrites().map(\.isPhotoOnly) == [true])
        if syncFirst { try await fixture.sync() }

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        #expect(await fixture.server.requests.count == 2)
        #expect(await fixture.server.photo == choice)
        #expect(await fixture.server.familyName == "Hansen")
        try await fixture.expectNothingWaiting()
        #expect(try await fixture.cached().photoData == choice)
    }

    @Test("a refused photo change is listed, and Retry sends it", arguments: [nil, new])
    func refused(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.failNextPhoto(.refused(400))
        try await fixture.choosePhoto(choice)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        #expect(conflict.reason == .rejectedByServer)
        #expect(conflict.operation.isPhotoOnly)

        try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo that could not be queued is sent when the user saves again", arguments: [false, true])
    func photoNotQueued(offline: Bool) async throws {
        let disk = Disk()
        let queue = PIMOfflineWriteQueue(
            rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            willChangeFile: { _ in try disk.checkSpace() }
        )
        let fixture = try await Fixture(photo: Self.old, queue: queue)
        disk.isFull = true
        await fixture.server.failNextPhoto(.lost(.timedOut))
        await fixture.server.goOffline(offline)
        await #expect(throws: CocoaError.self) { try await fixture.choosePhoto(Self.new) }

        disk.isFull = false
        await fixture.server.goOffline(false)
        try await fixture.choosePhoto(Self.new)
        _ = await fixture.replay()
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo that an older version of Brev queued is still sent", arguments: [false, true])
    func olderQueueFile(isPhotoOnly: Bool) async throws {
        let fixture = try await Fixture(photo: Self.old)
        // It kept the address of the photo that is replaced, and did not record the change.
        var contact = try await fixture.cached()
        contact.photoData = Self.new
        try await fixture.store.saveContacts([contact], for: fixture.source.id)
        var operation = PIMOfflineWriteOperation(
            sourceID: fixture.source.id, payload: .updateContact(contact: contact),
            localItemID: contact.id, itemTitle: contact.displayName
        )
        operation.isPhotoOnly = isPhotoOnly
        try await fixture.queue.enqueue(operation)

        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - A waiting photo is never dropped

    @Test("discarding an older change keeps a photo that waits")
    func discardOlderChange() async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.edit { $0.note = "Met in Oslo" }
        await fixture.server.goOffline(false)
        await fixture.server.failNextEdit(.refused(400))
        #expect(await fixture.replay().conflictCount == 1)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)

        try await fixture.discardConflicts()

        #expect(try await fixture.cached().photoData == Self.new)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo survives a later edit that conflicts and is discarded")
    func discardLaterChange() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)
        await fixture.server.goOffline(true)
        try await fixture.edit { $0.familyName = "Hansen" }
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        _ = await fixture.replay()
        try await fixture.discardConflicts { !$0.isPhotoOnly }

        // The photo stopped behind the edit, so it waits for the user too.
        let photo = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.requeueConflict(id: photo.id, for: fixture.source.id)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == Self.new)
        #expect(await fixture.server.familyName == "Nordmann")
        try await fixture.expectNothingWaiting()
    }

    @Test("an edit to other fields does not touch the photo, also when it is retried after a conflict")
    func editWithoutPhoto() async throws {
        let fixture = try await Fixture()
        try await fixture.choosePhoto(Self.new)
        await fixture.server.goOffline(true)
        try await fixture.edit { $0.familyName = "Hansen" }
        await fixture.server.goOffline(false)
        await fixture.server.changePhoto(Data([5]))
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()
        let conflict = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)

        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.familyName == "Hansen")
        #expect(await fixture.server.photo == Data([5]))
        #expect(try await fixture.cached().photoURL == fixture.server.photoURL)
        try await fixture.expectNothingWaiting()
    }

    @Test("a newer photo takes the place of a refused one")
    func newerPhoto() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.refused(400))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)
        try await fixture.discardConflicts()

        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("a waiting photo that is replaced does not hold up the rest of the queue")
    func replacedPhotoLeavesQueue() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.new)
        try await fixture.edit("people/k-2") { $0.note = "Neighbor" }
        await fixture.server.goOffline(false)

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 2))
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("a waiting photo is sent although the photo it replaces is gone from the server")
    func replacedPhotoIsGone() async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)
        await fixture.server.changePhoto(nil)
        try await fixture.sync()

        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("a waiting change asks before it touches a photo from another device", arguments: [nil, old], [nil, new])
    func photoFromOtherDevice(before: Data?, choice: Data?) async throws {
        guard before != nil || choice != nil else { return }
        let fixture = try await Fixture(photo: before)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(choice)
        await fixture.server.changePhoto(Data([5]))
        try await fixture.sync()

        #expect(await fixture.replay().conflictCount == 1)
        #expect(await fixture.server.photo == Data([5]))
        let conflict = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - The ETag of a photo never hides a change

    @Test("an edit queued while the queue is being sent goes before the photo", arguments: [false, true])
    func editDuringReplay(changedElsewhere: Bool) async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.edit("people/k-2") { $0.note = "Neighbor" }
        await fixture.server.goOffline(false)
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)

        // The edit fails while the first change in the queue is on its way.
        await fixture.server.duringNext("updateContact") {
            if changedElsewhere { await fixture.server.changeNote("From the phone") }
            await fixture.server.failNextEdit(.lost(.timedOut))
            try? await fixture.edit { $0.familyName = "Hansen" }
        }
        #expect(await fixture.replay().succeededCount == 1)
        _ = await fixture.replay()

        if changedElsewhere {
            #expect(await fixture.server.note == "From the phone")
            #expect(try await fixture.queue.allConflicts().contains {
                $0.reason == .preconditionFailed && !$0.operation.isPhotoOnly
            })
        } else {
            #expect(await fixture.server.familyName == "Hansen")
            #expect(await fixture.server.photo == Self.new)
            try await fixture.expectNothingWaiting()
        }
    }

    @Test("an edit queued while the photo is on its way does not get the ETag of the photo")
    func editDuringPhoto() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.new)
        await fixture.server.duringNext("updateContactPhoto") {
            await fixture.server.changeNote("From the phone")
            await fixture.server.failNextEdit(.lost(.timedOut))
            try? await fixture.edit { $0.familyName = "Hansen" }
        }
        _ = await fixture.replay()
        _ = await fixture.replay()

        #expect(await fixture.server.note == "From the phone")
        #expect(await fixture.server.photo == Self.new)
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
        // A sync has to bring the change from the other device before anything can be saved over it.
        await #expect(throws: PIMContactWriteService.WriteError.conflict) {
            try await fixture.edit { $0.nickname = "Kari" }
        }
        #expect(await fixture.server.note == "From the phone")
    }

    @Test("a later edit keeps what changed on the server before the photo arrived", arguments: [false, true])
    func editAfterPhoto(photoWaits: Bool) async throws {
        let fixture = try await Fixture()
        if photoWaits {
            await fixture.server.failNextPhoto(.lost(.timedOut))
            try await fixture.choosePhoto(Self.new)
            await fixture.server.changeNote("From the phone")
            #expect(await fixture.replay().succeededCount == 1)
        } else {
            await fixture.server.duringNext("updateContactPhoto") { await fixture.server.changeNote("From the phone") }
            try await fixture.choosePhoto(Self.new)
        }
        try await fixture.edit { $0.familyName = "Hansen" }

        #expect(await fixture.server.note == "From the phone")
        #expect(await fixture.server.familyName == "Hansen")
        #expect(try await fixture.cached().photoData == Self.new)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - Fixture

    /// Two contacts in the People API, with the rules that Google documents for the requests Brev sends.
    private actor PeopleServer: PIMDAVTransport {
        enum Failure {
            /// The request never reaches the server.
            case lost(URLError.Code)
            case refused(Int)
        }

        private var people: [String: [String: Any]] = [:]
        private var revision = 0
        private var offline = false
        private var failures: [String: Failure] = [:]
        private var interludes: [String: @Sendable () async -> Void] = [:]
        private(set) var photo: Data?
        /// The writes that were carried out, by name.
        private(set) var requests: [String] = []

        init(photo: Data?) {
            for key in ["people/k-1", "people/k-2"] {
                people[key] = [
                    "resourceName": key, "etag": "r0", "metadata": ["sources": [["type": "CONTACT"]]],
                    "names": [["displayName": "Kari Nordmann", "givenName": "Kari", "familyName": "Nordmann"]],
                ]
            }
            self.photo = photo
            if photo != nil { people["people/k-1"]?["photos"] = [["url": "https://photos.example.com/0"]] }
        }

        var familyName: String? { (people["people/k-1"]?["names"] as? [[String: Any]])?.first?["familyName"] as? String }
        var note: String? { (people["people/k-1"]?["biographies"] as? [[String: Any]])?.first?["value"] as? String }
        var photoURL: String? { (people["people/k-1"]?["photos"] as? [[String: Any]])?.first?["url"] as? String }

        func goOffline(_ value: Bool) { offline = value }
        func failNextEdit(_ failure: Failure) { failures["updateContact"] = failure }
        func failNextPhoto(_ failure: Failure) {
            failures["updateContactPhoto"] = failure
            failures["deleteContactPhoto"] = failure
        }

        /// Runs `work` when the next request of this kind arrives, before it is carried out.
        func duringNext(_ action: String, _ work: @escaping @Sendable () async -> Void) { interludes[action] = work }

        /// Another device changes the first contact.
        func changeNote(_ text: String) { change("people/k-1") { $0["biographies"] = [["value": text]] } }
        func changePhoto(_ data: Data?) { setPhoto(data, of: "people/k-1") }

        private func change(_ key: String, _ apply: (inout [String: Any]) -> Void) {
            revision += 1
            people[key, default: [:]]["etag"] = "r\(revision)"
            apply(&people[key, default: [:]])
        }

        private func setPhoto(_ data: Data?, of key: String) {
            photo = data
            change(key) { $0["photos"] = data == nil ? nil : [["url": "https://photos.example.com/\(revision)"]] }
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            let url = request.url!
            let path = url.lastPathComponent.split(separator: ":").map(String.init)
            let (key, action) = ("people/" + path[0], path.last!)
            if let interlude = interludes.removeValue(forKey: action) { await interlude() }
            if let failure = failures.removeValue(forKey: action) {
                if action.hasSuffix("Photo") { failures = failures.filter { !$0.key.hasSuffix("Photo") } }
                switch failure {
                case .lost(let code): throw URLError(code)
                case .refused(let status): return ServerRefusal(status: status).answer(to: request)
                }
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            var answer: [String: Any]
            switch action {
            case "connections":
                let known = parameter("syncToken").flatMap { Int($0) } ?? -1
                let changed = people.values.filter { Int(($0["etag"] as? String ?? "").dropFirst()) ?? 0 > known }
                answer = ["connections": changed, "nextSyncToken": "\(revision)"]
            case "updateContact":
                guard body["etag"] as? String == people[key]?["etag"] as? String else {
                    return ServerRefusal(status: 400, body: #"{"error":{"code":400,"status":"FAILED_PRECONDITION"}}"#)
                        .answer(to: request)
                }
                change(key) { person in
                    for field in (parameter("updatePersonFields") ?? "").split(separator: ",").map(String.init) {
                        person[field] = body[field]
                    }
                    person["names"] = (body["names"] as? [[String: Any]])?.map { name in
                        let parts = [name["givenName"], name["familyName"]].compactMap { $0 as? String }
                        return name.merging(["displayName": parts.joined(separator: " ")]) { $1 }
                    }
                }
                answer = people[key] ?? [:]
            case "updateContactPhoto":
                let bytes = (body["photoBytes"] as? String).flatMap { Data(base64Encoded: $0) }
                guard let bytes, !bytes.isEmpty else { return ServerRefusal(status: 400).answer(to: request) }
                setPhoto(bytes, of: key)
                answer = photoAnswer(key, personFields: body["personFields"] as? String)
            case "deleteContactPhoto":
                guard request.httpBody == nil else { return ServerRefusal(status: 400).answer(to: request) }
                setPhoto(nil, of: key)
                answer = photoAnswer(key, personFields: parameter("personFields"))
            default:
                return ServerRefusal(status: 404).answer(to: request)
            }
            if action != "connections" { requests.append(action) }
            return try (
                JSONSerialization.data(withJSONObject: answer),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }

        /// Google reads the person after a photo change only when the request names the fields it wants.
        private func photoAnswer(_ key: String, personFields: String?) -> [String: Any] {
            let fields = (personFields ?? "").split(separator: ",").map(String.init)
            guard !fields.isEmpty else { return [:] }
            return ["person": people[key]!.filter { fields.contains($0.key) || ["resourceName", "etag"].contains($0.key) }]
        }
    }

    private final class Disk: @unchecked Sendable {
        var isFull = false
        func checkSpace() throws {
            if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    private struct Fixture {
        let server: PeopleServer
        let queue: PIMOfflineWriteQueue
        let source = PIMSource(
            id: "source", kind: .contacts, provider: .google, linkedAccountID: "account", displayName: "Source",
            enabledCapabilities: [.read, .write], status: .ready
        )
        let store: JSONPIMContactStore
        let contacts: PIMContactWriteService
        let syncService: PIMContactSyncService

        /// Starts with both contacts synced. `photo` belongs to the first one.
        init(photo: Data? = nil, queue: PIMOfflineWriteQueue = .inMemory()) async throws {
            let server = PeopleServer(photo: photo)
            self.server = server
            self.queue = queue
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            store = JSONPIMContactStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let credentials = SyntheticDAVCredentials()
            let coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: localData)
            contacts = PIMContactWriteService(
                coordinator: coordinator, contactStore: store, credentials: credentials,
                googleWriter: GooglePeopleContactWriter(transport: { try await server.send($0) }),
                offlineQueue: queue, googleAccessToken: { _ in "synthetic" }
            )
            syncService = PIMContactSyncService(
                coordinator: coordinator, collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                contactStore: store, cursorStore: JSONPIMContactSyncCursorStore(localDataStore: localData),
                credentials: credentials, googleSync: GooglePeopleContactSync(transport: server),
                googleAccessToken: { _ in "synthetic" }
            )
            try await sync()
        }

        func sync() async throws {
            #expect(try await syncService.syncNow(sourceID: source.id).failures.isEmpty)
        }

        func cached(_ key: String = "people/k-1") async throws -> PIMContact {
            try #require(await store.contacts(for: source.id).first { $0.providerItemKey == key })
        }

        /// Saves a change to the contact as the editor does.
        func edit(_ key: String = "people/k-1", _ change: (inout PIMContact) -> Void) async throws {
            var contact = try await cached(key)
            change(&contact)
            _ = try await contacts.update(contact, source: source)
        }

        func choosePhoto(_ photo: Data?) async throws {
            try await edit { $0.choosePhoto(photo) }
        }

        func replay() async -> PIMOfflineWriteReplaySummary {
            await contacts.replayPendingWrites(for: source.id)
        }

        func discardConflicts(where isDiscarded: (PIMOfflineWriteOperation) -> Bool = { _ in true }) async throws {
            for conflict in try await queue.allConflicts() where isDiscarded(conflict.operation) {
                try await syncService.restoreServerCopy(discarding: conflict.operation)
                try await queue.discardConflict(id: conflict.id, for: source.id)
            }
        }

        func expectNothingWaiting() async throws {
            #expect(try await queue.allPendingWrites().isEmpty)
            #expect(try await queue.allConflicts().isEmpty)
        }
    }
}

private extension PIMContact {
    /// The editor keeps the address of a photo that is replaced and clears it for one that is removed.
    mutating func choosePhoto(_ photo: Data?) {
        photoData = photo
        if photo == nil { photoURL = nil }
    }
}
