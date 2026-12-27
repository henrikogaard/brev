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
import BrevCalendar
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

/// Reading pane for a multi-message thread.
///
/// Renders all messages in the thread as stacked `ThreadMessageCard`s,
/// oldest first, with the newest card auto-expanded. Each card loads its
/// body lazily on first expansion.
///
/// Use `BrevMailRootView` to switch between this view and `MessageDetailView`
/// based on `backend.groupsMessagesIntoThreads` and thread size.
/// Bounded pool of detached, relinquished `HTMLBodyWebViewStore` instances so
/// `ThreadConversationView` reuses warm `WKWebView`s across thread switches and
/// card collapses without ever sharing a store between cards or interrupting a
/// mounted card when capacity is exceeded.
@MainActor
final class ThreadWebViewStoreRecycler {
    private let capacity: Int
    private var reusableStores: [HTMLBodyWebViewStore] = []
    private var pendingDetachStores: [HTMLBodyWebViewStore] = []
    private(set) var reuseHitCount = 0

    init(capacity: Int = ThreadConversationRenderPool.defaultWebViewStoreCapacity) {
        self.capacity = max(1, capacity)
    }

    var reusableStoreCount: Int { reusableStores.count }
    var trackedStoreCount: Int { reusableStores.count + pendingDetachStores.count }

    /// Checks out a store for exclusive ownership by one mounted, expanded card.
    func checkout() -> HTMLBodyWebViewStore {
        promoteDetachedPendingStores()
        if let detachedIndex = reusableStores.firstIndex(where: { $0.isDetached }) {
            let store = reusableStores.remove(at: detachedIndex)
            store.onDidDetach = nil
            store.prepareForReuse()
            reuseHitCount += 1
            return store
        }
        return HTMLBodyWebViewStore()
    }

    /// Accepts a store only after its owning card has relinquished all
    /// references to it (collapsed or disappeared). If UIKit/AppKit still holds
    /// the view in an outgoing transition superview, stops any in-flight load
    /// and reclaims the warm renderer as soon as the transition detaches it.
    func returnDetachedStore(_ store: HTMLBodyWebViewStore) {
        guard !reusableStores.contains(where: { $0 === store }),
              !pendingDetachStores.contains(where: { $0 === store }) else { return }
        if store.isDetached {
            store.onDidDetach = nil
            store.prepareForReuse()
            if store.isWebViewCreated, reusableStores.count < capacity {
                reusableStores.append(store)
            } else {
                store.releaseWebView()
            }
            return
        }
        store.relinquishFromOwner()
        pendingDetachStores.append(store)
        store.onDidDetach = { [weak self, weak store] in
            guard let self, let store else { return }
            completePendingDetach(store)
        }
    }

    private func promoteDetachedPendingStores() {
        guard !pendingDetachStores.isEmpty else { return }
        let detached = pendingDetachStores.filter(\.isDetached)
        for store in detached {
            completePendingDetach(store)
        }
    }

    private func completePendingDetach(_ store: HTMLBodyWebViewStore) {
        guard let index = pendingDetachStores.firstIndex(where: { $0 === store }) else { return }
        pendingDetachStores.remove(at: index)
        store.onDidDetach = nil
        guard store.isDetached else { return }
        store.prepareForReuse()
        if store.isWebViewCreated, reusableStores.count < capacity {
            reusableStores.append(store)
        } else {
            store.releaseWebView()
        }
    }

    /// Prewarms at least `minimumDetachedCount` warm `HTMLBodyWebViewStore`
    /// instances so opening a reader hits an already-warm `WKWebView` without
    /// spawning redundant helper processes when a warm store is already tracked.
    func prewarmSpare(minimumDetachedCount: Int = 1) {
        promoteDetachedPendingStores()
        let target = min(capacity, max(0, minimumDetachedCount))
        var trackedWarmCount = reusableStores.reduce(0) { $0 + ($1.isDetached ? 1 : 0) } + pendingDetachStores.count
        while trackedWarmCount < target, reusableStores.count < capacity {
            let store = HTMLBodyWebViewStore()
            store.prewarm()
            reusableStores.append(store)
            trackedWarmCount += 1
        }
    }
}

extension EnvironmentValues {
    /// Scene-wide `WKWebView` recycler shared across single-message and thread readers.
    @Entry var readerWebViewStoreRecycler: ThreadWebViewStoreRecycler?
}

/// Defers per-card context menu construction until the user opens the menu (#269).
private struct DeferredThreadCardContextMenu<MenuContent: View>: View {
    @ViewBuilder let buildMenu: () -> MenuContent

    var body: some View {
        buildMenu()
    }
}

/// Non-observed memo box so `ThreadConversationView` context menus do not
/// decode workflow JSON or hit `UserDefaults` on every SwiftUI `body` pass.
@MainActor
private final class ThreadConversationMenuMemo {
    var workflowState: (data: Data, value: LocalMessageWorkflowState)?
    var workflowProjection: (
        sourceID: MailSourceID,
        headers: [MessageHeader],
        state: LocalMessageWorkflowState,
        value: LocalMessageWorkflowConversationProjection
    )?
    var followUpIndex: (revision: Int, value: FollowUpReminderIndex)?
    var offlineRetentionRevision = -1
    var offlineRetentionByID: [SourceMessageID: Bool] = [:]
}

@MainActor
public struct ThreadConversationView: View {
    @Environment(\.readerCommandAction) private var readerCommandAction
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mailPaneReaderHingeInsets) private var readerHingeInsets
    @Environment(\.readerWebViewStoreRecycler) private var sharedWebViewStoreRecycler
    #if os(iOS)
    @Environment(\.relatedConversationController) private var relatedConversation
    @Environment(\.readerAskAIAction) private var askAIAction
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isPushedPhoneReader) private var isPushedPhoneReader
    #endif

    /// All headers in the thread, sorted oldest → newest.
    /// Derived by the caller from all loaded headers in
    /// `MailNavigationState.currentFolderHeaders`.
    let threadHeaders: [MessageHeader]
    let backend: any MailBackend
    let sourceID: MailSourceID?
    let mailboxLabel: String?
    let navigation: MailNavigationState
    let isWorkBlocked: Bool
    /// Folders of the message's account — feeds the per-card context menu's
    /// move/archive/junk gates (ADR-0045 capability honesty).
    let allFolders: [Folder]
    /// True when a local-filing backend exists and the thread's account is not
    /// the local account itself.
    let canFileLocally: Bool
    let preloadedBodies: [MessageHeader.ID: RenderedBody]
    let showsAvatars: Bool
    let autoScrollsToExpandedMessage: Bool
    let dateTextProvider: ((MessageHeader) -> String)?
    let readerFooter: AnyView?
    private let quickReplyFooter: ReaderQuickReplyFooter?
    private let aiBackend: (any AIBackend)?
    private let triageStore: OnDeviceThreadTriageStore?
    private let initialProactiveTriageInsight: ThreadTriageInsight?
    private let calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)?
    /// Shared-calendar RSVP reconciliation (#10); nil leaves the
    /// mail-only confirmation unchanged.
    let inviteReconciler: CalendarInviteReconciler?
    private let bodyRenderer = BodyRenderer()

    @State private var expandedMessageIDs: Set<MessageHeader.ID> = []
    /// Shared across thread switches: cards stage body/CID fetches through its
    /// permit budget while `webViewStoreRecycler` keeps warm `WKWebView`s alive.
    @State private var renderPool = ThreadConversationRenderPool()
    @State private var webViewStoreRecycler = ThreadWebViewStoreRecycler()
    private var activeWebViewStoreRecycler: ThreadWebViewStoreRecycler {
        sharedWebViewStoreRecycler ?? webViewStoreRecycler
    }

    @State private var menuMemo = ThreadConversationMenuMemo()
    @State private var followUpSettingsRevision = 0
    @State private var offlineRetentionRevision = 0
    @State private var headerCache = ThreadHeaderProjectionCache()
    @State private var showUnreadOnly = false
    @State private var revealedMegaThreadExtraCount = 0
    @State private var unfoldAllMegaThreadCards = false
    @State private var printExportErrorMessage: String?
    #if os(iOS)
    /// iOS share-sheet target for exported files — PDF export and .eml
    /// Save As both land here (#79).
    @State private var exportShareURL: URL?
    #endif
    @State private var showAISummaryConsent = false
    @State private var aiSummarySession: ThreadAISummarySessionState
    @State private var manualAISummaryTask: Task<Void, Never>?
    @State private var loadedPlainTextByMessageID: [MessageHeader.ID: String] = [:]
    @State private var cachedBodyRevision = 0
    @AppStorage(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false
    @AppStorage(AIWriterSettings.Key.proactiveOnDeviceTriageEnabled)
    private var proactiveOnDeviceTriageEnabled = false
    @AppStorage(MailboxViewPreferenceKey.threadMessageOrder)
    private var threadMessageOrderRaw = MailboxThreadOrder.oldestFirst.rawValue
    @AppStorage(LocalMessageWorkflowStateStorage.storageKey)
    private var localWorkflowStateData = Data()
    @Environment(\.localMessageWorkflowReaderState) private var injectedWorkflowState

    /// Creates a conversation reader with per-message actions owned by its mailbox.
    /// - Parameters:
    ///   - sourceID: Account/mailbox identity shared by the conversation members.
    ///   - isWorkBlocked: Whether owner work prevents message actions or compose presentation.
    ///   - allFolders: Source-owned folders used to determine available destinations and roles.
    ///   - canFileLocally: Whether the owning workspace has a local-filing backend.
    ///   - preloadedBodies: Optional rendered bodies used for deterministic presentation.
    public init(
        threadHeaders: [MessageHeader],
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        mailboxLabel: String? = nil,
        navigation: MailNavigationState,
        isWorkBlocked: Bool = false,
        allFolders: [Folder] = [],
        canFileLocally: Bool = false,
        aiBackend: (any AIBackend)? = nil,
        triageStore: OnDeviceThreadTriageStore? = nil,
        initialProactiveTriageInsight: ThreadTriageInsight? = nil,
        calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)? = nil,
        preloadedBodies: [MessageHeader.ID: RenderedBody] = [:],
        showsAvatars: Bool = true,
        autoScrollsToExpandedMessage: Bool = true,
        dateTextProvider: ((MessageHeader) -> String)? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        readerFooter: AnyView? = nil
    ) {
        self.threadHeaders = threadHeaders
        self.backend = backend
        self.sourceID = sourceID
        self.mailboxLabel = mailboxLabel
        self.navigation = navigation
        self.isWorkBlocked = isWorkBlocked
        self.allFolders = allFolders
        self.canFileLocally = canFileLocally
        self.aiBackend = aiBackend
        self.triageStore = triageStore
        self.initialProactiveTriageInsight = initialProactiveTriageInsight
        self.calendarSnapshotProvider = calendarSnapshotProvider
        self.preloadedBodies = preloadedBodies
        self.showsAvatars = showsAvatars
        self.autoScrollsToExpandedMessage = autoScrollsToExpandedMessage
        self.dateTextProvider = dateTextProvider
        self.inviteReconciler = inviteReconciler
        self.readerFooter = readerFooter
        quickReplyFooter = nil
        _aiSummarySession = State(
            initialValue: ThreadAISummarySessionState(
                conversationIdentity: ThreadAISummarySessionState.conversationIdentity(
                    sourceID: sourceID,
                    accountID: backend.account.id,
                    headers: threadHeaders
                )
            )
        )
    }

    init(
        threadHeaders: [MessageHeader],
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        mailboxLabel: String? = nil,
        navigation: MailNavigationState,
        isWorkBlocked: Bool = false,
        allFolders: [Folder] = [],
        canFileLocally: Bool = false,
        aiBackend: (any AIBackend)? = nil,
        triageStore: OnDeviceThreadTriageStore? = nil,
        initialProactiveTriageInsight: ThreadTriageInsight? = nil,
        calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)? = nil,
        preloadedBodies: [MessageHeader.ID: RenderedBody] = [:],
        showsAvatars: Bool = true,
        autoScrollsToExpandedMessage: Bool = true,
        dateTextProvider: ((MessageHeader) -> String)? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        quickReplyFooter: ReaderQuickReplyFooter?,
        initialRevealedMegaThreadExtraCount: Int = 0,
        initialUnfoldAllMegaThreadCards: Bool = false
    ) {
        self.threadHeaders = threadHeaders
        self.backend = backend
        self.sourceID = sourceID
        self.mailboxLabel = mailboxLabel
        self.navigation = navigation
        self.isWorkBlocked = isWorkBlocked
        self.allFolders = allFolders
        self.canFileLocally = canFileLocally
        self.aiBackend = aiBackend
        self.triageStore = triageStore
        self.initialProactiveTriageInsight = initialProactiveTriageInsight
        self.calendarSnapshotProvider = calendarSnapshotProvider
        self.preloadedBodies = preloadedBodies
        self.showsAvatars = showsAvatars
        self.autoScrollsToExpandedMessage = autoScrollsToExpandedMessage
        self.dateTextProvider = dateTextProvider
        self.inviteReconciler = inviteReconciler
        readerFooter = nil
        self.quickReplyFooter = quickReplyFooter
        _revealedMegaThreadExtraCount = State(initialValue: max(0, initialRevealedMegaThreadExtraCount))
        _unfoldAllMegaThreadCards = State(initialValue: initialUnfoldAllMegaThreadCards)
        _aiSummarySession = State(
            initialValue: ThreadAISummarySessionState(
                conversationIdentity: ThreadAISummarySessionState.conversationIdentity(
                    sourceID: sourceID,
                    accountID: backend.account.id,
                    headers: threadHeaders
                )
            )
        )
    }

    // MARK: - Derived state

    /// Whether the reader still shows this conversation. Any of its messages can be the selected one, also one that
    /// arrived after this view was drawn.
    func isInReader() -> Bool {
        guard (navigation.selectedSourceID ?? sourceID) == sourceID else { return false }
        guard let selected = navigation.selectedMessageID else { return true }
        let shown = Set(navigation.selectedThreadHeaders.map(\.id)).union([selected])
        return threadHeaders.contains { shown.contains($0.id) }
    }

    private var threadMessageOrder: MailboxThreadOrder {
        MailboxThreadOrder(rawValue: threadMessageOrderRaw) ?? .oldestFirst
    }

    private var projection: ThreadHeaderProjectionCache.Projection {
        headerCache.project(threadHeaders, order: threadMessageOrder, unreadOnly: showUnreadOnly)
    }

    private var visibleHeaders: [MessageHeader] { projection.visible }
    private var hiddenReadCount: Int { projection.hiddenReadCount }
    private var uniqueParticipants: [Correspondent] { projection.participants }

    private var areAllExpanded: Bool {
        !visibleHeaders.isEmpty && visibleHeaders.allSatisfy { expandedMessageIDs.contains($0.id) }
    }

    private var windowedItems: [ThreadConversationWindowPolicy.Item] {
        ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: visibleHeaders,
            order: threadMessageOrder,
            expandedMessageIDs: expandedMessageIDs,
            selectedMessageID: navigation.selectedMessageID,
            revealedExtraCount: revealedMegaThreadExtraCount,
            unfoldAll: unfoldAllMegaThreadCards
        )
    }

    private var shouldAutoScrollToExpandedMessage: Bool {
        ThreadConversationAccessibilityPolicy.shouldAutoScrollToExpandedMessage(
            autoScrollsToExpandedMessage: autoScrollsToExpandedMessage,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    private var denseChromeDynamicTypeRange: PartialRangeThrough<DynamicTypeSize> {
        MailDenseChromeDynamicType.compactRange
    }

    #if os(macOS)
    /// The width a single message gets, so a thread doesn't change the line length.
    private static let columnWidth: CGFloat = 760
    #else
    private static let columnWidth: CGFloat = 840
    #endif

    /// The left edge of the subject, the notes under it and the cards. On iPhone
    /// it is the edge a single message uses, see `MessageReaderLayoutPolicy`.
    private static let edgePadding: CGFloat = {
        #if os(iOS)
        BrevSpacing.lg
        #else
        BrevSpacing.md
        #endif
    }()

    // MARK: - Body

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Thread subject header
                    if let subject = threadHeaders.last?.subject {
                        Text(subject)
                            .brevFont(.title, desktopSize: 26)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Self.edgePadding)
                        #if os(iOS)
                            .padding(.vertical, BrevSpacing.xs)
                        #else
                            .padding(.top, BrevSpacing.lg)
                            .padding(.bottom, BrevSpacing.sm)
                        #endif
                            .accessibilityAddTraits(.isHeader)
                        #if os(macOS)
                            .dynamicTypeSize(denseChromeDynamicTypeRange)
                        #endif
                    }

                    #if os(iOS)
                    // The phone shows the message count only: the mailbox
                    // address is noise, and the conversation controls live in
                    // the navigation bar's single ••• menu.
                    participantSummary
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.edgePadding)
                        .padding(.bottom, BrevSpacing.xs)
                    #else
                    conversationMetadataRow
                        .dynamicTypeSize(denseChromeDynamicTypeRange)
                    #endif

                    #if os(iOS)
                    RelatedConversationFootnote(horizontalPadding: Self.edgePadding, bottomPadding: BrevSpacing.sm)
                    #endif

                    if let aiSummaryState = aiSummarySession.state {
                        ThreadAISummaryPanel(
                            state: aiSummaryState,
                            onRetry: aiSummaryRetryAction
                        )
                        .padding(.horizontal, Self.edgePadding)
                        .padding(.bottom, BrevSpacing.sm)
                    } else if let proactiveInsight = activeProactiveTriageInsight {
                        ProactiveThreadTriageCard(insight: proactiveInsight)
                            .padding(.horizontal, Self.edgePadding)
                            .padding(.bottom, BrevSpacing.sm)
                    }

                    let items = windowedItems
                    if items.count > ThreadConversationWindowPolicy.megaThreadThreshold {
                        LazyVStack(spacing: 0) {
                            conversationWindowRows(items)
                        }
                    } else {
                        // Normal threads and default-folded mega-threads contain at most
                        // `megaThreadThreshold` rows; `VStack` avoids an iOS 27 `LazyVStack`
                        // culling defect where animating an earlier card's expansion can
                        // drop visible cards below it.
                        VStack(spacing: 0) {
                            conversationWindowRows(items)
                        }
                    }
                    if hiddenReadCount > 0 {
                        hiddenReadMessagesFooter
                    }
                }
                .environment(navigation.translation)
                .padding(.bottom, BrevSpacing.lg)
                .frame(maxWidth: Self.columnWidth)
                // #306 slice 4: the capped column sits centred in a wide reader.
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.leading, readerHingeInsets.leading)
                .padding(.trailing, readerHingeInsets.trailing)
            }
            .scrollContentBackground(.hidden)
            .brevIOSSoftScrollEdge()
            #if os(macOS)
                .scrollClipDisabled()
            #endif
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let quickReplyFooter {
                        quickReplyFooter
                            .frame(maxWidth: Self.columnWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.leading, readerHingeInsets.leading)
                            .padding(.trailing, readerHingeInsets.trailing)
                            .background {
                                ReaderQuickReplyBottomFade()
                            }
                    } else if let readerFooter {
                        readerFooter
                            .padding(.leading, readerHingeInsets.leading)
                            .padding(.trailing, readerHingeInsets.trailing)
                            .background {
                                ReaderQuickReplyBottomFade()
                            }
                    }
                }
            #if os(macOS)
                .modifier(ReaderSingleKeyShortcutModifier { key in
                    let target = visibleHeaders.first { $0.id == navigation.selectedMessageID }
                    return key.performInReader(navigation: navigation, header: target, sourceID: sourceID) { action, header in
                        guard readerCommandAction != nil, cardMenuPresentation(for: header).action(action)?.isEnabled == true,
                              !isCardActionBlocked(action) else { return false }
                        performCardMenuAction(action, for: header)
                        return true
                    }
                })
            #endif
                .onAppear {
                    followUpSettingsRevision &+= 1
                    offlineRetentionRevision &+= 1
                    let defaultID = ThreadConversationExpansionPolicy.expandedID(
                        selectedID: navigation.readerExpansionSelectionID,
                        in: visibleHeaders
                    )
                    if let defaultID {
                        expandedMessageIDs = [defaultID]
                    }
                    if shouldAutoScrollToExpandedMessage, let defaultID {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            animate {
                                scrollToMessage(defaultID, in: proxy)
                            }
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)
                    .receive(on: DispatchQueue.main)) { _ in
                        followUpSettingsRevision &+= 1
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: MessageOfflineRetentionOverrideStore.didChangeNotification
                ).receive(on: DispatchQueue.main)) { _ in
                    offlineRetentionRevision &+= 1
                }
                // Re-initialise when the selected thread changes.
                .onChange(of: conversationIdentity) { _, newIdentity in
                    if aiSummarySession.switchConversation(to: newIdentity) {
                        manualAISummaryTask?.cancel()
                        manualAISummaryTask = nil
                    }
                    loadedPlainTextByMessageID.removeAll()
                    cachedBodyRevision = 0
                    revealedMegaThreadExtraCount = 0
                    unfoldAllMegaThreadCards = false
                    renderPool.clearConversationCaches()
                }
                .onDisappear {
                    manualAISummaryTask?.cancel()
                    manualAISummaryTask = nil
                    aiSummarySession.cancelInFlightRequest()
                }
                .onChange(of: threadHeaders.first?.threadID) { _, newThreadID in
                    guard newThreadID != nil else { return }
                    let defaultID = ThreadConversationExpansionPolicy.expandedID(
                        selectedID: navigation.readerExpansionSelectionID,
                        in: visibleHeaders
                    )
                    animate(.easeInOut(duration: 0.15)) {
                        expandedMessageIDs = defaultID.map { [$0] } ?? []
                    }
                    if shouldAutoScrollToExpandedMessage, let defaultID {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            animate { scrollToMessage(defaultID, in: proxy) }
                        }
                    }
                }
                .onChange(of: projection.ids) { _, visibleIDs in
                    guard !visibleIDs.isEmpty,
                          expandedMessageIDs.isDisjoint(with: visibleIDs)
                    else { return }
                    let defaultID = ThreadConversationExpansionPolicy.expandedID(
                        selectedID: navigation.readerExpansionSelectionID,
                        in: visibleHeaders
                    )
                    animate(.easeInOut(duration: 0.15)) {
                        expandedMessageIDs = defaultID.map { [$0] } ?? []
                    }
                }
                .onChange(of: navigation.translation.target) { _, target in
                    guard let target, let header = visibleHeaders.first(where: { $0.id == target.message }),
                          target == .init(header, sourceID: sourceID, accountID: backend.account.id) else { return }
                    expandedMessageIDs.insert(header.id)
                    scrollToMessage(header.id, in: proxy)
                }
                .onChange(of: navigation.selectedMessageID) { _, _ in
                    guard let expandedID = ThreadConversationExpansionPolicy.expandedID(
                        selectedID: navigation.readerExpansionSelectionID,
                        in: visibleHeaders
                    ) else { return }
                    animate(.easeInOut(duration: 0.15)) {
                        if navigation.readerExpansionSelectionID == nil {
                            expandedMessageIDs = [expandedID]
                        } else {
                            expandedMessageIDs.insert(expandedID)
                        }
                        if shouldAutoScrollToExpandedMessage {
                            scrollToMessage(expandedID, in: proxy)
                        }
                    }
                }
                .onChange(of: aiEnabled) { _, newValue in
                    if !newValue { triageStore?.clearAll() }
                }
                .onChange(of: proactiveOnDeviceTriageEnabled) { _, newValue in
                    if !newValue { triageStore?.clearAll() }
                }
                .task(id: proactiveThreadTriageTaskID) {
                    await refreshProactiveThreadTriageIfEligible()
                }
                .focusedSceneValue(\.mailPrintExportActions, printExportActions)
                .brevViewMessageHandoff(header: activeHandoffHeader, backend: backend)
            #if os(iOS)
                // The single unified thread ••• menu on iOS across both compact
                // and regular widths (#385); `BrevMailRootView.toolbarDetail`
                // delegates the iOS overflow menu here so iPad and unfolded
                // iPhone Duo never stack two "More message actions" menus.
                .toolbar {
                    if CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .iOS) {
                        ToolbarItem(placement: .primaryAction) {
                            threadActionsMenu
                        }
                    }
                }
            #endif
                .alert(String(localized: "Print / Export Failed", bundle: .module), isPresented: printExportErrorBinding) {
                    Button(String(localized: "OK", bundle: .module), role: .cancel) {
                        printExportErrorMessage = nil
                    }
                } message: {
                    Text(printExportErrorMessage ?? "")
                }
            #if os(iOS)
                .sheet(isPresented: Binding(
                    get: { exportShareURL != nil },
                    set: { if !$0 { exportShareURL = nil } }
                )) {
                    if let url = exportShareURL {
                        MailShareSheet(activityItems: [url])
                    }
                }
            #endif
                .alert(String(localized: "Enable AI Thread Summaries?", bundle: .module), isPresented: $showAISummaryConsent) {
                    Button(String(localized: "Enable", bundle: .module)) {
                        aiEnabled = true
                        aiConsentGiven = true
                    }
                    Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                } message: {
                    Text(AIWriterDisclosure.defaultProvider.consentMessage)
                }
        }
    }

    @ViewBuilder
    private func conversationWindowRows(
        _ items: [ThreadConversationWindowPolicy.Item]
    ) -> some View {
        ForEach(items, id: \.windowIdentity) { item in
            switch item {
            case .foldedRange(_, let count):
                ThreadFoldedMessagesBanner(
                    count: count,
                    onRevealMore: {
                        animate(.easeInOut(duration: 0.2)) {
                            if count <= ThreadConversationWindowPolicy.revealStepCount {
                                unfoldAllMegaThreadCards = true
                            } else {
                                revealedMegaThreadExtraCount += ThreadConversationWindowPolicy.revealStepCount
                            }
                        }
                    },
                    onRevealAll: {
                        animate(.easeInOut(duration: 0.2)) {
                            unfoldAllMegaThreadCards = true
                        }
                    }
                )
            case .card(let header):
                ThreadMessageCard(
                    header: header,
                    isExpanded: expandedMessageIDs.contains(header.id),
                    isSelected: navigation.selectedMessageID == header.id,
                    backend: backend,
                    sourceID: sourceID,
                    showsAvatar: showsAvatars,
                    showsPerCardDisplayMenu: showsPerCardDisplayMenu,
                    isWorkBlocked: isWorkBlocked,
                    dateTextOverride: dateTextProvider?(header),
                    initialRenderedBody: preloadedBodies[header.id],
                    renderPool: renderPool,
                    webViewStoreRecycler: activeWebViewStoreRecycler,
                    inviteReconciler: inviteReconciler,
                    isInReader: isInReader,
                    onBodyLoaded: { messageID, rendered in
                        if let plain = rendered.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !plain.isEmpty {
                            loadedPlainTextByMessageID[messageID] = plain
                        }
                        cachedBodyRevision &+= 1
                    }
                ) {
                    animate(.easeInOut(duration: 0.2)) {
                        if expandedMessageIDs.contains(header.id) {
                            expandedMessageIDs.remove(header.id)
                        } else {
                            expandedMessageIDs.insert(header.id)
                        }
                    }
                }
                .id(cardID(for: header))
                // Per-card parity with the single-message reader:
                // deferred in a leaf view so each card's consolidated
                // menu is only built when opened (#269).
                .contextMenu {
                    DeferredThreadCardContextMenu {
                        cardMenuButtons(for: header)
                    }
                }
            }
        }
    }

    private var activeHandoffHeader: MessageHeader? {
        if let selectedID = navigation.selectedMessageID,
           let match = threadHeaders.first(where: { $0.id == selectedID }) {
            return match
        }
        return threadHeaders.last
    }

    private var printExportActions: MailPrintExportActions? {
        guard !threadHeaders.isEmpty else { return nil }
        return MailPrintExportActions(
            print: { printThread() },
            exportPDF: { exportThreadPDF() }
        )
    }

    /// Runs `body` animated unless Reduce Motion is on.
    private func animate<Result>(
        _ animation: Animation? = .default,
        _ body: () throws -> Result
    ) rethrows -> Result {
        try withAnimation(reduceMotion ? nil : animation, body)
    }

    // MARK: - Per-card context menu

    /// The same capability-gated inventory the single-message reader uses
    /// (`MessageCommandPresentation.readerMenu`), so right-click/long-press on
    /// a thread card exposes identical actions — hidden when unsupported,
    /// disabled only when temporarily unavailable.
    func cardMenuPresentation(
        for header: MessageHeader,
        includePrintExportAndWindow: Bool = true
    ) -> MessageContextMenuPresentation {
        let workflowSourceID = sourceID ?? MailSourceID(
            accountID: backend.account.id,
            mailboxID: backend.account.id
        )
        let workflowID = SourceMessageID(sourceID: workflowSourceID, messageID: header.id)
        let state = injectedWorkflowState ?? memoizedLocalWorkflowState()
        let lookup = LocalMessageWorkflowLookup(state: state)
        let projection = memoizedWorkflowProjection(
            sourceID: workflowSourceID,
            state: state,
            including: header
        )
        let moveCandidates = MessageCommandPresentation.moveFolderCandidates(
            from: allFolders,
            currentFolderID: header.folderID
        )
        // Sheet-backed actions use this reader's own root presentation state.
        let canPresentSheets = navigation.presentedSheet == nil
        return MessageCommandPresentation.readerMenu(
            for: header,
            isSnoozed: projection.isSnoozed(workflowID, header: header),
            isDone: lookup.isDone(workflowID),
            isKeptOffline: memoizedIsKeptOffline(workflowID),
            hasNote: lookup.note(for: workflowID) != nil,
            canOpenInNewWindow: includePrintExportAndWindow && canOpenCardInNewWindow,
            canArchive: MailArchiveFolderPolicy.resolve(
                in: allFolders,
                capabilities: backend.capabilities
            ).map { $0.id != header.folderID } ?? false,
            canMove: !moveCandidates.isEmpty,
            canFileLocally: canFileLocally
                && backend.account.id != LocalMailBackend.accountID,
            junkActionTitle: MessageCommandPresentation.junkActionTitle(
                currentFolder: allFolders.first { $0.id == header.folderID },
                capabilities: backend.capabilities,
                folders: allFolders
            ),
            canBlockSender: backend.capabilities.contains(.blockSender),
            canDelete: true,
            canCreateTask: canPresentSheets,
            canCreateRule: canPresentSheets,
            canCreateMeeting: canPresentSheets,
            canAddNote: canPresentSheets,
            canFollowUp: canPresentSheets,
            hasFollowUp: memoizedFollowUpReminderIndex()
                .reminder(for: header.id, sourceID: sourceID) != nil,
            // A docked reply holds the one composer (#302).
            canReply: canPresentSheets && !isWorkBlocked && navigation.inlineReply == nil,
            canPrint: includePrintExportAndWindow,
            canExportPDF: includePrintExportAndWindow,
            canShowProperties: true,
            extendedCapabilities: backend.extendedCapabilities,
            canExportEML: true
        )
    }

    private func memoizedLocalWorkflowState() -> LocalMessageWorkflowState {
        if let cached = menuMemo.workflowState, cached.data == localWorkflowStateData {
            return cached.value
        }
        let decoded = LocalMessageWorkflowStateStorage.decode(localWorkflowStateData) ?? .defaults
        menuMemo.workflowState = (localWorkflowStateData, decoded)
        return decoded
    }

    private func memoizedWorkflowProjection(
        sourceID: MailSourceID,
        state: LocalMessageWorkflowState,
        including header: MessageHeader
    ) -> LocalMessageWorkflowConversationProjection {
        let headerInThread = threadHeaders.contains { $0.id == header.id }
        if headerInThread,
           let cached = menuMemo.workflowProjection,
           cached.sourceID == sourceID,
           cached.state == state,
           cached.headers.sharesRetainedBuffer(with: threadHeaders) {
            return cached.value
        }
        let candidateHeaders = headerInThread ? threadHeaders : (threadHeaders + [header])
        let built = LocalMessageWorkflowConversationProjection(
            candidates: candidateHeaders.map {
                LocalMessageWorkflowCandidate(sourceID: sourceID, header: $0)
            },
            state: state
        )
        if headerInThread {
            menuMemo.workflowProjection = (sourceID, threadHeaders, state, built)
        }
        return built
    }

    private func memoizedFollowUpReminderIndex() -> FollowUpReminderIndex {
        if let cached = menuMemo.followUpIndex, cached.revision == followUpSettingsRevision {
            return cached.value
        }
        let index = FollowUpReminderIndex(settings: FollowUpSettings.load())
        menuMemo.followUpIndex = (followUpSettingsRevision, index)
        return index
    }

    private func memoizedIsKeptOffline(_ workflowID: SourceMessageID) -> Bool {
        if menuMemo.offlineRetentionRevision != offlineRetentionRevision {
            menuMemo.offlineRetentionRevision = offlineRetentionRevision
            menuMemo.offlineRetentionByID.removeAll(keepingCapacity: true)
        }
        if let cached = menuMemo.offlineRetentionByID[workflowID] {
            return cached
        }
        let kept = MessageOfflineRetentionOverrideStore().isKeptOffline(workflowID)
        menuMemo.offlineRetentionByID[workflowID] = kept
        return kept
    }

    /// "Open in New Window" on a card: never offered on iPhone/compact (the
    /// bus would just re-show the in-place reader); macOS always can, and
    /// iPad only at regular width where a detached scene exists (ADR-0033).
    private var canOpenCardInNewWindow: Bool {
        #if os(iOS)
        return MailDetachWindowPolicy.shouldDetach(
            idiom: UIDevice.current.userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        )
        #else
        return true
        #endif
    }

    @ViewBuilder
    private func cardMenuButtons(
        for header: MessageHeader,
        includePrintExportAndWindow: Bool = true
    ) -> some View {
        CopyMessageLinkButton(header: header, accountID: backend.account.id, sourceID: sourceID)
        TranslateMessageButton(
            selection: navigation.translation, target: .init(header, sourceID: sourceID, accountID: backend.account.id)
        )
        let menu = cardMenuPresentation(
            for: header,
            includePrintExportAndWindow: includePrintExportAndWindow
        )
        ForEach(menu.sections.indices, id: \.self) { sectionIndex in
            if sectionIndex > 0 {
                Divider()
            }
            ForEach(menu.sections[sectionIndex].actions, id: \.action) { presentation in
                cardMenuButton(presentation, for: header)
            }
        }
    }

    @ViewBuilder
    private func cardMenuButton(
        _ presentation: MessageContextMenuActionPresentation,
        for header: MessageHeader
    ) -> some View {
        if presentation.role == .destructive {
            Button(role: .destructive) {
                performCardMenuAction(presentation.action, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled || isCardActionBlocked(presentation.action))
        } else {
            Button {
                performCardMenuAction(presentation.action, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled || isCardActionBlocked(presentation.action))
        }
    }

    /// Mutation-style commands respect the work blocker; local/presentation
    /// actions (sheets, print, window open) do not — same split as the reader.
    private func isCardActionBlocked(_ action: MessageContextMenuAction) -> Bool {
        switch action {
        case .toggleRead, .toggleFlag, .toggleSnooze, .toggleDone, .archive,
             .move, .copyToFolder, .copyToLocalFolder, .moveToLocalFolder,
             .setJunk, .blockSender, .delete, .downloadOffline:
            return isWorkBlocked
        case .openInNewWindow, .select, .pinToTop, .reply, .replyAll, .forward,
             .print, .exportPDF, .saveAs, .createMeeting, .createTask,
             .createRule, .addNote, .followUp, .properties, .showHeaders,
             .viewSource:
            return false
        }
    }

    /// Print/PDF run locally; other commands use this conversation's owner.
    private func performCardMenuAction(
        _ action: MessageContextMenuAction,
        for header: MessageHeader
    ) {
        switch action {
        case .print:
            printCardMessage(header)
        case .exportPDF:
            exportCardPDF(header)
        case .saveAs:
            // #79: iOS exports the .eml locally through the share sheet;
            // macOS keeps routing to the root save panel.
            #if os(iOS)
            exportCardEML(header)
            #else
            if let command = DetachedMessageCommand(menuAction: action) {
                readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
            }
            #endif
        default:
            if let command = DetachedMessageCommand(menuAction: action) {
                readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
            }
        }
    }

    private func printCardMessage(_ header: MessageHeader) {
        Task { @MainActor in
            do {
                let messageBody = try await body(for: header.id)
                #if os(macOS)
                MessagePrintExportRenderer.presentPrintPanel(header: header, body: messageBody)
                #elseif os(iOS)
                MailPrintController.presentPrint(
                    messages: [(header, messageBody)],
                    jobName: header.subject
                )
                #endif
            } catch {
                printExportErrorMessage = String(localized: "Print failed: \(error.localizedDescription)", bundle: .module)
            }
        }
    }

    private func exportCardPDF(_ header: MessageHeader) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Message as PDF", bundle: .module)
        panel.nameFieldStringValue = "\(cardPDFBaseName(for: header)).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                let messageBody = try await body(for: header.id)
                try MessagePrintExportRenderer.exportPDF(header: header, body: messageBody, to: url)
            } catch {
                printExportErrorMessage = String(localized: "PDF export failed: \(error.localizedDescription)", bundle: .module)
            }
        }
        #elseif os(iOS)
        Task { @MainActor in
            do {
                let messageBody = try await body(for: header.id)
                let url = try MailPrintController.exportPDF(
                    messages: [(header, messageBody)],
                    fileName: cardPDFBaseName(for: header)
                )
                exportShareURL = url
            } catch {
                printExportErrorMessage = String(localized: "PDF export failed: \(error.localizedDescription)", bundle: .module)
            }
        }
        #endif
    }

    /// iOS Save As on a card: fetch the raw bytes, write a temp .eml, and
    /// hand it to the share sheet (#79).
    #if os(iOS)
    private func exportCardEML(_ header: MessageHeader) {
        Task { @MainActor in
            do {
                let rawMessageData: Data
                if let sourceID {
                    rawMessageData = try await backend.rawMessageData(
                        for: header.id,
                        sourceID: sourceID
                    )
                } else {
                    rawMessageData = try await backend.rawMessageData(for: header.id)
                }
                exportShareURL = try MessageEMLExport.writeToTemporaryFile(
                    header: header,
                    rawMessageData: rawMessageData
                )
            } catch {
                printExportErrorMessage = String(localized: "EML export failed: \(error.localizedDescription)", bundle: .module)
            }
        }
    }
    #endif

    private func cardPDFBaseName(for header: MessageHeader) -> String {
        let fallback = header.subject.isEmpty ? String(localized: "message", bundle: .module) : header.subject
        let invalid = CharacterSet(charactersIn: ":/\\?%*|\"<>")
        return fallback.components(separatedBy: invalid).joined(separator: "_")
    }

    private var printExportErrorBinding: Binding<Bool> {
        Binding(
            get: { printExportErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    printExportErrorMessage = nil
                }
            }
        )
    }

    private func printThread() {
        Task { @MainActor in
            let messages = await printableThreadMessages()
            #if os(macOS)
            MessagePrintExportRenderer.presentPrintPanel(messages: messages)
            #elseif os(iOS)
            MailPrintController.presentPrint(messages: messages, jobName: threadJobName)
            #endif
        }
    }

    private func exportThreadPDF() {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Thread as PDF", bundle: .module)
        panel.nameFieldStringValue = pdfFilename
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                let messages = await printableThreadMessages()
                try MessagePrintExportRenderer.exportPDF(messages: messages, to: url)
            } catch {
                printExportErrorMessage = String(localized: "PDF export failed: \(error.localizedDescription)", bundle: .module)
            }
        }
        #elseif os(iOS)
        Task { @MainActor in
            do {
                let messages = await printableThreadMessages()
                let url = try MailPrintController.exportPDF(messages: messages, fileName: pdfBaseName)
                exportShareURL = url
            } catch {
                printExportErrorMessage = String(localized: "PDF export failed: \(error.localizedDescription)", bundle: .module)
            }
        }
        #endif
    }

    private var threadJobName: String {
        let subject = threadHeaders.last?.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject?.isEmpty == false ? subject ?? "Thread" : "Thread"
    }

    /// Sanitized base filename without the `.pdf` extension.
    private var pdfBaseName: String {
        threadJobName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    /// Full filename including `.pdf` extension, used for the macOS save panel.
    private var pdfFilename: String {
        "\(pdfBaseName).pdf"
    }

    private func printableThreadMessages() async -> [(header: MessageHeader, body: MessageBody?)] {
        await MailConcurrentWork.map(threadHeaders) { header in
            let body: MessageBody?
            do {
                if let sourceID {
                    body = try await backend.body(for: header.id, sourceID: sourceID)
                } else {
                    body = try await backend.body(for: header.id)
                }
            } catch {
                body = nil
            }
            return (header: header, body: body)
        }
    }

    private func summarizeThread(with aiBackend: any AIBackend) async {
        guard ThreadAISummaryAvailability.disabledReason(in: aiSummaryAvailabilityState) == nil else {
            return
        }
        let budget = aiBackend.contextBudget ?? .standard
        let includedHeaders = ThreadAISummaryContextBuilder.includedHeaders(
            from: threadHeaders,
            maxMessages: budget.maxSourceMessages
        )
        let request = ThreadAISummaryRequest(
            threadID: threadHeaders.last?.threadID,
            messageIDs: includedHeaders.map(\.id)
        )
        aiSummarySession.beginRequest(request, providerLabel: aiBackend.transparencyLabel)

        do {
            var bodies: [MessageHeader.ID: MessageBody] = [:]
            for header in includedHeaders {
                try Task.checkCancellation()
                guard aiSummarySession.isActive(request) else {
                    return
                }
                let loaded = try await body(for: header.id)
                let rendered = await bodyRenderer.render(loaded)
                bodies[header.id] = MessageBody(
                    messageID: loaded.messageID,
                    html: rendered.html,
                    plainText: rendered.plainText,
                    attachments: rendered.attachments,
                    listUnsubscribe: loaded.listUnsubscribe
                )
            }
            guard !Task.isCancelled, aiSummarySession.isActive(request) else {
                return
            }
            guard let calendarContext = await buildThreadCalendarSummaryContext(
                headers: includedHeaders,
                bodies: bodies,
                aiBackend: aiBackend,
                request: request
            ) else {
                return
            }
            guard !Task.isCancelled,
                  aiSummarySession.isActive(request),
                  aiEnabled,
                  aiConsentGiven,
                  AIWriterSettings.load(from: .standard).isAvailable
            else {
                if aiSummarySession.isActive(request) {
                    aiSummarySession.cancelRequest(request)
                }
                return
            }
            guard let context = ThreadAISummaryContextBuilder.context(
                headers: threadHeaders,
                bodies: bodies,
                calendarContext: calendarContext.isEmpty ? nil : calendarContext,
                maxMessages: budget.maxSourceMessages,
                maxCharacters: budget.maxTotalContextBytes,
                maxUTF8Bytes: budget.maxTotalContextBytes
            ) else {
                aiSummarySession.finishRequest(
                    request,
                    state: .failure(
                        message: "Couldn't summarize this thread.",
                        providerLabel: aiBackend.transparencyLabel
                    )
                )
                return
            }
            try Task.checkCancellation()
            let response = try await aiBackend.generateReply(
                to: context.messages,
                instruction: context.instruction
            )
            aiSummarySession.finishRequest(
                request,
                state: .success(ThreadAISummaryPresentation.make(
                    responseText: response.text,
                    providerLabel: aiBackend.transparencyLabel,
                    wasTruncated: context.wasTruncated
                ))
            )
        } catch is CancellationError {
            aiSummarySession.cancelRequest(request)
        } catch {
            aiSummarySession.finishRequest(
                request,
                state: .failure(
                    message: ThreadAISummaryErrorPresentation.message(for: error),
                    providerLabel: aiBackend.transparencyLabel
                )
            )
        }
    }

    private func buildThreadCalendarSummaryContext(
        headers: [MessageHeader],
        bodies: [MessageHeader.ID: MessageBody],
        aiBackend: any AIBackend,
        request: ThreadAISummaryRequest
    ) async -> ThreadCalendarSummaryContext? {
        let isExternalSession = aiBackend.capabilities.contains(.externalAgentSession)
        let accountID = backend.account.id
        return await ThreadCalendarSummaryContext.loadWithConsentRevalidation(
            headers: headers,
            bodies: bodies,
            userEmail: backend.account.emailAddress,
            isCalendarConsentAllowed: {
                let aiSettings = AIWriterSettings.load(from: .standard)
                guard aiSettings.isThreadSummaryCalendarContextAvailable else {
                    return false
                }
                if isExternalSession {
                    let access = AgentAccessSettings.load(from: .standard)
                    return access.isEnabled
                        && access.isAccountEnabled(accountID)
                        && access.canReadCalendarAndTasks
                }
                return true
            },
            isRequestStillActive: { aiSummarySession.isActive(request) },
            snapshotProvider: calendarSnapshotProvider,
            sourceID: sourceID
        )
    }

    private func body(for messageID: String) async throws -> MessageBody {
        if let sourceID {
            return try await backend.body(for: messageID, sourceID: sourceID)
        }
        return try await backend.body(for: messageID)
    }

    // MARK: - Conversation metadata

    private var conversationMetadataRow: some View {
        HStack(spacing: BrevSpacing.xs) {
            #if os(macOS)
            // #306 slice 4: who is talking, a message-count chip, and the
            // thread summary one click away instead of inside the ••• menu.
            if let participants = ThreadConversationHeaderPresentation.participantLine(uniqueParticipants) {
                Text(verbatim: participants)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            messageCountChip
            if shouldShowAISummaryMenu {
                inlineSummarizeButton
            }
            Spacer(minLength: BrevSpacing.sm)
            threadActionsMenu
            #else
            Text(verbatim: mailboxLabel ?? backend.account.emailAddress)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(verbatim: "·")
                .brevFont(.footnote)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)

            participantSummary

            Spacer(minLength: BrevSpacing.sm)

            threadActionsMenu
            #endif
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.bottom, BrevSpacing.sm)
    }

    private var threadActionsMenu: some View {
        Menu {
            #if os(iOS)
            if let relatedConversation {
                RelatedConversationReaderMenuSection(controller: relatedConversation)
            }
            // iPhone/iPad thread overflow: surface the same capability-gated
            // inventory acting on the thread's latest (or active) message,
            // omitting Print/PDF/Open-in-New-Window because
            // `threadPrintExportMenuItems` renders those once below.
            if let target = activeHandoffHeader ?? threadHeaders.last {
                if isPushedPhoneReader {
                    pushedReaderMenu(for: target)
                } else {
                    cardMenuButtons(for: target, includePrintExportAndWindow: false)
                    Divider()
                }
            }
            if !isPushedPhoneReader {
                threadControlMenuItems
                Divider()
                threadPrintExportMenuItems
                if let askAIAction {
                    Divider()
                    ReaderAskAIMenuButton(action: askAIAction)
                }
            }
            #else
            threadControlMenuItems
            #endif
        } label: {
            #if os(iOS)
            Label(String(localized: "More message actions", bundle: .module), systemImage: "ellipsis.circle")
            #else
            Label(String(localized: "Conversation controls", bundle: .module), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .foregroundStyle(theme.textSecondary.color)
            #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .accessibilityLabel(String(localized: "Conversation controls", bundle: .module))
        #else
        .accessibilityLabel(String(localized: "More message actions", bundle: .module))
        #endif
    }

    @ViewBuilder
    private var threadControlMenuItems: some View {
        if shouldShowAISummaryMenu {
            aiSummaryMenuItems
            Divider()
        }
        threadDisplayMenuItems
    }

    private var threadDisplayMenuItems: some View {
        Group {
            Button {
                animate(.easeInOut(duration: 0.2)) {
                    showUnreadOnly.toggle()
                }
            } label: {
                Label(
                    showUnreadOnly
                        ? String(localized: "Show All", bundle: .module)
                        : String(localized: "Unread only", bundle: .module),
                    systemImage: showUnreadOnly ? "envelope.open" : "envelope.badge"
                )
            }

            Button {
                animate(.easeInOut(duration: 0.2)) {
                    if areAllExpanded {
                        expandedMessageIDs.removeAll()
                        unfoldAllMegaThreadCards = false
                        revealedMegaThreadExtraCount = 0
                    } else {
                        unfoldAllMegaThreadCards = true
                        expandedMessageIDs = Set(projection.ids)
                    }
                }
            } label: {
                Label(
                    areAllExpanded
                        ? String(localized: "Collapse All", bundle: .module)
                        : String(localized: "Expand All", bundle: .module),
                    systemImage: areAllExpanded ? "chevron.up.2" : "chevron.down.2"
                )
            }
            .disabled(visibleHeaders.isEmpty)
        }
    }

    #if os(iOS)
    private func pushedReaderMenu(for header: MessageHeader) -> some View {
        PushedReaderMenu(
            menu: MessageCommandPresentation.pushedReaderMenu(
                cardMenuPresentation(for: header, includePrintExportAndWindow: false)
            )
        ) { action in
            cardMenuButton(action, for: header)
        } assist: {
            if shouldShowAISummaryMenu {
                aiSummaryMenuItems
            }
            if let askAIAction {
                ReaderAskAIMenuButton(action: askAIAction)
            }
            TranslateMessageButton(
                selection: navigation.translation,
                target: .init(header, sourceID: sourceID, accountID: backend.account.id)
            )
        } extras: {
            threadDisplayMenuItems
            Divider()
            CopyMessageLinkButton(header: header, accountID: backend.account.id, sourceID: sourceID)
            threadPrintExportMenuItems
        }
    }

    @ViewBuilder
    private var threadPrintExportMenuItems: some View {
        Group {
            Button(action: printThread) {
                Label(String(localized: "Print…", bundle: .module), systemImage: "printer")
            }
            Button(action: exportThreadPDF) {
                Label(String(localized: "Export as PDF…", bundle: .module), systemImage: "doc.richtext")
            }
            // A detached reader addresses the selected/expanded message, not
            // an arbitrary member of the conversation (ADR-0033).
            if canOpenCardInNewWindow,
               let messageID = ThreadConversationExpansionPolicy.expandedID(
                   selectedID: navigation.readerExpansionSelectionID, in: threadHeaders
               ),
               let header = threadHeaders.first(where: { $0.id == messageID }) {
                Button {
                    readerCommandAction?(.init(command: .openInNewWindow, header: header, sourceID: sourceID))
                } label: {
                    Label(String(localized: "Open in New Window", bundle: .module), systemImage: "macwindow.on.rectangle")
                }
            }
        }
        .disabled(threadHeaders.isEmpty)
    }
    #endif

    @ViewBuilder
    private var aiSummaryMenuItems: some View {
        if let reason = ThreadAISummaryAvailability.disabledReason(in: aiSummaryAvailabilityState) {
            if reason == .notEnabled || reason == .consentRequired {
                Button(String(localized: "Enable AI...", bundle: .module)) {
                    showAISummaryConsent = true
                }
                Text(AIWriterDisclosure.defaultProvider.transparencyLabel)
            } else {
                Label(reason.title, systemImage: "exclamationmark.triangle")
            }
        } else if let aiBackend {
            Button {
                startManualThreadSummary(with: aiBackend)
            } label: {
                Label(String(localized: "Summarize Thread", bundle: .module), systemImage: "wand.and.stars")
            }
            .disabled(aiSummaryMenuDisabled)
            Text(aiBackend.transparencyLabel)
        }
    }

    private var aiSummaryMenuDisabled: Bool {
        aiSummarySession.state?.isLoading == true
    }

    private var showsPerCardDisplayMenu: Bool {
        #if os(iOS)
        visibleHeaders.count > 1
        #else
        true
        #endif
    }

    private var shouldShowAISummaryMenu: Bool {
        aiBackend != nil || aiEnabled || aiConsentGiven
    }

    private var aiSummaryAvailabilityState: ThreadAISummaryAvailabilityState {
        ThreadAISummaryAvailabilityState(
            settings: AIWriterSettings(
                isEnabled: aiEnabled,
                consentGiven: aiConsentGiven,
                proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled
            ),
            hasProviderBackend: aiBackend != nil,
            isBusy: isWorkBlocked,
            hasActiveRequest: aiSummarySession.activeRequest != nil,
            messageCount: threadHeaders.count
        )
    }

    private var conversationIdentity: String {
        ThreadAISummarySessionState.conversationIdentity(
            sourceID: sourceID,
            accountID: backend.account.id,
            headers: threadHeaders
        )
    }

    private func startManualThreadSummary(with aiBackend: any AIBackend) {
        manualAISummaryTask?.cancel()
        manualAISummaryTask = Task {
            await summarizeThread(with: aiBackend)
        }
    }

    private var eligibleProactiveHeaders: [MessageHeader] {
        OnDeviceThreadTriageStore.eligibleHeaders(
            from: threadHeaders,
            folder: nil,
            allFolders: allFolders
        )
    }

    private var proactiveTriageSettings: AIWriterSettings {
        AIWriterSettings(
            isEnabled: aiEnabled,
            consentGiven: aiConsentGiven,
            proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled
        )
    }

    // A saved draft can change in place. Always include the message ID so
    // siblings in the lazy stack never share a cached body or scroll target.
    struct CardID: Hashable {
        let messageID: MessageHeader.ID
        let draftRevision: Int?
    }

    func cardID(for header: MessageHeader) -> CardID {
        let isLiveDraft = preloadedBodies[header.id] == nil
            && allFolders.first(where: { $0.id == header.folderID })?.role == .drafts
        return CardID(messageID: header.id, draftRevision: isLiveDraft ? navigation.reloadRequestID : nil)
    }

    private func scrollToMessage(_ id: MessageHeader.ID, in proxy: ScrollViewProxy) {
        guard let header = visibleHeaders.first(where: { $0.id == id }) else { return }
        proxy.scrollTo(cardID(for: header), anchor: .top)
    }

    private var proactiveThreadTriageTaskID: String {
        let fingerprint = OnDeviceThreadTriageStore.headerFingerprint(for: eligibleProactiveHeaders)
        return "\(backend.account.id)|\(aiEnabled)|\(aiConsentGiven)|\(proactiveOnDeviceTriageEnabled)|\(aiBackend?.identifier ?? "")|\(fingerprint)|\(cachedBodyRevision)"
    }

    private var activeProactiveTriageInsight: ThreadTriageInsight? {
        let eligible = eligibleProactiveHeaders
        let ordered = OnDeviceThreadTriageStore.sortedChronologically(eligible)
        guard proactiveTriageSettings.isProactiveOnDeviceTriageAvailable,
              let aiBackend,
              aiBackend.isOnDeviceZeroNetwork,
              let latest = ordered.last
        else { return nil }
        if let initialProactiveTriageInsight {
            return initialProactiveTriageInsight
        }
        guard let triageStore else { return nil }
        let key = OnDeviceThreadTriageStore.cacheKey(accountID: backend.account.id, header: latest)
        let headerFP = OnDeviceThreadTriageStore.headerFingerprint(forOrderedHeaders: ordered)
        return triageStore.cachedInsight(for: key, matchingHeaderFingerprint: headerFP)
    }

    private func refreshProactiveThreadTriageIfEligible() async {
        guard initialProactiveTriageInsight == nil, let triageStore else { return }
        let settings = proactiveTriageSettings
        guard settings.isProactiveOnDeviceTriageAvailable else {
            triageStore.clearAll()
            return
        }
        guard let aiBackend, aiBackend.isOnDeviceZeroNetwork else { return }
        var preloadedPlain = preloadedBodies.compactMapValues(\.plainText)
        for (messageID, plain) in loadedPlainTextByMessageID {
            preloadedPlain[messageID] = plain
        }
        _ = await triageStore.triageIfEligible(
            accountID: backend.account.id,
            headers: threadHeaders,
            folder: nil,
            allFolders: allFolders,
            settings: settings,
            backend: aiBackend,
            cachedBodyProvider: backend.extensionService(CachedMessageBodyProviding.self),
            preloadedPlainTextByID: preloadedPlain,
            sourceID: sourceID
        )
    }

    /// Retry affordance for a failed thread summary: offered only when the
    /// failure is transient and the summary request can actually run again
    /// (provider present, consent/settings OK, no work or request in flight).
    private var aiSummaryRetryAction: (() -> Void)? {
        guard case .failure = aiSummarySession.state,
              let aiBackend,
              ThreadAISummaryAvailability.disabledReason(in: aiSummaryAvailabilityState) == nil
        else { return nil }
        return { startManualThreadSummary(with: aiBackend) }
    }

    // MARK: - Participant summary

    private var participantSummary: some View {
        Text("\(threadHeaders.count) messages", bundle: .module)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .accessibilityLabel(String(
                localized: "\(threadHeaders.count) messages from \(uniqueParticipants.count) participants",
                bundle: .module
            ))
    }

    #if os(macOS)
    /// The message count as a small chip; VoiceOver reads the participant total too.
    private var messageCountChip: some View {
        participantSummary
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, BrevSpacing.xs)
            .padding(.vertical, BrevSpacing.xxs)
            .background(Capsule().fill(theme.bgSecondary.color))
            .overlay(Capsule().stroke(theme.border.color, lineWidth: 0.5))
    }

    /// Runs the same summary as the menu's "Summarize Thread"; before AI is
    /// enabled it opens the consent sheet instead.
    private var inlineSummarizeButton: some View {
        let reason = ThreadAISummaryAvailability.disabledReason(in: aiSummaryAvailabilityState)
        let needsConsent = reason == .notEnabled || reason == .consentRequired
        return Button {
            if needsConsent {
                showAISummaryConsent = true
            } else if let aiBackend {
                startManualThreadSummary(with: aiBackend)
            }
        } label: {
            Label(String(localized: "Summarize", bundle: .module), systemImage: "wand.and.stars")
                .labelStyle(.titleAndIcon)
                .brevFont(.footnote)
                .foregroundStyle(theme.accent.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.borderless)
        .disabled(!needsConsent && (reason != nil || aiSummaryMenuDisabled))
        .help(aiBackend?.transparencyLabel ?? AIWriterDisclosure.defaultProvider.transparencyLabel)
        .accessibilityLabel(String(localized: "Summarize Thread", bundle: .module))
    }
    #endif

    // MARK: - Hidden read messages footer

    @ViewBuilder
    private var hiddenReadMessagesFooter: some View {
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "envelope.open")
                .foregroundStyle(theme.textTertiary.color)
                .font(.system(size: 12))
            Text("\(hiddenReadCount) hidden read messages", bundle: .module)
                .brevFont(.footnote)
                .foregroundStyle(theme.textTertiary.color)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }
}

struct ThreadAISummaryPanel: View {
    @Environment(\.brevTheme) private var theme
    let state: ThreadAISummaryState
    /// Non-nil when the failure is retryable — shown as a Retry button.
    var onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(theme.accent.color)
                Text("Thread summary", bundle: .module)
                    .brevFont(.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                if case .loading = state {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            switch state {
            case .loading(let providerLabel):
                Text(providerLabel)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            case .success(let presentation):
                ThreadAISummarySection(title: "Summary", bullets: presentation.summaryBullets)
                if !presentation.nextActions.isEmpty {
                    ThreadAISummarySection(title: "Next actions", bullets: presentation.nextActions)
                }
                if let contextNote = presentation.contextNote {
                    Text(contextNote)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textTertiary.color)
                }
                Text(presentation.providerLabel)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            case .failure(let message, let providerLabel):
                Text(message)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.danger.color)
                if let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        Label(String(localized: "Retry", bundle: .module), systemImage: "arrow.clockwise")
                        #if os(iOS)
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        #endif
                    }
                    .brevFont(.footnote)
                    .foregroundStyle(theme.accent.color)
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Retry thread summary", bundle: .module))
                }
                Text(providerLabel)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous))
    }
}

private struct ThreadAISummarySection: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    let bullets: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text(title)
                .brevFont(.footnote)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary.color)
            ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                    Text(verbatim: "•")
                        .foregroundStyle(theme.textTertiary.color)
                    Text(bullet)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Reuses the header projection when expanding a body or updating reader controls.
final class ThreadHeaderProjectionCache {
    struct Projection {
        let visible: [MessageHeader]
        let ids: [MessageHeader.ID]
        let hiddenReadCount: Int
        let participants: [Correspondent]
    }

    private var headers: [MessageHeader] = []
    private var order: MailboxThreadOrder?
    private var unreadOnly = false
    private var cached: Projection?

    func project(_ input: [MessageHeader], order: MailboxThreadOrder, unreadOnly: Bool) -> Projection {
        if let cached, self.order == order, self.unreadOnly == unreadOnly, headers.sharesRetainedBuffer(with: input) {
            return cached
        }
        var visible = unreadOnly ? input.filter { !$0.isRead } : input
        if order == .newestFirst { visible.reverse() }
        var seen = Set<String>()
        let participants = input.compactMap { seen.insert($0.from.email).inserted ? $0.from : nil }
        let result = Projection(visible: visible, ids: visible.map(\.id),
                                hiddenReadCount: input.count - visible.count, participants: participants)
        headers = input
        self.order = order
        self.unreadOnly = unreadOnly
        cached = result
        return result
    }
}
