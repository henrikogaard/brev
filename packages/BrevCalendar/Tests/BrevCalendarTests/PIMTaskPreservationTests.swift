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
        let exception = [
            "BEGIN:VTODO", "UID:water-plants@example.com", "DTSTAMP:20261001T080000Z",
            "RECURRENCE-ID;TZID=Europe/Oslo:20261110T090000", "SUMMARY:Water the orchids",
            "DUE;TZID=Europe/Oslo:20261110T170000", "STATUS:NEEDS-ACTION", "END:VTODO",
        ]
        let fixture = try await Fixture(original: Self.calendar(adding: exception))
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
        let exception = [
            "BEGIN:VTODO", "UID:water-plants@example.com", "DTSTAMP:20261001T080000Z",
            "RECURRENCE-ID;TZID=Europe/Oslo:20261110T090000", "SUMMARY:Water the orchids",
            "DUE;TZID=Europe/Oslo:20261110T170000", "STATUS:NEEDS-ACTION", "END:VTODO",
        ]
        let fixture = try await Fixture(original: Self.calendar(adding: exception))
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

    // MARK: - Expectations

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
