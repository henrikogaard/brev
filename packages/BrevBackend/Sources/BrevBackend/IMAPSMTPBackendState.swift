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

// MARK: - Sync health snapshot

struct IMAPSyncHealthSnapshot: Sendable {
    let isConnected: Bool
    let lastSuccessfulSyncAt: Date?
    let lastErrorDescription: String?
    /// True when `lastErrorDescription` came from a rejected credential —
    /// callers surface re-authentication instead of a futile sync retry.
    let lastErrorRequiresReauthentication: Bool
    let indexStatus: SearchIndexStatus
    let searchIndexProgress: SearchIndexProgressSnapshot?
    let lastReplayConflictDescription: String?
    let lastReplayConflictCount: Int
    let lastBackgroundRefreshSnapshot: BackgroundRefreshSnapshot?
}

// MARK: - Backend state

actor IMAPSMTPBackendState {
    private nonisolated let eventBroadcaster = Broadcaster<MailEvent>()
    // Replays the latest active folder so the IDLE watcher, which reads the
    // current folder before subscribing, can't miss an emission in that window.
    private nonisolated let idleFolderBroadcaster = Broadcaster<Folder.ID>(replaysLatest: true)
    /// Replays whether a remote folder listing has succeeded. A cache-restored
    /// mailbox is locally usable but must not start IDLE or deferred network
    /// work until this becomes true.
    private nonisolated let remoteAvailabilityBroadcaster = Broadcaster<Bool>(replaysLatest: true)
    private var connected = false
    private var remoteAvailable = false
    private var connectionGeneration: UInt64 = 0
    private var lastSuccessfulSyncAt: Date?
    private var lastErrorDescription: String?
    private var lastErrorRequiresReauthentication = false
    private var indexStatus: SearchIndexStatus = .notBuilt
    private var searchIndexProgress: SearchIndexProgressSnapshot?
    private var lastReplayConflictDescription: String?
    private var lastReplayConflictCount = 0
    private var lastBackgroundRefreshSnapshot: BackgroundRefreshSnapshot?
    private var folders: [Folder] = []
    private var folderDelimitersByID: [Folder.ID: String] = [:]
    private var stagedDraftsByID: [String: Draft] = [:]
    private var draftSyncMetadataByID: [String: DraftSyncMetadata] = [:]
    private var stagedAttachmentsByID: [String: StagedAttachment] = [:]
    private var uidValidityByFolderID: [Folder.ID: Int] = [:]
    /// The next three outlive a disconnect, because an editor can stay open across one.
    private var renumberedFolderIDs: Set<Folder.ID> = []
    /// Each UIDVALIDITY under which an editor got a UID.
    private var openedUIDValidities: [OpenedUID: Set<Int>] = [:]
    private var releasedUIDByDraftID: [Draft.ID: Draft.ID] = [:]
    private var highestListedUID: [Folder.ID: Int] = [:]
    private var knownMessageIDsByFolderID: [Folder.ID: Set<MessageHeader.ID>] = [:]
    private var activeIdleFolderID: Folder.ID?
    private var cachedPartDataByKey: [String: Data] = [:]
    private var cachedPartDataOrder: [String] = []
    private static let maxCachedPartCount = 64
    private static let maxCachedPartBytes = 512 * 1024

    func install(
        folders: [Folder],
        folderDelimitersByID: [Folder.ID: String]
    ) {
        self.folders = folders
        self.folderDelimitersByID = folderDelimitersByID
        connected = true
        remoteAvailable = true
        remoteAvailabilityBroadcaster.emit(true)
        lastSuccessfulSyncAt = Date()
        lastErrorDescription = nil
        lastErrorRequiresReauthentication = false
    }

    func installCached(
        folders: [Folder],
        folderDelimitersByID: [Folder.ID: String],
        errorDescription: String,
        requiresReauthentication: Bool = false
    ) {
        self.folders = folders
        self.folderDelimitersByID = folderDelimitersByID
        connected = true
        remoteAvailable = false
        remoteAvailabilityBroadcaster.emit(false)
        lastErrorDescription = errorDescription
        lastErrorRequiresReauthentication = requiresReauthentication
    }

    /// Installs a non-empty persisted folder snapshot before the background
    /// reconnect completes. This intentionally leaves remote work unavailable.
    func installStartupCache(
        folders: [Folder],
        folderDelimitersByID: [Folder.ID: String]
    ) {
        self.folders = folders
        self.folderDelimitersByID = folderDelimitersByID
        connected = true
        remoteAvailable = false
        remoteAvailabilityBroadcaster.emit(false)
        lastErrorDescription = nil
        lastErrorRequiresReauthentication = false
    }

    func disconnect() {
        connected = false
        remoteAvailable = false
        connectionGeneration &+= 1
        remoteAvailabilityBroadcaster.emit(false)
        folders = []
        folderDelimitersByID = [:]
        stagedDraftsByID = [:]
        draftSyncMetadataByID = [:]
        stagedAttachmentsByID = [:]
        uidValidityByFolderID = [:]
        knownMessageIDsByFolderID = [:]
        highestListedUID = [:]
        activeIdleFolderID = nil
        clearCachedPartData()
    }

    func recordSyncFailure(
        _ description: String,
        requiresReauthentication: Bool = false
    ) {
        connected = false
        remoteAvailable = false
        connectionGeneration &+= 1
        remoteAvailabilityBroadcaster.emit(false)
        lastErrorDescription = description
        lastErrorRequiresReauthentication = requiresReauthentication
    }

    func hasUsableFolders() -> Bool {
        connected && !folders.isEmpty
    }

    /// True only when a remote folder listing has succeeded this session —
    /// remote work must not run against a cache-restored mailbox (ADR-0074 §7).
    func isRemoteAvailable() -> Bool {
        connected && remoteAvailable
    }

    /// Returns the active remote connection generation, or `nil` when offline or disconnected.
    func remoteConnectionGeneration() -> UInt64? {
        connected && remoteAvailable ? connectionGeneration : nil
    }

    func recordBackgroundSyncFailure(
        _ description: String,
        requiresReauthentication: Bool = false
    ) {
        lastErrorDescription = description
        lastErrorRequiresReauthentication = requiresReauthentication
    }

    /// Clears a prior background failure after a successful folder refresh.
    func clearBackgroundSyncFailure() {
        lastErrorDescription = nil
        lastErrorRequiresReauthentication = false
    }

    func recordBackgroundRefreshSummary(_ summary: BackgroundRefreshSnapshot?) {
        lastBackgroundRefreshSnapshot = summary
    }

    func cachedPartData(forKey key: String) -> Data? {
        cachedPartDataByKey[key]
    }

    func storeCachedPartData(
        _ data: Data,
        forKey key: String,
        expectedResetRevision: UInt64? = nil
    ) {
        if let expectedResetRevision, expectedResetRevision != cacheResetRevision {
            return
        }
        guard data.count <= Self.maxCachedPartBytes else { return }
        if cachedPartDataByKey[key] == nil {
            cachedPartDataOrder.append(key)
        }
        cachedPartDataByKey[key] = data
        while cachedPartDataOrder.count > Self.maxCachedPartCount {
            let evicted = cachedPartDataOrder.removeFirst()
            cachedPartDataByKey.removeValue(forKey: evicted)
        }
    }

    private func clearCachedPartData() {
        cachedPartDataByKey.removeAll()
        cachedPartDataOrder.removeAll()
    }

    private var isResettingLocalCache = false

    func beginIndexingIfIdle() -> Bool {
        if isResettingLocalCache {
            return false
        }
        if case .rebuilding = indexStatus {
            return false
        }
        indexStatus = .rebuilding(progress: nil)
        searchIndexProgress = nil
        lastErrorDescription = nil
        lastErrorRequiresReauthentication = false
        return true
    }

    func beginLocalResetIfIdle() -> Bool {
        if case .rebuilding = indexStatus {
            return false
        }
        guard !isResettingLocalCache else { return false }
        isResettingLocalCache = true
        return true
    }

    func endLocalReset() {
        isResettingLocalCache = false
    }

    func recordIndexingProgress(
        _ progress: Double,
        snapshot: SearchIndexProgressSnapshot? = nil
    ) {
        indexStatus = .rebuilding(progress: progress)
        searchIndexProgress = snapshot
    }

    func recordIndexingCompleted(messageCount: Int) {
        indexStatus = .ready(messageCount: messageCount)
        searchIndexProgress = nil
        lastSuccessfulSyncAt = Date()
        lastErrorDescription = nil
        lastErrorRequiresReauthentication = false
    }

    func recordIndexingCompletedWithBodyFailures(messageCount: Int, failureCount: Int) {
        indexStatus = .ready(messageCount: messageCount)
        searchIndexProgress = nil
        lastSuccessfulSyncAt = Date()
        lastErrorDescription = String(
            localized: "\(failureCount) messages couldn't be downloaded.",
            bundle: .module
        )
        lastErrorRequiresReauthentication = false
    }

    func recordIndexingFailed(_ description: String) {
        indexStatus = .failed(description)
        searchIndexProgress = nil
        lastErrorDescription = description
        lastErrorRequiresReauthentication = false
    }

    func resetIndexStatus() {
        indexStatus = .notBuilt
        searchIndexProgress = nil
    }

    private var isReplayingMutations = false

    /// Acquires the single-replay lock; returns `false` when a replay is already
    /// running. Offline-mutation replay is triggered from several places
    /// (reconnect, network-online, account restore), and those can overlap.
    /// Each `replayPendingMutations` call builds its own processor over the
    /// shared queue, so without this guard two concurrent replays would read the
    /// same pending snapshot and apply each mutation twice — e.g. sending a
    /// queued message twice. Callers must pair a `true` result with `endReplay`.
    func beginReplayIfIdle() -> Bool {
        guard !isReplayingMutations else { return false }
        isReplayingMutations = true
        return true
    }

    func endReplay() {
        isReplayingMutations = false
    }

    func recordMutationProcessingResult(_ result: MutationProcessingResult) {
        guard !result.conflicts.isEmpty else {
            lastReplayConflictDescription = nil
            lastReplayConflictCount = 0
            return
        }

        let firstMessage = result.conflicts[0].message
        lastReplayConflictCount = result.conflicts.count
        lastReplayConflictDescription = String(
            localized: "\(result.conflicts.count) changes weren't made. \(firstMessage)",
            bundle: .module
        )
    }

    func clearReplayConflictDescription() {
        lastReplayConflictDescription = nil
        lastReplayConflictCount = 0
    }

    /// Surfaces conflicts created outside the normal replay loop — e.g. queued
    /// mutations evicted because a folder's UIDVALIDITY changed (#13) — so sync
    /// health reflects them. Accumulates with any existing replay-conflict count.
    func recordReplayConflictDescription(_ message: String, count: Int) {
        guard count > 0 else { return }
        lastReplayConflictCount += count
        lastReplayConflictDescription = String(
            localized: "\(lastReplayConflictCount) changes weren't made. \(message)",
            bundle: .module
        )
    }

    private var importMetrics: (metrics: LocalSearchIndexMetrics, readAt: ContinuousClock.Instant)?

    func recordImportMetrics(_ metrics: LocalSearchIndexMetrics?) {
        importMetrics = metrics.map { ($0, .now) }
    }

    func importMetrics(readWithin age: Duration) -> LocalSearchIndexMetrics? {
        guard let importMetrics, importMetrics.readAt.duration(to: .now) < age else { return nil }
        return importMetrics.metrics
    }

    func syncHealthSnapshot() -> IMAPSyncHealthSnapshot {
        IMAPSyncHealthSnapshot(
            isConnected: connected,
            lastSuccessfulSyncAt: lastSuccessfulSyncAt,
            lastErrorDescription: lastErrorDescription,
            lastErrorRequiresReauthentication: lastErrorRequiresReauthentication,
            indexStatus: indexStatus,
            searchIndexProgress: searchIndexProgress,
            lastReplayConflictDescription: lastReplayConflictDescription,
            lastReplayConflictCount: lastReplayConflictCount,
            lastBackgroundRefreshSnapshot: lastBackgroundRefreshSnapshot
        )
    }

    func requireConnected() throws {
        guard connected else {
            throw MailBackendError.notConnected
        }
    }

    func requireConnectedFolders() throws -> [Folder] {
        try requireConnected()
        return folders
    }

    /// A folder and everything inside it, as the server last listed them.
    func folderAndSubfolderIDs(of id: Folder.ID) -> [Folder.ID] {
        let prefix = folderDelimitersByID[id].map { id + $0 }
        return [id] + folders.map(\.id).filter { prefix.map($0.hasPrefix) ?? false }
    }

    func folder(id: Folder.ID) -> Folder? {
        folders.first { $0.id == id }
    }

    func hierarchyDelimiter(for folderID: Folder.ID) -> String? {
        folderDelimitersByID[folderID]
    }

    func sentFolder() throws -> Folder? {
        try requireConnected()
        return folders.first { $0.role == .sent }
    }

    func draftsFolder() throws -> Folder? {
        try requireConnected()
        return folders.first { $0.role == .drafts }
    }

    func inboxFolder() throws -> Folder? {
        try requireConnected()
        return folders.first { $0.role == .inbox } ?? folders.first
    }

    func idleFolder() throws -> Folder? {
        try requireConnected()
        if let activeIdleFolderID,
           let activeFolder = folder(id: activeIdleFolderID) {
            return activeFolder
        }
        return folders.first { $0.role == .inbox } ?? folders.first
    }

    func recordActiveMessageFolder(_ folderID: Folder.ID) {
        guard activeIdleFolderID != folderID else { return }
        activeIdleFolderID = folderID
        idleFolderBroadcaster.emit(folderID)
    }

    /// Clears explicit UI folder selection so background IDLE watches Inbox
    /// instead of remaining stuck on a previously viewed folder such as Sent.
    func resetActiveMessageFolderToInbox() {
        let inboxID = folders.first(where: { $0.role == .inbox })?.id
        activeIdleFolderID = nil
        if let inboxID {
            idleFolderBroadcaster.emit(inboxID)
        }
    }

    nonisolated func eventStream() -> AsyncStream<MailEvent> {
        eventBroadcaster.stream()
    }

    nonisolated func idleFolderStream() -> AsyncStream<Folder.ID> {
        idleFolderBroadcaster.stream()
    }

    nonisolated func remoteAvailabilityStream() -> AsyncStream<Bool> {
        remoteAvailabilityBroadcaster.stream()
    }

    func recordUIDValidity(_ uidValidity: Int?, folderID: Folder.ID, cachedUIDValidity: Int? = nil) -> Bool {
        guard let uidValidity else { return false }
        defer {
            uidValidityByFolderID[folderID] = uidValidity
        }
        // A restored header page can seed arrival tracking before the first
        // connection establishes an in-memory UIDVALIDITY.
        let recordedChanged = uidValidityByFolderID[folderID].map { $0 != uidValidity } ?? false
        let cachedChanged = cachedUIDValidity.map { $0 != uidValidity } ?? false
        guard recordedChanged || cachedChanged else { return false }
        knownMessageIDsByFolderID[folderID] = nil
        highestListedUID[folderID] = nil
        clearCachedPartData()
        renumberedFolderIDs.insert(folderID)
        // The old UIDs can belong to other drafts now, so they no longer find these.
        stagedDraftsByID = stagedDraftsByID.filter { key, draft in
            key == draft.id || (try? IMAPSMTPBackend.messageReference(from: key))?.folderID != folderID
        }
        return true
    }

    func uidValidity(folderID: Folder.ID) -> Int? {
        uidValidityByFolderID[folderID]
    }

    /// A UID and the draft it was handed out for. The draft is nil when an editor opened the server's copy,
    /// because the composer chooses the local ID.
    private struct OpenedUID: Hashable {
        let remoteID: Draft.ID
        let draftID: Draft.ID?
    }

    func recordOpenedUID(_ remoteID: Draft.ID, draftID: Draft.ID?, uidValidity: Int) {
        openedUIDValidities[OpenedUID(remoteID: remoteID, draftID: draftID), default: []].insert(uidValidity)
    }

    /// Whether the folder was renumbered after an editor got this UID.
    /// A UID handed out under two numberings is ambiguous, so it counts too.
    func namesOtherMessage(_ remoteID: Draft.ID, draftID: Draft.ID, folderID: Folder.ID, uidValidity: Int?) -> Bool {
        let opened = openedUIDValidities[OpenedUID(remoteID: remoteID, draftID: draftID)]
            ?? openedUIDValidities[OpenedUID(remoteID: remoteID, draftID: nil)]
        if let uidValidity, let opened { return opened != [uidValidity] }
        return renumberedFolderIDs.contains(folderID)
    }

    /// Remembers the UID that an editor or a failed send can still use for a draft stored without it.
    func recordReleasedUID(_ uid: Draft.ID, draftID: Draft.ID) { releasedUIDByDraftID[draftID] = uid }

    func releasedUID(draftID: Draft.ID) -> Draft.ID? { releasedUIDByDraftID[draftID] }

    /// Matches `IMAPDraftStagingStore.releaseUID(of:accountID:unless:)` for the copy in memory.
    /// A copy that has moved on to another UID stays as it is.
    func releaseDraftUID(_ uid: Draft.ID?, draftID: Draft.ID) {
        guard var draft = stagedDraftsByID[draftID], let uid, draft.remoteID == uid else { return }
        draft.remoteID = nil
        stagedDraftsByID[draftID] = draft
        if stagedDraftsByID[uid]?.id == draftID { stagedDraftsByID.removeValue(forKey: uid) }
    }

    func recordListedMessageIDs(
        _ messageIDs: [MessageHeader.ID],
        folderID: Folder.ID,
        isCompleteFolderWindow: Bool = false,
        emitAddedEvents: Bool = true,
        onFreshlyAdded: (([MessageHeader.ID]) -> Void)? = nil
    ) {
        let knownIDs = knownMessageIDsByFolderID[folderID]
        let currentIDs = Set(messageIDs)
        let addedIDs = messageIDs.filter { knownIDs?.contains($0) != true }
        knownMessageIDsByFolderID[folderID] = isCompleteFolderWindow
            ? currentIDs
            : (knownIDs ?? []).union(currentIDs)

        // Expunging a recent message can expose an older UID on the first page.
        // Only UIDs above the prior maximum can be new deliveries, even after the folder shrinks.
        let priorMaximum = highestListedUID[folderID] ?? 0
        var maximum = priorMaximum
        let arrivals = addedIDs.filter { id in
            guard let ref = try? IMAPSMTPBackend.messageReference(from: id), ref.folderID == folderID else { return false }
            maximum = max(maximum, ref.uid)
            return ref.uid > priorMaximum
        }
        highestListedUID[folderID] = maximum
        guard knownIDs != nil, emitAddedEvents, !addedIDs.isEmpty else { return }
        if !arrivals.isEmpty { onFreshlyAdded?(arrivals) }
        emit(.messagesAdded(folderID: folderID, messageIDs: addedIDs))
    }

    func stageDraft(_ draft: Draft, assignLocalID: Bool = true) -> Draft {
        var saved = draft
        if assignLocalID, saved.remoteID == nil {
            saved.remoteID = "imap-local-draft-\(saved.id)"
        }
        stagedDraftsByID[saved.id] = saved
        if let remoteID = saved.remoteID {
            stagedDraftsByID[remoteID] = saved
        }
        return saved
    }

    func draftSyncMetadata(for draftID: Draft.ID) -> DraftSyncMetadata {
        draftSyncMetadataByID[draftID] ?? DraftSyncMetadata()
    }

    func markDraftDirty(_ draft: Draft) {
        var metadata = draftSyncMetadata(for: draft.id)
        metadata.isDirty = true
        draftSyncMetadataByID[draft.id] = metadata
        if let remoteID = draft.remoteID {
            draftSyncMetadataByID[remoteID] = metadata
        }
    }

    func markDraftSynced(_ draft: Draft, fingerprint: DraftContentFingerprint) {
        let metadata = DraftSyncMetadata(
            lastSyncedFingerprint: fingerprint,
            isDirty: false,
            conflictDraftID: draftSyncMetadata(for: draft.id).conflictDraftID
        )
        draftSyncMetadataByID[draft.id] = metadata
        if let remoteID = draft.remoteID {
            draftSyncMetadataByID[remoteID] = metadata
        }
    }

    @discardableResult
    func stageConflictDraft(local: Draft, remote: Draft) -> Draft {
        let conflict = Draft(
            id: "\(local.id)-conflict-\(UUID().uuidString)",
            remoteID: nil,
            identityID: remote.identityID,
            inReplyToMessageID: remote.inReplyToMessageID,
            forwardedMessageID: remote.forwardedMessageID,
            to: remote.to,
            cc: remote.cc,
            bcc: remote.bcc,
            subject: remote.subject,
            htmlBody: remote.htmlBody,
            attachmentIDs: remote.attachmentIDs,
            scheduledFor: remote.scheduledFor,
            readReceiptRequest: remote.readReceiptRequest,
            readReceiptResponse: remote.readReceiptResponse,
            securityMode: remote.securityMode
        )
        let staged = stageDraft(conflict)
        var metadata = draftSyncMetadata(for: local.id)
        metadata.conflictDraftID = staged.id
        draftSyncMetadataByID[local.id] = metadata
        if let remoteID = local.remoteID {
            draftSyncMetadataByID[remoteID] = metadata
        }
        return staged
    }

    func draft(for draftID: Draft.ID) -> Draft? {
        stagedDraftsByID[draftID]
    }

    func stageAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        isInline: Bool = false,
        contentID: String? = nil
    ) -> StagedAttachment {
        // Saved payloads outlive this actor and may still be referenced after a restart.
        let attachmentID = "imap-local-attachment-\(UUID().uuidString)"
        let attachment = StagedAttachment(
            id: attachmentID,
            draftID: draftID,
            filename: filename,
            mimeType: mimeType,
            data: data,
            isInline: isInline,
            contentID: contentID
        )
        stagedAttachmentsByID[attachmentID] = attachment
        return attachment
    }

    func attachment(for attachmentID: String) -> StagedAttachment? {
        stagedAttachmentsByID[attachmentID]
    }

    /// With `ownsUID` false the draft's UID belongs to another message now, so its local copy stays.
    func discardDraft(draftID: String, ifMatching staged: Draft?, ownsUID: Bool = true) throws {
        let uid = ownsUID ? staged?.remoteID : nil
        try validateIMAPDraftRemoval(draftID: draftID, expected: staged, uid: uid) { stagedDraftsByID[$0] }
        let idsToRemove = [draftID, staged?.id, uid].compactMap { $0 }
        for id in idsToRemove {
            stagedDraftsByID.removeValue(forKey: id)
        }
        stagedAttachmentsByID = stagedAttachmentsByID.filter { _, attachment in
            !idsToRemove.contains(attachment.draftID)
        }
    }

    private var mutationRevisions = CachedFolderMutationRevisions()

    private var cacheResetRevision: UInt64 = 0

    func currentCacheResetRevision() -> UInt64 {
        cacheResetRevision
    }

    func recordCacheReset() {
        cacheResetRevision &+= 1
        clearCachedPartData()
    }

    func cachedMutationRevision(for folderID: String) -> UInt64 {
        cacheResetRevision &+ mutationRevisions.revision(for: folderID)
    }

    func emit(_ event: MailEvent) {
        mutationRevisions.record(event)
        eventBroadcaster.emit(event)
    }
}

// MARK: - Event broadcaster

/// Fan-out of a `Sendable` element to any number of `AsyncStream` subscribers.
///
/// When `replaysLatest` is set, a new subscriber immediately receives the most
/// recent element on registration. This closes the subscribe-after-emit race
/// where a value emitted between a consumer reading current state and
/// subscribing would otherwise be lost (no buffering).
final class Broadcaster<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private let replaysLatest: Bool
    private var latest: Element?

    init(replaysLatest: Bool = false) {
        self.replaysLatest = replaysLatest
    }

    func stream() -> AsyncStream<Element> {
        AsyncStream { continuation in
            let token = UUID()
            let replay: Element? = lock.withLock {
                continuations[token] = continuation
                return replaysLatest ? latest : nil
            }
            if let replay {
                continuation.yield(replay)
            }
            continuation.onTermination = { [weak self] _ in
                self?.unregister(token: token)
            }
        }
    }

    func emit(_ element: Element) {
        let snapshot: [AsyncStream<Element>.Continuation] = lock.withLock {
            if replaysLatest {
                latest = element
            }
            return Array(continuations.values)
        }
        for continuation in snapshot {
            continuation.yield(element)
        }
    }

    private func unregister(token: UUID) {
        lock.withLock {
            _ = continuations.removeValue(forKey: token)
        }
    }
}

// MARK: - Staged attachment

struct StagedAttachment: Sendable, Hashable {
    let id: String
    let draftID: String
    let filename: String
    let mimeType: String
    let data: Data
    /// Inline (body-referenced) part: emitted with Content-Disposition: inline and a Content-ID.
    let isInline: Bool
    /// RFC 2392 Content-ID (no angle brackets), required when `isInline` is true.
    let contentID: String?
}

// MARK: - Scheduled send support

enum IMAPScheduledReviewReason: String, Codable, Sendable { case draftUnavailable, draftChanged, retryLimit, deliveryUncertain }

struct ScheduledDraftEntry: Codable, Sendable, Hashable {
    let draftID: String
    let scheduledFor: Date
    /// Bind delivery to the submitted draft even when a different editor reuses its ID.
    let draftRevision: Data?
    /// A claimed entry never expires into automatic resend after interruption.
    var claimedAt: Date?
    /// Number of failed delivery attempts, used to compute `nextAttemptAt`.
    var attemptCount: Int
    /// Earliest time the polling loop may retry after a failure (`nil` = eligible
    /// immediately). Reconnect and polling both respect this date.
    var nextAttemptAt: Date?
    var reviewReason: IMAPScheduledReviewReason?

    init(
        draftID: String,
        scheduledFor: Date,
        draftRevision: Data? = nil,
        claimedAt: Date? = nil,
        attemptCount: Int = 0,
        nextAttemptAt: Date? = nil,
        reviewReason: IMAPScheduledReviewReason? = nil
    ) {
        self.draftID = draftID
        self.scheduledFor = scheduledFor
        self.draftRevision = draftRevision
        self.claimedAt = claimedAt
        self.attemptCount = attemptCount
        self.nextAttemptAt = nextAttemptAt
        self.reviewReason = reviewReason
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        draftID = try container.decode(String.self, forKey: .draftID)
        scheduledFor = try container.decode(Date.self, forKey: .scheduledFor)
        draftRevision = try container.decodeIfPresent(Data.self, forKey: .draftRevision)
        // Tolerate entries persisted before the lease/backoff fields existed.
        claimedAt = try container.decodeIfPresent(Date.self, forKey: .claimedAt)
        attemptCount = try container.decodeIfPresent(Int.self, forKey: .attemptCount) ?? 0
        nextAttemptAt = try container.decodeIfPresent(Date.self, forKey: .nextAttemptAt)
        reviewReason = try container.decodeIfPresent(IMAPScheduledReviewReason.self, forKey: .reviewReason)
    }

    func matches(_ draft: Draft) -> Bool {
        guard let draftRevision else { return false }
        return (try? PendingMutation.revision(of: draft)) == draftRevision
    }
}

final class ScheduledSendStore: @unchecked Sendable {
    private static let lock = NSLock()
    // Instances share a lock and read current metadata so stale snapshots cannot
    // overwrite another backend's edits or claims.

    private static func userDefaultsKey(for accountID: BrevAccount.ID) -> String {
        "scheduledSends.\(accountID)"
    }

    func entries(accountID: BrevAccount.ID) -> [ScheduledDraftEntry] {
        Self.lock.withLock {
            entriesWithoutLock(accountID: accountID)
        }
    }

    func add(entry: ScheduledDraftEntry, accountID: BrevAccount.ID) {
        Self.lock.withLock {
            var entries = entriesWithoutLock(accountID: accountID)
            entries.removeAll { $0.draftID == entry.draftID }
            entries.append(entry)
            persist(entries, accountID: accountID)
        }
    }

    func remove(draftID: String, accountID: BrevAccount.ID) {
        Self.lock.withLock {
            var entries = entriesWithoutLock(accountID: accountID)
            entries.removeAll { $0.draftID == draftID }
            persist(entries, accountID: accountID)
        }
    }

    func dueEntries(accountID: BrevAccount.ID, before: Date) -> [ScheduledDraftEntry] {
        Self.lock.withLock {
            entriesWithoutLock(accountID: accountID).filter { $0.scheduledFor <= before }
        }
    }

    /// Claims due entries without expiring interrupted work into a possible duplicate send.
    func claimDueEntries(
        accountID: BrevAccount.ID,
        before now: Date,
        onlyDraftID: String? = nil
    ) -> [ScheduledDraftEntry] {
        Self.lock.withLock {
            var all = entriesWithoutLock(accountID: accountID)
            var claimed: [ScheduledDraftEntry] = []
            for index in all.indices {
                let entry = all[index]
                if let onlyDraftID, entry.draftID != onlyDraftID { continue }
                guard entry.scheduledFor <= now else { continue }
                if let nextAttemptAt = entry.nextAttemptAt, nextAttemptAt > now { continue }
                guard entry.claimedAt == nil, entry.reviewReason == nil else { continue }
                all[index].claimedAt = now
                claimed.append(all[index])
            }
            if !claimed.isEmpty {
                persist(all, accountID: accountID)
            }
            return claimed
        }
    }

    /// Records a failed delivery attempt: releases the claim and pushes the
    /// next eligible retry out with capped exponential backoff, so a
    /// permanently-failing send no longer fires a full SMTP attempt on every tick.
    func recordSendFailure(
        draftID: String,
        accountID: BrevAccount.ID,
        now: Date,
        baseInterval: TimeInterval,
        maxInterval: TimeInterval
    ) {
        Self.lock.withLock {
            var all = entriesWithoutLock(accountID: accountID)
            guard let index = all.firstIndex(where: { $0.draftID == draftID }) else { return }
            var entry = all[index]
            entry.attemptCount += 1
            if entry.attemptCount >= 10 {
                entry.claimedAt = now
                entry.nextAttemptAt = nil
                entry.reviewReason = .retryLimit
            } else {
                let delay = min(maxInterval, baseInterval * pow(2, Double(entry.attemptCount - 1)))
                entry.nextAttemptAt = now.addingTimeInterval(delay)
                entry.claimedAt = nil
                entry.reviewReason = nil
            }
            all[index] = entry
            persist(all, accountID: accountID)
        }
    }

    func clear(accountID: BrevAccount.ID) {
        Self.lock.withLock {
            UserDefaults.standard.removeObject(forKey: Self.userDefaultsKey(for: accountID))
        }
    }

    /// Removes an account's persisted scheduled-send entries without needing a
    /// live store instance — used during account teardown (#167) so a removed
    /// account leaves no orphaned `scheduledSends.<accountID>` behind.
    static func purge(accountID: BrevAccount.ID) {
        lock.withLock {
            UserDefaults.standard.removeObject(forKey: userDefaultsKey(for: accountID))
        }
    }

    private func entriesWithoutLock(accountID: BrevAccount.ID) -> [ScheduledDraftEntry] {
        let key = Self.userDefaultsKey(for: accountID)
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        let entries = (try? JSONDecoder().decode([ScheduledDraftEntry].self, from: data)) ?? []
        return entries
    }

    private func persist(_ entries: [ScheduledDraftEntry], accountID: BrevAccount.ID) {
        let key = Self.userDefaultsKey(for: accountID)
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            let data = try? JSONEncoder().encode(entries)
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Updates only unclaimed intent, so another backend's delivery cannot be edited underneath it.
    func editWaiting(draftID: String, accountID: BrevAccount.ID, date: Date?, allowClaimed: Bool = false) throws {
        try Self.lock.withLock {
            var entries = entriesWithoutLock(accountID: accountID)
            guard let index = entries.firstIndex(where: { $0.draftID == draftID })
            else { throw ScheduledSendEditingError.notFound }
            guard (entries[index].claimedAt == nil && entries[index].reviewReason == nil) || allowClaimed
            else { throw ScheduledSendEditingError.busy }
            if let date {
                entries[index] = ScheduledDraftEntry(
                    draftID: draftID, scheduledFor: date, draftRevision: entries[index].draftRevision
                )
            } else {
                entries.remove(at: index)
            }
            persist(entries, accountID: accountID)
        }
    }

    func holdForReview(draftID: String, accountID: BrevAccount.ID, reason: IMAPScheduledReviewReason) {
        Self.lock.withLock {
            var entries = entriesWithoutLock(accountID: accountID)
            guard let index = entries.firstIndex(where: { $0.draftID == draftID }) else { return }
            entries[index].claimedAt = entries[index].claimedAt ?? Date()
            entries[index].reviewReason = reason
            entries[index].nextAttemptAt = nil
            persist(entries, accountID: accountID)
        }
    }
}

/// Bounded receipts for confirmed SMTP deliveries. A retry of an accepted
/// IMAP revision must not redeliver it, even after restarting the app.
public final class SentMessageLedger: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let maxEntries: Int

    public init(defaults: UserDefaults = .standard, maxEntries: Int = 500) {
        self.defaults = defaults
        self.maxEntries = maxEntries
    }

    private static let maxInFlightDrafts = 100

    private static func userDefaultsKey(for accountID: BrevAccount.ID) -> String {
        "sentMessageLedger.\(accountID)"
    }

    private static func inFlightUserDefaultsKey(for accountID: BrevAccount.ID) -> String {
        "sentMessageLedger.inFlight.\(accountID)"
    }

    // A local save can reuse a UID. Use the same revision as the send queue
    // so a new submission is distinct from a retry of the original.
    private static func receiptID(_ draftID: String, revision: Data?) -> String {
        guard let revision else { return draftID }
        return "\(draftID)#rev:\(revision.base64EncodedString())"
    }

    func contains(draftID: String, accountID: BrevAccount.ID, revision: Data? = nil) -> Bool {
        lock.withLock {
            let ids = load(accountID: accountID)
            // Older receipts stored only the stable ID. Keep their duplicate protection.
            if ids.contains(draftID) { return true }
            guard let revision else { return ids.contains { $0.hasPrefix("\(draftID)#rev:") } }
            return ids.contains(Self.receiptID(draftID, revision: revision))
        }
    }

    func containsRecipient(
        draftID: String,
        contentFingerprint: String,
        recipientEmail: String,
        accountID: BrevAccount.ID
    ) -> Bool {
        let entry = Self.inFlightRecipientEntry(
            contentFingerprint: contentFingerprint,
            recipientEmail: recipientEmail
        )
        return lock.withLock {
            loadInFlight(accountID: accountID)[draftID]?.contains(entry) == true
        }
    }

    func record(draftID: String, accountID: BrevAccount.ID, revision: Data? = nil) {
        let receipt = Self.receiptID(draftID, revision: revision)
        lock.withLock {
            var ids = load(accountID: accountID)
            ids.removeAll { $0 == receipt }
            ids.append(receipt)
            if ids.count > maxEntries {
                ids.removeFirst(ids.count - maxEntries)
            }
            persist(ids, accountID: accountID)

            // Prune this draft's intermediate in-flight per-recipient entries
            // now that draft-level completion is recorded.
            var inFlight = loadInFlight(accountID: accountID)
            if inFlight.removeValue(forKey: draftID) != nil {
                persistInFlight(inFlight, accountID: accountID)
            }
        }
    }

    func recordRecipients(
        _ recipientEmails: [String],
        draftID: String,
        contentFingerprint: String,
        accountID: BrevAccount.ID
    ) {
        guard !recipientEmails.isEmpty else { return }
        lock.withLock {
            var inFlight = loadInFlight(accountID: accountID)
            var entries = inFlight[draftID] ?? []
            for email in recipientEmails {
                let entry = Self.inFlightRecipientEntry(
                    contentFingerprint: contentFingerprint,
                    recipientEmail: email
                )
                if !entries.contains(entry) {
                    entries.append(entry)
                }
            }
            inFlight[draftID] = entries
            if inFlight.count > Self.maxInFlightDrafts {
                let excess = inFlight.count - Self.maxInFlightDrafts
                for key in inFlight.keys.sorted().prefix(excess) where key != draftID {
                    inFlight.removeValue(forKey: key)
                }
            }
            persistInFlight(inFlight, accountID: accountID)
        }
    }

    /// Normalizes an SMTP recipient address for envelope deduplication and
    /// per-recipient delivery tracking: trims whitespace and lowercases ONLY
    /// the domain, preserving RFC 5321 local-part case.
    public static func normalizedSMTPRecipientKey(_ email: String) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let atIndex = trimmed.lastIndex(of: "@") else {
            return trimmed
        }
        let localPart = trimmed[..<atIndex]
        let domain = trimmed[trimmed.index(after: atIndex)...].lowercased()
        return "\(localPart)@\(domain)"
    }

    private static func inFlightRecipientEntry(
        contentFingerprint: String,
        recipientEmail: String
    ) -> String {
        "\(contentFingerprint)#rcpt:\(normalizedSMTPRecipientKey(recipientEmail))"
    }

    /// Removes an account's ledger from the standard store without a live
    /// instance — used during account teardown so a removed account leaves no
    /// orphaned key behind.
    static func purge(accountID: BrevAccount.ID) {
        UserDefaults.standard.removeObject(forKey: userDefaultsKey(for: accountID))
        UserDefaults.standard.removeObject(forKey: inFlightUserDefaultsKey(for: accountID))
    }

    private func load(accountID: BrevAccount.ID) -> [String] {
        guard let data = defaults.data(forKey: Self.userDefaultsKey(for: accountID)) else {
            return []
        }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private func persist(_ ids: [String], accountID: BrevAccount.ID) {
        let key = Self.userDefaultsKey(for: accountID)
        if ids.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(ids) {
            defaults.set(data, forKey: key)
        }
    }

    private func loadInFlight(accountID: BrevAccount.ID) -> [String: [String]] {
        guard let data = defaults.data(forKey: Self.inFlightUserDefaultsKey(for: accountID)) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }

    private func persistInFlight(_ inFlight: [String: [String]], accountID: BrevAccount.ID) {
        let key = Self.inFlightUserDefaultsKey(for: accountID)
        if inFlight.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(inFlight) {
            defaults.set(data, forKey: key)
        }
    }
}
