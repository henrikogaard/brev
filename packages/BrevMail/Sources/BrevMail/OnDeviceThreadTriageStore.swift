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

import BrevAI
import BrevBackend
import Foundation
import Observation

/// Precomputed per-thread header groups and fingerprints for O(1) message-list row lookups.
public struct ProactiveTriageThreadIndex: Equatable, Sendable {
    /// Empty index used before headers load.
    public static let empty = ProactiveTriageThreadIndex(
        headersByCacheKey: [:],
        headerFingerprintByCacheKey: [:]
    )

    public let headersByCacheKey: [String: [MessageHeader]]
    public let headerFingerprintByCacheKey: [String: String]

    /// Builds an O(N) thread index for a single account's loaded headers, excluding Trash and Spam messages.
    public static func build(
        accountID: BrevAccount.ID,
        headers: [MessageHeader],
        folder: Folder?,
        allFolders: [Folder]
    ) -> ProactiveTriageThreadIndex {
        let eligible = OnDeviceThreadTriageStore.eligibleHeaders(
            from: headers,
            folder: folder,
            allFolders: allFolders
        )
        guard !eligible.isEmpty else { return .empty }

        var grouped: [String: [MessageHeader]] = [:]
        grouped.reserveCapacity(eligible.count)
        for header in eligible {
            let key = OnDeviceThreadTriageStore.cacheKey(accountID: accountID, header: header)
            grouped[key, default: []].append(header)
        }

        var sortedGroups: [String: [MessageHeader]] = [:]
        var fingerprints: [String: String] = [:]
        sortedGroups.reserveCapacity(grouped.count)
        fingerprints.reserveCapacity(grouped.count)

        for (key, group) in grouped {
            let ordered = OnDeviceThreadTriageStore.sortedChronologically(group)
            sortedGroups[key] = ordered
            fingerprints[key] = OnDeviceThreadTriageStore.headerFingerprint(forOrderedHeaders: ordered)
        }

        return ProactiveTriageThreadIndex(
            headersByCacheKey: sortedGroups,
            headerFingerprintByCacheKey: fingerprints
        )
    }

    /// Builds an O(N) thread index for unified multi-account items, excluding Trash and Spam messages.
    static func build(
        items: [UnifiedInboxItem],
        excludedFolderIDsByAccountID: [BrevAccount.ID: Set<Folder.ID>]
    ) -> ProactiveTriageThreadIndex {
        guard !items.isEmpty else { return .empty }

        var grouped: [String: [MessageHeader]] = [:]
        grouped.reserveCapacity(items.count)
        for item in items {
            if OnDeviceThreadTriageStore.isExcludedFolder(item.folder) {
                continue
            }
            if let excluded = excludedFolderIDsByAccountID[item.sourceID.accountID],
               excluded.contains(item.header.folderID) {
                continue
            }
            let key = OnDeviceThreadTriageStore.cacheKey(
                accountID: item.sourceID.accountID,
                header: item.header
            )
            grouped[key, default: []].append(item.header)
        }

        var sortedGroups: [String: [MessageHeader]] = [:]
        var fingerprints: [String: String] = [:]
        sortedGroups.reserveCapacity(grouped.count)
        fingerprints.reserveCapacity(grouped.count)

        for (key, group) in grouped {
            let ordered = OnDeviceThreadTriageStore.sortedChronologically(group)
            sortedGroups[key] = ordered
            fingerprints[key] = OnDeviceThreadTriageStore.headerFingerprint(forOrderedHeaders: ordered)
        }

        return ProactiveTriageThreadIndex(
            headersByCacheKey: sortedGroups,
            headerFingerprintByCacheKey: fingerprints
        )
    }

    /// Returns the precomputed chronological thread headers for `cacheKey`, falling back to `[fallback]`.
    public func headers(for cacheKey: String, fallback: MessageHeader) -> [MessageHeader] {
        headersByCacheKey[cacheKey] ?? [fallback]
    }

    /// Returns the precomputed header-only fingerprint for `cacheKey`, falling back to `fallback`.
    public func headerFingerprint(for cacheKey: String, fallback: MessageHeader) -> String {
        headerFingerprintByCacheKey[cacheKey]
            ?? OnDeviceThreadTriageStore.headerFingerprint(for: [fallback])
    }
}

/// Selects the bounded batch of visible/filtered rows around the active scroll viewport.
public enum ProactiveTriageVisibleWindow {
    /// Default maximum visible-window threads scheduled per batch.
    public static let defaultMaxBatchSize = 15

    /// Selects up to `maxBatchSize` unique-thread items from `filteredItems` centered on
    /// `visibleIDs`, advancing as the user scrolls and skipping hidden/filtered-out rows.
    public static func selectBatch<Item>(
        from filteredItems: [Item],
        visibleIDs: Set<String>,
        itemID: (Item) -> String,
        cacheKey: (Item) -> String,
        maxBatchSize: Int = defaultMaxBatchSize
    ) -> [Item] {
        guard maxBatchSize > 0, !filteredItems.isEmpty else { return [] }

        let matching = visibleIDs.isEmpty ? [] : filteredItems.indices.filter { visibleIDs.contains(itemID(filteredItems[$0])) }
        return select(from: filteredItems, matching: matching, eligible: { _ in true },
                      cacheKey: cacheKey, maxBatchSize: maxBatchSize)
    }

    /// The normal list projection already indexes row IDs. Look up just the
    /// realized cells, then walk only as far as the bounded batch needs.
    static func indexedBatch<Item>(
        from items: [Item],
        visibleIDs: Set<String>,
        position: (String) -> Int?,
        eligible: (Item) -> Bool = { _ in true },
        cacheKey: (Item) -> String,
        maxBatchSize: Int = defaultMaxBatchSize
    ) -> [Item] {
        guard maxBatchSize > 0, !items.isEmpty else { return [] }
        let matching = visibleIDs.compactMap(position).filter { items.indices.contains($0) && eligible(items[$0]) }.sorted()
        return select(from: items, matching: matching, eligible: eligible, cacheKey: cacheKey, maxBatchSize: maxBatchSize)
    }

    private static func select<Item>(
        from items: [Item], matching: [Int], eligible: (Item) -> Bool, cacheKey: (Item) -> String, maxBatchSize: Int
    ) -> [Item] {
        var seenKeys = Set<String>()
        var selected: [Item] = []
        selected.reserveCapacity(min(maxBatchSize, items.count))
        func append(_ indices: some Sequence<Int>) {
            for index in indices {
                let item = items[index]
                guard eligible(item), seenKeys.insert(cacheKey(item)).inserted else { continue }
                selected.append(item)
                if selected.count == maxBatchSize { return }
            }
        }
        if let first = matching.first, let last = matching.last {
            append(matching)
            if selected.count < maxBatchSize { append((last + 1) ..< items.count) }
            if selected.count < maxBatchSize { append((0 ..< first).reversed()) }
        } else {
            append(items.indices)
        }
        return selected
    }

    /// Deterministic task key combining selected cache keys and their thread fingerprints so
    /// scrolling or paging in older replies automatically re-triggers triage.
    public static func taskKey(
        prefix: String,
        selectedKeysAndFingerprints: [(cacheKey: String, headerFingerprint: String)]
    ) -> String {
        let entries = selectedKeysAndFingerprints
            .map { "\($0.cacheKey)=\($0.headerFingerprint)" }
            .joined(separator: ",")
        return "\(prefix)|\(entries)"
    }
}

/// One thread item scheduled by a list viewport owner for background on-device triage.
public struct ProactiveTriageScheduledItem {
    /// Owning account identifier used to scope triage cache keys.
    public let accountID: BrevAccount.ID
    /// Loaded headers belonging to the thread.
    public let headers: [MessageHeader]
    /// Current folder displaying the thread, if known.
    public let folder: Folder?
    /// All folders for `accountID` so Trash and Spam messages in the thread can be excluded.
    public let allFolders: [Folder]
    /// Account-scoped AI backend evaluated against the zero-network locality gate.
    public let backend: any AIBackend
    /// Optional cache-only body provider (never performs network fetches).
    public let cachedBodyProvider: (any CachedMessageBodyProviding)?
    /// Optional mailbox source identifier passed to `cachedBodyProvider`.
    public let sourceID: MailSourceID?

    /// Creates a scheduled triage item for a single visible thread.
    public init(
        accountID: BrevAccount.ID,
        headers: [MessageHeader],
        folder: Folder?,
        allFolders: [Folder] = [],
        backend: any AIBackend,
        cachedBodyProvider: (any CachedMessageBodyProviding)? = nil,
        sourceID: MailSourceID? = nil
    ) {
        self.accountID = accountID
        self.headers = headers
        self.folder = folder
        self.allFolders = allFolders
        self.backend = backend
        self.cachedBodyProvider = cachedBodyProvider
        self.sourceID = sourceID
    }
}

/// Unobserved viewport tracker held by list views so row `.onAppear`/`.onDisappear`
/// scroll updates never invalidate SwiftUI `body` passes, while still advancing
/// proactive triage via a debounced callback when enabled.
@MainActor
final class ProactiveTriageViewportTracker {
    private(set) var visibleIDs: Set<String> = []
    private var debounceTask: Task<Void, Never>?

    func rowAppeared(_ id: String, onSchedule: (() -> Void)?) {
        let inserted = visibleIDs.insert(id).inserted
        guard inserted, let onSchedule else { return }
        scheduleDebounced(onSchedule)
    }

    func rowDisappeared(_ id: String, onSchedule: (() -> Void)?) {
        let removed = visibleIDs.remove(id) != nil
        guard removed, let onSchedule else { return }
        scheduleDebounced(onSchedule)
    }

    func reset() {
        debounceTask?.cancel()
        debounceTask = nil
        visibleIDs.removeAll()
    }

    func cancelPending() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleDebounced(_ onSchedule: @escaping () -> Void) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, self != nil else { return }
            onSchedule()
        }
    }
}

/// Main-actor observable local cache and scheduler for opt-in proactive on-device triage.
///
/// Enforces two hard privacy gates before reading cached bodies or running inference:
/// 1. `AIWriterSettings.isProactiveOnDeviceTriageAvailable` must be `true`, and
/// 2. the account's resolved `AIBackend.isOnDeviceZeroNetwork` must be `true`.
///
/// Never triggers network body fetches; reads strictly from already-loaded headers and
/// optional `CachedMessageBodyProviding` caches. Observes `UserDefaults.didChangeNotification`
/// so turning off AI or proactive triage immediately cancels queued work and wipes cached
/// insights even when no mailbox view is mounted.
@MainActor
@Observable
private final class ThreadTriageInsightSlot {
    var insight: ThreadTriageInsight?
    var headerFingerprint: String?
}

@MainActor
@Observable
public final class OnDeviceThreadTriageStore {
    /// Cached insights keyed by `cacheKey(accountID:header:)`, bounded by `maxCacheEntries`.
    public private(set) var insightsByKey: [String: ThreadTriageInsight] = [:]

    /// Whether at least one insight is cached. List rows check this before touching
    /// `insightsByKey` so empty stores avoid per-row dictionary/fingerprint work while
    /// still invalidating when the first insight arrives.
    public private(set) var hasCachedInsights = false

    @ObservationIgnored
    private var insightSlotsByKey: [String: ThreadTriageInsightSlot] = [:]

    @ObservationIgnored
    private let engine: ProactiveOnDeviceTriageEngine

    @ObservationIgnored
    private let maxCacheEntries: Int

    @ObservationIgnored
    private let observedDefaults: UserDefaults?

    @ObservationIgnored
    private var defaultsObserver: NSObjectProtocol?

    private struct ScheduledTaskEntry {
        let token: UUID
        let fingerprint: String
        let task: Task<Void, Never>
        var needsBodyUpgradeRecheck = false
    }

    @ObservationIgnored
    private var headerFingerprintByKey: [String: String] = [:]

    @ObservationIgnored
    private var hasFullBodyCoverageByKey: [String: Bool] = [:]

    @ObservationIgnored
    private var accessTickByKey: [String: UInt64] = [:]

    @ObservationIgnored
    private var nextAccessTick: UInt64 = 0

    @ObservationIgnored
    private var activeTasksByOwner: [String: [String: ScheduledTaskEntry]] = [:]

    /// Creates a store backed by the given proactive on-device triage engine.
    ///
    /// - Parameters:
    ///   - engine: Actor enforcing concurrency, redaction, and zero-network privacy gates.
    ///   - maxCacheEntries: Maximum insights retained in `insightsByKey` (LRU evicted).
    ///   - defaults: `UserDefaults` observed for immediate opt-out invalidation even when no views are mounted.
    public init(
        engine: ProactiveOnDeviceTriageEngine = ProactiveOnDeviceTriageEngine(),
        maxCacheEntries: Int = ProactiveOnDeviceTriageEngine.defaultMaxCacheEntries,
        defaults: UserDefaults? = .standard
    ) {
        self.engine = engine
        self.maxCacheEntries = max(1, maxCacheEntries)
        observedDefaults = defaults

        if let defaults {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleObservedDefaultsChange()
                }
            }
        }
    }

    deinit {
        if let observer = defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func handleObservedDefaultsChange() {
        guard let observedDefaults else { return }
        guard hasCachedInsights || !activeTasksByOwner.isEmpty else { return }
        let liveSettings = AIWriterSettings.load(from: observedDefaults)
        if !liveSettings.isProactiveOnDeviceTriageAvailable {
            clearAll()
        }
    }

    private func resolveLiveSettings(
        fallback: AIWriterSettings,
        overrideProvider: (() -> AIWriterSettings)?
    ) -> AIWriterSettings {
        if let overrideProvider {
            return overrideProvider()
        }
        if let observedDefaults {
            return AIWriterSettings.load(from: observedDefaults)
        }
        return fallback
    }

    /// Account-scoped cache key preventing collisions across accounts.
    public nonisolated static func cacheKey(
        accountID: BrevAccount.ID,
        header: MessageHeader
    ) -> String {
        let threadKey = header.threadID.isEmpty ? header.id : header.threadID
        return "\(accountID)|\(threadKey)"
    }

    /// Sorts headers deterministically oldest → newest.
    public nonisolated static func sortedChronologically(_ headers: [MessageHeader]) -> [MessageHeader] {
        headers.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.id < $1.id
        }
    }

    /// Returns folder IDs for every Trash or Spam folder in `folders`.
    public nonisolated static func excludedFolderIDs(from folders: [Folder]) -> Set<Folder.ID> {
        Set(folders.filter { isExcludedFolder($0) }.map(\.id))
    }

    /// Filters out messages belonging to Trash or Spam across the entire conversation.
    public nonisolated static func eligibleHeaders(
        from headers: [MessageHeader],
        folder: Folder?,
        allFolders: [Folder] = []
    ) -> [MessageHeader] {
        if isExcludedFolder(folder) {
            return []
        }
        let excludedIDs = excludedFolderIDs(from: allFolders)
        guard !excludedIDs.isEmpty else { return headers }
        return headers.filter { !excludedIDs.contains($0.folderID) }
    }

    /// Header-only deterministic fingerprint invalidated when messages are added or updated.
    public nonisolated static func headerFingerprint(for headers: [MessageHeader]) -> String {
        headerFingerprint(forOrderedHeaders: sortedChronologically(headers))
    }

    /// Header-only deterministic fingerprint for already chronologically sorted headers.
    public nonisolated static func headerFingerprint(forOrderedHeaders ordered: [MessageHeader]) -> String {
        ordered
            .map { "\($0.id)|\($0.date.timeIntervalSinceReferenceDate)|\($0.subject.count)|\($0.snippet.count)" }
            .joined(separator: ";")
    }

    /// Cache-only body revision token for the selected newest-message window.
    public nonisolated static func bodyRevision(
        for recentOrderedHeaders: [MessageHeader],
        cachedBodies: [MessageHeader.ID: MessageBody]
    ) -> String {
        recentOrderedHeaders.map { header in
            guard let body = cachedBodies[header.id] else {
                return "\(header.id):0"
            }
            let text = cachedPlainText(for: body, fallbackSnippet: "")
            guard !text.isEmpty else { return "\(header.id):0" }
            let hash = fnv1a64(text)
            return "\(header.id):\(text.utf8.count):\(String(hash, radix: 16))"
        }.joined(separator: ",")
    }

    /// Deterministic fingerprint combining header state and cache-only body availability/revision.
    public nonisolated static func sourceFingerprint(
        for headers: [MessageHeader],
        cachedBodies: [MessageHeader.ID: MessageBody] = [:]
    ) -> String {
        let ordered = sortedChronologically(headers)
        let headerFP = headerFingerprint(forOrderedHeaders: ordered)
        let recentWindow = Array(ordered.suffix(ProactiveOnDeviceTriageEngine.maxMessagesPerThread))
        let bodyRev = bodyRevision(for: recentWindow, cachedBodies: cachedBodies)
        return "\(headerFP)|b:\(bodyRev)"
    }

    /// Trash and Spam folders are always excluded from proactive triage.
    public nonisolated static func isExcludedFolder(_ folder: Folder?) -> Bool {
        guard let role = folder?.role else { return false }
        return role == .trash || role == .spam
    }

    /// Returns a cached insight only if its full fingerprint (headers + body revision) matches.
    public func cachedInsight(
        for key: String,
        sourceFingerprint: String
    ) -> ThreadTriageInsight? {
        guard hasCachedInsights,
              let existing = insightsByKey[key],
              existing.sourceFingerprint == sourceFingerprint
        else { return nil }
        touchLRU(key)
        return existing
    }

    /// Returns a cached insight whose header fingerprint matches, allowing list rows and
    /// headers to display upgraded full-body summaries synchronously while still invalidating
    /// immediately whenever a message is added or updated.
    public func cachedInsight(
        for key: String,
        matchingHeaderFingerprint headerFingerprint: String
    ) -> ThreadTriageInsight? {
        guard let existing = insightForDisplay(
            for: key,
            matchingHeaderFingerprint: headerFingerprint
        ) else { return nil }
        touchLRU(key)
        return existing
    }

    /// Pure read-only lookup for SwiftUI `body` rendering: never mutates LRU state
    /// and observes only a per-thread `InsightSlot` so completing one thread's triage
    /// never invalidates sibling rows in the message list.
    public func insightForDisplay(
        for key: String,
        matchingHeaderFingerprint headerFingerprint: String
    ) -> ThreadTriageInsight? {
        let slot = displaySlot(for: key)
        guard let existing = slot.insight else { return nil }
        if let storedHeaderFP = slot.headerFingerprint {
            guard storedHeaderFP == headerFingerprint else { return nil }
        } else {
            guard existing.sourceFingerprint == headerFingerprint
                || existing.sourceFingerprint.hasPrefix("\(headerFingerprint)|b:")
            else { return nil }
        }
        return existing
    }

    private func displaySlot(for key: String) -> ThreadTriageInsightSlot {
        if let existing = insightSlotsByKey[key] {
            return existing
        }
        if insightSlotsByKey.count >= max(maxCacheEntries * 4, 256) {
            insightSlotsByKey = insightSlotsByKey.filter { $0.value.insight != nil }
        }
        let slot = ThreadTriageInsightSlot()
        insightSlotsByKey[key] = slot
        return slot
    }

    /// Cancels all queued list-triage tasks owned by a specific viewport owner without disturbing other owners.
    public func cancelScheduledTasks(forOwner ownerID: String) {
        guard let ownerTasks = activeTasksByOwner.removeValue(forKey: ownerID) else { return }
        for entry in ownerTasks.values {
            entry.task.cancel()
        }
    }

    /// Cancels all active triage tasks and wipes cached insights immediately.
    public func clearAll() {
        for ownerTasks in activeTasksByOwner.values {
            for entry in ownerTasks.values {
                entry.task.cancel()
            }
        }
        activeTasksByOwner.removeAll()
        if !insightsByKey.isEmpty {
            insightsByKey.removeAll()
        }
        if hasCachedInsights {
            hasCachedInsights = false
        }
        for slot in insightSlotsByKey.values where slot.insight != nil {
            slot.insight = nil
            slot.headerFingerprint = nil
        }
        headerFingerprintByKey.removeAll()
        hasFullBodyCoverageByKey.removeAll()
        accessTickByKey.removeAll()
        nextAccessTick = 0
        let engine = engine
        Task {
            await engine.clearCache()
        }
    }

    /// Seeds a cached insight directly for deterministic tests and snapshots.
    func seed(
        _ insight: ThreadTriageInsight,
        for key: String,
        headerFingerprint: String? = nil
    ) {
        storeInsight(
            insight,
            for: key,
            headerFingerprint: headerFingerprint ?? insight.sourceFingerprint,
            hasFullBodyCoverage: true
        )
    }

    /// Builds a cache-only, sign-in-code-redacted input for `ProactiveOnDeviceTriageEngine`.
    public nonisolated static func makeInput(
        accountID: BrevAccount.ID,
        headers: [MessageHeader],
        cachedBodies: [MessageHeader.ID: MessageBody] = [:],
        isExcludedFolder: Bool
    ) -> ProactiveTriageThreadInput? {
        let ordered = sortedChronologically(headers)
        guard let latest = ordered.last else { return nil }
        let key = cacheKey(accountID: accountID, header: latest)
        let fingerprint = sourceFingerprint(for: ordered, cachedBodies: cachedBodies)
        let messages = ordered.map { header -> ProactiveTriageMessageInput in
            let senderName = header.from.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sender = senderName.isEmpty ? header.from.email : "\(senderName) <\(header.from.email)>"
            let rawText = cachedPlainText(for: cachedBodies[header.id], fallbackSnippet: header.snippet)
            return ProactiveTriageMessageInput(
                sender: sender,
                subject: redactSignInCredentials(header.subject),
                text: redactSignInCredentials(rawText),
                date: header.date,
                isRead: header.isRead
            )
        }
        return ProactiveTriageThreadInput(
            cacheKey: key,
            sourceFingerprint: fingerprint,
            isExcludedFolder: isExcludedFolder,
            messages: messages
        )
    }

    /// Computes or returns a cached on-device triage insight for one thread if strictly eligible.
    @discardableResult
    public func triageIfEligible(
        accountID: BrevAccount.ID,
        headers: [MessageHeader],
        folder: Folder?,
        allFolders: [Folder] = [],
        settings: AIWriterSettings,
        liveSettingsProvider: (() -> AIWriterSettings)? = nil,
        backend: (any AIBackend)?,
        cachedBodyProvider: (any CachedMessageBodyProviding)? = nil,
        preloadedPlainTextByID: [MessageHeader.ID: String] = [:],
        sourceID: MailSourceID? = nil
    ) async -> ThreadTriageInsight? {
        let currentSettings = resolveLiveSettings(
            fallback: settings,
            overrideProvider: liveSettingsProvider
        )
        guard currentSettings.isProactiveOnDeviceTriageAvailable else {
            clearAll()
            return nil
        }
        guard let backend, backend.isOnDeviceZeroNetwork else {
            return nil
        }

        let eligible = Self.eligibleHeaders(from: headers, folder: folder, allFolders: allFolders)
        let ordered = Self.sortedChronologically(eligible)
        guard let latest = ordered.last else {
            return nil
        }

        let key = Self.cacheKey(accountID: accountID, header: latest)
        let headerFP = Self.headerFingerprint(forOrderedHeaders: ordered)
        let recentWindow = Array(ordered.suffix(ProactiveOnDeviceTriageEngine.maxMessagesPerThread))

        var cachedBodies: [MessageHeader.ID: MessageBody] = [:]
        for (id, plain) in preloadedPlainTextByID where !plain.isEmpty {
            cachedBodies[id] = MessageBody(messageID: id, plainText: plain)
        }
        if let cachedBodyProvider {
            for header in recentWindow where cachedBodies[header.id] == nil {
                if Task.isCancelled { return nil }
                if let body = await cachedBodyProvider.cachedBody(for: header.id, sourceID: sourceID) {
                    cachedBodies[header.id] = body
                }
            }
        }

        let afterReadSettings = resolveLiveSettings(
            fallback: settings,
            overrideProvider: liveSettingsProvider
        )
        guard !Task.isCancelled, afterReadSettings.isProactiveOnDeviceTriageAvailable else {
            if !afterReadSettings.isProactiveOnDeviceTriageAvailable {
                clearAll()
            }
            return nil
        }

        let fullFingerprint = Self.sourceFingerprint(for: ordered, cachedBodies: cachedBodies)
        let hasFullBodyCoverage = recentWindow.allSatisfy { header in
            !Self.cachedPlainText(for: cachedBodies[header.id], fallbackSnippet: "").isEmpty
        }
        if let existing = cachedInsight(for: key, sourceFingerprint: fullFingerprint) {
            hasFullBodyCoverageByKey[key] = hasFullBodyCoverage
            return existing
        }

        guard let input = Self.makeInput(
            accountID: accountID,
            headers: ordered,
            cachedBodies: cachedBodies,
            isExcludedFolder: false
        ) else {
            return nil
        }

        let insight = await engine.insight(for: input, settings: afterReadSettings, backend: backend)
        let finalSettings = resolveLiveSettings(
            fallback: settings,
            overrideProvider: liveSettingsProvider
        )
        guard !Task.isCancelled, finalSettings.isProactiveOnDeviceTriageAvailable else {
            if !finalSettings.isProactiveOnDeviceTriageAvailable {
                clearAll()
            }
            return nil
        }
        if let insight {
            storeInsight(
                insight,
                for: key,
                headerFingerprint: headerFP,
                hasFullBodyCoverage: hasFullBodyCoverage
            )
        }
        return insight
    }

    /// Reconciles one viewport owner's bounded batch of visible threads for background on-device triage,
    /// cancelling queued jobs from that owner whose threads scrolled offscreen or changed headers while
    /// allowing snippet-only insights to upgrade once full message bodies appear in local cache.
    public func scheduleVisibleBatch(
        ownerID: String,
        items: [ProactiveTriageScheduledItem],
        settings: AIWriterSettings,
        liveSettingsProvider: (() -> AIWriterSettings)? = nil,
        maxThreads: Int = ProactiveTriageVisibleWindow.defaultMaxBatchSize
    ) {
        let currentSettings = resolveLiveSettings(
            fallback: settings,
            overrideProvider: liveSettingsProvider
        )
        guard currentSettings.isProactiveOnDeviceTriageAvailable else {
            clearAll()
            return
        }

        struct ResolvedBatchItem {
            let item: ProactiveTriageScheduledItem
            let key: String
            let orderedHeaders: [MessageHeader]
            let headerFingerprint: String
        }

        var resolvedItems: [ResolvedBatchItem] = []
        var desiredFingerprintsByKey: [String: String] = [:]
        let limit = max(0, maxThreads)
        resolvedItems.reserveCapacity(min(limit, items.count))

        for item in items {
            guard resolvedItems.count < limit else { break }
            guard item.backend.isOnDeviceZeroNetwork, !Self.isExcludedFolder(item.folder) else {
                continue
            }
            let eligible = Self.eligibleHeaders(
                from: item.headers,
                folder: item.folder,
                allFolders: item.allFolders
            )
            let ordered = Self.sortedChronologically(eligible)
            guard let latest = ordered.last else { continue }
            let key = Self.cacheKey(accountID: item.accountID, header: latest)
            guard desiredFingerprintsByKey[key] == nil else { continue }
            let headerFP = Self.headerFingerprint(forOrderedHeaders: ordered)
            desiredFingerprintsByKey[key] = headerFP
            resolvedItems.append(ResolvedBatchItem(
                item: item,
                key: key,
                orderedHeaders: ordered,
                headerFingerprint: headerFP
            ))
        }

        // Cancel superseded offscreen or stale-fingerprint jobs for this viewport owner.
        // Shared inferences remain alive inside `ProactiveOnDeviceTriageEngine` if another owner
        // or the open conversation reader still awaits the same thread.
        var ownerTasks = activeTasksByOwner[ownerID] ?? [:]
        for (existingKey, existingEntry) in ownerTasks {
            if desiredFingerprintsByKey[existingKey] != existingEntry.fingerprint {
                existingEntry.task.cancel()
                ownerTasks.removeValue(forKey: existingKey)
            }
        }
        if ownerTasks.isEmpty {
            activeTasksByOwner.removeValue(forKey: ownerID)
        } else {
            activeTasksByOwner[ownerID] = ownerTasks
        }

        for resolved in resolvedItems {
            let key = resolved.key
            let headerFP = resolved.headerFingerprint
            let item = resolved.item

            let hasCached = cachedInsight(for: key, matchingHeaderFingerprint: headerFP) != nil
            let canUpgradeFromCachedBody = item.cachedBodyProvider != nil
                && hasFullBodyCoverageByKey[key] != true
            if hasCached && !canUpgradeFromCachedBody {
                continue
            }
            if activeTasksByOwner[ownerID]?[key]?.fingerprint == headerFP {
                // If an earlier pass is still in flight (e.g. a snippet pass or a cache check
                // that already observed nil before a body was cached), flag one coalesced recheck
                // so the new schedule call is never silently dropped.
                if canUpgradeFromCachedBody {
                    activeTasksByOwner[ownerID]?[key]?.needsBodyUpgradeRecheck = true
                }
                continue
            }

            let token = UUID()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.activeTasksByOwner[ownerID]?[key]?.token == token {
                        self.activeTasksByOwner[ownerID]?.removeValue(forKey: key)
                        if self.activeTasksByOwner[ownerID]?.isEmpty == true {
                            self.activeTasksByOwner.removeValue(forKey: ownerID)
                        }
                    }
                }
                while !Task.isCancelled {
                    if activeTasksByOwner[ownerID]?[key]?.token == token {
                        activeTasksByOwner[ownerID]?[key]?.needsBodyUpgradeRecheck = false
                    }
                    let liveSettings = resolveLiveSettings(
                        fallback: settings,
                        overrideProvider: liveSettingsProvider
                    )
                    guard liveSettings.isProactiveOnDeviceTriageAvailable else {
                        clearAll()
                        return
                    }
                    _ = await triageIfEligible(
                        accountID: item.accountID,
                        headers: resolved.orderedHeaders,
                        folder: item.folder,
                        allFolders: item.allFolders,
                        settings: liveSettings,
                        liveSettingsProvider: liveSettingsProvider,
                        backend: item.backend,
                        cachedBodyProvider: item.cachedBodyProvider,
                        sourceID: item.sourceID
                    )
                    guard !Task.isCancelled,
                          activeTasksByOwner[ownerID]?[key]?.token == token,
                          activeTasksByOwner[ownerID]?[key]?.needsBodyUpgradeRecheck == true,
                          item.cachedBodyProvider != nil,
                          hasFullBodyCoverageByKey[key] != true
                    else {
                        break
                    }
                }
            }
            activeTasksByOwner[ownerID, default: [:]][key] = ScheduledTaskEntry(
                token: token,
                fingerprint: headerFP,
                task: task
            )
        }
    }

    /// Awaits the currently scheduled pass, including its coalesced body upgrade, for one thread.
    func waitForScheduledTriage(ownerID: String, key: String) async {
        await activeTasksByOwner[ownerID]?[key]?.task.value
    }

    /// Enqueues a bounded window of visible threads for one viewport owner for background on-device triage.
    public func scheduleVisibleThreads(
        ownerID: String = "default",
        accountID: BrevAccount.ID,
        threadGroups: [[MessageHeader]],
        folder: Folder?,
        allFolders: [Folder] = [],
        settings: AIWriterSettings,
        liveSettingsProvider: (() -> AIWriterSettings)? = nil,
        backend: (any AIBackend)?,
        cachedBodyProvider: (any CachedMessageBodyProviding)? = nil,
        sourceID: MailSourceID? = nil,
        maxThreads: Int = ProactiveTriageVisibleWindow.defaultMaxBatchSize
    ) {
        let currentSettings = resolveLiveSettings(
            fallback: settings,
            overrideProvider: liveSettingsProvider
        )
        guard currentSettings.isProactiveOnDeviceTriageAvailable else {
            clearAll()
            return
        }
        guard let backend, backend.isOnDeviceZeroNetwork, !Self.isExcludedFolder(folder) else {
            cancelScheduledTasks(forOwner: ownerID)
            return
        }

        let batchItems = threadGroups.map { group in
            ProactiveTriageScheduledItem(
                accountID: accountID,
                headers: group,
                folder: folder,
                allFolders: allFolders,
                backend: backend,
                cachedBodyProvider: cachedBodyProvider,
                sourceID: sourceID
            )
        }
        scheduleVisibleBatch(
            ownerID: ownerID,
            items: batchItems,
            settings: currentSettings,
            liveSettingsProvider: liveSettingsProvider,
            maxThreads: maxThreads
        )
    }

    // MARK: - LRU cache management

    private func storeInsight(
        _ insight: ThreadTriageInsight,
        for key: String,
        headerFingerprint: String,
        hasFullBodyCoverage: Bool
    ) {
        insightsByKey[key] = insight
        if !hasCachedInsights {
            hasCachedInsights = true
        }
        headerFingerprintByKey[key] = headerFingerprint
        hasFullBodyCoverageByKey[key] = hasFullBodyCoverage
        let slot = displaySlot(for: key)
        slot.headerFingerprint = headerFingerprint
        slot.insight = insight
        touchLRU(key)
        while insightsByKey.count > maxCacheEntries {
            guard let evicted = accessTickByKey.min(by: { $0.value < $1.value })?.key else { break }
            accessTickByKey.removeValue(forKey: evicted)
            insightsByKey.removeValue(forKey: evicted)
            headerFingerprintByKey.removeValue(forKey: evicted)
            hasFullBodyCoverageByKey.removeValue(forKey: evicted)
            if let evictedSlot = insightSlotsByKey.removeValue(forKey: evicted) {
                evictedSlot.insight = nil
                evictedSlot.headerFingerprint = nil
            }
        }
        if insightsByKey.isEmpty, hasCachedInsights {
            hasCachedInsights = false
        }
    }

    private func touchLRU(_ key: String) {
        nextAccessTick &+= 1
        accessTickByKey[key] = nextAccessTick
    }

    // MARK: - Helpers

    private nonisolated static func cachedPlainText(
        for body: MessageBody?,
        fallbackSnippet: String
    ) -> String {
        if let plain = body?.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return plain
        }
        if let html = body?.html?.trimmingCharacters(in: .whitespacesAndNewlines), !html.isEmpty {
            return html
                .replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"(?s)<[^>]+>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return fallbackSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func redactSignInCredentials(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if SignInCodeDetector.detect(in: text) != nil {
            return ProactiveTriageRedactor.placeholder
        }
        return ProactiveTriageRedactor.redactSignInCodes(text)
    }

    private nonisolated static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return hash
    }
}
