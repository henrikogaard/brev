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

    @Test("Retry works for an edit that failed while a sync brought a newer copy", arguments: [nil, new])
    func syncDuringFailedEdit(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.changeNote("From the phone")
        await fixture.server.failNextEdit(.lost(.timedOut))
        await fixture.server.duringNext("updateContact") { try? await fixture.sync() }
        try await fixture.edit {
            $0.familyName = "Hansen"
            $0.choosePhoto(choice)
        }
        #expect(await fixture.replay().conflictCount == 1)

        // The next sync does not bring the contact again.
        try await fixture.sync()
        try await fixture.retry()
        #expect(await fixture.server.familyName == "Hansen")
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - Several photo choices

    enum LaterSave: CaseIterable {
        case otherField, otherPhoto, removal
    }

    @Test("a later save does not forget which photo the waiting one was to replace", arguments: LaterSave.allCases, [false, true])
    func laterSaveKeepsAddress(save: LaterSave, offline: Bool) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.failPhotos(.lost(.timedOut), .lost(.timedOut))
        await fixture.server.goOffline(offline)
        try await fixture.choosePhoto(Self.old)
        try await fixture.edit { contact in
            switch save {
            case .otherField: contact.familyName = "Hansen"
            case .otherPhoto: contact.choosePhoto(Self.new)
            case .removal: contact.choosePhoto(nil)
            }
        }
        await fixture.server.goOffline(false)
        if offline { #expect(await fixture.replay().succeededCount == 2) }
        #expect(try await fixture.queue.allPendingWrites().map(\.isPhotoOnly) == [true])
        try await fixture.sync()

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        let expected: [LaterSave: Data] = [.otherField: Self.old, .otherPhoto: Self.new]
        #expect(await fixture.server.photo == expected[save])
        try await fixture.expectNothingWaiting()
    }

    @Test(
        "a photo change that fails after an earlier photo was saved is to replace that one",
        arguments: [nil, new],
        [false, true]
    )
    func secondPhotoFails(choice: Data?, changedElsewhere: Bool) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        try await fixture.choosePhoto(choice)
        await fixture.server.goOffline(false)
        await fixture.server.failPhotos(nil, .lost(.notConnectedToInternet))
        #expect(await fixture.replay().succeededCount == 2)
        #expect(await fixture.server.photo == Self.old)
        if changedElsewhere { await fixture.server.changePhoto(Data([6])) }
        try await fixture.sync()

        let summary = await fixture.replay()
        if changedElsewhere {
            #expect(await fixture.server.photo == Data([6]))
            #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
        } else {
            #expect(summary == PIMOfflineWriteReplaySummary(succeededCount: 1))
            #expect(await fixture.server.photo == choice)
            try await fixture.expectNothingWaiting()
        }
    }

    @Test("a photo change that fails after the contact was created with a photo is to replace that one", arguments: [nil, new])
    func secondPhotoOfNewContactFails(choice: Data?) async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        var contact = try await fixture.createContact(photo: Self.old)
        contact.choosePhoto(choice)
        _ = try await fixture.contacts.update(contact, source: fixture.source)
        await fixture.server.goOffline(false)
        await fixture.server.failPhotos(nil, .lost(.notConnectedToInternet))
        #expect(await fixture.replay().succeededCount == 2)
        try await fixture.sync()

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("Retry on an older change does not bring back the photo it had", arguments: [nil, new], [false, true])
    func retryOlderChange(choice: Data?, isSent: Bool) async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.edit {
            $0.familyName = "Hansen"
            $0.choosePhoto(Self.old)
        }
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()
        if !isSent { await fixture.server.failNextPhoto(.lost(.timedOut)) }
        try await fixture.choosePhoto(choice)

        try await fixture.retry { !$0.isPhotoOnly }
        _ = await fixture.replay()
        #expect(await fixture.server.photo == choice)
        #expect(await fixture.server.familyName == "Hansen")
        #expect(try await fixture.cached().photoData == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("Retry on an older edit to another field leaves a newer photo alone")
    func retryOlderFieldEdit() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(true)
        try await fixture.edit { $0.nickname = "Kari" }
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        _ = await fixture.replay()
        try await fixture.sync()
        try await fixture.choosePhoto(Self.new)

        try await fixture.retry()
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("of two photo changes that conflicted the newest wins, whichever is retried first", arguments: [false, true])
    func retryInAnyOrder(newestFirst: Bool) async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        try await fixture.choosePhoto(Self.new)
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        #expect(await fixture.replay().conflictCount == 2)
        try await fixture.sync()

        try await fixture.retry { ($0.payload.photoData == Self.new) == newestFirst }
        try await fixture.retry()
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("the newest photo is known also when the clock was set back")
    func clockSetBack() async throws {
        let clock = Clock()
        let fixture = try await Fixture(now: { clock.now })
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()
        clock.now.addTimeInterval(-3600)
        try await fixture.choosePhoto(Self.new)

        try await fixture.retry()
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test("the photo a contact was created with is older than the next one, also when the clock was set back", arguments: [
        nil, new,
    ])
    func clockSetBackAfterCreate(choice: Data?) async throws {
        let clock = Clock()
        let fixture = try await Fixture(now: { clock.now })
        await fixture.server.goOffline(true)
        var contact = try await fixture.createContact(photo: Self.old)
        clock.now.addTimeInterval(-60)
        contact.choosePhoto(choice)
        _ = try await fixture.contacts.update(contact, source: fixture.source)
        await fixture.server.goOffline(false)

        #expect(await fixture.replay().succeededCount == 2)
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo that fails after Retry does not ask about the same server photo again", arguments: [nil, new])
    func photoFailsAfterRetry(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Self.old)
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(choice)
        await fixture.server.goOffline(false)
        await fixture.server.changePhoto(Data([5]))
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        try await fixture.retry()
        try await fixture.sync()

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("Retry on a change from an older version of Brev does not remove a photo from another device")
    func retryOlderVersion() async throws {
        let fixture = try await Fixture()
        var contact = try await fixture.cached()
        contact.familyName = "Hansen"
        try await fixture.store.saveContacts([contact], for: fixture.source.id)
        try await fixture.queue.enqueue(PIMOfflineWriteOperation(
            sourceID: fixture.source.id, payload: .updateContact(contact: contact),
            localItemID: contact.id, itemTitle: contact.displayName
        ))
        await fixture.server.changePhoto(Data([5]))
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()

        try await fixture.retry()
        #expect(await fixture.server.photo == Data([5]))
        #expect(await fixture.server.familyName == "Hansen")
        #expect(try await fixture.cached().photoURL == fixture.server.photoURL)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - A photo that may already be on the server

    @Test("Brev does not blame another device for a photo it may have sent itself", arguments: [false, true])
    func lostAnswer(duringReplay: Bool) async throws {
        let fixture = try await Fixture()
        if duringReplay {
            await fixture.server.failPhotos(.lost(.notConnectedToInternet), .unanswered)
        } else {
            await fixture.server.failNextPhoto(.unanswered)
        }
        try await fixture.choosePhoto(Self.new)
        if duringReplay { #expect(await fixture.replay().deferredCount == 1) }
        #expect(await fixture.server.photo == Self.new)
        try await fixture.sync()

        try await fixture.expectUnclearPhoto()
        #expect(await fixture.server.requests.count == 2)
        try await fixture.retry()
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    @Test(
        "a choice made while an older photo is on its way remembers that the older one may be saved",
        arguments: [nil, new],
        [false, true]
    )
    func lostAnswerDuringLaterChoice(choice: Data?, isFullEdit: Bool) async throws {
        let fixture = try await Fixture()
        if isFullEdit {
            await fixture.server.goOffline(true)
            await fixture.server.failNextPhoto(.unanswered)
        } else {
            await fixture.server.failPhotos(.lost(.notConnectedToInternet), .unanswered)
        }
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(false)
        await fixture.server.duringNext("updateContactPhoto") {
            // The sync brings the ETag of the other fields, which are saved already.
            try? await fixture.sync()
            try? await fixture.choosePhoto(choice)
        }
        _ = await fixture.replay()
        #expect(await fixture.server.photo == Self.old)
        try await fixture.sync()

        try await fixture.expectUnclearPhoto()
        try await fixture.retry()
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("a photo that was on its way when Brev quit may be on the server")
    func quitDuringPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = try await Fixture(queue: PIMOfflineWriteQueue(rootURL: root))
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        try await fixture.choosePhoto(Self.new)
        await fixture.server.duringNext("updateContactPhoto") { try? FileManager.default.copyItem(at: root, to: copy) }
        #expect(await fixture.replay().succeededCount == 1)

        // Brev starts again with the files as they were during the upload, and a sync shows the photo.
        let restarted = try await Fixture(photo: Self.new, queue: PIMOfflineWriteQueue(rootURL: copy))
        try await restarted.expectUnclearPhoto()
    }

    @Test("a photo from another device is a conflict when Brev has sent none", arguments: [false, true])
    func photoNeverSent(duringReplay: Bool) async throws {
        let fixture = try await Fixture()
        await fixture.server.failPhotos(.lost(.notConnectedToInternet), .lost(.notConnectedToInternet))
        try await fixture.choosePhoto(Self.new)
        if duringReplay { #expect(await fixture.replay().deferredCount == 1) }
        await fixture.server.failPhotos()
        await fixture.server.changePhoto(Data([5]))
        try await fixture.sync()

        #expect(await fixture.replay().conflictCount == 1)
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
        #expect(await fixture.server.photo == Data([5]))
    }

    // MARK: - Two requests at once

    @Test("a save while the waiting photo is on its way keeps the newest photo and the rest of the queue", arguments: [
        nil, old, new,
    ])
    func saveDuringPhoto(choice: Data?) async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(true)
        try await fixture.edit("people/k-2") { $0.note = "Neighbor" }
        await fixture.server.goOffline(false)
        await fixture.server.duringNext("updateContactPhoto") {
            try? await fixture.edit {
                $0.familyName = "Hansen"
                $0.choosePhoto(choice)
            }
        }
        _ = await fixture.replay()
        #expect(try await fixture.queue.allPendingWrites().allSatisfy { $0.payload.targetProviderItemKey != "people/k-2" })
        if choice == Self.old {
            try await fixture.expectNothingWaiting()
        } else {
            // The sync shows the older photo, which Brev has sent itself.
            try await fixture.sync()
        }

        _ = await fixture.replay()
        #expect(await fixture.server.photo == choice)
        #expect(await fixture.server.familyName == "Hansen")
        #expect(await fixture.server.requests.filter { $0.hasSuffix("Photo") }.count == (choice == Self.old ? 1 : 2))
        #expect(try await fixture.cached().photoData == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("the last choice counts also when it goes back to the photo that is on its way", arguments: [nil, old], [false, true])
    func backToPhotoOnItsWay(first: Data?, syncBetween: Bool) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        try await fixture.choosePhoto(first)
        await fixture.server.duringNext(first == nil ? "deleteContactPhoto" : "updateContactPhoto") {
            try? await fixture.choosePhoto(Self.new)
            // It shows the photo that is still on the server.
            if syncBetween { try? await fixture.sync() }
            try? await fixture.choosePhoto(first)
        }
        _ = await fixture.replay()
        #expect(try await fixture.cached().photoData == first)

        _ = await fixture.replay()
        #expect(await fixture.server.photo == first)
        try await fixture.expectNothingWaiting()
    }

    @Test(
        "an older photo does not come back in the cache and become the newest choice",
        arguments: [nil, new],
        [false, true]
    )
    func choiceDuringOlderChange(choice: Data?, isSent: Bool) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(false)
        if !isSent { await fixture.server.failNextPhoto(.lost(.notConnectedToInternet)) }
        await fixture.server.duringNext("updateContact") {
            await fixture.server.goOffline(true)
            try? await fixture.choosePhoto(choice)
            await fixture.server.goOffline(false)
        }
        _ = await fixture.replay()
        #expect(try await fixture.cached().photoData == choice)

        await fixture.server.goOffline(true)
        try await fixture.edit { $0.familyName = "Hansen" }
        await fixture.server.goOffline(false)
        _ = await fixture.replay()
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("a sync while an older photo is on its way does not blame another device for it", arguments: [nil, new])
    func syncAfterLaterChoice(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.duringNext("updateContactPhoto") {
            try? await fixture.choosePhoto(choice)
            // It shows the photo that is replaced right after.
            try? await fixture.sync()
        }
        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary())
        #expect(try await fixture.cached().photoData == choice)

        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("an edit saved while the photo of an older one is on its way stays in the cache")
    func editDuringPhotoOfOlderChange() async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(false)
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        await fixture.server.duringNext("updateContactPhoto") {
            try? await fixture.sync()
            try? await fixture.edit { $0.familyName = "Hansen" }
            try? await fixture.sync()
        }
        _ = await fixture.replay()
        #expect(try await fixture.cached().familyName == "Hansen")

        // The ETag is the newest one too, so the next edit is not refused.
        try await fixture.edit { $0.note = "Met in Oslo" }
        #expect(await fixture.server.familyName == "Hansen")
        #expect(await fixture.server.note == "Met in Oslo")
        _ = await fixture.replay()
        #expect(await fixture.server.photo == Self.old)
        try await fixture.expectNothingWaiting()
    }

    /// How a photo is sent.
    enum Sending: CaseIterable {
        case save, waitingEdit, waitingPhoto
    }

    @Test("a sync during a photo upload does not stop the next edit", arguments: [nil, new], Sending.allCases)
    func syncDuringPhoto(choice: Data?, sending: Sending) async throws {
        let fixture = try await Fixture(photo: Self.old)
        if sending != .save {
            await fixture.server.goOffline(sending == .waitingEdit)
            await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
            try await fixture.choosePhoto(choice)
            await fixture.server.goOffline(false)
            await fixture.server.clearFailures()
        }
        await fixture.server.duringNext(choice == nil ? "deleteContactPhoto" : "updateContactPhoto") {
            // The other fields are saved, and the photo is not.
            await fixture.server.changeNote("From the phone")
            try? await fixture.sync()
        }
        if sending == .save { try await fixture.choosePhoto(choice) } else { _ = await fixture.replay() }
        #expect(try await fixture.cached().note == "From the phone")
        #expect(try await fixture.cached().photoData == choice)
        #expect(try await fixture.cached().photoURL == fixture.server.photoURL)

        // Only Brev has changed the contact since.
        try await fixture.edit { $0.familyName = "Hansen" }
        #expect(await fixture.server.familyName == "Hansen")
        #expect(await fixture.server.note == "From the phone")
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("an edit that waits stays in the cache when an older photo is sent")
    func waitingEditDuringPhoto() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.notConnectedToInternet))
        try await fixture.choosePhoto(Self.new)
        await fixture.server.duringNext("updateContactPhoto") {
            try? await fixture.sync()
            await fixture.server.goOffline(true)
            try? await fixture.edit { $0.familyName = "Hansen" }
            await fixture.server.goOffline(false)
        }
        _ = await fixture.replay()
        #expect(await fixture.server.photo == Self.new)
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        #expect(try await fixture.cached().familyName == "Hansen")
        #expect(try await fixture.cached().photoData == Self.new)
    }

    @Test("a sync during a photo upload is kept when Google does not send the contact back")
    func syncDuringPhotoWithoutAnswer() async throws {
        let fixture = try await Fixture()
        await fixture.server.leaveOutPerson()
        await fixture.server.duringNext("updateContactPhoto") {
            await fixture.server.changeNote("From the phone")
            try? await fixture.sync()
        }
        try await fixture.choosePhoto(Self.new)
        #expect(try await fixture.cached().note == "From the phone")
        #expect(try await fixture.cached().photoData == Self.new)
    }

    @Test("a change that is refused while a newer photo is saved does not bring its own back")
    func savePhotoDuringOlderChange() async throws {
        let fixture = try await Fixture()
        await fixture.server.goOffline(true)
        try await fixture.edit {
            $0.familyName = "Hansen"
            $0.choosePhoto(Self.old)
        }
        await fixture.server.goOffline(false)
        await fixture.server.duringNext("updateContact") { try? await fixture.choosePhoto(Self.new) }
        #expect(await fixture.replay().conflictCount == 1)
        #expect(await fixture.server.photo == Self.new)

        try await fixture.retry()
        #expect(await fixture.server.photo == Self.new)
        #expect(await fixture.server.familyName == "Hansen")
        try await fixture.expectNothingWaiting()
    }

    @Test("an older photo does not come back in the cache while a newer one is on its way", arguments: [nil, new])
    func retryOlderChangeDuringNewerPhoto(choice: Data?) async throws {
        let fixture = try await Fixture(photo: Data([5]))
        await fixture.server.goOffline(true)
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(false)
        await fixture.server.changeNote("From the phone")
        #expect(await fixture.replay().conflictCount == 1)
        try await fixture.sync()
        await fixture.server.duringNext(choice == nil ? "deleteContactPhoto" : "updateContactPhoto") {
            // The sync brings the ETag of the other fields, which are saved already.
            try? await fixture.sync()
            try? await fixture.retry()
        }
        try await fixture.choosePhoto(choice)

        #expect(try await fixture.cached().photoData == choice)
        #expect(await fixture.server.photo == choice)
        try await fixture.expectNothingWaiting()
    }

    @Test("a waiting photo is not sent while a newer one is on its way, and the rest of the queue is")
    func replayDuringNewerPhoto() async throws {
        let fixture = try await Fixture()
        await fixture.server.failNextPhoto(.lost(.timedOut))
        try await fixture.choosePhoto(Self.old)
        await fixture.server.goOffline(true)
        try await fixture.edit("people/k-2") { $0.note = "Neighbor" }
        await fixture.server.goOffline(false)
        await fixture.server.duringNext("updateContactPhoto") {
            #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 1))
        }
        try await fixture.choosePhoto(Self.new)

        #expect(await fixture.server.requests == ["updateContact", "updateContact", "updateContact", "updateContactPhoto"])
        #expect(await fixture.server.photo == Self.new)
        try await fixture.expectNothingWaiting()
    }

    // MARK: - Fixture

    /// Two contacts in the People API, with the rules that Google documents for the requests Brev sends.
    actor PeopleServer: PIMDAVTransport {
        enum Failure {
            /// The request never reaches the server.
            case lost(URLError.Code)
            case refused(Int)
            /// The server carries the request out, but its answer never arrives.
            case unanswered
        }

        private var people: [String: [String: Any]] = [:]
        private var revision = 0
        private var offline = false
        private var leavesOutPerson = false
        private var editFailure: Failure?
        /// What happens to the next photo requests. `nil` lets one through.
        private var photoFailures: [Failure?] = []
        private var interludes: [String: @Sendable () async -> Void] = [:]
        private(set) var photo: Data?
        /// The writes that were carried out, by name.
        private(set) var requests: [String] = []
        /// The fields that the last edit replaced.
        private(set) var updatedFields: [String] = []

        init(photo: Data?) {
            for key in ["people/k-1", "people/k-2"] {
                people[key] = [
                    "resourceName": key, "etag": "r0", "metadata": ["sources": [["type": "CONTACT"]]],
                    "names": [["displayName": "Kari Nordmann", "givenName": "Kari", "familyName": "Nordmann"]],
                    "memberships": Self.memberships(["contactGroups/myContacts"]),
                ]
            }
            self.photo = photo
            if photo != nil { people["people/k-1"]?["photos"] = [["url": "https://photos.example.com/0"]] }
        }

        var familyName: String? { (people["people/k-1"]?["names"] as? [[String: Any]])?.first?["familyName"] as? String }
        var note: String? { (people["people/k-1"]?["biographies"] as? [[String: Any]])?.first?["value"] as? String }
        var photoURL: String? { photoURL(of: "people/k-1") }
        func version(of key: String) -> String? { people[key]?["etag"] as? String }
        func photoURL(of key: String) -> String? { (people[key]?["photos"] as? [[String: Any]])?.first?["url"] as? String }

        func goOffline(_ value: Bool) { offline = value }
        func failNextEdit(_ failure: Failure) { editFailure = failure }
        func failNextPhoto(_ failure: Failure) { photoFailures = [failure] }
        func failPhotos(_ failures: Failure?...) { photoFailures = failures }

        /// The answer to a photo no longer says what the contact holds.
        func leaveOutPerson() { leavesOutPerson = true }

        /// Every later request goes through.
        func clearFailures() { (offline, editFailure, photoFailures, interludes) = (false, nil, [], [:]) }

        /// Runs `work` when the next request of this kind arrives, before it is carried out.
        func duringNext(_ action: String, _ work: @escaping @Sendable () async -> Void) { interludes[action] = work }

        /// Another device changes the first contact.
        func changeNote(_ text: String) { change("people/k-1") { $0["biographies"] = [["value": text]] } }
        func changePhoto(_ data: Data?) { setPhoto(data, of: "people/k-1") }
        func changeFields(_ json: String) throws {
            let fields = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            change("people/k-1") { $0.merge(fields) { $1 } }
        }

        func groups(of key: String = "people/k-1") -> [String] {
            GooglePeopleContactSync.groupKeys(in: people[key] ?? [:])
        }

        /// The types of an entry list on the first contact, as Google keeps them.
        func types(_ field: String) -> [String] {
            (people["people/k-1"]?[field] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        }

        private static func memberships(_ groups: [String]) -> [[String: Any]] {
            groups.map { ["contactGroupMembership": ["contactGroupResourceName": $0]] }
        }

        /// The account uses Norwegian, so Google adds a translated name to each type it knows.
        private static func translated(_ person: [String: Any]) -> [String: Any] {
            let names = ["work": "Arbeid", "home": "Hjem", "homeFax": "Faks hjemme", "anniversary": "Merkedag", "other": "Annet"]
            return person.mapValues { value in
                guard let entries = value as? [[String: Any]] else { return value }
                return entries.map { entry in
                    guard let type = entry["type"] as? String else { return entry }
                    return entry.merging(["formattedType": names[type] ?? type]) { $1 }
                }
            }
        }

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
            let failure = takeFailure(of: action)
            if case .lost(let code) = failure { throw URLError(code) }
            if case .refused(let status) = failure { return ServerRefusal(status: status).answer(to: request) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            var answer: [String: Any]
            switch action {
            case "connections":
                let known = parameter("syncToken").flatMap { Int($0) } ?? -1
                let changed = people.values.filter { Int(($0["etag"] as? String ?? "").dropFirst()) ?? 0 > known }
                answer = ["connections": changed.map(Self.translated), "nextSyncToken": "\(revision)"]
            case "updateContact":
                guard body["etag"] as? String == people[key]?["etag"] as? String else {
                    return ServerRefusal(status: 400, body: #"{"error":{"code":400,"status":"FAILED_PRECONDITION"}}"#)
                        .answer(to: request)
                }
                let fields = (parameter("updatePersonFields") ?? "").split(separator: ",").map(String.init)
                let groups = GooglePeopleContactSync.groupKeys(in: body)
                updatedFields = fields
                // A contact must stay in a group, and an event has no other fields than these.
                guard !fields.contains("memberships") || !groups.isEmpty,
                      (body["events"] as? [[String: Any]] ?? []).allSatisfy({ Set($0.keys).isSubset(of: ["date", "type"]) })
                else {
                    return ServerRefusal(status: 400, body: #"{"error":{"code":400,"status":"INVALID_ARGUMENT"}}"#)
                        .answer(to: request)
                }
                change(key) { person in
                    for field in fields {
                        person[field] = body[field]
                    }
                    person["names"] = Self.names(in: body)
                }
                answer = people[key] ?? [:]
            case "createContact":
                let created = "people/k-\(people.count + 1)"
                change(created) { person in
                    person.merge(body) { $1 }
                    person["resourceName"] = created
                    if GooglePeopleContactSync.groupKeys(in: body).isEmpty {
                        person["memberships"] = Self.memberships(["contactGroups/myContacts"])
                    }
                    person["metadata"] = ["sources": [["type": "CONTACT"]]]
                    person["names"] = Self.names(in: body)
                }
                answer = people[created] ?? [:]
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
            if case .unanswered = failure { throw URLError(.timedOut) }
            return try (
                JSONSerialization.data(withJSONObject: answer),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }

        /// Google puts the display name together itself.
        private static func names(in body: [String: Any]) -> [[String: Any]]? {
            (body["names"] as? [[String: Any]])?.map { name in
                let parts = [name["givenName"], name["familyName"]].compactMap { $0 as? String }
                return name.merging(["displayName": parts.joined(separator: " ")]) { $1 }
            }
        }

        private func takeFailure(of action: String) -> Failure? {
            if action == "updateContact" {
                defer { editFailure = nil }
                return editFailure
            }
            guard action.hasSuffix("Photo"), !photoFailures.isEmpty else { return nil }
            return photoFailures.removeFirst()
        }

        /// Google reads the person after a photo change only when the request names the fields it wants.
        private func photoAnswer(_ key: String, personFields: String?) -> [String: Any] {
            let fields = (personFields ?? "").split(separator: ",").map(String.init)
            guard !fields.isEmpty, !leavesOutPerson else { return [:] }
            return ["person": people[key]!.filter { fields.contains($0.key) || ["resourceName", "etag"].contains($0.key) }]
        }
    }

    private final class Disk: @unchecked Sendable {
        var isFull = false
        func checkSpace() throws {
            if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    struct Fixture {
        let server: PeopleServer
        let queue: PIMOfflineWriteQueue
        let source = PIMSource(
            id: "source", kind: .contacts, provider: .google, linkedAccountID: "account", displayName: "Source",
            enabledCapabilities: [.read, .write], status: .ready
        )
        let store: JSONPIMContactStore
        let contacts: PIMContactWriteService
        let syncService: PIMContactSyncService
        private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        /// Starts with both contacts synced. `photo` belongs to the first one.
        init(
            photo: Data? = nil,
            queue: PIMOfflineWriteQueue = .inMemory(),
            now: @escaping @Sendable () -> Date = { Date() }
        ) async throws {
            let server = PeopleServer(photo: photo)
            self.server = server
            self.queue = queue
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            store = JSONPIMContactStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let credentials = SyntheticDAVCredentials()
            let coordinator = PIMSourceCoordinator(store: sources, credentials: credentials, localData: localData)
            contacts = PIMContactWriteService(
                coordinator: coordinator, contactStore: store, credentials: credentials,
                googleWriter: GooglePeopleContactWriter(transport: { try await server.send($0) }),
                offlineQueue: queue, googleAccessToken: { _ in "synthetic" }, now: now
            )
            syncService = PIMContactSyncService(
                coordinator: coordinator, collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                contactStore: store, cursorStore: JSONPIMContactSyncCursorStore(localDataStore: localData),
                credentials: credentials, googleSync: GooglePeopleContactSync(transport: server),
                googleAccessToken: { _ in "synthetic" }
            )
            try await sync()
        }

        /// Another device moves the first contact to other groups, and Brev syncs.
        func setGroups(_ groups: [String]) async throws {
            let entries = groups.map { #"{"contactGroupMembership":{"contactGroupResourceName":"\#($0)"}}"# }
            try await server.changeFields(#"{"memberships":[\#(entries.joined(separator: ","))]}"#)
            try await sync()
        }

        func removeFiles() { try? FileManager.default.removeItem(at: root) }

        func sync() async throws {
            #expect(try await syncService.syncNow(sourceID: source.id).failures.isEmpty)
        }

        func cached(_ key: String = "people/k-1") async throws -> PIMContact {
            try #require(await store.contacts(for: source.id).first { $0.providerItemKey == key })
        }

        /// Creates a third contact with a photo.
        func createContact(photo: Data?) async throws -> PIMContact {
            var contact = PIMContact(
                id: "draft", sourceID: source.id, collectionID: nil, providerItemKey: "", displayName: "Ola"
            )
            contact.choosePhoto(photo)
            return try await contacts.create(contact, in: nil, source: source)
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

        /// Chooses Retry on the listed changes and sends the queue.
        func retry(where isRetried: (PIMOfflineWriteOperation) -> Bool = { _ in true }) async throws {
            for conflict in try await queue.allConflicts() where isRetried(conflict.operation) {
                try await queue.requeueConflict(id: conflict.id, for: source.id)
            }
            _ = await replay()
        }

        /// The waiting photo change stops for the user, who hears that the photo on the server may be from Brev.
        func expectUnclearPhoto() async throws {
            #expect(await replay().conflictCount == 1)
            let conflict = try #require(await queue.allConflicts().first)
            #expect(conflict.reason == .outcomeUnknown)
            #expect(conflict.message.contains("may be one that Brev sent earlier"))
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

private extension PIMOfflineWriteOperation.Payload {
    var photoData: Data? {
        if case .updateContact(let contact) = self { contact.photoData } else { nil }
    }
}
