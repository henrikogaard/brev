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

import BrevBackend
import BrevCalendar
import BrevDesign
import Foundation
import Observation

/// The write seam the editor calls (ADR-0072 #7). PIMEventWriteService
/// conforms; tests substitute a recording double.
public protocol CalendarEventWriting: Sendable {
    /// Whether the source may write into the collection.
    func canWrite(
        source: PIMSource,
        collection: PIMCollection
    ) -> Bool

    /// Creates the event in the collection and returns the stored record.
    @discardableResult
    func create(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent

    /// Creates a replacement on the provider before changing the original.
    func createConfirmed(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent

    /// Replaces the writable fields of a cached event.
    @discardableResult
    func update(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent

    /// Deletes the event remotely and from the cache.
    func delete(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws

    /// Moves an event, or a whole repeating event, to another calendar. Throws and keeps the
    /// original when a part of it would be lost.
    @discardableResult
    func move(
        _ event: PIMEvent,
        from origin: PIMCollection,
        source: PIMSource,
        to target: PIMCollection,
        targetSource: PIMSource
    ) async throws -> PIMEvent

    /// Edits a single occurrence of a recurring series (`RECURRENCE-ID`
    /// exception on CalDAV, concrete instance PATCH on Google Calendar).
    @discardableResult
    func updateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        master: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent

    /// Deletes a single occurrence of a recurring series (`EXDATE` on CalDAV,
    /// concrete instance DELETE on Google Calendar).
    func deleteOccurrence(
        originalStart: Date,
        master: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws

    /// Whether saving the edited series `event` puts changed dates back to match it, or brings back deleted ones.
    /// `split` is the date from which a new series takes over, or `nil` when the series stays one.
    func undoesSingleDates(
        saving event: PIMEvent, from split: Date?, in collection: PIMCollection, source: PIMSource
    ) async -> Bool

    /// Optional persistent offline write queue backing this writer.
    var offlineWriteQueue: PIMOfflineWriteQueue? { get }

    /// Replays queued offline calendar writes for `sourceID` in FIFO order.
    @discardableResult
    func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary

    /// Replays queued offline calendar writes across all calendar sources.
    @discardableResult
    func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary
}

public extension CalendarEventWriting {
    var offlineWriteQueue: PIMOfflineWriteQueue? { nil }

    func undoesSingleDates(
        saving _: PIMEvent, from _: Date?, in _: PIMCollection, source _: PIMSource
    ) async -> Bool {
        false
    }

    /// Writers with an offline queue must explicitly support confirmed creates.
    func createConfirmed(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        guard offlineWriteQueue == nil else { throw PIMEventWriteService.WriteError.unsupportedProvider }
        let saved = try await create(event, in: collection, source: source)
        guard !PIMOfflineWriteOperation.isOfflinePendingKey(saved.providerItemKey) else {
            throw PIMEventWriteService.WriteError.transportFailed
        }
        return saved
    }

    /// A writer that does not copy the whole event cannot move it.
    @discardableResult
    func move(
        _: PIMEvent,
        from _: PIMCollection,
        source _: PIMSource,
        to _: PIMCollection,
        targetSource _: PIMSource
    ) async throws -> PIMEvent {
        throw PIMEventWriteService.WriteError.unsupportedProvider
    }

    @discardableResult
    func updateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        master _: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        var single = exception
        single.recurrenceRule = nil
        single.recurrenceID = originalStart
        return try await update(single, in: collection, source: source)
    }

    func deleteOccurrence(
        originalStart _: Date,
        master: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        try await delete(master, in: collection, source: source)
    }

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

extension PIMEventWriteService: CalendarEventWriting {
    public nonisolated var offlineWriteQueue: PIMOfflineWriteQueue? {
        offlineQueue
    }
}

/// How a change to a repeating series applies (ADR-0072 #7,
/// docs/design/calendar-contacts-tasks.md).
public enum CalendarRecurringEditScope: String, Sendable, CaseIterable {
    /// Apply only to this single occurrence (`EXDATE` / `RECURRENCE-ID`
    /// exception on CalDAV, concrete recurring instance on Google Calendar).
    case thisOccurrence
    /// End the existing series before this occurrence and start a new
    /// one carrying the edits.
    case future
    /// Apply to every occurrence, past and future.
    case series

    /// The confirmation-dialog label for the scope.
    public var title: String {
        switch self {
        case .thisOccurrence:
            String(localized: "This Event Only", bundle: .module)
        case .future:
            String(localized: "This and Future Events", bundle: .module)
        case .series:
            String(localized: "All Events", bundle: .module)
        }
    }
}

/// One writable target the editor offers: a collection plus the source
/// it belongs to, pre-checked for write capability.
public struct CalendarWriteTarget: Sendable, Hashable, Identifiable {
    public let collection: PIMCollection
    public let source: PIMSource

    public var id: PIMCollection.ID { collection.id }

    public init(collection: PIMCollection, source: PIMSource) {
        self.collection = collection
        self.source = source
    }

    /// "Work · henrik@example.com" for the target picker.
    public var title: String {
        collection.displayName + " · " + source.displayName
    }
}

/// Observable owner of event authoring for the Calendar surface
/// (ADR-0072 #7).
///
/// The model resolves writable targets from the browsing model sources
/// and collections, runs create/update/delete through the write seam,
/// and reports failures as displayable text. Views never touch the
/// provider — every mutation goes through the seam and the browsing
/// model reloads afterward.
@Observable
@MainActor
public final class CalendarEditingModel {
    /// Writable collection+source pairs, refreshed on load.
    public private(set) var targets: [CalendarWriteTarget] = []
    /// Whether a mutation is in flight; drives the editor spinner.
    public private(set) var isSaving = false
    /// Last actionable failure, surfaced inline by the editor sheet.
    public private(set) var lastError: String?
    /// Calendar sources whose linked account can offer Drive
    /// attachments (#14) — Gmail API accounts only.
    public private(set) var driveEligibleSourceIDs: Set<PIMSource.ID> = []
    /// Number of queued offline calendar writes waiting for reconnect replay.
    public private(set) var pendingWriteCount = 0
    /// Local record IDs with pending offline writes waiting to sync.
    public private(set) var pendingItemIDs: Set<String> = []
    /// Unresolved offline replay conflicts (e.g. HTTP 412) surfaced for user
    /// retry or discard.
    public private(set) var conflicts: [PIMOfflineWriteConflict] = []

    private let writeService: (any CalendarEventWriting)?
    private let coordinator: PIMSourceCoordinator?
    private let collectionService: PIMCollectionService?
    private let offlineQueue: PIMOfflineWriteQueue?
    private let now: () -> Date
    /// The Drive attachment feature, when the session wires one.
    public let driveFeature: GoogleDriveFeature?

    public init(
        writeService: (any CalendarEventWriting)? = nil,
        coordinator: PIMSourceCoordinator? = nil,
        collectionService: PIMCollectionService? = nil,
        offlineQueue: PIMOfflineWriteQueue? = nil,
        now: @escaping () -> Date = Date.init,
        driveFeature: GoogleDriveFeature? = nil
    ) {
        self.writeService = writeService
        self.coordinator = coordinator
        self.collectionService = collectionService
        self.offlineQueue = offlineQueue ?? writeService?.offlineWriteQueue
        self.now = now
        self.driveFeature = driveFeature
    }

    /// Whether any offline calendar writes are queued for replay.
    public var hasPendingWrites: Bool { pendingWriteCount > 0 }

    /// Whether any offline calendar replay conflicts need user resolution.
    public var hasConflicts: Bool { !conflicts.isEmpty }

    /// Whether a cached event record has a pending offline write queued.
    public func isPendingSync(_ itemID: PIMEvent.ID) -> Bool {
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
        let pending = await (try? offlineQueue.allPendingWrites(kind: .calendar)) ?? []
        let activeConflicts = await (try? offlineQueue.allConflicts(kind: .calendar)) ?? []
        pendingWriteCount = pending.count
        pendingItemIDs = Set(pending.map(\.localItemID))
        conflicts = activeConflicts
    }

    /// Replays all queued offline calendar writes in FIFO order.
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
        restoringWith syncService: PIMEventSyncService?
    ) async {
        guard let offlineQueue else { return }
        do {
            try await syncService?.restoreServerCopy(discarding: conflict.operation)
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

    /// Whether event authoring is wired in this session.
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
                .filter { $0.kind == .calendar }
            var resolved: [CalendarWriteTarget] = []
            for source in sources {
                let collections = await (
                    try? collectionService?.collections(for: source.id)
                ) ?? []
                for collection in collections
                    where collection.sourceID == source.id && collection.kind == .calendar
                    && writeService.canWrite(source: source, collection: collection) {
                    resolved.append(
                        CalendarWriteTarget(
                            collection: collection,
                            source: source
                        )
                    )
                }
            }
            targets = resolved
            // #14: Drive attach is offered only on sources linked to a
            // Gmail API account — the account carries the OAuth grant.
            if let driveFeature {
                var eligible: Set<PIMSource.ID> = []
                for source in sources {
                    if let accountID = source.linkedAccountID,
                       await driveFeature.isEligible(accountID: accountID) {
                        eligible.insert(source.id)
                    }
                }
                driveEligibleSourceIDs = eligible
            } else {
                driveEligibleSourceIDs = []
            }
        } catch {
            lastError = String(localized: "Couldn't load your calendars.", bundle: .module).explained(by: error)
        }
        await refreshOfflineQueueState()
    }

    /// The target for a collection ID, if it is writable.
    public func target(
        for collectionID: PIMCollection.ID?
    ) -> CalendarWriteTarget? {
        targets.first { $0.collection.id == collectionID }
    }

    /// The default target for a new event — the primary collection on
    /// the first writable source, else the first writable collection.
    public var defaultTarget: CalendarWriteTarget? {
        targets.first { $0.collection.isPrimary } ?? targets.first
    }

    /// Whether a cached event can be edited: its source+collection pair
    /// is writable right now.
    public func canEdit(_ event: PIMEvent) -> Bool {
        originalTarget(for: event) != nil
    }

    private func originalTarget(for event: PIMEvent) -> CalendarWriteTarget? {
        guard let target = target(for: event.collectionID),
              target.source.id == event.sourceID,
              target.collection.sourceID == event.sourceID else { return nil }
        return target
    }

    /// Whether the event is part of a repeating series — master or
    /// exception — so the UI asks for a scope before mutating.
    public func needsScopeChoice(for event: PIMEvent) -> Bool {
        event.recurrenceRule != nil || event.recurrenceID != nil
    }

    /// Valid recurring scopes for `event`: a recurring series master offers
    /// all three scopes (single occurrence, this and future, all events); an
    /// already-detached exception applies only to that single occurrence.
    public func availableScopes(
        for event: PIMEvent
    ) -> [CalendarRecurringEditScope] {
        if event.recurrenceRule != nil {
            return [.thisOccurrence, .future, .series]
        }
        if event.recurrenceID != nil {
            return [.thisOccurrence]
        }
        return []
    }

    /// The Gmail API account behind the target collection's source
    /// when Drive attachments are available (#14), else nil.
    public func driveAttachAccountID(
        for collectionID: PIMCollection.ID?
    ) -> BrevAccount.ID? {
        guard driveFeature != nil,
              let source = target(for: collectionID)?.source,
              driveEligibleSourceIDs.contains(source.id)
        else { return nil }
        return source.linkedAccountID
    }

    // MARK: - Mutations

    /// Saves a draft: creates a new event, updates in place, or applies
    /// the recurring scope. Returns the stored record on success.
    @discardableResult
    public func save(
        _ draft: CalendarEventDraft,
        scope: CalendarRecurringEditScope? = nil
    ) async throws -> PIMEvent {
        isSaving = true
        lastError = nil
        defer { isSaving = false }
        do {
            guard writeService != nil else {
                throw PIMEventWriteService.WriteError.unsupportedProvider
            }
            guard let target = target(for: draft.targetCollectionID)
            else {
                throw PIMEventWriteService.WriteError.notWritable
            }
            let saved = try await performSave(
                draft,
                target: target,
                scope: scope
            )
            await refreshOfflineQueueState()
            return saved
        } catch {
            lastError = PIMProblem.saving(String(localized: "Couldn't save the event.", bundle: .module), error)
            await refreshOfflineQueueState()
            throw error
        }
    }

    /// Whether a save puts changed dates of a series back to match it, or brings back deleted ones, so the user can
    /// decide first. A move to another account refuses to lose dates, so that needs no question.
    public func undoesSingleDates(
        saving draft: CalendarEventDraft, scope: CalendarRecurringEditScope?
    ) async -> Bool {
        guard let writeService, scope == .series || scope == .future, let original = draft.originalEvent,
              let origin = originalTarget(for: original), let target = target(for: draft.targetCollectionID)
        else { return false }
        let split = scope == .future ? Self.split(by: draft, in: original) : nil
        guard split != nil || origin.source.id == target.source.id else { return false }
        isSaving = true
        defer { isSaving = false }
        return await writeService.undoesSingleDates(
            saving: Self.wholeSeries(draft).makeEvent(sourceID: origin.source.id, collectionID: origin.collection.id),
            from: split, in: origin.collection, source: origin.source
        )
    }

    /// Deletes a cached event under the requested scope.
    ///
    /// - `.thisOccurrence`: excludes this single occurrence (`EXDATE` on
    ///   CalDAV, instance delete + cancelled marker on Google Calendar).
    /// - `.future`: truncates the master RRULE so the series ends before the
    ///   occurrence the user deleted from. Deletes the series when no earlier
    ///   occurrence is left.
    /// - `.series` (or `nil` for non-recurring events): deletes the record
    ///   outright.
    public func delete(
        _ event: PIMEvent,
        occurrence: PIMEventOccurrence? = nil,
        scope: CalendarRecurringEditScope? = nil
    ) async throws {
        isSaving = true
        lastError = nil
        defer { isSaving = false }
        do {
            guard let writeService else {
                throw PIMEventWriteService.WriteError.unsupportedProvider
            }
            guard let target = originalTarget(for: event) else {
                throw PIMEventWriteService.WriteError.notWritable
            }
            if scope == .thisOccurrence {
                let originalStart = event.recurrenceID
                    ?? occurrence?.originalStart
                    ?? event.start
                    ?? now()
                try await writeService.deleteOccurrence(
                    originalStart: originalStart,
                    master: event,
                    in: target.collection,
                    source: target.source
                )
            } else if scope == .future, let truncated = Self.truncated(
                event,
                before: occurrence?.originalStart ?? event.start ?? now()
            ) {
                _ = try await writeService.update(
                    truncated,
                    in: target.collection,
                    source: target.source
                )
            } else {
                try await writeService.delete(
                    event,
                    in: target.collection,
                    source: target.source
                )
            }
            await refreshOfflineQueueState()
        } catch {
            lastError = PIMProblem.saving(String(localized: "Couldn't delete the event.", bundle: .module), error)
            await refreshOfflineQueueState()
            throw error
        }
    }

    // MARK: - Internals

    private func performSave(
        _ draft: CalendarEventDraft,
        target: CalendarWriteTarget,
        scope: CalendarRecurringEditScope?
    ) async throws -> PIMEvent {
        guard let writeService else {
            throw PIMEventWriteService.WriteError.unsupportedProvider
        }
        if !draft.isEditing {
            return try await writeService.create(
                draft.makeEvent(
                    sourceID: target.source.id,
                    collectionID: target.collection.id
                ),
                in: target.collection,
                source: target.source
            )
        }
        // Validate the origin before any create, update or series split.
        guard let original = draft.originalEvent, let origin = originalTarget(for: original) else {
            throw PIMEventWriteService.WriteError.notWritable
        }
        if scope == .thisOccurrence {
            return try await saveSingleOccurrence(draft, master: original, from: origin, target: target)
        }
        if scope == .future {
            return try await saveFutureScope(draft, from: origin, target: target)
        }
        let effectiveDraft = scope == .series ? Self.wholeSeries(draft) : draft
        // The event goes to the writer with the identity and the stored
        // object it has in its own calendar, so the move can carry over
        // what the draft does not show.
        if origin.id != target.id {
            return try await writeService.move(
                effectiveDraft.makeEvent(
                    sourceID: origin.source.id,
                    collectionID: origin.collection.id
                ),
                from: origin.collection,
                source: origin.source,
                to: target.collection,
                targetSource: target.source
            )
        }
        return try await writeService.update(
            effectiveDraft.makeEvent(
                sourceID: target.source.id,
                collectionID: target.collection.id
            ),
            in: target.collection,
            source: target.source
        )
    }

    /// Saves edits to a single occurrence of a repeating series.
    private func saveSingleOccurrence(
        _ draft: CalendarEventDraft,
        master: PIMEvent,
        from originalTarget: CalendarWriteTarget,
        target: CalendarWriteTarget
    ) async throws -> PIMEvent {
        guard let writeService else {
            throw PIMEventWriteService.WriteError.unsupportedProvider
        }
        let originalStart = draft.occurrenceOriginalStart
            ?? draft.recurrenceID
            ?? master.start
            ?? draft.start
        // Moving a single occurrence to another calendar becomes a standalone
        // create in the target followed by deleting this occurrence from the
        // original series.
        if originalTarget.id != target.id {
            var standalone = draft
            standalone.uid = nil
            standalone.providerItemKey = nil
            standalone.providerVersion = nil
            standalone.recurrenceID = nil
            standalone.rawPayload = nil
            standalone.repeatFrequency = .never
            standalone.recurrenceDescriptor = nil
            standalone.seriesMasterItemKey = nil
            let created = try await writeService.createConfirmed(
                standalone.makeEvent(
                    sourceID: target.source.id,
                    collectionID: target.collection.id
                ),
                in: target.collection,
                source: target.source
            )
            try await writeService.deleteOccurrence(
                originalStart: originalStart,
                master: master,
                in: originalTarget.collection,
                source: originalTarget.source
            )
            return created
        }

        var exception = draft.makeEvent(
            sourceID: target.source.id,
            collectionID: target.collection.id
        )
        exception.recurrenceRule = nil
        exception.recurrenceDescriptor = nil
        exception.recurrenceID = originalStart
        return try await writeService.updateOccurrence(
            exception,
            originalStart: originalStart,
            master: master,
            in: target.collection,
            source: target.source
        )
    }

    /// Confirm the new series before shortening the original. A failed
    /// destination write must leave all future occurrences intact.
    private func saveFutureScope(
        _ draft: CalendarEventDraft,
        from originalTarget: CalendarWriteTarget,
        target: CalendarWriteTarget
    ) async throws -> PIMEvent {
        guard let writeService else {
            throw PIMEventWriteService.WriteError.unsupportedProvider
        }
        guard let master = draft.originalEvent, master.start != nil, let rule = master.recurrenceRule else {
            throw PIMEventWriteService.WriteError.invalidResponse
        }
        guard let splitAnchor = Self.split(by: draft, in: master) else {
            return try await performSave(draft, target: target, scope: .series)
        }
        // New series: same fields, fresh identity — uid and
        // providerItemKey reset so the provider assigns both.
        var newSeries = draft
        newSeries.uid = nil
        newSeries.providerItemKey = nil
        newSeries.providerVersion = nil
        newSeries.recurrenceID = nil
        newSeries.rawPayload = nil
        // COUNT covers the whole series, so the new one gets the repeats that
        // are left. A count changed in the editor applies as entered.
        if let count = rule.count, draft.recurrenceRule?.count == count {
            guard let used = Self.repeatsUsed(before: splitAnchor, in: master) else {
                throw PIMEventWriteService.WriteError.invalidResponse
            }
            newSeries.repeatCount = count - used
        }
        let created = try await writeService.createConfirmed(
            newSeries.makeEvent(
                sourceID: target.source.id,
                collectionID: target.collection.id
            ),
            in: target.collection,
            source: target.source
        )
        if let truncated = Self.truncated(master, before: splitAnchor) {
            _ = try await writeService.update(
                truncated,
                in: originalTarget.collection,
                source: originalTarget.source
            )
        } else {
            try await writeService.delete(
                master,
                in: originalTarget.collection,
                source: originalTarget.source
            )
        }
        return created
    }

    // MARK: - Series boundaries

    /// The draft for All Events. An edit of a later occurrence keeps the first date of the series and changes its time
    /// and length by as much.
    private static func wholeSeries(_ draft: CalendarEventDraft) -> CalendarEventDraft {
        guard let start = draft.originalEvent?.start, let edited = draft.occurrenceOriginalStart, edited != start
        else { return draft }
        var series = draft
        series.start = start.addingTimeInterval(draft.start.timeIntervalSince(edited))
        series.end = series.start.addingTimeInterval(max(0, draft.end.timeIntervalSince(draft.start)))
        return series
    }

    /// The date where This and Future starts a new series. When no earlier date is left, it is `nil` and the
    /// original series changes instead.
    private static func split(by draft: CalendarEventDraft, in master: PIMEvent) -> Date? {
        let anchor = draft.occurrenceOriginalStart ?? draft.start
        guard let start = master.start, lastDay(before: anchor, in: master) >= start else { return nil }
        return anchor
    }

    /// The series ending before `anchor`, or nil when none of its earlier
    /// occurrences is left.
    private static func truncated(_ master: PIMEvent, before anchor: Date) -> PIMEvent? {
        guard let rule = master.recurrenceRule else { return nil }
        let boundary = lastDay(before: anchor, in: master)
        guard hasOccurrences(in: master, through: boundary) else { return nil }
        var truncated = master
        truncated.recurrenceRule = ICSParser.RecurrenceRule(
            frequency: rule.frequency,
            interval: rule.interval,
            count: nil,
            until: boundary,
            byDay: rule.byDay
        )
        return truncated
    }

    /// The inclusive UNTIL that ends a series before `anchor`. Uses the
    /// series' own clock because all-day dates are midnight UTC and this
    /// device can change its clocks on another day.
    private static func lastDay(before anchor: Date, in master: PIMEvent) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        let zone = master.isAllDay ? nil : master.timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
        calendar.timeZone = zone ?? .gmt
        return calendar.date(byAdding: .day, value: -1, to: anchor) ?? anchor
    }

    /// Whether an occurrence up to and including `boundary` is still on the
    /// calendar. An excluded slot is gone, whereas an edited one remains.
    private static func hasOccurrences(in master: PIMEvent, through boundary: Date) -> Bool {
        guard var start = master.start else { return true }
        let end = boundary.addingTimeInterval(1)
        while start < end {
            let next = min(end, start.addingTimeInterval(TimeInterval(PIMOccurrenceProjector.maxIntervalDays) * 86400))
            let projection = PIMOccurrenceProjector.project([master], in: DateInterval(start: start, end: next))
            // Keep a series Brev cannot expand.
            if !projection.occurrences.isEmpty || !projection.incompleteSeries.isEmpty { return true }
            start = next
        }
        return false
    }

    /// How much of COUNT the slots before `anchor` use, excluded and edited
    /// ones included. Nil when `anchor` is not a slot in the series.
    private static func repeatsUsed(before anchor: Date, in master: PIMEvent) -> Int? {
        PIMOccurrenceProjector
            .project([master], in: DateInterval(start: anchor, duration: 1))
            .occurrences.first { $0.originalStart == anchor }?.occurrenceIndex
    }
}
