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

/// An offline edit exists only in the queue files, so no crash or full disk may lose or repeat it.
@Suite("PIMOfflineQueueDurability")
struct PIMOfflineQueueDurabilityTests {
    private static let sourceID = "source"

    @Test("a conflict survives a failed write in exactly one list", arguments: ["pending.json", "conflicts.json"])
    func conflictWriteFails(file: String) async throws {
        let disk = try Disk()
        let queue = disk.queue()
        let operation = Self.create("Lunch")
        try await queue.enqueue(operation)
        _ = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in
            disk.failWrites(to: file)
            return .conflicted(reason: .preconditionFailed, message: "Changed")
        }
        disk.failWrites(to: nil)
        let restarted = disk.queue()
        let pending = try await restarted.pendingWrites(for: Self.sourceID).map(\.id)
        let conflicts = try await restarted.conflicts(for: Self.sourceID).map(\.operation.id)
        #expect(pending + conflicts == [operation.id])
        #expect(conflicts.isEmpty == (file == "conflicts.json"))
    }

    @Test("Retry survives a failed write in exactly one list", arguments: ["pending.json", "conflicts.json"])
    func retryWriteFails(file: String) async throws {
        let disk = try Disk()
        let queue = disk.queue()
        let conflict = PIMOfflineWriteConflict(operation: Self.create("Lunch"), reason: .preconditionFailed, message: "Changed")
        try await queue.recordConflict(conflict)
        disk.failWrites(to: file)
        await #expect(throws: CocoaError.self) {
            try await queue.requeueConflict(id: conflict.id, for: Self.sourceID)
        }
        disk.failWrites(to: nil)
        for state in [queue, disk.queue()] {
            let pending = try await state.pendingWrites(for: Self.sourceID).map(\.id)
            let conflicts = try await state.conflicts(for: Self.sourceID).map(\.operation.id)
            #expect(pending + conflicts == [conflict.operation.id])
        }
    }

    @Test("Retry sends the refused changes to one event in the order they were made", arguments: [0, 1])
    func retryKeepsOrder(chosen: Int) async throws {
        // An earlier version refused every change to an event after the first one.
        let disk = try Disk()
        let titles = ["Lunch at 12", "Lunch at 13", "Lunch at 14"]
        let conflicts = titles.dropLast().map {
            PIMOfflineWriteConflict(operation: Self.change($0), reason: .preconditionFailed, message: "Changed")
        }
        for conflict in conflicts {
            try await disk.queue().recordConflict(conflict)
        }
        try await disk.queue().recordConflict(
            PIMOfflineWriteConflict(
                operation: Self.change("Walk", to: "walk"), reason: .preconditionFailed, message: "Changed"
            )
        )
        let queue = disk.queue()
        try await queue.enqueue(Self.change(titles[2]))

        #expect(try await queue.requeueConflict(id: conflicts[chosen].id, for: Self.sourceID)?.itemTitle == titles[chosen])
        #expect(try await queue.pendingWrites(for: Self.sourceID).map(\.itemTitle) == titles)
        #expect(try await queue.pendingWrites(for: Self.sourceID).map(\.resolveLatestPrecondition) == [true, true, false])
        #expect(try await queue.conflicts(for: Self.sourceID).map(\.operation.itemTitle) == ["Walk"])
    }

    @Test("a change does not pass an earlier one that the user retries during a replay")
    func retryDuringReplay() async throws {
        let queue = try Disk().queue()
        let refused = PIMOfflineWriteConflict(
            operation: Self.change("Lunch at 12"), reason: .preconditionFailed, message: "Changed"
        )
        try await queue.recordConflict(refused)
        try await queue.enqueue(Self.change("Walk", to: "walk"))
        try await queue.enqueue(Self.change("Lunch at 13"))
        let sent = Log()
        for _ in 0 ..< 2 {
            _ = await queue.replayPendingWrites(for: Self.sourceID) { operation, _ in
                await sent.add(operation.itemTitle)
                if operation.itemTitle == "Walk" {
                    _ = try? await queue.requeueConflict(id: refused.id, for: Self.sourceID)
                }
                return .succeeded()
            }
        }
        #expect(await sent.titles == ["Walk", "Lunch at 12", "Lunch at 13"])
    }

    @Test("a delete settles the refused change to its event also after a failed write", arguments: [
        nil, "pending.json", "conflicts.json",
    ])
    func settledWriteFails(file: String?) async throws {
        let disk = try Disk()
        let queue = disk.queue()
        for (key, title) in [("lunch", "Lunch at 12"), ("walk", "Walk")] {
            try await queue.recordConflict(PIMOfflineWriteConflict(
                operation: Self.change(title, to: key), reason: .preconditionFailed, message: "Changed"
            ))
        }
        try await queue.enqueue(Self.change("Lunch at 13"))
        try await queue.enqueue(Self.change("Delete lunch", deletes: true))
        let summary = await queue.replayPendingWrites(for: Self.sourceID) { operation, _ in
            #expect(operation.itemTitle == "Delete lunch")
            disk.failWrites(to: file)
            return .succeeded()
        }
        #expect(summary.succeededCount == 1)
        #expect(try await queue.pendingWrites(for: Self.sourceID).isEmpty)
        #expect(try await queue.conflicts(for: Self.sourceID).map(\.operation.itemTitle) == ["Walk"])

        // At worst, the delete is sent once more, or the user can give up the refused change.
        disk.failWrites(to: nil)
        let restarted = disk.queue()
        #expect(try await restarted.pendingWrites(for: Self.sourceID).map(\.itemTitle) == (
            file == "pending.json" ? ["Lunch at 13", "Delete lunch"] : []
        ))
        #expect(try await restarted.conflicts(for: Self.sourceID).map(\.operation.itemTitle) == (
            file == "conflicts.json" ? ["Lunch at 12", "Walk"] : ["Walk"]
        ))
    }

    @Test("an unreadable queue file is left alone and stops only its own source", arguments: ["pending.json", "conflicts.json"])
    func unreadableFile(file: String) async throws {
        let disk = try Disk()
        let first = Self.create("Lunch")
        try await disk.queue().enqueue(first)
        try await disk.queue().recordConflict(
            PIMOfflineWriteConflict(operation: Self.create("Dinner"), reason: .preconditionFailed, message: "Changed")
        )
        let url = disk.directory(Self.sourceID).appendingPathComponent(file)
        let content = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)

        // iOS can launch Brev in the background before the device is first unlocked.
        let queue = disk.queue()
        await #expect(throws: (any Error).self) { try await queue.enqueue(Self.create("Breakfast")) }
        let summary = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in .succeeded() }
        #expect(summary == PIMOfflineWriteReplaySummary())
        try await queue.enqueue(Self.create("Walk", source: "other"))
        #expect(try await queue.allPendingWrites().map(\.itemTitle).contains("Walk"))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == content)
        #expect(try await queue.pendingWrites(for: Self.sourceID).map(\.id) == [first.id])
        #expect(try await queue.conflicts(for: Self.sourceID).count == 1)
    }

    @Test("a copy is kept of a queue file with entries this version cannot read")
    func undecodableEntry() async throws {
        let disk = try Disk()
        let first = Self.create("Lunch")
        try await disk.queue().enqueue(first)
        let url = disk.directory(Self.sourceID).appendingPathComponent("pending.json")
        let entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        let mixed = try JSONSerialization.data(withJSONObject: entries + [["future": "entry"]])
        try mixed.write(to: url)

        let queue = disk.queue()
        try await queue.enqueue(Self.create("Dinner"))
        #expect(try await queue.pendingWrites(for: Self.sourceID).map(\.itemTitle) == ["Lunch", "Dinner"])
        let kept = try FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        )
        .filter { $0.lastPathComponent != "pending.json" }
        #expect(try kept.map { try Data(contentsOf: $0) } == [mixed])
        // Removing the source removes the copy too.
        try await queue.clearPendingWrites(for: Self.sourceID)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test("a saved item is not sent again when the queue file cannot record it")
    func successWriteFails() async throws {
        let disk = try Disk()
        let queue = disk.queue()
        let operation = Self.create("Lunch")
        try await queue.enqueue(operation)
        let sent = Counter()
        _ = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in
            await sent.add()
            disk.failWrites(to: "pending.json")
            return .succeeded(rekeyedItemKey: "server-1")
        }
        _ = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in
            await sent.add()
            return .succeeded()
        }
        #expect(await sent.count == 1)

        // After a restart the operation says that it was already sent.
        let restarted = disk.queue()
        #expect(try await restarted.pendingWrites(for: Self.sourceID).map(\.isSending) == [true])
        disk.failWrites(to: nil)
        _ = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in .succeeded() }
        #expect(try await disk.queue().pendingWrites(for: Self.sourceID).isEmpty)
    }

    @Test("nothing is sent while the queue cannot record it")
    func fullDisk() async throws {
        let disk = try Disk()
        let queue = disk.queue()
        try await queue.enqueue(Self.create("Lunch"))
        disk.failWrites(to: "pending.json")
        let summary = await queue.replayPendingWrites(for: Self.sourceID) { _, _ in
            Issue.record("The create was sent")
            return .succeeded()
        }
        #expect(summary.deferredCount == 1)
        await #expect(throws: CocoaError.self) { try await queue.enqueue(Self.create("Dinner")) }
        #expect(try await queue.pendingWrites(for: Self.sourceID).map(\.itemTitle) == ["Lunch"])
    }

    // MARK: - Fixture

    private static func create(_ title: String, source: String = sourceID) -> PIMOfflineWriteOperation {
        let collection = PIMCollection(
            id: "list", sourceID: source, kind: .tasks, displayName: "List", providerKey: "list"
        )
        let task = PIMTask(id: title, sourceID: source, collectionID: "list", providerItemKey: title, title: title)
        return PIMOfflineWriteOperation(
            sourceID: source, payload: .createTask(task: task, collection: collection), localItemID: title, itemTitle: title,
            createdAt: Date(timeIntervalSince1970: 1_792_500_000)
        )
    }

    private static func change(_ title: String, to key: String = "lunch", deletes: Bool = false) -> PIMOfflineWriteOperation {
        let calendar = PIMCollection(
            id: "home", sourceID: sourceID, kind: .calendar, displayName: "Home", providerKey: "home"
        )
        let event = PIMEvent(id: key, sourceID: sourceID, collectionID: "home", providerItemKey: key, summary: title)
        let payload: PIMOfflineWriteOperation.Payload = deletes
            ? .deleteEvent(event: event, collection: calendar)
            : .updateEvent(event: event, collection: calendar)
        return PIMOfflineWriteOperation(sourceID: sourceID, payload: payload, localItemID: key, itemTitle: title)
    }

    private actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }

    private actor Log {
        private(set) var titles: [String] = []
        func add(_ title: String) { titles.append(title) }
    }

    /// A folder that can refuse changes to one file.
    private final class Disk: @unchecked Sendable {
        private let root: URL
        private let lock = NSLock()
        private var failing: String?

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func failWrites(to file: String?) { lock.withLock { failing = file } }

        /// A queue as the app creates it at launch.
        func queue() -> PIMOfflineWriteQueue {
            PIMOfflineWriteQueue(rootURL: root, willChangeFile: { [self] url in
                if lock.withLock({ failing }) == url.lastPathComponent { throw CocoaError(.fileWriteOutOfSpace) }
            })
        }

        func directory(_ sourceID: String) -> URL {
            root.appendingPathComponent(sourceID).appendingPathComponent("write-queue")
        }
    }
}
