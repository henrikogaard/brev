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
import Foundation

/// Reader-side state for cross-folder conversation lookup (ADR-0074).
///
/// Owns one lookup at a time: a new anchor, source switch, or view teardown
/// cancels the previous task and rejects its stale updates via a generation
/// counter. Cached snapshots never touch the network. Remote discovery runs
/// only after the account's related-mail consent — either the session grant
/// recorded by the explicit **Load related mail** action or the persistent
/// per-account preference — and only when the backend advertises the
/// `.relatedConversationLoading` capability.
@MainActor
@Observable
final class RelatedConversationController {
    /// Awaits the current lookup task; used by tests to observe settled state.
    func awaitSettled() async {
        await task?.value
    }

    /// The most recent snapshot around the current anchor, cached or remote.
    private(set) var snapshot: ConversationSnapshot?
    /// Whether a remote related-header request is in flight.
    private(set) var isLoadingRemote = false
    /// Whether the last remote attempt failed; drives the Retry affordance.
    private(set) var remoteLoadDidFail = false
    /// Whether the selected backend offers remote related-header loading.
    private(set) var canLoadRelated = false
    /// Whether Spam and Trash folders are included in the current lookup.
    private(set) var includesSpamAndTrash = false
    /// Whether a remote attempt has already run for the current anchor.
    private(set) var remoteLoadAttempted = false

    private var anchor: ConversationMember?
    private var backend: (any MailBackend)?
    private var task: Task<Void, Never>?
    private var generation = 0
    private let consentStore: RelatedConversationConsentStore

    /// Bumped on every snapshot assignment so the merge memo knows when its
    /// result is stale. Excluded from observation — `snapshot` itself is the
    /// tracked dependency.
    @ObservationIgnored private var snapshotRevision = 0
    /// Memoized `mergedThreadHeaders` output: the reader re-evaluates on every
    /// body pass, but the merge (dictionary + sort over all members) only needs
    /// to rerun when the loaded headers or the snapshot actually change.
    @ObservationIgnored private var mergeMemo: (
        loaded: [MessageHeader],
        snapshotRevision: Int,
        result: [MessageHeader]
    )?
    /// Coalesced streaming update: remote discovery can emit one snapshot per
    /// folder page, and each assignment would otherwise re-render the reader.
    @ObservationIgnored private var pendingSnapshot: ConversationSnapshot?
    @ObservationIgnored private var pendingSnapshotTask: Task<Void, Never>?
    @ObservationIgnored private var lastSnapshotApply: ContinuousClock.Instant?
    private static let remoteUpdateCoalesceDelay = Duration.milliseconds(150)

    private struct SnapshotCacheKey: Hashable {
        let sourceID: MailSourceID
        let threadKey: String
        let includesSpamAndTrash: Bool
    }

    @ObservationIgnored private var recentSnapshotsByKey: [SnapshotCacheKey: ConversationSnapshot] = [:]
    @ObservationIgnored private var recentSnapshotOrder: [SnapshotCacheKey] = []
    private static let maxRecentSnapshots = 64

    init(consentStore: RelatedConversationConsentStore = .shared) {
        self.consentStore = consentStore
    }

    private static func snapshotCacheKey(
        for member: ConversationMember,
        includesSpamAndTrash: Bool
    ) -> SnapshotCacheKey {
        let threadKey = member.header.threadID.isEmpty ? member.header.id : member.header.threadID
        return SnapshotCacheKey(
            sourceID: member.sourceID,
            threadKey: threadKey,
            includesSpamAndTrash: includesSpamAndTrash
        )
    }

    private static func snapshotsEqual(_ lhs: ConversationSnapshot?, _ rhs: ConversationSnapshot?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let left?, let right?):
            return left.anchor == right.anchor
                && left.members == right.members
                && left.coverage == right.coverage
                && left.excludedFolderIDs == right.excludedFolderIDs
                && left.unavailableFolderIDs == right.unavailableFolderIDs
                && left.ambiguousIdentifiers == right.ambiguousIdentifiers
                && left.continuation == right.continuation
        default:
            return false
        }
    }

    private func recordRecentSnapshot(_ resolved: ConversationSnapshot, for member: ConversationMember) {
        let key = Self.snapshotCacheKey(for: member, includesSpamAndTrash: includesSpamAndTrash)
        recentSnapshotsByKey[key] = resolved
        recentSnapshotOrder.removeAll { $0 == key }
        recentSnapshotOrder.append(key)
        while recentSnapshotsByKey.count > Self.maxRecentSnapshots, let oldest = recentSnapshotOrder.first {
            recentSnapshotOrder.removeFirst()
            recentSnapshotsByKey.removeValue(forKey: oldest)
        }
    }

    /// Re-evaluates the conversation around a newly selected header.
    ///
    /// Cancels in-flight remote work, resolves the cached snapshot, then
    /// triggers remote discovery automatically only when the account's
    /// persistent auto-load consent is enabled.
    func updateAnchor(
        header: MessageHeader?,
        sourceID: MailSourceID?,
        backend: any MailBackend
    ) {
        task?.cancel()
        pendingSnapshotTask?.cancel()
        pendingSnapshotTask = nil
        pendingSnapshot = nil
        lastSnapshotApply = nil
        mergeMemo = nil
        generation += 1
        let current = generation
        if isLoadingRemote { isLoadingRemote = false }
        if remoteLoadDidFail { remoteLoadDidFail = false }
        if remoteLoadAttempted { remoteLoadAttempted = false }
        if includesSpamAndTrash { includesSpamAndTrash = false }
        self.backend = backend
        let nextCanLoadRelated = backend.extendedCapabilities.contains(.relatedConversationLoading)
            && backend.extensionService(RelatedConversationLoading.self) != nil
        if canLoadRelated != nextCanLoadRelated {
            canLoadRelated = nextCanLoadRelated
        }
        guard let header, let sourceID else {
            if snapshot != nil {
                snapshot = nil
                snapshotRevision += 1
            }
            anchor = nil
            return
        }
        let member = ConversationMember(sourceID: sourceID, header: header)
        // Preserve the existing snapshot on frame 0 when stepping within the
        // same conversation, or seed synchronously from the recent LRU cache so
        // `usesThreadReader` never mounts `MessageDetailView` for 1 frame and
        // tears it down mid-load once cached cross-folder members resolve.
        let staysInCurrentSnapshot = anchor?.sourceID == sourceID
            && snapshot?.members.contains(where: { $0.header.id == header.id }) == true
        if !staysInCurrentSnapshot {
            let cacheKey = Self.snapshotCacheKey(for: member, includesSpamAndTrash: false)
            let seeded = recentSnapshotsByKey[cacheKey]
            if !Self.snapshotsEqual(snapshot, seeded) {
                snapshot = seeded
                snapshotRevision += 1
            }
        }
        anchor = member
        let hasCachedProvider = backend.extendedCapabilities.contains(.cachedConversations)
            && backend.extensionService(CachedConversationProviding.self) != nil

        task = Task { [weak self] in
            guard let self else { return }
            if hasCachedProvider {
                await resolveCached(generation: current)
            }
            guard !Task.isCancelled, generation == current else { return }
            let accountID = member.sourceID.accountID
            if consentStore.isAutoLoadEnabled(accountID: accountID) {
                await loadRemote(generation: current)
            }
        }
    }

    /// The explicit reader action: records a session-scoped consent grant and
    /// runs remote discovery once. Never persists a preference by itself.
    func loadRelatedMail() {
        guard let anchor else { return }
        consentStore.grantForSession(accountID: anchor.sourceID.accountID)
        startRemoteLoad()
    }

    /// Retries a failed or partial remote lookup. If no consent surface
    /// remains, the backend rejects with `.consentRequired` and the bar keeps
    /// showing the explicit action.
    func retry() {
        startRemoteLoad()
    }

    /// Re-runs the lookup including Spam and Trash folders.
    func includeSpamAndTrash() {
        includesSpamAndTrash = true
        guard let anchor else { return }
        // A new generation rejects updates still in flight from the
        // narrower scope.
        generation += 1
        let current = generation
        task?.cancel()
        pendingSnapshotTask?.cancel()
        pendingSnapshotTask = nil
        pendingSnapshot = nil
        task = Task { [weak self] in
            guard let self else { return }
            await resolveCached(generation: current)
            guard !Task.isCancelled, generation == current else { return }
            let consented = await consentStore.isRelatedConversationConsented(
                accountID: anchor.sourceID.accountID
            )
            if consented {
                await loadRemote(generation: current)
            }
        }
    }

    /// Snapshot-aware thread headers for the reader: the snapshot supplies
    /// cross-folder members; already-loaded list headers win on ID conflicts
    /// because they carry richer display metadata (snippets, flags).
    func mergedThreadHeaders(loaded: [MessageHeader]) -> [MessageHeader] {
        guard let snapshot else { return loaded }
        if let mergeMemo,
           mergeMemo.snapshotRevision == snapshotRevision,
           loaded.sharesRetainedBuffer(with: mergeMemo.loaded) {
            return mergeMemo.result
        }
        // Members are unique by location, not header id: a stale-generation
        // cached row and a fresh remote listing can share `folder:uid`.
        // Prefer the member that still carries a UIDVALIDITY generation.
        var byID = Dictionary(
            snapshot.members.map { ($0.header.id, $0) },
            uniquingKeysWith: { current, challenger in
                challenger.folderGeneration != nil ? challenger : current
            }
        ).mapValues(\.header)
        for header in loaded {
            byID[header.id] = header
        }
        let result = byID.values.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.folderID != $1.folderID { return $0.folderID < $1.folderID }
            return $0.id < $1.id
        }
        mergeMemo = (loaded, snapshotRevision, result)
        return result
    }

    /// Whether the anchor's folder is excluded from the current scope, so the
    /// reader can label instead of silently dropping that context.
    var anchorIsInExcludedFolder: Bool {
        guard let anchor, let snapshot else { return false }
        return snapshot.excludedFolderIDs.contains(anchor.header.folderID)
    }

    private func startRemoteLoad() {
        guard anchor != nil, backend != nil else { return }
        generation += 1
        let current = generation
        task?.cancel()
        pendingSnapshotTask?.cancel()
        pendingSnapshotTask = nil
        pendingSnapshot = nil
        remoteLoadAttempted = true
        task = Task { [weak self] in
            await self?.loadRemote(generation: current)
        }
    }

    private func resolveCached(generation current: Int) async {
        guard let anchor, let backend,
              let provider = backend.extensionService(CachedConversationProviding.self)
        else { return }
        do {
            let resolved = try await provider.cachedConversation(
                around: anchor,
                includeSpamAndTrash: includesSpamAndTrash
            )
            guard generation == current, !Task.isCancelled else { return }
            recordRecentSnapshot(resolved, for: anchor)
            if !Self.snapshotsEqual(snapshot, resolved) {
                snapshot = resolved
                snapshotRevision += 1
            }
        } catch {
            // Cached lookup is best-effort; the reader falls back to the
            // loaded-folder thread when the index cannot answer.
        }
    }

    private func loadRemote(generation current: Int) async {
        guard let anchor, let backend,
              let loader = backend.extensionService(RelatedConversationLoading.self)
        else { return }
        isLoadingRemote = true
        remoteLoadDidFail = false
        defer {
            if generation == current {
                isLoadingRemote = false
            }
        }
        do {
            let resolved = try await loader.loadRelatedConversation(
                around: anchor,
                includeSpamAndTrash: includesSpamAndTrash,
                continuation: nil
            ) { [weak self] update in
                await self?.applyRemoteUpdate(update, generation: current)
            }
            guard generation == current, !Task.isCancelled else { return }
            pendingSnapshot = nil
            recordRecentSnapshot(resolved, for: anchor)
            if !Self.snapshotsEqual(snapshot, resolved) {
                snapshot = resolved
                snapshotRevision += 1
            }
        } catch is CancellationError {
            // Replaced by a newer anchor; state already moved on.
        } catch {
            guard generation == current else { return }
            remoteLoadDidFail = true
        }
    }

    /// Applies a streaming snapshot only while its request generation is
    /// still current — a stale lookup can never overwrite a newer anchor.
    /// Updates within the coalesce window are folded so a per-page emission
    /// does not re-render the reader for every folder page.
    private func applyRemoteUpdate(_ update: ConversationSnapshot, generation current: Int) {
        guard generation == current else { return }
        let now = ContinuousClock.now
        if let last = lastSnapshotApply, now < last + Self.remoteUpdateCoalesceDelay {
            pendingSnapshot = update
            schedulePendingSnapshotFlush(generation: current, at: last + Self.remoteUpdateCoalesceDelay)
            return
        }
        lastSnapshotApply = now
        snapshot = update
        snapshotRevision += 1
    }

    private func schedulePendingSnapshotFlush(
        generation current: Int,
        at instant: ContinuousClock.Instant
    ) {
        guard pendingSnapshotTask == nil else { return }
        pendingSnapshotTask = Task { [weak self] in
            try? await Task.sleep(until: instant, clock: .continuous)
            self?.flushPendingSnapshot(generation: current)
        }
    }

    private func flushPendingSnapshot(generation current: Int) {
        pendingSnapshotTask = nil
        guard generation == current, let update = pendingSnapshot else { return }
        pendingSnapshot = nil
        lastSnapshotApply = .now
        snapshot = update
        snapshotRevision += 1
    }
}
