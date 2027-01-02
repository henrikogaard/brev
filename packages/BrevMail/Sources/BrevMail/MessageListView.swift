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
import Observation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

func performDirectMessageActionFeedback(
    _ feedback: MessageCommandPresentation.DirectActionFeedback
) {
    #if os(iOS)
    switch feedback {
    case .impact:
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    case .warning:
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
    #endif
}

/// Message list for the currently selected folder.
///
/// Loads `MessageHeader`s lazily from the backend; updates when the
/// selected folder changes. Selection writes back into
/// `MailNavigationState`.
public struct MessageListView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.mailListHasUnfoldedReader) private var hasUnfoldedReader
    #if os(macOS)
    @Environment(BackgroundRecentIndexingCoordinator.self) private var backgroundIndexing: BackgroundRecentIndexingCoordinator?
    #endif
    @Environment(\.undoQueue) private var undoQueue
    @Environment(\.networkMonitor) private var networkMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Bindable private var navigation: MailNavigationState
    @StableBinding private var localMessageWorkflowState: LocalMessageWorkflowState
    /// The state behind the binding when the window made this list, to tell later whether it changed.
    private let givenWorkflowState: LocalMessageWorkflowState
    private let backend: any MailBackend
    private let currentBackendsProvider: (@MainActor () -> [any MailBackend])?
    private let currentWorkflowStateProvider: (@MainActor () -> LocalMessageWorkflowState)?
    private let sourceSectionsRevisionProvider: (() -> Int)?
    private let isSourceAvailable: ((MailSourceID) -> Bool)?
    private let sourceID: MailSourceID?
    /// Whether Copy/Move to Local Folder may be offered (ADR-0077, macOS).
    private let canFileLocally: Bool
    private let accountOwnedMailboxEmails: Set<String>
    private let folder: Folder?
    private let folderDisplayName: String?
    private let paneTitle: String?
    private let paneContext: String?
    private let unreadCount: MailListUnreadCount?
    private let allFolders: [Folder]
    private let searchSyntaxDescription: ServerSearchSyntaxDescription?
    private let isMutationWorkBlocked: Bool
    private let isWorkBlocked: Bool
    private let composeActions: MailComposePresentationActions
    private let onSelectMessage: ((MessageHeader) -> Void)?
    private let onMutation: (MailEvent) async -> Void
    private let onUnreadCountChanged: (Folder.ID, Int) -> Void
    private let onOpenInNewWindow: ((MessageHeader) -> Void)?
    /// Pull-to-refresh handler. The mailbox root passes its full refresh (fetch from the
    /// server, then reload) so a pull behaves like the Refresh command. It returns nil when
    /// the refresh never reached the backend; nil here reloads the cached list only.
    private let onRefresh: (() async -> Bool?)?
    private let aiBackend: (any AIBackend)?
    private let aiBackendRevision: Int
    private let triageStore: OnDeviceThreadTriageStore?

    @State private var loadedFolderHeaders: [MessageHeader] = []
    /// Set when blocking a sender needs an extra account permission (Gmail settings).
    @State private var blockSenderPermission: AccountPermissionRequiredError?
    @State private var blockSenderRetryHeader: MessageHeader?
    @State private var headers: [MessageHeader] = []
    @State private var isLoading = false
    @State private var viewport = MessageListViewport()
    @State private var newest = MessageListNewest<MessageListView>()
    @State private var pageProgress = MessageListPageProgress()
    private var isLoadingMore: Bool {
        get { pageProgress.isLoading }
        nonmutating set { pageProgress.isLoading = newValue }
    }

    @State private var nextPageToken: String?
    @State private var hasMore = false
    @State private var folderLoadGeneration: UInt64 = 0
    @State private var lastOlderPageStart: String?
    @State private var pageReplayFallback: String?
    @State private var visitedOlderPageTokens: Set<String> = []
    @State private var needsManualPageContinuation = false
    @State private var firstPageToken: String?
    @State private var hasPagedBeyondFirstPage = false
    @State private var firstPageHeaderIDs: Set<MessageHeader.ID> = []
    /// A successful first-page load remains meaningful even when it contains no
    /// headers: the next same-folder refresh may contain newly arrived mail.
    @State private var hasLoadedFirstPage = false
    /// Recent server arrivals, kept briefly so only genuinely new cached-first
    /// reconciliation rows animate into the list.
    @State private var refreshArrivalIDs: [MessageHeader.ID] = []
    /// Identity (`account:mailbox:folder`) of the folder whose headers are
    /// currently loaded. Used to detect a folder/account switch so a refresh
    /// merge never carries one mailbox's messages into another.
    @State private var loadedFolderIdentity: String?
    @State private var loadedBackendIdentity: ObjectIdentifier?
    @State private var errorMessage: String?
    /// Isolated error banner state read only inside `MessageListMutationErrorBanner`
    /// (and equality-guarded on pagination clears) so banner updates don't re-diff rows.
    @State private var statusBannerState = MessageListStatusBannerState()
    /// Isolated transient dialog/alert/sheet presentation state read only inside
    /// `MessageListDialogsHost` so presenting confirmations never re-diffs the list.
    @State private var dialogState = MessageListDialogState()
    /// Unobserved task/bookkeeping box so row opens and debounced work never write `@State`.
    @State private var workState = MessageListWorkStateBox()
    @State private var needsReloadAfterWorkUnblocks = false
    @State private var activeFolderLoadRequest: MessageListFolderLoadRequest?
    @State private var activeLoadMoreRequest: MessageListPageRequest?
    @State private var activeSearchRequest: MessageListSearchRequest?
    @State private var activeAttachmentSearchQuery: SearchQuery?
    @State private var searchProgress = MailSearchProgressState()
    @State private var searchWork = MailSearchTaskOwner()
    @State private var activeMutationRequest: MessageListMutationRequest?
    @State private var collapsedDateSectionIDs: Set<MessageListDateSection.ID> = []
    @State private var expandedThreadIDs: Set<String> = []
    /// Progressive disclosure for search execution / scope chips. Expands
    /// automatically when the user leaves the default search options.
    @State private var isSearchOptionsExpanded = false

    private var mutationErrorStatus: MessageListFooterStatus? {
        get { statusBannerState.mutationErrorStatus }
        nonmutating set { statusBannerState.setMutationError(newValue) }
    }

    private var loadMoreErrorStatus: MessageListFooterStatus? {
        get { statusBannerState.loadMoreErrorStatus }
        nonmutating set { statusBannerState.setLoadMoreError(newValue) }
    }

    private var pendingDeleteHeaderID: MessageHeader.ID? {
        get { dialogState.pendingDeleteHeaderID }
        nonmutating set { dialogState.pendingDeleteHeaderID = newValue }
    }

    private var swipeMoreHeader: MessageHeader? {
        get { dialogState.swipeMoreHeader }
        nonmutating set { dialogState.swipeMoreHeader = newValue }
    }

    private var isBulkPermanentDeletePresented: Bool {
        get { dialogState.isBulkPermanentDeletePresented }
        nonmutating set { dialogState.isBulkPermanentDeletePresented = newValue }
    }

    private var pendingBlockSenderHeader: MessageHeader? {
        get { dialogState.pendingBlockSenderHeader }
        nonmutating set { dialogState.pendingBlockSenderHeader = newValue }
    }

    private var pendingSnoozeHeaders: [MessageHeader] {
        get { dialogState.pendingSnoozeHeaders }
        nonmutating set { dialogState.pendingSnoozeHeaders = newValue }
    }

    private var refreshArrivalClearTask: Task<Void, Never>? {
        get { workState.refreshArrivalClearTask }
        nonmutating set { workState.refreshArrivalClearTask = newValue }
    }

    private var workflowSnoozeLookupTask: Task<Void, Never>? {
        get { workState.workflowSnoozeLookupTask }
        nonmutating set { workState.workflowSnoozeLookupTask = newValue }
    }

    private var workflowSnoozeRequestGeneration: Int {
        get { workState.workflowSnoozeRequestGeneration }
        nonmutating set { workState.workflowSnoozeRequestGeneration = newValue }
    }

    private var nextMutationRequestID: Int {
        get { workState.nextMutationRequestID }
        nonmutating set { workState.nextMutationRequestID = newValue }
    }

    private var peopleUpdatesScannedScopeKey: String {
        get { workState.peopleUpdatesScannedScopeKey }
        nonmutating set { workState.peopleUpdatesScannedScopeKey = newValue }
    }

    private var peopleUpdatesScannedMessageIDs: Set<MessageHeader.ID> {
        get { workState.peopleUpdatesScannedMessageIDs }
        nonmutating set { workState.peopleUpdatesScannedMessageIDs = newValue }
    }

    #if os(macOS)
    /// Keyboard focus on the message list — up/down arrows move the
    /// selection through visible headers while the list is focused.
    @FocusState private var listKeyboardFocus: Bool
    /// Fixed and moving ends of the current Shift range (see
    /// `MessageListSelectionMath`). Follow the selected row while no rows
    /// are checked.
    @State private var rangeState = MessageListRangeState()
    #endif

    /// Whether the list pane currently owns the selection tint (focused
    /// pane on macOS; always on platforms without focus machinery).
    private var listSelectionIsFocused: Bool {
        #if os(macOS)
        listKeyboardFocus
        #else
        true
        #endif
    }

    @BrevPreference(MailboxViewPreferenceKey.groupByThread) private var groupByThread = true
    @BrevPreference(MailboxViewPreferenceKey.groupByDate) private var groupByDate = true
    @BrevPreference(MailboxViewPreferenceKey.showAbsoluteArrivalTime) private var showAbsoluteArrivalTime = false
    @BrevPreference(MailboxViewPreferenceKey.showSenderAvatars) private var showSenderAvatars = true
    @BrevPreference(MailboxViewPreferenceKey.previewLineCount) private var previewLineCountRaw = MailboxPreviewLineCount
        .platformDefault.rawValue
    @SectionFontFamily(.messageList) private var mailboxFontFamily
    @BrevPreference(MailboxViewPreferenceKey.textSize) private var textSizeRaw = MailboxTextSize.medium.rawValue
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var listDensityRaw = MailboxListDensity.platformDefault.rawValue
    @BrevPreference(MailboxViewPreferenceKey.sortOrder) private var sortOrderRaw = MailboxSortOrder.newestFirst.rawValue
    @BrevPreference(MailboxViewPreferenceKey.showFolderStats) private var showFolderStats = false
    @BrevPreference(MailboxViewPreferenceKey.folderStatsDetail) private var folderStatsDetailRaw =
        MailboxFolderStatsDetail.compact.rawValue
    @BrevPreference(MailboxViewPreferenceKey.inboxClassificationMode) private var inboxClassificationModeRaw =
        InboxClassificationMode.off.rawValue
    @BrevPreference(MailPinnedMessages.storageKey) private var pinnedMessageIDsRaw = ""
    @BrevPreference(LocalRulesSettings.Key.isAutomaticExecutionEnabled)
    private var isAutomaticLocalRulesEnabled = false
    @BrevPreference(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @BrevPreference(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false
    @BrevPreference(AIWriterSettings.Key.proactiveOnDeviceTriageEnabled)
    private var proactiveOnDeviceTriageEnabled = false
    @State private var triageOwnerID = "message-list:\(UUID().uuidString)"
    @State private var activeInboxCategory: InboxCategory = .all
    @State private var activePeopleUpdatesTab: InboxSplitTab = .people
    @State private var inboxCategoryOverrideRevision = 0
    @State private var inboxCategoryOverrideStore = InboxCategoryOverrideStore()
    @State private var senderCategoryOverrideStore = InboxSenderCategoryOverrideStore.shared
    @State private var peopleUpdatesSignalsByMessageID: [MessageHeader.ID: PeopleUpdatesHeaderSignals] = [:]
    @State private var peopleUpdatesRepliedSenders: Set<String> = []
    @State private var peopleUpdatesSignalsRevision = 0
    @State private var expandedUpdateBundleIDs: Set<String> = []
    /// Lowercased blocklist materialized once per load so each rendered row's
    /// `isBlockedSender` check is a Set hit instead of a scan.
    @State private var blockedSenderEmailSet = Set(
        BlockedSendersSettings.load().blockedEmails.map { $0.lowercased() }
    )
    /// Cached sign-in code settings refreshed on `UserDefaults` changes instead of
    /// decoding from `UserDefaults.standard` on every list body evaluation.
    @State private var signInCodeSettings = SignInCodeSettings.load(from: .standard)
    /// Active follow-up reminders indexed by message, rebuilt on settings
    /// reload so each rendered row's reminder lookup stays O(1)-ish.
    @State private var followUpReminderIndex = FollowUpReminderIndex(
        settings: FollowUpSettings.load()
    )
    @State private var pinnedMessageIDSet: Set<MessageHeader.ID> = []
    @State private var presentationSnapshotCache = MessageListPresentationSnapshotCache()
    /// Per-row selection flags; see `ListRowSelection`.
    @State private var rowSelection = ListRowSelection<MessageHeader.ID>()
    /// Buckets the last-week temporal invalidation scan so building the
    /// snapshot-cache key doesn't walk every header date per body evaluation.
    @State private var temporalInvalidationTracker = MailboxListTemporalInvalidationTracker()
    /// Materializes workflow-state membership once per state change instead
    /// of per row.
    @State private var workflowLookupCache = LocalMessageWorkflowLookupCache()
    @State private var workflowConversationProjectionCache = LocalMessageWorkflowConversationProjectionCache()
    /// Memoizes search-chip detection per (text, folder, execution, scope).
    @State private var searchChipsCache = MessageListSearchChipsCache()
    @State private var snoozeWakeScheduleRevision = 0
    /// Precomputed per-thread header groups & fingerprints for O(1) per-row proactive triage lookup.
    @State private var triageThreadIndex = ProactiveTriageThreadIndex.empty
    /// Unobserved visible-row tracker so scroll appear/disappear never invalidates `List.body`.
    @State private var triageViewportTracker = ProactiveTriageViewportTracker()
    /// Memoizes `PeopleUpdatesCounts.compute` per headers buffer + override/signal revision.
    @State private var peopleUpdatesCountsCache = PeopleUpdatesCountsCache()
    /// Memoizes `UpdatesSenderBundler.bundle` per filtered headers buffer + overrides.
    @State private var updatesBundlesCache = UpdatesSenderBundlesCache()

    init(
        navigation: MailNavigationState,
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        canFileLocally: Bool = false,
        accountOwnedMailboxEmails: Set<String> = [],
        folder: Folder?,
        folderDisplayName: String? = nil,
        paneTitle: String? = nil,
        paneContext: String? = nil,
        unreadCount: MailListUnreadCount? = nil,
        allFolders: [Folder] = [],
        searchSyntaxDescription: ServerSearchSyntaxDescription? = nil,
        localMessageWorkflowState: Binding<LocalMessageWorkflowState> = .constant(.defaults),
        currentWorkflowStateProvider: (@MainActor () -> LocalMessageWorkflowState)? = nil,
        isWorkBlocked: Bool = false,
        isMutationWorkBlocked: Bool = false,
        composeActions: MailComposePresentationActions,
        onSelectMessage: ((MessageHeader) -> Void)? = nil,
        onMutation: @escaping (MailEvent) async -> Void = { _ in },
        onUnreadCountChanged: @escaping (Folder.ID, Int) -> Void = { _, _ in },
        onOpenInNewWindow: ((MessageHeader) -> Void)? = nil,
        onRefresh: (() async -> Bool?)? = nil,
        currentBackendsProvider: (@MainActor () -> [any MailBackend])? = nil,
        sourceSectionsRevisionProvider: (() -> Int)? = nil,
        isSourceAvailable: ((MailSourceID) -> Bool)? = nil,
        aiBackend: (any AIBackend)? = nil,
        aiBackendRevision: Int = 0,
        triageStore: OnDeviceThreadTriageStore? = nil
    ) {
        self.navigation = navigation
        _localMessageWorkflowState = StableBinding(localMessageWorkflowState)
        givenWorkflowState = localMessageWorkflowState.wrappedValue
        self.backend = backend
        self.sourceID = sourceID
        self.canFileLocally = canFileLocally
        self.accountOwnedMailboxEmails = accountOwnedMailboxEmails
        self.folder = folder
        self.folderDisplayName = folderDisplayName
        self.paneTitle = paneTitle
        self.paneContext = paneContext
        self.unreadCount = unreadCount
        self.allFolders = allFolders
        self.searchSyntaxDescription = searchSyntaxDescription
        self.isWorkBlocked = isWorkBlocked
        self.isMutationWorkBlocked = isMutationWorkBlocked
        self.composeActions = composeActions
        self.onSelectMessage = onSelectMessage
        self.onMutation = onMutation
        self.onUnreadCountChanged = onUnreadCountChanged
        self.onOpenInNewWindow = onOpenInNewWindow
        self.onRefresh = onRefresh
        self.currentBackendsProvider = currentBackendsProvider
        self.currentWorkflowStateProvider = currentWorkflowStateProvider
        self.sourceSectionsRevisionProvider = sourceSectionsRevisionProvider
        self.isSourceAvailable = isSourceAvailable
        self.aiBackend = aiBackend
        self.aiBackendRevision = aiBackendRevision
        self.triageStore = triageStore
        if !navigation.hasUserSelectedSearchExecution {
            navigation.searchExecution = MessageListSearchExecutionPolicy.defaultExecution(
                capabilities: backend.capabilities
            )
        }
    }

    public var body: some View {
        // Each stage keeps its own nested type out of the parent's, so launch
        // resolves several short generic types instead of one very deep one (#269).
        // A view body takes a declaration here, not an assignment.
        // swiftlint:disable:next redundant_discardable_let
        let _ = newest.update(self)
        MailRenderStage { workflowObservedContent }
            .onAppear { newest.appear(self) }
            .onDisappear { newest.disappear() }
            .onChange(of: localMessageWorkflowState) {
                snoozeWakeScheduleRevision += 1
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: workflowSourceID) { _, _ in
                invalidatePendingSnoozeLookup()
                snoozeWakeScheduleRevision += 1
            }
            .onChange(of: folder?.id) { _, _ in
                invalidatePendingSnoozeLookup()
                triageViewportTracker.reset()
                rebuildProactiveTriageThreadIndex()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                snoozeWakeScheduleRevision += 1
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: aiEnabled) { _, newValue in
                if !newValue { triageStore?.clearAll() }
                rebuildProactiveTriageThreadIndex()
            }
            .onChange(of: proactiveOnDeviceTriageEnabled) { _, newValue in
                if !newValue { triageStore?.clearAll() }
                rebuildProactiveTriageThreadIndex()
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevSignInCodeSettingsDidChange)) { _ in
                let latest = SignInCodeSettings.load(from: .standard)
                if latest != signInCodeSettings {
                    signInCodeSettings = latest
                }
            }
            .task(id: proactiveTriageTaskKey) {
                scheduleProactiveOnDeviceTriageIfEligible()
            }
            .onDisappear {
                triageViewportTracker.cancelPending()
                triageStore?.cancelScheduledTasks(forOwner: triageOwnerID)
            }
            // A read change re-runs only the observer, not this body (#269).
            .onNavigationChange(of: \.lastLocalReadStateMutation, in: navigation) { mutation in
                applyLocalReadStateMutation(mutation)
            }
            .onNavigationChange(of: \.mailboxFilter, in: navigation) { _ in viewport.reset() }
        #if os(macOS)
            .onNavigationChange(of: \.selectedMessageID, in: navigation) { _ in prepareNextMessage() }
        #endif
            .onChange(of: mailboxSortOrder) { viewport.reset() }
            // Not a `.task(id:)`: that also runs on appear, where the `reloadKey` task has
            // already loaded the folder or run the search, and fetched the first page twice.
            // `searchWork` cancels the previous run, as the task's id change did.
            .onChange(of: SearchChangeTrigger(text: navigation.searchText, filterKey: searchFilterKey)) { old, new in
                guard MessageListReloadPolicy.searchChangeNeedsReload(
                    oldSearchText: old.text, newSearchText: new.text
                ) else { return }
                viewport.reset()
                Task { await reloadForSearchChange() }
            }
        #if os(iOS)
            .toolbar {
                if navigation.isInSelectionMode {
                    selectionToolbar
                }
            }
        #endif
    }

    @ViewBuilder
    private var workflowObservedContent: some View {
        let presentation = presentationSnapshot
        MailRenderStage { mailboxContent(presentation: presentation) }
            .task(id: reloadKey) { [reloadKey] in
                // A superseded task must not claim the new generation and
                // prevent its replacement from starting the same request.
                guard !Task.isCancelled, reloadKey == self.reloadKey else { return }
                // A reload that finds a selection means an action (or a refresh) consumed it,
                // so selection mode ends with it; an empty selection means the user has only
                // just entered the mode.
                if !navigation.bulkSelection.isEmpty {
                    navigation.endSelection()
                }
                isSearchOptionsExpanded = false
                reconcileSearchExecutionWithBackendCapabilities()
                refreshPinnedMessageIDSet()
                followUpReminderIndex = FollowUpReminderIndex(settings: .load())
                await reloadVisibleMessages()
            }
            .task(id: snoozeWakeScheduleRevision) {
                await refreshAtNextSnoozeWake()
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in
                followUpReminderIndex = FollowUpReminderIndex(settings: .load())
            }
            .modifier(
                PeopleUpdatesObserverModifier(
                    isActive: showsPeopleUpdatesBar,
                    activeTab: activePeopleUpdatesTab,
                    signalRefreshKey: peopleUpdatesSignalRefreshKey,
                    navigation: navigation,
                    onOverridesChanged: { inboxCategoryOverrideRevision += 1 },
                    onTabChanged: {
                        viewport.reset()
                        let selectable = renderedSelectableHeaders(in: presentationSnapshot)
                        navigation.bulkSelection.formIntersection(Set(selectable.map(\.id)))
                        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
                    },
                    onMessageOpened: { openedID in
                        peopleUpdatesScannedMessageIDs.remove(openedID)
                    },
                    onRefreshSignals: { await refreshPeopleUpdatesSignals() }
                )
            )
            .onReceive(
                NotificationCenter.default.publisher(for: BlockedSendersSettings.Key.didChangeNotification)
            ) { _ in
                blockedSenderEmailSet = Set(
                    BlockedSendersSettings.load().blockedEmails.map { $0.lowercased() }
                )
            }
            .onChange(of: headers) { previous, current in
                if current.count < previous.count {
                    rowSelection.prune(keeping: Set(current.lazy.map(\.id)))
                }
                guard !searchProgress.isSearching else { return }
                refreshPinnedMessageIDSet()
                rebuildProactiveTriageThreadIndex()
            }
            .onDisappear {
                viewport.cancelRestore()
                searchWork.cancel()
                invalidatePendingSnoozeLookup()
            }
            .onChange(of: groupByThread && backend.groupsMessagesIntoThreads, initial: true) { _, groups in
                navigation.listGroupsConversations = groups
            }
            .onChange(of: groupByThread) {
                activeMutationRequest = nil
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: groupByDate) {
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: pinnedMessageIDsRaw) {
                refreshPinnedMessageIDSet()
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            // Switching category tabs (or toggling classification) re-filters the
            // visible rows immediately, but the reader resolves its selection
            // against `currentFolderHeaders`, which only rebuilds on reconcile.
            // Without these, selecting a row that the previous category filtered
            // out leaves the reader on "No message selected" despite the highlight.
            .onChange(of: activeInboxCategory) {
                viewport.reset()
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: inboxClassificationModeRaw) {
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
            .onChange(of: backend.capabilities) {
                reconcileSearchExecutionWithBackendCapabilities()
            }
            .onChange(of: MessageReloadReadiness.canResume(
                isBlocked: isWorkBlocked, hasPendingReload: needsReloadAfterWorkUnblocks
            )) { _, ready in
                guard ready else { return }
                needsReloadAfterWorkUnblocks = false
                Task { await reloadVisibleMessages() }
            }
            .onChange(of: folder?.id) { _, _ in
                expandedThreadIDs.removeAll()
                collapsedDateSectionIDs.removeAll()
            }
            .background {
                MessageListDialogsHost(
                    dialogState: dialogState,
                    allFolders: allFolders,
                    workflowSourceID: workflowSourceID,
                    resolveHeader: { id in headers.first(where: { $0.id == id }) },
                    bulkDeleteConfirmation: { MailDeleteConfirmation(headers: bulkTargetHeaders, folders: allFolders) },
                    onConfirmDelete: { header in
                        // Dismissal clears dialog state before an asynchronous action can read it.
                        performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                        Task { await deleteRow(header: header) }
                    },
                    onConfirmBulkPermanentDelete: {
                        Task { await bulkDelete(confirmedPermanent: true) }
                    },
                    onConfirmBlockSender: { header in
                        // Dismissal clears dialog state before an asynchronous action can read it.
                        Task { await blockSender(email: header.from.email, header: header) }
                    },
                    onConfirmSnooze: { wakeAt in
                        snoozePendingHeaders(until: wakeAt)
                    },
                    onConfirmNewLabel: { header, name in
                        Task { await createAndApplyLabel(named: name, to: header) }
                    }
                )
            }
            .accountPermissionPrompt($blockSenderPermission) {
                guard let header = blockSenderRetryHeader else { return }
                blockSenderRetryHeader = nil
                await blockSender(email: header.from.email, header: header, afterGrant: true)
            }
    }

    @ViewBuilder
    private func mailboxContent(presentation: MessageListPresentationSnapshot) -> some View {
        VStack(spacing: 0) {
            LocalStoreRecoveryNotice()
            LegacyPinNotice()
            #if os(macOS)
            if !navigation.bulkSelection.isEmpty {
                bulkActionBar(visibleHeaders: renderedSelectableHeaders(in: presentation))
            }
            #endif
            MessageListMutationErrorBanner(statusState: statusBannerState) {
                Task { await reloadVisibleMessages() }
            }
            // iOS keeps scope and tokens with the search field and reports status in a
            // footnote under the results. Only the count sits above the list (audit Q2).
            #if os(iOS)
            if !trimmedSearchText.isEmpty || navigation.isInSelectionMode {
                MailSearchResultHeader(
                    resultCount: trimmedSearchText.isEmpty ? 0 : presentation.headers.count,
                    isSearching: searchProgress.isSearching,
                    hasMore: hasMore,
                    selection: navigation.isInSelectionMode ? selectionToolbar : nil
                )
            }
            #endif
            #if os(macOS)
            if !trimmedSearchText.isEmpty {
                searchScopeBar(resultCount: presentation.headers.count)
            }
            if !trimmedSearchText.isEmpty, searchProgress.hasPartialResults {
                MailSearchStatusView(
                    progress: searchProgress,
                    checksAttachments: MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                        queries: [activeAttachmentSearchQuery].compactMap { $0 },
                        isLoading: searchProgress.isSearching
                    ),
                    leadingInset: MessageListRow.textColumnLeadingInset(
                        isInSelectionMode: navigation.isInSelectionMode,
                        showAvatar: showSenderAvatars,
                        textSize: mailboxTextSize,
                        density: mailboxListDensity
                    )
                ) {
                    Task { await reloadForSearchChange() }
                }
            }
            #endif
            Group {
                if folder != nil {
                    MailRenderStage { listContent(presentation: presentation) }
                        .mailListHeader {
                            VStack(spacing: 0) {
                                #if os(macOS)
                                if BrevMailToolbarRuntime.usesNativeToolbar, let paneTitle {
                                    // The folder's own count: loaded headers can include other
                                    // folders during an "All mailboxes" search.
                                    MailListPaneTitle(
                                        title: paneTitle, context: paneContext,
                                        count: unreadCount, fallback: folder?.unreadCount
                                    )
                                }
                                #endif
                                if showsPeopleUpdatesBar {
                                    PeopleUpdatesTabBar(
                                        activeTab: $activePeopleUpdatesTab,
                                        counts: peopleUpdatesCounts
                                    )
                                    .onChange(of: activePeopleUpdatesTab) {
                                        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
                                    }
                                } else if showsInboxCategoryBar {
                                    InboxCategoryBar(activeCategory: $activeInboxCategory)
                                }
                            }
                        }
                } else {
                    MessageListEmptyStateView(
                        status: MessageListPresentation.noFolderStatus()
                    )
                    #if os(macOS)
                    .mailListHeader {
                        if BrevMailToolbarRuntime.usesNativeToolbar, let paneTitle {
                            MailListTitle(title: paneTitle, context: paneContext)
                        }
                    }
                    #endif
                }
            }
            #if os(iOS)
            .safeAreaInset(edge: .bottom, spacing: 0) { searchStatusFootnote }
            #endif
            #if !os(iOS)
            if let footer = folderStatsFooterPresentation(presentation: presentation) {
                MessageListFolderStatsFooter(presentation: footer)
            }
            #endif
        }
    }

    private var reloadKey: String {
        "\(folderIdentityKey):\(navigation.reloadRequestID)"
    }

    /// The folder/account identity, independent of the reload request id. A
    /// change here means a real folder or account switch (not a same-folder
    /// refresh), which must reset the loaded-header carry-over.
    private var folderIdentityKey: String {
        "\(sourceKey):\(folder?.id ?? "none")"
    }

    private var sourceKey: String {
        guard let sourceID else { return "none" }
        return "\(sourceID.accountID):\(sourceID.mailboxID)"
    }

    private var workflowSourceID: MailSourceID {
        sourceID ?? MailSourceID(
            accountID: backend.account.id,
            mailboxID: backend.account.id
        )
    }

    private var workflowVisibilityMode: LocalMessageWorkflowVisibilityMode {
        trimmedSearchText.isEmpty ? .active : .search
    }

    private var snoozeWakePromotionEligible: Bool {
        MessageListSnoozeWakePolicy.shouldPromoteInboxWake(
            isInbox: folder?.role == .inbox,
            isNewestFirst: mailboxSortOrder == .newestFirst,
            hasActiveSearch: !trimmedSearchText.isEmpty,
            isSmartView: false,
            isSavedSearch: false
        )
    }

    private var selectsFirstMessageWhenNeeded: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Row-level Print / Export-as-PDF are wired only on macOS, where the
    /// right-click menu is their primary surface. iOS exposes the same
    /// actions from the reader's toolbar instead, so the row entries stay
    /// disabled there rather than duplicating share-sheet plumbing.
    private var supportsRowPrinting: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private var isPerformingMutation: Bool {
        activeMutationRequest != nil
    }

    private var isMutationActionBlocked: Bool {
        isPerformingMutation || isWorkBlocked || isMutationWorkBlocked
    }

    private var archiveFolder: Folder? {
        MailArchiveFolderPolicy.resolve(in: allFolders, capabilities: backend.capabilities)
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
        inboxClassificationSettings.mode == .categories && folder?.role == .inbox
    }

    private var showsPeopleUpdatesBar: Bool {
        inboxClassificationSettings.mode == .peopleAndUpdates && folder?.role == .inbox
    }

    private var peopleUpdatesSignalRefreshKey: String {
        guard showsPeopleUpdatesBar else { return "off" }
        let src = sourceID.map { "\($0.accountID)/\($0.mailboxID)" } ?? ""
        let sentCount = allFolders.first(where: { $0.role == .sent })?.totalCount ?? -1
        let answeredCount = headers.reduce(into: 0) { count, header in
            if header.isAnswered { count += 1 }
        }
        return "\(src):\(folder?.id ?? ""):\(navigation.reloadRequestID):\(sentCount):\(headers.count):\(answeredCount):\(headers.first?.id ?? ""):\(headers.last?.id ?? "")"
    }

    /// Loads cache-only `List-Unsubscribe`, bulk-precedence, and Sent-recipient
    /// signals for the visible Inbox headers with zero network calls (ADR-0006, #295).
    /// Scans per-message cache entries incrementally during pagination so older
    /// pages do not re-parse already-inspected headers.
    private func refreshPeopleUpdatesSignals() async {
        guard showsPeopleUpdatesBar else {
            if !peopleUpdatesSignalsByMessageID.isEmpty || !peopleUpdatesRepliedSenders.isEmpty {
                peopleUpdatesSignalsByMessageID = [:]
                peopleUpdatesScannedScopeKey = ""
                peopleUpdatesScannedMessageIDs = []
                peopleUpdatesRepliedSenders = []
                peopleUpdatesSignalsRevision += 1
            }
            return
        }
        let resolvedSourceID = sourceID ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let scopeKey = "\(resolvedSourceID.accountID)/\(resolvedSourceID.mailboxID):\(folder?.id ?? ""):\(navigation.reloadRequestID)"
        let currentIDs = Set(headers.map(\.id))
        var scannedIDs: Set<MessageHeader.ID>
        var signals: [MessageHeader.ID: PeopleUpdatesHeaderSignals]
        if scopeKey == peopleUpdatesScannedScopeKey {
            scannedIDs = peopleUpdatesScannedMessageIDs.intersection(currentIDs)
            signals = peopleUpdatesSignalsByMessageID.filter { currentIDs.contains($0.key) }
        } else {
            scannedIDs = []
            signals = [:]
        }
        if let provider = backend.extensionService(CachedListUnsubscribeProviding.self) {
            for header in headers where !scannedIDs.contains(header.id) {
                guard !Task.isCancelled else { return }
                let options = await provider.cachedListUnsubscribe(for: header.id, sourceID: resolvedSourceID)
                let isBulk = await provider.cachedIsBulkPrecedence(for: header.id, sourceID: resolvedSourceID)
                scannedIDs.insert(header.id)
                let hasUnsubscribe = options?.methods.isEmpty == false
                if hasUnsubscribe || isBulk {
                    signals[header.id] = PeopleUpdatesHeaderSignals(
                        hasListUnsubscribe: hasUnsubscribe,
                        isBulkPrecedence: isBulk
                    )
                }
            }
        }

        var replied = Set<String>()
        for header in headers where header.isAnswered {
            let email = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !email.isEmpty { replied.insert(email) }
        }
        if let sentFolder = allFolders.first(where: { $0.role == .sent }),
           let sentHeaders = try? await backend.cachedMessageHeaders(in: sentFolder, sourceID: resolvedSourceID) {
            for sent in sentHeaders {
                guard !Task.isCancelled else { return }
                for recipient in sent.to + sent.cc {
                    let email = recipient.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !email.isEmpty { replied.insert(email) }
                }
            }
        }

        guard !Task.isCancelled else { return }
        peopleUpdatesScannedScopeKey = scopeKey
        peopleUpdatesScannedMessageIDs = scannedIDs
        if signals != peopleUpdatesSignalsByMessageID || replied != peopleUpdatesRepliedSenders {
            peopleUpdatesSignalsByMessageID = signals
            peopleUpdatesRepliedSenders = replied
            peopleUpdatesSignalsRevision += 1
            let selectable = renderedSelectableHeaders(in: presentationSnapshot)
            navigation.bulkSelection.formIntersection(Set(selectable.map(\.id)))
            reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
        }
    }

    private var peopleUpdatesCounts: PeopleUpdatesCounts {
        peopleUpdatesCountsCache.counts(
            headers: headers,
            overrideRevision: inboxCategoryOverrideRevision,
            signalsRevision: peopleUpdatesSignalsRevision,
            overrideStore: senderCategoryOverrideStore
        ) {
            PeopleUpdatesCounts.compute(
                headers: headers,
                signalsByMessageID: peopleUpdatesSignalsByMessageID,
                repliedSenderEmails: peopleUpdatesRepliedSenders,
                senderOverrideStore: senderCategoryOverrideStore
            )
        }
    }

    private func peopleUpdatesFilteredHeaders(from candidates: [MessageHeader]) -> [MessageHeader] {
        guard showsPeopleUpdatesBar, activePeopleUpdatesTab != .all else { return candidates }
        _ = inboxCategoryOverrideRevision
        _ = peopleUpdatesSignalsRevision
        let desired: PeopleUpdatesBucket = activePeopleUpdatesTab == .people ? .people : .updates
        let overrides = senderCategoryOverrideStore.overridesSnapshot()
        return candidates.filter { header in
            PeopleUpdatesClassifier.classify(
                header: header,
                signals: peopleUpdatesSignalsByMessageID[header.id] ?? PeopleUpdatesHeaderSignals(),
                repliedSenderEmails: peopleUpdatesRepliedSenders,
                overridesSnapshot: overrides
            ).bucket == desired
        }
    }

    private func archiveUpdateBundle(_ bundle: UpdatesSenderBundle) async {
        guard let archiveFolder, !isMutationActionBlocked else { return }
        let sourceFolder = folder ?? Folder(
            id: bundle.latestHeader.folderID,
            name: bundle.latestHeader.folderID,
            role: .custom
        )
        let bundleSource = sourceID ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let removedIDs = Set(bundle.headers.map(\.id))
        headers.removeAll { removedIDs.contains($0.id) }
        navigation.removeHeaders(ids: removedIDs)
        let lease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let lease { undoQueue?.endMutation(lease) } }
        do {
            let receipt = try await backend.moveWithUndo(
                messageIDs: bundle.headers.map(\.id),
                from: sourceFolder,
                to: archiveFolder,
                sourceID: bundleSource
            )
            undoQueue?.registerMoves(
                [receipt],
                description: String(localized: "Archived", bundle: .module),
                lease: lease
            )
            navigation.requestReload()
        } catch {
            navigation.requestReload()
        }
    }

    private var allowsInlineThreadDisclosure: Bool {
        !(showsPeopleUpdatesBar && activePeopleUpdatesTab == .updates)
    }

    private func cachedUpdatesBundles(
        in presentation: MessageListPresentationSnapshot
    ) -> [UpdatesSenderBundle] {
        updatesBundlesCache.bundles(
            headers: presentation.filteredUngroupedHeaders,
            sourceID: sourceID,
            effectiveDateOverrides: presentation.ungroupedDateOverrides
        )
    }

    private func renderedSelectableHeaders(
        in presentation: MessageListPresentationSnapshot
    ) -> [MessageHeader] {
        if showsPeopleUpdatesBar && activePeopleUpdatesTab == .updates {
            return UpdatesSenderBundler.selectableHeaders(
                fromBundles: cachedUpdatesBundles(in: presentation),
                expandedBundleIDs: expandedUpdateBundleIDs
            )
        }
        return PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: presentation,
            showsPeopleUpdatesBar: showsPeopleUpdatesBar,
            activeTab: activePeopleUpdatesTab,
            groupByDate: groupByDate,
            sourceID: sourceID,
            expandedUpdateBundleIDs: expandedUpdateBundleIDs
        )
    }

    @ViewBuilder
    private func updatesListRows(
        presentation: MessageListPresentationSnapshot,
        signInCodeSettings: SignInCodeSettings
    ) -> some View {
        // Build bundles strictly from filtered ungrouped Updates headers
        // before thread-context expansion adds non-Updates conversation
        // siblings, so archiving a bundle never moves People messages (#295).
        let bundles = cachedUpdatesBundles(in: presentation)
        ForEach(bundles) { bundle in
            if bundle.headers.count > 1 {
                UpdatesBundleRowView(
                    bundle: bundle,
                    isExpanded: expandedUpdateBundleIDs.contains(bundle.id),
                    canArchive: archiveFolder != nil && !isMutationActionBlocked,
                    onToggleExpanded: {
                        if expandedUpdateBundleIDs.contains(bundle.id) {
                            expandedUpdateBundleIDs.remove(bundle.id)
                            let selectable = renderedSelectableHeaders(in: presentation)
                            navigation.bulkSelection.formIntersection(Set(selectable.map(\.id)))
                        } else {
                            expandedUpdateBundleIDs.insert(bundle.id)
                        }
                    },
                    onArchiveBundle: {
                        Task { await archiveUpdateBundle(bundle) }
                    },
                    onMoveSenderToPeople: {
                        senderCategoryOverrideStore.set(.people, forSenderEmail: bundle.senderEmail)
                        inboxCategoryOverrideRevision += 1
                    }
                ) {
                    ForEach(bundle.headers) { childHeader in
                        parentMessageRow(
                            for: childHeader,
                            visibleIndex: presentation.visibleIndex(for: childHeader.id) ?? 0,
                            visibleCount: presentation.headers.count,
                            signInCodeSettings: signInCodeSettings
                        )
                    }
                }
                .messageListThemedRowBackground()
            } else if let singleHeader = bundle.headers.first {
                parentMessageRow(
                    for: singleHeader,
                    visibleIndex: presentation.visibleIndex(for: singleHeader.id) ?? 0,
                    visibleCount: presentation.headers.count,
                    signInCodeSettings: signInCodeSettings
                )
            }
        }
    }

    @ViewBuilder
    private var olderMessagesFooter: some View {
        if let loadMoreErrorStatus {
            MessageListFooterStatusView(status: loadMoreErrorStatus) { Task { await loadMore() } }
        } else if hasMore, trimmedSearchText.isEmpty {
            MessageListPageFooter(progress: pageProgress) { Task { await loadMore() } }
                .disabled(isLoading)
        }
    }

    private var mailboxFolderStatsDetail: MailboxFolderStatsDetail {
        MailboxFolderStatsDetail(rawValue: folderStatsDetailRaw) ?? .compact
    }

    #if os(iOS)
    /// Select All, the count and Cancel at the top while the list is in
    /// selection mode (audit L1).
    private var selectionToolbar: MailSelectionToolbar {
        let allVisible = visibleBulkRowIDs
        return MailSelectionToolbar(
            selectionCount: navigation.bulkSelection.count,
            allSelected: !allVisible.isEmpty && allVisible.isSubset(of: navigation.bulkSelection),
            canSelectAll: !allVisible.isEmpty,
            isDisabled: isMutationActionBlocked,
            onToggleSelectAll: {
                if allVisible.isSubset(of: navigation.bulkSelection) {
                    navigation.bulkSelection.subtract(allVisible)
                } else {
                    navigation.bulkSelection.formUnion(allVisible)
                }
            },
            onCancel: { navigation.endSelection() }
        )
    }

    /// Mark, Move, Archive and Delete for the selected messages.
    private var selectionActionBar: some View {
        MailSelectionActionBar(
            selectionCount: navigation.bulkSelection.count,
            isDisabled: isMutationActionBlocked,
            showsArchive: canBulkArchive,
            isArchiveEnabled: true,
            canMove: !MessageCommandPresentation.moveFolderCandidates(
                from: allFolders,
                currentFolderID: folder?.id
            ).isEmpty,
            onMove: presentBulkMove,
            onArchive: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await bulkArchive() }
            },
            onDelete: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                Task { await bulkDelete() }
            },
            markMenu: { selectionMarkMenu }
        )
    }

    /// The Mark menu in the selection bar. Each action ends selection mode, as in iOS Mail.
    @ViewBuilder
    private var selectionMarkMenu: some View {
        let selectedHeaders = selectedBulkHeaders
        Button(String(localized: "Mark as Read", bundle: .module), systemImage: "envelope.open") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task {
                await bulkSetRead(true)
                navigation.endSelection()
            }
        }
        Button(String(localized: "Mark as Unread", bundle: .module), systemImage: "envelope.badge") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task {
                await bulkSetRead(false)
                navigation.endSelection()
            }
        }
        Button(String(localized: "Flag", bundle: .module), systemImage: "flag") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task {
                await bulkSetFlag(true)
                navigation.endSelection()
            }
        }
        Button(String(localized: "Unflag", bundle: .module), systemImage: "flag.slash") {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task {
                await bulkSetFlag(false)
                navigation.endSelection()
            }
        }
        Button(String(localized: "Snooze…", bundle: .module), systemImage: "clock") {
            pendingSnoozeHeaders = selectedHeaders
        }
        Button(
            workflowVisibilityMode == .done
                ? String(localized: "Mark as Not Done", bundle: .module)
                : String(localized: "Mark as Done", bundle: .module),
            systemImage: "checkmark.circle"
        ) {
            if workflowVisibilityMode == .done {
                clearDone(headers: selectedHeaders)
            } else {
                markDone(headers: selectedHeaders)
            }
            navigation.endSelection()
        }
    }
    #endif

    /// Bulk Archive needs an archive folder and does nothing while that folder
    /// is open: `bulkMove` drops headers that are already there. Without a
    /// current folder, the rule is unchanged.
    private var canBulkArchive: Bool {
        guard let folder else { return archiveFolder != nil }
        return MessageRowQuickActions.canArchive(folderID: folder.id, archiveFolderID: archiveFolder?.id)
    }

    #if os(macOS)
    @ViewBuilder
    private func bulkActionBar(visibleHeaders: [MessageHeader]) -> some View {
        let actions = makeBulkSelectionActions()
        return MailBulkActionBar(
            selectionCount: navigation.bulkSelection.count,
            showsArchive: actions.canArchive,
            isDisabled: isMutationActionBlocked,
            onMarkRead: actions.markRead,
            onMarkUnread: actions.markUnread,
            onFlag: actions.flag,
            onArchive: actions.archive,
            onDelete: actions.delete
        ) {
            bulkOverflowMenu(visibleHeaders: visibleHeaders)
        }
    }

    /// The bulk handlers shared by the action bar and, on macOS, the reader
    /// pane's "N messages selected" buttons.
    private func makeBulkSelectionActions() -> MailBulkSelectionActions {
        MailBulkSelectionActions(
            canArchive: canBulkArchive,
            markRead: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await bulkSetRead(true) }
            },
            markUnread: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await bulkSetRead(false) }
            },
            flag: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await bulkSetFlag(true) }
            },
            archive: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await bulkArchive() }
            },
            delete: {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                Task { await bulkDelete() }
            },
            clearSelection: {
                navigation.endSelection()
            }
        )
    }

    @ViewBuilder
    private func bulkOverflowMenu(visibleHeaders: [MessageHeader]) -> some View {
        let allVisible = Set(visibleHeaders.map(\.id))
        let allSelected = !allVisible.isEmpty && allVisible.isSubset(of: navigation.bulkSelection)
        // Resolve the selection once per menu build instead of re-filtering
        // the folder on every button's enable/disable check.
        let selectedHeaders = selectedBulkHeaders
        let moveFolderCandidates = MessageCommandPresentation.moveFolderCandidates(
            from: allFolders,
            currentFolderID: folder?.id
        )
        Menu {
            Button(allSelected
                ? String(localized: "Deselect All", bundle: .module)
                : String(localized: "Select All", bundle: .module)) {
                    if allSelected {
                        navigation.bulkSelection.subtract(allVisible)
                    } else {
                        navigation.bulkSelection.formUnion(allVisible)
                    }
                }
                .disabled(isPerformingMutation)
            Button(String(localized: "Unflag", bundle: .module)) {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await bulkSetFlag(false) }
            }
            .disabled(isMutationActionBlocked)
            Button(String(localized: "Snooze…", bundle: .module)) {
                pendingSnoozeHeaders = selectedHeaders
            }
            .disabled(isMutationActionBlocked || selectedHeaders.isEmpty)
            Button(workflowVisibilityMode == .done
                ? String(localized: "Mark as Not Done", bundle: .module)
                : String(localized: "Mark as Done", bundle: .module)) {
                    if workflowVisibilityMode == .done {
                        clearDone(headers: selectedHeaders)
                    } else {
                        markDone(headers: selectedHeaders)
                    }
                }
                .disabled(isMutationActionBlocked || selectedHeaders.isEmpty)
            if !moveFolderCandidates.isEmpty {
                Button(String(localized: "move.menu", bundle: .module), action: presentBulkMove)
                    .disabled(isMutationActionBlocked)
            }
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

    private var unavailableStatus: MessageListStatus? {
        guard headers.isEmpty, trimmedSearchText.isEmpty, let folder else { return nil }
        let provider = backend.extensionService(MailboxAvailabilityProviding.self)
        let paused = provider?.retryAvailableAt != nil
        guard !networkMonitor.isOnline || paused || errorMessage == nil else { return nil }
        return MessageListPresentation.unavailableStatus(
            isOnline: networkMonitor.isOnline, incomplete: provider?.hasIncompleteCache(in: folder) == true, paused: paused
        )
    }

    @ViewBuilder
    private func listContent(presentation: MessageListPresentationSnapshot) -> some View {
        if !isLoading, let unavailableStatus {
            MessageListEmptyStateView(status: unavailableStatus) {
                Task { await reloadVisibleMessages() }
            }
        } else if let errorMessage {
            MessageListEmptyStateView(
                status: MessageListPresentation.errorStatus(errorMessage, isSearching: !navigation.searchText.isEmpty)
            ) {
                Task { await reloadVisibleMessages() }
            }
        } else if isLoading, headers.isEmpty {
            BrevSkeletonList(
                rowCount: 8,
                avatarSize: mailboxListDensity.avatarSize,
                rowVerticalPadding: mailboxListDensity.verticalPadding
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if presentation.headers.isEmpty {
            VStack(spacing: BrevSpacing.md) {
                MessageListEmptyStateView(
                    status: MessageListPresentation.emptyStatus(
                        searchText: navigation.searchText,
                        filtersActive: navigation.mailboxFilter.isActive,
                        folderRole: folder?.role
                    )
                ) {
                    navigation.searchText = ""
                    navigation.mailboxFilter.clear()
                }
                olderMessagesFooter
            }
        } else {
            let signInCodeSettings = signInCodeSettings
            let window: MessageListWindow<MessageListVisibleDateSection, MessageHeader> = MessageListWindow(
                rows: presentation.headers, sections: presentation.dateSections,
                members: \.visibleHeaders, start: viewport.start,
                enabled: !(showsPeopleUpdatesBar && activePeopleUpdatesTab == .updates),
                position: collapsedDateSectionIDs.isEmpty && presentation.pinnedHeaderCount == 0 ? presentation
                    .visibleIndex(for:) : nil
            )
            // Read the revision alongside the slice. Observing it inside the
            // reader can deliver the new revision with the previous window.
            let viewportRevision = viewport.revision
            // The stage sits outside the List, so rows keep their structural identity.
            MailRenderStage {
                ScrollViewReader { proxy in
                    List {
                        if window.hasNewer {
                            MessageListWindowEdge(newer: true) { viewport.move(to: window.start(movingForward: false)) }
                        }
                        if showsPeopleUpdatesBar && activePeopleUpdatesTab == .updates {
                            updatesListRows(
                                presentation: presentation,
                                signInCodeSettings: signInCodeSettings
                            )
                        } else if groupByDate {
                            ForEach(window.groups) { group in
                                dateSectionHeaderRow(group.section, sections: presentation.dateSections)
                                messageRows(
                                    group.rows, presentation: presentation,
                                    signInCodeSettings: signInCodeSettings
                                )
                            }
                        } else {
                            messageRows(
                                window.rows, presentation: presentation,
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
                    #if os(macOS)
                        .scrollClipDisabled()
                    #endif
                        // The section headers are intentionally smaller than message rows
                        // (~26 pt), while keeping a realistic floor avoids collapsing
                        // NSTableView's unmeasured row-height estimator to 1 pt.
                        .environment(\.defaultMinListRowHeight, 26)
                        .refreshable { await pullToRefresh() }
                        .brevIOSSoftScrollEdge()
                        .brevBottomControls {
                            #if os(iOS)
                            if navigation.isInSelectionMode { selectionActionBar }
                            #endif
                        }
                        // Reads the selection in its own body, so a selection step re-renders
                        // the two rows whose flags change instead of this whole list (#269).
                        .modifier(selectionTracking(presentation, window: window, proxy: proxy))
                    #if os(macOS)
                        .modifier(MessageListRangeCursorScroll(range: rangeState) { cursor in
                            // Shift-arrow can run past the visible rows.
                            guard let cursor, !navigation.bulkSelection.isEmpty else { return }
                            viewport.reveal(cursor, parent: nil, in: window, proxy: proxy)
                        })
                    #endif
                }
            }
            #if os(macOS)
            // The List's AppKit backing never joins the key loop, so the
            // focus machinery lives on this wrapping container instead:
            // focusSection + focusable make it a Tab-reachable group, and
            // arrow input on the focused region claims `listKeyboardFocus`
            // so keyboard focus remains visible even without a selected row.
            .focusSection()
            .focusable()
            .focused($listKeyboardFocus)
            .mailPaneFocus(listKeyboardFocus, navigation: navigation)
            .modifier(MailSingleKeyShortcutModifier(focused: listKeyboardFocus) { shortcut in
                performSingleKeyShortcut(shortcut, presentation: presentation)
            })
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                listKeyboardFocus = true
                let delta = press.key == .upArrow ? -1 : 1
                if press.modifiers.contains(.shift) {
                    extendSelection(by: delta)
                } else {
                    collapseBulkSelectionToCursor()
                    if !allowsInlineThreadDisclosure {
                        moveUpdatesKeyboardSelection(delta: delta)
                    } else {
                        moveThreadKeyboardSelection(forward: delta > 0)
                    }
                }
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                handleThreadDisclosureKey(press)
            }
            .focusedValue(\.mailListSelectAll, MailListSelectAllAction { selectAllVisibleMessages() })
            .onChange(of: navigation.bulkSelection.isEmpty) { _, isEmpty in
                if isEmpty { resetRangeAnchor(to: navigation.selectedMessageID) }
            }
            .onChange(of: navigation.bulkSelection, initial: true) { _, selection in
                // The reader pane's buttons call these; keep them fresh for
                // the selection they will act on.
                navigation.bulkSelectionActions = MessageBulkSelectionPresentation.showsPane(
                    forSelectionCount: selection.count
                ) ? makeBulkSelectionActions() : nil
            }
            .onKeyPress(.return) {
                listKeyboardFocus = true
                activateSelectedMessageFromKeyboard()
                return .handled
            }
            .onKeyPress(
                keys: [.delete, .deleteForward, .escape, .home, .end, .pageUp, .pageDown],
                phases: [.down, .repeat]
            ) { press in
                handleListKeyPress(press)
            }
            .onChange(of: navigation.messageListFocusRequestID, initial: true) { _, _ in
                // Mailbox activation from the sidebar (Return / → on a
                // leaf, or a click) hands the keyboard to this list, even when
                // the list mounts or finishes loading after the request fired.
                // Guard on `!isUnifiedInboxSelected` so a tearing-down folder
                // list never consumes a focus request meant for All Inboxes.
                if !navigation.isUnifiedInboxSelected, navigation.consumePendingMessageListFocusRequest() {
                    listKeyboardFocus = true
                }
            }
            #endif
        }
    }

    private func applyLocalReadStateMutation(_ mutation: MailNavigationState.LocalReadStateMutation?) {
        guard let mutation, let folderID = folder?.id, mutation.folderID == folderID else { return }
        if let sourceID = mutation.sourceID, sourceID.accountID != backend.account.id {
            return
        }
        let updatedIDs = Set(mutation.messageIDs)
        updateCachedHeaders(ids: updatedIDs, allowsInPlacePatch: true) { $0.isRead = mutation.isRead }
        navigation.updateHeaders(ids: updatedIDs) { $0.isRead = mutation.isRead }
    }

    private func selectionTracking(
        _ presentation: MessageListPresentationSnapshot,
        window: MessageListWindow<MessageListVisibleDateSection, MessageHeader>,
        proxy: ScrollViewProxy
    ) -> ListRowSelectionTracking<String> {
        ListRowSelectionTracking(
            navigation: navigation,
            selection: rowSelection,
            resolveRowID: { messageID, sourceID in
                presentation.selectedRowID(
                    selectedMessageID: messageID, selectedSourceID: sourceID,
                    expandedThreadIDs: expandedThreadIDs
                )
            },
            onChange: { old, new in
                #if os(macOS)
                if old.messageID != new.messageID, navigation.bulkSelection.isEmpty {
                    resetRangeAnchor(to: new.messageID)
                }
                guard rowSelection.shouldReveal(from: old, to: new), let selectedRowID = new.rowID else { return }
                let parent = presentation.selectedRowID(
                    selectedMessageID: new.messageID, selectedSourceID: new.sourceID, expandedThreadIDs: []
                )
                viewport.reveal(selectedRowID, parent: parent, in: window, proxy: proxy)
                #endif
            }
        )
    }

    private func dateSectionHeaderRow(
        _ section: MessageListVisibleDateSection, sections: [MessageListVisibleDateSection]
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
                    navigation.bulkSelection.removeAll()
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

    private var proactiveTriageSettings: AIWriterSettings {
        AIWriterSettings(
            isEnabled: aiEnabled,
            consentGiven: aiConsentGiven,
            proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled
        )
    }

    private func rebuildProactiveTriageThreadIndex() {
        guard isProactiveTriageActive else {
            if triageThreadIndex != .empty {
                triageThreadIndex = .empty
            }
            return
        }
        triageThreadIndex = ProactiveTriageThreadIndex.build(
            accountID: backend.account.id,
            headers: headers,
            folder: folder,
            allFolders: allFolders
        )
    }

    private var isProactiveTriageActive: Bool {
        proactiveTriageSettings.isProactiveOnDeviceTriageAvailable
            && aiBackend?.isOnDeviceZeroNetwork == true
            && !OnDeviceThreadTriageStore.isExcludedFolder(folder)
            && triageStore != nil
    }

    private func visibleProactiveTriageBatch() -> [MessageHeader] {
        let presentation = presentationSnapshot
        if collapsedDateSectionIDs.isEmpty, presentation.pinnedHeaderCount == 0,
           !(showsPeopleUpdatesBar && activePeopleUpdatesTab == .updates) {
            return ProactiveTriageVisibleWindow.indexedBatch(
                from: presentation.headers, visibleIDs: triageViewportTracker.visibleIDs,
                position: presentation.visibleIndex(for:),
                cacheKey: { OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: $0) }
            )
        }
        let filteredVisible = renderedSelectableHeaders(in: presentation)
        return ProactiveTriageVisibleWindow.selectBatch(
            from: filteredVisible,
            visibleIDs: triageViewportTracker.visibleIDs,
            itemID: \.id,
            cacheKey: { OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: $0) }
        )
    }

    private var proactiveTriageTaskKey: String {
        let prefix = "\(backend.account.id)|\(folder?.id ?? "")|\(aiEnabled)|\(aiConsentGiven)|\(proactiveOnDeviceTriageEnabled)|\(aiBackend?.identifier ?? "")"
        guard proactiveTriageSettings.isProactiveOnDeviceTriageAvailable,
              aiBackend?.isOnDeviceZeroNetwork == true,
              !OnDeviceThreadTriageStore.isExcludedFolder(folder)
        else { return prefix }
        let selected = visibleProactiveTriageBatch()
        let entries = selected.map { header -> (cacheKey: String, headerFingerprint: String) in
            let key = OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: header)
            let fp = triageThreadIndex.headerFingerprint(for: key, fallback: header)
            return (cacheKey: key, headerFingerprint: fp)
        }
        return ProactiveTriageVisibleWindow.taskKey(prefix: prefix, selectedKeysAndFingerprints: entries)
    }

    private func proactiveTriageInsight(for header: MessageHeader) -> ThreadTriageInsight? {
        guard isProactiveTriageActive,
              let triageStore,
              triageStore.hasCachedInsights
        else { return nil }
        let key = OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: header)
        let headerFP = triageThreadIndex.headerFingerprint(for: key, fallback: header)
        return triageStore.insightForDisplay(for: key, matchingHeaderFingerprint: headerFP)
    }

    private func scheduleProactiveOnDeviceTriageIfEligible() {
        guard let triageStore else { return }
        let settings = proactiveTriageSettings
        guard settings.isProactiveOnDeviceTriageAvailable else {
            triageStore.clearAll()
            return
        }
        guard let aiBackend, aiBackend.isOnDeviceZeroNetwork, !OnDeviceThreadTriageStore.isExcludedFolder(folder) else {
            triageStore.cancelScheduledTasks(forOwner: triageOwnerID)
            return
        }
        if triageThreadIndex.headersByCacheKey.isEmpty, !headers.isEmpty {
            rebuildProactiveTriageThreadIndex()
        }
        let selected = visibleProactiveTriageBatch()
        let groups = selected.map { header in
            let key = OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: header)
            return triageThreadIndex.headers(for: key, fallback: header)
        }
        triageStore.scheduleVisibleThreads(
            ownerID: triageOwnerID,
            accountID: backend.account.id,
            threadGroups: groups,
            folder: folder,
            allFolders: allFolders,
            settings: settings,
            backend: aiBackend,
            cachedBodyProvider: backend.extensionService(CachedMessageBodyProviding.self),
            sourceID: sourceID
        )
    }

    private func parentMessageRow(
        for header: MessageHeader,
        visibleIndex: Int,
        visibleCount: Int,
        signInCodeSettings: SignInCodeSettings,
        rowThreadCount: Int = 1
    ) -> some View {
        // Only the row itself reads the selection flag. The list walks every
        // row's modifiers to collect row traits, so keeping them outside the
        // reader stops that walk from evaluating every offscreen row (#269).
        // Never wrap a row in `MailRenderStage` or `AnyView`: the walk then has
        // to resolve every row, and a 10k folder took about 4 s longer to open.
        ListRowSelectionReader(flag: rowSelection.flag(for: header.id)) { isSelected in
            parentMessageRowContent(
                for: header,
                isSelected: isSelected,
                signInCodeSettings: signInCodeSettings,
                rowThreadCount: rowThreadCount
            )
            #if os(iOS)
            .background {
                MessageRowMoreDialog(subject: header.subject, isPresented: isSwipeMorePresented(for: header.id)) {
                    swipeMoreActionButtons(for: header)
                }
            }
            #endif
        }
        .messageListRowContent(
            isArrival: MessageListRefreshArrivalPolicy.shouldAnimate(
                headerID: header.id,
                arrivalIDs: refreshArrivalIDs,
                isSearchActive: navigation.hasActiveSearch
            ),
            delay: refreshArrivalDelay(for: header.id)
        )
        .draggable(draggablePayload(for: header))
        .listRowInsets(EdgeInsets())
        #if os(macOS)
            .listRowSeparator(rowSeparatorVisibility)
        #endif
        #if os(iOS)
        .listRowSeparatorTint(theme.separator.color.opacity(MessageListPresentation.iOSRowSeparatorOpacity))
        #endif
        .messageListThemedRowBackground()
        // Double-click opens non-drafts in their own window; drafts already
        // activate the composer on the first click. A simultaneous
        // high-count tap gesture (rather than a second `onTapGesture(count:)`)
        // keeps single-click selection instant while still recognizing the
        // double-click — stacked tap gestures of differing counts do not
        // disambiguate reliably on macOS List rows.
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                guard folder?.role != .drafts, Self.allowsRowDoubleClick else { return }
                onOpenInNewWindow?(header)
            }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            ForEach(
                MessageCommandPresentation.trailingSwipeActions(
                    // A row already in Archive gets no Archive action;
                    // `archiveRow` would ignore it.
                    hasArchive: offersArchive(for: header),
                    isCompact: usesCompactMessageRows
                ),
                id: \.self
            ) { action in
                trailingSwipeButton(action, for: header)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            ForEach(
                MessageCommandPresentation.leadingSwipeActions(isCompact: usesCompactMessageRows),
                id: \.self
            ) { action in
                leadingSwipeButton(action, for: header)
            }
        }
        .mailRowMenu { messageContextMenu(for: header) }
        .onAppear {
            triageViewportTracker.rowAppeared(
                header.id,
                onSchedule: isProactiveTriageActive ? { scheduleProactiveOnDeviceTriageIfEligible() } : nil
            )
            guard !needsManualPageContinuation, shouldLoadMore(
                afterAppearingAt: visibleIndex,
                totalCount: visibleCount
            ) else { return }
            // Several rows near the end appear at once. Only the page they asked for may load.
            let token = nextPageToken
            let generation = folderLoadGeneration
            Task {
                guard generation == folderLoadGeneration, token == nextPageToken else { return }
                await loadMore()
            }
        }
        .onDisappear {
            triageViewportTracker.rowDisappeared(
                header.id,
                onSchedule: isProactiveTriageActive ? { scheduleProactiveOnDeviceTriageIfEligible() } : nil
            )
        }
    }

    /// Built inside the row's own body, so per-row lookups and the selection
    /// read stay out of the list's body.
    @ViewBuilder
    private func parentMessageRowContent(
        for header: MessageHeader,
        isSelected: Bool,
        signInCodeSettings: SignInCodeSettings,
        rowThreadCount: Int
    ) -> some View {
        let followUpReminder = followUpReminderIndex.reminder(for: header.id, sourceID: sourceID)
        let signInCode = signInCodeSettings.accountOverrides[backend.account.id]?.codesEnabled == true
            ? SignInCodeSurfacePolicy.headerCode(
                for: header,
                sourceID: sourceID,
                accountID: backend.account.id,
                settings: signInCodeSettings
            )?.code
            : nil
        MessageListRow(
            header: header,
            threadCount: rowThreadCount,
            isSelected: isSelected,
            isFocusedPane: listSelectionIsFocused,
            isChecked: navigation.bulkSelection.contains(header.id),
            isInSelectionMode: navigation.isInSelectionMode,
            isPinned: pinnedMessageIDs.contains(header.id),
            isThreadExpanded: rowThreadCount > 1 && expandedThreadIDs.contains(header.threadID),
            showAvatar: showSenderAvatars,
            previewLineCount: mailboxPreviewLineCount.visibleLineCount,
            isCompactWidth: usesCompactMessageRows,
            fontFamily: mailboxFontFamily,
            textSize: mailboxTextSize,
            density: mailboxListDensity,
            showsAbsoluteArrivalTime: showAbsoluteArrivalTime,
            sourceContext: nil,
            matchedAttachmentName: matchedAttachmentName(for: header.id),
            signInCode: signInCode,
            triageInsight: proactiveTriageInsight(for: header),
            isBlockedSender: blockedSenderEmailSet.contains(header.from.email.lowercased()),
            hasFollowUp: followUpReminder != nil,
            followUpDue: followUpReminder?.isDue() == true,
            onActivate: { current.activateRow(header, threadCount: rowThreadCount) },
            onToggleCheck: { current.toggleSelection(for: header) },
            onToggleThread: { current.toggleThread(of: header, threadCount: rowThreadCount) }
        )
        #if os(macOS)
        .withModifiedClick { current.handleModifiedClick($0, for: header) }
        .withQuickActions(rowQuickActions(for: header))
        #endif
        .withViewportMarker(MessageListViewportMarker(id: header.id, viewport: viewport))
        .equatable()
        #if os(iOS)
            // iOS hides the separator under the selected row, so this trait stays
            // with the selection read. macOS never shows row separators.
            .listRowSeparator(isSelected ? .hidden : rowSeparatorVisibility)
        #endif
    }

    /// This list as it is now, for a row that skipped its latest updates.
    private var current: MessageListView { newest.list ?? self }

    private func activateRow(_ header: MessageHeader, threadCount: Int) {
        // macOS: a plain click always single-selects; `selectMessage` ends
        // any selection. iOS keeps tap-to-toggle while in selection mode.
        guard !navigation.isInSelectionMode || plainClickReplacesBulkSelection else {
            toggleSelection(for: header)
            return
        }
        // Drafts reopen in the composer instead of the reader.
        if folder?.role == .drafts, composeActions.openDraft(header, sourceID: sourceID) {
            return
        }
        if threadCount > 1 {
            MessageListInlineExpansion.expandIfNeeded(
                threadID: header.threadID,
                threadCount: threadCount,
                isThreadingEnabled: backend.groupsMessagesIntoThreads,
                hasUnfoldedReader: hasUnfoldedReader,
                in: &expandedThreadIDs
            )
        }
        #if os(macOS)
        rowSelection.suppressReveal(of: header.id, in: sourceID)
        listKeyboardFocus = true
        #endif
        selectMessage(header, expandsSelectedMessage: false)
    }

    private func toggleThread(of header: MessageHeader, threadCount: Int) {
        guard backend.groupsMessagesIntoThreads, threadCount > 1 else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            MessageListInlineExpansion.toggle(threadID: header.threadID, in: &expandedThreadIDs)
        }
    }

    private var usesCompactMessageRows: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Resolves the row's context-menu inventory. The phone uses the shorter layout; the
    /// swipe "More" sheet reads the same presentation so both stay in step.
    private func contextMenuPresentation(for header: MessageHeader) -> MessageContextMenuPresentation {
        MessageCommandPresentation.contextMenu(
            for: header,
            isSelected: navigation.bulkSelection.contains(header.id),
            isPinned: pinnedMessageIDs.contains(header.id),
            isSnoozed: isSnoozed(header),
            isDone: isDone(header),
            isKeptOffline: isKeptOffline(header),
            hasNote: hasNote(header),
            canOpenInNewWindow: onOpenInNewWindow != nil,
            canArchive: MessageRowQuickActions.canArchive(folderID: header.folderID, archiveFolderID: archiveFolder?.id),
            canMove: !MessageCommandPresentation.moveFolderCandidates(
                from: allFolders,
                currentFolderID: folder?.id
            ).isEmpty,
            canCopyToFolder: !MessageCommandPresentation.moveFolderCandidates(
                from: allFolders,
                currentFolderID: folder?.id
            ).isEmpty,
            canFileLocally: canFileLocally
                && backend.account.id != LocalMailBackend.accountID,
            junkActionTitle: MessageCommandPresentation.junkActionTitle(
                currentFolder: folder,
                capabilities: backend.capabilities,
                folders: allFolders
            ),
            canBlockSender: backend.capabilities.contains(.blockSender),
            canDelete: true,
            canCreateTask: navigation.presentedSheet == nil,
            canCreateRule: navigation.presentedSheet == nil,
            canCreateMeeting: navigation.presentedSheet == nil,
            canAddNote: navigation.presentedSheet == nil,
            canFollowUp: navigation.presentedSheet == nil,
            hasFollowUp: followUpReminderIndex.reminder(for: header.id, sourceID: sourceID) != nil,
            canReply: composeActions.isAvailable,
            canPrint: supportsRowPrinting,
            canExportPDF: supportsRowPrinting,
            canShowProperties: true,
            extendedCapabilities: backend.extendedCapabilities,
            canExportEML: supportsRowPrinting,
            layout: usesCompactMessageRows ? .compact : .full
        )
    }

    @ViewBuilder
    private func messageContextMenu(for header: MessageHeader) -> some View {
        let menu = contextMenuPresentation(for: header)
        ForEach(menu.sections.indices, id: \.self) { sectionIndex in
            if sectionIndex > 0 {
                Divider()
            }
            ForEach(menu.sections[sectionIndex].actions, id: \.action) { action in
                messageContextMenuButton(action, for: header)
            }
        }
        if menu.overflowSections.isEmpty {
            contextMenuExtras(for: header)
        } else {
            Divider()
            Menu {
                ForEach(menu.overflowSections.indices, id: \.self) { sectionIndex in
                    if sectionIndex > 0 {
                        Divider()
                    }
                    ForEach(menu.overflowSections[sectionIndex].actions, id: \.action) { action in
                        messageContextMenuButton(action, for: header)
                    }
                }
                contextMenuExtras(for: header)
            } label: {
                Label(String(localized: "More", bundle: .module), systemImage: "ellipsis.circle")
            }
        }
    }

    /// Category, label and plugin entries that follow the standard actions.
    @ViewBuilder
    private func contextMenuExtras(for header: MessageHeader) -> some View {
        CopyMessageLinkButton(header: header, accountID: sourceID?.accountID ?? backend.account.id, sourceID: sourceID)
        if let sourceID {
            Divider()
            if showsPeopleUpdatesBar {
                let currentBucket = PeopleUpdatesClassifier.classify(
                    header: header,
                    signals: peopleUpdatesSignalsByMessageID[header.id] ?? PeopleUpdatesHeaderSignals(),
                    repliedSenderEmails: peopleUpdatesRepliedSenders,
                    senderOverrideStore: senderCategoryOverrideStore
                ).bucket
                Button {
                    senderCategoryOverrideStore.set(
                        currentBucket == .people ? .updates : .people,
                        forSenderEmail: header.from.email
                    )
                    inboxCategoryOverrideRevision += 1
                } label: {
                    Label(
                        currentBucket == .people
                            ? String(localized: "Move Sender to Updates", bundle: .module)
                            : String(localized: "Move Sender to People", bundle: .module),
                        systemImage: currentBucket == .people ? "tray.2" : "person.2"
                    )
                }
            }
            inboxCategoryMenu(for: header, sourceID: sourceID)
        }
        // Capability-driven (ADR-0028 invariant 2): the label menu appears only
        // when the backend advertises `.labels` and offers the label service.
        if backend.capabilities.contains(.labels),
           let labelService = backend.extensionService(MessageLabelManaging.self) {
            let candidates = MessageLabelPresentation.candidateLabels(from: allFolders)
            let canCreate = backend.extensionService(ProviderLabelCatalogManaging.self) != nil
            if MessageLabelPresentation.showsLabelMenu(candidateCount: candidates.count, canCreate: canCreate) {
                Divider()
                messageLabelMenu(for: header, candidates: candidates, canCreate: canCreate, service: labelService)
            }
        }
        pluginMessageContextMenuItems
    }

    private func isSwipeMorePresented(for id: MessageHeader.ID) -> Binding<Bool> {
        let state = dialogState
        return Binding(
            get: { state.swipeMoreHeader?.id == id },
            set: { isPresented in
                if !isPresented, state.swipeMoreHeader?.id == id { state.clearSwipeMore() }
            }
        )
    }

    /// Actions behind the phone's trailing "More" swipe button.
    @ViewBuilder
    private func swipeMoreActionButtons(for header: MessageHeader) -> some View {
        let menu = contextMenuPresentation(for: header)
        ForEach(
            MessageCommandPresentation.swipeMoreActions(hasArchive: offersArchive(for: header))
                .compactMap { menu.action($0) },
            id: \.action
        ) { action in
            messageContextMenuButton(action, for: header)
        }
    }

    private func messageLabelMenu(
        for header: MessageHeader,
        candidates: [String],
        canCreate: Bool,
        service: any MessageLabelManaging
    ) -> some View {
        Menu {
            ForEach(candidates, id: \.self) { label in
                let isApplied = header.labels.contains(label)
                Button {
                    Task { await setLabel(label, isEnabled: !isApplied, for: header, service: service) }
                } label: {
                    Label(label, systemImage: isApplied ? "checkmark" : "tag")
                }
                .disabled(isMutationActionBlocked)
            }
            if canCreate {
                if !candidates.isEmpty { Divider() }
                Button {
                    dialogState.presentNewLabel(for: header)
                } label: {
                    Label(String(localized: "New Label…", bundle: .module), systemImage: "plus")
                }
                .disabled(isMutationActionBlocked)
            }
        } label: {
            Label(String(localized: "Labels", bundle: .module), systemImage: "tag")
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

    private func inboxCategoryMenu(
        for header: MessageHeader,
        sourceID: MailSourceID
    ) -> some View {
        let messageID = SourceMessageID(sourceID: sourceID, messageID: header.id)
        let currentCategory = InboxClassificationPolicy.classification(
            for: header,
            sourceID: sourceID,
            overrideStore: inboxCategoryOverrideStore
        ).category
        return Menu {
            ForEach(InboxCategory.assignableCases) { category in
                Button {
                    inboxCategoryOverrideStore.set(category, for: messageID)
                    inboxCategoryOverrideRevision += 1
                    reconcileNavigationHeaders()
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
                reconcileNavigationHeaders()
            } label: {
                Label(String(localized: "Use Automatic Category", bundle: .module), systemImage: "wand.and.stars")
            }
        } label: {
            Label(String(localized: "Category", bundle: .module), systemImage: "tray.2")
        }
    }

    /// A double-click on a hover quick-action button must not also open the window.
    private static var allowsRowDoubleClick: Bool {
        #if os(macOS)
        MessageRowQuickActionPointer.shared.allowsRowDoubleClick
        #else
        true
        #endif
    }

    /// Hover quick-triage actions for a macOS row. iOS rows keep their swipe actions.
    private func rowQuickActions(for header: MessageHeader) -> MessageRowQuickActions? {
        #if os(macOS)
        MessageRowQuickActions(
            actions: MessageRowQuickActions.available(canArchive: offersArchive(for: header)),
            isEnabled: !isMutationActionBlocked
        ) { action in
            current.performRowQuickAction(action, for: header)
        }
        #else
        nil
        #endif
    }

    /// Runs a quick-triage action through the row's swipe and keyboard paths:
    /// undo, rollback and the permanent-delete confirmation all apply.
    private func performRowQuickAction(_ action: MessageRowQuickAction, for header: MessageHeader) {
        guard !isMutationActionBlocked else { return }
        switch action {
        case .archive:
            performRowMailAction(.archive, for: header)
        case .delete:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
            if isPermanentDelete(for: header) {
                pendingDeleteHeaderID = header.id
            } else {
                Task { await deleteRow(header: header) }
            }
        case .toggleFlag:
            performRowMailAction(.toggleFlag, for: header)
        case .toggleRead:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
            Task { await toggleRead(for: header) }
        }
    }

    private func performRowMailAction(_ action: MessageContextMenuAction, for header: MessageHeader) {
        switch action {
        case .toggleFlag:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
            Task { await toggleFlag(for: header) }
        case .toggleSnooze:
            if isSnoozed(header) {
                clearSnooze(headers: [header])
            } else {
                pendingSnoozeHeaders = [header]
            }
        case .reply:
            composeActions.reply(header, sourceID: sourceID)
        case .archive:
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
            Task { await archiveRow(header: header) }
        case .delete:
            pendingDeleteHeaderID = header.id
        default: break
        }
    }

    @ViewBuilder
    private func messageContextMenuButton(
        _ presentation: MessageContextMenuActionPresentation,
        for header: MessageHeader
    ) -> some View {
        switch presentation.action {
        case .openInNewWindow:
            Button {
                onOpenInNewWindow?(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .select:
            Button {
                toggleSelection(for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isPerformingMutation || !presentation.isEnabled)
        case .pinToTop:
            Button {
                togglePinned(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .toggleRead:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await toggleRead(for: header) }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleFlag:
            Button {
                performRowMailAction(.toggleFlag, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleSnooze:
            Button {
                performRowMailAction(.toggleSnooze, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .toggleDone:
            Button {
                if isDone(header) {
                    clearDone(headers: [header])
                } else {
                    markDone(headers: [header])
                }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .reply:
            Button {
                performRowMailAction(.reply, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .replyAll:
            Button {
                composeActions.replyAll(header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .forward:
            Button {
                composeActions.forward(header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .archive:
            Button {
                performRowMailAction(.archive, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .move:
            Button {
                navigation.presentedSheet = .moveTo(
                    messageIDs: [header.id],
                    sourceID: sourceID,
                    currentFolderID: folder?.id,
                    sender: header.from.email
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .copyToFolder:
            Button {
                navigation.presentedSheet = .copyTo(
                    messageIDs: [header.id],
                    sourceID: sourceID,
                    currentFolderID: folder?.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .copyToLocalFolder:
            Button {
                navigation.presentedSheet = .copyToLocal(
                    messageIDs: [header.id],
                    sourceID: sourceID,
                    fromFolderID: folder?.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .moveToLocalFolder:
            Button {
                navigation.presentedSheet = .moveToLocal(
                    messageIDs: [header.id],
                    sourceID: sourceID,
                    fromFolderID: folder?.id
                )
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .setJunk:
            Button {
                let isInSpam = folder?.role == .spam
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .move))
                Task { await setJunk(!isInSpam, for: header) }
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .blockSender:
            Button(role: .destructive) {
                pendingBlockSenderHeader = header
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .delete:
            Button(role: .destructive) {
                performRowMailAction(.delete, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(isMutationActionBlocked || !presentation.isEnabled)
        case .createTask:
            Button {
                navigation.presentedSheet = .createTask(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .followUp:
            Button {
                navigation.presentedSheet = .followUp(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .print:
            Button {
                printMessage(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .exportPDF:
            Button {
                exportMessagePDF(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .properties:
            Button {
                navigation.presentedSheet = .messageProperties(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .showHeaders:
            Button {
                navigation.presentedSheet = .showHeaders(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .viewSource:
            Button {
                navigation.presentedSheet = .viewSource(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .saveAs:
            Button {
                saveMessageAsEML(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .createRule:
            Button {
                navigation.presentedSheet = .createRule(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .downloadOffline:
            Button {
                toggleKeepOffline(header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .createMeeting:
            Button {
                navigation.presentedSheet = .createMeeting(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        case .addNote:
            Button {
                navigation.presentedSheet = .messageNote(header: header, sourceID: sourceID)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled)
        }
    }

    /// Loads the message body so the printout/PDF carries the content (not
    /// just headers) and shows the shared print panel. macOS only; the
    /// action is disabled on other platforms so this is never reached there.
    private func printMessage(_ header: MessageHeader) {
        #if os(macOS)
        Task {
            let body = await loadBodyForPrinting(header)
            MessagePrintExportRenderer.presentPrintPanel(header: header, body: body)
        }
        #endif
    }

    /// Loads the body, prompts for a destination, and writes a PDF export.
    private func exportMessagePDF(_ header: MessageHeader) {
        #if os(macOS)
        Task {
            let body = await loadBodyForPrinting(header)
            let panel = NSSavePanel()
            panel.title = String(localized: "Export Message as PDF", bundle: .module)
            panel.nameFieldStringValue = exportPDFBaseName(for: header) + ".pdf"
            panel.allowedContentTypes = [.pdf]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try MessagePrintExportRenderer.exportPDF(header: header, body: body, to: url)
            } catch {
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn't create the PDF", bundle: .module)
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
        #endif
    }

    /// Best-effort body fetch for print/export. Returns nil on failure so the
    /// renderer can still emit a header-only document rather than blocking.
    private func loadBodyForPrinting(_ header: MessageHeader) async -> MessageBody? {
        if let sourceID {
            return try? await backend.body(for: header.id, sourceID: sourceID)
        }
        return try? await backend.body(for: header.id)
    }

    private func exportPDFBaseName(for header: MessageHeader) -> String {
        let trimmed = header.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "message" : trimmed
        return base.replacingOccurrences(of: "/", with: "-")
    }

    private func saveMessageAsEML(_ header: MessageHeader) {
        #if canImport(AppKit)
        Task {
            do {
                let rawMessageData: Data
                if let sourceID {
                    rawMessageData = try await backend.rawMessageData(for: header.id, sourceID: sourceID)
                } else {
                    rawMessageData = try await backend.rawMessageData(for: header.id)
                }
                _ = try await MainActor.run {
                    try MessageEMLExport.presentSavePanel(header: header, rawMessageData: rawMessageData)
                }
            } catch {
                mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            }
        }
        #endif
    }

    /// Attachment-content match name for a search row (ADR-0078 §5); nil when
    /// no search is active or the hit came from the message itself.
    private func matchedAttachmentName(for messageID: MessageHeader.ID) -> String? {
        guard navigation.hasActiveSearch else {
            return nil
        }
        let progressSource = sourceID
            ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        return searchProgress.matchedAttachmentName(for: messageID, source: progressSource)
    }

    private func messageRows(
        _ items: [MessageHeader],
        presentation: MessageListPresentationSnapshot,
        signInCodeSettings: SignInCodeSettings
    ) -> some View {
        InlineThreadListRows(items: items, hasExpandedThreads: !expandedThreadIDs.isEmpty) { header in
            guard expandedThreadIDs.contains(header.threadID), threadCount(for: header, in: presentation) > 1 else { return [] }
            return presentation.headersByThreadID[header.threadID] ?? []
        } parentRow: { header in
            parentMessageRow(
                for: header,
                visibleIndex: presentation.visibleIndex(for: header.id) ?? 0,
                visibleCount: presentation.headers.count,
                signInCodeSettings: signInCodeSettings,
                rowThreadCount: threadCount(for: header, in: presentation)
            )
        } childRow: { child, position in
            ListRowSelectionReader(flag: rowSelection.flag(for: child.id)) { isSelected in
                ThreadInlineChildRow(
                    header: child,
                    isSelected: isSelected,
                    isFocusedPane: listSelectionIsFocused,
                    position: position,
                    showAvatar: showSenderAvatars,
                    isInSelectionMode: navigation.isInSelectionMode,
                    isChecked: navigation.bulkSelection.contains(child.id),
                    onSelect: {
                        if !navigation.isInSelectionMode {
                            if folder?.role == .drafts, composeActions.openDraft(child, sourceID: sourceID) {
                                return
                            }
                            rowSelection.suppressReveal(of: child.id, in: sourceID)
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
                        guard !navigation.isInSelectionMode, folder?.role != .drafts,
                              MessageRowQuickActionPointer.shared.allowsRowDoubleClick else { return }
                        onOpenInNewWindow?(child)
                    })
                #endif
            }
        }
    }

    @ViewBuilder
    private func trailingSwipeButton(
        _ action: MessageCommandPresentation.DirectAction,
        for header: MessageHeader
    ) -> some View {
        switch action {
        case .archive:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .archive))
                Task { await archiveRow(header: header) }
            } label: {
                Label(String(localized: "Archive", bundle: .module), systemImage: "archivebox")
            }
            .tint(usesCompactMessageRows ? theme.info.color : theme.accent.color)
            .disabled(isMutationActionBlocked)
        case .delete:
            Button(role: .destructive) {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
                if isPermanentDelete(for: header) {
                    pendingDeleteHeaderID = header.id
                } else {
                    Task { await deleteRow(header: header) }
                }
            } label: {
                Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
            }
            .tint(usesCompactMessageRows ? theme.danger.color : nil)
            .disabled(isMutationActionBlocked)
        case .toggleFlag:
            leadingSwipeButton(.toggleFlag, for: header)
        case .more:
            Button {
                swipeMoreHeader = header
            } label: {
                Label(String(localized: "More", bundle: .module), systemImage: BrevSymbol.more)
            }
            .tint(theme.textSecondary.color)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func leadingSwipeButton(
        _ action: MessageCommandPresentation.DirectAction,
        for header: MessageHeader
    ) -> some View {
        switch action {
        case .toggleFlag:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleFlag))
                Task { await toggleFlag(for: header) }
            } label: {
                Label(
                    MessageCommandPresentation.flagToggleTitle(for: header),
                    systemImage: MessageCommandPresentation.flagToggleSymbolName(for: header)
                )
            }
            .tint(header.isFlagged ? theme.textTertiary.color : theme.warning.color)
            .disabled(isMutationActionBlocked)
        case .toggleRead:
            Button {
                performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .toggleRead))
                Task { await toggleRead(for: header) }
            } label: {
                Label(
                    header.isRead ? String(localized: "Unread", bundle: .module) : String(localized: "Read", bundle: .module),
                    systemImage: header.isRead ? "envelope.badge" : "envelope.open"
                )
            }
            .tint(theme.accent.color)
            .disabled(isMutationActionBlocked)
        default:
            EmptyView()
        }
    }

    // MARK: - Search status footnote

    #if os(iOS)
    /// The single status line under the results. Present only while the search
    /// has something worth saying (see `MailSearchFooterPolicy`).
    @ViewBuilder
    private var searchStatusFootnote: some View {
        let checksAttachments = MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
            queries: [activeAttachmentSearchQuery].compactMap { $0 },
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
                Task { await reloadForSearchChange() }
            }
        }
    }
    #endif

    // MARK: - Search scope chip bar

    private var hasNonDefaultSearchOptions: Bool {
        searchScope != .all
            || !searchAllFolders
            || navigation.hasUserSelectedSearchExecution
            || !naturalLanguageSearchChips.isEmpty
    }

    private var searchOptionsSummary: String {
        var parts: [String] = [navigation.searchExecution.messageListTitle]
        parts.append(searchAllFolders ? String(localized: "All mailboxes", bundle: .module) : String(
            localized: "This folder",
            bundle: .module
        ))
        if searchScope != .all {
            parts.append(searchScope.title)
        }
        if !naturalLanguageSearchChips.isEmpty {
            parts.append(String(localized: "\(naturalLanguageSearchChips.count) filters", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }

    private var searchExecutionSelection: Binding<SearchExecution> {
        Binding {
            navigation.searchExecution
        } set: { newValue in
            navigation.hasUserSelectedSearchExecution = true
            navigation.searchExecution = newValue
        }
    }

    private var folderScopeSelection: Binding<Bool> {
        Binding {
            navigation.searchAllMailboxes
        } set: { newValue in
            navigation.setSearchAllMailboxes(newValue)
        }
    }

    private func searchScopeBar(resultCount: Int) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            MailSearchOptionsBar(
                execution: searchExecutionSelection,
                availableExecutions: MessageListSearchExecutionPolicy.availableExecutions(
                    capabilities: backend.capabilities
                ),
                folderScope: folderScopeSelection,
                fieldScope: $navigation.searchFieldScope,
                resultCount: resultCount,
                isSearching: searchProgress.isSearching || isLoading,
                searchWords: searchSyntaxDescription,
                onAddSearchWord: { navigation.searchText = $0.added(to: navigation.searchText) }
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

    private func reconcileSearchExecutionWithBackendCapabilities() {
        let reconciled = MessageListSearchExecutionPolicy.reconciledExecution(
            current: navigation.searchExecution,
            hasUserSelection: navigation.hasUserSelectedSearchExecution,
            capabilities: backend.capabilities
        )
        navigation.hasUserSelectedSearchExecution = reconciled.hasUserSelection
        if reconciled.execution != navigation.searchExecution {
            navigation.searchExecution = reconciled.execution
        }
    }

    // MARK: - Filing

    /// Swipe and hover leave Archive out for a draft that exists only on this device;
    /// menus show it disabled.
    private func offersArchive(for header: MessageHeader) -> Bool {
        !header.isOnlyOnThisDevice
            && MessageRowQuickActions.canArchive(folderID: header.folderID, archiveFolderID: archiveFolder?.id)
    }

    /// Says why `targets` cannot be filed. The whole selection stays put, because moving
    /// only a part of it would look as if every message had moved.
    private func blocksFiling(_ targets: [MessageHeader]) -> Bool {
        guard let message = MailFilingPolicy.blockedMessage(for: targets) else { return false }
        mutationErrorStatus = MessageListPresentation.mutationErrorStatus(
            for: MailBackendError.backendSpecific(message: message)
        )
        return true
    }

    private func presentBulkMove() {
        guard !blocksFiling(bulkTargetHeaders) else { return }
        performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .move))
        navigation.presentedSheet = .moveTo(
            messageIDs: Array(bulkTargetIDs),
            sourceID: sourceID,
            currentFolderID: folder?.id
        )
    }

    private func bulkArchive() async {
        guard let archive = archiveFolder else { return }
        await bulkMove(to: archive, undoDescription: String(localized: "Archived", bundle: .module))
    }

    // MARK: - Drag payload

    private func draggablePayload(for header: MessageHeader) -> DraggableMessageID {
        let originFolderID = folder?.id ?? header.folderID
        let isBulk = navigation.bulkSelection.contains(header.id)
        // Every drop target rejects a payload without IDs, also in another window.
        guard !(isBulk ? bulkTargetHeaders : [header]).contains(where: \.isOnlyOnThisDevice) else {
            return DraggableMessageID(ids: [])
        }
        if isBulk {
            return DraggableMessageID(
                ids: Array(bulkTargetIDs),
                sourceID: sourceID,
                folderID: originFolderID
            )
        }
        return DraggableMessageID(
            ids: [header.id],
            sourceID: sourceID,
            folderID: originFolderID
        )
    }

    private var presentationSnapshot: MessageListPresentationSnapshot {
        let now = Date()
        let temporalInvalidationKey = temporalInvalidationTracker.key(
            headers: headers,
            filter: navigation.mailboxFilter,
            workflowMode: workflowVisibilityMode,
            workflowState: localMessageWorkflowState,
            now: now
        )
        let key = MessageListPresentationSnapshotCache.Key(
            groupByThread: groupByThread,
            pinnedMessageIDs: pinnedMessageIDs,
            mailboxFilter: navigation.mailboxFilter,
            workflowSourceID: workflowSourceID,
            workflowVisibilityMode: workflowVisibilityMode,
            workflowState: localMessageWorkflowState,
            sourceID: sourceID,
            snoozeWakePromotionEligible: snoozeWakePromotionEligible,
            activeInboxCategory: activeInboxCategory,
            showsPeopleUpdatesBar: showsPeopleUpdatesBar,
            activePeopleUpdatesTab: activePeopleUpdatesTab,
            peopleUpdatesSignalsRevision: peopleUpdatesSignalsRevision,
            inboxClassificationModeRaw: inboxClassificationModeRaw,
            inboxCategoryOverrideRevision: inboxCategoryOverrideRevision,
            mailboxSortOrder: mailboxSortOrder,
            groupByDate: groupByDate,
            collapsedDateSectionIDs: collapsedDateSectionIDs,
            temporalInvalidationKey: temporalInvalidationKey,
            calendarDay: calendar.startOfDay(for: now),
            calendarIdentifier: calendar.identifier,
            calendarTimeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: locale.identifier,
            supportsThreadGrouping: backend.groupsMessagesIntoThreads
        )
        return presentationSnapshotCache.snapshot(for: key, headers: headers) {
            let interval = MailUIPerformanceDiagnostics.beginInterval("Message List Presentation Build")
            defer { MailUIPerformanceDiagnostics.endInterval(interval) }
            let workflowHeaders = workflowVisibleHeaders(from: headers, now: now, calendar: calendar)
            let dateOverrides = snoozeWakeDateOverrides(for: headers, now: now)
            let listed = MessageListVisibleHeaders.sortedRows(
                from: workflowHeaders,
                by: mailboxSortOrder,
                groupByThread: groupByThread && backend.groupsMessagesIntoThreads,
                pinnedIDs: pinnedMessageIDs,
                effectiveDateOverrides: dateOverrides
            )
            return MessageListPresentationSnapshot(
                headers: listed.headers,
                pinnedMessageIDs: pinnedMessageIDs,
                groupByDate: groupByDate,
                collapsedDateSectionIDs: collapsedDateSectionIDs,
                referenceDate: now,
                calendar: calendar,
                sourceHeaders: headers,
                filteredUngroupedHeaders: workflowHeaders,
                navigationHeaders: projectedNavigationHeaders(
                    from: headers,
                    workflowHeaders: workflowHeaders,
                    dateOverrides: dateOverrides
                ),
                sourceID: sourceID,
                groupsThreads: groupByThread && backend.groupsMessagesIntoThreads,
                dateOverrides: listed.dateOverrides,
                ungroupedDateOverrides: dateOverrides
            )
        }
    }

    private func snoozeWakeDateOverrides(
        for headers: [MessageHeader],
        now: Date
    ) -> [MessageHeader.ID: Date] {
        guard snoozeWakePromotionEligible, !localMessageWorkflowState.snoozes.isEmpty else { return [:] }
        let sourceScopedOverrides = MessageListSnoozeWakePolicy.effectiveDateOverrides(
            for: headers.map {
                MessageListSnoozeWakeEntry(
                    sourceMessageID: SourceMessageID(sourceID: workflowSourceID, messageID: $0.id),
                    headerDate: $0.date,
                    threadID: groupByThread && backend.groupsMessagesIntoThreads ? $0.threadID : nil,
                    header: $0
                )
            },
            snoozes: localMessageWorkflowState.snoozes,
            now: now,
            projection: workflowConversationProjection
        )
        return Dictionary(
            uniqueKeysWithValues: sourceScopedOverrides.map { ($0.key.messageID, $0.value) }
        )
    }

    private func projectedNavigationHeaders(
        from sourceHeaders: [MessageHeader],
        workflowHeaders: [MessageHeader],
        dateOverrides: [MessageHeader.ID: Date]
    ) -> [MessageHeader] {
        let orderedHeaders = snoozeWakePromotionEligible
            ? MessageListSortPolicy.sorted(
                workflowHeaders,
                by: mailboxSortOrder,
                pinnedIDs: pinnedMessageIDs,
                dateOverrides: dateOverrides
            )
            : workflowHeaders
        return MessageListNavigationHeaders.headers(
            from: orderedHeaders,
            threadContext: groupByThread && backend.groupsMessagesIntoThreads ? sourceHeaders : [],
            pinnedIDs: pinnedMessageIDs
        )
    }

    private var selectedBulkHeaders: [MessageHeader] {
        headers.filter { navigation.bulkSelection.contains($0.id) }
    }

    /// The checked messages, with the older ones of each closed conversation. Snooze and Done find
    /// the rest of a conversation themselves and use `selectedBulkHeaders`.
    private var bulkTargetIDs: Set<MessageHeader.ID> {
        PeopleUpdatesListLayoutPolicy.bulkTargetIDs(
            for: navigation.bulkSelection,
            in: presentationSnapshot,
            // The Updates tab lists every message on its own.
            groupsThreads: allowsInlineThreadDisclosure && groupByThread && backend.groupsMessagesIntoThreads,
            expandedThreadIDs: expandedThreadIDs
        )
    }

    private var bulkTargetHeaders: [MessageHeader] {
        let ids = bulkTargetIDs
        return headers.filter { ids.contains($0.id) }
    }

    private func workflowVisibleHeaders(
        from headers: [MessageHeader],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [MessageHeader] {
        _ = inboxCategoryOverrideRevision
        let filtered = MessageListSortPolicy.filtered(
            headers,
            by: navigation.mailboxFilter,
            now: now,
            calendar: calendar
        )
        let workflowVisible = LocalMessageWorkflowVisibilityPolicy.headers(
            filtered,
            candidates: headers,
            sourceID: workflowSourceID,
            mode: workflowVisibilityMode,
            state: localMessageWorkflowState,
            now: now,
            projection: workflowConversationProjection
        )
        let categoryFiltered = InboxClassificationVisibilityPolicy.headers(
            workflowVisible,
            sourceID: sourceID,
            selectedCategory: activeInboxCategory,
            settings: inboxClassificationSettings,
            overrideStore: inboxCategoryOverrideStore
        )
        return peopleUpdatesFilteredHeaders(from: categoryFiltered)
    }

    private var pinnedMessageIDs: Set<MessageHeader.ID> {
        pinnedMessageIDSet
    }

    private func folderStatsFooterPresentation(
        presentation: MessageListPresentationSnapshot
    ) -> MessageListFolderStatsFooterPresentation? {
        guard showFolderStats, let folder else { return nil }
        // Unread/pinned tallies come from the cached snapshot's single source
        // pass — the values match the previous per-render filters exactly.
        return MessageListPresentation.folderStatsFooter(
            MessageListFolderStats(
                folderName: folderDisplayName ?? folder.name,
                totalCount: max(folder.totalCount, max(loadedFolderHeaders.count, headers.count)),
                unreadCount: max(unreadCount?.value ?? folder.unreadCount, presentation.unreadHeaderCount),
                loadedCount: max(loadedFolderHeaders.count, headers.count),
                visibleCount: presentation.headers.count,
                pinnedCount: presentation.pinnedHeaderCount,
                isThreaded: groupByThread,
                isConstrained: navigation.mailboxFilter.isActive || !trimmedSearchText.isEmpty
            ),
            detail: mailboxFolderStatsDetail
        )
    }

    private var trimmedSearchText: String {
        navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The field scope applied to the typed text: a field token wins over the macOS options bar.
    private var searchScope: SearchScope {
        navigation.searchScope
    }

    /// When true, search spans every folder in the mailbox instead of just
    /// the folder being viewed. Owned by the navigation state so the iOS search
    /// field's scope bar can set it; resets to false on folder/account switch.
    private var searchAllFolders: Bool {
        get { navigation.searchAllMailboxes }
        nonmutating set { navigation.searchAllMailboxes = newValue }
    }

    /// Composite key for the consolidated search-filter `.task`. Changes to
    /// `searchScope`, `navigation.searchExecution`, or `searchAllFolders` during an
    /// active search fire a single task through this key instead of three
    /// separate tasks each doing their own debounce wait and search-plan
    /// computation.
    /// Search text and search options, observed together so one change runs one reload.
    private struct SearchChangeTrigger: Equatable {
        let text: String
        let filterKey: String
    }

    private var searchFilterKey: String {
        "\(searchScope.rawValue)|\(navigation.searchExecution.rawValue)|\(searchAllFolders)"
    }

    private var naturalLanguageSearchChips: [NaturalLanguageSearchChip] {
        guard !trimmedSearchText.isEmpty else { return [] }
        return searchChipsCache.chips(
            text: trimmedSearchText,
            folderID: folder?.id,
            execution: navigation.searchExecution,
            searchScope: searchScope,
            calendar: calendar
        )
    }

    private func removeSearchChip(_ chip: NaturalLanguageSearchChip) {
        navigation.searchText = NaturalLanguageSearchChipEditing.removing(
            chip,
            from: navigation.searchText
        )
    }

    private func shouldLoadMore(
        afterAppearingAt index: Int,
        totalCount: Int
    ) -> Bool {
        MessageListPaginationTriggerPolicy.shouldLoadMore(
            appearingIndex: index,
            totalCount: totalCount,
            hasMore: hasMore,
            isLoadingMore: isLoadingMore,
            isSearching: MessageListReloadPolicy.operation(
                forSearchText: navigation.searchText
            ) != .folder
        )
    }

    private func togglePinned(_ header: MessageHeader) {
        do {
            pinnedMessageIDsRaw = try MailPinnedMessages.toggling(
                sourceID: workflowSourceID, messageID: header.id, in: pinnedMessageIDsRaw
            )
            refreshPinnedMessageIDSet()
        } catch {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
        }
    }

    private var visibleBulkRowIDs: Set<MessageHeader.ID> {
        PeopleUpdatesListLayoutPolicy.visibleBulkRowIDs(
            in: presentationSnapshot,
            showsPeopleUpdatesBar: showsPeopleUpdatesBar,
            activeTab: activePeopleUpdatesTab,
            groupByDate: groupByDate,
            sourceID: sourceID,
            expandedUpdateBundleIDs: expandedUpdateBundleIDs,
            allowsInlineThreading: allowsInlineThreadDisclosure,
            groupsThreads: groupByThread && backend.groupsMessagesIntoThreads,
            expandedThreadIDs: expandedThreadIDs
        )
    }

    private func toggleDateSection(_ sectionID: MessageListDateSection.ID) {
        if collapsedDateSectionIDs.contains(sectionID) {
            collapsedDateSectionIDs.remove(sectionID)
        } else {
            collapsedDateSectionIDs.insert(sectionID)
            guard !navigation.bulkSelection.isEmpty else { return }
            navigation.bulkSelection.formIntersection(visibleBulkRowIDs)
        }
    }

    /// ADR-0020: a backend that cannot group conversations must render a
    /// single message — no count badge and no chevron that cannot expand.
    private func threadCount(for header: MessageHeader, in presentation: MessageListPresentationSnapshot) -> Int {
        guard groupByThread,
              backend.groupsMessagesIntoThreads
        else { return 1 }
        return max(1, presentation.headersByThreadID.count(for: header.threadID))
    }

    private func selectMessage(_ header: MessageHeader, expandsSelectedMessage: Bool = true) {
        #if os(macOS)
        // Pointer selection claims container focus too: the focused list is
        // the one arrow keys drive, matching Apple Mail's selection tint.
        listKeyboardFocus = true
        #endif
        #if os(iOS)
        navigation.didOpenSearchResult()
        #endif
        navigation.selectMessage(
            header,
            from: navigationHeaders(for: headers),
            expandsSelectedMessage: expandsSelectedMessage
        )
        onSelectMessage?(header)
    }

    /// macOS: a plain click always returns to single selection, replacing any
    /// checked rows. iOS keeps its tap-to-toggle selection mode.
    private var plainClickReplacesBulkSelection: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    #if os(macOS)
    /// Row IDs in the order the list shows them, skipping collapsed date
    /// sections and collapsed Updates bundles; the order Shift ranges and
    /// Select All work in.
    private var visibleRowIDs: [MessageHeader.ID] {
        renderedSelectableHeaders(in: presentationSnapshot).map(\.id)
    }

    private func applySelection(_ result: MessageListSelectionMath.Result) {
        navigation.bulkSelection = result.checkedIDs
        rangeState.anchorID = result.anchorID
        rangeState.cursorID = result.cursorID
    }

    private func resetRangeAnchor(to id: MessageHeader.ID?) {
        rangeState.anchorID = id
        rangeState.cursorID = id
    }

    /// Command-click toggles a row; Shift-click selects from the anchor.
    private func handleModifiedClick(_ modifier: MessageListClickModifier, for header: MessageHeader) {
        guard !isPerformingMutation else { return }
        listKeyboardFocus = true
        switch modifier {
        case .toggle:
            applySelection(MessageListSelectionMath.toggling(
                header.id,
                checked: navigation.bulkSelection,
                selectedID: navigation.selectedMessageID
            ))
        case .range:
            applySelection(MessageListSelectionMath.range(
                to: header.id,
                anchorID: rangeState.anchorID,
                selectedID: navigation.selectedMessageID,
                order: visibleRowIDs
            ))
        }
    }

    /// Shift-up / Shift-down: grow or shrink the range from the anchor.
    private func extendSelection(by delta: Int) {
        guard !isPerformingMutation else { return }
        applySelection(MessageListSelectionMath.extending(
            by: delta,
            anchorID: rangeState.anchorID,
            cursorID: rangeState.cursorID,
            selectedID: navigation.selectedMessageID,
            order: visibleRowIDs
        ))
    }

    /// Single-key mail actions with the list focused (#300).
    private func performSingleKeyShortcut(
        _ shortcut: MailSingleKeyShortcut,
        presentation: MessageListPresentationSnapshot
    ) -> Bool {
        guard navigation.presentedSheet == nil else { return false }
        guard let action = shortcut.menuAction else {
            // J and K follow the plain arrow keys exactly, including Updates sender bundles.
            collapseBulkSelectionToCursor()
            if !allowsInlineThreadDisclosure {
                moveUpdatesKeyboardSelection(delta: shortcut == .previous ? -1 : 1)
            } else {
                moveThreadKeyboardSelection(forward: shortcut == .next)
            }
            return true
        }
        guard navigation.bulkSelection.isEmpty, !isMutationActionBlocked,
              let header = presentation.shortcutTarget(
                  messageID: navigation.selectedMessageID,
                  source: navigation.selectedSourceID
              ),
              contextMenuPresentation(for: header).action(action)?.isEnabled == true else { return false }
        performRowMailAction(action, for: header)
        return true
    }

    /// Command-A with the list focused.
    private func selectAllVisibleMessages() {
        guard !isPerformingMutation else { return }
        applySelection(MessageListSelectionMath.selectingAll(
            order: visibleRowIDs,
            selectedID: navigation.selectedMessageID
        ))
    }

    /// A plain arrow key after a range returns to one selected row, moving
    /// from the end of the range the user was last extending.
    private func collapseBulkSelectionToCursor() {
        guard !navigation.bulkSelection.isEmpty else { return }
        let target = rangeState.cursorID
        navigation.endSelection()
        if let target, navigation.currentFolderHeaders.contains(where: { $0.id == target }) {
            navigation.selectedMessageID = target
        }
    }

    /// Delete, Escape, Home, End, Page Up and Page Down on the focused list.
    /// The list container only receives these while it holds keyboard focus,
    /// so the search field and other text inputs keep their own editing keys.
    private func handleListKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard let command = MessageListKeyboardNavigation.command(for: press.key, modifiers: press.modifiers) else {
            return .ignored
        }
        switch command {
        case .deleteSelection:
            // Destructive: act once per physical press, never on key repeat.
            guard listKeyboardFocus, press.phase == .down else { return .ignored }
            deleteSelectionFromKeyboard()
            return .handled
        case .clearSelection:
            // Nothing to clear: let Escape reach whatever else wants it.
            guard navigation.isInSelectionMode else { return .ignored }
            navigation.endSelection()
            return .handled
        case .moveToStart, .moveToEnd, .pageUp, .pageDown:
            listKeyboardFocus = true
            if !allowsInlineThreadDisclosure {
                moveUpdatesKeyboardSelection(command: command)
            } else if let target = threadKeyboardModel().target(for: command, from: keyboardSelectedRowID) {
                navigation.selectKeyboardRow(target)
            }
            return .handled
        }
    }

    /// The rows the arrow keys walk: visible parents in list order, with each
    /// expanded thread's replies right after their parent, as rendered.
    private func threadKeyboardModel() -> MessageListThreadKeyboardModel<MessageHeader.ID> {
        presentationSnapshot.keyboardModel(
            threaded: groupByThread && backend.groupsMessagesIntoThreads,
            expandedThreadIDs: expandedThreadIDs
        )
    }

    /// The row that shows the selection: the message itself, or its parent
    /// while its thread is collapsed.
    private var keyboardSelectedRowID: MessageHeader.ID? {
        presentationSnapshot.selectedRowID(
            selectedMessageID: navigation.selectedMessageID,
            selectedSourceID: navigation.selectedSourceID,
            expandedThreadIDs: expandedThreadIDs
        )
    }

    /// Fetches the row that ↓ opens, for people who made recent mail searchable.
    private func prepareNextMessage() {
        guard let backgroundIndexing, backgroundIndexing.mayPrepareNext else { return }
        let selected = keyboardSelectedRowID
        let next = selected == nil ? nil : threadKeyboardModel().adjacent(to: selected, forward: true)
        backgroundIndexing.prepareNext(
            navigation.loadedHeader(next), sourceID: navigation.selectedSourceID, folders: allFolders
        )
    }

    /// ↑ / ↓ and K / J: the previous or next displayed row, replies included.
    private func moveThreadKeyboardSelection(forward: Bool) {
        guard let target = threadKeyboardModel().adjacent(to: keyboardSelectedRowID, forward: forward) else { return }
        navigation.selectKeyboardRow(target)
    }

    /// → expands the selected thread; ← collapses it, or moves from a reply
    /// to its parent. A collapsed thread keeps an older selected reply
    /// selected; its parent row shows it.
    private func handleThreadDisclosureKey(_ press: KeyPress) -> KeyPress.Result {
        guard allowsInlineThreadDisclosure,
              let direction = MessageListKeyboardNavigation.threadDirection(for: press.key, modifiers: press.modifiers)
        else { return .ignored }
        let model = threadKeyboardModel()
        let row = keyboardSelectedRowID
        let action = direction == .expand ? model.rightArrowAction(from: row) : model.leftArrowAction(from: row)
        guard let action else { return .ignored }
        listKeyboardFocus = true
        switch action {
        case .select(let id):
            navigation.selectKeyboardRow(id)
        case .expand(let threadKey):
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                _ = expandedThreadIDs.insert(threadKey)
            }
        case .collapse(let threadKey):
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                _ = expandedThreadIDs.remove(threadKey)
            }
        }
        return .handled
    }

    private func moveUpdatesKeyboardSelection(delta: Int) {
        UpdatesSenderBundler.applyKeyboardSelection(
            delta: delta,
            rows: renderedSelectableHeaders(in: presentationSnapshot),
            navigation: navigation
        )
    }

    private func moveUpdatesKeyboardSelection(command: MessageListKeyCommand) {
        UpdatesSenderBundler.applyKeyboardSelection(
            command: command,
            rows: renderedSelectableHeaders(in: presentationSnapshot),
            navigation: navigation
        )
    }

    /// Moves the bulk selection, or the single selected message, to Trash
    /// through the same paths as the row's Delete swipe action and the bulk
    /// bar: undo registration, permanent-delete confirmation and rollback
    /// all apply.
    private func deleteSelectionFromKeyboard() {
        guard !isMutationActionBlocked else { return }
        if !navigation.bulkSelection.isEmpty {
            performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
            Task { await bulkDelete() }
            return
        }
        guard let header = navigation.selectedHeader else { return }
        performDirectMessageActionFeedback(MessageCommandPresentation.feedback(for: .delete))
        if isPermanentDelete(for: header) {
            pendingDeleteHeaderID = header.id
        } else {
            Task { await deleteRow(header: header) }
        }
    }

    /// Return activates the selected row like a click: drafts reopen in
    /// the composer, multi-message threads expand, bulk mode toggles.
    private func activateSelectedMessageFromKeyboard() {
        guard let header = navigation.selectedHeader else { return }
        if !navigation.bulkSelection.isEmpty {
            toggleSelection(for: header)
            return
        }
        if folder?.role == .drafts,
           composeActions.openDraft(header, sourceID: sourceID) {
            return
        }
        guard allowsInlineThreadDisclosure,
              backend.groupsMessagesIntoThreads,
              threadCount(for: header, in: presentationSnapshot) > 1 else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            MessageListInlineExpansion.toggle(
                threadID: header.threadID,
                in: &expandedThreadIDs
            )
        }
    }
    #endif

    private func recordRecentRecipients(from headers: [MessageHeader]) {
        let account = backend.account
        let excluded = [account.emailAddress] + Array(accountOwnedMailboxEmails)
        Task(priority: .utility) {
            await RecentRecipientRecorder.shared.record(headers: headers, accountID: account.id, excludingEmails: excluded)
        }
    }

    /// Re-parses the pinned-message identifier list from its stored string form.
    /// Holds every pin for this source, loaded or not; callers only test
    /// membership against loaded headers.
    private func refreshPinnedMessageIDSet() {
        pinnedMessageIDSet = MailPinnedMessages.messageIDs(in: pinnedMessageIDsRaw, sourceID: workflowSourceID)
    }

    private func reload() async {
        guard let folder else {
            clearRefreshArrivals()
            loadedFolderHeaders = []
            headers = []
            navigation.currentFolderHeaders = []
            nextPageToken = nil
            hasMore = false
            hasPagedBeyondFirstPage = false
            lastOlderPageStart = nil
            pageReplayFallback = nil
            visitedOlderPageTokens.removeAll()
            needsManualPageContinuation = false
            firstPageHeaderIDs = []
            hasLoadedFirstPage = false
            loadedFolderIdentity = nil
            isLoading = false
            isLoadingMore = false
            activeFolderLoadRequest = nil
            activeLoadMoreRequest = nil
            activeSearchRequest = nil
            activeMutationRequest = nil
            needsReloadAfterWorkUnblocks = false
            mutationErrorStatus = nil
            loadMoreErrorStatus = nil
            return
        }
        let request = MessageListFolderLoadRequest(
            folderID: folder.id,
            sourceID: sourceID,
            backendIdentity: ObjectIdentifier(backend),
            sourceRevision: sourceSectionsRevisionProvider?(),
            reloadRequestID: navigation.reloadRequestID
        )
        guard canStartFolderLoad(request) else {
            rememberReloadAfterWorkUnblocks()
            return
        }
        let isSameFolder = loadedFolderIdentity == request.identityKey && loadedBackendIdentity == request.backendIdentity
        if !isSameFolder {
            viewport.reset()
            clearRefreshArrivals()
            hasLoadedFirstPage = false
        }
        needsReloadAfterWorkUnblocks = false
        folderLoadGeneration &+= 1
        activeFolderLoadRequest = request
        defer {
            // Metadata can advance even while a fetch fails or is cancelled.
            // Never strand this owner or clear the replacement's loading flag.
            if activeFolderLoadRequest == request {
                if !Task.isCancelled { restartFolderLoadIfSupersededBySourceRevision(request) }
                finishFolderLoad(request)
            }
        }
        activeSearchRequest = nil
        isLoading = true
        errorMessage = nil
        mutationErrorStatus = nil
        loadMoreErrorStatus = nil
        isLoadingMore = false
        activeLoadMoreRequest = nil
        activeMutationRequest = nil
        let headersAtLoadStart = loadedFolderHeaders
        let interval = MailUIPerformanceDiagnostics.beginInterval("Message List Reload")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        do {
            var page = try await messages(in: folder, pageToken: nil)
            guard canApplyFolderLoadResponse(request) else {
                restartFolderLoadIfSupersededBySourceRevision(request)
                return
            }
            if let sourceID {
                let filed = try await SenderMoveRuntime.filePage(
                    page, token: nil, inbox: folder, folders: allFolders, sourceID: sourceID, backend: backend
                )
                page = filed.page
                if let error = filed.error, canApplyFolderLoadResponse(request) {
                    mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
                }
            }
            guard canApplyFolderLoadResponse(request) else {
                restartFolderLoadIfSupersededBySourceRevision(request)
                return
            }
            let finalHeaders = await applyAutomaticLocalRulesIfNeeded(
                headers: page.headers,
                folder: folder
            )
            let refreshedIDs = Set(finalHeaders.map(\.id))
            let unchangedFirstPage = isSameFolder && firstPageHeaderIDs == refreshedIDs && firstPageToken == page.nextPageToken
            let checksBoundary = MessageListRefreshMerge.refreshBoundary(
                sameFolder: isSameFolder, paged: hasPagedBeyondFirstPage, previousIDs: firstPageHeaderIDs,
                refreshedIDs: refreshedIDs, previousToken: firstPageToken, refreshedToken: page.nextPageToken
            )
            var displacedIDs = Set<MessageHeader.ID>()
            if checksBoundary, !firstPageHeaderIDs.isSubset(of: refreshedIDs), let token = page.nextPageToken {
                do {
                    let boundary = try await messages(in: folder, pageToken: token)
                    displacedIDs = firstPageHeaderIDs.intersection(boundary.headers.map(\.id))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard canApplyFolderLoadResponse(request) else { return }
                    // Keep the last coherent window until its boundary can be read again.
                    loadMoreErrorStatus = MessageListPresentation.partialLoadErrorStatus(for: error)
                    finishFolderLoad(request)
                    return
                }
            }
            guard canApplyFolderLoadResponse(request) else {
                restartFolderLoadIfSupersededBySourceRevision(request)
                return
            }
            try Task.checkCancellation()
            let displacedWindow = MessageListRefreshMerge.displacedWindow(
                sameFolder: isSameFolder, previousIDs: firstPageHeaderIDs, refreshedIDs: refreshedIDs,
                previous: loadedFolderHeaders, refreshed: finalHeaders, next: page.nextPageToken
            )
            let keepOlderPages = isSameFolder &&
                (!hasPagedBeyondFirstPage || unchangedFirstPage || checksBoundary || displacedWindow)
                && page.nextPageToken != nil
            var mergedHeaders = MessageListRefreshMerge.headers(
                refreshedFirstPage: finalHeaders, previousLoadedHeaders: loadedFolderHeaders,
                previousFirstPageHeaderIDs: displacedWindow ? [] : firstPageHeaderIDs.subtracting(displacedIDs),
                isSameFolder: keepOlderPages
            )
            let arrivalIDs = unchangedFirstPage ? [] : MessageListRefreshArrivalPolicy.arrivalIDs(
                refreshedFirstPageIDs: finalHeaders.map(\.id),
                previousLoadedIDs: Set(loadedFolderHeaders.map(\.id)),
                previousFirstPageWasLoaded: hasLoadedFirstPage,
                isSameFolder: isSameFolder
            )
            showRefreshArrivals(arrivalIDs)
            do {
                let wakeCandidates = try await loadExpiredInboxWakeCandidates(
                    folder: folder,
                    sourceID: request.sourceID ?? workflowSourceID,
                    loadedHeaders: mergedHeaders,
                    snoozes: localMessageWorkflowState.snoozes,
                    now: Date(),
                    isCurrent: {
                        guard !Task.isCancelled,
                              canApplyFolderLoadResponse(request),
                              snoozeWakePromotionEligible else {
                            return false
                        }
                        return true
                    }
                )
                guard canApplyFolderLoadResponse(request) else {
                    restartFolderLoadIfSupersededBySourceRevision(request)
                    return
                }
                guard !Task.isCancelled else {
                    finishFolderLoad(request)
                    return
                }
                if snoozeWakePromotionEligible {
                    mergedHeaders.append(contentsOf: wakeCandidates)
                }
            } catch is CancellationError {
                guard canApplyFolderLoadResponse(request) else {
                    restartFolderLoadIfSupersededBySourceRevision(request)
                    return
                }
                guard !Task.isCancelled else {
                    finishFolderLoad(request)
                    return
                }
            } catch {
                guard canApplyFolderLoadResponse(request) else {
                    restartFolderLoadIfSupersededBySourceRevision(request)
                    return
                }
                guard !Task.isCancelled else {
                    finishFolderLoad(request)
                    return
                }
                if snoozeWakePromotionEligible {
                    loadMoreErrorStatus = MessageListPresentation.partialLoadErrorStatus(for: error)
                }
            }
            if !loadedFolderHeaders.sharesRetainedBuffer(with: headersAtLoadStart) {
                mergedHeaders = MessageListRefreshMerge.preservingConcurrentAppends(
                    refreshedHeaders: mergedHeaders,
                    currentLoadedHeaders: loadedFolderHeaders,
                    baselineHeaderIDs: Set(headersAtLoadStart.map(\.id))
                )
            }
            if !loadedFolderHeaders.sharesRetainedBuffer(with: mergedHeaders) { loadedFolderHeaders = mergedHeaders }
            if !headers.sharesRetainedBuffer(with: mergedHeaders) {
                if isSameFolder, !unchangedFirstPage { viewport.preservePosition() }
                headers = mergedHeaders
            }
            // Learn only the refreshed first page. Older loaded rows are
            // already indexed by their own page load, so scanning the complete
            // visible cache here makes recipient suggestions scale with mailbox
            // size instead of the 50-row refresh budget.
            recordRecentRecipients(from: finalHeaders)
            let previousSelection = navigation.selectedMessageID
            navigation.replaceCurrentFolderHeaders(
                navigationHeaders(for: mergedHeaders),
                selectFirstIfNeeded: selectsFirstMessageWhenNeeded
            )
            if isSameFolder, previousSelection != navigation.selectedMessageID {
                rowSelection.suppressReveal(of: navigation.selectedMessageID, in: sourceID)
            }
            let recheckExhausted = unchangedFirstPage && hasPagedBeyondFirstPage && nextPageToken == nil && page
                .nextPageToken != nil
            if checksBoundary || recheckExhausted {
                // Re-read the last loaded page: offset cursors may shift after a deletion.
                // This also works with opaque keyset cursors, without parsing provider tokens.
                pageReplayFallback = page.nextPageToken
                nextPageToken = lastOlderPageStart ?? page.nextPageToken
                visitedOlderPageTokens.removeAll()
                needsManualPageContinuation = false
            } else if !unchangedFirstPage || !hasPagedBeyondFirstPage {
                nextPageToken = page.nextPageToken
                lastOlderPageStart = nil
                pageReplayFallback = nil
                visitedOlderPageTokens.removeAll()
                needsManualPageContinuation = false
                hasPagedBeyondFirstPage = displacedWindow
            }
            hasMore = nextPageToken != nil
            firstPageToken = page.nextPageToken
            firstPageHeaderIDs = refreshedIDs
            hasLoadedFirstPage = true
            loadedFolderIdentity = request.identityKey
            loadedBackendIdentity = request.backendIdentity
            MailUIPerformanceDiagnostics.logListFinished(
                surface: .messageList,
                path: .reload,
                resultCount: mergedHeaders.count,
                hasMore: hasMore,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            finishFolderLoad(request)
            if recheckExhausted { await loadMore() }
        } catch is CancellationError {
            guard canApplyFolderLoadResponse(request) else { return }
            finishFolderLoad(request)
        } catch {
            guard canApplyFolderLoadResponse(request) else { return }
            let savedDrafts = await MessageListLoadFailurePolicy.savedDrafts(
                in: folder, sourceID: request.sourceID ?? workflowSourceID, backend: backend
            )
            guard canApplyFolderLoadResponse(request) else { return }
            let keepsLoadedRows = isSameFolder && hasLoadedFirstPage && !loadedFolderHeaders.isEmpty
            let rows = MessageListLoadFailurePolicy.rows(
                loaded: keepsLoadedRows ? loadedFolderHeaders : [], savedDrafts: savedDrafts
            )
            if rows.isEmpty {
                errorMessage = MessageListPresentation.errorReason(for: error)
            } else {
                mutationErrorStatus = MessageListPresentation.refreshErrorStatus(for: error)
            }
            if !keepsLoadedRows || rows.count > loadedFolderHeaders.count {
                loadedFolderHeaders = rows
                headers = rows
                navigation.replaceCurrentFolderHeaders(navigationHeaders(for: rows))
            }
            if keepsLoadedRows {
                finishFolderLoad(request)
                return
            }
            nextPageToken = nil
            hasMore = false
            hasPagedBeyondFirstPage = false
            lastOlderPageStart = nil
            pageReplayFallback = nil
            visitedOlderPageTokens.removeAll()
            needsManualPageContinuation = false
            firstPageHeaderIDs = []
            hasLoadedFirstPage = false
            loadedFolderIdentity = nil
            isLoadingMore = false
            activeLoadMoreRequest = nil
            loadMoreErrorStatus = nil
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .messageList,
                path: .reload,
                error: error,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            finishFolderLoad(request)
        }
    }

    /// Pull to refresh fetches from the server through the root's refresh, like the Refresh
    /// command, then reloads. An active search only re-runs the search.
    private func pullToRefresh() async {
        guard let onRefresh,
              MessageListReloadPolicy.operation(forSearchText: navigation.searchText) == .folder
        else {
            await reloadVisibleMessages()
            return
        }
        if await onRefresh() == nil {
            await reloadVisibleMessages()
        }
    }

    private func reloadVisibleMessages() async {
        switch MessageListReloadPolicy.operation(forSearchText: navigation.searchText) {
        case .folder:
            await reload()
        case .search:
            await reloadForSearchChange()
        }
    }

    private func refreshArrivalDelay(for headerID: MessageHeader.ID) -> TimeInterval {
        guard let index = refreshArrivalIDs.firstIndex(of: headerID) else { return 0 }
        return Double(index) * 0.04
    }

    private func showRefreshArrivals(_ messageIDs: [MessageHeader.ID]) {
        guard !messageIDs.isEmpty else { return }
        refreshArrivalClearTask?.cancel()
        refreshArrivalIDs = messageIDs
        refreshArrivalClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            refreshArrivalIDs = []
        }
    }

    private func clearRefreshArrivals() {
        refreshArrivalClearTask?.cancel()
        refreshArrivalClearTask = nil
        refreshArrivalIDs = []
    }

    private func loadMore() async {
        guard activeFolderLoadRequest == nil, navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let folder,
              let token = nextPageToken else { return }
        let request = MessageListPageRequest(
            folderID: folder.id,
            sourceID: sourceID,
            pageToken: token, folderLoadGeneration: folderLoadGeneration
        )
        guard canStartLoadMore(request) else {
            rememberReloadAfterWorkUnblocks()
            return
        }
        needsReloadAfterWorkUnblocks = false
        activeLoadMoreRequest = request
        defer { finishLoadMore(request) }
        isLoadingMore = true
        loadMoreErrorStatus = nil
        let interval = MailUIPerformanceDiagnostics.beginInterval("Message List Load More")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        do {
            let headersAtStart = headers
            let result = try await MessageListRefreshMerge.olderPage(
                start: token, containsLoadedID: navigation.pageMembership(for: headersAtStart),
                visited: visitedOlderPageTokens, fallbackStart: pageReplayFallback
            ) { cursor in
                let page = try await messages(in: folder, pageToken: cursor)
                guard canApplyPageResponse(request) else { throw CancellationError() }
                guard let sourceID else { return page }
                let filed = try await SenderMoveRuntime.filePage(
                    page, token: cursor, inbox: folder, folders: allFolders, sourceID: sourceID, backend: backend
                )
                guard canApplyPageResponse(request) else { throw CancellationError() }
                if let error = filed.error {
                    mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
                }
                return filed.page
            }
            #if os(macOS)
            await viewport.waitForScrollToPause()
            #endif
            guard canApplyPageResponse(request) else { return }
            let previousHeaders = headers
            let new: [MessageHeader]
            if headersAtStart.sharesRetainedBuffer(with: previousHeaders) {
                new = result.headers
            } else {
                // A wake or local mutation may have changed IDs mid-fetch.
                let contains = navigation.pageMembership(for: previousHeaders)
                new = result.headers.filter { !contains($0.id) }
            }
            let extended = new.isEmpty ? previousHeaders : previousHeaders + new
            let appendedToTail = presentationSnapshotCache.appendTailInPlace(
                previousHeaders: previousHeaders, appended: new,
                newHeaders: extended, calendar: calendar, now: Date(),
                workflowProjection: {
                    workflowConversationProjectionCache.projection(
                        for: extended, sourceID: workflowSourceID, state: localMessageWorkflowState
                    )
                }
            )
            let tailOnly = appendedToTail && expandedThreadIDs.isEmpty
            withTransaction(MessageListPageProgress.publication(tailOnly: tailOnly)) {
                if !new.isEmpty {
                    loadedFolderHeaders = loadedFolderHeaders.sharesRetainedBuffer(with: previousHeaders)
                        ? extended : loadedFolderHeaders + new
                    if !tailOnly { viewport.preservePosition() }
                    headers = extended
                    let projected = navigationHeaders(for: extended)
                    if appendedToTail, projected.sharesRetainedBuffer(with: extended) {
                        navigation.adoptAppendedHeaders(extended, after: previousHeaders)
                    } else {
                        navigation.replaceCurrentFolderHeaders(projected)
                    }
                }
                pageReplayFallback = nil
                lastOlderPageStart = result.lastStart
                visitedOlderPageTokens = result.visited
                needsManualPageContinuation = new.isEmpty && result.next != nil
                hasPagedBeyondFirstPage = true
                nextPageToken = result.next
                hasMore = result.next != nil
            }
            if !new.isEmpty { recordRecentRecipients(from: new) }
            MailUIPerformanceDiagnostics.logListFinished(
                surface: .messageList,
                path: .loadMore,
                resultCount: new.count,
                hasMore: hasMore,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        } catch is CancellationError {
            return
        } catch {
            guard canApplyPageResponse(request) else { return }
            loadMoreErrorStatus = MessageListPresentation.loadMoreErrorStatus(for: error)
            hasMore = false
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .messageList,
                path: .loadMore,
                error: error,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
        }
    }

    private func canApplyFolderLoadResponse(_ request: MessageListFolderLoadRequest) -> Bool {
        let currentSourceID = navigation.selectedSourceID
        let currentBackends = currentBackendsProvider?() ?? [backend]
        let currentBackendIdentity = MessageListFolderLoadResponsePolicy.currentBackendIdentity(
            currentSourceID: currentSourceID,
            viewBackendAccountID: backend.account.id,
            backends: currentBackends.map { (accountID: $0.account.id, identity: ObjectIdentifier($0)) }
        )
        guard currentSourceID.map({ isSourceAvailable?($0) ?? true }) ?? true else { return false }
        return MessageListFolderLoadResponsePolicy.canApplyFolderLoadResponse(
            request: request,
            activeRequest: activeFolderLoadRequest,
            currentSourceID: currentSourceID,
            currentFolderID: navigation.selectedFolderID,
            currentReloadRequestID: navigation.reloadRequestID,
            currentSearchText: navigation.searchText,
            currentBackendIdentity: currentBackendIdentity,
            currentSourceRevision: sourceSectionsRevisionProvider?()
        )
    }

    private func restartFolderLoadIfSupersededBySourceRevision(_ request: MessageListFolderLoadRequest) {
        let currentSourceID = navigation.selectedSourceID
        let currentBackends = currentBackendsProvider?() ?? [backend]
        let currentBackendIdentity = MessageListFolderLoadResponsePolicy.currentBackendIdentity(
            currentSourceID: currentSourceID,
            viewBackendAccountID: backend.account.id,
            backends: currentBackends.map { (accountID: $0.account.id, identity: ObjectIdentifier($0)) }
        )
        guard currentSourceID.map({ isSourceAvailable?($0) ?? true }) ?? true else { return }
        guard MessageListFolderLoadResponsePolicy.shouldRestartFolderLoadForSourceRevisionChange(
            request: request,
            activeRequest: activeFolderLoadRequest,
            currentSourceID: currentSourceID,
            currentFolderID: navigation.selectedFolderID,
            currentReloadRequestID: navigation.reloadRequestID,
            currentSearchText: navigation.searchText,
            currentBackendIdentity: currentBackendIdentity,
            currentSourceRevision: sourceSectionsRevisionProvider?()
        ) else {
            return
        }
        finishFolderLoad(request)
        navigation.requestReload()
    }

    private func applyAutomaticLocalRulesIfNeeded(
        headers: [MessageHeader],
        folder: Folder
    ) async -> [MessageHeader] {
        guard isAutomaticLocalRulesEnabled else { return headers }
        let settings = LocalRulesSettings.load()
        let rules = settings.rules.filter(\.isEnabled)
        guard !rules.isEmpty else { return headers }

        let archiveFolderID = archiveFolder?.id
        let trashFolderID = allFolders.first(where: { $0.role == .trash })?.id
        let plan = LocalRulesRuntime.plan(
            rules: rules,
            headers: headers,
            folders: allFolders,
            capabilities: backend.capabilities,
            archiveFolderID: archiveFolderID,
            trashFolderID: trashFolderID,
            mode: .automatic
        )
        guard plan.totalExecutableActionCount > 0 else {
            return plan.executionResult.headers
        }

        do {
            try await LocalRulesRuntime.apply(
                plan: plan,
                backend: backend,
                sourceID: sourceID
            )
            let refreshedPage = try await messages(in: folder, pageToken: nil)
            return refreshedPage.headers
        } catch {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            return plan.executionResult.headers
        }
    }

    private func canStartFolderLoad(_ request: MessageListFolderLoadRequest) -> Bool {
        MessageListFolderLoadStartPolicy.canStartFolderLoad(
            request: request,
            activeRequest: activeFolderLoadRequest,
            isBlocked: isWorkBlocked || undoQueue?.isUndoing == true
        )
    }

    private func finishFolderLoad(_ request: MessageListFolderLoadRequest) {
        guard activeFolderLoadRequest == request else { return }
        activeFolderLoadRequest = nil
        isLoading = false
    }

    private func canApplyPageResponse(_ request: MessageListPageRequest) -> Bool {
        MessageListPageResponsePolicy.canApplyPageResponse(
            request: request,
            activeRequest: activeLoadMoreRequest,
            currentSourceID: navigation.selectedSourceID,
            currentFolderID: navigation.selectedFolderID,
            currentSearchText: navigation.searchText
        )
    }

    private func canStartLoadMore(_ request: MessageListPageRequest) -> Bool {
        MessageListPageStartPolicy.canStartPageLoad(
            request: request,
            activeRequest: activeLoadMoreRequest,
            isBlocked: isWorkBlocked || undoQueue?.isUndoing == true
        )
    }

    private func finishLoadMore(_ request: MessageListPageRequest) {
        guard activeLoadMoreRequest == request else { return }
        activeLoadMoreRequest = nil
        isLoadingMore = false
    }

    private func reloadForSearchChange() async {
        await searchWork.run { await performSearchChange() }
    }

    private func performSearchChange() async {
        guard !Task.isCancelled else { return }
        guard case .search(let query) = MessageListReloadPolicy.operation(
            forSearchText: navigation.searchText
        ) else {
            activeSearchRequest = nil
            activeAttachmentSearchQuery = nil
            await reload()
            return
        }
        clearRefreshArrivals()
        let searchPlan = MessageListSearchPlanPolicy.plan(
            text: query,
            sourceID: sourceID,
            selectedFolderID: folder?.id,
            execution: navigation.searchExecution,
            searchAllFolders: searchAllFolders,
            searchScope: searchScope,
            folders: allFolders
        )
        let request = searchPlan.request
        guard canStartSearch(request) else {
            rememberReloadAfterWorkUnblocks()
            return
        }
        needsReloadAfterWorkUnblocks = false
        activeSearchRequest = request
        let progressSource = sourceID ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let progressRequest = searchProgress.begin(sources: [progressSource])
        activeAttachmentSearchQuery = nil
        isLoading = false
        isLoadingMore = false
        activeFolderLoadRequest = nil
        activeLoadMoreRequest = nil
        activeMutationRequest = nil
        loadMoreErrorStatus = nil
        // Light debounce so the user can finish typing.
        let interval = MailUIPerformanceDiagnostics.beginInterval("Message List Search")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        guard await MessageListSearchDebouncePolicy.waitForDebounce(execution: navigation.searchExecution) else {
            finishSearch(request, progressRequest: progressRequest)
            return
        }
        guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request) else {
            finishSearch(request, progressRequest: progressRequest)
            return
        }
        isLoading = true
        errorMessage = nil
        mutationErrorStatus = nil
        loadMoreErrorStatus = nil
        guard let resolvedQuery = searchPlan.query else {
            activeAttachmentSearchQuery = nil
            searchProgress.apply(MailSearchUpdate(headers: [], coverage: .cached, replacesResults: true, isComplete: true),
                                 source: progressSource, request: progressRequest)
            headers = []
            navigation.replaceCurrentFolderHeaders([], selectFirstIfNeeded: false)
            finishSearch(request, progressRequest: progressRequest)
            return
        }
        activeAttachmentSearchQuery = !searchPlan.searchesCachedPDFs
            && resolvedQuery.hasAttachments != nil
            && resolvedQuery.execution != .cacheOnly
            ? resolvedQuery : nil
        let throttleState = SearchPartialUpdateThrottle()
        do {
            let results = try await MailSearchExecution
                .run(backend: backend, query: resolvedQuery, sourceID: sourceID,
                     cachedPDFFolders: searchPlan.searchesCachedPDFs ? allFolders : nil) { update in
                    await MainActor.run {
                        guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request),
                              searchProgress.apply(
                                  update,
                                  source: progressSource,
                                  request: progressRequest
                              ) else { return }
                        if update.isComplete || throttleState.shouldPublishNow() {
                            headers = searchProgress.headers(for: progressSource)
                            navigation.installPartialSearchHeaders(navigationHeaders(for: headers))
                        }
                    }
                }
            guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request) else {
                finishSearch(request, progressRequest: progressRequest)
                return
            }
            headers = results
            navigation.replaceCurrentFolderHeaders(
                navigationHeaders(for: results),
                selectFirstIfNeeded: selectsFirstMessageWhenNeeded,
                startsAtTop: true
            )
            MailUIPerformanceDiagnostics.logListSearchFinished(
                surface: .messageList,
                execution: navigation.searchExecution,
                resultCount: results.count,
                skippedSourceCount: 0,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            finishSearch(request, progressRequest: progressRequest)
        } catch is CancellationError {
            searchProgress.fail(source: progressSource, request: progressRequest)
            guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request) else {
                finishSearch(request, progressRequest: progressRequest)
                return
            }
            finishSearch(request, progressRequest: progressRequest)
        } catch {
            if MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
                for: error,
                execution: navigation.searchExecution
            ) {
                // Backend/server search is temporarily unavailable or rejected;
                // fall back to the already-loaded page without alarming the user.
                let resultCount = applyLocalSearchFallback(
                    searchQuery: resolvedQuery,
                    request: request,
                    progressRequest: progressRequest
                )
                MailUIPerformanceDiagnostics.logListSearchFinished(
                    surface: .messageList,
                    execution: navigation.searchExecution,
                    resultCount: resultCount,
                    skippedSourceCount: 0,
                    durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
                )
                return
            }
            guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request) else {
                finishSearch(request, progressRequest: progressRequest)
                return
            }
            searchProgress.fail(source: progressSource, request: progressRequest)
            errorMessage = searchProgress.headers(for: progressSource).isEmpty
                ? MessageListPresentation.errorReason(for: error)
                : nil
            MailUIPerformanceDiagnostics.logListFailed(
                surface: .messageList,
                path: .search,
                error: error,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            finishSearch(request, progressRequest: progressRequest)
        }
    }

    /// Apply the current search predicates over the already-loaded page when
    /// the server can't be searched (no server-side search, or a transient
    /// disconnect). Guarded by `canApplySearchResponse` so a stale response
    /// never clobbers a newer query.
    @discardableResult
    private func applyLocalSearchFallback(
        searchQuery: SearchQuery,
        request: MessageListSearchRequest,
        progressRequest: UUID
    ) -> Int {
        guard !Task.isCancelled, searchProgress.request == progressRequest, canApplySearchResponse(request) else {
            finishSearch(request, progressRequest: progressRequest)
            return 0
        }
        let results = MessageSearchFallback.filteredHeaders(
            in: loadedFolderHeaders,
            searchQuery: searchQuery
        )
        let progressSource = sourceID ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        searchProgress.apply(
            MailSearchUpdate(headers: results, coverage: .cached, replacesResults: true, isComplete: true),
            source: progressSource,
            request: progressRequest
        )
        headers = results
        navigation.replaceCurrentFolderHeaders(
            navigationHeaders(for: results),
            selectFirstIfNeeded: selectsFirstMessageWhenNeeded,
            startsAtTop: true
        )
        finishSearch(request, progressRequest: progressRequest)
        return results.count
    }

    private func canStartSearch(_ request: MessageListSearchRequest) -> Bool {
        MessageListSearchStartPolicy.canStartSearch(
            request: request,
            activeRequest: activeSearchRequest,
            replacesActiveRequest: true,
            isBlocked: isWorkBlocked || undoQueue?.isUndoing == true
        )
    }

    private func finishSearch(_ request: MessageListSearchRequest, progressRequest: UUID) {
        guard searchProgress.request == progressRequest else { return }
        searchProgress.finish(request: progressRequest)
        guard activeSearchRequest == request else { return }
        activeSearchRequest = nil
        activeAttachmentSearchQuery = nil
        isLoading = false
    }

    private func rememberReloadAfterWorkUnblocks() {
        if isWorkBlocked {
            needsReloadAfterWorkUnblocks = true
        }
    }

    private func canApplySearchResponse(_ request: MessageListSearchRequest) -> Bool {
        MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: activeSearchRequest,
            currentSearchText: navigation.searchText,
            currentSourceID: navigation.selectedSourceID,
            currentFolderID: navigation.selectedFolderID
        )
    }

    private func toggleRead(for header: MessageHeader) async {
        guard canStartMutation() else { return }
        let newValue = !header.isRead
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.updateHeader(id: header.id) { $0.isRead = newValue }
        updateCachedHeaders(ids: [header.id], allowsInPlacePatch: true) {
            $0.isRead = newValue
        }
        do {
            try await setRead(newValue, for: [header.id])
            undoQueue?.registerFlag(.read, originals: [header], newValue: newValue,
                                    sourceID: workflowSourceID, backend: backend, lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationUpdated(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    private func toggleFlag(for header: MessageHeader) async {
        guard canStartMutation() else { return }
        let newValue = !header.isFlagged
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.updateHeader(id: header.id) { $0.isFlagged = newValue }
        updateCachedHeaders(ids: [header.id], allowsInPlacePatch: true) {
            $0.isFlagged = newValue
        }
        do {
            try await setFlagged(newValue, for: [header.id])
            undoQueue?.registerFlag(.flagged, originals: [header], newValue: newValue,
                                    sourceID: workflowSourceID, backend: backend, lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationUpdated(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    /// Marks a single message as junk or not-junk.
    ///
    /// When marking as junk the message is removed from the current view
    /// (optimistically); not-junk moves the message back to the inbox.
    private func setJunk(_ isJunk: Bool, for header: MessageHeader) async {
        guard canStartMutation(), !blocksFiling([header]) else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        let ids: Set<MessageHeader.ID> = [header.id]
        mutationErrorStatus = nil
        // Optimistically remove from the visible folder either way.
        navigation.removeHeaders(ids: ids)
        removeCachedHeaders(ids: ids)
        do {
            let action = try await MailJunkUndo.perform(isJunk, header: header, folders: allFolders,
                                                        sourceID: workflowSourceID, backend: backend, lease: undoLease)
            undoQueue?.registerBatch([action], description: MailJunkUndo.description(isJunk), lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)
            await notifyMutationRemoved(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    /// Blocks the sender of a message via the backend's block-sender API.
    ///
    /// Requires prior user confirmation (the alert uses `.destructive`
    /// role). On success the message is removed from the current view.
    private func blockSender(email: String, header: MessageHeader, afterGrant: Bool = false) async {
        guard canStartMutation() else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        let ids: Set<MessageHeader.ID> = [header.id]
        mutationErrorStatus = nil
        do {
            if let sourceID {
                try await backend.blockSender(email: email, sourceID: sourceID)
            } else {
                try await backend.blockSender(email: email)
            }
            undoQueue?.discardPendingUndo(lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            // Also move the message to junk so it disappears from inbox.
            navigation.removeHeaders(ids: ids)
            removeCachedHeaders(ids: ids)
            finishMutation(request)
            await notifyMutationRemoved(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                blockSenderRetryHeader = header
                blockSenderPermission = requirement
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    /// A delete is permanent when the source has no Trash (local folders,
    /// ADR-0077), the message is already inside Trash or the draft exists only
    /// on this device — confirm first.
    private func isPermanentDelete(for header: MessageHeader) -> Bool {
        MailUndoableDelete.isPermanentDelete(of: header, from: header.folderID, folders: allFolders)
    }

    private func deleteRow(header: MessageHeader) async {
        guard canStartMutation() else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        let ids: Set<MessageHeader.ID> = [header.id]
        mutationErrorStatus = nil
        navigation.removeHeaders(ids: ids)
        removeCachedHeaders(ids: ids)
        do {
            let originalFolder = allFolders.first { $0.id == header.folderID }
                ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
            let receipt = try await MailUndoableDelete.perform(
                messageIDs: [header.id], from: originalFolder, folders: allFolders,
                sourceID: workflowSourceID, backend: backend
            )
            undoQueue?.registerMoves([receipt], description: String(localized: "Deleted", bundle: .module), lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationRemoved(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    private func archiveRow(header: MessageHeader) async {
        guard canStartMutation(),
              let archive = archiveFolder, header.folderID != archive.id,
              !blocksFiling([header])
        else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        let ids: Set<MessageHeader.ID> = [header.id]
        mutationErrorStatus = nil
        navigation.removeHeaders(ids: ids)
        removeCachedHeaders(ids: ids)
        do {
            let originalFolder = allFolders.first { $0.id == header.folderID }
                ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
            let receipt = try await backend.moveWithUndo(
                messageIDs: [header.id], from: originalFolder, to: archive, sourceID: workflowSourceID
            )
            undoQueue?.registerMoves([receipt], description: String(localized: "Archived", bundle: .module), lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationRemoved(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    private func moveRow(header: MessageHeader, to destination: Folder) async {
        guard header.folderID != destination.id, canStartMutation() else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        let ids: Set<MessageHeader.ID> = [header.id]
        mutationErrorStatus = nil
        navigation.removeHeaders(ids: ids)
        removeCachedHeaders(ids: ids)
        do {
            let originalFolder = allFolders.first { $0.id == header.folderID }
                ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
            let receipt = try await backend.moveWithUndo(
                messageIDs: [header.id], from: originalFolder, to: destination, sourceID: workflowSourceID
            )
            undoQueue?.registerMoves(
                [receipt],
                description: String(localized: "Moved to \(destination.name)", bundle: .module),
                lease: undoLease
            )
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationRemoved(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    private func toggleSelection(for header: MessageHeader) {
        guard !isPerformingMutation else { return }
        #if os(iOS)
        // The row's Select action enters the explicit selection mode, which then
        // outlasts unticking the last row until the user taps Cancel.
        if !navigation.isInSelectionMode {
            navigation.beginSelection(selecting: header.id)
            return
        }
        #endif
        if navigation.bulkSelection.contains(header.id) {
            navigation.bulkSelection.remove(header.id)
        } else {
            navigation.bulkSelection.insert(header.id)
        }
    }

    private func bulkSetRead(_ value: Bool) async {
        let ids = Array(bulkTargetIDs)
        guard !ids.isEmpty, canStartMutation() else { return }
        let idSet = Set(ids)
        let originals = headers.filter { idSet.contains($0.id) }
        guard originals.contains(where: { $0.isRead != value }) else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.updateHeaders(ids: idSet) { $0.isRead = value }
        updateCachedHeaders(ids: idSet, allowsInPlacePatch: true) {
            $0.isRead = value
        }
        do {
            guard Set(originals.map(\.id)) == idSet else {
                throw MailBackendError.backendSpecific(message: String(
                    localized: "The selection changed. Select the messages again.", bundle: .module
                ))
            }
            try await setRead(value, for: ids)
            undoQueue?.registerFlag(.read, originals: originals, newValue: value,
                                    sourceID: workflowSourceID, backend: backend, lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)
            // Optimistic unread-count reconciliation — counts are
            // adjusted on the source folder and clamped to >= 0
            // (The related feature request). The next folder-list refresh from the
            // backend will correct any drift.
            if let currentFolderID = folder?.id {
                let changedCount = originals.filter { $0.isRead != value }.count
                onUnreadCountChanged(currentFolderID, value ? -changedCount : changedCount)
            }

            await notifyMutationUpdated(messageIDs: ids)
        } catch {
            // The server may have accepted some of the messages. Keep those, with their undo.
            let completedIDs = Set((error as? PartialMutationError)?.completedMessageIDs ?? [])
            let completed = originals.filter { completedIDs.contains($0.id) }
            if !completed.isEmpty {
                undoQueue?.registerFlag(.read, originals: completed, newValue: value,
                                        sourceID: workflowSourceID, backend: backend, lease: undoLease)
            }
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
            guard !completed.isEmpty else { return }
            navigation.updateHeaders(ids: completedIDs) { $0.isRead = value }
            updateCachedHeaders(ids: completedIDs, allowsInPlacePatch: true) { $0.isRead = value }
            if let currentFolderID = folder?.id {
                let changedCount = completed.filter { $0.isRead != value }.count
                onUnreadCountChanged(currentFolderID, value ? -changedCount : changedCount)
            }
            await notifyMutationUpdated(messageIDs: completed.map(\.id))
        }
    }

    private func bulkSetFlag(_ value: Bool) async {
        // One flag is enough to find a conversation again, but Unflag has to clear them all.
        let ids = Array(value ? navigation.bulkSelection : bulkTargetIDs)
        guard !ids.isEmpty, canStartMutation() else { return }
        let idSet = Set(ids)
        let originals = headers.filter { idSet.contains($0.id) }
        guard originals.contains(where: { $0.isFlagged != value }) else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.updateHeaders(ids: idSet) { $0.isFlagged = value }
        updateCachedHeaders(ids: idSet, allowsInPlacePatch: true) {
            $0.isFlagged = value
        }
        do {
            guard Set(originals.map(\.id)) == idSet else {
                throw MailBackendError.backendSpecific(message: String(
                    localized: "The selection changed. Select the messages again.", bundle: .module
                ))
            }
            try await setFlagged(value, for: ids)
            undoQueue?.registerFlag(.flagged, originals: originals, newValue: value,
                                    sourceID: workflowSourceID, backend: backend, lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)

            await notifyMutationUpdated(messageIDs: ids)
        } catch {
            // The server may have accepted some of the messages. Keep those, with their undo.
            let completedIDs = Set((error as? PartialMutationError)?.completedMessageIDs ?? [])
            let completed = originals.filter { completedIDs.contains($0.id) }
            if !completed.isEmpty {
                undoQueue?.registerFlag(.flagged, originals: completed, newValue: value,
                                        sourceID: workflowSourceID, backend: backend, lease: undoLease)
            }
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
            guard !completed.isEmpty else { return }
            navigation.updateHeaders(ids: completedIDs) { $0.isFlagged = value }
            updateCachedHeaders(ids: completedIDs, allowsInPlacePatch: true) { $0.isFlagged = value }
            await notifyMutationUpdated(messageIDs: completed.map(\.id))
        }
    }

    private func bulkMove(to destination: Folder, undoDescription: String? = nil) async {
        let selectedIDs = bulkTargetIDs
        guard !selectedIDs.isEmpty, canStartMutation() else { return }
        let selectedHeaders = headers.filter { selectedIDs.contains($0.id) }
        guard Set(selectedHeaders.map(\.id)) == selectedIDs else {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: MailBackendError.backendSpecific(
                message: String(localized: "The selection changed. Select the messages again.", bundle: .module)
            ))
            return
        }
        guard !blocksFiling(selectedHeaders) else { return }
        let originals = selectedHeaders.filter { $0.folderID != destination.id }
        let ids = originals.map(\.id)
        let idSet = Set(ids)
        guard !ids.isEmpty else { return }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.removeHeaders(ids: idSet)
        removeCachedHeaders(ids: idSet)
        navigation.endSelection()
        var receipts: [MailMoveUndo?] = []
        var completedIDs: Set<MessageHeader.ID> = []
        defer {
            undoQueue?.registerMoves(receipts, description: undoDescription ?? String(localized: "Moved", bundle: .module),
                                     lease: undoLease)
        }
        do {
            for (folderID, group) in Dictionary(grouping: originals, by: \.folderID).sorted(by: { $0.key < $1.key }) {
                if folderID == destination.id { continue }
                let origin = allFolders.first { $0.id == folderID } ?? Folder(id: folderID, name: folderID, role: .custom)
                try await receipts.append(backend.moveWithUndo(messageIDs: group.map(\.id), from: origin,
                                                               to: destination, sourceID: workflowSourceID))
                completedIDs.formUnion(group.map(\.id))
            }
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)
            // Optimistic unread-count reconciliation — the source
            // folder loses the unread count, the destination gains it
            // (The related feature request). A future folder-list refresh from the
            // backend will correct any drift.
            if !backend.capabilities.contains(.labels) {
                let unread = originals.filter { !$0.isRead && $0.folderID != destination.id }
                for (folderID, group) in Dictionary(grouping: unread, by: \.folderID) {
                    onUnreadCountChanged(folderID, -group.count)
                }
                onUnreadCountChanged(destination.id, unread.count)
            }
            await notifyMutationRemoved(messageIDs: ids)
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            if let partial = error as? PartialMutationError { completedIDs.formUnion(partial.completedMessageIDs) }
            let restored = rollback.restore(navigation: navigation, excludingRemovedIDs: completedIDs)
            headers = restored.headers
            loadedFolderHeaders = restored.loadedFolderHeaders
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            finishMutation(request)
            if !completedIDs.isEmpty { await notifyMutationRemoved(messageIDs: Array(completedIDs)) }
        }
    }

    private func bulkDelete(confirmedPermanent: Bool = false) async {
        let ids = Array(bulkTargetIDs)
        guard !ids.isEmpty, canStartMutation() else { return }
        let idSet = Set(ids)
        let originals = headers.filter { idSet.contains($0.id) }
        if !confirmedPermanent,
           originals.contains(where: { isPermanentDelete(for: $0) }) {
            isBulkPermanentDeletePresented = true
            return
        }
        let request = startMutationRequest()
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        navigation.removeHeaders(ids: idSet)
        removeCachedHeaders(ids: idSet)
        navigation.endSelection()
        var receipts: [MailMoveUndo?] = []
        var completedIDs: Set<MessageHeader.ID> = []
        defer {
            undoQueue?.registerMoves(receipts, description: String(localized: "Deleted", bundle: .module), lease: undoLease)
        }
        do {
            guard Set(originals.map(\.id)) == idSet else {
                throw MailBackendError.backendSpecific(message: String(
                    localized: "The selection changed. Select the messages again.", bundle: .module
                ))
            }
            for (folderID, group) in Dictionary(grouping: originals, by: \.folderID).sorted(by: { $0.key < $1.key }) {
                let origin = allFolders.first { $0.id == folderID } ?? Folder(id: folderID, name: folderID, role: .custom)
                try await receipts.append(MailUndoableDelete.perform(messageIDs: group.map(\.id), from: origin,
                                                                     folders: allFolders, sourceID: workflowSourceID,
                                                                     backend: backend))
                completedIDs.formUnion(group.map(\.id))
            }
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)
            await notifyMutationRemoved(messageIDs: ids)
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            if let partial = error as? PartialMutationError { completedIDs.formUnion(partial.completedMessageIDs) }
            let restored = rollback.restore(navigation: navigation, excludingRemovedIDs: completedIDs)
            headers = restored.headers
            loadedFolderHeaders = restored.loadedFolderHeaders
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            finishMutation(request)
            if !completedIDs.isEmpty { await notifyMutationRemoved(messageIDs: Array(completedIDs)) }
        }
    }

    private func snoozePendingHeaders(until wakeAt: Date) {
        let headers = pendingSnoozeHeaders
        pendingSnoozeHeaders = []
        snooze(headers: headers, until: wakeAt)
    }

    private func snooze(headers targetHeaders: [MessageHeader], until wakeAt: Date) {
        guard !targetHeaders.isEmpty else { return }
        guard let folder else { return }
        let sourceID = workflowSourceID
        let targetIDs = sourceMessageIDs(for: targetHeaders)
        let targetCandidates = targetHeaders.map { LocalMessageWorkflowCandidate(sourceID: sourceID, header: $0) }
        guard targetIDs.allSatisfy({ $0.sourceID == sourceID }),
              LocalMessageWorkflowSnoozeTargetPolicy.areValid(
                  targetCandidates,
                  sourceID: sourceID,
                  knownFolderIDs: Set(allFolders.map(\.id))
              ) else {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(
                for: LocalMessageWorkflowConversationCacheError.incompleteCache
            )
            return
        }

        workflowSnoozeLookupTask?.cancel()
        workflowSnoozeRequestGeneration += 1
        let generation = workflowSnoozeRequestGeneration
        let expectedState = freshWorkflowState()
        let expectedBackendIdentity = ObjectIdentifier(backend)
        let expectedFolderID = folder.id
        let expectedSourceRevision = sourceSectionsRevisionProvider?()
        mutationErrorStatus = nil

        workflowSnoozeLookupTask = Task { @MainActor in
            do {
                let candidates = try await LocalMessageWorkflowConversationCache.candidates(
                    backend: backend,
                    sourceID: sourceID,
                    folders: allFolders,
                    anchors: targetHeaders,
                    isCurrent: {
                        isCurrentWorkflowSnoozeLookup(
                            generation: generation,
                            sourceID: sourceID,
                            backendIdentity: expectedBackendIdentity,
                            folderID: expectedFolderID,
                            sourceRevision: expectedSourceRevision
                        )
                    }
                )
                guard isCurrentWorkflowSnoozeLookup(
                    generation: generation,
                    sourceID: sourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: expectedFolderID,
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
                    sourceID: sourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: expectedFolderID,
                    sourceRevision: expectedSourceRevision
                ) else { return }
                let result = transaction.value
                workflowSnoozeLookupTask = nil
                saveLocalMessageWorkflowState(result.state)
                navigation.bulkSelection.subtract(Set(targetHeaders.map(\.id)))
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
                pushLocalWorkflowUndo(
                    description: WorkflowUndoText.snoozed(targetHeaders.count),
                    previousState: transaction.previousState
                )
                if !result.limitedMessageIDs.isEmpty {
                    mutationErrorStatus = MessageListFooterStatus(
                        message: WorkflowUndoText.snoozedWithoutConversation(targetHeaders.count),
                        actionTitle: String(localized: "Refresh", bundle: .module)
                    )
                }
            } catch {
                guard isCurrentWorkflowSnoozeLookup(
                    generation: generation,
                    sourceID: sourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: expectedFolderID,
                    sourceRevision: expectedSourceRevision
                ) else { return }
                workflowSnoozeLookupTask = nil
                if !(error is CancellationError) {
                    mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
                }
            }
        }
    }

    private func clearSnooze(headers targetHeaders: [MessageHeader]) {
        guard !targetHeaders.isEmpty else { return }
        let candidates = targetHeaders.map { LocalMessageWorkflowCandidate(sourceID: workflowSourceID, header: $0) }
        let currentState = freshWorkflowState()
        let allCandidates = headers.map { LocalMessageWorkflowCandidate(sourceID: workflowSourceID, header: $0) }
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
        navigation.bulkSelection.subtract(Set(targetHeaders.map(\.id)))
        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.unsnoozed(targetHeaders.count),
            previousState: transaction.previousState
        )
    }

    private func markDone(headers targetHeaders: [MessageHeader]) {
        guard !targetHeaders.isEmpty else { return }
        let previousState = localMessageWorkflowState
        let nextState = LocalMessageWorkflowStatePolicy.markingDone(
            sourceMessageIDs(for: targetHeaders),
            in: localMessageWorkflowState
        )
        saveLocalMessageWorkflowState(nextState)
        navigation.bulkSelection.subtract(Set(targetHeaders.map(\.id)))
        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.markedDone(targetHeaders.count),
            previousState: previousState
        )
    }

    private func clearDone(headers targetHeaders: [MessageHeader]) {
        guard !targetHeaders.isEmpty else { return }
        let previousState = localMessageWorkflowState
        let nextState = LocalMessageWorkflowStatePolicy.clearingDone(
            sourceMessageIDs(for: targetHeaders),
            in: localMessageWorkflowState
        )
        saveLocalMessageWorkflowState(nextState)
        navigation.bulkSelection.subtract(Set(targetHeaders.map(\.id)))
        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
        pushLocalWorkflowUndo(
            description: WorkflowUndoText.markedNotDone(targetHeaders.count),
            previousState: previousState
        )
    }

    private func sourceMessageIDs(
        for headers: [MessageHeader]
    ) -> [SourceMessageID] {
        headers.map {
            SourceMessageID(sourceID: workflowSourceID, messageID: $0.id)
        }
    }

    /// Membership view of the workflow state, materialized once per state
    /// change — each row's snooze/done/note check is then O(1).
    private var workflowLookup: LocalMessageWorkflowLookup {
        workflowLookupCache.lookup(for: localMessageWorkflowState)
    }

    private func freshWorkflowState() -> LocalMessageWorkflowState {
        currentWorkflowStateProvider?() ?? localMessageWorkflowState
    }

    private var workflowConversationProjection: LocalMessageWorkflowConversationProjection {
        workflowConversationProjectionCache.projection(
            for: headers,
            sourceID: workflowSourceID,
            state: localMessageWorkflowState
        )
    }

    private func invalidatePendingSnoozeLookup() {
        workflowSnoozeRequestGeneration += 1
        workflowSnoozeLookupTask?.cancel()
        workflowSnoozeLookupTask = nil
    }

    private func isCurrentWorkflowSnoozeLookup(
        generation: Int,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderID: Folder.ID,
        sourceRevision: Int?
    ) -> Bool {
        guard !Task.isCancelled,
              workflowSnoozeRequestGeneration == generation,
              workflowSourceID == sourceID,
              folder?.id == folderID else { return false }
        if let sourceSectionsRevisionProvider,
           sourceSectionsRevisionProvider() != sourceRevision { return false }
        if let isSourceAvailable, !isSourceAvailable(sourceID) { return false }
        return LocalMessageWorkflowSnoozeOwnership.isCurrentBackend(
            backendIdentity: backendIdentity,
            sourceID: sourceID,
            in: currentBackendsProvider?() ?? [backend]
        )
    }

    private func isSnoozed(_ header: MessageHeader) -> Bool {
        workflowConversationProjection.isSnoozed(
            SourceMessageID(sourceID: workflowSourceID, messageID: header.id),
            header: header,
            at: Date()
        )
    }

    private func isDone(_ header: MessageHeader) -> Bool {
        workflowLookup.isDone(
            SourceMessageID(sourceID: workflowSourceID, messageID: header.id)
        )
    }

    private func isKeptOffline(_ header: MessageHeader) -> Bool {
        MessageOfflineRetentionOverrideStore().isKeptOffline(
            SourceMessageID(sourceID: workflowSourceID, messageID: header.id)
        )
    }

    private func hasNote(_ header: MessageHeader) -> Bool {
        workflowLookup.note(
            for: SourceMessageID(sourceID: workflowSourceID, messageID: header.id)
        ) != nil
    }

    /// Toggles the per-message "keep offline" pin (#268). On pin we make a
    /// best-effort body fetch (errors swallowed — e.g. offline) so a cached copy
    /// is more likely to exist; the pin then exempts the body from the retention
    /// sweep. Un-pinning only clears the pin; it does not evict the cached body.
    private func toggleKeepOffline(_ header: MessageHeader) {
        let store = MessageOfflineRetentionOverrideStore()
        let id = SourceMessageID(sourceID: workflowSourceID, messageID: header.id)
        let nowKept = !store.isKeptOffline(id)
        store.setKeptOffline(nowKept, for: id)
        if nowKept {
            Task { _ = try? await backend.body(for: header.id, sourceID: workflowSourceID) }
        }
    }

    private func saveLocalMessageWorkflowState(_ state: LocalMessageWorkflowState) {
        localMessageWorkflowState = state
    }

    private func pushLocalWorkflowUndo(
        description: String,
        previousState: LocalMessageWorkflowState
    ) {
        undoQueue?.push(UndoableMutation(description: description) {
            await MainActor.run {
                localMessageWorkflowState = previousState
                reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
            }
        })
    }

    private func canStartMutation() -> Bool {
        MessageListMutationStartPolicy.canStartMutation(
            activeRequest: activeMutationRequest,
            isBlocked: isWorkBlocked || undoQueue?.isUndoing == true
        )
    }

    private func startMutationRequest() -> MessageListMutationRequest {
        nextMutationRequestID += 1
        let request = MessageListMutationRequest(
            id: nextMutationRequestID,
            sourceID: sourceID,
            folderID: folder?.id,
            reloadRequestID: navigation.reloadRequestID,
            searchText: navigation.searchText
        )
        activeMutationRequest = request
        return request
    }

    private func canApplyMutationResponse(_ request: MessageListMutationRequest) -> Bool {
        MessageListMutationResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeMutationRequest,
            currentSourceID: navigation.selectedSourceID,
            currentFolderID: navigation.selectedFolderID,
            currentReloadRequestID: navigation.reloadRequestID,
            currentSearchText: navigation.searchText
        )
    }

    private func finishMutation(_ request: MessageListMutationRequest) {
        guard activeMutationRequest == request else { return }
        activeMutationRequest = nil
    }

    private func handleMutationFailure(_ error: any Error, rollback: MessageListMutationRollback) {
        let restored = rollback.restore(navigation: navigation)
        headers = restored.headers
        loadedFolderHeaders = restored.loadedFolderHeaders
        mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
    }

    private func makeMutationRollback() -> MessageListMutationRollback {
        MessageListMutationRollback(
            visibleHeaders: headers,
            loadedFolderHeaders: loadedFolderHeaders,
            navigation: navigation
        )
    }

    private func updateCachedHeaders(
        ids: Set<MessageHeader.ID>,
        allowsInPlacePatch: Bool = false,
        mutate: (inout MessageHeader) -> Void
    ) {
        // Search keeps its own results, but ordinary browsing shares one folder buffer.
        let sharesFolder = headers.sharesRetainedBuffer(with: loadedFolderHeaders)
        let updatedHeaders = MessageListHeaderMutation.updating(headers, ids: ids, mutate: mutate)
        if !headers.sharesRetainedBuffer(with: updatedHeaders) {
            if allowsInPlacePatch {
                presentationSnapshotCache.patchMetadataInPlace(
                    ids: ids,
                    previousHeaders: headers,
                    newHeaders: updatedHeaders
                )
            }
            headers = updatedHeaders
        }
        let updatedFolder = sharesFolder ? updatedHeaders : MessageListHeaderMutation.updating(
            loadedFolderHeaders, ids: ids, mutate: mutate
        )
        if !loadedFolderHeaders.sharesRetainedBuffer(with: updatedFolder) {
            loadedFolderHeaders = updatedFolder
        }
    }

    private func removeCachedHeaders(ids: Set<MessageHeader.ID>) {
        headers = MessageListHeaderMutation.removing(headers, ids: ids)
        loadedFolderHeaders = MessageListHeaderMutation.removing(loadedFolderHeaders, ids: ids)
    }

    private func reconcileNavigationHeaders(selectFirstIfNeeded: Bool = false) {
        navigation.replaceCurrentFolderHeaders(
            navigationHeaders(for: headers),
            selectFirstIfNeeded: selectFirstIfNeeded
        )
    }

    private func refreshAtNextSnoozeWake() async {
        let now = Date()
        guard let wakeAt = MessageListSnoozeWakePolicy.nearestWakeDate(
            in: localMessageWorkflowState.snoozes,
            sourceIDs: [workflowSourceID],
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
        reconcileNavigationHeaders(selectFirstIfNeeded: selectsFirstMessageWhenNeeded)
        snoozeWakeScheduleRevision += 1
    }

    private func loadExpiredInboxWakeCandidates(
        folder: Folder,
        sourceID: MailSourceID,
        loadedHeaders: [MessageHeader],
        snoozes: [LocalMessageSnooze],
        now: Date,
        isCurrent: @MainActor () -> Bool
    ) async throws -> [MessageHeader] {
        let folders = allFolders.contains(where: { $0.id == folder.id }) ? allFolders : allFolders + [folder]
        return try await LocalMessageWorkflowConversationCache.loadExpiredInboxWakeCandidates(
            backend: backend,
            sourceID: sourceID,
            inboxFolder: folder,
            folders: folders,
            loadedHeaders: loadedHeaders,
            snoozes: snoozes,
            now: now,
            isEligible: snoozeWakePromotionEligible
                && backend.extendedCapabilities.contains(.cachedMessageHeaders),
            isCurrent: isCurrent
        )
    }

    private func appendExpiredInboxWakeCandidates() async {
        guard let folder else { return }
        let sourceID = workflowSourceID
        let folderID = folder.id
        let reloadRequestID = navigation.reloadRequestID
        let scheduleRevision = snoozeWakeScheduleRevision
        let activeRequest = activeFolderLoadRequest
        let backendIdentity = ObjectIdentifier(backend)
        let state = localMessageWorkflowState
        let now = Date()
        let isCurrent: @MainActor () -> Bool = {
            guard !Task.isCancelled,
                  self.folder?.id == folderID,
                  workflowSourceID == sourceID,
                  navigation.reloadRequestID == reloadRequestID,
                  snoozeWakeScheduleRevision == scheduleRevision,
                  activeFolderLoadRequest == activeRequest,
                  activeSearchRequest == nil,
                  ObjectIdentifier(backend) == backendIdentity,
                  snoozeWakePromotionEligible,
                  isSourceAvailable?(sourceID) ?? true else {
                return false
            }
            let currentBackends = currentBackendsProvider?() ?? [backend]
            return currentBackends.contains {
                $0.account.id == sourceID.accountID && ObjectIdentifier($0) == backendIdentity
            }
        }
        do {
            let wakeCandidates = try await loadExpiredInboxWakeCandidates(
                folder: folder,
                sourceID: sourceID,
                loadedHeaders: loadedFolderHeaders,
                snoozes: state.snoozes,
                now: now,
                isCurrent: isCurrent
            )
            guard isCurrent() else { return }
            let loadedIDs = Set(loadedFolderHeaders.map(\.id))
            let additions = wakeCandidates.filter { !loadedIDs.contains($0.id) }
            guard !additions.isEmpty else { return }
            loadedFolderHeaders.append(contentsOf: additions)
            let headerIDs = Set(headers.map(\.id))
            headers.append(contentsOf: additions.filter { !headerIDs.contains($0.id) })
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent() else { return }
            loadMoreErrorStatus = MessageListPresentation.partialLoadErrorStatus(for: error)
        }
    }

    private func navigationHeaders(for headers: [MessageHeader]) -> [MessageHeader] {
        if headers.sharesRetainedBuffer(with: self.headers) {
            // Re-enter the getter at selection time: a retained source buffer
            // does not imply unchanged snooze, calendar-day, or workflow inputs.
            return presentationSnapshot.navigationHeaders
        }
        let workflowHeaders = workflowVisibleHeaders(from: headers)
        return projectedNavigationHeaders(
            from: headers,
            workflowHeaders: workflowHeaders,
            dateOverrides: snoozeWakeDateOverrides(for: headers, now: Date())
        )
    }

    private func notifyMutationUpdated(messageIDs: [MessageHeader.ID]) async {
        if let event = MessageListMutationRefreshPolicy.updated(messageIDs: messageIDs, in: folder) {
            await onMutation(event)
        }
    }

    private func notifyMutationRemoved(messageIDs: [MessageHeader.ID]) async {
        if let event = MessageListMutationRefreshPolicy.removed(messageIDs: messageIDs, from: folder) {
            await onMutation(event)
        }
    }

    private func messages(
        in folder: Folder,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        if let sourceID {
            return try await backend.messages(in: folder, sourceID: sourceID, pageToken: pageToken)
        }
        return try await backend.messages(in: folder, pageToken: pageToken)
    }

    /// Creates a top-level label, then applies it to `header` through the same
    /// optimistic path as toggling an existing label. Creation errors surface in
    /// the mutation-error banner.
    private func createAndApplyLabel(named rawName: String, to header: MessageHeader) async {
        guard canStartMutation(),
              let catalog = backend.extensionService(ProviderLabelCatalogManaging.self),
              let service = backend.extensionService(MessageLabelManaging.self)
        else { return }
        // One request covers creating and applying, so no other mutation can
        // start while the label is created and make the apply step bail out.
        let request = startMutationRequest()
        mutationErrorStatus = nil
        let name: String?
        do {
            name = try await MessageLabelCreation.createTopLevelLabel(
                named: rawName,
                sourceID: workflowSourceID,
                catalog: catalog
            )
        } catch {
            mutationErrorStatus = MessageListPresentation.mutationErrorStatus(for: error)
            finishMutation(request)
            return
        }
        guard let name else {
            finishMutation(request)
            return
        }
        // The label exists now, so apply it even if the list reloaded meanwhile;
        // `applyLabel` ignores the response if the request went stale.
        await applyLabel(name, isEnabled: true, for: header, service: service, request: request)
    }

    /// Adds or removes one provider label on a message, optimistically
    /// updating the row and rolling back on failure like flag toggles.
    private func setLabel(
        _ label: String,
        isEnabled: Bool,
        for header: MessageHeader,
        service: any MessageLabelManaging
    ) async {
        guard canStartMutation() else { return }
        await applyLabel(label, isEnabled: isEnabled, for: header, service: service, request: startMutationRequest())
    }

    /// Applies a label change under a mutation request the caller already started.
    private func applyLabel(
        _ label: String,
        isEnabled: Bool,
        for header: MessageHeader,
        service: any MessageLabelManaging,
        request: MessageListMutationRequest
    ) async {
        let undoLease = undoQueue?.beginMutation(navigation: navigation)
        defer { if let undoLease { undoQueue?.endMutation(undoLease) } }
        let rollback = makeMutationRollback()
        mutationErrorStatus = nil
        let mutate: (inout MessageHeader) -> Void = { header in
            if isEnabled {
                if !header.labels.contains(label) { header.labels.append(label) }
            } else {
                header.labels.removeAll { $0 == label }
            }
        }
        navigation.updateHeader(id: header.id, mutate)
        updateCachedHeaders(ids: [header.id], mutate: mutate)
        do {
            try await service.setLabels([label], isEnabled: isEnabled, for: [header.id], sourceID: sourceID)
            undoQueue?.discardPendingUndo(lease: undoLease)
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            finishMutation(request)
            await notifyMutationUpdated(messageIDs: [header.id])
        } catch {
            guard canApplyMutationResponse(request) else {
                finishMutation(request)
                return
            }
            handleMutationFailure(error, rollback: rollback)
            finishMutation(request)
        }
    }

    private func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        if let sourceID {
            try await backend.setRead(isRead, for: messageIDs, sourceID: sourceID)
        } else {
            try await backend.setRead(isRead, for: messageIDs)
        }
    }

    private func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        if let sourceID {
            try await backend.setFlagged(isFlagged, for: messageIDs, sourceID: sourceID)
        } else {
            try await backend.setFlagged(isFlagged, for: messageIDs)
        }
    }
}

/// The window redraws for anything that changes in it, from a sync status to one more message read. The list then
/// went through all its rows as well, which took longer than drawing the change. It now follows only its own values.
extension MessageListView: Equatable {
    public nonisolated static func == (lhs: MessageListView, rhs: MessageListView) -> Bool {
        isSameOnMainThread { inputs.allSatisfy { $0.isSame(lhs, rhs) } }
    }

    /// Every value the window gives the list. A test checks that none is missing.
    static let inputs: [MailListInput<MessageListView>] = [
        .init("_navigation") { $0.navigation === $1.navigation },
        .value("givenWorkflowState") { $0.givenWorkflowState },
        .init("backend") { $0.backend === $1.backend },
        .value("sourceID") { $0.sourceID },
        .value("canFileLocally") { $0.canFileLocally },
        .value("accountOwnedMailboxEmails") { $0.accountOwnedMailboxEmails },
        .init("folder") { lhs, rhs in
            guard let old = lhs.folder, let new = rhs.folder else { return lhs.folder == rhs.folder }
            // Without the shared count the list shows the folder's own.
            return rhs.unreadCount == nil ? old == new : old.isSame(exceptUnreadCount: new)
        },
        .value("folderDisplayName") { $0.folderDisplayName },
        .value("paneTitle") { $0.paneTitle },
        .value("paneContext") { $0.paneContext },
        .init("unreadCount") { $0.unreadCount === $1.unreadCount },
        .init("allFolders") { $0.allFolders.isSame(exceptUnreadCounts: $1.allFolders) },
        .value("searchSyntaxDescription") { $0.searchSyntaxDescription },
        .value("isMutationWorkBlocked") { $0.isMutationWorkBlocked },
        .value("isWorkBlocked") { $0.isWorkBlocked },
        .value("composeActions") { $0.composeActions.isBlocked },
        .value("aiBackend") { $0.aiBackend?.identifier },
        .value("aiBackendRevision") { $0.aiBackendRevision },
        .init("triageStore") { $0.triageStore === $1.triageStore },
        .action("_localMessageWorkflowState") { _ in true },
        .action("currentBackendsProvider") { $0.currentBackendsProvider != nil },
        .action("currentWorkflowStateProvider") { $0.currentWorkflowStateProvider != nil },
        .action("sourceSectionsRevisionProvider") { $0.sourceSectionsRevisionProvider != nil },
        .action("isSourceAvailable") { $0.isSourceAvailable != nil },
        .action("onSelectMessage") { $0.onSelectMessage != nil },
        .action("onMutation") { _ in true },
        .action("onUnreadCountChanged") { _ in true },
        .action("onOpenInNewWindow") { $0.onOpenInNewWindow != nil },
        .action("onRefresh") { $0.onRefresh != nil },
    ]
}

struct NaturalLanguageSearchChipStrip: View {
    @Environment(\.brevTheme) private var theme

    let chips: [NaturalLanguageSearchChip]
    let onRemove: (NaturalLanguageSearchChip) -> Void

    var body: some View {
        ForEach(chips) { chip in
            Button {
                onRemove(chip)
            } label: {
                HStack(spacing: BrevSpacing.xxs) {
                    Image(systemName: chip.kind.symbolName)
                        .font(.system(size: 11))
                    Text(chip.label)
                        .brevFont(.caption)
                        .lineLimit(1)
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                }
                #if os(macOS)
                // Tinted like every other filter that is on.
                .brevChip(selected: true)
                #else
                .foregroundStyle(theme.textOnNeutralFill.color)
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.xxs)
                .background(theme.neutralFill(), in: Capsule())
                #endif
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Remove filter: \(chip.label)", bundle: .module))
            .help(String(localized: "Remove filter: \(chip.label)", bundle: .module))
        }
    }
}

private extension NaturalLanguageSearchChip.Kind {
    var symbolName: String {
        switch self {
        case .keyword:
            return "magnifyingglass"
        case .folder:
            return "folder"
        case .sender:
            return "person"
        case .subject:
            return "text.alignleft"
        case .date:
            return "calendar"
        case .unread:
            return "envelope.badge"
        case .attachment, .cachedPDF:
            return "paperclip"
        case .flagged:
            return "flag"
        }
    }
}

struct InboxCategoryBar: View {
    @Binding var activeCategory: InboxCategory

    var body: some View {
        tabs.inboxTabBar()
    }

    /// Every category in a row.
    @ViewBuilder
    private var tabs: some View {
        #if os(macOS)
        // A mouse has no way to find a tab that is scrolled out of view, so a
        // narrow column drops the names instead: first of the other tabs, then all.
        ViewThatFits(in: .horizontal) {
            tabRow { _ in true }
            tabRow { $0 == activeCategory }
            tabRow { _ in false }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            tabRow { _ in true }
        }
        #endif
    }

    private func tabRow(showsTitle: @escaping (InboxCategory) -> Bool) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            ForEach(InboxCategory.selectableCases) { category in
                categoryButton(category, showsTitle: showsTitle(category))
            }
        }
        .padding(.horizontal, BrevSpacing.md)
    }

    private func categoryButton(_ category: InboxCategory, showsTitle: Bool) -> some View {
        let isSelected = activeCategory == category
        return Button {
            activeCategory = category
        } label: {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: category.symbolName)
                    .imageScale(.small)
                if showsTitle {
                    Text(category.title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
            }
            .brevFont(InboxCategoryBarPresentation.font)
            #if os(macOS)
                // The symbols differ in height, and a chip can show only its symbol.
                .frame(minHeight: 15)
            #endif
                // A soft pill marks the active tab on both platforms (#306), in
                // place of the macOS underline.
                .brevChip(selected: isSelected)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(String(localized: "Show \(category.title.lowercased()) mail", bundle: .module))
    }
}

/// Single menu covering both sort order and quick filters, rather than a
/// horizontally scrolling chip strip beside a separate sort control. macOS
/// has no idiom for chrome that scrolls controls out of reach, and the eight
/// quick filters do not fit a segmented control, so this follows the filter
/// menu pattern: every criterion is reachable in one press, with checkmarks
/// showing what is active. Folding sort in keeps it to one control.
/// The glyph for the sort-and-filter menu.
enum MailboxFilterSymbol {
    /// Deliberately the variant without an enclosing circle, in both the
    /// inactive and active state.
    ///
    /// macOS 26 draws every toolbar item inside its own circular bordered
    /// container, so `line.3.horizontal.decrease.circle` put a circle inside a
    /// circle. Mail uses the bare glyph for the same control. The active state
    /// rides on the accent tint rather than on a `.fill` variant, which the bare
    /// symbol does not have.
    static let name = "line.3.horizontal.decrease"
}

struct MailboxFilterMenu: View {
    @Environment(\.brevTheme) private var theme
    // Same key the list views read, so the toolbar's Sort By section and the
    // list agree without allocating closure-backed bindings on every root pass.
    @BrevPreference(MailboxViewPreferenceKey.sortOrder)
    private var sortOrderRaw = MailboxSortOrder.newestFirst.rawValue
    let navigation: MailNavigationState
    var lockedFilters: Set<MailboxQuickFilter> = []
    var homeNavigation: MailNavigationState?
    /// iPhone and iPad start selecting from here. The Mac selects with the pointer and keyboard.
    var offersSelection = false
    private static let visibleFilters = MailboxQuickFilterPresentation.primaryFilters

    private var sortOrder: MailboxSortOrder {
        MailboxSortOrder(rawValue: sortOrderRaw) ?? .newestFirst
    }

    var body: some View {
        filterMenu
    }

    private var filterMenu: some View {
        Menu {
            if offersSelection {
                Button {
                    navigation.beginSelection()
                } label: {
                    Label(String(localized: "Select Messages", bundle: .module), systemImage: "checkmark.circle")
                }
            }
            if let homeNavigation {
                Button {
                    homeNavigation.selectHome()
                } label: {
                    Label(String(localized: "Home", bundle: .module), systemImage: "house")
                }
            }
            Section(String(localized: "Sort by", bundle: .module)) {
                ForEach(MailboxSortOrder.allCases) { order in
                    Button {
                        sortOrderRaw = order.rawValue
                    } label: {
                        if sortOrder == order {
                            Label(order.title, systemImage: "checkmark")
                        } else {
                            Label(order.title, systemImage: order.symbolName)
                        }
                    }
                }
            }
            Section(String(localized: "Filter by", bundle: .module)) {
                ForEach(Self.visibleFilters) { filter in
                    filterToggle(filter)
                }
            }
            Section(String(localized: "Date", bundle: .module)) {
                ForEach(MailboxQuickFilterPresentation.dateFilters) { filter in
                    filterToggle(filter)
                }
            }
            if showsClearFilters {
                Divider()
                Button(String(localized: "Clear Filters", bundle: .module), role: .destructive, action: clearFilters)
            }
        } label: {
            menuLabel
        }
        // Toolbar menus render their label as a template symbol, which drops
        // `foregroundStyle`; the tint channel is the one that survives on macOS.
        // An iPhone or iPad has room for a filled circle as well.
        #if os(macOS)
        .tint(activeFilterCount > 0 ? theme.accent.color : nil)
        #else
        .tint(activeFilterCount > 0 ? theme.accent.color : theme.textPrimary.color)
        .symbolVariant(activeFilterCount > 0 ? .circle.fill : .none)
        #endif
        .accessibilityLabel(filterMenuAccessibilityLabel)
        .help(filterMenuAccessibilityLabel)
    }

    @ViewBuilder
    private var menuLabel: some View {
        // Bare glyph, no title: the toolbar already sizes and backs its
        // items, and the accent tint carries the active state that the old
        // in-pane capsule's fill used to carry. `Label` + `.iconOnly` rather
        // than a bare `Image` so the control keeps an accessibility element
        // in the iPhone navigation bar (the related feature request).
        Label(filterMenuAccessibilityLabel, systemImage: MailboxFilterSymbol.name)
            .labelStyle(.iconOnly)
            .foregroundStyle(
                activeFilterCount > 0 ? theme.accent.color : theme.textPrimary.color
            )
    }

    private func filterToggle(_ filter: MailboxQuickFilter) -> some View {
        let activeFilter = navigation.mailboxFilter
        return Toggle(isOn: Binding(
            get: { activeFilter.activeFilters.contains(filter) },
            set: { _ in
                updateActiveFilter { $0.toggle(filter) }
            }
        )) {
            Label(filter.title, systemImage: filter.symbolName)
        }
        .disabled(lockedFilters.contains(filter))
    }

    private var activeFilterCount: Int {
        MailboxFilterMenuPresentation.activeCount(
            navigation.mailboxFilter.activeFilters, lockedBySmartView: lockedFilters
        )
    }

    private var filterMenuAccessibilityLabel: String {
        MailboxFilterMenuPresentation.accessibilityLabel(
            activeCount: activeFilterCount,
            sortOrder: sortOrder
        )
    }

    private func clearFilters() {
        updateActiveFilter { query in
            let lockedActiveFilters = query.activeFilters.intersection(lockedFilters)
            query.clear()
            query.activeFilters.formUnion(lockedActiveFilters)
        }
    }

    private func updateActiveFilter(_ mutate: (inout MailboxFilterQuery) -> Void) {
        var resolved = navigation.mailboxFilter
        mutate(&resolved)
        // The VIP quick filter only matches when the query carries the local
        // VIP sender set; outside the VIP smart view the query is built here,
        // so resolve it on write.
        resolved.vipEmails = Set(VIPSenderSettings.load().senders.map { $0.email.lowercased() })
        navigation.mailboxFilter = resolved
    }

    private var showsClearFilters: Bool {
        let activeFilter = navigation.mailboxFilter
        let hasUnlockedFilters = !activeFilter.activeFilters.subtracting(lockedFilters).isEmpty
        let hasScopedConstraints = activeFilter.senderEmail != nil || activeFilter.sourceIDs?.isEmpty == false
        return activeFilter.isActive && (hasUnlockedFilters || hasScopedConstraints)
    }
}

/// Unobserved reference box holding the macOS thread chevron frame so updating
/// it from `MessageListThreadTogglePreference` never triggers a second
/// `MessageListRow.body` layout pass on hover or resize.
@MainActor
private final class ThreadToggleFrameBox {
    var frame: CGRect = .zero
}

/// Memoizes `PeopleUpdatesCounts.compute` per retained headers buffer and
/// override/signal revision so scrolling or unrelated body evaluations never
/// re-classify the entire folder.
@MainActor
private final class PeopleUpdatesCountsCache {
    private var storedHeaders: [MessageHeader]?
    private var overrideRevision: Int?
    private var signalsRevision: Int?
    private var overrideStore: InboxSenderCategoryOverrideStore?
    private var value: PeopleUpdatesCounts?

    func counts(
        headers: [MessageHeader],
        overrideRevision: Int,
        signalsRevision: Int,
        overrideStore: InboxSenderCategoryOverrideStore,
        build: () -> PeopleUpdatesCounts
    ) -> PeopleUpdatesCounts {
        if let storedHeaders,
           headers.sharesRetainedBuffer(with: storedHeaders),
           self.overrideRevision == overrideRevision,
           self.signalsRevision == signalsRevision,
           self.overrideStore == overrideStore,
           let value {
            return value
        }
        let computed = build()
        storedHeaders = headers
        self.overrideRevision = overrideRevision
        self.signalsRevision = signalsRevision
        self.overrideStore = overrideStore
        value = computed
        return computed
    }
}

/// Memoizes `UpdatesSenderBundler.bundle` per retained filtered headers buffer,
/// source ID, and effective-date overrides.
@MainActor
private final class UpdatesSenderBundlesCache {
    private var storedHeaders: [MessageHeader]?
    private var sourceID: MailSourceID?
    private var dateOverrides: [MessageHeader.ID: Date]?
    private var value: [UpdatesSenderBundle]?

    func bundles(
        headers: [MessageHeader],
        sourceID: MailSourceID?,
        effectiveDateOverrides: [MessageHeader.ID: Date]
    ) -> [UpdatesSenderBundle] {
        if let storedHeaders,
           headers.sharesRetainedBuffer(with: storedHeaders),
           self.sourceID == sourceID,
           dateOverrides == effectiveDateOverrides,
           let value {
            return value
        }
        let computed = UpdatesSenderBundler.bundle(
            headers,
            sourceID: sourceID,
            effectiveDateOverrides: effectiveDateOverrides
        )
        storedHeaders = headers
        self.sourceID = sourceID
        dateOverrides = effectiveDateOverrides
        value = computed
        return computed
    }
}

/// Reports the thread chevron's frame in the enclosing row's coordinate
/// space so the row-level tap gesture can route taps to it.
struct MessageListThreadTogglePreference: PreferenceKey {
    static var defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

/// Shared type weight for sender identity throughout the message list.
enum MessageListSenderPresentation {
    static func fontWeight(isRead: Bool) -> Font.Weight {
        isRead ? .regular : .semibold
    }

    static let preferredMinimumWidth: CGFloat = 144

    /// Floor for the sender column so the name stays identifiable at the 280-point
    /// minimum list width. Without it the widest ADR-0023 absolute arrival label
    /// starves the sender down to an ellipsis. If the complete metadata row still
    /// cannot fit, the timestamp moves to its own line instead of compressing the
    /// avatar and unread indicator outside the row.
    static let minimumWidth: CGFloat = 96
}

struct MessageListRowContentPresentation: Equatable, Sendable {
    let showsSourceContext: Bool
    let showsLabelChips: Bool
    let previewLineCount: Int
    let showsStatusIcons: Bool
}

enum MessageListRowContentPolicy {
    /// Whether the account dot on the avatar stands in for the account-name
    /// line (#405). On macOS the dot carries the account in the same colour
    /// as its sidebar card, so the row keeps three lines; the name moves to
    /// the avatar's accessibility label. Without an avatar or a dot, and on
    /// iOS, the line stays.
    static func accountDotReplacesSourceLine(hasAccountDot: Bool, showsAvatar: Bool, isCompactWidth: Bool) -> Bool {
        #if os(macOS)
        // Compact rows already hide the line and speak the account in their
        // status value, so the avatar must not announce it a second time.
        hasAccountDot && showsAvatar && !isCompactWidth
        #else
        false
        #endif
    }

    static func presentation(
        isCompactWidth: Bool,
        requestedPreviewLineCount: Int
    ) -> MessageListRowContentPresentation {
        MessageListRowContentPresentation(
            showsSourceContext: !isCompactWidth,
            showsLabelChips: !isCompactWidth,
            previewLineCount: requestedPreviewLineCount,
            // Compact rows keep these states in their VoiceOver value and in the
            // message detail. The visual icons yield so sender and subject remain
            // recognizable at phone width.
            showsStatusIcons: !isCompactWidth
        )
    }
}

private extension View {
    @ViewBuilder
    func accessibilityRowStatusValue(
        _ enabled: Bool,
        value: @autoclosure () -> String
    ) -> some View {
        // Autoclosure keeps the localized status string from being built on
        // every full-width, single-message row render.
        if enabled {
            let resolved = value()
            if !resolved.isEmpty {
                accessibilityValue(Text(verbatim: resolved))
            } else {
                self
            }
        } else {
            self
        }
    }

    /// Adds a VoiceOver expand/collapse action to rows that group a thread.
    @ViewBuilder
    func accessibilityThreadToggleAction(
        isThreadExpanded: Bool,
        isThread: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isThread {
            accessibilityAction(
                named: Text(isThreadExpanded ? "Collapse Conversation" : "Expand Conversation", bundle: .module),
                action
            )
        } else {
            self
        }
    }
}

extension View {
    /// Hosts a list's own bottom controls on iPhone and iPad. They take real layout
    /// space, so the last row always scrolls clear of them.
    @ViewBuilder
    func brevBottomControls(@ViewBuilder _ controls: () -> some View) -> some View {
        #if os(iOS)
        // Stacking the system blur with our own fade obscures an entire
        // message in the short pane above a horizontal hinge.
        Group {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                scrollEdgeEffectHidden(true, for: .bottom)
            } else {
                self
            }
            #else
            self
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0, content: controls)
        #else
        self
        #endif
    }
}

struct MessageListRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    // Arrival labels are formatted from the environment rather than the process
    // locale so locale/time-zone overrides reach the row and snapshots stay
    // deterministic across machines.
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    let header: MessageHeader
    let threadCount: Int
    let isSelected: Bool
    /// macOS: whether the list column currently holds keyboard focus —
    /// drives the focused-pane selection tint. iOS and panes without
    /// keyboard focus machinery stay `true`.
    let isFocusedPane: Bool
    let isChecked: Bool
    let isInSelectionMode: Bool
    let isPinned: Bool
    let isThreadExpanded: Bool
    let showAvatar: Bool
    let previewLineCount: Int
    let isCompactWidth: Bool
    let fontFamily: MailboxFontFamily
    let textSize: MailboxTextSize
    let density: MailboxListDensity
    let showsAbsoluteArrivalTime: Bool
    let sourceContext: String?
    /// Colour of the account dot on the avatar (#306 slice 5); nil draws none.
    let accountDotColor: Color?
    /// Attachment name when this row's search hit came from attachment
    /// content only (ADR-0078 §5); nil renders no badge.
    let matchedAttachmentName: String?
    /// Ephemeral sign-in code for opted-in accounts (#239, ADR-0088 §7); nil
    /// renders nothing and leaves default row geometry unchanged.
    let signInCode: String?
    /// Cached zero-network on-device triage insight (opt-in proactive AI); nil
    /// renders the standard raw snippet with zero layout change.
    let triageInsight: ThreadTriageInsight?
    let isBlockedSender: Bool
    let hasFollowUp: Bool
    let followUpDue: Bool
    /// Optional fixed clock for deterministic date-label snapshots.
    let referenceDate: Date?
    /// When the row was made, as far as its time label can tell.
    let clock = Self.clock()
    let onActivate: () -> Void
    let onToggleCheck: () -> Void
    let onToggleThread: () -> Void
    /// macOS: runs for a Command-click or Shift-click on the row body instead
    /// of `onActivate`. Nil (the default) leaves modified clicks as plain ones.
    private(set) var onModifiedClick: ((MessageListClickModifier) -> Void)?

    /// Returns the row with a handler for Command-click and Shift-click.
    func withModifiedClick(_ handler: @escaping (MessageListClickModifier) -> Void) -> MessageListRow {
        var row = self
        row.onModifiedClick = handler
        return row
    }

    /// macOS hover quick-triage actions; nil (the default) shows none.
    private(set) var quickActions: MessageRowQuickActions?

    /// Returns the row with hover quick-triage actions and matching
    /// accessibility actions.
    func withQuickActions(_ quickActions: MessageRowQuickActions?) -> MessageListRow {
        var row = self
        row.quickActions = quickActions
        return row
    }

    /// The row's place in its list's viewport; nil outside a list.
    private(set) var viewportMarker: MessageListViewportMarker?

    /// Returns the row marked for its list's viewport.
    func withViewportMarker(_ marker: MessageListViewportMarker) -> MessageListRow {
        var row = self
        row.viewportMarker = marker
        return row
    }

    /// Coordinate space the row's tap gesture and the thread chevron share.
    fileprivate static let rowCoordinateSpace = "brev.messageListRow"

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var phoneTextScale: CGFloat = 1
    @ScaledMetric(relativeTo: .caption) private var phoneMetadataScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var unreadDotSize: CGFloat = 8
    #else
    private var unreadDotSize: CGFloat {
        max(7, textSize.listTitlePointSize * 0.6)
    }
    #endif

    private var rowAvatarSize: CGFloat {
        #if os(iOS)
        MessageListRowPresentationPolicy.avatarSize(density: density, platform: .iPhone)
        #else
        density.avatarSize
        #endif
    }

    #if os(iOS)
    private var phoneMetrics: PhoneMailRowMetrics {
        PhoneMailRowMetrics(density: density, size: textSize, accessible: usesAccessibilityLayout)
    }
    #endif

    private var senderPointSize: CGFloat {
        #if os(iOS)
        phoneMetrics.sender * phoneTextScale
        #else
        MailListTypography(density: density).sender(textSize)
        #endif
    }

    private var subjectPointSize: CGFloat {
        #if os(macOS)
        MailListTypography(density: density).subject(textSize)
        #else
        detailPointSize
        #endif
    }

    private var detailPointSize: CGFloat {
        #if os(iOS)
        phoneMetrics.detail * phoneTextScale
        #else
        MailListTypography(density: density).preview(textSize)
        #endif
    }

    private var usesAccessibilityLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var metadataPointSize: CGFloat {
        #if os(iOS)
        max(12, textSize.captionPointSize) * phoneMetadataScale
        #else
        MailListTypography(density: density).timestamp(textSize)
        #endif
    }

    @State private var hoverState = MessageListRowHoverState()
    @State private var threadToggleFrameBox = ThreadToggleFrameBox()
    /// Status glyphs (answered/forwarded) derived once per render pass;
    /// both the visible icons and the accessibility value read this instead
    /// of rebuilding the array at each call site.
    private var statusIndicators: [MessageListRowIndicator] {
        MessageListRowIndicator.indicators(for: header)
    }

    init(
        header: MessageHeader,
        threadCount: Int,
        isSelected: Bool,
        isFocusedPane: Bool = true,
        isChecked: Bool,
        isInSelectionMode: Bool,
        isPinned: Bool,
        isThreadExpanded: Bool,
        showAvatar: Bool,
        previewLineCount: Int,
        isCompactWidth: Bool = false,
        fontFamily: MailboxFontFamily,
        textSize: MailboxTextSize,
        density: MailboxListDensity,
        showsAbsoluteArrivalTime: Bool,
        sourceContext: String?,
        accountDotColor: Color? = nil,
        matchedAttachmentName: String? = nil,
        signInCode: String? = nil,
        triageInsight: ThreadTriageInsight? = nil,
        isBlockedSender: Bool,
        hasFollowUp: Bool,
        followUpDue: Bool = false,
        referenceDate: Date? = nil,
        onActivate: @escaping () -> Void,
        onToggleCheck: @escaping () -> Void,
        onToggleThread: @escaping () -> Void
    ) {
        self.header = header
        self.threadCount = threadCount
        self.isSelected = MessageListRowPresentationPolicy.isHighlighted(
            isSelected: isSelected, isInSelectionMode: isInSelectionMode, isChecked: isChecked
        )
        // Only a selected row shows it, so moving the focus renders that row and no other.
        self.isFocusedPane = isFocusedPane || !self.isSelected
        self.isChecked = isChecked
        self.isInSelectionMode = isInSelectionMode
        self.isPinned = isPinned
        self.isThreadExpanded = isThreadExpanded
        self.showAvatar = showAvatar
        self.previewLineCount = previewLineCount
        self.isCompactWidth = isCompactWidth
        self.fontFamily = fontFamily
        self.textSize = textSize
        self.density = density
        self.showsAbsoluteArrivalTime = showsAbsoluteArrivalTime
        self.sourceContext = sourceContext
        self.accountDotColor = accountDotColor
        self.matchedAttachmentName = matchedAttachmentName
        self.signInCode = signInCode
        self.triageInsight = triageInsight
        self.isBlockedSender = isBlockedSender
        self.hasFollowUp = hasFollowUp
        self.followUpDue = followUpDue
        self.referenceDate = referenceDate
        self.onActivate = onActivate
        self.onToggleCheck = onToggleCheck
        self.onToggleThread = onToggleThread
    }

    private static let macOSSelectionControlWidth: CGFloat = 20

    static func textColumnLeadingInset(
        isInSelectionMode: Bool,
        showAvatar: Bool,
        textSize: MailboxTextSize,
        density: MailboxListDensity
    ) -> CGFloat {
        let unreadDotSize = max(7, textSize.listTitlePointSize * 0.6)
        let selectionControlInset = isInSelectionMode
            ? macOSSelectionControlWidth + BrevSpacing.sm
            : 0
        let avatarInset = showAvatar
            ? density.avatarSize + BrevSpacing.sm
            : 0
        return BrevSpacing.md + selectionControlInset + unreadDotSize + BrevSpacing.sm + avatarInset
    }

    var body: some View {
        let contentPresentation = MessageListRowContentPolicy.presentation(
            isCompactWidth: isCompactWidth,
            requestedPreviewLineCount: previewLineCount
        )
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            if isInSelectionMode {
                Button(action: onToggleCheck) {
                    #if os(iOS)
                    MailRowSelectionIndicator(isChecked: isChecked)
                    #else
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isChecked ? selectionPalette.text.color : theme.textTertiary.color)
                        .font(.system(size: Self.macOSSelectionControlWidth))
                        .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
            unreadMarker
            if showAvatar, !usesAccessibilityLayout {
                // The initials would be read before the sender's name (audit L10).
                // The account name is in the row's text, or, when the dot
                // replaces that line (#405), it is this element's label.
                if replacesSourceLine {
                    avatar
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: sourceContext ?? ""))
                } else {
                    avatar.accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: density == .compact ? BrevSpacing.xxs : BrevSpacing.xs) {
                senderMetadataHeader
                subjectLine(showsStatusIcons: contentPresentation.showsStatusIcons)
                if let signInCode {
                    SignInCodeListChip(code: signInCode)
                }
                if let matchedAttachmentName {
                    HStack(spacing: BrevSpacing.xxs) {
                        Image(systemName: "paperclip")
                        Text("Found in \(matchedAttachmentName)", bundle: .module)
                    }
                    .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                    .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.accent.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                if contentPresentation.showsSourceContext, !replacesSourceLine, let sourceContext {
                    Text(sourceContext)
                        .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                        .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                        .lineLimit(1)
                }
                if let triageInsight {
                    if contentPresentation.showsLabelChips {
                        labelChips(MessageLabelPresentation.rowChips(from: header.labels))
                    }
                    MessageListRowTriageSnippet(
                        insight: triageInsight,
                        isSelected: isSelected,
                        selectionTextColor: selectionPalette.text.color,
                        selectionDetailColor: selectionPalette.detail.color,
                        fontFamily: fontFamily,
                        detailPointSize: detailPointSize,
                        captionPointSize: metadataPointSize,
                        previewLineCount: contentPresentation.previewLineCount,
                        usesAccessibilityLayout: usesAccessibilityLayout
                    )
                } else if contentPresentation.previewLineCount > 0 {
                    let preview = MessageListPresentation.previewText(from: header.snippet, subject: header.subject)
                    let chips = contentPresentation.showsLabelChips
                        ? MessageLabelPresentation.rowChips(from: header.labels)
                        : nil
                    let hasVisibleChips = chips.map { !$0.visible.isEmpty } ?? false
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                        previewSlot(preview, lines: contentPresentation.previewLineCount)
                            .font(fontFamily.font(size: detailPointSize))
                            .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                        if let chips, hasVisibleChips {
                            labelChips(chips)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                } else if contentPresentation.showsLabelChips {
                    labelChips(MessageLabelPresentation.rowChips(from: header.labels))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, rowVerticalPadding)
        .frame(minHeight: minimumRowHeight)
        .background {
            MessageListRowBackgroundView(
                hoverState: hoverState,
                isSelected: isSelected,
                selectionFill: rowSelectionFill,
                selectionBorder: isSelected ? selectionPalette.edge(
                    in: theme, increasedContrast: contrast == .increased
                )?.color : nil,
                hoverFill: (theme.usesLayeredSurfaces ? theme.bgTertiary : theme.bgSecondary).color,
                separator: separatorColor,
                stem: isThreadExpanded && threadCount > 1
                    ? ThreadParentConnectorStem(railX: expandedThreadRailX, stemTopY: expandedThreadStemTopY) : nil,
                chrome: .current
            )
        }
        #if os(macOS)
        .background(MessageListRowTracking(hoverState: hoverState, marker: viewportMarker))
        #else
        .background { viewportMarker?.allowsHitTesting(false) }
        #endif
        .contentShape(Rectangle())
        .coordinateSpace(name: Self.rowCoordinateSpace)
        .onPreferenceChange(MessageListThreadTogglePreference.self) { frame in
            threadToggleFrameBox.frame = frame
        }
        .highPriorityGesture(
            SpatialTapGesture(coordinateSpace: .named(Self.rowCoordinateSpace))
                .onEnded { value in
                    #if canImport(AppKit)
                    // Secondary clicks arrive here too and would otherwise run
                    // the primary action, swallowing the context menu. Platform
                    // convention selects the row under the pointer instead.
                    if NSApp.currentEvent?.type == .rightMouseUp {
                        if !isSelected {
                            onActivate()
                        }
                        return
                    }
                    #endif
                    switch MessageListRowTapRouting.destination(
                        for: value.location,
                        threadToggleFrame: threadToggleFrameBox.frame
                    ) {
                    case .toggleThread:
                        onToggleThread()
                    case .activate:
                        #if canImport(AppKit)
                        let flags = NSApp.currentEvent?.modifierFlags ?? []
                        if let onModifiedClick,
                           let modifier = MessageListClickModifier(
                               command: flags.contains(.command),
                               shift: flags.contains(.shift)
                           ) {
                            onModifiedClick(modifier)
                            return
                        }
                        #endif
                        onActivate()
                    }
                }
        )
        #if os(macOS)
        // After the row's tap gesture, so the buttons receive their own clicks.
        .overlay(alignment: .topTrailing) { quickActionsBar }
        #else
        .onHover { hovering in
            if hoverState.isHovered != hovering {
                hoverState.isHovered = hovering
            }
        }
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(MessageListRowPresentationPolicy.isAccessibilitySelected(
            isSelected: isSelected, isInSelectionMode: isInSelectionMode, isChecked: isChecked
        ) ? [.isButton, .isSelected] : .isButton)
        .accessibilityRowStatusValue(
            isCompactWidth || showsThreadDisclosure,
            value: rowAccessibilityStatusValue
        )
        #if os(iOS)
        .accessibilityAction { onActivate() }
        #else
        .accessibilityAction(named: Text("Open", bundle: .module), onActivate)
        #endif
        .accessibilityThreadToggleAction(
            isThreadExpanded: isThreadExpanded,
            isThread: showsThreadDisclosure,
            action: onToggleThread
        )
        .messageRowQuickActionAccessibility(quickActions, header: header)
    }

    /// Rows hid the list separator, so length alone separated them and long snippets merged into one block. A
    /// hairline keeps the continuous surface while giving the eye a stopping point; expanded thread parents omit
    /// it so they flow seamlessly into their nested replies.
    private var separatorColor: Color? {
        #if os(macOS)
        isSelected || (isThreadExpanded && threadCount > 1) ? nil : theme.separator.color
        #else
        nil
        #endif
    }

    #if os(macOS)
    /// Hover quick-triage bar over the sender line's trailing date. The thread
    /// chevron sits a line below, so the disclosure stays clickable.
    @ViewBuilder
    private var quickActionsBar: some View {
        if let quickActions {
            let barHeight = Self.quickActionControlSide + 2 * BrevSpacing.xxs
            let senderLineHeight = min(senderPointSize, textSize.listTitlePointSize) * 1.2
            MessageRowQuickActionsBar(
                hoverState: hoverState,
                quickActions: quickActions,
                header: header,
                isInSelectionMode: isInSelectionMode,
                backing: isSelected ? rowSelectionFill : theme.bgSecondary.color,
                foreground: isSelected ? selectionPalette.text.color : theme.textSecondary.color,
                controlSide: Self.quickActionControlSide,
                topInset: max(0, rowVerticalPadding + (senderLineHeight - barHeight) / 2)
            )
        }
    }

    private static let quickActionControlSide: CGFloat = 20
    private var threadControlSide: CGFloat {
        MessageListRowThreadControlView.side(usesAccessibilityLayout: usesAccessibilityLayout)
    }
    #endif

    private var rowAccessibilityStatusValue: String {
        var values: [String] = []
        if showsThreadDisclosure {
            values.append(
                isThreadExpanded
                    ? String(localized: "Expanded", bundle: .module)
                    : String(localized: "Collapsed", bundle: .module)
            )
        }
        guard isCompactWidth else { return values.first ?? "" }
        // Compact rows hide the account name, so a row with an account dot
        // says which account it is here instead.
        if accountDotColor != nil, let sourceContext, !sourceContext.isEmpty {
            values.append(sourceContext)
        }
        if !header.isRead {
            values.append(String(localized: "Unread", bundle: .module))
        }
        values.append(contentsOf: statusIndicators.map(\.accessibilityLabel))
        if isPinned {
            values.append(String(localized: "Pinned", bundle: .module))
        }
        if header.isFlagged {
            values.append(String(localized: "Flagged", bundle: .module))
        }
        if hasFollowUp {
            values.append(
                followUpDue
                    ? String(localized: "Follow-up reminder due", bundle: .module)
                    : String(localized: "Follow-up reminder set", bundle: .module)
            )
        }
        if isBlockedSender {
            values.append(String(localized: "Blocked sender", bundle: .module))
        }
        if header.hasAttachments {
            values.append(String(localized: "Has attachments", bundle: .module))
        }
        return values.joined(separator: ", ")
    }

    private var avatar: some View {
        BrevAvatarView(email: header.from.email, displayName: header.from.name, size: rowAvatarSize)
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    // The initials' circle can have the selection's own colour.
                    Circle().strokeBorder(selectionPalette.detail.color.opacity(0.45), lineWidth: 1)
                        .overlay(alignment: .bottomTrailing) { accountDot }
                } else {
                    accountDot
                }
            }
    }

    /// Which account the message came from, as a dot on the avatar's corner.
    /// A ring in the row's own background keeps it apart from the avatar.
    @ViewBuilder
    private var accountDot: some View {
        if let accountDotColor {
            MessageListRowAccountDotView(
                hoverState: hoverState,
                accountDotColor: accountDotColor,
                rowAvatarSize: rowAvatarSize,
                isSelected: isSelected,
                selectionFill: rowSelectionFill,
                hoverRingColor: theme.bgSecondary.color,
                restingRingColor: theme.bgPrimary.color
            )
        }
    }

    private var selectionPalette: MailSelectionPalette {
        #if os(macOS)
        // Focused-pane selection tint (Apple Mail): the selected row keeps
        // the full selection fill only while this pane holds keyboard focus.
        MailSelectionPalette(
            theme: theme,
            isActive: controlActiveState != .inactive && isFocusedPane
        )
        #else
        MailSelectionPalette(theme: theme)
        #endif
    }

    private var selectionFill: Color {
        #if os(iOS)
        MailAccentHierarchyPolicy.iOSMessageListSelectionFill(
            in: theme,
            fallback: selectionPalette.background.color
        )
        #else
        selectionPalette.background.color
        #endif
    }

    /// Keeps the selected message unmistakable in dark monochrome themes when
    /// keyboard focus moves to the reader, inspector, or sidebar inside an
    /// active macOS window (`bgSecondary` is nearly indistinguishable on dark
    /// surfaces, whereas `bgTertiary` reads cleanly as an unfocused selection).
    private var rowSelectionFill: Color {
        #if os(macOS)
        let focused = isFocusedPane && controlActiveState != .inactive
        return MailAccentHierarchyPolicy.macOSSelectionFill(
            isFocused: focused, in: theme,
            fallback: isSelected && !focused ? theme.bgTertiary.color : selectionFill
        )
        #else
        return selectionFill
        #endif
    }

    /// The leading accent dot marks unread state without competing with sender
    /// weight or the subject line. A read row keeps only its place.
    @ViewBuilder
    private var unreadMarker: some View {
        if header.isRead {
            Color.clear.frame(width: unreadDotSize, height: unreadDotSize)
        } else {
            unreadDot
        }
    }

    /// A filled accent dot in the leading gutter.
    private var unreadDot: some View {
        Circle()
        #if os(iOS)
            .fill(MailAccentHierarchyPolicy.iOSUnreadIndicatorColor(in: theme))
        #else
            .fill(theme.semanticAccent.color)
        #endif
            .frame(width: unreadDotSize, height: unreadDotSize)
        #if os(iOS)
            .padding(.top, max(0, (senderPointSize * 1.2 - unreadDotSize) / 2))
        #else
            .padding(.top, max(0, (min(senderPointSize, textSize.listTitlePointSize) * 1.2 - unreadDotSize) / 2))
        #endif
            .accessibilityLabel(String(localized: "Unread", bundle: .module))
        #if os(iOS)
            .accessibilityHidden(isCompactWidth)
        #endif
    }

    /// SwiftUI's reserved lines can be shorter than wrapped text at the same
    /// point size. Measure real line breaks in the row font so a new snippet
    /// cannot change the height. Accessibility sizes keep their natural layout.
    @ViewBuilder
    private func previewSlot(_ preview: String, lines: Int) -> some View {
        if !usesAccessibilityLayout, lines > 1 {
            Text(verbatim: lines == 2 ? "Ag\nAg" : "Ag\nAg\nAg")
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .topLeading) {
                    if !preview.isEmpty {
                        Text(verbatim: preview).lineLimit(lines)
                    }
                }
        } else if !preview.isEmpty || !usesAccessibilityLayout {
            Text(verbatim: preview.isEmpty ? " " : preview)
                .lineLimit(usesAccessibilityLayout ? max(2, lines) : lines, reservesSpace: !usesAccessibilityLayout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(preview.isEmpty)
        }
    }

    /// Provider label chips (Gmail labels). `header.labels` is only populated
    /// by backends advertising `.labels`, so an empty set renders nothing and
    /// folder-only accounts keep the current row height.
    @ViewBuilder
    private func labelChips(_ chips: MessageLabelRowChips) -> some View {
        if !chips.visible.isEmpty {
            HStack(spacing: BrevSpacing.xs) {
                ForEach(chips.visible, id: \.self) { label in
                    labelChip(label)
                }
                if chips.overflowCount > 0 {
                    labelChip("+\(chips.overflowCount)", isOverflow: true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                String(
                    localized: "Labels: \(chips.all.joined(separator: ", "))",
                    bundle: .module
                )
            )
        }
    }

    /// A label in its own colour (#405), so "Travel" reads the same in
    /// every row. The "+2" overflow chip stays neutral.
    private func labelChip(_ text: String, isOverflow: Bool = false) -> some View {
        let category = MailIdentityColorPolicy.labelCategory(for: text)
        // iOS takes the colour only; weight and the dropped outline are the
        // macOS chip (#405), leaving the #398 phone row otherwise as it was.
        #if os(macOS)
        let weight: Font.Weight = isOverflow ? .regular : .medium
        #else
        let weight: Font.Weight = .regular
        #endif
        return Text(text)
            .font(fontFamily.font(size: max(11, textSize.captionPointSize - 1)))
            .fontWeight(weight)
            .foregroundStyle((isOverflow
                    ? theme.secondaryTextOnNeutralFill
                    : theme.readableCategoryColor(category)).color)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                isOverflow ? theme.neutralFill() : theme.categoryChipFill(category).color, in: Capsule()
            )
    }

    /// Status glyphs sit with the subject they qualify. In the trailing column they competed with the arrival
    /// time for the same right edge, leaving the row with two end points.
    @ViewBuilder
    private func subjectLine(showsStatusIcons: Bool) -> some View {
        #if os(macOS)
        if threadCount > 1 {
            // Under the arrival time, not beside it: every row's time then ends at the same edge, and the hover
            // buttons never cover the chevron. An overlay keeps thread rows as tall as the others.
            subjectAndStatus(showsStatusIcons: showsStatusIcons)
                .padding(.trailing, threadControlSide + BrevSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) { threadControls }
        } else {
            subjectAndStatus(showsStatusIcons: showsStatusIcons)
        }
        #else
        subjectAndStatus(showsStatusIcons: showsStatusIcons)
        #endif
    }

    @ViewBuilder
    private func subjectAndStatus(showsStatusIcons: Bool) -> some View {
        let subject = Text(header.subject)
            .font(fontFamily.font(size: subjectPointSize, weight: header.isRead ? .regular : .medium))
            .foregroundStyle(isSelected ? selectionPalette.text.color : theme.textPrimary.color)
            .lineLimit(MessageListRowPresentationPolicy.subjectLineLimit(
                usesAccessibilityLayout: usesAccessibilityLayout
            ))
        if showsStatusIcons, hasStatusIcons {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                subject
                rowStatusIcons
            }
        } else {
            subject
        }
    }

    /// Most rows have no status glyph, and an empty group still costs a new row its share.
    private var hasStatusIcons: Bool {
        isPinned || header.isFlagged || hasFollowUp || isBlockedSender || !statusIndicators.isEmpty
    }

    /// Whether the avatar's account dot stands in for the account-name line.
    private var replacesSourceLine: Bool {
        MessageListRowContentPolicy.accountDotReplacesSourceLine(
            hasAccountDot: accountDotColor != nil,
            showsAvatar: showAvatar && !usesAccessibilityLayout,
            isCompactWidth: isCompactWidth
        )
    }

    @ViewBuilder
    private var senderMetadataHeader: some View {
        let now = referenceDate ?? Date()
        let spokenDate = MessageListDatePresentation.accessibilityLabel(
            for: header.date,
            showsAbsoluteArrivalTime: showsAbsoluteArrivalTime,
            relativeStyle: MessageListDatePresentation.rowStyle,
            referenceDate: now,
            calendar: calendar,
            locale: locale,
            timeZone: timeZone
        )
        let compactDate = MessageListDatePresentation.label(
            for: header.date,
            showsAbsoluteArrivalTime: showsAbsoluteArrivalTime,
            relativeStyle: MessageListDatePresentation.rowStyle,
            referenceDate: now,
            calendar: calendar,
            locale: locale,
            timeZone: timeZone
        )
        if usesAccessibilityLayout {
            stackedSenderMetadata(dateLabel: compactDate, spokenDateLabel: spokenDate)
        } else if isCompactWidth || !showsAbsoluteArrivalTime {
            MessageListSenderLine {
                senderIdentity
                metadataTail(dateLabel: compactDate, spokenDateLabel: spokenDate)
            }
        } else {
            let primaryDate = MessageListDatePresentation.label(
                for: header.date,
                showsAbsoluteArrivalTime: showsAbsoluteArrivalTime,
                referenceDate: now,
                calendar: calendar,
                locale: locale,
                timeZone: timeZone
            )
            ViewThatFits(in: .horizontal) {
                senderMetadataRow(
                    dateLabel: primaryDate,
                    spokenDateLabel: spokenDate,
                    senderMinimumWidth: MessageListSenderPresentation.preferredMinimumWidth
                )
                senderMetadataRow(
                    dateLabel: compactDate,
                    spokenDateLabel: spokenDate,
                    senderMinimumWidth: MessageListSenderPresentation.minimumWidth
                )
                stackedSenderMetadata(dateLabel: compactDate, spokenDateLabel: spokenDate)
            }
        }
    }

    private func senderMetadataRow(
        dateLabel: String,
        spokenDateLabel: String,
        senderMinimumWidth: CGFloat
    ) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            senderIdentityRow(senderMinimumWidth: senderMinimumWidth)
            metadataTail(dateLabel: dateLabel, spokenDateLabel: spokenDateLabel)
        }
    }

    private func stackedSenderMetadata(
        dateLabel: String,
        spokenDateLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            senderIdentityRow(senderMinimumWidth: MessageListSenderPresentation.minimumWidth)
            metadataTail(dateLabel: dateLabel, spokenDateLabel: spokenDateLabel)
                .frame(maxWidth: .infinity, alignment: usesAccessibilityLayout ? .leading : .trailing)
        }
    }

    /// Horizontal axis for the descending thread connector stem when this row
    /// is expanded, aligned identically with `ThreadInlineChildRow`.
    private var expandedThreadRailX: CGFloat {
        #if os(iOS)
        ThreadInlineChildRowPresentation.railX(
            showAvatar: showAvatar && !usesAccessibilityLayout,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .iPhone,
            unreadDotSize: unreadDotSize,
            selectionControlWidth: BrevHitTarget.minimum
        )
        #else
        ThreadInlineChildRowPresentation.railX(
            showAvatar: showAvatar && !usesAccessibilityLayout,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .macOS
        )
        #endif
    }

    private var minimumRowHeight: CGFloat? {
        #if os(iOS)
        BrevHitTarget.minimum
        #else
        nil
        #endif
    }

    private var rowVerticalPadding: CGFloat {
        #if os(iOS)
        phoneMetrics.padding
        #else
        isCompactWidth ? max(12, density.verticalPadding) : density.verticalPadding + BrevSpacing.xxs
        #endif
    }

    /// Top y-coordinate where the descending thread rail emerges cleanly below
    /// the parent's avatar (or unread dot when avatars are hidden).
    private var expandedThreadStemTopY: CGFloat {
        let topPadding = rowVerticalPadding
        if showAvatar, !usesAccessibilityLayout {
            return topPadding + rowAvatarSize + 3
        }
        let dotTopOffset: CGFloat = {
            #if os(iOS)
            max(0, (senderPointSize * 1.2 - unreadDotSize) / 2)
            #else
            max(0, (min(senderPointSize, textSize.listTitlePointSize) * 1.2 - unreadDotSize) / 2)
            #endif
        }()
        return topPadding + dotTopOffset + unreadDotSize + 5
    }

    private func senderIdentityRow(senderMinimumWidth: CGFloat) -> some View {
        // `ViewThatFits` measures the ideal width, which is the whole name unless this says otherwise. A long name
        // then moved the time to a line of its own, and the rows got different heights.
        senderIdentity.frame(
            minWidth: usesAccessibilityLayout ? nil : senderMinimumWidth,
            idealWidth: usesAccessibilityLayout ? nil : senderMinimumWidth,
            maxWidth: .infinity,
            alignment: .leading
        )
    }

    /// The sender, then the thread's message count (#306).
    @ViewBuilder
    private var senderIdentity: some View {
        if threadCount > 1 {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                senderName()
                #if os(iOS)
                threadBadge
                #else
                if isThreadExpanded {
                    Text(verbatim: "\(threadCount)")
                        .font(fontFamily.font(size: max(11, metadataPointSize - 1), weight: .semibold))
                        .foregroundStyle((isSelected ? selectionPalette.text : theme.secondaryTextOnNeutralFill).color)
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? theme.bgPrimary.color.opacity(0.25) : theme.neutralFill(), in: Capsule()
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel(String(localized: "\(threadCount) messages", bundle: .module))
                } else {
                    Text(verbatim: "\(threadCount)")
                        .font(fontFamily.font(size: metadataPointSize))
                        .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel(String(localized: "\(threadCount) messages", bundle: .module))
                }
                #endif
            }
        } else {
            senderName()
        }
    }

    /// The attachment clip and arrival time stay pinned flush-right at priority 1 so long sender names truncate
    /// cleanly instead of clipping the timestamp.
    private func metadataTail(dateLabel: String, spokenDateLabel: String) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            if header.hasAttachments, !isCompactWidth {
                Image(systemName: "paperclip")
                    .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                    .font(fontFamily.font(size: metadataPointSize))
                    .accessibilityLabel(String(localized: "Has attachments", bundle: .module))
                    .mailDenseListChromeDynamicType()
            }
            metadataDateLabel(dateLabel, spokenDateLabel: spokenDateLabel)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }

    private func senderName() -> some View {
        Text(header.from.displayName)
            .font(fontFamily.font(
                size: senderPointSize,
                weight: MessageListSenderPresentation.fontWeight(isRead: header.isRead)
            ))
            .foregroundStyle(isSelected ? selectionPalette.text.color : theme.textPrimary.color)
            .lineLimit(usesAccessibilityLayout ? nil : 1)
            .truncationMode(.tail)
    }

    private var showsThreadDisclosure: Bool {
        #if os(iOS)
        threadCount > 1 && !isInSelectionMode
        #else
        threadCount > 1
        #endif
    }

    #if os(iOS)
    /// Keep the subject and preview at full width. The hit area extends below
    /// the badge without increasing the height of the sender line.
    private var threadBadge: some View {
        HStack(spacing: BrevSpacing.xs) {
            Text(verbatim: "\(threadCount)").monospacedDigit()
            if showsThreadDisclosure {
                Image(systemName: isThreadExpanded ? "chevron.down" : "chevron.right")
                    .imageScale(.small)
            }
        }
        .font(fontFamily.font(size: metadataPointSize, weight: .semibold))
        .foregroundStyle(isSelected ? selectionPalette.text.color : theme.textSecondary.color)
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xxs)
        .background(theme.textPrimary.color.opacity(0.07), in: Capsule())
        .fixedSize()
        .frame(minWidth: showsThreadDisclosure ? BrevHitTarget.minimum : nil)
        .background {
            if showsThreadDisclosure {
                GeometryReader { proxy in
                    let rect = proxy.frame(in: .named(Self.rowCoordinateSpace))
                    Color.clear.preference(
                        key: MessageListThreadTogglePreference.self,
                        value: CGRect(x: rect.minX, y: 0, width: rect.width, height: max(rect.maxY, BrevHitTarget.minimum))
                    )
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(threadCount) messages", bundle: .module))
    }
    #else
    @ViewBuilder
    private var threadControls: some View {
        MessageListRowThreadControlView(
            isThreadExpanded: isThreadExpanded,
            usesAccessibilityLayout: usesAccessibilityLayout,
            fontFamily: fontFamily,
            metadataPointSize: metadataPointSize,
            foregroundColor: isSelected ? selectionPalette.detail.color : theme.textTertiary.color,
            coordinateSpaceName: Self.rowCoordinateSpace
        )
    }

    #endif

    private func metadataDateLabel(_ dateLabel: String, spokenDateLabel: String) -> some View {
        Text(dateLabel)
            .font(fontFamily.font(size: metadataPointSize))
            .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(spokenDateLabel)
    }

    @ViewBuilder
    private var rowStatusIcons: some View {
        Group {
            ForEach(statusIndicators, id: \.self) { indicator in
                Image(systemName: indicator.symbolName)
                    .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                    .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                    .accessibilityLabel(indicator.accessibilityLabel)
            }
            if isPinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(theme.accent.color)
                    .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                    .accessibilityLabel(String(localized: "Pinned", bundle: .module))
            }
            if header.isFlagged {
                Image(systemName: "flag.fill")
                    .foregroundStyle(theme.warning.color)
                    .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                    .accessibilityLabel(String(localized: "Flagged", bundle: .module))
            }
            if hasFollowUp {
                Image(
                    systemName: followUpDue
                        ? FollowUpReminderPresentation.dueSymbolName
                        : FollowUpReminderPresentation.symbolName
                )
                .foregroundStyle(theme.warning.color)
                .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                .accessibilityLabel(
                    followUpDue
                        ? String(localized: "Follow-up reminder due", bundle: .module)
                        : String(localized: "Follow-up reminder set", bundle: .module)
                )
            }
            if isBlockedSender {
                Image(systemName: "nosign")
                    .foregroundStyle(theme.danger.color)
                    .font(fontFamily.font(size: max(12, textSize.captionPointSize)))
                    .accessibilityLabel(String(localized: "Blocked sender", bundle: .module))
            }
        }
        .mailDenseListChromeDynamicType()
    }
}

/// Section header: a date or "Pinned". Collapsible on the desktop; a plain, non-interactive heading on
/// the phone, where iOS Mail has no date grouping and a tappable 18 pt strip invited
/// stray taps (audit L3). Shared by the per-folder `MessageListView` and the
/// `UnifiedInboxListView` so both group by date identically.
struct MessageListDateSectionHeader: View {
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var density = MailboxListDensity.platformDefault
    @Environment(\.brevTheme) private var theme
    let title: String
    let count: Int
    let isCollapsed: Bool
    var isCollapsible = true
    var allCollapsed = false
    var onToggleAll: (() -> Void)?
    let onToggle: () -> Void

    var body: some View {
        if isCollapsible {
            HStack(spacing: 0) {
                Button(action: onToggle) {
                    headerContent(showsDisclosure: true)
                }
                .accessibilityLabel(
                    isCollapsed
                        ? String(localized: "\(title), \(count) messages, collapsed", bundle: .module)
                        : String(localized: "\(title), \(count) messages, expanded", bundle: .module)
                )
                .accessibilityHint(MessageListPresentation.sectionHeaderToggleHint(isCollapsed: isCollapsed))
                if let onToggleAll {
                    Button(action: onToggleAll) {
                        Text(allCollapsed ? String(localized: "Expand All", bundle: .module)
                            : String(localized: "Collapse All", bundle: .module))
                            .brevFont(.caption)
                            .foregroundStyle(theme.accent.color)
                            .padding(.horizontal, BrevSpacing.md)
                            .frame(minHeight: 26)
                            .contentShape(Rectangle())
                    }
                }
            }
            .buttonStyle(.plain)
            .mailDenseListChromeDynamicType()
        } else {
            headerContent(showsDisclosure: false)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(title)
                .accessibilityValue(String(localized: "\(count) messages", bundle: .module))
                .accessibilityAddTraits(.isHeader)
                .mailDenseListChromeDynamicType()
        }
    }

    private func headerContent(showsDisclosure: Bool) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            if showsDisclosure {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }

            Text(title)
                .brevFont(.caption, desktopSize: MailListTypography(density: density).context)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textTertiary.color)

            Spacer(minLength: BrevSpacing.xs)
        }
        .textCase(nil)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var verticalPadding: CGFloat {
        #if os(iOS)
        BrevSpacing.xxs
        #else
        BrevSpacing.xs
        #endif
    }
}

/// The message list's use of the shared empty state, from a list status.
struct MessageListEmptyStateView: View {
    let status: MessageListStatus
    var onAction: (() -> Void)?

    var body: some View {
        BrevEmptyState(
            title: status.title,
            message: status.subtitle,
            systemImage: status.icon,
            actionTitle: status.actionTitle,
            onAction: onAction
        )
    }
}

struct MessageListFooterStatusView: View {
    @Environment(\.brevTheme) private var theme
    let status: MessageListFooterStatus
    let onAction: () -> Void

    var body: some View {
        VStack(spacing: BrevSpacing.sm) {
            Text(status.message)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            BrevButton(verbatim: status.actionTitle, style: .secondary, size: .compact, action: onAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }
}

struct MessageListFolderStatsFooter: View {
    @Environment(\.brevTheme) private var theme
    let presentation: MessageListFolderStatsFooterPresentation

    var body: some View {
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.caption)
                .foregroundStyle(theme.textTertiary.color)
            Text(presentation.text)
                .brevFont(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: BrevSpacing.sm)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
        .background(Color.clear)
        .overlay(alignment: .top) {
            BrevHairline(BrevSeparator.color(for: theme))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}

extension View {
    func messageListThemedRowBackground() -> some View {
        listRowBackground(MessageListPresentation.listChrome.clearsSystemRowBackgrounds ? Color.clear : nil)
    }
}

/// Isolated per-row hover flag so pointer motion only updates tiny chrome leaves
/// (background pill, account dot ring, thread chevron) instead of re-evaluating
/// `MessageListRow.body`, avatars, date formatters, and preview text.
@MainActor
@Observable
final class MessageListRowHoverState {
    var isHovered = false
}

#if os(macOS)
/// Tracks active `NSScrollView` live scrolling so rows passing under a stationary
/// mouse cursor during trackpad/wheel scrolling do not trigger hover repaints.
@MainActor
final class MailLiveScrollMonitor {
    static let shared = MailLiveScrollMonitor()

    private(set) var isLiveScrolling = false
    private var activeScrollViews: Set<ObjectIdentifier> = []
    private var wheelScrollResetWorkItem: DispatchWorkItem?
    private var isWheelScrolling = false
    private var startObserver: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private var wheelEventMonitor: Any?

    private init() {
        startObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let scrollView = notification.object as? NSScrollView else { return }
            let id = ObjectIdentifier(scrollView)
            MainActor.assumeIsolated {
                self?.activeScrollViews.insert(id)
                self?.updateScrollingState()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let scrollView = notification.object as? NSScrollView else { return }
            let id = ObjectIdentifier(scrollView)
            MainActor.assumeIsolated {
                self?.activeScrollViews.remove(id)
                self?.updateScrollingState()
            }
        }
        // Discrete mouse-wheel ticks (`phase == [] && momentumPhase == []`) do not post
        // AppKit's live-scroll notifications, unlike trackpad gestures. Filtering strictly on
        // real scroll-wheel events avoids false positives from clip-view layout or resizing.
        wheelEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if event.phase.isEmpty, event.momentumPhase.isEmpty {
                MainActor.assumeIsolated {
                    self?.recordDiscreteScrollTick()
                }
            }
            return event
        }
    }

    private func recordDiscreteScrollTick() {
        guard activeScrollViews.isEmpty else { return }
        isWheelScrolling = true
        updateScrollingState()
        wheelScrollResetWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.isWheelScrolling = false
                self?.updateScrollingState()
            }
        }
        wheelScrollResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func updateScrollingState() {
        isLiveScrolling = !activeScrollViews.isEmpty || isWheelScrolling
    }
}
#endif

private struct MessageListRowBackgroundView: View {
    let hoverState: MessageListRowHoverState
    let isSelected: Bool
    let selectionFill: Color
    let selectionBorder: Color?
    let hoverFill: Color
    /// The line under the row; nil draws none.
    let separator: Color?
    /// An expanded thread's rail; nil draws none.
    let stem: ThreadParentConnectorStem?
    let chrome: MessageListRowSelectionChrome

    var body: some View {
        // A plain row, which nearly every row is, has the line and nothing else.
        if isSelected || hoverState.isHovered || stem != nil {
            ZStack(alignment: .bottom) {
                if isSelected || hoverState.isHovered { fill }
                stem
                line
            }
        } else {
            Color.clear.overlay(alignment: .bottom) { line }
        }
    }

    private var fill: some View {
        let shape = RoundedRectangle(cornerRadius: chrome.cornerRadius, style: .continuous)
        return shape
            .fill(isSelected ? selectionFill : hoverFill)
            .overlay {
                if isSelected, let selectionBorder {
                    shape.strokeBorder(selectionBorder)
                }
            }
            .padding(.horizontal, chrome.horizontalInset)
            .padding(.vertical, chrome.verticalInset)
    }

    @ViewBuilder
    private var line: some View {
        if let separator {
            BrevHairline(separator).padding(.leading, BrevSpacing.md)
        }
    }
}

private struct MessageListRowAccountDotView: View {
    let hoverState: MessageListRowHoverState
    let accountDotColor: Color
    let rowAvatarSize: CGFloat
    let isSelected: Bool
    let selectionFill: Color
    let hoverRingColor: Color
    let restingRingColor: Color

    var body: some View {
        let size = max(7, rowAvatarSize * 0.3)
        let ringColor = if isSelected {
            selectionFill
        } else {
            hoverState.isHovered ? hoverRingColor : restingRingColor
        }
        Circle()
            .fill(accountDotColor)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(ringColor, lineWidth: 2))
            .offset(x: 1, y: 1)
    }
}

#if os(macOS)
private struct MessageListRowThreadControlView: View {
    let isThreadExpanded: Bool
    let usesAccessibilityLayout: Bool
    let fontFamily: MailboxFontFamily
    let metadataPointSize: CGFloat
    let foregroundColor: Color
    let coordinateSpaceName: String

    static func side(usesAccessibilityLayout: Bool) -> CGFloat {
        usesAccessibilityLayout ? 44 : 18
    }

    var body: some View {
        let side = Self.side(usesAccessibilityLayout: usesAccessibilityLayout)
        Image(systemName: isThreadExpanded ? "chevron.down" : "chevron.right")
            .font(fontFamily.font(size: metadataPointSize, weight: .medium))
            .foregroundStyle(foregroundColor)
            .frame(width: side, height: side, alignment: .trailing)
            .contentShape(Rectangle())
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: MessageListThreadTogglePreference.self,
                        value: proxy.frame(in: .named(coordinateSpaceName))
                    )
                }
            }
    }
}

/// The Shift-range ends of the macOS message list. They live in
/// a class instead of `@State` values because every selection step moves the range ends,
/// and a `@State` write re-ran the whole list body (#269).
@Observable @MainActor
final class MessageListRangeState {
    /// Fixed end of the current Shift range.
    var anchorID: MessageHeader.ID?
    /// Moving end of the current Shift range.
    var cursorID: MessageHeader.ID?
}

/// Follows the Shift-arrow range cursor. It reads the cursor in its own body, so moving the
/// cursor re-renders this modifier and not the list (#269).
private struct MessageListRangeCursorScroll: ViewModifier {
    let range: MessageListRangeState
    let scroll: (MessageHeader.ID?) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: range.cursorID) { _, cursor in scroll(cursor) }
    }
}
#endif
