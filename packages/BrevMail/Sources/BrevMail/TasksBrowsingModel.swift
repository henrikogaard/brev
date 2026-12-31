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

/// Browsing model behind the Tasks surface (ADR-0072, #12).
///
/// Reads the synced cache only — `load()` never issues provider
/// requests, so an offline launch renders the last complete snapshot.
/// Provider traffic happens solely inside `syncNow`, which the
/// user triggers explicitly. One unreadable source cache never blanks
/// the others; the failure surfaces inline while healthy sources keep
/// rendering.
@Observable
@MainActor
public final class TasksBrowsingModel {
    /// A due-date group or a synced task list.
    public struct ListSection: Identifiable, Hashable, Sendable {
        public let id: String
        /// Localized date group, list name or fallback source name.
        public let title: String
        public var tasks: [PIMTask]

        public init(id: String, title: String, tasks: [PIMTask]) {
            self.id = id
            self.title = title
            self.tasks = tasks
        }
    }

    // MARK: - State

    /// Tasks sources known to the coordinator, in coordinator order.
    public private(set) var sources: [PIMSource] = []
    /// Disconnected source IDs whose retained cache may be browsed read-only.
    public private(set) var retainedSourceIDs: [PIMSource.ID] = []
    /// Discovered collections (task lists) per source; empty when
    /// discovery never ran.
    public private(set) var collectionsBySource:
        [PIMSource.ID: [PIMCollection]] = [:] {
        didSet { invalidateFilterMemo() }
    }

    /// All cached tasks across tasks sources.
    public private(set) var tasks: [PIMTask] = [] {
        didSet { invalidateTasksMemo() }
    }

    public private(set) var isLoading = false
    /// Inline error text for the last failed load or sync pass.
    public private(set) var lastError: String?
    /// Sources currently running a Sync Now pass.
    public private(set) var syncingSourceIDs: Set<PIMSource.ID> = []

    /// Local-only query over the cached task fields.
    public var searchText = "" {
        didSet { invalidateFilterMemo() }
    }

    /// Task-list filter — nil shows every visible collection.
    public var selectedCollectionID: PIMCollection.ID? {
        didSet { invalidateFilterMemo() }
    }

    /// Selection shared between the list and the detail pane. A changed occurrence of a
    /// repeating task has an identity of its own here, see `task(id:)`.
    public var selectedTaskID: PIMTask.ID?
    /// Whether completed/cancelled tasks render in the list.
    public var showsCompleted = true {
        didSet { invalidateFilterMemo() }
    }

    /// Date grouping is the default. List grouping keeps the provider's order.
    var groupsByList = false {
        didSet { memoizedSections = nil }
    }

    /// One-line notice when a brev://task deep link names a record
    /// that is no longer in the cache.
    public private(set) var deepLinkNotice: String?

    private let coordinator: PIMSourceCoordinator?
    private let collectionService: PIMCollectionService?
    let taskSyncService: PIMTaskSyncService?
    private let now: () -> Date
    /// Whether load() finished at least once — deep links ensure the
    /// cache is loaded before they reveal so a cold window cannot
    /// report a miss on data it never read.
    private var didLoad = false

    @ObservationIgnored private var memoizedVisibleTasks: [PIMTask]?
    @ObservationIgnored private var memoizedSections: (
        dayStart: Date,
        calendarID: Calendar.Identifier,
        timeZoneID: String,
        sections: [ListSection]
    )?
    @ObservationIgnored private var memoizedTasksByRowID: [PIMTask.ID: PIMTask]?
    @ObservationIgnored private var memoizedTasksByID: [PIMTask.ID: PIMTask]?
    @ObservationIgnored private var memoizedLastSyncAt: Date??

    private func invalidateFilterMemo() {
        memoizedVisibleTasks = nil
        memoizedSections = nil
    }

    private func invalidateTasksMemo() {
        invalidateFilterMemo()
        memoizedTasksByRowID = nil
        memoizedTasksByID = nil
        memoizedLastSyncAt = nil
    }

    /// - Parameters:
    ///   - coordinator: Source registry; nil in sessions without PIM.
    ///   - collectionService: Collection cache for visibility + lists.
    ///   - taskSyncService: Task cache and Sync Now owner.
    ///   - now: Clock, injected for tests.
    public init(
        coordinator: PIMSourceCoordinator? = nil,
        collectionService: PIMCollectionService? = nil,
        taskSyncService: PIMTaskSyncService? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.collectionService = collectionService
        self.taskSyncService = taskSyncService
        self.now = now
    }

    // MARK: - Derived state

    /// Tasks the list shows: hidden collections excluded, the list
    /// filter and search applied, completed entries dropped when the
    /// toggle is off. Provider ordering (position) is preserved by the
    /// sync service's sort; unordered tasks fall back to title.
    public var visibleTasks: [PIMTask] {
        _ = tasks
        _ = collectionsBySource
        _ = selectedCollectionID
        _ = showsCompleted
        _ = searchText
        if let cached = memoizedVisibleTasks {
            return cached
        }
        let hiddenCollectionIDs = Set(
            collectionsBySource.values.flatMap { $0 }
                .filter { !$0.isVisible }
                .map(\.id)
        )
        let computed = tasks.filter { task in
            if hiddenCollectionIDs.contains(task.collectionID) {
                return false
            }
            if let selectedCollectionID,
               task.collectionID != selectedCollectionID {
                return false
            }
            if !showsCompleted, task.isCompleted {
                return false
            }
            return Self.matches(task, query: searchText)
        }
        memoizedVisibleTasks = computed
        return computed
    }

    /// Sections after applying the current list, completion and search filters.
    public var sections: [ListSection] {
        sections(at: now(), calendar: .current)
    }

    func sections(at date: Date, calendar: Calendar) -> [ListSection] {
        _ = groupsByList
        let visible = visibleTasks
        let dayStart = calendar.startOfDay(for: date)
        if let cached = memoizedSections,
           cached.dayStart == dayStart,
           cached.calendarID == calendar.identifier,
           cached.timeZoneID == calendar.timeZone.identifier {
            return cached.sections
        }
        let built: [ListSection]
        if groupsByList {
            built = listSections(visible)
        } else {
            let groups = Dictionary(grouping: visible) {
                TaskRowPresentation.dueGroup(for: $0, now: date, calendar: calendar)
            }
            built = TaskRowPresentation.DueGroup.allCases.compactMap { group in
                guard var tasks = groups[group] else { return nil }
                if group == .today || group == .upcoming {
                    // Resolve floating days once per task, outside the sort comparator.
                    tasks = tasks.map { ($0, TaskDraft.initialPickerDueDate(for: $0, calendar: calendar)) }
                        .sorted { $0.1 < $1.1 }.map(\.0)
                }
                return ListSection(id: group.rawValue, title: group.title, tasks: tasks)
            }
        }
        memoizedSections = (dayStart, calendar.identifier, calendar.timeZone.identifier, built)
        return built
    }

    private func listSections(_ visible: [PIMTask]) -> [ListSection] {
        Dictionary(grouping: visible, by: \.collectionID).compactMap { id, tasks -> ListSection? in
            guard let first = tasks.first else { return nil }
            let ordered = tasks.sorted {
                ($0.position ?? "\u{7FFF}").localizedStandardCompare($1.position ?? "\u{7FFF}") == .orderedAscending
            }
            return ListSection(id: id, title: listTitle(for: first), tasks: ordered)
        }.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    /// The most recent cache write across loaded tasks — the
    /// "Updated" label's timestamp. Nil when the cache is empty.
    public var lastSyncAt: Date? {
        _ = tasks
        if let cached = memoizedLastSyncAt {
            return cached
        }
        let computed = tasks.map(\.syncedAt).max()
        memoizedLastSyncAt = .some(computed)
        return computed
    }

    /// Sources whose cached data may be stale — failed, needs
    /// reauthentication, or disconnected while the cache stays readable
    /// (ADR-0072 kept-cache contract).
    public var staleSources: [PIMSource] {
        sources.filter {
            switch $0.status {
            case .failed, .authenticationRequired, .disconnected:
                true
            case .connecting, .ready, .syncing, .permissionLimited:
                false
            }
        }
    }

    /// Whether any tasks source exists — drives the empty state that
    /// points at Settings rather than a bare "no tasks".
    public var hasSources: Bool {
        !sources.isEmpty || hasRetainedCache
    }

    /// Whether at least one disconnected cache is available for browsing.
    public var hasRetainedCache: Bool {
        !retainedSourceIDs.isEmpty
    }

    /// Whether Sync Now can run for a source in this session — the
    /// service exists and the source sits in a syncable status.
    public func canSyncNow(_ source: PIMSource) -> Bool {
        taskSyncService != nil
            && [
                PIMSourceStatus.ready, .syncing, .permissionLimited, .failed
            ].contains(source.status)
    }

    /// The cached record behind a selection or a link, if it still exists. A link names
    /// the whole repeating task, while the list can also select one changed occurrence.
    public func task(id: PIMTask.ID?) -> PIMTask? {
        guard let id else { return nil }
        _ = tasks
        if let byRowID = memoizedTasksByRowID, let byID = memoizedTasksByID {
            return byRowID[id] ?? byID[id]
        }
        let builtByRowID = Dictionary(tasks.map { ($0.rowID, $0) }, uniquingKeysWith: { first, _ in first })
        let builtByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        memoizedTasksByRowID = builtByRowID
        memoizedTasksByID = builtByID
        return builtByRowID[id] ?? builtByID[id]
    }

    /// The collection a task belongs to, for provenance on detail.
    public func collection(for task: PIMTask) -> PIMCollection? {
        let collections = collectionsBySource[task.sourceID] ?? []
        return collections.first { $0.id == task.collectionID }
    }

    /// The source a task belongs to, for provenance on detail.
    public func source(for task: PIMTask) -> PIMSource? {
        sources.first { $0.id == task.sourceID }
    }

    /// Every discovered collection across tasks sources — the list
    /// filter's options.
    public var allCollections: [PIMCollection] {
        collectionsBySource.values.flatMap { $0 }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare(
                    $1.displayName
                ) == .orderedAscending
            }
    }

    // MARK: - Change observation

    /// Re-runs `load()` on every coordinator source mutation, so a
    /// source connected (or removed) while this surface is open appears
    /// without reopening the window. Runs until the consuming task is
    /// cancelled; call from `.task`.
    public func observeSourceChanges() async {
        guard let coordinator else { return }
        for await _ in coordinator.changes() {
            await load()
        }
    }

    // MARK: - Loading

    /// Loads sources, collections, and the cached tasks. Cache-only —
    /// never contacts a provider.
    public func load() async {
        isLoading = true
        defer {
            isLoading = false
            didLoad = true
        }
        do {
            sources = try await coordinator?.allSources()
                .filter { $0.kind == .tasks } ?? []
        } catch {
            lastError = String(localized: "Couldn't load your tasks.", bundle: .module).explained(by: error)
            return
        }
        if let coordinator {
            await retainedSourceIDs =
                (try? coordinator.retainedSourceIDs(for: .tasks)) ?? []
        } else {
            retainedSourceIDs = []
        }
        await loadCollections()
        await loadTasks()
        reconcileSelection()
    }

    // MARK: - Deep links

    /// Hides the notice about a link that could not be opened. Following
    /// another link also clears it.
    public func dismissDeepLinkNotice() {
        deepLinkNotice = nil
    }

    /// Reveals the task a brev://task link names.
    ///
    /// Ensures the cache has loaded at least once, then clears the
    /// search/list filters so the record is visible and selects it.
    /// A record that left the cache fails safe: the selection clears
    /// and an inline notice explains the miss.
    public func revealTask(id: PIMTask.ID) async {
        if !didLoad { await load() }
        guard let task = task(id: id) else {
            selectedTaskID = nil
            deepLinkNotice = String(
                localized:
                "This task is no longer in Brev. It may have been deleted, or its list removed.",
                bundle: .module
            )
            return
        }
        deepLinkNotice = nil
        searchText = ""
        selectedCollectionID = nil
        showsCompleted = true
        selectedTaskID = task.rowID
    }

    private func loadCollections() async {
        guard let collectionService else {
            collectionsBySource = [:]
            return
        }
        var map: [PIMSource.ID: [PIMCollection]] = [:]
        for sourceID in cacheSourceIDs {
            // A store read failure must not blank the source — its rows
            // render without list metadata instead.
            await map[sourceID] =
                (try? collectionService.collections(for: sourceID))
                    ?? []
        }
        collectionsBySource = map
        // A group or list that was hidden or removed can't stay chosen.
        if let selectedCollectionID,
           !map.values.joined().contains(where: { $0.id == selectedCollectionID && $0.isVisible }) {
            self.selectedCollectionID = nil
        }
    }

    private func loadTasks() async {
        guard let taskSyncService else {
            tasks = []
            return
        }
        var all: [PIMTask] = []
        var failedSources: [String] = []
        for sourceID in cacheSourceIDs {
            do {
                try await all.append(
                    contentsOf: taskSyncService.tasks(for: sourceID)
                )
            } catch {
                // One unreadable cache must not blank the others.
                failedSources.append(sourceName(for: sourceID))
            }
        }
        tasks = all
        if failedSources.isEmpty {
            lastError = nil
        } else {
            lastError = String(
                localized:
                "Couldn't read what is saved for \(failedSources.formatted(.list(type: .and))).",
                bundle: .module
            )
        }
    }

    // MARK: - Sync

    /// User-initiated sync for one tasks source; reloads the cache
    /// afterward so the list reflects the fresh snapshot.
    public func syncNow(sourceID: PIMSource.ID) async {
        await sync([sourceID])
    }

    private func sync(_ requestedIDs: [PIMSource.ID]) async {
        guard let taskSyncService else { return }
        let sourceIDs = requestedIDs.filter { id in
            sources.contains { $0.id == id } && !syncingSourceIDs.contains(id)
        }
        guard !sourceIDs.isEmpty else { return }
        syncingSourceIDs.formUnion(sourceIDs)
        var unfinished = Set(sourceIDs)
        defer { syncingSourceIDs.subtract(unfinished) }
        let reasons = await PIMSyncPass.run(sourceIDs) { [collectionService] sourceID in
            try await collectionService?.retryMissingDiscovery(for: sourceID)
            return try await taskSyncService.syncNow(sourceID: sourceID).failures.first?.message
        } finished: { sourceID in
            // The last one stays marked until its items are shown.
            guard unfinished.count > 1 else { return }
            unfinished.remove(sourceID)
            syncingSourceIDs.remove(sourceID)
        }
        // Reloading clears `lastError`, so the reasons come after it.
        await load()
        let failures = sourceIDs.compactMap { id -> String? in
            guard let reason = reasons[id], let source = sources.first(where: { $0.id == id }) else { return nil }
            return PIMProblem.unsavedSyncFailure(of: source, reason: reason)
        }
        if !failures.isEmpty { lastError = failures.joined(separator: "\n") }
    }

    /// Whether any source can run a Sync Now pass right now.
    public var canSyncAny: Bool {
        sources.contains { canSyncNow($0) }
    }

    /// Syncs every syncable source — the toolbar's single Sync action.
    /// The cache is reloaded once, after the last source.
    public func syncAll() async {
        await sync(sources.filter(canSyncNow).map(\.id))
    }

    var cacheSourceIDs: [PIMSource.ID] {
        var ids = sources.map(\.id)
        for id in retainedSourceIDs where !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    func sourceName(for sourceID: PIMSource.ID) -> String {
        sources.first { $0.id == sourceID }?.displayName
            ?? String(localized: "Not connected", bundle: .module)
    }

    // MARK: - Helpers

    func listTitle(for task: PIMTask) -> String {
        collection(for: task)?.displayName ?? sourceName(for: task.sourceID)
    }

    /// Keep notes searchable even though they only appear in the detail pane.
    static func matches(_ task: PIMTask, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return (task.title ?? "")
            .localizedCaseInsensitiveContains(needle)
            || (task.notes ?? "")
            .localizedCaseInsensitiveContains(needle)
    }

    // MARK: - Selection

    /// Drops a stale selection after reloads; never auto-selects — the
    /// detail pane shows a placeholder until the user picks a task.
    private func reconcileSelection() {
        if task(id: selectedTaskID) == nil {
            selectedTaskID = nil
        }
    }
}
