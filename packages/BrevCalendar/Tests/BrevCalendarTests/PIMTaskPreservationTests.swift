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

/// Edits to a CalDAV task must reach the server without touching what Brev does not model.
@Suite("PIMTaskPreservation")
struct PIMTaskPreservationTests {
    /// A repeating task as another client stores it, with folded and unknown properties.
    private static let original = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Vendor//Tasks 4.2//EN",
        "BEGIN:VTIMEZONE",
        "TZID:Europe/Oslo",
        "BEGIN:STANDARD",
        "TZOFFSETFROM:+0200",
        "TZOFFSETTO:+0100",
        "DTSTART:19701025T030000",
        "END:STANDARD",
        "END:VTIMEZONE",
        "BEGIN:VTODO",
        "UID:water-plants@example.com",
        "DTSTAMP:20261001T080000Z",
        "SUMMARY;LANGUAGE=en:Water the plants",
        "DTSTART;TZID=Europe/Oslo:20261020T090000",
        "DUE;TZID=Europe/Oslo:20261020T170000",
        "RRULE:FREQ=MONTHLY;BYDAY=2TU",
        "PRIORITY:1",
        "CATEGORIES:Home,Garden",
        "STATUS:NEEDS-ACTION",
        "X-APPLE-SORT-ORDER:700",
        "RELATED-TO:house@example.com",
        "RELATED-TO;RELTYPE=SIBLING:mow-lawn@example.com",
        "ATTACH;FMTTYPE=application/pdf:https://example.com/guide.pdf",
        "X-FOO;X-BAR=\"a:b;c\":A value that another client folded at",
        "  its own width",
        "BEGIN:VALARM",
        "ACTION:DISPLAY",
        "DESCRIPTION:Reminder",
        "TRIGGER;RELATED=END:-PT30M",
        "END:VALARM",
        "END:VTODO",
        "END:VCALENDAR",
    ]

    /// November's occurrence, changed by another client.
    private static let orchids = [
        "BEGIN:VTODO",
        "UID:water-plants@example.com",
        "DTSTAMP:20261001T080000Z",
        "RECURRENCE-ID;TZID=Europe/Oslo:20261110T090000",
        "SUMMARY:Water the orchids",
        "DUE;TZID=Europe/Oslo:20261110T170000",
        "STATUS:NEEDS-ACTION",
        "END:VTODO",
    ]

    private static let now = Date(timeIntervalSince1970: 1_792_500_000) // 2026-10-20T12:40:00Z

    @Test("completing and reopening a repeating task changes only its completion")
    func toggleAndUndo() async throws {
        let fixture = try await Fixture(original: Self.original)
        let task = try await fixture.cachedTask()
        #expect(task.notes == nil)

        var completed = task
        completed.status = .completed
        completed.completedAt = Self.now
        let saved = try await fixture.service.update(completed, in: fixture.home, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "STATUS:NEEDS-ACTION": ["STATUS:COMPLETED"],
        ], adding: ["PERCENT-COMPLETE:100", "COMPLETED:20261020T124000Z"]))
        #expect(saved.status == .completed)
        #expect(saved.completedAt == Self.now)

        var reopened = saved
        reopened.status = task.status
        reopened.completedAt = task.completedAt
        _ = try await fixture.service.update(reopened, in: fixture.home, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([:]))
    }

    @Test("editing a task changes only the edited properties, and keeps the due time zone")
    func edit() async throws {
        let fixture = try await Fixture(original: Self.original)
        var task = try await fixture.cachedTask()
        task.title = "Water, then feed"
        task.due = task.due?.addingTimeInterval(3600)
        task.links = []
        let saved = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        #expect(try await fixture.lastBody() == Self.edited([
            "SUMMARY;LANGUAGE=en:Water the plants": ["SUMMARY:Water\\, then feed"],
            "DUE;TZID=Europe/Oslo:20261020T170000": ["DUE;TZID=Europe/Oslo:20261020T180000"],
            "ATTACH;FMTTYPE=application/pdf:https://example.com/guide.pdf": [],
        ]))
        #expect(saved.title == "Water, then feed")
        #expect(saved.due == task.due)
    }

    @Test("an edit from an older copy keeps newer changes from the server")
    func staleEditor() async throws {
        let fixture = try await Fixture(original: Self.original)
        var stale = try await fixture.cachedTask()
        try await fixture.serverChanged(Self.original.map {
            $0 == "PRIORITY:1" ? "PRIORITY:9" : $0.replacingOccurrences(of: "Water the plants", with: "Water the garden")
        })
        stale.notes = "Use rain water"
        let saved = try await fixture.service.update(stale, in: fixture.home, source: fixture.source)
        let body = try await fixture.lastBody()
        #expect(body.contains("PRIORITY:9"))
        #expect(body.contains("SUMMARY;LANGUAGE=en:Water the garden"))
        #expect(body.contains("DESCRIPTION:Use rain water"))
        #expect(saved.title == "Water the garden")
    }

    @Test("offline edits replay into the stored object, also after a conflict", arguments: [false, true])
    func offlineReplay(conflict: Bool) async throws {
        let fixture = try await Fixture(original: Self.original)
        await fixture.server.goOffline(true)
        var task = try await fixture.cachedTask()
        task.title = "First title"
        task = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        #expect(task.rawPayload?.contains("RRULE:FREQ=MONTHLY;BYDAY=2TU") == true)
        task.title = "Water the plants"
        task.notes = "Offline note"
        _ = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        await fixture.server.goOffline(false)

        var expected = Self.original
        if conflict {
            expected = expected.map { $0 == "PRIORITY:1" ? "PRIORITY:9" : $0 }
            try await fixture.serverChanged(expected, sync: false)
            let first = await fixture.service.replayPendingWrites(for: fixture.source.id)
            #expect(first.conflictCount == 2)
            try await fixture.serverChanged(expected)
            for item in try await fixture.queue.conflicts(for: fixture.source.id).reversed() {
                try await fixture.queue.requeueConflict(id: item.id, for: fixture.source.id)
            }
        }
        let summary = await fixture.service.replayPendingWrites(for: fixture.source.id)
        #expect(summary.succeededCount == 2)
        #expect(try await fixture.lastBody() == Self.edited([
            "SUMMARY;LANGUAGE=en:Water the plants": ["SUMMARY:Water the plants"],
            "PRIORITY:1": [conflict ? "PRIORITY:9" : "PRIORITY:1"],
        ], adding: ["DESCRIPTION:Offline note"]))
    }

    @Test("moving a task to another list copies the whole task", arguments: [false, true])
    func listMove(offline: Bool) async throws {
        let fixture = try await Fixture(original: Self.original)
        let task = try await fixture.cachedTask()
        await fixture.server.goOffline(offline)
        let moved = try await fixture.service.move(task, to: fixture.work, in: fixture.home, source: fixture.source)
        if offline {
            await fixture.server.goOffline(false)
            #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        }
        let resources = await fixture.server.resources
        #expect(resources[href] == nil)
        let copy = try #require(resources.first?.value.body)
        let uid = try #require(ICSParser.parseTasks(from: copy).first?.uid)
        #expect(uid != "water-plants@example.com")
        if !offline { #expect(moved.uid == uid) }
        // Order and parent belong to the old list.
        #expect(lines(copy) == Self.edited([
            "UID:water-plants@example.com": ["UID:" + uid],
            "X-APPLE-SORT-ORDER:700": [],
        ]))
    }

    @Test("a completed exception never overwrites the repeating task")
    func exceptionComponent() async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        var task = try #require(await fixture.cachedTasks().last)
        task.status = .completed
        task.completedAt = Self.now
        _ = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        let parsed = try await ICSParser.parseTasks(from: fixture.lastBody().joined(separator: "\r\n"))
        #expect(parsed.map(\.summary) == ["Water the plants", "Water the orchids"])
        #expect(parsed.map(\.status) == ["NEEDS-ACTION", "COMPLETED"])
        #expect(try await fixture.cachedTasks().map(\.status) == [.needsAction, .completed])
    }

    @Test("an exception edited to look like the series is still the one that changes", arguments: [false, true])
    func exceptionWithSeriesTitle(cachedByOlderVersion: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        let cached = try await fixture.cachedTasks()
        var task = try #require(cached.last)
        if cachedByOlderVersion {
            var record = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as? [String: Any])
            #expect(record.removeValue(forKey: "recurrenceID") != nil)
            let decoded = try JSONDecoder().decode(PIMTask.self, from: JSONSerialization.data(withJSONObject: record))
            #expect(decoded.recurrenceID == task.recurrenceID)
            task = decoded
        }
        task.title = "Water the plants"
        task.due = cached.first?.due
        let saved = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        let parsed = try await ICSParser.parseTasks(from: fixture.lastBody().joined(separator: "\r\n"))
        #expect(parsed.map(\.summary) == ["Water the plants", "Water the plants"])
        #expect(parsed.map(\.due) == [cached.first?.due, cached.first?.due])
        #expect(saved.recurrenceID == cached.last?.recurrenceID)
    }

    @Test("a task that Brev cannot find in the stored object never replaces it", arguments: [false, true])
    func unknownTask(offline: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        var records = try await fixture.cachedTasks()
        // Another date than in the object, which is what a cache from before `localTimeZone` has after travel.
        records[1].recurrenceID?.addTimeInterval(6 * 3600)
        try await fixture.store.saveTasks(records, for: fixture.source.id, collectionID: fixture.home.id)
        await fixture.server.goOffline(offline)

        var task = records[1]
        task.title = "Feed the orchids"
        await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
            try await fixture.service.update(task, in: fixture.home, source: fixture.source)
        }
        await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
            try await fixture.service.move(task, to: fixture.work, in: fixture.home, source: fixture.source)
        }
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.cachedTasks() == records)

        // Changes that an earlier version queued.
        await fixture.server.goOffline(false)
        for payload in [
            PIMOfflineWriteOperation.Payload.updateTask(task: records[1], collection: fixture.home),
            .moveTaskCollection(task: records[1], to: fixture.work, from: fixture.home),
        ] {
            try await fixture.queue.enqueue(PIMOfflineWriteOperation(
                sourceID: fixture.source.id, payload: payload, localItemID: UUID().uuidString, itemTitle: "Orchids"
            ))
        }
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).conflictCount == 2)
        #expect(await fixture.server.bodies.isEmpty)
        #expect(await Array(fixture.server.resources.keys) == [href])
    }

    @Test("a change without a copy of the stored object reads it first", arguments: [false, true], [false, true])
    func missingObject(moved: Bool, changedOnServer: Bool) async throws {
        let original = Self.calendar(adding: Self.orchids)
        let fixture = try await Fixture(original: original)
        var task = try await fixture.cachedTask()
        task.rawPayload = nil
        try await fixture.store.saveTasks([task], for: fixture.source.id, collectionID: fixture.home.id)
        if changedOnServer { try await fixture.serverChanged(original, sync: false) }
        task.title = "Water, then feed"
        do {
            if moved {
                _ = try await fixture.service.move(task, to: fixture.work, in: fixture.home, source: fixture.source)
            } else {
                _ = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
            }
            #expect(!changedOnServer)
            let body = try await fixture.lastBody()
            #expect(body.count == original.count - (moved ? 1 : 0)) // The copy has no order.
            #expect(body.contains("RRULE:FREQ=MONTHLY;BYDAY=2TU"))
            #expect(body.contains("SUMMARY:Water\\, then feed"))
            #expect(body.contains("SUMMARY:Water the orchids"))
        } catch PIMTaskWriteService.WriteError.conflict {
            #expect(changedOnServer)
            #expect(await fixture.server.bodies.isEmpty)
        }
        #expect(await fixture.server.resources.count == 1)
    }

    @Test("a time without a zone stays the same after travel", arguments: [false, true], [false, true])
    func travel(onOccurrence: Bool, moved: Bool) async throws {
        func local(_ lines: [String]) -> [String] {
            lines.map { $0.replacingOccurrences(of: ";TZID=Europe/Oslo:", with: ":") }
        }
        let original = local(Self.calendar(adding: Self.orchids))
        let fixture = try await Fixture(original: original)
        let here = try await fixture.cachedTasks()
        // What Brev saved before the device came here. The server object did not change since.
        let there = try here.map { try Self.savedElsewhere($0) }
        #expect(there == here)
        try await fixture.store.saveTasks(there, for: fixture.source.id, collectionID: fixture.home.id)

        var task = there[onOccurrence ? 1 : 0]
        if moved {
            _ = try await fixture.service.move(task, to: fixture.work, in: fixture.home, source: fixture.source)
            #expect(await fixture.server.resources[href] == nil)
            let dates = try await fixture.lastBody().filter { $0.hasPrefix("DUE") || $0.hasPrefix("RECURRENCE-ID") }
            #expect(dates == original.filter { $0.hasPrefix("DUE") || $0.hasPrefix("RECURRENCE-ID") })
        } else {
            task.title = "Water, then feed"
            _ = try await fixture.service.update(task, in: fixture.home, source: fixture.source)
            let changed = onOccurrence ? "SUMMARY:Water the orchids" : "SUMMARY;LANGUAGE=en:Water the plants"
            #expect(try await fixture.lastBody().filter { !$0.hasPrefix("DTSTAMP") } == original
                .filter { !$0.hasPrefix("DTSTAMP") }.map { $0 == changed ? "SUMMARY:Water\\, then feed" : $0 })
        }
    }

    @Test("a new due time that waits in the queue stays the same after travel")
    func queuedTravel() async throws {
        let original = Self.original.map { $0.replacingOccurrences(of: ";TZID=Europe/Oslo:", with: ":") }
        let fixture = try await Fixture(original: original)
        var task = try await fixture.cachedTask()
        task.due = task.due?.addingTimeInterval(3600)
        #expect(try Self.savedElsewhere(task) == task)
        // A time with a zone, and a date without a time, do not follow the device.
        for due in ["DUE;TZID=Europe/Oslo:20261020T170000", "DUE;VALUE=DATE:20261020"] {
            let fixture = try await Fixture(original: original.map { $0.hasPrefix("DUE") ? due : $0 })
            let task = try await fixture.cachedTask()
            #expect(try Self.savedElsewhere(task, shifting: false) == task)
        }
    }

    @Test("an occurrence renamed after an offline list move leaves its series alone", arguments: [false, true], [false, true])
    func renameAfterListMove(lostAnswer: Bool, movesBack: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        let (service, source) = (fixture.service, fixture.source)
        await fixture.server.goOffline(true)
        let before = try await fixture.cachedTasks()
        var task = try await service.move(before[1], to: fixture.work, in: fixture.home, source: source)
        task.title = "Feed the orchids"
        _ = try await service.update(task, in: fixture.work, source: source)
        await fixture.server.goOffline(false)
        if lostAnswer {
            await fixture.server.dropNextResponse()
            #expect(await service.replayPendingWrites(for: source.id).succeededCount == 0)
        }
        if movesBack {
            // The copy gets through, and the new name does not until the task is on its way to the next list.
            await fixture.server.refuse(after: lostAnswer ? 3 : 2, ServerRefusal(status: 503))
            #expect(await service.replayPendingWrites(for: source.id).succeededCount == 1)
            await fixture.server.goOffline(true)
            let copied = try await fixture.store.tasks(for: source.id, collectionID: fixture.work.id)
            _ = try await service.move(copied[1], to: fixture.home, in: fixture.work, source: source)
            await fixture.server.goOffline(false)
        }
        _ = await service.replayPendingWrites(for: source.id)

        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(try await fixture.queue.allConflicts().isEmpty)
        #expect(await fixture.server.resources.count == 1)
        let copy = try #require(await fixture.server.resources.values.first?.body)
        let parsed = ICSParser.parseTasks(from: copy)
        #expect(parsed.map(\.summary) == ["Water the plants", "Feed the orchids"])
        #expect(parsed.map(\.due) == before.map(\.due))
        #expect(parsed.map(\.recurrenceID) == before.map(\.recurrenceID))
        let list = movesBack ? fixture.home : fixture.work
        let cached = try await fixture.store.tasks(for: source.id, collectionID: list.id)
        #expect(cached.map(\.title) == ["Water the plants", "Feed the orchids"])
        #expect(cached.map(\.recurrenceID) == before.map(\.recurrenceID))
    }

    @Test("deleting a changed occurrence keeps the rest of the repeating task", arguments: [false, true])
    func deleteOccurrence(offline: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        let occurrence = try #require(await fixture.cachedTasks().last)
        #expect(occurrence.title == "Water the orchids")
        if offline { await fixture.server.goOffline(true) }
        try await fixture.service.delete(occurrence, in: fixture.home, source: fixture.source)
        #expect(try await fixture.cachedTasks().map(\.title) == ["Water the plants"])
        if offline {
            await fixture.server.goOffline(false)
            #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        }
        // The series does not show an unchanged occurrence on that date instead.
        #expect(try await fixture.lastBody() == Self.edited([:], adding: ["EXDATE;TZID=Europe/Oslo:20261110T090000"]))
        let cached = try await fixture.cachedTask()
        #expect(await cached.providerVersion == fixture.server.resources[href]?.etag)
        #expect(try await fixture.cachedTasks().count == 1)
    }

    @Test("the date of a deleted occurrence is excluded in its own form, and only once", arguments: [
        ("RECURRENCE-ID;VALUE=DATE:20261110", nil, "EXDATE;VALUE=DATE:20261110"),
        ("RECURRENCE-ID:20261110T080000Z", nil, "EXDATE:20261110T080000Z"),
        ("RECURRENCE-ID:20261110T080000Z", "EXDATE;TZID=Europe/Oslo:20261103T090000,20261110T090000", nil),
        // A change that also covers later occurrences cannot be deleted for one date.
        ("RECURRENCE-ID;RANGE=THISANDFUTURE:20261110T080000Z", nil, nil),
    ] as [(String, String?, String?)])
    func excludedDate(recurrenceID: String, stored: String?, added: String?) throws {
        let kept = stored.map { [$0] } ?? []
        var stored = Self.edited([:], adding: kept)
        let occurrenceLines = Self.orchids.map { $0.hasPrefix("RECURRENCE-ID") ? recurrenceID : $0 }
        stored.insert(contentsOf: occurrenceLines, at: stored.count - 1)
        let document = stored.joined(separator: "\r\n") + "\r\n"
        let occurrence = try #require(ICSParser.parseTasks(from: document).last)
        let rest = try PIMTaskICSWriter.removingOccurrence(
            #require(occurrence.recurrenceID), uid: occurrence.uid, from: document, dtstamp: Self.now
        )
        guard let added = added.map({ [$0] }) ?? (kept.isEmpty ? nil : []) else {
            #expect(rest == nil)
            return
        }
        #expect(rest?.isEmpty == false)
        #expect(rest.map { BrevCalendarTests.lines($0.ics) } == Self.edited([:], adding: kept + added))
    }

    @Test("a queued delete of an occurrence keeps the changes queued around it")
    func deleteOccurrenceBetweenEdits() async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        await fixture.server.goOffline(true)
        // The editor has a copy from before the first change.
        let occurrence = try #require(await fixture.cachedTasks().last)
        var series = try await fixture.cachedTask()
        series.title = "Water, then feed"
        _ = try await fixture.service.update(series, in: fixture.home, source: fixture.source)
        try await fixture.service.delete(occurrence, in: fixture.home, source: fixture.source)
        series = try await fixture.cachedTask()
        series.notes = "Use rain water"
        _ = try await fixture.service.update(series, in: fixture.home, source: fixture.source)
        await fixture.server.goOffline(false)
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).succeededCount == 3)
        #expect(try await fixture.lastBody() == Self.edited([
            "SUMMARY;LANGUAGE=en:Water the plants": ["SUMMARY:Water\\, then feed"],
        ], adding: ["EXDATE;TZID=Europe/Oslo:20261110T090000", "DESCRIPTION:Use rain water"]))
    }

    @Test("an occurrence that Brev cannot find in the stored task is not deleted", arguments: [false, true])
    func deleteUnknownOccurrence(offline: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        let occurrence = try #require(await fixture.cachedTasks().last)
        try await fixture.serverChanged(Self.original)
        await fixture.server.goOffline(offline)
        await #expect(throws: PIMTaskWriteService.WriteError.conflict) {
            try await fixture.service.delete(occurrence, in: fixture.home, source: fixture.source)
        }
        #expect(await fixture.server.resources.count == 1)
        #expect(await fixture.server.bodies.isEmpty)
        #expect(try await fixture.cachedTasks().count == 1)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("a queued delete of an occurrence never touches a task that changed on the server", arguments: [false, true])
    func deleteOccurrenceConflict(synced: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        let occurrence = try #require(await fixture.cachedTasks().last)
        await fixture.server.goOffline(true)
        try await fixture.service.delete(occurrence, in: fixture.home, source: fixture.source)
        await fixture.server.goOffline(false)
        let changed = Self.calendar(adding: Self.orchids).map { $0 == "PRIORITY:1" ? "PRIORITY:9" : $0 }
        try await fixture.serverChanged(changed, sync: synced)
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(await fixture.server.bodies.isEmpty)
        #expect(await fixture.server.resources.count == 1)

        // Trying again after a sync deletes the same occurrence from the newer task.
        try await fixture.serverChanged(changed)
        let conflict = try #require(await fixture.queue.allConflicts().first)
        _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.source.id)
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).succeededCount == 1)
        #expect(try await fixture.lastBody() == Self.edited(
            ["PRIORITY:1": ["PRIORITY:9"]], adding: ["EXDATE;TZID=Europe/Oslo:20261110T090000"]
        ))
    }

    @Test("deleting an occurrence of an offline list move keeps the series in the new list")
    func deleteMovedOccurrence() async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        await fixture.server.goOffline(true)
        let occurrence = try #require(await fixture.cachedTasks().last)
        let moved = try await fixture.service.move(
            occurrence, to: fixture.work, in: fixture.home, source: fixture.source
        )
        try await fixture.service.delete(moved, in: fixture.work, source: fixture.source)
        await fixture.server.goOffline(false)
        _ = await fixture.service.replayPendingWrites(for: fixture.source.id)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
        #expect(await fixture.server.resources.count == 1)
        let left = try await ICSParser.parseTasks(from: #require(fixture.server.resources.values.first?.body))
        #expect(left.map(\.summary) == ["Water the plants"])
    }

    @Test("deleting a repeating task deletes all of it", arguments: [false, true])
    func deleteSeries(offline: Bool) async throws {
        let fixture = try await Fixture(original: Self.calendar(adding: Self.orchids))
        await fixture.server.goOffline(offline)
        try await fixture.service.delete(fixture.cachedTask(), in: fixture.home, source: fixture.source)
        #expect(try await fixture.cachedTasks().isEmpty)
        await fixture.server.goOffline(false)
        _ = await fixture.service.replayPendingWrites(for: fixture.source.id)
        #expect(await fixture.server.resources.isEmpty)
        #expect(await fixture.server.bodies.isEmpty)
    }

    @Test("deleting the only occurrence in a stored task deletes the task", arguments: [false, true])
    func deleteLoneOccurrence(offline: Bool) async throws {
        // Someone who was given one occurrence has only that one.
        var original = Self.calendar(adding: Self.orchids)
        let series = try #require(original.firstIndex(of: "BEGIN:VTODO")) ... #require(original.firstIndex(of: "END:VTODO"))
        original.removeSubrange(series)
        let fixture = try await Fixture(original: original)
        await fixture.server.goOffline(offline)
        try await fixture.service.delete(fixture.cachedTask(), in: fixture.home, source: fixture.source)
        #expect(try await fixture.cachedTasks().isEmpty)
        await fixture.server.goOffline(false)
        _ = await fixture.service.replayPendingWrites(for: fixture.source.id)
        #expect(await fixture.server.resources.isEmpty)
        #expect(await fixture.server.bodies.isEmpty)
    }

    @Test("a new task does not take over another task that has its file name")
    func takenFileName() async throws {
        let fixture = try await Fixture(original: Self.original)
        try await fixture.store.saveTasks([], for: fixture.source.id, collectionID: fixture.home.id)
        await fixture.server.goOffline(true)
        _ = try await fixture.service.create(PIMTask(
            id: "draft", sourceID: fixture.source.id, collectionID: fixture.home.id, providerItemKey: "draft",
            uid: "water/plants", title: "Another task"
        ), in: fixture.home, source: fixture.source)
        await fixture.server.goOffline(false)
        #expect(await fixture.service.replayPendingWrites(for: fixture.source.id).conflictCount == 1)
        #expect(await fixture.server.bodies.isEmpty)
        #expect(try await fixture.cachedTasks().map(\.title) == ["Another task"])
    }

    // MARK: - Expectations

    /// A task as Brev reads it now, saved while the device was in another time zone.
    private static func savedElsewhere(_ task: PIMTask, shifting: Bool = true) throws -> PIMTask {
        let elsewhere = try #require(TimeZone(identifier: "Pacific/Auckland") == .current
            ? TimeZone(identifier: "America/New_York") : TimeZone(identifier: "Pacific/Auckland"))
        var record = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as? [String: Any])
        record["localTimeZone"] = elsewhere.identifier
        for key in ["due", "recurrenceID"] where shifting {
            guard let time = record[key] as? Double else { continue }
            let clock = PIMEventICSWriter.zonedStamp(Date(timeIntervalSinceReferenceDate: time), in: .current)
            record[key] = PIMEventICSWriter.parseICSDate(
                clock, isAllDay: false, tzid: elsewhere.identifier, tzOffsets: [:]
            )?.timeIntervalSinceReferenceDate
        }
        return try JSONDecoder().decode(PIMTask.self, from: JSONSerialization.data(withJSONObject: record))
    }

    /// The original calendar with one more component before its end.
    private static func calendar(adding component: [String]) -> [String] {
        var lines = original
        lines.insert(contentsOf: component, at: lines.count - 1)
        return lines
    }

    /// The original with some lines replaced. DTSTAMP records when the item was revised.
    private static func edited(_ changes: [String: [String]], adding added: [String] = []) -> [String] {
        var result = original.flatMap { line in
            if line.hasPrefix("DTSTAMP") { return ["DTSTAMP:20261020T124000Z"] }
            return changes[line] ?? [line]
        }
        let alarm = result.firstIndex(of: "BEGIN:VALARM") ?? result.endIndex
        result.insert(contentsOf: added, at: alarm)
        return result
    }

    private struct Fixture {
        let server = DAVMemoryServer()
        let source: PIMSource
        let home: PIMCollection
        let work: PIMCollection
        let store: JSONPIMTaskStore
        let queue = PIMOfflineWriteQueue.inMemory()
        let service: PIMTaskWriteService

        init(original: [String]) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            source = PIMSource(
                id: "tasks", kind: .tasks, provider: .calDAV, displayName: "Tasks",
                credentialAccount: "tasks", enabledCapabilities: [.read, .write], status: .ready
            )
            home = Self.list("home")
            work = Self.list("work")
            store = JSONPIMTaskStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            try await sources.save(source)
            let server = server
            service = PIMTaskWriteService(
                coordinator: PIMSourceCoordinator(store: sources, credentials: SyntheticDAVCredentials(), localData: localData),
                collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                taskStore: store,
                credentials: SyntheticDAVCredentials(),
                davWriter: PIMDAVTaskWriter(transport: { try await server.send($0) }),
                offlineQueue: queue,
                now: { PIMTaskPreservationTests.now }
            )
            try await serverChanged(original)
        }

        private static func list(_ name: String) -> PIMCollection {
            let key = "https://dav.example.com/tasks/\(name)/"
            return PIMCollection(
                id: PIMCollection.makeID(sourceID: "tasks", providerKey: key),
                sourceID: "tasks", kind: .tasks, displayName: name, providerKey: key
            )
        }

        /// Another client saves the task. A sync then delivers it without the CR that XML drops.
        func serverChanged(_ lines: [String], sync: Bool = true) async throws {
            let etag = await server.store(lines.joined(separator: "\r\n") + "\r\n", at: href)
            guard sync else { return }
            let records = PIMDAVTaskSync.records(
                from: "\n" + lines.joined(separator: "\n"), href: href, etag: etag, collection: home, source: source
            )
            try await store.saveTasks(records, for: source.id, collectionID: home.id)
        }

        func cachedTasks() async throws -> [PIMTask] {
            try await store.tasks(for: source.id, collectionID: home.id)
        }

        func cachedTask() async throws -> PIMTask {
            try #require(await cachedTasks().first)
        }

        func lastBody() async throws -> [String] {
            try lines(#require(await server.bodies.last))
        }
    }
}

private let href = "https://dav.example.com/tasks/home/water-plants.ics"

private func lines(_ body: String) -> [String] {
    body.components(separatedBy: "\r\n").dropLast()
}
