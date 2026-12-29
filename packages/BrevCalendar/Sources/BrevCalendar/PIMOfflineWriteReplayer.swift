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

import Foundation

/// Orchestrates strict FIFO offline-write replay across Calendar, Contacts,
/// and Tasks sources on reconnect and before sync (docs/design/calendar-contacts-tasks.md).
public actor PIMOfflineWriteReplayer {
    public nonisolated let queue: PIMOfflineWriteQueue
    private let coordinator: PIMSourceCoordinator
    private let eventWriteService: PIMEventWriteService?
    private let contactWriteService: PIMContactWriteService?
    private let taskWriteService: PIMTaskWriteService?

    public init(
        queue: PIMOfflineWriteQueue,
        coordinator: PIMSourceCoordinator,
        eventWriteService: PIMEventWriteService? = nil,
        contactWriteService: PIMContactWriteService? = nil,
        taskWriteService: PIMTaskWriteService? = nil
    ) {
        self.queue = queue
        self.coordinator = coordinator
        self.eventWriteService = eventWriteService
        self.contactWriteService = contactWriteService
        self.taskWriteService = taskWriteService
    }

    /// Replays all pending writes for `sourceID` in strict FIFO order.
    @discardableResult
    public func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        await queue.replayPendingWrites(for: sourceID) { op, context in
            await self.dispatch(op, context: context)
        }
    }

    /// Replays pending writes across every source, optionally scoped to a single
    /// PIM domain (`.calendar`, `.contacts`, or `.tasks`).
    @discardableResult
    public func replayAllPendingWrites(
        kind: PIMSourceKind? = nil
    ) async -> PIMOfflineWriteReplaySummary {
        let sources = await (try? coordinator.allSources()) ?? []
        var total = PIMOfflineWriteReplaySummary()
        for source in sources {
            if let kind, source.kind != kind { continue }
            let sub = await replayPendingWrites(for: source.id)
            total.merge(sub)
        }
        return total
    }

    /// Re-enqueues a surfaced conflict with fresh precondition resolution and
    /// immediately replays `sourceID`'s queue.
    @discardableResult
    public func retryConflict(
        id: UUID,
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        _ = try? await queue.requeueConflict(id: id, for: sourceID)
        return await replayPendingWrites(for: sourceID)
    }

    /// Permanently discards a surfaced conflict.
    public func discardConflict(
        id: UUID,
        for sourceID: PIMSource.ID
    ) async throws {
        try await queue.discardConflict(id: id, for: sourceID)
    }

    /// Purges all pending writes and conflicts for a removed source.
    public func clearPendingWrites(for sourceID: PIMSource.ID) async throws {
        try await queue.clearPendingWrites(for: sourceID)
    }

    // MARK: - Dispatch

    private func dispatch(
        _ operation: PIMOfflineWriteOperation,
        context: PIMOfflineWriteReplayContext
    ) async -> PIMOfflineWriteReplayOutcome {
        switch operation.kind {
        case .calendar:
            guard let eventWriteService else {
                return .deferred(
                    errorMessage: String(
                        localized: "Brev can't change calendars right now. Restart Brev and try again.",
                        bundle: .module
                    )
                )
            }
            return await eventWriteService.replayOperation(operation, context: context)
        case .contacts:
            guard let contactWriteService else {
                return .deferred(
                    errorMessage: String(
                        localized: "Brev can't change contacts right now. Restart Brev and try again.",
                        bundle: .module
                    )
                )
            }
            return await contactWriteService.replayOperation(operation, context: context)
        case .tasks:
            guard let taskWriteService else {
                return .deferred(
                    errorMessage: String(
                        localized: "Brev can't change tasks right now. Restart Brev and try again.",
                        bundle: .module
                    )
                )
            }
            return await taskWriteService.replayOperation(operation, context: context)
        }
    }
}
