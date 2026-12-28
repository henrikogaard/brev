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

import BrevCalendar
import BrevDesign
import Foundation
import Observation

/// The write seam the task editor calls (ADR-0072 #12).
/// PIMTaskWriteService conforms; tests substitute a recording double.
public protocol TaskWriting: Sendable {
    /// Whether the source may write into the collection.
    func canWrite(
        source: PIMSource,
        collection: PIMCollection
    ) -> Bool

    /// Creates the task and returns the stored record.
    @discardableResult
    func create(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask

    /// Replaces the writable fields of a cached task.
    @discardableResult
    func update(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask

    /// Deletes the task remotely and from the cache.
    func delete(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws

    /// Moves the task to another collection on the same source.
    @discardableResult
    func move(
        _ task: PIMTask,
        to target: PIMCollection,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask

    /// Optional persistent offline write queue backing this writer.
    var offlineWriteQueue: PIMOfflineWriteQueue? { get }

    /// Replays queued offline task writes for `sourceID` in FIFO order.
    @discardableResult
    func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary

    /// Replays queued offline task writes across all task sources.
    @discardableResult
    func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary
}

public extension TaskWriting {
    var offlineWriteQueue: PIMOfflineWriteQueue? { nil }

    @discardableResult
    func replayPendingWrites(
        for _: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        PIMOfflineWriteReplaySummary()
    }

    @discardableResult
    func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary {
        PIMOfflineWriteReplaySummary()
    }
}

extension PIMTaskWriteService: TaskWriting {
    public nonisolated var offlineWriteQueue: PIMOfflineWriteQueue? {
        offlineQueue
    }
}

/// One writable target the task editor offers — a task list on a
/// writable source.
public struct TaskWriteTarget: Sendable, Hashable, Identifiable {
    public let source: PIMSource
    public let collection: PIMCollection

    public var id: String { collection.id }

    public init(source: PIMSource, collection: PIMCollection) {
        self.source = source
        self.collection = collection
    }

    /// "List · account" for the target picker.
    public var title: String {
        collection.displayName + " · " + source.displayName
    }

    /// Whether the list keeps the time of a due date. Google Tasks only keeps the day.
    var keepsDueTime: Bool { source.provider != .google }

    /// The states the list can store. Google Tasks only knows open and completed.
    var statuses: [PIMTaskStatus] {
        source.provider == .google ? [.needsAction, .completed] : PIMTaskStatus.allCases
    }
}

/// Observable owner of task authoring for the Tasks surface
/// (ADR-0072 #12).
///
/// The model resolves writable targets from the coordinator and the
/// cached collections, runs create/update/delete/move through the
/// write seam, and reports failures as displayable text. Views never
/// touch the provider; the browsing model reloads after every
/// mutation.
@Observable
@MainActor
public final class TasksEditingModel {
    /// Writable targets, refreshed on load.
    public private(set) var targets: [TaskWriteTarget] = []
    /// Whether a mutation is in flight; drives the editor spinner.
    public private(set) var isSaving = false
    /// Last actionable failure, surfaced inline by the editor sheet.
    public private(set) var lastError: String?
    /// Number of queued offline task writes waiting for reconnect replay.
    public private(set) var pendingWriteCount = 0
    /// Local task IDs with pending offline writes waiting to sync.
    public private(set) var pendingItemIDs: Set<String> = []
    /// Unresolved offline replay conflicts surfaced for user retry or discard.
    public private(set) var conflicts: [PIMOfflineWriteConflict] = []

    private let writeService: (any TaskWriting)?
    private let coordinator: PIMSourceCoordinator?
    private let collectionService: PIMCollectionService?
    private let offlineQueue: PIMOfflineWriteQueue?
    private let now: () -> Date

    public init(
        writeService: (any TaskWriting)? = nil,
        coordinator: PIMSourceCoordinator? = nil,
        collectionService: PIMCollectionService? = nil,
        offlineQueue: PIMOfflineWriteQueue? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.writeService = writeService
        self.coordinator = coordinator
        self.collectionService = collectionService
        self.offlineQueue = offlineQueue ?? writeService?.offlineWriteQueue
        self.now = now
    }

    /// Whether any offline task writes are queued for replay.
    public var hasPendingWrites: Bool { pendingWriteCount > 0 }

    /// Whether any offline task replay conflicts need user resolution.
    public var hasConflicts: Bool { !conflicts.isEmpty }

    /// Whether a cached task record has a pending offline write queued.
    public func isPendingSync(_ itemID: PIMTask.ID) -> Bool {
        pendingItemIDs.contains(itemID)
    }

    /// Observes changes on the offline write queue so background reconnect
    /// replay refreshes pending badges, conflicts, and browsing state live.
    public func observeOfflineQueueChanges(
        onChange: (@MainActor () async -> Void)? = nil
    ) async {
        guard let offlineQueue else { return }
        await refreshOfflineQueueState()
        for await _ in offlineQueue.changes() {
            await refreshOfflineQueueState()
            if let onChange {
                await onChange()
            }
        }
    }

    /// Refreshes observable pending write counts and conflicts from the queue.
    public func refreshOfflineQueueState() async {
        guard let offlineQueue else {
            pendingWriteCount = 0
            pendingItemIDs = []
            conflicts = []
            return
        }
        let pending = await (try? offlineQueue.allPendingWrites(kind: .tasks)) ?? []
        let activeConflicts = await (try? offlineQueue.allConflicts(kind: .tasks)) ?? []
        pendingWriteCount = pending.count
        pendingItemIDs = Set(pending.map(\.localItemID))
        conflicts = activeConflicts
    }

    /// Replays all queued offline task writes in FIFO order.
    public func replayPendingWrites() async {
        guard let writeService else { return }
        _ = await writeService.replayAllPendingWrites()
        await refreshOfflineQueueState()
    }

    /// Re-enqueues a conflicted offline edit with fresh ETag resolution and
    /// replays its source's queue.
    public func retryConflict(_ conflict: PIMOfflineWriteConflict) async {
        guard let offlineQueue, let writeService else { return }
        _ = try? await offlineQueue.requeueConflict(
            id: conflict.id,
            for: conflict.operation.sourceID
        )
        _ = await writeService.replayPendingWrites(for: conflict.operation.sourceID)
        await refreshOfflineQueueState()
    }

    /// Permanently discards a surfaced offline conflict.
    public func discardConflict(
        _ conflict: PIMOfflineWriteConflict,
        restoringWith syncService: PIMTaskSyncService?
    ) async {
        guard let offlineQueue else { return }
        do {
            try await syncService?.restoreServerCopy(
                discarding: conflict.operation,
                dependents: offlineQueue.dependents(of: conflict.operation)
            )
            try await offlineQueue.discardConflict(
                id: conflict.id,
                for: conflict.operation.sourceID
            )
            lastError = nil
        } catch {
            lastError = String(localized: "The change couldn't be discarded.", bundle: .module)
                .explained(by: error)
        }
        await refreshOfflineQueueState()
    }

    /// Whether task authoring is wired in this session.
    public var canAuthor: Bool { writeService != nil }

    /// Re-runs `load()` on every coordinator source mutation, so a
    /// source's writability change made elsewhere (Settings toggles,
    /// a newly connected source) is reflected while the surface stays
    /// open. Runs until the consuming task is cancelled.
    public func observeSourceChanges() async {
        guard let coordinator else { return }
        for await _ in coordinator.changes() {
            await load()
        }
    }

    /// Refreshes the writable target list from the coordinator and the
    /// cached collections. Cache-only — never contacts a provider.
    public func load() async {
        guard let writeService, let coordinator else {
            targets = []
            return
        }
        do {
            let sources = try await coordinator.allSources()
                .filter { $0.kind == .tasks }
            var resolved: [TaskWriteTarget] = []
            for source in sources
                where source.provider == .google
                || source.provider == .calDAV {
                let collections = await (
                    try? collectionService?.collections(for: source.id)
                ) ?? []
                for collection in collections
                    where collection.sourceID == source.id && collection.kind == .tasks
                    && writeService.canWrite(source: source, collection: collection) {
                    resolved.append(
                        TaskWriteTarget(
                            source: source,
                            collection: collection
                        )
                    )
                }
            }
            targets = resolved
        } catch {
            lastError = String(localized: "Couldn't load your tasks.", bundle: .module).explained(by: error)
        }
        await refreshOfflineQueueState()
    }

    /// The target for a target ID, if it is writable.
    public func target(for targetID: String?) -> TaskWriteTarget? {
        targets.first { $0.id == targetID }
    }

    /// The default target for a new task — the primary collection on
    /// the first writable source, else the first writable target.
    public var defaultTarget: TaskWriteTarget? {
        targets.first { $0.collection.isPrimary }
            ?? targets.first
    }

    /// Whether a cached task can be edited: its source is writable and
    /// its collection resolves to a writable list.
    public func canEdit(_ task: PIMTask) -> Bool {
        originalTarget(for: task) != nil
    }

    // The task move operation works between lists on the same source.
    func availableTargets(for task: PIMTask?) -> [TaskWriteTarget] {
        guard let task else { return targets }
        return targets.filter { $0.source.id == task.sourceID }
    }

    private func originalTarget(for task: PIMTask) -> TaskWriteTarget? {
        targets.first { $0.source.id == task.sourceID && $0.id == task.collectionID }
    }

    // MARK: - Mutations

    /// Creates a task from the draft into its chosen target.
    @discardableResult
    public func create(_ draft: TaskDraft) async throws -> PIMTask {
        isSaving = true
        lastError = nil
        defer { isSaving = false }
        do {
            guard let writeService else {
                throw PIMTaskWriteService.WriteError.unsupportedProvider
            }
            guard let target = target(for: draft.targetID) else {
                throw PIMTaskWriteService.WriteError.notWritable
            }
            let stored = try await writeService.create(
                draft.task(
                    sourceID: target.source.id,
                    collectionID: target.collection.id
                ),
                in: target.collection,
                source: target.source
            )
            lastError = nil
            await refreshOfflineQueueState()
            return stored
        } catch {
            lastError = PIMProblem.saving(String(localized: "Couldn't save the task.", bundle: .module), error)
            await refreshOfflineQueueState()
            throw error
        }
    }

    /// Saves edits to a cached task — including a list change, which
    /// routes through the cross-collection move path.
    @discardableResult
    public func update(_ draft: TaskDraft, for task: PIMTask) async throws -> PIMTask {
        var updated = task
        updated.title = draft.title
        updated.notes = draft.notes.isEmpty ? nil : draft.notes
        updated.due = draft.due
        updated.dueIsDateOnly = draft.resolvedDueIsDateOnly
        updated.status = draft.status
        updated.completedAt = draft.status == .completed ? (task.completedAt ?? now()) : nil
        return try await save(updated, targetID: draft.targetID)
    }

    private func save(_ task: PIMTask, targetID: String?) async throws -> PIMTask {
        isSaving = true
        lastError = nil
        defer { isSaving = false }
        do {
            guard let writeService else {
                throw PIMTaskWriteService.WriteError.unsupportedProvider
            }
            guard let origin = originalTarget(for: task),
                  let target = target(for: targetID), target.source.id == origin.source.id else {
                throw PIMTaskWriteService.WriteError.notWritable
            }
            let result: PIMTask
            if target.id != origin.id {
                result = try await writeService.move(
                    task,
                    to: target.collection,
                    in: origin.collection,
                    source: origin.source
                )
            } else {
                result = try await writeService.update(
                    task,
                    in: origin.collection,
                    source: origin.source
                )
            }
            lastError = nil
            await refreshOfflineQueueState()
            return result
        } catch {
            lastError = PIMProblem.saving(String(localized: "Couldn't save the task.", bundle: .module), error)
            await refreshOfflineQueueState()
            throw error
        }
    }

    /// Deletes a cached task remotely and from the cache.
    public func delete(_ task: PIMTask) async throws {
        isSaving = true
        lastError = nil
        defer { isSaving = false }
        do {
            guard let writeService, let origin = originalTarget(for: task) else {
                throw PIMTaskWriteService.WriteError.notWritable
            }
            try await writeService.delete(
                task,
                in: origin.collection,
                source: origin.source
            )
            lastError = nil
            await refreshOfflineQueueState()
        } catch {
            lastError = PIMProblem.saving(String(localized: "Couldn't delete the task.", bundle: .module), error)
            await refreshOfflineQueueState()
            throw error
        }
    }

    /// Toggles a task's completion — the list row's checkbox action.
    /// Completing stamps completedAt; reopening clears it.
    @discardableResult
    public func toggleCompleted(_ task: PIMTask) async throws -> PIMTask {
        var updated = task
        updated.status = task.isCompleted ? .needsAction : .completed
        updated.completedAt = task.isCompleted ? nil : now()
        return try await save(updated, targetID: task.collectionID)
    }

    /// Reverse only completion, preserving the current record and its write precondition.
    func undoCompletion(of task: PIMTask, restoring previous: PIMTask) async throws -> PIMTask {
        guard task.id == previous.id, canEdit(task) else { throw PIMTaskWriteService.WriteError.notWritable }
        var updated = task
        updated.status = previous.status
        updated.completedAt = previous.completedAt
        return try await save(updated, targetID: task.collectionID)
    }
}
