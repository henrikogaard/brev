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

extension PIMContactPhotoTests {
    @Test("the photo chosen last wins in any sequence of saves, failures, replays and syncs", arguments: 0 ..< 10)
    func anySequence(group: Int) async throws {
        for seed in group * 10 ..< (group + 1) * 10 {
            let sequence = try await PhotoSequence(seed: seed)
            for _ in 0 ..< 8 {
                try await sequence.step()
            }
            try await sequence.finish()
        }
    }
}

/// A random but repeatable sequence of what can happen to the photo of a Google contact. Only Brev
/// changes the contact, and the user saves one change at a time.
private actor PhotoSequence {
    private enum Step {
        case choosePhoto, rename, switchConnection, failPhoto, failEdit, replay, sync, retry, moveClock
        /// A photo waits, and other steps happen while a replay sends it.
        case replayWithSteps
    }

    /// SplitMix64, because the generator of the system cannot be seeded.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The steps that matter most are listed more than once.
    private static let steps: [Step] = [
        .choosePhoto, .choosePhoto, .rename, .switchConnection, .failPhoto, .failEdit, .replay, .sync, .retry, .moveClock,
        .replayWithSteps, .replayWithSteps, .replayWithSteps,
    ]
    private static let nestedSteps: [Step] = [.choosePhoto, .choosePhoto, .choosePhoto, .sync, .sync, .rename, .replay]
    private static let photoFailures: [PIMContactPhotoTests.PeopleServer.Failure] = [
        .lost(.notConnectedToInternet), .unanswered, .refused(400),
    ]
    private static let editFailures: [PIMContactPhotoTests.PeopleServer.Failure] = [.lost(.timedOut), .refused(503)]

    private let seed: Int
    private let fixture: PIMContactPhotoTests.Fixture
    private let clock: PIMContactPhotoTests.Clock
    private var generator: Generator
    private var history: [String] = []
    private var newestPhoto: Data?
    private var isSaving = false

    private var story: Comment { "Seed \(seed): \(history.joined(separator: ", "))" }

    /// The contact is on the server without a photo or with one, or waits to be created with one.
    init(seed: Int) async throws {
        let clock = PIMContactPhotoTests.Clock()
        let isCreated = seed % 3 == 2
        let photo = seed % 3 == 0 ? nil : Data([1])
        self.seed = seed
        self.clock = clock
        generator = Generator(state: UInt64(seed))
        newestPhoto = photo
        fixture = try await PIMContactPhotoTests.Fixture(photo: isCreated ? nil : photo, now: { clock.now })
        guard isCreated else { return }
        await fixture.server.goOffline(true)
        _ = try await fixture.createContact(photo: photo)
    }

    func step(isNested: Bool = false) async throws {
        let step = (isNested ? Self.nestedSteps : Self.steps).randomElement(using: &generator)!
        let number = Int.random(in: 0 ..< 1000, using: &generator)
        history.append("\(step) \(number)")
        switch step {
        case .choosePhoto:
            await choosePhoto(number)
        case .rename:
            _ = await save { $0.familyName = "Name \(number)" }
        case .switchConnection:
            await fixture.server.goOffline(number % 2 == 0)
        case .failPhoto:
            await fixture.server.failNextPhoto(Self.photoFailures[number % 3])
        case .failEdit:
            await fixture.server.failNextEdit(Self.editFailures[number % 2])
        case .replay:
            _ = await fixture.replay()
        case .sync:
            _ = try await fixture.syncService.syncNow(sourceID: fixture.source.id)
        case .retry:
            guard let conflict = try await fixture.queue.allConflicts().randomElement(using: &generator) else { return }
            try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        case .moveClock:
            clock.now.addTimeInterval(Double(number - 500))
        case .replayWithSteps:
            // The photo waits as part of an edit, or alone after the other fields were saved.
            await fixture.server.goOffline(number % 2 == 0)
            await fixture.server.failNextPhoto(.lost(.timedOut))
            await choosePhoto(number)
            await fixture.server.goOffline(false)
            await fixture.server.failPhotos(number % 4 == 3 ? nil : Self.photoFailures[number % 4])
            let requests = ["updateContact", newestPhoto == nil ? "deleteContactPhoto" : "updateContactPhoto"]
            await fixture.server.duringNext(requests[min(number % 5, 1)]) { await self.nestedSteps(number % 4 + 1) }
            _ = await fixture.replay()
        }
        try await check()
    }

    /// The connection comes back, and the user chooses Retry until nothing waits.
    func finish() async throws {
        await fixture.server.clearFailures()
        for _ in 0 ..< 8 {
            history.append("finish")
            _ = try await fixture.syncService.syncNow(sourceID: fixture.source.id)
            _ = await fixture.replay()
            try await check()
            let conflicts = try await fixture.queue.allConflicts().shuffled(using: &generator)
            for conflict in conflicts {
                try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
            }
        }
        #expect(try await fixture.queue.allPendingWrites().isEmpty, story)
        #expect(await fixture.server.photo == newestPhoto, story)
        let contact = try await subject()
        #expect(contact.photoData == nil || contact.photoData == newestPhoto, story)
        #expect(await contact.photoURL == fixture.server.photoURL(of: contact.providerItemKey), story)
        fixture.removeFiles()
    }

    private func nestedSteps(_ count: Int) async {
        history.append("(")
        for _ in 0 ..< count {
            do { try await step(isNested: true) } catch { Issue.record(error, story) }
        }
        history.append(")")
    }

    /// There are only two photos, so the user often goes back to an earlier one.
    private func choosePhoto(_ number: Int) async {
        let photo = number % 3 == 0 ? nil : Data([UInt8(number % 3)])
        let isSaved = await save {
            $0.photoData = photo
            if photo == nil { $0.photoURL = nil }
        }
        if isSaved { newestPhoto = photo }
    }

    /// Returns `false` when the user hears that the change was not saved.
    private func save(_ change: (inout PIMContact) -> Void) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            var contact = try await subject()
            change(&contact)
            _ = try await fixture.contacts.update(contact, source: fixture.source)
            return true
        } catch {
            return false
        }
    }

    private func check() async throws {
        guard !isSaving else { return }
        // A sync can leave out a photo that waits, but an older one would look like a new choice to the next edit.
        let contact = try await subject()
        #expect(contact.photoData == nil || contact.photoData == newestPhoto, story)
        let conflicts = try await fixture.queue.allConflicts()
        if conflicts.isEmpty, try await fixture.queue.allPendingWrites().isEmpty,
           let photoURL = contact.photoURL, await photoURL == fixture.server.photoURL(of: contact.providerItemKey) {
            // The cache has the photo that is on the server now. With an ETag from before it, the next edit would be
            // refused although only Brev has changed the contact.
            #expect(await contact.providerVersion == fixture.server.version(of: contact.providerItemKey), story)
        }
        // Edits to other fields carry an ETag that Brev itself can outdate, so they are left out here.
        let photos = conflicts.filter(\.operation.isPhotoOnly)
        #expect(!photos.contains { $0.message == PIMContactWriteService.WriteError.conflict.errorDescription }, story)
    }

    private func subject() async throws -> PIMContact {
        let contacts = try await fixture.store.contacts(for: fixture.source.id)
        let created = contacts.first { !["people/k-1", "people/k-2"].contains($0.providerItemKey) }
        return try #require(created ?? contacts.first { $0.providerItemKey == "people/k-1" }, story)
    }
}
