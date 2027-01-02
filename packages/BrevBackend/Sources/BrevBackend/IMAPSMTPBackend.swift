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

import CryptoKit
import Foundation
import OSLog

enum IMAPBackgroundRefreshPolicy {
    /// Cached pages are already usable. Briefly yield the sole command session so
    /// a foreground message open can start before stale-while-revalidate work.
    static let graceNanoseconds: UInt64 = 200_000_000
}

/// Bounded, cache-only header queries for hot UI paths (widgets, Today digest,
/// sender correspondence history, follow-up reconciliation) so callers never
/// scan an entire folder with `limit: Int.max`.
public protocol BoundedCachedHeaderProviding: BackendExtensionService {
    /// Changes when cached messages in this folder are updated or removed, including off-page flag changes.
    /// A nil revision requests full cache comparison on silent push wakes.
    func cachedMutationRevision(in folder: Folder) async -> UInt64?

    /// Returns at most `limit` newest locally cached headers in `folder` for
    /// `sourceID` without connecting or performing network I/O. When `since` is
    /// non-nil, restricts results to headers dated on or after `since`.
    func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader]
}

public extension BoundedCachedHeaderProviding {
    /// Providers without mutation tracking retain the full-cache comparison.
    func cachedMutationRevision(in _: Folder) async -> UInt64? { nil }

    /// Convenience overload with no date lower bound.
    func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int
    ) async throws -> [MessageHeader] {
        try await cachedMessageHeaders(in: folder, sourceID: sourceID, limit: limit, since: nil)
    }
}

/// Per-folder counters for updates/removals. Backfill additions are classified using arrival watermarks.
public struct CachedFolderMutationRevisions: Sendable {
    private var revisions: [String: UInt64] = [:]

    /// Starts with no observed mutations.
    public init() {}

    /// Records an event under the same isolation as its provider's cache publication.
    public mutating func record(_ event: MailEvent) {
        switch event {
        case .messagesUpdated(let folderID, let ids), .messagesRemoved(let folderID, let ids):
            if !ids.isEmpty { revisions[folderID, default: 0] &+= 1 }
        default: break
        }
    }

    /// Reads the current change counter for a folder.
    public func revision(for folderID: String) -> UInt64 { revisions[folderID] ?? 0 }
}

/// Reads the IMAP delivery watermark independently of sender-supplied message dates.
public protocol CachedInboxUIDProviding: BackendExtensionService {
    /// Returns the largest cached UID, or nil for an empty Inbox.
    func highestCachedUID(in folder: Folder) async throws -> UInt32?
    /// Reads cached arrivals above the pre-refresh UID watermark.
    func cachedHeaders(in folder: Folder, afterUID: UInt32) async throws -> [MessageHeader]
}

public final class IMAPSMTPBackend: DeferredStartupWorking, MailBackend, MutationApplying, CachedMessageHeaderProviding,
    BoundedCachedHeaderProviding, CachedInboxUIDProviding,
    SyncHealthReporting, SyncConflictReviewing, SyncConflictManaging, SyncHealthRepairing, MailboxBackgroundRefreshing,
    OutboxManaging, ScheduledSendEditing, ProgressiveMailSearching, MessageLabelManaging,
    CachedConversationProviding, RelatedConversationLoading, LocalDraftAttachmentProviding, @unchecked Sendable {
    private static let bodyFetchLogger = Logger(
        subsystem: "eu.brevmail.brev",
        category: "IMAPBodyFetch"
    )
    private static let initialIDLEResubscribeDelayNanoseconds: UInt64 = 100_000_000
    private static let maximumIDLEResubscribeDelayNanoseconds: UInt64 = 30_000_000_000
    private static let idlePollIntervalNanoseconds: UInt64 = 60_000_000_000
    private static let maximumBackgroundRefreshFolderCount = 12
    private static let indexVerificationSampleLimit = 200
    private static let serverSearchPageSize = 50
    private static let legacySearchCandidateLimit = 200
    private static let cachedMessagePageSize = 50
    private static let cachedAttachmentHeaderBatchSize = 256

    public typealias FolderListingOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential) async throws
            -> [IMAPFolderListing]
    public typealias FolderCreateOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID) async throws
            -> Void
    public typealias FolderRenameOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Folder.ID) async throws
            -> Void
    public typealias FolderDeleteOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID) async throws
            -> Void
    public typealias MessageListingOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, String?, Int) async throws
            -> IMAPMessageListingPage
    public typealias MessageSearchOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, SearchQuery, Int) async throws
            -> [IMAPMessageListing]
    /// Returns one bounded server-search page and a cursor for older matches.
    public typealias MessageSearchPageOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, SearchQuery, String?, Int) async throws
            -> IMAPMessageListingPage
    public typealias MessageSourceFetchOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Int) async throws
            -> IMAPMessageSource
    public typealias MessageBodyFetchOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Int) async throws
            -> MessageBody
    public typealias MessagePartFetchOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Int, String, String) async throws
            -> Data
    public typealias MessageFlagOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], IMAPSystemFlag, Bool) async throws
            -> Void
    public typealias MessageKeywordOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], IMAPMessageKeyword, Bool) async throws
            -> Void
    /// Adds (`true`) or removes (`false`) the given Gmail labels on the UIDs.
    public typealias MessageLabelOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], [String], Bool) async throws
            -> Void
    public typealias MessageMoveOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], Folder.ID) async throws
            -> Void
    /// Moves a batch while retaining UIDPLUS destination mapping and validating source generation.
    public typealias MessageMoveWithResultOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], Folder.ID, Int?) async throws
            -> IMAPMoveResult
    public typealias MessageCopyOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int], Folder.ID) async throws
            -> Void
    public typealias MessagePermanentDeleteOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [Int]) async throws
            -> Void
    public typealias MessageSendOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, SMTPMessageSubmission) async throws
            -> SendResult
    /// Refreshes an expired XOAUTH2 credential for one bounded retry.
    public typealias OAuthCredentialRefreshOperation =
        @Sendable (BrevAccount.ID, IMAPAccountConfiguration, MailAccountCredential) async throws
            -> MailAccountCredential
    public typealias MessageAppendOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Data, Set<IMAPSystemFlag>) async throws
            -> Int?
    public typealias DraftAppendOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Data, Set<IMAPSystemFlag>) async throws
            -> Int
    /// Appends a draft and also reports which UIDVALIDITY its UID belongs to.
    public typealias DraftAppendWithResultOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Data, Set<IMAPSystemFlag>) async throws
            -> IMAPAppendResult
    /// Permanently deletes one draft, only if the folder still has the given UIDVALIDITY.
    public typealias DraftDeleteOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, Int, Int) async throws
            -> Void
    public typealias IdleEventOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID)
            async -> AsyncThrowingStream<IMAPIdleEvent, any Error>
    /// CONDSTORE delta-sync: given an optional prior `HIGHESTMODSEQ`, returns the
    /// new modseq and any (uid, flags) pairs that changed since the watermark.
    /// Returns `(nil, [])` when the server does not support CONDSTORE.
    /// Returns `(modseq, [])` when `sinceModSeq` equals the current value
    /// (nothing changed).
    public typealias CONDSTORESyncOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, UInt64?) async throws
            -> (highestModSeq: UInt64?, uidValidity: Int?, changes: [(uid: Int, flags: [String])])
    public typealias ManageSieveRuleSyncOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, [ServerRule], String) async throws
            -> SieveScriptPlan
    /// Bounded UID SEARCH HEADER discovery in one folder: returns listings whose
    /// headers cite any of the given reply identifiers (candidate matches —
    /// callers verify exact linkage locally, ADR-0074). The trailing page
    /// cursor continues a truncated result window.
    public typealias RelatedHeaderSearchOperation =
        @Sendable (IMAPAccountConfiguration, MailAccountCredential, Folder.ID, [String], Int, String?) async throws
            -> IMAPMessageListingPage
    public typealias SessionDisconnectOperation =
        @Sendable (IMAPAccountConfiguration) async -> Void
    typealias CredentialLoadOperation =
        @Sendable () async throws -> MailAccountCredential

    public let account: BrevAccount
    /// Capabilities fixed at construction from the injected operations, plus
    /// `.labels` once the server has advertised `X-GM-EXT-1` (detected from a
    /// listing or restored from the folder snapshot).
    public var capabilities: BackendCapabilities {
        var capabilities = staticCapabilities
        if gmailLabelsLock.withLock({ gmailLabelsDetected }) {
            capabilities.insert(.labels)
        }
        return capabilities
    }

    /// Extended capabilities fixed at construction, plus `.foldersAreLabels` once
    /// the server has turned out to be Gmail's.
    public var extendedCapabilities: BackendExtendedCapabilities {
        var capabilities = staticExtendedCapabilities
        if gmailLabelsLock.withLock({ gmailLabelsDetected }) {
            capabilities.insert(.foldersAreLabels)
        }
        return capabilities
    }

    private let staticExtendedCapabilities: BackendExtendedCapabilities
    private let staticCapabilities: BackendCapabilities
    private let gmailLabelsLock = NSLock()
    private var gmailLabelsDetected = false

    let configuration: IMAPAccountConfiguration
    private let credentialLock = NSLock()
    private var storedCredential: MailAccountCredential?
    private var credentialLoader: CredentialLoadOperation?
    private let credentialLoadCoordinator = IMAPOAuthCredentialRefreshCoordinator()
    var credential: MailAccountCredential? {
        credentialLock.withLock { storedCredential }
    }

    private let listFoldersOperation: FolderListingOperation
    private let createFolderOperation: FolderCreateOperation?
    private let renameFolderOperation: FolderRenameOperation?
    private let deleteFolderOperation: FolderDeleteOperation?
    private let listMessagesOperation: MessageListingOperation?
    private let searchMessagesOperation: MessageSearchOperation?
    private let searchMessagePageOperation: MessageSearchPageOperation?
    private let fetchMessageSourceOperation: MessageSourceFetchOperation?
    private let fetchMessageBodyOperation: MessageBodyFetchOperation?
    private let fetchMessagePartOperation: MessagePartFetchOperation?
    private let setMessageFlagOperation: MessageFlagOperation?
    private let setMessageKeywordOperation: MessageKeywordOperation?
    private let setMessageLabelsOperation: MessageLabelOperation?
    private let moveMessagesWithResultOperation: MessageMoveWithResultOperation?
    private let moveMessagesOperation: MessageMoveOperation?
    private let copyMessagesOperation: MessageCopyOperation?
    private let permanentlyDeleteMessagesOperation: MessagePermanentDeleteOperation?
    private let sendMessageOperation: MessageSendOperation?
    private let refreshOAuthCredentialOperation: OAuthCredentialRefreshOperation?
    /// Shares one expired-token refresh across concurrent authenticated IMAP
    /// mutations. The first failed command performs the refresh; waiters reuse
    /// the persisted replacement before retrying their own command once.
    private let oauthCredentialRefreshCoordinator = IMAPOAuthCredentialRefreshCoordinator()
    private let appendSentMessageOperation: MessageAppendOperation?
    private let appendDraftMessageOperation: DraftAppendWithResultOperation?
    private let deleteDraftOperation: DraftDeleteOperation?
    private let idleEventsOperation: IdleEventOperation?
    private let condstoreSyncOperation: CONDSTORESyncOperation?
    private let manageSieveRuleSyncOperation: ManageSieveRuleSyncOperation?
    let searchRelatedHeadersOperation: RelatedHeaderSearchOperation?
    /// Consent boundary for remote related-header discovery (ADR-0074/ADR-0006).
    let relatedConversationConsent: (any RelatedConversationConsenting)?
    /// Per-account opt-in store for attachment content indexing (ADR-0078).
    private let attachmentIndexConsent: AttachmentIndexConsentStore?
    /// Cache-only attachment indexer; nil when no local search index or
    /// consent store is wired. Internal for tests.
    private(set) var attachmentIndexer: AttachmentIndexer?
    private var attachmentConsentObserver: NSObjectProtocol?
    private let disconnectSessionOperation: SessionDisconnectOperation?
    private let folderCache: (any IMAPFolderSnapshotCache)?
    private let headerCache: (any IMAPMailboxHeaderCache)?
    /// Zero-disk `:memory:` SQLite FTS5 trigram accelerator for non-`SQLiteSyncStore`
    /// `headerCache` search paths (nil when `IndexedIMAPMailboxHeaderCache` is active).
    private let fallbackHeaderSearchFTS: InMemoryHeaderFTSIndex?
    private let sourceCache: (any IMAPMessageSourceCache)?
    private let bodyCache: (any IMAPMessageBodyCache)?
    let localSearchIndex: (any MailLocalSearchIndex)?
    private let draftStagingStore: (any IMAPDraftStagingStore)?
    private let offlineMutationQueue: (any OfflineMutationQueue)?
    private let offlineMutationConflictStore: (any OfflineMutationConflictStore)?
    /// Optional outbound signing/encryption engine (ADR-0021). When a draft
    /// requests security but this is nil, the send fails closed.
    private let outboundMessagePreparer: (any OutboundMessagePreparing)?
    let state = IMAPSMTPBackendState()
    /// Injectable contact lookup service. Set by BrevMail after backend creation
    /// when a CardDAV addressbook is available for the account.
    private let contactLookupProviderLock = NSLock()
    private var _contactLookupProvider: (any ContactLookupProviding)?

    // MARK: - Scheduled send

    /// Persisted list of (draftID, scheduledFor) entries.
    private let scheduledSendStore = ScheduledSendStore()
    /// Persisted ledger of confirmed-sent draft IDs, used to skip a re-send of a
    /// draft that already went out (#14). Optional/opt-in: wired in production,
    /// left nil (a no-op) by default so it doesn't add shared state to tests.
    private let sentMessageLedger: SentMessageLedger?
    /// In-memory fallback tracking per-recipient acceptance keyed by
    /// `(draftID, contentFingerprint)` during multi-envelope sends so retries
    /// within the same session never duplicate already-accepted recipients even
    /// when no persisted ledger is injected.
    private let acceptedRecipientsLock = NSLock()
    private var acceptedRecipientKeys: Set<String> = []
    /// Cancellation-aware polling loop for delivering due scheduled drafts.
    /// Guarded by `scheduledSendTaskLock`: `connect()` (start) and `disconnect()`
    /// (stop) run on the cooperative pool and can race, so this reference must be
    /// swapped atomically like the other Task fields on this `@unchecked Sendable`
    /// class.
    private var scheduledSendTask: Task<Void, Never>?
    private let scheduledSendTaskLock = NSLock()
    /// Serializes scheduled-draft delivery so overlapping triggers (connect, the
    /// 30s poller, and `refresh(folder:)`) can't read the same due entry and
    /// send it twice.
    private let scheduledWorkGate: ScheduledSendWorkGate
    private let scheduledEditingLifetime = ScheduledEditingLifetime()
    /// Counts draft saves, sends and discards, so a listing never changes a draft that one of them is using.
    private let draftActivityLock = NSLock()
    private var draftActivity = (running: 0, started: 0)
    private let scheduledSummaryLock = NSLock()
    /// What the Outbox shows about each scheduled draft. Memory only.
    private var scheduledSummaries: [String: ScheduledSummary] = [:]

    private struct ScheduledSummary {
        let subject: String
        let recipients: [String]

        init(_ draft: Draft) {
            subject = draft.subject
            recipients = PendingScheduledSend.recipientNames(in: draft)
        }
    }

    /// Poll interval for the scheduled-send loop, and the retry backoff
    /// bounds used to keep failing sends from re-attempting on every tick.
    private static let scheduledSendPollInterval: UInt64 = 30_000_000_000 // 30s
    private static let scheduledSendBackoffBase: TimeInterval = 60 // 1 min
    private static let scheduledSendBackoffMax: TimeInterval = 3600 // 1 hour

    /// Fire-and-forget tasks spawned by `connect()` (remote-draft load, one-shot
    /// delivery). Tracked so `disconnect()` can cancel them rather than leaving
    /// work running against a torn-down session.
    private let backgroundWorkLock = NSLock()
    private var backgroundWorkTasks: [UUID: Task<Void, Never>] = [:]
    /// Remote draft discovery yields while a foreground body read owns the
    /// command session, then resumes once the final foreground read finishes.
    private let remoteDraftDiscoveryLock = NSLock()
    private var remoteDraftDiscoveryTask: (id: UUID, task: Task<Void, Never>)?
    private var hasPendingRemoteDraftDiscoveryRetry = false
    private var foregroundIMAPReadCount = 0
    /// Sync-health polling runs every few seconds while an account is visible.
    /// Keep directory-size walks off that path so a large cache cannot occupy
    /// the same cache actor needed by a foreground message open.
    private let cacheSizeMetricsLock = NSLock()
    private var cachedMessageCacheSizeBytes = 0
    private var cacheSizeMetricsRefreshInFlight = false
    private var lastCacheSizeMetricsRefreshAt: Date?
    private static let cacheSizeMetricsRefreshInterval: TimeInterval = 60
    private let deferredStartupLock = NSLock()
    private var didStartDeferredStartupWork = false
    /// The pauses before each look for a Sent copy that the server files itself.
    private let sentCopyCheckDelays: [TimeInterval]
    private let signInTrustNow: @Sendable () -> Date
    private let signInTrustReconnectTimeout: TimeInterval
    private let signInReceiverProvenance: IMAPSignInReceiverProvenance?
    private let freshDeliveryRegistry: SignInFreshDeliveryRegistry

    public var contactLookupProvider: (any ContactLookupProviding)? {
        get { contactLookupProviderLock.withLock { _contactLookupProvider } }
        set { contactLookupProviderLock.withLock { _contactLookupProvider = newValue } }
    }

    public init(
        account: BrevAccount,
        configuration: IMAPAccountConfiguration,
        credential: MailAccountCredential,
        listFolders: @escaping FolderListingOperation,
        createFolder: FolderCreateOperation? = nil,
        renameFolder: FolderRenameOperation? = nil,
        deleteFolder: FolderDeleteOperation? = nil,
        listMessages: MessageListingOperation? = nil,
        searchMessages: MessageSearchOperation? = nil,
        searchMessagePage: MessageSearchPageOperation? = nil,
        fetchMessageSource: MessageSourceFetchOperation? = nil,
        fetchMessageBody: MessageBodyFetchOperation? = nil,
        fetchMessagePart: MessagePartFetchOperation? = nil,
        setMessageFlag: MessageFlagOperation? = nil,
        setMessageKeyword: MessageKeywordOperation? = nil,
        setMessageLabels: MessageLabelOperation? = nil,
        moveMessages: MessageMoveOperation? = nil,
        moveMessagesWithResult: MessageMoveWithResultOperation? = nil,
        copyMessages: MessageCopyOperation? = nil,
        permanentlyDeleteMessages: MessagePermanentDeleteOperation? = nil,
        sendMessage: MessageSendOperation? = nil,
        refreshOAuthCredential: OAuthCredentialRefreshOperation? = nil,
        appendSentMessage: MessageAppendOperation? = nil,
        appendDraftMessage: DraftAppendOperation? = nil,
        appendDraftMessageWithResult: DraftAppendWithResultOperation? = nil,
        deleteDraft: DraftDeleteOperation? = nil,
        idleEvents: IdleEventOperation? = nil,
        condstoreSync: CONDSTORESyncOperation? = nil,
        manageSieveRuleSync: ManageSieveRuleSyncOperation? = nil,
        searchRelatedHeaders: RelatedHeaderSearchOperation? = nil,
        relatedConversationConsent: (any RelatedConversationConsenting)? = nil,
        disconnectSession: SessionDisconnectOperation? = nil,
        folderCache: (any IMAPFolderSnapshotCache)? = nil,
        headerCache: (any IMAPMailboxHeaderCache)? = nil,
        sourceCache: (any IMAPMessageSourceCache)? = nil,
        bodyCache: (any IMAPMessageBodyCache)? = nil,
        localSearchIndex: (any MailLocalSearchIndex)? = nil,
        draftStagingStore: (any IMAPDraftStagingStore)? = nil,
        offlineMutationQueue: (any OfflineMutationQueue)? = nil,
        offlineMutationConflictStore: (any OfflineMutationConflictStore)? = nil,
        outboundMessagePreparer: (any OutboundMessagePreparing)? = nil,
        sentMessageLedger: SentMessageLedger? = nil,
        attachmentIndexConsent: AttachmentIndexConsentStore? = nil,
        sentCopyCheckDelays: [TimeInterval] = [0, 1, 2, 3, 4],
        signInTrustNow: @escaping @Sendable () -> Date = { Date() },
        signInTrustReconnectTimeout: TimeInterval = 5,
        signInReceiverProvenance: IMAPSignInReceiverProvenance? = nil
    ) {
        self.account = account
        scheduledWorkGate = ScheduledSendWorkGate.forAccount(account.id)
        self.configuration = configuration
        storedCredential = credential
        credentialLoader = nil
        listFoldersOperation = listFolders
        createFolderOperation = createFolder
        renameFolderOperation = renameFolder
        deleteFolderOperation = deleteFolder
        listMessagesOperation = listMessages
        searchMessagesOperation = searchMessages
        searchMessagePageOperation = searchMessagePage
        fetchMessageSourceOperation = fetchMessageSource
        fetchMessageBodyOperation = fetchMessageBody
        fetchMessagePartOperation = fetchMessagePart
        setMessageFlagOperation = setMessageFlag
        setMessageKeywordOperation = setMessageKeyword
        setMessageLabelsOperation = setMessageLabels
        moveMessagesOperation = moveMessages
        moveMessagesWithResultOperation = moveMessagesWithResult
        copyMessagesOperation = copyMessages
        permanentlyDeleteMessagesOperation = permanentlyDeleteMessages
        sendMessageOperation = sendMessage
        refreshOAuthCredentialOperation = refreshOAuthCredential
        appendSentMessageOperation = appendSentMessage
        appendDraftMessageOperation = appendDraftMessageWithResult ?? appendDraftMessage.map { append in
            { @Sendable in try await IMAPAppendResult(uid: append($0, $1, $2, $3, $4)) }
        }
        deleteDraftOperation = deleteDraft
        idleEventsOperation = idleEvents
        condstoreSyncOperation = condstoreSync
        manageSieveRuleSyncOperation = manageSieveRuleSync
        searchRelatedHeadersOperation = searchRelatedHeaders
        self.relatedConversationConsent = relatedConversationConsent
        disconnectSessionOperation = disconnectSession
        self.folderCache = folderCache
        if let index = localSearchIndex as? any IMAPHeaderPageIndex {
            self.headerCache = IndexedIMAPMailboxHeaderCache(index: index, account: account, legacy: headerCache)
            fallbackHeaderSearchFTS = nil
        } else {
            let resolvedHeaderCache = headerCache is LegacyIMAPMailboxHeaderCache
                ? InMemoryIMAPMailboxHeaderCache()
                : headerCache
            self.headerCache = resolvedHeaderCache
            fallbackHeaderSearchFTS = resolvedHeaderCache == nil ? nil : InMemoryHeaderFTSIndex()
        }
        self.sourceCache = sourceCache
        self.bodyCache = bodyCache
        self.localSearchIndex = localSearchIndex
        self.draftStagingStore = draftStagingStore
        self.offlineMutationQueue = offlineMutationQueue
        self.offlineMutationConflictStore = offlineMutationConflictStore
        self.outboundMessagePreparer = outboundMessagePreparer
        self.sentMessageLedger = sentMessageLedger
        self.attachmentIndexConsent = attachmentIndexConsent
        self.sentCopyCheckDelays = sentCopyCheckDelays
        self.signInTrustNow = signInTrustNow
        self.signInTrustReconnectTimeout = signInTrustReconnectTimeout
        let resolvedReceiverProvenance = signInReceiverProvenance
            ?? IMAPSignInReceiverProvenance(incomingHost: configuration.incoming.host)
        self.signInReceiverProvenance = resolvedReceiverProvenance
        freshDeliveryRegistry = SignInFreshDeliveryRegistry(now: signInTrustNow)
        let hasAttachmentIndex = localSearchIndex != nil
        var advertisedCapabilities: BackendCapabilities = [.providerSyncHealth]
        if createFolder != nil {
            advertisedCapabilities.insert(.folderCreate)
        }
        if renameFolder != nil {
            advertisedCapabilities.insert(.folderRename)
        }
        if deleteFolder != nil {
            advertisedCapabilities.insert(.folderDelete)
        }
        if listMessages != nil, permanentlyDeleteMessages != nil {
            advertisedCapabilities.insert(.folderFlush)
        }
        if searchMessages != nil || searchMessagePage != nil {
            advertisedCapabilities.insert(.serverSideSearch)
        }
        if sendMessage != nil {
            advertisedCapabilities.insert(.smtpOAuth)
        }
        if idleEvents != nil {
            advertisedCapabilities.insert(.idleSync)
        }
        if setMessageKeyword != nil {
            advertisedCapabilities.insert(.junkAPI)
        }
        if configuration.manageSieve != nil, manageSieveRuleSync != nil {
            advertisedCapabilities.insert(.manageSieve)
        }
        staticCapabilities = advertisedCapabilities

        // Conversations are derived locally from RFC 5322 reply links, which
        // every listing carries — no server thread extension required
        // (ADR-0052).
        var advertisedExtendedCapabilities: BackendExtendedCapabilities = [
            .clientSideThreading,
            .cachedMessageHeaders,
        ]
        if localSearchIndex is any MailConversationIndex {
            // Offline reply-linked lookup over the local index only; the flag
            // does not authorize remote discovery (ADR-0074).
            advertisedExtendedCapabilities.insert(.cachedConversations)
        }
        if searchRelatedHeaders != nil, relatedConversationConsent != nil {
            // The provider can run bounded remote discovery; each call still
            // enforces the per-account consent boundary at invocation time.
            advertisedExtendedCapabilities.insert(.relatedConversationLoading)
        }
        if copyMessages != nil {
            advertisedExtendedCapabilities.insert(.messageCopy)
        }
        if fetchMessageSource != nil {
            advertisedExtendedCapabilities.formUnion([.rawMessageSource, .rawMessageBytes])
        }
        if listMessages != nil, fetchMessagePart != nil, resolvedReceiverProvenance != nil {
            // Generic IMAP sign-in verification via header-only BODY.PEEK[HEADER]
            // and established receiving-server Authentication-Results provenance (#5).
            advertisedExtendedCapabilities.insert(.trustedSignInAssessment)
        }
        if hasAttachmentIndex {
            // Local-only indexing of bytes already on device (ADR-0078 §8);
            // the consent gate is enforced per unit of work by the indexer.
            advertisedExtendedCapabilities.insert(.localAttachmentIndex)
        }
        if outboundMessagePreparer != nil {
            advertisedExtendedCapabilities.insert(.outboundSMIME)
        }
        staticExtendedCapabilities = advertisedExtendedCapabilities

        // Constructed last: its closures capture `self`, so every stored
        // property must be initialized first.
        attachmentIndexer = localSearchIndex.map { index in
            AttachmentIndexer(
                accountID: account.id,
                isEnabled: { attachmentIndexConsent?.isEnabled(accountID: account.id) ?? false },
                index: index,
                sweepEntries: { [weak self] in
                    await self?.attachmentSweepEntries() ?? []
                },
                rawMessageProvider: { [weak self] messageID in
                    await self?.cachedMessageSource(messageID: messageID)?.rawMessage
                }
            )
        }

        if let attachmentIndexConsent {
            attachmentConsentObserver = NotificationCenter.default.addObserver(
                forName: AttachmentIndexConsentStore.didChangeNotification,
                object: attachmentIndexConsent,
                queue: nil
            ) { [weak self] note in
                guard (note.userInfo?["accountID"] as? String) == account.id else { return }
                Task { [weak self] in
                    await self?.attachmentIndexingConsentChanged()
                }
            }
        }
    }

    public func connect() async throws {
        let generation = await scheduledEditingLifetime.currentGeneration()
        try await connect(retryOAuthCredential: true)
        try await scheduledEditingLifetime.activate(generation)
        // Low-priority catch-up pass over already-cached sources (ADR-0078 §2).
        trackBackgroundWork { [weak self] in
            await self?.attachmentIndexer?.sweep()
        }
    }

    private func connect(retryOAuthCredential: Bool) async throws {
        do {
            try Task.checkCancellation()
            let activeCredential = try await resolveCredential()
            try Task.checkCancellation()
            let listings = try await listFoldersOperation(configuration, activeCredential)
            try Task.checkCancellation()
            let folders = Self.folders(from: listings)
            let folderDelimitersByID = Self.folderDelimiters(from: listings)
            let previousFolderSnapshot = await folderCache?.snapshot(accountID: account.id)
            await state.install(
                folders: folders,
                folderDelimitersByID: folderDelimitersByID
            )
            await reconcileRemovedCachedFolders(
                previousFolders: previousFolderSnapshot?.folders ?? [],
                currentFolders: folders
            )
            if previousFolderSnapshot?.supportsGmailLabels == true {
                noteGmailLabelSupport()
            }
            await folderCache?.setSnapshot(
                IMAPFolderCacheSnapshot(
                    folders: folders,
                    folderDelimitersByID: folderDelimitersByID,
                    supportsGmailLabels: gmailLabelsLock.withLock { gmailLabelsDetected }
                ),
                accountID: account.id
            )
            // Keep connect on the critical path for folder install + first paint.
            // The root explicitly starts pollers, draft hydration, and due-send
            // delivery after the first usable content frame.
        } catch let connectError {
            if connectError is CancellationError {
                throw connectError
            }
            var error = connectError
            if retryOAuthCredential,
               let currentCredential = credentialLock.withLock({ storedCredential }),
               currentCredential.authentication == .xoauth2,
               Self.isAuthenticationFailure(connectError),
               let refreshOAuthCredentialOperation {
                var refreshedCredential: MailAccountCredential?
                do {
                    refreshedCredential = try await refreshOAuthCredentialOperation(
                        account.id,
                        configuration,
                        currentCredential
                    )
                } catch let refreshError {
                    if refreshError is CancellationError {
                        throw refreshError
                    }
                    // The reason for the failed refresh decides whether the user must sign in again.
                    error = refreshError
                }
                if let refreshedCredential {
                    replaceCredentialForReconnect(refreshedCredential)
                    try await connect(retryOAuthCredential: false)
                    return
                }
            }
            if Self.shouldUseCacheFallback(for: error),
               let cachedSnapshot = await folderCache?.snapshot(accountID: account.id),
               !cachedSnapshot.folders.isEmpty {
                if cachedSnapshot.supportsGmailLabels {
                    noteGmailLabelSupport()
                }
                await state.installCached(
                    folders: cachedSnapshot.folders,
                    folderDelimitersByID: cachedSnapshot.folderDelimitersByID,
                    errorDescription: Self.userFacingDescription(for: error),
                    requiresReauthentication: Self.isAuthenticationFailure(error)
                )
                return
            }
            // Cache-first startup may already have made the mailbox readable.
            // Preserve that state if remote reconciliation fails (including an
            // expired OAuth token) so the caller can recover without blanking
            // the inbox.
            if await state.hasUsableFolders() {
                await state.recordBackgroundSyncFailure(
                    Self.userFacingDescription(for: error),
                    requiresReauthentication: Self.isAuthenticationFailure(error)
                )
                throw error
            }
            await state.recordSyncFailure(
                Self.userFacingDescription(for: error),
                requiresReauthentication: Self.isAuthenticationFailure(error)
            )
            throw error
        }
    }

    /// Installs a persisted, non-empty folder snapshot for immediate local
    /// startup while the connector validates the IMAP session in background.
    /// Returns false for fresh accounts and empty or unavailable snapshots.
    func restoreCachedFoldersForStartup(
        using preloadedSnapshot: IMAPFolderCacheSnapshot? = nil
    ) async -> Bool {
        let snapshot: IMAPFolderCacheSnapshot?
        if let preloadedSnapshot {
            snapshot = preloadedSnapshot
        } else {
            snapshot = await folderCache?.snapshot(accountID: account.id)
        }
        guard let snapshot,
              !snapshot.folders.isEmpty
        else {
            return false
        }
        if snapshot.supportsGmailLabels {
            noteGmailLabelSupport()
        }
        await state.installStartupCache(
            folders: snapshot.folders,
            folderDelimitersByID: snapshot.folderDelimitersByID
        )
        return true
    }

    /// Clears any placeholder startup credential and defers Keychain loading
    /// until the first authenticated IMAP/SMTP operation runs.
    func deferCredentialLoad(_ loader: @escaping CredentialLoadOperation) {
        credentialLock.withLock {
            storedCredential = nil
            credentialLoader = loader
        }
    }

    /// Resolves the IMAP/SMTP credential on demand when warm startup deferred
    /// Keychain access off the launch path. Concurrent callers share one lookup.
    func resolveCredential() async throws -> MailAccountCredential {
        let state: (credential: MailAccountCredential?, loader: CredentialLoadOperation?) = credentialLock.withLock {
            (storedCredential, credentialLoader)
        }
        if let existing = state.credential {
            return existing
        }
        guard let loader = state.loader else {
            throw MailBackendError.authenticationRequired
        }
        return try await credentialLoadCoordinator.run { [self, loader] in
            if let existing = credentialLock.withLock({ self.storedCredential }) {
                return existing
            }
            let loaded = try await loader()
            replaceCredentialForReconnect(loaded)
            return loaded
        }
    }

    /// Replaces an expiring OAuth credential before retrying the same backend.
    /// The lock keeps the backend's concurrent IMAP operations on one coherent
    /// credential snapshot.
    func replaceCredentialForReconnect(_ credential: MailAccountCredential) {
        credentialLock.withLock { storedCredential = credential }
    }

    private func reconcileRemovedCachedFolders(
        previousFolders: [Folder],
        currentFolders: [Folder]
    ) async {
        let currentFolderIDs = Set(currentFolders.map(\.id))
        let removedFolderIDs = previousFolders
            .map(\.id)
            .filter { !currentFolderIDs.contains($0) }
        guard !removedFolderIDs.isEmpty else { return }
        await clearCaches(ofFolders: removedFolderIDs)
    }

    /// Forgets the mail cached for these folders and leaves every other folder alone.
    private func clearCaches(ofFolders folderIDs: [Folder.ID]) async {
        for folderID in folderIDs {
            threadResolutionLock.withLock { threadResolvers[folderID] = nil }
            if headerCache is IndexedIMAPMailboxHeaderCache {
                await sourceCache?.removeSources(inFolder: folderID, accountID: account.id, exceptMessageIDs: [])
            } else if let snapshot = await cachedHeaderSnapshot(folderID: folderID) {
                await sourceCache?.removeSources(
                    messageIDs: snapshot.headers.map(\.id),
                    accountID: account.id
                )
            }
            await bodyCache?.removeBodies(inFolder: folderID, accountID: account.id)
            await headerCache?.clear(accountID: account.id, folderID: folderID)
            fallbackHeaderSearchFTS?.clearFolder(folderID)
            await localSearchIndex?.clearFolder(folderID: folderID, account: account)
        }
        await state.recordCacheReset()
    }

    public func disconnect() async {
        await scheduledEditingLifetime.close()
        stopScheduledSendPoller()
        await attachmentIndexer?.stop()
        cancelBackgroundWork()
        cancelRemoteDraftDiscovery()
        deferredStartupLock.withLock { didStartDeferredStartupWork = false }
        cancelBackgroundRefreshTasks()
        cancelBackgroundDateRepairTasks()
        await headerCache?.flushPendingWrites()
        await disconnectSessionOperation?(configuration)
        freshDeliveryRegistry.removeAll()
        await state.disconnect()
    }

    public func flushLocalCaches() async {
        await attachmentIndexer?.stop()
        await headerCache?.flushPendingWrites()
    }

    /// Local attachment-content matches for cached search results (ADR-0078 §5).
    public func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] {
        guard attachmentIndexConsent?.isEnabled(accountID: account.id) == true else {
            return [:]
        }
        return await localSearchIndex?.matchedAttachmentNames(
            matching: query, account: account, messageIDs: messageIDs
        ) ?? [:]
    }

    /// Size of this account's local attachment-content index (ADR-0078).
    public func attachmentIndexBytes() async -> Int {
        await localSearchIndex?.attachmentIndexBytes(accountID: account.id) ?? 0
    }

    /// Clears the attachment index and re-sweeps cached sources (Mail Storage
    /// "Rebuild" action). Respects the current consent flag.
    public func rebuildAttachmentIndex() async {
        await attachmentIndexer?.rebuild()
    }

    /// Removes every indexed attachment row and stops indexing work.
    public func removeAttachmentIndex() async {
        await attachmentIndexer?.disable()
    }

    /// Re-applies the consent boundary: enabling starts a sweep; disabling
    /// stops work and removes every indexed row for this account.
    func attachmentIndexingConsentChanged() async {
        guard let attachmentIndexConsent else { return }
        if attachmentIndexConsent.isEnabled(accountID: account.id) {
            await attachmentIndexer?.sweep()
        } else {
            await attachmentIndexer?.disable()
        }
    }

    /// Cached messages eligible for attachment indexing, read from caches only.
    private func attachmentSweepEntries() async -> [AttachmentIndexer.SweepEntry] {
        let folders: [Folder]
        if let cached = await folderCache?.snapshot(accountID: account.id)?.folders {
            folders = cached
        } else {
            folders = await (try? state.requireConnectedFolders()) ?? []
        }
        var entries: [AttachmentIndexer.SweepEntry] = []
        for folder in folders {
            let candidates = await cachedHeadersForEnumeration(folder: folder)
            for header in candidates where header.hasAttachments {
                entries.append(.init(messageID: header.id, folderID: folder.id))
            }
        }
        return entries
    }

    /// Spawns a tracked fire-and-forget task that is cancelled on `disconnect()`.
    func trackBackgroundWork(_ work: @escaping @Sendable () async -> Void) {
        let id = UUID()
        let task = Task(priority: .utility) { [weak self] in
            await Task.yield()
            await work()
            self?.finishBackgroundWork(id: id)
        }
        backgroundWorkLock.withLock { backgroundWorkTasks[id] = task }
    }

    private func finishBackgroundWork(id: UUID) {
        _ = backgroundWorkLock.withLock {
            backgroundWorkTasks.removeValue(forKey: id)
        }
    }

    private func cachedMessageCacheSizeBytesForSyncHealth() -> Int {
        scheduleMessageCacheSizeRefreshIfNeeded()
        return cacheSizeMetricsLock.withLock { cachedMessageCacheSizeBytes }
    }

    private func scheduleMessageCacheSizeRefreshIfNeeded() {
        let shouldRefresh = cacheSizeMetricsLock.withLock { () -> Bool in
            guard !cacheSizeMetricsRefreshInFlight else { return false }
            if let lastCacheSizeMetricsRefreshAt,
               Date().timeIntervalSince(lastCacheSizeMetricsRefreshAt) < Self.cacheSizeMetricsRefreshInterval {
                return false
            }
            cacheSizeMetricsRefreshInFlight = true
            return true
        }
        guard shouldRefresh else { return }

        let accountID = account.id
        let sourceCache = sourceCache
        let bodyCache = bodyCache
        Task(priority: .utility) { [weak self] in
            let sourceCacheBytes = await sourceCache?.sizeBytes(accountID: accountID) ?? 0
            let bodyCacheBytes = await bodyCache?.sizeBytes(accountID: accountID) ?? 0
            guard !Task.isCancelled, let self else { return }
            cacheSizeMetricsLock.withLock {
                self.cachedMessageCacheSizeBytes = sourceCacheBytes + bodyCacheBytes
                self.lastCacheSizeMetricsRefreshAt = Date()
                self.cacheSizeMetricsRefreshInFlight = false
            }
        }
    }

    private func cancelBackgroundWork() {
        let tasks = backgroundWorkLock.withLock {
            let snapshot = Array(backgroundWorkTasks.values)
            backgroundWorkTasks.removeAll()
            return snapshot
        }
        for task in tasks {
            task.cancel()
        }
    }

    public func replayOfflineMutations() async {
        _ = try? await replayPendingMutations()
    }

    public func replayOfflineMutations(processSends: Bool) async {
        _ = try? await replayPendingMutations(processSends: processSends)
    }

    public func folders() async throws -> [Folder] {
        try await state.requireConnectedFolders()
    }

    public func folders(in sourceID: MailSourceID) async throws -> [Folder] {
        try validateSourceID(sourceID)
        return try await folders()
    }

    public func cachedFolders() async throws -> [Folder] {
        if let connected = try? await state.requireConnectedFolders(), !connected.isEmpty {
            return connected
        }
        if let cached = await folderCache?.snapshot(accountID: account.id)?.folders, !cached.isEmpty {
            return cached
        }
        throw MailBackendError.notConnected
    }

    public func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder] {
        try validateSourceID(sourceID)
        return try await cachedFolders()
    }

    public func refresh(folder: Folder) async throws {
        await state.recordActiveMessageFolder(folder.id)
        try await connect()
        try await refreshConnectedFolderFirstPage(folder)
    }

    public func refresh(folder: Folder, in sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await refresh(folder: folder)
    }

    private func refreshConnectedFolderFirstPage(_ folder: Folder) async throws {
        guard listMessagesOperation != nil else { return }
        try Task.checkCancellation()
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache { try await indexed.prepare(folderID: folder.id) }
        let pendingRecovery = try await (localSearchIndex as? any IMAPHeaderPageIndex)?
            .hasPendingIMAPRecovery(folderID: folder.id, account: account) ?? false

        // CONDSTORE delta-sync: if we have a modseq watermark and a delta-sync
        // operation, check whether anything changed before doing a full fetch.
        if condstoreSyncOperation != nil,
           let cachedModSeq = await cachedHeaderMetadata(folderID: folder.id)?.highestModSeq {
            if let result = try? await condstoreSyncWithAuthenticatedOAuthRetry(
                folderID: folder.id,
                sinceModSeq: cachedModSeq
            ) {
                // A changed UIDVALIDITY (mailbox recreated/renumbered) invalidates
                // the cache even when HIGHESTMODSEQ coincidentally matches. Reconcile
                // it first and never take the "nothing changed" early-return when it
                // changed — fall through to a full refetch instead.
                let uidValidityChanged = await reconcileUIDValidity(result.uidValidity, folderID: folder.id)
                // An edit can have failed after the server's copy was already known to be gone. Only a
                // listing shows that, and until then Drafts would not show the edit.
                let hasUnsyncedDrafts = folder.role == .drafts ? await !unsyncedServerDrafts().isEmpty : false
                if !pendingRecovery, !hasUnsyncedDrafts, !uidValidityChanged,
                   let newModSeq = result.highestModSeq, newModSeq == cachedModSeq {
                    // Nothing changed — skip the full header fetch entirely.
                    await state.clearBackgroundSyncFailure()
                    return
                }
                // Apply flag changes for messages already in cache.
                if !uidValidityChanged, !result.changes.isEmpty {
                    await applyCONDSTOREFlagChanges(result.changes, folderID: folder.id, newHighestModSeq: result.highestModSeq)
                } else if !uidValidityChanged, let newModSeq = result.highestModSeq {
                    await updateCachedHighestModSeq(newModSeq, folderID: folder.id)
                }
                // Fall through to full fetch so new messages are picked up.
            }
        }

        let draftActivity = idleDraftActivity()
        let page = try await listMessagesWithAuthenticatedOAuthRetry(
            folderID: folder.id,
            pageToken: nil,
            limit: 50
        )
        try Task.checkCancellation()
        await recordGmailLabelSupport(from: page)
        let headers = page.messages.map { Self.header(from: $0, folderID: folder.id) }
        await reconcileUIDValidity(page.uidValidity, folderID: folder.id)
        let headerChangeEvents = await reconcileFirstPageHeaderChanges(
            headers,
            folderID: folder.id,
            removesMissingHeaders: page.nextPageToken == nil
        )
        await cacheHeaders(
            headers,
            folderID: folder.id,
            uidValidity: page.uidValidity,
            highestModSeq: page.highestModSeq,
            nextPageToken: page.nextPageToken
        )
        await emit(headerChangeEvents)
        let headerDatesByID = Dictionary(
            headers.map { ($0.id, $0.internalDate) },
            uniquingKeysWith: { first, _ in first }
        )
        await state.recordListedMessageIDs(
            headers.map(\.id),
            folderID: folder.id,
            isCompleteFolderWindow: page.nextPageToken == nil,
            onFreshlyAdded: folder.role == .inbox ? { [freshDeliveryRegistry] addedIDs in
                freshDeliveryRegistry.record(addedIDs.map { (id: $0, messageDate: headerDatesByID[$0] ?? nil) })
            } : nil
        )
        await releaseMissingDraftUIDs(in: folder, firstPage: page, since: draftActivity)
        await state.clearBackgroundSyncFailure()
    }

    public func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        try await state.requireConnected()
        guard let createFolderOperation else {
            throw MailBackendError.notSupported(.folderCreate)
        }
        let folderID = await folderID(name: name, parentID: parentID)
        try await withAuthenticatedOAuthRetry { credential in
            try await createFolderOperation(self.configuration, credential, folderID)
        }
        try await connect()
        return await state.folder(id: folderID) ?? Folder(
            id: folderID,
            name: name,
            role: .custom,
            parentID: parentID
        )
    }

    public func createFolder(
        name: String,
        parentID: Folder.ID?,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try validateSourceID(sourceID)
        return try await createFolder(name: name, parentID: parentID)
    }

    public func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        try await state.requireConnected()
        guard let renameFolderOperation else {
            throw MailBackendError.notSupported(.folderRename)
        }
        let currentFolder = await state.folder(id: id)
        let parentID = currentFolder?.parentID ?? Self.parentFolderID(from: id)
        let newFolderID = await folderID(name: name, parentID: parentID)
        let staleFolderIDs = await state.folderAndSubfolderIDs(of: id)
        try await withAuthenticatedOAuthRetry { credential in
            try await renameFolderOperation(self.configuration, credential, id, newFolderID)
        }
        await clearCaches(ofFolders: staleFolderIDs)
        try await connect()
        return await state.folder(id: newFolderID) ?? Folder(
            id: newFolderID,
            name: name,
            role: currentFolder?.role ?? .custom,
            parentID: parentID
        )
    }

    public func renameFolder(
        id: Folder.ID,
        name: String,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try validateSourceID(sourceID)
        return try await renameFolder(id: id, name: name)
    }

    public func deleteFolder(id: Folder.ID) async throws {
        try await state.requireConnected()
        guard let deleteFolderOperation else {
            throw MailBackendError.notSupported(.folderDelete)
        }
        try await prepareIndexedHeaderCaches(folderIDs: [id])
        let staleFolderIDs = await state.folderAndSubfolderIDs(of: id)
        try await withAuthenticatedOAuthRetry { credential in
            try await deleteFolderOperation(self.configuration, credential, id)
        }
        await clearCaches(ofFolders: staleFolderIDs)
        try await connect()
    }

    public func deleteFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await deleteFolder(id: id)
    }

    public func flushFolder(id: Folder.ID) async throws {
        try await state.requireConnected()
        guard listMessagesOperation != nil,
              let permanentlyDeleteMessagesOperation
        else {
            throw MailBackendError.notSupported(.folderFlush)
        }

        try await prepareIndexedHeaderCaches(folderIDs: [id])
        var pageToken: String?
        var visitedPageTokens = Set<String>()
        while true {
            if let pageToken,
               !visitedPageTokens.insert(pageToken).inserted {
                throw MailBackendError.backendSpecific(
                    message: String(
                        localized: "The mail server sent the same messages twice. Refresh the mailbox and try again.",
                        bundle: .module
                    )
                )
            }
            let page = try await listMessagesWithAuthenticatedOAuthRetry(
                folderID: id,
                pageToken: pageToken,
                limit: 100
            )
            let uids = page.messages.map(\.uid)
            if !uids.isEmpty {
                try await withAuthenticatedOAuthRetry { credential in
                    try await permanentlyDeleteMessagesOperation(
                        self.configuration,
                        credential,
                        id,
                        uids
                    )
                }
                // Page by page, so a failure later on leaves the list and the caches as the server has them.
                await removeCachedMessageSources(folderID: id, uids: uids)
                await removeCachedHeaders(folderID: id, uids: uids)
                await state.emit(.messagesRemoved(folderID: id, messageIDs: Self.messageIDs(folderID: id, uids: uids)))
            }
            guard let nextPageToken = page.nextPageToken else { break }
            pageToken = nextPageToken
        }
        await clearCaches(ofFolders: [id])
        await state.emit(.folderRefreshed(folderID: id))
    }

    public func flushFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await flushFolder(id: id)
    }

    public func messages(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await messages(in: folder, pageToken: pageToken, recordsActiveFolder: true)
    }

    public func enumerateMessages(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await messages(in: folder, pageToken: pageToken, recordsActiveFolder: false, allowsCacheFallback: false)
    }

    public func enumerateMessages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try validateSourceID(sourceID)
        return try await messages(in: folder, pageToken: pageToken, recordsActiveFolder: false, allowsCacheFallback: false)
    }

    /// Every listing path — live FETCH, header cache, search index, offline
    /// fallback — funnels through here, so conversations are resolved exactly
    /// once, against everything currently known about the folder (ADR-0052).
    private func messages(
        in folder: Folder,
        pageToken: String?,
        recordsActiveFolder: Bool,
        allowsCacheFallback: Bool = true
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        // Bulk enumeration reports only what the server holds.
        var localDrafts = pageToken == nil && allowsCacheFallback && folder.role == .drafts
            ? await localOnlyDraftHeaders(folderID: folder.id) : []
        let page: (headers: [MessageHeader], nextPageToken: String?)
        do {
            page = try await unthreadedMessages(
                in: folder,
                pageToken: pageToken,
                recordsActiveFolder: recordsActiveFolder,
                allowsCacheFallback: allowsCacheFallback
            )
        } catch {
            guard !localDrafts.isEmpty, Self.shouldUseCacheFallback(for: error) else { throw error }
            return (localDrafts, nil)
        }
        // The listing can show that the server copy of an unsaved edit is gone.
        if pageToken == nil, allowsCacheFallback, folder.role == .drafts {
            let known = Set(localDrafts.map(\.id))
            let current = await localOnlyDraftHeaders(folderID: folder.id)
            localDrafts += current.filter { !known.contains($0.id) }
        }
        return await (
            headers: localDrafts + threadedHeaders(page.headers, folderID: folder.id),
            nextPageToken: page.nextPageToken
        )
    }

    /// Per-folder incremental thread resolvers. Each resolver diffs the
    /// known header set on the fields resolution reads, so a flag update is
    /// `.unchanged` and a new page only extends the forest — union-find and
    /// naming no longer re-run over the whole cached folder.
    private let threadResolutionLock = NSLock()
    private var threadResolvers: [Folder.ID: IncrementalThreadResolver] = [:]

    /// Resolves conversations for `headers` against the folder's cached
    /// headers, so a reply that arrives on page 2 still joins the message it
    /// answers on page 1. Resolution is pure and idempotent: it reads
    /// `messageID`/`inReplyTo` and never its own output.
    private func threadedHeaders(
        _ headers: [MessageHeader],
        folderID: Folder.ID
    ) async -> [MessageHeader] {
        guard headers.contains(where: { $0.inReplyTo != nil }) || headers.count > 1 else {
            return headers
        }
        let cached: [MessageHeader]
        if headerCache is IndexedIMAPMailboxHeaderCache, let index = localSearchIndex as? any IMAPHeaderPageIndex {
            cached = await (try? index.imapThreadingHeaders(for: headers, folderID: folderID, account: account)) ?? []
        } else {
            cached = await cachedHeaderSnapshot(folderID: folderID)?.headers ?? []
        }
        guard !cached.isEmpty else {
            return MessageThreadResolver.resolved(headers)
        }
        let startedAt = Date()
        let headerIDs = Set(headers.map(\.id))
        let known = headers + cached.filter { !headerIDs.contains($0.id) }
        // The page's ids are looked up one at a time so a warm listing does
        // not build an N-entry threadID dictionary.
        let (update, pageThreadIDs) = threadResolutionLock.withLock {
            var resolver = threadResolvers[folderID] ?? IncrementalThreadResolver()
            let update = resolver.update(with: known)
            let ids = headers.map { resolver.threadID(for: $0.id) }
            threadResolvers[folderID] = resolver
            return (update, ids)
        }
        let updateDescription: String
        switch update {
        case .unchanged:
            updateDescription = "unchanged"
        case .incremental(let added):
            updateDescription = "incremental added=\(added)"
        case .rebuilt(let reason):
            updateDescription = "rebuilt reason=\(reason)"
        }
        MailPerformanceDiagnostics.logThreadResolution(
            inputCount: known.count,
            hit: update == .unchanged,
            update: updateDescription,
            durationMilliseconds: MailPerformanceDiagnostics.durationMilliseconds(since: startedAt)
        )
        return zip(headers, pageThreadIDs).map { header, threadID in
            guard let threadID, threadID != header.threadID else {
                return header
            }
            return header.withThreadID(threadID)
        }
    }

    private func unthreadedMessages(
        in folder: Folder,
        pageToken: String?,
        recordsActiveFolder: Bool,
        allowsCacheFallback: Bool
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Messages Page")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        let pageTokenPresent = pageToken != nil
        func durationMilliseconds() -> Int {
            MailPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
        }
        func logFinished(
            path: MailPerformanceDiagnostics.MessagePagePath,
            headers: [MessageHeader],
            nextPageToken: String?
        ) {
            MailPerformanceDiagnostics.logMessagePageFinished(
                path: path,
                pageTokenPresent: pageTokenPresent,
                resultCount: headers.count,
                hasNextPage: nextPageToken != nil,
                durationMilliseconds: durationMilliseconds()
            )
        }

        if pageToken == nil, recordsActiveFolder {
            await state.recordActiveMessageFolder(folder.id)
        }
        if allowsCacheFallback, let cachedPage = await cachedMessagePage(in: folder, pageToken: pageToken) {
            await state.recordListedMessageIDs(
                cachedPage.headers.map(\.id),
                folderID: folder.id,
                isCompleteFolderWindow: cachedPage.nextPageToken == nil,
                emitAddedEvents: pageToken == nil
            )
            if pageToken == nil {
                scheduleFirstPageRefreshAfterCachedReturn(folder)
            }
            logFinished(
                path: .cacheHit,
                headers: cachedPage.headers,
                nextPageToken: cachedPage.nextPageToken
            )
            return cachedPage
        }

        do {
            try await state.requireConnected()
        } catch {
            // Bulk enumeration must not report a partial offline cache as the full folder.
            guard allowsCacheFallback else { throw error }
            if let indexedPage = await localSearchIndex?.cachedHeaders(
                for: folder,
                account: account,
                pageToken: pageToken
            ) {
                await state.recordListedMessageIDs(
                    indexedPage.headers.map(\.id),
                    folderID: folder.id,
                    isCompleteFolderWindow: indexedPage.nextPageToken == nil
                )
                logFinished(
                    path: .cacheHit,
                    headers: indexedPage.headers,
                    nextPageToken: indexedPage.nextPageToken
                )
                return indexedPage
            }
            // Offline while paginating a cache-served folder: the first page
            // already returned every cached header, so there's nothing more to
            // serve offline. End pagination gracefully rather than surfacing a
            // notConnected error in the flow this branch makes cache-first.
            if pageToken != nil, Self.shouldUseCacheFallback(for: error) {
                logFinished(path: .offlinePaginationEnd, headers: [], nextPageToken: nil)
                return (headers: [], nextPageToken: nil)
            }
            MailPerformanceDiagnostics.logMessagePageFailed(
                pageTokenPresent: pageTokenPresent,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
        guard listMessagesOperation != nil else {
            if allowsCacheFallback, pageToken == nil, !(headerCache is IndexedIMAPMailboxHeaderCache),
               let cachedSnapshot = await cachedHeaderSnapshot(folderID: folder.id) {
                let repairedSnapshot = await repairedCachedHeaderSnapshotIfNeeded(
                    cachedSnapshot,
                    folderID: folder.id
                )
                await state.recordListedMessageIDs(
                    repairedSnapshot.headers.map(\.id),
                    folderID: folder.id
                )
                logFinished(
                    path: .cacheFallback,
                    headers: repairedSnapshot.headers,
                    nextPageToken: repairedSnapshot.nextPageToken
                )
                return (
                    headers: repairedSnapshot.headers,
                    nextPageToken: repairedSnapshot.nextPageToken
                )
            }
            let error = MailBackendError.notSupported(capabilities)
            MailPerformanceDiagnostics.logMessagePageFailed(
                pageTokenPresent: pageTokenPresent,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
        do {
            let draftActivity = idleDraftActivity()
            let page = try await listMessagesWithAuthenticatedOAuthRetry(
                folderID: folder.id,
                pageToken: pageToken,
                limit: 50
            )
            await recordGmailLabelSupport(from: page)
            let headers = page.messages.map { Self.header(from: $0, folderID: folder.id) }
            if pageToken == nil {
                await reconcileUIDValidity(page.uidValidity, folderID: folder.id)
                let headerChangeEvents = await reconcileFirstPageHeaderChanges(
                    headers,
                    folderID: folder.id,
                    removesMissingHeaders: page.nextPageToken == nil
                )
                await cacheHeaders(
                    headers,
                    folderID: folder.id,
                    uidValidity: page.uidValidity,
                    highestModSeq: page.highestModSeq,
                    nextPageToken: page.nextPageToken
                )
                await emit(headerChangeEvents)
                let headerDatesByID = Dictionary(
                    headers.map { ($0.id, $0.internalDate) },
                    uniquingKeysWith: { first, _ in first }
                )
                await state.recordListedMessageIDs(
                    headers.map(\.id),
                    folderID: folder.id,
                    isCompleteFolderWindow: page.nextPageToken == nil,
                    onFreshlyAdded: folder.role == .inbox ? { [freshDeliveryRegistry] addedIDs in
                        freshDeliveryRegistry.record(addedIDs.map { (id: $0, messageDate: headerDatesByID[$0] ?? nil) })
                    } : nil
                )
                await releaseMissingDraftUIDs(in: folder, firstPage: page, since: draftActivity)
            } else {
                if await reconcileUIDValidity(page.uidValidity, folderID: folder.id) {
                    // The page token and the rows already listed use the old numbering. The refresh that was just
                    // announced lists the folder from the start, and a caller that needs every message must fail.
                    guard allowsCacheFallback else {
                        throw MailBackendError.backendSpecific(message: String(
                            localized: "The folder was changed on the server, and Brev can't find the messages any more.",
                            bundle: .module
                        ))
                    }
                    logFinished(path: .server, headers: [], nextPageToken: nil)
                    return (headers: [], nextPageToken: nil)
                }
                var headerChangeEvents: [MailEvent] = []
                if let updateEvent = await cachedHeaderUpdateEvent(
                    headers,
                    folderID: folder.id
                ) {
                    headerChangeEvents.append(updateEvent)
                }
                if let removalEvent = await reconcileCachedPageRemovals(
                    headers,
                    folderID: folder.id,
                    pageToken: pageToken
                ) {
                    headerChangeEvents.append(removalEvent)
                }
                await cacheHeaders(
                    headers,
                    folderID: folder.id,
                    nextPageToken: page.nextPageToken,
                    mergingWithExisting: true,
                    loadedPageToken: pageToken
                )
                await emit(headerChangeEvents)
            }
            logFinished(path: .server, headers: headers, nextPageToken: page.nextPageToken)
            return (
                headers: headers,
                nextPageToken: page.nextPageToken
            )
        } catch {
            if allowsCacheFallback, pageToken == nil,
               Self.shouldUseCacheFallback(for: error),
               !(headerCache is IndexedIMAPMailboxHeaderCache),
               let cachedSnapshot = await cachedHeaderSnapshot(folderID: folder.id) {
                let repairedSnapshot = await repairedCachedHeaderSnapshotIfNeeded(
                    cachedSnapshot,
                    folderID: folder.id
                )
                await state.recordListedMessageIDs(
                    repairedSnapshot.headers.map(\.id),
                    folderID: folder.id,
                    isCompleteFolderWindow: repairedSnapshot.nextPageToken == nil
                )
                logFinished(
                    path: .cacheFallback,
                    headers: repairedSnapshot.headers,
                    nextPageToken: repairedSnapshot.nextPageToken
                )
                return (
                    headers: repairedSnapshot.headers,
                    nextPageToken: repairedSnapshot.nextPageToken
                )
            }
            // Connection lost mid-pagination — stop gracefully rather than
            // throwing, leaving the already-shown cached headers in place.
            if allowsCacheFallback, pageToken != nil, Self.shouldUseCacheFallback(for: error) {
                logFinished(path: .offlinePaginationEnd, headers: [], nextPageToken: nil)
                return (headers: [], nextPageToken: nil)
            }
            MailPerformanceDiagnostics.logMessagePageFailed(
                pageTokenPresent: pageTokenPresent,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
    }

    /// Internal pagination tokens keep local cache offsets separate from
    /// provider-owned IMAP cursors, which are opaque and must never be passed
    /// to the SQLite index.
    private enum CachedMessagePageToken {
        private static let indexPrefix = "__brev_cache_index__:"
        private static let snapshotPrefix = "__brev_cache_snapshot__:"

        case index(offset: Int, indexPageToken: String)
        case snapshot(offset: Int)

        init?(rawValue: String) {
            if rawValue.hasPrefix(Self.indexPrefix) {
                let payload = rawValue.dropFirst(Self.indexPrefix.count)
                let parts = payload.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let offset = Int(parts[0]), offset >= 0,
                      let data = Data(base64Encoded: String(parts[1])),
                      let indexPageToken = String(data: data, encoding: .utf8)
                else {
                    return nil
                }
                self = .index(offset: offset, indexPageToken: indexPageToken)
                return
            }
            guard rawValue.hasPrefix(Self.snapshotPrefix),
                  let offset = Int(rawValue.dropFirst(Self.snapshotPrefix.count)), offset >= 0
            else {
                return nil
            }
            self = .snapshot(offset: offset)
        }

        static func index(offset: Int, indexPageToken: String) -> String {
            "\(indexPrefix)\(offset):\(Data(indexPageToken.utf8).base64EncodedString())"
        }

        static func snapshot(offset: Int) -> String {
            "\(snapshotPrefix)\(offset)"
        }
    }

    /// Returns a bounded locally cached page when one exists. The SQLite index
    /// is authoritative because it pages a large mailbox without decoding or
    /// handing every cached header to SwiftUI. The file snapshot remains a
    /// migration/offline fallback until its rows have reached the index.
    private func cachedMessagePage(
        in folder: Folder,
        pageToken: String?
    ) async -> (headers: [MessageHeader], nextPageToken: String?)? {
        if let pageToken,
           let cachedToken = CachedMessagePageToken(rawValue: pageToken) {
            switch cachedToken {
            case .index(let offset, let indexPageToken):
                return await cachedLocalIndexPage(
                    in: folder,
                    indexPageToken: indexPageToken,
                    offset: offset
                )
            case .snapshot(let offset):
                if headerCache is IndexedIMAPMailboxHeaderCache {
                    return await cachedLocalIndexPage(in: folder, indexPageToken: nil, offset: 0)
                }
                return await cachedHeaderSnapshotPage(in: folder, offset: offset)
            }
        }

        guard pageToken == nil else { return nil }
        if let indexedPage = await cachedLocalIndexPage(
            in: folder,
            indexPageToken: nil,
            offset: 0
        ) {
            return indexedPage
        }
        guard !(headerCache is IndexedIMAPMailboxHeaderCache) else { return nil }
        return await cachedHeaderSnapshotPage(in: folder, offset: 0)
    }

    private func cachedLocalIndexPage(
        in folder: Folder,
        indexPageToken: String?,
        offset: Int
    ) async -> (headers: [MessageHeader], nextPageToken: String?)? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do { try await indexed.prepare(folderID: folder.id) } catch { return nil }
        }
        guard let indexedPage = await localSearchIndex?.cachedHeaders(
            for: folder,
            account: account,
            pageToken: indexPageToken
        ) else {
            return nil
        }

        let nextPageToken: String?
        if let nextIndexPageToken = indexedPage.nextPageToken {
            nextPageToken = CachedMessagePageToken.index(
                offset: offset + indexedPage.headers.count,
                indexPageToken: nextIndexPageToken
            )
        } else if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do { nextPageToken = try await indexed.metadata(folderID: folder.id)?.nextPageToken } catch { return nil }
        } else if let snapshot = await cachedHeaderSnapshot(folderID: folder.id),
                  snapshot.headers.count > offset + indexedPage.headers.count {
            nextPageToken = CachedMessagePageToken.snapshot(
                offset: offset + indexedPage.headers.count
            )
        } else {
            nextPageToken = await cachedHeaderSnapshot(folderID: folder.id)?.nextPageToken
        }

        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache, sourceCache != nil,
           indexedPage.headers.contains(where: { Self.needsDateRepair($0.date) && !isKnownUnrepairableDate($0.id) }) {
            trackBackgroundWork { [weak self] in
                guard let self,
                      let invalid = try? await indexed.index.selectIMAPHeaders(
                          .invalidDates,
                          folderID: folder.id,
                          account: account
                      ),
                      !invalid.isEmpty else { return }
                await performDateRepair(IMAPMailboxHeaderCacheSnapshot(headers: invalid), folderID: folder.id)
            }
        }
        return (headers: indexedPage.headers, nextPageToken: nextPageToken)
    }

    private func cachedHeaderSnapshotPage(
        in folder: Folder,
        offset: Int
    ) async -> (headers: [MessageHeader], nextPageToken: String?)? {
        guard let snapshot = await cachedHeaderSnapshot(folderID: folder.id) else {
            return nil
        }
        let repairedSnapshot = await repairedCachedHeaderSnapshotIfNeeded(
            snapshot,
            folderID: folder.id
        )
        let start = min(offset, repairedSnapshot.headers.count)
        let end = min(start + Self.cachedMessagePageSize, repairedSnapshot.headers.count)
        let nextPageToken = end < repairedSnapshot.headers.count
            ? CachedMessagePageToken.snapshot(offset: end)
            : repairedSnapshot.nextPageToken
        return (
            headers: Array(repairedSnapshot.headers[start ..< end]),
            nextPageToken: nextPageToken
        )
    }

    /// Most recent background first-page refresh task per folder, spawned after
    /// serving a cached page. Keyed by folder so a new request cancels the prior
    /// in-flight one (N rapid reloads → 1 fetch) and `disconnect()` can cancel
    /// them all rather than leaving fetches running against a closed session.
    private let backgroundRefreshLock = NSLock()
    private var backgroundRefreshTasks: [Folder.ID: BackgroundFirstPageRefresh] = [:]
    /// Folders whose first-page refresh a foreground read cancelled, re-queued
    /// after the final foreground read so the refresh still runs. Guarded by
    /// `backgroundRefreshLock`, like the task map, so cancelling, completing
    /// and disconnecting update both together.
    private var foregroundCancelledRefreshFolders: [Folder.ID: Folder] = [:]

    private struct BackgroundFirstPageRefresh {
        let id: UUID
        let folder: Folder
        let task: Task<Void, Never>
    }

    private func scheduleFirstPageRefreshAfterCachedReturn(_ folder: Folder) {
        guard listMessagesOperation != nil else { return }
        let id = UUID()
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            // Drop the finished entry so a later foreground read re-queues
            // only refreshes it actually cancelled.
            defer { finishBackgroundRefresh(folderID: folder.id, id: id) }
            do {
                try await Task.sleep(nanoseconds: IMAPBackgroundRefreshPolicy.graceNanoseconds)
                try Task.checkCancellation()
                try await refreshConnectedFolderFirstPage(folder)
            } catch is CancellationError {
                // A newer refresh cancelled this one — not a user-facing failure.
            } catch {
                await state.recordBackgroundSyncFailure(
                    Self.userFacingDescription(for: error),
                    requiresReauthentication: Self.isAuthenticationFailure(error)
                )
            }
        }
        let previous: Task<Void, Never>? = backgroundRefreshLock.withLock {
            let existing = backgroundRefreshTasks[folder.id]?.task
            backgroundRefreshTasks[folder.id] = BackgroundFirstPageRefresh(id: id, folder: folder, task: task)
            return existing
        }
        previous?.cancel()
    }

    private func finishBackgroundRefresh(folderID: Folder.ID, id: UUID) {
        backgroundRefreshLock.withLock {
            guard backgroundRefreshTasks[folderID]?.id == id else { return }
            backgroundRefreshTasks[folderID] = nil
            // This refresh ran after any earlier one a foreground read
            // cancelled, so that one need not be re-queued.
            foregroundCancelledRefreshFolders[folderID] = nil
        }
    }

    /// Cancels pending first-page refreshes. A foreground read remembers
    /// their folders for `endForegroundIMAPRead`; otherwise (`disconnect()`)
    /// remembered folders are dropped too.
    private func cancelBackgroundRefreshTasks(rememberingFolders: Bool = false) {
        let tasks = backgroundRefreshLock.withLock { () -> [Task<Void, Never>] in
            let refreshes = Array(backgroundRefreshTasks.values)
            backgroundRefreshTasks.removeAll()
            if rememberingFolders {
                for refresh in refreshes {
                    foregroundCancelledRefreshFolders[refresh.folder.id] = refresh.folder
                }
            } else {
                foregroundCancelledRefreshFolders.removeAll()
            }
            return refreshes.map(\.task)
        }
        for task in tasks {
            task.cancel()
        }
    }

    /// Lets foreground body reads take the IMAP command session before stale
    /// refreshes and draft discovery. Both resume after the final concurrent
    /// foreground read rather than being dropped for this connection: the
    /// cached-page refresh is what notices a changed UIDVALIDITY on relaunch.
    private func beginForegroundIMAPRead() {
        cancelBackgroundRefreshTasks(rememberingFolders: true)
        let task = remoteDraftDiscoveryLock.withLock { () -> Task<Void, Never>? in
            foregroundIMAPReadCount += 1
            guard let remoteDraftDiscoveryTask else { return nil }
            self.remoteDraftDiscoveryTask = nil
            hasPendingRemoteDraftDiscoveryRetry = true
            return remoteDraftDiscoveryTask.task
        }
        task?.cancel()
    }

    private func endForegroundIMAPRead() {
        let (isLastRead, shouldResume) = remoteDraftDiscoveryLock.withLock { () -> (Bool, Bool) in
            foregroundIMAPReadCount = max(0, foregroundIMAPReadCount - 1)
            guard foregroundIMAPReadCount == 0 else { return (false, false) }
            let shouldResume = hasPendingRemoteDraftDiscoveryRetry
            hasPendingRemoteDraftDiscoveryRetry = false
            return (true, shouldResume)
        }
        if isLastRead {
            // A cached listing during the read may already have scheduled a
            // newer refresh for the folder; keep that one instead of
            // restarting it.
            let refreshFolders = backgroundRefreshLock.withLock { () -> [Folder] in
                let folders = foregroundCancelledRefreshFolders.values.filter { backgroundRefreshTasks[$0.id] == nil }
                foregroundCancelledRefreshFolders.removeAll()
                return folders
            }
            for folder in refreshFolders {
                scheduleFirstPageRefreshAfterCachedReturn(folder)
            }
        }
        if shouldResume {
            scheduleRemoteDraftDiscovery()
        }
    }

    public func messages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try validateSourceID(sourceID)
        return try await messages(in: folder, pageToken: pageToken)
    }

    public func body(for messageID: String) async throws -> MessageBody {
        try await messageBody(for: messageID, prioritizesForegroundIMAPRead: true)
    }

    private func messageBody(
        for messageID: String,
        prioritizesForegroundIMAPRead: Bool
    ) async throws -> MessageBody {
        if let draft = await localOnlyDrafts(matching: [messageID]).first?.draft {
            return MessageBody(
                messageID: messageID, html: draft.htmlBody, plainText: HTMLTextStripper.plainText(from: draft.htmlBody)
            )
        }
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Body Fetch")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        let reference = try Self.messageReference(from: messageID)
        if let cached = await cachedParsedBody(messageID: messageID) {
            return cached
        }
        if let source = await cachedMessageSource(messageID: messageID) {
            let body = IMAPMessageBodyParser().parse(
                messageID: messageID,
                rawMessage: source.rawMessage
            )
            await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
            return body
        }

        if prioritizesForegroundIMAPRead {
            beginForegroundIMAPRead()
        }
        defer {
            if prioritizesForegroundIMAPRead {
                endForegroundIMAPRead()
            }
        }

        if fetchMessageBodyOperation != nil {
            do {
                try await state.requireConnected()
                let body = try await fetchMessageBodyWithAuthenticatedOAuthRetry(
                    folderID: reference.folderID,
                    uid: reference.uid
                )
                await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
                return body
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // BODYSTRUCTURE is optional in practice: malformed or unusual
                // signed/encrypted MIME intentionally falls back to the proven
                // full-source parser so compatibility is never traded for speed.
                // The swallowed reason must still reach the log — transport and
                // auth failures land here too, and silently retrying them as a
                // full-source fetch hid every live body-load failure.
                Self.bodyFetchLogger.error(
                    "Structured body fetch failed; falling back to full source: \(String(describing: error), privacy: .private)"
                )
            }
        }

        let source = try await loadMessageSource(
            messageID: messageID,
            folderID: reference.folderID,
            uid: reference.uid
        )
        let body = IMAPMessageBodyParser().parse(
            messageID: messageID,
            rawMessage: source.rawMessage
        )
        await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
        return body
    }

    public func body(for messageID: String, sourceID: MailSourceID) async throws -> MessageBody {
        try validateSourceID(sourceID)
        return try await body(for: messageID)
    }

    public func rawSource(for messageID: String) async throws -> String {
        let source = try await loadMessageSource(messageID: messageID)
        return source.rawMessage
    }

    public func rawSource(for messageID: String, sourceID: MailSourceID) async throws -> String {
        try validateSourceID(sourceID)
        return try await rawSource(for: messageID)
    }

    /// Returns original cached bytes or fetches them when only legacy text is cached.
    public func rawMessageData(for messageID: String) async throws -> Data {
        let source = try await loadMessageSource(messageID: messageID, requiresOriginalBytes: true)
        guard let data = source.rawMessageData else { throw MailBackendError.notSupported(capabilities) }
        return data
    }

    /// Reads original bytes only from the explicitly owning mailbox.
    public func rawMessageData(for messageID: String, sourceID: MailSourceID) async throws -> Data {
        try validateSourceID(sourceID)
        return try await rawMessageData(for: messageID)
    }

    /// Read-only enumeration of attachment-bearing messages already in the
    /// local cache (ADR-0044). Reads the injected header + source caches and
    /// parses with the pure `IMAPMessageBodyParser`. It never calls
    /// `requireConnected()` and never fetches or downloads: headers without a
    /// cached source, and messages without attachments, are simply skipped.
    public func cachedAttachmentMessages(in folders: [Folder]) async -> [CachedAttachmentMessage] {
        var messages: [CachedAttachmentMessage] = []
        await visitCachedMessages(in: folders) { messages.append($0) }
        return Task.isCancelled ? [] : messages
    }

    /// Streams from the owning local cache without collecting parsed message bodies.
    public func visitCachedAttachmentMessages(
        in folders: [Folder], sourceID: MailSourceID, visit: (CachedAttachmentMessage) async -> Void
    ) async {
        guard (try? validateSourceID(sourceID)) != nil else { return }
        await visitCachedMessages(in: folders, visit: visit)
    }

    private func visitCachedMessages(in folders: [Folder], visit: (CachedAttachmentMessage) async -> Void) async {
        // Enumerate from the header cache, or fall back to the local search index
        // when no header cache is wired — either can supply the cached headers.
        guard headerCache != nil || localSearchIndex != nil else { return }
        let parser = IMAPMessageBodyParser()
        for folder in folders {
            guard !Task.isCancelled else { return }
            let headers = await cachedHeadersForEnumeration(folder: folder)
            for header in headers {
                guard !Task.isCancelled else { return }
                // Prefer the structured body cache: it is already parsed and
                // avoids reparsing the complete raw source for every
                // attachment-enumeration pass. Keep the source-cache fallback
                // for older stores/accounts that predate the body cache.
                let body: MessageBody?
                if let cachedBody = await cachedParsedBody(messageID: header.id) {
                    body = cachedBody
                } else if let source = await cachedMessageSource(messageID: header.id) {
                    body = parser.parse(messageID: header.id, rawMessage: source.rawMessage)
                } else {
                    body = nil
                }
                guard let body else { continue }
                guard !body.attachments.isEmpty else { continue }
                await visit(CachedAttachmentMessage(folder: folder, header: header, body: body))
            }
        }
    }

    /// Cached headers for read-only enumeration, preferring the header cache and
    /// falling back to the local search index when the cache is absent.
    private func cachedHeadersForEnumeration(folder: Folder) async -> [MessageHeader] {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do {
                try await indexed.prepare(folderID: folder.id)
                var headers = try await indexed.index.selectIMAPHeaders(
                    .attachmentsOrCachedBodies,
                    folderID: folder.id,
                    account: account
                )
                let sourceIDs = await sourceCache?.cachedMessageIDs(accountID: account.id, folderID: folder.id) ?? []
                let bodyIDs = await bodyCache?.cachedMessageIDs(accountID: account.id, folderID: folder.id) ?? []
                let missingIDs = Array(sourceIDs.union(bodyIDs).subtracting(headers.map(\.id))).sorted()
                for offset in stride(from: 0, to: missingIDs.count, by: Self.cachedAttachmentHeaderBatchSize) {
                    if Task.isCancelled { return [] }
                    let end = min(offset + Self.cachedAttachmentHeaderBatchSize, missingIDs.count)
                    headers += try await indexed.index.imapHeaders(
                        ids: Array(missingIDs[offset ..< end]), folderID: folder.id, account: account
                    )
                }
                return headers.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
            } catch { return [] }
        }
        if let snapshot = await headerCache?.snapshot(accountID: account.id, folderID: folder.id) {
            return snapshot.headers
        }
        return await allIndexedHeaders(folder: folder) ?? []
    }

    public func cachedAttachmentMessages(
        in folders: [Folder],
        sourceID: MailSourceID
    ) async -> [CachedAttachmentMessage] {
        guard (try? validateSourceID(sourceID)) != nil else { return [] }
        return await cachedAttachmentMessages(in: folders)
    }

    public func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        if let resource = attachment.resource,
           resource.hasPrefix("imap-part:") {
            if let cached = await state.cachedPartData(forKey: resource) {
                return cached
            }
            let part = try IMAPMessagePartReference(resource: resource)
            let messageReference = try Self.messageReference(from: part.messageID)
            guard fetchMessagePartOperation != nil else {
                throw MailBackendError.notFound(id: attachment.id)
            }
            try await state.requireConnected()
            let cacheResetRevision = await state.currentCacheResetRevision()
            let data = try await fetchMessagePartWithAuthenticatedOAuthRetry(
                folderID: messageReference.folderID,
                uid: messageReference.uid,
                section: part.section,
                transferEncoding: part.transferEncoding
            )
            await state.storeCachedPartData(
                data,
                forKey: resource,
                expectedResetRevision: cacheResetRevision
            )
            return data
        }
        let reference = try Self.attachmentReference(from: attachment)
        let source = try await loadMessageSource(
            messageID: reference.messageID,
            folderID: reference.folderID,
            uid: reference.uid
        )
        guard let data = IMAPMessageBodyParser().attachmentData(
            attachmentIndex: reference.attachmentIndex,
            rawMessage: source.rawMessage
        ) else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        return data
    }

    public func downloadAttachment(
        _ attachment: Attachment,
        sourceID: MailSourceID
    ) async throws -> Data {
        try validateSourceID(sourceID)
        return try await downloadAttachment(attachment)
    }

    public func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        try await setRead(isRead, for: messageIDs, sourceID: nil)
    }

    public func setRead(
        _ isRead: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID
    ) async throws {
        try validateSourceID(sourceID)
        try await setRead(isRead, for: messageIDs, sourceID: Optional(sourceID))
    }

    private func setRead(
        _ isRead: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID?
    ) async throws {
        try await requireServerCopies(of: messageIDs)
        do {
            try await setSystemFlag(.seen, isEnabled: isRead, for: messageIDs)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .setRead(isRead),
                    sourceID: sourceID,
                    messageIDs: messageIDs
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    public func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        try await setFlagged(isFlagged, for: messageIDs, sourceID: nil)
    }

    public func setFlagged(
        _ isFlagged: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID
    ) async throws {
        try validateSourceID(sourceID)
        try await setFlagged(isFlagged, for: messageIDs, sourceID: Optional(sourceID))
    }

    private func setFlagged(
        _ isFlagged: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID?
    ) async throws {
        try await requireServerCopies(of: messageIDs)
        do {
            try await setSystemFlag(.flagged, isEnabled: isFlagged, for: messageIDs)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .setFlagged(isFlagged),
                    sourceID: sourceID,
                    messageIDs: messageIDs
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    public func setJunk(_ isJunk: Bool, for messageIDs: [String]) async throws {
        try await setJunk(isJunk, for: messageIDs, sourceID: nil)
    }

    public func setJunk(
        _ isJunk: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID
    ) async throws {
        try validateSourceID(sourceID)
        try await setJunk(isJunk, for: messageIDs, sourceID: Optional(sourceID))
    }

    private func setJunk(
        _ isJunk: Bool,
        for messageIDs: [String],
        sourceID: MailSourceID?
    ) async throws {
        try await requireServerCopies(of: messageIDs)
        do {
            try await performSetJunk(isJunk, for: messageIDs)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .setJunk(isJunk),
                    sourceID: sourceID,
                    messageIDs: messageIDs
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    /// Moves a folder batch and captures UIDPLUS identifiers for a safe inverse move.
    public func moveWithUndo(messageIDs: [MessageHeader.ID], from sourceFolder: Folder, to destination: Folder,
                             sourceID: MailSourceID) async throws -> MailMoveUndo? {
        try validateSourceID(sourceID)
        guard !messageIDs.isEmpty, sourceFolder.id != destination.id else { return nil }
        if destination.role == .trash, case let localIDs = await localOnlyDrafts(matching: messageIDs).map(\.draft.id),
           !localIDs.isEmpty {
            // A draft without a server copy has nothing to move, so it is deleted, last: a refused
            // server move must not leave only the text on this device erased. Undo restores it from memory.
            let serverIDs = messageIDs.filter { !localIDs.contains($0) }
            let serverUndo = serverIDs.isEmpty ? nil : try await moveWithUndo(
                messageIDs: serverIDs, from: sourceFolder, to: destination, sourceID: sourceID
            )
            guard let restore = try await removeLocalOnlyDrafts(in: localIDs),
                  serverIDs.isEmpty || serverUndo != nil else { return nil }
            return MailMoveUndo(sourceID: sourceID, originalFolder: sourceFolder) {
                // First, because this text exists nowhere else if the server refuses the rest.
                try await restore()
                let restored = try await serverUndo?.restore() ?? [:]
                return localIDs.reduce(into: restored) { $0[$1] = $1 }
            }
        }
        try await requireServerCopies(of: messageIDs)
        guard moveMessagesWithResultOperation != nil else {
            try await move(messageIDs: messageIDs, to: destination, sourceID: sourceID)
            return nil
        }
        let groups = try Self.messageReferencesByFolder(from: messageIDs)
        guard groups.count == 1, let group = groups.first, group.folderID == sourceFolder.id else {
            throw MailBackendError.notFound(id: sourceFolder.id)
        }
        let result: IMAPMoveResult
        do {
            result = try await performMoveWithResult(from: sourceFolder.id, uids: group.uids, to: destination.id)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(kind: .move(folderID: destination.id), sourceID: sourceID, messageIDs: messageIDs), for: error
            ) { return nil }
            throw error
        }
        guard let generation = result.uidValidity,
              Set(result.uidMappings.keys) == Set(group.uids) else { return nil }
        return MailMoveUndo(sourceID: sourceID, originalFolder: sourceFolder) { [self] in
            let restored = try await performMoveWithResult(
                from: destination.id, uids: result.uidMappings.values.sorted(), to: sourceFolder.id,
                expectedGeneration: generation
            )
            return result.uidMappings.reduce(into: [:]) { ids, mapping in
                if let restoredUID = restored.uidMappings[mapping.value] {
                    ids["\(sourceFolder.id):\(mapping.key)"] = "\(sourceFolder.id):\(restoredUID)"
                }
            }
        }
    }

    private func performMoveWithResult(from source: Folder.ID, uids: [Int], to destination: Folder.ID,
                                       expectedGeneration: Int? = nil) async throws -> IMAPMoveResult {
        try await state.requireConnected()
        guard let operation = moveMessagesWithResultOperation else { throw MailBackendError.notSupported(capabilities) }
        try await prepareIndexedHeaderCaches(folderIDs: [source])
        try Task.checkCancellation()
        let result: IMAPMoveResult
        do {
            result = try await withAuthenticatedOAuthRetry { credential in
                try Task.checkCancellation()
                return try await operation(self.configuration, credential, source, uids, destination, expectedGeneration)
            }
        } catch {
            // MOVE can partially succeed before NO or a disconnect. Reconcile
            // both folders instead of treating local rollback as server truth.
            await state.emit(.folderRefreshed(folderID: source))
            await state.emit(.folderRefreshed(folderID: destination))
            throw error
        }
        await removeCachedMessageSources(folderID: source, uids: uids)
        await removeCachedHeaders(folderID: source, uids: uids)
        await state.emit(.messagesRemoved(folderID: source, messageIDs: uids.map { "\(source):\($0)" }))
        await state.emit(.folderRefreshed(folderID: destination))
        return result
    }

    public func move(messageIDs: [String], to folder: Folder) async throws {
        try await move(messageIDs: messageIDs, to: folder, sourceID: nil)
    }

    public func move(
        messageIDs: [String],
        to folder: Folder,
        sourceID: MailSourceID
    ) async throws {
        try validateSourceID(sourceID)
        try await move(messageIDs: messageIDs, to: folder, sourceID: Optional(sourceID))
    }

    private func move(
        messageIDs: [String],
        to folder: Folder,
        sourceID: MailSourceID?
    ) async throws {
        try await requireServerCopies(of: messageIDs)
        do {
            try await performMove(messageIDs: messageIDs, toFolderID: folder.id)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .move(folderID: folder.id),
                    sourceID: sourceID,
                    messageIDs: messageIDs
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    private func performMove(messageIDs: [String], toFolderID folderID: Folder.ID) async throws {
        try await state.requireConnected()
        guard !messageIDs.isEmpty else { return }
        guard let moveMessagesOperation else {
            throw MailBackendError.notSupported(capabilities)
        }

        let groups = try Self.messageReferencesByFolder(from: messageIDs).filter { $0.folderID != folderID }
        try await prepareIndexedHeaderCaches(folderIDs: groups.map(\.folderID))
        try await applyByFolder(groups, of: messageIDs) { group in
            try await withAuthenticatedOAuthRetry { credential in
                try await moveMessagesOperation(
                    self.configuration,
                    credential,
                    group.folderID,
                    group.uids,
                    folderID
                )
            }
            await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
            await removeCachedHeaders(folderID: group.folderID, uids: group.uids)
            await state.emit(.messagesRemoved(
                folderID: group.folderID,
                messageIDs: Self.messageIDs(from: group)
            ))
            await state.emit(.folderRefreshed(folderID: folderID))
        }
    }

    public func copy(messageIDs: [String], to folder: Folder) async throws {
        try await copy(messageIDs: messageIDs, to: folder, sourceID: nil)
    }

    public func copy(
        messageIDs: [String],
        to folder: Folder,
        sourceID: MailSourceID
    ) async throws {
        try validateSourceID(sourceID)
        try await copy(messageIDs: messageIDs, to: folder, sourceID: Optional(sourceID))
    }

    private func copy(
        messageIDs: [String],
        to folder: Folder,
        sourceID: MailSourceID?
    ) async throws {
        try await requireServerCopies(of: messageIDs)
        do {
            try await performCopy(messageIDs: messageIDs, toFolderID: folder.id)
        } catch MutationReplayError.partiallyApplied(let remaining, let error) {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .copy(folderID: folder.id),
                    sourceID: sourceID,
                    messageIDs: remaining
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    /// Copy leaves the originals in place, so — unlike `performMove` — it must
    /// not invalidate the source folder's caches or emit `.messagesRemoved`.
    /// It only refreshes the destination. See ADR-0045. Failures are thrown as
    /// `MutationReplayError.partiallyApplied`, naming the messages left to copy.
    private func performCopy(messageIDs: [String], toFolderID folderID: Folder.ID) async throws {
        var remaining = messageIDs
        var didCopy = false
        var failure: (any Error)?
        do {
            try await state.requireConnected()
            guard !messageIDs.isEmpty else { return }
            guard let copyMessagesOperation else {
                throw MailBackendError.notSupported(capabilities)
            }
            for group in try Self.messageReferencesByFolder(from: messageIDs)
                where group.folderID != folderID {
                try await withAuthenticatedOAuthRetry { credential in
                    try await copyMessagesOperation(
                        self.configuration,
                        credential,
                        group.folderID,
                        group.uids,
                        folderID
                    )
                }
                didCopy = true
                let copied = Set(Self.messageIDs(from: group))
                remaining.removeAll { copied.contains($0) }
            }
        } catch {
            failure = error
        }
        // Refresh the destination once, even when the copy spanned several
        // source folders (the refresh is idempotent for that one folder).
        if didCopy || failure is IMAPCopyOutcomeUnknownError {
            await state.emit(.folderRefreshed(folderID: folderID))
        }
        if let failure {
            throw MutationReplayError.partiallyApplied(remainingMessageIDs: remaining, underlying: failure)
        }
    }

    public func delete(messageIDs: [String]) async throws {
        try await delete(messageIDs: messageIDs, sourceID: nil)
    }

    public func delete(messageIDs: [String], sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await delete(messageIDs: messageIDs, sourceID: Optional(sourceID))
    }

    private func delete(
        messageIDs requestedIDs: [String],
        sourceID: MailSourceID?
    ) async throws {
        let localIDs = await localOnlyDrafts(matching: requestedIDs).map(\.draft.id)
        let messageIDs = requestedIDs.filter { !localIDs.contains($0) }
        if !messageIDs.isEmpty || requestedIDs.isEmpty {
            do {
                try await performDelete(messageIDs: messageIDs)
            } catch {
                guard try await enqueueOfflineMutation(
                    PendingMutation(
                        kind: .delete,
                        sourceID: sourceID,
                        messageIDs: messageIDs
                    ),
                    for: error
                ) else { throw error }
            }
        }
        // Last, so a refused server delete never leaves only the text on this device erased.
        _ = try await removeLocalOnlyDrafts(in: localIDs)
    }

    private func performDelete(messageIDs: [String]) async throws {
        let folders = try await state.requireConnectedFolders()
        guard !messageIDs.isEmpty else { return }

        let trashFolder = folders.first { $0.role == .trash }
        let groups = try Self.messageReferencesByFolder(from: messageIDs)
        try await prepareIndexedHeaderCaches(folderIDs: groups.map(\.folderID))

        try await applyByFolder(groups, of: messageIDs) { group in
            if let trashFolder, group.folderID != trashFolder.id {
                guard let moveMessagesOperation else {
                    throw MailBackendError.notSupported(capabilities)
                }
                try await withAuthenticatedOAuthRetry { credential in
                    try await moveMessagesOperation(
                        self.configuration,
                        credential,
                        group.folderID,
                        group.uids,
                        trashFolder.id
                    )
                }
                await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
                await removeCachedHeaders(folderID: group.folderID, uids: group.uids)
                await state.emit(.messagesRemoved(
                    folderID: group.folderID,
                    messageIDs: Self.messageIDs(from: group)
                ))
                await state.emit(.folderRefreshed(folderID: trashFolder.id))
            } else {
                guard let permanentlyDeleteMessagesOperation else {
                    throw MailBackendError.notSupported(capabilities)
                }
                try await withAuthenticatedOAuthRetry { credential in
                    try await permanentlyDeleteMessagesOperation(
                        self.configuration,
                        credential,
                        group.folderID,
                        group.uids
                    )
                }
                await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
                await removeCachedHeaders(folderID: group.folderID, uids: group.uids)
                await state.emit(.messagesRemoved(
                    folderID: group.folderID,
                    messageIDs: Self.messageIDs(from: group)
                ))
                await state.emit(.folderRefreshed(folderID: group.folderID))
            }
        }
    }

    /// Saves locally before uploading, so a failed upload never loses the text.
    /// The failure is still thrown so the composer can report it.
    public func save(draft submitted: Draft) async throws -> Draft {
        beginDraftActivity()
        defer { endDraftActivity() }
        let wasListedLocally = await !localOnlyDrafts(matching: [submitted.id]).isEmpty
        let draft = await releasingOutdatedUID(submitted)
        let staged = await stageBeforeUpload(draft)
        do {
            let saved = try await uploadDraft(draft, staged: staged)
            // Another editor's edit can still be listed under this ID.
            if wasListedLocally, await localOnlyDrafts(matching: [draft.id]).isEmpty { await emitLocalDraftRemoved(draft.id) }
            return saved
        } catch {
            if !wasListedLocally, let staged, Self.existsOnlyLocally(staged),
               let folder = try? await state.draftsFolder() {
                await state.emit(.folderRefreshed(folderID: folder.id))
            }
            throw error
        }
    }

    /// Returns the local copy that the upload may replace. Another editor's
    /// newer revision stays in place, and a closed session is never written to.
    private func stageBeforeUpload(_ draft: Draft) async -> Draft? {
        let uidValidity = await uidOwner(draft.remoteID, draftID: draft.id).uidValidity
        let isStaged = try? await scheduledEditingLifetime.perform { () async -> Bool in
            if let store = self.draftStagingStore,
               await !store.stageBeforeUpload(draft, accountID: self.account.id, uidValidity: uidValidity) {
                return false
            }
            await self.state.markDraftDirty(self.state.stageDraft(draft, assignLocalID: false))
            return true
        }
        if isStaged == true { return draft }
        guard let draftStagingStore else { return await state.draft(for: draft.id) }
        let stored = await draftStagingStore.draft(accountID: account.id, draftID: draft.id)
        // Another editor's edit that never reached the server exists only here, so no upload replaces it.
        // Under the same UID it is this editor's older edit, and the disk was too full for the new one.
        if stored?.remoteID != draft.remoteID,
           await draftStagingStore.serverState(accountID: account.id, draftID: draft.id)?.isUnsynced == true { return nil }
        return stored
    }

    private func uploadDraft(_ draft: Draft, staged expected: Draft?) async throws -> Draft {
        try await state.requireConnected()
        if let appendDraftMessageOperation,
           let draftsFolder = try await state.draftsFolder() {
            let attachments = try await stagedAttachments(for: draft.attachmentIDs)
            let from = Correspondent(
                name: configuration.displayName,
                email: configuration.emailAddress
            )
            let messageData = MIMEMessageBuilder(
                draft: draft,
                from: from,
                attachments: attachments,
                includeBccHeader: true
            ).build()
            let appended = try await withAuthenticatedOAuthRetry { credential in
                try await appendDraftMessageOperation(
                    self.configuration,
                    credential,
                    draftsFolder.id,
                    messageData,
                    [.draft]
                )
            }
            guard let uid = appended.uid else {
                throw IMAPClientError.malformedResponse("APPEND missing APPENDUID")
            }
            // The answer can be the first sign that the folder was renumbered.
            await reconcileUIDValidity(appended.uidValidity, folderID: draftsFolder.id)
            let previousOwner = await uidOwner(draft.remoteID, draftID: draft.id)
            let uidValidity = await knownUIDValidity(folderID: draftsFolder.id)
            var saved = draft
            saved.remoteID = "\(draftsFolder.id):\(uid)"
            let uploaded = saved
            if let uidValidity {
                await state.recordOpenedUID("\(draftsFolder.id):\(uid)", draftID: draft.id, uidValidity: uidValidity)
            }
            let replacedLocalCopy = try? await scheduledEditingLifetime.perform {
                if let store = self.draftStagingStore {
                    return await store.replaceDraft(
                        uploaded, accountID: self.account.id, ifMatching: expected, uidValidity: uidValidity
                    )
                }
                return await sameIMAPDraft(self.state.draft(for: uploaded.id), expected)
            }
            if replacedLocalCopy == false {
                // The staged text is a newer edit or another editor's, and it stays. Drafts lists it through
                // the UID it names. Any other copy is this editor's last one.
                let staged = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id)
                if draft.remoteID != uploaded.remoteID, staged?.remoteID != draft.remoteID {
                    _ = await deleteRemoteDraftIfPossible(draft.remoteID, owner: previousOwner)
                }
                return uploaded
            }
            _ = await state.stageDraft(uploaded)
            if draft.remoteID != uploaded.remoteID {
                _ = await deleteRemoteDraftIfPossible(draft.remoteID, owner: previousOwner)
            }
            let fingerprint = DraftContentFingerprint.fingerprint(for: uploaded)
            await state.markDraftSynced(uploaded, fingerprint: fingerprint)
            return uploaded
        }
        let saved = await state.stageDraft(draft)
        await draftStagingStore?.setDraft(saved, accountID: account.id)
        await state.markDraftDirty(saved)
        return saved
    }

    public func save(draft: Draft, sourceID: MailSourceID) async throws -> Draft {
        try validateSourceID(sourceID)
        return try await save(draft: draft)
    }

    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String
    ) async throws -> String {
        try await state.requireConnected()
        let attachment = await state.stageAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType
        )
        await draftStagingStore?.setAttachment(
            IMAPDraftStagedAttachment(
                id: attachment.id,
                draftID: attachment.draftID,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                data: attachment.data,
                isInline: attachment.isInline,
                contentID: attachment.contentID
            ),
            accountID: account.id
        )
        return attachment.id
    }

    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        sourceID: MailSourceID
    ) async throws -> String {
        try validateSourceID(sourceID)
        return try await uploadAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType
        )
    }

    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String {
        try await state.requireConnected()
        let attachment = await state.stageAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType,
            isInline: true,
            contentID: contentID
        )
        await draftStagingStore?.setAttachment(
            IMAPDraftStagedAttachment(
                id: attachment.id,
                draftID: attachment.draftID,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                data: attachment.data,
                isInline: attachment.isInline,
                contentID: attachment.contentID
            ),
            accountID: account.id
        )
        return attachment.id
    }

    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data,
        sourceID: MailSourceID
    ) async throws -> String {
        try validateSourceID(sourceID)
        return try await stageInlineAttachment(
            draftID: draftID,
            contentID: contentID,
            filename: filename,
            mimeType: mimeType,
            data: data
        )
    }

    /// Staged drafts are indexed under both their local id and remote id
    /// (`folder:uid`), so a drafts-folder message header id resolves directly.
    public func draft(for messageID: String) async throws -> Draft? {
        // Earlier versions persisted listing-only placeholders under the server UID.
        // Let compose fetch the real body, but never discard a saved local edit.
        guard let draft = await draftStagingStore?.draft(accountID: account.id, draftID: messageID),
              !isIMAPListingPlaceholder(draft)
        else {
            // Compose opens the server body under this UID.
            await rememberNumbering(of: messageID)
            return nil
        }
        // Older UIDs can still prove attachment ownership. They cannot prove
        // that an earlier draft is safe to reopen, even after the current one was discarded.
        if messageID != draft.id {
            guard draft.remoteID == messageID,
                  let current = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id),
                  sameIMAPDraft(current, draft)
            else { throw MailBackendError.notFound(id: messageID) }
        }
        await rememberNumbering(of: draft.remoteID, draftID: draft.id)
        return draft
    }

    /// Remembers which numbering a UID is from when an editor gets it. The editor can hold the UID longer
    /// than the store does, and by then the UID can name another message.
    private func rememberNumbering(of remoteID: Draft.ID?, draftID: Draft.ID? = nil) async {
        guard let remoteID, let folderID = (try? Self.messageReference(from: remoteID))?.folderID else { return }
        var uidValidity: Int?
        if let draftID, await draftStagingStore?.draft(accountID: account.id, draftID: draftID)?.remoteID == remoteID {
            uidValidity = await draftStagingStore?.serverState(accountID: account.id, draftID: draftID)?.uidValidity
        }
        if uidValidity == nil { uidValidity = await knownUIDValidity(folderID: folderID) }
        if let uidValidity { await state.recordOpenedUID(remoteID, draftID: draftID, uidValidity: uidValidity) }
    }

    public func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
        try validateSourceID(sourceID)
        return try await draft(for: messageID)
    }

    /// Reads only complete payloads belonging to the canonical locally staged draft.
    public func localDraftAttachments(for draft: Draft) async throws -> [MIMEMessageAttachment] {
        guard let canonical = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id),
              sameIMAPDraft(canonical, draft) else { throw MailBackendError.notFound(id: draft.id) }
        var result: [MIMEMessageAttachment] = []
        for id in canonical.attachmentIDs {
            guard let attachment = await draftStagingStore?.attachment(accountID: account.id, attachmentID: id) else {
                throw MailBackendError.notFound(id: id)
            }
            // Upload may have used a previous remote UID. Resolve that alias
            // through the account-owned store instead of accepting arbitrary IDs.
            let owner = await draftStagingStore?.draft(accountID: account.id, draftID: attachment.draftID)
            guard attachment.draftID == canonical.id || owner?.id == canonical.id else {
                throw MailBackendError.notFound(id: id)
            }
            result.append(MIMEMessageAttachment(
                id: attachment.id, filename: attachment.filename, mimeType: attachment.mimeType,
                data: attachment.data, isInline: attachment.isInline, contentID: attachment.contentID
            ))
        }
        return result
    }

    /// Rejects foreign sources before reading the account's local staging store.
    public func localDraftAttachments(for draft: Draft, sourceID: MailSourceID) async throws -> [MIMEMessageAttachment] {
        try validateSourceID(sourceID)
        return try await localDraftAttachments(for: draft)
    }

    private static func existsOnlyLocally(_ draft: Draft) -> Bool {
        guard let remoteID = draft.remoteID else { return true }
        return (try? messageReference(from: remoteID)) == nil
    }

    /// Drafts whose text exists only on this device. Queued and scheduled sends stay in Outbox.
    private func localOnlyDrafts(matching ids: [Draft.ID]? = nil) async -> [IMAPLocalDraft] {
        guard let draftStagingStore else { return [] }
        var drafts: [IMAPLocalDraft] = []
        if let ids {
            // Server messages never match, so an ordinary action skips the store.
            for id in ids where (try? Self.messageReference(from: id)) == nil {
                guard let draft = await draftStagingStore.draft(accountID: account.id, draftID: id),
                      draft.id == id else { continue }
                drafts.append(IMAPLocalDraft(draft: draft, savedAt: .distantPast))
            }
        } else {
            drafts = await draftStagingStore.localDrafts(accountID: account.id)
        }
        return await unfinishedDrafts(drafts.filter { Self.existsOnlyLocally($0.draft) })
    }

    /// Edits that never reached the server and are listed through its older copy.
    private func unsyncedServerDrafts() async -> [IMAPLocalDraft] {
        await unfinishedDrafts((draftStagingStore?.localDrafts(accountID: account.id) ?? []).filter {
            $0.server.isUnsynced && !Self.existsOnlyLocally($0.draft) && !isIMAPListingPlaceholder($0.draft)
        })
    }

    /// Leaves out drafts that wait in Outbox or were sent, and copies made of a conflicting server draft.
    private func unfinishedDrafts(_ drafts: [IMAPLocalDraft]) async -> [IMAPLocalDraft] {
        guard !drafts.isEmpty else { return [] }
        let outbox = await outboxDraftIDs((try? offlineMutationQueue?.pending()) ?? [])
        return drafts.filter { local in
            guard !outbox.contains(local.draft.id), !local.draft.id.contains("-conflict-") else { return false }
            // A sent revision can outlive failed cleanup. It is not unfinished work.
            guard let sentMessageLedger, let revision = try? PendingMutation.revision(of: local.draft) else { return true }
            return !sentMessageLedger.contains(draftID: local.draft.id, accountID: account.id, revision: revision)
        }
    }

    private func outboxDraftIDs(_ pending: [PendingMutation]) -> Set<Draft.ID> {
        var ids = Set(scheduledSendStore.entries(accountID: account.id).map(\.draftID))
        for mutation in pending {
            switch mutation.kind {
            case .send(draft: let draft): ids.insert(draft.id)
            case .sendStagedDraft(let id): ids.insert(id)
            default: break
            }
        }
        return ids
    }

    /// Refuses the whole selection before any server call when it holds a draft with nothing on the
    /// server to act on. Skipping such a draft would look like success for every row.
    private func requireServerCopies(of messageIDs: [MessageHeader.ID]) async throws {
        guard await localOnlyDrafts(matching: messageIDs).isEmpty else {
            throw MailBackendError.backendSpecific(message: String(
                localized: "A draft that exists only on this device can't be moved or changed here. Open it and save it to the server first.",
                bundle: .module
            ))
        }
    }

    public func keepsLocalCopy(of draft: Draft) async -> Bool {
        guard let stored = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id) else { return false }
        var expected = draft
        if await uidOwner(draft.remoteID, draftID: draft.id) == .otherMessage { expected.remoteID = nil }
        guard sameIMAPDraft(stored, expected),
              await !unfinishedDrafts([IMAPLocalDraft(draft: stored, savedAt: .distantPast)]).isEmpty,
              // Drafts lists it on its own, or the row of the older server copy opens it.
              await (try? cachedFolders())?.contains(where: { $0.role == .drafts }) == true
        else { return false }
        if !Self.existsOnlyLocally(stored), let uid = stored.remoteID {
            guard let opened = try? await self.draft(for: uid), sameIMAPDraft(opened, stored) else { return false }
        }
        // A file that never reached the store exists only in the editor.
        return await (try? localDraftAttachments(for: stored)) != nil
    }

    public func unsyncedChangeCount() async -> Int {
        let pending = await (try? offlineMutationQueue?.pending()) ?? []
        let outbox = outboxDraftIDs(pending)
        let queuedChanges = pending.filter { mutation in
            switch mutation.kind {
            case .send, .sendStagedDraft: false
            default: true
            }
        }
        let drafts = await unfinishedDrafts((draftStagingStore?.localDrafts(accountID: account.id) ?? []).filter {
            $0.server.isUnsynced || Self.existsOnlyLocally($0.draft)
        })
        return queuedChanges.count + outbox.count + drafts.count
    }

    private func localOnlyDraftHeaders(folderID: Folder.ID) async -> [MessageHeader] {
        await localOnlyDrafts().sorted { $0.savedAt > $1.savedAt }.map { local in
            var header = MessageHeader(
                id: local.draft.id,
                threadID: local.draft.id,
                folderID: folderID,
                from: Correspondent(name: configuration.displayName, email: configuration.emailAddress),
                to: local.draft.to,
                cc: local.draft.cc,
                bcc: local.draft.bcc,
                subject: local.draft.subject,
                snippet: String(HTMLTextStripper.plainText(from: local.draft.htmlBody)
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)),
                date: local.savedAt,
                isRead: true,
                hasAttachments: !local.draft.attachmentIDs.isEmpty
            )
            header.isOnlyOnThisDevice = true
            return header
        }
    }

    private func emitLocalDraftRemoved(_ id: Draft.ID) async {
        guard let folder = try? await state.draftsFolder() else { return }
        await state.emit(.messagesRemoved(folderID: folder.id, messageIDs: [id]))
    }

    /// Deletes drafts that have no server copy, all or none. Returns an undo
    /// that puts the text and attachments back.
    private func removeLocalOnlyDrafts(
        in messageIDs: [MessageHeader.ID]
    ) async throws -> (@Sendable () async throws -> Void)? {
        let drafts = await localOnlyDrafts(matching: messageIDs).map(\.draft)
        guard !drafts.isEmpty, let store = draftStagingStore else { return nil }
        var attachments: [IMAPDraftStagedAttachment] = []
        for id in drafts.flatMap(\.attachmentIDs) {
            if let attachment = await store.attachment(accountID: account.id, attachmentID: id) {
                attachments.append(attachment)
            }
        }
        var removed: [Draft] = []
        do {
            for draft in drafts {
                // An undo restores the text. An open editor or a failed send can still know the draft by its former UID.
                if let uid = await formerUID(ofDeviceOnlyDraft: draft.id) {
                    await state.recordReleasedUID(uid, draftID: draft.id)
                }
                try await removeStagedDraft(draftRemovalSnapshot(draftID: draft.id, confirmedRemoteID: draft.remoteID))
                removed.append(draft)
            }
        } catch {
            try? await restoreLocalOnlyDrafts(removed, attachments: attachments)
            throw error
        }
        let saved = attachments
        let restored = RestoredDrafts()
        return { [self] in try await restoreLocalOnlyDrafts(drafts, attachments: saved, restored: restored) }
    }

    /// The drafts an undo has put back. If the server refuses its part, the undo can be tried again, and by
    /// then a restored draft may have been edited, sent or deleted.
    private actor RestoredDrafts {
        private var ids: Set<Draft.ID> = []
        func contains(_ id: Draft.ID) -> Bool { ids.contains(id) }
        func insert(_ id: Draft.ID) { ids.insert(id) }
    }

    private func restoreLocalOnlyDrafts(
        _ drafts: [Draft], attachments: [IMAPDraftStagedAttachment], restored: RestoredDrafts = RestoredDrafts()
    ) async throws {
        guard !drafts.isEmpty, let store = draftStagingStore else { return }
        let accountID = account.id
        let failure = MailBackendError.backendSpecific(message: String(
            localized: "Brev couldn't save the message on this device. Try again.", bundle: .module
        ))
        try await scheduledEditingLifetime.perform {
            for draft in drafts {
                if await restored.contains(draft.id) { continue }
                for file in attachments where draft.attachmentIDs.contains(file.id) {
                    if await store.attachment(accountID: accountID, attachmentID: file.id) == nil {
                        await store.setAttachment(file, accountID: accountID)
                    }
                    guard await store.attachment(accountID: accountID, attachmentID: file.id) != nil else { throw failure }
                }
                // An editor that was still open can have saved the draft again. That text is newer.
                if await store.draft(accountID: accountID, draftID: draft.id) == nil {
                    guard await store.stageForRetry(draft, accountID: accountID, ifMatching: nil, uidValidity: nil)
                    else { throw failure }
                    _ = await self.state.stageDraft(draft, assignLocalID: false)
                }
                await restored.insert(draft.id)
            }
        }
        if let folder = try? await state.draftsFolder() {
            await state.emit(.folderRefreshed(folderID: folder.id))
        }
    }

    public func discard(draftID: String) async throws {
        let remoteID = await remoteDraftID(for: draftID)
        try await discard(draftID: draftID, confirmedRemoteID: remoteID, sourceID: nil)
    }

    /// Discard only the IMAP revision this composer confirmed, even if another editor saves during deletion.
    public func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
        if let sourceID { try validateSourceID(sourceID) }
        beginDraftActivity()
        defer { endDraftActivity() }
        // If this draft already let go of that UID, only the copy on this device is left to discard.
        let isReleased = await formerUID(ofDeviceOnlyDraft: draftID).map { $0 == confirmedRemoteID } ?? false
        let confirmedRemoteID = isReleased ? nil : confirmedRemoteID
        let snapshot = try await draftRemovalSnapshot(draftID: draftID, confirmedRemoteID: confirmedRemoteID)
        if let confirmedRemoteID, (try? Self.messageReference(from: confirmedRemoteID)) != nil {
            try await state.requireConnected()
            try await deleteRemoteDraft(confirmedRemoteID, owner: uidOwner(confirmedRemoteID, draftID: draftID))
        }
        try await removeStagedDraft(snapshot)
    }

    private struct DraftRemovalSnapshot: Sendable, Equatable {
        let id: Draft.ID
        let remoteID: Draft.ID?
        let staged: Draft?
        let stored: Draft?
        /// The empty record that 0.3.0 kept under the UID of every listed draft. It is no other editor's text.
        let placeholder: Draft?
        /// False when the UID now names another message, whose own local copy must stay.
        let ownsUID: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.remoteID == rhs.remoteID
                && sameIMAPDraft(lhs.staged, rhs.staged) && sameIMAPDraft(lhs.stored, rhs.stored)
        }
    }

    private func draftRemovalSnapshot(draftID: Draft.ID, confirmedRemoteID: Draft.ID?) async throws -> DraftRemovalSnapshot {
        func copies(of id: Draft.ID) async -> (staged: Draft?, stored: Draft?) {
            let staged = await state.draft(for: id)
            let stored = await draftStagingStore?.draft(accountID: account.id, draftID: id)
            return (staged, stored)
        }
        let requested = await copies(of: draftID)
        // An older UID can still index an attachment's owner. Check the canonical
        // local ID too, since APPEND gives each replacement a different UID.
        let localID = requested.stored?.id ?? requested.staged?.id ?? draftID
        let local = localID == draftID ? requested : await copies(of: localID)
        let known = [requested.staged, requested.stored, local.staged, local.stored].compactMap { $0 }
        // Nothing is known about an editor that never saved the server draft it opened. The check
        // below then refuses when another draft on this device has the UID.
        guard requested.staged == nil || local.staged != nil, requested.stored == nil || local.stored != nil,
              known.allSatisfy({ $0.id == localID && $0.remoteID == confirmedRemoteID })
        else { throw MailBackendError.notFound(id: draftID) }
        // The editor of a text that exists only here names it by its local ID. One that knows only the UID
        // never saw that text and cannot remove it.
        if localID != draftID, await draftStagingStore?.serverState(accountID: account.id, draftID: localID)?.isUnsynced == true {
            throw MailBackendError.notFound(id: draftID)
        }

        let ownsUID = await uidOwner(confirmedRemoteID, draftID: localID) != .otherMessage
        var placeholder: Draft?
        if ownsUID, let confirmedRemoteID, (try? Self.messageReference(from: confirmedRemoteID)) != nil {
            let alias = confirmedRemoteID == draftID ? requested : await copies(of: confirmedRemoteID)
            if local.stored == nil, let stored = alias.stored, isIMAPListingPlaceholder(stored) { placeholder = stored }
            guard alias.staged == nil || sameIMAPDraft(alias.staged, local.staged),
                  alias.stored == nil || placeholder != nil || sameIMAPDraft(alias.stored, local.stored)
            else { throw MailBackendError.notFound(id: draftID) }
        }
        return DraftRemovalSnapshot(
            id: localID, remoteID: confirmedRemoteID, staged: local.staged, stored: local.stored,
            placeholder: placeholder, ownsUID: ownsUID
        )
    }

    private func removeStagedDraft(_ snapshot: DraftRemovalSnapshot) async throws {
        try await state.discardDraft(draftID: snapshot.id, ifMatching: snapshot.staged, ownsUID: snapshot.ownsUID)
        try await draftStagingStore?.removeDraft(accountID: account.id, draftID: snapshot.id, ifMatching: snapshot.stored)
        if let stored = snapshot.stored, Self.existsOnlyLocally(stored) { await emitLocalDraftRemoved(stored.id) }
        // A server-only draft can own uploads under its UID without a local draft record.
        guard snapshot.ownsUID, let remoteID = snapshot.remoteID, remoteID != snapshot.id else { return }
        if snapshot.staged == nil {
            try await state.discardDraft(draftID: remoteID, ifMatching: nil)
        }
        if snapshot.stored == nil {
            try await draftStagingStore?.removeDraft(
                accountID: account.id, draftID: remoteID, ifMatching: snapshot.placeholder
            )
        }
    }

    public func discard(draftID: String, sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await discard(draftID: draftID)
    }

    public func send(draft submitted: Draft) async throws -> SendResult {
        beginDraftActivity()
        defer { endDraftActivity() }
        let draft = await releasingOutdatedUID(submitted)
        let result = try await sendOrQueue(draft: draft)
        // An older copy can still be in Drafts under a UID that Brev no longer knows.
        guard draft.remoteID != submitted.remoteID, result.scheduledFor == nil,
              !result.warnings.contains(.queuedForRetry) else { return result }
        return SendResult(
            sentMessageID: result.sentMessageID, scheduledFor: nil,
            warnings: result.warnings + [.remoteDraftCleanupFailed]
        )
    }

    private func sendOrQueue(draft: Draft) async throws -> SendResult {
        let prior = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id)
        let uidValidity = await uidOwner(draft.remoteID, draftID: draft.id).uidValidity
        do {
            guard !Self.recipientEmails(from: draft).isEmpty else {
                throw DraftValidationError.missingRecipients
            }
            if draft.scheduledFor != nil {
                return try await scheduleSend(draft: draft)
            }
            return try await performImmediateSend(draft: draft)
        } catch {
            // Keep the full draft in the existing local staging store. The
            // queue stores just its stable ID and a digest, never the message or recipients.
            if error is ScheduledSendEditingError { throw error }
            if let draftStagingStore {
                guard await draftStagingStore.stageForRetry(
                    draft, accountID: account.id, ifMatching: prior, uidValidity: uidValidity
                ) else { throw error }
                // Cleanup after the send compares both copies.
                _ = await state.stageDraft(draft, assignLocalID: false)
            }
            if let offlineMutationQueue, Self.shouldQueueOfflineMutation(for: error) {
                try await offlineMutationQueue.enqueue(stagedSendMutation(for: draft))
                return SendResult(
                    sentMessageID: nil,
                    scheduledFor: draft.scheduledFor,
                    warnings: [.queuedForRetry]
                )
            }
            throw error
        }
    }

    public func send(draft: Draft, sourceID: MailSourceID) async throws -> SendResult {
        try validateSourceID(sourceID)
        return try await send(draft: draft)
    }

    private func performImmediateSend(
        draft: Draft,
        scheduledGeneration: UUID? = nil,
        requiresStagedRevision: Bool = false
    ) async throws -> SendResult {
        // Capture staged content before SMTP. The submitted draft can contain
        // legitimate last-minute edits that have not yet been autosaved.
        let snapshot = try? await draftRemovalSnapshot(draftID: draft.id, confirmedRemoteID: draft.remoteID)
        if requiresStagedRevision {
            // The durable stage owns the send. A stale in-memory alias can block
            // cleanup without invalidating that exact submitted revision.
            let current = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id)
            guard sameIMAPDraft(current, draft) else { throw MailBackendError.notFound(id: draft.id) }
        }
        let revision = try PendingMutation.revision(of: draft)
        if let sentMessageLedger, sentMessageLedger.contains(draftID: draft.id, accountID: account.id, revision: revision) {
            // A replay can encounter another local edit under the same UID.
            // The pre-send snapshot alone cannot identify it on a second attempt.
            if let snapshot,
               [snapshot.staged, snapshot.stored].compactMap({ $0 }).contains(where: { !sameIMAPDraft($0, draft) }) {
                return SendResult(warnings: [.remoteDraftCleanupFailed])
            }
            let warning = await finishSentDraftCleanup(
                draft, snapshot: snapshot, scheduledGeneration: scheduledGeneration, deleteRemote: false
            )
            return SendResult(warnings: [warning].compactMap { $0 })
        }

        try await state.requireConnected()
        guard let sendMessageOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        let attachments = try await stagedAttachments(for: draft.attachmentIDs)
        let recipientEmails = Self.recipientEmails(from: draft)
        guard !recipientEmails.isEmpty else {
            throw DraftValidationError.missingRecipients
        }
        let from = Correspondent(
            name: configuration.displayName,
            email: configuration.emailAddress
        )
        let messageData = MIMEMessageBuilder(
            draft: draft,
            from: from,
            attachments: attachments
        ).build()
        // Fingerprint delivery content (From + Subject + Body + Attachments +
        // Security mode, independent of envelope grouping) so partial retries
        // skip already-accepted recipients even when recipients are added or
        // removed, while genuine content edits start a fresh delivery snapshot.
        let contentFingerprint = Self.deliveryContentFingerprint(
            from: from,
            draft: draft,
            attachments: attachments
        )
        // Pre-validate signing/encryption material up front so any missing or
        // incompatible certificate fails closed BEFORE any SMTP transaction
        // starts, then stream envelopes one at a time so multi-Bcc encrypted
        // sends with large attachments never retain all encrypted buffers in
        // memory simultaneously and retries skip already-accepted recipients.
        let sendPlan = try await outboundEnvelopePlans(
            draft: draft,
            recipientEmails: recipientEmails,
            contentFingerprint: contentFingerprint
        )
        if let scheduledGeneration, await !(scheduledEditingLifetime.isCurrent(scheduledGeneration)) {
            throw ScheduledSendEditingError.sessionChanged
        }

        var sentCopyData: Data?
        // When no pending envelope will produce the full visible Sent copy
        // (for example, visible recipients were already accepted on a prior
        // attempt and only Bcc or newly added recipients remain), prepare the
        // fallback Bcc-free Sent archive BEFORE submitting any pending SMTP
        // envelope or recording draft-level completion.
        if !sendPlan.envelopes.contains(where: \.isSentCopyCandidate) {
            sentCopyData = try await preparedSingleEnvelopeData(
                messageData,
                securityRequest: sendPlan.sentCopySecurityRequest
            )
        }
        var lastResult = SendResult(sentMessageID: nil, scheduledFor: nil)
        var accumulatedWarnings: [SendResultWarning] = []
        var activeCredential = try await resolveCredential()

        for plan in sendPlan.envelopes {
            let preparedData = try await preparedSingleEnvelopeData(
                messageData,
                securityRequest: plan.securityRequest
            )
            let submission = SMTPMessageSubmission(
                messageData: preparedData,
                senderEmail: configuration.emailAddress,
                recipientEmails: plan.recipientEmails
            )
            let submissionResult: SendResult
            do {
                submissionResult = try await sendMessageOperation(configuration, activeCredential, submission)
            } catch {
                guard activeCredential.authentication == .xoauth2,
                      Self.isAuthenticationFailure(error),
                      let refreshOAuthCredentialOperation
                else {
                    throw error
                }
                let refreshedCredential = try await refreshOAuthCredentialOperation(
                    account.id,
                    configuration,
                    activeCredential
                )
                if let scheduledGeneration, await !(scheduledEditingLifetime.isCurrent(scheduledGeneration)) {
                    throw ScheduledSendEditingError.sessionChanged
                }
                replaceCredentialForReconnect(refreshedCredential)
                activeCredential = refreshedCredential
                submissionResult = try await sendMessageOperation(
                    configuration,
                    refreshedCredential,
                    submission
                )
            }
            recordRecipientsAccepted(
                plan.recipientEmails,
                draftID: draft.id,
                contentFingerprint: contentFingerprint
            )
            if sentCopyData == nil, plan.isSentCopyCandidate {
                sentCopyData = preparedData
            }
            lastResult = submissionResult
            accumulatedWarnings.append(contentsOf: submissionResult.warnings)
        }
        let result = SendResult(
            sentMessageID: lastResult.sentMessageID,
            scheduledFor: lastResult.scheduledFor,
            warnings: accumulatedWarnings
        )
        let finalSentCopyData = sentCopyData ?? messageData
        let sentMessageIDHeader = MIMEMessageBuilder.messageIDHeaderValue(draftID: draft.id, fromEmail: from.email)
        var sentCopy: (uid: Int?, warning: SendResultWarning?)?
        if serverFilesSentCopy {
            // Check before the draft-level receipt. The recipient receipts already prevent a second delivery,
            // so a replay after a relaunch comes back here and finishes the check.
            sentCopy = await fileSentCopyIfPossible(finalSentCopyData, messageID: sentMessageIDHeader)
        }
        // All recipients were accepted and the Sent copy is ready; record the
        // full draft (pruning intermediate per-recipient entries) so a later
        // replay of the same draft skips delivery completely.
        if let scheduledGeneration, await !(scheduledEditingLifetime.isCurrent(scheduledGeneration)) { return result }
        if let scheduledGeneration {
            do {
                try await scheduledEditingLifetime.perform(generation: scheduledGeneration) {
                    self.sentMessageLedger?.record(draftID: draft.id, accountID: self.account.id, revision: revision)
                }
            } catch { return result }
        } else {
            sentMessageLedger?.record(draftID: draft.id, accountID: account.id, revision: revision)
        }
        clearInMemoryAcceptedRecipients(for: draft.id)
        if sentCopy == nil {
            sentCopy = await fileSentCopyIfPossible(finalSentCopyData, messageID: sentMessageIDHeader)
        }
        if let scheduledGeneration, await !(scheduledEditingLifetime.isCurrent(scheduledGeneration)) { return result }
        let draftCleanupWarning = await finishSentDraftCleanup(
            draft, snapshot: snapshot, scheduledGeneration: scheduledGeneration, deleteRemote: true
        )
        let sentMessageID = sentCopy?.uid.map { "\($0)" } ?? result.sentMessageID
        return SendResult(
            sentMessageID: sentMessageID,
            scheduledFor: result.scheduledFor,
            warnings: result.warnings + [sentCopy?.warning, draftCleanupWarning].compactMap { $0 }
        )
    }

    private func finishSentDraftCleanup(
        _ draft: Draft,
        snapshot: DraftRemovalSnapshot?,
        scheduledGeneration: UUID?,
        deleteRemote: Bool
    ) async -> SendResultWarning? {
        // After SMTP accepts, cleanup can warn but must never trigger another send.
        guard let snapshot, let current = try? await draftRemovalSnapshot(
            draftID: draft.id, confirmedRemoteID: draft.remoteID
        ), current == snapshot else { return .remoteDraftCleanupFailed }

        if let scheduledGeneration, await !scheduledEditingLifetime.isCurrent(scheduledGeneration) { return nil }
        var warning: SendResultWarning?
        if deleteRemote, let remoteID = draft.remoteID, (try? Self.messageReference(from: remoteID)) != nil {
            warning = await deleteRemoteDraftIfPossible(remoteID, owner: uidOwner(remoteID, draftID: draft.id))
        }
        do {
            if let scheduledGeneration {
                try await scheduledEditingLifetime.perform(generation: scheduledGeneration) {
                    try await self.removeStagedDraft(current)
                }
            } else {
                try await removeStagedDraft(current)
            }
        } catch { return .remoteDraftCleanupFailed }
        return warning
    }

    private struct OutboundEnvelopePlan {
        let securityRequest: OutboundMessageSecurityRequest?
        let recipientEmails: [String]
        let isSentCopyCandidate: Bool
    }

    private struct OutboundSendPlan {
        let envelopes: [OutboundEnvelopePlan]
        let sentCopySecurityRequest: OutboundMessageSecurityRequest?
    }

    /// Plans the pending SMTP envelope(s) for `draft` and pre-validates signing
    /// and encryption material for ALL pending recipients before any SMTP
    /// transmission.
    ///
    /// Recipients already recorded as accepted for `(draft.id, contentFingerprint)`
    /// are skipped even if the user added a new visible recipient or removed the
    /// last Bcc between retry attempts. For encrypted sends with pending Bcc
    /// recipients, returns one descriptor for pending visible recipients (`To` +
    /// `Cc`) and one per pending `Bcc` recipient so each envelope can be encrypted,
    /// sent, and released one at a time without leaking Bcc metadata.
    private func outboundEnvelopePlans(
        draft: Draft,
        recipientEmails: [String],
        contentFingerprint: String
    ) async throws -> OutboundSendPlan {
        let visibleTo = draft.to.map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let visibleCc = draft.cc.map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let visibleEmails = Self.deduplicatedRecipientEmails(visibleTo + visibleCc)
        let visibleNormalized = Set(visibleEmails.map(SentMessageLedger.normalizedSMTPRecipientKey))
        let isolatedBccEmails = Self.deduplicatedRecipientEmails(
            draft.bcc.map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        ).filter { !visibleNormalized.contains(SentMessageLedger.normalizedSMTPRecipientKey($0)) }

        func isPending(_ email: String) -> Bool {
            !isRecipientAccepted(
                draftID: draft.id,
                contentFingerprint: contentFingerprint,
                recipientEmail: email
            )
        }

        guard draft.securityMode != .none else {
            let pendingAll = Self.deduplicatedRecipientEmails(recipientEmails).filter(isPending)
            guard !pendingAll.isEmpty else {
                return OutboundSendPlan(envelopes: [], sentCopySecurityRequest: nil)
            }
            return OutboundSendPlan(
                envelopes: [
                    OutboundEnvelopePlan(
                        securityRequest: nil,
                        recipientEmails: pendingAll,
                        isSentCopyCandidate: true
                    )
                ],
                sentCopySecurityRequest: nil
            )
        }
        guard let outboundMessagePreparer else {
            throw OutboundCryptoEngineUnavailableError(mode: draft.securityMode)
        }

        let pendingVisibleTo = Self.deduplicatedRecipientEmails(visibleTo).filter(isPending)
        let pendingVisibleToKeys = Set(pendingVisibleTo.map(SentMessageLedger.normalizedSMTPRecipientKey))
        let pendingVisibleCc = Self.deduplicatedRecipientEmails(visibleCc).filter { email in
            !pendingVisibleToKeys.contains(SentMessageLedger.normalizedSMTPRecipientKey(email)) && isPending(email)
        }
        let pendingVisibleEmails = Self.deduplicatedRecipientEmails(pendingVisibleTo + pendingVisibleCc)
        let pendingBccEmails = isolatedBccEmails.filter(isPending)

        let sentCopyRequest = OutboundMessageSecurityRequest(
            senderEmail: configuration.emailAddress,
            to: visibleTo,
            cc: visibleCc,
            bcc: [],
            mode: draft.securityMode
        )

        guard !pendingVisibleEmails.isEmpty || !pendingBccEmails.isEmpty else {
            // Every recipient was already accepted on a prior attempt for this
            // exact content fingerprint — skip all SMTP sends and only ensure
            // the Sent copy can be prepared.
            try await outboundMessagePreparer.validate(request: sentCopyRequest)
            return OutboundSendPlan(envelopes: [], sentCopySecurityRequest: sentCopyRequest)
        }

        // Pre-validate all signing + encryption material for every pending
        // recipient up front (fail closed before sending the first envelope).
        let aggregatePendingRequest = OutboundMessageSecurityRequest(
            senderEmail: configuration.emailAddress,
            to: pendingVisibleTo,
            cc: pendingVisibleCc,
            bcc: pendingBccEmails,
            mode: draft.securityMode
        )
        try await outboundMessagePreparer.validate(request: aggregatePendingRequest)

        guard draft.securityMode.requiresEncryption, !pendingBccEmails.isEmpty else {
            let pendingAll = Self.deduplicatedRecipientEmails(pendingVisibleEmails + pendingBccEmails)
            let isFullVisibleCopy = pendingVisibleEmails.count == visibleEmails.count
            return OutboundSendPlan(
                envelopes: [
                    OutboundEnvelopePlan(
                        securityRequest: aggregatePendingRequest,
                        recipientEmails: pendingAll,
                        isSentCopyCandidate: isFullVisibleCopy && pendingBccEmails.isEmpty
                    )
                ],
                sentCopySecurityRequest: sentCopyRequest
            )
        }

        var plans: [OutboundEnvelopePlan] = []
        if !pendingVisibleEmails.isEmpty {
            let isFullVisibleCopy = pendingVisibleEmails.count == visibleEmails.count
            plans.append(
                OutboundEnvelopePlan(
                    securityRequest: OutboundMessageSecurityRequest(
                        senderEmail: configuration.emailAddress,
                        to: pendingVisibleTo,
                        cc: pendingVisibleCc,
                        bcc: [],
                        mode: draft.securityMode
                    ),
                    recipientEmails: pendingVisibleEmails,
                    isSentCopyCandidate: isFullVisibleCopy
                )
            )
        }
        for bccEmail in pendingBccEmails {
            plans.append(
                OutboundEnvelopePlan(
                    securityRequest: OutboundMessageSecurityRequest(
                        senderEmail: configuration.emailAddress,
                        to: [],
                        cc: [],
                        bcc: [bccEmail],
                        mode: draft.securityMode
                    ),
                    recipientEmails: [bccEmail],
                    isSentCopyCandidate: false
                )
            )
        }
        return OutboundSendPlan(envelopes: plans, sentCopySecurityRequest: sentCopyRequest)
    }

    private func preparedSingleEnvelopeData(
        _ messageData: Data,
        securityRequest: OutboundMessageSecurityRequest?
    ) async throws -> Data {
        guard let securityRequest else { return messageData }
        guard let outboundMessagePreparer else {
            throw OutboundCryptoEngineUnavailableError(mode: securityRequest.mode)
        }
        return try await outboundMessagePreparer.prepare(mimeData: messageData, request: securityRequest)
    }

    /// Computes a deterministic SHA-256 fingerprint over the message's delivery
    /// content (From, Subject, Body, Attachments, and Security mode), independent
    /// of recipient envelope grouping.
    private static func deliveryContentFingerprint(
        from: Correspondent,
        draft: Draft,
        attachments: [MIMEMessageAttachment]
    ) -> String {
        var hasher = SHA256()
        func feed(_ string: String) {
            let bytes = Data(string.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
            hasher.update(data: bytes)
        }
        func feedData(_ data: Data) {
            var count = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
            hasher.update(data: data)
        }

        let securityToken = switch draft.securityMode {
        case .none: "none"
        case .sign: "sign"
        case .encrypt: "encrypt"
        case .signAndEncrypt: "signAndEncrypt"
        }

        feed(from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        feed(draft.subject)
        feed(draft.htmlBody)
        feed(securityToken)
        feed(draft.inReplyToMessageID ?? "")
        feed(draft.forwardedMessageID ?? "")
        if let readReceiptResponse = draft.readReceiptResponse {
            feed("mdn:1")
            feed(readReceiptResponse.finalRecipient)
            feed(readReceiptResponse.originalMessageID ?? "")
        } else {
            feed("mdn:0")
            if let readReceiptRequest = draft.readReceiptRequest {
                feed("dnt:1")
                feed(readReceiptRequest.notificationTo)
            } else {
                feed("dnt:0")
            }
        }
        var attachmentCount = UInt64(attachments.count).bigEndian
        withUnsafeBytes(of: &attachmentCount) { hasher.update(bufferPointer: $0) }
        for attachment in attachments {
            feed(attachment.filename)
            feed(attachment.mimeType)
            feed(attachment.isInline ? "1" : "0")
            feed(attachment.contentID ?? "")
            feedData(attachment.data)
        }

        let digest = hasher.finalize()
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func isRecipientAccepted(
        draftID: String,
        contentFingerprint: String,
        recipientEmail: String
    ) -> Bool {
        let normalized = SentMessageLedger.normalizedSMTPRecipientKey(recipientEmail)
        if let sentMessageLedger,
           sentMessageLedger.containsRecipient(
               draftID: draftID,
               contentFingerprint: contentFingerprint,
               recipientEmail: normalized,
               accountID: account.id
           ) {
            return true
        }
        let memoryKey = "\(draftID)#fp:\(contentFingerprint)#rcpt:\(normalized)"
        return acceptedRecipientsLock.withLock { acceptedRecipientKeys.contains(memoryKey) }
    }

    private func recordRecipientsAccepted(
        _ recipientEmails: [String],
        draftID: String,
        contentFingerprint: String
    ) {
        sentMessageLedger?.recordRecipients(
            recipientEmails,
            draftID: draftID,
            contentFingerprint: contentFingerprint,
            accountID: account.id
        )
        acceptedRecipientsLock.withLock {
            for email in recipientEmails {
                let normalized = SentMessageLedger.normalizedSMTPRecipientKey(email)
                _ = acceptedRecipientKeys.insert("\(draftID)#fp:\(contentFingerprint)#rcpt:\(normalized)")
            }
        }
    }

    private func clearInMemoryAcceptedRecipients(for draftID: String) {
        let prefix = "\(draftID)#fp:"
        acceptedRecipientsLock.withLock {
            acceptedRecipientKeys = acceptedRecipientKeys.filter { !$0.hasPrefix(prefix) }
        }
    }

    private static func deduplicatedRecipientEmails(_ emails: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for email in emails {
            let key = SentMessageLedger.normalizedSMTPRecipientKey(email)
            if seen.insert(key).inserted {
                result.append(email)
            }
        }
        return result
    }

    private func scheduleSend(draft: Draft, requiresStagedRevision: Bool = false) async throws -> SendResult {
        try await state.requireConnected()
        guard let scheduledFor = draft.scheduledFor, scheduledFor.timeIntervalSince1970.isFinite else {
            throw ScheduledSendEditingError.invalidDate
        }
        return try await withScheduledEditing(draftID: draft.id) {
            guard !self.scheduledSendStore.entries(accountID: self.account.id)
                .contains(where: { $0.draftID == draft.id && $0.claimedAt != nil }) else {
                throw ScheduledSendEditingError.busy
            }
            guard let draftStagingStore = self.draftStagingStore else { throw ScheduledSendEditingError.stagingUnavailable }
            // The message can leave after a relaunch, so every file must be in the store now. Naming a missing
            // one lets the composer add it again, which nobody can do at the send time.
            for id in draft.attachmentIDs {
                guard await draftStagingStore.attachment(accountID: self.account.id, attachmentID: id) != nil
                else { throw MailBackendError.notFound(id: id) }
            }
            if !requiresStagedRevision {
                let uidValidity = await self.uidOwner(draft.remoteID, draftID: draft.id).uidValidity
                if await !draftStagingStore.stageBeforeUpload(draft, accountID: self.account.id, uidValidity: uidValidity) {
                    // Another editor's text may only be replaced when the server has it too.
                    guard let server = await draftStagingStore.serverState(accountID: self.account.id, draftID: draft.id),
                          !server.isUnsynced else { throw ScheduledSendEditingError.stagingUnavailable }
                    await draftStagingStore.setDraft(draft, accountID: self.account.id, uidValidity: uidValidity)
                }
            }
            let staged = await draftStagingStore.draft(accountID: self.account.id, draftID: draft.id)
            guard sameIMAPDraft(staged, draft) else {
                if requiresStagedRevision { throw MailBackendError.notFound(id: draft.id) }
                throw ScheduledSendEditingError.stagingUnavailable
            }
            // Cleanup after the send compares both copies.
            if !requiresStagedRevision { _ = await self.state.stageDraft(draft, assignLocalID: false) }
            self.scheduledSummaryLock.withLock { self.scheduledSummaries[draft.id] = ScheduledSummary(draft) }
            try self.scheduledSendStore.add(
                entry: ScheduledDraftEntry(
                    draftID: draft.id, scheduledFor: scheduledFor, draftRevision: PendingMutation.revision(of: draft)
                ),
                accountID: self.account.id
            )
            await self.emit([.outboxChanged])
            return SendResult(sentMessageID: nil, scheduledFor: scheduledFor)
        }
    }

    private static func isUncertainDelivery(_ error: any Error) -> Bool {
        if case SMTPClientError.deliveryOutcomeUnknown = error { return true }
        return error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled
    }

    private func deliverDueScheduledDrafts() async {
        let generation = await scheduledEditingLifetime.currentGeneration()
        guard await scheduledEditingLifetime.isCurrent(generation) else { return }
        // In-flight guard: only one delivery pass runs at a time, so overlapping
        // triggers (connect, poller, refresh) can't claim and send the same draft.
        guard let lease = scheduledWorkGate.acquireDeliveryPass() else { return }
        defer { scheduledWorkGate.release(lease) }

        let due = scheduledSendStore.dueEntries(
            accountID: account.id,
            before: Date()
        )

        for candidate in due {
            guard !Task.isCancelled, await scheduledEditingLifetime.isCurrent(generation) else { return }
            guard let draftLease = scheduledWorkGate.acquireDraft(candidate.draftID, editing: false) else { continue }
            defer { scheduledWorkGate.release(draftLease) }
            do {
                let claimed = try await scheduledEditingLifetime.perform(generation: generation) {
                    self.scheduledSendStore.claimDueEntries(
                        accountID: self.account.id,
                        before: Date(),
                        onlyDraftID: candidate.draftID
                    ).first
                }
                guard let entry = claimed else { continue }
                // Keep unavailable content visible instead of silently discarding intent.
                let staged = await draftStagingStore?.draft(accountID: account.id, draftID: entry.draftID)
                guard let draft = staged, entry.matches(draft) else {
                    try await scheduledEditingLifetime.perform(generation: generation) {
                        self.scheduledSendStore.holdForReview(
                            draftID: entry.draftID,
                            accountID: self.account.id,
                            reason: staged == nil ? .draftUnavailable : .draftChanged
                        )
                    }
                    continue
                }
                do {
                    _ = try await performImmediateSend(
                        draft: draft, scheduledGeneration: generation, requiresStagedRevision: true
                    )
                    try await scheduledEditingLifetime.perform(generation: generation) {
                        self.scheduledSendStore.remove(draftID: draft.id, accountID: self.account.id)
                    }
                } catch {
                    let uncertain = Self.isUncertainDelivery(error)
                    try await scheduledEditingLifetime.perform(generation: generation) {
                        if uncertain {
                            // DATA may already be accepted. Outbox is the single
                            // review route; automatic retries could duplicate mail.
                            self.scheduledSendStore.holdForReview(
                                draftID: draft.id,
                                accountID: self.account.id,
                                reason: .deliveryUncertain
                            )
                        } else {
                            self.scheduledSendStore.recordSendFailure(
                                draftID: entry.draftID, accountID: self.account.id, now: Date(),
                                baseInterval: Self.scheduledSendBackoffBase, maxInterval: Self.scheduledSendBackoffMax
                            )
                        }
                    }
                }
            } catch { return } // Retired sessions cannot mutate a replacement account's intent.
        }
        // Publish after releasing ownership so observers see settled review state.
        // The deferred token release also covers early returns and is idempotent.
        scheduledWorkGate.release(lease)
        await emit([.outboxChanged])
    }

    // MARK: ScheduledSendManaging

    public func pendingScheduledSends() -> [PendingScheduledSend] {
        let entries = scheduledSendStore.entries(accountID: account.id)
        let summaries = scheduledSummaryLock.withLock { () -> [String: ScheduledSummary] in
            let ids = Set(entries.map(\.draftID))
            scheduledSummaries = scheduledSummaries.filter { ids.contains($0.key) }
            return scheduledSummaries
        }
        return entries.map {
            // 0.3.0 saved schedules without a draft revision. They can never be
            // sent, so ask for review now instead of when the time has passed.
            let isUnverifiable = $0.draftRevision == nil && $0.claimedAt == nil
            let state: ScheduledSendState = isUnverifiable ? .needsReview : $0
                .claimedAt == nil ? .waiting : (scheduledWorkGate.isDelivering($0.draftID) ? .delivering : .needsReview)
            let error: String?
            switch isUnverifiable ? .draftChanged : $0.reviewReason {
            case .draftChanged: error = ScheduledSendEditingError.draftChanged.errorDescription
            case .draftUnavailable: error = String(
                    localized: "Brev can't find this message any more, so it wasn't sent.",
                    bundle: .module
                )
            case .deliveryUncertain: error = String(
                    localized: "This message may already be sent. Look in Sent before you send it again.",
                    bundle: .module
                )
            case .retryLimit: error = String(
                    localized: "Brev couldn't send this message and has stopped trying. Check the account's settings, then send it again.",
                    bundle: .module
                )
            case nil:
                error = state == .needsReview ? String(
                    localized: "Sending was interrupted. Look in Sent before you send it again.",
                    bundle: .module
                )
                    : ($0.nextAttemptAt == nil ? nil : String(
                        localized: "Not sent yet. Brev tries again by itself.",
                        bundle: .module
                    ))
            }
            let summary = summaries[$0.draftID]
            return PendingScheduledSend(draftID: $0.draftID, scheduledFor: $0.scheduledFor, subject: summary?.subject ?? "",
                                        recipients: summary?.recipients ?? [], state: state, lastError: error,
                                        nextAttemptAt: $0.nextAttemptAt)
        }
    }

    /// Reads retained content with the schedule store's authoritative due date.
    public func scheduledDraft(id: String) async throws -> Draft {
        guard let entry = scheduledSendStore.entries(accountID: account.id).first(where: { $0.draftID == id }),
              var draft = await draftStagingStore?.draft(accountID: account.id, draftID: id) else {
            throw ScheduledSendEditingError.notFound
        }
        guard entry.matches(draft) else { throw ScheduledSendEditingError.draftChanged }
        draft.scheduledFor = entry.scheduledFor
        scheduledSummaryLock.withLock { scheduledSummaries[id] = ScheduledSummary(draft) }
        return draft
    }

    /// Withdraws a waiting schedule, keeping its editable message content.
    public func cancelScheduledSend(id: String) async throws -> Draft? {
        try await withScheduledEditing(draftID: id) {
            let entries = self.scheduledSendStore.entries(accountID: self.account.id)
            guard let entry = entries.first(where: { $0.draftID == id }) else {
                throw ScheduledSendEditingError.notFound
            }
            // Withdrawing an obsolete schedule must not edit the replacement draft.
            var draft: Draft?
            if let store = self.draftStagingStore,
               let scheduled = await store.draft(accountID: self.account.id, draftID: id), entry.matches(scheduled) {
                let stored = await self.releasingOutdatedUID(scheduled, isWithdrawn: true)
                var editable = stored
                editable.scheduledFor = nil
                guard await store.stageForRetry(
                    editable, accountID: self.account.id, ifMatching: stored, uidValidity: nil
                ) else {
                    throw ScheduledSendEditingError.stagingUnavailable
                }
                draft = editable
            }
            try self.scheduledSendStore.editWaiting(draftID: id, accountID: self.account.id, date: nil, allowClaimed: true)
            if let draft { _ = await self.state.stageDraft(draft, assignLocalID: false) }
            _ = self.scheduledSummaryLock.withLock { self.scheduledSummaries.removeValue(forKey: id) }
            await self.emit([.outboxChanged])
            return draft
        }
    }

    /// Changes a waiting delivery time without overwriting the user's draft body.
    public func rescheduleSend(id: String, for date: Date) async throws {
        guard date.timeIntervalSince1970.isFinite else { throw ScheduledSendEditingError.invalidDate }
        try await withScheduledEditing(draftID: id) {
            try self.scheduledSendStore.editWaiting(draftID: id, accountID: self.account.id, date: date)
            await self.emit([.outboxChanged])
        }
    }

    /// Explicit review can release an interrupted claim once no live delivery owns the account.
    public func retryReviewedScheduledSend(id: String, for date: Date) async throws {
        guard date.timeIntervalSince1970.isFinite else { throw ScheduledSendEditingError.invalidDate }
        try await withScheduledEditing(draftID: id) {
            _ = try await self.scheduledDraft(id: id)
            try self.scheduledSendStore.editWaiting(draftID: id, accountID: self.account.id, date: date, allowClaimed: true)
            await self.emit([.outboxChanged])
        }
    }

    private func withScheduledEditing<Value: Sendable>(
        draftID: String,
        _ operation: @Sendable @escaping () async throws -> Value
    ) async throws -> Value {
        try await scheduledEditingLifetime.perform {
            guard let lease = self.scheduledWorkGate.acquireDraft(draftID, editing: true)
            else { throw ScheduledSendEditingError.busy }
            defer { self.scheduledWorkGate.release(lease) }
            return try await operation()
        }
    }

    public func deliverDueScheduledSends() async {
        // Background refresh and quit hooks must not bypass retry backoff.
        await deliverDueScheduledDrafts()
    }

    private func startScheduledSendPoller() {
        let newTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.scheduledSendPollInterval)
                guard !Task.isCancelled, let self else { return }
                await deliverDueScheduledDrafts()
            }
        }
        let previous: Task<Void, Never>? = scheduledSendTaskLock.withLock {
            let old = scheduledSendTask
            scheduledSendTask = newTask
            return old
        }
        previous?.cancel()
    }

    private func stopScheduledSendPoller() {
        let previous: Task<Void, Never>? = scheduledSendTaskLock.withLock {
            let old = scheduledSendTask
            scheduledSendTask = nil
            return old
        }
        previous?.cancel()
    }

    private func validateSourceID(_ sourceID: MailSourceID) throws {
        guard sourceID.accountID == account.id else {
            throw MailBackendError.notFound(id: sourceID.accountID)
        }
        guard sourceID.mailboxID == account.id else {
            throw MailBackendError.notFound(id: sourceID.mailboxID)
        }
    }

    /// Resolves reply-linked members through the local index only — no network
    /// I/O. Spam and Trash members are excluded unless explicitly requested;
    /// the snapshot records which folders were actually excluded (ADR-0074).
    public func cachedConversation(
        around anchor: ConversationMember,
        includeSpamAndTrash: Bool
    ) async throws -> ConversationSnapshot {
        guard anchor.sourceID.accountID == account.id,
              anchor.sourceID.mailboxID == account.id else {
            throw ConversationLookupError.foreignSource
        }
        guard let index = localSearchIndex as? any MailConversationIndex else {
            // No index wired: the honest cached scope is the selected message.
            return try ConversationSnapshot(anchor: anchor.location, members: [anchor], coverage: .cached)
        }
        let excluded = includeSpamAndTrash ? [] : await spamAndTrashFolderIDs()
        return try await index.cachedConversation(around: anchor, excludingFolderIDs: excluded)
    }

    /// Folder IDs whose role is Spam or Trash, from the connected folder list
    /// or the last cached folder snapshot. Unknown folders exclude nothing.
    private func spamAndTrashFolderIDs() async -> Set<Folder.ID> {
        let folders: [Folder]
        if let connected = try? await state.requireConnectedFolders() {
            folders = connected
        } else {
            folders = await folderCache?.snapshot(accountID: account.id)?.folders ?? []
        }
        return Self.spamAndTrashFolderIDs(in: folders)
    }

    /// Enumerates cached headers without connecting or truncating saved-view candidates.
    public func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try validateSourceID(sourceID)
        try Task.checkCancellation()
        let results = await cachedSearchResults(
            for: SearchQuery(folderID: folder.id, execution: .cacheOnly), folders: [folder], limit: Int.max
        )
        try Task.checkCancellation()
        return results
    }

    /// Returns at most `limit` newest cached headers in `folder`, optionally bounded by `since`.
    public func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader] {
        try validateSourceID(sourceID)
        guard limit > 0 else { return [] }
        try Task.checkCancellation()
        let dateRange = since.map { $0 ... Date.distantFuture }
        let results = await cachedSearchResults(
            for: SearchQuery(folderID: folder.id, dateRange: dateRange, execution: .cacheOnly),
            folders: [folder],
            limit: limit
        )
        try Task.checkCancellation()
        return results
    }

    public func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        try await performSearch(query, onUpdate: nil)
    }

    /// Publishes source-validated cached matches and server pages before final completion.
    public func searchWithProgress(
        _ query: SearchQuery,
        sourceID: MailSourceID?,
        onUpdate: @escaping MailSearchProgressHandler
    ) async throws -> [MessageHeader] {
        if let sourceID { try validateSourceID(sourceID) }
        return try await performSearch(query, onUpdate: onUpdate)
    }

    private func performSearch(_ query: SearchQuery, onUpdate: MailSearchProgressHandler?) async throws -> [MessageHeader] {
        try Task.checkCancellation()
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Search")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        func durationMilliseconds() -> Int {
            MailPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
        }

        let folders: [Folder]
        do {
            folders = try await state.requireConnectedFolders()
        } catch {
            try Task.checkCancellation()
            if query.execution != .serverOnly {
                let cachedFolders = await folderCache?.snapshot(accountID: account.id)?.folders ?? []
                let cachedResults = await cachedSearchResults(for: query, folders: cachedFolders)
                try Task.checkCancellation()
                if query.execution == .cacheOnly || !cachedResults.isEmpty {
                    MailPerformanceDiagnostics.logSearchFinished(
                        snapshot: MailPerformanceDiagnostics.searchSnapshot(
                            for: query,
                            searchedFolderCount: query.folderID == nil ? cachedFolders.count : 1
                        ),
                        path: query.execution == .cacheOnly ? .cacheOnly : .cacheFallback,
                        resultCount: cachedResults.count,
                        durationMilliseconds: durationMilliseconds()
                    )
                    await onUpdate?(MailSearchUpdate(
                        headers: cachedResults,
                        coverage: .cached,
                        replacesResults: true,
                        isComplete: true
                    ))
                    try Task.checkCancellation()
                    return cachedResults
                }
            }
            MailPerformanceDiagnostics.logSearchFailed(
                snapshot: MailPerformanceDiagnostics.searchSnapshot(for: query, searchedFolderCount: 0),
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
        let searchedFolderCount = query.folderID == nil ? folders.count : 1
        let snapshot = MailPerformanceDiagnostics.searchSnapshot(
            for: query,
            searchedFolderCount: searchedFolderCount
        )
        let cachedResults = query.execution == .serverOnly
            ? []
            : await cachedSearchResults(for: query, folders: folders)
        try Task.checkCancellation()
        if query.execution == .cacheOnly {
            MailPerformanceDiagnostics.logSearchFinished(
                snapshot: snapshot,
                path: .cacheOnly,
                resultCount: cachedResults.count,
                durationMilliseconds: durationMilliseconds()
            )
            await onUpdate?(MailSearchUpdate(headers: cachedResults, coverage: .cached, replacesResults: true, isComplete: true))
            try Task.checkCancellation()
            return cachedResults
        }
        if !cachedResults.isEmpty {
            await onUpdate?(MailSearchUpdate(headers: cachedResults, coverage: .cached, replacesResults: true))
            try Task.checkCancellation()
        }
        // Cached hits are not proof of complete coverage. Explicit online
        // searches still consult the server; cache-only remains entirely local.
        guard searchMessagesOperation != nil || searchMessagePageOperation != nil else {
            if query.execution == .cacheThenServer, !cachedResults.isEmpty {
                MailPerformanceDiagnostics.logSearchFinished(
                    snapshot: snapshot,
                    path: .cacheFallback,
                    resultCount: cachedResults.count,
                    durationMilliseconds: durationMilliseconds()
                )
                await onUpdate?(MailSearchUpdate(
                    headers: cachedResults,
                    coverage: .cached,
                    replacesResults: true,
                    isComplete: true
                ))
                try Task.checkCancellation()
                return cachedResults
            }
            let error = MailBackendError.notSupported(capabilities)
            MailPerformanceDiagnostics.logSearchFailed(
                snapshot: snapshot,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
        if query.hasAttachments != nil, fetchMessageSourceOperation == nil {
            let error = MailBackendError.notSupported(capabilities)
            MailPerformanceDiagnostics.logSearchFailed(
                snapshot: snapshot,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
        let folderIDs: [Folder.ID]
        if let folderID = query.folderID {
            folderIDs = [folderID]
        } else {
            folderIDs = folders.map(\.id)
        }
        guard !folderIDs.isEmpty else {
            MailPerformanceDiagnostics.logSearchFinished(
                snapshot: snapshot,
                path: .server,
                resultCount: 0,
                durationMilliseconds: durationMilliseconds()
            )
            await onUpdate?(MailSearchUpdate(headers: [], coverage: .server, isComplete: true))
            try Task.checkCancellation()
            return []
        }

        var completedSearchFolders = 0
        do {
            var headers: [MessageHeader] = []
            for folderID in folderIDs {
                try Task.checkCancellation()
                if let searchMessagePageOperation {
                    try await headers.append(contentsOf: searchPagedHeaders(
                        folderID: folderID,
                        query: query,
                        operation: searchMessagePageOperation,
                        onUpdate: onUpdate
                    ))
                } else {
                    let listings = try await searchMessagesWithAuthenticatedOAuthRetry(
                        folderID: folderID,
                        query: Self.serverSearchQuery(from: query),
                        limit: query.hasAttachments == nil ? Self.legacySearchCandidateLimit : Int.max
                    )
                    if query.hasAttachments == nil, listings.count >= Self.legacySearchCandidateLimit {
                        throw Self.incompleteSearchError
                    }
                    let batch = try await searchHeaders(
                        from: listings,
                        folderID: folderID,
                        attachmentFilter: query.hasAttachments
                    )
                    headers.append(contentsOf: batch)
                    await onUpdate?(MailSearchUpdate(headers: batch, coverage: .server))
                    try Task.checkCancellation()
                }
                completedSearchFolders += 1
            }

            try Task.checkCancellation()
            let results = Self.sortedSearchResults(headers)
            MailPerformanceDiagnostics.logSearchFinished(
                snapshot: snapshot,
                path: .server,
                resultCount: results.count,
                durationMilliseconds: durationMilliseconds()
            )
            await onUpdate?(MailSearchUpdate(headers: [], coverage: .server, isComplete: true))
            try Task.checkCancellation()
            return results
        } catch {
            try Task.checkCancellation()
            if completedSearchFolders > 0, Self.shouldUseCacheFallback(for: error) {
                throw Self.incompleteSearchError
            }
            if query.execution == .cacheThenServer,
               !cachedResults.isEmpty,
               Self.shouldUseCacheFallback(for: error) {
                MailPerformanceDiagnostics.logSearchFinished(
                    snapshot: snapshot,
                    path: .cacheFallback,
                    resultCount: cachedResults.count,
                    durationMilliseconds: durationMilliseconds()
                )
                await onUpdate?(MailSearchUpdate(
                    headers: cachedResults,
                    coverage: .cached,
                    replacesResults: true,
                    isComplete: true
                ))
                try Task.checkCancellation()
                return cachedResults
            }
            MailPerformanceDiagnostics.logSearchFailed(
                snapshot: snapshot,
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
    }

    public func search(_ query: SearchQuery, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try validateSourceID(sourceID)
        return try await search(query)
    }

    public func replayPendingMutations(processSends: Bool = true) async throws -> MutationProcessingResult {
        guard let offlineMutationQueue else { return MutationProcessingResult() }
        // Serialize replay: overlapping triggers (reconnect, network-online,
        // restore) would otherwise each process the same pending snapshot and
        // double-apply mutations — including re-sending a queued message.
        guard await state.beginReplayIfIdle() else { return MutationProcessingResult() }
        do {
            try await migrateLegacyQueuedDrafts(in: offlineMutationQueue)
            let processor = OfflineMutationProcessor(
                queue: offlineMutationQueue, applier: self, conflictStore: offlineMutationConflictStore
            )
            let result = try await processor.process(processSends: processSends)
            await state.recordMutationProcessingResult(result)
            await state.endReplay()
            return result
        } catch {
            await state.endReplay()
            throw error
        }
    }

    private func stagedSendMutation(for draft: Draft, replacing previous: PendingMutation? = nil) throws -> PendingMutation {
        var mutation = PendingMutation(
            id: previous?.id ?? UUID(),
            kind: .sendStagedDraft(stagedDraftID: draft.id),
            sourceID: previous?.sourceID,
            messageIDs: previous?.messageIDs ?? [],
            createdAt: previous?.createdAt ?? Date(),
            attempt: previous?.attempt ?? 0
        )
        mutation.stagedDraftRevision = try PendingMutation.revision(of: draft)
        return mutation
    }

    private func migrateLegacyQueuedDrafts(in queue: any OfflineMutationQueue) async throws {
        guard draftStagingStore != nil else { return }
        for mutation in try await queue.pending() {
            guard case .send(draft: let draft) = mutation.kind else { continue }
            // A different staged draft must survive migration. Its digest will
            // fail validation and surface the old intent as a conflict.
            _ = await draftStagingStore?.stageForRetry(draft, accountID: account.id, ifMatching: nil, uidValidity: nil)
            try await queue.update(stagedSendMutation(for: draft, replacing: mutation))
        }
    }

    public func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth {
        let snapshot = await state.syncHealthSnapshot()
        let pendingStatus = await pendingMutationCount()
        let conflictStatus = await mutationConflictStatus()
        let indexMetrics = await indexMetrics(during: snapshot.indexStatus)
        let cacheSizeBytes = cachedMessageCacheSizeBytesForSyncHealth()
            + Int(indexMetrics?.databaseBytes ?? 0)
        let sourceError: String?
        do {
            try validateSourceID(sourceID)
            sourceError = nil
        } catch MailBackendError.notFound(let id) {
            sourceError = "Sync health was requested for an unknown IMAP mailbox source (\(id))."
        } catch {
            sourceError = error.localizedDescription
        }
        let sanitizedSourceError = Self.sanitizedSyncErrorDescription(sourceError)
        let sanitizedPendingError = Self.sanitizedSyncErrorDescription(pendingStatus.errorDescription)
        let sanitizedConflictError = Self.sanitizedSyncErrorDescription(conflictStatus.errorDescription)
        let sanitizedReplayError = Self.sanitizedSyncErrorDescription(snapshot.lastReplayConflictDescription)
        let sanitizedBackgroundError = Self.sanitizedSyncErrorDescription(snapshot.lastErrorDescription)
        let lastErrorDescription = sanitizedSourceError
            ?? sanitizedPendingError
            ?? sanitizedConflictError
            ?? sanitizedReplayError
            ?? sanitizedBackgroundError
        let replayConflictCount = conflictStatus.count > 0
            ? conflictStatus.count
            : snapshot.lastReplayConflictCount
        let healthState: SyncHealthState
        if sanitizedSourceError != nil || sanitizedPendingError != nil {
            healthState = .providerError
        } else if sanitizedConflictError != nil {
            healthState = .degraded
        } else if sanitizedReplayError != nil {
            healthState = .degraded
        } else if sanitizedBackgroundError != nil, snapshot.lastErrorRequiresReauthentication {
            healthState = .authenticationRequired
        } else if case .rebuilding = snapshot.indexStatus {
            healthState = .indexing
        } else if snapshot.isConnected {
            healthState = pendingStatus.count > 0 || lastErrorDescription != nil ? .degraded : .healthy
        } else {
            healthState = .offline
        }

        return AccountSyncHealth(
            sourceID: sourceID,
            state: healthState,
            lastSuccessfulSyncAt: snapshot.lastSuccessfulSyncAt,
            lastErrorDescription: lastErrorDescription,
            indexStatus: snapshot.indexStatus,
            cacheSizeBytes: cacheSizeBytes,
            localSearchIndexMetrics: indexMetrics,
            pendingMutationCount: pendingStatus.count,
            replayConflictCount: replayConflictCount,
            backgroundRefreshSnapshot: snapshot.lastBackgroundRefreshSnapshot,
            searchIndexProgress: snapshot.searchIndexProgress
        )
    }

    /// The mail window asks for sync health twice a second during an import, and each count goes through the
    /// index of the whole mailbox. Counts up to two seconds old are good enough until the import ends, and
    /// from then on every answer is a new one.
    private func indexMetrics(during status: SearchIndexStatus) async -> LocalSearchIndexMetrics? {
        guard case .rebuilding = status else { return await localSearchIndex?.metrics(for: account) }
        if let recent = await state.importMetrics(readWithin: .seconds(2)) { return recent }
        let metrics = await localSearchIndex?.metrics(for: account)
        await state.recordImportMetrics(metrics)
        return metrics
    }

    public func syncConflicts(for sourceID: MailSourceID) async throws -> [MutationConflict] {
        try validateSourceID(sourceID)
        return try await offlineMutationConflictStore?.conflicts() ?? []
    }

    /// Returns the account's replay failures for the Settings review list.
    public func replayConflicts(for sourceID: MailSourceID) async -> [ReplayConflict] {
        let conflicts = await (try? syncConflicts(for: sourceID)) ?? []
        guard !conflicts.isEmpty else { return [] }
        let folders = await (try? cachedFolders(in: sourceID)) ?? []
        return conflicts.map {
            ReplayConflict(
                id: $0.id,
                folderName: account.emailAddress,
                operationDescription: $0.mutation.kind.operationDescription(in: folders),
                failureReason: $0.message,
                detectedAt: $0.detectedAt
            )
        }
    }

    /// Dismisses one warning without sending or deleting its draft.
    public func dismissConflict(id: UUID, sourceID: MailSourceID) async {
        do {
            try validateSourceID(sourceID)
            try await offlineMutationConflictStore?.remove(id: id)
            await state.clearReplayConflictDescription()
        } catch { return }
    }

    /// Clears all reviewed warnings for this mailbox.
    public func dismissAllConflicts(for sourceID: MailSourceID) async {
        try? await clearSyncConflicts(for: sourceID)
    }

    // MARK: OutboxManaging

    public func pendingMutations() async -> [PendingMutation] {
        await (try? offlineMutationQueue?.pending()) ?? []
    }

    public func discardMutation(id: UUID) async {
        try? await offlineMutationQueue?.remove(id: id)
    }

    public func discardAllMutations() async {
        try? await offlineMutationQueue?.removeAll()
    }

    public func retrySync(for sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await connect()
        _ = try await replayPendingMutations()
        _ = try await refreshConnectedMailboxFirstPages(limit: nil)
    }

    public func refreshMailbox(for sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await connect()
        let summary = try await refreshConnectedMailboxFirstPages(
            limit: Self.maximumBackgroundRefreshFolderCount
        )
        await state.recordBackgroundRefreshSummary(summary)
    }

    private func refreshConnectedMailboxFirstPages(limit: Int?) async throws -> BackgroundRefreshSnapshot? {
        guard listMessagesOperation != nil else { return nil }
        let folders = try await state.requireConnectedFolders()
        let refreshFolders = Self.prioritizedBackgroundRefreshFolders(folders, limit: limit)
        let total = refreshFolders.count
        // Surface a determinate download indicator while the refresh runs.
        // Emit progress in both the success and failure branches so a
        // per-folder error can never strand the bar short of `total`.
        if total > 1 {
            await state.emit(.syncProgress(completed: 0, total: total))
        }
        for (index, folder) in refreshFolders.enumerated() {
            do {
                try await refreshConnectedFolderFirstPage(folder)
                await state.emit(.folderRefreshed(folderID: folder.id))
            } catch {
                await state.emit(.folderRefreshed(folderID: folder.id))
            }
            if total > 1 {
                await state.emit(.syncProgress(completed: index + 1, total: total))
            }
        }
        guard limit != nil else { return nil }
        return BackgroundRefreshSnapshot(
            refreshedFolderCount: refreshFolders.count,
            deferredFolderCount: max(0, folders.count - refreshFolders.count),
            refreshedAt: Date()
        )
    }

    private struct SearchIndexRebuildSummary: Sendable {
        var indexedMessageCount = 0
        var cachedBodyMessageIDs: [MessageHeader.ID] = []
        var bodyBackfillFailureCount = 0
        var validationHeader: MessageHeader?
    }

    private struct SearchIndexBodyBackfillSummary: Sendable {
        var cachedBodyMessageIDs: [MessageHeader.ID] = []
        var failureCount = 0
    }

    private func rebuildConnectedSearchIndex() async throws -> SearchIndexRebuildSummary {
        guard listMessagesOperation != nil else {
            throw MailBackendError.notSupported(capabilities)
        }
        let folders = try await state.requireConnectedFolders()
        let total = folders.count
        if total > 1 {
            await state.emit(.syncProgress(completed: 0, total: total))
        }
        await state.recordIndexingProgress(
            0,
            snapshot: SearchIndexProgressSnapshot(
                completedFolderCount: 0,
                totalFolderCount: total,
                indexedMessageCount: 0
            )
        )

        var summary = SearchIndexRebuildSummary()
        var indexedMessageIDs = Set<MessageHeader.ID>()
        for (index, folder) in folders.enumerated() {
            var pageToken: String?
            var visitedPageTokens = Set<String>()
            while true {
                if let pageToken,
                   !visitedPageTokens.insert(pageToken).inserted {
                    throw MailBackendError.backendSpecific(
                        message: String(
                            localized: "The mail server sent the same messages twice. Refresh the mailbox and try again.",
                            bundle: .module
                        )
                    )
                }

                let page = try await listMessagesWithAuthenticatedOAuthRetry(
                    folderID: folder.id,
                    pageToken: pageToken,
                    limit: 50
                )
                await recordGmailLabelSupport(from: page)
                let headers = page.messages.map { Self.header(from: $0, folderID: folder.id) }
                if pageToken == nil {
                    await reconcileUIDValidity(page.uidValidity, folderID: folder.id)
                    let headerChangeEvents = await reconcileFirstPageHeaderChanges(
                        headers,
                        folderID: folder.id,
                        removesMissingHeaders: page.nextPageToken == nil
                    )
                    await cacheHeaders(
                        headers,
                        folderID: folder.id,
                        uidValidity: page.uidValidity,
                        highestModSeq: page.highestModSeq,
                        nextPageToken: page.nextPageToken
                    )
                    await emit(headerChangeEvents)
                } else {
                    var headerChangeEvents: [MailEvent] = []
                    if let updateEvent = await cachedHeaderUpdateEvent(
                        headers,
                        folderID: folder.id
                    ) {
                        headerChangeEvents.append(updateEvent)
                    }
                    if let removalEvent = await reconcileCachedPageRemovals(
                        headers,
                        folderID: folder.id,
                        pageToken: pageToken
                    ) {
                        headerChangeEvents.append(removalEvent)
                    }
                    await cacheHeaders(
                        headers,
                        folderID: folder.id,
                        nextPageToken: page.nextPageToken,
                        mergingWithExisting: true,
                        loadedPageToken: pageToken
                    )
                    await emit(headerChangeEvents)
                }
                await state.recordListedMessageIDs(
                    headers.map(\.id),
                    folderID: folder.id,
                    isCompleteFolderWindow: page.nextPageToken == nil
                )
                var newlyIndexedHeaders: [MessageHeader] = []
                for header in headers {
                    if indexedMessageIDs.insert(header.id).inserted {
                        summary.indexedMessageCount += 1
                        newlyIndexedHeaders.append(header)
                        if summary.validationHeader == nil,
                           Self.searchIndexValidationQuery(for: header) != nil {
                            summary.validationHeader = header
                        }
                    }
                }
                let backfillSummary = try await backfillMessageSources(newlyIndexedHeaders)
                summary.cachedBodyMessageIDs.append(contentsOf: backfillSummary.cachedBodyMessageIDs)
                summary.bodyBackfillFailureCount += backfillSummary.failureCount
                if total > 0 {
                    await state.recordIndexingProgress(
                        Double(index) / Double(total),
                        snapshot: SearchIndexProgressSnapshot(
                            completedFolderCount: index,
                            totalFolderCount: total,
                            indexedMessageCount: summary.indexedMessageCount,
                            bodyBackfillFailureCount: summary.bodyBackfillFailureCount
                        )
                    )
                }

                guard let nextPageToken = page.nextPageToken else { break }
                pageToken = nextPageToken
            }

            await state.emit(.folderRefreshed(folderID: folder.id))
            if total > 1 {
                await state.emit(.syncProgress(completed: index + 1, total: total))
            }
            if total > 0 {
                let progress = Double(index + 1) / Double(total)
                await state.recordIndexingProgress(
                    progress,
                    snapshot: SearchIndexProgressSnapshot(
                        completedFolderCount: index + 1,
                        totalFolderCount: total,
                        indexedMessageCount: summary.indexedMessageCount,
                        bodyBackfillFailureCount: summary.bodyBackfillFailureCount
                    )
                )
            }
        }
        return summary
    }

    private func backfillMessageSources(_ headers: [MessageHeader]) async throws -> SearchIndexBodyBackfillSummary {
        guard sourceCache != nil || localSearchIndex != nil,
              fetchMessageSourceOperation != nil
        else { return SearchIndexBodyBackfillSummary() }
        var summary = SearchIndexBodyBackfillSummary()
        for header in headers {
            do {
                _ = try await loadMessageSource(messageID: header.id)
                summary.cachedBodyMessageIDs.append(header.id)
            } catch {
                if error is CancellationError { throw error }
                summary.failureCount += 1
            }
        }
        return summary
    }

    private static func prioritizedBackgroundRefreshFolders(
        _ folders: [Folder],
        limit: Int?
    ) -> [Folder] {
        let orderedFolders = folders.enumerated().sorted { first, second in
            let firstPriority = backgroundRefreshPriority(for: first.element.role)
            let secondPriority = backgroundRefreshPriority(for: second.element.role)
            if firstPriority != secondPriority {
                return firstPriority < secondPriority
            }
            return first.offset < second.offset
        }.map(\.element)
        guard let limit else { return orderedFolders }
        return Array(orderedFolders.prefix(limit))
    }

    private static func backgroundRefreshPriority(for role: FolderRole) -> Int {
        switch role {
        case .inbox: return 0
        case .custom: return 1
        case .archive: return 2
        case .starred: return 3
        case .sent: return 4
        case .drafts: return 5
        case .allMail: return 6
        case .spam: return 7
        case .trash: return 8
        case .scheduled: return 9
        case .snoozed: return 10
        }
    }

    public func rebuildSearchIndex(for sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        guard listMessagesOperation != nil else {
            throw MailBackendError.notSupported(capabilities)
        }
        guard localSearchIndex != nil else {
            let message = String(
                localized: "Brev can't open its mail storage on this device. Restart Brev and try again.",
                bundle: .module
            )
            await state.recordIndexingFailed(message)
            throw MailBackendError.backendSpecific(message: message)
        }
        guard await state.beginIndexingIfIdle() else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Brev is already downloading mail.", bundle: .module)
            )
        }
        do {
            try await connect()
            let summary = try await rebuildConnectedSearchIndex()
            try await validateSearchIndexRebuild(summary)
            if summary.bodyBackfillFailureCount > 0 {
                await state.recordIndexingCompletedWithBodyFailures(
                    messageCount: summary.indexedMessageCount,
                    failureCount: summary.bodyBackfillFailureCount
                )
            } else {
                await state.recordIndexingCompleted(messageCount: summary.indexedMessageCount)
            }
        } catch {
            await state.recordIndexingFailed(Self.userFacingDescription(for: error))
            throw error
        }
    }

    private static var incompleteDownloadMessage: String {
        String(
            localized: "Brev couldn't save all of the mail on this device. Check that there is free space, and try again.",
            bundle: .module
        )
    }

    private func validateSearchIndexRebuild(_ summary: SearchIndexRebuildSummary) async throws {
        guard summary.indexedMessageCount > 0,
              let metrics = await localSearchIndex?.metrics(for: account)
        else { return }
        guard metrics.indexedHeaderCount >= summary.indexedMessageCount,
              metrics.searchDocumentCount >= summary.indexedMessageCount
        else {
            throw MailBackendError.backendSpecific(
                message: Self.incompleteDownloadMessage
            )
        }
        guard metrics.cachedBodyCount >= summary.cachedBodyMessageIDs.count else {
            throw MailBackendError.backendSpecific(
                message: Self.incompleteDownloadMessage
            )
        }
        for messageID in summary.cachedBodyMessageIDs {
            guard await localSearchIndex?.cachedRawMessage(
                for: messageID,
                account: account
            ) != nil else {
                throw MailBackendError.backendSpecific(
                    message: Self.incompleteDownloadMessage
                )
            }
        }
        guard let validationHeader = summary.validationHeader,
              let validationQuery = Self.searchIndexValidationQuery(for: validationHeader)
        else { return }
        let results = await localSearchIndex?.search(
            validationQuery,
            account: account,
            limit: Self.indexVerificationSampleLimit
        ) ?? []
        guard results.contains(where: { $0.id == validationHeader.id }) else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "The downloaded mail can't be searched yet. Try again.", bundle: .module)
            )
        }
    }

    private static func searchIndexValidationQuery(for header: MessageHeader) -> SearchQuery? {
        let subject = header.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subject.isEmpty {
            return SearchQuery(
                folderID: header.folderID,
                dateRange: header.date ... header.date,
                subject: subject,
                execution: .cacheOnly
            )
        }

        let senderEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines)
        if !senderEmail.isEmpty {
            return SearchQuery(
                folderID: header.folderID,
                from: senderEmail,
                dateRange: header.date ... header.date,
                execution: .cacheOnly
            )
        }

        let recipientEmail = header.to
            .lazy
            .map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        if let recipientEmail {
            return SearchQuery(
                folderID: header.folderID,
                to: recipientEmail,
                dateRange: header.date ... header.date,
                execution: .cacheOnly
            )
        }

        return nil
    }

    public func resetLocalCacheAndIndex(for sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        guard await state.beginLocalResetIfIdle() else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Brev is already downloading mail.", bundle: .module)
            )
        }
        await clearLocalCaches()
        await draftStagingStore?.clear(accountID: account.id)
        try? await offlineMutationQueue?.removeAll()
        try? await offlineMutationConflictStore?.removeAll()
        await state.clearReplayConflictDescription()
        await state.resetIndexStatus()
        await state.endLocalReset()
    }

    public func clearSyncConflicts(for sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        try await offlineMutationConflictStore?.removeAll()
        await state.clearReplayConflictDescription()
    }

    public func retryConflict(id: UUID, sourceID: MailSourceID) async throws {
        try validateSourceID(sourceID)
        guard let store = offlineMutationConflictStore,
              let queue = offlineMutationQueue
        else { return }
        let conflicts = try await store.conflicts()
        guard let conflict = conflicts.first(where: { $0.id == id }) else { return }

        var retryMutation = conflict.mutation
        if case .send(draft: let draft) = retryMutation.kind {
            _ = await draftStagingStore?.stageForRetry(draft, accountID: account.id, ifMatching: nil, uidValidity: nil)
            retryMutation = try stagedSendMutation(for: draft, replacing: retryMutation)
        }
        // Enqueuing replaces other sends for the same ID. Refuse stale
        // retries before they can displace a newer delivery request.
        if case .sendStagedDraft(let draftID) = retryMutation.kind {
            retryMutation = try await followingReleasedUID(retryMutation, draftID: draftID)
            _ = try await validatedStagedDraft(draftID, for: retryMutation)
        }
        retryMutation.attempt = 0
        retryMutation.deliveryHeldForReview = nil
        try await queue.enqueue(retryMutation)
        try await store.remove(id: id)
        await state.clearReplayConflictDescription()
    }

    public func apply(_ mutation: PendingMutation) async throws {
        do {
            try await replay(mutation)
        } catch let partial as PartialMutationError {
            let completed = Set(partial.completedMessageIDs)
            throw MutationReplayError.partiallyApplied(
                remainingMessageIDs: mutation.messageIDs.filter { !completed.contains($0) },
                underlying: partial.underlying
            )
        }
    }

    private func replay(_ mutation: PendingMutation) async throws {
        try validateMutationSource(mutation.sourceID)
        switch mutation.kind {
        case .setRead(let isRead):
            try await setSystemFlag(.seen, isEnabled: isRead, for: mutation.messageIDs)
        case .setFlagged(let isFlagged):
            try await setSystemFlag(.flagged, isEnabled: isFlagged, for: mutation.messageIDs)
        case .setFlagColor:
            // IMAP flag colors are not replayable until keyword persistence is
            // implemented. Surface this queued intent as a conflict instead
            // of silently acknowledging and dropping the user's change.
            throw MailBackendError.notSupported(.flagColors)
        case .move(let folderID):
            try await performMove(messageIDs: mutation.messageIDs, toFolderID: folderID)
        case .copy(let folderID):
            do {
                try await performCopy(messageIDs: mutation.messageIDs, toFolderID: folderID)
            } catch MutationReplayError.partiallyApplied(let remaining, let error) where error is IMAPCopyOutcomeUnknownError {
                throw MutationReplayError.partiallyApplied(
                    remainingMessageIDs: remaining, underlying: MutationReplayError.deliveryUncertain
                )
            }
        case .delete:
            try await performDelete(messageIDs: mutation.messageIDs)
        case .setJunk(let isJunk):
            try await performSetJunk(isJunk, for: mutation.messageIDs)
        case .setLabels(let labels, let isEnabled):
            try await performSetLabels(labels, isEnabled: isEnabled, for: mutation.messageIDs)
        case .send(draft: let draft):
            try await replaySendDraft(draft)
        case .sendStagedDraft(let stagedDraftID):
            let draft = try await validatedStagedDraft(stagedDraftID, for: mutation)
            try await replaySendDraft(draft, requiresStagedRevision: true)
        }
    }

    /// A failed send is listed in Drafts, so its draft lets go of a server copy that is gone. The message
    /// is still the one the user sent, so the send follows it. Any other change is an edit and stays refused.
    private func followingReleasedUID(_ mutation: PendingMutation, draftID: Draft.ID) async throws -> PendingMutation {
        guard let store = draftStagingStore, let stored = await store.draft(accountID: account.id, draftID: draftID)
        else { return mutation }
        var sent = stored
        sent.remoteID = await store.serverState(accountID: account.id, draftID: draftID)?.formerRemoteID
        if sent.remoteID == nil { sent.remoteID = await state.releasedUID(draftID: draftID) }
        guard try PendingMutation.revision(of: sent) == mutation.stagedDraftRevision else { return mutation }
        return try stagedSendMutation(for: stored, replacing: mutation)
    }

    private func validatedStagedDraft(_ id: Draft.ID, for mutation: PendingMutation) async throws -> Draft {
        // An older ID-only entry cannot prove who the intended recipients
        // were. Surface it for review and leave the draft available.
        guard let expected = mutation.stagedDraftRevision,
              let draft = await draftStagingStore?.draft(accountID: account.id, draftID: id),
              try PendingMutation.revision(of: draft) == expected
        else { throw MailBackendError.notFound(id: id) }
        return draft
    }

    private func replaySendDraft(_ draft: Draft, requiresStagedRevision: Bool = false) async throws {
        // A scheduled send composed while offline is queued here with its
        // future delivery time intact (scheduleSend threw at requireConnected
        // before it could register the schedule). Replaying it on reconnect
        // must NOT deliver immediately — re-register the schedule so it fires
        // at the intended time. Only an overdue (past-due) schedule, or an
        // unscheduled send, goes out now.
        if let scheduledFor = draft.scheduledFor, scheduledFor > Date() {
            _ = try await scheduleSend(draft: draft, requiresStagedRevision: requiresStagedRevision)
        } else {
            do {
                _ = try await performImmediateSend(draft: draft, requiresStagedRevision: requiresStagedRevision)
            } catch where Self.isUncertainDelivery(error) {
                throw MutationReplayError.deliveryUncertain
            }
        }
    }

    public func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        _ = attachmentID
        try await state.requireConnected()
        throw MailBackendError.notSupported(capabilities)
    }

    public func replyToCalendarInvite(
        messageID: String,
        response: AttendeeState
    ) async throws {
        _ = messageID
        _ = response
        try await state.requireConnected()
        throw MailBackendError.notSupported(capabilities)
    }

    public func subscribeToChanges() -> AsyncStream<MailEvent> {
        let baseStream = state.eventStream()
        guard let idleEventsOperation,
              listMessagesOperation != nil
        else {
            return baseStream
        }

        return AsyncStream { continuation in
            let forwardingTask = Task {
                for await event in baseStream {
                    continuation.yield(event)
                }
            }
            let idleTask = Task {
                for await remoteAvailable in state.remoteAvailabilityStream() {
                    guard !Task.isCancelled else { return }
                    guard remoteAvailable else { continue }
                    await watchInboxAndActiveFolderForIdleEvents(using: idleEventsOperation)
                    return
                }
            }

            continuation.onTermination = { _ in
                forwardingTask.cancel()
                idleTask.cancel()
            }
        }
    }

    public func extensionService<Service>(_ type: Service.Type) -> Service? {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(LocalDraftAttachmentProviding.self):
            guard draftStagingStore != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(ProgressiveMailSearching.self):
            return self as? Service
        case ObjectIdentifier(CachedInboxUIDProviding.self), ObjectIdentifier(CachedMessageHeaderProviding.self),
             ObjectIdentifier(BoundedCachedHeaderProviding.self),
             ObjectIdentifier(CachedMessageBodyProviding.self),
             ObjectIdentifier(CachedListUnsubscribeProviding.self):
            return self as? Service
        case ObjectIdentifier(CachedConversationProviding.self):
            guard localSearchIndex is any MailConversationIndex else { return nil }
            return self as? Service
        case ObjectIdentifier(LocalAttachmentTextIndexing.self):
            guard localSearchIndex != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(BackgroundBodyIndexing.self):
            return self as? Service
        case ObjectIdentifier(RelatedConversationLoading.self):
            guard searchRelatedHeadersOperation != nil, relatedConversationConsent != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(SyncHealthReporting.self),
             ObjectIdentifier(SyncConflictReviewing.self),
             ObjectIdentifier(SyncConflictManaging.self),
             ObjectIdentifier(SyncHealthRepairing.self):
            return self as? Service
        case ObjectIdentifier(MailboxBackgroundRefreshing.self):
            return self as? Service
        case ObjectIdentifier(OutboxManaging.self):
            return self as? Service
        case ObjectIdentifier(MessageLabelManaging.self):
            guard setMessageLabelsOperation != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(ScheduledSendManaging.self), ObjectIdentifier(ScheduledSendEditing.self):
            // Retain metadata visibility and cancellation even if staging is unavailable.
            return self as? Service
        case ObjectIdentifier(ContactLookupProviding.self):
            return contactLookupProvider as? Service
        case ObjectIdentifier(ManageSieveRuleSyncing.self):
            guard let manageSieveRuleSyncOperation,
                  configuration.manageSieve != nil else {
                return nil
            }
            return IMAPManageSieveRuleSyncService(
                accountID: account.id,
                configuration: configuration,
                resolveCredential: { [self] in try await resolveCredential() },
                syncOperation: manageSieveRuleSyncOperation
            ) as? Service
        default:
            return nil
        }
    }

    public func setContactLookupProvider(_ provider: (any ContactLookupProviding)?) {
        contactLookupProvider = provider
    }

    /// Observes updates to cached messages without opening another IMAP IDLE subscription.
    public func cachedMutationRevision(in folder: Folder) async -> UInt64? {
        await state.cachedMutationRevision(for: folder.id)
    }

    /// Reads the largest cached UID without materializing the indexed folder.
    public func highestCachedUID(in folder: Folder) async throws -> UInt32? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            try await indexed.prepare(folderID: folder.id)
            let header = try await indexed.index.selectIMAPHeaders(.highestUID, folderID: folder.id, account: account).first
            return try header.flatMap { try UInt32(exactly: Self.messageReference(from: $0.id).uid) }
        }
        return await cachedHeaders(folderID: folder.id)?
            .compactMap { try? UInt32(exactly: Self.messageReference(from: $0.id).uid) }.max()
    }

    /// Returns only locally cached headers with UIDs above the previous Inbox watermark.
    public func cachedHeaders(in folder: Folder, afterUID: UInt32) async throws -> [MessageHeader] {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            try await indexed.prepare(folderID: folder.id)
            return try await indexed.index.selectIMAPHeaders(.newerUIDs(than: afterUID), folderID: folder.id, account: account)
        }
        return await cachedHeaders(folderID: folder.id)?
            .filter { ((try? Self.messageReference(from: $0.id).uid) ?? 0) > afterUID } ?? []
    }

    public func cachedMessageHeader(
        messageID: MessageHeader.ID,
        folderID: Folder.ID
    ) async -> MessageHeader? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do {
                try await indexed.prepare(folderID: folderID)
                return try await indexed.index.imapHeaders(ids: [messageID], folderID: folderID, account: account).first
            } catch { return nil }
        }
        return await cachedHeaders(folderID: folderID)?.first { $0.id == messageID }
    }

    /// Returns the cached headers for `messageIDs` from one read of the local store.
    public func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader] {
        guard !messageIDs.isEmpty else { return [:] }
        let headers: [MessageHeader]
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do {
                try await indexed.prepare(folderID: folderID)
                headers = try await indexed.index.imapHeaders(ids: messageIDs, folderID: folderID, account: account)
            } catch { return [:] }
        } else {
            let wanted = Set(messageIDs)
            headers = await cachedHeaders(folderID: folderID)?.filter { wanted.contains($0.id) } ?? []
        }
        return Dictionary(headers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Apply an offline-retention window to one folder by evicting cached
    /// message *bodies* that fall outside it. Headers stay (they are cheap
    /// and power the list/search); only the heavy body bytes are dropped,
    /// matching the "Headers only" semantics.
    ///
    /// Bodies carry no date, so the cutoff is computed from cached
    /// `MessageHeader.date` values. With no warm local-index or header-cache
    /// headers for the folder we have no dates and must not guess — the call
    /// no-ops.
    ///
    /// - Parameters:
    ///   - retentionDays: age cutoff in days; `nil` means no age limit.
    ///   - keepsBodies: `false` evicts every body in the folder
    ///     (Headers-only); `true` keeps bodies subject to `retentionDays`.
    public func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool
    ) async {
        await applyRetention(
            folderID: folderID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: []
        )
    }

    /// Pin-aware retention (#268): identical to the standard sweep except a body
    /// whose message ID is in `keepingMessageIDs` is never evicted. With an empty
    /// set this is byte-identical to the previous behaviour.
    public func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async {
        // keepAll: bodies kept, no age window — nothing to prune.
        if keepsBodies, retentionDays == nil { return }
        guard sourceCache != nil || bodyCache != nil || localSearchIndex != nil else { return }
        // Evict all folder bodies up front, keeping pinned IDs. The except-based
        // variant also reclaims orphan bodies (bodies with no surviving header)
        // that the per-header loop below cannot enumerate.
        if !keepsBodies {
            await sourceCache?.removeSources(
                inFolder: folderID,
                accountID: account.id,
                exceptMessageIDs: keepingMessageIDs
            )
            await bodyCache?.removeBodies(
                inFolder: folderID,
                accountID: account.id,
                exceptMessageIDs: keepingMessageIDs
            )
            await localSearchIndex?.deleteRawMessages(
                inFolder: folderID,
                except: keepingMessageIDs,
                account: account
            )
        }
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            guard keepsBodies, let retentionDays else { return }
            do {
                try await indexed.prepare(folderID: folderID)
                let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86400)
                let old = try await indexed.index.selectIMAPHeaders(.olderThan(cutoff), folderID: folderID, account: account)
                let ids = old.map(\.id).filter { !keepingMessageIDs.contains($0) }
                await removeCachedPayloads(messageIDs: ids)
                await indexed.index.deleteRawMessages(ids, account: account)
            } catch { return }
            return
        }
        guard let headers = await retentionHeaders(folderID: folderID),
              !headers.isEmpty
        else { return }

        let evictIDs: [MessageHeader.ID]
        if !keepsBodies {
            evictIDs = headers.map(\.id).filter { !keepingMessageIDs.contains($0) }
        } else if let retentionDays {
            let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86400)
            evictIDs = headers
                .filter { $0.date < cutoff && !keepingMessageIDs.contains($0.id) }
                .map(\.id)
        } else {
            return
        }

        guard !evictIDs.isEmpty else { return }
        await removeCachedPayloads(messageIDs: evictIDs)
        if keepsBodies || !keepingMessageIDs.isEmpty {
            await localSearchIndex?.deleteRawMessages(evictIDs, account: account)
        }
    }

    /// Evicts cached raw sources and parsed bodies for `messageIDs`, touching
    /// only the IDs each cache still holds.
    ///
    /// Retention re-sweeps every old message on each launch and settings
    /// change, yet almost none of them still have a cached payload. One key
    /// listing per cache replaces a stat and remove per message, while a body
    /// opened since the last sweep is still found and evicted.
    private func removeCachedPayloads(messageIDs: [MessageHeader.ID]) async {
        guard !messageIDs.isEmpty else { return }
        let candidates = Set(messageIDs)
        if let sourceCache {
            let cached = await sourceCache.cachedMessageIDs(accountID: account.id, matching: candidates)
            if !cached.isEmpty {
                await sourceCache.removeSources(messageIDs: messageIDs.filter(cached.contains), accountID: account.id)
            }
        }
        if let bodyCache {
            let cached = await bodyCache.cachedMessageIDs(accountID: account.id, matching: candidates)
            if !cached.isEmpty {
                await bodyCache.removeBodies(messageIDs: messageIDs.filter(cached.contains), accountID: account.id)
            }
        }
    }

    private func retentionHeaders(folderID: Folder.ID) async -> [MessageHeader]? {
        var headers: [MessageHeader] = []
        if let indexedHeaders = await retentionIndexedHeaders(folderID: folderID) {
            headers.append(contentsOf: indexedHeaders)
        }
        if let cached = await cachedHeaders(folderID: folderID) {
            headers.append(contentsOf: cached)
        }
        let deduplicated = Self.deduplicatedByID(headers)
        return deduplicated.isEmpty ? nil : deduplicated
    }

    private func retentionIndexedHeaders(folderID: Folder.ID) async -> [MessageHeader]? {
        guard let folder = await retentionFolder(id: folderID) else { return nil }
        return await allIndexedHeaders(folder: folder)
    }

    /// All cached headers for a folder, paged out of the local search index.
    /// `nil` when no index is wired or it holds nothing for the folder.
    private func allIndexedHeaders(folder: Folder) async -> [MessageHeader]? {
        guard let localSearchIndex else { return nil }
        var allHeaders: [MessageHeader] = []
        var pageToken: String?
        var visitedPageTokens = Set<String>()
        while true {
            guard let page = await localSearchIndex.cachedHeaders(
                for: folder,
                account: account,
                pageToken: pageToken
            ) else {
                return allHeaders.isEmpty ? nil : allHeaders
            }
            allHeaders.append(contentsOf: page.headers)

            guard let nextPageToken = page.nextPageToken else { break }
            guard visitedPageTokens.insert(nextPageToken).inserted else { break }
            pageToken = nextPageToken
        }
        return allHeaders
    }

    private func retentionFolder(id folderID: Folder.ID) async -> Folder? {
        if let folder = await state.folder(id: folderID) {
            return folder
        }
        return await folderCache?.snapshot(accountID: account.id)?
            .folders
            .first { $0.id == folderID }
    }

    private static func folders(from listings: [IMAPFolderListing]) -> [Folder] {
        let selectableListings = listings.filter(isSelectableMailbox)
        let selectablePaths = Set(selectableListings.map(\.path))
        let selectableByLowercased = Dictionary(
            selectableListings.map { ($0.path.lowercased(), $0.path) },
            uniquingKeysWith: { first, _ in first }
        )
        // IMAP \Noselect parents (notably Gmail's "[Gmail]" container) cannot be
        // SELECT-ed. Keep them out of the selectable folder set and resolve each
        // child's parent to its nearest selectable ancestor so skipping a
        // \Noselect container does not orphan grandchildren to depth 0.
        return selectableListings.map { listing in
            Folder(
                id: listing.path,
                name: listing.displayName,
                role: IMAPFolderListing.isPrimary(listing, in: selectableListings) ? listing.role : .custom,
                parentID: parentID(
                    for: listing,
                    selectablePaths: selectablePaths,
                    selectableByLowercased: selectableByLowercased
                ),
                unreadCount: listing.unreadCount,
                totalCount: listing.totalCount
            )
        }
    }

    private static func isSelectableMailbox(_ listing: IMAPFolderListing) -> Bool {
        !listing.flags.contains("noselect")
    }

    private static func folderDelimiters(from listings: [IMAPFolderListing]) -> [Folder.ID: String] {
        // A server can list the same mailbox path twice; keep the first rather
        // than trapping on the duplicate key.
        Dictionary(
            listings.map { listing in
                (listing.path, listing.delimiter.isEmpty ? "/" : listing.delimiter)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private static func parentID(
        for listing: IMAPFolderListing,
        selectablePaths: Set<String>,
        selectableByLowercased: [String: String]
    ) -> Folder.ID? {
        guard !listing.delimiter.isEmpty else { return nil }
        var candidate = listing.path
        while let range = candidate.range(of: listing.delimiter, options: .backwards) {
            let parentPath = String(candidate[..<range.lowerBound])
            if selectablePaths.contains(parentPath) {
                return parentPath
            }
            if parentPath.caseInsensitiveCompare("INBOX") == .orderedSame,
               let canonicalInbox = selectableByLowercased["inbox"] {
                return canonicalInbox
            }
            candidate = parentPath
        }
        return nil
    }

    private func folderID(name: String, parentID: Folder.ID?) async -> Folder.ID {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parentID, !parentID.isEmpty else {
            return trimmedName
        }
        let delimiter = await state.hierarchyDelimiter(for: parentID) ?? "/"
        return "\(parentID)\(delimiter)\(trimmedName)"
    }

    private static func parentFolderID(from folderID: Folder.ID) -> Folder.ID? {
        guard let separator = folderID.lastIndex(of: "/") else { return nil }
        let parentID = String(folderID[..<separator])
        return parentID.isEmpty ? nil : parentID
    }

    static func header(
        from listing: IMAPMessageListing,
        folderID: Folder.ID,
        hasAttachments: Bool = false
    ) -> MessageHeader {
        let id = "\(folderID):\(listing.uid)"
        return MessageHeader(
            id: id,
            threadID: listing.messageID.isEmpty ? id : listing.messageID,
            folderID: folderID,
            from: listing.from,
            replyTo: listing.replyTo,
            to: listing.to,
            cc: listing.cc,
            bcc: listing.bcc,
            subject: listing.subject,
            snippet: listing.snippet,
            date: listing.date,
            internalDate: listing.internalDate,
            isRead: listing.isRead,
            isFlagged: listing.isFlagged,
            isAnswered: listing.isAnswered,
            hasAttachments: hasAttachments,
            messageID: listing.messageID.isEmpty ? nil : listing.messageID,
            inReplyTo: listing.inReplyTo,
            references: listing.references,
            labels: listing.labels
        )
    }

    private static func updatedHeader(
        _ header: MessageHeader,
        date: Date? = nil,
        isRead: Bool? = nil,
        isFlagged: Bool? = nil
    ) -> MessageHeader {
        MessageHeader(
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
            date: date ?? header.date,
            isRead: isRead ?? header.isRead,
            isFlagged: isFlagged ?? header.isFlagged,
            isAnswered: header.isAnswered,
            isForwarded: header.isForwarded,
            hasAttachments: header.hasAttachments,
            flagColor: isFlagged == false ? nil : header.flagColor,
            messageID: header.messageID,
            inReplyTo: header.inReplyTo,
            references: header.references,
            labels: header.labels
        )
    }

    private static func serverSearchQuery(from query: SearchQuery) -> SearchQuery {
        guard query.hasAttachments != nil else { return query }
        var serverQuery = query
        serverQuery.hasAttachments = nil
        return serverQuery
    }

    private static func sortedSearchResults(_ headers: [MessageHeader]) -> [MessageHeader] {
        sortedHeaders(deduplicatedByID(headers))
    }

    private static func sortedHeaders(_ headers: [MessageHeader]) -> [MessageHeader] {
        headers.sorted { lhs, rhs in
            if lhs.date == rhs.date {
                return lhs.id > rhs.id
            }
            return lhs.date > rhs.date
        }
    }

    /// Merges a fetched page into the sorted cached headers. The common case —
    /// a "load more" page of strictly older, unseen messages — appends without
    /// the full-folder dictionary rebuild and re-sort.
    private static func mergedSortedHeaders(
        existing: [MessageHeader],
        incoming: [MessageHeader]
    ) -> [MessageHeader] {
        guard !incoming.isEmpty else { return existing }
        let deduplicatedIncoming = deduplicatedByID(incoming)
        guard let last = existing.last else { return sortedHeaders(deduplicatedIncoming) }

        let existingIDs = Set(existing.map(\.id))
        let hasOverlap = deduplicatedIncoming.contains { existingIDs.contains($0.id) }
        // A header sorts after the tail when its date is older, or on a tie
        // when its id is smaller (sortedHeaders order: date desc, then id desc).
        let allSortAfterTail = deduplicatedIncoming.allSatisfy {
            $0.date < last.date || ($0.date == last.date && $0.id < last.id)
        }
        if !hasOverlap, allSortAfterTail {
            return existing + sortedHeaders(deduplicatedIncoming)
        }

        var headersByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        for header in deduplicatedIncoming {
            headersByID[header.id] = header
        }
        return sortedHeaders(Array(headersByID.values))
    }

    /// Drops headers whose id already appeared (a server may return two FETCH
    /// lines for one UID), keeping the first occurrence and preserving order, so
    /// duplicate-id headers never enter the cache.
    private static func deduplicatedByID(_ headers: [MessageHeader]) -> [MessageHeader] {
        var seen = Set<MessageHeader.ID>()
        return headers.filter { seen.insert($0.id).inserted }
    }

    private func cacheHeaders(
        _ headers: [MessageHeader],
        folderID: Folder.ID,
        uidValidity: Int? = nil,
        highestModSeq: UInt64? = nil,
        nextPageToken: String? = nil,
        mergingWithExisting: Bool = false,
        loadedPageToken: String? = nil
    ) async {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do { try await indexed.prepare(folderID: folderID) } catch { return }
        }
        let uniqueHeaders = Self.deduplicatedByID(headers)
        if let pageIndex = localSearchIndex as? any IMAPHeaderPageIndex,
           !mergingWithExisting || loadedPageToken != nil {
            do {
                try await pageIndex.storeIMAPPage(IMAPHeaderPageWrite(
                    folderID: folderID, pageToken: loadedPageToken, headers: uniqueHeaders,
                    uidValidity: uidValidity, highestModSeq: highestModSeq, nextPageToken: nextPageToken
                ), account: account)
                if headerCache is IndexedIMAPMailboxHeaderCache { return }
            } catch {
                // Dual-write stage: the legacy cache remains authoritative on failure.
                await localSearchIndex?.storeHeaders(uniqueHeaders, account: account)
            }
        } else {
            await localSearchIndex?.storeHeaders(uniqueHeaders, account: account)
        }
        if headerCache is IndexedIMAPMailboxHeaderCache { return }
        let firstPageHeaderIDs = Set(headers.map(\.id))
        if let cachedSnapshot = await cachedHeaderSnapshot(folderID: folderID) {
            if !mergingWithExisting,
               let previousFirstPageHeaderIDs = cachedSnapshot.firstPageHeaderIDs {
                let retainedHeaders = nextPageToken == nil
                    ? []
                    : cachedSnapshot.headers.filter {
                        !previousFirstPageHeaderIDs.contains($0.id)
                    }
                var headersByID = Dictionary(retainedHeaders.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
                for header in headers {
                    headersByID[header.id] = header
                }
                await setCachedHeaderSnapshot(
                    IMAPMailboxHeaderCacheSnapshot(
                        headers: Self.sortedHeaders(Array(headersByID.values)),
                        uidValidity: uidValidity ?? cachedSnapshot.uidValidity,
                        highestModSeq: highestModSeq ?? cachedSnapshot.highestModSeq,
                        nextPageToken: nextPageToken,
                        firstPageHeaderIDs: firstPageHeaderIDs,
                        pageHeaderIDsByToken: cachedSnapshot.pageHeaderIDsByToken
                    ),
                    folderID: folderID
                )
                return
            }

            if mergingWithExisting {
                var pageHeaderIDsByToken = cachedSnapshot.pageHeaderIDsByToken
                if let loadedPageToken {
                    pageHeaderIDsByToken[loadedPageToken] = Set(headers.map(\.id))
                }
                let mergedHeaders = Self.mergedSortedHeaders(
                    existing: cachedSnapshot.headers,
                    incoming: headers
                )
                await setCachedHeaderSnapshot(
                    IMAPMailboxHeaderCacheSnapshot(
                        headers: mergedHeaders,
                        uidValidity: cachedSnapshot.uidValidity,
                        highestModSeq: highestModSeq ?? cachedSnapshot.highestModSeq,
                        nextPageToken: nextPageToken,
                        firstPageHeaderIDs: cachedSnapshot.firstPageHeaderIDs,
                        pageHeaderIDsByToken: pageHeaderIDsByToken
                    ),
                    folderID: folderID
                )
                return
            }
        }
        await setCachedHeaderSnapshot(
            IMAPMailboxHeaderCacheSnapshot(
                headers: Self.deduplicatedByID(headers),
                uidValidity: uidValidity,
                highestModSeq: highestModSeq,
                nextPageToken: nextPageToken,
                firstPageHeaderIDs: mergingWithExisting ? nil : firstPageHeaderIDs,
                pageHeaderIDsByToken: loadedPageToken.map {
                    [$0: firstPageHeaderIDs]
                } ?? [:]
            ),
            folderID: folderID
        )
    }

    /// Reconciles the server's reported UIDVALIDITY for a folder against the
    /// cache, clearing local caches and evicting folder-scoped pending mutations
    /// when it changed. Returns `true` when the UIDVALIDITY changed (so callers
    /// can force a full refetch even if other change signals look unchanged).
    @discardableResult
    private func reconcileUIDValidity(_ uidValidity: Int?, folderID: Folder.ID) async -> Bool {
        guard let uidValidity else { return false }
        let cachedUIDValidity = await cachedHeaderMetadata(folderID: folderID)?.uidValidity
        let previous = await [state.uidValidity(folderID: folderID), cachedUIDValidity]
            .compactMap { $0 }.first { $0 != uidValidity }
        let didChange = await state.recordUIDValidity(
            uidValidity, folderID: folderID, cachedUIDValidity: cachedUIDValidity
        )
        // Before the caches go: they are the only other record of the previous value.
        await draftStagingStore?.recordUIDValidity(
            uidValidity, replacing: didChange ? previous : nil, folderID: folderID, accountID: account.id
        )
        guard didChange else { return false }
        freshDeliveryRegistry.removeAll(in: folderID)
        // The caches also say which numbering the drafts from 0.3.0 used. The server can have renumbered Drafts too.
        if let drafts = try? await state.draftsFolder(), drafts.id != folderID,
           await state.uidValidity(folderID: drafts.id) == nil,
           let cached = await cachedHeaderMetadata(folderID: drafts.id)?.uidValidity {
            await draftStagingStore?.recordUIDValidity(
                cached, replacing: nil, folderID: drafts.id, accountID: account.id
            )
        }
        await clearLocalCaches()
        _ = await state.recordUIDValidity(uidValidity, folderID: folderID)
        // The folder's UIDs were reassigned, so any queued offline mutation
        // that targets a message there now points at a *different* message.
        // Evict those as recoverable conflicts instead of letting replay act
        // on the wrong message.
        await invalidatePendingMutations(targetingFolderID: folderID)
        // Rows on screen still carry the old UIDs, which can open another message.
        await state.emit(.folderRefreshed(folderID: folderID))
        return true
    }

    /// Removes queued mutations whose target messages live in `folderID` and
    /// surfaces them as `targetMissing` conflicts. Called when a UIDVALIDITY
    /// change invalidates that folder's UIDs (#13). `send` mutations have no
    /// folder-scoped target and are left untouched.
    ///
    /// Internal (not private) so it can be unit-tested directly.
    func invalidatePendingMutations(targetingFolderID folderID: Folder.ID) async {
        guard let queue = offlineMutationQueue,
              let pending = try? await queue.pending(),
              !pending.isEmpty
        else {
            return
        }

        var conflicts: [MutationConflict] = []
        for mutation in pending where !mutation.messageIDs.isEmpty {
            let targetsFolder = (try? Self.messageReferencesByFolder(from: mutation.messageIDs))?
                .contains { $0.folderID == folderID } ?? false
            guard targetsFolder else { continue }
            try? await queue.remove(id: mutation.id)
            conflicts.append(MutationConflict(
                mutation: mutation,
                reason: .targetMissing,
                message: String(
                    localized: "The folder was changed on the server, and Brev can't find the messages any more.",
                    bundle: .module
                )
            ))
        }

        guard !conflicts.isEmpty else { return }
        try? await offlineMutationConflictStore?.append(conflicts)
        await state.recordReplayConflictDescription(conflicts[0].message, count: conflicts.count)
    }

    private func reconcileFirstPageHeaderChanges(
        _ headers: [MessageHeader],
        folderID: Folder.ID,
        removesMissingHeaders: Bool
    ) async -> [MailEvent] {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            var events: [MailEvent] = []
            if let update = await cachedHeaderUpdateEvent(headers, folderID: folderID) { events.append(update) }
            guard removesMissingHeaders else { return events }
            do {
                try await indexed.prepare(folderID: folderID)
                let removed = try await indexed.index.selectIMAPHeaders(.excludingIDs(headers.map(\.id)),
                                                                        folderID: folderID, account: account)
                let ids = removed.map(\.id)
                if let groups = try? Self.messageReferencesByFolder(from: ids) {
                    for group in groups {
                        await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
                    }
                }
                await indexed.index.deleteMessages(ids, account: account)
                if !ids.isEmpty { events.append(.messagesRemoved(folderID: folderID, messageIDs: ids)) }
            } catch { return events }
            return events
        }
        guard let cachedSnapshot = await cachedHeaderSnapshot(folderID: folderID),
              let previousFirstPageHeaderIDs = cachedSnapshot.firstPageHeaderIDs
        else {
            return []
        }

        var events: [MailEvent] = []
        if let updateEvent = cachedHeaderUpdateEvent(
            headers,
            cachedSnapshot: cachedSnapshot,
            folderID: folderID
        ) {
            events.append(updateEvent)
        }

        guard removesMissingHeaders else { return events }
        let currentIDs = Set(headers.map(\.id))
        let removalCandidateIDs = removesMissingHeaders
            ? Set(cachedSnapshot.headers.map(\.id))
            : previousFirstPageHeaderIDs
        let removedIDSet = removalCandidateIDs.subtracting(currentIDs)
        guard !removedIDSet.isEmpty else { return events }
        let removedIDs = cachedSnapshot.headers
            .map(\.id)
            .filter { removedIDSet.contains($0) }
        if let groups = try? Self.messageReferencesByFolder(from: removedIDs) {
            for group in groups {
                await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
            }
        }
        await localSearchIndex?.deleteMessages(removedIDs, account: account)
        events.append(.messagesRemoved(
            folderID: folderID,
            messageIDs: removedIDs
        ))
        return events
    }

    private func cachedHeaderUpdateEvent(
        _ headers: [MessageHeader],
        folderID: Folder.ID
    ) async -> MailEvent? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            do {
                try await indexed.prepare(folderID: folderID)
                let previous = try await indexed.index.imapHeaders(ids: headers.map(\.id), folderID: folderID, account: account)
                return cachedHeaderUpdateEvent(headers, cachedSnapshot: IMAPMailboxHeaderCacheSnapshot(headers: previous),
                                               folderID: folderID)
            } catch { return nil }
        }
        guard let cachedSnapshot = await cachedHeaderSnapshot(folderID: folderID) else {
            return nil
        }
        return cachedHeaderUpdateEvent(
            headers,
            cachedSnapshot: cachedSnapshot,
            folderID: folderID
        )
    }

    private func reconcileCachedPageRemovals(
        _ headers: [MessageHeader],
        folderID: Folder.ID,
        pageToken: String?
    ) async -> MailEvent? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            guard let pageToken else { return nil }
            do {
                try await indexed.prepare(folderID: folderID)
                let previous = try await indexed.index.selectIMAPHeaders(.window(pageToken), folderID: folderID, account: account)
                let current = Set(headers.map(\.id))
                let ids = previous.map(\.id).filter { !current.contains($0) }
                guard !ids.isEmpty else { return nil }
                if let groups = try? Self.messageReferencesByFolder(from: ids) {
                    for group in groups {
                        await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
                        await removeCachedHeaders(folderID: group.folderID, uids: group.uids)
                    }
                }
                return .messagesRemoved(folderID: folderID, messageIDs: ids)
            } catch { return nil }
        }
        guard let pageToken,
              let cachedSnapshot = await cachedHeaderSnapshot(folderID: folderID),
              let previousPageHeaderIDs = cachedSnapshot.pageHeaderIDsByToken[pageToken]
        else {
            return nil
        }

        let currentIDs = Set(headers.map(\.id))
        let removedIDSet = previousPageHeaderIDs.subtracting(currentIDs)
        guard !removedIDSet.isEmpty else { return nil }
        let removedIDs = cachedSnapshot.headers
            .map(\.id)
            .filter { removedIDSet.contains($0) }
        if let groups = try? Self.messageReferencesByFolder(from: removedIDs) {
            for group in groups {
                await removeCachedMessageSources(folderID: group.folderID, uids: group.uids)
                await removeCachedHeaders(folderID: group.folderID, uids: group.uids)
            }
        }
        return .messagesRemoved(
            folderID: folderID,
            messageIDs: removedIDs
        )
    }

    private func cachedHeaderUpdateEvent(
        _ headers: [MessageHeader],
        cachedSnapshot: IMAPMailboxHeaderCacheSnapshot,
        folderID: Folder.ID
    ) -> MailEvent? {
        // Use the failable-merge initializer, not Dictionary(uniqueKeysWithValues:),
        // for the same reason as the sibling sites: a buggy/hostile server can emit
        // two FETCH lines for one UID, which produces two headers with the same id
        // in the cached snapshot. The trapping initializer would crash the refresh.
        let previousHeadersByID = Dictionary(
            cachedSnapshot.headers.map { ($0.id, $0) },
            uniquingKeysWith: { _, newer in newer }
        )
        let updatedIDs = headers.compactMap { header -> MessageHeader.ID? in
            guard let previous = previousHeadersByID[header.id],
                  previous != header
            else {
                return nil
            }
            return header.id
        }
        guard !updatedIDs.isEmpty else { return nil }
        return .messagesUpdated(
            folderID: folderID,
            messageIDs: updatedIDs
        )
    }

    private func emit(_ events: [MailEvent]) async {
        for event in events {
            await state.emit(event)
        }
    }

    private func cachedHeaders(folderID: Folder.ID) async -> [MessageHeader]? {
        await cachedHeaderSnapshot(folderID: folderID)?.headers
    }

    /// Message IDs whose date couldn't be repaired (no cached source, or a
    /// source with no parseable date). Memoized so the repair pass doesn't
    /// re-read and re-decode the same unrepairable messages from disk on every
    /// first-page cache hit. Invalidated for an ID when its source is (re)cached.
    private let unrepairableDateHeaderLock = NSLock()
    private var unrepairableDateHeaderIDs: Set<MessageHeader.ID> = []

    private func isKnownUnrepairableDate(_ messageID: MessageHeader.ID) -> Bool {
        unrepairableDateHeaderLock.withLock { unrepairableDateHeaderIDs.contains(messageID) }
    }

    private func markUnrepairableDate(_ messageID: MessageHeader.ID) {
        unrepairableDateHeaderLock.withLock { _ = unrepairableDateHeaderIDs.insert(messageID) }
    }

    private func clearUnrepairableDate(_ messageID: MessageHeader.ID) {
        unrepairableDateHeaderLock.withLock { _ = unrepairableDateHeaderIDs.remove(messageID) }
    }

    /// Returns the cached snapshot immediately, scheduling any needed date
    /// repair in the background. This keeps the cache-hit path fast — the
    /// caller gets headers on the first frame even if some have legacy
    /// `Date.distantPast` values that need repair from cached raw message
    /// sources. The background repair writes the fixed dates back to the
    /// cache and emits `.messagesUpdated` events so the UI refreshes.
    private func repairedCachedHeaderSnapshotIfNeeded(
        _ snapshot: IMAPMailboxHeaderCacheSnapshot,
        folderID: Folder.ID
    ) async -> IMAPMailboxHeaderCacheSnapshot {
        guard sourceCache != nil,
              snapshot.headers.contains(where: {
                  Self.needsDateRepair($0.date) && !isKnownUnrepairableDate($0.id)
              })
        else {
            return snapshot
        }

        // Return the original snapshot immediately so the caller can render
        // the first frame without waiting for disk reads. Schedule the actual
        // repair in the background — it will update the cache and emit events.
        scheduleBackgroundDateRepair(snapshot, folderID: folderID)
        return snapshot
    }

    /// Background date-repair task per folder. Keyed by folder so a new
    /// request cancels the prior in-flight repair (N rapid reloads → 1
    /// repair pass). Separate from `backgroundRefreshTasks` so a network
    /// refresh doesn't cancel an in-flight repair and vice versa.
    private let backgroundDateRepairLock = NSLock()
    private var backgroundDateRepairTasks: [Folder.ID: Task<Void, Never>] = [:]

    private func scheduleBackgroundDateRepair(
        _ snapshot: IMAPMailboxHeaderCacheSnapshot,
        folderID: Folder.ID
    ) {
        let task = Task { [weak self] in
            guard let self else { return }
            await performDateRepair(snapshot, folderID: folderID)
        }
        let previous: Task<Void, Never>? = backgroundDateRepairLock.withLock {
            let existing = backgroundDateRepairTasks[folderID]
            backgroundDateRepairTasks[folderID] = task
            return existing
        }
        previous?.cancel()
    }

    private func cancelBackgroundDateRepairTasks() {
        let tasks = backgroundDateRepairLock.withLock {
            let snapshot = Array(backgroundDateRepairTasks.values)
            backgroundDateRepairTasks.removeAll()
            return snapshot
        }
        for task in tasks {
            task.cancel()
        }
    }

    private func performDateRepair(
        _ snapshot: IMAPMailboxHeaderCacheSnapshot,
        folderID: Folder.ID
    ) async {
        // Collect date patches only — never rewrite the folder from the
        // schedule-time snapshot. A concurrent first-page refresh or flag
        // update may have advanced the live cache while we were reading
        // raw sources.
        var repairedDates: [MessageHeader.ID: Date] = [:]
        repairedDates.reserveCapacity(snapshot.headers.count)

        for header in snapshot.headers {
            guard !Task.isCancelled else { return }
            guard Self.needsDateRepair(header.date),
                  !isKnownUnrepairableDate(header.id)
            else {
                continue
            }
            guard let source = await cachedMessageSource(messageID: header.id),
                  let repairedDate = IMAPDateParser.dateHeader(from: source.rawMessage)
            else {
                // Source missing or has no parseable date — remember it so we
                // don't re-read it next time. Cleared if the source is recached.
                markUnrepairableDate(header.id)
                continue
            }

            repairedDates[header.id] = repairedDate
        }

        guard !Task.isCancelled, !repairedDates.isEmpty else { return }

        if let applied = await mutateIndexedHeaders(folderID: folderID, ids: Array(repairedDates.keys), transform: { header in
            guard let date = repairedDates[header.id], Self.needsDateRepair(header.date) else { return header }
            return Self.updatedHeader(header, date: date)
        }) {
            if !applied.isEmpty { await emit([.messagesUpdated(folderID: folderID, messageIDs: applied)]) }
            return
        }

        guard var current = await cachedHeaderSnapshot(folderID: folderID) else { return }
        var appliedIDs: [MessageHeader.ID] = []
        appliedIDs.reserveCapacity(repairedDates.count)
        current.headers = current.headers.map { header in
            guard let repairedDate = repairedDates[header.id],
                  Self.needsDateRepair(header.date)
            else {
                return header
            }
            appliedIDs.append(header.id)
            return Self.updatedHeader(header, date: repairedDate)
        }

        guard !Task.isCancelled, !appliedIDs.isEmpty else { return }

        current.headers = Self.sortedHeaders(current.headers)
        await setCachedHeaderSnapshot(
            current,
            folderID: folderID
        )
        let appliedHeaders = current.headers.filter { appliedIDs.contains($0.id) }
        await localSearchIndex?.storeHeaders(appliedHeaders, account: account)
        guard !Task.isCancelled else { return }
        // Emit update events so the UI refreshes with the corrected dates.
        await emit([.messagesUpdated(folderID: folderID, messageIDs: appliedIDs)])
    }

    private static func needsDateRepair(_ date: Date) -> Bool {
        date == Date.distantPast
    }

    private func cachedHeaderSnapshot(folderID: Folder.ID) async -> IMAPMailboxHeaderCacheSnapshot? {
        await headerCache?.snapshot(accountID: account.id, folderID: folderID)
    }

    private func setCachedHeaderSnapshot(
        _ snapshot: IMAPMailboxHeaderCacheSnapshot,
        folderID: Folder.ID
    ) async {
        await headerCache?.setSnapshot(snapshot, accountID: account.id, folderID: folderID)
        fallbackHeaderSearchFTS?.syncFolder(folderID, headers: snapshot.headers)
    }

    private func cachedHeaderMetadata(folderID: Folder.ID) async -> IMAPHeaderMetadata? {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            return try? await indexed.metadata(folderID: folderID)
        }
        guard let snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return nil }
        return IMAPHeaderMetadata(uidValidity: snapshot.uidValidity, highestModSeq: snapshot.highestModSeq,
                                  nextPageToken: snapshot.nextPageToken)
    }

    /// Nil means no index adapter; an empty result means no changed rows or an unavailable store.
    private func mutateIndexedHeaders(folderID: Folder.ID, ids: [MessageHeader.ID],
                                      transform: (MessageHeader) -> MessageHeader) async -> [MessageHeader.ID]? {
        guard let indexed = headerCache as? IndexedIMAPMailboxHeaderCache else { return nil }
        do {
            try await indexed.prepare(folderID: folderID)
            let current = try await indexed.index.imapHeaders(ids: ids, folderID: folderID, account: account)
            let changed = current.compactMap { old -> MessageHeader? in
                let new = transform(old)
                return old == new ? nil : new
            }
            await indexed.index.storeHeaders(changed, account: account)
            return changed.map(\.id)
        } catch { return [] }
    }

    private func updateCachedHeaders(
        folderID: Folder.ID,
        uids: [Int],
        flag: IMAPSystemFlag,
        isEnabled: Bool
    ) async {
        let indexedIDs = Self.messageIDs(folderID: folderID, uids: uids)
        if await mutateIndexedHeaders(folderID: folderID, ids: indexedIDs, transform: { header in
            switch flag {
            case .seen: return Self.updatedHeader(header, isRead: isEnabled)
            case .flagged: return Self.updatedHeader(header, isFlagged: isEnabled)
            default: return header
            }
        }) != nil { return }
        guard var snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return }
        let targetIDs = Set(Self.messageIDs(folderID: folderID, uids: uids))
        snapshot.headers = snapshot.headers.map { header in
            guard targetIDs.contains(header.id) else { return header }
            switch flag {
            case .seen:
                return Self.updatedHeader(header, isRead: isEnabled)
            case .flagged:
                return Self.updatedHeader(header, isFlagged: isEnabled)
            default:
                return header
            }
        }
        await setCachedHeaderSnapshot(snapshot, folderID: folderID)
        await localSearchIndex?.storeHeaders(
            snapshot.headers.filter { targetIDs.contains($0.id) },
            account: account
        )
    }

    private func prepareIndexedHeaderCaches(folderIDs: [Folder.ID]) async throws {
        guard let indexed = headerCache as? IndexedIMAPMailboxHeaderCache else { return }
        for folderID in Set(folderIDs).sorted() {
            try Task.checkCancellation()
            do {
                try await indexed.prepare(folderID: folderID)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw MailBackendError.backendSpecific(message: Self.userFacingDescription(for: error))
            }
        }
    }

    private func removeCachedHeaders(folderID: Folder.ID, uids: [Int]) async {
        let targetIDs = Set(Self.messageIDs(folderID: folderID, uids: uids))
        await localSearchIndex?.deleteMessages(Array(targetIDs), account: account)
        if headerCache is IndexedIMAPMailboxHeaderCache { return }
        guard var snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return }
        snapshot.headers.removeAll { targetIDs.contains($0.id) }
        if var firstPageHeaderIDs = snapshot.firstPageHeaderIDs {
            firstPageHeaderIDs.subtract(targetIDs)
            snapshot.firstPageHeaderIDs = firstPageHeaderIDs
        }
        snapshot.pageHeaderIDsByToken = snapshot.pageHeaderIDsByToken.mapValues { ids in
            ids.subtracting(targetIDs)
        }
        await setCachedHeaderSnapshot(snapshot, folderID: folderID)
    }

    private func applyCONDSTOREFlagChanges(
        _ changes: [(uid: Int, flags: [String])],
        folderID: Folder.ID,
        newHighestModSeq: UInt64?
    ) async {
        // An unsolicited FETCH may repeat a UID. Its last flag set wins.
        let byUID = Dictionary(changes.map { ($0.uid, $0.flags) }, uniquingKeysWith: { _, newer in newer })
        func applyingFlags(to header: MessageHeader) -> MessageHeader {
            guard let ref = try? Self.messageReference(from: header.id), let flags = byUID[ref.uid] else { return header }
            let lower = flags.map { $0.lowercased() }
            return Self.updatedHeader(Self.updatedHeader(header, isRead: lower.contains("\\seen")),
                                      isFlagged: lower.contains("\\flagged"))
        }

        let changedIDs: [MessageHeader.ID]
        if let indexedIDs = await mutateIndexedHeaders(
            folderID: folderID,
            ids: Self.messageIDs(folderID: folderID, uids: Array(byUID.keys)),
            transform: applyingFlags
        ) {
            changedIDs = indexedIDs
            if let newHighestModSeq { await updateCachedHighestModSeq(newHighestModSeq, folderID: folderID) }
        } else {
            guard var snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return }
            var changedHeaders: [MessageHeader] = []
            snapshot.headers = snapshot.headers.map { header in
                let updated = applyingFlags(to: header)
                if updated != header { changedHeaders.append(updated) }
                return updated
            }
            if let newHighestModSeq { snapshot.highestModSeq = newHighestModSeq }
            await setCachedHeaderSnapshot(snapshot, folderID: folderID)
            await localSearchIndex?.storeHeaders(changedHeaders, account: account)
            changedIDs = changedHeaders.map(\.id)
        }
        if !changedIDs.isEmpty { await state.emit(.messagesUpdated(folderID: folderID, messageIDs: changedIDs)) }
    }

    private func updateCachedHighestModSeq(_ newModSeq: UInt64, folderID: Folder.ID) async {
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            try? await indexed.index.updateIMAPModSeq(newModSeq, folderID: folderID, account: account)
            return
        }
        guard var snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return }
        snapshot.highestModSeq = newModSeq
        await setCachedHeaderSnapshot(snapshot, folderID: folderID)
    }

    private func cachedSearchResults(
        for query: SearchQuery,
        folders: [Folder],
        limit: Int = Int.max
    ) async -> [MessageHeader] {
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Search Cache Read")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        let searchedFolderCount = query.folderID == nil ? folders.count : 1
        let snapshot = MailPerformanceDiagnostics.searchSnapshot(
            for: query,
            searchedFolderCount: searchedFolderCount
        )
        func logResult(_ headers: [MessageHeader]) {
            MailPerformanceDiagnostics.logSearchCacheRead(
                snapshot: snapshot,
                resultCount: headers.count,
                durationMilliseconds: MailPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        }

        let folderIDs: [Folder.ID]
        if let folderID = query.folderID {
            folderIDs = [folderID]
        } else if let scopedIDs = query.folderIDs {
            folderIDs = folders.isEmpty ? Array(scopedIDs) : folders.map(\.id).filter { scopedIDs.contains($0) }
        } else {
            folderIDs = folders.map(\.id)
        }
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache {
            for folderID in folderIDs {
                if Task.isCancelled { return [] }
                // Best-effort per folder: one failed import must not hide other indexed mail.
                try? await indexed.prepare(folderID: folderID)
            }
        }

        var headers: [MessageHeader] = []
        for localIndexQuery in Self.localIndexQueries(for: query, folders: folders) {
            if let indexedResults = await localSearchIndex?.search(
                localIndexQuery,
                account: account,
                limit: limit
            ), !indexedResults.isEmpty {
                headers.append(contentsOf: Self.scopedIndexedSearchResults(
                    indexedResults,
                    query: localIndexQuery,
                    folders: folders
                ))
            }
        }

        guard headerCache != nil, !(headerCache is IndexedIMAPMailboxHeaderCache) else {
            let results = Array(Self.sortedHeaders(headers).prefix(limit))
            logResult(results)
            return results
        }
        let prepared = query.prepared()
        for folderID in folderIDs {
            if let cached = await cachedHeaders(folderID: folderID) {
                if let fts = fallbackHeaderSearchFTS, !fts.hasIndexedFolder(folderID) {
                    fts.syncFolder(folderID, headers: cached)
                }
                if let candidateIDs = fallbackHeaderSearchFTS?.candidateIDs(for: prepared, inFolder: folderID) {
                    if !candidateIDs.isEmpty {
                        headers.append(contentsOf: cached.filter { candidateIDs.contains($0.id) && prepared.matches($0) })
                    }
                } else {
                    headers.append(contentsOf: cached.filter { prepared.matches($0) })
                }
            }
        }
        let results = Array(Self.sortedHeaders(Self.deduplicatedByID(headers)).prefix(limit))
        logResult(results)
        return results
    }

    private static func localIndexQueries(
        for query: SearchQuery,
        folders: [Folder]
    ) -> [SearchQuery] {
        guard query.folderID == nil, !folders.isEmpty else {
            return [query]
        }
        // One folder-scoped query instead of one query per folder — the index
        // serializes internally, so fanning out only multiplied await hops and
        // candidate scans.
        var scoped = query
        let availableIDs = Set(folders.map(\.id))
        scoped.folderIDs = query.folderIDs.map { $0.intersection(availableIDs) } ?? availableIDs
        return [scoped]
    }

    private static func scopedIndexedSearchResults(
        _ headers: [MessageHeader],
        query: SearchQuery,
        folders: [Folder]
    ) -> [MessageHeader] {
        guard query.folderID == nil, !folders.isEmpty else { return headers }
        let currentFolderIDs = Set(folders.map(\.id))
        return headers.filter { currentFolderIDs.contains($0.folderID) }
    }

    private func loadMessageSource(messageID: MessageHeader.ID,
                                   requiresOriginalBytes: Bool = false) async throws -> IMAPMessageSource {
        let reference = try Self.messageReference(from: messageID)
        return try await loadMessageSource(
            messageID: messageID,
            folderID: reference.folderID,
            uid: reference.uid,
            requiresOriginalBytes: requiresOriginalBytes
        )
    }

    private func loadMessageSource(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        uid: Int,
        requiresOriginalBytes: Bool = false
    ) async throws -> IMAPMessageSource {
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Message Source")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        func durationMilliseconds() -> Int {
            MailPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
        }

        if let cached = await cachedMessageSource(messageID: messageID, requiresOriginalBytes: requiresOriginalBytes),
           !requiresOriginalBytes || cached.rawMessageData != nil {
            MailPerformanceDiagnostics.logBodySourceFinished(
                path: .cacheHit,
                durationMilliseconds: durationMilliseconds()
            )
            return cached
        }

        guard fetchMessageSourceOperation != nil else {
            let error = MailBackendError.notSupported(capabilities)
            MailPerformanceDiagnostics.logBodySourceFailed(
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }

        do {
            try await state.requireConnected()
            let source = try await fetchMessageSourceWithAuthenticatedOAuthRetry(
                folderID: folderID,
                uid: uid
            )
            await cacheMessageSource(source, messageID: messageID)
            MailPerformanceDiagnostics.logBodySourceFinished(
                path: .server,
                durationMilliseconds: durationMilliseconds()
            )
            return source
        } catch {
            if Self.shouldUseCacheFallback(for: error),
               let cached = await cachedMessageSource(messageID: messageID, requiresOriginalBytes: requiresOriginalBytes),
               !requiresOriginalBytes || cached.rawMessageData != nil {
                MailPerformanceDiagnostics.logBodySourceFinished(
                    path: .cacheFallback,
                    durationMilliseconds: durationMilliseconds()
                )
                return cached
            }
            MailPerformanceDiagnostics.logBodySourceFailed(
                error: error,
                durationMilliseconds: durationMilliseconds()
            )
            throw error
        }
    }

    private func cacheMessageSource(
        _ source: IMAPMessageSource,
        messageID: MessageHeader.ID
    ) async {
        if let index = localSearchIndex as? any IMAPHeaderPageIndex {
            do {
                let recovery = try await usesRecoveryIndex(messageID: messageID)
                try await index.storeConfirmedIMAPSource(source, messageID: messageID, account: account)
                if !recovery { await sourceCache?.setSource(source, accountID: account.id, messageID: messageID) }
            } catch { return }
        } else if let data = source.rawMessageData {
            await sourceCache?.setSource(source, accountID: account.id, messageID: messageID)
            await localSearchIndex?.storeOriginalRawMessage(data, for: messageID, account: account)
        } else {
            await sourceCache?.setSource(source, accountID: account.id, messageID: messageID)
            await localSearchIndex?.storeRawMessage(Data(source.rawMessage.utf8), for: messageID, account: account)
        }
        // A freshly cached source may now carry a parseable date, so allow the
        // repair pass to re-attempt this message.
        clearUnrepairableDate(messageID)
        // Index its attachments only if the account opted in (ADR-0078 §2).
        if let reference = try? Self.messageReference(from: messageID) {
            await attachmentIndexer?.noteSourceCached(
                messageID: messageID,
                folderID: reference.folderID
            )
        }
    }

    private func cachedMessageSource(messageID: MessageHeader.ID,
                                     requiresOriginalBytes: Bool = false) async -> IMAPMessageSource? {
        let interval = MailPerformanceDiagnostics.beginInterval("IMAP Body Cache Read")
        defer { MailPerformanceDiagnostics.endInterval(interval) }
        let recovery: Bool
        do { recovery = try await usesRecoveryIndex(messageID: messageID) } catch { return nil }
        let source: IMAPMessageSource?
        if !recovery, let cached = await sourceCache?.source(accountID: account.id, messageID: messageID),
           !requiresOriginalBytes || cached.rawMessageData != nil {
            source = cached
        } else if let original = await localSearchIndex?.cachedOriginalRawMessage(for: messageID, account: account),
                  let reference = try? Self.messageReference(from: messageID) {
            source = IMAPMessageSource(uid: reference.uid, rawMessageData: original)
        } else if !requiresOriginalBytes, let rawData = await localSearchIndex?.cachedRawMessage(
            for: messageID,
            account: account
        ), let reference = try? Self.messageReference(from: messageID) {
            source = IMAPMessageSource(
                uid: reference.uid,
                rawMessage: IMAPMessageBodyParser().rawMessageString(from: rawData)
            )
        } else {
            source = nil
        }
        MailPerformanceDiagnostics.logBodyCacheRead(
            hit: source != nil,
            durationMilliseconds: MailPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
        )
        return source
    }

    private func usesRecoveryIndex(messageID: MessageHeader.ID) async throws -> Bool {
        guard let index = localSearchIndex as? any IMAPHeaderPageIndex else { return false }
        let reference = try Self.messageReference(from: messageID)
        if let indexed = headerCache as? IndexedIMAPMailboxHeaderCache { try await indexed.prepare(folderID: reference.folderID) }
        return try await index.hasIMAPRecoveryRecord(messageID: messageID, account: account)
    }

    private func cachedParsedBody(messageID: MessageHeader.ID) async -> MessageBody? {
        do {
            guard try await !usesRecoveryIndex(messageID: messageID) else { return nil }
            return await bodyCache?.body(accountID: account.id, messageID: messageID)
        } catch { return nil }
    }

    private func removeCachedMessageSources(folderID: Folder.ID, uids: [Int]) async {
        let messageIDs = Self.messageIDs(folderID: folderID, uids: uids)
        await localSearchIndex?.deleteRawMessages(messageIDs, account: account)
        await bodyCache?.removeBodies(messageIDs: messageIDs, accountID: account.id)
        guard let sourceCache else { return }
        for uid in uids {
            await sourceCache.removeSource(
                accountID: account.id,
                messageID: "\(folderID):\(uid)"
            )
        }
    }

    private func clearLocalCaches() async {
        await attachmentIndexer?.stop()
        threadResolutionLock.withLock { threadResolvers.removeAll() }
        await folderCache?.clear(accountID: account.id)
        await headerCache?.clear(accountID: account.id)
        fallbackHeaderSearchFTS?.clearAll()
        await sourceCache?.clear(accountID: account.id)
        await bodyCache?.clear(accountID: account.id)
        if let index = localSearchIndex as? any IMAPHeaderPageIndex {
            await index.clearIMAPCache(account: account)
        } else {
            await localSearchIndex?.clearAccount(account)
        }
        await state.recordCacheReset()
    }

    private func pendingMutationCount() async -> (count: Int, errorDescription: String?) {
        guard let offlineMutationQueue else { return (0, nil) }
        do {
            let pending = try await offlineMutationQueue.pending()
            return (pending.count, nil)
        } catch {
            return (
                0,
                String(
                    localized: "Brev couldn't read the changes that are waiting. \(Self.userFacingDescription(for: error))",
                    bundle: .module
                )
            )
        }
    }

    private func mutationConflictStatus() async -> (count: Int, errorDescription: String?) {
        guard let offlineMutationConflictStore else { return (0, nil) }
        do {
            let conflicts = try await offlineMutationConflictStore.conflicts()
            guard !conflicts.isEmpty else { return (0, nil) }
            return (conflicts.count, Self.mutationConflictDescription(for: conflicts))
        } catch {
            return (
                0,
                String(
                    localized: "Brev couldn't read the changes that failed. \(Self.userFacingDescription(for: error))",
                    bundle: .module
                )
            )
        }
    }

    private func validateMutationSource(_ sourceID: MailSourceID?) throws {
        guard let sourceID else { return }
        try validateSourceID(sourceID)
    }

    /// Queues what is left of `mutation`. Messages the server has already changed are not repeated.
    private func enqueueOfflineMutation(
        _ mutation: PendingMutation,
        for error: any Error
    ) async throws -> Bool {
        guard let offlineMutationQueue,
              Self.shouldQueueOfflineMutation(for: PartialMutationError.reason(for: error))
        else {
            return false
        }
        var mutation = mutation
        if let partial = error as? PartialMutationError {
            let completed = Set(partial.completedMessageIDs)
            mutation.messageIDs.removeAll { completed.contains($0) }
        }
        try await offlineMutationQueue.enqueue(mutation)
        return true
    }

    static func shouldQueueOfflineMutation(for error: any Error) -> Bool {
        // Outbound security failures are permanent, not transient: a draft that
        // requests signing/encryption must fail closed and surface immediately,
        // never sit in the retry queue (ADR-0021 #4). The offline queue exists
        // for network/connectivity errors only.
        if error is OutboundCryptoEngineUnavailableError
            || error is OutboundMessageSecurityError
            || error is DraftValidationError
            || error is IMAPCopyOutcomeUnknownError {
            return false
        }
        if let refreshError = error as? OAuthRefreshError {
            return !refreshError.isPermanent
        }
        if let mailError = error as? MailBackendError {
            switch mailError {
            case .notConnected, .rateLimited, .network, .credentialStoreUnavailable:
                return true
            case .authenticationRequired, .notSupported, .notFound, .permissionDenied, .quotaExceeded:
                return false
            case .backendSpecific:
                return false
            }
        }
        if let smtpError = error as? SMTPClientError {
            switch smtpError {
            case .transport, .connectionRejected:
                return true
            case .invalidServerKind, .unsupportedTLSMode, .unsupportedAuthentication,
                 .authenticationUnavailable, .authenticationFailed, .commandFailed,
                 .malformedResponse, .deliveryOutcomeUnknown:
                return false
            }
        }
        return shouldUseCacheFallback(for: error)
    }

    private static func isAuthenticationFailure(_ error: any Error) -> Bool {
        if let imapError = error as? IMAPClientError,
           case .authenticationFailed = imapError {
            return true
        }
        if let smtpError = error as? SMTPClientError,
           case .authenticationFailed = smtpError {
            return true
        }
        if case MailBackendError.authenticationRequired = error {
            return true
        }
        return (error as? OAuthRefreshError)?.isPermanent == true
    }

    /// Runs one authenticated IMAP command and retries it exactly once when
    /// an expired XOAUTH2 credential is rejected. Concurrent commands share a
    /// single refresh exchange and then each retry with the persisted token.
    private func withAuthenticatedOAuthRetry<Result: Sendable>(
        _ operation: @escaping @Sendable (MailAccountCredential) async throws -> Result
    ) async throws -> Result {
        let attemptedCredential = try await resolveCredential()
        do {
            return try await operation(attemptedCredential)
        } catch {
            guard attemptedCredential.authentication == .xoauth2,
                  Self.isAuthenticationFailure(error),
                  let refreshOAuthCredentialOperation
            else {
                throw error
            }

            let retryCredential = try await oauthCredentialRefreshCoordinator.run {
                let latestCredential = try await self.resolveCredential()
                guard latestCredential == attemptedCredential else {
                    return latestCredential
                }
                let refreshedCredential = try await refreshOAuthCredentialOperation(
                    self.account.id,
                    self.configuration,
                    latestCredential
                )
                self.replaceCredentialForReconnect(refreshedCredential)
                return refreshedCredential
            }
            return try await operation(retryCredential)
        }
    }

    private func listMessagesWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        pageToken: String?,
        limit: Int
    ) async throws -> IMAPMessageListingPage {
        guard let operation = listMessagesOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, pageToken, limit)
        }
    }

    private func searchMessagesWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        query: SearchQuery,
        limit: Int
    ) async throws -> [IMAPMessageListing] {
        guard let operation = searchMessagesOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, query, limit)
        }
    }

    private func searchMessagePageWithAuthenticatedOAuthRetry(
        _ operation: @escaping MessageSearchPageOperation,
        folderID: Folder.ID,
        query: SearchQuery,
        pageToken: String?,
        limit: Int
    ) async throws -> IMAPMessageListingPage {
        try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, query, pageToken, limit)
        }
    }

    private func fetchMessageBodyWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        uid: Int
    ) async throws -> MessageBody {
        guard let operation = fetchMessageBodyOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, uid)
        }
    }

    private func fetchMessageSourceWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        uid: Int
    ) async throws -> IMAPMessageSource {
        guard let operation = fetchMessageSourceOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, uid)
        }
    }

    private func fetchMessagePartWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        uid: Int,
        section: String,
        transferEncoding: String
    ) async throws -> Data {
        guard let operation = fetchMessagePartOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(
                self.configuration,
                credential,
                folderID,
                uid,
                section,
                transferEncoding
            )
        }
    }

    private func condstoreSyncWithAuthenticatedOAuthRetry(
        folderID: Folder.ID,
        sinceModSeq: UInt64?
    ) async throws -> (
        highestModSeq: UInt64?,
        uidValidity: Int?,
        changes: [(uid: Int, flags: [String])]
    ) {
        guard let operation = condstoreSyncOperation else {
            throw MailBackendError.notSupported(capabilities)
        }
        return try await withAuthenticatedOAuthRetry { credential in
            try await operation(self.configuration, credential, folderID, sinceModSeq)
        }
    }

    static func shouldUseCacheFallback(for error: any Error) -> Bool {
        if error is CancellationError {
            return false
        }
        if case MailBackendError.authenticationRequired = error {
            return false
        }
        if let refreshError = error as? OAuthRefreshError {
            return !refreshError.isPermanent
        }
        if case MailBackendError.backendSpecific = error {
            return false
        }
        if let imapError = error as? IMAPClientError {
            switch imapError {
            case .authenticationFailed, .invalidServerKind:
                return false
            case .connectionLimitExceeded,
                 .unsupportedTLSMode,
                 .unsupportedSearchCriterion,
                 .connectionRejected,
                 .commandNotSupported,
                 .commandFailed,
                 .malformedResponse,
                 .transport,
                 .serverBye,
                 .idleNotSupported:
                return true
            }
        }
        if let smtpError = error as? SMTPClientError {
            switch smtpError {
            case .authenticationFailed, .authenticationUnavailable,
                 .invalidServerKind, .unsupportedAuthentication,
                 .deliveryOutcomeUnknown:
                return false
            case .unsupportedTLSMode, .connectionRejected, .commandFailed,
                 .malformedResponse, .transport:
                return true
            }
        }
        return true
    }

    /// Drops cancellation noise so superseded refreshes don't mark sync degraded.
    private static func sanitizedSyncErrorDescription(_ description: String?) -> String? {
        guard let description else { return nil }
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let compact = trimmed.lowercased()
        if compact.contains("cancellationerror") || compact == "sync was cancelled." {
            return nil
        }
        return trimmed
    }

    private static func userFacingDescription(for error: any Error) -> String {
        if error is CancellationError {
            return "Sync was cancelled."
        }
        if let backendError = error as? MailBackendError {
            if case .network(let underlying) = backendError {
                return underlying
            }
            return backendError.localizedDescription
        }
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription,
           !description.isEmpty {
            return description
        }
        let description = error.localizedDescription
        return description.isEmpty ? String(localized: "Something went wrong.", bundle: .module) : description
    }

    private static func mutationConflictDescription(
        for conflicts: [MutationConflict]
    ) -> String {
        let newestMessage = conflicts.max { $0.detectedAt < $1.detectedAt }?.message ?? ""
        return String(localized: "\(conflicts.count) changes weren't made. \(newestMessage)", bundle: .module)
    }

    private static func idleUnsupportedKey(accountID: String) -> String {
        "brev.imap.idle-unsupported.\(accountID)"
    }

    /// Watches one mailbox at a time to stay within provider connection budgets.
    /// Preference order: currently viewed folder, otherwise INBOX. Switching
    /// folders cancels the previous watcher before starting the next one so
    /// IDLE never holds two simultaneous IMAP sessions for one account.
    private func watchInboxAndActiveFolderForIdleEvents(
        using idleEventsOperation: @escaping IdleEventOperation
    ) async {
        await refreshActiveFolderForIdleEvents(using: idleEventsOperation)
    }

    private func refreshActiveFolderForIdleEvents(
        using idleEventsOperation: @escaping IdleEventOperation
    ) async {
        var currentFolderID: Folder.ID?
        var worker: Task<Void, Never>?
        let inboxFolder = try? await state.inboxFolder()

        func watch(_ folder: Folder) {
            worker?.cancel()
            currentFolderID = folder.id
            worker = Task {
                await refreshFolderForIdleEvents(folder, using: idleEventsOperation)
            }
        }

        if let folder = try? await state.idleFolder() {
            watch(folder)
        } else if let inboxFolder {
            watch(inboxFolder)
        }

        for await folderID in state.idleFolderStream() {
            guard !Task.isCancelled else { break }
            guard folderID != currentFolderID else { continue }
            if let folder = await state.folder(id: folderID) {
                watch(folder)
                continue
            }
            if let inboxFolder, currentFolderID != inboxFolder.id {
                watch(inboxFolder)
            }
        }

        worker?.cancel()
    }

    private func refreshFolderForIdleEvents(
        _ folder: Folder,
        using idleEventsOperation: @escaping IdleEventOperation
    ) async {
        var retryDelayNanoseconds = Self.initialIDLEResubscribeDelayNanoseconds
        // Persist across restarts so servers that don't support IDLE skip
        // the initial retry delay on every app launch.
        var usePolling = UserDefaults.standard.bool(
            forKey: Self.idleUnsupportedKey(accountID: account.id)
        )
        // A rejected XOAUTH2 token may require one refresh before the IDLE
        // lease is recreated. Keep this guard set until a healthy stream has
        // delivered an event so a failing refresh cannot turn into a tight
        // reconnect loop.
        var didRefreshOAuthCredentialSinceHealthyStream = false

        idleLoop: while !Task.isCancelled {
            if usePolling {
                try? await Task.sleep(nanoseconds: Self.idlePollIntervalNanoseconds)
                guard !Task.isCancelled else { return }
                _ = try? await refreshConnectedFolderFirstPage(folder)
                continue
            }

            var receivedEvent = false
            var streamFailed = false
            var attemptedCredential: MailAccountCredential?
            do {
                let resolvedCredential = try await resolveCredential()
                attemptedCredential = resolvedCredential
                let stream = await idleEventsOperation(configuration, resolvedCredential, folder.id)
                for try await event in stream {
                    guard !Task.isCancelled else { return }
                    if case .selected(let uidValidity) = event {
                        // Every IDLE session starts with a SELECT. Its
                        // UIDVALIDITY catches a mailbox renumbered while the
                        // app was closed. It is not a mailbox change, so it
                        // neither resets backoff nor the OAuth refresh guard.
                        if await reconcileUIDValidity(uidValidity, folderID: folder.id) {
                            try await refreshConnectedFolderFirstPage(folder)
                        }
                        continue
                    }
                    receivedEvent = true
                    // The refreshed credential has proven usable. Permit a
                    // later expiry to perform one more bounded refresh.
                    didRefreshOAuthCredentialSinceHealthyStream = false
                    switch event {
                    case .exists, .recent:
                        try await refreshConnectedFolderFirstPage(folder)
                    case .expunged, .flagsChanged:
                        try await refreshConnectedFolderFirstPage(folder)
                    case .selected:
                        break // Handled above.
                    }
                }
            } catch let imapError as IMAPClientError {
                guard !Task.isCancelled else { return }
                if case .authenticationFailed = imapError,
                   let failedCredential = attemptedCredential,
                   failedCredential.authentication == .xoauth2,
                   !didRefreshOAuthCredentialSinceHealthyStream,
                   let refreshOAuthCredentialOperation {
                    didRefreshOAuthCredentialSinceHealthyStream = true
                    do {
                        let refreshedCredential = try await oauthCredentialRefreshCoordinator.run {
                            let latestCredential = try await self.resolveCredential()
                            guard latestCredential == failedCredential else {
                                return latestCredential
                            }
                            let refreshedCredential = try await refreshOAuthCredentialOperation(
                                self.account.id,
                                self.configuration,
                                latestCredential
                            )
                            self.replaceCredentialForReconnect(refreshedCredential)
                            return refreshedCredential
                        }
                        self.replaceCredentialForReconnect(refreshedCredential)
                        // Restart IDLE immediately with the persisted token.
                        // The next authentication failure follows the normal
                        // bounded backoff path because the guard above stays
                        // set until a healthy stream emits an event.
                        retryDelayNanoseconds = Self.initialIDLEResubscribeDelayNanoseconds
                        continue idleLoop
                    } catch {
                        streamFailed = true
                        await state.recordBackgroundSyncFailure(
                            Self.userFacingDescription(for: error),
                            requiresReauthentication: Self.isAuthenticationFailure(error)
                        )
                    }
                }
                if case .idleNotSupported = imapError {
                    // Server rejected IDLE — persist so the next launch skips
                    // the retry delay and falls back to polling immediately.
                    UserDefaults.standard.set(
                        true,
                        forKey: Self.idleUnsupportedKey(accountID: account.id)
                    )
                    usePolling = true
                    continue
                }
                streamFailed = true
                await state.recordBackgroundSyncFailure(
                    Self.userFacingDescription(for: imapError),
                    requiresReauthentication: Self.isAuthenticationFailure(imapError)
                )
            } catch {
                guard !Task.isCancelled else { return }
                streamFailed = true
                await state.recordBackgroundSyncFailure(
                    Self.userFacingDescription(for: error),
                    requiresReauthentication: Self.isAuthenticationFailure(error)
                )
            }
            if !receivedEvent, !streamFailed, !Task.isCancelled {
                await state.recordBackgroundSyncFailure(
                    "IMAP IDLE stream ended before receiving mailbox changes."
                )
            }
            let currentDelayNanoseconds = receivedEvent
                ? Self.initialIDLEResubscribeDelayNanoseconds
                : retryDelayNanoseconds
            retryDelayNanoseconds = receivedEvent
                ? Self.initialIDLEResubscribeDelayNanoseconds
                : Self.nextIDLERetryDelay(after: retryDelayNanoseconds)
            try? await Task.sleep(nanoseconds: currentDelayNanoseconds)
        }
    }

    private static func nextIDLERetryDelay(after delayNanoseconds: UInt64) -> UInt64 {
        if delayNanoseconds >= maximumIDLEResubscribeDelayNanoseconds / 2 {
            return maximumIDLEResubscribeDelayNanoseconds
        }
        return min(
            delayNanoseconds * 2,
            maximumIDLEResubscribeDelayNanoseconds
        )
    }

    private func searchHeaders(
        from listings: [IMAPMessageListing],
        folderID: Folder.ID,
        attachmentFilter: Bool?
    ) async throws -> [MessageHeader] {
        guard let attachmentFilter else {
            return listings.map { Self.header(from: $0, folderID: folderID) }
        }

        var headers: [MessageHeader] = []
        for listing in listings {
            try Task.checkCancellation()
            let messageID = "\(folderID):\(listing.uid)"
            let source = try await loadMessageSource(
                messageID: messageID,
                folderID: folderID,
                uid: listing.uid
            )
            let hasAttachments = !IMAPMessageBodyParser().parse(
                messageID: messageID,
                rawMessage: source.rawMessage
            ).attachments.isEmpty
            if hasAttachments == attachmentFilter {
                headers.append(Self.header(
                    from: listing,
                    folderID: folderID,
                    hasAttachments: hasAttachments
                ))
            }
        }
        return headers
    }

    private func searchPagedHeaders(
        folderID: Folder.ID,
        query: SearchQuery,
        operation: @escaping MessageSearchPageOperation,
        onUpdate: MailSearchProgressHandler?
    ) async throws -> [MessageHeader] {
        let attachmentFilter = query.hasAttachments
        var pageToken: String?
        var visitedPageTokens = Set<String?>()
        var headers: [MessageHeader] = []
        while true {
            try Task.checkCancellation()
            guard visitedPageTokens.insert(pageToken).inserted else {
                throw Self.incompleteSearchError
            }

            let page: IMAPMessageListingPage
            do {
                page = try await searchMessagePageWithAuthenticatedOAuthRetry(
                    operation, folderID: folderID, query: Self.serverSearchQuery(from: query),
                    pageToken: pageToken, limit: Self.serverSearchPageSize
                )
            } catch {
                try Task.checkCancellation()
                if pageToken != nil, Self.shouldUseCacheFallback(for: error) { throw Self.incompleteSearchError }
                throw error
            }
            try Task.checkCancellation()
            do {
                let batch = try await searchHeaders(from: page.messages, folderID: folderID, attachmentFilter: attachmentFilter)
                headers.append(contentsOf: batch)
                await onUpdate?(MailSearchUpdate(headers: batch, coverage: .server))
                try Task.checkCancellation()
            } catch {
                try Task.checkCancellation()
                if Self.shouldUseCacheFallback(for: error) { throw Self.incompleteSearchError }
                throw error
            }

            guard let nextPageToken = page.nextPageToken else { break }
            guard nextPageToken != pageToken else {
                throw Self.incompleteSearchError
            }
            pageToken = nextPageToken
        }
        return headers
    }

    private static var incompleteSearchError: MailBackendError {
        .backendSpecific(message: String(
            localized: "Search stopped before all results could be loaded. Narrow your search or try again.",
            bundle: .module
        ))
    }

    private static func recipientEmails(from draft: Draft) -> [String] {
        (draft.to + draft.cc + draft.bcc)
            .map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Applies a bulk change one folder at a time. The server and the local store keep the folders that are
    /// done when a later one fails, so the error then names their messages.
    private func applyByFolder(
        _ groups: [(folderID: Folder.ID, uids: [Int])],
        of messageIDs: [MessageHeader.ID],
        operation: ((folderID: Folder.ID, uids: [Int])) async throws -> Void
    ) async throws {
        var completed = Set<MessageHeader.ID>()
        for group in groups {
            do {
                try await operation(group)
            } catch {
                guard !completed.isEmpty else { throw error }
                throw PartialMutationError(completedMessageIDs: messageIDs.filter(completed.contains), underlying: error)
            }
            completed.formUnion(Self.messageIDs(from: group))
        }
    }

    private func setSystemFlag(
        _ flag: IMAPSystemFlag,
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID]
    ) async throws {
        try await state.requireConnected()
        guard !messageIDs.isEmpty else { return }
        guard let setMessageFlagOperation else {
            throw MailBackendError.notSupported(capabilities)
        }

        try await applyByFolder(Self.messageReferencesByFolder(from: messageIDs), of: messageIDs) { group in
            try await withAuthenticatedOAuthRetry { credential in
                try await setMessageFlagOperation(
                    self.configuration,
                    credential,
                    group.folderID,
                    group.uids,
                    flag,
                    isEnabled
                )
            }
            await updateCachedHeaders(
                folderID: group.folderID,
                uids: group.uids,
                flag: flag,
                isEnabled: isEnabled
            )
            await state.emit(.messagesUpdated(
                folderID: group.folderID,
                messageIDs: Self.messageIDs(from: group)
            ))
        }
    }

    // MARK: - Gmail labels (X-GM-EXT-1)

    /// Records that the server advertised `X-GM-EXT-1` so `.labels` is
    /// advertised from now on; persists it in the folder snapshot when it
    /// changes so cache-first startup can restore it.
    private func noteGmailLabelSupport() {
        gmailLabelsLock.withLock { gmailLabelsDetected = true }
    }

    private func recordGmailLabelSupport(from page: IMAPMessageListingPage) async {
        guard page.supportsGmailLabels else { return }
        let wasDetected = gmailLabelsLock.withLock { () -> Bool in
            let previous = gmailLabelsDetected
            gmailLabelsDetected = true
            return previous
        }
        guard !wasDetected,
              var snapshot = await folderCache?.snapshot(accountID: account.id),
              !snapshot.supportsGmailLabels
        else {
            return
        }
        snapshot.supportsGmailLabels = true
        await folderCache?.setSnapshot(snapshot, accountID: account.id)
    }

    public func setLabels(
        _ labels: [String],
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID],
        sourceID: MailSourceID?
    ) async throws {
        try validateMutationSource(sourceID)
        try await requireServerCopies(of: messageIDs)
        do {
            try await performSetLabels(labels, isEnabled: isEnabled, for: messageIDs)
        } catch {
            if try await enqueueOfflineMutation(
                PendingMutation(
                    kind: .setLabels(labels, isEnabled: isEnabled),
                    sourceID: sourceID,
                    messageIDs: messageIDs
                ),
                for: error
            ) {
                return
            }
            throw error
        }
    }

    private func performSetLabels(
        _ labels: [String],
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID]
    ) async throws {
        try await state.requireConnected()
        guard !messageIDs.isEmpty, !labels.isEmpty else { return }
        guard let setMessageLabelsOperation, capabilities.contains(.labels) else {
            throw MailBackendError.notSupported(.labels)
        }

        try await applyByFolder(Self.messageReferencesByFolder(from: messageIDs), of: messageIDs) { group in
            try await withAuthenticatedOAuthRetry { credential in
                try await setMessageLabelsOperation(
                    self.configuration,
                    credential,
                    group.folderID,
                    group.uids,
                    labels,
                    isEnabled
                )
            }
            await updateCachedHeaderLabels(
                folderID: group.folderID,
                uids: group.uids,
                labels: labels,
                isEnabled: isEnabled
            )
            await state.emit(.messagesUpdated(
                folderID: group.folderID,
                messageIDs: Self.messageIDs(from: group)
            ))
        }
    }

    private func updateCachedHeaderLabels(
        folderID: Folder.ID,
        uids: [Int],
        labels: [String],
        isEnabled: Bool
    ) async {
        if await mutateIndexedHeaders(
            folderID: folderID,
            ids: Self.messageIDs(folderID: folderID, uids: uids),
            transform: { header in
                var updated = header
                if isEnabled {
                    updated.labels += labels.filter { !updated.labels.contains($0) }
                } else {
                    updated.labels.removeAll { labels.contains($0) }
                }
                return updated
            }
        ) != nil { return }
        guard var snapshot = await cachedHeaderSnapshot(folderID: folderID) else { return }
        let targetIDs = Set(Self.messageIDs(folderID: folderID, uids: uids))
        snapshot.headers = snapshot.headers.map { header in
            guard targetIDs.contains(header.id) else { return header }
            var updated = header
            if isEnabled {
                updated.labels += labels.filter { !updated.labels.contains($0) }
            } else {
                updated.labels.removeAll { labels.contains($0) }
            }
            return updated
        }
        await setCachedHeaderSnapshot(snapshot, folderID: folderID)
        await localSearchIndex?.storeHeaders(
            snapshot.headers.filter { targetIDs.contains($0.id) },
            account: account
        )
    }

    private func performSetJunk(
        _ isJunk: Bool,
        for messageIDs: [MessageHeader.ID]
    ) async throws {
        try await state.requireConnected()
        guard !messageIDs.isEmpty else { return }
        guard let setMessageKeywordOperation else {
            throw MailBackendError.notSupported(.junkAPI)
        }

        let groups = try Self.messageReferencesByFolder(from: messageIDs)
        try await prepareIndexedHeaderCaches(folderIDs: groups.map(\.folderID))
        for group in groups {
            try await withAuthenticatedOAuthRetry { credential in
                try await setMessageKeywordOperation(
                    self.configuration,
                    credential,
                    group.folderID,
                    group.uids,
                    .junk,
                    isJunk
                )
            }
            try await withAuthenticatedOAuthRetry { credential in
                try await setMessageKeywordOperation(
                    self.configuration,
                    credential,
                    group.folderID,
                    group.uids,
                    .notJunk,
                    !isJunk
                )
            }
            await state.emit(.messagesUpdated(
                folderID: group.folderID,
                messageIDs: Self.messageIDs(from: group)
            ))
        }

        guard moveMessagesOperation != nil,
              let destination = try await state.requireConnectedFolders().first(where: {
                  $0.role == (isJunk ? .spam : .inbox)
              }) else { return }
        try await performMove(messageIDs: messageIDs, toFolderID: destination.id)
    }

    private func stagedAttachments(for attachmentIDs: [String]) async throws -> [MIMEMessageAttachment] {
        try await withThrowingTaskGroup(of: MIMEMessageAttachment.self) { group in
            for attachmentID in attachmentIDs {
                group.addTask {
                    if let attachment = await self.state.attachment(for: attachmentID) {
                        return MIMEMessageAttachment(
                            id: attachment.id,
                            filename: attachment.filename,
                            mimeType: attachment.mimeType,
                            data: attachment.data,
                            isInline: attachment.isInline,
                            contentID: attachment.contentID
                        )
                    }
                    if let attachment = await self.draftStagingStore?.attachment(
                        accountID: self.account.id,
                        attachmentID: attachmentID
                    ) {
                        return MIMEMessageAttachment(
                            id: attachment.id,
                            filename: attachment.filename,
                            mimeType: attachment.mimeType,
                            data: attachment.data,
                            isInline: attachment.isInline,
                            contentID: attachment.contentID
                        )
                    }
                    throw MailBackendError.notFound(id: attachmentID)
                }
            }

            var attachments: [MIMEMessageAttachment] = []
            for try await attachment in group {
                attachments.append(attachment)
            }
            return attachments.sorted { lhs, rhs in
                guard let lhsIndex = attachmentIDs.firstIndex(of: lhs.id),
                      let rhsIndex = attachmentIDs.firstIndex(of: rhs.id)
                else {
                    return lhs.id < rhs.id
                }
                return lhsIndex < rhsIndex
            }
        }
    }

    /// Starts non-critical post-connect work after the UI has a usable first frame.
    /// Safe to call repeatedly; work is tracked and cancelled on disconnect.
    public func startDeferredStartupWork() {
        let shouldStart = deferredStartupLock.withLock { () -> Bool in
            guard !didStartDeferredStartupWork else { return false }
            didStartDeferredStartupWork = true
            return true
        }
        guard shouldStart else { return }
        trackBackgroundWork { await self.startDeferredStartupWorkWhenRemoteIsAvailable() }
    }

    private func startDeferredStartupWorkWhenRemoteIsAvailable() async {
        for await remoteAvailable in state.remoteAvailabilityStream() {
            guard !Task.isCancelled else { return }
            guard remoteAvailable else { continue }
            startScheduledSendPoller()
            scheduleRemoteDraftDiscovery()
            // Reconnect respects the same retry timing as the in-process poller.
            trackBackgroundWork {
                for entry in self.scheduledSendStore.entries(accountID: self.account.id) {
                    guard !Task.isCancelled else { return }
                    _ = try? await self.scheduledDraft(id: entry.draftID)
                }
                await self.emit([.outboxChanged])
                await self.deliverDueScheduledDrafts()
            }
            return
        }
    }

    private func scheduleRemoteDraftDiscovery() {
        let id = UUID()
        let task = Task(priority: .utility) { [weak self] in
            defer { self?.finishBackgroundWork(id: id) }
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            await loadRemoteDrafts()
            finishRemoteDraftDiscovery(id: id)
        }
        let previous = remoteDraftDiscoveryLock.withLock { () -> Task<Void, Never>? in
            guard foregroundIMAPReadCount == 0 else {
                hasPendingRemoteDraftDiscoveryRetry = true
                return nil
            }
            let previous = remoteDraftDiscoveryTask?.task
            remoteDraftDiscoveryTask = (id: id, task: task)
            return previous
        }
        guard remoteDraftDiscoveryLock.withLock({ remoteDraftDiscoveryTask?.id == id }) else {
            task.cancel()
            return
        }
        previous?.cancel()
        backgroundWorkLock.withLock { backgroundWorkTasks[id] = task }
    }

    private func finishRemoteDraftDiscovery(id: UUID) {
        remoteDraftDiscoveryLock.withLock {
            guard remoteDraftDiscoveryTask?.id == id else { return }
            remoteDraftDiscoveryTask = nil
        }
    }

    private func cancelRemoteDraftDiscovery() {
        let task = remoteDraftDiscoveryLock.withLock { () -> Task<Void, Never>? in
            let task = remoteDraftDiscoveryTask?.task
            remoteDraftDiscoveryTask = nil
            hasPendingRemoteDraftDiscoveryRetry = false
            foregroundIMAPReadCount = 0
            return task
        }
        task?.cancel()
    }

    private func loadRemoteDrafts() async {
        guard listMessagesOperation != nil,
              let draftsFolder = try? await state.draftsFolder(),
              !Task.isCancelled
        else { return }

        guard let page = try? await listMessagesWithAuthenticatedOAuthRetry(
            folderID: draftsFolder.id,
            pageToken: nil,
            limit: 50
        ), !Task.isCancelled else { return }
        await reconcileUIDValidity(page.uidValidity, folderID: draftsFolder.id)

        for listing in page.messages {
            guard !Task.isCancelled else { return }
            let remoteID = "\(draftsFolder.id):\(listing.uid)"
            // A listing is not a restorable draft. Staging it would shadow both the
            // saved copy from a previous session and the on-demand server body.
            guard let local = await state.draft(for: remoteID) else { continue }
            let metadata = await state.draftSyncMetadata(for: local.id)
            guard Self.requiresRemoteDraftBodyReconciliation(metadata) else { continue }
            let messageBody: MessageBody
            do {
                messageBody = try await self.messageBody(for: remoteID, prioritizesForegroundIMAPRead: false)
            } catch is CancellationError {
                return
            } catch {
                // A failed fetch provides no evidence of a remote edit.
                continue
            }
            guard !Task.isCancelled else { return }
            let remoteDraft = Draft(
                id: "remote-\(listing.uid)-\(draftsFolder.id)",
                remoteID: remoteID,
                to: listing.to,
                cc: listing.cc,
                bcc: listing.bcc,
                subject: listing.subject,
                htmlBody: messageBody.html ?? Self.htmlFromPlainText(messageBody.plainText)
            )
            // Equal normalized text does not prove that formatting, attachments
            // or scheduling were saved. Only a divergent remote needs a new copy.
            if case .createConflict = DraftReconciliation.reconcile(
                local: local, remote: remoteDraft, metadata: metadata
            ) {
                let conflict = await state.stageConflictDraft(local: local, remote: remoteDraft)
                await draftStagingStore?.setDraft(conflict, accountID: account.id)
            }
        }
    }

    static func requiresRemoteDraftBodyReconciliation(_ metadata: DraftSyncMetadata?) -> Bool {
        metadata?.isDirty == true
    }

    private static func htmlFromPlainText(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        return text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private func deleteRemoteDraftIfPossible(_ draftID: Draft.ID?, owner: DraftUIDOwner) async -> SendResultWarning? {
        do {
            try await deleteRemoteDraft(draftID, owner: owner)
            return nil
        } catch {
            return .remoteDraftCleanupFailed
        }
    }

    private func deleteRemoteDraft(_ draftID: Draft.ID?, owner: DraftUIDOwner) async throws {
        guard let draftID = await remoteDraftID(for: draftID),
              let reference = try? Self.messageReference(from: draftID)
        else {
            return
        }
        guard case .draft(let uidValidity) = owner else { throw Self.draftMovedOnServerError() }
        guard deleteDraftOperation != nil || permanentlyDeleteMessagesOperation != nil else {
            throw MailBackendError.notSupported(capabilities)
        }
        try await prepareIndexedHeaderCaches(folderIDs: [reference.folderID])
        do {
            try await withAuthenticatedOAuthRetry { credential in
                if let uidValidity, let deleteDraft = self.deleteDraftOperation {
                    try await deleteDraft(self.configuration, credential, reference.folderID, reference.uid, uidValidity)
                } else {
                    try await self.permanentlyDeleteMessagesOperation?(
                        self.configuration,
                        credential,
                        reference.folderID,
                        [reference.uid]
                    )
                }
            }
        } catch IMAPClientError.commandFailed(command: "SELECT", _) {
            // The server refused to open the folder under that UIDVALIDITY. Nothing was deleted.
            throw Self.draftMovedOnServerError()
        }
        await removeCachedMessageSources(folderID: reference.folderID, uids: [reference.uid])
        await removeCachedHeaders(folderID: reference.folderID, uids: [reference.uid])
        await state.emit(.messagesRemoved(
            folderID: reference.folderID,
            messageIDs: [draftID]
        ))
    }

    private static func draftMovedOnServerError() -> MailBackendError {
        .backendSpecific(message: String(
            localized: "The Drafts folder changed on the server, so Brev can't tell which message is this draft. Nothing was deleted. Close the draft and delete it from the refreshed list.",
            bundle: .module
        ))
    }

    /// Which message a draft's UID names. A renumbered folder can give the same UID to another message.
    private enum DraftUIDOwner: Equatable {
        /// The draft's own server copy, in the folder with this UIDVALIDITY if it is known.
        case draft(uidValidity: Int?)
        case otherMessage

        var uidValidity: Int? {
            if case .draft(let uidValidity) = self { return uidValidity }
            return nil
        }
    }

    private func uidOwner(_ remoteID: Draft.ID?, draftID: Draft.ID) async -> DraftUIDOwner {
        guard let remoteID, let folderID = (try? Self.messageReference(from: remoteID))?.folderID else {
            return .draft(uidValidity: nil)
        }
        let current = await knownUIDValidity(folderID: folderID)
        // An editor that knows the draft only by its UID can have opened it before the folder was renumbered.
        // Then the stored draft with that UID is another one and proves nothing.
        if draftID != remoteID, let store = draftStagingStore,
           let stored = await store.draft(accountID: account.id, draftID: draftID),
           let server = await store.serverState(accountID: account.id, draftID: draftID) {
            if stored.remoteID == remoteID {
                if let own = server.uidValidity {
                    return current == nil || own == current ? .draft(uidValidity: own) : .otherMessage
                }
            } else if server.formerRemoteID == remoteID {
                return .otherMessage
            } else if stored.remoteID == nil, await state.releasedUID(draftID: draftID) == remoteID {
                return .otherMessage
            }
        }
        return await state.namesOtherMessage(remoteID, draftID: draftID, folderID: folderID, uidValidity: current)
            ? .otherMessage : .draft(uidValidity: current)
    }

    private func knownUIDValidity(folderID: Folder.ID) async -> Int? {
        if let recorded = await state.uidValidity(folderID: folderID) { return recorded }
        return await cachedHeaderMetadata(folderID: folderID)?.uidValidity
    }

    /// An editor can still hold a UID that now names another message. Continue as a draft without a
    /// server copy, so nothing on the server is replaced or deleted.
    private func releasingOutdatedUID(_ draft: Draft, isWithdrawn: Bool = false) async -> Draft {
        guard let remoteID = draft.remoteID,
              await uidOwner(remoteID, draftID: draft.id) == .otherMessage else { return draft }
        // Outbox recognizes its message by the whole stored draft, so a waiting send keeps its UID.
        let pending = isWithdrawn ? [] : await (try? offlineMutationQueue?.pending()) ?? []
        if isWithdrawn || !outboxDraftIDs(pending).contains(draft.id) {
            let stored = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id)
            if let stored, stored.remoteID == remoteID {
                _ = await draftStagingStore?.releaseUID(of: stored, accountID: account.id, unless: { false })
            }
            if stored == nil { await state.recordReleasedUID(remoteID, draftID: draft.id) }
            await state.releaseDraftUID(remoteID, draftID: draft.id)
        }
        // Another editor's edit that let go of a different UID exists only here. Without a UID, this draft
        // would pass for that one and replace it.
        if let stored = await draftStagingStore?.draft(accountID: account.id, draftID: draft.id), stored.remoteID == nil,
           await formerUID(ofDeviceOnlyDraft: draft.id) != remoteID { return draft }
        var released = draft
        released.remoteID = nil
        return released
    }

    /// The UID an editor can still hold for a draft that has no server copy any more.
    private func formerUID(ofDeviceOnlyDraft id: Draft.ID) async -> Draft.ID? {
        guard let store = draftStagingStore, let stored = await store.draft(accountID: account.id, draftID: id),
              stored.remoteID == nil else { return nil }
        if let known = await store.serverState(accountID: account.id, draftID: id)?.formerRemoteID { return known }
        return await state.releasedUID(draftID: id)
    }

    /// An edit that never reached the server is listed through its older server copy. When that copy is
    /// gone, or the folder was renumbered, the edit lets go of the UID and Drafts lists it on its own.
    private func releaseMissingDraftUIDs(
        in folder: Folder, firstPage page: IMAPMessageListingPage, since activity: Int?
    ) async {
        guard folder.role == .drafts, let store = draftStagingStore, let activity else { return }
        let listed = Set(page.messages.map(\.uid))
        var didRelease = false
        for local in await unsyncedServerDrafts() {
            guard let reference = try? local.draft.remoteID.map(Self.messageReference(from:)) else { continue }
            if reference.folderID != folder.id {
                // The server's Drafts folder was renamed or replaced.
                guard await state.folder(id: reference.folderID) == nil else { continue }
            } else if await uidOwner(local.draft.remoteID, draftID: local.draft.id) != .otherMessage {
                guard !listed.contains(reference.uid) else { continue }
                // A page holds every UID from its lowest one up. Ask about an older UID.
                if page.nextPageToken != nil, reference.uid < listed.min() ?? .max {
                    guard let older = try? await listMessagesWithAuthenticatedOAuthRetry(
                        folderID: folder.id, pageToken: IMAPSessionClient.pageToken(before: reference.uid + 1), limit: 1
                    ), !older.messages.contains(where: { $0.uid == reference.uid }) else { continue }
                }
            }
            if await store.releaseUID(of: local.draft, accountID: account.id, unless: { [self] in
                idleDraftActivity() != activity
            }) {
                await state.releaseDraftUID(local.draft.remoteID, draftID: local.draft.id)
                didRelease = true
            }
        }
        if didRelease { await state.emit(.folderRefreshed(folderID: folder.id)) }
    }

    private func beginDraftActivity() {
        draftActivityLock.withLock {
            draftActivity.running += 1
            draftActivity.started += 1
        }
    }

    private func endDraftActivity() {
        draftActivityLock.withLock { draftActivity.running -= 1 }
    }

    /// Identifies a moment without a running save, send or discard. Nil while one runs.
    private func idleDraftActivity() -> Int? {
        draftActivityLock.withLock { draftActivity.running == 0 ? draftActivity.started : nil }
    }

    private func remoteDraftID(for draftID: Draft.ID?) async -> Draft.ID? {
        guard let draftID else { return nil }
        if (try? Self.messageReference(from: draftID)) != nil {
            return draftID
        }
        if let stagedDraft = await state.draft(for: draftID),
           let remoteID = stagedDraft.remoteID {
            return remoteID
        }
        if let persistedDraft = await draftStagingStore?.draft(
            accountID: account.id,
            draftID: draftID
        ),
            let remoteID = persistedDraft.remoteID {
            return remoteID
        }
        return nil
    }

    /// Google's SMTP server files each message it accepts in the Sent folder of the same account, and Google asks
    /// mail apps not to save their own copy. When the account reads its mail elsewhere, that folder is another one.
    private var serverFilesSentCopy: Bool {
        listMessagesOperation != nil && searchRelatedHeadersOperation != nil
            && ["smtp.gmail.com", "smtp.googlemail.com"].contains(configuration.outgoing.host.lowercased())
            && ["imap.gmail.com", "imap.googlemail.com"].contains(configuration.incoming.host.lowercased())
    }

    /// Waits a bounded time for the copy that the server files. Returns nil when it is not in the folder,
    /// and throws when the folder could not be read, because then nobody knows.
    private func serverSentCopyUID(messageID: String, folderID: Folder.ID) async throws -> Int? {
        try await Self.withTimeout(seconds: Self.sentCopyAppendTimeout) {
            for delay in self.sentCopyCheckDelays {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                let newest = try? await self.listMessagesWithAuthenticatedOAuthRetry(
                    folderID: folderID, pageToken: nil, limit: 20
                )
                if let uid = newest?.messages.first(where: { Self.names($0, messageID) })?.uid { return uid }
            }
            // After a relaunch, newer messages can have pushed the copy out of that page. The search also finds
            // replies that cite the message.
            let candidates = try await self.withAuthenticatedOAuthRetry { credential in
                try await self.searchRelatedHeadersOperation?(
                    self.configuration, credential, folderID, [Self.bareMessageID(messageID)], 50, nil
                )
            }
            return candidates?.messages.first { Self.names($0, messageID) }?.uid
        }
    }

    private static func names(_ listing: IMAPMessageListing, _ messageID: String) -> Bool {
        bareMessageID(listing.messageID) == bareMessageID(messageID)
    }

    private static func bareMessageID(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
    }

    private func fileSentCopyIfPossible(
        _ messageData: Data,
        messageID: String
    ) async -> (uid: Int?, warning: SendResultWarning?) {
        // No append operation means sent-copy placement is not this backend's
        // responsibility (e.g. a provider that files sent mail server-side), so
        // skipping is intentional and silent.
        guard let appendSentMessageOperation else { return (nil, nil) }
        // We are expected to file a Sent copy but couldn't resolve a Sent folder.
        // Surface it as a warning rather than silently dropping the copy — a
        // missing Sent mailbox is exactly the kind of failure that otherwise
        // looks like "the message vanished from Sent."
        guard let sentFolder = try? await state.sentFolder() else {
            return (nil, .sentCopyAppendFailed)
        }
        let configuration = configuration
        let folderID = sentFolder.id
        do {
            if serverFilesSentCopy, let uid = try await serverSentCopyUID(messageID: messageID, folderID: folderID) {
                return (uid, nil)
            }
            // The message is already delivered (SMTP accepted it). Filing the
            // Sent copy is a best-effort follow-up, so bound it with a timeout —
            // a slow or stalled APPEND must never hang the composer's "Send".
            let uid = try await Self.withTimeout(seconds: Self.sentCopyAppendTimeout) {
                try await self.withAuthenticatedOAuthRetry { credential in
                    try await appendSentMessageOperation(
                        configuration,
                        credential,
                        folderID,
                        messageData,
                        [.seen]
                    )
                }
            }
            return (uid, nil)
        } catch {
            // Failing here could invite duplicate delivery on retry, so surface a
            // warning rather than failing the (already-completed) send.
            return (nil, .sentCopyAppendFailed)
        }
    }

    private static let sentCopyAppendTimeout: Double = 20

    /// Runs `operation`, returning its result, but throws `SendOperationTimeout`
    /// if it does not finish within `seconds`. Used to keep best-effort post-send
    /// steps from hanging the send indefinitely.
    private static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SendOperationTimeout()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private struct SendOperationTimeout: Error {}

    private static func sendResult(
        _ result: SendResult,
        appending warning: SendResultWarning?
    ) -> SendResult {
        guard let warning else { return result }
        return sendResult(result, appending: [warning])
    }

    private static func sendResult(
        _ result: SendResult,
        appending warnings: [SendResultWarning]
    ) -> SendResult {
        guard !warnings.isEmpty else { return result }
        return SendResult(
            sentMessageID: result.sentMessageID,
            scheduledFor: result.scheduledFor,
            warnings: result.warnings + warnings
        )
    }

    static func messageReference(
        from messageID: MessageHeader.ID
    ) throws -> (folderID: Folder.ID, uid: Int) {
        guard let separator = messageID.lastIndex(of: ":") else {
            throw MailBackendError.notFound(id: messageID)
        }
        let folderID = String(messageID[..<separator])
        let rawUID = messageID[messageID.index(after: separator)...]
        guard let uid = Int(rawUID), !folderID.isEmpty else {
            throw MailBackendError.notFound(id: messageID)
        }
        return (folderID, uid)
    }

    private static func messageReferencesByFolder(
        from messageIDs: [MessageHeader.ID]
    ) throws -> [(folderID: Folder.ID, uids: [Int])] {
        var groups: [(folderID: Folder.ID, uids: [Int])] = []
        var groupIndexesByFolderID: [Folder.ID: Int] = [:]

        for messageID in messageIDs {
            let reference = try messageReference(from: messageID)
            if let index = groupIndexesByFolderID[reference.folderID] {
                groups[index].uids.append(reference.uid)
            } else {
                groupIndexesByFolderID[reference.folderID] = groups.count
                groups.append((folderID: reference.folderID, uids: [reference.uid]))
            }
        }
        return groups
    }

    private static func messageIDs(from group: (folderID: Folder.ID, uids: [Int])) -> [MessageHeader.ID] {
        messageIDs(folderID: group.folderID, uids: group.uids)
    }

    private static func messageIDs(folderID: Folder.ID, uids: [Int]) -> [MessageHeader.ID] {
        uids.map { "\(folderID):\($0)" }
    }

    private static func attachmentReference(
        from attachment: Attachment
    ) throws -> (messageID: MessageHeader.ID, folderID: Folder.ID, uid: Int, attachmentIndex: Int) {
        guard let resource = attachment.resource,
              resource.hasPrefix("imap-source:")
        else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        let payload = String(resource.dropFirst("imap-source:".count))
        guard let separator = payload.lastIndex(of: ":"),
              let attachmentIndex = Int(payload[payload.index(after: separator)...])
        else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        let messageID = String(payload[..<separator])
        let messageReference = try messageReference(from: messageID)
        return (
            messageID,
            messageReference.folderID,
            messageReference.uid,
            attachmentIndex
        )
    }
}

private struct IMAPManageSieveRuleSyncService: ManageSieveRuleSyncing {
    let accountID: BrevAccount.ID
    let configuration: IMAPAccountConfiguration
    let resolveCredential: IMAPSMTPBackend.CredentialLoadOperation
    let syncOperation: IMAPSMTPBackend.ManageSieveRuleSyncOperation

    func syncLocalRulesToServer(
        _ rules: [ServerRule],
        sourceID: MailSourceID,
        scriptName: String
    ) async throws -> SieveScriptPlan {
        guard sourceID.accountID == accountID else {
            throw MailBackendError.notFound(id: sourceID.accountID)
        }
        guard configuration.manageSieve != nil else {
            throw MailBackendError.notSupported(.manageSieve)
        }
        let credential = try await resolveCredential()
        return try await syncOperation(
            configuration,
            credential,
            rules,
            scriptName
        )
    }
}

/// Serializes credential refreshes for one IMAP backend instance. The account
/// provisioning layer also coordinates token-store refreshes globally; this
/// local gate prevents already-connected mutations from racing before they
/// reach that shared refresher.
private actor IMAPOAuthCredentialRefreshCoordinator {
    private var inFlight: Task<MailAccountCredential, Error>?

    func run(
        _ operation: @escaping @Sendable () async throws -> MailAccountCredential
    ) async throws -> MailAccountCredential {
        if let inFlight {
            return try await inFlight.value
        }

        let task = Task { try await operation() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}

extension IMAPSMTPBackend: CachedMessageBodyProviding {
    public func cachedBody(for messageID: MessageHeader.ID, sourceID: MailSourceID?) async -> MessageBody? {
        if let sourceID, (try? validateSourceID(sourceID)) == nil {
            return nil
        }
        if let cached = await cachedParsedBody(messageID: messageID) {
            return cached
        }
        guard let source = await cachedMessageSource(messageID: messageID) else {
            return nil
        }
        let body = IMAPMessageBodyParser().parse(
            messageID: messageID,
            rawMessage: source.rawMessage
        )
        await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
        return body
    }

    public func cachedAttachmentData(_ attachment: Attachment, sourceID: MailSourceID?) async -> Data? {
        if let sourceID, (try? validateSourceID(sourceID)) == nil {
            return nil
        }
        if let resource = attachment.resource, resource.hasPrefix("imap-part:") {
            if let cached = await state.cachedPartData(forKey: resource) {
                return cached
            }
            if let part = try? IMAPMessagePartReference(resource: resource),
               let source = await cachedMessageSource(messageID: part.messageID) {
                return IMAPMessageBodyParser().attachmentData(matching: attachment, rawMessage: source.rawMessage)
            }
            return nil
        }
        guard let reference = try? Self.attachmentReference(from: attachment),
              let source = await cachedMessageSource(messageID: reference.messageID)
        else {
            return nil
        }
        return IMAPMessageBodyParser().attachmentData(
            attachmentIndex: reference.attachmentIndex,
            rawMessage: source.rawMessage
        )
    }
}

extension IMAPSMTPBackend: CachedListUnsubscribeProviding {
    /// Enumerates the parsed and raw cache keys once per account, then reads only cached candidates.
    public func cachedListUnsubscribe(
        for messageIDs: Set<MessageHeader.ID>, sourceID: MailSourceID
    ) async -> [MessageHeader.ID: ListUnsubscribeOptions] {
        guard !messageIDs.isEmpty, !Task.isCancelled else { return [:] }
        var cached = await bodyCache?.cachedMessageIDs(accountID: account.id, matching: messageIDs) ?? []
        let missing = messageIDs.subtracting(cached)
        if !missing.isEmpty, let sourceCache, !Task.isCancelled {
            await cached.formUnion(sourceCache.cachedMessageIDs(accountID: account.id, matching: missing))
        }
        return await cachedListUnsubscribeIndividually(for: cached, sourceID: sourceID)
    }

    public func cachedListUnsubscribe(
        for messageID: MessageHeader.ID,
        sourceID _: MailSourceID
    ) async -> ListUnsubscribeOptions? {
        if let options = await cachedParsedBody(messageID: messageID)?.listUnsubscribe,
           !options.methods.isEmpty {
            return options
        }
        guard let source = await sourceCache?.source(accountID: account.id, messageID: messageID) else {
            return nil
        }
        return IMAPMessageBodyParser().cachedListUnsubscribe(rawMessage: source.rawMessage)
    }

    public func cachedIsBulkPrecedence(
        for messageID: MessageHeader.ID,
        sourceID _: MailSourceID
    ) async -> Bool {
        if await cachedParsedBody(messageID: messageID)?.isBulkPrecedence == true {
            return true
        }
        guard let source = await sourceCache?.source(accountID: account.id, messageID: messageID) else {
            return false
        }
        return IMAPMessageBodyParser().cachedIsBulkPrecedence(rawMessage: source.rawMessage)
    }
}

extension IMAPSMTPBackend: LocalAttachmentTextIndexing {
    public func indexAttachmentText(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws {
        try await localSearchIndex?.indexAttachmentText(
            accountID: account.id,
            messageID: messageID,
            folderID: folderID,
            attachmentID: attachmentID,
            name: name,
            text: text
        )
    }

    public func indexedAttachmentMessageIDs() async -> Set<MessageHeader.ID> {
        await localSearchIndex?.indexedAttachmentMessageIDs(accountID: account.id) ?? []
    }

    public func indexedAttachmentIDs() async -> [MessageHeader.ID: Set<String>] {
        await localSearchIndex?.indexedAttachmentIDs(accountID: account.id) ?? [:]
    }

    public var isAttachmentTextReadingEnabled: Bool {
        attachmentIndexConsent?.isEnabled(accountID: account.id) == true
    }

    public func indexedAttachmentTexts(for messageID: MessageHeader.ID) async -> [LocalIndexedAttachmentText] {
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        let rows = await localSearchIndex?.indexedAttachmentTexts(accountID: account.id, messageID: messageID) ?? []
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        return rows
    }

    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: limit
        )
    }

    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: [],
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        )
    }

    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        let rows = await localSearchIndex?.searchIndexedAttachments(
            accountID: account.id,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedMessageIDs,
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        ) ?? []
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        return rows
    }
}

extension IMAPSMTPBackend: BackgroundBodyIndexing {
    /// Background-priority body fetch that never preempts foreground refreshes
    /// or draft discovery, persists extracted body text into `localSearchIndex`,
    /// and skips unbounded raw-source fallback when structured fetch fails.
    public func indexBackgroundBody(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID,
        maxFallbackSourceBytes: Int
    ) async throws -> MessageBody? {
        try validateSourceID(sourceID)
        let reference = try Self.messageReference(from: messageID)

        if let cached = await cachedParsedBody(messageID: messageID) {
            await indexSearchableBodyTextIfAvailable(cached, messageID: messageID)
            return cached
        }
        if let source = await cachedMessageSource(messageID: messageID) {
            let body = IMAPMessageBodyParser().parse(
                messageID: messageID,
                rawMessage: source.rawMessage
            )
            await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
            await indexSearchableBodyTextIfAvailable(body, messageID: messageID)
            return body
        }

        if fetchMessageBodyOperation != nil {
            do {
                try await state.requireConnected()
                let body = try await fetchMessageBodyWithAuthenticatedOAuthRetry(
                    folderID: reference.folderID,
                    uid: reference.uid
                )
                await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
                await indexSearchableBodyTextIfAvailable(body, messageID: messageID)
                return body
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // During background indexing, never fall back to an unbounded
                // full-source `BODY.PEEK[]` download after structured fetch fails;
                // leave malformed or huge messages for explicit on-demand open.
                return nil
            }
        }

        let source = try await loadMessageSource(
            messageID: messageID,
            folderID: reference.folderID,
            uid: reference.uid
        )
        let sourceBytes = source.rawMessageData?.count ?? source.rawMessage.utf8.count
        guard sourceBytes <= maxFallbackSourceBytes else {
            return nil
        }
        let body = IMAPMessageBodyParser().parse(
            messageID: messageID,
            rawMessage: source.rawMessage
        )
        await bodyCache?.setBody(body, accountID: account.id, messageID: messageID)
        await indexSearchableBodyTextIfAvailable(body, messageID: messageID)
        return body
    }

    private func indexSearchableBodyTextIfAvailable(
        _ body: MessageBody,
        messageID: MessageHeader.ID
    ) async {
        guard let localSearchIndex else { return }
        var segments: [String] = []
        if let plain = body.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            segments.append(plain)
        }
        if let html = body.html, !html.isEmpty,
           let stripped = try? HTMLTextStripper.visibleText(from: Data(html.utf8))
           .trimmingCharacters(in: .whitespacesAndNewlines),
           !stripped.isEmpty {
            segments.append(stripped)
        }
        for attachment in body.attachments {
            let name = attachment.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                segments.append(name)
            }
        }
        guard !segments.isEmpty else { return }
        await localSearchIndex.indexBodyText(
            segments.joined(separator: "\n"),
            for: messageID,
            account: account
        )
    }
}

extension IMAPSMTPBackend: SignInTrustAssessing {
    /// Generic IMAP sign-in trust assessment (#5).
    ///
    /// Gates in order: IMAP backend identity → `.trustedSignInAssessment`
    /// capability and established receiving-server provenance → active remote
    /// connection generation (awaited with a bounded timeout on cold delivered
    /// notification reassessment) → Inbox folder → live fresh-delivery registry
    /// → 10-minute `INTERNALDATE` freshness window → header-only
    /// `BODY.PEEK[HEADER]` fetch (never falling back to full `BODY.PEEK[]`)
    /// assessed by `AuthenticationResultsSignInTrustAssessor`.
    public func signInTrustAssessment(for messageID: String) async -> SignInTrustAssessment {
        await evaluateSignInTrust(for: messageID, requireLiveFreshDelivery: true)
    }

    public func signInTrustAssessmentForDeliveredNotification(for messageID: String) async -> SignInTrustAssessment {
        await evaluateSignInTrust(for: messageID, requireLiveFreshDelivery: false)
    }

    public func focusInboxForBackgroundSubscription() async {
        await state.resetActiveMessageFolderToInbox()
    }

    private func evaluateSignInTrust(
        for messageID: String,
        requireLiveFreshDelivery: Bool
    ) async -> SignInTrustAssessment {
        guard account.backendIdentifier == BrevAccount.imapSMTPBackendIdentifier,
              extendedCapabilities.contains(.trustedSignInAssessment),
              let receiverProvenance = signInReceiverProvenance
        else {
            return .unavailable(.unsupportedAccount)
        }
        let generation: UInt64? = if requireLiveFreshDelivery {
            await state.remoteConnectionGeneration()
        } else {
            await awaitRemoteConnectionGeneration(timeout: signInTrustReconnectTimeout)
        }
        guard let generation else {
            return .unavailable(.notFreshDelivery)
        }
        guard let reference = try? Self.messageReference(from: messageID),
              let folder = await state.folder(id: reference.folderID),
              folder.role == .inbox
        else {
            return .unavailable(.wrongFolder)
        }
        if requireLiveFreshDelivery {
            guard freshDeliveryRegistry.contains(messageID) else {
                return .unavailable(.notFreshDelivery)
            }
        }
        let serverReceivedDate: Date?
        if let recordedDate = freshDeliveryRegistry.messageDate(for: messageID) {
            serverReceivedDate = recordedDate
        } else {
            serverReceivedDate = await cachedMessageHeader(messageID: messageID, folderID: reference.folderID)?.internalDate
        }
        guard let serverReceivedDate,
              abs(signInTrustNow().timeIntervalSince(serverReceivedDate)) < 600
        else {
            return .unavailable(.stale)
        }
        guard let rawHeaders = await fetchRawHeadersForSignInTrust(
            messageID: messageID,
            folderID: reference.folderID,
            uid: reference.uid
        ) else {
            return .unavailable(.noTrustedHeader)
        }
        guard await state.remoteConnectionGeneration() == generation else {
            return .unavailable(.notFreshDelivery)
        }
        return AuthenticationResultsSignInTrustAssessor.assess(
            rawHeaders: rawHeaders,
            receiverProvenance: receiverProvenance
        )
    }

    private func awaitRemoteConnectionGeneration(timeout: TimeInterval) async -> UInt64? {
        if let generation = await state.remoteConnectionGeneration() {
            return generation
        }
        guard timeout > 0 else { return nil }
        let timeoutNanoseconds = UInt64(timeout * 1_000_000_000)
        return await withTaskGroup(of: UInt64?.self) { group in
            group.addTask { [state] in
                for await available in state.remoteAvailabilityStream() {
                    guard !Task.isCancelled else { return nil }
                    if available, let generation = await state.remoteConnectionGeneration() {
                        return generation
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private func fetchRawHeadersForSignInTrust(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        uid: Int
    ) async -> String? {
        if let cached = await cachedMessageSource(messageID: messageID) {
            return cached.rawMessage
        }
        // Fail closed on header-only BODY.PEEK[HEADER]: never fall back to
        // downloading the full message source (BODY.PEEK[]) before verification.
        guard fetchMessagePartOperation != nil,
              let headerData = try? await fetchMessagePartWithAuthenticatedOAuthRetry(
                  folderID: folderID,
                  uid: uid,
                  section: "HEADER",
                  transferEncoding: "7bit"
              )
        else {
            return nil
        }
        return IMAPMessageBodyParser().rawMessageString(from: headerData)
    }
}
