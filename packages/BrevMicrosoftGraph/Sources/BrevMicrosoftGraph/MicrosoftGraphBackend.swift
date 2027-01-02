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

/// Live-sync cadence configuration for `MicrosoftGraphBackend`.
public struct MicrosoftGraphLiveSyncConfiguration: Sendable {
    /// Whether active live delta polling is enabled while subscribers are attached.
    public let isEnabled: Bool
    /// Active delta poll interval in seconds when Automatic fetch is selected.
    public let activePollInterval: TimeInterval
    /// Maximum backoff interval in seconds after consecutive transient sync errors.
    public let maxBackoffInterval: TimeInterval
    /// Evaluates whether the user's fetch schedule permits automatic live sync.
    public let isAutomaticModeEnabled: @Sendable () -> Bool
    /// Notification names observed to react immediately to fetch-schedule changes.
    public let preferenceChangeNotificationNames: [Notification.Name]

    /// Disables automatic live polling (default for isolated unit tests).
    public static let disabled = MicrosoftGraphLiveSyncConfiguration(
        isEnabled: false,
        activePollInterval: 45,
        maxBackoffInterval: 900,
        isAutomaticModeEnabled: { false },
        preferenceChangeNotificationNames: []
    )

    /// Creates a live delta-sync configuration for connected Microsoft Graph accounts.
    public init(
        isEnabled: Bool,
        activePollInterval: TimeInterval = 45,
        maxBackoffInterval: TimeInterval = 900,
        isAutomaticModeEnabled: @escaping @Sendable () -> Bool,
        preferenceChangeNotificationNames: [Notification.Name] = []
    ) {
        self.isEnabled = isEnabled
        self.activePollInterval = activePollInterval
        self.maxBackoffInterval = maxBackoffInterval
        self.isAutomaticModeEnabled = isAutomaticModeEnabled
        self.preferenceChangeNotificationNames = preferenceChangeNotificationNames
    }

    /// Standard live configuration used by `MicrosoftGraphAccountConnector`.
    public static func live(
        defaults: UserDefaults = .standard
    ) -> MicrosoftGraphLiveSyncConfiguration {
        let defaultsBox = UnsafeSendableGraphUserDefaults(defaults: defaults)
        return MicrosoftGraphLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 45,
            maxBackoffInterval: 900,
            isAutomaticModeEnabled: {
                let raw = defaultsBox.defaults.string(forKey: "fetch.interval")
                return raw == nil || raw == "automatic"
            },
            preferenceChangeNotificationNames: [UserDefaults.didChangeNotification]
        )
    }
}

private struct UnsafeSendableGraphUserDefaults: @unchecked Sendable {
    let defaults: UserDefaults
}

/// Native Microsoft 365 / Exchange Graph v1.0 adapter conforming to Brev's provider-neutral
/// `MailBackend` contract and capability-driven extension services.
///
/// Supports incremental `mailFolders/delta` and `messages/delta` sync persisted in SQLite,
/// bounded indexed header reads, offline conversation resolution, Exchange master categories via
/// `ProviderLabelCatalogManaging` + `MessageLabelManaging`, raw RFC 822 `$value` source, and
/// explicitly added shared/delegated mailboxes routed via `/users/{mailbox}/...`.
public final class MicrosoftGraphBackend: MailBackend, BoundedCachedHeaderProviding,
    CachedConversationProviding, CachedMessageHeaderProviding, CachedMessageBodyProviding,
    CachedListUnsubscribeProviding, LocalDraftAttachmentProviding, MailboxBackgroundRefreshing,
    ProviderLabelCatalogManaging, MessageLabelManaging, ServerSearchSyntaxProviding,
    SyncHealthReporting, @unchecked Sendable {
    private static let defaultPageSize = 50
    private static let searchPageSize = 100
    /// A server search stops asking for more once it has this many matches or has read this many pages.
    private static let maxSearchResults = 200
    private static let maxSearchPages = 10
    private static let maxFreshDeliveryWindow: TimeInterval = 15 * 60
    /// How long opening a draft waits for the server's version before it shows the copy on this device.
    private static let draftVersionCheckTimeout: Duration = .seconds(5)

    /// The primary Microsoft 365 account bound to this backend.
    public let account: BrevAccount

    private let client: any MicrosoftGraphClientProtocol
    private let store: any MicrosoftGraphAccountStore
    private let grantedScopes: Set<String>
    private let liveSyncConfiguration: MicrosoftGraphLiveSyncConfiguration
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var isConnected = false
    private var connectionGeneration = UUID()
    private var initialSyncTask: Task<Void, Never>?
    private var liveSyncTask: Task<Void, Never>?
    private var liveSyncPreferenceObservers: [NSObjectProtocol] = []
    private var activeMailboxID: String
    private var profile: MicrosoftGraphUserProfile?
    private var cachedSharedMailboxes: [MicrosoftGraphSharedMailboxRecord] = []
    /// The files of the drafts used this session. They outlive the stored ones, because a draft can be removed
    /// from the list while a window still has it open.
    private var stagedAttachmentsByID: [String: MicrosoftGraphStagedAttachment] = [:]
    /// Server drafts that no caller knows the ID of, because the save or send that created them failed.
    private var unreportedServerDraftIDs: Set<String> = []
    /// Server drafts whose IDs no longer work. The value tells whether the draft may have been sent without the
    /// user knowing it, so that sending the same text again needs a warning first.
    private var goneServerDrafts: [String: Bool] = [:]
    /// Drafts that another app split from their server draft, by local ID.
    private var separatedDrafts: [String: SeparatedDraft] = [:]
    private var freshDeliveries: [String: Date] = [:]
    /// Messages already handled by a move or delete batch that then failed, until a retry finishes the batch.
    private var completedMoves: [CompletedMoveKey: CompletedMove] = [:]
    /// Well-known folders Graph reported as missing this session, keyed by mailbox.
    private var absentWellKnownFolders: [String: Set<String>] = [:]
    private var subscribers: [UUID: AsyncStream<MailEvent>.Continuation] = [:]
    private var lastSyncError: String?
    private var lastSyncRequiresReauthentication = false
    private var lastSuccessfulSyncAt: Date?
    private var lastBackgroundRefreshSnapshot: BackgroundRefreshSnapshot?

    /// Creates a native Microsoft Graph backend with injected REST client and SQLite store seams.
    public init(
        account: BrevAccount,
        client: any MicrosoftGraphClientProtocol,
        store: any MicrosoftGraphAccountStore,
        grantedScopes: Set<String> = [],
        liveSyncConfiguration: MicrosoftGraphLiveSyncConfiguration = .disabled,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.account = account
        self.client = client
        self.store = store
        self.grantedScopes = grantedScopes
        self.liveSyncConfiguration = liveSyncConfiguration
        self.now = now
        activeMailboxID = account.id
        if liveSyncConfiguration.isEnabled {
            liveSyncPreferenceObservers = liveSyncConfiguration.preferenceChangeNotificationNames.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.refreshLiveSyncLoop()
                }
            }
        }
    }

    deinit {
        for observer in liveSyncPreferenceObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        initialSyncTask?.cancel()
        liveSyncTask?.cancel()
    }

    /// Stable mailbox identifier for a shared mailbox email address.
    public static func sharedMailboxID(forEmail email: String) -> String {
        MicrosoftGraphMailboxScope.shared(email: email).mailboxKey
    }

    /// Latest fetched Graph user profile, when connected.
    public var currentProfile: MicrosoftGraphUserProfile? {
        lock.withLock { profile }
    }

    // MARK: Capabilities

    /// Provider capabilities advertised once connected; view code branches strictly on these flags.
    public var capabilities: BackendCapabilities {
        lock.withLock {
            guard isConnected else { return [] }
            return [
                .providerAPI,
                .oauthAuth,
                .serverSideSearch,
                .serverSideThreading,
                .historyDeltaSync,
                .labels,
                .folderCreate,
                .folderRename,
                .folderDelete,
                .folderFlush,
                .listUnsubscribeHeaders,
                .providerSyncHealth,
                .multipleMailboxes,
                .sharedMailboxes
            ]
        }
    }

    /// Extended provider capabilities (raw MIME source/bytes, message copy, cached reads, shared mailboxes).
    public var extendedCapabilities: BackendExtendedCapabilities {
        var result: BackendExtendedCapabilities = [
            .messageCopy,
            .rawMessageSource,
            .rawMessageBytes,
            .cachedConversations,
            .cachedMessageHeaders,
            .sharedMailboxManagement
        ]
        if grantedScopes.isEmpty || MicrosoftGraphOAuthScopes.hasSharedMailboxSendAccess(grantedScopes) {
            result.insert(.sendAs)
        }
        return result
    }

    // MARK: Lifecycle

    /// Opens the backend connection, loading cached metadata and synchronizing profile, folders, and categories.
    ///
    /// On a cold connect (empty cache), network failures propagate so provisioning rolls back cleanly.
    /// On a warm restore (existing cached folders), transient network errors fall back to offline cache mode,
    /// whereas authentication/permission errors always throw.
    public func connect() async throws {
        try await connect(allowCacheFirst: false)
    }

    /// Connects the backend, optionally returning immediately from cached
    /// folders while profile, folder delta, and category sync reconcile in the
    /// background (used by warm startup restore).
    func connect(allowCacheFirst: Bool) async throws {
        let persistedShared = try await store.sharedMailboxes(accountID: account.id)
        let cachedPrimaryFolders = try await store.folders(
            accountID: account.id,
            mailboxKey: MicrosoftGraphMailboxScope.me.mailboxKey
        )
        let generation = lock.withLock {
            cachedSharedMailboxes = persistedShared
            return connectionGeneration
        }

        if allowCacheFirst, !cachedPrimaryFolders.isEmpty {
            let task = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.withLock {
                        if self.connectionGeneration == generation {
                            self.initialSyncTask = nil
                        }
                    }
                }
                do {
                    try await performInitialSync(generation: generation)
                } catch is CancellationError {
                    return
                } catch {
                    recordInitialSyncFailure(error, generation: generation)
                }
            }
            let cancelledEarly = lock.withLock { () -> Bool in
                guard connectionGeneration == generation else { return true }
                isConnected = true
                initialSyncTask?.cancel()
                initialSyncTask = task
                return false
            }
            if cancelledEarly {
                task.cancel()
                throw MailBackendError.notConnected
            }
            refreshLiveSyncLoop()
            emit(.accountConnected(accountID: account.id))
            return
        }

        do {
            try await performInitialSync(generation: generation)
            refreshLiveSyncLoop()
            emit(.accountConnected(accountID: account.id))
        } catch let error as MicrosoftGraphError where error == .networkFailure && !cachedPrimaryFolders.isEmpty {
            lock.withLock {
                guard connectionGeneration == generation else { return }
                isConnected = true
                lastSyncError = error.localizedDescription
                lastSyncRequiresReauthentication = false
            }
            refreshLiveSyncLoop()
            emit(.accountConnected(accountID: account.id))
        } catch {
            recordFailure(error)
            throw Self.mapError(error)
        }
    }

    /// Awaits any background initial sync started by a cache-first warm restore.
    func initialSyncSettled() async {
        await lock.withLock { initialSyncTask }?.value
    }

    private func recordInitialSyncFailure(_ error: any Error, generation: UUID) {
        let stillCurrent = lock.withLock { connectionGeneration == generation }
        guard stillCurrent else { return }
        recordFailure(error)
    }

    private func performInitialSync(generation: UUID) async throws {
        let fetchedProfile = try await client.fetchProfile(scope: .me)
        try Task.checkCancellation()
        let stillCurrentAfterProfile = lock.withLock { () -> Bool in
            guard connectionGeneration == generation else { return false }
            profile = fetchedProfile
            isConnected = true
            lastSyncError = nil
            lastSyncRequiresReauthentication = false
            lastSuccessfulSyncAt = now()
            return true
        }
        guard stillCurrentAfterProfile else { throw CancellationError() }
        try await syncFolders(scope: .me, expectedGeneration: generation)
        try Task.checkCancellation()
        guard lock.withLock({ connectionGeneration == generation }) else { throw CancellationError() }
        _ = try? await syncCategories(scope: .me, expectedGeneration: generation)
    }

    /// Disconnects the backend and closes active change subscribers. Idempotent.
    public func disconnect() async {
        let (activeSubscribers, cancelledInitialTask, cancelledLiveTask) = lock.withLock {
            () -> ([AsyncStream<MailEvent>.Continuation], Task<Void, Never>?, Task<Void, Never>?) in
            isConnected = false
            connectionGeneration = UUID()
            let existingInitialTask = initialSyncTask
            initialSyncTask = nil
            let existingLiveTask = liveSyncTask
            liveSyncTask = nil
            freshDeliveries.removeAll()
            completedMoves.removeAll()
            let continuations = Array(subscribers.values)
            subscribers.removeAll()
            return (continuations, existingInitialTask, existingLiveTask)
        }
        cancelledInitialTask?.cancel()
        cancelledLiveTask?.cancel()
        await cancelledInitialTask?.value
        await cancelledLiveTask?.value
        for continuation in activeSubscribers {
            continuation.yield(.accountDisconnected(accountID: account.id))
            continuation.finish()
        }
    }

    // MARK: Mailboxes & shared mailbox management

    /// Returns the primary mailbox followed by every persisted shared/delegated mailbox.
    public func mailboxes() async throws -> [Mailbox] {
        let persisted = try await store.sharedMailboxes(accountID: account.id)
        let primaryDisplayName = lock.withLock { () -> String in
            cachedSharedMailboxes = persisted
            if let name = profile?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            return account.displayName
        }
        let primary = Mailbox(
            id: account.id,
            email: account.emailAddress,
            displayName: primaryDisplayName,
            isPrimary: true
        )
        let shared = persisted.map { record in
            Mailbox(
                id: Self.sharedMailboxID(forEmail: record.email),
                email: record.email,
                displayName: record.displayName,
                isPrimary: false
            )
        }
        return [primary] + shared
    }

    /// Returns the currently active mailbox (primary by default, or switched via `switchMailbox(id:)`).
    public func currentMailbox() async throws -> Mailbox {
        let all = try await mailboxes()
        let activeID = lock.withLock { activeMailboxID }
        if let active = all.first(where: { $0.id == activeID }) {
            return active
        }
        guard let primary = all.first else {
            throw MailBackendError.notFound(id: account.id)
        }
        return primary
    }

    /// Switches the active mailbox used by non-source-scoped `MailBackend` methods.
    public func switchMailbox(id: String) async throws {
        let all = try await mailboxes()
        guard all.contains(where: { $0.id == id }) else {
            throw MailBackendError.notFound(id: id)
        }
        lock.withLock {
            activeMailboxID = id
        }
        emit(.mailboxChanged(mailboxID: id))
    }

    /// Lists all shared mailboxes attached to this Microsoft 365 account.
    public func sharedMailboxes() async throws -> [MicrosoftGraphSharedMailboxRecord] {
        let records = try await store.sharedMailboxes(accountID: account.id)
        lock.withLock { cachedSharedMailboxes = records }
        return records
    }

    /// Attaches a shared/delegated mailbox by email address, verifies access via Graph, persists metadata,
    /// and syncs its folder list so its folders appear cleanly alongside primary folders.
    @discardableResult
    public func addSharedMailbox(email: String, displayName: String? = nil) async throws -> Mailbox {
        try requireConnected()
        let scope: MicrosoftGraphMailboxScope
        do {
            scope = try MicrosoftGraphMailboxScope.validatedShared(email: email)
        } catch {
            throw Self.mapError(error)
        }
        guard case .shared(let normalizedEmail) = scope else {
            throw MailBackendError.backendSpecific(message: MicrosoftGraphError.invalidMailboxAddress(email).localizedDescription)
        }
        guard normalizedEmail != MicrosoftGraphMailboxScope.normalizeEmail(account.emailAddress) else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "This is already the account's own mailbox.", bundle: .module)
            )
        }

        // Verify delegated Graph access and seed folders before persisting the shared mailbox.
        let resolvedDisplayName: String
        if let explicit = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            resolvedDisplayName = explicit
        } else if let sharedProfile = try? await client.fetchProfile(scope: scope),
                  let profileName = sharedProfile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !profileName.isEmpty {
            resolvedDisplayName = profileName
        } else {
            resolvedDisplayName = normalizedEmail
        }

        do {
            try await syncFolders(scope: scope)
        } catch {
            throw Self.mapError(error)
        }

        let record = MicrosoftGraphSharedMailboxRecord(
            email: normalizedEmail,
            displayName: resolvedDisplayName,
            addedAt: now()
        )
        try await store.upsertSharedMailbox(record, accountID: account.id)
        let updated = try await store.sharedMailboxes(accountID: account.id)
        lock.withLock { cachedSharedMailboxes = updated }
        let mailbox = Mailbox(
            id: Self.sharedMailboxID(forEmail: record.email),
            email: record.email,
            displayName: record.displayName,
            isPrimary: false
        )
        emit(.mailboxChanged(mailboxID: mailbox.id))
        return mailbox
    }

    /// Removes a shared mailbox and purges all locally cached folders, messages, bodies, and delta tokens for it.
    public func removeSharedMailbox(email: String) async throws {
        let normalizedEmail = MicrosoftGraphMailboxScope.normalizeEmail(email)
        let mailboxID = Self.sharedMailboxID(forEmail: normalizedEmail)
        try await store.removeSharedMailbox(email: normalizedEmail, accountID: account.id)
        let updated = try await store.sharedMailboxes(accountID: account.id)
        let primaryID = account.id
        lock.withLock {
            cachedSharedMailboxes = updated
            if activeMailboxID == mailboxID {
                activeMailboxID = primaryID
            }
        }
        emit(.mailboxChanged(mailboxID: primaryID))
    }

    // MARK: Folders

    public func folders() async throws -> [Folder] {
        try await folders(in: activeSourceID())
    }

    /// Read the mailbox catalog without starting a folder sync on a cold cache.
    public func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder] {
        let scope = try await resolveScope(for: sourceID)
        return try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
    }

    public func folders(in sourceID: MailSourceID) async throws -> [Folder] {
        let scope = try await resolveScope(for: sourceID)
        let cached = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
        if !cached.isEmpty {
            return cached
        }
        guard lock.withLock({ isConnected }) else {
            return []
        }
        do {
            try await syncFolders(scope: scope)
            return try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
        } catch {
            if let fallback = try? await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey),
               !fallback.isEmpty {
                return fallback
            }
            throw Self.mapError(error)
        }
    }

    public func refresh(folder: Folder) async throws {
        try await refresh(folder: folder, in: activeSourceID())
    }

    public func refresh(folder: Folder, in sourceID: MailSourceID) async throws {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            try await syncFolderMessagesDelta(folder: folder, scope: scope)
            lock.withLock {
                lastSyncError = nil
                lastSyncRequiresReauthentication = false
                lastSuccessfulSyncAt = now()
            }
        } catch {
            recordFailure(error)
            throw Self.mapError(error)
        }
    }

    public func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        try await createFolder(name: name, parentID: parentID, sourceID: activeSourceID())
    }

    public func createFolder(
        name: String,
        parentID: Folder.ID?,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            let created = try await client.createFolder(name: name, parentID: parentID, scope: scope)
            let existingIDs = try await Set(
                (store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)).map(\.id)
            )
            let domain = try await created.toDomainFolder(knownFolderIDs: existingIDs).applyingWellKnownFolderIDs(
                store.wellKnownFolderIDs(accountID: account.id, mailboxKey: scope.mailboxKey)
            )
            try await store.upsertFolders([domain], accountID: account.id, mailboxKey: scope.mailboxKey)
            emit(.folderRefreshed(folderID: domain.id))
            return domain
        } catch {
            throw Self.mapError(error)
        }
    }

    public func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        try await renameFolder(id: id, name: name, sourceID: activeSourceID())
    }

    public func renameFolder(
        id: Folder.ID,
        name: String,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            let renamed = try await client.renameFolder(id: id, name: name, scope: scope)
            let existingIDs = try await Set(
                (store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)).map(\.id)
            )
            let domain = try await renamed.toDomainFolder(knownFolderIDs: existingIDs).applyingWellKnownFolderIDs(
                store.wellKnownFolderIDs(accountID: account.id, mailboxKey: scope.mailboxKey)
            )
            try await store.upsertFolders([domain], accountID: account.id, mailboxKey: scope.mailboxKey)
            emit(.folderRefreshed(folderID: domain.id))
            return domain
        } catch {
            throw Self.mapError(error)
        }
    }

    public func deleteFolder(id: Folder.ID) async throws {
        try await deleteFolder(id: id, sourceID: activeSourceID())
    }

    public func deleteFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            try await client.deleteFolder(id: id, scope: scope)
            try await store.removeFolders(ids: [id], accountID: account.id, mailboxKey: scope.mailboxKey)
            emit(.folderRefreshed(folderID: id))
        } catch {
            throw Self.mapError(error)
        }
    }

    public func flushFolder(id: Folder.ID) async throws {
        try await flushFolder(id: id, sourceID: activeSourceID())
    }

    public func flushFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        var deletedIDs: [String] = []
        // Messages deleted before a failure are gone, so report them even when the rest fails.
        defer {
            if !deletedIDs.isEmpty { emit(.messagesRemoved(folderID: id, messageIDs: deletedIDs)) }
            emit(.folderRefreshed(folderID: id))
        }
        do {
            let cached = try await store.boundedMessages(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                folderID: id,
                since: nil,
                limit: Int.max
            )
            // Graph pages by position. Deleting while paging would skip as many messages as were deleted, so the
            // whole folder is listed first.
            var listedIDs: [String] = []
            var nextLink: String?
            repeat {
                try Task.checkCancellation()
                let page = try await client.listMessages(folderID: id, scope: scope, pageSize: 100, nextLink: nextLink)
                listedIDs += page.messages.map(\.id)
                nextLink = page.nextLink
            } while nextLink != nil

            try await changeInBatches(
                Self.withoutDuplicates(listedIDs), .delete, scope: scope,
                recover: { _, error in
                    if case .notFound = error { true } else { false }
                },
                record: { confirmed in
                    let ids = confirmed.map(\.id)
                    deletedIDs += ids
                    await serverDraftsAreGone(ids, scope: scope)
                    try await store.removeMessages(ids: ids, accountID: account.id, mailboxKey: scope.mailboxKey)
                }
            )
            let staleIDs = Set(cached.map(\.id)).subtracting(deletedIDs)
            if !staleIDs.isEmpty {
                try await store.removeMessages(
                    ids: Array(staleIDs), accountID: account.id, mailboxKey: scope.mailboxKey
                )
            }
            try await store.setMessageDeltaLink(nil, accountID: account.id, mailboxKey: scope.mailboxKey, folderID: id)
        } catch {
            throw Self.mutationError(error, completed: deletedIDs)
        }
    }

    public func applyRetention(folderID: Folder.ID, retentionDays: Int?, keepsBodies: Bool) async {
        await applyRetention(
            folderID: folderID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: []
        )
    }

    public func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async {
        try? await applyRetention(
            folderID: folderID,
            sourceID: activeSourceID(),
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: keepingMessageIDs
        )
    }

    public func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool
    ) async throws {
        try await applyRetention(
            folderID: folderID,
            sourceID: sourceID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: []
        )
    }

    public func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async throws {
        let scope = try await resolveScope(for: sourceID)
        let cutoff = retentionDays.map { now().addingTimeInterval(-TimeInterval(max(0, $0)) * 86400) }
        try await store.evictBodies(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            folderID: folderID,
            olderThan: cutoff,
            keepsBodies: keepsBodies,
            keepingMessageIDs: keepingMessageIDs
        )
    }

    // MARK: Messages

    public func messages(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await messages(in: folder, sourceID: activeSourceID(), pageToken: pageToken)
    }

    public func messages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        let scope = try await resolveScope(for: sourceID)
        do {
            try requireConnected()
            let page = try await client.listMessages(
                folderID: folder.id,
                scope: scope,
                pageSize: Self.defaultPageSize,
                nextLink: pageToken
            )
            let headers = page.messages.map { $0.toMessageHeader(fallbackFolderID: folder.id) }
            try await store.upsertMessages(headers, accountID: account.id, mailboxKey: scope.mailboxKey)
            guard pageToken == nil else { return (headers, page.nextLink) }
            await findMissingServerDrafts(in: folder, listed: Set(headers.map(\.id)), scope: scope)
            return await (localDraftHeaders(in: folder, scope: scope) + headers, page.nextLink)
        } catch {
            // Any other error must reach the user, also when this device has something to list.
            let isDisconnected = if case MailBackendError.notConnected = error { true } else { false }
            guard pageToken == nil, isDisconnected || error as? MicrosoftGraphError == .networkFailure else {
                if Self.requiresReauthentication(error) { recordFailure(error) }
                throw Self.mapError(error)
            }
            let localDrafts = await localDraftHeaders(in: folder, scope: scope)
            guard !isDisconnected || !localDrafts.isEmpty else { throw Self.mapError(error) }
            let cached = try await store.messagesPage(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                folderID: folder.id,
                offset: 0,
                // No page follows, so Drafts would lose the rows left out here.
                limit: localDrafts.isEmpty ? Self.defaultPageSize : Int.max
            )
            guard !cached.isEmpty || !localDrafts.isEmpty else {
                throw Self.mapError(error)
            }
            return (localDrafts + cached, nil)
        }
    }

    public func enumerateMessages(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await enumerateMessages(in: folder, sourceID: activeSourceID(), pageToken: pageToken)
    }

    public func enumerateMessages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            let page = try await client.listMessages(
                folderID: folder.id,
                scope: scope,
                pageSize: Self.defaultPageSize,
                nextLink: pageToken
            )
            let headers = page.messages.map { $0.toMessageHeader(fallbackFolderID: folder.id) }
            try await store.upsertMessages(headers, accountID: account.id, mailboxKey: scope.mailboxKey)
            return (headers, page.nextLink)
        } catch {
            throw Self.mapError(error)
        }
    }

    public func body(for messageID: String) async throws -> MessageBody {
        try await body(for: messageID, sourceID: activeSourceID())
    }

    public func body(for messageID: String, sourceID: MailSourceID) async throws -> MessageBody {
        let scope = try await resolveScope(for: sourceID)
        if let cached = try await store.cachedBody(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            messageID: messageID
        ) {
            return cached
        }
        if let local = await localDraftBody(for: messageID, scope: scope) {
            return local
        }
        try requireConnected()
        do {
            let message = try await client.fetchMessage(id: messageID, scope: scope, includeBody: true)
            let attachments: [MicrosoftGraphAttachment]
            if message.hasAttachments == true || (message.body?.content.localizedCaseInsensitiveContains("cid:") == true) {
                // A body stored without its files would forward without them, so a failed list fails the load.
                attachments = try await client.listAttachments(messageID: messageID, scope: scope)
            } else {
                attachments = []
            }
            let messageBody = message.toMessageBody(fetchedAttachments: attachments)
            try await store.storeBody(messageBody, accountID: account.id, mailboxKey: scope.mailboxKey)
            for attachment in attachments {
                if let bytes = attachment.decodedBytes {
                    try? await store.storeAttachment(
                        bytes,
                        accountID: account.id,
                        mailboxKey: scope.mailboxKey,
                        attachmentID: attachment.id
                    )
                }
            }
            return messageBody
        } catch {
            throw Self.mapError(error)
        }
    }

    public func rawSource(for messageID: String) async throws -> String {
        try await rawSource(for: messageID, sourceID: activeSourceID())
    }

    public func rawSource(for messageID: String, sourceID: MailSourceID) async throws -> String {
        let data = try await rawMessageData(for: messageID, sourceID: sourceID)
        return IMAPMessageBodyParser().rawMessageString(from: data)
    }

    public func rawMessageData(for messageID: String) async throws -> Data {
        try await rawMessageData(for: messageID, sourceID: activeSourceID())
    }

    public func rawMessageData(for messageID: String, sourceID: MailSourceID) async throws -> Data {
        let scope = try await resolveScope(for: sourceID)
        if let cached = try await store.cachedRawMessageData(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            messageID: messageID
        ) {
            return cached
        }
        try requireConnected()
        do {
            let rawData = try await client.fetchRawMIME(messageID: messageID, scope: scope)
            try await store.storeRawMessageData(
                rawData,
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                messageID: messageID
            )
            return rawData
        } catch {
            throw Self.mapError(error)
        }
    }

    public func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        try await downloadAttachment(attachment, sourceID: activeSourceID())
    }

    public func downloadAttachment(_ attachment: Attachment, sourceID: MailSourceID) async throws -> Data {
        let scope = try await resolveScope(for: sourceID)
        if let cached = try await store.cachedAttachment(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            attachmentID: attachment.id
        ) {
            return cached
        }
        try requireConnected()
        guard let decoded = MicrosoftGraphAttachment.decodeResource(attachment.resource) else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        do {
            let fetched = try await client.fetchAttachment(
                messageID: decoded.messageID,
                attachmentID: decoded.attachmentID,
                scope: scope
            )
            guard let bytes = fetched.decodedBytes else {
                throw MicrosoftGraphError.invalidResponse
            }
            try await store.storeAttachment(
                bytes,
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                attachmentID: attachment.id
            )
            return bytes
        } catch {
            throw Self.mapError(error)
        }
    }

    // MARK: Message mutations

    public func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        try await setRead(isRead, for: messageIDs, sourceID: activeSourceID())
    }

    public func setRead(_ isRead: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        try await updateMessages(messageIDs, with: MicrosoftGraphMessagePatch(isRead: isRead), scope: scope) { ids in
            try await store.updateMessageRead(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                messageIDs: ids,
                isRead: isRead
            )
        }
    }

    public func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        try await setFlagged(isFlagged, for: messageIDs, sourceID: activeSourceID())
    }

    public func setFlagged(_ isFlagged: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        let flag = MicrosoftGraphFollowupFlag(flagStatus: isFlagged ? "flagged" : "notFlagged")
        try await updateMessages(messageIDs, with: MicrosoftGraphMessagePatch(flag: flag), scope: scope) { ids in
            try await store.updateMessageFlagged(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                messageIDs: ids,
                isFlagged: isFlagged
            )
        }
    }

    /// Applies `patch` to the messages and calls `record` with the ones the server confirmed, one batch at a time,
    /// so the store matches the server even when a later message fails. Drafts staged on this device are updated
    /// one by one, because each needs its version checked.
    private func updateMessages(
        _ messageIDs: [String],
        with patch: MicrosoftGraphMessagePatch,
        scope: MicrosoftGraphMailboxScope,
        record: ([String]) async throws -> Void
    ) async throws {
        let messageIDs = Self.withoutDuplicates(messageIDs)
        let stagedIDs = await (try? store.stagedDraftIDs(accountID: account.id, mailboxKey: scope.mailboxKey)) ?? []
        var completed: Set<String> = []
        var failure: (any Error)?
        do {
            try await changeInBatches(
                messageIDs.filter { !stagedIDs.contains($0) }, .update(patch), scope: scope
            ) { confirmed in
                try await record(confirmed.map(\.id))
                completed.formUnion(confirmed.map(\.id))
            }
            for id in messageIDs where stagedIDs.contains(id) {
                try await update(id, with: patch, scope: scope)
                try await record([id])
                completed.insert(id)
            }
        } catch {
            failure = error
        }
        let completedIDs = messageIDs.filter(completed.contains)
        await emitUpdatesByFolder(messageIDs: completedIDs, scope: scope)
        if let failure { throw Self.mutationError(failure, completed: completedIDs) }
    }

    /// Sends `change` for the messages, one batch at a time, and calls `record` with the ones Graph confirmed
    /// before it sends the next batch. After a batch in which a message failed, it throws the first failure and
    /// leaves the later batches alone. `recover` can turn a failure into a confirmation.
    private func changeInBatches(
        _ messageIDs: [String],
        _ change: MicrosoftGraphMessageChange,
        scope: MicrosoftGraphMailboxScope,
        recover: (String, MicrosoftGraphError) -> Bool = { _, _ in false },
        record: ([(id: String, message: MicrosoftGraphMessage?)]) async throws -> Void
    ) async throws {
        for start in stride(from: 0, to: messageIDs.count, by: MicrosoftGraphClient.maxBatchSize) {
            let batch = Array(messageIDs[start ..< min(start + MicrosoftGraphClient.maxBatchSize, messageIDs.count)])
            var confirmed: [(id: String, message: MicrosoftGraphMessage?)] = []
            var failure: (any Error)?
            for (id, outcome) in await zip(batch, client.changeMessages(batch, change, scope: scope)) {
                switch outcome {
                case .success(let message):
                    confirmed.append((id, message))
                case .failure(let error):
                    if let error = error as? MicrosoftGraphError, recover(id, error) {
                        confirmed.append((id, nil))
                    } else {
                        failure = failure ?? error
                    }
                }
            }
            if !confirmed.isEmpty { try await record(confirmed) }
            if let failure { throw failure }
        }
    }

    /// The error for a change that reached only `completed`, or the plain error when it reached no message.
    private static func mutationError(_ error: any Error, completed: [String]) -> any Error {
        let reason = mapError(PartialMutationError.reason(for: error))
        return completed.isEmpty ? reason : PartialMutationError(completedMessageIDs: completed, underlying: reason)
    }

    /// Updates a message. When it is a draft in the version Brev last saved, the new version is Brev's as well,
    /// so a later discard does not take it for a change made in another app.
    private func update(
        _ id: String,
        with patch: MicrosoftGraphMessagePatch,
        current: MicrosoftGraphMessage? = nil,
        scope: MicrosoftGraphMailboxScope
    ) async throws {
        let savedVersion = try? await stagedRecord(id, scope: scope)?.changeKey
        var version = current?.changeKey
        if savedVersion != nil, current == nil {
            version = try? await client.fetchMessage(id: id, scope: scope, includeBody: false).changeKey
        }
        let updated = try await client.updateMessage(id: id, patch: patch, scope: scope)
        guard let savedVersion, savedVersion == version, let newVersion = updated.changeKey else { return }
        _ = try? await store.changeStagedDraft(
            idOrRemoteID: id, accountID: account.id, mailboxKey: scope.mailboxKey
        ) { stored in
            var stored = stored
            if stored.changeKey == savedVersion { stored.changeKey = newVersion }
            return stored
        }
    }

    public func move(messageIDs: [String], to folder: Folder) async throws {
        try await move(messageIDs: messageIDs, to: folder, sourceID: activeSourceID())
    }

    public func move(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws {
        _ = try await moveMessagesInternal(messageIDs: messageIDs, to: folder, sourceID: sourceID)
    }

    public func moveWithUndo(
        messageIDs: [MessageHeader.ID],
        from sourceFolder: Folder,
        to destination: Folder,
        sourceID: MailSourceID
    ) async throws -> MailMoveUndo? {
        let localIDs = try await localOnlyDraftIDs(in: messageIDs, sourceID: sourceID)
        if destination.role == .trash, !localIDs.isEmpty {
            // A draft without a server copy has nothing to move. Handle the server's messages first, so a
            // failure there leaves the drafts alone.
            let serverIDs = Self.withoutDuplicates(messageIDs.filter { !localIDs.contains($0) })
            let serverUndo = try await moveWithUndo(
                messageIDs: serverIDs, from: sourceFolder, to: destination, sourceID: sourceID
            )
            let restoreDrafts: @Sendable () async throws -> Void
            do {
                restoreDrafts = try await removeLocalOnlyDrafts(localIDs, sourceID: sourceID)
            } catch {
                throw Self.mutationError(error, completed: serverIDs)
            }
            return MailMoveUndo(sourceID: sourceID, originalFolder: sourceFolder) {
                // The drafts come back first, so a failure on the server cannot cost their text.
                try await restoreDrafts()
                let restored = try await serverUndo?.restore() ?? [:]
                return localIDs.reduce(into: restored) { $0[$1] = $1 }
            }
        }
        let movedMap = try await moveMessagesInternal(
            messageIDs: messageIDs,
            to: destination,
            sourceID: sourceID
        )
        guard !movedMap.isEmpty else { return nil }
        return MailMoveUndo(sourceID: sourceID, originalFolder: sourceFolder) { [weak self] in
            guard let self else { return [:] }
            let returned = try await moveMessagesInternal(
                messageIDs: Array(movedMap.values),
                to: sourceFolder,
                sourceID: sourceID
            )
            return movedMap.compactMapValues { returned[$0] }
        }
    }

    public func copy(messageIDs: [String], to folder: Folder) async throws {
        try await copy(messageIDs: messageIDs, to: folder, sourceID: activeSourceID())
    }

    public func copy(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        var completedIDs: [String] = []
        var copiedIDs: [String] = []
        // Copies made before a failure are real, so report them even when the batch throws.
        defer {
            if !copiedIDs.isEmpty { emit(.messagesAdded(folderID: folder.id, messageIDs: copiedIDs)) }
        }
        do {
            try await changeInBatches(
                Self.withoutDuplicates(messageIDs), .copy(destinationFolderID: folder.id), scope: scope
            ) { confirmed in
                completedIDs += confirmed.map(\.id)
                let headers = confirmed.compactMap { $0.message?.toMessageHeader(fallbackFolderID: folder.id) }
                // The copies exist on the server. Failing here would make a retry copy the messages again, and the
                // next sync lists them anyway.
                do {
                    try await store.upsertMessages(headers, accountID: account.id, mailboxKey: scope.mailboxKey)
                    copiedIDs += headers.map(\.id)
                } catch {}
            }
        } catch {
            throw Self.mutationError(error, completed: completedIDs)
        }
    }

    public func delete(messageIDs: [String]) async throws {
        try await delete(messageIDs: messageIDs, sourceID: activeSourceID())
    }

    public func delete(messageIDs: [String], sourceID: MailSourceID) async throws {
        guard !messageIDs.isEmpty else { return }
        let localIDs = try await localOnlyDraftIDs(in: messageIDs, sourceID: sourceID)
        if !localIDs.isEmpty {
            // The server's messages go first, so a failure there leaves the drafts that exist only here alone.
            let serverIDs = Self.withoutDuplicates(messageIDs.filter { !localIDs.contains($0) })
            try await delete(messageIDs: serverIDs, sourceID: sourceID)
            do {
                _ = try await removeLocalOnlyDrafts(localIDs, sourceID: sourceID)
            } catch {
                throw Self.mutationError(error, completed: serverIDs)
            }
            return
        }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        let trashFolderID: String
        do {
            trashFolderID = try await resolveTrashFolderID(scope: scope)
        } catch {
            throw Self.mapError(error)
        }

        var removedByFolder: [String: [String]] = [:]
        var movedToTrashIDs: [String] = []
        let messageIDs = Self.withoutDuplicates(messageIDs)
        // Messages handled before a failure have really moved, so report them even when the batch throws.
        defer {
            for (folderID, ids) in removedByFolder {
                emit(.messagesRemoved(folderID: folderID, messageIDs: ids))
            }
            if !movedToTrashIDs.isEmpty {
                emit(.messagesAdded(folderID: trashFolderID, messageIDs: movedToTrashIDs))
            }
        }
        var completed: Set<String> = []
        do {
            let folderIDs = try await cachedFolderIDs(of: messageIDs, scope: scope)
            func recordRemoved(_ ids: [String]) {
                completed.formUnion(ids)
                for id in ids {
                    if let folderID = folderIDs[id], !folderID.isEmpty { removedByFolder[folderID, default: []].append(id) }
                }
            }
            try await moveInBatches(
                messageIDs.filter { folderIDs[$0] != trashFolderID }, to: trashFolderID, scope: scope
            ) { moved in
                movedToTrashIDs += moved.compactMap(\.newID)
                recordRemoved(moved.map(\.id))
            }
            try await changeInBatches(
                messageIDs.filter { folderIDs[$0] == trashFolderID }, .delete, scope: scope,
                recover: { _, error in
                    // Already gone, which is what the user asked for.
                    if case .notFound = error { true } else { false }
                },
                record: { confirmed in
                    let ids = confirmed.map(\.id)
                    lock.withLock {
                        for id in ids {
                            completedMoves[CompletedMoveKey(mailboxKey: scope.mailboxKey, messageID: id)] =
                                CompletedMove(destinationFolderID: trashFolderID, header: nil)
                        }
                    }
                    await serverDraftsAreGone(ids, scope: scope)
                    try await store.removeMessages(ids: ids, accountID: account.id, mailboxKey: scope.mailboxKey)
                    recordRemoved(ids)
                }
            )
            forgetCompletedMoves(messageIDs, scope: scope)
        } catch {
            throw Self.mutationError(error, completed: messageIDs.filter(completed.contains))
        }
    }

    public func setJunk(_ isJunk: Bool, for messageIDs: [String]) async throws {
        try await setJunk(isJunk, for: messageIDs, sourceID: activeSourceID())
    }

    public func setJunk(_ isJunk: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        let targetRole: FolderRole = isJunk ? .spam : .inbox
        let allFolders = try await folders(in: sourceID)
        guard let target = allFolders.first(where: { $0.role == targetRole }) else {
            throw MailBackendError.notFound(id: targetRole.rawValue)
        }
        _ = try await moveMessagesInternal(messageIDs: messageIDs, to: target, sourceID: sourceID)
    }

    // MARK: Drafts & send

    public func save(draft: Draft) async throws -> Draft {
        try await save(draft: draft, sourceID: activeSourceID())
    }

    public func save(draft: Draft, sourceID: MailSourceID) async throws -> Draft {
        let scope = try await resolveScope(for: sourceID)
        do {
            let saved = try await upload(draft, isForSending: false, scope: scope)
            _ = lock.withLock { saved.remoteID.map { unreportedServerDraftIDs.remove($0) } }
            return saved
        } catch let error as MicrosoftGraphError {
            await refreshDraftsList(scope: scope)
            // The text is stored here, so "not found" would be wrong. A composer would save it as another draft.
            if case .notFound = error { throw MailBackendError.backendSpecific(message: error.localizedDescription) }
            throw Self.mapError(error)
        } catch {
            await refreshDraftsList(scope: scope)
            throw Self.mapError(error)
        }
    }

    /// Stores a draft on this device first, so that a failure never loses it, and then makes its server draft
    /// match it. The local copy counts as unsynced until the server has both the text and the files.
    ///
    /// When the server draft turns out to be gone or changed in another app, a save creates a new one and leaves
    /// the other version alone. A send stops instead, because the user should look first.
    ///
    /// The text of a draft that has not been edited since the last save is never written again, because the server
    /// may have it in another app's HTML while this device only has it in the composer's.
    private func upload(
        _ draft: Draft,
        isForSending: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Draft {
        let payload = buildDraftPayload(from: draft, stagedUploads: [])
        var text = MicrosoftGraphDraftText.digest(of: draft)
        let state = try await draftState(of: draft, scope: scope)
        let existingRemoteID = state.remoteID
        let previous = state.record?.draft.remoteID == existingRemoteID ? state.record : nil
        let isOnServer = previous?.isUnsynced == false && previous?.draft.hasSameContent(as: draft) == true
        // What the server draft held when Brev last wrote or read it.
        var known = previous
        if known == nil, let existingRemoteID { known = await cachedServerDraft(existingRemoteID, scope: scope) }
        var updatedDraft = draft
        updatedDraft.remoteID = existingRemoteID
        var record = MicrosoftGraphStagedDraft(
            draft: updatedDraft,
            changeKey: known?.changeKey,
            serverTexts: known?.knownServerTexts,
            isUnsynced: !isOnServer,
            lostRemoteID: state.lostRemoteID,
            savedAt: now()
        )
        record.hasCopiedImages = known?.hasCopiedImages == true
        record.hiddenFileIDs = known?.hiddenFileIDs
        try await store.upsertStagedDraft(record, accountID: account.id, mailboxKey: scope.mailboxKey)
        let draftIDs = Set([draft.id, draft.remoteID, existingRemoteID, state.record?.draft.remoteID].compactMap { $0 })
        var (files, removedFileIDs) = try await stagedFiles(of: draft, draftIDs: draftIDs, storesThem: true, scope: scope)
        if !isForSending, takeUntoldSeparation(of: draft.id) { emit(.draftKeptSeparately) }
        guard existingRemoteID != nil || draft.attachmentIDs.allSatisfy({ files[$0] != nil }) else {
            throw Self.missingFileError
        }

        var serverCopy: ServerCopy?
        if let existingRemoteID {
            do {
                try requireConnected()
                serverCopy = try await self.serverCopy(existingRemoteID, since: known, scope: scope)
            } catch MicrosoftGraphError.notFound {
                return try await replaceMissingServerDraft(existingRemoteID, of: draft, isForSending: isForSending, scope: scope)
            } catch where isOnServer && !isForSending && !(error is CancellationError) {
                // Nothing waits for an answer: the server got this text from an earlier save.
                return updatedDraft
            }
            if serverCopy == .changedElsewhere {
                // The other app started from this text, so there is nothing newer here to keep.
                if isOnServer, !isForSending { return updatedDraft }
                try await separate(draft.id, from: existingRemoteID, asksBeforeSending: !isForSending, scope: scope)
                if isForSending { throw Self.changedElsewhereError }
                emit(.draftKeptSeparately)
                return try await upload(draft, isForSending: false, scope: scope)
            }
        }
        try requireConnected()
        // The text that the server draft has now, or `nil` when Brev never knew it.
        var serverText = serverCopy?.text
        let isCurrent = if case .current = serverCopy { true } else { false }
        if isOnServer, isCurrent { return updatedDraft }
        if isOnServer, case .changedByBrev(let serverText, let version, lost: .nothing) = serverCopy {
            // Only the version is new.
            _ = await recordSave(of: updatedDraft, version: version, text: serverText, scope: scope)
            return updatedDraft
        }
        // Another app removed a file, which is uploaded again without touching the text. A picture that the window
        // shows and the server's text does not needs the window's text.
        let isMissingPicture = if case .changedByBrev(_, _, lost: .pictureInText) = serverCopy { true } else { false }
        let keepsServerText = isOnServer && serverText != nil && !isMissingPicture
        if keepsServerText, let serverText { text = serverText }
        // The files the server draft has, when it is exactly as Brev left it.
        let knownFileIDs = Set(draft.attachmentIDs.compactMap { files[$0]?.remoteAttachmentID })
        let hasSameFiles = isCurrent && previous?.isUnsynced == false
            && previous?.draft.attachmentIDs == draft.attachmentIDs && knownFileIDs.count == draft.attachmentIDs.count
            && knownFileIDs.isDisjoint(with: known?.hiddenFileIDs ?? [])

        if existingRemoteID == nil, let replyDraft = try await createReplyDraft(for: draft, scope: scope) {
            // Record the server draft before filling it in, so a retry updates it instead of creating another.
            // Until then it holds Graph's quote and images, which a retry may replace.
            updatedDraft.remoteID = replyDraft.id
            serverText = replyDraft.body == nil ? nil : MicrosoftGraphDraftText.digest(of: replyDraft)
            record.hasCopiedImages = true
            try await recordServerDraft(
                replyDraft, text: serverText, for: record, wasListedLocally: state.isListedLocally, scope: scope
            )
        }

        let savedMessage: MicrosoftGraphMessage
        let startedFromServerDraft = updatedDraft.remoteID != nil
        if let remoteID = updatedDraft.remoteID {
            // Before the request, so Brev recognizes either text when the answer is lost.
            if let serverText {
                await recordServerTexts([serverText, text], version: nil, of: updatedDraft, scope: scope)
            }
            do {
                savedMessage = keepsServerText
                    ? try await client.fetchMessage(id: remoteID, scope: scope, includeBody: false)
                    : try await client.updateDraft(id: remoteID, payload: payload, scope: scope)
            } catch MicrosoftGraphError.notFound where remoteID == existingRemoteID {
                return try await replaceMissingServerDraft(remoteID, of: draft, isForSending: isForSending, scope: scope)
            }
            if serverText != nil {
                await recordServerTexts([text], version: savedMessage.changeKey, of: updatedDraft, scope: scope)
            }
        } else {
            savedMessage = try await client.createDraft(payload, scope: scope)
            // Record the server draft before uploads, so a retry updates it instead of creating another.
            updatedDraft.remoteID = savedMessage.id
            try await recordServerDraft(
                savedMessage, text: text, for: record, wasListedLocally: state.isListedLocally, scope: scope
            )
        }
        // Each attachment change gives the server draft a new version, which Graph does not return.
        var changesAttachments = false

        // Reconcile remote attachments when updating an existing remote draft so
        // attachments/inline images removed by the user are deleted server-side. A new reply
        // draft may hold inline images that Graph copied from the parent.
        var serverFileIDs = hasSameFiles ? knownFileIDs : []
        var inlineServerFileIDs: Set<String> = []
        if startedFromServerDraft, !hasSameFiles {
            let serverFiles = try await client.listAttachments(messageID: savedMessage.id, scope: scope)
            serverFileIDs = Set(serverFiles.map(\.id))
            inlineServerFileIDs = Set(serverFiles.filter { $0.isInline == true }.map(\.id))
            guard draft.attachmentIDs.allSatisfy({ files[$0] != nil || serverFileIDs.contains($0) }) else {
                throw Self.missingFileError
            }
            let wantedServerFileIDs = Set(draft.attachmentIDs.map { files[$0]?.remoteAttachmentID ?? $0 })
            for id in serverFileIDs.subtracting(wantedServerFileIDs).sorted() {
                changesAttachments = true
                try await client.deleteAttachment(messageID: savedMessage.id, attachmentID: id, scope: scope)
            }
            if serverText == nil {
                // Until now the server draft could hold text or files that Brev never read.
                await recordServerTexts([text], version: savedMessage.changeKey, of: updatedDraft, scope: scope)
            }
        }

        // Upload the files the server draft lacks, also one that another app removed from it,
        // while keeping local staged payloads intact for LocalDraftAttachmentProviding.
        for id in draft.attachmentIDs {
            guard var item = files[id] else { continue }
            // An inline file that the new text does not show would look like no attachment to the recipient.
            var hiddenID = keepsServerText || item.isInline
                ? nil : item.remoteAttachmentID.flatMap { inlineServerFileIDs.contains($0) ? $0 : nil }
            // Graph takes no larger file in one request. The draft matters more than how its file is listed.
            if item.data.count >= Self.maximumUploadBytes { hiddenID = nil }
            if hiddenID != nil || item.remoteAttachmentID.map({ serverFileIDs.contains($0) }) != true {
                let upload = MicrosoftGraphFileAttachmentUpload(
                    name: item.filename,
                    contentType: item.mimeType,
                    data: item.data,
                    isInline: item.isInline,
                    contentId: item.contentID
                )
                do {
                    item.remoteAttachmentID = try await client.addAttachment(
                        messageID: savedMessage.id,
                        attachment: upload,
                        scope: scope
                    ).id
                    changesAttachments = true
                } catch MicrosoftGraphError.httpError(statusCode: 413, _, _) where hiddenID != nil {
                    hiddenID = nil
                }
            }
            if item.draftID != draft.id || files[id]?.remoteAttachmentID != item.remoteAttachmentID {
                item.draftID = draft.id
                try await store.upsertStagedAttachment(item, accountID: account.id, mailboxKey: scope.mailboxKey)
                files[id] = item
                lock.withLock { stagedAttachmentsByID[id] = item }
            }
            if let hiddenID {
                try await client.deleteAttachment(messageID: savedMessage.id, attachmentID: hiddenID, scope: scope)
            }
        }

        let folders = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
        let draftsFolderID = savedMessage.parentFolderId
            ?? folders.first(where: { $0.role == .drafts })?.id
            ?? "drafts"
        var header = savedMessage.toMessageHeader(fallbackFolderID: draftsFolderID)
        if !updatedDraft.attachmentIDs.isEmpty, !header.hasAttachments {
            header = MessageHeader(
                id: header.id,
                threadID: header.threadID,
                folderID: header.folderID,
                from: header.from,
                replyTo: header.replyTo,
                to: header.to,
                cc: header.cc,
                bcc: header.bcc,
                subject: header.subject,
                snippet: header.snippet,
                date: header.date,
                internalDate: header.internalDate,
                isRead: header.isRead,
                isFlagged: header.isFlagged,
                isAnswered: header.isAnswered,
                isForwarded: header.isForwarded,
                hasAttachments: true,
                flagColor: header.flagColor,
                messageID: header.messageID,
                inReplyTo: header.inReplyTo,
                references: header.references,
                labels: header.labels
            )
        }
        // A body cached before this save would show older text.
        try? await store.removeMessages(ids: [header.id], accountID: account.id, mailboxKey: scope.mailboxKey)
        try await store.upsertMessages(
            [header],
            accountID: account.id,
            mailboxKey: scope.mailboxKey
        )
        var version = savedMessage.changeKey
        if changesAttachments {
            version = try? await client.fetchMessage(id: savedMessage.id, scope: scope, includeBody: false).changeKey
        }
        if await recordSave(of: updatedDraft, version: version, text: text, scope: scope), !removedFileIDs.isEmpty {
            // Until now, a file that the user had removed could still be on the server and had to be known as Brev's.
            try? await store.removeStagedAttachments(
                ids: removedFileIDs.sorted(), accountID: account.id, mailboxKey: scope.mailboxKey
            )
        }
        emit(.folderRefreshed(folderID: draftsFolderID))
        return updatedDraft
    }

    /// Whether exactly this draft is stored here, waits for the server and can be opened from Drafts. A draft with
    /// a server copy is opened from the row of that copy.
    public func keepsLocalCopy(of draft: Draft) async -> Bool {
        guard let shared = try? await store.sharedMailboxes(accountID: account.id) else { return false }
        for scope in [.me] + shared.map({ MicrosoftGraphMailboxScope.shared(email: $0.email) }) {
            guard let stored = try? await stagedRecord(draft.id, scope: scope),
                  stored.isUnsynced, stored.draft.hasSameContent(as: draft),
                  await draftsFolder(scope: scope) != nil,
                  let attachments = try? await store.stagedAttachments(
                      forDraftIDs: [draft.id], accountID: account.id, mailboxKey: scope.mailboxKey
                  ) else { continue }
            return Set(draft.attachmentIDs).isSubset(of: attachments.map(\.id))
        }
        return false
    }

    /// Drafts in the primary and shared mailboxes with text or files that the server may lack. Every other mail
    /// change on a Graph account is made on the server at once or fails, so nothing else waits on this device.
    public func unsyncedChangeCount() async -> Int {
        await (try? store.unsyncedDraftCount(accountID: account.id)) ?? 0
    }

    public func draft(for messageID: String) async throws -> Draft? {
        try await draft(for: messageID, sourceID: activeSourceID())
    }

    /// The draft behind a row in Drafts, or the one with this local ID. The stored copy opens as long as the text and
    /// files on the server are Brev's own, and also when the server does not answer. A version from another app
    /// takes its place, unless this device holds newer text, which then becomes a separate draft.
    public func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
        let scope = try await resolveScope(for: sourceID)
        let record = try await stagedRecord(messageID, scope: scope)
        guard lock.withLock({ isConnected }), liveServerDraftID(messageID) != nil,
              let drafts = await draftsFolder(scope: scope) else { return record?.draft }
        if let record {
            guard record.draft.remoteID == messageID else { return record.draft }
            switch try? await serverCopy(
                messageID, since: record, timeout: Self.draftVersionCheckTimeout, scope: scope
            ) {
            case .current, nil: return record.draft
            case .changedByBrev where record.isUnsynced: return record.draft
            case .changedByBrev(_, let version, lost: .nothing):
                // Only the version is new. Another window may have saved since `record` was read.
                _ = try? await store.changeStagedDraft(
                    idOrRemoteID: record.draft.id, accountID: account.id, mailboxKey: scope.mailboxKey
                ) { stored in
                    guard stored == record else { return stored }
                    var stored = stored
                    stored.changeKey = version
                    return stored
                }
                return record.draft
            case .changedElsewhere where record.isUnsynced:
                try await separate(record.draft.id, from: messageID, asksBeforeSending: true, scope: scope)
                emit(.draftKeptSeparately)
            case .changedByBrev, .changedElsewhere: break
            }
        } else {
            let row = try await store.message(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: messageID)
            guard row?.folderID == drafts.id else { return nil }
        }
        do {
            return try await adoptServerDraft(messageID, replacing: record, folderID: drafts.id, scope: scope)
        } catch where record == nil && !(error is MailBackendError) {
            // The caller reads the message itself, and reports why that fails.
            return nil
        } catch {
            throw Self.mapError(error)
        }
    }

    /// Makes the server's version of a draft the one Brev edits, with its files. When another app changed the text
    /// or the files, a window that still shows the replaced copy saves its text as a separate draft. Returns `nil` when Graph
    /// does not hand over a file, and throws when the composer could not open the result.
    private func adoptServerDraft(
        _ id: String,
        replacing record: MicrosoftGraphStagedDraft?,
        folderID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Draft? {
        let message = try await client.fetchMessage(id: id, scope: scope, includeBody: true)
        guard message.isDraft != false else { return nil }
        // Graph does not count inline files as attachments, so always ask. A file missing here would be sent unseen.
        let serverFiles = try await client.listAttachments(messageID: id, scope: scope)
        let header = message.toMessageHeader(fallbackFolderID: folderID)
        try await store.upsertMessages([header], accountID: account.id, mailboxKey: scope.mailboxKey)
        try await store.storeBody(
            message.toMessageBody(fetchedAttachments: serverFiles), accountID: account.id, mailboxKey: scope.mailboxKey
        )

        var files: [MicrosoftGraphStagedAttachment] = []
        for file in serverFiles {
            guard let data = file.decodedBytes else { return nil }
            let attachment = file.toDomainAttachment(messageID: id)
            files.append(MicrosoftGraphStagedAttachment(
                id: "staged-\(UUID().uuidString)", draftID: "", remoteAttachmentID: file.id, filename: attachment.name,
                mimeType: attachment.mimeType, data: data, isInline: attachment.isInline, contentID: attachment.contentID
            ))
        }
        let body = MicrosoftGraphComposerHTML(message.body.map(MicrosoftGraphDraftText.html) ?? "", files: files)
        guard body.isWithinLimits else { throw Self.draftTooLargeError }
        let draft = Draft(server: header, html: body.html, attachmentIDs: files.map(\.id), replacing: record?.draft)
        let text = MicrosoftGraphDraftText.digest(of: message)
        var isFromBrev = record?.knownServerTexts?.contains(text) == true
        if isFromBrev, let record {
            isFromBrev = try await areFromBrev(serverFiles, of: record, remoteID: id, scope: scope)
        }
        for var file in body.files {
            file.draftID = draft.id
            try await store.upsertStagedAttachment(file, accountID: account.id, mailboxKey: scope.mailboxKey)
        }
        var adopted = MicrosoftGraphStagedDraft(
            draft: draft, changeKey: message.changeKey, serverTexts: [text], savedAt: now()
        )
        adopted.hiddenFileIDs = zip(files, body.files).filter { $0.isInline && !$1.isInline }
            .compactMap(\.0.remoteAttachmentID)
        // If another window stores newer text here in the meantime, the store keeps that as a separate draft.
        try await store.upsertStagedDraft(adopted, accountID: account.id, mailboxKey: scope.mailboxKey)
        if let record, !record.isUnsynced {
            if !isFromBrev { leaveServerDraft(id, by: record.draft.id, isUntold: true, asksBeforeSending: true) }
            try? await removeStoredFiles(draftIDs: [record.draft.id, id], scope: scope)
        }
        return draft
    }

    /// Read-only access to a saved draft's complete locally staged payloads (zero network calls).
    public func localDraftAttachments(for draft: Draft) async throws -> [MIMEMessageAttachment] {
        try await localDraftAttachments(for: draft, sourceID: activeSourceID())
    }

    /// Source-scoped read-only access to a saved draft's locally staged payloads (zero network calls).
    public func localDraftAttachments(
        for draft: Draft,
        sourceID: MailSourceID
    ) async throws -> [MIMEMessageAttachment] {
        let scope = try await resolveScope(for: sourceID)
        var canonical = try await stagedRecord(draft.remoteID ?? draft.id, scope: scope)?.draft
        if canonical == nil { canonical = try await stagedRecord(draft.id, scope: scope)?.draft }
        guard canonical == draft else {
            throw MailBackendError.notFound(id: draft.id)
        }
        let candidateDraftIDs = Set([draft.id, draft.remoteID, canonical?.remoteID].compactMap { $0 })
        var result: [MIMEMessageAttachment] = []
        for id in draft.attachmentIDs {
            let staged: MicrosoftGraphStagedAttachment? = if let cached = lock.withLock({ stagedAttachmentsByID[id] }) {
                cached
            } else {
                try await store.stagedAttachment(
                    id: id,
                    accountID: account.id,
                    mailboxKey: scope.mailboxKey
                )
            }
            guard let staged, candidateDraftIDs.contains(staged.draftID) else {
                throw MailBackendError.notFound(id: id)
            }
            result.append(
                MIMEMessageAttachment(
                    id: staged.id,
                    filename: staged.filename,
                    mimeType: staged.mimeType,
                    data: staged.data,
                    isInline: staged.isInline,
                    contentID: staged.contentID
                )
            )
        }
        return result
    }

    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String
    ) async throws -> String {
        try await uploadAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType,
            sourceID: activeSourceID()
        )
    }

    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        sourceID: MailSourceID
    ) async throws -> String {
        let scope = try await resolveScope(for: sourceID)
        let canonicalDraftID = await resolveCanonicalLocalDraftID(for: draftID, scope: scope)
        let attachmentID = "staged-\(UUID().uuidString)"
        let item = MicrosoftGraphStagedAttachment(
            id: attachmentID,
            draftID: canonicalDraftID,
            remoteAttachmentID: nil,
            filename: filename,
            mimeType: mimeType,
            data: data,
            isInline: false,
            contentID: nil
        )
        try await store.upsertStagedAttachment(item, accountID: account.id, mailboxKey: scope.mailboxKey)
        lock.withLock {
            stagedAttachmentsByID[attachmentID] = item
        }
        return attachmentID
    }

    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String {
        try await stageInlineAttachment(
            draftID: draftID,
            contentID: contentID,
            filename: filename,
            mimeType: mimeType,
            data: data,
            sourceID: activeSourceID()
        )
    }

    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data,
        sourceID: MailSourceID
    ) async throws -> String {
        let scope = try await resolveScope(for: sourceID)
        let canonicalDraftID = await resolveCanonicalLocalDraftID(for: draftID, scope: scope)
        let attachmentID = "inline-\(UUID().uuidString)"
        let item = MicrosoftGraphStagedAttachment(
            id: attachmentID,
            draftID: canonicalDraftID,
            remoteAttachmentID: nil,
            filename: filename,
            mimeType: mimeType,
            data: data,
            isInline: true,
            contentID: contentID
        )
        try await store.upsertStagedAttachment(item, accountID: account.id, mailboxKey: scope.mailboxKey)
        lock.withLock {
            stagedAttachmentsByID[attachmentID] = item
        }
        return attachmentID
    }

    public func discard(draftID: String) async throws {
        try await discard(draftID: draftID, sourceID: activeSourceID())
    }

    public func discard(draftID: String, sourceID: MailSourceID) async throws {
        let scope = try await resolveScope(for: sourceID)
        let staged = try await stagedRecord(draftID, scope: scope)
        var remoteID = staged?.draft.remoteID
        if staged == nil,
           let header = try await store.message(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: draftID),
           try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
           .contains(where: { $0.role == .drafts && $0.id == header.folderID }) {
            // A draft opened from another device may only have a cached header.
            remoteID = header.id
        }
        try await discard(draftID: draftID, confirmedRemoteID: remoteID, sourceID: sourceID)
    }

    /// Discards a draft, deleting only the server draft this composer confirmed and only while it still is the
    /// version Brev last knew. Otherwise it throws once and keeps both the server draft and the local copy.
    /// Discarding again then removes the local copy and leaves the server draft alone.
    public func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
        let scope = try await resolveScope(for: sourceID ?? activeSourceID())
        try await discard(draftID: draftID, confirmedRemoteID: confirmedRemoteID, forgetsFiles: true, scope: scope)
    }

    private func discard(
        draftID: String,
        confirmedRemoteID: String?,
        forgetsFiles: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws {
        let staged = try await stagedRecord(draftID, scope: scope)
        let localID = staged?.draft.id ?? draftID
        if takeUntoldSeparation(of: localID) { throw Self.keptServerDraftError }
        let knownID = serverDraftID(staged?.draft.remoteID, of: localID)
        // A stored draft without a server draft has left the one its window may still name.
        let isLeftAlone = (staged != nil && staged?.draft.remoteID == nil)
            || confirmedRemoteID.map { separatedServerIDs(of: localID).contains($0) } == true
        var remoteID = isLeftAlone ? nil : serverDraftID(confirmedRemoteID, of: localID)
        if remoteID == nil, let knownID, lock.withLock({ unreportedServerDraftIDs.contains(knownID) }) {
            // The save or send that created this server draft failed before the composer got its ID.
            remoteID = knownID
        }
        if let knownID, knownID != remoteID {
            throw MailBackendError.notFound(id: draftID)
        }
        if let remoteID, remoteID != draftID, let owner = try await stagedRecord(remoteID, scope: scope),
           owner.draft.id != staged?.draft.id {
            // Another window has saved this server draft since.
            throw MailBackendError.notFound(id: draftID)
        }
        // Preserve both the remote mapping and attachments until deletion is confirmed.
        if let remoteID {
            try requireConnected()
            do {
                let known = staged?.draft.remoteID == remoteID
                    ? staged : await cachedServerDraft(remoteID, scope: scope)
                if try await serverCopy(remoteID, since: known, scope: scope) == .changedElsewhere {
                    // The next discard removes only what is on this device.
                    leaveServerDraft(remoteID, by: localID)
                    throw Self.keptServerDraftError
                }
                try await client.deleteMessage(id: remoteID, scope: scope)
            } catch MicrosoftGraphError.notFound {
                // The previous attempt may have failed during local cleanup.
            } catch {
                throw Self.mapError(error)
            }
        }
        let goneID = remoteID ?? (confirmedRemoteID?.isEmpty == true || isLeftAlone ? nil : confirmedRemoteID)
        let isRemoved = try await finishDraft(
            localID, as: staged?.draft, remoteID: goneID, forgetsFiles: forgetsFiles, scope: scope
        )
        if isRemoved, let rowID = remoteID ?? staged?.draft.id ?? goneID { await emitDraftRemoved(rowID, scope: scope) }
    }

    /// Removes a draft that was discarded or sent from this device. Text that another window has stored since
    /// `handled` was read is kept as a draft on this device. Returns whether the draft is gone.
    private func finishDraft(
        _ draftID: String,
        as handled: Draft?,
        remoteID: String?,
        mayBeSent: Bool = false,
        forgetsFiles: Bool = true,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Bool {
        let isNewer: @Sendable (MicrosoftGraphStagedDraft) -> Bool = { stored in
            handled.map { !stored.draft.hasSameContent(as: $0) } ?? true
        }
        if let remoteID {
            await serverDraftIsGone(remoteID, mayBeSent: mayBeSent, scope: scope, keeping: isNewer)
            try await store.removeMessages(ids: [remoteID], accountID: account.id, mailboxKey: scope.mailboxKey)
        }
        let goneIDs = lock.withLock { Set(goneServerDrafts.keys) }.union(separatedServerIDs(of: draftID))
        let remaining = try await store.changeStagedDraft(
            idOrRemoteID: draftID, accountID: account.id, mailboxKey: scope.mailboxKey
        ) { stored in
            // Another window may have saved the same text as a new server draft.
            let hasServerCopy = stored.draft.remoteID.map { !goneIDs.contains($0) } ?? false
            return hasServerCopy || isNewer(stored) ? stored : nil
        }.after
        guard remaining == nil else {
            await refreshDraftsList(scope: scope)
            return false
        }
        let draftIDs = Set([draftID, remoteID].compactMap { $0 })
        try await removeStoredFiles(draftIDs: draftIDs, scope: scope)
        if forgetsFiles {
            lock.withLock {
                stagedAttachmentsByID = stagedAttachmentsByID.filter { !draftIDs.contains($0.value.draftID) }
            }
        }
        return true
    }

    public func send(draft: Draft) async throws -> SendResult {
        try await send(draft: draft, sourceID: activeSourceID())
    }

    public func send(draft: Draft, sourceID: MailSourceID) async throws -> SendResult {
        guard !draft.to.isEmpty || !draft.cc.isEmpty || !draft.bcc.isEmpty else {
            throw DraftValidationError.missingRecipients
        }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)

        do {
            let state = try await draftState(of: draft, scope: scope)
            if let lostID = state.lostRemoteID {
                // Ask once. The user can look in Sent and then send it again.
                lock.withLock { goneServerDrafts[lostID] = false }
                try await store.changeStagedDraft(
                    idOrRemoteID: draft.id, accountID: account.id, mailboxKey: scope.mailboxKey
                ) { stored in
                    var stored = stored
                    stored.lostRemoteID = nil
                    return stored
                }
                throw Self.missingServerDraftError
            }
            if let question = try await takeSendQuestion(of: draft.id, scope: scope) { throw question }
            let sent: Draft?
            let sendID: String?
            // `sendMail` cannot name a parent, so a reply is always sent from a saved draft.
            if state.remoteID != nil || draft.inReplyToMessageID?.isEmpty == false {
                let updated = try await upload(draft, isForSending: true, scope: scope)
                guard let id = updated.remoteID else { throw MicrosoftGraphError.invalidResponse }
                do {
                    try await client.sendDraft(id: id, scope: scope)
                } catch MicrosoftGraphError.notFound {
                    await missingServerDraft(id, isReported: true, scope: scope)
                    throw Self.missingServerDraftError
                }
                sent = updated
                sendID = id
            } else {
                let files = try await stagedFiles(of: draft, draftIDs: [draft.id], storesThem: false, scope: scope).attached
                let attachments = draft.attachmentIDs.compactMap { files[$0] }
                guard attachments.count == draft.attachmentIDs.count else { throw Self.missingFileError }
                let payload = buildDraftPayload(from: draft, stagedUploads: attachments)
                try await client.sendMail(
                    MicrosoftGraphSendMailRequest(message: payload, saveToSentItems: true),
                    scope: scope
                )
                sent = state.record?.draft
                sendID = nil
            }
            // The mail is sent, so a failed cleanup must not look like a failed send.
            let isRemoved = try? await finishDraft(draft.id, as: sent, remoteID: sendID, mayBeSent: true, scope: scope)
            if isRemoved == true, sendID == nil, state.isListedLocally { await emitDraftRemoved(draft.id, scope: scope) }
            return SendResult(sentMessageID: sendID ?? draft.id)
        } catch let error as DraftValidationError {
            throw error
        } catch {
            await refreshDraftsList(scope: scope)
            throw Self.mapError(error)
        }
    }

    // MARK: Search

    public func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        try await search(query, sourceID: activeSourceID())
    }

    public func search(_ query: SearchQuery, sourceID: MailSourceID) async throws -> [MessageHeader] {
        let scope = try await resolveScope(for: sourceID)
        if query.execution == .cacheOnly {
            return try await store.searchCachedMessages(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                query: query,
                limit: Self.defaultPageSize
            )
        }

        guard let serverQuery = Self.serverQuery(for: query) else {
            return try await store.searchCachedMessages(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                query: query,
                limit: Self.defaultPageSize
            )
        }

        if query.execution == .cacheThenServer, !lock.withLock({ isConnected }) {
            return try await store.searchCachedMessages(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                query: query,
                limit: Self.defaultPageSize
            )
        }

        do {
            try requireConnected()
            let fallbackFolder = query.folderID ?? "inbox"
            var matches: [MessageHeader] = []
            var nextLink: String?
            var pageCount = 0
            // Graph cannot combine a text search with read and flag filters, so those are applied here. More pages
            // are then needed to fill the list.
            repeat {
                try Task.checkCancellation()
                let page = try await client.findMessages(
                    serverQuery,
                    folderID: query.folderID,
                    scope: scope,
                    pageSize: Self.searchPageSize,
                    nextLink: nextLink
                )
                let headers = page.messages.map { $0.toMessageHeader(fallbackFolderID: fallbackFolder) }
                try? await store.upsertMessages(headers, accountID: account.id, mailboxKey: scope.mailboxKey)
                matches += headers.filter { query.matchesMetadata($0) }
                nextLink = page.nextLink
                pageCount += 1
            } while nextLink != nil && matches.count < Self.maxSearchResults && pageCount < Self.maxSearchPages
            var seen: Set<String> = []
            return matches.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.id < rhs.id
            }
        } catch let error as MicrosoftGraphError where error == .networkFailure && query.execution == .cacheThenServer {
            return try await store.searchCachedMessages(
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                query: query,
                limit: Self.defaultPageSize
            )
        } catch {
            throw Self.mapError(error)
        }
    }

    // MARK: Cached headers, bounded reads, conversations & attachments (zero-network)

    public func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try await cachedMessageHeaders(in: folder, sourceID: sourceID, limit: Int.max, since: nil)
    }

    public func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader] {
        let scope = try await resolveScope(for: sourceID)
        guard limit > 0 else { return [] }
        let cached = try await store.boundedMessages(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            folderID: folder.id,
            since: since,
            limit: limit
        )
        let localDrafts = await localDraftHeaders(in: folder, scope: scope).filter { $0.date >= since ?? .distantPast }
        guard !localDrafts.isEmpty else { return cached }
        return Array((localDrafts + cached).sorted { $0.date > $1.date }.prefix(limit))
    }

    public func cachedMessageHeader(
        messageID: MessageHeader.ID,
        folderID: Folder.ID
    ) async -> MessageHeader? {
        for scope in await knownScopes() {
            if let header = await cachedMessageHeader(messageID: messageID, folderID: folderID, scope: scope) {
                return header
            }
        }
        return nil
    }

    private func cachedMessageHeader(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        scope: MicrosoftGraphMailboxScope
    ) async -> MessageHeader? {
        guard let header = try? await store.message(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            messageID: messageID
        ) else {
            guard let drafts = await draftsFolder(scope: scope), drafts.id == folderID else { return nil }
            return await localDraftHeaders(in: drafts, scope: scope).first { $0.id == messageID }
        }
        return header.folderID == folderID ? header : nil
    }

    public func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader] {
        for scope in await knownScopes() {
            let found = await cachedMessageHeaders(messageIDs: messageIDs, folderID: folderID, scope: scope)
            // A folder belongs to one mailbox, so the first mailbox with a match has them all.
            if !found.isEmpty { return found }
        }
        return [:]
    }

    private func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID,
        scope: MicrosoftGraphMailboxScope
    ) async -> [MessageHeader.ID: MessageHeader] {
        var found = await cachedHeaders(messageIDs, scope: scope)
        let missing = Set(messageIDs).subtracting(found.keys)
        found = found.filter { $0.value.folderID == folderID }
        if !missing.isEmpty, let drafts = await draftsFolder(scope: scope), drafts.id == folderID {
            for header in await localDraftHeaders(in: drafts, scope: scope) where missing.contains(header.id) {
                found[header.id] = header
            }
        }
        return found
    }

    public func freshDeliveryMessageIDs(since: Date) async -> Set<MessageHeader.ID> {
        lock.withLock {
            let cutoff = now().addingTimeInterval(-Self.maxFreshDeliveryWindow)
            freshDeliveries = freshDeliveries.filter { $0.value >= cutoff }
            return Set(freshDeliveries.filter { $0.value >= since }.keys)
        }
    }

    public func cachedBody(for messageID: MessageHeader.ID, sourceID: MailSourceID?) async -> MessageBody? {
        let resolvedSource = sourceID ?? activeSourceID()
        guard let scope = try? await resolveScope(for: resolvedSource) else { return nil }
        if let cached = try? await store.cachedBody(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            messageID: messageID
        ) {
            return cached
        }
        return await localDraftBody(for: messageID, scope: scope)
    }

    public func cachedAttachmentData(_ attachment: Attachment, sourceID: MailSourceID?) async -> Data? {
        let resolvedSource = sourceID ?? activeSourceID()
        guard let scope = try? await resolveScope(for: resolvedSource) else { return nil }
        return try? await store.cachedAttachment(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            attachmentID: attachment.id
        )
    }

    public func cachedListUnsubscribe(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> ListUnsubscribeOptions? {
        await cachedBody(for: messageID, sourceID: sourceID)?.listUnsubscribe
    }

    public func cachedIsBulkPrecedence(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> Bool {
        await cachedBody(for: messageID, sourceID: sourceID)?.isBulkPrecedence ?? false
    }

    public func cachedAttachmentMessages(in folders: [Folder]) async -> [CachedAttachmentMessage] {
        await cachedAttachmentMessages(in: folders, sourceID: activeSourceID())
    }

    public func cachedAttachmentMessages(
        in folders: [Folder],
        sourceID: MailSourceID
    ) async -> [CachedAttachmentMessage] {
        guard let scope = try? await resolveScope(for: sourceID) else { return [] }
        return await (try? store.cachedAttachmentMessages(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            folderIDs: Set(folders.map(\.id))
        )) ?? []
    }

    public func cachedConversation(
        around anchor: ConversationMember,
        includeSpamAndTrash: Bool
    ) async throws -> ConversationSnapshot {
        guard anchor.sourceID.accountID == account.id else {
            throw ConversationLookupError.foreignSource
        }
        let scope: MicrosoftGraphMailboxScope
        do {
            scope = try await resolveScope(for: anchor.sourceID)
        } catch {
            throw ConversationLookupError.foreignSource
        }

        let allFolders = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
        let excludedIDs = includeSpamAndTrash
            ? Set<Folder.ID>()
            : Set(allFolders.filter { $0.role == .spam || $0.role == .trash }.map(\.id))

        let cachedAnchor = try await store.message(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            messageID: anchor.header.id
        )
        let conversationID: String = if let cachedThread = cachedAnchor?.threadID, !cachedThread.isEmpty {
            cachedThread
        } else if !anchor.header.threadID.isEmpty {
            anchor.header.threadID
        } else {
            anchor.header.id
        }

        let related = try await store.conversationMessages(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            conversationID: conversationID
        )

        var members: [ConversationMember] = [anchor]
        var seenLocations: Set<ConversationLocation> = [anchor.location]
        for header in related {
            if !includeSpamAndTrash, excludedIDs.contains(header.folderID), header.id != anchor.header.id {
                continue
            }
            let member = ConversationMember(
                sourceID: anchor.sourceID,
                header: header,
                folderGeneration: nil,
                references: header.references
            )
            if seenLocations.insert(member.location).inserted {
                members.append(member)
            }
        }

        return try ConversationSnapshot(
            anchor: anchor.location,
            members: members,
            coverage: .cached,
            excludedFolderIDs: Array(excludedIDs).sorted()
        )
    }

    // MARK: MailboxBackgroundRefreshing

    public func refreshMailbox(for sourceID: MailSourceID) async throws {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            try await syncFolders(scope: scope)
            let currentFolders = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
            let priorityFolders = currentFolders.filter { $0.role == .inbox || $0.role == .sent }
            let targets = priorityFolders.isEmpty ? Array(currentFolders.prefix(1)) : priorityFolders
            for (index, folder) in targets.enumerated() {
                emit(.syncProgress(completed: index, total: targets.count))
                try await syncFolderMessagesDelta(folder: folder, scope: scope)
            }
            emit(.syncProgress(completed: targets.count, total: targets.count))
            let refreshedAt = now()
            lock.withLock {
                lastSyncError = nil
                lastSyncRequiresReauthentication = false
                lastSuccessfulSyncAt = refreshedAt
                lastBackgroundRefreshSnapshot = BackgroundRefreshSnapshot(
                    refreshedFolderCount: targets.count,
                    deferredFolderCount: max(0, currentFolders.count - targets.count),
                    refreshedAt: refreshedAt
                )
            }
        } catch {
            recordFailure(error)
            throw Self.mapError(error)
        }
    }

    // MARK: ProviderLabelCatalogManaging & MessageLabelManaging (Exchange categories)

    public func labelCatalog(for sourceID: MailSourceID) async throws -> [ProviderLabel] {
        let scope = try await resolveScope(for: sourceID)
        let cached = try await store.categories(accountID: account.id, mailboxKey: scope.mailboxKey)
        if !cached.isEmpty {
            return cached.map { $0.toProviderLabel() }
        }
        guard lock.withLock({ isConnected }) else { return [] }
        do {
            let fetched = try await syncCategories(scope: scope)
            return fetched.map { $0.toProviderLabel() }
        } catch {
            throw Self.mapError(error)
        }
    }

    public func createLabel(
        name: String,
        parentID: String?,
        sourceID: MailSourceID
    ) async throws -> ProviderLabel {
        _ = parentID
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            let created = try await client.createCategory(displayName: name, colorPreset: nil, scope: scope)
            try await store.upsertCategory(created, accountID: account.id, mailboxKey: scope.mailboxKey)
            return created.toProviderLabel()
        } catch {
            throw Self.mapError(error)
        }
    }

    public func renameLabel(
        id: String,
        name: String,
        sourceID: MailSourceID
    ) async throws -> ProviderLabel {
        _ = id
        _ = name
        _ = try await resolveScope(for: sourceID)
        // Microsoft Graph v1.0 PATCH /outlook/masterCategories/{id} supports color updates only.
        throw MailBackendError.notSupported(.labels)
    }

    public func deleteLabel(id: String, sourceID: MailSourceID) async throws {
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        do {
            try await client.deleteCategory(id: id, scope: scope)
            try await store.removeCategory(id: id, accountID: account.id, mailboxKey: scope.mailboxKey)
        } catch {
            throw Self.mapError(error)
        }
    }

    public func updateLabel(
        id: String,
        visibility: ProviderLabelVisibility?,
        color: ProviderLabelColor?,
        sourceID: MailSourceID
    ) async throws -> ProviderLabel {
        _ = visibility
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        let preset = MicrosoftGraphOutlookCategory.presetName(for: color)
        do {
            let updated = try await client.updateCategory(id: id, colorPreset: preset, scope: scope)
            try await store.upsertCategory(updated, accountID: account.id, mailboxKey: scope.mailboxKey)
            return updated.toProviderLabel()
        } catch {
            throw Self.mapError(error)
        }
    }

    public func setLabels(
        _ labels: [String],
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID],
        sourceID: MailSourceID?
    ) async throws {
        guard !labels.isEmpty, !messageIDs.isEmpty else { return }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID ?? activeSourceID())
        let catalog = try await store.categories(accountID: account.id, mailboxKey: scope.mailboxKey)
        let targetNames = labels.map { raw -> String in
            catalog.first(where: { $0.id == raw })?.displayName ?? raw
        }

        var completedIDs: [String] = []
        do {
            for messageID in Self.withoutDuplicates(messageIDs) {
                // The update replaces the whole list, and the cached copy may miss categories added in Outlook.
                let current = try await client.fetchMessage(id: messageID, scope: scope, includeBody: false)
                var updated = current.categories ?? []
                if isEnabled {
                    for name in targetNames where !updated.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                        updated.append(name)
                    }
                } else {
                    let removeSet = Set(targetNames.map { $0.lowercased() })
                    updated.removeAll { removeSet.contains($0.lowercased()) }
                }

                try await update(
                    messageID, with: MicrosoftGraphMessagePatch(categories: updated), current: current, scope: scope
                )
                try await store.updateMessageCategories(
                    accountID: account.id,
                    mailboxKey: scope.mailboxKey,
                    messageID: messageID,
                    categories: updated
                )
                completedIDs.append(messageID)
            }
            await emitUpdatesByFolder(messageIDs: completedIDs, scope: scope)
        } catch {
            await emitUpdatesByFolder(messageIDs: completedIDs, scope: scope)
            throw Self.mutationError(error, completed: completedIDs)
        }
    }

    // MARK: ServerSearchSyntaxProviding

    public func serverSearchSyntax(for sourceID: MailSourceID) async throws -> ServerSearchSyntaxDescription? {
        _ = try await resolveScope(for: sourceID)
        return ServerSearchSyntaxDescription(
            identifier: "microsoft-graph-kql",
            displayName: String(localized: "Microsoft 365 Search Words", bundle: .module),
            examples: [
                ServerSearchSyntaxExample(
                    query: "from:",
                    explanation: String(localized: "Mail from someone", bundle: .module)
                ),
                ServerSearchSyntaxExample(
                    query: "subject:",
                    explanation: String(localized: "Mail with a word in the subject", bundle: .module)
                ),
                ServerSearchSyntaxExample(
                    query: "hasAttachments:true",
                    explanation: String(localized: "Mail with attachments", bundle: .module)
                )
            ]
        )
    }

    // MARK: SyncHealthReporting

    public func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth {
        let snapshot = lock.withLock {
            (
                connected: isConnected,
                error: lastSyncError,
                reauth: lastSyncRequiresReauthentication,
                syncedAt: lastSuccessfulSyncAt,
                bg: lastBackgroundRefreshSnapshot
            )
        }
        let state: SyncHealthState = if snapshot.reauth {
            .authenticationRequired
        } else if snapshot.error != nil {
            snapshot.connected ? .degraded : .providerError
        } else if snapshot.connected {
            .healthy
        } else {
            .offline
        }
        return AccountSyncHealth(
            sourceID: sourceID,
            state: state,
            lastSuccessfulSyncAt: snapshot.syncedAt,
            lastErrorDescription: snapshot.error,
            indexStatus: .ready(messageCount: 0),
            cacheSizeBytes: 0,
            pendingMutationCount: 0,
            backgroundRefreshSnapshot: snapshot.bg
        )
    }

    // MARK: Calendar & change stream

    public func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        _ = attachmentID
        throw MailBackendError.notSupported(.serverSideIcsRender)
    }

    public func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        _ = messageID
        _ = response
        throw MailBackendError.notSupported(.serverSideCalendarReply)
    }

    public func subscribeToChanges() -> AsyncStream<MailEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { subscribers[id] = continuation }
            refreshLiveSyncLoop()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = lock.withLock { self.subscribers.removeValue(forKey: id) }
                refreshLiveSyncLoop()
            }
        }
    }

    private func refreshLiveSyncLoop() {
        guard liveSyncConfiguration.isEnabled else { return }
        let automatic = liveSyncConfiguration.isAutomaticModeEnabled()
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            guard isConnected, !subscribers.isEmpty, automatic else {
                let existing = liveSyncTask
                liveSyncTask = nil
                return existing
            }
            if liveSyncTask != nil {
                return nil
            }
            let generation = connectionGeneration
            liveSyncTask = Task { [weak self] in
                await self?.runLiveSyncLoop(generation: generation)
            }
            return nil
        }
        taskToCancel?.cancel()
    }

    private func runLiveSyncLoop(generation: UUID) async {
        let config = liveSyncConfiguration
        let baseInterval = max(0.05, config.activePollInterval)
        var currentDelay = baseInterval
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
            } catch {
                break
            }
            guard !Task.isCancelled else { break }
            let stillActive = lock.withLock {
                isConnected && connectionGeneration == generation && !subscribers.isEmpty
            }
            guard stillActive else { break }

            do {
                let primarySourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
                try await refreshMailbox(for: primarySourceID)
                currentDelay = baseInterval
            } catch {
                if error is CancellationError { break }
                let requiresReauth = lock.withLock { lastSyncRequiresReauthentication }
                if requiresReauth { break }
                currentDelay = min(currentDelay * 2, max(baseInterval, config.maxBackoffInterval))
            }
        }
    }

    // MARK: Extension services

    public func extensionService<Service>(_ type: Service.Type) -> Service? {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(BoundedCachedHeaderProviding.self),
             ObjectIdentifier(CachedConversationProviding.self),
             ObjectIdentifier(CachedMessageHeaderProviding.self),
             ObjectIdentifier(CachedMessageBodyProviding.self),
             ObjectIdentifier(CachedListUnsubscribeProviding.self),
             ObjectIdentifier(LocalDraftAttachmentProviding.self),
             ObjectIdentifier(MailboxBackgroundRefreshing.self),
             ObjectIdentifier(ProviderLabelCatalogManaging.self),
             ObjectIdentifier(MessageLabelManaging.self),
             ObjectIdentifier(ServerSearchSyntaxProviding.self),
             ObjectIdentifier(SyncHealthReporting.self):
            return self as? Service
        default:
            return nil
        }
    }

    // MARK: Private sync & helpers

    private func syncFolders(
        scope: MicrosoftGraphMailboxScope,
        expectedGeneration: UUID? = nil
    ) async throws {
        let existingDeltaLink = try await store.folderDeltaLink(
            accountID: account.id,
            mailboxKey: scope.mailboxKey
        )
        var isFullSnapshotReset = (existingDeltaLink == nil)
        let delta: MicrosoftGraphFolderDeltaResult
        do {
            delta = try await client.deltaFolders(scope: scope, deltaLink: existingDeltaLink)
        } catch MicrosoftGraphError.syncTokenExpired {
            try requireGeneration(expectedGeneration)
            try await store.setFolderDeltaLink(nil, accountID: account.id, mailboxKey: scope.mailboxKey)
            isFullSnapshotReset = true
            delta = try await client.deltaFolders(scope: scope, deltaLink: nil)
        }

        let wellKnownIDs = try await resolveWellKnownFolders(scope: scope, refreshing: isFullSnapshotReset)
        try requireGeneration(expectedGeneration)
        let existingFolders = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
        let knownIDs = Set(existingFolders.map(\.id) + delta.upserted.map(\.id))
        let visibleUpserts = delta.upserted
            .filter { $0.isHidden != true }
            .map { $0.toDomainFolder(knownFolderIDs: knownIDs).applyingWellKnownFolderIDs(wellKnownIDs) }

        // A list that stopped at the page limit must not remove the folders it did not reach.
        if isFullSnapshotReset, delta.isComplete {
            try await store.replaceFolders(visibleUpserts, accountID: account.id, mailboxKey: scope.mailboxKey)
        } else {
            if !delta.removedIDs.isEmpty {
                try await store.removeFolders(
                    ids: delta.removedIDs,
                    accountID: account.id,
                    mailboxKey: scope.mailboxKey
                )
            }
            if !visibleUpserts.isEmpty {
                try await store.upsertFolders(visibleUpserts, accountID: account.id, mailboxKey: scope.mailboxKey)
            }
            // An incremental delta omits unchanged folders, so correct roles cached before their IDs were known.
            let corrected = try await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey)
                .compactMap { folder -> Folder? in
                    let updated = folder.applyingWellKnownFolderIDs(wellKnownIDs)
                    return updated == folder ? nil : updated
                }
            try await store.upsertFolders(corrected, accountID: account.id, mailboxKey: scope.mailboxKey)
        }

        if let nextDeltaLink = delta.deltaLink ?? delta.nextLink {
            try await store.setFolderDeltaLink(nextDeltaLink, accountID: account.id, mailboxKey: scope.mailboxKey)
        }
    }

    private func requireGeneration(_ expectedGeneration: UUID?) throws {
        try Task.checkCancellation()
        guard let expectedGeneration else { return }
        guard lock.withLock({ connectionGeneration == expectedGeneration }) else {
            throw CancellationError()
        }
    }

    /// Returns the folder IDs behind Exchange's well-known names, asking Graph only for the unknown ones.
    ///
    /// A failed lookup leaves the display name as fallback until the next sync asks again.
    private func resolveWellKnownFolders(
        scope: MicrosoftGraphMailboxScope,
        refreshing: Bool
    ) async throws -> [String: String] {
        var folderIDs = try await store.wellKnownFolderIDs(accountID: account.id, mailboxKey: scope.mailboxKey)
        let absent = lock.withLock { refreshing ? [] : absentWellKnownFolders[scope.mailboxKey] ?? [] }
        for name in MicrosoftGraphMailFolder.wellKnownNames
            where (refreshing || folderIDs[name] == nil) && !absent.contains(name) {
            do {
                if let folderID = try await lookUpWellKnownFolder(name, scope: scope) {
                    folderIDs[name] = folderID
                }
            } catch let error as MicrosoftGraphError {
                if case .httpError = error { continue }
                break
            }
        }
        return folderIDs
    }

    /// Asks Graph for one well-known folder and remembers the answer.
    private func lookUpWellKnownFolder(_ name: String, scope: MicrosoftGraphMailboxScope) async throws -> String? {
        guard let folderID = try await client.wellKnownFolderID(name, scope: scope) else {
            _ = lock.withLock { absentWellKnownFolders[scope.mailboxKey, default: []].insert(name) }
            return nil
        }
        _ = lock.withLock { absentWellKnownFolders[scope.mailboxKey]?.remove(name) }
        try await store.setWellKnownFolderID(
            folderID,
            name: name,
            accountID: account.id,
            mailboxKey: scope.mailboxKey
        )
        return folderID
    }

    /// Resolves Deleted Items, or throws so a delete can never fall through to permanent removal.
    private func resolveTrashFolderID(scope: MicrosoftGraphMailboxScope) async throws -> String {
        let known = try await store.wellKnownFolderIDs(accountID: account.id, mailboxKey: scope.mailboxKey)
        if let folderID = known["deleteditems"] {
            return folderID
        }
        if let folderID = try await lookUpWellKnownFolder("deleteditems", scope: scope) {
            return folderID
        }
        // A folder that is only named like Trash does not count: deleting mail in it would be permanent.
        throw MailBackendError.backendSpecific(
            message: String(
                localized: "Brev couldn't find the Deleted Items folder in this mailbox, so nothing was deleted.",
                bundle: .module
            )
        )
    }

    private func syncFolderMessagesDelta(folder: Folder, scope: MicrosoftGraphMailboxScope) async throws {
        let existingDeltaLink = try await store.messageDeltaLink(
            accountID: account.id,
            mailboxKey: scope.mailboxKey,
            folderID: folder.id
        )
        // Mail cached before a full sync that Graph has not listed yet. A large folder takes several runs, and
        // only the last one can tell that these messages are gone. It is read before the request, so a draft
        // saved while Graph answers is not taken for one that is gone.
        var unlistedIDs = try await existingDeltaLink == nil
            ? cachedIDs(in: folder, scope: scope)
            : store.unlistedMessageIDs(accountID: account.id, mailboxKey: scope.mailboxKey, folderID: folder.id)
        let delta: MicrosoftGraphMessageDeltaResult
        do {
            delta = try await client.deltaMessages(
                folderID: folder.id,
                scope: scope,
                deltaLink: existingDeltaLink,
                pageSize: Self.defaultPageSize
            )
        } catch MicrosoftGraphError.syncTokenExpired {
            try await store.setMessageDeltaLink(
                nil,
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                folderID: folder.id
            )
            unlistedIDs = try await cachedIDs(in: folder, scope: scope)
            delta = try await client.deltaMessages(
                folderID: folder.id,
                scope: scope,
                deltaLink: nil,
                pageSize: Self.defaultPageSize
            )
        }

        let liveIDs = Set(delta.upserted.map(\.id))
        let isSnapshot = unlistedIDs != nil
        unlistedIDs?.subtract(liveIDs)
        var goneIDs = Set(delta.removedIDs)
        if delta.isComplete, let unlistedIDs { goneIDs.formUnion(unlistedIDs) }
        goneIDs.subtract(liveIDs)
        let previous = try await store.messages(accountID: account.id, mailboxKey: scope.mailboxKey,
                                                ids: liveIDs.union(goneIDs))
        let priorByID = Dictionary(uniqueKeysWithValues: previous.filter { $0.folderID == folder.id }.map { ($0.id, $0) })
        if folder.role == .drafts {
            for id in goneIDs.sorted() {
                await serverDraftIsGone(id, mayBeSent: true, scope: scope) { $0.isUnsynced }
            }
        }
        let removedIDs = goneIDs.intersection(priorByID.keys)
        if !removedIDs.isEmpty {
            let sortedRemovedIDs = removedIDs.sorted()
            try await store.removeMessages(
                ids: sortedRemovedIDs,
                accountID: account.id,
                mailboxKey: scope.mailboxKey
            )
            emit(.messagesRemoved(folderID: folder.id, messageIDs: sortedRemovedIDs))
        }
        if !delta.upserted.isEmpty {
            let headers = try await deltaHeaders(delta.upserted, cached: previous, folder: folder, scope: scope)
            var added: [String] = []
            var updated: [String] = []
            for header in headers {
                let prior = priorByID[header.id]
                if prior == nil {
                    added.append(header.id)
                } else if prior != header {
                    updated.append(header.id)
                }
            }
            try await store.upsertMessages(headers, accountID: account.id, mailboxKey: scope.mailboxKey)
            if !isSnapshot {
                let timestamp = now()
                lock.withLock {
                    for id in added {
                        freshDeliveries[id] = timestamp
                    }
                }
            }
            if !added.isEmpty { emit(.messagesAdded(folderID: folder.id, messageIDs: added)) }
            if !updated.isEmpty { emit(.messagesUpdated(folderID: folder.id, messageIDs: updated)) }
        }
        await findMissingServerDrafts(in: folder, listed: liveIDs, scope: scope)
        if isSnapshot {
            // Before the link: if Brev stops in between, the next run reads this page again and removes nothing.
            // After the final link, Graph would never list these messages again.
            try await store.setUnlistedMessageIDs(delta.isComplete ? nil : unlistedIDs, accountID: account.id,
                                                  mailboxKey: scope.mailboxKey, folderID: folder.id)
        }
        if let newDeltaLink = delta.nextLink ?? delta.deltaLink {
            try await store.setMessageDeltaLink(
                newDeltaLink,
                accountID: account.id,
                mailboxKey: scope.mailboxKey,
                folderID: folder.id
            )
        }
        emit(.folderRefreshed(folderID: folder.id))
    }

    private func cachedIDs(in folder: Folder, scope: MicrosoftGraphMailboxScope) async throws -> Set<String> {
        try await Set(store.boundedMessages(accountID: account.id, mailboxKey: scope.mailboxKey, folderID: folder.id,
                                            since: nil, limit: Int.max).map(\.id))
    }

    /// Merges delta items over the cached headers and fetches partial items that have nothing to merge with.
    private func deltaHeaders(
        _ items: [MicrosoftGraphMessage],
        cached: [MessageHeader],
        folder: Folder,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> [MessageHeader] {
        var known = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var headers: [MessageHeader] = []
        for item in items {
            var complete = item
            if item.isPartial, known[item.id] == nil {
                do {
                    complete = try await client.fetchMessage(id: item.id, scope: scope, includeBody: false)
                } catch MicrosoftGraphError.notFound {
                    continue
                }
            }
            let header = complete.toMessageHeader(fallbackFolderID: folder.id, keeping: known[item.id])
            known[item.id] = header
            headers.append(header)
        }
        return headers
    }

    @discardableResult
    private func syncCategories(
        scope: MicrosoftGraphMailboxScope,
        expectedGeneration: UUID? = nil
    ) async throws -> [MicrosoftGraphOutlookCategory] {
        let categories = try await client.listCategories(scope: scope)
        try requireGeneration(expectedGeneration)
        try await store.replaceCategories(categories, accountID: account.id, mailboxKey: scope.mailboxKey)
        return categories
    }

    private func moveMessagesInternal(
        messageIDs: [String],
        to folder: Folder,
        sourceID: MailSourceID
    ) async throws -> [String: String] {
        guard !messageIDs.isEmpty else { return [:] }
        guard try await localOnlyDraftIDs(in: messageIDs, sourceID: sourceID).isEmpty else {
            throw MailBackendError.backendSpecific(message: String(
                localized: "A draft that is only on this device can't be moved. Open it and save it first.",
                bundle: .module
            ))
        }
        try requireConnected()
        let scope = try await resolveScope(for: sourceID)
        let messageIDs = Self.withoutDuplicates(messageIDs)
        var movedMap: [String: String] = [:]
        var removedByFolder: [String: [String]] = [:]
        // Messages handled before a failure have really moved, so report them even when the batch throws.
        defer {
            for (oldFolderID, ids) in removedByFolder {
                emit(.messagesRemoved(folderID: oldFolderID, messageIDs: ids))
            }
            if !movedMap.isEmpty {
                emit(.messagesAdded(folderID: folder.id, messageIDs: Array(movedMap.values)))
            }
        }
        var completed: Set<String> = []
        do {
            let previousFolderIDs = try await cachedFolderIDs(of: messageIDs, scope: scope)
            try await moveInBatches(messageIDs, to: folder.id, scope: scope) { moved in
                for (id, newID) in moved {
                    completed.insert(id)
                    guard let newID else { continue }
                    movedMap[id] = newID
                    if let previousFolderID = previousFolderIDs[id], !previousFolderID.isEmpty, previousFolderID != folder.id {
                        removedByFolder[previousFolderID, default: []].append(id)
                    }
                }
            }
            forgetCompletedMoves(messageIDs, scope: scope)
            return movedMap
        } catch {
            throw Self.mutationError(error, completed: messageIDs.filter(completed.contains))
        }
    }

    private func cachedFolderIDs(
        of messageIDs: [String],
        scope: MicrosoftGraphMailboxScope
    ) async throws -> [String: Folder.ID] {
        let headers = try await store.messages(
            accountID: account.id, mailboxKey: scope.mailboxKey, ids: Set(messageIDs)
        )
        return Dictionary(headers.map { ($0.id, $0.folderID) }, uniquingKeysWith: { first, _ in first })
    }

    private struct CompletedMoveKey: Hashable {
        let mailboxKey: String
        let messageID: String
    }

    private struct CompletedMove {
        let destinationFolderID: String
        /// The message under its new ID, or `nil` after a permanent delete.
        let header: MessageHeader?
    }

    /// Moves messages and calls `record` with their old and new IDs after each batch. Exchange assigns a new ID on
    /// every move, so when an earlier attempt at the same selection already moved a message, "not found" for the
    /// old ID means it is done. Its new ID is `nil` when that attempt deleted the message permanently.
    private func moveInBatches(
        _ messageIDs: [String],
        to folderID: String,
        scope: MicrosoftGraphMailboxScope,
        record: ([(id: String, newID: String?)]) -> Void
    ) async throws {
        func earlierMove(of id: String) -> CompletedMove? {
            let key = CompletedMoveKey(mailboxKey: scope.mailboxKey, messageID: id)
            guard let earlier = lock.withLock({ completedMoves[key] }),
                  earlier.destinationFolderID == folderID else { return nil }
            return earlier
        }
        try await changeInBatches(
            messageIDs, .move(destinationFolderID: folderID), scope: scope,
            recover: { id, error in
                guard case .notFound = error else { return false }
                return earlierMove(of: id) != nil
            },
            record: { confirmed in
                var moved: [(id: String, newID: String?)] = []
                var newHeaders: [String: MessageHeader] = [:]
                var repeatedIDs: Set<String> = []
                for (id, message) in confirmed {
                    let header: MessageHeader?
                    if let message {
                        let movedHeader = message.toMessageHeader(fallbackFolderID: folderID)
                        lock.withLock {
                            completedMoves[CompletedMoveKey(mailboxKey: scope.mailboxKey, messageID: id)] =
                                CompletedMove(destinationFolderID: folderID, header: movedHeader)
                        }
                        header = movedHeader
                    } else {
                        header = earlierMove(of: id)?.header
                        repeatedIDs.insert(id)
                    }
                    moved.append((id, header?.id))
                    newHeaders[id] = header
                }
                if !repeatedIDs.isEmpty {
                    // The cached row is only left when the earlier attempt failed after Graph had moved the message.
                    let cached = try await cachedFolderIDs(of: Array(repeatedIDs), scope: scope)
                    for id in repeatedIDs where cached[id] == nil {
                        newHeaders[id] = nil
                    }
                }
                await serverDraftsAreGone(Array(newHeaders.keys), scope: scope)
                try await store.moveMessagesLocally(newHeaders, accountID: account.id, mailboxKey: scope.mailboxKey)
                record(moved)
            }
        )
    }

    private func forgetCompletedMoves(_ messageIDs: [String], scope: MicrosoftGraphMailboxScope) {
        lock.withLock {
            for id in messageIDs {
                completedMoves.removeValue(forKey: CompletedMoveKey(mailboxKey: scope.mailboxKey, messageID: id))
            }
        }
    }

    private static func withoutDuplicates(_ messageIDs: [String]) -> [String] {
        var seen: Set<String> = []
        return messageIDs.filter { seen.insert($0).inserted }
    }

    /// Creates the server draft for a new reply from its cached parent, or returns `nil` when the draft is not a
    /// reply or the parent is unavailable. The caller then sends the threading data itself.
    private func createReplyDraft(
        for draft: Draft,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphMessage? {
        let brackets = CharacterSet(charactersIn: "<>").union(.whitespacesAndNewlines)
        guard let replyID = draft.inReplyToMessageID?.trimmingCharacters(in: brackets), !replyID.isEmpty else { return nil }
        var parent = try await store.message(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: replyID)
        if parent == nil, let threadID = draft.threadID, !threadID.isEmpty {
            parent = try await store.conversationMessages(
                accountID: account.id, mailboxKey: scope.mailboxKey, conversationID: threadID
            ).first { $0.rfcMessageID == replyID }
        }
        guard let parent else { return nil }
        do {
            return try await client.createReply(messageID: parent.id, scope: scope)
        } catch MicrosoftGraphError.notFound {
            return nil
        }
    }

    private func buildDraftPayload(
        from draft: Draft,
        stagedUploads: [MicrosoftGraphStagedAttachment]
    ) -> MicrosoftGraphDraftPayload {
        var threading: [MicrosoftGraphExtendedProperty]?
        if let inReplyTo = draft.inReplyToMessageID?.trimmingCharacters(in: .whitespacesAndNewlines), !inReplyTo.isEmpty {
            let formatted = inReplyTo.hasPrefix("<") ? inReplyTo : "<\(inReplyTo)>"
            threading = [.inReplyTo(formatted), .references(formatted)]
        }
        let uploads: [MicrosoftGraphFileAttachmentUpload]? = stagedUploads.isEmpty
            ? nil
            : stagedUploads.map {
                MicrosoftGraphFileAttachmentUpload(
                    name: $0.filename,
                    contentType: $0.mimeType,
                    data: $0.data,
                    isInline: $0.isInline,
                    contentId: $0.contentID
                )
            }
        return MicrosoftGraphDraftPayload(
            subject: draft.subject,
            body: MicrosoftGraphItemBody(contentType: "html", content: draft.htmlBody),
            toRecipients: draft.to.map(MicrosoftGraphRecipient.init(correspondent:)),
            ccRecipients: draft.cc.map(MicrosoftGraphRecipient.init(correspondent:)),
            bccRecipients: draft.bcc.map(MicrosoftGraphRecipient.init(correspondent:)),
            singleValueExtendedProperties: threading,
            attachments: uploads
        )
    }

    // MARK: Where a draft is saved

    /// What Brev knows about a draft that a composer wants to save or send.
    private struct DraftState {
        /// The copy stored on this device.
        var record: MicrosoftGraphStagedDraft?
        /// The server draft that belongs to it, unless that one is known to be gone.
        var remoteID: String?
        /// A server draft that is gone and may have been sent without the user knowing it.
        var lostRemoteID: String?

        var isListedLocally: Bool { record != nil && record?.draft.remoteID == nil }
    }

    private func draftState(of draft: Draft, scope: MicrosoftGraphMailboxScope) async throws -> DraftState {
        let ownID = serverDraftID(draft.remoteID, of: draft.id)
        // Without a server ID a failed read must stop the save, which would create a second server draft.
        let record: MicrosoftGraphStagedDraft? = if ownID == nil {
            try await stagedRecord(draft.id, scope: scope)
        } else {
            try? await stagedRecord(draft.id, scope: scope)
        }
        let separatedIDs = separatedServerIDs(of: draft.id)
        let lostID = lock.withLock {
            draft.remoteID.flatMap { goneServerDrafts[$0] == true && !separatedIDs.contains($0) ? $0 : nil }
        }
        return DraftState(
            record: record,
            // A window may still carry the ID of a server draft that this draft no longer belongs to.
            remoteID: record == nil ? ownID : serverDraftID(record?.draft.remoteID, of: draft.id),
            lostRemoteID: record?.lostRemoteID ?? lostID
        )
    }

    /// `id`, or `nil` when there is none or Brev knows that the server no longer has it.
    private func liveServerDraftID(_ id: String?) -> String? {
        guard let id, !id.isEmpty, lock.withLock({ goneServerDrafts[id] }) == nil else { return nil }
        return id
    }

    /// Stops using a server draft after it was moved, deleted or sent, which uses up its ID. The stored copy stays
    /// as a draft on this device when `isNeeded` accepts it, and is removed otherwise.
    private func serverDraftIsGone(
        _ id: String,
        mayBeSent: Bool = false,
        scope: MicrosoftGraphMailboxScope,
        keeping isNeeded: @Sendable (MicrosoftGraphStagedDraft) -> Bool
    ) async {
        let isLost = lock.withLock {
            unreportedServerDraftIDs.remove(id)
            // A later sync also reports a draft that Brev itself removed.
            let isLost = mayBeSent && goneServerDrafts[id] != false
            goneServerDrafts[id] = isLost
            return isLost
        }
        // If this fails, `goneServerDrafts` still keeps the ID from being used.
        guard let change = try? await store.changeStagedDraft(
            idOrRemoteID: id, accountID: account.id, mailboxKey: scope.mailboxKey, { stored in
                guard stored.draft.remoteID == id else { return stored }
                return isNeeded(stored) ? stored.withoutServerCopy(lost: isLost ? id : nil) : nil
            }
        ), let before = change.before, before.draft.remoteID == id else { return }
        if change.after == nil {
            try? await removeStoredFiles(draftIDs: [before.draft.id, id], scope: scope)
        } else {
            await refreshDraftsList(scope: scope)
        }
    }

    /// Does the same for messages that Brev itself moved or deleted. Only drafts need a change in the store, and
    /// text that the server lacks stays on this device.
    private func serverDraftsAreGone(_ ids: [String], scope: MicrosoftGraphMailboxScope) async {
        lock.withLock {
            for id in ids {
                unreportedServerDraftIDs.remove(id)
                goneServerDrafts[id] = false
            }
        }
        let stagedIDs = try? await store.stagedDraftIDs(accountID: account.id, mailboxKey: scope.mailboxKey)
        for id in ids where stagedIDs?.contains(id) ?? true {
            await serverDraftIsGone(id, scope: scope) { $0.isUnsynced }
        }
    }

    /// Keeps the text of a draft that the server no longer has, and takes the server draft off the list.
    private func missingServerDraft(_ id: String, isReported: Bool, scope: MicrosoftGraphMailboxScope) async {
        await serverDraftIsGone(id, mayBeSent: !isReported, scope: scope) { _ in true }
        try? await store.removeMessages(ids: [id], accountID: account.id, mailboxKey: scope.mailboxKey)
        await emitDraftRemoved(id, scope: scope)
    }

    /// Sends stop and saves create a new server draft when the old one is gone.
    private func replaceMissingServerDraft(
        _ id: String,
        of draft: Draft,
        isForSending: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Draft {
        await missingServerDraft(id, isReported: isForSending, scope: scope)
        if isForSending { throw Self.missingServerDraftError }
        return try await upload(draft, isForSending: false, scope: scope)
    }

    /// Looks for newer text whose server draft is missing from a list the server just sent. When the server draft
    /// is gone, the text becomes a draft on this device, so Drafts lists it. Normally there is nothing to look for.
    private func findMissingServerDrafts(
        in folder: Folder,
        listed: Set<String>,
        scope: MicrosoftGraphMailboxScope
    ) async {
        guard folder.role == .drafts,
              let records = try? await store.unsyncedServerDrafts(accountID: account.id, mailboxKey: scope.mailboxKey)
        else { return }
        for case let id? in records.map(\.draft.remoteID) where !listed.contains(id) {
            do {
                _ = try await client.fetchMessage(id: id, scope: scope, includeBody: false)
            } catch MicrosoftGraphError.notFound {
                await missingServerDraft(id, isReported: false, scope: scope)
            } catch {
                // The text still belongs to the server draft as far as Brev knows. The next list asks again.
                return
            }
        }
    }

    // MARK: Server drafts changed in another app

    /// A draft that goes on by itself because another app changed its server draft.
    private struct SeparatedDraft {
        /// Server drafts it must leave alone, also when its window still carries their IDs.
        var serverIDs: Set<String> = []
        /// Whether the user has not been told yet.
        var isUntold = false
        /// Whether the next send stops once, so the user can look at the other version first.
        var asksBeforeSending = false
    }

    /// A server draft compared with what Brev last wrote or read.
    private enum ServerCopy: Equatable {
        /// It is the version Brev knows.
        case current(text: String)
        /// It has another version, but all its text and files came from Brev. Brev may have missed the answer to
        /// its own change, or something like a flag was set.
        case changedByBrev(text: String, version: String, lost: Loss)
        case changedElsewhere

        /// What another app removed without changing a word of the text.
        enum Loss {
            case nothing, file, pictureInText
        }

        var text: String? {
            switch self {
            case .current(let text), .changedByBrev(let text, _, _): text
            case .changedElsewhere: nil
            }
        }
    }

    /// Every change gives a message a new version, so the text and the files decide whether another app changed
    /// it. Returns `nil` when Brev never knew what the server draft held, which leaves nothing to compare.
    /// `timeout` is for the version alone, because the rest takes as long as the draft is large.
    private func serverCopy(
        _ id: String,
        since known: MicrosoftGraphStagedDraft?,
        timeout: Duration? = nil,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> ServerCopy? {
        guard let known, let knownTexts = known.knownServerTexts, let knownText = knownTexts.first else { return nil }
        let version = try await Self.withTimeout(timeout) { [client] in
            try await client.fetchMessage(id: id, scope: scope, includeBody: false).changeKey
        }
        guard let version else { return nil }
        if version == known.changeKey { return .current(text: knownText) }
        let message = try await client.fetchMessage(id: id, scope: scope, includeBody: true)
        let text = MicrosoftGraphDraftText.digest(of: message)
        guard knownTexts.contains(text) else { return .changedElsewhere }
        let files = try await client.listAttachments(messageID: id, scope: scope)
        guard try await areFromBrev(files, of: known, remoteID: id, scope: scope) else { return .changedElsewhere }
        let fileIDs = lock.withLock {
            known.draft.attachmentIDs.map { stagedAttachmentsByID[$0]?.remoteAttachmentID ?? $0 }
        }
        let lost: ServerCopy.Loss = if !showsPictures(of: known.draft, in: message) {
            .pictureInText
        } else {
            Set(fileIDs) == Set(files.map(\.id)) ? .nothing : .file
        }
        return .changedByBrev(text: text, version: message.changeKey ?? version, lost: lost)
    }

    /// Whether the text of a server draft still shows every inline picture that Brev's copy shows.
    private func showsPictures(of draft: Draft, in message: MicrosoftGraphMessage) -> Bool {
        let pictures = lock.withLock { draft.attachmentIDs.compactMap { stagedAttachmentsByID[$0] } }.filter(\.isInline)
        guard !pictures.isEmpty else { return true }
        func shownIDs(in html: String) -> Set<String> {
            Set(MicrosoftGraphComposerHTML(html, files: pictures).files.filter(\.isInline).map(\.id))
        }
        return shownIDs(in: draft.htmlBody).isSubset(of: shownIDs(in: message.body.map(MicrosoftGraphDraftText.html) ?? ""))
    }

    /// Whether every file on a server draft was uploaded by Brev, or known when Brev last read the draft. Images
    /// that Graph copied into a new reply count too, until Brev has removed them.
    private func areFromBrev(
        _ files: [MicrosoftGraphAttachment],
        of known: MicrosoftGraphStagedDraft,
        remoteID id: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> Bool {
        guard !files.isEmpty else { return true }
        // Only stored files count, so the answer is the same after a restart.
        let storedIDs = try await loadStoredFiles(draftIDs: [known.draft.id, id], scope: scope)
        let ownFiles = lock.withLock { storedIDs.compactMap { stagedAttachmentsByID[$0] } }
        return files.allSatisfy { file in
            // An upload whose answer was lost has an ID that Brev never got.
            known.draft.attachmentIDs.contains(file.id) || (known.hasCopiedImages && file.isInline == true)
                || ownFiles.contains { $0.remoteAttachmentID == file.id || $0.data == file.decodedBytes }
        }
    }

    /// The version of a server draft that Brev has cached, for a window whose draft was never stored here.
    private func cachedServerDraft(_ id: String, scope: MicrosoftGraphMailboxScope) async -> MicrosoftGraphStagedDraft? {
        guard let header = try? await store.message(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: id),
              let body = try? await store.cachedBody(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: id)
        else { return nil }
        let html = body.html ?? MicrosoftGraphDraftText.html(fromPlainText: body.plainText ?? "")
        return MicrosoftGraphStagedDraft(
            draft: Draft(server: header, html: html, attachmentIDs: body.attachments.map(\.id))
        )
    }

    /// Keeps the stored text as a draft on this device, apart from the server draft that another app changed.
    private func separate(
        _ draftID: String,
        from remoteID: String,
        asksBeforeSending: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws {
        try await store.changeStagedDraft(
            idOrRemoteID: draftID, accountID: account.id, mailboxKey: scope.mailboxKey
        ) { stored in
            stored.draft.remoteID == remoteID ? stored.withoutServerCopy() : stored
        }
        leaveServerDraft(remoteID, by: draftID, asksBeforeSending: asksBeforeSending)
        await refreshDraftsList(scope: scope)
    }

    private func leaveServerDraft(
        _ remoteID: String,
        by draftID: String,
        isUntold: Bool = false,
        asksBeforeSending: Bool = false
    ) {
        lock.withLock {
            separatedDrafts[draftID, default: SeparatedDraft()].serverIDs.insert(remoteID)
            separatedDrafts[draftID]?.isUntold = isUntold
            separatedDrafts[draftID]?.asksBeforeSending = asksBeforeSending
        }
    }

    private func separatedServerIDs(of draftID: String) -> Set<String> {
        lock.withLock { separatedDrafts[draftID]?.serverIDs ?? [] }
    }

    /// `id`, unless the server no longer has it or `draftID` must leave it alone.
    private func serverDraftID(_ id: String?, of draftID: String) -> String? {
        liveServerDraftID(id).flatMap { separatedServerIDs(of: draftID).contains($0) ? nil : $0 }
    }

    /// Whether the user must be told now that another app changed this draft. Answers `true` once.
    private func takeUntoldSeparation(of draftID: String) -> Bool {
        lock.withLock {
            defer { separatedDrafts[draftID]?.isUntold = false }
            return separatedDrafts[draftID]?.isUntold == true
        }
    }

    /// Why a send must stop so the user can look at the other version first. Answers once, and not at all when the
    /// user has deleted that version in Brev.
    private func takeSendQuestion(
        of draftID: String,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MailBackendError? {
        let otherIDs = lock.withLock {
            guard let separated = separatedDrafts[draftID], separated.asksBeforeSending else { return Set<String>() }
            return separated.serverIDs.filter { goneServerDrafts[$0] != false }
        }
        var question: MailBackendError?
        for id in otherIDs.sorted() {
            do {
                _ = try await client.fetchMessage(id: id, scope: scope, includeBody: false)
                question = Self.changedElsewhereError
                break
            } catch MicrosoftGraphError.notFound {
                await serverDraftIsGone(id, mayBeSent: true, scope: scope) { $0.isUnsynced }
                try? await store.removeMessages(ids: [id], accountID: account.id, mailboxKey: scope.mailboxKey)
                await emitDraftRemoved(id, scope: scope)
                question = Self.missingServerDraftError
            }
        }
        lock.withLock {
            separatedDrafts[draftID]?.isUntold = false
            separatedDrafts[draftID]?.asksBeforeSending = false
        }
        return question
    }

    private static var changedElsewhereError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This draft was changed in another app, so the message was not sent. The other version is still in Drafts. Send the message again if you still want to send the text you see here.",
            bundle: .module
        ))
    }

    private static var keptServerDraftError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This draft was changed in another app, so that version was not deleted. Discard again to remove only the text you see here.",
            bundle: .module
        ))
    }

    private static func withTimeout<Value: Sendable>(
        _ timeout: Duration?,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        guard let timeout else { return try await operation() }
        return try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MicrosoftGraphError.networkFailure
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    private static var missingServerDraftError: MailBackendError {
        .backendSpecific(message: String(
            localized: "A saved copy of this draft is no longer on the server, so the message was not sent. That copy may have been sent or deleted elsewhere. Check Sent, then send the message again if you still want to.",
            bundle: .module
        ))
    }

    /// Graph refuses a file of this size in the request that adds an attachment.
    private static let maximumUploadBytes = 3 * 1024 * 1024

    private static var draftTooLargeError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This draft is too large to edit in Brev. Open it in the app where you last changed it.",
            bundle: .module
        ))
    }

    private static var missingFileError: MailBackendError {
        .backendSpecific(message: String(
            localized: "An image or attachment in this message is no longer on this device. Remove it, add it again and try once more.",
            bundle: .module
        ))
    }

    /// Stores the ID of a server draft that was just created, and lists it with the user's text, so it can be
    /// found even when the rest of the save fails. The stored copy keeps text that another window has added.
    /// `text` is the digest of what the server draft holds, or `nil` when Graph did not tell.
    private func recordServerDraft(
        _ message: MicrosoftGraphMessage,
        text: String?,
        for record: MicrosoftGraphStagedDraft,
        wasListedLocally: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws {
        _ = lock.withLock { unreportedServerDraftIDs.insert(message.id) }
        let withServerDraft: @Sendable (MicrosoftGraphStagedDraft) -> MicrosoftGraphStagedDraft = { stored in
            var stored = stored
            stored.draft.remoteID = message.id
            stored.changeKey = text == nil ? nil : message.changeKey
            stored.serverTexts = text.map { [$0] }
            stored.hasCopiedImages = record.hasCopiedImages
            return stored
        }
        let stored = try await store.changeStagedDraft(
            idOrRemoteID: record.draft.id, accountID: account.id, mailboxKey: scope.mailboxKey, withServerDraft
        ).after
        if stored == nil {
            try await store.upsertStagedDraft(
                withServerDraft(record), accountID: account.id, mailboxKey: scope.mailboxKey
            )
        }
        var folderID = message.parentFolderId
        if folderID == nil { folderID = await draftsFolder(scope: scope)?.id }
        if let folderID {
            let header = draftHeader(
                record.draft, id: message.id, threadID: message.conversationId ?? message.id, folderID: folderID,
                date: now(), scope: scope
            )
            try? await store.upsertMessages([header], accountID: account.id, mailboxKey: scope.mailboxKey)
        }
        if wasListedLocally { await emitDraftRemoved(record.draft.id, scope: scope) }
    }

    /// Remembers which texts a server draft may have, and its version once Brev knows it.
    private func recordServerTexts(
        _ texts: [String],
        version: String?,
        of draft: Draft,
        scope: MicrosoftGraphMailboxScope
    ) async {
        _ = try? await store.changeStagedDraft(
            idOrRemoteID: draft.id, accountID: account.id, mailboxKey: scope.mailboxKey
        ) { stored in
            guard stored.draft.remoteID == draft.remoteID else { return stored }
            var stored = stored
            stored.serverTexts = texts
            if let version {
                stored.changeKey = version
                // The server has the text now, but may still lack a file until `recordSave`.
                stored.isUnsynced = true
            }
            return stored
        }
    }

    /// Remembers that the server has the whole draft, and in which version. Newer text stored since then stays
    /// unsynced. If this fails, the next save repeats what the server already has. Returns whether the server has
    /// everything that is stored here.
    private func recordSave(
        of draft: Draft, version: String?, text: String, scope: MicrosoftGraphMailboxScope
    ) async -> Bool {
        let stored = try? await store.changeStagedDraft(
            idOrRemoteID: draft.id, accountID: account.id, mailboxKey: scope.mailboxKey
        ) { stored in
            guard stored.draft.remoteID == draft.remoteID, stored.draft.hasSameContent(as: draft) else { return stored }
            var stored = stored
            stored.changeKey = version ?? stored.changeKey
            stored.serverTexts = [text]
            stored.hasCopiedImages = false
            stored.isUnsynced = false
            return stored
        }.after
        return stored?.isUnsynced == false
    }

    // MARK: Drafts that exist only on this device

    private func stagedRecord(_ id: String, scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphStagedDraft? {
        try await store.stagedDraftRecord(idOrRemoteID: id, accountID: account.id, mailboxKey: scope.mailboxKey)
    }

    private func draftsFolder(scope: MicrosoftGraphMailboxScope) async -> Folder? {
        try? await store.folders(accountID: account.id, mailboxKey: scope.mailboxKey).first { $0.role == .drafts }
    }

    private func refreshDraftsList(scope: MicrosoftGraphMailboxScope) async {
        if let drafts = await draftsFolder(scope: scope) { emit(.folderRefreshed(folderID: drafts.id)) }
    }

    private func emitDraftRemoved(_ id: String, scope: MicrosoftGraphMailboxScope) async {
        guard let drafts = await draftsFolder(scope: scope) else { return }
        emit(.messagesRemoved(folderID: drafts.id, messageIDs: [id]))
    }

    /// Rows for drafts without a server copy. They are never written to the message cache, where a full sync of
    /// Drafts would remove them.
    private func localDraftHeaders(in folder: Folder, scope: MicrosoftGraphMailboxScope) async -> [MessageHeader] {
        guard folder.role == .drafts,
              let records = try? await store.localOnlyDrafts(accountID: account.id, mailboxKey: scope.mailboxKey)
        else { return [] }
        return records.map { record in
            var header = draftHeader(
                record.draft, id: record.draft.id, threadID: record.draft.id, folderID: folder.id,
                date: record.savedAt ?? now(), scope: scope
            )
            header.isOnlyOnThisDevice = true
            return header
        }
    }

    private func draftHeader(
        _ draft: Draft,
        id: String,
        threadID: String,
        folderID: String,
        date: Date,
        scope: MicrosoftGraphMailboxScope
    ) -> MessageHeader {
        let sender = switch scope {
        case .me: Correspondent(name: account.displayName, email: account.emailAddress)
        case .shared(let email): Correspondent(email: email)
        }
        return MessageHeader(
            id: id,
            threadID: threadID,
            folderID: folderID,
            from: sender,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            snippet: String(HTMLTextStripper.plainText(from: draft.htmlBody)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)),
            date: date,
            isRead: true,
            hasAttachments: !draft.attachmentIDs.isEmpty
        )
    }

    private func localDraftBody(for messageID: String, scope: MicrosoftGraphMailboxScope) async -> MessageBody? {
        guard let draft = try? await stagedRecord(messageID, scope: scope)?.draft,
              draft.id == messageID, draft.remoteID == nil else { return nil }
        return MessageBody(
            messageID: messageID, html: draft.htmlBody, plainText: HTMLTextStripper.plainText(from: draft.htmlBody)
        )
    }

    /// The members of `messageIDs` that are drafts without a server copy.
    private func localOnlyDraftIDs(in messageIDs: [String], sourceID: MailSourceID) async throws -> Set<String> {
        let scope = try await resolveScope(for: sourceID)
        let drafts = try await store.localOnlyDrafts(accountID: account.id, mailboxKey: scope.mailboxKey)
        return Set(drafts.map(\.draft.id)).intersection(messageIDs)
    }

    /// Deletes drafts that have no server copy. The returned closure puts their text and attachments back.
    private func removeLocalOnlyDrafts(
        _ ids: Set<String>,
        sourceID: MailSourceID
    ) async throws -> @Sendable () async throws -> Void {
        let scope = try await resolveScope(for: sourceID)
        let attachments = try await store.stagedAttachments(
            forDraftIDs: ids, accountID: account.id, mailboxKey: scope.mailboxKey
        )
        var removed: [MicrosoftGraphStagedDraft] = []
        for id in ids {
            guard let record = try await stagedRecord(id, scope: scope) else { continue }
            try await discard(draftID: id, confirmedRemoteID: nil, forgetsFiles: false, scope: scope)
            // A save that finished in the meantime gave it a server copy, which is gone now.
            removed.append(record.withoutServerCopy())
        }
        let drafts = removed
        return { [weak self] in
            guard let self else { return }
            for record in drafts {
                // A window that is still open may have saved newer text under the same ID.
                guard try await stagedRecord(record.draft.id, scope: scope) == nil else { continue }
                for attachment in attachments where attachment.draftID == record.draft.id {
                    try await store.upsertStagedAttachment(attachment, accountID: account.id, mailboxKey: scope.mailboxKey)
                }
                try await store.upsertStagedDraft(record, accountID: account.id, mailboxKey: scope.mailboxKey)
            }
            await refreshDraftsList(scope: scope)
        }
    }

    private func resolveCanonicalLocalDraftID(
        for draftID: String,
        scope: MicrosoftGraphMailboxScope
    ) async -> String {
        await (try? stagedRecord(draftID, scope: scope))?.draft.id ?? draftID
    }

    /// The files that belong to `draftIDs` and are attached to `draft`, by ID, and the IDs of stored ones that
    /// `draft` no longer has. With `storesThem`, an attached one that is missing in the store is stored again.
    private func stagedFiles(
        of draft: Draft,
        draftIDs: Set<String>,
        storesThem: Bool,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> (attached: [String: MicrosoftGraphStagedAttachment], removedIDs: Set<String>) {
        let storedIDs = try await loadStoredFiles(draftIDs: draftIDs, scope: scope)
        let wantedIDs = Set(draft.attachmentIDs)
        let known = lock.withLock {
            stagedAttachmentsByID.filter { wantedIDs.contains($0.key) && draftIDs.contains($0.value.draftID) }
        }
        for file in known.values where storesThem && !storedIDs.contains(file.id) {
            try await store.upsertStagedAttachment(file, accountID: account.id, mailboxKey: scope.mailboxKey)
        }
        return (known, storedIDs.subtracting(wantedIDs))
    }

    /// Removes the stored files of a draft that is no longer kept here. They stay in memory for a window that
    /// still has it open.
    private func removeStoredFiles(draftIDs: Set<String>, scope: MicrosoftGraphMailboxScope) async throws {
        _ = try await loadStoredFiles(draftIDs: draftIDs, scope: scope)
        try await store.removeStagedAttachments(
            forDraftIDs: draftIDs, accountID: account.id, mailboxKey: scope.mailboxKey
        )
    }

    /// Reads the stored files of a draft into memory and returns their IDs.
    private func loadStoredFiles(draftIDs: Set<String>, scope: MicrosoftGraphMailboxScope) async throws -> Set<String> {
        let stored = try await store.stagedAttachments(
            forDraftIDs: draftIDs, accountID: account.id, mailboxKey: scope.mailboxKey
        )
        lock.withLock {
            for file in stored where stagedAttachmentsByID[file.id] == nil {
                stagedAttachmentsByID[file.id] = file
            }
        }
        return Set(stored.map(\.id))
    }

    private func activeSourceID() -> MailSourceID {
        let mailboxID = lock.withLock { activeMailboxID }
        return MailSourceID(accountID: account.id, mailboxID: mailboxID)
    }

    private func activeScope() -> MicrosoftGraphMailboxScope {
        let (mailboxID, shared) = lock.withLock { (activeMailboxID, cachedSharedMailboxes) }
        if mailboxID == account.id {
            return .me
        }
        if let record = shared.first(where: { Self.sharedMailboxID(forEmail: $0.email) == mailboxID }) {
            return .shared(email: record.email)
        }
        return .me
    }

    /// Every mailbox of the account with the active one first, for lookups that do not say which mailbox they mean.
    private func knownScopes() async -> [MicrosoftGraphMailboxScope] {
        let active = activeScope()
        var shared = lock.withLock { cachedSharedMailboxes }
        if shared.isEmpty { shared = await (try? store.sharedMailboxes(accountID: account.id)) ?? [] }
        let scopes: [MicrosoftGraphMailboxScope] = [.me] + shared.map { .shared(email: $0.email) }
        return [active] + scopes.filter { $0.mailboxKey != active.mailboxKey }
    }

    private func resolveScope(for sourceID: MailSourceID) async throws -> MicrosoftGraphMailboxScope {
        guard sourceID.accountID == account.id else {
            throw MailBackendError.notFound(id: sourceID.accountID)
        }
        if sourceID.mailboxID == account.id {
            return .me
        }
        if let cached = lock.withLock({
            cachedSharedMailboxes.first(where: { Self.sharedMailboxID(forEmail: $0.email) == sourceID.mailboxID })
        }) {
            return .shared(email: cached.email)
        }
        let persisted = try await store.sharedMailboxes(accountID: account.id)
        lock.withLock { cachedSharedMailboxes = persisted }
        if let record = persisted.first(where: { Self.sharedMailboxID(forEmail: $0.email) == sourceID.mailboxID }) {
            return .shared(email: record.email)
        }
        throw MailBackendError.notFound(id: sourceID.mailboxID)
    }

    private func requireConnected() throws {
        guard lock.withLock({ isConnected }) else {
            throw MailBackendError.notConnected
        }
    }

    private var mutationRevisions = CachedFolderMutationRevisions()

    /// Observes off-page updates without starting a live subscription.
    public func cachedMutationRevision(in folder: Folder) async -> UInt64? {
        lock.withLock { mutationRevisions.revision(for: folder.id) }
    }

    private func emit(_ event: MailEvent) {
        let continuations = lock.withLock {
            mutationRevisions.record(event)
            return Array(subscribers.values)
        }
        for continuation in continuations {
            continuation.yield(event)
        }
    }

    /// Reads the cached headers in one go, by ID. When a damaged row makes that fail, the others are read one by one.
    private func cachedHeaders(
        _ messageIDs: [String],
        scope: MicrosoftGraphMailboxScope
    ) async -> [String: MessageHeader] {
        guard !messageIDs.isEmpty else { return [:] }
        if let headers = try? await store.messages(
            accountID: account.id, mailboxKey: scope.mailboxKey, ids: Set(messageIDs)
        ) {
            return Dictionary(headers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        var found: [String: MessageHeader] = [:]
        for id in messageIDs {
            guard !Task.isCancelled else { break }
            found[id] = try? await store.message(accountID: account.id, mailboxKey: scope.mailboxKey, messageID: id)
        }
        return found
    }

    private func emitUpdatesByFolder(messageIDs: [String], scope: MicrosoftGraphMailboxScope) async {
        let cached = await cachedHeaders(messageIDs, scope: scope)
        var byFolder: [String: [String]] = [:]
        for id in messageIDs {
            if let folderID = cached[id]?.folderID { byFolder[folderID, default: []].append(id) }
        }
        for (folderID, ids) in byFolder {
            emit(.messagesUpdated(folderID: folderID, messageIDs: ids))
        }
    }

    private static func requiresReauthentication(_ error: any Error) -> Bool {
        if case MailBackendError.authenticationRequired = error { return true }
        let graphError = error as? MicrosoftGraphError
        return graphError == .reauthenticationRequired || graphError == .missingAccessToken
    }

    private func recordFailure(_ error: any Error) {
        let reauth = Self.requiresReauthentication(error)
        lock.withLock {
            lastSyncError = error.localizedDescription
            lastSyncRequiresReauthentication = reauth
        }
    }

    /// What to ask Graph for `query`, or `nil` when the query has nothing that Graph can look for.
    static func serverQuery(for query: SearchQuery) -> MicrosoftGraphMessageQuery? {
        let kql = buildGraphKQL(from: query)
        guard kql.isEmpty else { return .search(kql) }
        var conditions: [String] = []
        if let isUnread = query.isUnread { conditions.append("isRead eq \(isUnread ? "false" : "true")") }
        if let isFlagged = query.isFlagged {
            conditions.append("flag/flagStatus \(isFlagged ? "eq" : "ne") 'flagged'")
        }
        guard !conditions.isEmpty || query.execution == .serverOnly else { return nil }
        return .filter(conditions)
    }

    /// Translates a `SearchQuery` into a Microsoft Graph KQL `$search` string.
    public static func buildGraphKQL(from query: SearchQuery) -> String {
        var terms: [String] = []
        let freeText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !freeText.isEmpty {
            terms.append(freeText)
        }
        if let from = query.from?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
            terms.append("from:\(quoteIfNeeded(from))")
        }
        if let to = query.to?.trimmingCharacters(in: .whitespacesAndNewlines), !to.isEmpty {
            terms.append("to:\(quoteIfNeeded(to))")
        }
        if let subject = query.subject?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty {
            terms.append("subject:\(quoteIfNeeded(subject))")
        }
        if let hasAttachments = query.hasAttachments {
            terms.append("hasAttachments:\(hasAttachments ? "true" : "false")")
        }
        if let dateRange = query.dateRange {
            let start = MicrosoftGraphDateParser.format(dateRange.lowerBound)
            let end = MicrosoftGraphDateParser.format(dateRange.upperBound)
            terms.append("received>=\(start) AND received<=\(end)")
        }
        return terms.joined(separator: " ")
    }

    private static func quoteIfNeeded(_ value: String) -> String {
        if value.contains(where: \.isWhitespace) {
            return "\"\(value.replacingOccurrences(of: "\"", with: ""))\""
        }
        return value
    }

    /// Maps internal Graph and SQLite errors onto provider-neutral `MailBackendError` values.
    public static func mapError(_ error: any Error) -> Error {
        if error is MailBackendError || error is DraftValidationError || error is CancellationError
            || error is PartialMutationError {
            return error
        }
        if let graphError = error as? MicrosoftGraphError {
            switch graphError {
            case .missingAccessToken, .reauthenticationRequired:
                return MailBackendError.authenticationRequired
            case .forbidden(_, let message):
                return MailBackendError.permissionDenied(
                    message: message ?? graphError.localizedDescription
                )
            case .notFound(let id):
                return MailBackendError.notFound(id: id)
            case .rateLimited(let retryAfter):
                return MailBackendError.rateLimited(retryAfter: retryAfter)
            case .networkFailure:
                return MailBackendError.network(underlying: graphError.localizedDescription)
            case .invalidURL, .insecureRedirect, .untrustedRedirect, .tooManyRedirects,
                 .serverError, .httpError, .invalidResponse, .deliveryOutcomeUnknown, .invalidMailboxAddress,
                 .syncTokenExpired, .storeFailure:
                return MailBackendError.backendSpecific(message: graphError.localizedDescription)
            }
        }
        return MailBackendError.backendSpecific(message: error.localizedDescription)
    }
}
