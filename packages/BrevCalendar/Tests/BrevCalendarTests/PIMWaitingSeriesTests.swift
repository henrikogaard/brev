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

/// A change to one occurrence must reach the server after the series it belongs to, and hit that occurrence.
@Suite("PIMWaitingSeries")
struct PIMWaitingSeriesTests {
    private static let start = Date(timeIntervalSince1970: 1_792_500_000) // 2026-10-20T12:40:00Z
    private static let day: TimeInterval = 24 * 3600

    /// Why the new series is still waiting when the user changes an occurrence.
    enum Reason: CaseIterable {
        case offline, busyServer
    }

    @Test("changes to occurrences of a new series are sent after it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], Reason.allCases)
    func occurrencesOfNewSeries(provider: PIMSourceProvider, reason: Reason) async throws {
        let fixture = try await Fixture(provider)
        if reason == .offline { await fixture.goOffline(true) }
        if reason == .busyServer { await fixture.refuseNext(ServerRefusal(status: 429)) }
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        // The user selects an occurrence of the cached series, and the server answers again by now.
        try await fixture.editOccurrence(of: series, day: 1)
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + 2 * Self.day, master: series, in: fixture.list, source: fixture.source
        )
        #expect(try await fixture.queue.allPendingWrites().count == 3)
        #expect(try await fixture.shown() == ["Standup", "Demo", "Standup"])

        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 3)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverEdited() == [Self.start + Self.day])
        #expect(try await fixture.serverDeleted() == [Self.start + 2 * Self.day])
        #expect(try await fixture.shown() == ["Standup", "Demo", "Standup"])
        // Nothing keeps a temporary key.
        #expect(try await fixture.cached().allSatisfy {
            !PIMOfflineWriteOperation.isOfflinePendingKey($0.providerItemKey)
        })
    }

    @Test("a changed occurrence can be changed again before and after its series is sent", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [false, true])
    func secondChange(provider: PIMSourceProvider, sentInBetween: Bool) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        if sentInBetween {
            await fixture.goOffline(false)
            // The series gets through, and the changed occurrence does not.
            await fixture.refuse(after: provider == .google ? 2 : 1, ServerRefusal(status: 503))
            #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).deferredCount == 1)
            if provider == .calDAV {
                // One object has one version. Without it, a write would replace the object unchecked.
                #expect(try await Set(fixture.cached().map(\.providerVersion)) == ["\"v1\""])
            }
        }
        // The calendar offers a changed occurrence as an item of its own.
        let changed = try #require(await fixture.cached().first { $0.recurrenceID != nil })
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + Self.day, master: changed, in: fixture.list, source: fixture.source
        )
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)

        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day])
        #expect(try await fixture.shown() == ["Standup", "Standup", "Standup"])
    }

    @Test("an occurrence of a series that was moved offline is deleted after the move", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func occurrenceOfMovedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        var series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        series.start = series.start?.addingTimeInterval(3600)
        series.end = series.end?.addingTimeInterval(3600)
        series = try await fixture.events.update(series, in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + Self.day + 3600, master: series, in: fixture.list, source: fixture.source
        )
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day + 3600])
        #expect(try await fixture.shown() == ["Standup", "Standup", "Standup"])
    }

    @Test("a change queued while its series was being sent finds the series", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func missedKey(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        // The answer to the create came just before this was queued, so it still names the temporary key.
        let late = PIMOfflineWriteOperation(
            sourceID: fixture.source.id,
            payload: .deleteEventOccurrence(
                originalStart: Self.start + Self.day, master: series, collection: fixture.list
            ),
            localItemID: series.id, itemTitle: "Standup"
        )
        try await fixture.queue.enqueue(late)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day])

        // With no series to find, the change is kept for the user instead.
        try await fixture.store.saveEvents([], for: fixture.source.id, collectionID: fixture.list.id)
        try await fixture.queue.enqueue(late)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
    }

    @Test("changes to occurrences go away with a new series the user discards", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func discardedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.refuseNext(ServerRefusal(status: 429))
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        await fixture.refuseNext(ServerRefusal(status: 400))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        // The change waits for the user's decision about the series.
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.discardConflict(id: conflict.id, for: fixture.source.id)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id) == PIMOfflineWriteReplaySummary())
        #expect(try await fixture.serverEdited().isEmpty)
    }

    @Test("changes that wait for a series do not stop the user from deleting it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func deletedSeries(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(true)
        var series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        series.location = "Oslo"
        series = try await fixture.events.update(series, in: fixture.list, source: fixture.source)
        try await fixture.editOccurrence(of: series, day: 1)
        await fixture.goOffline(false)
        // Only the series itself gets through.
        await fixture.refuse(after: provider == .google ? 2 : 1, ServerRefusal(status: 503))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        await fixture.goOffline(true)
        series = try #require(await fixture.cached().first { $0.recurrenceID == nil })
        try await fixture.events.delete(series, in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)

        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(await fixture.dav.resources.isEmpty)
        #expect(await fixture.google.cancelled == (provider == .google ? ["g1"] : []))
    }

    // MARK: - Order

    /// One change to the series, as the calendar offers it.
    enum Change: CaseIterable {
        case edit, delete, rename, moveHour, moveDay, endEarly, repeatOff, remove
    }

    /// When the series reaches the server: before the changes, with them, or between the first and the second.
    enum Sent: CaseIterable {
        case before, together, between
    }

    @Test("changes made offline end up on the server as if they were made online", arguments: Change.allCases, Sent.allCases)
    func sameAsOnline(first: Change, sent: Sent) async throws {
        for second in Change.allCases {
            for third in [Change.rename, .edit, .delete] {
                let changes = [first, second, third]
                let online = try await Fixture(.calDAV)
                _ = try await online.events.create(online.series(), in: online.list, source: online.source)
                for (index, change) in changes.enumerated() {
                    try await online.apply(change, number: index)
                }

                let offline = try await Fixture(.calDAV)
                await offline.goOffline(sent != .before)
                _ = try await offline.events.create(offline.series(), in: offline.list, source: offline.source)
                await offline.goOffline(true)
                for (index, change) in changes.enumerated() {
                    if index == 1, sent == .between {
                        // The server takes the series and is busy after that.
                        await offline.goOffline(false)
                        await offline.refuse(after: 1, ServerRefusal(status: 503))
                        #expect(await offline.events.replayPendingWrites(for: offline.source.id).succeededCount == 1)
                        await offline.goOffline(true)
                    }
                    try await offline.apply(change, number: index)
                }
                let shown = try await offline.cachedContent()
                await offline.goOffline(false)
                _ = await offline.events.replayPendingWrites(for: offline.source.id)

                #expect(try await offline.queue.allPendingWrites().isEmpty, "\(changes)")
                #expect(try await offline.queue.allConflicts().isEmpty, "\(changes)")
                #expect(await offline.storedLines() == online.storedLines(), "\(changes)")
                #expect(try await offline.cachedContent() == online.cachedContent(), "\(changes)")
                #expect(try await shown == (online.cachedContent()), "\(changes)")
            }
        }
    }

    @Test("a change to a series waits for an earlier change to an occurrence, and the other way round", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [
        [Change.delete, .rename],
        [.delete, .moveHour],
        [.rename, .edit],
        [.moveHour, .delete],
        [.edit, .remove],
        [.rename, .remove]
    ])
    func waitsInOrder(provider: PIMSourceProvider, changes: [Change]) async throws {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        let sent = await fixture.writes()
        // Google is asked for the occurrence before it is changed.
        await fixture.refuseNext(ServerRefusal(status: 503))
        try await fixture.apply(changes[0], number: 0)
        // The server answers again, but the first change has not reached it.
        try await fixture.apply(changes[1], number: 1)
        #expect(await fixture.writes() == sent)
        #expect(try await fixture.queue.allPendingWrites().count == 2)

        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(await fixture.writes() == sent + 2)
        switch changes[1] {
        case .remove:
            #expect(try await fixture.cached().isEmpty)
        case .rename:
            #expect(try await fixture.shown() == ["Title 1", "Title 1", "Title 1"])
        default:
            // CalDAV keeps the deleted dates in the series, so they move with it.
            let isMoved = changes[0] == .moveHour || (changes[1] == .moveHour && provider == .calDAV)
            let deleted = Self.start + Self.day + (isMoved ? 3600 : 0)
            #expect(try await fixture.serverDeleted() == (changes.contains(.delete) ? [deleted] : []))
        }
    }

    @Test("a change waits until the user decides about an earlier one that was refused", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [Change.delete, .edit, .rename])
    func waitsForRefused(provider: PIMSourceProvider, later: Change) async throws {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        try await fixture.apply(.moveHour, number: 0)
        await fixture.goOffline(false)
        await fixture.refuse(after: provider == .google ? 0 : 1, ServerRefusal(status: 412))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        let sent = await fixture.writes()

        // The calendar shows the new time, which the server does not have.
        try await fixture.apply(later, number: 1)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        #expect(await fixture.writes() == sent)
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        #expect(try await fixture.queue.allConflicts().count == 1)

        let conflict = try #require(await fixture.queue.allConflicts().first)
        _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(await fixture.writes() == sent + 2)
        #expect(try await fixture.serverDeleted() == (later == .delete ? [Self.start + Self.day + 3600] : []))
    }

    @Test("a change to a time that the series never got is not reported as done", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [Change.delete, .edit])
    func discardedMove(provider: PIMSourceProvider, later: Change) async throws {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        try await fixture.apply(.moveHour, number: 0)
        try await fixture.apply(later, number: 1)
        await fixture.goOffline(false)
        await fixture.refuse(after: provider == .google ? 0 : 1, ServerRefusal(status: 400))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        try await fixture.queue.discardConflict(id: conflict.id, for: fixture.source.id)

        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        #expect(try await fixture.queue.allConflicts().count == 1)
        #expect(try await fixture.serverDeleted().isEmpty)
        #expect(try await fixture.serverEdited().isEmpty)
    }

    @Test("nothing is left in the calendar of a deleted series", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [false, true])
    func nothingLeft(provider: PIMSourceProvider, isSent: Bool) async throws {
        let fixture = try await Fixture(provider)
        await fixture.goOffline(!isSent)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        try await fixture.editOccurrence(of: series, day: 1)
        let changed = try #require(await fixture.cached().first { $0.recurrenceID != nil })
        try await fixture.events.delete(series, in: fixture.list, source: fixture.source)
        #expect(try await fixture.cached().isEmpty)
        let waiting = try await fixture.queue.allPendingWrites()

        // A view that still shows the series must not bring it back.
        await #expect(throws: PIMEventWriteService.WriteError.eventGone) {
            try await fixture.editOccurrence(of: series, day: 2)
        }
        await #expect(throws: PIMEventWriteService.WriteError.eventGone) {
            try await fixture.events.update(series, in: fixture.list, source: fixture.source)
        }
        try await fixture.events.delete(series, in: fixture.list, source: fixture.source)
        #expect(try await fixture.cached().isEmpty)
        #expect(try await fixture.queue.allPendingWrites() == waiting)

        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == waiting.count)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.cached().isEmpty)
        #expect(await fixture.dav.resources.isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)

        guard !isSent else { return }
        // An earlier version left the changed occurrence of an unsent series behind.
        try await fixture.store.saveEvents([changed], for: fixture.source.id, collectionID: fixture.list.id)
        try await fixture.events.deleteOccurrence(
            originalStart: Self.start + Self.day, master: changed, in: fixture.list, source: fixture.source
        )
        #expect(try await fixture.cached().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("an occurrence can change offline when the series was saved without its object", arguments: [Change.edit, .delete])
    func missingObject(change: Change) async throws {
        let fixture = try await Fixture(.calDAV)
        var series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        // Another program added this, and Brev 0.3.0 kept no copy of the object.
        let body = try #require(await fixture.dav.resources[series.providerItemKey]?.body)
            .replacingOccurrences(of: "SUMMARY:", with: "X-ROOM:Library\r\nSUMMARY:")
        series.providerVersion = await fixture.dav.store(body, at: series.providerItemKey)
        series.rawPayload = nil
        try await fixture.store.saveEvents([series], for: fixture.source.id, collectionID: fixture.list.id)

        await fixture.goOffline(true)
        try await fixture.apply(change, number: 0)
        try await fixture.apply(.rename, number: 1)
        #expect(try await fixture.shown().count == (change == .delete ? 3 : 4))
        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(await fixture.storedLines().contains("X-ROOM:Library"))
        #expect(await fixture.storedLines().contains("SUMMARY:Title 1"))
        #expect(try await fixture.serverDeleted() == (change == .delete ? [Self.start + Self.day] : []))
        #expect(try await fixture.serverEdited() == (change == .edit ? [Self.start + Self.day] : []))
    }

    @Test("a queue from an earlier version still finds the occurrence in a moved series")
    func earlierQueue() async throws {
        let fixture = try await Fixture(.calDAV)
        var moved = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        // Earlier versions kept the object from before the move with the moved series.
        moved.start = Self.start + 3600
        moved.end = Self.start + 5400
        try await fixture.store.saveEvents([moved], for: fixture.source.id, collectionID: fixture.list.id)
        try await fixture.enqueue(.updateEvent(event: moved, collection: fixture.list))
        try await fixture.enqueue(.deleteEventOccurrence(
            originalStart: Self.start + Self.day + 3600, master: moved, collection: fixture.list
        ))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 2)
        #expect(try await fixture.serverDeleted() == [Self.start + Self.day + 3600])
        #expect(try await fixture.shown() == ["Standup", "Standup", "Standup"])
    }

    @Test("a waiting change to a series without a zone does not hit another occurrence after travel")
    func travel() async throws {
        let fixture = try await Fixture(.calDAV)
        let body = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:standup@example.com", "DTSTAMP:20261001T000000Z",
            "DTSTART:20261020T124000", "DURATION:PT5M", "RRULE:FREQ=HOURLY;COUNT=9", "END:VEVENT", "END:VCALENDAR", "",
        ].joined(separator: "\r\n")
        _ = await fixture.dav.store(body, at: fixture.href)
        try await fixture.sync()
        // It was one hour later where the user made the change.
        var series = try #require(await fixture.cached().first)
        series.start = series.start?.addingTimeInterval(-3600)
        let originalStart = try #require(series.start) + 4 * 3600
        try await fixture.enqueue(.deleteEventOccurrence(originalStart: originalStart, master: series, collection: fixture.list))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(await fixture.dav.resources[fixture.href]?.body == body)
    }

    @Test("Retry works for an invitation to a single date", arguments: [Change.edit, .delete], [false, true])
    func retriedInvitation(change: Change, twoDates: Bool) async throws {
        let fixture = try await Fixture(.calDAV)
        try await fixture.invite(to: twoDates ? [1, 2] : [1])
        await fixture.goOffline(true)
        try await fixture.apply(change, number: 0)
        await fixture.goOffline(false)
        // The organizer changes the place meanwhile.
        await fixture.changeElsewhere(to: "Bergen")
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)

        try await fixture.sync()
        let conflict = try #require(await fixture.queue.allConflicts().first)
        _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        let left = await fixture.dav.resources[fixture.href].map { ICSParser.parseEvents(from: $0.body) } ?? []
        #expect(left.map(\.summary) == (change == .edit ? ["Title 0"] : []) + (twoDates ? ["Standup"] : []))
        #expect(left.allSatisfy { $0.location == "Bergen" })
    }

    // MARK: - After a refused change

    /// What the user does about a refused change.
    enum Decision: CaseIterable {
        case retry, discard
    }

    /// A series that another device changed while a change to it waited here. The change was refused, and a sync
    /// has shown the newest version of the series since.
    private func refused(_ change: Change, provider: PIMSourceProvider) async throws -> Fixture {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.sync()
        await fixture.goOffline(true)
        try await fixture.apply(change, number: 0)
        await fixture.goOffline(false)
        await fixture.changeElsewhere(to: "Bergen")
        // Brev asks Google which version an occurrence has, so another device has to change it just after that.
        if provider == .google, change == .edit || change == .delete {
            await fixture.refuse(after: 1, ServerRefusal(status: 412))
        }
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        try await fixture.sync()
        #expect(try await fixture.cached().contains { $0.location == "Bergen" })
        return fixture
    }

    @Test("a deleted event goes away on the server although an earlier change to it was refused", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], Change.allCases)
    func deletedAfterRefusal(provider: PIMSourceProvider, first: Change) async throws {
        for isOffline in [false, true] {
            let fixture = try await refused(first, provider: provider)
            await fixture.goOffline(isOffline)
            try await fixture.apply(.remove, number: 1)
            #expect(try await fixture.cached().allSatisfy { $0.status == .cancelled })
            // Until the server has the delete, nothing is given up.
            #expect(try await fixture.queue.allConflicts().count == (isOffline ? 1 : 0))
            await fixture.goOffline(false)
            _ = await fixture.events.replayPendingWrites(for: fixture.source.id)

            #expect(await !fixture.isOnServer(), "offline: \(isOffline)")
            #expect(try await fixture.queue.allConflicts().isEmpty)
            #expect(try await fixture.queue.allPendingWrites().isEmpty)
        }
    }

    @Test("a delete after a refused change keeps what another device changed since", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [Decision.retry, .discard])
    func deleteOfOlderVersion(provider: PIMSourceProvider, decision: Decision) async throws {
        let fixture = try await refused(.rename, provider: provider)
        await fixture.changeElsewhere(to: "Tromsø")
        // The calendar still shows Bergen.
        await #expect(throws: PIMEventWriteService.WriteError.conflict) {
            try await fixture.apply(.remove, number: 1)
        }
        #expect(try await fixture.queue.allConflicts().count == 1)
        #expect(try await !fixture.cached().isEmpty)
        await fixture.goOffline(true)
        try await fixture.apply(.remove, number: 1)
        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(await fixture.isOnServer())
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().count == 2)

        // The sync brings the event back, and the user decides about the delete.
        try await fixture.sync()
        #expect(try await fixture.cached().contains { $0.location == "Tromsø" })
        let delete = try #require(await fixture.queue.allConflicts().first {
            if case .deleteEvent = $0.operation.payload { true } else { false }
        })
        try await fixture.decide(decision, about: delete)
        #expect(await fixture.isOnServer() == (decision == .discard))
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        // The refused title is still there to decide about, unless its event is gone.
        #expect(try await fixture.queue.allConflicts().count == (decision == .discard ? 1 : 0))
    }

    @Test("no change waits forever behind one that was refused", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], Decision.allCases)
    func nothingWaitsForever(provider: PIMSourceProvider, decision: Decision) async throws {
        var isOffline = decision == .retry
        for (row, first) in Change.allCases.enumerated() {
            for (column, second) in Change.allCases.enumerated() {
                // Every pair, and every pair with one of these after it.
                let last = [Change.rename, .edit, .delete, .remove][(row + column) % 4]
                for third in [nil, last] {
                    // The later changes go to the queue in one half of the runs, and to the server in the other.
                    isOffline.toggle()
                    try await decided(
                        decision, provider: provider, first: first, later: [second, third].compactMap { $0 },
                        isOffline: isOffline
                    )
                }
            }
        }
    }

    private func decided(
        _ decision: Decision, provider: PIMSourceProvider, first: Change, later: [Change], isOffline: Bool
    ) async throws {
        let name: Comment = "\(first), \(later), offline: \(isOffline)"
        let fixture = try await refused(first, provider: provider)
        await fixture.goOffline(isOffline)
        for (index, change) in later.enumerated() {
            try await fixture.apply(change, number: index + 1)
        }
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        if later.contains(.remove) {
            // This needs no decision.
            #expect(await !fixture.isOnServer(), name)
            #expect(try await fixture.queue.allConflicts().isEmpty, name)
        }
        try await fixture.sync()
        for _ in later {
            guard let conflict = try await fixture.queue.allConflicts().first else { break }
            try await fixture.decide(decision, about: conflict)
            try await fixture.sync()
        }
        #expect(try await fixture.queue.allPendingWrites().isEmpty, name)

        // A date is only missing on the server after one of these.
        let isMoved = !Set([.moveHour, .moveDay, .endEarly, .repeatOff]).isDisjoint(with: [first] + later)
        let refused = try await fixture.queue.allConflicts()
        #expect(refused.isEmpty || (decision == .retry && (isMoved || first == .remove)), name)
        if !isMoved {
            // The user cannot change a date that the calendar has hidden. Google does not name it in the sync.
            let left = Self.titles(
                after: decision == .retry ? first : nil, later, provider: provider,
                hidesDate: provider == .google && first == .delete
            )
            #expect(try await fixture.serverTitles() == left, name)
        }
        for conflict in refused {
            try await fixture.decide(.discard, about: conflict)
        }
        try await fixture.sync()
        #expect(try await fixture.queue.allConflicts().isEmpty, name)
        #expect(try await fixture.queue.allPendingWrites().isEmpty, name)
        #expect(try await fixture.shownContent() == fixture.serverContent(), name)
        #expect(try await fixture.serverPlaces().allSatisfy { $0 == "Bergen" }, name)
    }

    /// The titles of the dates that are left when every change reached the server.
    private static func titles(
        after first: Change?, _ later: [Change], provider: PIMSourceProvider, hidesDate: Bool
    ) -> [String] {
        var changes = first.map { [(0, $0)] } ?? []
        var isShown = !hidesDate
        for (index, change) in later.enumerated() where isShown || ![.edit, .delete].contains(change) {
            changes.append((index + 1, change))
            if change == .delete { isShown = false }
        }
        var series = "Standup"
        var date: String?
        var isDeleted = false
        for (number, change) in changes {
            switch change {
            case .rename:
                series = "Title \(number)"
                // Google gives a new title to a changed date too.
                if provider == .google { date = nil }
            case .edit: (date, isDeleted) = ("Title \(number)", false)
            case .delete: (date, isDeleted) = (nil, true)
            case .remove: return []
            default: break
            }
        }
        return [series] + (isDeleted ? [] : [date ?? series]) + [series, series]
    }

    @Test("a guest of single dates can delete one after a refused change to it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [Change.edit, .delete])
    func deletedInvitation(provider: PIMSourceProvider, first: Change) async throws {
        for (days, isOffline) in [([1], false), ([1], true), ([1, 2], false), ([1, 2], true)] {
            let fixture = try await Fixture(provider)
            try await fixture.invite(to: days)
            await fixture.goOffline(true)
            try await fixture.apply(first, number: 0)
            await fixture.goOffline(false)
            await fixture.changeElsewhere(to: "Bergen")
            #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
            try await fixture.sync()
            #expect(try await fixture.shown().count == days.count)

            await fixture.goOffline(isOffline)
            try await fixture.apply(.delete, number: 1)
            await fixture.goOffline(false)
            _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
            #expect(try await fixture.queue.allConflicts().isEmpty, "\(days), offline: \(isOffline)")
            #expect(try await fixture.queue.allPendingWrites().isEmpty, "\(days), offline: \(isOffline)")
            #expect(try await fixture.serverTitles() == Array(repeating: "Standup", count: days.count - 1))
            #expect(try await fixture.shown().count == days.count - 1)
        }
    }

    @Test("Retry finds the version that the user saw when the event is gone from the calendar", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func retriedWithoutRows(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        try await fixture.invite(to: [1, 2])
        await fixture.goOffline(true)
        try await fixture.apply(.edit, number: 0)
        await fixture.goOffline(false)
        await fixture.changeElsewhere(to: "Bergen")
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        try await fixture.sync()
        // The first delete is of another date than the refused change, so both wait for the user.
        for day in [2, 1] {
            let start = Self.start + TimeInterval(day) * Self.day
            let date = try #require(await fixture.cached().first { $0.recurrenceID == start })
            try await fixture.events.deleteOccurrence(
                originalStart: start, master: date, in: fixture.list, source: fixture.source
            )
        }
        #expect(try await fixture.shown().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().count == 2)
        // Nothing has changed on the server, so a sync does not bring the dates back.
        try await fixture.sync()
        #expect(try await fixture.shown().isEmpty)

        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.serverTitles().isEmpty)
    }

    @Test("a refused delete stays in line with the changes from before it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func refusedDelete(provider: PIMSourceProvider) async throws {
        let fixture = try await refused(.rename, provider: provider)
        try await fixture.apply(.rename, number: 1)
        await fixture.goOffline(true)
        try await fixture.apply(.remove, number: 2)
        await fixture.goOffline(false)
        let sent = await fixture.writes()
        await fixture.refuseNext(
            provider == .google ? .google(403, reason: "forbidden") : .dav(403, condition: "need-privileges")
        )
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 2)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().count == 3)
        await #expect(throws: PIMEventWriteService.WriteError.eventGone) {
            try await fixture.events.update(fixture.series(), in: fixture.list, source: fixture.source)
        }

        // The calendar does not show the event, and a sync does not bring it back.
        try await fixture.sync()
        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().last))
        #expect(await fixture.writes() == sent + 3)
        #expect(await !fixture.isOnServer())
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
    }

    @Test("a later change waits when Retry meets a version that is newer still", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func refusedTwice(provider: PIMSourceProvider) async throws {
        let fixture = try await refused(.rename, provider: provider)
        await fixture.changeElsewhere(to: "Tromsø")
        try await fixture.apply(.rename, number: 1)
        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
        #expect(try await fixture.queue.allConflicts().map(\.reason) == [.preconditionFailed])
        #expect(try await fixture.queue.allPendingWrites().count == 1)

        // After a sync Retry works, and the title that the user chose last is the one that stays.
        try await fixture.sync()
        try await fixture.apply(.edit, number: 2)
        #expect(try await fixture.queue.allPendingWrites().count == 2)
        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.serverTitles() == ["Title 1", "Title 2", "Title 1", "Title 1"])
    }

    @Test("a change that the server never accepts does not stop a later one", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [Change.rename, .edit])
    func rejectedForGood(provider: PIMSourceProvider, first: Change) async throws {
        for later in [Change.remove, .rename] {
            let fixture = try await Fixture(provider)
            _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
            await fixture.google.reject("Title 0")
            await fixture.dav.reject("Title 0")
            await fixture.goOffline(true)
            try await fixture.apply(first, number: 0)
            await fixture.goOffline(false)
            #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
            try await fixture.apply(later, number: 1)
            if later == .rename {
                #expect(try await fixture.queue.allPendingWrites().count == 1)
                // The server refuses the Retry too, so the later title goes without it.
                try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
                #expect(try await fixture.serverTitles() == Array(repeating: "Title 1", count: 4))
                #expect(try await fixture.queue.allPendingWrites().isEmpty)
                try await fixture.apply(later, number: 2)
                #expect(try await fixture.serverTitles() == Array(repeating: "Title 2", count: 4))
                try await fixture.decide(.discard, about: #require(await fixture.queue.allConflicts().first))
                #expect(try await fixture.serverTitles() == Array(repeating: "Title 2", count: 4))
            }
            #expect(await fixture.isOnServer() == (later == .rename))
            #expect(try await fixture.queue.allConflicts().isEmpty)
            #expect(try await fixture.queue.allPendingWrites().isEmpty)
        }
    }

    @Test("a change that meets a server problem again after Retry stays in front of the later ones", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [
        [Change.rename, .rename], [.rename, .moveHour], [.moveHour, .rename], [.edit, .moveHour],
    ])
    func failingServer(provider: PIMSourceProvider, changes: [Change]) async throws {
        let online = try await Fixture(provider)
        _ = try await online.events.create(online.series(), in: online.list, source: online.source)
        for (index, change) in changes.enumerated() {
            try await online.apply(change, number: index)
        }

        // The user chooses Retry too early. After ten more tries, the change is listed again.
        for failures in [1, 11] {
            let fixture = try await Fixture(provider)
            _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
            let sent = await fixture.writes()
            await fixture.goOffline(true)
            try await fixture.apply(changes[0], number: 0)
            // Every try counts, also without a connection.
            for _ in 0 ..< 10 {
                _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
            }
            try await fixture.apply(changes[1], number: 1)
            await fixture.goOffline(false)
            await fixture.refuseNext(ServerRefusal(status: 503))
            #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
            let conflict = try #require(await fixture.queue.allConflicts().first)
            _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
            for _ in 0 ..< failures {
                await fixture.refuseNext(ServerRefusal(status: 503))
                _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
            }
            #expect(await fixture.writes() == sent, "\(failures)")
            #expect(try await fixture.queue.allConflicts().count == (failures > 10 ? 1 : 0))

            try await fixture.sync()
            if let conflict = try await fixture.queue.allConflicts().first {
                try await fixture.decide(.retry, about: conflict)
            } else {
                _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
            }
            #expect(try await fixture.queue.allConflicts().isEmpty, "\(failures)")
            #expect(try await fixture.queue.allPendingWrites().isEmpty, "\(failures)")
            #expect(try await fixture.serverContent() == online.serverContent(), "\(failures)")
            try await fixture.sync()
            #expect(try await fixture.shownContent() == online.serverContent(), "\(failures)")
        }
    }

    @Test("changes to an event that the server never accepts stay with it", arguments: [
        PIMSourceProvider.google, .calDAV,
    ])
    func rejectedCreate(provider: PIMSourceProvider) async throws {
        let fixture = try await Fixture(provider)
        await fixture.google.reject("Standup")
        await fixture.dav.reject("Standup")
        await fixture.goOffline(true)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
        try await fixture.apply(.rename, number: 1)
        #expect(try await fixture.shown() == Array(repeating: "Title 1", count: 4))
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        try await fixture.decide(.discard, about: #require(await fixture.queue.allConflicts().first))
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.shown().isEmpty)
    }

    @Test("a delete that got through is done although its answer was lost", arguments: [false, true])
    func lostAnswerToDelete(isInvitation: Bool) async throws {
        let fixture = try await isInvitation ? Fixture(.calDAV) : refused(.rename, provider: .calDAV)
        if isInvitation { try await fixture.invite(to: [1]) }
        await fixture.dav.dropNextResponse()
        try await fixture.apply(isInvitation ? .delete : .remove, number: 1)
        #expect(await !fixture.isOnServer())
        #expect(try await fixture.queue.allPendingWrites().count == 1)
        // Many servers refuse an If-Match for something that is not there.
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(try await fixture.queue.allConflicts().isEmpty)
    }

    @Test("changes to an event that another device deleted do not wait forever", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], Change.allCases)
    func deletedElsewhere(provider: PIMSourceProvider, first: Change) async throws {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.sync()
        await fixture.goOffline(true)
        try await fixture.apply(first, number: 0)
        await fixture.goOffline(false)
        await fixture.google.remove("g1")
        await fixture.dav.remove(fixture.href)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        try await fixture.sync()
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        if first == .remove { #expect(try await fixture.queue.allConflicts().isEmpty) }
        if let conflict = try await fixture.queue.allConflicts().first {
            try await fixture.decide(.retry, about: conflict)
            // There is nothing to delete, and for the rest a sync does not help.
            #expect(try await fixture.queue.allConflicts().map(\.message) == (
                first == .delete ? [] : [PIMEventWriteService.WriteError.eventGone.localizedDescription]
            ))
        }
        for conflict in try await fixture.queue.allConflicts() {
            try await fixture.decide(.discard, about: conflict)
        }
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.shown().isEmpty)
    }

    @Test("all changes reach a server that does not tell the version it saved", arguments: [
        Change.edit, .delete, .rename, .moveHour,
    ], [[], [3], [2, 3]])
    func missingETag(first: Change, refused: [Int]) async throws {
        // The calendar does not show a deleted date, so the user cannot change it.
        let later: [Change] = first == .delete ? [.rename, .moveHour, .remove] : [.edit, .delete, .rename, .moveHour, .remove]
        for second in later {
            let fixture = try await Fixture(.calDAV)
            _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
            try await fixture.sync()
            let online = try await Fixture(.calDAV)
            _ = try await online.events.create(online.series(), in: online.list, source: online.source)
            await fixture.dav.alterObjects()
            await fixture.goOffline(true)
            for (index, change) in [first, second].enumerated() {
                try await fixture.apply(change, number: index)
                try await online.apply(change, number: index)
            }
            await fixture.goOffline(false)
            if !refused.isEmpty {
                // The first change is read, saved and read again for its version. The server is busy after that, or
                // already for the version.
                for index in refused {
                    await fixture.refuse(after: index, ServerRefusal(status: 503))
                }
                #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).deferredCount == 1)
            }
            _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
            #expect(try await fixture.queue.allConflicts().isEmpty, "\(first), \(second)")
            #expect(try await fixture.queue.allPendingWrites().isEmpty, "\(first), \(second)")
            #expect(await fixture.storedLines().filter { $0 != "X-SAVED-BY:the server" } == online.storedLines())
            #expect(await fixture.storedLines().contains("X-SAVED-BY:the server") == (second != .remove))
        }
    }

    @Test("a change from another device is kept on a server that does not tell the version it saved", arguments: [
        Change.rename, .edit, .delete, .moveHour, .remove,
    ], [false, true])
    func changedElsewhereWithoutETag(later: Change, isSynced: Bool) async throws {
        let fixture = try await Fixture(.calDAV)
        await fixture.dav.alterObjects()
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.goOffline(true)
        try await fixture.apply(.rename, number: 0)
        try await fixture.apply(later, number: 1)
        await fixture.goOffline(false)
        await fixture.refuse(after: 3, ServerRefusal(status: 503))
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        await fixture.changeElsewhere(to: "Bergen")
        if isSynced { try await fixture.sync() }

        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(try await fixture.serverPlaces() == ["Bergen"])
        #expect(try await fixture.serverTitles() == Array(repeating: "Title 0", count: 4))

        try await fixture.sync()
        try await fixture.decide(.retry, about: #require(await fixture.queue.allConflicts().first))
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverPlaces() == (later == .remove ? [] : ["Bergen"]))
    }

    @Test("the calendar holds what a server stored that does not tell the version", arguments: [Change.rename, .edit, .delete])
    func storedWithoutETag(change: Change) async throws {
        let fixture = try await Fixture(.calDAV)
        await fixture.dav.alterObjects()
        func expectStoredCopy() async throws {
            let object = try #require(await fixture.dav.resources[fixture.href])
            #expect(object.body.contains("X-SAVED-BY"))
            #expect(try await fixture.cached().allSatisfy { $0.providerVersion == object.etag && $0.rawPayload == object.body })
        }
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await expectStoredCopy()
        try await fixture.apply(change, number: 0)
        try await expectStoredCopy()

        // Without the version, this would replace what the other device saved.
        await fixture.changeElsewhere(to: "Bergen")
        await #expect(throws: PIMEventWriteService.WriteError.conflict) { try await fixture.apply(.rename, number: 1) }
        try await fixture.sync()
        try await fixture.apply(.rename, number: 2)
        #expect(await fixture.dav.bodies.last?.contains("X-SAVED-BY") == true)
        #expect(try await fixture.serverPlaces() == ["Bergen"])
    }

    @Test("the version stays unknown when the object read after a save cannot be used", arguments: [
        #"W/"v9""#, #""v9""#,
    ])
    func unusableObject(etag: String) async throws {
        let fixture = try await Fixture(.calDAV)
        let series = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        await fixture.dav.alterObjects()
        // A weak ETag cannot be sent back, and an object without the event is not what Brev saved.
        let isWeak = etag.hasPrefix("W/")
        await fixture.dav.answerNextRead(
            with: isWeak ? series.rawPayload ?? "" : "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n", etag: etag
        )
        try await fixture.apply(.rename, number: 0)
        #expect(try await fixture.cached().map(\.providerVersion) == [nil])
        #expect(try await fixture.shown() == Array(repeating: "Title 0", count: 4))
    }

    @Test("a version that the server left out is never replaced by an older one", arguments: [
        [Change.rename, .rename, .rename], [.edit, .edit, .edit], [.rename, .edit, .rename], [.edit, .rename, .edit],
    ])
    func sometimesMissingETag(changes: [Change]) async throws {
        let fixture = try await Fixture(.calDAV)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.sync()
        // The server only alters the object of the second change.
        await fixture.dav.alterObjects(holding: "Title 1")
        await fixture.goOffline(true)
        for (index, change) in changes.enumerated() {
            try await fixture.apply(change, number: index)
        }
        await fixture.goOffline(false)
        #expect(await fixture.events.replayPendingWrites(for: fixture.source.id).succeededCount == 3)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(try await fixture.serverTitles().contains("Title 2"))
    }

    @Test("a series with a new time shows all its dates, also with changes from before", arguments: [
        PIMSourceProvider.google, .calDAV,
    ], [false, true])
    func newTimeAfterChanges(provider: PIMSourceProvider, offline: Bool) async throws {
        let fixture = try await Fixture(provider)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.apply(.edit, number: 0)
        await fixture.goOffline(offline)
        try await fixture.apply(.moveHour, number: 1)
        // CalDAV objects are rewritten so that the change follows its date. Google drops the change, and Brev shows
        // that once Google has the new time.
        let titles = ["Standup", provider == .google ? "Standup" : "Title 0", "Standup", "Standup"]
        if provider == .calDAV || !offline { #expect(try await fixture.shown() == titles) }
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        try await fixture.sync()
        #expect(try await fixture.shown() == titles)
        #expect(try await fixture.serverTitles() == titles)
    }

    @Test("an edit of a Google date that another device deleted brings it back", arguments: [false, true])
    func editOfDeletedDate(offline: Bool) async throws {
        let fixture = try await Fixture(.google)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.apply(.edit, number: 0)
        var occurrence = try #require(await fixture.cached().first { $0.recurrenceID != nil })
        let series = try #require(await fixture.cached().first { $0.recurrenceID == nil })
        await fixture.google.remove(occurrence.providerItemKey)
        try await fixture.sync()
        #expect(try await fixture.shown().count == 3)
        await fixture.goOffline(offline)
        occurrence.summary = "Title 1"
        _ = try await fixture.events.updateOccurrence(
            occurrence, originalStart: #require(occurrence.recurrenceID), master: series, in: fixture.list,
            source: fixture.source
        )
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        #expect(try await fixture.shown() == ["Standup", "Title 1", "Standup", "Standup"])
        #expect(try await fixture.serverTitles() == ["Standup", "Title 1", "Standup", "Standup"])
    }

    /// How a change gets to the server.
    enum Route: CaseIterable {
        case online, offline, retry
    }

    @Test("an edit brings a Google date back that was deleted elsewhere since the last sync", arguments: Route.allCases)
    func editOfDateDeletedSinceSync(route: Route) async throws {
        let fixture = try await Fixture(.google)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        // Brev knows the version of a changed date, and Google refuses the next edit of it.
        if route == .retry { try await fixture.apply(.edit, number: 0) }
        try await fixture.sync()
        await fixture.google.remove("g1_" + PIMEventICSWriter.utcStamp(Self.start + Self.day))
        await fixture.goOffline(route != .online)
        try await fixture.apply(.edit, number: 1)
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        let conflicts = try await fixture.queue.allConflicts()
        #expect(conflicts.count == (route == .retry ? 1 : 0))
        for conflict in conflicts {
            try await fixture.decide(.retry, about: conflict)
        }
        #expect(try await fixture.queue.allConflicts().isEmpty)
        try await fixture.sync()
        #expect(try await fixture.shown() == ["Standup", "Title 1", "Standup", "Standup"])
        #expect(try await fixture.serverTitles() == ["Standup", "Title 1", "Standup", "Standup"])
    }

    @Test("an edit of a changed Google date does not bring it back when its series was deleted elsewhere")
    func editOfDateInDeletedSeries() async throws {
        let fixture = try await Fixture(.google)
        _ = try await fixture.events.create(fixture.series(), in: fixture.list, source: fixture.source)
        try await fixture.apply(.edit, number: 0)
        await fixture.google.remove("g1")
        await fixture.goOffline(true)
        try await fixture.apply(.edit, number: 1)
        await fixture.goOffline(false)
        _ = await fixture.events.replayPendingWrites(for: fixture.source.id)
        let refused = try await fixture.queue.allConflicts()
        #expect(refused.count == 1)
        for conflict in refused {
            try await fixture.decide(.retry, about: conflict)
        }
        #expect(try await fixture.queue.allConflicts().map(\.message) == [
            PIMEventWriteService.WriteError.eventGone.localizedDescription,
        ])
        #expect(try await fixture.serverTitles().isEmpty)
    }

    // MARK: - Fixture

    /// The part of the Google Calendar API that a series needs. An event ID it does not know gets a 404.
    private actor GoogleServer: PIMDAVTransport {
        /// Events and changed occurrences by ID, as a sync reads them. Google marks a deleted one as cancelled.
        private var items: [String: [String: Any]] = [:]
        private(set) var writes = 0
        private var revisions: [String: Int] = [:]
        private var revision = 0
        private var offline = false
        private var refusals: [Int: ServerRefusal] = [:]
        private var rejectedText: String?

        func goOffline(_ value: Bool) { offline = value }
        func refuse(after requests: Int, _ refusal: ServerRefusal) { refusals[requests] = refusal }
        /// Never accepts a change that holds `text`.
        func reject(_ text: String) { rejectedText = text }

        /// The occurrences that were changed.
        var edited: Set<String> {
            Set(items.filter { $1["recurringEventId"] != nil && !isCancelled($0) }.keys)
        }

        /// What was deleted. The changed occurrences of a deleted series are not named.
        var cancelled: Set<String> {
            Set(items.filter { isCancelled($0) && !(($1["recurringEventId"] as? String).map(isCancelled) ?? false) }.keys)
        }

        private func isCancelled(_ id: String) -> Bool { items[id]?["status"] as? String == "cancelled" }

        private func save(_ item: [String: Any], as id: String) {
            revision += 1
            revisions[id] = revision
            items[id] = item.merging(["id": id, "etag": "\"r\(revision)\""]) { $1 }
        }

        /// Changes everything the way another device would.
        func changeAll(_ fields: [String: String]) {
            for (id, item) in items where !isCancelled(id) {
                save(item.merging(fields) { $1 }, as: id)
            }
        }

        /// The guest of a single date gets it without its series.
        func invite(to occurrence: PIMEvent) {
            let times = [occurrence.recurrenceID, occurrence.start, occurrence.end].map { date in
                ["dateTime": ISO8601DateFormatter().string(from: date ?? .distantPast), "timeZone": "Europe/Oslo"]
            }
            save([
                "iCalUID": occurrence.uid ?? "", "summary": occurrence.summary ?? "", "status": "confirmed",
                "recurringEventId": occurrence.seriesMasterItemKey ?? "",
                "originalStartTime": times[0], "start": times[1], "end": times[2],
            ], as: occurrence.providerItemKey)
        }

        func remove(_ id: String) {
            items[id] = items[id] ?? occurrence(id)
            for (key, item) in items where key == id || item["recurringEventId"] as? String == id {
                save(["status": "cancelled"].merging(item.filter {
                    ["recurringEventId", "originalStartTime", "iCalUID"].contains($0.key)
                }) { $1 }, as: key)
            }
        }

        /// What Google does with the changed and deleted dates of a series when the whole series changes. A new time
        /// drops them all, so a deleted date comes back. Any other field reaches the changed dates too.
        private func passOn(_ body: [String: Any], of id: String, before old: [String: Any]) {
            func time(_ event: [String: Any]) -> NSDictionary? { event["start"] as? NSDictionary }
            let hasNewTime = time(body) != nil && time(body) != time(old)
            let fields = body.filter { !["start", "end", "recurrence"].contains($0.key) }
            for (key, item) in items where item["recurringEventId"] as? String == id {
                if hasNewTime {
                    save(["status": "cancelled"], as: key)
                } else if !isCancelled(key), !fields.isEmpty {
                    save(item.merging(fields) { $1 }, as: key)
                }
            }
        }

        /// An occurrence as its series gives it. An instance ID is the ID of the series and the start, in UTC.
        private func occurrence(_ id: String) -> [String: Any]? {
            func date(_ time: Any?) -> Date? {
                ((time as? [String: Any])?["dateTime"] as? String).flatMap(ISO8601DateFormatter().date(from:))
            }
            let parts = id.components(separatedBy: "_")
            guard parts.count == 2, let series = items[parts[0]], !isCancelled(parts[0]),
                  let start = date(series["start"]), let end = date(series["end"]),
                  let original = PIMEventICSWriter.parseICSDate(parts[1], isAllDay: false, tzid: nil, tzOffsets: [:]),
                  let rule = (series["recurrence"] as? [String])?.first(where: { $0.hasPrefix("RRULE:") })
            else { return nil }
            let day = original.timeIntervalSince(start) / PIMWaitingSeriesTests.day
            func limit(_ name: String) -> String? {
                rule.components(separatedBy: "\(name)=").dropFirst().first?.components(separatedBy: ";")[0]
            }
            guard day >= 0, day == day.rounded(), limit("COUNT").flatMap(Double.init).map({ day < $0 }) ?? true,
                  limit("UNTIL").map({ parts[1] <= $0 }) ?? true else { return nil }
            func time(_ date: Date) -> [String: String] {
                ["dateTime": ISO8601DateFormatter().string(from: date), "timeZone": "Europe/Oslo"]
            }
            return series.filter { $0.key != "recurrence" }.merging([
                "id": id, "etag": "\"i\(revisions[parts[0]] ?? 0)\"", "recurringEventId": parts[0],
                "originalStartTime": time(original), "start": time(original),
                "end": time(original + end.timeIntervalSince(start)),
            ]) { $1 }
        }

        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            let refusal = refusals[0]
            refusals = refusals.reduce(into: [:]) { if $1.key > 0 { $0[$1.key - 1] = $1.value } }
            if let refusal { return refusal.answer(to: request) }

            let url = request.url!
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            func answer(_ status: Int, _ object: [String: Any] = [:]) throws -> (Data, HTTPURLResponse) {
                try (JSONSerialization.data(withJSONObject: object), HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil
                )!)
            }
            if let rejectedText, body.values.contains(where: { $0 as? String == rejectedText }) {
                return ServerRefusal.google(400, reason: "invalid").answer(to: request)
            }
            let id = url.lastPathComponent
            if id == "events" {
                guard request.httpMethod == "POST" else { return try answer(200, listing(url)) }
                let new = "g\(items.values.filter { $0["recurringEventId"] == nil }.count + 1)"
                save(body, as: new)
                writes += 1
                return try answer(200, items[new] ?? [:])
            }
            guard let item = items[id] ?? occurrence(id) else { return try answer(404) }
            // What is gone is gone, whatever the precondition says (RFC 9110 §13.2.1).
            if request.httpMethod == "DELETE", isCancelled(id) { return try answer(410) }
            if let match = request.value(forHTTPHeaderField: "If-Match"), match != item["etag"] as? String {
                return try answer(412)
            }
            switch request.httpMethod {
            case "PATCH":
                save(item.merging(body) { $1 }, as: id)
                passOn(body, of: id, before: item)
                writes += 1
                return try answer(200, items[id] ?? [:])
            case "DELETE":
                remove(id)
                writes += 1
                return try answer(204)
            default:
                return try answer(200, item)
            }
        }

        /// The events of a sync, or those with one UID. A sync token leaves out what has not changed after it.
        private func listing(_ url: URL) -> [String: Any] {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            let token = value("syncToken").flatMap { Int($0) }
            let found = items.filter { id, item in
                (revisions[id] ?? 0) > token ?? 0
                    && (token != nil || value("showDeleted") == "true" || !isCancelled(id))
                    && value("iCalUID").map { item["iCalUID"] as? String == $0 } ?? true
            }
            return ["items": found.keys.sorted().compactMap { items[$0] }, "nextSyncToken": "\(revision)"]
        }
    }

    private struct Fixture {
        let dav = DAVMemoryServer()
        let google = GoogleServer()
        let queue = PIMOfflineWriteQueue.inMemory()
        let source: PIMSource
        let list: PIMCollection
        let store: JSONPIMEventStore
        let events: PIMEventWriteService
        let syncing: PIMEventSyncService
        /// Another device with the same calendar. It has made no changes and shows what the server has.
        let otherDevice: (store: JSONPIMEventStore, syncing: PIMEventSyncService)

        init(_ provider: PIMSourceProvider) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            source = PIMSource(
                id: "calendar", kind: .calendar, provider: provider, linkedAccountID: "account",
                displayName: "Calendar", credentialAccount: "calendar",
                enabledCapabilities: [.read, .write], status: .ready
            )
            let key = provider == .calDAV ? "https://dav.example.com/calendars/home/" : "primary"
            list = PIMCollection(
                id: PIMCollection.makeID(sourceID: "calendar", providerKey: key),
                sourceID: "calendar", kind: .calendar, displayName: "Home", supportsSyncToken: true, providerKey: key
            )
            store = JSONPIMEventStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let collections = JSONPIMCollectionStore(localDataStore: localData)
            try await collections.saveCollections([list], for: source.id)
            let coordinator = PIMSourceCoordinator(
                store: sources, credentials: SyntheticDAVCredentials(), localData: localData
            )
            let (dav, google) = (dav, google)
            func syncService(_ data: FilePIMSourceLocalDataStore, _ store: JSONPIMEventStore) -> PIMEventSyncService {
                PIMEventSyncService(
                    coordinator: coordinator, collectionStore: collections, eventStore: store,
                    cursorStore: JSONPIMSyncCursorStore(localDataStore: data), credentials: SyntheticDAVCredentials(),
                    googleSync: GoogleCalendarEventSync(transport: google), davSync: PIMDAVEventSync(transport: dav),
                    googleAccessToken: { _ in "synthetic" }
                )
            }
            syncing = syncService(localData, store)
            let otherData = FilePIMSourceLocalDataStore(rootURL: root.appendingPathComponent("other"))
            let otherStore = JSONPIMEventStore(localDataStore: otherData)
            otherDevice = (otherStore, syncService(otherData, otherStore))
            events = PIMEventWriteService(
                coordinator: coordinator,
                collectionStore: collections,
                eventStore: store,
                credentials: SyntheticDAVCredentials(),
                googleWriter: GoogleCalendarEventWriter(transport: { try await google.send($0) }),
                davWriter: PIMDAVEventWriter(transport: { try await dav.send($0) }),
                offlineQueue: queue,
                googleAccessToken: { _ in "synthetic" }
            )
        }

        func series() -> PIMEvent {
            PIMEvent(
                id: "draft", sourceID: source.id, collectionID: list.id, providerItemKey: "draft",
                uid: "standup@example.com", summary: "Standup",
                start: PIMWaitingSeriesTests.start, end: PIMWaitingSeriesTests.start + 1800,
                timeZoneIdentifier: "Europe/Oslo", recurrenceRule: .init(frequency: .daily, count: 4)
            )
        }

        /// Renames one occurrence, the way the event editor saves it.
        func editOccurrence(of series: PIMEvent, day: Int) async throws {
            let originalStart = PIMWaitingSeriesTests.start + TimeInterval(day) * PIMWaitingSeriesTests.day
            var occurrence = series
            occurrence.summary = "Demo"
            occurrence.start = originalStart
            occurrence.end = originalStart + 1800
            occurrence.recurrenceRule = nil
            occurrence.recurrenceDescriptor = nil
            occurrence.recurrenceID = originalStart
            _ = try await events.updateOccurrence(
                occurrence, originalStart: originalStart, master: series, in: list, source: source
            )
        }

        /// Makes one change to what the calendar shows. `number` tells the changes apart.
        func apply(_ change: Change, number: Int) async throws {
            let rows = try await cached()
            let series = rows.first { $0.recurrenceID == nil }
            let day = PIMWaitingSeriesTests.day
            switch change {
            case .edit, .delete:
                // The calendar offers a changed occurrence as an item of its own.
                let originalStart = (series?.start ?? PIMWaitingSeriesTests.start) + day
                let window = DateInterval(start: originalStart, duration: 1)
                guard let item = PIMOccurrenceProjector.project(rows, in: window).occurrences
                    .first(where: { $0.originalStart == originalStart })?.event else { return }
                guard change == .edit else {
                    return try await events.deleteOccurrence(
                        originalStart: originalStart, master: item, in: list, source: source
                    )
                }
                var occurrence = item
                occurrence.summary = "Title \(number)"
                if item.recurrenceID == nil {
                    occurrence.start = originalStart
                    occurrence.end = originalStart + 1800
                }
                occurrence.recurrenceRule = nil
                occurrence.recurrenceDescriptor = nil
                occurrence.recurrenceID = originalStart
                _ = try await events.updateOccurrence(
                    occurrence, originalStart: originalStart, master: item, in: list, source: source
                )
            case .remove:
                guard let series else { return }
                try await events.delete(series, in: list, source: source)
            case .rename, .moveHour, .moveDay, .endEarly, .repeatOff:
                guard var series, let start = series.start else { return }
                if change == .rename { series.summary = "Title \(number)" }
                if change == .moveHour || change == .moveDay {
                    series.start = start + (change == .moveHour ? 3600 : day)
                    series.end = series.start.map { $0 + 1800 }
                }
                if change == .endEarly, series.recurrenceRule != nil {
                    // Only the first date is left, as after "delete this and future events".
                    series.recurrenceRule = .init(frequency: .daily, until: start + 3600)
                }
                if change == .repeatOff { series.recurrenceRule = nil }
                _ = try await events.update(series, in: list, source: source)
            }
        }

        /// Puts a change in the queue as if it was made before the app started.
        func enqueue(_ payload: PIMOfflineWriteOperation.Payload) async throws {
            try await queue.enqueue(PIMOfflineWriteOperation(
                sourceID: source.id, payload: payload, localItemID: payload.targetProviderItemKey ?? "", itemTitle: "Standup"
            ))
        }

        var href: String { list.providerKey + "standup-example.com.ics" }

        /// What the server has stored, without the time of the last write.
        func storedLines() async -> [String] {
            await dav.resources.values.flatMap { $0.body.components(separatedBy: "\r\n") }.filter { !$0.hasPrefix("DTSTAMP") }
        }

        /// What the calendar knows about each date.
        func cachedContent() async throws -> [String] { try await Self.content(cached()) }

        /// Only what the calendar shows. Google keeps a mark for each deleted date.
        func shownContent() async throws -> [String] { try await Self.content(cached().filter { $0.status != .cancelled }) }

        /// The same on a device that has just been set up.
        func serverContent() async throws -> [String] {
            try await Self.content(serverEvents().filter { $0.status != .cancelled })
        }

        private func serverEvents() async throws -> [PIMEvent] {
            #expect(try await otherDevice.syncing.syncNow(sourceID: source.id).failures.isEmpty)
            return try await otherDevice.store.events(for: source.id, collectionID: list.id)
        }

        func serverTitles() async throws -> [String?] { try await titles(of: serverEvents()) }

        /// Where the event takes place, apart from dates of their own.
        func serverPlaces() async throws -> [String?] {
            try await serverEvents().filter { $0.recurrenceID == nil }.map(\.location)
        }

        private static func content(_ events: [PIMEvent]) -> [String] {
            events.map { event in
                "\(event.recurrenceID as Any) \(event.start as Any) \(event.summary ?? "") \(event.recurrenceDescriptor?.exdates ?? []) "
                    + "\(event.recurrenceDescriptor?.rrules ?? [])"
            }.sorted()
        }

        /// Whether the server still has something of the event.
        func isOnServer() async -> Bool {
            guard source.provider == .google else { return await !dav.resources.isEmpty }
            return await !google.cancelled.contains("g1")
        }

        /// How many changes the server has carried out.
        func writes() async -> Int {
            guard source.provider == .calDAV else { return await google.writes }
            return await dav.bodies.count + (dav.resources.isEmpty ? 1 : 0)
        }

        /// Reads what has changed on the server since the last sync, and nothing else.
        func sync() async throws {
            #expect(try await syncing.syncNow(sourceID: source.id).failures.isEmpty)
        }

        /// Another device changes the place of the event.
        func changeElsewhere(to place: String) async {
            guard source.provider == .calDAV else { return await google.changeAll(["location": place]) }
            for (href, object) in await dav.resources {
                let body = object.body.replacingOccurrences(of: "LOCATION:.*\r\n", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "SUMMARY:", with: "LOCATION:\(place)\r\nSUMMARY:")
                _ = await dav.store(body, at: href)
            }
        }

        /// Invites the user to single dates of the series. Their calendar never gets the series itself.
        func invite(to days: [Int]) async throws {
            let dates = days.map { PIMWaitingSeriesTests.start + TimeInterval($0) * PIMWaitingSeriesTests.day }
            for date in dates {
                await google.invite(to: PIMEvent(
                    id: "", sourceID: source.id, collectionID: list.id,
                    providerItemKey: "g1_" + PIMEventICSWriter.utcStamp(date), uid: "standup@example.com",
                    summary: "Standup", start: date, end: date + 1800, recurrenceID: date, seriesMasterItemKey: "g1"
                ))
            }
            let events = dates.map(PIMEventICSWriter.utcStamp).flatMap { start in
                [
                    "BEGIN:VEVENT", "UID:standup@example.com", "DTSTAMP:20261001T000000Z", "RECURRENCE-ID:\(start)",
                    "DTSTART:\(start)", "DURATION:PT30M", "SUMMARY:Standup", "LOCATION:Oslo", "END:VEVENT",
                ]
            }
            _ = await dav.store(
                (["BEGIN:VCALENDAR", "VERSION:2.0"] + events + ["END:VCALENDAR", ""]).joined(separator: "\r\n"), at: href
            )
            try await sync()
        }

        /// Tries a refused change again or gives it up, like the buttons in the calendar.
        func decide(_ decision: Decision, about conflict: PIMOfflineWriteConflict) async throws {
            if decision == .retry {
                _ = try await queue.requeueConflict(id: conflict.id, for: source.id)
            } else {
                try await syncing.restoreServerCopy(discarding: conflict.operation)
                try await queue.discardConflict(id: conflict.id, for: source.id)
            }
            _ = await events.replayPendingWrites(for: source.id)
        }

        func goOffline(_ value: Bool) async {
            await google.goOffline(value)
            await dav.goOffline(value)
        }

        func refuseNext(_ refusal: ServerRefusal) async { await refuse(after: 0, refusal) }

        /// Refuses one request after letting some through.
        func refuse(after requests: Int, _ refusal: ServerRefusal) async {
            if source.provider == .google {
                await google.refuse(after: requests, refusal)
            } else {
                await dav.refuse(after: requests, refusal)
            }
        }

        func cached() async throws -> [PIMEvent] {
            try await store.events(for: source.id, collectionID: list.id)
        }

        /// The titles that the calendar shows, in order.
        func shown() async throws -> [String?] { try await titles(of: cached()) }

        private func titles(of events: [PIMEvent]) -> [String?] {
            let window = DateInterval(start: PIMWaitingSeriesTests.start - 3600, duration: 10 * PIMWaitingSeriesTests.day)
            let projection = PIMOccurrenceProjector.project(events, in: window)
            #expect(projection.incompleteSeries.isEmpty)
            return projection.occurrences.map(\.event.summary)
        }

        /// The original starts of the occurrences that were changed on the server.
        func serverEdited() async throws -> [Date] {
            if source.provider == .google { return try await dates(google.edited) }
            return await dav.resources.values.flatMap { ICSParser.parseEvents(from: $0.body) }.compactMap(\.recurrenceID)
        }

        /// The original starts of the occurrences that were deleted on the server.
        func serverDeleted() async throws -> [Date] {
            if source.provider == .google { return try await dates(google.cancelled) }
            return await dav.resources.values.flatMap { $0.body.components(separatedBy: "\r\n") }
                .filter { $0.hasPrefix("EXDATE;TZID=Europe/Oslo:") }
                .compactMap { line in
                    PIMEventICSWriter.parseICSDate(
                        String(line.dropFirst("EXDATE;TZID=Europe/Oslo:".count)),
                        isAllDay: false, tzid: "Europe/Oslo", tzOffsets: [:]
                    )
                }
        }

        private func dates(_ instances: Set<String>) throws -> [Date] {
            try instances.sorted().map { id in
                try #require(PIMEventICSWriter.parseICSDate(
                    String(id.suffix(16)), isAllDay: false, tzid: nil, tzOffsets: [:]
                ))
            }
        }
    }
}
