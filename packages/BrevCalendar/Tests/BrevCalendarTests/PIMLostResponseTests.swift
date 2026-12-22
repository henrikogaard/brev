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

/// A create whose answer is lost may already be on the server. It must never be sent again blindly.
@Suite("PIMLostResponse")
struct PIMLostResponseTests {
    private static let start = Date(timeIntervalSince1970: 1_792_500_000)

    @Test("a DAV create with a lost answer takes over the saved item on replay")
    func davCreates() async throws {
        let calendar = try await Fixture(.calendar, .calDAV)
        await calendar.dav.dropNextResponse()
        var event = calendar.event()
        event.uid = nil
        _ = try await calendar.events.create(event, in: calendar.list, source: calendar.source)
        #expect(await calendar.events.replayPendingWrites(for: calendar.source.id).succeededCount == 1)
        let saved = try #require(await calendar.eventStore.events(for: calendar.source.id).first)
        #expect(await calendar.dav.resources.keys.sorted() == [saved.providerItemKey])
        #expect(await calendar.dav.resources[saved.providerItemKey]?.etag == saved.providerVersion)
        #expect(try await calendar.eventStore.events(for: calendar.source.id).count == 1)

        let tasks = try await Fixture(.tasks, .calDAV)
        await tasks.dav.dropNextResponse()
        _ = try await tasks.tasks.create(tasks.task(), in: tasks.list, source: tasks.source)
        #expect(await tasks.tasks.replayPendingWrites(for: tasks.source.id).succeededCount == 1)
        let task = try #require(await tasks.taskStore.tasks(for: tasks.source.id).first)
        #expect(await tasks.dav.resources.keys.sorted() == [task.providerItemKey])

        let contacts = try await Fixture(.contacts, .cardDAV)
        await contacts.dav.dropNextResponse()
        _ = try await contacts.contacts.create(contacts.contact(), in: contacts.list, source: contacts.source)
        #expect(await contacts.contacts.replayPendingWrites(for: contacts.source.id).succeededCount == 1)
        let contact = try #require(await contacts.contactStore.contacts(for: contacts.source.id).first)
        #expect(await contacts.dav.resources.keys.sorted() == [contact.providerItemKey])
        for fixture in [calendar, tasks, contacts] {
            #expect(try await fixture.queue.allConflicts().isEmpty)
            #expect(try await fixture.queue.allPendingWrites().isEmpty)
        }
    }

    @Test("a task move with a lost answer leaves one copy and removes the original")
    func davListMove() async throws {
        let fixture = try await Fixture(.tasks, .calDAV)
        let task = try await fixture.tasks.create(fixture.task(), in: fixture.list, source: fixture.source)
        await fixture.dav.dropNextResponse()
        _ = try await fixture.tasks.move(task, to: fixture.otherList, in: fixture.list, source: fixture.source)
        #expect(await fixture.tasks.replayPendingWrites(for: fixture.source.id).conflictCount == 0)
        let hrefs = await fixture.dav.resources.keys.sorted()
        #expect(hrefs.count == 1)
        #expect(hrefs.first?.hasPrefix(fixture.otherList.providerKey) == true)
        #expect(try await fixture.taskStore.tasks(for: fixture.source.id).map(\.providerItemKey) == hrefs)
    }

    @Test("a Google event with a lost answer is looked up before it is sent again", arguments: [false, true])
    func googleEvent(reachedServer: Bool) async throws {
        let fixture = try await Fixture(.calendar, .google)
        await fixture.google.interruptNextCreate(committed: reachedServer)
        _ = try await fixture.events.create(fixture.event(), in: fixture.list, source: fixture.source)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(await fixture.google.items.count == 1)
        #expect(await fixture.google.creates == (reachedServer ? 1 : 2))
        let events = try await fixture.eventStore.events(for: fixture.source.id)
        #expect(events.map(\.providerItemKey) == ["g-1"])
        #expect(events.first?.providerVersion == "\"g-1\"")
    }

    @Test("a Google task or contact with a lost answer waits for the user, also during replay", arguments: [
        PIMSourceKind.tasks, .contacts,
    ], [false, true])
    func googleHeld(kind: PIMSourceKind, duringReplay: Bool) async throws {
        let fixture = try await Fixture(kind, .google)
        if duringReplay { await fixture.google.goOffline(true) }
        if !duringReplay { await fixture.google.interruptNextCreate(committed: true) }
        try await fixture.createItem()
        if duringReplay {
            await fixture.google.goOffline(false)
            await fixture.google.interruptNextCreate(committed: true)
            #expect(await fixture.replay().conflictCount == 1)
        }
        #expect(await fixture.google.creates == 1)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        let held = try #require(await fixture.queue.allConflicts().first)
        #expect(held.reason == .outcomeUnknown)
        #expect(held.message.contains("may already be saved"))
        // Nothing is sent until the user has checked and chooses Retry.
        _ = await fixture.replay()
        #expect(await fixture.google.creates == 1)
        try await fixture.queue.requeueConflict(id: held.id, for: fixture.source.id)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.creates == 2)
    }

    @Test("a Google create that Brev quit in the middle of waits for the user", arguments: [
        PIMSourceKind.tasks, .contacts,
    ])
    func googleCrash(kind: PIMSourceKind) async throws {
        let fixture = try await Fixture(kind, .google)
        await fixture.google.goOffline(true)
        try await fixture.createItem()
        await fixture.google.goOffline(false)
        var operation = try #require(await fixture.queue.allPendingWrites().first)
        operation.isSending = true
        try await fixture.queue.updatePendingWrite(operation)

        #expect(await fixture.replay().conflictCount == 1)
        #expect(await fixture.google.creates == 0)
        let held = try #require(await fixture.queue.allConflicts().first)
        #expect(held.reason == .outcomeUnknown)
        try await fixture.queue.requeueConflict(id: held.id, for: fixture.source.id)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.creates == 1)
    }

    @Test("an edit to a held task waits for it, and goes away with it", arguments: [false, true])
    func heldTaskEdit(discard: Bool) async throws {
        let fixture = try await Fixture(.tasks, .google)
        await fixture.google.interruptNextCreate(committed: true)
        var task = try await fixture.tasks.create(fixture.task(), in: fixture.list, source: fixture.source)
        task.title = "Buy oat milk"
        _ = try await fixture.tasks.update(task, in: fixture.list, source: fixture.source)
        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary())
        let held = try await fixture.queue.allConflicts()
        #expect(held.map(\.reason) == [.outcomeUnknown])
        if discard {
            try await fixture.queue.discardConflict(id: held[0].id, for: fixture.source.id)
            #expect(try await fixture.queue.allPendingWrites().isEmpty)
        } else {
            try await fixture.queue.requeueConflict(id: held[0].id, for: fixture.source.id)
            #expect(await fixture.replay().succeededCount == 2)
            #expect(try await fixture.taskStore.tasks(for: fixture.source.id).map(\.title) == ["Buy oat milk"])
        }
    }

    @Test("an edit made after a held task moved to another list waits for it too")
    func heldTaskMoveAndEdit() async throws {
        let fixture = try await Fixture(.tasks, .google)
        await fixture.google.interruptNextCreate(committed: false)
        let task = try await fixture.tasks.create(fixture.task(), in: fixture.list, source: fixture.source)
        var moved = try await fixture.tasks.move(
            task, to: fixture.otherList, in: fixture.list, source: fixture.source
        )
        moved.title = "Buy oat milk"
        _ = try await fixture.tasks.update(moved, in: fixture.otherList, source: fixture.source)

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary())
        let held = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.requeueConflict(id: held.id, for: fixture.source.id)
        _ = await fixture.replay()

        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        let saved = try await fixture.taskStore.tasks(for: fixture.source.id)
        #expect(saved.map(\.title) == ["Buy oat milk"])
        #expect(saved.map(\.collectionID) == [fixture.otherList.id])
    }

    @Test("a Google item created offline is still sent once", arguments: [
        PIMSourceKind.calendar, .tasks, .contacts,
    ])
    func googleOffline(kind: PIMSourceKind) async throws {
        let fixture = try await Fixture(kind, .google)
        await fixture.google.goOffline(true)
        try await fixture.createItem()
        #expect(try await fixture.queue.allConflicts().isEmpty)
        await fixture.google.goOffline(false)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.creates == 1)
    }

    @Test("a confirmed create finds its own event after a lost answer", arguments: [
        PIMSourceProvider.calDAV, .google,
    ])
    func confirmedCreate(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(.calendar, provider)
        await fixture.dav.dropNextResponse()
        await fixture.google.interruptNextCreate(committed: true)
        let created = try await fixture.events.createConfirmed(fixture.event(), in: fixture.list, source: fixture.source)
        #expect(created.providerVersion != nil)
        #expect(await fixture.dav.resources.count + fixture.google.items.count == 1)

        // Nothing was saved, so the original event must stay.
        await fixture.dav.goOffline(true)
        await fixture.google.interruptNextCreate(committed: false)
        var other = fixture.event()
        other.uid = "other@example.com"
        await #expect(throws: (any Error).self) {
            try await fixture.events.createConfirmed(other, in: fixture.list, source: fixture.source)
        }
    }

    @Test("a confirmed create never takes over a different event with the same UID")
    func confirmedCreateConflict() async throws {
        let fixture = try await Fixture(.calendar, .calDAV)
        let created = try await fixture.events.createConfirmed(fixture.event(), in: fixture.list, source: fixture.source)
        // Saving again after an unclear answer finds the same content.
        let again = try await fixture.events.createConfirmed(fixture.event(), in: fixture.list, source: fixture.source)
        #expect(again.id == created.id)
        var different = fixture.event()
        different.summary = "Something else"
        await #expect(throws: PIMEventWriteService.WriteError.conflict) {
            try await fixture.events.createConfirmed(different, in: fixture.list, source: fixture.source)
        }
        #expect(await fixture.dav.bodies.count == 1)
    }

    @Test("a failed photo upload never creates the contact twice", arguments: [URLError.Code.notConnectedToInternet, .timedOut])
    func contactPhoto(code: URLError.Code) async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(code)
        var contact = fixture.contact()
        contact.photoData = Data([1, 2, 3])
        let created = try await fixture.contacts.create(contact, in: nil, source: fixture.source)
        #expect(created.providerItemKey == "people/g-1")
        #expect(created.photoData == contact.photoData)
        #expect(try await fixture.queue.allPendingWrites().map(\.payload.targetProviderItemKey) == ["people/g-1"])
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.creates == 1)
        #expect(await fixture.google.photos == 1)
        #expect(try await fixture.contactStore.contacts(for: fixture.source.id).count == 1)
    }

    @Test("a photo that is sent later leaves newer edits alone", arguments: [1, 2])
    func photoAfterOfflineEdit(failures: Int) async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.goOffline(true)
        let photo = try await fixture.createContactWithPhoto()
        try await fixture.editItem()
        await fixture.goOffline(false)
        if failures == 1 { await fixture.google.failPhotos(.timedOut) }
        if failures == 2 { await fixture.google.failPhotos(.timedOut, .timedOut) }

        // The create and the edit get through, and only the photo is left.
        #expect(await fixture.replay().succeededCount == 2)
        _ = await fixture.replay()

        #expect(await fixture.google.familyNames == ["Hansen"])
        #expect(await fixture.google.photo == photo)
        let contact = try await fixture.cachedContact()
        #expect(contact.familyName == "Hansen")
        #expect(contact.photoURL != nil)
        #expect(await contact.providerVersion == fixture.google.contactVersion)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("an edit made while the photo waits is neither undone nor refused", arguments: [false, true])
    func editWhilePhotoWaits(offline: Bool) async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(.timedOut)
        let photo = try await fixture.createContactWithPhoto()
        await fixture.goOffline(offline)
        try await fixture.editItem()
        await fixture.goOffline(false)
        _ = await fixture.replay()

        #expect(await fixture.google.familyNames == ["Hansen"])
        #expect(await fixture.google.photo == photo)
        let contact = try await fixture.cachedContact()
        #expect(contact.familyName == "Hansen")
        #expect(await contact.providerVersion == fixture.google.contactVersion)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("a waiting photo never hides a change from another device")
    func photoAndRemoteChange() async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(.timedOut)
        _ = try await fixture.createContactWithPhoto()
        await fixture.goOffline(true)
        try await fixture.editItem()
        await fixture.goOffline(false)
        await fixture.google.changeContact()
        _ = await fixture.replay()

        #expect(await fixture.google.familyNames.isEmpty)
        #expect(try await fixture.queue.allConflicts().contains {
            $0.reason == .preconditionFailed && !$0.operation.isPhotoOnly
        })
    }

    enum PhotoChange: CaseIterable {
        case online, offline, beforeCreateIsSent
    }

    @Test("a waiting photo gives way to the user's later choice", arguments: [nil, Data([9])], PhotoChange.allCases)
    func photoChangedWhileWaiting(choice: Data?, change: PhotoChange) async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(.timedOut)
        await fixture.goOffline(change == .beforeCreateIsSent)
        _ = try await fixture.createContactWithPhoto()
        await fixture.goOffline(change != .online)
        var contact = try await fixture.cachedContact()
        contact.photoData = choice
        _ = try await fixture.contacts.update(contact, source: fixture.source)
        await fixture.goOffline(false)
        _ = await fixture.replay()
        _ = await fixture.replay()

        #expect(await fixture.google.photo == choice)
        #expect(await fixture.google.photos == (choice == nil ? 0 : 1))
        #expect(try await fixture.cachedContact().photoData == choice)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("a waiting photo goes away with its contact")
    func photoOfDeletedContact() async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(.timedOut)
        _ = try await fixture.createContactWithPhoto()
        await fixture.goOffline(true)
        try await fixture.contacts.delete(fixture.cachedContact(), source: fixture.source)
        await fixture.goOffline(false)
        #expect(await fixture.replay().succeededCount == 2)
        #expect(await fixture.google.photos == 0)
        #expect(try await fixture.contactStore.contacts(for: fixture.source.id).isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
    }

    @Test("a waiting photo does not replace the one that a sync shows on the new contact unasked")
    func photoAlreadySaved() async throws {
        let fixture = try await Fixture(.contacts, .google)
        await fixture.google.failPhotos(.timedOut)
        _ = try await fixture.createContactWithPhoto()
        var synced = try await fixture.cachedContact()
        synced.photoData = nil
        synced.photoURL = "https://photos.example.com/1"
        try await fixture.contactStore.saveContacts([synced], for: fixture.source.id)
        // It can be this photo, if only the answer was lost, or one from another device.
        #expect(await fixture.replay().conflictCount == 1)
        #expect(await fixture.google.photos == 0)
        #expect(try await fixture.queue.allConflicts().map(\.operation.isPhotoOnly) == [true])
    }

    @Test("a new photo still replaces the old one after a sync, unless the server has another by then", arguments: [
        "https://photos.example.com/old", "https://photos.example.com/other-device",
    ])
    func photoAfterSync(serverPhoto: String) async throws {
        let fixture = try await Fixture(.contacts, .google)
        try await fixture.createItem()
        var contact = try await fixture.cachedContact()
        contact.photoURL = "https://photos.example.com/old"
        try await fixture.contactStore.saveContacts([contact], for: fixture.source.id)
        contact.photoData = Data([7])
        await fixture.google.failPhotos(.timedOut)
        _ = try await fixture.contacts.update(contact, source: fixture.source)
        // A sync stores the server's record, which never has the bytes.
        var synced = try await fixture.cachedContact()
        synced.photoData = nil
        synced.photoURL = serverPhoto
        try await fixture.contactStore.saveContacts([synced], for: fixture.source.id)

        let result = await fixture.replay()
        if serverPhoto.hasSuffix("other-device") {
            #expect(result.conflictCount == 1)
            #expect(await fixture.google.photos == 0)
            let conflict = try #require(await fixture.queue.allConflicts().first)
            try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
            #expect(await fixture.replay().succeededCount == 1)
        }
        #expect(await fixture.google.photo == Data([7]))
        #expect(await fixture.google.familyNames.count == 1)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("an edit whose photo fails sends its other fields only once")
    func photoOfEditedContact() async throws {
        let fixture = try await Fixture(.contacts, .google)
        try await fixture.createItem()
        await fixture.google.failPhotos(.timedOut)
        var contact = try await fixture.cachedContact()
        contact.familyName = "Hansen"
        contact.photoData = Data([7])
        _ = try await fixture.contacts.update(contact, source: fixture.source)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.familyNames == ["Hansen"])
        #expect(await fixture.google.photo == Data([7]))
        #expect(try await fixture.queue.allConflicts().isEmpty)
    }

    @Test("a waiting photo stays a photo on disk, and older queue files still open")
    func photoOperationCoding() throws {
        let contact = PIMContact(
            id: "source:people/g-1", sourceID: "source", collectionID: nil, providerItemKey: "people/g-1",
            displayName: "Kari Nordmann"
        )
        var operation = PIMOfflineWriteOperation(
            sourceID: "source", payload: .updateContact(contact: contact), localItemID: contact.id, itemTitle: "Kari"
        )
        let older = try JSONDecoder().decode(PIMOfflineWriteOperation.self, from: JSONEncoder().encode(operation))
        #expect(!older.isPhotoOnly)
        #expect(older.photoChange == nil)
        #expect(!older.mayHaveSentPhoto)
        operation.isPhotoOnly = true
        operation.mayHaveSentPhoto = true
        operation.photoChange = .remove(replacing: "https://photos.example.com/1")
        let saved = try JSONDecoder().decode(PIMOfflineWriteOperation.self, from: JSONEncoder().encode(operation))
        #expect(saved.isPhotoOnly)
        #expect(saved == operation)
        #expect(saved.applyingChainedIdentity(itemKey: "people/g-2", version: "r2").isPhotoOnly)
        #expect(saved.applyingChainedIdentity(itemKey: "people/g-2", version: "r2").photoChange == operation.photoChange)
        #expect(saved.applyingChainedIdentity(itemKey: "people/g-2", version: "r2").mayHaveSentPhoto)
    }

    @Test("a repeated Google delete accepts that the event is already gone")
    func deleteOfDeletedEvent() async throws {
        let fixture = try await Fixture(.calendar, .google)
        try await fixture.createItem()
        let event = try #require(await fixture.eventStore.events(for: fixture.source.id).first)
        await fixture.goOffline(true)
        try await fixture.events.delete(event, in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        await fixture.refuseNext(.google(410, reason: "deleted"))
        #expect(await fixture.replay().succeededCount == 1)
        #expect(try await fixture.queue.allConflicts().isEmpty)

        let gone = GoogleCalendarEventWriter(transport: { ServerRefusal(status: 410).answer(to: $0) })
        try await gone.deleteInstance(instanceID: "g-1_20261021", etag: nil, in: fixture.list, accessToken: "synthetic")
        // A change to an event that is gone must still fail.
        await #expect(throws: GoogleCalendarEventWriter.WriteError.invalidResponse) {
            try await gone.patch(event, in: fixture.list, accessToken: "synthetic")
        }
    }

    // MARK: - Refused requests

    private static let services: [(PIMSourceKind, PIMSourceProvider)] = [
        (.calendar, .calDAV), (.calendar, .google), (.tasks, .calDAV), (.tasks, .google),
        (.contacts, .cardDAV), (.contacts, .google),
    ]

    @Test("a busy server leaves an edit waiting", arguments: services, [429, 500, 503])
    func busyServer(service: (PIMSourceKind, PIMSourceProvider), status: Int) async throws {
        let fixture = try await Fixture(service.0, service.1)
        try await fixture.createItem()
        // The user's own save is queued, and so is a replay that meets the same answer.
        await fixture.refuseNext(ServerRefusal(status: status))
        try await fixture.editItem()
        await fixture.refuseNext(ServerRefusal(status: status))
        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(deferredCount: 1))
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(try await fixture.queue.allConflicts().isEmpty)
    }

    @Test("replay waits as long as the server asks")
    func retryAfter() async throws {
        let fixture = try await Fixture(.tasks, .calDAV)
        await fixture.goOffline(true)
        try await fixture.createItem()
        await fixture.goOffline(false)
        await fixture.refuseNext(ServerRefusal(status: 503, headers: ["Retry-After": "120"]))
        _ = await fixture.replay()
        fixture.clock.advance(110)
        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary())
        #expect(await fixture.dav.bodies.isEmpty)
        fixture.clock.advance(20)
        #expect(await fixture.replay().succeededCount == 1)
    }

    @Test("a create that failed on the server is not sent again blindly", arguments: services)
    func createWithServerError(service: (PIMSourceKind, PIMSourceProvider)) async throws {
        let fixture = try await Fixture(service.0, service.1)
        await fixture.refuseNext(ServerRefusal(status: 503, committed: true))
        try await fixture.createItem()
        _ = await fixture.replay()
        #expect(await fixture.google.creates + fixture.dav.bodies.count == 1)
        let isHeld = service.1 == .google && service.0 != .calendar
        #expect(try await fixture.queue.allConflicts().map(\.reason) == (isHeld ? [.outcomeUnknown] : []))
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("a Google rate limit does not ask for a new sign-in", arguments: [PIMSourceKind.calendar, .tasks, .contacts])
    func googleRateLimit(kind: PIMSourceKind) async throws {
        let fixture = try await Fixture(kind, .google)
        // A create that was turned away was not saved, so it can be sent again.
        await fixture.refuseNext(.google(403, reason: "rateLimitExceeded"))
        try await fixture.createItem()
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        #expect(await fixture.replay().succeededCount == 1)
        #expect(await fixture.google.creates == 1)

        await fixture.refuseNext(.google(403, reason: "insufficientPermissions"))
        let error = await #expect(throws: (any Error).self) { try await fixture.editItem() }
        #expect(!(error is PIMWriteInterruption))
    }

    @Test("a read-only calendar stops only its own change", arguments: [PIMSourceProvider.calDAV, .google])
    func readOnly(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(.calendar, provider)
        try await fixture.createItem()
        await fixture.goOffline(true)
        try await fixture.editItem()
        await fixture.goOffline(false)
        await fixture.refuseNext(
            provider == .google ? .google(403, reason: "requiredAccessLevel") : .dav(403, condition: "D:need-privileges")
        )
        #expect(await fixture.replay().conflictCount == 1)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        #expect(conflict.reason == .rejectedByServer)
        #expect(conflict.message.contains("read-only"))
    }

    @Test("a rejected change says why without private text", arguments: [PIMSourceProvider.calDAV, .google])
    func rejectionReason(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(.calendar, provider)
        try await fixture.createItem()
        await fixture.refuseNext(
            provider == .google ? .google(400, reason: "timeRangeEmpty") : .dav(403, condition: "C:valid-calendar-data")
        )
        let error = try #require(await #expect(throws: (any Error).self) { try await fixture.editItem() })
        #expect(error.localizedDescription.contains(provider == .google ? "timeRangeEmpty" : "valid-calendar-data"))
        #expect(!error.localizedDescription.contains("Nordmann"))
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("an edit the server always fails on does not block the others for good")
    func persistentServerError() async throws {
        let fixture = try await Fixture(.tasks, .calDAV)
        try await fixture.createItem()
        await fixture.goOffline(true)
        try await fixture.editItem()
        await fixture.goOffline(false)
        var operation = try #require(await fixture.queue.allPendingWrites().first)
        operation.attemptCount = 10
        try await fixture.queue.updatePendingWrite(operation)
        await fixture.refuseNext(ServerRefusal(status: 500))
        #expect(await fixture.replay().conflictCount == 1)
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.rejectedByServer])
    }

    // MARK: - Fixture

    /// The parts of the Google APIs a create needs. It accepts repeated creates, as Google Tasks does.
    private actor GoogleServer {
        private(set) var items: [String: [String: Any]] = [:]
        private(set) var creates = 0
        private(set) var photos = 0
        private(set) var photo: Data?
        /// The family names that contact edits have sent.
        private(set) var familyNames: [String?] = []
        private var revision = 0
        private var offline = false
        private var interruptedCreate: Bool?
        private var photoFailures: [URLError.Code] = []
        private var refusal: ServerRefusal?

        func refuseNext(_ refusal: ServerRefusal) { self.refusal = refusal }
        func goOffline(_ value: Bool) { offline = value }
        func interruptNextCreate(committed: Bool) { interruptedCreate = committed }
        func failPhotos(_ codes: URLError.Code...) { photoFailures = codes }
        /// The ETag that a change to the first contact must carry.
        var contactVersion: String? { items["g-1"]?["etag"] as? String }

        /// Another device or this request changes the first contact.
        @discardableResult
        func changeContact() -> String {
            revision += 1
            items["g-1"]?["etag"] = "r\(revision)"
            return "r\(revision)"
        }

        /// Google makes the display name of a contact itself.
        private static func withDisplayName(_ names: Any?) -> [[String: Any]]? {
            (names as? [[String: Any]])?.map { $0.merging(["displayName": "Kari"]) { $1 } }
        }

        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            if let refusal {
                self.refusal = nil
                if refusal.committed { _ = try send(request) }
                return refusal.answer(to: request)
            }
            let url = request.url!
            var answer: [String: Any] = [:]
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if url.lastPathComponent.hasSuffix("ContactPhoto") {
                if !photoFailures.isEmpty { throw URLError(photoFailures.removeFirst()) }
                photo = (body["photoBytes"] as? String).flatMap { Data(base64Encoded: $0) }
                if photo != nil { photos += 1 }
                changeContact()
                items["g-1"]?["photos"] = photo == nil ? [] : [["url": "https://photos.example.com/\(photos)"]]
                // Google sends the person back only when the request says which fields it wants.
                let asksForPerson = body["personFields"] != nil || url.query?.contains("personFields=") == true
                answer = asksForPerson ? ["person": items["g-1"] ?? [:]] : [:]
            } else if url.lastPathComponent.hasSuffix(":updateContact") {
                guard body["etag"] as? String == contactVersion else {
                    return ServerRefusal(status: 412).answer(to: request)
                }
                familyNames.append((body["names"] as? [[String: Any]])?.first?["familyName"] as? String)
                items["g-1"]?["names"] = Self.withDisplayName(body["names"])
                answer = ["resourceName": "people/g-1", "etag": changeContact()]
            } else if request.httpMethod == "POST" {
                creates += 1
                defer { interruptedCreate = nil }
                if interruptedCreate == false { throw URLError(.networkConnectionLost) }
                let id = "g-\(items.count + 1)"
                answer = body.merging(
                    ["id": id, "etag": "\"\(id)\"", "resourceName": "people/" + id], uniquingKeysWith: { $1 }
                )
                answer["names"] = Self.withDisplayName(body["names"])
                items[id] = answer
                if interruptedCreate == true { throw URLError(.timedOut) }
            } else if request.httpMethod == "GET" {
                let uid = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "iCalUID" }?.value
                answer = ["items": items.values.filter { $0["iCalUID"] as? String == uid }]
            } else {
                answer = body.merging(
                    ["id": url.lastPathComponent, "resourceName": "people/g-1", "etag": "patched"], uniquingKeysWith: { $1 }
                )
            }
            return try (
                JSONSerialization.data(withJSONObject: answer),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = PIMLostResponseTests.start

        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private struct Fixture {
        let dav = DAVMemoryServer()
        let google = GoogleServer()
        let clock = Clock()
        let queue: PIMOfflineWriteQueue
        let source: PIMSource
        let list: PIMCollection
        let otherList: PIMCollection
        let eventStore: JSONPIMEventStore
        let taskStore: JSONPIMTaskStore
        let contactStore: JSONPIMContactStore
        let events: PIMEventWriteService
        let tasks: PIMTaskWriteService
        let contacts: PIMContactWriteService

        init(_ kind: PIMSourceKind, _ provider: PIMSourceProvider) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            queue = .inMemory(now: { [clock] in clock.now })
            source = PIMSource(
                id: "source", kind: kind, provider: provider, linkedAccountID: "account",
                displayName: "Source", credentialAccount: "source",
                enabledCapabilities: [.read, .write], status: .ready
            )
            func collection(_ name: String) -> PIMCollection {
                let key = provider == .google ? name : "https://dav.example.com/\(name)/"
                return PIMCollection(
                    id: PIMCollection.makeID(sourceID: "source", providerKey: key),
                    sourceID: "source", kind: kind, displayName: name, providerKey: key
                )
            }
            list = collection("home")
            otherList = collection("work")
            eventStore = JSONPIMEventStore(localDataStore: localData)
            taskStore = JSONPIMTaskStore(localDataStore: localData)
            contactStore = JSONPIMContactStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let credentials = SyntheticDAVCredentials()
            let coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: localData)
            let collections = JSONPIMCollectionStore(localDataStore: localData)
            let (dav, google) = (dav, google)
            events = PIMEventWriteService(
                coordinator: coordinator, collectionStore: collections, eventStore: eventStore, credentials: credentials,
                googleWriter: GoogleCalendarEventWriter(transport: { try await google.send($0) }),
                davWriter: PIMDAVEventWriter(transport: { try await dav.send($0) }),
                offlineQueue: queue, googleAccessToken: { _ in "synthetic" }
            )
            tasks = PIMTaskWriteService(
                coordinator: coordinator, collectionStore: collections, taskStore: taskStore, credentials: credentials,
                googleWriter: GoogleTaskWriter(transport: { try await google.send($0) }),
                davWriter: PIMDAVTaskWriter(transport: { try await dav.send($0) }),
                offlineQueue: queue, googleAccessToken: { _ in "synthetic" }
            )
            contacts = PIMContactWriteService(
                coordinator: coordinator, contactStore: contactStore, credentials: credentials,
                googleWriter: GooglePeopleContactWriter(transport: { try await google.send($0) }),
                davWriter: PIMDAVContactWriter(transport: { try await dav.send($0) }),
                offlineQueue: queue, googleAccessToken: { _ in "synthetic" }
            )
        }

        func event() -> PIMEvent {
            PIMEvent(
                id: "draft", sourceID: source.id, collectionID: list.id, providerItemKey: "draft",
                uid: "lunch@example.com", summary: "Lunch",
                start: PIMLostResponseTests.start, end: PIMLostResponseTests.start.addingTimeInterval(3600),
                attendees: [.init(email: "guest@example.com", rsvp: .needsAction)]
            )
        }

        func task() -> PIMTask {
            PIMTask(id: "draft", sourceID: source.id, collectionID: list.id, providerItemKey: "draft", title: "Buy milk")
        }

        func contact() -> PIMContact {
            PIMContact(
                id: "draft", sourceID: source.id, collectionID: nil, providerItemKey: "draft",
                displayName: "Kari Nordmann", givenName: "Kari", familyName: "Nordmann"
            )
        }

        /// Creates a contact with a photo and returns the photo.
        func createContactWithPhoto() async throws -> Data {
            var contact = contact()
            contact.photoData = Data([1, 2, 3])
            _ = try await contacts.create(contact, in: nil, source: source)
            return Data([1, 2, 3])
        }

        func cachedContact() async throws -> PIMContact {
            try #require(await contactStore.contacts(for: source.id).first)
        }

        func createItem() async throws {
            switch source.kind {
            case .calendar: _ = try await events.create(event(), in: list, source: source)
            case .tasks: _ = try await tasks.create(task(), in: list, source: source)
            case .contacts:
                _ = try await contacts.create(contact(), in: source.provider == .google ? nil : list, source: source)
            }
        }

        /// Changes the only item in the cache.
        func editItem() async throws {
            switch source.kind {
            case .calendar:
                var event = try #require(await eventStore.events(for: source.id, collectionID: list.id).first)
                event.summary = "Late lunch"
                _ = try await events.update(event, in: list, source: source)
            case .tasks:
                var task = try #require(await taskStore.tasks(for: source.id).first)
                task.title = "Buy oat milk"
                _ = try await tasks.update(task, in: list, source: source)
            case .contacts:
                var contact = try #require(await contactStore.contacts(for: source.id).first)
                contact.familyName = "Hansen"
                _ = try await contacts.update(contact, source: source)
            }
        }

        func refuseNext(_ refusal: ServerRefusal) async {
            if source.provider == .google {
                await google.refuseNext(refusal)
            } else {
                await dav.refuseNext(refusal)
            }
        }

        func goOffline(_ value: Bool) async {
            await google.goOffline(value)
            await dav.goOffline(value)
        }

        func replay() async -> PIMOfflineWriteReplaySummary {
            switch source.kind {
            case .calendar: await events.replayPendingWrites(for: source.id)
            case .tasks: await tasks.replayPendingWrites(for: source.id)
            case .contacts: await contacts.replayPendingWrites(for: source.id)
            }
        }
    }
}
