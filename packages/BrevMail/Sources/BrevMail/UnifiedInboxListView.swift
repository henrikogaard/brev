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
import BrevAvatars
import BrevBackend
import BrevDesign
import BrevPlugins
import BrevSettings
import BrevThemes
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

#if os(macOS)
/// Source-specific headers are installed only after selecting a row in a merged list.
struct SmartViewRowsAvailable: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
#endif

private enum UnifiedInboxInitialLoadResult: Sendable {
    case page(
        section: MailSourceSection,
        cursor: UnifiedInboxPageCursor,
        first: [MessageHeader],
        headers: [MessageHeader],
        filingError: (any Error)?
    )
    case failure(message: String)
    case skipped
}

private enum UnifiedInboxSearchLoadResult: Sendable {
    case results([UnifiedInboxItem])
    case failure(String)
    case missing(String)
    case cancelled
}

private enum UnifiedInboxMoreLoadResult: Sendable {
    case page(cursor: UnifiedInboxPageCursor, headers: [MessageHeader], filingError: (any Error)?)
    case failure(String)
    case missing(String)
}

struct UnifiedInboxListView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.mailListHasUnfoldedReader) private var hasUnfoldedReader
    #if os(macOS)
    @Environment(BackgroundRecentIndexingCoordinator.self) private var backgroundIndexing: BackgroundRecentIndexingCoordinator?
    #endif
    @Environment(\.undoQueue) private var undoQueue
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.networkMonitor) private var networkMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Bindable private var navigation: MailNavigationState
    @StableBinding private var localMessageWorkflowState: LocalMessageWorkflowState
    /// The state behind the binding when the window made this list, to tell later whether it changed.
    private let givenWorkflowState: LocalMessageWorkflowState
    private let backends: [any MailBackend]
    private let currentBackendsProvider: (@MainActor () -> [any MailBackend])?
    private let currentWorkflowStateProvider: (@MainActor () -> LocalMessageWorkflowState)?
    private let sourceSectionsRevisionProvider: (() -> Int)?
    private let isSourceAvailable: ((MailSourceID) -> Bool)?
    private let sourceSections: [MailSourceSection]
    private let currentSourceSectionsProvider: () -> [MailSourceSection]
    private let followUpSettingsProvider: () -> FollowUpSettings
    private let sourceSectionsRevision: Int
    private let currentSourceSectionsRevisionProvider: () -> Int
    /// Whether Copy/Move to Local Folder may be offered (ADR-0077, macOS).
    private let canFileLocally: Bool
    private let accountOwnedMailboxEmailsByAccountID: [BrevAccount.ID: Set<String>]
    private let smartView: MailboxSmartView?
    /// When true, this view is running default cross-account search opened from
    /// a physical folder across every folder of every visible source (#296).
    private let isCrossAccountFolderSearch: Bool
    /// When non-nil this list is showing a persisted saved search: the unified
    /// items are additionally filtered by `savedSearchQuery` (ADR-0041).
    private let savedSearchID: String?
    private let savedSearchTitle: String?
    private let paneTitle: String?
    private let unreadCount: MailListUnreadCount?
    private let savedSearchQuery: SmartMailbox.SavedQuery?
    private let isMutationWorkBlocked: Bool
    private let isWorkBlocked: Bool
    private let composeActions: MailComposePresentationActions
    private let onSelectMessage: ((MessageHeader) -> Void)?
    /// Opens the item's message in a detached/auxiliary reader window. The
    /// item (not just the header) travels so the caller knows which source
    /// the message belongs to.
    private let onOpenInNewWindow: ((UnifiedInboxItem) -> Void)?
    private let onMutation: (MailEvent) async -> Void
    /// Pull-to-refresh handler; the mailbox root passes its full refresh so a pull fetches
    /// from every account. nil reloads the cached list only.
    private let onRefresh: (() async -> Bool?)?
    private let aiBackendsByAccountID: [BrevAccount.ID: any AIBackend]
    private let aiBackendRevision: Int
    private let triageStore: OnDeviceThreadTriageStore?

    @State private var requestedScope: String?
    @State private var loadedContentKey: String?
    @State private var loadOwnership = MailListLoadOwnership()
    @State private var items: [UnifiedInboxItem] = []
    @State private var snoozedCacheSourceSnapshots: [MailSourceID: LocalMessageWorkflowSnoozedCacheSourceSnapshot] = [:]
    @State private var snoozedCacheCandidates: [UnifiedInboxItem] = []
    @State private var isLoading = false
    @State private var isMutating = false
    @State private var selectedItemIDs: Set<UnifiedInboxItem.ID> = []
    /// Keyboard-session owner for the list pane (macOS). Used only inside
    /// `#if os(macOS)` blocks — iOS has no focus machinery.
    @FocusState private var listKeyboardFocus: Bool
    @State private var errorMessage: String?
    @State private var pageCursors: [MailSourceID: UnifiedInboxPageCursor] = [:]
    @State private var viewport = MessageListViewport()
    @State private var newest = MessageListNewest<UnifiedInboxListView>()
    @State private var pageProgress = MessageListPageProgress()
    private var isLoadingMore: Bool {
        get { pageProgress.isLoading }
        nonmutating set { pageProgress.isLoading = newValue }
    }

    @State private var activeSearchRequest: UnifiedInboxSearchRequest?
    @State private var loadedSavedQuery: SmartMailbox.SavedQuery?
    @State private var activeAttachmentSearchQueries: [SearchQuery] = []
    @State private var searchProgress = MailSearchProgressState()
    @State private var searchWork = MailSearchTaskOwner()
    @State private var partialLoadErrorStatus: MessageListFooterStatus?
    @State private var mutationErrorStatus: MessageListFooterStatus?
    @State private var loadMoreErrorStatus: MessageListFooterStatus?
    @State private var pendingDeleteItemID: UnifiedInboxItem.ID?
    @State private var pendingBlockSenderItemID: UnifiedInboxItem.ID?
    /// Set when blocking a sender needs an extra account permission (Gmail settings).
    @State private var blockSenderPermission: AccountPermissionRequiredError?
    @State private var blockSenderRetryItem: UnifiedInboxItem?
    @State private var isBulkPermanentDeletePresented = false
    /// The row whose phone "More" swipe sheet is open.
    @State private var swipeMoreItem: UnifiedInboxItem?
    @State private var pendingSnoozeItems: [UnifiedInboxItem] = []
    /// Active follow-up reminders indexed by message, rebuilt on settings
    /// reload so each rendered row's reminder lookup stays O(1)-ish.
    @State private var followUpReminderIndex = FollowUpReminderIndex(
        settings: FollowUpSettings.load()
    )
    /// Cached sign-in code settings refreshed on `UserDefaults` changes instead of
    /// decoding from `UserDefaults.standard` on every list body evaluation.
    @State private var signInCodeSettings = SignInCodeSettings.load(from: .standard)
    /// Progressive disclosure for unified search execution chips.
    @State private var isSearchOptionsExpanded = false

    @BrevPreference(MailboxViewPreferenceKey.showSenderAvatars) private var showSenderAvatars = true
    @BrevPreference(MailboxViewPreferenceKey.showAbsoluteArrivalTime) private var showAbsoluteArrivalTime = false
    @BrevPreference(MailboxViewPreferenceKey.previewLineCount) private var previewLineCountRaw = MailboxPreviewLineCount
        .platformDefault.rawValue
    @SectionFontFamily(.messageList) private var mailboxFontFamily
    @BrevPreference(MailboxViewPreferenceKey.textSize) private var textSizeRaw = MailboxTextSize.medium.rawValue
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var listDensityRaw = MailboxListDensity.platformDefault.rawValue
    @BrevPreference(MailboxViewPreferenceKey.sortOrder) private var sortOrderRaw = MailboxSortOrder.newestFirst.rawValue
    @BrevPreference(MailboxViewPreferenceKey.groupByDate) private var groupByDate = true
    @BrevPreference(MailboxViewPreferenceKey.showFolderStats) private var showFolderStats = false
    @BrevPreference(MailboxViewPreferenceKey.folderStatsDetail) private var folderStatsDetailRaw =
        MailboxFolderStatsDetail.compact.rawValue
    @BrevPreference(MailboxViewPreferenceKey.inboxClassificationMode) private var inboxClassificationModeRaw =
        InboxClassificationMode.off.rawValue
    @BrevPreference(MailboxViewPreferenceKey.groupByThread) private var groupByThread = true
    @BrevPreference(MailPinnedMessages.storageKey) private var pinnedMessageIDsRaw = ""
    @BrevPreference(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @BrevPreference(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false
    @BrevPreference(AIWriterSettings.Key.proactiveOnDeviceTriageEnabled)
    private var proactiveOnDeviceTriageEnabled = false
    @State private var triageOwnerID = "unified-inbox:\(UUID().uuidString)"
    @State private var activeInboxCategory: InboxCategory = .all
    @State private var inboxCategoryOverrideRevision = 0
    @State private var inboxCategoryOverrideStore = InboxCategoryOverrideStore()
    @State private var presentationSnapshotCache = UnifiedInboxPresentationSnapshotCache()
    /// Per-row selection flags; see `ListRowSelection`.
    @State private var rowSelection = ListRowSelection<UnifiedInboxItem.ID>()
    @State private var collapsedDateSectionIDs: Set<MessageListDateSection.ID> = []
    /// Expanded threads, keyed by `UnifiedInboxThreadGrouping.key(for:)` —
    /// a raw `threadID` would collide across accounts.
    @State private var expandedThreadKeys: Set<String> = []
    @State private var pinnedMessageIDSet: Set<MessageHeader.ID> = []
    /// Buckets the last-week temporal invalidation scan so building the
    /// snapshot-cache key doesn't walk every item date per body evaluation.
    @State private var temporalInvalidationTracker = MailboxListTemporalInvalidationTracker()
    /// Materializes workflow-state membership once per state change instead
    /// of per row.
    @State private var workflowLookupCache = LocalMessageWorkflowLookupCache()
    @State private var workflowConversationProjectionCache = LocalMessageWorkflowConversationProjectionCache()
    @State private var workflowSnoozeLookupTask: Task<Void, Never>?
    @State private var workflowSnoozeRequestGeneration = 0
    /// Memoizes search-chip detection per (text, mode, execution) triple.
    @State private var searchChipsCache = UnifiedInboxSearchChipsCache()
    @State private var snoozeWakeScheduleRevision = 0
    /// Precomputed per-thread header groups & fingerprints for O(1) per-row proactive triage lookup.
    @State private var unifiedTriageThreadIndex = ProactiveTriageThreadIndex.empty
    /// Unobserved visible-item tracker so scroll appear/disappear never invalidates `List.body`.
    @State private var triageViewportTracker = ProactiveTriageViewportTracker()

    init(
        navigation: MailNavigationState,
        backends: [any MailBackend],
        sourceSections: [MailSourceSection],
        currentSourceSectionsProvider: (() -> [MailSourceSection])? = nil,
        followUpSettingsProvider: (() -> FollowUpSettings)? = nil,
        sourceSectionsRevision: Int = 0,
        currentSourceSectionsRevisionProvider: (() -> Int)? = nil,
        canFileLocally: Bool = false,
        accountOwnedMailboxEmailsByAccountID: [BrevAccount.ID: Set<String>] = [:],
        smartView: MailboxSmartView? = nil,
        isCrossAccountFolderSearch: Bool = false,
        savedSearchID: String? = nil,
        savedSearchTitle: String? = nil,
        paneTitle: String? = nil,
        unreadCount: MailListUnreadCount? = nil,
        savedSearchQuery: SmartMailbox.SavedQuery? = nil,
        localMessageWorkflowState: Binding<LocalMessageWorkflowState> = .constant(.defaults),
        currentWorkflowStateProvider: (@MainActor () -> LocalMessageWorkflowState)? = nil,
        isWorkBlocked: Bool,
        isMutationWorkBlocked: Bool = false,
        composeActions: MailComposePresentationActions,
        onSelectMessage: ((MessageHeader) -> Void)? = nil,
        onOpenInNewWindow: ((UnifiedInboxItem) -> Void)? = nil,
        onMutation: @escaping (MailEvent) async -> Void = { _ in },
        onRefresh: (() async -> Bool?)? = nil,
        currentBackendsProvider: (@MainActor () -> [any MailBackend])? = nil,
        sourceSectionsRevisionProvider: (() -> Int)? = nil,
        isSourceAvailable: ((MailSourceID) -> Bool)? = nil,
        aiBackendsByAccountID: [BrevAccount.ID: any AIBackend] = [:],
        aiBackendRevision: Int = 0,
        triageStore: OnDeviceThreadTriageStore? = nil
    ) {
        self.navigation = navigation
        _localMessageWorkflowState = StableBinding(localMessageWorkflowState)
        givenWorkflowState = localMessageWorkflowState.wrappedValue
        self.currentWorkflowStateProvider = currentWorkflowStateProvider
        self.backends = backends
        self.sourceSections = sourceSections
        self.currentSourceSectionsProvider = currentSourceSectionsProvider ?? { sourceSections }
        self.followUpSettingsProvider = followUpSettingsProvider ?? { FollowUpSettings.load() }
        self.sourceSectionsRevision = sourceSectionsRevision
        self.currentSourceSectionsRevisionProvider = currentSourceSectionsRevisionProvider ?? { sourceSectionsRevision }
        self.canFileLocally = canFileLocally
        self.accountOwnedMailboxEmailsByAccountID = accountOwnedMailboxEmailsByAccountID
        self.smartView = smartView
        self.isCrossAccountFolderSearch = isCrossAccountFolderSearch
        self.savedSearchID = savedSearchID
        self.savedSearchTitle = savedSearchTitle
        self.paneTitle = paneTitle
        self.unreadCount = unreadCount
        self.savedSearchQuery = savedSearchQuery
        self.isWorkBlocked = isWorkBlocked
        self.isMutationWorkBlocked = isMutationWorkBlocked
        self.composeActions = composeActions
        self.onSelectMessage = onSelectMessage
        self.onOpenInNewWindow = onOpenInNewWindow
        self.onMutation = onMutation
        self.onRefresh = onRefresh
        self.currentBackendsProvider = currentBackendsProvider
        self.sourceSectionsRevisionProvider = sourceSectionsRevisionProvider
        self.isSourceAvailable = isSourceAvailable
        self.aiBackendsByAccountID = aiBackendsByAccountID
        self.aiBackendRevision = aiBackendRevision
        self.triageStore = triageStore
        // A smart view *is* a saved filter, so entering one seeds the shared
        // filter with its query. The filter now lives on the navigation state
        // so the macOS toolbar can host the control, which means seeding it
        // here rather than in a `State` initial value.
        if let smartViewQuery = smartView?.query, navigation.mailboxFilter != smartViewQuery {
            navigation.mailboxFilter = smartViewQuery
        }
        if savedSearchQuery != nil {
            navigation.searchExecution = .cacheOnly
        } else if !navigation.hasUserSelectedSearchExecution {
            navigation.searchExecution = UnifiedInboxSearchPolicy.defaultExecution(
                from: sourceSections,
                capabilities: { sourceID in
                    backends.first { $0.account.id == sourceID.accountID }?.capabilities ?? []
                }
            )
        }
    }

    /// Precomputes account-dot colours once per list pass so each row does an O(1) lookup
    /// instead of re-sorting `sourceSections` per row (#306 slice 5).
    /// Uses the category colours shared with the sidebar's account cards
    /// (#405), keyed by mailbox source like the cards; the avatar palette is
    /// grey in the monochrome themes.
    private func makeAccountDotColorsBySourceID() -> [MailSourceID: Color] {
        let sources = sourceSections.map(\.id)
        guard Set(sources).count > 1 else { return [:] }
        var map: [MailSourceID: Color] = [:]
        map.reserveCapacity(sources.count)
        for sourceID in sources {
            if let category = MailIdentityColorPolicy.sourceCategory(
                sourceID: sourceID, orderedSourceIDs: sources
            ) {
                map[sourceID] = theme.categoryColor(category).color
            }
        }
        return map
    }

    private var unifiedProactiveTriageSettings: AIWriterSettings {
        AIWriterSettings(
            isEnabled: aiEnabled,
            consentGiven: aiConsentGiven,
            proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled
        )
    }

    private var isUnifiedProactiveTriageActive: Bool {
        unifiedProactiveTriageSettings.isProactiveOnDeviceTriageAvailable
            && triageStore != nil
            && aiBackendsByAccountID.values.contains(where: \.isOnDeviceZeroNetwork)
    }

    private func excludedFolderIDsByAccountID() -> [BrevAccount.ID: Set<Folder.ID>] {
        var result: [BrevAccount.ID: Set<Folder.ID>] = [:]
        for section in sourceSections {
            let excluded = OnDeviceThreadTriageStore.excludedFolderIDs(from: section.folders)
            if !excluded.isEmpty {
                result[section.account.id, default: []].formUnion(excluded)
            }
        }
        return result
    }

    private var showsRowSourceContext: Bool {
        let distinctMailSources = Set(
            sourceSections
                .filter { $0.account.id != LocalMailBackend.accountID }
                .map(\.id)
        )
        return distinctMailSources.count > 1
    }

    private func rebuildUnifiedProactiveTriageThreadIndex() {
        guard isUnifiedProactiveTriageActive else {
            if unifiedTriageThreadIndex != .empty {
                unifiedTriageThreadIndex = .empty
            }
            return
        }
        unifiedTriageThreadIndex = ProactiveTriageThreadIndex.build(
            items: items,
            excludedFolderIDsByAccountID: excludedFolderIDsByAccountID()
        )
    }

    private func visibleUnifiedProactiveTriageBatch() -> [UnifiedInboxItem] {
        let presentation = presentationSnapshot
        return ProactiveTriageVisibleWindow.indexedBatch(
            from: presentation.visibleItems, visibleIDs: triageViewportTracker.visibleIDs,
            position: presentation.visibleIndex(for:),
            eligible: { item in
                aiBackendsByAccountID[item.sourceID.accountID]?.isOnDeviceZeroNetwork == true
                    && !OnDeviceThreadTriageStore.isExcludedFolder(item.folder)
            },
            cacheKey: { OnDeviceThreadTriageStore.cacheKey(accountID: $0.sourceID.accountID, header: $0.header) }
        )
    }

    private var unifiedProactiveTriageTaskKey: String {
        let backendIDs = aiBackendsByAccountID
            .sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value.identifier)" }
            .joined(separator: ",")
        let prefix = "\(aiEnabled)|\(aiConsentGiven)|\(proactiveOnDeviceTriageEnabled)|\(backendIDs)"
        guard unifiedProactiveTriageSettings.isProactiveOnDeviceTriageAvailable else { return prefix }
        let selected = visibleUnifiedProactiveTriageBatch()
        let entries = selected.map { item -> (cacheKey: String, headerFingerprint: String) in
            let key = OnDeviceThreadTriageStore.cacheKey(accountID: item.sourceID.accountID, header: item.header)
            let fp = unifiedTriageThreadIndex.headerFingerprint(for: key, fallback: item.header)
            return (cacheKey: key, headerFingerprint: fp)
        }
        return ProactiveTriageVisibleWindow.taskKey(prefix: prefix, selectedKeysAndFingerprints: entries)
    }

    private func proactiveTriageInsight(for item: UnifiedInboxItem) -> ThreadTriageInsight? {
        guard isUnifiedProactiveTriageActive,
              let triageStore,
              triageStore.hasCachedInsights,
              let aiBackend = aiBackendsByAccountID[item.sourceID.accountID],
              aiBackend.isOnDeviceZeroNetwork,
              !OnDeviceThreadTriageStore.isExcludedFolder(item.folder)
        else { return nil }
        let key = OnDeviceThreadTriageStore.cacheKey(accountID: item.sourceID.accountID, header: item.header)
        let headerFP = unifiedTriageThreadIndex.headerFingerprint(for: key, fallback: item.header)
        return triageStore.insightForDisplay(for: key, matchingHeaderFingerprint: headerFP)
    }

    private func scheduleUnifiedProactiveTriageIfEligible() {
        guard let triageStore else { return }
        let settings = unifiedProactiveTriageSettings
        guard settings.isProactiveOnDeviceTriageAvailable else {
            triageStore.clearAll()
            return
        }
        if unifiedTriageThreadIndex.headersByCacheKey.isEmpty, !items.isEmpty {
            rebuildUnifiedProactiveTriageThreadIndex()
        }
        let foldersByAccountID = Dictionary(
            sourceSections.map { ($0.account.id, $0.folders) },
            uniquingKeysWith: { $0 + $1 }
        )
        let selected = visibleUnifiedProactiveTriageBatch()
        let batchItems: [ProactiveTriageScheduledItem] = selected.compactMap { item in
            guard let aiBackend = aiBackendsByAccountID[item.sourceID.accountID],
                  aiBackend.isOnDeviceZeroNetwork,
                  !OnDeviceThreadTriageStore.isExcludedFolder(item.folder)
            else { return nil }
            let key = OnDeviceThreadTriageStore.cacheKey(accountID: item.sourceID.accountID, header: item.header)
            let group = unifiedTriageThreadIndex.headers(for: key, fallback: item.header)
            let ownerBackend = backends.first { $0.account.id == item.sourceID.accountID }
            return ProactiveTriageScheduledItem(
                accountID: item.sourceID.accountID,
                headers: group,
                folder: item.folder,
                allFolders: foldersByAccountID[item.sourceID.accountID] ?? [],
                backend: aiBackend,
                cachedBodyProvider: ownerBackend?.extensionService(CachedMessageBodyProviding.self),
                sourceID: item.sourceID
            )
        }
        triageStore.scheduleVisibleBatch(
            ownerID: triageOwnerID,
            items: batchItems,
            settings: settings
        )
    }

    var body: some View {
        // Same stage boundaries as the folder list: short generic types at launch (#269).
        // A view body takes a declaration here, not an assignment.
        // swiftlint:disable:next redundant_discardable_let
        let _ = newest.update(self)
        MailRenderStage { contentWithQuestions }
            .onAppear { newest.appear(self) }
            .onDisappear { newest.disappear() }
            .onNavigationChange(of: \.mailboxFilter, in: navigation) { _ in viewport.reset() }
        #if os(macOS)
            .onNavigationChange(of: \.selectedMessageID, in: navigation) { _ in prepareNextMessage() }
        #endif
            .onChange(of: mailboxSortOrder) { viewport.reset() }
            .onChange(of: activeInboxCategory) { viewport.reset() }
            .onChange(of: localMessageWorkflowState) {
                snoozeWakeScheduleRevision += 1
                reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: navigation.selectedMessageID != nil)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                snoozeWakeScheduleRevision += 1
                reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: navigation.selectedMessageID != nil)
            }
            .onChange(of: aiEnabled) { _, newValue in
                if !newValue { triageStore?.clearAll() }
                rebuildUnifiedProactiveTriageThreadIndex()
            }
            .onChange(of: proactiveOnDeviceTriageEnabled) { _, newValue in
                if !newValue { triageStore?.clearAll() }
                rebuildUnifiedProactiveTriageThreadIndex()
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevSignInCodeSettingsDidChange)) { _ in
                let latest = SignInCodeSettings.load(from: .standard)
                if latest != signInCodeSettings {
                    signInCodeSettings = latest
                }
            }
            .onChange(of: items) { previous, current in
                if current.count < previous.count {
                    rowSelection.prune(keeping: Set(current.lazy.map(\.id)))
                }
                rebuildUnifiedProactiveTriageThreadIndex()
            }
            .task(id: unifiedProactiveTriageTaskKey) {
                scheduleUnifiedProactiveTriageIfEligible()
            }
            .onDisappear {
                triageViewportTracker.cancelPending()
                triageStore?.cancelScheduledTasks(forOwner: triageOwnerID)
            }
        #if os(iOS)
            .toolbar {
                if isInSelectionMode {
                    selectionToolbar
                }
            }
        #endif
    }

    @ViewBuilder
    private var workflowObservedContent: some View {
        let presentation = presentationSnapshot
        VStack(spacing: 0) {
            LocalStoreRecoveryNotice()
            LegacyPinNotice()
            #if os(macOS)
            if !selectedItemIDs.isEmpty {
                bulkActionBar
            }
            #endif
            if let mutationErrorStatus {
                BrevInlineStatus(
                    message: mutationErrorStatus.message,
                    tone: .danger,
                    actionTitle: mutationErrorStatus.actionTitle,
                    onAction: {
                        Task { await reloadVisibleItems() }
                    },
                    onDismiss: {
                        self.mutationErrorStatus = nil
                    }
                )
            }
            if let partialLoadErrorStatus {
                BrevInlineStatus(
                    message: partialLoadErrorStatus.message,
                    tone: .warning,
                    actionTitle: partialLoadErrorStatus.actionTitle,
                    onAction: {
                        Task { await reloadVisibleItems() }
                    },
                    onDismiss: {
                        self.partialLoadErrorStatus = nil
                    }
                )
            }
            #if os(iOS)
            if showsInboxCategoryBar {
                InboxCategoryBar(activeCategory: $activeInboxCategory)
            }
            #endif
            // iOS keeps scope and tokens with the search field and reports status in a
            // footnote under the results. Only the count sits above the list (audit Q2).
            #if os(iOS)
            if !trimmedSearchText.isEmpty || isInSelectionMode {
                MailSearchResultHeader(
                    resultCount: trimmedSearchText.isEmpty ? 0 : presentation.visibleItems.count,
                    isSearching: searchProgress.isSearching,
                    selection: isInSelectionMode ? selectionToolbar : nil
                )
            }
            #endif
            #if os(macOS)
            if !trimmedSearchText.isEmpty {
                unifiedSearchExecutionBar(resultCount: presentation.visibleItems.count)
            }
            if !navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               searchProgress.hasPartialResults {
                MailSearchStatusView(
                    progress: searchProgress,
                    checksAttachments: MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                        queries: activeAttachmentSearchQueries,
                        isLoading: searchProgress.isSearching
                    ),
                    leadingInset: MessageListRow.textColumnLeadingInset(
                        isInSelectionMode: navigation.isInSelectionMode,
                        showAvatar: showSenderAvatars,
                        textSize: mailboxTextSize,
                        density: mailboxListDensity
                    )
                ) {
                    Task { await reloadVisibleItems() }
                }
            }
            #endif
            Group {
                if items.isEmpty, !isLoading, !networkMonitor.isOnline, navigation.searchText.isEmpty,
                   let offline = MessageListPresentation.unavailableStatus(isOnline: false, incomplete: true, paused: false) {
                    MessageListEmptyStateView(status: offline)
                } else if let errorMessage {
                    MessageListEmptyStateView(
                        status: MessageListPresentation.errorStatus(errorMessage, isSearching: !navigation.searchText.isEmpty)
                    ) {
                        Task { await reloadVisibleItems() }
                    }
                } else if isLoading, items.isEmpty {
                    BrevSkeletonList(rowCount: 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if presentation.visibleItems.isEmpty {
                    VStack(spacing: BrevSpacing.md) {
                        MessageListEmptyStateView(
                            status: MessageListPresentation.emptyStatus(
                                searchText: navigation.searchText,
                                filtersActive: navigation.mailboxFilter != (smartView?.query ?? .none),
                                smartView: smartView,
                                isSavedSearch: savedSearchTitle != nil
                            )
                        ) {
                            navigation.searchText = ""
                            // On a smart view its saved query is the baseline, so
                            // clearing restores it rather than wiping the view.
                            navigation.mailboxFilter = smartView?.query ?? .none
                        }
                        olderMessagesFooter
                    }
                } else {
                    scrollingList(presentation)
                    #if os(macOS)
                        // The List's AppKit backing never joins the key loop, so
                        // the focus machinery lives on this wrapping container —
                        // the same contract MessageListView uses: Tab-reachable,
                        // with arrow input claiming the keyboard session.
                        .focusSection()
                        .focusable()
                        .focused($listKeyboardFocus)
                        .mailPaneFocus(listKeyboardFocus, navigation: navigation)
                        .modifier(MailSingleKeyShortcutModifier(focused: listKeyboardFocus, perform: performSingleKeyShortcut))
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            listKeyboardFocus = true
                            selectAdjacentItem(forward: press.key == .downArrow)
                            return .handled
                        }
                        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                            handleThreadDisclosureKey(press)
                        }
                        .onKeyPress(.return) {
                            listKeyboardFocus = true
                            activateSelectedItemFromKeyboard()
                            return .handled
                        }
                        .onChange(of: navigation.messageListFocusRequestID, initial: true) { _, _ in
                            // Mailbox activation from the sidebar (Return / → on
                            // a leaf, or a click) hands the keyboard to this list,
                            // even when the list mounts or finishes loading after
                            // the request fired. Guard on `isUnifiedInboxSelected`
                            // so a tearing-down unified list never consumes a
                            // focus request meant for a regular folder list.
                            if navigation.isUnifiedInboxSelected, navigation.consumePendingMessageListFocusRequest() {
                                listKeyboardFocus = true
                            }
                        }
                    #endif
                }
            }
            #if os(iOS)
            .safeAreaInset(edge: .bottom, spacing: 0) { searchStatusFootnote }
            #endif
            #if os(macOS)
            .mailListHeader {
                VStack(spacing: 0) {
                    if BrevMailToolbarRuntime.usesNativeToolbar, let paneTitle {
                        MailListPaneTitle(
                            title: paneTitle, context: nil,
                            count: showsPaneUnreadCount ? unreadCount : nil,
                            fallback: showsPaneUnreadCount ? unifiedInboxUnreadCount : nil
                        )
                    }
                    if showsInboxCategoryBar {
                        InboxCategoryBar(activeCategory: $activeInboxCategory)
                    }
                }
            }
            #endif
            #if !os(iOS)
            if let folderStatsFooterPresentation = folderStatsFooterPresentation(for: presentation) {
                MessageListFolderStatsFooter(presentation: folderStatsFooterPresentation)
            }
            #endif
        }
        #if os(macOS)
        .preference(
            key: SmartViewRowsAvailable.self,
            value: (smartView != nil || savedSearchID != nil) && !presentation.visibleItems.isEmpty
        )
        #endif
        .onReceive(navigation.unifiedInboxChange) { applyWindowChange($0) }
        .onNavigationChange(of: \.lastLocalReadStateMutation, in: navigation) { mutation in
            applyLocalReadStateMutation(mutation)
        }
        .onDisappear {
            viewport.cancelRestore()
            searchWork.cancel()
            invalidatePendingSnoozeLookup()
        }
        .task(id: loadKey) {
            let scope = "\(listScope)|\(navigation.searchText)|\(navigation.searchExecution)|\(effectiveSearchScope.rawValue)"
            let changedScope = requestedScope != scope
            if changedScope { loadOwnership.invalidate() }
            guard !isWorkBlocked, !isMutating else { return }
            let request = loadOwnership.begin()
            if changedScope {
                viewport.reset()
                requestedScope = scope
                if !selectedItemIDs.isEmpty || !navigation.bulkSelection.isEmpty {
                    navigation.endSelection()
                }
                selectedItemIDs.removeAll()
            }
            reconcileSearchExecutionWithVisibleSources()
            followUpReminderIndex = FollowUpReminderIndex(settings: .load())
            if !trimmedSearchText.isEmpty {
                guard await loadOwnership.debounceSearch(request) else { return }
            }
            guard loadOwnership.accepts(request) else { return }
            activeSearchRequest = nil
            await reloadVisibleItems()
        }
        .task(id: snoozeWakeScheduleRevision) {
            await refreshAtNextSnoozeWake()
        }
        .onAppear { refreshPinnedMessageIDSet() }
        #if os(macOS)
            .onReceive(navigation.unifiedReaderStep) { forward in
                selectAdjacentItem(forward: forward, claimsKeyboardFocus: false)
            }
        #endif
            .onDisappear {
                invalidatePendingSnoozeLookup()
                loadOwnership.invalidate()
                activeSearchRequest = nil
                isLoading = false
                isLoadingMore = false
            }
            .onChange(of: listScope) {
                expandedThreadKeys.removeAll()
                collapsedDateSectionIDs.removeAll()
                isSearchOptionsExpanded = false
            }
            .onChange(of: sourceSections.map(\.id)) {
                invalidatePendingSnoozeLookup()
                triageViewportTracker.reset()
                snoozeWakeScheduleRevision += 1
            }
            .onChange(of: pinnedMessageIDsRaw) { refreshPinnedMessageIDSet() }
            .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in
                followUpReminderIndex = FollowUpReminderIndex(settings: .load())
                if smartView?.id == MailboxSmartView.waiting.id {
                    Task { await reload() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevNoReplyFollowUpCacheDidChange)) { _ in
                if smartView?.id == MailboxSmartView.waiting.id {
                    Task { await reload() }
                }
            }
            .onChange(of: searchCapabilityKey) {
                reconcileSearchExecutionWithVisibleSources()
            }
    }

    /// The list with what it can ask. Kept apart from the list, or the
    /// expression gets too long for older compilers.
    private var contentWithQuestions: some View {
        workflowObservedContent
            .deleteMailAlert(
                isPresented: isDeleteUnifiedItemAlertPresented,
                item: pendingDeleteItem,
                confirmation: { deleteConfirmation(for: [$0]) },
                onDelete: { item in
                    performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                    Task { await delete([item], confirmedPermanent: true) }
                }
            )
            .deleteMailAlert(
                isPresented: $isBulkPermanentDeletePresented,
                item: isBulkPermanentDeletePresented ? deleteConfirmation(for: bulkTargetItems) : nil,
                confirmation: { $0 },
                onDelete: { _ in deleteSelectionForGood() }
            )
            .blockSenderAlert(
                isPresented: isBlockSenderAlertPresented,
                item: pendingBlockSenderItem,
                address: \.header.from.email,
                onBlock: { item in
                    // Dismissal clears the pending item before an asynchronous action can read it.
                    performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                    Task { await blockSender(for: item) }
                }
            )
            .accountPermissionPrompt($blockSenderPermission) {
                guard let item = blockSenderRetryItem else { return }
                blockSenderRetryItem = nil
                await blockSender(for: item, afterGrant: true)
            }
            .sheet(isPresented: isUnifiedSnoozePickerPresented) {
                if let item = pendingSnoozeItems.first {
                    SnoozePickerView(
                        header: item.header,
                        sourceID: item.sourceID,
                        onConfirm: { wakeAt in
                            snoozePendingItems(until: wakeAt)
                        },
                        onCancel: {
                            pendingSnoozeItems = []
                        }
                    )
                    .brevSheetAppearance(theme)
                }
            }
    }

    private var isUnifiedSnoozePickerPresented: Binding<Bool> {
        Binding(
            get: { !pendingSnoozeItems.isEmpty },
            set: { isPresented in
                if !isPresented { pendingSnoozeItems = [] }
            }
        )
    }

    private var isBlockSenderAlertPresented: Binding<Bool> {
        Binding(
            get: { pendingBlockSenderItemID != nil },
            set: { isPresented in
                if !isPresented { pendingBlockSenderItemID = nil }
            }
        )
    }

    private var pendingBlockSenderItem: UnifiedInboxItem? {
        guard let pendingBlockSenderItemID else { return nil }
        return items.first(where: { $0.id == pendingBlockSenderItemID })
    }

    private var isDeleteUnifiedItemAlertPresented: Binding<Bool> {
        Binding(
            get: { pendingDeleteItemID != nil },
            set: { isPresented in
                if !isPresented {
                    pendingDeleteItemID = nil
                }
            }
        )
    }

    private var pendingDeleteItem: UnifiedInboxItem? {
        guard let pendingDeleteItemID else { return nil }
        return items.first(where: { $0.id == pendingDeleteItemID })
    }

    private var supportsRowExport: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Blocks the item's sender through its own backend (`blockSender` is a
    /// capability, so the menu only surfaces this when advertised). On success
    /// the item leaves the list like a junk move.
    private func blockSender(for item: UnifiedInboxItem, afterGrant: Bool = false) async {
        await performMutation([item], removeFromList: true) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            do {
                try await backend.blockSender(email: item.header.from.email, sourceID: sourceID)
            } catch {
                if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                    blockSenderRetryItem = item
                    blockSenderPermission = requirement
                }
                throw error
            }
        } optimisticUpdate: { _ in }
    }

    private struct LoadKey: Equatable {
        let context: String
        let savedQuery: SmartMailbox.SavedQuery?
        let workflowSnoozes: [LocalMessageSnooze]
        let sourceRevision: Int?
    }

    private var effectiveSearchScope: SearchScope {
        isCrossAccountFolderSearch ? navigation.searchScope : .all
    }

    private var loadKey: LoadKey {
        let isSnoozed = smartView?.workflowMode == .snoozed
        return LoadKey(
            context: "\(reloadKey)|\(navigation.searchText)|\(navigation.searchExecution)|\(effectiveSearchScope.rawValue)|\(navigation.reloadRequestID)|\(isWorkBlocked)|\(isMutating)",
            savedQuery: savedSearchQuery,
            workflowSnoozes: isSnoozed ? freshWorkflowState().snoozes : [],
            sourceRevision: isSnoozed ? sourceSectionsRevisionProvider?() : nil
        )
    }

    // A mailbox count refresh must reload data without changing the visible scope.
    private var reloadKey: String { "\(listScope):\(sourceSectionsRevision)" }

    private var listScope: String {
        let sourceKey = sourceSections
            .map { "\($0.id.accountID):\($0.id.mailboxID)" }
            .joined(separator: "|")
        let surface = isCrossAccountFolderSearch ? "cross-account-search" : (savedSearchID ?? smartView?.id ?? "unified")
        return "\(surface):\(sourceKey)"
    }

    private var searchCapabilityKey: String {
        UnifiedInboxSearchPolicy.capabilityKey(
            from: sourceSections,
            capabilities: { sourceID in
                backend(for: sourceID)?.capabilities ?? []
            }
        )
    }

    private func presentationSnapshotKey(now: Date) -> UnifiedInboxPresentationSnapshotCache.Key {
        let temporalInvalidationKey = temporalInvalidationTracker.key(
            items: items,
            filter: navigation.mailboxFilter,
            workflowMode: workflowVisibilityMode,
            workflowState: localMessageWorkflowState,
            now: now
        )
        return UnifiedInboxPresentationSnapshotCache.Key(
            pinnedMessageIDsRaw: pinnedMessageIDsRaw,
            groupByDate: groupByDate,
            collapsedDateSectionIDs: collapsedDateSectionIDs,
            groupByThread: groupByThread,
            activeInboxCategory: activeInboxCategory,
            inboxClassificationModeRaw: inboxClassificationModeRaw,
            inboxCategoryOverrideRevision: inboxCategoryOverrideRevision,
            workflowVisibilityMode: workflowVisibilityMode,
            workflowState: localMessageWorkflowState,
            mailboxFilter: navigation.mailboxFilter,
            savedSearchText: savedSearchQuery == nil ? "" : navigation.searchText,
            savedSearchQuery: savedSearchQuery,
            mailboxSortOrder: mailboxSortOrder,
            snoozeWakePromotionEligible: snoozeWakePromotionEligible,
            temporalInvalidationKey: temporalInvalidationKey,
            calendarDay: calendar.startOfDay(for: now),
            calendarIdentifier: calendar.identifier,
            calendarTimeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: locale.identifier
        )
    }

    private var presentationSnapshot: UnifiedInboxPresentationSnapshot {
        _ = inboxCategoryOverrideRevision
        let now = Date()
        let key = presentationSnapshotKey(now: now)
        return presentationSnapshotCache.snapshot(for: key, items: items) {
            let interval = MailUIPerformanceDiagnostics.beginInterval("Unified Inbox Presentation Build")
            defer { MailUIPerformanceDiagnostics.endInterval(interval) }
            let pinnedMessageIDs = UnifiedInboxPresentationSnapshot.pinnedMessageIDs(from: pinnedMessageIDsRaw)
            let listed = makeVisibleItems(
                pinnedMessageIDs: pinnedMessageIDs,
                now: now,
                calendar: calendar
            )
            return UnifiedInboxPresentationSnapshot(
                visibleItems: listed.items,
                pinnedMessageIDs: pinnedMessageIDs,
                groupByDate: groupByDate,
                collapsedDateSectionIDs: collapsedDateSectionIDs,
                referenceDate: now,
                calendar: calendar,
                threadCounts: listed.threadCounts,
                sourceItems: items,
                eligibleItems: listed.ungroupedItems,
                effectiveDateOverrides: listed.dateOverrides,
                displayDateOverrides: listed.rowDateOverrides
            )
        }
    }

    /// Whether the account behind `sourceID` can expand a thread. Unified
    /// lists mix accounts, so this is resolved per row's source.
    private func isThreadedSource(_ sourceID: MailSourceID) -> Bool {
        backend(for: sourceID)?.groupsMessagesIntoThreads ?? false
    }

    private func makeVisibleItems(
        pinnedMessageIDs: Set<MessageHeader.ID>,
        now: Date,
        calendar: Calendar
    ) -> (
        items: [UnifiedInboxItem],
        ungroupedItems: [UnifiedInboxItem],
        threadCounts: [String: Int],
        dateOverrides: [SourceMessageID: Date],
        rowDateOverrides: [SourceMessageID: Date]
    ) {
        let workflowVisible = LocalMessageWorkflowVisibilityPolicy.items(
            items,
            candidates: smartView?.workflowMode == .snoozed ? snoozedCacheCandidates : nil,
            mode: workflowVisibilityMode,
            state: localMessageWorkflowState,
            now: now,
            projection: workflowConversationProjection
        )
        let categorized = InboxClassificationVisibilityPolicy.items(
            workflowVisible,
            selectedCategory: showsInboxCategoryBar ? activeInboxCategory : .all,
            settings: inboxClassificationSettings,
            overrideStore: inboxCategoryOverrideStore
        )
        let plan = savedSearchQuery == nil ? nil : NaturalLanguageSearchPlanner.plan(
            for: navigation.searchText, execution: .cacheOnly, now: now, calendar: calendar
        )
        let folderIDs = plan?.folderPhrase.map { phrase in
            Dictionary(uniqueKeysWithValues: sourceSections.map { section in
                (section.id, Set(section.folders.filter { $0.role == phrase.role }.map(\.id)))
            })
        }
        // For PDF refinement the cache search already applied the text and attachment predicates.
        var refinement = plan?.query
        if plan?.searchesCachedPDFs == true {
            refinement?.text = ""
            if refinement?.hasAttachments == true { refinement?.hasAttachments = nil }
        }
        let filter = navigation.mailboxFilter
        let filtered: [UnifiedInboxItem]
        // An explicit empty source set matches nothing, even though isActive is false.
        if !filter.isActive, filter.sourceIDs == nil, savedSearchQuery == nil {
            filtered = categorized
        } else {
            filtered = categorized.filter { item in
                guard filter.matches(item, now: now, calendar: calendar) else { return false }
                guard savedSearchQuery?.matches(
                    item.header,
                    sourceID: item.sourceID,
                    folderRole: item.folder.role,
                    folderIDs: item.folderMembershipIDs,
                    now: now,
                    calendar: calendar
                ) ?? true else { return false }
                if let folderIDs {
                    let memberships = item.folderMembershipIDs ?? [item.folder.id]
                    guard let requested = folderIDs[item.sourceID], !requested.isDisjoint(with: memberships)
                    else { return false }
                }
                return refinement?.matches(item.header) ?? true
            }
        }
        let threadedSourceIDs = Set(sourceSections.compactMap { section in
            backend(for: section.id)?.groupsMessagesIntoThreads == true ? section.id : nil
        })
        let promotesSnoozes = snoozeWakePromotionEligible && !localMessageWorkflowState.snoozes.isEmpty
        let dateOverrides = promotesSnoozes
            ? MessageListSnoozeWakePolicy.effectiveDateOverrides(
                for: items.map { item in
                    MessageListSnoozeWakeEntry(
                        sourceMessageID: SourceMessageID(sourceID: item.sourceID, messageID: item.header.id),
                        headerDate: item.header.date,
                        threadID: groupByThread && threadedSourceIDs.contains(item.sourceID)
                            ? item.header.threadID
                            : nil,
                        header: item.header
                    )
                },
                snoozes: localMessageWorkflowState.snoozes,
                now: now,
                projection: workflowConversationProjection
            )
            : [:]
        let sorted = MessageListSortPolicy.sortedItems(
            filtered,
            by: mailboxSortOrder,
            pinnedIDs: pinnedMessageIDs,
            dateOverrides: dateOverrides
        )
        guard groupByThread else { return (sorted, sorted, [:], dateOverrides, dateOverrides) }
        let threadCounts = UnifiedInboxThreadGrouping.counts(
            for: sorted,
            isThreadedSource: isThreadedSource
        )
        let collapsedRows = UnifiedInboxThreadGrouping.sortedParents(
            from: sorted,
            counts: threadCounts,
            by: mailboxSortOrder,
            pinnedIDs: pinnedMessageIDs,
            effectiveDateOverrides: dateOverrides
        )
        // Reader navigation keeps each message ungrouped with per-message snooze
        // wake dates. Only re-sort when promotion is active in a grouped inbox.
        let ungroupedItems: [UnifiedInboxItem]
        if promotesSnoozes {
            let ungroupedDateOverrides = MessageListSnoozeWakePolicy.effectiveDateOverrides(
                for: items.map { item in
                    MessageListSnoozeWakeEntry(
                        sourceMessageID: SourceMessageID(sourceID: item.sourceID, messageID: item.header.id),
                        headerDate: item.header.date,
                        threadID: nil,
                        header: item.header
                    )
                },
                snoozes: localMessageWorkflowState.snoozes,
                now: now,
                projection: workflowConversationProjection
            )
            ungroupedItems = MessageListSortPolicy.sortedItems(
                filtered,
                by: mailboxSortOrder,
                pinnedIDs: pinnedMessageIDs,
                dateOverrides: ungroupedDateOverrides
            )
        } else {
            ungroupedItems = sorted
        }
        return (collapsedRows.items, ungroupedItems, threadCounts, dateOverrides, collapsedRows.dateOverrides)
    }

    // MARK: - Date grouping

    private func scrollingList(_ presentation: UnifiedInboxPresentationSnapshot) -> some View {
        let signInCodeSettings = signInCodeSettings
        let accountDotColorsBySourceID = makeAccountDotColorsBySourceID()
        let window: MessageListWindow<UnifiedInboxDateSection, UnifiedInboxItem> = MessageListWindow(
            rows: presentation.visibleItems, sections: presentation.dateSections,
            members: \.visibleItems, start: viewport.start,
            position: collapsedDateSectionIDs.isEmpty && presentation.pinnedItemCount == 0 ? presentation.visibleIndex(for:) : nil
        )
        // Capture the revision and the slice together, before the reader updates.
        let viewportRevision = viewport.revision
        // The stage sits outside the List, so rows keep their structural identity.
        return MailRenderStage {
            ScrollViewReader { proxy in
                List {
                    if window.hasNewer {
                        MessageListWindowEdge(newer: true) { viewport.move(to: window.start(movingForward: false)) }
                    }
                    if groupByDate {
                        ForEach(window.groups) { group in
                            dateSectionHeaderRow(group.section, sections: presentation.dateSections)
                            messageRows(
                                group.rows, presentation: presentation,
                                accountDotColorsBySourceID: accountDotColorsBySourceID,
                                signInCodeSettings: signInCodeSettings
                            )
                        }
                    } else {
                        messageRows(
                            window.rows, presentation: presentation,
                            accountDotColorsBySourceID: accountDotColorsBySourceID,
                            signInCodeSettings: signInCodeSettings
                        )
                    }
                    if window.hasOlder {
                        MessageListWindowEdge(newer: false) { viewport.move(to: window.start(movingForward: true)) }
                    } else {
                        olderMessagesFooter
                            .listRowSeparator(.hidden)
                            .messageListThemedRowBackground()
                    }
                }
                .onChange(of: viewportRevision, initial: true) { viewport.restore(proxy: proxy, in: window) }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Keep a realistic row-height floor for date headers (~26 pt)
                // so NSTableView does not collapse row estimation to 1 pt.
                .environment(\.defaultMinListRowHeight, 26)
                #if os(macOS)
                    .scrollClipDisabled()
                #endif
                    .refreshable { await pullToRefresh() }
                    .brevIOSSoftScrollEdge()
                    .brevBottomControls {
                        #if os(iOS)
                        if isInSelectionMode { selectionActionBar }
                        #endif
                    }
                    // A selection step re-renders the two rows whose flags
                    // change, not this list (#269).
                    .modifier(selectionTracking(presentation, window: window, proxy: proxy))
            }
        }
    }

    private func selectionTracking(
        _ presentation: UnifiedInboxPresentationSnapshot,
        window: MessageListWindow<UnifiedInboxDateSection, UnifiedInboxItem>,
        proxy: ScrollViewProxy
    ) -> ListRowSelectionTracking<String> {
        ListRowSelectionTracking(
            navigation: navigation,
            selection: rowSelection,
            resolveRowID: { messageID, sourceID in
                presentation.selectedRowID(
                    selectedMessageID: messageID, selectedSourceID: sourceID,
                    expandedThreadIDs: expandedThreadKeys
                )
            },
            onChange: { old, new in
                #if os(macOS)
                guard rowSelection.shouldReveal(from: old, to: new),
                      let selectedRowID = new.rowID else { return }
                let parent = presentation.selectedRowID(
                    selectedMessageID: new.messageID, selectedSourceID: new.sourceID,
                    expandedThreadIDs: []
                )
                viewport.reveal(selectedRowID, parent: parent, in: window, proxy: proxy)
                #endif
            }
        )
    }

    private func dateSectionHeaderRow(
        _ section: UnifiedInboxDateSection, sections: [UnifiedInboxDateSection]
    ) -> some View {
        let first = sections.first?.id == section.id
        return MessageListDateSectionHeader(
            title: section.title,
            count: section.totalCount,
            isCollapsed: section.isCollapsed,
            isCollapsible: dateSectionsAreCollapsible,
            allCollapsed: first && sections.allSatisfy(\.isCollapsed),
            onToggleAll: first && sections.count > 1 ? {
                collapsedDateSectionIDs = MessageListSectionVisibility.togglingAll(
                    sections.map(\.id), collapsed: collapsedDateSectionIDs
                )
                if !collapsedDateSectionIDs.isEmpty {
                    subtractSelection(selectedItemIDs)
                }
            } : nil,
            onToggle: { toggleDateSection(section.id) }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .messageListThemedRowBackground()
    }

    private var dateSectionsAreCollapsible: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var rowSeparatorVisibility: Visibility {
        #if os(iOS)
        return .visible
        #else
        return .hidden
        #endif
    }

    private func toggleDateSection(_ sectionID: MessageListDateSection.ID) {
        if collapsedDateSectionIDs.contains(sectionID) {
            collapsedDateSectionIDs.remove(sectionID)
        } else {
            collapsedDateSectionIDs.insert(sectionID)
            #if os(macOS)
            if !selectedItemIDs.isEmpty {
                let visible = presentationSnapshot.keyboardOrder(expandedThreadKeys: expandedThreadKeys)
                subtractSelection(selectedItemIDs.filter { visible.item(for: $0) == nil })
            }
            #endif
        }
    }

    private var workflowVisibilityMode: LocalMessageWorkflowVisibilityMode {
        if let smartView {
            return smartView.workflowMode
        }
        // A saved search should surface every match, including snoozed/done.
        if savedSearchQuery != nil {
            return .search
        }
        return trimmedSearchText.isEmpty ? .active : .search
    }

    private var snoozeWakePromotionEligible: Bool {
        MessageListSnoozeWakePolicy.shouldPromoteInboxWake(
            isInbox: navigation.isUnifiedInboxSelected,
            isNewestFirst: mailboxSortOrder == .newestFirst,
            hasActiveSearch: !trimmedSearchText.isEmpty,
            isSmartView: smartView != nil,
            isSavedSearch: savedSearchID != nil || savedSearchTitle != nil || savedSearchQuery != nil
        )
    }

    private func refreshAtNextSnoozeWake() async {
        let now = Date()
        guard let wakeAt = MessageListSnoozeWakePolicy.nearestWakeDate(
            in: localMessageWorkflowState.snoozes,
            sourceIDs: Set(sourceSections.map(\.id)),
            after: now
        ) else { return }
        do {
            try await Task.sleep(
                nanoseconds: MessageListSnoozeWakePolicy.sleepNanoseconds(until: wakeAt, now: now)
            )
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        await appendExpiredInboxWakeCandidates()
        guard !Task.isCancelled else { return }
        reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: navigation.selectedMessageID != nil)
        snoozeWakeScheduleRevision += 1
    }

    private func loadExpiredInboxWakeCandidates(
        section: MailSourceSection,
        inboxFolder: Folder,
        backend: any MailBackend,
        loadedHeaders: [MessageHeader],
        snoozes: [LocalMessageSnooze],
        now: Date,
        isEligible: Bool,
        isCurrent: @MainActor () -> Bool
    ) async throws -> [MessageHeader] {
        try await LocalMessageWorkflowConversationCache.loadExpiredInboxWakeCandidates(
            backend: backend,
            sourceID: section.id,
            inboxFolder: inboxFolder,
            folders: section.folders,
            loadedHeaders: loadedHeaders,
            snoozes: snoozes,
            now: now,
            isEligible: isEligible && backend.extendedCapabilities.contains(.cachedMessageHeaders),
            isCurrent: isCurrent
        )
    }

    private func acceptsInboxWakeCandidateLoad(
        request: UUID,
        revision: Int,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderIDs: Set<Folder.ID>,
        sourceRevision: Int?
    ) -> Bool {
        guard !Task.isCancelled,
              snoozeWakeScheduleRevision == revision,
              snoozeWakePromotionEligible else { return false }
        return acceptsSnoozedCacheLoad(
            request: request,
            sourceID: sourceID,
            backendIdentity: backendIdentity,
            folderIDs: folderIDs,
            sourceRevision: sourceRevision
        )
    }

    private func acceptsInboxPageLoad(
        request: UUID,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderIDs: Set<Folder.ID>,
        sourceRevision: Int?
    ) -> Bool {
        acceptsSnoozedCacheLoad(
            request: request,
            sourceID: sourceID,
            backendIdentity: backendIdentity,
            folderIDs: folderIDs,
            sourceRevision: sourceRevision
        )
    }

    private func appendExpiredInboxWakeCandidates() async {
        guard snoozeWakePromotionEligible else { return }
        let request = loadOwnership.current
        let revision = snoozeWakeScheduleRevision
        let sourceRevision = sourceSectionsRevisionProvider?()
        let state = freshWorkflowState()
        let now = Date()
        let liveBackends = currentBackendsProvider?() ?? backends

        for section in sourceSections {
            guard loadOwnership.current == request else { return }
            guard let inbox = section.folders.first(where: { $0.role == .inbox }),
                  let backend = liveBackends.first(where: { $0.account.id == section.id.accountID }) else { continue }
            let backendIdentity = ObjectIdentifier(backend)
            let folderIDs = Set(section.folders.map(\.id))
            let loadedHeaders = items.filter { $0.sourceID == section.id }.map(\.header)
            do {
                let wakeCandidates = try await loadExpiredInboxWakeCandidates(
                    section: section,
                    inboxFolder: inbox,
                    backend: backend,
                    loadedHeaders: loadedHeaders,
                    snoozes: state.snoozes,
                    now: now,
                    isEligible: snoozeWakePromotionEligible,
                    isCurrent: {
                        acceptsInboxWakeCandidateLoad(
                            request: request,
                            revision: revision,
                            sourceID: section.id,
                            backendIdentity: backendIdentity,
                            folderIDs: folderIDs,
                            sourceRevision: sourceRevision
                        )
                    }
                )
                guard acceptsInboxWakeCandidateLoad(
                    request: request,
                    revision: revision,
                    sourceID: section.id,
                    backendIdentity: backendIdentity,
                    folderIDs: folderIDs,
                    sourceRevision: sourceRevision
                ) else { return }
                let existingIDs = Set(items.filter { $0.sourceID == section.id }.map { $0.header.id })
                items.append(contentsOf: wakeCandidates.filter { !existingIDs.contains($0.id) }.map {
                    UnifiedInboxItem(
                        sourceID: section.id,
                        folder: inbox,
                        header: $0,
                        sourceTitle: section.title,
                        sourceSubtitle: section.subtitle,
                        archiveFolder: MailArchiveFolderPolicy.resolve(
                            in: section.folders,
                            capabilities: backend.capabilities
                        )
                    )
                })
            } catch is CancellationError {
                return
            } catch {
                guard acceptsInboxWakeCandidateLoad(
                    request: request,
                    revision: revision,
                    sourceID: section.id,
                    backendIdentity: backendIdentity,
                    folderIDs: folderIDs,
                    sourceRevision: sourceRevision
                ) else { return }
                if items.isEmpty {
                    errorMessage = MessageListPresentation.errorReason(for: error)
                } else {
                    partialLoadErrorStatus = MessageListPresentation.partialLoadErrorStatus(for: error)
                }
            }
        }
        items = UnifiedInboxPagination.sortedItems(items)
    }

    private var mailboxTextSize: MailboxTextSize {
        MailboxTextSize(rawValue: textSizeRaw) ?? .medium
    }

    private var mailboxListDensity: MailboxListDensity {
        MailboxListDensity(rawValue: listDensityRaw) ?? .comfortable
    }

    private var mailboxPreviewLineCount: MailboxPreviewLineCount {
        MailboxPreviewLineCount(rawValue: previewLineCountRaw) ?? .platformDefault
    }

    private var mailboxSortOrder: MailboxSortOrder {
        MailboxSortOrder(rawValue: sortOrderRaw) ?? .newestFirst
    }

    private var inboxClassificationSettings: InboxClassificationSettings {
        InboxClassificationSettings(
            mode: InboxClassificationMode(rawValue: inboxClassificationModeRaw) ?? .off
        )
    }

    private var showsInboxCategoryBar: Bool {
        inboxClassificationSettings.mode == .categories && smartView == nil && !isCrossAccountFolderSearch
    }

    private var mailboxFolderStatsDetail: MailboxFolderStatsDetail {
        MailboxFolderStatsDetail(rawValue: folderStatsDetailRaw) ?? .compact
    }

    private var pinnedMessageIDs: Set<MessageHeader.ID> {
        pinnedMessageIDSet
    }

    private var selectedItems: [UnifiedInboxItem] {
        items.filter { selectedItemIDs.contains($0.id) }
    }

    /// The checked messages, with the older ones of each closed conversation. Snooze and Done find
    /// the rest of a conversation themselves and use `selectedItems`.
    private var bulkTargetItems: [UnifiedInboxItem] {
        guard !selectedItemIDs.isEmpty else { return [] }
        let ids = presentationSnapshot.bulkTargetIDs(for: selectedItemIDs, expandedThreadKeys: expandedThreadKeys)
        return items.filter { ids.contains($0.id) }
    }

    private var showsPaneUnreadCount: Bool {
        smartView == nil && savedSearchTitle == nil && !isCrossAccountFolderSearch
    }

    private var listSelectionIsFocused: Bool {
        #if os(macOS)
        listKeyboardFocus
        #else
        true
        #endif
    }

    private func folderStatsFooterPresentation(
        for presentation: UnifiedInboxPresentationSnapshot
    ) -> MessageListFolderStatsFooterPresentation? {
        guard showFolderStats else { return nil }
        // Smart views and saved searches are scoped lists, not inboxes —
        // counting the unified inbox's totals against them reports mail the
        // view can never show. Their scope is the view's own matching items.
        let isScopedView = savedSearchTitle != nil || smartView != nil
        let isConstrained = isScopedView
            ? (navigation.mailboxFilter != (smartView?.query ?? .none) || !trimmedSearchText.isEmpty)
            : (navigation.mailboxFilter.isActive || !trimmedSearchText.isEmpty)
        return MessageListPresentation.folderStatsFooter(
            MessageListFolderStats(
                folderName: savedSearchTitle ?? smartView?.title
                    ?? String(localized: "All Inboxes", bundle: .module),
                totalCount: isScopedView
                    ? max(presentation.visibleItems.count, isConstrained ? items.count : 0)
                    : max(unifiedInboxTotalCount, items.count),
                // Unread/pinned tallies come from the cached snapshot's
                // single source pass — identical to the old per-render
                // filters over `items`. On an unconstrained scoped view the
                // footer describes the view itself, so unread must be
                // tallied over the visible items, not all loaded items.
                unreadCount: isScopedView && !isConstrained
                    ? presentation.visibleItems.reduce(into: 0) { $0 += $1.header.isRead ? 0 : 1 }
                    : max(
                        (showsPaneUnreadCount ? unreadCount?.value : nil) ?? unifiedInboxUnreadCount,
                        presentation.unreadItemCount
                    ),
                loadedCount: items.count,
                visibleCount: presentation.visibleItems.count,
                pinnedCount: presentation.pinnedItemCount,
                isThreaded: false,
                isConstrained: isConstrained
            ),
            detail: mailboxFolderStatsDetail
        )
    }

    private var unifiedInboxTotalCount: Int {
        sourceSections.reduce(into: 0) { count, section in
            count += section.folders.first { $0.role == .inbox }?.totalCount ?? 0
        }
    }

    private var unifiedInboxUnreadCount: Int {
        sourceSections.reduce(into: 0) { count, section in
            count += section.folders.first { $0.role == .inbox }?.unreadCount ?? 0
        }
    }

    private var trimmedSearchText: String {
        navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var naturalLanguageSearchChips: [NaturalLanguageSearchChip] {
        if savedSearchQuery != nil {
            return searchChipsCache.chips(
                text: trimmedSearchText,
                isSavedSearch: true,
                inboxFolderID: nil,
                execution: navigation.searchExecution,
                calendar: calendar
            )
        }
        guard !trimmedSearchText.isEmpty else { return [] }
        return searchChipsCache.chips(
            text: trimmedSearchText,
            isSavedSearch: false,
            searchAllFolders: isCrossAccountFolderSearch,
            inboxFolderID: isCrossAccountFolderSearch
                ? nil
                : sourceSections.first?.folders.first(where: { $0.role == .inbox })?.id,
            execution: navigation.searchExecution,
            searchScope: effectiveSearchScope,
            calendar: calendar
        )
    }

    private func removeSearchChip(_ chip: NaturalLanguageSearchChip) {
        navigation.searchText = NaturalLanguageSearchChipEditing.removing(
            chip,
            from: navigation.searchText
        )
    }

    private var hasNonDefaultUnifiedSearchOptions: Bool {
        navigation.hasUserSelectedSearchExecution || !naturalLanguageSearchChips.isEmpty
    }

    private var unifiedSearchOptionsSummary: String {
        var parts: [String] = [navigation.searchExecution.messageListTitle]
        if !naturalLanguageSearchChips.isEmpty {
            parts.append(String(localized: "\(naturalLanguageSearchChips.count) filters", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }

    private var isWaitingSmartView: Bool {
        smartView?.id == MailboxSmartView.waiting.id
    }

    private var unifiedSearchExecutionSelection: Binding<SearchExecution> {
        if isWaitingSmartView {
            return .constant(.cacheOnly)
        }
        return Binding {
            navigation.searchExecution
        } set: { newValue in
            navigation.hasUserSelectedSearchExecution = true
            navigation.searchExecution = newValue
        }
    }

    #if os(iOS)
    /// The single status line under the results; present only while the search has
    /// something worth saying (see `MailSearchFooterPolicy`).
    @ViewBuilder
    private var searchStatusFootnote: some View {
        let checksAttachments = MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
            queries: activeAttachmentSearchQueries,
            isLoading: searchProgress.isSearching
        )
        if !trimmedSearchText.isEmpty,
           searchProgress.request != nil,
           MailSearchFooterPolicy.shouldShow(
               progress: searchProgress,
               execution: navigation.searchExecution,
               checksAttachments: checksAttachments
           ) {
            MailSearchStatusView(progress: searchProgress, checksAttachments: checksAttachments) {
                Task { await reloadVisibleItems() }
            }
        }
    }
    #endif

    private var crossAccountFolderScopeSelection: Binding<Bool> {
        Binding {
            navigation.searchAllMailboxes
        } set: { newValue in
            navigation.setSearchAllMailboxes(newValue)
        }
    }

    private func unifiedSearchExecutionBar(resultCount: Int) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            MailSearchOptionsBar(
                execution: unifiedSearchExecutionSelection,
                availableExecutions: availableSearchExecutions,
                folderScope: isCrossAccountFolderSearch ? crossAccountFolderScopeSelection : nil,
                fieldScope: isCrossAccountFolderSearch ? $navigation.searchFieldScope : nil,
                isUnifiedInbox: navigation.isUnifiedInboxSelected,
                resultCount: resultCount,
                isSearching: searchProgress.isSearching || isLoading
            )
            if !naturalLanguageSearchChips.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: BrevSpacing.xs) {
                        NaturalLanguageSearchChipStrip(chips: naturalLanguageSearchChips, onRemove: removeSearchChip)
                    }
                }
                #if os(iOS)
                .frame(height: 44)
                #else
                .frame(height: 28)
                #endif
                .scrollIndicators(.hidden)
                .padding(.horizontal, BrevSpacing.md)
            }
        }
    }

    private var isMutationActionBlocked: Bool {
        isMutating || isWorkBlocked || isMutationWorkBlocked || undoQueue?.isUndoing == true
    }

    private var availableSearchExecutions: [SearchExecution] {
        if savedSearchQuery != nil || isWaitingSmartView { return [.cacheOnly] }
        return UnifiedInboxSearchPolicy.availableExecutions(from: sourceSections) { sourceID in
            backend(for: sourceID)?.capabilities ?? []
        }
    }

    private func reconcileSearchExecutionWithVisibleSources() {
        if isWaitingSmartView { return }
        if savedSearchQuery != nil {
            navigation.searchExecution = .cacheOnly
            navigation.hasUserSelectedSearchExecution = false
            return
        }
        let reconciled = UnifiedInboxSearchPolicy.reconciledExecution(
            current: navigation.searchExecution,
            hasUserSelection: navigation.hasUserSelectedSearchExecution,
            from: sourceSections,
            capabilities: { sourceID in
                backend(for: sourceID)?.capabilities ?? []
            }
        )
        navigation.hasUserSelectedSearchExecution = reconciled.hasUserSelection
        if reconciled.execution != navigation.searchExecution {
            navigation.searchExecution = reconciled.execution
        }
    }

    #if os(iOS)
    /// Select All, the count and Cancel at the top while the list is in
    /// selection mode (audit L1).
    private var selectionToolbar: MailSelectionToolbar {
        let allVisible = presentationSnapshot.visibleBulkRowIDs(expandedThreadKeys: expandedThreadKeys)
        return MailSelectionToolbar(
            selectionCount: selectedItemIDs.count,
            allSelected: !allVisible.isEmpty && allVisible.isSubset(of: selectedItemIDs),
            canSelectAll: !allVisible.isEmpty,
            isDisabled: isMutationActionBlocked,
            onToggleSelectAll: {
                if allVisible.isSubset(of: selectedItemIDs) {
                    selectedItemIDs.subtract(allVisible)
                } else {
                    selectedItemIDs.formUnion(allVisible)
                }
            },
            onCancel: {
                selectedItemIDs.removeAll()
                navigation.endSelection()
            }
        )
    }

    /// Mark, Move, Archive and Delete for the selected messages.
    private var selectionActionBar: some View {
        let selected = selectedItems
        let moveSourceID = singleMoveSourceID(for: selected)
        return MailSelectionActionBar(
            selectionCount: selectedItemIDs.count,
            isDisabled: isMutationActionBlocked,
            showsArchive: true,
            // Unified rows mix sources: Archive stays visible but disables
            // unless every selected item has an archive folder.
            isArchiveEnabled: selected.allSatisfy { $0.archiveFolder != nil },
            canMove: moveSourceID != nil,
            onMove: {
                guard !blocksFiling(selected) else { return }
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .move))
                navigation.presentedSheet = .moveTo(
                    messageIDs: bulkTargetItems.map(\.header.id),
                    sourceID: moveSourceID,
                    currentFolderID: singleCurrentFolderID(for: selected)
                )
            },
            onArchive: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await bulkArchive() }
            },
            onDelete: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                Task { await bulkDelete() }
            },
            markMenu: { selectionMarkMenu(selectedItems: selected) }
        )
    }

    /// The Mark menu in the selection bar. Each action ends selection mode, as in iOS Mail.
    @ViewBuilder
    private func selectionMarkMenu(selectedItems: [UnifiedInboxItem]) -> some View {
        Button(String(localized: "Mark as Read", bundle: .module), systemImage: "envelope.open") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task {
                await bulkSetRead(true)
                selectedItemIDs.removeAll()
                navigation.endSelection()
            }
        }
        Button(String(localized: "Mark as Unread", bundle: .module), systemImage: "envelope.badge") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task {
                await bulkSetRead(false)
                selectedItemIDs.removeAll()
                navigation.endSelection()
            }
        }
        Button(String(localized: "Flag", bundle: .module), systemImage: "flag") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task {
                await bulkSetFlag(true)
                selectedItemIDs.removeAll()
                navigation.endSelection()
            }
        }
        Button(String(localized: "Unflag", bundle: .module), systemImage: "flag.slash") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task {
                await bulkSetFlag(false)
                selectedItemIDs.removeAll()
                navigation.endSelection()
            }
        }
        Button(String(localized: "Snooze…", bundle: .module), systemImage: "clock") {
            pendingSnoozeItems = selectedItems
        }
        Button(
            workflowVisibilityMode == .done
                ? String(localized: "Mark as Not Done", bundle: .module)
                : String(localized: "Mark as Done", bundle: .module),
            systemImage: "checkmark.circle"
        ) {
            if workflowVisibilityMode == .done {
                clearDone(items: selectedItems)
            } else {
                markDone(items: selectedItems)
            }
            selectedItemIDs.removeAll()
            navigation.endSelection()
        }
    }
    #endif

    #if os(macOS)
    @ViewBuilder
    private var bulkActionBar: some View {
        // Resolve the selection once per bar build instead of re-filtering
        // the whole item list on every button's enable check and action.
        let selected = selectedItems
        MailBulkActionBar(
            selectionCount: selectedItemIDs.count,
            // Unified rows mix sources: Archive stays visible but disables
            // unless every selected item has an archive folder.
            isArchiveEnabled: selected.allSatisfy { $0.archiveFolder != nil },
            isDisabled: isMutationActionBlocked,
            onMarkRead: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await bulkSetRead(true) }
            },
            onMarkUnread: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await bulkSetRead(false) }
            },
            onFlag: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await bulkSetFlag(true) }
            },
            onArchive: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await bulkArchive() }
            },
            onDelete: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                Task { await bulkDelete() }
            }
        ) {
            unifiedBulkOverflowMenu(selectedItems: selected)
        }
    }

    @ViewBuilder
    private func unifiedBulkOverflowMenu(
        selectedItems: [UnifiedInboxItem]
    ) -> some View {
        let moveSourceID = singleMoveSourceID(for: selectedItems)
        Menu {
            Button(String(localized: "Unflag", bundle: .module)) {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await bulkSetFlag(false) }
            }
            .disabled(isMutationActionBlocked)
            Button(String(localized: "Snooze…", bundle: .module)) {
                pendingSnoozeItems = selectedItems
            }
            .disabled(isMutationActionBlocked || selectedItems.isEmpty)
            Button(workflowVisibilityMode == .done
                ? String(localized: "Mark as Not Done", bundle: .module)
                : String(localized: "Mark as Done", bundle: .module)) {
                    if workflowVisibilityMode == .done {
                        clearDone(items: selectedItems)
                    } else {
                        markDone(items: selectedItems)
                    }
                }
                .disabled(isMutationActionBlocked || selectedItems.isEmpty)
            Button(String(localized: "move.menu", bundle: .module)) {
                guard !blocksFiling(selectedItems) else { return }
                navigation.presentedSheet = .moveTo(
                    messageIDs: bulkTargetItems.map(\.header.id),
                    sourceID: moveSourceID,
                    currentFolderID: singleCurrentFolderID(for: selectedItems)
                )
            }
            .disabled(isMutationActionBlocked || moveSourceID == nil)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(String(localized: "More bulk actions", bundle: .module))
        .help(String(localized: "More bulk actions", bundle: .module))
    }
    #endif

    private func messageRows(
        _ items: [UnifiedInboxItem],
        presentation: UnifiedInboxPresentationSnapshot,
        accountDotColorsBySourceID: [MailSourceID: Color],
        signInCodeSettings: SignInCodeSettings
    ) -> some View {
        InlineThreadListRows(items: items, hasExpandedThreads: !expandedThreadKeys.isEmpty) { item in
            let key = UnifiedInboxThreadGrouping.key(for: item)
            guard expandedThreadKeys.contains(key), (presentation.threadCounts[key] ?? 1) > 1 else { return [] }
            return presentation.itemsByThreadKey[key] ?? []
        } parentRow: { item in
            let key = UnifiedInboxThreadGrouping.key(for: item)
            parentMessageRow(
                for: item,
                visibleIndex: presentation.visibleIndex(for: item.id) ?? -1,
                visibleCount: presentation.visibleItems.count,
                pinnedMessageIDs: presentation.pinnedMessageIDs,
                threadKey: key,
                threadCount: presentation.threadCounts[key] ?? 1,
                accountDotColor: accountDotColorsBySourceID[item.sourceID],
                signInCodeSettings: signInCodeSettings
            )
        } childRow: { child, position in
            ListRowSelectionReader(flag: rowSelection.flag(for: child.id)) { isSelected in
                ThreadInlineChildRow(
                    header: child.header,
                    isSelected: isSelected,
                    isFocusedPane: listSelectionIsFocused,
                    position: position,
                    showAvatar: showSenderAvatars,
                    isInSelectionMode: isInSelectionMode,
                    isChecked: selectedItemIDs.contains(child.id),
                    onSelect: {
                        if !isInSelectionMode {
                            if child.folder.role == .drafts,
                               composeActions.openDraft(child.header, sourceID: child.sourceID) {
                                return
                            }
                            rowSelection.suppressReveal(of: child.header.id, in: child.sourceID)
                            selectMessage(child)
                        } else {
                            toggleSelection(for: child)
                        }
                    },
                    fontFamily: mailboxFontFamily,
                    textSize: mailboxTextSize,
                    density: mailboxListDensity,
                    quickActions: rowQuickActions(for: child)
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .messageListThemedRowBackground()
                #if os(macOS)
                    .mailRowMenu { messageContextMenu(for: child) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        guard !isInSelectionMode, child.folder.role != .drafts,
                              MessageRowQuickActionPointer.shared.allowsRowDoubleClick else { return }
                        openInNewWindow(child)
                    })
                #endif
            }
        }
    }

    private func parentMessageRow(
        for item: UnifiedInboxItem,
        visibleIndex: Int,
        visibleCount: Int,
        pinnedMessageIDs: Set<MessageHeader.ID>,
        threadKey: String,
        threadCount: Int,
        accountDotColor: Color?,
        signInCodeSettings: SignInCodeSettings
    ) -> some View {
        // Only the row itself reads the selection flag. The list walks every
        // row's modifiers to collect row traits, so keeping them outside the
        // reader stops that walk from evaluating every offscreen row (#269).
        ListRowSelectionReader(flag: rowSelection.flag(for: item.id)) { isSelected in
            parentMessageRowContent(
                for: item,
                isSelected: isSelected,
                pinnedMessageIDs: pinnedMessageIDs,
                threadKey: threadKey,
                threadCount: threadCount,
                accountDotColor: accountDotColor,
                signInCodeSettings: signInCodeSettings
            )
            #if os(iOS)
            .background {
                MessageRowMoreDialog(subject: item.header.subject, isPresented: isSwipeMorePresented(for: item.id)) {
                    swipeMoreActionButtons(for: item)
                }
            }
            #endif
        }
        .messageListRowContent()
        .draggable(item.dragRepresentation)
        .listRowInsets(EdgeInsets())
        #if os(macOS)
            .listRowSeparator(rowSeparatorVisibility)
        #endif
        #if os(iOS)
        .listRowSeparatorTint(theme.separator.color.opacity(MessageListPresentation.iOSRowSeparatorOpacity))
        #endif
        .messageListThemedRowBackground()
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            ForEach(
                MessageCommandPresentation.trailingSwipeActions(
                    hasArchive: offersArchive(for: item),
                    isCompact: usesCompactMessageRows
                ),
                id: \.self
            ) { action in
                trailingSwipeButton(action, for: item)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            ForEach(
                MessageCommandPresentation.leadingSwipeActions(isCompact: usesCompactMessageRows),
                id: \.self
            ) { action in
                leadingSwipeButton(action, for: item)
            }
        }
        .mailRowMenu { messageContextMenu(for: item) }
        .onAppear {
            triageViewportTracker.rowAppeared(
                item.id,
                onSchedule: isUnifiedProactiveTriageActive ? { scheduleUnifiedProactiveTriageIfEligible() } : nil
            )
            guard shouldLoadMore(
                visibleIndex: visibleIndex,
                visibleCount: visibleCount
            ) else { return }
            let generation = loadOwnership.current
            let cursors = pageCursors
            Task {
                guard loadOwnership.accepts(generation), pageCursors == cursors else { return }
                await loadMore()
            }
        }
        .onDisappear {
            triageViewportTracker.rowDisappeared(
                item.id,
                onSchedule: isUnifiedProactiveTriageActive ? { scheduleUnifiedProactiveTriageIfEligible() } : nil
            )
        }
    }

    /// Built inside the row's own body, so per-row lookups and the selection
    /// read stay out of the list's body.
    @ViewBuilder
    private func parentMessageRowContent(
        for item: UnifiedInboxItem,
        isSelected: Bool,
        pinnedMessageIDs: Set<MessageHeader.ID>,
        threadKey: String,
        threadCount: Int,
        accountDotColor: Color?,
        signInCodeSettings: SignInCodeSettings
    ) -> some View {
        let followUpReminder = followUpReminderIndex.reminder(for: item.header.id, sourceID: item.sourceID)
        let signInCode = signInCodeSettings.accountOverrides[item.sourceID.accountID]?.codesEnabled == true
            ? SignInCodeSurfacePolicy.headerCode(
                for: item.header,
                sourceID: item.sourceID,
                accountID: item.sourceID.accountID,
                settings: signInCodeSettings
            )?.code
            : nil
        MessageListRow(
            header: item.header,
            threadCount: threadCount,
            isSelected: isSelected,
            isFocusedPane: listSelectionIsFocused,
            isChecked: selectedItemIDs.contains(item.id),
            isInSelectionMode: isInSelectionMode,
            isPinned: pinnedMessageIDs.contains(item.pinID),
            isThreadExpanded: expandedThreadKeys.contains(threadKey),
            showAvatar: showSenderAvatars,
            previewLineCount: mailboxPreviewLineCount.visibleLineCount,
            isCompactWidth: usesCompactMessageRows,
            fontFamily: mailboxFontFamily,
            textSize: mailboxTextSize,
            density: mailboxListDensity,
            showsAbsoluteArrivalTime: showAbsoluteArrivalTime,
            sourceContext: showsRowSourceContext ? item.sourceContext : nil,
            accountDotColor: accountDotColor,
            matchedAttachmentName: searchProgress.matchedAttachmentName(
                for: item.header.id,
                source: item.sourceID
            ),
            signInCode: signInCode,
            triageInsight: proactiveTriageInsight(for: item),
            isBlockedSender: false,
            hasFollowUp: followUpReminder != nil,
            followUpDue: followUpReminder?.isDue() == true,
            onActivate: { current.activateRow(item, threadKey: threadKey, threadCount: threadCount) },
            onToggleCheck: { current.toggleSelection(for: current.currentItem(item)) },
            onToggleThread: { current.toggleThread(threadKey, threadCount: threadCount) }
        )
        .withQuickActions(rowQuickActions(for: item))
        .withViewportMarker(MessageListViewportMarker(id: item.id, viewport: viewport))
        .equatable()
        .accessibilityHint(showsRowSourceContext ? item.sourceSubtitle : "")
        #if os(iOS)
            // iOS hides the separator under the selected row, so this trait stays
            // with the selection read. macOS never shows row separators.
            .listRowSeparator(isSelected ? .hidden : rowSeparatorVisibility)
        #endif
    }

    private func messageContextMenu(for item: UnifiedInboxItem) -> some View {
        MessageRowContextMenu(
            item: item,
            presentation: { contextMenuPresentation(for: $0) },
            actionButton: { presentation, item in
                messageContextMenuButton(presentation, for: item)
            },
            pluginItems: { pluginMessageContextMenuItems },
            categoryMenu: {
                let messageID = SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
                let currentCategory = InboxClassificationPolicy.classification(
                    for: item.header,
                    sourceID: item.sourceID,
                    overrideStore: inboxCategoryOverrideStore
                ).category
                return Menu {
                    ForEach(InboxCategory.assignableCases) { category in
                        Button {
                            inboxCategoryOverrideStore.set(category, for: messageID)
                            inboxCategoryOverrideRevision += 1
                        } label: {
                            Label(
                                category.title,
                                systemImage: currentCategory == category ? "checkmark" : category.symbolName
                            )
                        }
                    }
                    Divider()
                    Button {
                        inboxCategoryOverrideStore.clear(messageID)
                        inboxCategoryOverrideRevision += 1
                    } label: {
                        Label(
                            String(localized: "Use Automatic Category", bundle: .module),
                            systemImage: "wand.and.stars"
                        )
                    }
                } label: {
                    Label(String(localized: "Category", bundle: .module), systemImage: "tray.2")
                }
            }
        )
    }

    /// Resolves the row's context-menu inventory. The phone uses the shorter layout; the
    /// swipe "More" sheet reads the same presentation so both stay in step.
    private func contextMenuPresentation(for item: UnifiedInboxItem) -> MessageContextMenuPresentation {
        MessageCommandPresentation.contextMenu(
            for: item.header,
            isSelected: selectedItemIDs.contains(item.id),
            isPinned: pinnedMessageIDs.contains(item.pinID),
            isSnoozed: isSnoozed(item),
            isDone: isDone(item),
            isKeptOffline: isKeptOffline(item),
            hasNote: hasNote(item),
            canOpenInNewWindow: onOpenInNewWindow != nil,
            canArchive: item.archiveFolder != nil,
            canMove: !moveFolderCandidates(for: item).isEmpty,
            canCopyToFolder: !moveFolderCandidates(for: item).isEmpty,
            canFileLocally: canFileLocally
                && item.sourceID.accountID != LocalMailBackend.accountID,
            junkActionTitle: junkActionTitle(for: item),
            canBlockSender: backend(for: item.sourceID)?.capabilities.contains(.blockSender) == true,
            canDelete: true,
            canCreateTask: navigation.presentedSheet == nil,
            canCreateRule: navigation.presentedSheet == nil,
            canCreateMeeting: navigation.presentedSheet == nil,
            canAddNote: navigation.presentedSheet == nil,
            canFollowUp: navigation.presentedSheet == nil,
            hasFollowUp: followUpReminderIndex.reminder(for: item.header.id, sourceID: item.sourceID) != nil,
            canReply: composeActions.isAvailable,
            canShowProperties: true,
            extendedCapabilities: backend(for: item.sourceID)?.extendedCapabilities ?? [],
            canExportEML: supportsRowExport,
            layout: usesCompactMessageRows ? .compact : .full
        )
    }

    /// Actions behind the phone's trailing "More" swipe button.
    @ViewBuilder
    private func swipeMoreActionButtons(for item: UnifiedInboxItem) -> some View {
        let menu = contextMenuPresentation(for: item)
        ForEach(
            MessageCommandPresentation.swipeMoreActions(hasArchive: offersArchive(for: item))
                .compactMap { menu.action($0) },
            id: \.action
        ) { action in
            messageContextMenuButton(action, for: item)
        }
    }

    @ViewBuilder
    private var pluginMessageContextMenuItems: some View {
        let contributions = BrevPluginRegistry.shared.registeredContributions(for: .messageContextMenu)
        if !contributions.isEmpty {
            Divider()
            ForEach(contributions) { contribution in
                if let view = BrevPluginRegistry.shared.view(for: contribution) {
                    view
                }
            }
        }
    }

    private struct MessageRowContextMenu<ActionButton: View, PluginItems: View, CategoryMenu: View>: View {
        let item: UnifiedInboxItem
        let presentation: (UnifiedInboxItem) -> MessageContextMenuPresentation
        let actionButton: (MessageContextMenuActionPresentation, UnifiedInboxItem) -> ActionButton
        let pluginItems: () -> PluginItems
        let categoryMenu: () -> CategoryMenu

        var body: some View {
            let menu = presentation(item)
            CopyMessageLinkButton(header: item.header, accountID: item.sourceID.accountID, sourceID: item.sourceID)
            ForEach(menu.sections.indices, id: \.self) { sectionIndex in
                if sectionIndex > 0 {
                    Divider()
                }
                ForEach(menu.sections[sectionIndex].actions, id: \.action) { action in
                    actionButton(action, item)
                }
            }
            if menu.overflowSections.isEmpty {
                Divider()
                categoryMenu()
                pluginItems()
            } else {
                Divider()
                Menu {
                    ForEach(menu.overflowSections.indices, id: \.self) { sectionIndex in
                        if sectionIndex > 0 {
                            Divider()
                        }
                        ForEach(menu.overflowSections[sectionIndex].actions, id: \.action) { action in
                            actionButton(action, item)
                        }
                    }
                    Divider()
                    categoryMenu()
                    pluginItems()
                } label: {
                    Label(String(localized: "More", bundle: .module), systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private func performRowMailAction(_ action: MessageContextMenuAction, for item: UnifiedInboxItem) {
        switch action {
        case .toggleFlag:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task { await setFlagged(!item.header.isFlagged, for: [item]) }
        case .toggleSnooze:
            if isSnoozed(item) {
                clearSnooze(items: [item])
            } else {
                pendingSnoozeItems = [item]
            }
        case .reply:
            selectMessage(item)
            composeActions.reply(item.header, sourceID: item.sourceID)
        case .archive:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
            Task { await archive(item) }
        case .delete:
            pendingDeleteItemID = item.id
        default: break
        }
    }

    @ViewBuilder
    private func messageContextMenuButton(
        _ presentation: MessageContextMenuActionPresentation,
        for item: UnifiedInboxItem
    ) -> some View {
        switch presentation.action {
        case .select:
            Button {
                toggleSelection(for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutating || !presentation.isEnabled)
        case .pinToTop:
            Button {
                togglePinned(item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .toggleRead:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await setRead(!item.header.isRead, for: [item]) }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleFlag:
            Button {
                performRowMailAction(.toggleFlag, for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleSnooze:
            Button {
                performRowMailAction(.toggleSnooze, for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleDone:
            Button {
                if isDone(item) {
                    clearDone(items: [item])
                } else {
                    markDone(items: [item])
                }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .reply:
            Button {
                performRowMailAction(.reply, for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .replyAll:
            Button {
                selectMessage(item)
                composeActions.replyAll(item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .forward:
            Button {
                selectMessage(item)
                composeActions.forward(item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .archive:
            Button {
                performRowMailAction(.archive, for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .move:
            Button {
                navigation.presentedSheet = .moveTo(
                    messageIDs: [item.header.id],
                    sourceID: item.sourceID,
                    currentFolderID: item.folder.id,
                    sender: item.header.from.email
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .copyToFolder:
            Button {
                navigation.presentedSheet = .copyTo(
                    messageIDs: [item.header.id],
                    sourceID: item.sourceID,
                    currentFolderID: item.folder.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .copyToLocalFolder:
            Button {
                navigation.presentedSheet = .copyToLocal(
                    messageIDs: [item.header.id],
                    sourceID: item.sourceID,
                    fromFolderID: item.folder.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .moveToLocalFolder:
            Button {
                navigation.presentedSheet = .moveToLocal(
                    messageIDs: [item.header.id],
                    sourceID: item.sourceID,
                    fromFolderID: item.folder.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .setJunk:
            Button {
                let isInSpam = item.folder.role == .spam
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .move))
                Task { await setJunk(!isInSpam, for: item) }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .delete:
            Button(role: .destructive) {
                performRowMailAction(.delete, for: item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .createTask:
            Button {
                selectMessage(item)
                navigation.presentedSheet = .createTask(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .followUp:
            Button {
                selectMessage(item)
                navigation.presentedSheet = .followUp(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .properties:
            Button {
                navigation.presentedSheet = .messageProperties(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .showHeaders:
            Button {
                navigation.presentedSheet = .showHeaders(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .viewSource:
            Button {
                navigation.presentedSheet = .viewSource(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .saveAs:
            Button {
                saveMessageAsEML(item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .createRule:
            Button {
                navigation.presentedSheet = .createRule(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .downloadOffline:
            Button {
                toggleKeepOffline(item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .createMeeting:
            Button {
                navigation.presentedSheet = .createMeeting(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .addNote:
            Button {
                navigation.presentedSheet = .messageNote(header: item.header, sourceID: item.sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .openInNewWindow:
            Button {
                openInNewWindow(item)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .blockSender:
            Button(role: .destructive) {
                pendingBlockSenderItemID = item.id
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .print, .exportPDF:
            EmptyView()
        }
    }

    @ViewBuilder
    private func trailingSwipeButton(
        _ action: MessageCommandPresentation.DirectAction,
        for item: UnifiedInboxItem
    ) -> some View {
        switch action {
        case .archive:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await archive(item) }
            } label: {
                Label(String(localized: "Archive", bundle: .module), systemImage: "archivebox")
            }
            .tint(usesCompactMessageRows ? theme.info.color : theme.accent.color)
            .disabled(isMutationActionBlocked)
        case .delete:
            Button(role: .destructive) {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                if isPermanentDelete(for: item) {
                    pendingDeleteItemID = item.id
                } else {
                    Task { await delete(item) }
                }
            } label: {
                Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
            }
            .tint(usesCompactMessageRows ? theme.danger.color : nil)
            .disabled(isMutationActionBlocked)
        case .toggleFlag:
            leadingSwipeButton(.toggleFlag, for: item)
        case .more:
            Button {
                swipeMoreItem = item
            } label: {
                Label(String(localized: "More", bundle: .module), systemImage: BrevSymbol.more)
            }
            .tint(theme.textSecondary.color)
        default:
            EmptyView()
        }
    }

    /// Hover quick-triage actions for a macOS row. iOS rows keep their swipe actions.
    /// This list as it is now, for a row that skipped its latest updates.
    private var current: UnifiedInboxListView { newest.list ?? self }

    private func currentItem(_ item: UnifiedInboxItem) -> UnifiedInboxItem {
        items.first { $0.id == item.id } ?? item
    }

    private func activateRow(_ row: UnifiedInboxItem, threadKey: String, threadCount: Int) {
        let item = currentItem(row)
        guard !isInSelectionMode else {
            toggleSelection(for: item)
            return
        }
        // Drafts reopen in the composer instead of the reader.
        if item.folder.role == .drafts, composeActions.openDraft(item.header, sourceID: item.sourceID) {
            return
        }
        // Sources without threading never reach a count above 1,
        // so the capability check already happened upstream.
        MessageListInlineExpansion.expandIfNeeded(
            threadID: threadKey,
            threadCount: threadCount,
            isThreadingEnabled: true,
            hasUnfoldedReader: hasUnfoldedReader,
            in: &expandedThreadKeys
        )
        rowSelection.suppressReveal(of: item.header.id, in: item.sourceID)
        selectMessage(item, expandsSelectedMessage: false)
    }

    private func toggleThread(_ threadKey: String, threadCount: Int) {
        guard threadCount > 1 else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            MessageListInlineExpansion.toggle(threadID: threadKey, in: &expandedThreadKeys)
        }
    }

    private func rowQuickActions(for item: UnifiedInboxItem) -> MessageRowQuickActions? {
        #if os(macOS)
        MessageRowQuickActions(
            actions: MessageRowQuickActions.available(
                canArchive: offersArchive(for: item) && item.folder.id != item.archiveFolder?.id
            ),
            isEnabled: !isMutationActionBlocked
        ) { action in
            current.performRowQuickAction(action, for: current.currentItem(item))
        }
        #else
        nil
        #endif
    }

    /// Runs a quick-triage action through the row's swipe and keyboard paths:
    /// undo, rollback and the permanent-delete confirmation all apply.
    private func performRowQuickAction(_ action: MessageRowQuickAction, for item: UnifiedInboxItem) {
        guard !isMutationActionBlocked else { return }
        switch action {
        case .archive:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
            Task { await archive(item) }
        case .delete:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
            if isPermanentDelete(for: item) {
                pendingDeleteItemID = item.id
            } else {
                Task { await delete(item) }
            }
        case .toggleFlag:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task { await setFlagged(!item.header.isFlagged, for: [item]) }
        case .toggleRead:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task { await setRead(!item.header.isRead, for: [item]) }
        }
    }

    @ViewBuilder
    private func leadingSwipeButton(
        _ action: MessageCommandPresentation.DirectAction,
        for item: UnifiedInboxItem
    ) -> some View {
        switch action {
        case .toggleFlag:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await setFlagged(!item.header.isFlagged, for: [item]) }
            } label: {
                Label(
                    MessageCommandPresentation.flagToggleTitle(for: item.header),
                    systemImage: MessageCommandPresentation.flagToggleSymbolName(for: item.header)
                )
            }
            .tint(item.header.isFlagged ? theme.textTertiary.color : theme.warning.color)
            .disabled(isMutationActionBlocked)
        case .toggleRead:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await setRead(!item.header.isRead, for: [item]) }
            } label: {
                Label(
                    item.header.isRead ? String(localized: "Unread", bundle: .module) : String(
                        localized: "Read",
                        bundle: .module
                    ),
                    systemImage: item.header.isRead ? "envelope.badge" : "envelope.open"
                )
            }
            .tint(theme.accent.color)
            .disabled(isMutationActionBlocked)
        default:
            EmptyView()
        }
    }

    private func reload() async {
        if isCrossAccountFolderSearch {
            return
        }
        if let savedSearchQuery {
            await reloadSavedSearch(savedSearchQuery)
            return
        }
        if smartView?.id == MailboxSmartView.waiting.id {
            searchWork.cancel()
            await reloadWaitingFollowUps()
            return
        }
        guard !isWorkBlocked, !isMutating, !Task.isCancelled else { return }
        let loadRequest = loadOwnership.begin()
        let loadSourceRevision = sourceSectionsRevisionProvider?()
        defer { if loadOwnership.current == loadRequest { isLoading = false } }
        activeSearchRequest = nil
        activeAttachmentSearchQueries = []
        let contentKey = "folder:\(listScope)"
        let backendsByAccountID = Dictionary(backends.map { ($0.account.id, $0) }) { _, latest in latest }
        if loadedContentKey != contentKey {
            items = []
            pageCursors = [:]
        } else {
            // Do not expose a prior account's data after a reconnect or inbox replacement.
            let retained = Set(sourceSections.compactMap { section -> MailSourceID? in
                guard let cursor = pageCursors[section.id],
                      let backend = backendsByAccountID[section.id.accountID],
                      cursor.belongs(to: section, backend: backend) else { return nil }
                return section.id
            })
            if retained.count != pageCursors.count {
                pageCursors = pageCursors.filter { retained.contains($0.key) }
                items.removeAll { !retained.contains($0.sourceID) }
            }
        }
        loadedContentKey = contentKey
        let previousCursors = pageCursors
        let previousHeaders = items.reduce(into: [MailSourceID: [MessageHeader]]()) { headers, item in
            headers[item.sourceID, default: []].append(item.header)
        }
        let itemIDsAtLoadStart = Set(items.map(\.id))
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        partialLoadErrorStatus = nil
        loadMoreErrorStatus = nil
        var loadedItems = items
        var firstError: (any Error)?
        if smartView?.workflowMode == .snoozed {
            await reloadCachedSnoozedItems(request: loadRequest)
            return
        }
        let interval = MailUIPerformanceDiagnostics.beginInterval("Unified Inbox Reload")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }

        var loadedInboxSourceIDs = Set<MailSourceID>()
        let activeSources = Set(sourceSections.map(\.id))
        await MailConcurrentWork.forEachResult(sourceSections) { section -> UnifiedInboxInitialLoadResult in
            guard let inbox = section.folders.first(where: { $0.role == .inbox }),
                  let backend = backendsByAccountID[section.account.id]
            else {
                if let error = section.loadError { return .failure(message: error.message) }
                return .skipped
            }
            do {
                let initial = try await backend.messages(in: inbox, sourceID: section.id, pageToken: nil)
                try Task.checkCancellation()
                let (page, filingError) = try await SenderMoveRuntime.filePage(
                    initial, token: nil, inbox: inbox, folders: section.folders, sourceID: section.id, backend: backend
                )
                try Task.checkCancellation()
                let cursor = UnifiedInboxPageCursor(
                    section: section,
                    inbox: inbox,
                    nextPageToken: page.nextPageToken,
                    supportsAllMailArchive: backend.capabilities.contains(.labels),
                    backendIdentity: ObjectIdentifier(backend),
                    firstHeaders: page.headers
                )
                let merged = try await cursor.merging(
                    page.headers, with: previousCursors[section.id], loaded: previousHeaders[section.id] ?? []
                ) { token in
                    try await backend.messages(in: inbox, sourceID: section.id, pageToken: token)
                }
                return .page(
                    section: section, cursor: merged.cursor, first: page.headers,
                    headers: merged.headers, filingError: filingError
                )
            } catch {
                return .failure(message: error.localizedDescription)
            }
        } receive: { _, result in
            guard loadOwnership.accepts(loadRequest) else { return }
            switch result {
            case .page(let section, let cursor, let first, let headers, let filingError):
                guard !Task.isCancelled,
                      let backend = backendsByAccountID[section.id.accountID],
                      acceptsInboxPageLoad(
                          request: loadRequest,
                          sourceID: section.id,
                          backendIdentity: ObjectIdentifier(backend),
                          folderIDs: Set(section.folders.map(\.id)),
                          sourceRevision: loadSourceRevision
                      ) else { return }
                firstError = firstError ?? filingError
                loadedInboxSourceIDs.insert(section.id)
                recordRecentRecipients(first, account: section.account)
                if let previous = previousHeaders[section.id], headers.sharesRetainedBuffer(with: previous),
                   previousCursors[section.id] == cursor { return }
                pageCursors[section.id] = cursor
                loadedItems.removeAll { $0.sourceID == section.id }
                loadedItems.append(contentsOf: cursor.items(from: headers))
                loadedItems = UnifiedInboxPagination.preservingConcurrentItems(
                    items, in: loadedItems, from: activeSources, baselineItemIDs: itemIDsAtLoadStart
                )
                if !items.isEmpty { viewport.preservePosition() }
                items = loadedItems
                if navigation.selectedSourceID == section.id { reconcileNavigationAfterItemsChanged() }
            case .failure(let message):
                firstError = firstError ?? MailBackendError.backendSpecific(message: message)
            case .skipped:
                break
            }
        }

        let wakeState = freshWorkflowState()
        let wakeNow = Date()
        let wakeRevision = snoozeWakeScheduleRevision
        for section in sourceSections {
            guard loadOwnership.accepts(loadRequest) else { return }
            guard snoozeWakePromotionEligible, !wakeState.snoozes.isEmpty else { break }
            guard loadedInboxSourceIDs.contains(section.id) else { continue }
            guard let inbox = section.folders.first(where: { $0.role == .inbox }),
                  let backend = backendsByAccountID[section.account.id] else { continue }
            let backendIdentity = ObjectIdentifier(backend)
            let folderIDs = Set(section.folders.map(\.id))
            let loadedHeaders = loadedItems.filter { $0.sourceID == section.id }.map(\.header)
            do {
                let wakeCandidates = try await loadExpiredInboxWakeCandidates(
                    section: section,
                    inboxFolder: inbox,
                    backend: backend,
                    loadedHeaders: loadedHeaders,
                    snoozes: wakeState.snoozes,
                    now: wakeNow,
                    isEligible: snoozeWakePromotionEligible,
                    isCurrent: {
                        acceptsInboxWakeCandidateLoad(
                            request: loadRequest,
                            revision: wakeRevision,
                            sourceID: section.id,
                            backendIdentity: backendIdentity,
                            folderIDs: folderIDs,
                            sourceRevision: loadSourceRevision
                        )
                    }
                )
                guard acceptsInboxPageLoad(
                    request: loadRequest,
                    sourceID: section.id,
                    backendIdentity: backendIdentity,
                    folderIDs: folderIDs,
                    sourceRevision: loadSourceRevision
                ) else { return }
                guard !Task.isCancelled else {
                    isLoading = false
                    return
                }
                let existingIDs = Set(loadedItems.filter { $0.sourceID == section.id }.map { $0.header.id })
                loadedItems.append(contentsOf: wakeCandidates.filter { !existingIDs.contains($0.id) }.map {
                    UnifiedInboxItem(
                        sourceID: section.id,
                        folder: inbox,
                        header: $0,
                        sourceTitle: section.title,
                        sourceSubtitle: section.subtitle,
                        archiveFolder: MailArchiveFolderPolicy.resolve(
                            in: section.folders,
                            capabilities: backend.capabilities
                        )
                    )
                })
            } catch is CancellationError {
                guard acceptsInboxPageLoad(
                    request: loadRequest,
                    sourceID: section.id,
                    backendIdentity: backendIdentity,
                    folderIDs: folderIDs,
                    sourceRevision: loadSourceRevision
                ) else { return }
                guard !Task.isCancelled else {
                    isLoading = false
                    return
                }
            } catch {
                guard acceptsInboxPageLoad(
                    request: loadRequest,
                    sourceID: section.id,
                    backendIdentity: backendIdentity,
                    folderIDs: folderIDs,
                    sourceRevision: loadSourceRevision
                ) else { return }
                guard !Task.isCancelled else {
                    isLoading = false
                    return
                }
                if snoozeWakePromotionEligible {
                    firstError = firstError ?? error
                }
            }
        }

        guard loadOwnership.accepts(loadRequest),
              loadedInboxSourceIDs.allSatisfy({ sourceID in
                  guard let section = sourceSections.first(where: { $0.id == sourceID }),
                        let backend = backendsByAccountID[sourceID.accountID] else { return false }
                  return acceptsInboxPageLoad(
                      request: loadRequest,
                      sourceID: sourceID,
                      backendIdentity: ObjectIdentifier(backend),
                      folderIDs: Set(section.folders.map(\.id)),
                      sourceRevision: loadSourceRevision
                  )
              }) else { return }
        guard !Task.isCancelled else {
            isLoading = false
            return
        }
        if !items.sharesRetainedBuffer(with: loadedItems) {
            viewport.preservePosition()
            items = UnifiedInboxPagination.preservingConcurrentItems(
                items, in: loadedItems, from: activeSources, baselineItemIDs: itemIDsAtLoadStart
            )
        }
        if !selectedItemIDs.isEmpty { selectedItemIDs.formIntersection(items.map(\.id)) }
        reconcileNavigationAfterItemsChanged()
        if items.isEmpty, let firstError {
            errorMessage = MessageListPresentation.errorReason(for: firstError)
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .unifiedInbox,
                path: .reload,
                error: firstError,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else if let firstError {
            partialLoadErrorStatus = MessageListPresentation.partialLoadErrorStatus(
                for: firstError
            )
            MailUIPerformanceDiagnostics.logListFinished(
                surface: .unifiedInbox,
                path: .reload,
                resultCount: items.count,
                hasMore: hasMorePages,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else {
            MailUIPerformanceDiagnostics.logListFinished(
                surface: .unifiedInbox,
                path: .reload,
                resultCount: items.count,
                hasMore: hasMorePages,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        }
        isLoading = false
    }

    private func reloadCachedSnoozedItems(request: UUID) async {
        let sourceRevision = sourceSectionsRevisionProvider?()
        let workflowStateAtLoad = freshWorkflowState()
        let sourceIDsToLoad = LocalMessageWorkflowSnoozedCachePolicy.sourceIDsToLoad(
            visibleSourceIDs: sourceSections.map(\.id),
            state: workflowStateAtLoad,
            now: Date()
        )
        let currentBackends = currentBackendsProvider?() ?? backends
        let backendsByAccountID = currentBackends.reduce(into: [BrevAccount.ID: any MailBackend]()) {
            $0[$1.account.id] = $1
        }
        var successful: [MailSourceID: LocalMessageWorkflowSnoozedCacheSourceSnapshot] = [:]
        var firstError: (any Error)?
        for section in sourceSections where sourceIDsToLoad.contains(section.id) {
            guard let backend = backendsByAccountID[section.account.id],
                  backend.account.id == section.id.accountID else {
                firstError = firstError ?? LocalMessageWorkflowConversationCacheError.sourceUnavailable
                continue
            }
            guard !section.folders.isEmpty else {
                firstError = firstError ?? LocalMessageWorkflowConversationCacheError.noKnownFolders
                continue
            }
            let identity = ObjectIdentifier(backend)
            let folderIDs = Set(section.folders.map(\.id))
            do {
                let candidates = try await LocalMessageWorkflowConversationCache.candidates(
                    backend: backend,
                    sourceID: section.id,
                    folders: section.folders,
                    anchors: [],
                    isCurrent: {
                        acceptsSnoozedCacheLoad(
                            request: request,
                            sourceID: section.id,
                            backendIdentity: identity,
                            folderIDs: folderIDs,
                            sourceRevision: sourceRevision
                        )
                    }
                )
                guard acceptsSnoozedCacheLoad(
                    request: request,
                    sourceID: section.id,
                    backendIdentity: identity,
                    folderIDs: folderIDs,
                    sourceRevision: sourceRevision
                ) else { continue }
                successful[section.id] = .init(
                    backendIdentity: identity,
                    folderIDs: folderIDs,
                    candidates: candidates
                )
            } catch {
                guard loadOwnership.accepts(request) else { return }
                firstError = firstError ?? error
            }
        }

        guard !Task.isCancelled,
              loadOwnership.accepts(request),
              sourceSectionsRevisionProvider?() == sourceRevision else { return }
        let availableSources = Set(sourceSections.filter { section in
            isSourceAvailable?(section.id) ?? true
        }.map(\.id))
        let snapshots = LocalMessageWorkflowSnoozedCachePolicy.mergingSuccessfulSources(
            successful,
            into: snoozedCacheSourceSnapshots,
            availableSources: availableSources
        )
        let liveBackends = currentBackendsProvider?() ?? backends
        var identitiesBySource: [MailSourceID: ObjectIdentifier] = [:]
        var foldersBySource: [MailSourceID: Set<Folder.ID>] = [:]
        for section in sourceSections {
            guard let backend = liveBackends.first(where: { $0.account.id == section.id.accountID }) else { continue }
            identitiesBySource[section.id] = ObjectIdentifier(backend)
            foldersBySource[section.id] = Set(section.folders.map(\.id))
        }
        let candidates = LocalMessageWorkflowSnoozedCachePolicy.publishableCandidates(
            from: snapshots,
            availableSources: availableSources,
            backendIdentities: identitiesBySource,
            folderIDs: foldersBySource
        )
        snoozedCacheSourceSnapshots = snapshots
        snoozedCacheCandidates = candidates.compactMap { candidate in
            guard let section = sourceSections.first(where: { $0.id == candidate.sourceID }),
                  let folder = section.folders.first(where: { $0.id == candidate.header.folderID }) else { return nil }
            return UnifiedInboxItem(
                sourceID: candidate.sourceID,
                folder: folder,
                header: candidate.header,
                sourceTitle: section.title,
                sourceSubtitle: section.subtitle,
                archiveFolder: MailArchiveFolderPolicy.resolve(
                    in: section.folders,
                    capabilities: backend(for: section.id)?.capabilities ?? []
                )
            )
        }
        let currentState = freshWorkflowState()
        let now = Date()
        let projection = workflowConversationProjectionCache.projection(
            for: snoozedCacheCandidates,
            state: currentState,
            now: now
        )
        items = UnifiedInboxPagination.sortedItems(
            LocalMessageWorkflowVisibilityPolicy.snoozedCacheItems(
                snoozedCacheCandidates,
                state: currentState,
                now: now,
                projection: projection
            )
        )
        pageCursors = [:]
        if let firstError {
            let status = MessageListPresentation.partialLoadErrorStatus(for: firstError)
            if items.isEmpty {
                errorMessage = MessageListPresentation.errorReason(for: firstError)
            } else {
                partialLoadErrorStatus = status
            }
        } else {
            errorMessage = nil
            partialLoadErrorStatus = nil
        }
        reconcileNavigationAfterItemsChanged()
        isLoading = false
    }

    private func acceptsSnoozedCacheLoad(
        request: UUID,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderIDs: Set<Folder.ID>,
        sourceRevision: Int?,
    ) -> Bool {
        guard loadOwnership.accepts(request),
              let section = sourceSections.first(where: { $0.id == sourceID }),
              Set(section.folders.map(\.id)) == folderIDs else { return false }
        if let sourceSectionsRevisionProvider,
           sourceSectionsRevisionProvider() != sourceRevision { return false }
        if let isSourceAvailable, !isSourceAvailable(sourceID) { return false }
        let currentBackends = currentBackendsProvider?() ?? backends
        let currentBackendIdentity = currentBackends.first(where: { $0.account.id == sourceID.accountID })
            .map(ObjectIdentifier.init)
        return MessageListFolderLoadResponsePolicy.ownsSourceAndBackend(
            sourceID: sourceID,
            currentSourceID: section.id,
            backendIdentity: backendIdentity,
            currentBackendIdentity: currentBackendIdentity
        )
    }

    private func reloadWaitingFollowUps(query: String? = nil) async {
        guard !isWorkBlocked, !isMutating, !Task.isCancelled else { return }
        let searchText = (query ?? navigation.searchText).trimmingCharacters(in: .whitespacesAndNewlines)
        let request = loadOwnership.begin()
        let capturedRevision = sourceSectionsRevision
        let capturedSections = currentSourceSectionsProvider()
        let searchRequest = UnifiedInboxSearchRequest(
            query: searchText,
            sourceIDs: capturedSections.map(\.id),
            execution: .cacheOnly
        )
        activeSearchRequest = nil
        activeAttachmentSearchQueries = []
        searchProgress = MailSearchProgressState()
        if !searchText.isEmpty { activeSearchRequest = searchRequest }
        defer {
            if loadOwnership.current == request { isLoading = false }
            if loadOwnership.current == request, activeSearchRequest == searchRequest { activeSearchRequest = nil }
        }

        func isCurrentRequest() -> Bool {
            guard loadOwnership.accepts(request),
                  currentSourceSectionsProvider().map(\.id) == searchRequest.sourceIDs,
                  navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == searchText else { return false }
            if searchText.isEmpty { return activeSearchRequest == nil }
            return UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
                request: searchRequest,
                activeRequest: activeSearchRequest,
                currentSearchText: navigation.searchText,
                currentSourceIDs: currentSourceSectionsProvider().map(\.id)
            )
        }

        let contentKey = "waiting:\(reloadKey):\(searchText)"
        if loadedContentKey != contentKey { items = [] }
        loadedContentKey = contentKey
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        partialLoadErrorStatus = nil
        loadMoreErrorStatus = nil
        pageCursors = [:]

        guard currentSourceSectionsRevisionProvider() == capturedRevision, isCurrentRequest() else { return }
        let waitingSearchPlan = UnifiedInboxSearchPolicy.waitingSearchPlan(text: searchText)
        let reminders = followUpSettingsProvider().reminders.filter {
            $0.isAutomaticNoReply && !$0.isDismissed && !$0.isCompleted
        }
        let activeReminderLocations = Set(reminders.compactMap { reminder -> SourceMessageID? in
            guard let metadata = reminder.noReplyMetadata,
                  let identifier = NoReplyFollowUpReconciler.singleMessageIdentifier(metadata.expectedMessageID)
            else { return nil }
            return SourceMessageID(sourceID: metadata.sourceID, messageID: identifier)
        })
        var loadedItems = items.filter {
            guard $0.folder.role == .sent,
                  let identifier = NoReplyFollowUpReconciler.singleMessageIdentifier($0.header.messageID)
            else { return false }
            return activeReminderLocations.contains(SourceMessageID(sourceID: $0.sourceID, messageID: identifier))
        }
        var firstError: String?
        for section in capturedSections {
            guard isCurrentRequest() else { return }
            let sectionReminders = reminders.filter { $0.noReplyMetadata?.sourceID == section.id }
            guard !sectionReminders.isEmpty else {
                loadedItems.removeAll { $0.sourceID == section.id }
                continue
            }
            guard let backend = (currentBackendsProvider?() ?? backends).first(where: { $0.account.id == section.account.id })
            else {
                continue
            }
            let backendIdentity = ObjectIdentifier(backend as AnyObject)
            let sentFolders = section.folders.filter { $0.role == .sent }
            guard !sentFolders.isEmpty else { continue }
            var headers: [MessageHeader] = []
            var failed = false
            for folder in sentFolders {
                do {
                    let cachedHeaders = try await backend.cachedMessageHeaders(in: folder, sourceID: section.id)
                    headers.append(contentsOf: cachedHeaders)
                } catch {
                    firstError = firstError ?? error.localizedDescription
                    failed = true
                    break
                }
                guard isCurrentRequest(),
                      currentSourceSectionsRevisionProvider() == capturedRevision,
                      currentSourceSectionsProvider().contains(where: { $0.id == section.id }),
                      let currentBackend = (currentBackendsProvider?() ?? backends)
                      .first(where: { $0.account.id == section.id.accountID }),
                      ObjectIdentifier(currentBackend as AnyObject) == backendIdentity
                else { return }
                let currentReminders = followUpSettingsProvider().reminders.filter {
                    $0.isAutomaticNoReply && !$0.isDismissed && !$0.isCompleted
                        && $0.noReplyMetadata?.sourceID == section.id
                }
                if currentReminders.isEmpty {
                    loadedItems.removeAll { $0.sourceID == section.id }
                    failed = true
                    break
                }
            }
            guard isCurrentRequest() else { return }
            if failed { continue }

            let currentReminders = followUpSettingsProvider().reminders.filter {
                $0.isAutomaticNoReply && !$0.isDismissed && !$0.isCompleted
                    && $0.noReplyMetadata?.sourceID == section.id
            }
            guard !currentReminders.isEmpty else {
                loadedItems.removeAll { $0.sourceID == section.id }
                continue
            }
            let waitingHeaders = NoReplyFollowUpWaitingProjection.headers(
                sourceID: section.id,
                sentFolderIDs: Set(sentFolders.map(\.id)),
                cachedHeaders: headers,
                reminders: currentReminders
            )
            let sentItems = waitingHeaders.compactMap { header -> UnifiedInboxItem? in
                guard let folder = sentFolders.first(where: { $0.id == header.folderID }) else { return nil }
                return UnifiedInboxItem(
                    sourceID: section.id,
                    folder: folder,
                    header: header,
                    sourceTitle: section.title,
                    sourceSubtitle: section.subtitle,
                    archiveFolder: MailArchiveFolderPolicy.resolve(
                        in: section.folders,
                        capabilities: backend.capabilities
                    )
                )
            }
            let filteredSentItems: [UnifiedInboxItem]
            if waitingSearchPlan.searchesCachedPDFs {
                do {
                    filteredSentItems = try await CachedPDFSearch.filterItems(
                        sentItems,
                        plan: waitingSearchPlan,
                        backend: backend,
                        folders: sentFolders,
                        sourceID: section.id
                    )
                } catch {
                    firstError = firstError ?? error.localizedDescription
                    continue
                }
                guard isCurrentRequest(),
                      currentSourceSectionsRevisionProvider() == capturedRevision,
                      currentSourceSectionsProvider().contains(where: { $0.id == section.id }),
                      let currentBackend = (currentBackendsProvider?() ?? backends)
                      .first(where: { $0.account.id == section.id.accountID }),
                      ObjectIdentifier(currentBackend as AnyObject) == backendIdentity
                else { return }
            } else {
                filteredSentItems = sentItems
            }
            loadedItems.removeAll { $0.sourceID == section.id }
            loadedItems.append(contentsOf: filteredSentItems)
        }
        guard isCurrentRequest(), currentSourceSectionsRevisionProvider() == capturedRevision else { return }
        let currentReminders = followUpSettingsProvider().reminders.filter {
            $0.isAutomaticNoReply && !$0.isDismissed && !$0.isCompleted
        }
        let currentReminderLocations = Set(currentReminders.compactMap { reminder -> SourceMessageID? in
            guard let metadata = reminder.noReplyMetadata,
                  let identifier = NoReplyFollowUpReconciler.singleMessageIdentifier(metadata.expectedMessageID)
            else { return nil }
            return SourceMessageID(sourceID: metadata.sourceID, messageID: identifier)
        })
        let currentSourceIDs = Set(currentSourceSectionsProvider().map(\.id))
        let waitingSearchQuery = waitingSearchPlan.query
        items = UnifiedInboxPagination.sortedItems(loadedItems.filter { item in
            guard item.folder.role == .sent,
                  currentSourceIDs.contains(item.sourceID),
                  let identifier = NoReplyFollowUpReconciler.singleMessageIdentifier(item.header.messageID)
            else { return false }
            guard currentReminderLocations.contains(SourceMessageID(sourceID: item.sourceID, messageID: identifier))
            else { return false }
            return waitingSearchPlan.searchesCachedPDFs || waitingSearchQuery.matches(item.header)
        })
        reconcileNavigationAfterItemsChanged()
        if let firstError {
            if items.isEmpty {
                errorMessage = firstError
            } else {
                partialLoadErrorStatus = MessageListPresentation.partialLoadErrorStatus(
                    for: MailBackendError.backendSpecific(message: firstError)
                )
            }
        }
    }

    private func reloadSavedSearch(_ query: SmartMailbox.SavedQuery) async {
        guard !isWorkBlocked, !isMutating, !Task.isCancelled else { return }
        let request = loadOwnership.begin()
        defer { if loadOwnership.current == request { isLoading = false } }
        activeSearchRequest = nil
        activeAttachmentSearchQueries = []
        let pdfPlan = NaturalLanguageSearchPlanner.plan(for: trimmedSearchText, execution: .cacheOnly)
        let contentKey = savedContentKey(refinement: pdfPlan)
        if loadedContentKey != contentKey { items = [] }
        loadedContentKey = contentKey
        loadedSavedQuery = nil
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        partialLoadErrorStatus = nil
        loadMoreErrorStatus = nil
        pageCursors = [:]
        var loaded: [UnifiedInboxItem] = []
        var firstError: String?
        let byAccount = Dictionary(backends.map { ($0.account.id, $0) }, uniquingKeysWith: { first, _ in first })
        await MailConcurrentWork.forEachResult(sourceSections) { section -> ([UnifiedInboxItem], String?) in
            guard let backend = byAccount[section.account.id] else { return ([], nil) }
            do {
                let rows = try await SavedSearchMessageLoader.load(section: section, backend: backend, query: query)
                let filtered = try await CachedPDFSearch.filterItems(
                    rows,
                    plan: pdfPlan,
                    backend: backend,
                    folders: section.folders,
                    sourceID: section.id
                )
                return (filtered, nil)
            } catch {
                return ([], error.localizedDescription)
            }
        } receive: { _, result in
            guard loadOwnership.accepts(request) else { return }
            loaded.append(contentsOf: result.0)
            firstError = firstError ?? result.1
        }
        guard loadOwnership.accepts(request) else { return }
        items = UnifiedInboxPagination.sortedItems(loaded)
        loadedSavedQuery = firstError == nil ? query : nil
        reconcileNavigationAfterItemsChanged()
        if let firstError {
            let error = MailBackendError.backendSpecific(message: firstError)
            if items.isEmpty {
                errorMessage = MessageListPresentation.errorReason(for: error)
            } else {
                partialLoadErrorStatus = MessageListPresentation.partialLoadErrorStatus(for: error)
            }
        }
    }

    private func recordRecentRecipients(_ headers: [MessageHeader], account: BrevAccount) {
        let excluded = [account.emailAddress] + Array(accountOwnedMailboxEmailsByAccountID[account.id] ?? [])
        Task(priority: .utility) {
            await RecentRecipientRecorder.shared.record(headers: headers, accountID: account.id, excludingEmails: excluded)
        }
    }

    private func reloadVisibleItems() async {
        switch MessageListReloadPolicy.operation(forSearchText: navigation.searchText) {
        case .folder:
            await reload()
        case .search(let query):
            await search(query: query)
        }
    }

    private func search(query: String) async {
        await searchWork.run { await performSearch(query: query) }
    }

    private func savedContentKey(refinement: NaturalLanguageSearchPlan) -> String {
        "saved:\(reloadKey):\(refinement.searchesCachedPDFs ? refinement.originalText : "")"
    }

    private func performSearch(query: String) async {
        if let savedSearchQuery {
            let refinement = NaturalLanguageSearchPlanner.plan(for: query, execution: .cacheOnly)
            if loadedContentKey != savedContentKey(refinement: refinement) || loadedSavedQuery != savedSearchQuery {
                await reloadSavedSearch(savedSearchQuery)
            }
            return
        }
        if smartView?.id == MailboxSmartView.waiting.id {
            await reloadWaitingFollowUps(query: query)
            return
        }
        guard !isWorkBlocked, !isMutating, !Task.isCancelled else { return }
        let contentKey = "search:\(reloadKey):\(query):\(navigation.searchExecution):\(effectiveSearchScope.rawValue)"
        // Keep existing search results visible while refining the query so typing
        // does not flash an empty skeleton on every keystroke.
        if loadedContentKey != contentKey, loadedContentKey?.hasPrefix("search:") != true {
            items = []
        }
        loadedContentKey = contentKey
        let sourceIDs = sourceSections.map(\.id)
        let request = UnifiedInboxSearchRequest(
            query: query,
            sourceIDs: sourceIDs,
            execution: navigation.searchExecution,
            searchAllFolders: isCrossAccountFolderSearch,
            searchScope: effectiveSearchScope
        )
        let loadRequest = loadOwnership.begin()
        defer { if loadOwnership.current == loadRequest { isLoading = false } }
        activeSearchRequest = request
        activeAttachmentSearchQueries = []
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        pageCursors = [:]
        partialLoadErrorStatus = nil
        loadMoreErrorStatus = nil
        mutationErrorStatus = nil
        let interval = MailUIPerformanceDiagnostics.beginInterval("Unified Inbox Search")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }

        let (searchPlans, unavailableServerCount) = UnifiedInboxSearchPolicy.searchPlans(
            text: query,
            from: sourceSections,
            execution: navigation.searchExecution,
            searchAllFolders: isCrossAccountFolderSearch,
            searchScope: effectiveSearchScope,
            capabilities: { sourceID in
                backend(for: sourceID)?.capabilities ?? []
            }
        )
        let progressRequest = searchProgress.begin(sources: searchPlans.map { $0.source.sourceID })
        activeAttachmentSearchQueries = searchPlans.filter { $0.cachedPDFFolders == nil }.map(\.query)
        var loadedItems: [UnifiedInboxItem] = []
        var firstError: (any Error)?
        let backendsByAccountID = Dictionary(backends.map { ($0.account.id, $0) }) { _, latest in latest }
        let throttleState = SearchPartialUpdateThrottle()
        let projection = UnifiedSearchProjection(sources: searchPlans.map(\.source))

        let results = await MailConcurrentWork.map(searchPlans) { plan in
            let source = plan.source
            guard let backend = backendsByAccountID[source.sourceID.accountID] else {
                await MainActor.run { searchProgress.fail(source: source.sourceID, request: progressRequest) }
                return UnifiedInboxSearchLoadResult.missing(source.sourceID.accountID)
            }
            do {
                let headers = try await MailSearchExecution
                    .run(backend: backend, query: plan.query, sourceID: source.sourceID,
                         cachedPDFFolders: plan.cachedPDFFolders) { update in
                        await MainActor.run {
                            guard loadOwnership.accepts(loadRequest), UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
                                request: request, activeRequest: activeSearchRequest, currentSearchText: navigation.searchText,
                                currentSourceIDs: sourceSections.map(\.id)
                            ), let changes = searchProgress.applyChanges(
                                update,
                                source: source.sourceID,
                                request: progressRequest
                            )
                            else { return }
                            projection.accept(changes, from: source)
                            guard update.isComplete || throttleState.shouldPublishNow() else { return }
                            items = projection.publish()
                            if let selectedSource = navigation.selectedSourceID {
                                navigation.installPartialSearchHeaders(searchProgress.headers(for: selectedSource))
                            }
                        }
                    }
                return UnifiedInboxSearchLoadResult.results(
                    UnifiedInboxSearchPolicy.items(from: headers, source: source)
                )
            } catch is CancellationError {
                await MainActor.run { searchProgress.fail(source: source.sourceID, request: progressRequest) }
                return UnifiedInboxSearchLoadResult.cancelled
            } catch {
                await MainActor.run { searchProgress.fail(source: source.sourceID, request: progressRequest) }
                return UnifiedInboxSearchLoadResult.failure(error.localizedDescription)
            }
        }
        guard loadOwnership.accepts(loadRequest) else { return }
        for (index, result) in results.enumerated() {
            switch result {
            case .results(let sourceItems):
                loadedItems.append(contentsOf: sourceItems)
            case .failure(let message):
                let source = searchPlans[index].source
                loadedItems.append(contentsOf: UnifiedInboxSearchPolicy.items(
                    from: searchProgress.headers(for: source.sourceID),
                    source: source
                ))
                firstError = firstError ?? MailBackendError.backendSpecific(message: message)
            case .missing(let accountID):
                firstError = firstError ?? MailBackendError.notFound(id: accountID)
            case .cancelled:
                finishSearch(request, progressRequest: progressRequest)
                return
            }
        }

        guard loadOwnership.accepts(loadRequest), UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: activeSearchRequest,
            currentSearchText: navigation.searchText,
            currentSourceIDs: sourceSections.map(\.id)
        ) else {
            finishSearch(request, progressRequest: progressRequest)
            return
        }

        items = projection.finalItems(loadedItems)
        reconcileNavigationAfterItemsChanged(startsAtTop: true)
        let skippedCount = sourceSections.count - searchPlans.count
        if items.isEmpty, let firstError {
            errorMessage = MessageListPresentation.errorReason(for: firstError)
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .unifiedInbox,
                path: .search,
                error: firstError,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else if let firstError {
            partialLoadErrorStatus = searchProgress.hasFailure ? nil : MessageListPresentation
                .partialLoadErrorStatus(for: firstError)
            MailUIPerformanceDiagnostics.logListSearchFinished(
                surface: .unifiedInbox,
                execution: navigation.searchExecution,
                resultCount: items.count,
                skippedSourceCount: skippedCount,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else if unavailableServerCount > 0 {
            partialLoadErrorStatus = MessageListFooterStatus(
                message: String(
                    localized: "\(unavailableServerCount) mailboxes weren't searched, because their server can't search.",
                    bundle: .module
                ),
                actionTitle: String(localized: "Refresh", bundle: .module)
            )
            MailUIPerformanceDiagnostics.logListSearchFinished(
                surface: .unifiedInbox,
                execution: navigation.searchExecution,
                resultCount: items.count,
                skippedSourceCount: skippedCount,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else {
            MailUIPerformanceDiagnostics.logListSearchFinished(
                surface: .unifiedInbox,
                execution: navigation.searchExecution,
                resultCount: items.count,
                skippedSourceCount: skippedCount,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        }
        finishSearch(request, progressRequest: progressRequest)
    }

    private func finishSearch(_ request: UnifiedInboxSearchRequest, progressRequest: UUID) {
        guard searchProgress.request == progressRequest else { return }
        searchProgress.finish(request: progressRequest)
        guard activeSearchRequest == request else { return }
        activeSearchRequest = nil
        activeAttachmentSearchQueries = []
        isLoading = false
    }

    @ViewBuilder
    private var olderMessagesFooter: some View {
        if let loadMoreErrorStatus {
            MessageListFooterStatusView(status: loadMoreErrorStatus) { Task { await loadMore() } }
        } else if hasMorePages, trimmedSearchText.isEmpty {
            MessageListPageFooter(progress: pageProgress) { Task { await loadMore() } }
                .disabled(isLoading || isMutating)
        }
    }

    private var hasMorePages: Bool { pageCursors.values.contains(where: canPage) }

    private func canPage(_ cursor: UnifiedInboxPageCursor) -> Bool {
        cursor.nextPageToken != nil && navigation.mailboxFilter.sourceIDs?.contains(cursor.sourceID) != false
    }

    private func loadMore() async {
        guard !isWorkBlocked, !isMutating,
              hasMorePages,
              !isLoadingMore,
              !isLoading,
              MessageListReloadPolicy.operation(forSearchText: navigation.searchText) == .folder
        else { return }
        let loadRequest = loadOwnership.current
        defer { if loadOwnership.current == loadRequest { isLoadingMore = false } }
        isLoadingMore = true
        loadMoreErrorStatus = nil
        let revision = sourceSectionsRevisionProvider?()
        var updatedCursors = pageCursors
        var loadedItems: [UnifiedInboxItem] = []
        var didLoadAnyPage = false
        var firstError: (any Error)?
        let interval = MailUIPerformanceDiagnostics.beginInterval("Unified Inbox Load More")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }

        let orderedCursors = sourceSections.compactMap { pageCursors[$0.id] }.filter(canPage)
        let itemsAtStart = items
        let known = itemsAtStart.reduce(into: [MailSourceID: Set<MessageHeader.ID>]()) { ids, item in
            ids[item.sourceID, default: []].insert(item.header.id)
        }
        let backendsByAccountID = Dictionary(backends.map { ($0.account.id, $0) }) { _, latest in latest }
        let folders = Dictionary(sourceSections.map { ($0.id, $0.folders) }) { _, latest in latest }
        let results = await MailConcurrentWork.map(orderedCursors) { cursor in
            guard let backend = backendsByAccountID[cursor.sourceID.accountID],
                  ObjectIdentifier(backend) == cursor.backendIdentity, let token = cursor.nextPageToken else {
                return UnifiedInboxMoreLoadResult.missing(cursor.sourceID.accountID)
            }
            do {
                var filingError: (any Error)?
                let page = try await MessageListRefreshMerge.olderPage(
                    start: token, knownIDs: known[cursor.sourceID] ?? [], visited: cursor.visited,
                    fallbackStart: cursor.fallback
                ) { token in
                    let initial = try await backend.messages(in: cursor.inbox, sourceID: cursor.sourceID, pageToken: token)
                    let filed = try await SenderMoveRuntime.filePage(
                        initial, token: token, inbox: cursor.inbox, folders: folders[cursor.sourceID] ?? [],
                        sourceID: cursor.sourceID, backend: backend
                    )
                    filingError = filingError ?? filed.error
                    return filed.page
                }
                let updated = cursor.advanced(to: page.next, lastStart: page.lastStart, visited: page.visited)
                return UnifiedInboxMoreLoadResult.page(cursor: updated, headers: page.headers, filingError: filingError)
            } catch {
                return UnifiedInboxMoreLoadResult.failure(error.localizedDescription)
            }
        }
        #if os(macOS)
        await viewport.waitForScrollToPause()
        #endif
        guard loadOwnership.accepts(loadRequest) else { return }
        for result in results {
            switch result {
            case .page(let cursor, let headers, let filingError):
                firstError = firstError ?? filingError
                let sourceID = cursor.sourceID
                guard let section = sourceSections.first(where: { $0.id == sourceID }),
                      let identity = cursor.backendIdentity,
                      acceptsInboxPageLoad(request: loadRequest, sourceID: sourceID, backendIdentity: identity,
                                           folderIDs: Set(section.folders.map(\.id)), sourceRevision: revision) else { return }
                didLoadAnyPage = true
                recordRecentRecipients(headers, account: section.account)
                loadedItems.append(contentsOf: cursor.items(from: headers))
                updatedCursors[sourceID] = cursor
            case .failure(let message):
                firstError = firstError ?? MailBackendError.backendSpecific(message: message)
            case .missing(let accountID):
                firstError = firstError ?? MailBackendError.notFound(id: accountID)
            }
        }

        if !didLoadAnyPage, let firstError {
            loadMoreErrorStatus = MessageListPresentation.loadMoreErrorStatus(for: firstError)
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .unifiedInbox,
                path: .loadMore,
                error: firstError,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } else {
            let merged = items.sharesRetainedBuffer(with: itemsAtStart)
                ? UnifiedInboxPagination.mergePage(loadedItems, into: items)
                : (items: UnifiedInboxPagination.appendUniquePage(loadedItems, to: items), tailOnly: false)
            let tailOnly = merged.tailOnly && expandedThreadKeys.isEmpty && mailboxSortOrder == .newestFirst
                && pinnedMessageIDSet.isEmpty && localMessageWorkflowState == .defaults
            withTransaction(MessageListPageProgress.publication(tailOnly: tailOnly)) {
                if !items.sharesRetainedBuffer(with: merged.items) {
                    if !tailOnly { viewport.preservePosition() }
                    items = merged.items
                    reconcileNavigationAfterItemsChanged()
                }
                pageCursors = updatedCursors
            }
            if let firstError {
                partialLoadErrorStatus = MessageListPresentation.partialLoadErrorStatus(
                    for: firstError
                )
            }
            MailUIPerformanceDiagnostics.logListFinished(
                surface: .unifiedInbox,
                path: .loadMore,
                resultCount: loadedItems.count,
                hasMore: hasMorePages,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        }
        isLoadingMore = false
    }

    private func shouldLoadMore(
        visibleIndex: Int,
        visibleCount: Int
    ) -> Bool {
        UnifiedInboxPagination.shouldLoadMore(
            visibleIndex: visibleIndex,
            visibleCount: visibleCount,
            hasMore: hasMorePages,
            isLoadingMore: isLoadingMore,
            searchText: navigation.searchText
        )
    }

    private func applyWindowChange(_ change: UnifiedInboxWindowChange) {
        guard let amended = change.applying(to: items, cursors: pageCursors) else { return }
        // An in-flight merge captured the old rows before this event.
        if !isMutating, isLoading || isLoadingMore {
            loadOwnership.invalidate()
            isLoading = false
            isLoadingMore = false
            navigation.requestReload()
        }
        items = amended.items
        if !selectedItemIDs.isEmpty, !change.removed.isEmpty {
            subtractSelection(selectedItemIDs.subtracting(items.map(\.id)))
        }
        if navigation.selectedSourceID == amended.sourceID {
            reconcileNavigationAfterItemsChanged()
        }
    }

    private func applyLocalReadStateMutation(_ mutation: MailNavigationState.LocalReadStateMutation?) {
        guard let mutation else { return }
        let updatedIDs = Set(mutation.messageIDs)
        var rows = items
        var changed = false
        for index in rows.indices {
            guard rows[index].folder.id == mutation.folderID,
                  updatedIDs.contains(rows[index].header.id)
            else { continue }
            if let sourceID = mutation.sourceID, rows[index].sourceID != sourceID {
                continue
            }
            if rows[index].header.isRead != mutation.isRead {
                rows[index].header.isRead = mutation.isRead
                changed = true
            }
        }
        if changed { items = rows }
    }

    func openInNewWindow(_ item: UnifiedInboxItem) {
        onOpenInNewWindow?(item)
    }

    private func selectMessage(
        _ item: UnifiedInboxItem,
        claimsKeyboardFocus: Bool = true,
        clearsBulkSelection: Bool = true,
        expandsSelectedMessage: Bool = true
    ) {
        #if os(macOS)
        if claimsKeyboardFocus {
            // Pointer selection claims container focus too: the focused list
            // is the one arrow keys drive, matching Apple Mail's
            // selection tint. Automatic selection restore opts out so a
            // reload can't steal the key session.
            listKeyboardFocus = true
        }
        #endif
        #if os(iOS)
        if claimsKeyboardFocus { navigation.didOpenSearchResult() }
        #endif
        navigation.selectMessage(
            item.header,
            in: item.sourceID,
            headers: presentationSnapshot.navigationHeaders(for: item.sourceID),
            expandsSelectedMessage: expandsSelectedMessage
        )
        if clearsBulkSelection {
            selectedItemIDs.removeAll()
        }
        // Restoring a highlight after a mutation must not push a new reader on iPhone.
        if claimsKeyboardFocus { onSelectMessage?(item.header) }
    }

    /// - Parameter startsAtTop: For a new list such as search results: choose its first row when the selected
    ///   message isn't in it, whichever mailbox that row is from.
    private func reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: Bool = false, startsAtTop: Bool = false) {
        navigation.listGroupsConversations = groupByThread
        if let selectedSourceID = navigation.selectedSourceID {
            let sourceHeaders = presentationSnapshot.navigationHeaders(for: selectedSourceID)
            if startsAtTop, let selected = navigation.selectedMessageID,
               !sourceHeaders.contains(where: { $0.id == selected }),
               let first = presentationSnapshot.visibleItems.first {
                selectMessage(first, claimsKeyboardFocus: false, expandsSelectedMessage: false)
                return
            }
            let previousSelection = navigation.selectedMessageID
            navigation.replaceCurrentFolderHeaders(
                sourceHeaders,
                selectFirstIfNeeded: selectFirstIfNeeded
            )
            if isLoading, !startsAtTop, previousSelection != navigation.selectedMessageID {
                rowSelection.suppressReveal(of: navigation.selectedMessageID, in: selectedSourceID)
            }
            if navigation.selectedMessageID != nil {
                return
            }
        }
        guard selectFirstIfNeeded, let first = presentationSnapshot.visibleItems.first else { return }
        selectMessage(first, claimsKeyboardFocus: false, expandsSelectedMessage: false)
    }

    #if os(macOS)
    private var keyboardSelection: (order: UnifiedInboxKeyboardOrder, row: UnifiedInboxItem.ID?) {
        let snapshot = presentationSnapshot
        let row = snapshot.selectedRowID(
            selectedMessageID: navigation.selectedMessageID, selectedSourceID: navigation.selectedSourceID,
            expandedThreadIDs: expandedThreadKeys
        )
        return (snapshot.keyboardOrder(expandedThreadKeys: expandedThreadKeys), row)
    }

    #endif

    /// Parents in displayed order with expanded thread children spliced
    /// in after their parent. Keyboard navigation and Select All share this order.
    nonisolated static func keyboardNavigableSequence(
        parents: [UnifiedInboxItem],
        members: (String) -> [UnifiedInboxItem],
        expandedThreadKeys: Set<String>
    ) -> [UnifiedInboxItem] {
        guard !expandedThreadKeys.isEmpty else { return parents }
        var flattened: [UnifiedInboxItem] = []
        for item in parents {
            flattened.append(item)
            let threadKey = UnifiedInboxThreadGrouping.key(for: item)
            if expandedThreadKeys.contains(threadKey) {
                flattened.append(contentsOf: members(threadKey)
                    .filter { $0.id != item.id })
            }
        }
        return flattened
    }

    #if os(macOS)
    /// Fetches the row that ↓ opens, for people who made recent mail searchable.
    private func prepareNextMessage() {
        guard let backgroundIndexing, backgroundIndexing.mayPrepareNext else { return }
        let selection = keyboardSelection
        let next = selection.row == nil ? nil : selection.order.adjacent(to: selection.row, forward: true)
        backgroundIndexing.prepareNext(
            next?.header, sourceID: next?.sourceID,
            folders: sourceSections.first { $0.id == next?.sourceID }?.folders ?? []
        )
    }

    /// Moves selection to the next/previous row in displayed order —
    /// across sources, matching the merged timeline. The bulk set is
    /// preserved (MessageListView's contract) so Return can keep toggling
    /// rows into a selection after moving.
    private func selectAdjacentItem(forward: Bool, claimsKeyboardFocus: Bool = true) {
        let selection = keyboardSelection
        if let item = selection.order.adjacent(to: selection.row, forward: forward) {
            selectMessage(item, claimsKeyboardFocus: claimsKeyboardFocus, clearsBulkSelection: false)
        }
    }

    /// → expands the selected thread; ← collapses it, or moves from a reply
    /// to its parent. A collapsed thread keeps an older selected reply
    /// selected; its parent row shows it.
    private func handleThreadDisclosureKey(_ press: KeyPress) -> KeyPress.Result {
        guard let direction = MessageListKeyboardNavigation.threadDirection(for: press.key, modifiers: press.modifiers)
        else { return .ignored }
        let selection = keyboardSelection
        let action = direction == .expand
            ? selection.order.model.rightArrowAction(from: selection.row)
            : selection.order.model.leftArrowAction(from: selection.row)
        guard let action else { return .ignored }
        listKeyboardFocus = true
        switch action {
        case .select(let id):
            if let item = selection.order.item(for: id) {
                selectMessage(item, claimsKeyboardFocus: true, clearsBulkSelection: false)
            }
        case .expand(let threadKey):
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                _ = expandedThreadKeys.insert(threadKey)
            }
        case .collapse(let threadKey):
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                _ = expandedThreadKeys.remove(threadKey)
            }
        }
        return .handled
    }

    /// Single-key mail actions with the list focused (#300).
    private func performSingleKeyShortcut(_ shortcut: MailSingleKeyShortcut) -> Bool {
        guard navigation.presentedSheet == nil else { return false }
        if shortcut == .previous || shortcut == .next {
            selectAdjacentItem(forward: shortcut == .next)
            return true
        }
        guard selectedItemIDs.isEmpty, !isMutationActionBlocked, let action = shortcut.menuAction,
              let item = presentationSnapshot.shortcutTarget(
                  messageID: navigation.selectedMessageID,
                  source: navigation.selectedSourceID
              ),
              contextMenuPresentation(for: item).action(action)?.isEnabled == true else { return false }
        performRowMailAction(action, for: item)
        return true
    }

    /// Return activates the selected row like a click: drafts reopen in
    /// the composer, multi-message threads expand, bulk mode toggles.
    private func activateSelectedItemFromKeyboard() {
        let selection = keyboardSelection
        guard let item = selection.order.item(for: selection.row) else { return }
        if !selectedItemIDs.isEmpty {
            toggleSelection(for: item)
            return
        }
        if item.folder.role == .drafts,
           composeActions.openDraft(item.header, sourceID: item.sourceID) {
            return
        }
        let threadKey = UnifiedInboxThreadGrouping.key(for: item)
        guard (presentationSnapshot.threadCounts[threadKey] ?? 1) > 1 else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            MessageListInlineExpansion.toggle(
                threadID: threadKey,
                in: &expandedThreadKeys
            )
        }
    }
    #endif

    private func toggleSelection(for item: UnifiedInboxItem) {
        #if os(iOS)
        // The row's Select action enters the explicit selection mode, which then
        // outlasts unticking the last row until the user taps Cancel.
        if !isInSelectionMode {
            navigation.isSelecting = true
        }
        #endif
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    /// Unticks rows an action has consumed. When that empties the selection, selection mode
    /// ends too, as in iOS Mail.
    private func subtractSelection(_ ids: Set<UnifiedInboxItem.ID>) {
        let hadSelection = !selectedItemIDs.isEmpty
        selectedItemIDs.subtract(ids)
        if hadSelection, selectedItemIDs.isEmpty {
            navigation.endSelection()
        }
    }

    private func isSwipeMorePresented(for id: UnifiedInboxItem.ID) -> Binding<Bool> {
        Binding(
            get: { swipeMoreItem?.id == id },
            set: { isPresented in
                if !isPresented, swipeMoreItem?.id == id {
                    swipeMoreItem = nil
                }
            }
        )
    }

    /// Whether rows show selection circles: the explicit mode or any ticked row.
    private var isInSelectionMode: Bool {
        navigation.isSelecting || !selectedItemIDs.isEmpty
    }

    private var usesCompactMessageRows: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Pull to refresh fetches from every account through the root's refresh, like the
    /// Refresh command, then reloads. An active search only re-runs the search.
    private func pullToRefresh() async {
        guard let onRefresh, trimmedSearchText.isEmpty else {
            await reloadVisibleItems()
            return
        }
        if await onRefresh() == nil {
            await reloadVisibleItems()
        }
    }

    private func togglePinned(_ item: UnifiedInboxItem) {
        do {
            pinnedMessageIDsRaw = try MailPinnedMessages.toggling(
                sourceID: item.sourceID, messageID: item.header.id, in: pinnedMessageIDsRaw
            )
            refreshPinnedMessageIDSet()
        } catch {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
        }
    }

    private func refreshPinnedMessageIDSet() {
        pinnedMessageIDSet = UnifiedInboxPresentationSnapshot.pinnedMessageIDs(from: pinnedMessageIDsRaw)
    }

    private func bulkSetRead(_ isRead: Bool) async {
        await setRead(isRead, for: bulkTargetItems)
    }

    private func bulkSetFlag(_ isFlagged: Bool) async {
        // One flag is enough to find a conversation again, but Unflag has to clear them all.
        await setFlagged(isFlagged, for: isFlagged ? selectedItems : bulkTargetItems)
    }

    private func bulkArchive() async {
        await archive(bulkTargetItems)
    }

    private func bulkMove(to destination: Folder) async {
        await move(bulkTargetItems, to: destination)
    }

    private func bulkDelete() async {
        await delete(bulkTargetItems)
    }

    private func setRead(_ isRead: Bool, for targetItems: [UnifiedInboxItem]) async {
        let targetItems = targetItems.filter { $0.header.isRead != isRead }
        guard !targetItems.isEmpty else { return }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var actions: [UndoableMutation?] = []
        await performMutation(targetItems) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            func addUndo(_ headers: [MessageHeader]) {
                actions.append(MailFlagUndo.action(
                    .read,
                    originals: headers,
                    newValue: isRead,
                    sourceID: sourceID,
                    backend: backend,
                    description: MailFlagUndo.description(.read, value: isRead)
                ))
            }
            do {
                try await backend.setRead(isRead, for: group.messageIDs, sourceID: sourceID)
                addUndo(group.headers)
            } catch let error as PartialMutationError {
                addUndo(group.containing(only: error.completedMessageIDs)?.headers ?? [])
                throw error
            }
        } optimisticUpdate: { item in
            item.header.isRead = isRead
        }
        undoQueue?.registerBatch(actions, description: MailFlagUndo.description(.read, value: isRead), lease: undoLease)
    }

    private func setFlagged(_ isFlagged: Bool, for targetItems: [UnifiedInboxItem]) async {
        let targetItems = targetItems.filter { $0.header.isFlagged != isFlagged }
        guard !targetItems.isEmpty else { return }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var actions: [UndoableMutation?] = []
        await performMutation(targetItems) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            func addUndo(_ headers: [MessageHeader]) {
                actions.append(MailFlagUndo.action(
                    .flagged,
                    originals: headers,
                    newValue: isFlagged,
                    sourceID: sourceID,
                    backend: backend,
                    description: MailFlagUndo.description(.flagged, value: isFlagged)
                ))
            }
            do {
                try await backend.setFlagged(isFlagged, for: group.messageIDs, sourceID: sourceID)
                addUndo(group.headers)
            } catch let error as PartialMutationError {
                addUndo(group.containing(only: error.completedMessageIDs)?.headers ?? [])
                throw error
            }
        } optimisticUpdate: { item in
            item.header.isFlagged = isFlagged
        }
        undoQueue?.registerBatch(actions, description: MailFlagUndo.description(.flagged, value: isFlagged), lease: undoLease)
    }

    private func moveFolderCandidates(for item: UnifiedInboxItem) -> [Folder] {
        guard let section = sourceSections.filter({ $0.id == item.sourceID }).first else {
            return []
        }
        return MessageCommandPresentation.moveFolderCandidates(
            from: section.folders,
            currentFolderID: item.folder.id
        )
    }

    private func junkActionTitle(for item: UnifiedInboxItem) -> String? {
        guard let section = sourceSections.first(where: { $0.id == item.sourceID }) else {
            return nil
        }
        return MessageCommandPresentation.junkActionTitle(
            currentFolder: item.folder,
            capabilities: backend(for: item.sourceID)?.capabilities ?? [],
            folders: section.folders
        )
    }

    private var bulkMoveFolderCandidates: [Folder] {
        guard let sourceID = selectedItems.first?.sourceID,
              selectedItems.allSatisfy({ $0.sourceID == sourceID }),
              let section = sourceSections.first(where: { $0.id == sourceID }) else {
            return []
        }
        return MessageCommandPresentation.moveFolderCandidates(
            from: section.folders,
            currentFolderID: nil
        )
    }

    /// Swipe and hover leave Archive out for a draft that exists only on this device;
    /// menus show it disabled.
    private func offersArchive(for item: UnifiedInboxItem) -> Bool {
        item.archiveFolder != nil && !item.header.isOnlyOnThisDevice
    }

    /// Says why `targets` cannot be filed. The whole selection stays put, because moving
    /// only a part of it would look as if every message had moved.
    private func blocksFiling(_ targets: [UnifiedInboxItem]) -> Bool {
        guard let message = MailFilingPolicy.blockedMessage(for: targets.map(\.header)) else { return false }
        mutationErrorStatus = MessageListPresentation.mutationErrorStatus(
            for: MailBackendError.backendSpecific(message: message)
        )
        return true
    }

    private func move(_ item: UnifiedInboxItem, to destination: Folder) async {
        await move([item], to: destination)
    }

    private func move(_ targetItems: [UnifiedInboxItem], to destination: Folder) async {
        let targetItems = targetItems.filter { $0.folder.id != destination.id }
        guard !targetItems.isEmpty else { return }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var receipts: [MailMoveUndo?] = []
        await performMutation(targetItems, removeFromList: true) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            try await receipts.append(backend.moveWithUndo(
                messageIDs: group.messageIDs, from: group.folder, to: destination, sourceID: sourceID
            ))
        } optimisticUpdate: { _ in }
        undoQueue?.registerMoves(
            receipts,
            description: String(localized: "Moved to \(destination.name)", bundle: .module),
            lease: undoLease
        )
    }

    private func archive(_ item: UnifiedInboxItem) async {
        await archive([item])
    }

    private func archive(_ targetItems: [UnifiedInboxItem]) async {
        let targetItems = targetItems.filter { $0.folder.id != $0.archiveFolder?.id }
        guard !targetItems.isEmpty, !blocksFiling(targetItems) else { return }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var receipts: [MailMoveUndo?] = []
        await performMutation(targetItems, removeFromList: true) { group in
            guard let archiveFolder = group.archiveFolder, let backend = backend(for: group.sourceID) else {
                throw MailBackendError.notFound(id: group.sourceID.mailboxID)
            }
            try await receipts.append(backend.moveWithUndo(
                messageIDs: group.messageIDs, from: group.folder, to: archiveFolder, sourceID: group.sourceID
            ))
        } optimisticUpdate: { _ in }
        undoQueue?.registerMoves(receipts, description: String(localized: "Archived", bundle: .module), lease: undoLease)
    }

    private func setJunk(_ isJunk: Bool, for item: UnifiedInboxItem) async {
        guard !blocksFiling([item]) else { return }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var actions: [UndoableMutation?] = []
        await performMutation([item], removeFromList: true) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID),
                  let section = sourceSections.first(where: { $0.id == sourceID }) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            try await actions.append(MailJunkUndo.perform(isJunk, header: item.header, folders: section.folders,
                                                          sourceID: sourceID, backend: backend, lease: undoLease))
        } optimisticUpdate: { _ in }
        undoQueue?.registerBatch(actions, description: MailJunkUndo.description(isJunk), lease: undoLease)
    }

    /// A delete is permanent when the source has no Trash (local folders,
    /// ADR-0077), the message is already inside Trash or the draft exists only
    /// on this device — confirm first.
    private func isPermanentDelete(for item: UnifiedInboxItem) -> Bool {
        MailUndoableDelete.isPermanentDelete(
            of: item.header, from: item.folder.id, folders: foldersForPermanentDelete(of: item)
        )
    }

    private func deleteConfirmation(for items: [UnifiedInboxItem]) -> MailDeleteConfirmation {
        var confirmation = MailDeleteConfirmation()
        for item in items {
            confirmation.add(item.header, from: item.folder.id, folders: foldersForPermanentDelete(of: item))
        }
        return confirmation
    }

    private func foldersForPermanentDelete(of item: UnifiedInboxItem) -> [Folder] {
        sourceSections.first { $0.id == item.sourceID }?.folders ?? []
    }

    private func delete(_ item: UnifiedInboxItem) async {
        await delete([item])
    }

    /// After the question that says the selected messages can't be brought back.
    private func deleteSelectionForGood() {
        Task { await delete(bulkTargetItems, confirmedPermanent: true) }
    }

    private func delete(_ targetItems: [UnifiedInboxItem], confirmedPermanent: Bool = false) async {
        if !confirmedPermanent,
           targetItems.contains(where: { isPermanentDelete(for: $0) }) {
            isBulkPermanentDeletePresented = true
            return
        }
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        var receipts: [MailMoveUndo?] = []
        await performMutation(targetItems, removeFromList: true) { group in
            let sourceID = group.sourceID
            guard let backend = backend(for: sourceID) else {
                throw MailBackendError.notFound(id: sourceID.accountID)
            }
            let folders = sourceSections.first { $0.id == sourceID }?.folders ?? []
            try await receipts.append(MailUndoableDelete.perform(
                messageIDs: group.messageIDs, from: group.folder, folders: folders, sourceID: sourceID, backend: backend
            ))
        } optimisticUpdate: { _ in }
        undoQueue?.registerMoves(receipts, description: String(localized: "Deleted", bundle: .module), lease: undoLease)
    }

    private func snoozePendingItems(until wakeAt: Date) {
        let items = pendingSnoozeItems
        pendingSnoozeItems = []
        snooze(items: items, until: wakeAt)
    }

    private func snooze(items targetItems: [UnifiedInboxItem], until wakeAt: Date) {
        guard !targetItems.isEmpty else { return }
        let itemsBySource = Dictionary(grouping: targetItems, by: \.sourceID)
        var backendsBySource: [MailSourceID: any MailBackend] = [:]
        var foldersBySource: [MailSourceID: [Folder]] = [:]
        var folderIDsBySource: [MailSourceID: Set<Folder.ID>] = [:]
        for (sourceID, sourceItems) in itemsBySource {
            guard let section = sourceSections.first(where: { $0.id == sourceID }),
                  let currentBackend = backend(for: sourceID),
                  currentBackend.account.id == sourceID.accountID,
                  sourceItems.allSatisfy({ item in section.folders.contains { $0.id == item.folder.id } }) else {
                mutationErrorStatus = MessageListPresentation.mutationErrorStatus(
                    for: LocalMessageWorkflowConversationCacheError.sourceUnavailable
                )
                return
            }
            backendsBySource[sourceID] = currentBackend
            foldersBySource[sourceID] = section.folders
            folderIDsBySource[sourceID] = Set(sourceItems.map(\.folder.id))
        }

        workflowSnoozeLookupTask?.cancel()
        workflowSnoozeRequestGeneration += 1
        let generation = workflowSnoozeRequestGeneration
        let expectedState = freshWorkflowState()
        let backendIdentities = backendsBySource.mapValues { ObjectIdentifier($0) }
        let sourceIDs = Set(itemsBySource.keys)
        let expectedSourceRevision = sourceSectionsRevisionProvider?()
        let targetCandidates = targetItems.map {
            LocalMessageWorkflowCandidate(sourceID: $0.sourceID, header: $0.header)
        }
        mutationErrorStatus = nil

        workflowSnoozeLookupTask = Task { @MainActor in
            do {
                var candidates: [LocalMessageWorkflowCandidate] = []
                for (sourceID, sourceItems) in itemsBySource {
                    guard let sourceBackend = backendsBySource[sourceID],
                          let sourceFolders = foldersBySource[sourceID] else {
                        throw LocalMessageWorkflowConversationCacheError.sourceUnavailable
                    }
                    let sourceCandidates = try await LocalMessageWorkflowConversationCache.candidates(
                        backend: sourceBackend,
                        sourceID: sourceID,
                        folders: sourceFolders,
                        anchors: sourceItems.map(\.header),
                        isCurrent: {
                            isCurrentWorkflowSnoozeLookup(
                                generation: generation,
                                sourceIDs: sourceIDs,
                                backendIdentities: backendIdentities,
                                folderIDs: folderIDsBySource,
                                sourceRevision: expectedSourceRevision
                            )
                        }
                    )
                    candidates.append(contentsOf: sourceCandidates)
                }
                guard isCurrentWorkflowSnoozeLookup(
                    generation: generation,
                    sourceIDs: sourceIDs,
                    backendIdentities: backendIdentities,
                    folderIDs: folderIDsBySource,
                    sourceRevision: expectedSourceRevision
                ) else { return }

                guard let transaction = LocalMessageWorkflowSnoozeTransaction.applying(
                    candidates: candidates,
                    affectedCandidates: targetCandidates,
                    basedOn: expectedState,
                    latestState: { freshWorkflowState() },
                    mutation: { state, projection in
                        let result = LocalMessageWorkflowConversationMutationPolicy.snoozing(
                            targetCandidates,
                            until: wakeAt,
                            projection: projection,
                            in: state
                        )
                        return (state: result.state, value: result)
                    }
                ) else {
                    workflowSnoozeLookupTask = nil
                    mutationErrorStatus = MessageListPresentation.mutationErrorStatus(
                        for: LocalMessageWorkflowConversationCacheError.workflowChanged
                    )
                    return
                }
                guard isCurrentWorkflowSnoozeLookup(
                    generation: generation,
                    sourceIDs: sourceIDs,
                    backendIdentities: backendIdentities,
                    folderIDs: folderIDsBySource,
                    sourceRevision: expectedSourceRevision
                ) else { return }
                let result = transaction.value
                workflowSnoozeLookupTask = nil
                saveLocalMessageWorkflowState(result.state)
                removeSelectionAndReconcileAfterLocalWorkflowMutation(targetItems)
                pushLocalWorkflowUndo(
                    description: WorkflowUndoText.snoozed(targetItems.count),
                    previousState: transaction.previousState
                )
                if !result.limitedMessageIDs.isEmpty {
                    mutationErrorStatus = MessageListFooterStatus(
                        message: WorkflowUndoText.snoozedWithoutConversation(targetItems.count),
                        actionTitle: String(localized: "Refresh", bundle: .module)
                    )
                }
            } catch {
                guard isCurrentWorkflowSnoozeLookup(
                    generation: generation,
                    sourceIDs: sourceIDs,
                    backendIdentities: backendIdentities,
                    folderIDs: folderIDsBySource,
                    sourceRevision: expectedSourceRevision
                ) else { return }
                workflowSnoozeLookupTask = nil
                if !(error is CancellationError) {
                    mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
                }
            }
        }
    }

    private func clearSnooze(items targetItems: [UnifiedInboxItem]) {
        guard !targetItems.isEmpty else { return }
        let candidates = targetItems.map {
            LocalMessageWorkflowCandidate(sourceID: $0.sourceID, header: $0.header)
        }
        let currentState = freshWorkflowState()
        let allCandidates = (smartView?.workflowMode == .snoozed ? snoozedCacheCandidates : items).map {
            LocalMessageWorkflowCandidate(sourceID: $0.sourceID, header: $0.header)
        }
        guard let transaction = LocalMessageWorkflowSnoozeTransaction.applying(
            candidates: allCandidates,
            affectedCandidates: candidates,
            basedOn: currentState,
            latestState: { freshWorkflowState() },
            mutation: { state, projection in
                let nextState = LocalMessageWorkflowConversationMutationPolicy.clearingSnooze(
                    candidates, projection: projection, in: state
                )
                return (state: nextState, value: ())
            }
        ) else { return }
        saveLocalMessageWorkflowState(transaction.state)
        removeSelectionAndReconcileAfterLocalWorkflowMutation(targetItems)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.unsnoozed(targetItems.count),
            previousState: transaction.previousState
        )
    }

    private func markDone(items targetItems: [UnifiedInboxItem]) {
        guard !targetItems.isEmpty else { return }
        let previousState = localMessageWorkflowState
        let nextState = LocalMessageWorkflowStatePolicy.markingDone(
            sourceMessageIDs(for: targetItems),
            in: localMessageWorkflowState
        )
        saveLocalMessageWorkflowState(nextState)
        removeSelectionAndReconcileAfterLocalWorkflowMutation(targetItems)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.markedDone(targetItems.count),
            previousState: previousState
        )
    }

    private func clearDone(items targetItems: [UnifiedInboxItem]) {
        guard !targetItems.isEmpty else { return }
        let previousState = localMessageWorkflowState
        let nextState = LocalMessageWorkflowStatePolicy.clearingDone(
            sourceMessageIDs(for: targetItems),
            in: localMessageWorkflowState
        )
        saveLocalMessageWorkflowState(nextState)
        removeSelectionAndReconcileAfterLocalWorkflowMutation(targetItems)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.markedNotDone(targetItems.count),
            previousState: previousState
        )
    }

    private func sourceMessageIDs(
        for items: [UnifiedInboxItem]
    ) -> [SourceMessageID] {
        items.map {
            SourceMessageID(sourceID: $0.sourceID, messageID: $0.header.id)
        }
    }

    private func singleMoveSourceID(for items: [UnifiedInboxItem]) -> MailSourceID? {
        let sourceIDs = Set(items.map(\.sourceID))
        return sourceIDs.count == 1 ? sourceIDs.first : nil
    }

    private func singleCurrentFolderID(for items: [UnifiedInboxItem]) -> Folder.ID? {
        let folderIDs = Set(items.map(\.folder.id))
        return folderIDs.count == 1 ? folderIDs.first : nil
    }

    /// Membership view of the workflow state, materialized once per state
    /// change — each row's snooze/done/note check is then O(1).
    private var workflowLookup: LocalMessageWorkflowLookup {
        workflowLookupCache.lookup(for: localMessageWorkflowState)
    }

    private var workflowConversationProjection: LocalMessageWorkflowConversationProjection {
        workflowConversationProjectionCache.projection(
            for: smartView?.workflowMode == .snoozed ? snoozedCacheCandidates : items,
            state: localMessageWorkflowState
        )
    }

    private func freshWorkflowState() -> LocalMessageWorkflowState {
        currentWorkflowStateProvider?() ?? localMessageWorkflowState
    }

    private func invalidatePendingSnoozeLookup() {
        workflowSnoozeRequestGeneration += 1
        workflowSnoozeLookupTask?.cancel()
        workflowSnoozeLookupTask = nil
    }

    private func isCurrentWorkflowSnoozeLookup(
        generation: Int,
        sourceIDs: Set<MailSourceID>,
        backendIdentities: [MailSourceID: ObjectIdentifier],
        folderIDs: [MailSourceID: Set<Folder.ID>],
        sourceRevision: Int?
    ) -> Bool {
        guard !Task.isCancelled, workflowSnoozeRequestGeneration == generation else { return false }
        if let sourceSectionsRevisionProvider,
           sourceSectionsRevisionProvider() != sourceRevision { return false }
        for sourceID in sourceIDs {
            guard let section = sourceSections.first(where: { $0.id == sourceID }),
                  let expectedFolders = folderIDs[sourceID],
                  expectedFolders.isSubset(of: Set(section.folders.map(\.id))) else { return false }
            if let isSourceAvailable, !isSourceAvailable(sourceID) { return false }
            guard let backendIdentity = backendIdentities[sourceID],
                  LocalMessageWorkflowSnoozeOwnership.isCurrentBackend(
                      backendIdentity: backendIdentity,
                      sourceID: sourceID,
                      in: currentBackendsProvider?() ?? backends
                  ) else { return false }
        }
        return true
    }

    private func isSnoozed(_ item: UnifiedInboxItem) -> Bool {
        workflowConversationProjection.isSnoozed(
            SourceMessageID(sourceID: item.sourceID, messageID: item.header.id),
            header: item.header,
            at: Date()
        )
    }

    private func isDone(_ item: UnifiedInboxItem) -> Bool {
        workflowLookup.isDone(
            SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
        )
    }

    private func isKeptOffline(_ item: UnifiedInboxItem) -> Bool {
        MessageOfflineRetentionOverrideStore().isKeptOffline(
            SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
        )
    }

    private func hasNote(_ item: UnifiedInboxItem) -> Bool {
        workflowLookup.note(
            for: SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
        ) != nil
    }

    /// Toggles the per-message "keep offline" pin (#268). On pin we make a
    /// best-effort body fetch (errors swallowed) so a cached copy is more likely
    /// to exist; the pin then exempts the body from the retention sweep.
    /// Un-pinning only clears the pin; it does not evict the cached body.
    private func toggleKeepOffline(_ item: UnifiedInboxItem) {
        let store = MessageOfflineRetentionOverrideStore()
        let id = SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
        let nowKept = !store.isKeptOffline(id)
        store.setKeptOffline(nowKept, for: id)
        if nowKept, let backend = backend(for: item.sourceID) {
            Task { _ = try? await backend.body(for: item.header.id, sourceID: item.sourceID) }
        }
    }

    private func saveLocalMessageWorkflowState(_ state: LocalMessageWorkflowState) {
        localMessageWorkflowState = state
    }

    private func removeSelectionAndReconcileAfterLocalWorkflowMutation(
        _ targetItems: [UnifiedInboxItem]
    ) {
        let targetIDs = Set(targetItems.map(\.id))
        let removedSelectedMessage = targetItems.contains { item in
            navigation.selectedSourceID == item.sourceID
                && navigation.selectedMessageID == item.header.id
        }
        subtractSelection(targetIDs)
        if removedSelectedMessage {
            navigation.selectedMessageID = nil
        }
        reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: removedSelectedMessage)
    }

    private func pushLocalWorkflowUndo(
        description: String,
        previousState: LocalMessageWorkflowState
    ) {
        undoQueue?.push(UndoableMutation(description: description) {
            await MainActor.run {
                localMessageWorkflowState = previousState
                reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: true)
            }
        })
    }

    private func performMutation(
        _ targetItems: [UnifiedInboxItem],
        removeFromList: Bool = false,
        operation: (UnifiedInboxMutationGroup) async throws -> Void,
        optimisticUpdate: (inout UnifiedInboxItem) -> Void
    ) async {
        guard !targetItems.isEmpty, !isMutationActionBlocked else { return }
        let rollback = UnifiedInboxMutationRollback(
            items: items,
            selectedItemIDs: selectedItemIDs,
            navigation: navigation
        )
        let targetIDs = Set(targetItems.map(\.id))
        isMutating = true
        mutationErrorStatus = nil
        if removeFromList {
            let removedSelectedMessage = targetItems.contains { item in
                navigation.selectedSourceID == item.sourceID
                    && navigation.selectedMessageID == item.header.id
            }
            items.removeAll { targetIDs.contains($0.id) }
            reconcileNavigationAfterItemsChanged(selectFirstIfNeeded: removedSelectedMessage)
        } else {
            var rows = items
            var replacements: [MessageHeader.ID: MessageHeader] = [:]
            for index in rows.indices where targetIDs.contains(rows[index].id) {
                optimisticUpdate(&rows[index])
                if rows[index].sourceID == navigation.selectedSourceID {
                    replacements[rows[index].header.id] = rows[index].header
                }
            }
            items = rows
            navigation.updateHeaders(ids: Set(replacements.keys)) { header in
                if let updated = replacements[header.id] { header = updated }
            }
        }
        subtractSelection(targetIDs)
        let selectionRevision = navigation.readerSelectionRevision

        let request = loadOwnership.begin()
        isLoading = false
        isLoadingMore = false
        var failedItemIDs: Set<UnifiedInboxItem.ID> = []
        var firstError: (any Error)?
        for group in UnifiedInboxMutationGroup.ordered(targetItems) {
            do {
                try await operation(group)
                await onMutation(group.event(removing: removeFromList))
            } catch {
                // The server may have accepted some of the messages. Undo only the others.
                let completed = (error as? PartialMutationError)
                    .flatMap { group.containing(only: $0.completedMessageIDs) }
                failedItemIDs.formUnion(Set(group.items.map(\.id)).subtracting(completed?.items.map(\.id) ?? []))
                firstError = firstError ?? error
                if let completed { await onMutation(completed.event(removing: removeFromList)) }
            }
        }
        guard loadOwnership.accepts(request) else {
            isMutating = false
            return
        }
        if let firstError {
            let restored = rollback.restoring(failedItemIDs: failedItemIDs, in: items)
            items = restored.items
            selectedItemIDs = restored.selectedItemIDs
            rollback.restoreFailedReader(
                in: navigation,
                failedItemIDs: failedItemIDs,
                expectedSelectionRevision: selectionRevision
            )
            reconcileNavigationAfterItemsChanged()
            let failedCount = failedItemIDs.count
            mutationErrorStatus = MessageListFooterStatus(
                message: String(localized: "\(failedCount) messages couldn't be changed.", bundle: .module)
                    + " " + firstError.localizedDescription,
                actionTitle: String(localized: "Refresh", bundle: .module)
            )
        }
        isMutating = false
    }

    private func backend(for sourceID: MailSourceID) -> (any MailBackend)? {
        (currentBackendsProvider?() ?? backends).first { $0.account.id == sourceID.accountID }
    }

    private func saveMessageAsEML(_ item: UnifiedInboxItem) {
        #if canImport(AppKit)
        Task {
            do {
                guard let backend = backend(for: item.sourceID) else {
                    throw MailBackendError.notConnected
                }
                let rawMessageData = try await backend.rawMessageData(for: item.header.id, sourceID: item.sourceID)
                _ = try await MainActor.run {
                    try MessageEMLExport.presentSavePanel(header: item.header, rawMessageData: rawMessageData)
                }
            } catch {
                mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            }
        }
        #endif
    }
}

/// Follows only its own values, like `MessageListView`.
extension UnifiedInboxListView: Equatable {
    nonisolated static func == (lhs: UnifiedInboxListView, rhs: UnifiedInboxListView) -> Bool {
        isSameOnMainThread { inputs.allSatisfy { $0.isSame(lhs, rhs) } }
    }

    /// Every value the window gives the list. A test checks that none is missing.
    static let inputs: [MailListInput<UnifiedInboxListView>] = [
        .init("_navigation") { $0.navigation === $1.navigation },
        .value("givenWorkflowState") { $0.givenWorkflowState },
        .value("backends") { $0.backends.map(ObjectIdentifier.init) },
        .init("sourceSections") { lhs, rhs in
            // Without the shared count the list shows the accounts' own.
            rhs.unreadCount == nil
                ? lhs.sourceSections == rhs.sourceSections
                : lhs.sourceSections.isSame(exceptUnreadCounts: rhs.sourceSections)
        },
        .value("sourceSectionsRevision") { $0.sourceSectionsRevision },
        .value("canFileLocally") { $0.canFileLocally },
        .value("accountOwnedMailboxEmailsByAccountID") { $0.accountOwnedMailboxEmailsByAccountID },
        .value("smartView") { $0.smartView },
        .value("isCrossAccountFolderSearch") { $0.isCrossAccountFolderSearch },
        .value("savedSearchID") { $0.savedSearchID },
        .value("savedSearchTitle") { $0.savedSearchTitle },
        .value("paneTitle") { $0.paneTitle },
        .init("unreadCount") { $0.unreadCount === $1.unreadCount },
        .value("savedSearchQuery") { $0.savedSearchQuery },
        .value("isMutationWorkBlocked") { $0.isMutationWorkBlocked },
        .value("isWorkBlocked") { $0.isWorkBlocked },
        .value("composeActions") { $0.composeActions.isBlocked },
        .value("aiBackendsByAccountID") { $0.aiBackendsByAccountID.mapValues(\.identifier) },
        .value("aiBackendRevision") { $0.aiBackendRevision },
        .init("triageStore") { $0.triageStore === $1.triageStore },
        .action("_localMessageWorkflowState") { _ in true },
        .action("currentBackendsProvider") { $0.currentBackendsProvider != nil },
        .action("currentWorkflowStateProvider") { $0.currentWorkflowStateProvider != nil },
        .action("sourceSectionsRevisionProvider") { $0.sourceSectionsRevisionProvider != nil },
        .action("isSourceAvailable") { $0.isSourceAvailable != nil },
        .action("currentSourceSectionsProvider") { _ in true },
        .action("followUpSettingsProvider") { _ in true },
        .action("currentSourceSectionsRevisionProvider") { _ in true },
        .action("onSelectMessage") { $0.onSelectMessage != nil },
        .action("onOpenInNewWindow") { $0.onOpenInNewWindow != nil },
        .action("onMutation") { _ in true },
        .action("onRefresh") { $0.onRefresh != nil },
    ]
}
