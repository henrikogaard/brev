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

/// Native RFC 8620 / RFC 8621 JMAP mail backend behind Brev's provider-neutral `MailBackend` contract.
///
/// Uses single-round-trip batched JMAP calls (`#resultRef`), persistent SQLite caching
/// (`SQLiteJMAPAccountStore`), state-token delta sync (`Mailbox/changes`, `Email/changes`),
/// RFC 8621 server-side delayed submission (`sendAt`), and RFC 8620 §7.3 `EventSource` SSE live
/// updates.
public final class JMAPBackend: MailBackend,
    MailboxBackgroundRefreshing,
    CachedMessageHeaderProviding,
    BoundedCachedHeaderProviding,
    CachedMessageBodyProviding,
    CachedListUnsubscribeProviding,
    CachedConversationProviding,
    LocalDraftAttachmentProviding,
    StagedDraftAdopting,
    SyncHealthReporting,
    ScheduledSendManaging,
    @unchecked Sendable {
    private static let pageSize = 50
    /// The newest matches a search on the server returns. A common word can match a whole mailbox.
    private static let maxSearchResults = 1000
    private static let maxEventSourceBackoffSeconds: TimeInterval = 60

    /// Account metadata bound to this backend instance.
    public let account: BrevAccount

    private let sessionURL: URL
    private let tokenProvider: any JMAPAccessTokenProvider
    private let transport: any JMAPHTTPTransport
    private let store: (any JMAPAccountStore)?
    private let sessionClient: JMAPSessionClient
    private let client: JMAPClient
    private let now: @Sendable () -> Date
    private let eventSourceRetryDelay: @Sendable (Int) -> UInt64

    private let deltaSyncQueue = JMAPSerialQueue()
    private let lock = NSLock()
    private var isConnected = false
    private var connectionGeneration = UUID()
    private var initialConnectTask: Task<Void, Never>?
    private var hasHydratedStore = false
    private var session: JMAPSession?
    private var primaryAccountID: String?
    private var mailboxState: String?
    private var emailState: String?
    private var cachedCapabilities: [String: JMAPJSONValue] = [:]
    private var mailboxesByID: [String: JMAPMailbox] = [:]
    private var identities: [JMAPIdentity] = []
    private var headersByFolderID: [String: [MessageHeader]] = [:]
    private var emailsByID: [String: JMAPEmail] = [:]
    // Opened mail is read again from the store, or from the server without one, once it no longer fits here.
    private var bodiesByID: JMAPByteLimitedCache<MessageBody>
    private var rawSourceDataByID: JMAPByteLimitedCache<Data>
    private var freshDeliveryTimestamps: [String: Date] = [:]
    private var currentStaging = JMAPDraftStaging()
    private var subscribers: [UUID: AsyncStream<MailEvent>.Continuation] = [:]
    private var eventSourceTask: Task<Void, Never>?
    /// Belongs to `eventSourceTask`, so a task that ends late does not clear the one that replaced it.
    private var eventSourceID = UUID()
    private var lastSuccessfulSyncAt: Date?
    private var lastSyncError: String?
    private var lastSyncRequiresReauth = false

    /// Creates a native JMAP backend for `account` using strict HTTPS `sessionURL`.
    ///
    /// - Parameters:
    ///   - account: Provider-neutral `BrevAccount` identity (`jmap:<email>`).
    ///   - sessionURL: Validated HTTPS discovery URL (`/.well-known/jmap` or explicit session URL).
    ///   - tokenProvider: Supplies the Bearer / API token from Keychain (`TokenStore`).
    ///   - transport: Injectable HTTP + EventSource transport (defaults to `URLSessionJMAPHTTPTransport.shared`).
    ///   - store: Optional persistent cache store (`SQLiteJMAPAccountStore` in production; `nil` keeps pure in-memory cache).
    ///   - now: Clock used for sync timestamps and fresh-delivery watermarks.
    ///   - eventSourceRetryDelay: Backoff delay function (nanoseconds for 1-based failure attempt).
    ///   - maxBodyBytes: Most text of opened messages to keep in memory.
    ///   - maxRawSourceBytes: Most raw message source to keep in memory.
    public init(
        account: BrevAccount,
        sessionURL: URL,
        tokenProvider: any JMAPAccessTokenProvider,
        transport: any JMAPHTTPTransport = URLSessionJMAPHTTPTransport.shared,
        store: (any JMAPAccountStore)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        eventSourceRetryDelay: (@Sendable (Int) -> UInt64)? = nil,
        maxBodyBytes: Int = 16 * 1024 * 1024,
        maxRawSourceBytes: Int = 16 * 1024 * 1024
    ) {
        self.account = account
        self.sessionURL = sessionURL
        self.tokenProvider = tokenProvider
        self.transport = transport
        self.store = store
        bodiesByID = .bodies(maxBytes: maxBodyBytes)
        rawSourceDataByID = JMAPByteLimitedCache(maxBytes: maxRawSourceBytes, size: \.count)
        sessionClient = JMAPSessionClient(transport: transport)
        client = JMAPClient(transport: transport, tokenProvider: tokenProvider)
        self.now = now
        self.eventSourceRetryDelay = eventSourceRetryDelay ?? { attempt in
            let exponent = min(max(0, attempt - 1), 6)
            let seconds = min(Double(1 << exponent), JMAPBackend.maxEventSourceBackoffSeconds)
            return UInt64(seconds * 1_000_000_000)
        }
        if let sqliteStore = store as? SQLiteJMAPAccountStore {
            hydrateSynchronously(from: sqliteStore)
        }
    }

    /// Drafts and files that only this object holds. Taken once by every save and send, which can outlive a
    /// new sign-in. Do not use with `lock` held.
    private var staging: JMAPDraftStaging {
        lock.withLock { currentStaging }
    }

    /// Last discovered JMAP session, if connected.
    public var currentSession: JMAPSession? {
        lock.withLock { session }
    }

    /// Current JMAP `Mailbox` state token, if known.
    public var currentMailboxState: String? {
        lock.withLock { mailboxState }
    }

    /// Current JMAP `Email` state token, if known.
    public var currentEmailState: String? {
        lock.withLock { emailState }
    }

    /// Maximum RFC 8621 §1.3.2 server-side delayed-send window in seconds (`0` when unsupported or disconnected).
    public var maxDelayedSendSeconds: Int {
        lock.withLock {
            guard isConnected, let session, let primaryAccountID else { return 0 }
            return session.maxDelayedSend(forAccountID: primaryAccountID)
        }
    }

    /// Whether the connected JMAP session advertises server-side delayed sending
    /// (`maxDelayedSend > 0` and SMTP `FUTURERELEASE` submission extension).
    public var supportsDelayedSend: Bool {
        lock.withLock {
            guard isConnected, let session, let primaryAccountID else { return false }
            return session.maxDelayedSend(forAccountID: primaryAccountID) > 0
                && session.supportsFutureRelease(forAccountID: primaryAccountID)
        }
    }

    /// Advertised provider capabilities driven by the discovered JMAP session or warm persisted bootstrap.
    public var capabilities: BackendCapabilities {
        lock.withLock {
            let hasWarmBootstrap = primaryAccountID != nil && mailboxState != nil && !mailboxesByID.isEmpty
            guard isConnected, session != nil || hasWarmBootstrap else { return [] }
            var caps: BackendCapabilities = [
                .providerAPI,
                .jmapMail,
                .serverSideSearch,
                .serverSideThreading,
                .historyDeltaSync,
                .folderCreate,
                .folderRename,
                .folderDelete,
                .folderFlush,
                .flagColors,
                .listUnsubscribeHeaders,
                .providerSyncHealth
            ]
            if let eventURL = session?.eventSourceUrl, !eventURL.isEmpty {
                caps.insert(.idleSync)
            }
            if !identities.isEmpty {
                caps.insert(.aliases)
                if identities.contains(where: { !$0.htmlSignature.isEmpty || !$0.textSignature.isEmpty }) {
                    caps.insert(.serverSignatures)
                }
            }
            return caps
        }
    }

    /// Advertised extended capabilities driven strictly by JMAP primitives and identities.
    public var extendedCapabilities: BackendExtendedCapabilities {
        lock.withLock {
            var caps: BackendExtendedCapabilities = [
                .messageCopy,
                .rawMessageSource,
                .rawMessageBytes,
                .cachedMessageHeaders,
                .cachedConversations,
                .deletesOnlyEmptyFolders
            ]
            if isConnected, !identities.isEmpty {
                caps.insert(.serverAliases)
                if identities.contains(where: { !$0.htmlSignature.isEmpty || !$0.textSignature.isEmpty }) {
                    caps.insert(.serverSignatures)
                }
                if identities.count > 1 {
                    caps.insert(.sendAs)
                }
            }
            return caps
        }
    }

    /// Exposes capability-gated optional provider services without concrete backend type checks.
    public func extensionService<Service>(_ type: Service.Type) -> Service? {
        if type == QuickReplySenders.self { return quickReplySenders as? Service }
        if type == MailboxBackgroundRefreshing.self { return self as? Service }
        if type == CachedMessageHeaderProviding.self { return self as? Service }
        if type == BoundedCachedHeaderProviding.self { return self as? Service }
        if type == CachedMessageBodyProviding.self { return self as? Service }
        if type == CachedListUnsubscribeProviding.self { return self as? Service }
        if type == CachedConversationProviding.self { return self as? Service }
        if type == LocalDraftAttachmentProviding.self { return self as? Service }
        if type == StagedDraftAdopting.self { return self as? Service }
        if type == SyncHealthReporting.self { return self as? Service }
        if type == ScheduledSendManaging.self {
            return supportsDelayedSend ? (self as? Service) : nil
        }
        return nil
    }

    // MARK: - Lifecycle

    /// Discovers the JMAP session, reuses persisted bootstrap metadata when available (or fetches
    /// initial mailboxes and identities), and marks the backend connected.
    ///
    /// When persisted bootstrap metadata is already cached locally, `connect()` makes the cached
    /// mailbox usable immediately and runs bearer-token lookup, session discovery, and EventSource
    /// startup in the background. Cold connections remain blocking so provisioning rolls back cleanly.
    public func connect() async throws {
        try await connect(allowCacheFirst: true)
    }

    func connect(allowCacheFirst: Bool) async throws {
        await ensureHydratedFromStore()
        let (generation, hasWarmBootstrap) = lock.withLock { () -> (UUID, Bool) in
            let nextGeneration = UUID()
            connectionGeneration = nextGeneration
            let warm = primaryAccountID != nil && mailboxState != nil && !mailboxesByID.isEmpty
            return (nextGeneration, warm)
        }

        if allowCacheFirst, hasWarmBootstrap {
            let previousTask: Task<Void, Never>? = lock.withLock {
                let existing = initialConnectTask
                isConnected = true
                initialConnectTask = Task { [weak self] in
                    guard let self else { return }
                    defer {
                        self.lock.withLock {
                            if self.connectionGeneration == generation {
                                self.initialConnectTask = nil
                            }
                        }
                    }
                    do {
                        try await discoverSessionAndFinishConnect(expectedGeneration: generation)
                    } catch is CancellationError {
                        return
                    } catch let error as JMAPError {
                        recordSyncFailure(error)
                    } catch let error as MailBackendError {
                        if case .authenticationRequired = error {
                            recordSyncFailure(.authenticationRequired)
                        } else {
                            recordSyncFailure(.networkFailure)
                        }
                    } catch {
                        recordSyncFailure(.networkFailure)
                    }
                }
                return existing
            }
            previousTask?.cancel()
            broadcast(.accountConnected(accountID: account.id))
            return
        }

        do {
            try await discoverSessionAndFinishConnect(expectedGeneration: generation)
            broadcast(.accountConnected(accountID: account.id))
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        } catch let error as MailBackendError {
            throw error
        } catch {
            throw MailBackendError.network(underlying: JMAPError.networkFailure.localizedDescription)
        }
    }

    /// Reports whether persisted bootstrap state is already cached for immediate cache-first restore.
    func hasWarmCachedBootstrap() async -> Bool {
        await ensureHydratedFromStore()
        return lock.withLock {
            primaryAccountID != nil && mailboxState != nil && !mailboxesByID.isEmpty
        }
    }

    /// Awaits any in-flight background session discovery started by a warm cache-first `connect()`.
    func initialConnectSettled() async {
        await lock.withLock { initialConnectTask }?.value
    }

    private func discoverSessionAndFinishConnect(expectedGeneration: UUID) async throws {
        try Task.checkCancellation()
        let token = try await tokenProvider.bearerToken()
        let discovered = try await sessionClient.discoverSession(from: sessionURL, bearerToken: token)
        try Task.checkCancellation()
        guard let accountId = discovered.primaryMailAccountID else {
            throw JMAPError.missingPrimaryMailAccount
        }
        let effectiveCapabilities = discovered.mergedCapabilities(forAccountID: accountId)
        let (isCurrentGeneration, hasPersistedBootstrap, priorPrimaryAccountID): (Bool, Bool, String?) = lock.withLock {
            (
                connectionGeneration == expectedGeneration,
                primaryAccountID == accountId && mailboxState != nil && !mailboxesByID.isEmpty,
                primaryAccountID
            )
        }
        guard isCurrentGeneration else { throw CancellationError() }
        let timestamp = now()

        if hasPersistedBootstrap {
            let committed = lock.withLock { () -> Bool in
                guard connectionGeneration == expectedGeneration else { return false }
                session = discovered
                primaryAccountID = accountId
                cachedCapabilities = effectiveCapabilities
                isConnected = true
                lastSuccessfulSyncAt = timestamp
                lastSyncError = nil
                lastSyncRequiresReauth = false
                return true
            }
            guard committed else { throw CancellationError() }
            try await persistAccountState()
        } else {
            let initial = try await client.fetchInitialState(session: discovered, accountId: accountId)
            try Task.checkCancellation()
            let accountChanged = priorPrimaryAccountID != nil && priorPrimaryAccountID != accountId
            let committed = lock.withLock { () -> Bool in
                guard connectionGeneration == expectedGeneration else { return false }
                session = discovered
                primaryAccountID = accountId
                mailboxState = initial.mailboxes.state
                if accountChanged {
                    emailState = nil
                    headersByFolderID.removeAll()
                    emailsByID.removeAll()
                    bodiesByID.removeAll()
                    rawSourceDataByID.removeAll()
                    let earlierStaging = currentStaging
                    currentStaging = JMAPDraftStaging()
                    currentStaging.takeUnsavedDrafts(from: earlierStaging)
                }
                mailboxesByID = Dictionary(uniqueKeysWithValues: initial.mailboxes.list.map { ($0.id, $0) })
                identities = initial.identities?.list ?? []
                cachedCapabilities = effectiveCapabilities
                isConnected = true
                lastSuccessfulSyncAt = timestamp
                lastSyncError = nil
                lastSyncRequiresReauth = false
                return true
            }
            guard committed else { throw CancellationError() }
            if accountChanged {
                try await store?.removeAccount(accountID: account.id)
            }
            try await persistAccountState()
            try await store?.replaceMailboxes(
                initial.mailboxes.list,
                mailboxState: initial.mailboxes.state,
                accountID: account.id
            )
        }

        startEventSourceIfNeeded()
    }

    /// Cancels active EventSource streams and marks the backend disconnected while preserving local cache.
    public func disconnect() async {
        let (connectTaskToCancel, eventTaskToCancel): (Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
            isConnected = false
            connectionGeneration = UUID()
            session = nil
            let existingConnect = initialConnectTask
            initialConnectTask = nil
            let existingEvent = eventSourceTask
            eventSourceTask = nil
            return (existingConnect, existingEvent)
        }
        connectTaskToCancel?.cancel()
        eventTaskToCancel?.cancel()
        await connectTaskToCancel?.value
        broadcast(.accountDisconnected(accountID: account.id))
    }

    /// Wipes this account's local in-memory and persistent SQLite cache rows without affecting other accounts.
    public func removeCachedAccountData() async throws {
        lock.withLock {
            mailboxState = nil
            emailState = nil
            primaryAccountID = nil
            cachedCapabilities.removeAll()
            mailboxesByID.removeAll()
            identities.removeAll()
            headersByFolderID.removeAll()
            emailsByID.removeAll()
            bodiesByID.removeAll()
            rawSourceDataByID.removeAll()
            freshDeliveryTimestamps.removeAll()
            currentStaging = JMAPDraftStaging()
            lastSuccessfulSyncAt = nil
        }
        try await store?.removeAccount(accountID: account.id)
    }

    // MARK: - Folders

    /// Read the local mailbox catalog without issuing Mailbox/get on a cold cache.
    public func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder] {
        try validateSource(sourceID)
        guard sourceID.mailboxID == account.id else { throw MailBackendError.notFound(id: sourceID.mailboxID) }
        await ensureHydratedFromStore()
        let cached = lock.withLock { Array(mailboxesByID.values) }
        return Self.sortedFolders(from: cached)
    }

    /// Returns all JMAP mailboxes mapped to `Folder`, hydrating cached folders offline on cold start.
    public func folders() async throws -> [Folder] {
        await ensureHydratedFromStore()
        let (connected, cached) = lock.withLock { (isConnected, Array(mailboxesByID.values)) }
        if !cached.isEmpty {
            return Self.sortedFolders(from: cached)
        }
        guard connected else {
            throw MailBackendError.notConnected
        }
        let (session, accountId) = try await requireConnectedSession()
        do {
            let response = try await client.getMailboxes(session: session, accountId: accountId)
            lock.withLock {
                mailboxState = response.state
                mailboxesByID = Dictionary(uniqueKeysWithValues: response.list.map { ($0.id, $0) })
            }
            try await store?.replaceMailboxes(response.list, mailboxState: response.state, accountID: account.id)
            return Self.sortedFolders(from: response.list)
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Refreshes mailbox metadata and applies incremental delta sync (falling back cleanly to full refresh).
    public func refresh(folder: Folder) async throws {
        await ensureHydratedFromStore()
        _ = try await requireConnectedSession()
        do {
            let didFullRefresh = try await performDeltaSync(fallbackFolder: folder)
            if !didFullRefresh, await !hasCachedHeaders(in: folder.id) {
                _ = try await fetchMessagesPage(in: folder, pageToken: nil)
            }
            broadcast(.folderRefreshed(folderID: folder.id))
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Creates a new custom JMAP mailbox (`Mailbox/set`).
    public func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        let (session, accountId) = try await requireConnectedSession()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw MailBackendError.backendSpecific(message: JMAPError.invalidConfiguration.localizedDescription)
        }
        var createObject: [String: JMAPJSONValue] = [
            "name": .string(trimmedName)
        ]
        if let parentID, !parentID.isEmpty {
            createObject["parentId"] = .string(parentID)
        }
        do {
            let result = try await client.setMailboxes(
                session: session,
                accountId: accountId,
                create: ["new-mailbox": createObject]
            )
            guard let createdID = result.created?["new-mailbox"]?["id"]?.stringValue else {
                throw JMAPError.invalidResponse
            }
            let mailbox = JMAPMailbox(
                id: createdID,
                name: trimmedName,
                parentId: parentID
            )
            lock.withLock {
                mailboxesByID[createdID] = mailbox
            }
            try await store?.applyMailboxChanges(
                accountID: account.id,
                newMailboxState: nil,
                upsertedMailboxes: [mailbox],
                destroyedIDs: []
            )
            let folder = mailbox.toFolder()
            broadcast(.folderRefreshed(folderID: folder.id))
            return folder
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Renames an existing JMAP mailbox (`Mailbox/set`).
    public func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        let (session, accountId) = try await requireConnectedSession()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw MailBackendError.backendSpecific(message: JMAPError.invalidConfiguration.localizedDescription)
        }
        do {
            _ = try await client.setMailboxes(
                session: session,
                accountId: accountId,
                update: [id: ["name": .string(trimmedName)]]
            )
            let updatedMailbox: JMAPMailbox = lock.withLock {
                if let existing = mailboxesByID[id] {
                    let renamed = JMAPMailbox(
                        id: existing.id,
                        name: trimmedName,
                        parentId: existing.parentId,
                        role: existing.role,
                        sortOrder: existing.sortOrder,
                        totalEmails: existing.totalEmails,
                        unreadEmails: existing.unreadEmails,
                        totalThreads: existing.totalThreads,
                        unreadThreads: existing.unreadThreads,
                        isSubscribed: existing.isSubscribed
                    )
                    mailboxesByID[id] = renamed
                    return renamed
                }
                let fallback = JMAPMailbox(id: id, name: trimmedName)
                mailboxesByID[id] = fallback
                return fallback
            }
            try await store?.applyMailboxChanges(
                accountID: account.id,
                newMailboxState: nil,
                upsertedMailboxes: [updatedMailbox],
                destroyedIDs: []
            )
            let folder = updatedMailbox.toFolder()
            broadcast(.folderRefreshed(folderID: folder.id))
            return folder
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Deletes a JMAP mailbox (`Mailbox/set`).
    public func deleteFolder(id: Folder.ID) async throws {
        let (session, accountId) = try await requireConnectedSession()
        do {
            _ = try await client.setMailboxes(
                session: session,
                accountId: accountId,
                destroy: [id]
            )
            lock.withLock {
                mailboxesByID.removeValue(forKey: id)
                headersByFolderID.removeValue(forKey: id)
            }
            try await store?.applyMailboxChanges(
                accountID: account.id,
                newMailboxState: nil,
                upsertedMailboxes: [],
                destroyedIDs: [id]
            )
            broadcast(.folderRefreshed(folderID: id))
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Empties a mailbox (such as Trash or Junk), destroying the emails that are filed nowhere else.
    ///
    /// Lists the whole folder before it deletes anything, so a query index that lags behind the deletes
    /// cannot hide what is left, and mail that arrives meanwhile stays. The index can also lack an email
    /// filed here a moment ago, so cached rows are included. An email that turns out to be filed elsewhere
    /// is kept.
    public func flushFolder(id: Folder.ID) async throws {
        let (session, accountId) = try await requireConnectedSession()
        do {
            let stored = try await store?.headers(accountID: account.id, folderID: id, limit: nil, since: nil) ?? []
            let cached = Set(loadedMessageIDs(in: id)).union(stored.map(\.id))
            let listed = try await client.listEmailIDs(session: session, accountId: accountId, mailboxID: id)
            for chunk in Self.chunked(cached.union(listed).sorted(), maxSize: Self.purgeBatchLimit(for: session)) {
                try Task.checkCancellation()
                let result = try await purge(chunk, from: id, session: session, accountId: accountId)
                if let failure = result.failure { throw failure }
            }
            broadcast(.folderRefreshed(folderID: id))
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    // MARK: - Messages & Bodies

    /// Fetches a page of headers in `folder` via single-round-trip batched `Email/query` + `Email/get`,
    /// or serves cached headers from `SQLiteJMAPAccountStore` when called offline before connecting.
    ///
    /// The first page of Drafts also has the drafts that exist only on this device, even when the server
    /// cannot be reached.
    public func messages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        guard folder.role == .drafts, pageToken == nil else {
            return try await listMessages(in: folder, pageToken: pageToken)
        }
        do {
            let page = try await listMessages(in: folder, pageToken: nil)
            await findVersionsOfUnsavedDrafts(notIn: page.headers)
            return (deviceOnlyHeaders(in: folder) + page.headers, page.nextPageToken)
        } catch let error as MailBackendError {
            let isUnreachable = switch error {
            case .notConnected, .network: true
            default: false
            }
            guard isUnreachable, !deviceOnlyHeaders(in: folder).isEmpty else { throw error }
            // No page follows this one, so it has every cached draft.
            let source = MailSourceID(accountID: account.id, mailboxID: account.id)
            return try await (cachedMessageHeaders(in: folder, sourceID: source), nil)
        }
    }

    private func listMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        await ensureHydratedFromStore()
        let (connected, hasSession) = lock.withLock { (isConnected, session != nil) }
        if !connected || !hasSession, let store {
            let offset: Int
            if let token = pageToken {
                if token.hasPrefix("cached:"), let parsed = Int(token.dropFirst("cached:".count)) {
                    offset = max(0, parsed)
                } else if !connected {
                    throw MailBackendError.notConnected
                } else {
                    return try await fetchMessagesPage(in: folder, pageToken: pageToken)
                }
            } else {
                offset = 0
            }
            // One more than a page tells whether another page follows.
            let cached = try await store.headers(
                accountID: account.id, folderID: folder.id, limit: Self.pageSize + 1, offset: offset
            )
            if !cached.isEmpty {
                let nextToken = cached.count > Self.pageSize ? "cached:\(offset + Self.pageSize)" : nil
                return (Array(cached.prefix(Self.pageSize)), nextToken)
            }
            if !connected {
                throw MailBackendError.notConnected
            }
        }
        if let pageToken, pageToken.hasPrefix("cached:"), let offset = Int(pageToken.dropFirst("cached:".count)) {
            return try await continueOnline(in: folder, afterCached: max(0, offset))
        }
        return try await fetchMessagesPage(in: folder, pageToken: pageToken)
    }

    /// Goes on from cached pages with pages from the server. Its list can have other messages and another order than the
    /// cache, so it is read from the start, without the messages that the cached pages had.
    private func continueOnline(in folder: Folder, afterCached offset: Int) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        let listed = try await store?.headers(accountID: account.id, folderID: folder.id, limit: offset, offset: 0) ?? []
        var seen = Set(listed.map(\.id))
        var headers: [MessageHeader] = []
        var token: String?
        var read = 0
        repeat {
            let page = try await fetchMessagesPage(in: folder, pageToken: token)
            headers += page.headers.filter { seen.insert($0.id).inserted }
            read += page.headers.count
            token = page.headers.isEmpty ? nil : page.nextPageToken
        } while token != nil && read <= offset
        return (headers, token)
    }

    /// Enumerates a page of headers in `folder` without altering active live-watch state.
    public func enumerateMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try await fetchMessagesPage(in: folder, pageToken: pageToken)
    }

    /// Fetches full body text, HTML, inline `cid:` parts, downloadable attachments, and security/unsubscribe headers.
    ///
    /// Serves locally cached bodies from memory or `SQLiteJMAPAccountStore` without hitting the network.
    public func body(for messageID: String) async throws -> MessageBody {
        if let body = deviceOnlyBody(for: messageID) { return body }
        if let cached = lock.withLock({ bodiesByID.value(for: messageID) }) {
            return cached
        }
        if let persisted = try? await store?.body(accountID: account.id, messageID: messageID) {
            lock.withLock {
                bodiesByID.insert(persisted, for: messageID)
            }
            return persisted
        }
        let (session, accountId) = try await requireConnectedSession()
        do {
            let response = try await client.getEmails(
                session: session,
                accountId: accountId,
                ids: [messageID],
                properties: JMAPClient.bodyProperties,
                fetchTextBodyValues: true,
                fetchHTMLBodyValues: true
            )
            guard let email = response.list.first else {
                throw JMAPError.notFound(id: messageID)
            }
            let mapped = email.toMessageBody()
            lock.withLock {
                // Do not advance the reconciled emailState cursor on single-message body fetches.
                emailsByID[messageID] = email.withoutBody()
                bodiesByID.insert(mapped, for: messageID)
            }
            try await store?.saveBody(mapped, accountID: account.id)
            return mapped
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Returns the raw RFC 5322 message source as UTF-8 text (cache-first, then `downloadUrl` blob download).
    public func rawSource(for messageID: String) async throws -> String {
        let data = try await rawMessageData(for: messageID)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Returns original RFC 5322 message bytes via cache or RFC 8620 §6.2 `downloadUrl` blob download.
    public func rawMessageData(for messageID: String) async throws -> Data {
        if let cached = lock.withLock({ rawSourceDataByID.value(for: messageID) }) {
            return cached
        }
        if let persisted = try? await store?.rawSource(accountID: account.id, messageID: messageID) {
            lock.withLock {
                rawSourceDataByID.insert(persisted, for: messageID)
            }
            return persisted
        }
        let (session, accountId) = try await requireConnectedSession()
        do {
            let blobID: String
            if let existingBlob = lock.withLock({ emailsByID[messageID]?.blobId }), !existingBlob.isEmpty {
                blobID = existingBlob
            } else if let storedBlob = try? await store?.blobID(accountID: account.id, messageID: messageID),
                      !storedBlob.isEmpty {
                blobID = storedBlob
            } else {
                let response = try await client.getEmails(
                    session: session,
                    accountId: accountId,
                    ids: [messageID],
                    properties: ["id", "blobId"]
                )
                guard let fetched = response.list.first?.blobId, !fetched.isEmpty else {
                    throw JMAPError.notFound(id: messageID)
                }
                blobID = fetched
            }
            let bytes = try await client.downloadBlob(
                session: session,
                accountId: accountId,
                blobId: blobID,
                name: "\(messageID).eml",
                mimeType: "message/rfc822"
            )
            lock.withLock {
                rawSourceDataByID.insert(bytes, for: messageID)
            }
            try await store?.saveRawSource(bytes, accountID: account.id, messageID: messageID)
            return bytes
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Downloads attachment bytes via RFC 8620 §6.2 `downloadUrl` template expansion.
    public func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        let (session, accountId) = try await requireConnectedSession()
        guard let blobId = attachment.resource, !blobId.isEmpty else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        do {
            return try await client.downloadBlob(
                session: session,
                accountId: accountId,
                blobId: blobId,
                name: attachment.name,
                mimeType: attachment.mimeType
            )
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    // MARK: - Message Mutations

    /// Marks messages read (`$seen: true`) or unread (`$seen: null`) via `Email/set`.
    public func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireServerMessages(messageIDs)
        let (session, accountId) = try await requireConnectedSession()
        let patchValue: JMAPJSONValue = isRead ? .bool(true) : .null
        try await setKeywords(
            ["keywords/$seen": patchValue], of: messageIDs, session: session, accountId: accountId
        ) { $0.isRead = isRead }
    }

    /// Sets or clears `$flagged` (and clears Apple flag-color bits when unflagging) via `Email/set`.
    public func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireServerMessages(messageIDs)
        let (session, accountId) = try await requireConnectedSession()
        var patch: [String: JMAPJSONValue] = [
            "keywords/$flagged": isFlagged ? .bool(true) : .null
        ]
        if !isFlagged {
            for bit in ["$MailFlagBit0", "$MailFlagBit1", "$MailFlagBit2"] {
                patch["keywords/\(bit)"] = .null
            }
        }
        try await setKeywords(patch, of: messageIDs, session: session, accountId: accountId) { header in
            header.isFlagged = isFlagged
            if !isFlagged { header.flagColor = nil }
        }
    }

    /// Sets or clears an Apple-compatible flag color using `$flagged` + `$MailFlagBit0..2` keywords via `Email/set`.
    public func setFlagColor(_ color: FlagColor?, for messageIDs: [String]) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireServerMessages(messageIDs)
        let (session, accountId) = try await requireConnectedSession()
        let activeBits = color.map { AppleFlagKeyword.keywords(for: $0) } ?? []
        var patch: [String: JMAPJSONValue] = [:]
        if color != nil {
            patch["keywords/$flagged"] = .bool(true)
        }
        for bit in ["$MailFlagBit0", "$MailFlagBit1", "$MailFlagBit2"] {
            patch["keywords/\(bit)"] = activeBits.contains(bit) ? .bool(true) : .null
        }
        try await setKeywords(patch, of: messageIDs, session: session, accountId: accountId) { header in
            if color != nil { header.isFlagged = true }
            header.flagColor = color
        }
    }

    /// Changes keywords on the server, and then the cached rows of the messages it confirmed.
    private func setKeywords(
        _ patch: [String: JMAPJSONValue],
        of messageIDs: [String],
        session: JMAPSession,
        accountId: String,
        mutate: @Sendable (inout MessageHeader) -> Void
    ) async throws {
        try await updateEmails(messageIDs, patch: patch, session: session, accountId: accountId) { updatedIDs in
            var affectedFolders = Set(updateCachedHeaders(messageIDs: Set(updatedIDs), mutate: mutate))
            if let persistedFolders = try await store?.updateHeaders(
                accountID: account.id, messageIDs: updatedIDs, mutate: mutate
            ) {
                affectedFolders.formUnion(persistedFolders)
            }
            for folderID in affectedFolders.sorted() {
                broadcast(.messagesUpdated(folderID: folderID, messageIDs: updatedIDs))
            }
        }
    }

    /// Sends the same patch for every message, in batches the server accepts, and hands the messages it changed to
    /// `applyLocally`.
    ///
    /// A message the server refuses does not stop the others. A batch that fails does, since the next one would
    /// most likely fail too.
    private func updateEmails(
        _ requestedIDs: [String],
        patch: [String: JMAPJSONValue],
        session: JMAPSession,
        accountId: String,
        applyLocally: ([String]) async throws -> Void
    ) async throws {
        var seenIDs: Set<String> = []
        let messageIDs = requestedIDs.filter { seenIDs.insert($0).inserted }
        var updatedIDs: [String] = []
        var failure: (any Error)?
        do {
            for chunk in Self.chunked(messageIDs, maxSize: max(1, min(500, session.maxObjectsInSet ?? 500))) {
                try Task.checkCancellation()
                let result = try await client.setEmails(
                    session: session,
                    accountId: accountId,
                    update: Dictionary(uniqueKeysWithValues: chunk.map { ($0, patch) }),
                    validateResult: false
                )
                let refused = result.notUpdated ?? [:]
                updatedIDs += chunk.filter { refused[$0] == nil }
                failure = failure ?? JMAPClient.firstSetError(in: result)
            }
        } catch {
            failure = error
        }
        if !updatedIDs.isEmpty { try await applyLocally(updatedIDs) }
        if let failure { throw bulkFailure(failure, completed: updatedIDs) }
    }

    /// The error for a bulk change that stopped at `error` after the server had confirmed `completed`.
    private func bulkFailure(_ error: any Error, completed: [String]) -> any Error {
        var reason = error
        if let error = error as? JMAPError {
            recordSyncFailure(error)
            reason = error.asMailBackendError()
        }
        return completed.isEmpty ? reason : PartialMutationError(completedMessageIDs: completed, underlying: reason)
    }

    /// Moves messages to `folder` by replacing their `mailboxIds` map via `Email/set`.
    ///
    /// A draft that exists only on this device has nothing to move. Moving it to Trash deletes it.
    public func move(messageIDs: [String], to folder: Folder) async throws {
        guard folder.role == .trash else {
            try requireServerMessages(messageIDs)
            return try await moveServerMessages(messageIDs, to: folder)
        }
        try await deletingDeviceOnlyDrafts(in: messageIDs) { try await moveServerMessages($0, to: folder) }
    }

    private func moveServerMessages(_ messageIDs: [String], to folder: Folder) async throws {
        guard !messageIDs.isEmpty else { return }
        let staging = staging
        let staged = staging.revisions(of: messageIDs)
        let (session, accountId) = try await requireConnectedSession()
        let patch: [String: JMAPJSONValue] = [
            "mailboxIds": .object([folder.id: .bool(true)])
        ]
        do {
            try await requireListedDrafts(in: messageIDs, session: session, accountId: accountId)
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
        try await updateEmails(messageIDs, patch: patch, session: session, accountId: accountId) { messageIDs in
            if folder.role == .trash { staging.trash(staged, versions: messageIDs) }
            seeDrafts(messageIDs, at: folder.role == .drafts ? .drafts : .elsewhere)
            let idSet = Set(messageIDs)
            var removedFromFolders: [String: [String]] = [:]
            var movedHeaders: [MessageHeader] = []
            lock.withLock {
                for (folderID, list) in headersByFolderID where folderID != folder.id {
                    let removed = list.filter { idSet.contains($0.id) }
                    if !removed.isEmpty {
                        removedFromFolders[folderID] = removed.map(\.id)
                        movedHeaders.append(contentsOf: removed.map { Self.headerWithFolderID($0, folderID: folder.id) })
                        headersByFolderID[folderID] = list.filter { !idSet.contains($0.id) }
                    }
                }
                if !movedHeaders.isEmpty {
                    var destination = headersByFolderID[folder.id] ?? []
                    var listedIDs = Set(destination.map(\.id))
                    let uniqueAdded = movedHeaders.filter { listedIDs.insert($0.id).inserted }
                    destination.insert(contentsOf: uniqueAdded, at: 0)
                    destination.sort { $0.date > $1.date }
                    headersByFolderID[folder.id] = destination
                }
            }
            if let storeRemoved = try await store?.moveHeaders(
                accountID: account.id,
                messageIDs: messageIDs,
                toFolderID: folder.id
            ) {
                for (sourceFolderID, ids) in storeRemoved {
                    let merged = Set(removedFromFolders[sourceFolderID] ?? []).union(ids)
                    removedFromFolders[sourceFolderID] = Array(merged).sorted()
                }
            }
            for (sourceFolderID, removedIDs) in removedFromFolders {
                broadcast(.messagesRemoved(folderID: sourceFolderID, messageIDs: removedIDs))
            }
            broadcast(.messagesAdded(folderID: folder.id, messageIDs: messageIDs))
        }
    }

    /// Copies messages into `folder` while keeping their existing mailbox memberships via `Email/set` patch.
    public func copy(messageIDs: [String], to folder: Folder) async throws {
        guard !messageIDs.isEmpty else { return }
        try requireServerMessages(messageIDs)
        let (session, accountId) = try await requireConnectedSession()
        let patch: [String: JMAPJSONValue] = [
            "mailboxIds/\(folder.id)": .bool(true)
        ]
        try await updateEmails(messageIDs, patch: patch, session: session, accountId: accountId) { messageIDs in
            let idSet = Set(messageIDs)
            lock.withLock {
                var copiedHeaders: [MessageHeader] = []
                for list in headersByFolderID.values {
                    for header in list where idSet.contains(header.id) {
                        copiedHeaders.append(Self.headerWithFolderID(header, folderID: folder.id))
                    }
                }
                if !copiedHeaders.isEmpty, var destination = headersByFolderID[folder.id] {
                    var listedIDs = Set(destination.map(\.id))
                    let uniqueAdded = copiedHeaders.filter { listedIDs.insert($0.id).inserted }
                    destination.insert(contentsOf: uniqueAdded, at: 0)
                    destination.sort { $0.date > $1.date }
                    headersByFolderID[folder.id] = destination
                }
            }
            if folder.role == .drafts { seeDrafts(messageIDs, at: .drafts) }
            try await store?.copyHeaders(accountID: account.id, messageIDs: messageIDs, toFolderID: folder.id)
            broadcast(.messagesAdded(folderID: folder.id, messageIDs: messageIDs))
        }
    }

    /// Moves messages to the Trash mailbox, or permanently deletes them if already in Trash (or no Trash exists).
    ///
    /// A cached Trash row only starts a permanent delete. The server's current mailboxes decide what is
    /// destroyed. A message that has left Trash, or that an account without Trash files in several
    /// mailboxes, is kept and reported as an error.
    public func delete(messageIDs: [String]) async throws {
        try await deletingDeviceOnlyDrafts(in: messageIDs) { try await deleteServerMessages($0) }
    }

    private func deleteServerMessages(_ requestedIDs: [String]) async throws {
        var seenIDs: Set<String> = []
        let messageIDs = requestedIDs.filter { seenIDs.insert($0).inserted }
        guard !messageIDs.isEmpty else { return }
        let (session, accountId) = try await requireConnectedSession()
        let trashMailbox = lock.withLock {
            mailboxesByID.values.first(where: { $0.folderRole == .trash })
        }
        let allInTrash: Bool
        if let trashMailbox {
            let elsewhere = lock.withLock {
                let trashed = Set((headersByFolderID[trashMailbox.id] ?? []).map(\.id))
                return Set(messageIDs.filter { id in
                    guard !trashed.contains(id) else { return false }
                    guard let email = emailsByID[id] else { return true }
                    return email.mailboxIds[trashMailbox.id] != true || email.mailboxIds.count != 1
                })
            }
            if elsewhere.isEmpty {
                allInTrash = true
            } else {
                let stored = try? await store?.headers(accountID: account.id, folderID: trashMailbox.id, ids: elsewhere)
                allInTrash = elsewhere.isSubset(of: (stored ?? []).map(\.id))
            }
        } else {
            allInTrash = true
        }

        if let trashMailbox, !allInTrash {
            try await moveServerMessages(messageIDs, to: trashMailbox.toFolder())
            return
        }
        var deletedIDs: Set<String> = []
        var isLeftAlone = false
        do {
            try await requireListedDrafts(in: messageIDs, session: session, accountId: accountId)
            for chunk in Self.chunked(messageIDs, maxSize: Self.purgeBatchLimit(for: session)) {
                try Task.checkCancellation()
                let result = try await purge(chunk, from: trashMailbox?.id, session: session, accountId: accountId)
                deletedIDs.formUnion(result.goneIDs + result.takenOut.map(\.id))
                if let failure = result.failure { throw failure }
                isLeftAlone = isLeftAlone || !result.kept.isEmpty
            }
            // The account works, so this does not count as a sync failure.
            if isLeftAlone {
                throw (trashMailbox == nil ? JMAPError.filedElsewhere : .noLongerInTrash).asMailBackendError()
            }
        } catch {
            throw bulkFailure(error, completed: messageIDs.filter(deletedIDs.contains))
        }
    }

    private static func purgeBatchLimit(for session: JMAPSession) -> Int {
        max(1, min(500, session.maxObjectsInGet ?? 500, session.maxObjectsInSet ?? 500))
    }

    /// Takes emails out of `mailboxID`, destroying only those the server files nowhere else.
    ///
    /// Without a `mailboxID` the caller does not know which membership to remove, so an email filed in
    /// several mailboxes is not changed.
    /// - Returns: What the server did. The cache already has it, also when it says that a change was refused.
    private func purge(
        _ messageIDs: [String],
        from mailboxID: String?,
        session: JMAPSession,
        accountId: String
    ) async throws -> JMAPClient.EmailRemovalResult {
        let staging = staging
        let staged = staging.revisions(of: messageIDs)
        let result = try await client.removeEmails(session: session, accountId: accountId, ids: messageIDs) { email in
            let mailboxIDs = email.mailboxIds.filter(\.value).keys
            guard let mailboxID else { return mailboxIDs.count == 1 ? .destroy : .keep }
            guard mailboxIDs.contains(mailboxID) else { return .keep }
            return mailboxIDs.count == 1 ? .destroy : .takeOut(mailboxID: mailboxID)
        }
        // Unsaved text goes with the message, also when the message was not in Trash first.
        staging.trash(staged, versions: result.goneIDs)
        try await cache(result, leaving: mailboxID)
        return result
    }

    /// Applies what the server holds after a removal to memory, disk and open lists.
    /// - Parameter mailboxID: Mailbox whose open list must drop the emails no longer in it, even when
    ///   their rows were only on disk.
    private func cache(_ result: JMAPClient.EmailRemovalResult, leaving mailboxID: String? = nil) async throws {
        let gone = Set(result.goneIDs)
        let remaining = result.takenOut + result.kept
        seeDrafts(remaining, goneIDs: result.goneIDs)
        let filing = EmailFiling(remaining, goneIDs: gone)
        var rows = lock.withLock { fileUnlocked(filing) }
        for (folderID, ids) in try await store?.removeMessages(accountID: account.id, messageIDs: result.goneIDs) ?? [:] {
            rows.removed[folderID] = Set(rows.removed[folderID] ?? []).union(ids).sorted()
        }
        try await store?.applyEmailChanges(
            accountID: account.id,
            newEmailState: nil,
            upsertedEmails: filing.upserts,
            destroyedIDs: []
        )
        if let mailboxID {
            let removedHere = gone.union(remaining.map(\.id))
            rows.removed[mailboxID] = removedHere.isEmpty ? nil : removedHere.sorted()
        }
        broadcast(rows)
    }

    // MARK: - Drafts & Outbound Send

    /// Drafts whose latest text is only in this object's memory, because no save has brought it to the server.
    /// They are lost when the account is signed out or Brev quits.
    public func unsyncedChangeCount() async -> Int { staging.unsavedCount }

    /// Takes over the staged drafts and attachments of `previous` when the account is signed in again.
    ///
    /// On the same server account both backends then share them, so a save that is still running ends in the
    /// right place. The address the person typed does not matter, because one server can have several. On
    /// another server the email IDs mean nothing. Only unsaved text and files come along, as new drafts.
    public func adoptStagedDrafts(from previous: any MailBackend) {
        guard let previous = previous as? JMAPBackend, previous !== self else { return }
        let earlier = previous.lock.withLock {
            (staging: previous.currentStaging, apiURL: previous.session?.apiUrl, accountID: previous.primaryAccountID)
        }
        lock.withLock {
            let isSameServer = if let apiURL = session?.apiUrl, let earlierURL = earlier.apiURL {
                apiURL == earlierURL
            } else {
                sessionURL == previous.sessionURL
            }
            if isSameServer, primaryAccountID == earlier.accountID {
                earlier.staging.forgetUploads()
                currentStaging = earlier.staging
            } else {
                currentStaging.takeUnsavedDrafts(from: earlier.staging)
            }
        }
    }

    // MARK: Drafts that exist only on this device

    /// Rows for unsaved text without an email in Drafts. They are never written to the header cache, where
    /// listing Drafts would remove them.
    private func deviceOnlyHeaders(in folder: Folder) -> [MessageHeader] {
        guard folder.role == .drafts else { return [] }
        let sender = Correspondent(name: account.displayName, email: account.emailAddress)
        return staging.deviceOnlyDrafts().map { draft, stagedAt in
            var header = Self.draftHeader(draft, id: draft.id, folderID: folder.id, from: sender, date: stagedAt)
            header.isOnlyOnThisDevice = true
            return header
        }
    }

    private static func draftHeader(
        _ draft: Draft,
        id: String,
        folderID: String,
        from sender: Correspondent,
        date: Date
    ) -> MessageHeader {
        let plainSnippet = (try? HTMLTextStripper.visibleText(from: Data(draft.htmlBody.utf8))) ?? draft.htmlBody
        return MessageHeader(
            id: id,
            threadID: draft.threadID ?? id,
            folderID: folderID,
            from: sender,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            snippet: String(plainSnippet.prefix(200)),
            date: date,
            internalDate: date,
            isRead: true,
            isFlagged: false,
            hasAttachments: !draft.attachmentIDs.isEmpty,
            inReplyTo: draft.inReplyToMessageID
        )
    }

    private func deviceOnlyBody(for messageID: String) -> MessageBody? {
        guard let draft = staging.deviceOnlyDrafts().first(where: { $0.draft.id == messageID })?.draft else { return nil }
        return MessageBody(
            messageID: messageID,
            html: draft.htmlBody,
            plainText: HTMLTextStripper.plainText(from: draft.htmlBody)
        )
    }

    /// Refuses the whole selection before any request when it has a draft with nothing on the server to change.
    private func requireServerMessages(_ messageIDs: [String]) throws {
        guard Set(messageIDs).isDisjoint(with: staging.deviceOnlyDrafts().map(\.draft.id)) else {
            throw JMAPError.draftOnlyOnThisDevice.asMailBackendError()
        }
    }

    /// Deletes the drafts among `messageIDs` that exist only on this device.
    ///
    /// The server's messages go first, so a failure there leaves the only copy of a draft alone.
    private func deletingDeviceOnlyDrafts(
        in messageIDs: [String],
        after deleteServerMessages: ([String]) async throws -> Void
    ) async throws {
        let staging = staging
        let localIDs = Set(messageIDs).intersection(staging.deviceOnlyDrafts().map(\.draft.id))
        let staged = staging.revisions(of: Array(localIDs))
        try await deleteServerMessages(messageIDs.filter { !localIDs.contains($0) })
        guard !staged.isEmpty else { return }
        staging.forgetText(staged)
        if let draftsMailbox {
            broadcast(.messagesRemoved(folderID: draftsMailbox.id, messageIDs: localIDs.sorted()))
        }
    }

    // MARK: Where the server has the drafts

    private var draftsMailbox: JMAPMailbox? {
        lock.withLock { mailboxesByID.values.first(where: { $0.folderRole == .drafts }) }
    }

    private func refreshDraftsList() {
        if let draftsMailbox { broadcast(.folderRefreshed(folderID: draftsMailbox.id)) }
    }

    private static func place(of email: JMAPEmail, draftsMailbox: JMAPMailbox?) -> JMAPDraftStaging.Place {
        if let draftsMailbox, email.mailboxIds[draftsMailbox.id] == true { return .drafts }
        return email.keywords["$draft"] == true ? .elsewhere : .gone
    }

    /// Tells the staging where the server has these emails now.
    private func seeDrafts(_ emails: [JMAPEmail], goneIDs: [String] = []) {
        let draftsMailbox = draftsMailbox
        var places: [String: JMAPDraftStaging.Place] = [:]
        for email in emails {
            places[email.id] = Self.place(of: email, draftsMailbox: draftsMailbox)
        }
        for id in goneIDs {
            places[id] = .gone
        }
        if staging.see(places) { refreshDraftsList() }
    }

    private func seeDrafts(_ messageIDs: [String], at place: JMAPDraftStaging.Place) {
        if staging.see(Dictionary(messageIDs.map { ($0, place) }, uniquingKeysWith: { first, _ in first })) {
            refreshDraftsList()
        }
    }

    /// Looks for the emails behind unsaved text that a page of Drafts does not list. They can be on a later page,
    /// or gone. Without this, the text could be in no row at all.
    private func findVersionsOfUnsavedDrafts(notIn listed: [MessageHeader]) async {
        let missing = staging.versionsWithUnsavedText().subtracting(listed.map(\.id))
        guard !missing.isEmpty, let (session, accountId) = try? await requireConnectedSession(),
              let current = try? await client.getEmails(
                  session: session, accountId: accountId, ids: missing.sorted(), properties: JMAPClient.headerProperties
              )
        else { return }
        seeDrafts(current.list, goneIDs: current.notFound)
    }

    /// Stops before moving or deleting a message that Drafts still lists, but that another app has sent or deleted.
    ///
    /// A sent message keeps the email ID of its draft, so the change would hit the message in Sent.
    private func requireListedDrafts(in messageIDs: [String], session: JMAPSession, accountId: String) async throws {
        guard let draftsMailbox else { return }
        let ids = Set(messageIDs)
        var listed = lock.withLock { ids.intersection((headersByFolderID[draftsMailbox.id] ?? []).map(\.id)) }
        if let stored = try? await store?.headers(accountID: account.id, folderID: draftsMailbox.id, ids: ids) {
            listed.formUnion(stored.map(\.id))
        }
        for chunk in Self.chunked(listed.sorted(), maxSize: Self.purgeBatchLimit(for: session)) {
            let current = try await client.getEmails(
                session: session, accountId: accountId, ids: chunk, properties: JMAPClient.headerProperties
            )
            let changed = current.list.filter { Self.place(of: $0, draftsMailbox: draftsMailbox) == .gone }
            guard changed.isEmpty, current.notFound.isEmpty else {
                try? await cache(JMAPClient.EmailRemovalResult(goneIDs: current.notFound, kept: changed))
                throw JMAPError.draftChangedElsewhere.asMailBackendError()
            }
        }
    }

    /// Reads a draft as the server has it now, and takes it out of Drafts when another app has replaced, sent or
    /// deleted it.
    /// - Returns: `nil` when it is not a draft any more.
    private func currentDraft(
        _ id: String,
        withText: Bool,
        session: JMAPSession,
        accountId: String
    ) async throws -> JMAPEmail? {
        let current = try await client.getEmails(
            session: session,
            accountId: accountId,
            ids: [id],
            properties: withText ? JMAPClient.draftProperties : JMAPClient.headerProperties,
            fetchTextBodyValues: withText,
            fetchHTMLBodyValues: withText
        )
        if let email = current.list.first, Self.place(of: email, draftsMailbox: draftsMailbox) != .gone {
            seeDrafts([email])
            return email
        }
        guard !current.list.isEmpty || current.notFound.contains(id) else { throw JMAPError.invalidResponse }
        // The answer is known, so a failed cache write must not fail the caller.
        try? await cache(JMAPClient.EmailRemovalResult(goneIDs: current.notFound, kept: current.list))
        return nil
    }

    /// Stages an attachment for `draftID` (uploaded via `Blob/upload` when saving or sending).
    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String
    ) async throws -> String {
        let attachmentID = "jmap-att-\(UUID().uuidString)"
        let staged = JMAPDraftStaging.File(
            id: attachmentID,
            draftID: draftID,
            filename: filename,
            mimeType: mimeType,
            data: data,
            contentID: nil,
            uploadedBlobID: nil
        )
        staging.add(staged)
        return attachmentID
    }

    /// Stages an inline `cid:` image for `draftID` (uploaded via `Blob/upload` when saving or sending).
    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String {
        let attachmentID = "jmap-cid-\(UUID().uuidString)"
        let staged = JMAPDraftStaging.File(
            id: attachmentID,
            draftID: draftID,
            filename: filename,
            mimeType: mimeType,
            data: data,
            contentID: contentID,
            uploadedBlobID: nil
        )
        staging.add(staged)
        return attachmentID
    }

    /// Saves or replaces a draft in the Drafts mailbox via `Email/set` (uploading any attachments via `Blob/upload`).
    ///
    /// The draft is staged in memory before any network call, so a failed save throws but `draft(for:)` and
    /// `localDraftAttachments(for:)` still return the attempted version. The staged version is lost when Brev quits.
    /// A file that is missing here is named with `notFound` before anything is staged.
    public func save(draft: Draft) async throws -> Draft {
        let staging = staging
        _ = try staging.files(draft.attachmentIDs)
        let attempt = staging.begin(draft, at: now())
        do {
            return try await store(draft, attempt: attempt, in: staging)
        } catch {
            // Text that did not reach the server may need a row of its own.
            refreshDraftsList()
            throw error
        }
    }

    private func store(
        _ draft: Draft,
        attempt: JMAPDraftStaging.Attempt,
        in staging: JMAPDraftStaging
    ) async throws -> Draft {
        let (session, accountId) = try await requireConnectedSession()
        guard let draftsMailbox else {
            throw JMAPError.missingDraftsMailbox.asMailBackendError()
        }
        do {
            let sender = try await sender(for: draft, isForSending: false).address
            // Create the new draft version FIRST so a rejected edit never erases the prior saved draft.
            let setResult = try await withUploadedFiles(
                of: draft, in: staging, session: session, accountId: accountId
            ) { attachments in
                try await client.setEmails(session: session, accountId: accountId, create: [
                    "draft": buildEmailCreateObject(
                        draft: draft, mailboxID: draftsMailbox.id, fromAddress: sender, isDraft: true, attachments: attachments
                    )
                ])
            }
            guard let createdMeta = setResult.created?["draft"],
                  let createdID = createdMeta["id"]?.stringValue
            else {
                throw JMAPError.invalidResponse
            }
            let saved = staging.finish(attempt, of: draft, as: createdID, threadID: createdMeta["threadId"]?.stringValue)
            let cachedDraftHeader = Self.draftHeader(
                saved, id: createdID, folderID: draftsMailbox.id, from: sender.toCorrespondent(), date: now()
            )
            lock.withLock {
                if var existingDrafts = headersByFolderID[draftsMailbox.id] {
                    existingDrafts.removeAll { $0.id == createdID }
                    existingDrafts.insert(cachedDraftHeader, at: 0)
                    headersByFolderID[draftsMailbox.id] = existingDrafts
                }
            }
            // The server is already done, so a failed cache write must not fail the save. The next try would
            // store the draft twice.
            try? await store?.upsertHeaders(
                [cachedDraftHeader],
                blobIDsByMessageID: [:],
                serverReceivedAtByMessageID: [:],
                accountID: account.id,
                pruneFolderID: nil,
                pruneStrictlyNewerThanServerReceivedAt: nil
            )
            // Remove the superseded remote draft separately; cleanup failure must not lose the new remoteID.
            if let earlierID = attempt.versionID, earlierID != createdID,
               let place = try? await removeServerDraft(earlierID, session: session, accountId: accountId), place == .gone {
                staging.earlierVersionWasGone(attempt)
            }
            broadcast(.folderRefreshed(folderID: draftsMailbox.id))
            return saved
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Returns the newest text of a draft, reading and staging the server's version when none is staged.
    ///
    /// Unsaved text is returned as it is. An unchanged copy is only returned after the server has confirmed that
    /// its version still is a draft, or when the server cannot be asked. Throws when a draft listed in Drafts has
    /// been changed, sent or deleted by another app, so that no caller falls back to the cached older text.
    public func draft(for messageID: String) async throws -> Draft? {
        let staging = staging
        let copy = staging.draft(for: messageID)
        if let copy, copy.isUnsaved { return copy.text }
        guard let (session, accountId) = try? await requireConnectedSession() else { return copy?.text }
        var isListed = copy != nil && messageID != copy?.text.id
        if !isListed, let draftsMailbox {
            isListed = await cachedMessageHeader(messageID: messageID, folderID: draftsMailbox.id) != nil
        }

        do {
            let current: JMAPEmail?
            do {
                current = try await currentDraft(
                    copy?.text.remoteID ?? messageID, withText: copy == nil, session: session, accountId: accountId
                )
            } catch let error as JMAPError where copy != nil {
                recordSyncFailure(error)
                return copy?.text
            }
            guard let email = current else {
                if isListed { throw JMAPError.draftChangedElsewhere.asMailBackendError() }
                return nil
            }
            // Newer text may have been staged while the server answered.
            if let copy { return staging.draft(for: copy.text.id)?.text ?? copy.text }

            let mappedBody = email.toMessageBody()
            let htmlBody: String = if let html = mappedBody.html {
                html
            } else {
                Self.escapedHTMLFromPlainText(mappedBody.plainText ?? "")
            }
            let referencedCIDs = Self.referencedContentIDs(inHTML: htmlBody)
            let draftLocalID = UUID().uuidString
            var stagedAttachments: [JMAPDraftStaging.File] = []
            for attachment in mappedBody.attachments {
                guard let blobId = attachment.resource, !blobId.isEmpty else {
                    throw JMAPError.invalidDownloadURL
                }
                let bytes = try await client.downloadBlob(
                    session: session,
                    accountId: accountId,
                    blobId: blobId,
                    name: attachment.name,
                    mimeType: attachment.mimeType
                )
                // Only stage a part as inline when the editable HTML actually references its
                // normalized Content-ID; unreferenced attachment CIDs stay regular attachments.
                let inlineCID: String? = if let cid = attachment.contentID,
                                            !cid.isEmpty,
                                            referencedCIDs.contains(Self.normalizedContentID(cid)) {
                    cid
                } else {
                    nil
                }
                let stagedID = inlineCID != nil
                    ? "jmap-cid-\(UUID().uuidString)"
                    : "jmap-att-\(UUID().uuidString)"
                stagedAttachments.append(
                    JMAPDraftStaging.File(
                        id: stagedID,
                        draftID: draftLocalID,
                        filename: attachment.name,
                        mimeType: attachment.mimeType,
                        data: bytes,
                        contentID: inlineCID,
                        uploadedBlobID: blobId
                    )
                )
            }

            let matchedIdentityID = await resolveIdentityID(
                forFromAddress: email.from?.first,
                session: session,
                accountId: accountId
            )
            let reconstructed = Draft(
                id: draftLocalID,
                remoteID: email.id,
                identityID: matchedIdentityID,
                threadID: email.threadId,
                inReplyToMessageID: email.inReplyTo?.first,
                to: (email.to ?? []).map { $0.toCorrespondent() },
                cc: (email.cc ?? []).map { $0.toCorrespondent() },
                bcc: (email.bcc ?? []).map { $0.toCorrespondent() },
                subject: email.subject ?? "",
                htmlBody: htmlBody,
                attachmentIDs: stagedAttachments.map(\.id)
            )
            return staging.open(reconstructed, files: stagedAttachments, at: now())
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Source-scoped draft lookup validating account ownership before returning or restoring a staged draft.
    public func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
        try validateSource(sourceID)
        return try await draft(for: messageID)
    }

    /// Read-only access to locally staged canonical draft attachments without performing network I/O.
    public func localDraftAttachments(for draft: Draft) async throws -> [MIMEMessageAttachment] {
        try staging.files(of: draft).map { file in
            MIMEMessageAttachment(
                id: file.id,
                filename: file.filename,
                mimeType: file.mimeType,
                data: file.data,
                isInline: file.contentID != nil,
                contentID: file.contentID
            )
        }
    }

    /// Source-scoped read-only access to locally staged canonical draft attachments.
    public func localDraftAttachments(for draft: Draft, sourceID: MailSourceID) async throws -> [MIMEMessageAttachment] {
        try validateSource(sourceID)
        return try await localDraftAttachments(for: draft)
    }

    /// Discards a draft by its local ID, or by the ID of its email, together with its version on the server.
    public func discard(draftID: String) async throws {
        let staged = staging.draft(for: draftID)?.text
        let isEmailID = UUID(uuidString: draftID) == nil || lock.withLock { emailsByID[draftID] != nil }
        try await discard(
            draftID: staged?.id ?? draftID,
            confirmedRemoteID: staged == nil && isEmailID ? draftID : staged?.remoteID,
            sourceID: nil
        )
    }

    /// Discards only the server revision this composer confirmed, even if another editor has saved a newer one.
    ///
    /// If another app has replaced, sent or deleted that revision, only the text on this device is removed.
    public func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
        if let sourceID { try validateSource(sourceID) }
        let staging = staging
        let revision = staging.revisions(of: [draftID])[draftID]
        let versionID = try staging.versionToDiscard(
            draftID, confirmedID: confirmedRemoteID?.isEmpty == true ? nil : confirmedRemoteID
        )
        if let versionID {
            let (session, accountId) = try await requireConnectedSession()
            do {
                try await removeServerDraft(versionID, session: session, accountId: accountId)
            } catch let error as JMAPError {
                recordSyncFailure(error)
                throw error.asMailBackendError()
            }
        }
        // Another editor may have staged newer text while the server worked. That text stays.
        staging.forget(draftID, revision: revision)
        refreshDraftsList()
    }

    /// Removes an earlier version of a draft from the server after a discard, save or send.
    ///
    /// Another client that sends the draft moves the same email ID from Drafts to Sent and clears `$draft`.
    /// Such an email is kept without an error, and its cached rows follow it.
    /// - Returns: `nil` when Brev removed the email. Otherwise where it already was. An email that is not marked
    ///   as a draft stays in Drafts.
    @discardableResult
    private func removeServerDraft(
        _ remoteID: String,
        session: JMAPSession,
        accountId: String
    ) async throws -> JMAPDraftStaging.Place? {
        let draftsMailbox = draftsMailbox
        let result = try await client.removeEmails(session: session, accountId: accountId, ids: [remoteID]) {
            $0.keywords["$draft"] == true && Self.place(of: $0, draftsMailbox: draftsMailbox) == .drafts ? .destroy : .keep
        }
        // The server is already done, so a failed cache write must not fail the caller.
        try? await cache(result)
        if let failure = result.failure { throw failure }
        if result.missingIDs.contains(remoteID) { return .gone }
        return result.kept.first.map { Self.place(of: $0, draftsMailbox: draftsMailbox) }
    }

    /// Source-scoped draft discard validating account ownership.
    public func discard(draftID: String, sourceID: MailSourceID) async throws {
        try validateSource(sourceID)
        try await discard(draftID: draftID)
    }

    /// Sends a draft using `Identity/get` + batched `Email/set` + `EmailSubmission/set`, moving the sent copy to Sent
    /// (or Scheduled when scheduling server-side delivery via RFC 4865 `FUTURERELEASE`).
    ///
    /// When `draft.scheduledFor` is in the future, validates both `maxDelayedSend` and the `FUTURERELEASE`
    /// submission extension and requests delayed release via `envelope.mailFrom.parameters.HOLDUNTIL` (omitting
    /// server-set `sendAt`/`undoStatus` per RFC 8621 §7) so the JMAP server itself delivers the email while Brev is closed.
    /// Keeps any previously saved draft intact until submission succeeds so retries never lose the draft,
    /// and reports post-delivery cleanup issues as non-fatal `SendResultWarning` entries.
    ///
    /// The first send stops when that saved draft is no longer on the server as a draft, since another app may have
    /// sent it, or when another window has saved or sent the draft since. Sending once more goes through.
    public func send(draft: Draft) async throws -> SendResult {
        let allRecipients = (draft.to + draft.cc + draft.bcc)
            .map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !allRecipients.isEmpty else {
            throw DraftValidationError.missingRecipients
        }

        let (session, accountId) = try await requireConnectedSession()
        let scheduledSendDate: Date?
        if let requestedDate = draft.scheduledFor {
            guard requestedDate.timeIntervalSince1970.isFinite else {
                throw JMAPError.invalidScheduledSendDate.asMailBackendError()
            }
            let delaySeconds = requestedDate.timeIntervalSince(now())
            if delaySeconds > 0 {
                let maxDelayedSend = session.maxDelayedSend(forAccountID: accountId)
                guard maxDelayedSend > 0, session.supportsFutureRelease(forAccountID: accountId) else {
                    throw JMAPError.delayedSendUnsupported.asMailBackendError()
                }
                guard delaySeconds <= Double(maxDelayedSend) else {
                    throw JMAPError.delayedSendExceedsLimit(maxSeconds: maxDelayedSend).asMailBackendError()
                }
                scheduledSendDate = requestedDate
            } else {
                // Due or past scheduled timestamps send immediately.
                scheduledSendDate = nil
            }
        } else {
            scheduledSendDate = nil
        }

        let (draftsMailbox, sentMailbox, scheduledMailbox) = lock.withLock {
            (
                mailboxesByID.values.first(where: { $0.folderRole == .drafts }),
                mailboxesByID.values.first(where: { $0.folderRole == .sent }),
                mailboxesByID.values.first(where: { $0.folderRole == .scheduled })
            )
        }
        guard let targetSentMailbox = sentMailbox ?? draftsMailbox else {
            throw JMAPError.missingSentMailbox.asMailBackendError()
        }
        let destinationMailbox = (scheduledSendDate != nil ? scheduledMailbox : nil) ?? targetSentMailbox
        let stagingMailboxID = draftsMailbox?.id ?? destinationMailbox.id

        let staging = staging
        _ = try staging.files(draft.attachmentIDs)
        let attempt = staging.begin(draft, at: now())
        do {
            if let versionID = attempt.versionID {
                _ = try await currentDraft(versionID, withText: false, session: session, accountId: accountId)
            }
            guard !staging.stops(attempt) else { throw JMAPError.draftMayBeSent.asMailBackendError() }
            let sender = try await sender(for: draft, isForSending: true)
            guard let identityID = sender.identityID else { throw JMAPError.missingIdentity }
            var onSuccessPatch: [String: JMAPJSONValue] = [
                "keywords/$draft": .null,
                "keywords/$seen": .bool(true)
            ]
            if stagingMailboxID != destinationMailbox.id {
                onSuccessPatch["mailboxIds/\(stagingMailboxID)"] = .null
                onSuccessPatch["mailboxIds/\(destinationMailbox.id)"] = .bool(true)
            }

            let successPatch = onSuccessPatch
            let (emailSet, _, _, onSuccessUpdateFailed) = try await withUploadedFiles(
                of: draft, in: staging, session: session, accountId: accountId
            ) { attachments in
                try await client.createAndSubmitEmail(
                    session: session,
                    accountId: accountId,
                    creationID: "draft",
                    emailObject: buildEmailCreateObject(
                        draft: draft,
                        mailboxID: stagingMailboxID,
                        fromAddress: sender.address,
                        isDraft: true,
                        attachments: attachments
                    ),
                    identityId: identityID,
                    mailFrom: sender.address.email,
                    rcptTo: allRecipients,
                    sendAt: scheduledSendDate,
                    onSuccessUpdateEmail: successPatch
                )
            }
            let sentMessageID = emailSet.created?["draft"]?["id"]?.stringValue
            var warnings: [SendResultWarning] = []
            if onSuccessUpdateFailed {
                warnings.append(.sentCopyAppendFailed)
            }

            // Remove the prior saved draft only AFTER submission is confirmed.
            // Never turn a post-delivery cleanup error into a failed send.
            if let earlierID = attempt.versionID, earlierID != sentMessageID {
                do {
                    let place = try await removeServerDraft(earlierID, session: session, accountId: accountId)
                    if place == .drafts { warnings.append(.remoteDraftCleanupFailed) }
                } catch {
                    warnings.append(.remoteDraftCleanupFailed)
                }
            }

            staging.sent(attempt)
            refreshDraftsList()
            if destinationMailbox.id != draftsMailbox?.id {
                broadcast(.folderRefreshed(folderID: destinationMailbox.id))
            }
            return SendResult(
                sentMessageID: sentMessageID,
                scheduledFor: scheduledSendDate,
                warnings: warnings
            )
        } catch {
            // Nobody wrote a read receipt, and the message still offers to send one. It is not a draft to keep.
            if draft.readReceiptResponse != nil { staging.forget(attempt.draftID, revision: attempt.revision) }
            refreshDraftsList()
            guard let error = error as? JMAPError else { throw error }
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    // MARK: - Aliases & Signatures

    /// Lists server-side sending identities mapped to `ServerAlias`, without those for a whole domain.
    public func listAliases() async throws -> [ServerAlias] {
        let identities: [JMAPIdentity]
        do {
            identities = try await loadIdentities()
        } catch let error as JMAPError {
            throw error.asMailBackendError()
        }
        return serverAliases(in: identities)
    }

    private func serverAliases(in identities: [JMAPIdentity]) -> [ServerAlias] {
        let defaultID = (ownIdentity(in: identities) ?? identities.first { !$0.isForDomain })?.id
        return identities.filter { !$0.isForDomain }.map { identity in
            ServerAlias(
                id: identity.id,
                email: identity.email,
                displayName: identity.name.isEmpty ? nil : identity.name,
                isDefault: identity.id == defaultID
            )
        }
    }

    private var quickReplySenders: QuickReplySenders? {
        let cached = lock.withLock { () -> [JMAPIdentity] in
            guard isConnected, let session, let primaryAccountID,
                  session.supportsSubmission(forAccountID: primaryAccountID) else { return [] }
            return identities
        }
        let aliases = serverAliases(in: cached)
        let hasOwnIdentity = ownIdentity(in: cached) != nil
        guard hasOwnIdentity || !aliases.isEmpty else { return nil }
        return QuickReplySenders(aliases: aliases, fallback: hasOwnIdentity ? nil : aliases.first)
    }

    /// The first identity with an address of its own, when none is for the account's own address.
    public func fallbackIdentityID() async -> String? {
        guard let identities = try? await loadIdentities(), ownIdentity(in: identities) == nil else { return nil }
        return identities.first { !$0.isForDomain }?.id
    }

    /// Lists server-side identity signatures mapped to `ServerSignature`.
    public func listServerSignatures() async throws -> [ServerSignature] {
        let identities: [JMAPIdentity]
        do {
            identities = try await loadIdentities()
        } catch let error as JMAPError {
            throw error.asMailBackendError()
        }
        return identities.compactMap { identity in
            let body = identity.htmlSignature.isEmpty ? identity.textSignature : identity.htmlSignature
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let name = identity.name.isEmpty ? identity.email : identity.name
            return ServerSignature(
                id: identity.id,
                name: name,
                body: body,
                isDefault: identity.email.caseInsensitiveCompare(account.emailAddress) == .orderedSame
            )
        }
    }

    // MARK: - Search

    /// Runs server-side structured RFC 8621 `Email/query` search (or local cache-only search when requested).
    public func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        if query.execution == .cacheOnly {
            if let store {
                return try await store.searchCachedHeaders(accountID: account.id, query: query)
            }
            let allCached = lock.withLock { headersByFolderID.values.flatMap { $0 } }
            var seen: Set<String> = []
            return allCached
                .filter { seen.insert($0.id).inserted && query.matches($0) }
                .sorted { $0.date > $1.date }
        }
        let (session, accountId) = try await requireConnectedSession()
        let filter = Self.buildSearchFilter(for: query)
        let pageLimit = max(1, min(500, session.maxObjectsInGet ?? 500))
        let fallbackFolderID = query.folderID ?? lock.withLock {
            mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.id
        } ?? ""
        do {
            var position = 0
            var seenIDs: Set<String> = []
            var headers: [MessageHeader] = []
            while headers.count < Self.maxSearchResults {
                try Task.checkCancellation()
                let (queryResponse, getResponse) = try await client.queryAndGetEmails(
                    session: session,
                    accountId: accountId,
                    filter: filter,
                    position: position,
                    limit: min(pageLimit, Self.maxSearchResults - headers.count)
                )
                guard !queryResponse.ids.isEmpty else { break }
                let byID = Dictionary(uniqueKeysWithValues: getResponse.list.map { ($0.id, $0) })
                var addedOnPage = 0
                for id in queryResponse.ids where seenIDs.insert(id).inserted {
                    addedOnPage += 1
                    guard let email = byID[id] else { continue }
                    let folderID = query.folderID ?? shownFolderID(among: email.mailboxIds) ?? fallbackFolderID
                    headers.append(email.toMessageHeader(folderID: folderID))
                }
                let nextPosition = queryResponse.position + queryResponse.ids.count
                // Guard against buggy servers that ignore `position` or repeat pages forever.
                guard nextPosition > position, addedOnPage > 0 else { break }
                position = nextPosition
                if let total = queryResponse.total, position >= total {
                    break
                }
            }
            return headers
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// The mailbox a message is shown in when it is in several: Inbox first, then the user's own, always the same one.
    private func shownFolderID(among mailboxIDs: [String: Bool]) -> String? {
        let roles = lock.withLock { mailboxesByID.mapValues(\.folderRole) }
        func rank(_ id: String) -> Int {
            switch roles[id] {
            case .inbox: 0
            case .custom: 1
            case .allMail, .starred, nil: 3
            default: 2
            }
        }
        return mailboxIDs.filter(\.value).keys.min { (rank($0), $0) < (rank($1), $1) }
    }

    /// Builds an RFC 8621 §4.4.1 `FilterCondition` / `FilterOperator` JSON dictionary from `SearchQuery`.
    public static func buildSearchFilter(for query: SearchQuery) -> [String: JMAPJSONValue] {
        var condition: [String: JMAPJSONValue] = [:]
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty {
            condition["text"] = .string(trimmedText)
        }
        if let from = query.from?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
            condition["from"] = .string(from)
        }
        if let to = query.to?.trimmingCharacters(in: .whitespacesAndNewlines), !to.isEmpty {
            condition["to"] = .string(to)
        }
        if let subject = query.subject?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty {
            condition["subject"] = .string(subject)
        }
        if let hasAttachments = query.hasAttachments {
            condition["hasAttachment"] = .bool(hasAttachments)
        }
        if let dateRange = query.dateRange {
            condition["after"] = .string(JMAPDateCoding.formatUTC(dateRange.lowerBound))
            condition["before"] = .string(JMAPDateCoding.formatUTC(dateRange.upperBound))
        }
        if let isUnread = query.isUnread {
            if isUnread {
                condition["notKeyword"] = .string("$seen")
            } else {
                condition["hasKeyword"] = .string("$seen")
            }
        }
        var extraClauses: [[String: JMAPJSONValue]] = []
        if let isFlagged = query.isFlagged {
            let flagKey = isFlagged ? "hasKeyword" : "notKeyword"
            if condition[flagKey] == nil {
                condition[flagKey] = .string("$flagged")
            } else {
                extraClauses.append([flagKey: .string("$flagged")])
            }
        }
        if let folderID = query.folderID {
            condition["inMailbox"] = .string(folderID)
        } else if let folderIDs = query.folderIDs, !folderIDs.isEmpty {
            if folderIDs.count == 1, let single = folderIDs.first {
                condition["inMailbox"] = .string(single)
            } else {
                extraClauses.append([
                    "operator": .string("OR"),
                    "conditions": .array(folderIDs.sorted().map { .object(["inMailbox": .string($0)]) })
                ])
            }
        }

        if extraClauses.isEmpty {
            return condition
        }
        var allConditions: [JMAPJSONValue] = []
        if !condition.isEmpty {
            allConditions.append(.object(condition))
        }
        allConditions.append(contentsOf: extraClauses.map { .object($0) })
        return [
            "operator": .string("AND"),
            "conditions": .array(allConditions)
        ]
    }

    // MARK: - Calendar (Capability-Gated)

    /// JMAP Mail does not implement server-side ICS rendering; views fall back to local parsing.
    public func calendarEvent(from _: String) async throws -> CalendarEvent {
        throw MailBackendError.notSupported(.serverSideIcsRender)
    }

    /// JMAP Mail does not implement server-side calendar replies; views fall back to iMIP REPLY.
    public func replyToCalendarInvite(messageID _: String, response _: AttendeeState) async throws {
        throw MailBackendError.notSupported(.serverSideCalendarReply)
    }

    // MARK: - Cached Reads & Extension Services

    /// Returns cached headers for `folder` without performing any network request.
    public func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try validateSource(sourceID)
        let rows = deviceOnlyHeaders(in: folder)
        if let store {
            return try await rows + store.headers(accountID: account.id, folderID: folder.id, limit: nil, since: nil)
        }
        return rows + lock.withLock { headersByFolderID[folder.id] ?? [] }
    }

    /// IDs of the rows loaded in memory for `folderID`. The rows on disk can include pages not loaded yet.
    func loadedMessageIDs(in folderID: Folder.ID) -> [MessageHeader.ID] {
        lock.withLock { (headersByFolderID[folderID] ?? []).map(\.id) }
    }

    /// Returns at most `limit` newest locally cached headers in `folder` (optionally on or after `since`)
    /// without connecting or performing network I/O (`BoundedCachedHeaderProviding`).
    public func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader] {
        try validateSource(sourceID)
        guard limit > 0 else { return [] }
        try Task.checkCancellation()
        let rows = deviceOnlyHeaders(in: folder)
        let inMemory: [MessageHeader]
        if let store {
            let cached = try await store.headers(accountID: account.id, folderID: folder.id, limit: limit, since: since)
            guard !rows.isEmpty else { return cached }
            inMemory = rows + cached
        } else {
            inMemory = rows + lock.withLock { headersByFolderID[folder.id] ?? [] }
        }
        let filtered: [MessageHeader] = if let since {
            inMemory.filter { $0.date >= since }
        } else {
            inMemory
        }
        let sorted = filtered.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id < rhs.id
        }
        return Array(sorted.prefix(limit))
    }

    /// Returns one cached header without performing any network request.
    public func cachedMessageHeader(messageID: MessageHeader.ID, folderID: Folder.ID) async -> MessageHeader? {
        if let inMemory = lock.withLock({ headersByFolderID[folderID]?.first(where: { $0.id == messageID }) }) {
            return inMemory
        }
        if let draftsMailbox, draftsMailbox.id == folderID,
           let row = deviceOnlyHeaders(in: draftsMailbox.toFolder()).first(where: { $0.id == messageID }) {
            return row
        }
        return try? await store?.header(accountID: account.id, folderID: folderID, messageID: messageID)
    }

    /// Returns the cached headers for `messageIDs` with one store read, without performing any network request.
    public func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader] {
        var missing = Set(messageIDs)
        var found: [MessageHeader.ID: MessageHeader] = [:]
        func add(_ headers: [MessageHeader]) {
            for header in headers where missing.remove(header.id) != nil {
                found[header.id] = header
            }
        }
        add(lock.withLock { headersByFolderID[folderID] ?? [] })
        if !missing.isEmpty, let draftsMailbox, draftsMailbox.id == folderID {
            add(deviceOnlyHeaders(in: draftsMailbox.toFolder()))
        }
        if !missing.isEmpty, let store {
            await add((try? store.headers(accountID: account.id, folderID: folderID, ids: missing)) ?? [])
        }
        return found
    }

    /// Returns Inbox message IDs observed as genuine fresh deliveries at or after `since`.
    public func freshDeliveryMessageIDs(since: Date) async -> Set<MessageHeader.ID> {
        lock.withLock {
            Set(freshDeliveryTimestamps.compactMap { id, arrivedAt in
                arrivedAt >= since ? id : nil
            })
        }
    }

    /// Returns a locally cached body without performing any network request.
    public func cachedBody(for messageID: MessageHeader.ID, sourceID: MailSourceID?) async -> MessageBody? {
        if let sourceID, sourceID.accountID != account.id {
            return nil
        }
        if let body = deviceOnlyBody(for: messageID) { return body }
        if let cached = lock.withLock({ bodiesByID.value(for: messageID) }) {
            return cached
        }
        guard let persisted = try? await store?.body(accountID: account.id, messageID: messageID) else {
            return nil
        }
        lock.withLock {
            bodiesByID.insert(persisted, for: messageID)
        }
        return persisted
    }

    /// Returns cached `List-Unsubscribe` options without performing any network request.
    public func cachedListUnsubscribe(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> ListUnsubscribeOptions? {
        await cachedBody(for: messageID, sourceID: sourceID)?.listUnsubscribe
    }

    /// Returns cached bulk-precedence status without performing any network request.
    public func cachedIsBulkPrecedence(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> Bool {
        await cachedBody(for: messageID, sourceID: sourceID)?.isBulkPrecedence ?? false
    }

    /// Resolves a source-owned conversation from cached headers sharing `anchor.header.threadID`, without network I/O.
    public func cachedConversation(
        around anchor: ConversationMember,
        includeSpamAndTrash: Bool
    ) async throws -> ConversationSnapshot {
        guard anchor.sourceID.accountID == account.id, anchor.sourceID.mailboxID == account.id else {
            throw ConversationLookupError.foreignSource
        }
        await ensureHydratedFromStore()
        let excludedFolderIDs: Set<String> = if includeSpamAndTrash {
            []
        } else {
            lock.withLock {
                Set(
                    mailboxesByID.values
                        .filter { $0.folderRole == .spam || $0.folderRole == .trash }
                        .map(\.id)
                )
            }
        }
        let threadID = anchor.header.threadID.isEmpty ? anchor.header.id : anchor.header.threadID
        let candidates: [MessageHeader]
        if let store {
            candidates = try await store.conversationHeaders(accountID: account.id, threadID: threadID)
        } else {
            candidates = lock.withLock {
                headersByFolderID.values.flatMap { $0 }.filter { header in
                    let candidateThread = header.threadID.isEmpty ? header.id : header.threadID
                    return candidateThread == threadID
                }
            }
        }

        // Deduplicate multi-folder memberships per message ID while honoring spam/trash exclusion
        // and preferring the anchor's folder when a message belongs to multiple mailboxes.
        var chosenByMessageID: [String: MessageHeader] = [:]
        for candidate in candidates {
            if candidate.id == anchor.header.id { continue }
            if !includeSpamAndTrash, excludedFolderIDs.contains(candidate.folderID) { continue }
            if let existing = chosenByMessageID[candidate.id] {
                if candidate.folderID == anchor.header.folderID && existing.folderID != anchor.header.folderID {
                    chosenByMessageID[candidate.id] = candidate
                }
            } else {
                chosenByMessageID[candidate.id] = candidate
            }
        }

        var members: [ConversationMember] = [anchor]
        for header in chosenByMessageID.values {
            members.append(
                ConversationMember(
                    sourceID: anchor.sourceID,
                    header: header
                )
            )
        }

        return try ConversationSnapshot(
            anchor: anchor.location,
            members: members,
            coverage: .cached,
            excludedFolderIDs: Array(excludedFolderIDs)
        )
    }

    // MARK: - Server-Side Scheduled Send (`ScheduledSendManaging`)

    /// Server-side RFC 8621 `sendAt` submissions are held and delivered by the JMAP server even
    /// when Brev is closed, so no local client-side delivery queue blocks app quit.
    public func pendingScheduledSends() -> [PendingScheduledSend] {
        []
    }

    /// No-op: RFC 8621 delayed sends are delivered directly by the JMAP server at `sendAt`.
    public func deliverDueScheduledSends() async {}

    /// Runs a bounded incremental sync for background refresh.
    public func refreshMailbox(for _: MailSourceID) async throws {
        await ensureHydratedFromStore()
        _ = try await requireConnectedSession()
        let inboxFolder = lock.withLock {
            mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.toFolder()
        }
        do {
            let didFullRefresh = try await performDeltaSync(fallbackFolder: inboxFolder)
            if !didFullRefresh, let inboxFolder, await !hasCachedHeaders(in: inboxFolder.id) {
                _ = try await fetchMessagesPage(in: inboxFolder, pageToken: nil)
            }
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Reports current JMAP connection and sync health for Settings diagnostics.
    public func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth {
        await ensureHydratedFromStore()
        let persistedCount = try? await store?.cachedMessageCount(accountID: account.id)
        let persistedBytes = try? await store?.cacheSizeBytes(accountID: account.id)
        return lock.withLock {
            let state: SyncHealthState
            if lastSyncRequiresReauth {
                state = .authenticationRequired
            } else if lastSyncError != nil {
                state = .providerError
            } else if isConnected {
                state = .healthy
            } else {
                state = .offline
            }
            let cachedCount = persistedCount ?? emailsByID.count
            return AccountSyncHealth(
                sourceID: sourceID,
                state: state,
                lastSuccessfulSyncAt: lastSuccessfulSyncAt,
                lastErrorDescription: lastSyncError,
                indexStatus: .ready(messageCount: cachedCount),
                cacheSizeBytes: persistedBytes ?? 0,
                pendingMutationCount: 0
            )
        }
    }

    // MARK: - Live Updates (EventSource SSE)

    /// Returns a multiplexed stream of coarse `MailEvent` notifications backed by RFC 8620 §7.3 `EventSource`.
    public func subscribeToChanges() -> AsyncStream<MailEvent> {
        let token = UUID()
        return AsyncStream { continuation in
            lock.withLock {
                subscribers[token] = continuation
            }
            startEventSourceIfNeeded()
            continuation.onTermination = { [weak self] _ in
                self?.removeSubscriber(token)
            }
        }
    }

    // MARK: - Internal Helpers

    private func requireConnectedSession() async throws -> (JMAPSession, String) {
        enum Resolution {
            case ready(JMAPSession, String)
            case pending(Task<Void, Never>)
            case discover(UUID)
        }

        let resolution: Resolution = try lock.withLock {
            guard isConnected else {
                throw MailBackendError.notConnected
            }
            if let session, let primaryAccountID {
                return .ready(session, primaryAccountID)
            }
            if let task = initialConnectTask {
                return .pending(task)
            }
            return .discover(connectionGeneration)
        }

        switch resolution {
        case .ready(let session, let primaryAccountID):
            return (session, primaryAccountID)
        case .pending(let task):
            await task.value
            if let ready = lock.withLock({ () -> (JMAPSession, String)? in
                guard isConnected, let session, let primaryAccountID else { return nil }
                return (session, primaryAccountID)
            }) {
                return ready
            }
            let generation = try lock.withLock { () -> UUID in
                guard isConnected else { throw MailBackendError.notConnected }
                return connectionGeneration
            }
            return try await discoverSessionOnDemand(expectedGeneration: generation)
        case .discover(let generation):
            return try await discoverSessionOnDemand(expectedGeneration: generation)
        }
    }

    private func discoverSessionOnDemand(expectedGeneration: UUID) async throws -> (JMAPSession, String) {
        do {
            try await discoverSessionAndFinishConnect(expectedGeneration: expectedGeneration)
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        } catch let error as MailBackendError {
            throw error
        } catch {
            throw MailBackendError.network(underlying: JMAPError.networkFailure.localizedDescription)
        }
        return try lock.withLock {
            guard isConnected, let session, let primaryAccountID else {
                throw MailBackendError.notConnected
            }
            return (session, primaryAccountID)
        }
    }

    private func validateSource(_ sourceID: MailSourceID) throws {
        guard sourceID.accountID == account.id else {
            throw MailBackendError.notFound(id: sourceID.accountID)
        }
    }

    private func fetchMessagesPage(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        let (session, accountId) = try await requireConnectedSession()
        let position = pageToken.flatMap(Int.init) ?? 0
        // The server refuses to return more messages than this in one answer.
        let pageSize = max(1, min(Self.pageSize, session.maxObjectsInGet ?? Self.pageSize))
        do {
            let (query, get) = try await client.queryAndGetEmails(
                session: session,
                accountId: accountId,
                filter: ["inMailbox": .string(folder.id)],
                position: position,
                limit: pageSize
            )
            let byID = Dictionary(uniqueKeysWithValues: get.list.map { ($0.id, $0) })
            let headers = query.ids.compactMap { id -> MessageHeader? in
                byID[id]?.toMessageHeader(folderID: folder.id)
            }
            let nextOffset = query.position + query.ids.count
            let nextToken: String?
            if let total = query.total {
                nextToken = nextOffset < total ? String(nextOffset) : nil
            } else {
                nextToken = query.ids.count >= pageSize ? String(nextOffset) : nil
            }
            let blobIDsByMessageID = Dictionary(
                uniqueKeysWithValues: get.list.compactMap { email -> (String, String)? in
                    guard let blobId = email.blobId, !blobId.isEmpty else { return nil }
                    return (email.id, blobId)
                }
            )
            let serverReceivedAtByMessageID = Dictionary(
                uniqueKeysWithValues: get.list.compactMap { email -> (String, Date)? in
                    guard let received = email.receivedAt.flatMap(JMAPDateCoding.parse) else { return nil }
                    return (email.id, received)
                }
            )
            // The rows go to disk before the state they belong to, so a failed write cannot leave a state
            // whose rows are missing.
            if position == 0, nextToken == nil {
                try await store?.replaceFolderHeaders(
                    headers,
                    blobIDsByMessageID: blobIDsByMessageID,
                    serverReceivedAtByMessageID: serverReceivedAtByMessageID,
                    accountID: account.id,
                    folderID: folder.id
                )
            } else if position == 0 {
                // Only prune rows strictly newer than page 0's oldest server `receivedAt`
                // (matching `Email/query`'s `receivedAt DESC` order) so ties and page 1+ rows
                // or messages whose `sentAt` differs from `receivedAt` are never evicted.
                let pruneCutoff: Date? = serverReceivedAtByMessageID.count == get.list.count
                    ? serverReceivedAtByMessageID.values.min()
                    : nil
                try await store?.upsertHeaders(
                    headers,
                    blobIDsByMessageID: blobIDsByMessageID,
                    serverReceivedAtByMessageID: serverReceivedAtByMessageID,
                    accountID: account.id,
                    pruneFolderID: pruneCutoff == nil ? nil : folder.id,
                    pruneStrictlyNewerThanServerReceivedAt: pruneCutoff
                )
            } else {
                try await store?.upsertHeaders(
                    headers,
                    blobIDsByMessageID: blobIDsByMessageID,
                    serverReceivedAtByMessageID: serverReceivedAtByMessageID,
                    accountID: account.id,
                    pruneFolderID: nil,
                    pruneStrictlyNewerThanServerReceivedAt: nil
                )
            }
            let timestamp = now()
            lock.withLock {
                // Seed the reconciled emailState only when establishing the initial baseline
                // (or immediately after full invalidation); never advance an existing delta cursor
                // on a single-folder page read.
                if position == 0, emailState == nil, !get.state.isEmpty {
                    emailState = get.state
                }
                for email in get.list {
                    emailsByID[email.id] = email
                }
                if position == 0 {
                    headersByFolderID[folder.id] = headers
                } else {
                    var existing = headersByFolderID[folder.id] ?? []
                    let existingIDs = Set(existing.map(\.id))
                    existing.append(contentsOf: headers.filter { !existingIDs.contains($0.id) })
                    headersByFolderID[folder.id] = existing
                }
                lastSuccessfulSyncAt = timestamp
                lastSyncError = nil
                lastSyncRequiresReauth = false
            }
            seeDrafts(get.list)
            try await persistAccountState()
            return (headers, nextToken)
        } catch let error as JMAPError {
            recordSyncFailure(error)
            throw error.asMailBackendError()
        }
    }

    /// Performs incremental `Mailbox/changes` + `Email/changes` delta sync.
    /// Returns `true` when a full refresh fallback ran (e.g. after `cannotCalculateChanges`).
    ///
    /// Only one sync runs at a time. A refresh and an `EventSource` update that started from the same state
    /// could otherwise finish in the wrong order and put older rows and an older state back.
    @discardableResult
    private func performDeltaSync(fallbackFolder: Folder?) async throws -> Bool {
        let (session, accountId) = try await requireConnectedSession()
        return try await deltaSyncQueue.run {
            try await self.runDeltaSync(fallbackFolder: fallbackFolder, session: session, accountId: accountId)
        }
    }

    /// Rows and the state they belong to are stored together before either is used in memory. After a failed
    /// write, the next sync then asks for the same changes again and sends their events.
    private func runDeltaSync(fallbackFolder: Folder?, session: JMAPSession, accountId: String) async throws -> Bool {
        let (priorMailboxState, priorEmailState) = lock.withLock { (mailboxState, emailState) }

        var fellBackToFull = false
        let maxChangePages = 50

        // 1. Mailbox delta sync.
        let getBatchLimit = max(1, min(500, session.maxObjectsInGet ?? 500))
        if let initialMailboxState = priorMailboxState, !initialMailboxState.isEmpty {
            do {
                var sinceState = initialMailboxState
                for _ in 0 ..< maxChangePages {
                    let mbChanges = try await client.mailboxChanges(
                        session: session,
                        accountId: accountId,
                        sinceState: sinceState
                    )
                    let changedMailboxIDs = Array(Set(mbChanges.created + mbChanges.updated))
                    var fetchedMailboxes: [JMAPMailbox] = []
                    for chunk in Self.chunked(changedMailboxIDs, maxSize: getBatchLimit) {
                        let fetched = try await client.getMailboxes(
                            session: session,
                            accountId: accountId,
                            ids: chunk
                        )
                        fetchedMailboxes.append(contentsOf: fetched.list)
                    }
                    // Commit updated mailboxes and advance mailboxState only after every chunk succeeds.
                    try await store?.applyMailboxChanges(
                        accountID: account.id,
                        newMailboxState: mbChanges.newState,
                        upsertedMailboxes: fetchedMailboxes,
                        destroyedIDs: mbChanges.destroyed
                    )
                    lock.withLock {
                        for mailbox in fetchedMailboxes {
                            mailboxesByID[mailbox.id] = mailbox
                        }
                        for destroyedID in mbChanges.destroyed {
                            mailboxesByID.removeValue(forKey: destroyedID)
                            headersByFolderID.removeValue(forKey: destroyedID)
                        }
                        mailboxState = mbChanges.newState
                    }
                    guard mbChanges.hasMoreChanges, mbChanges.newState != sinceState else { break }
                    sinceState = mbChanges.newState
                }
            } catch JMAPError.cannotCalculateChanges {
                fellBackToFull = true
                try await reloadMailboxes(session: session, accountId: accountId)
            }
        } else {
            try await reloadMailboxes(session: session, accountId: accountId)
        }

        // 2. Email delta sync.
        if let initialEmailState = priorEmailState, !initialEmailState.isEmpty {
            do {
                var sinceState = initialEmailState
                for _ in 0 ..< maxChangePages {
                    let changes = try await client.emailChanges(
                        session: session,
                        accountId: accountId,
                        sinceState: sinceState
                    )
                    try await applyEmailChanges(changes, since: sinceState, session: session, accountId: accountId)
                    guard changes.hasMoreChanges, changes.newState != sinceState else { break }
                    sinceState = changes.newState
                }
            } catch JMAPError.cannotCalculateChanges {
                fellBackToFull = true
                let inbox = lock.withLock { mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.toFolder() }
                let source = MailSourceID(accountID: account.id, mailboxID: account.id)
                let priorInbox: [MessageHeader]
                if let inbox { priorInbox = try await cachedMessageHeaders(in: inbox, sourceID: source) } else { priorInbox = [] }
                // Invalidate all cached folder header lists and clear the delta cursor before rebuilding
                // so no previously cached folder retains stale state behind a newer cursor.
                try await store?.clearAllHeaders(accountID: account.id)
                lock.withLock {
                    emailState = nil
                    headersByFolderID.removeAll()
                }
                try await persistAccountState()
                let targetFolder = fallbackFolder ?? lock.withLock {
                    mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.toFolder()
                }
                if let targetFolder {
                    _ = try await fetchMessagesPage(in: targetFolder, pageToken: nil)
                }
                if let inbox, !priorInbox.isEmpty {
                    let rebuilt = try await cachedMessageHeaders(in: inbox, sourceID: source)
                    let rows = Dictionary(uniqueKeysWithValues: rebuilt.map { ($0.id, $0) })
                    let changed = priorInbox.compactMap { rows[$0.id] == $0 ? nil : $0.id }
                    lock.withLock { mutationRevisions.record(.messagesUpdated(folderID: inbox.id, messageIDs: changed)) }
                }
            }
        } else if let targetFolder = fallbackFolder ?? lock.withLock({
            mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.toFolder()
        }) {
            fellBackToFull = true
            _ = try await fetchMessagesPage(in: targetFolder, pageToken: nil)
        }

        let timestamp = now()
        lock.withLock {
            lastSuccessfulSyncAt = timestamp
            lastSyncError = nil
            lastSyncRequiresReauth = false
        }
        try await persistAccountState()
        return fellBackToFull
    }

    private func reloadMailboxes(session: JMAPSession, accountId: String) async throws {
        let all = try await client.getMailboxes(session: session, accountId: accountId)
        try await store?.replaceMailboxes(all.list, mailboxState: all.state, accountID: account.id)
        lock.withLock {
            mailboxState = all.state
            mailboxesByID = Dictionary(uniqueKeysWithValues: all.list.map { ($0.id, $0) })
        }
    }

    private func applyEmailChanges(
        _ changes: JMAPChangesResponse,
        since priorState: String,
        session: JMAPSession,
        accountId: String
    ) async throws {
        let fetchIDs = Array(Set(changes.created + changes.updated))
        let getBatchLimit = max(1, min(500, session.maxObjectsInGet ?? 500))
        var fetchedEmails: [JMAPEmail] = []
        for chunk in Self.chunked(fetchIDs, maxSize: getBatchLimit) {
            let getResponse = try await client.getEmails(
                session: session,
                accountId: accountId,
                ids: chunk,
                properties: JMAPClient.headerProperties
            )
            fetchedEmails.append(contentsOf: getResponse.list)
        }
        seeDrafts(fetchedEmails, goneIDs: changes.destroyed)

        let inboxID = lock.withLock { mailboxesByID.values.first(where: { $0.folderRole == .inbox })?.id }
        var persistedInbox: [MessageHeader] = []
        if let store, let inboxID {
            persistedInbox = try await store.headers(accountID: account.id, folderID: inboxID,
                                                     ids: Set(changes.updated).union(changes.destroyed))
        }
        let createdSet = Set(changes.created)
        let destroyedSet = Set(changes.destroyed)
        let filing = EmailFiling(fetchedEmails, goneIDs: destroyedSet)
        // The account can have been removed or replaced while the server answered.
        guard lock.withLock({ emailState == priorState }) else { throw CancellationError() }
        try await store?.applyEmailChanges(
            accountID: account.id,
            newEmailState: changes.newState,
            upsertedEmails: filing.upserts,
            destroyedIDs: changes.destroyed
        )

        let timestamp = now()
        var rows = try lock.withLock {
            guard emailState == priorState else { throw CancellationError() }
            emailState = changes.newState
            let rows = fileUnlocked(filing)
            if let inboxID {
                for id in rows.added[inboxID] ?? [] where createdSet.contains(id) {
                    freshDeliveryTimestamps[id] = timestamp
                }
            }
            return rows
        }

        // A cold process can receive deltas for rows present only in SQLite.
        if let inboxID, !persistedInbox.isEmpty {
            let previousIDs = Set(persistedInbox.map(\.id))
            rows.added[inboxID]?.removeAll { previousIDs.contains($0) }
            let fetchedIDs = Set(fetchedEmails.map(\.id))
            let current = filing.headers[inboxID] ?? [:]
            var updated = Set(rows.updated[inboxID] ?? [])
            var removed = Set(rows.removed[inboxID] ?? [])
            for prior in persistedInbox {
                if let header = current[prior.id] {
                    if prior != header { updated.insert(prior.id) }
                } else if destroyedSet.contains(prior.id) || fetchedIDs.contains(prior.id) { removed.insert(prior.id) }
            }
            if !updated.isEmpty { rows.updated[inboxID] = updated.sorted() }
            if !removed.isEmpty { rows.removed[inboxID] = removed.sorted() }
        }

        broadcast(rows)
    }

    /// Cached folder rows changed by applying emails from the server.
    private struct FolderRowChanges {
        var added: [String: [String]] = [:]
        var updated: [String: [String]] = [:]
        var removed: [String: [String]] = [:]
    }

    /// Emails from the server mapped to rows, before the cached folders are involved. Building it is most of the
    /// work of a large sync, so do that without `lock`.
    private struct EmailFiling {
        let emails: [JMAPEmail]
        let goneIDs: Set<String>
        /// The row of each email in each of its mailboxes, by folder ID and then message ID.
        private(set) var headers: [String: [String: MessageHeader]] = [:]
        private(set) var upserts: [JMAPEmailCacheUpsert] = []

        init(_ emails: [JMAPEmail], goneIDs: Set<String>) {
            self.emails = emails.map { $0.withoutBody() }
            self.goneIDs = goneIDs
            upserts.reserveCapacity(emails.count)
            for email in emails {
                let folderIDs = Set(email.mailboxIds.compactMap { $0.value ? $0.key : nil })
                let rows = Dictionary(uniqueKeysWithValues: folderIDs.map { ($0, email.toMessageHeader(folderID: $0)) })
                for (folderID, header) in rows {
                    headers[folderID, default: [:]][email.id] = header
                }
                upserts.append(
                    JMAPEmailCacheUpsert(
                        messageID: email.id,
                        blobID: email.blobId,
                        serverReceivedAt: email.receivedAt.flatMap(JMAPDateCoding.parse),
                        activeFolderIDs: folderIDs,
                        headersByFolder: rows
                    )
                )
            }
        }
    }

    /// Files each email's in-memory rows under exactly its current mailboxes, and drops the emails that are gone.
    /// Goes through each folder once. Call with `lock` held.
    private func fileUnlocked(_ filing: EmailFiling) -> FolderRowChanges {
        for id in filing.goneIDs {
            emailsByID.removeValue(forKey: id)
            bodiesByID.remove(id)
            rawSourceDataByID.remove(id)
        }
        for email in filing.emails {
            emailsByID[email.id] = email
        }
        var rows = FolderRowChanges()
        let ids = filing.emails.map(\.id)
        let affectedIDs = filing.goneIDs.union(ids)
        guard !affectedIDs.isEmpty else { return rows }
        for folderID in Set(headersByFolderID.keys).union(filing.headers.keys) {
            let current = filing.headers[folderID] ?? [:]
            // Taken out while it changes, so that the list is not copied.
            var list = headersByFolderID.removeValue(forKey: folderID) ?? []
            var updated: Set<String> = []
            var unlisted = Set(current.keys)
            var removed: [String] = []
            for index in list.indices {
                let id = list[index].id
                guard affectedIDs.contains(id) else { continue }
                guard let header = current[id] else {
                    removed.append(id)
                    continue
                }
                unlisted.remove(id)
                if list[index] != header {
                    list[index] = header
                    updated.insert(id)
                }
            }
            if !removed.isEmpty {
                list.removeAll { affectedIDs.contains($0.id) && current[$0.id] == nil }
                rows.removed[folderID] = removed
            }
            if !updated.isEmpty { rows.updated[folderID] = ids.filter(updated.contains) }
            if !unlisted.isEmpty {
                let added = ids.filter { unlisted.contains($0) }
                list.insert(contentsOf: added.reversed().compactMap { current[$0] }, at: 0)
                list.sort { $0.date > $1.date }
                rows.added[folderID] = added
            }
            headersByFolderID[folderID] = list
        }
        return rows
    }

    private func broadcast(_ rows: FolderRowChanges) {
        for (folderID, ids) in rows.removed {
            broadcast(.messagesRemoved(folderID: folderID, messageIDs: ids))
        }
        for (folderID, ids) in rows.added where !ids.isEmpty {
            broadcast(.messagesAdded(folderID: folderID, messageIDs: ids))
        }
        for (folderID, ids) in rows.updated {
            broadcast(.messagesUpdated(folderID: folderID, messageIDs: ids))
        }
    }

    private func startEventSourceIfNeeded() {
        lock.withLock {
            guard isConnected,
                  !subscribers.isEmpty,
                  eventSourceTask == nil,
                  let eventURL = session?.eventSourceUrl,
                  !eventURL.isEmpty
            else {
                return
            }
            let id = UUID()
            eventSourceID = id
            eventSourceTask = eventSourceTask(id: id)
        }
    }

    private func eventSourceTask(id: UUID) -> Task<Void, Never> {
        Task { [weak self] in
            var consecutiveInterruptions = 0
            var needsReconnectCatchUp = false
            while !Task.isCancelled {
                guard let self else { break }
                let activeSession: (JMAPSession, String)? = lock.withLock {
                    guard self.isConnected, !self.subscribers.isEmpty,
                          let session = self.session,
                          let primaryAccountID = self.primaryAccountID
                    else {
                        return nil
                    }
                    return (session, primaryAccountID)
                }
                guard let (session, accountId) = activeSession else { break }

                do {
                    let stream = try await client.openEventSource(session: session)
                    if needsReconnectCatchUp {
                        // Reconcile any mail delivered during the EventSource disconnect gap
                        // even if no further SSE state frame arrives after reconnection.
                        do {
                            _ = try await performDeltaSync(fallbackFolder: nil)
                            needsReconnectCatchUp = false
                        } catch JMAPError.authenticationRequired {
                            throw JMAPError.authenticationRequired
                        } catch {
                            // Keep needsReconnectCatchUp armed so the next reconnect retries.
                        }
                    }
                    for try await event in stream {
                        if Task.isCancelled { break }
                        consecutiveInterruptions = 0
                        guard event.event == "state" || event.event == nil,
                              let data = event.data.data(using: .utf8),
                              let stateChange = try? JSONDecoder().decode(JMAPStateChange.self, from: data),
                              let accountChanges = stateChange.changed[accountId],
                              accountChanges["Email"] != nil || accountChanges["Mailbox"] != nil
                        else {
                            continue
                        }
                        _ = try? await performDeltaSync(fallbackFolder: nil)
                    }
                    if Task.isCancelled { break }
                    // Stream closed cleanly (EOF / server recycle): reconcile on reconnect with bounded backoff.
                    needsReconnectCatchUp = true
                    consecutiveInterruptions += 1
                    let delay = eventSourceRetryDelay(consecutiveInterruptions)
                    try? await Task.sleep(nanoseconds: delay)
                } catch is CancellationError {
                    break
                } catch JMAPError.authenticationRequired {
                    recordSyncFailure(.authenticationRequired)
                    break
                } catch {
                    needsReconnectCatchUp = true
                    consecutiveInterruptions += 1
                    let delay = eventSourceRetryDelay(consecutiveInterruptions)
                    try? await Task.sleep(nanoseconds: delay)
                }
            }
            guard let self else { return }
            lock.withLock {
                if eventSourceID == id { eventSourceTask = nil }
            }
        }
    }

    private func removeSubscriber(_ token: UUID) {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            subscribers.removeValue(forKey: token)
            guard subscribers.isEmpty else { return nil }
            let existing = eventSourceTask
            eventSourceTask = nil
            return existing
        }
        taskToCancel?.cancel()
    }

    private var mutationRevisions = CachedFolderMutationRevisions()

    /// Observes off-page updates without starting a live subscription.
    public func cachedMutationRevision(in folder: Folder) async -> UInt64? {
        lock.withLock { emailState == nil ? nil : mutationRevisions.revision(for: folder.id) }
    }

    private func broadcast(_ event: MailEvent) {
        let active = lock.withLock {
            mutationRevisions.record(event)
            return Array(subscribers.values)
        }
        for continuation in active {
            continuation.yield(event)
        }
    }

    private func updateCachedHeaders(
        messageIDs: Set<String>,
        mutate: (inout MessageHeader) -> Void
    ) -> [String] {
        lock.withLock {
            var affected: [String] = []
            for (folderID, var list) in headersByFolderID {
                var didMutate = false
                for index in list.indices where messageIDs.contains(list[index].id) {
                    mutate(&list[index])
                    didMutate = true
                }
                if didMutate {
                    headersByFolderID[folderID] = list
                    affected.append(folderID)
                }
            }
            return affected
        }
    }

    /// The account's identities, from memory when Brev knows them.
    private func loadIdentities(again: Bool = false) async throws -> [JMAPIdentity] {
        let (session, accountId) = try await requireConnectedSession()
        let known = lock.withLock { identities }
        guard again || known.isEmpty else { return known }
        let response = try await client.getIdentities(session: session, accountId: accountId)
        lock.withLock { identities = response.list }
        try? await persistAccountState()
        return response.list
    }

    /// The identity that sends from the account's own address, if there is one.
    private func ownIdentity(in identities: [JMAPIdentity]) -> JMAPIdentity? {
        let own = identities.filter { $0.canSend(from: account.emailAddress) }
        return own.first { !$0.isForDomain } ?? own.first
    }

    /// The identity chosen for a draft, or the one for the account's own address when none is chosen.
    ///
    /// Sending never uses another one instead, because that would reveal an address the user didn't choose. Saving
    /// falls back to the account's own address, so that the text is not lost.
    /// - Returns: The sender, and the ID of its identity unless the account has none for it.
    private func sender(
        for draft: Draft, isForSending: Bool
    ) async throws -> (identityID: String?, address: JMAPEmailAddress) {
        func match(in identities: [JMAPIdentity]) -> JMAPIdentity? {
            guard let id = draft.identityID else { return ownIdentity(in: identities) }
            return identities.first { $0.id == id && (!$0.isForDomain || $0.canSend(from: account.emailAddress)) }
        }
        let isKnown = match(in: lock.withLock { identities }) != nil
        let available = try await loadIdentities(again: isForSending && !isKnown)
        var identity = match(in: available)
        if identity == nil {
            let hasOthers = available.contains { !$0.isForDomain }
            if isForSending, draft.identityID != nil || hasOthers { throw DraftValidationError.senderUnavailable }
            identity = ownIdentity(in: available)
        }
        let name = identity?.name ?? ""
        let email = identity.flatMap { $0.isForDomain ? nil : $0.email }
        return (identity?.id, JMAPEmailAddress(
            name: name.isEmpty ? account.displayName : name, email: email ?? account.emailAddress
        ))
    }

    private func resolveIdentityID(
        forFromAddress fromAddress: JMAPEmailAddress?,
        session: JMAPSession,
        accountId: String
    ) async -> String? {
        guard let rawEmail = fromAddress?.email.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawEmail.isEmpty
        else {
            return nil
        }
        let cached = lock.withLock { identities }
        let candidates: [JMAPIdentity]
        if cached.contains(where: { $0.email.caseInsensitiveCompare(rawEmail) == .orderedSame }) {
            candidates = cached
        } else if session.supportsSubmission(forAccountID: accountId) {
            // Another app may use an identity added since the list was read.
            // Best-effort alias restoration: never block opening a draft if Identity/get is unavailable.
            do {
                let response = try await client.getIdentities(session: session, accountId: accountId)
                lock.withLock { identities = response.list }
                try? await persistAccountState()
                candidates = response.list
            } catch {
                return nil
            }
        } else {
            candidates = []
        }
        let emailMatches = candidates.filter {
            $0.email.caseInsensitiveCompare(rawEmail) == .orderedSame
        }
        if emailMatches.count == 1 {
            return emailMatches[0].id
        }
        if emailMatches.count > 1,
           let rawName = fromAddress?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty {
            let nameMatches = emailMatches.filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(rawName) == .orderedSame
            }
            if nameMatches.count == 1 {
                return nameMatches[0].id
            }
        }
        return nil
    }

    private static func escapedHTMLFromPlainText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private static func normalizedContentID(_ raw: String) -> String {
        var value = (raw.removingPercentEncoding ?? raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<") {
            value.removeFirst()
        }
        if value.hasSuffix(">") {
            value.removeLast()
        }
        return value.lowercased()
    }

    private static func referencedContentIDs(inHTML html: String) -> Set<String> {
        let pattern = #"(?i)\bcid:([^"'\s<>)]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex ..< html.endIndex, in: html)
        var result: Set<String> = []
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges > 1,
                  let captureRange = Range(match.range(at: 1), in: html)
            else {
                continue
            }
            let normalized = normalizedContentID(String(html[captureRange]))
            if !normalized.isEmpty {
                result.insert(normalized)
            }
        }
        return result
    }

    private static func chunked<T>(_ items: [T], maxSize: Int) -> [[T]] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, maxSize)
        var chunks: [[T]] = []
        var index = 0
        while index < items.count {
            let end = min(index + limit, items.count)
            chunks.append(Array(items[index ..< end]))
            index = end
        }
        return chunks
    }

    /// Runs `operation` with the draft's files on the server.
    ///
    /// The server may drop a file that no email refers to, also one that was part of a draft another app has
    /// replaced. It then refuses to create the email. The files are uploaded again, once.
    private func withUploadedFiles<Result>(
        of draft: Draft,
        in staging: JMAPDraftStaging,
        session: JMAPSession,
        accountId: String,
        _ operation: ([(attachment: JMAPDraftStaging.File, blobId: String)]) async throws -> Result
    ) async throws -> Result {
        do {
            return try await operation(uploadFiles(of: draft, in: staging, session: session, accountId: accountId))
        } catch JMAPError.methodError(type: "blobNotFound", description: _) {
            staging.setBlob(nil, of: draft.attachmentIDs)
            return try await operation(uploadFiles(of: draft, in: staging, session: session, accountId: accountId))
        }
    }

    private func uploadFiles(
        of draft: Draft,
        in staging: JMAPDraftStaging,
        session: JMAPSession,
        accountId: String
    ) async throws -> [(attachment: JMAPDraftStaging.File, blobId: String)] {
        var uploaded: [(JMAPDraftStaging.File, String)] = []
        // A save replaces the server draft and a send delivers it, so neither may leave a file out.
        for file in try staging.files(draft.attachmentIDs) {
            if let existingBlob = file.uploadedBlobID {
                uploaded.append((file, existingBlob))
                continue
            }
            let response = try await client.uploadBlob(
                session: session,
                accountId: accountId,
                data: file.data,
                mimeType: file.mimeType
            )
            staging.setBlob(response.blobId, of: [file.id])
            uploaded.append((file, response.blobId))
        }
        return uploaded
    }

    private func buildEmailCreateObject(
        draft: Draft,
        mailboxID: String,
        fromAddress: JMAPEmailAddress,
        isDraft: Bool,
        attachments: [(attachment: JMAPDraftStaging.File, blobId: String)]
    ) -> [String: JMAPJSONValue] {
        var keywords: [String: JMAPJSONValue] = ["$seen": .bool(true)]
        if isDraft {
            keywords["$draft"] = .bool(true)
        }

        let plainBody = (try? HTMLTextStripper.visibleText(from: Data(draft.htmlBody.utf8))) ?? draft.htmlBody
        let isHTML = draft.htmlBody.contains("<") && draft.htmlBody.contains(">")
        var bodyValues: [String: JMAPJSONValue] = [
            "text": .object(["value": .string(plainBody)])
        ]
        let textBody: [JMAPJSONValue] = [
            .object(["partId": .string("text"), "type": .string("text/plain")])
        ]
        var htmlBody: [JMAPJSONValue] = []
        if isHTML {
            bodyValues["html"] = .object(["value": .string(draft.htmlBody)])
            htmlBody = [
                .object(["partId": .string("html"), "type": .string("text/html")])
            ]
        }

        var object: [String: JMAPJSONValue] = [
            "mailboxIds": .object([mailboxID: .bool(true)]),
            "keywords": .object(keywords),
            "from": .array([Self.encodeAddress(fromAddress)]),
            "subject": .string(draft.subject),
            "bodyValues": .object(bodyValues),
            "textBody": .array(textBody)
        ]
        if !htmlBody.isEmpty {
            object["htmlBody"] = .array(htmlBody)
        }
        if !draft.to.isEmpty {
            object["to"] = .array(draft.to.map { Self.encodeAddress(.from($0)) })
        }
        if !draft.cc.isEmpty {
            object["cc"] = .array(draft.cc.map { Self.encodeAddress(.from($0)) })
        }
        if !draft.bcc.isEmpty {
            object["bcc"] = .array(draft.bcc.map { Self.encodeAddress(.from($0)) })
        }
        if let inReplyTo = draft.inReplyToMessageID, !inReplyTo.isEmpty {
            object["inReplyTo"] = .array([.string(inReplyTo)])
            object["references"] = .array([.string(inReplyTo)])
        }
        if !attachments.isEmpty {
            object["attachments"] = .array(attachments.map { item in
                var entry: [String: JMAPJSONValue] = [
                    "blobId": .string(item.blobId),
                    "type": .string(item.attachment.mimeType),
                    "name": .string(item.attachment.filename),
                    "disposition": .string(item.attachment.contentID != nil ? "inline" : "attachment")
                ]
                if let cid = item.attachment.contentID {
                    entry["cid"] = .string(cid)
                }
                return .object(entry)
            })
        }
        return object
    }

    private static func encodeAddress(_ address: JMAPEmailAddress) -> JMAPJSONValue {
        var dict: [String: JMAPJSONValue] = ["email": .string(address.email)]
        if let name = address.name, !name.isEmpty {
            dict["name"] = .string(name)
        }
        return .object(dict)
    }

    private func hydrateSynchronously(from sqliteStore: SQLiteJMAPAccountStore) {
        let snapshot = sqliteStore.synchronousBootstrapSnapshot(accountID: account.id)
        lock.withLock {
            applyHydratedSnapshotUnlocked(state: snapshot.state, mailboxes: snapshot.mailboxes)
            hasHydratedStore = true
        }
    }

    private func ensureHydratedFromStore() async {
        guard let store else { return }
        if lock.withLock({ hasHydratedStore }) { return }
        let state = try? await store.accountState(accountID: account.id)
        let mailboxes = await (try? store.mailboxes(accountID: account.id)) ?? []
        lock.withLock {
            guard !hasHydratedStore else { return }
            applyHydratedSnapshotUnlocked(state: state, mailboxes: mailboxes)
            hasHydratedStore = true
        }
    }

    private func applyHydratedSnapshotUnlocked(
        state: JMAPAccountSyncState?,
        mailboxes: [JMAPMailbox]
    ) {
        if let state {
            if primaryAccountID == nil { primaryAccountID = state.primaryAccountID }
            if mailboxState == nil { mailboxState = state.mailboxState }
            if emailState == nil { emailState = state.emailState }
            if identities.isEmpty { identities = state.identities }
            if cachedCapabilities.isEmpty { cachedCapabilities = state.capabilities }
            if lastSuccessfulSyncAt == nil { lastSuccessfulSyncAt = state.lastSuccessfulSyncAt }
        }
        if mailboxesByID.isEmpty, !mailboxes.isEmpty {
            mailboxesByID = Dictionary(uniqueKeysWithValues: mailboxes.map { ($0.id, $0) })
        }
    }

    private func persistAccountState() async throws {
        guard let store else { return }
        let state: JMAPAccountSyncState = lock.withLock {
            JMAPAccountSyncState(
                accountID: account.id,
                primaryAccountID: primaryAccountID,
                mailboxState: mailboxState,
                emailState: emailState,
                identities: identities,
                capabilities: cachedCapabilities,
                lastSuccessfulSyncAt: lastSuccessfulSyncAt
            )
        }
        try await store.saveAccountState(state)
    }

    private func hasCachedHeaders(in folderID: String) async -> Bool {
        if lock.withLock({ headersByFolderID[folderID] != nil }) {
            return true
        }
        guard let store,
              let persisted = try? await store.headers(accountID: account.id, folderID: folderID, limit: 1, since: nil)
        else {
            return false
        }
        return !persisted.isEmpty
    }

    private static func headerWithFolderID(_ header: MessageHeader, folderID: String) -> MessageHeader {
        MessageHeader(
            id: header.id,
            threadID: header.threadID,
            folderID: folderID,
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
            hasAttachments: header.hasAttachments,
            flagColor: header.flagColor,
            messageID: header.messageID,
            inReplyTo: header.inReplyTo,
            references: header.references,
            labels: header.labels
        )
    }

    private func recordSyncFailure(_ error: JMAPError) {
        lock.withLock {
            lastSyncError = error.localizedDescription
            lastSyncRequiresReauth = (error == .authenticationRequired || error == .missingToken)
        }
    }

    private static func sortedFolders(from mailboxes: [JMAPMailbox]) -> [Folder] {
        mailboxes
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            .map { $0.toFolder() }
    }
}
