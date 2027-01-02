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
import Foundation
import SwiftUI
import UserNotifications

private struct LocalMessageWorkflowReaderStateKey: EnvironmentKey {
    static let defaultValue: LocalMessageWorkflowState? = nil
}

extension EnvironmentValues {
    var localMessageWorkflowReaderState: LocalMessageWorkflowState? {
        get { self[LocalMessageWorkflowReaderStateKey.self] }
        set { self[LocalMessageWorkflowReaderStateKey.self] = newValue }
    }
}

#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

/// Header plus source scope for a reader owned reader action that still needs
/// an in-scene confirmation UI (snooze picker sheet, block-sender alert).
private struct DetachedReaderActionTarget: Equatable, Identifiable {
    let header: MessageHeader
    let sourceID: MailSourceID?

    var id: String { header.id }
}

private struct MailFolderActionTarget: Equatable {
    let folder: Folder
    let sourceID: MailSourceID?
    /// What goes when the folder is deleted.
    var deletion = FolderDeletion.folderAndMail
}

private enum MailRootImportError: LocalizedError {
    case importingUnsupported
    case emptySource(String)

    var errorDescription: String? {
        switch self {
        case .importingUnsupported:
            String(localized: "Mail can't be imported into this account.", bundle: .module)
        case .emptySource(let name):
            String(localized: "No messages were found in \(name).", bundle: .module)
        }
    }
}

private enum MailFolderNamePrompt: Equatable {
    case createSubfolder(MailFolderActionTarget, isLabel: Bool)
    /// Top-level folder (or label, for `.foldersAreLabels` accounts) in a server account.
    case createFolder(sourceID: MailSourceID?, accountName: String, isLabel: Bool)
    case renameFolder(MailFolderActionTarget, isLabel: Bool)
    case setLocalName(MailFolderActionTarget)
    case createLocalFolder

    var title: String {
        switch self {
        case .createSubfolder(_, let isLabel): return FolderSidebarPresentation.subfolderPromptTitle(isLabel: isLabel)
        case .createFolder(_, _, let isLabel): return FolderSidebarPresentation.newFolderPromptTitle(isLabel: isLabel)
        case .renameFolder(_, let isLabel): return FolderSidebarPresentation.renameFolderTitle(isLabel: isLabel)
        case .setLocalName: return String(localized: "setLocalName.action", bundle: .module)
        case .createLocalFolder: return String(localized: "newLocalFolder.action", bundle: .module)
        }
    }

    var actionTitle: String {
        switch self {
        case .createSubfolder, .createFolder: return String(localized: "Create", bundle: .module)
        case .renameFolder: return String(localized: "Rename", bundle: .module)
        case .setLocalName: return String(localized: "Save", bundle: .module)
        case .createLocalFolder: return String(localized: "Create", bundle: .module)
        }
    }

    var textFieldTitle: String {
        switch self {
        case .createSubfolder, .createFolder: return String(localized: "Name", bundle: .module)
        case .renameFolder: return String(localized: "New name", bundle: .module)
        case .setLocalName: return String(localized: "Local name", bundle: .module)
        case .createLocalFolder: return String(localized: "Name", bundle: .module)
        }
    }

    var message: String {
        switch self {
        case .createSubfolder(let target, let isLabel):
            return isLabel
                ? String(localized: "Parent label: \(target.folder.name)", bundle: .module)
                : String(localized: "Parent folder: \(target.folder.name)", bundle: .module)
        case .createFolder(_, let accountName, _):
            return String(localized: "Account: \(accountName)", bundle: .module)
        case .renameFolder(let target, let isLabel):
            return isLabel
                ? String(localized: "Label: \(target.folder.name)", bundle: .module)
                : String(localized: "Folder: \(target.folder.name)", bundle: .module)
        case .setLocalName(let target):
            return String(
                localized: "A local name only changes how “\(target.folder.name)” appears in Brev. The server folder is untouched.",
                bundle: .module
            )
        case .createLocalFolder:
            return String(
                localized: "Local folders are stored on this device only and are never synced to a server.",
                bundle: .module
            )
        }
    }
}

private enum MailFolderConfirmation: Equatable {
    case deleteFolder(MailFolderActionTarget)
    case flushFolder(MailFolderActionTarget)

    var title: String {
        switch self {
        case .deleteFolder(let target):
            return String(localized: "Delete “\(target.folder.name)”?", bundle: .module)
        case .flushFolder(let target):
            return target.folder.role == .spam
                ? String(localized: "folder.emptySpam.title", defaultValue: "Empty Spam?", bundle: .module)
                : String(localized: "folder.emptyTrash.title", defaultValue: "Empty Trash?", bundle: .module)
        }
    }

    var actionTitle: String {
        switch self {
        case .deleteFolder: return String(localized: "Delete", bundle: .module)
        case .flushFolder(let target):
            return target.folder.role == .spam
                ? String(localized: "Empty Spam", bundle: .module)
                : String(localized: "Empty Trash", bundle: .module)
        }
    }

    var message: String {
        switch self {
        case .deleteFolder(let target):
            return target.deletion.message
        case .flushFolder:
            return String(localized: "The messages are deleted for good. This cannot be undone.", bundle: .module)
        }
    }
}

private struct MailExternalInputConsumerModifier: ViewModifier {
    let pendingComposePrefill: Binding<ComposePrefill?>?
    let pendingNotificationRoute: Binding<NotificationMailRoute?>?
    /// Whether the view can present the composer right now. A prefill
    /// arriving while a folder load or sheet is in flight stays pending;
    /// watching this flag retries it once the busy state settles.
    let canPresentCompose: Bool
    let onComposePrefill: (ComposePrefill?) -> Void
    let onNotificationRoute: (NotificationMailRoute?) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: pendingComposePrefill?.wrappedValue) { _, prefill in
                onComposePrefill(prefill)
            }
            .onChange(of: canPresentCompose) { _, canPresent in
                if canPresent {
                    onComposePrefill(pendingComposePrefill?.wrappedValue)
                }
            }
            .onChange(of: pendingNotificationRoute?.wrappedValue) { _, route in
                onNotificationRoute(route)
            }
            .onAppear {
                onComposePrefill(pendingComposePrefill?.wrappedValue)
                onNotificationRoute(pendingNotificationRoute?.wrappedValue)
            }
    }
}

/// Top-level mail view. Apps mount this inside their scene.
///
/// Layout is platform-adaptive:
/// - macOS: three-column split or sidebar plus bottom reading pane.
/// - iOS: stacked `NavigationSplitView` with a compact-width reader presentation.
///
/// Theme is read from the environment — the parent scene is
/// responsible for `.brevTheme(_:)`. This view exposes the theme
/// picker as an `onChangeTheme` closure so the parent owns the
/// `@State` for the active theme.
#if os(macOS)
private final class ReaderPaneWidthSettleTaskBox {
    let windowOpened = ContinuousClock.now
    var task: Task<Void, Never>?
    /// Stores the width once the window is filled.
    var storeTask: Task<Void, Never>?

    deinit {
        task?.cancel()
        storeTask?.cancel()
    }
}
#endif

public struct BrevMailRootView: View {
    @Environment(\.brevWorkspace) private var workspace
    #if os(iOS)
    @Environment(BackgroundRecentIndexingCoordinator.self) private var backgroundIndexing: BackgroundRecentIndexingCoordinator?
    #endif
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.networkMonitor) private var monitor
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    #if os(iOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var listHeadingColumnWidth: CGFloat?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var navigation = MailNavigationState()
    @State private var relatedConversation = RelatedConversationController()
    @State private var readerThreadMemo = ReaderThreadHeadersMemo()
    @State private var quickReplyFailureMessage: String?
    @State private var quickReplyDraft = ReaderReplyDraft()
    @State private var lastAutomaticForegroundRefreshAt: Date?
    /// The reading-pane layout held while a reply is docked (#302).
    @State private var dockedReadingPanePresentation: MailRootReadingPanePresentation?
    #if os(iOS)
    @State private var splitViewVisibility = MailRootSidebarTogglePolicy.initialVisibility(
        for: MailWindowIdiom(UIDevice.current.userInterfaceIdiom)
    )
    #else
    @State private var splitViewVisibility = MailRootSidebarTogglePolicy.initialVisibility
    #endif
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var pendingCompactActivity: MailActivityMessageRoute?
    /// Whether the macOS AI Sidebar column is open. Persisted so relaunching
    /// restores the sidebar exactly as the user left it, in step with the
    /// restored window frame (see `brevRestoresWindowFrame`).
    @BrevPreference("mail.aiSidebar.presented")
    private var isMailContextColumnPresented = true
    #if os(macOS)
    @SceneStorage("mail.context.tab") private var mailContextTab = MailContextColumnTab.sender

    // Compact presentation belongs to this window. Never write an automatic
    // collapse back to the user's shared wide-window preference.
    @State private var isNarrowWindow = false
    // Keep the window's last mailbox width when an organizer replaces the split view.
    @State private var switcherWidth = MailPaneColumnWidthPolicy.macSidebar.ideal
    @State private var inspectorOverlayPresented = false

    /// Whether the AI Sidebar lies over the reader instead of beside it.
    ///
    /// Worked out together with the columns, never one update later. Opening or closing the
    /// AI Sidebar's column while AppKit builds the split view made the two open and close it
    /// without end, and the app stopped responding.
    private var usesInspectorOverlay: Bool {
        isNarrowWindow && MailContextColumnVisibility.needsOverlay(
            columnCount: mailSplitColumnCount, sidebarHidden: isMailSidebarHidden
        )
    }

    private var showsMailInspector: Bool {
        let requested = usesInspectorOverlay ? inspectorOverlayPresented : isMailContextColumnPresented
        return MailContextColumnVisibility.isPresented(
            requested: requested && !navigation.isReadingFocused,
            showsChat: mailContextTab == .chat,
            hasMessage: navigation.hasSelectedMessage
        )
    }

    private func setMailInspector(_ presented: Bool) {
        // SwiftUI can echo the derived close when the selected sender disappears.
        if navigation.isReadingFocused {
            guard presented else { return }
            navigation.isReadingFocused = false
        }
        guard presented != showsMailInspector else { return }
        if presented, navigation.selectedMessageID == nil { mailContextTab = .chat }
        if usesInspectorOverlay {
            inspectorOverlayPresented = presented
        } else {
            isMailContextColumnPresented = presented
        }
    }

    private func toggleMailInspector() {
        setMailInspector(!showsMailInspector)
    }
    #endif

    /// User's explicit open/close of the in-pane macOS list search bar. The
    /// rendered state also accounts for an active query via
    /// `MessageListSearchExpansionPolicy.isSearchBarVisible`.
    @State private var isSearchFieldToggledOpen = true
    #if os(macOS)
    /// Timestamp of the most recent empty-bar collapse caused by clicking outside
    /// the field, preventing a click on the list toolbar's magnifying-glass button
    /// from collapsing on mouse-down and immediately reopening on mouse-up.
    @State private var lastEmptySearchAutoCollapseAt: Date?
    @State private var hasSelectableSmartViewRows = false
    #endif
    #if os(macOS)
    /// Measured width of the reader column, which sizes the toolbar's search
    /// field. Seeded from the last session's measurement so the first toolbar
    /// build already matches the restored window — a wrong seed makes the
    /// cluster visibly re-form item by item at every launch once the real
    /// geometry arrives.
    @BrevPreference("mail.reader.lastPaneWidth")
    private var lastKnownReaderPaneWidth = Double(
        MailPaneColumnWidthPolicy.readerMinimumWidth(platform: .macOS) ?? 420
    )
    @State private var measuredReaderPaneWidth: CGFloat?
    @State private var readerPaneWidthSettleTaskBox = ReaderPaneWidthSettleTaskBox()
    private var readerPaneWidth: CGFloat {
        measuredReaderPaneWidth ?? CGFloat(lastKnownReaderPaneWidth)
    }

    /// Hands a measured reader width to the toolbar only once it stops
    /// moving. See `MailRootDetailToolbarPolicy.readerWidthSettleDuration`
    /// for why the intermediate widths have to be dropped rather than
    /// merely de-animated.
    private func settleReaderPaneWidth(_ width: CGFloat) {
        guard MailRootDetailToolbarPolicy.readerWidthNeedsCommit(measured: width, effective: readerPaneWidth) else {
            // A drag can cross the condensation threshold and return to the
            // already-settled width before the delay expires. Cancel the stale
            // excursion instead of committing it after the divider is released.
            readerPaneWidthSettleTaskBox.task?.cancel()
            readerPaneWidthSettleTaskBox.task = nil
            return
        }
        readerPaneWidthSettleTaskBox.task?.cancel()
        readerPaneWidthSettleTaskBox.task = Task { @MainActor in
            try? await Task.sleep(for: MailRootDetailToolbarPolicy.readerWidthSettleDuration)
            guard !Task.isCancelled else { return }
            // Non-animated: this width drives the toolbar's condensation,
            // and an animated write makes NSToolbar re-form the cluster
            // visibly.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                measuredReaderPaneWidth = width
                storeReaderPaneWidth(width)
            }
            readerPaneWidthSettleTaskBox.task = nil
        }
    }

    /// Keeps the width for the next launch. While the window fills, this waits.
    /// See `MailRootDetailToolbarPolicy.readerWidthStoreDelay(windowAge:)`.
    private func storeReaderPaneWidth(_ width: CGFloat) {
        let box = readerPaneWidthSettleTaskBox
        box.storeTask?.cancel()
        let delay = MailRootDetailToolbarPolicy.readerWidthStoreDelay(windowAge: .now - box.windowOpened)
        guard delay == .zero else {
            box.storeTask = Task { @MainActor in
                try? await Task.sleep(for: delay)
                if !Task.isCancelled { storeReaderPaneWidth(width) }
            }
            return
        }
        if lastKnownReaderPaneWidth != Double(width) { lastKnownReaderPaneWidth = Double(width) }
    }
    #else
    /// iOS never condenses the reader toolbar by width; the shared call
    /// sites only need the symbol, and the policy returns early off macOS.
    private let readerPaneWidth: CGFloat? = nil
    /// Active foldable-display hinge division observed on the root workspace (#384).
    @State private var rootHingeObservation: HingeDivisionObservation = .empty
    @State private var showsUnfoldedList = true
    @State private var isCompactListPresented = false
    @State private var isCompactReaderDestinationPresented = false
    @State private var showsPortraitDrawer = true
    @State private var unfoldedEditor: MailPaneEditor?
    /// The pushed iPhone reader's reply field. Only the reply bar reads it.
    @State private var compactQuickReply = ReaderQuickReplyDisclosure()
    /// Active foldable-display hinge division observed in the regular reader pane (#384).
    @State private var readerHingeObservation: HingeDivisionObservation = .empty
    #endif
    @State private var compactReaderHeader: MessageHeader?
    @State private var sourceSections: [MailSourceSection] = []
    @State private var folders: [Folder] = []
    /// Provider-native search syntax for the currently selected source, when
    /// that source exposes a help contract through `MailBackend`.
    @State private var selectedSearchSyntaxDescription: ServerSearchSyntaxDescription?
    /// Startup phase controller: cold → cachedUsable → interactive → background.
    @State private var startupPhase = MailStartupPhaseController()
    @State private var deferredStartupAccountIDs: Set<ObjectIdentifier> = []
    /// Isolated top-banner state (sync progress, import health, transient root status)
    /// read only inside `MailRootTopChromeStatusRail` so sync ticks never re-diff the split view.
    @State private var statusBannerState = MailRootStatusBannerState()
    /// Isolated bottom-toast presentation and auto-dismiss timer state read only
    /// inside `MailRootToastOverlay`.
    @State private var toastState = MailRootToastState()
    /// Unobserved heartbeat and polling-task box so backend events never mutate `@State`.
    @State private var watchdogState = MailRootWatchdogStateBox()
    #if os(macOS)
    @State private var isSystemAsleep = false
    @State private var liveSubscriptionWakeGeneration = 0
    #endif
    @State private var folderLoadError: FolderLoadError?
    @State private var mailboxes: [Mailbox] = []
    @State private var activeMailboxID: String?
    @State private var mailboxSwitchRetryID: String?

    private var syncProgress: MailSyncProgress? {
        get { statusBannerState.syncProgress }
        nonmutating set { statusBannerState.setSyncProgress(newValue) }
    }

    private var importSyncHealth: AccountSyncHealth? {
        get { statusBannerState.importSyncHealth }
        nonmutating set { statusBannerState.setImportSyncHealth(newValue) }
    }

    private var rootStatus: MailRootStatus? {
        get { statusBannerState.rootStatus }
        nonmutating set { statusBannerState.setRootStatus(newValue) }
    }

    @State private var shouldRetryMailboxLoad = false
    @State private var shouldRetrySourceSections = false
    @State private var shouldRetryFolderLoad = false
    @State private var nextFolderLoadRequestID = 0
    @State private var activeFolderLoadRequest: MailRootFolderLoadRequest?
    @State private var nextMailboxLoadRequestID = 0
    @State private var activeMailboxLoadRequest: MailRootMailboxLoadRequest?
    @State private var nextCommandMutationRequestID = 0
    @State private var activeCommandMutationRequest: MailRootCommandMutationRequest?
    /// Safety-net timer that recovers the UI if a command mutation never reports
    /// back. Without it, a mutation whose backend call hangs leaves
    /// `activeCommandMutationRequest` non-nil forever, which keeps the message
    /// list work-blocked and frozen until relaunch (#192).
    @State private var commandMutationWatchdog: Task<Void, Never>?
    @State private var nextRefreshRequestID = 0
    @State private var activeRefreshRequest: MailRootRefreshRequest?
    @State private var nextMailboxSwitchRequestID = 0
    @State private var activeMailboxSwitchRequest: MailRootMailboxSwitchRequest?
    @State private var nextComposeCompletionRequestID = 0
    @State private var activeComposeCompletionRequest: MailRootComposeCompletionRequest?
    @State private var pendingBackendEventRefresh = MailRootBackendEventRefreshBatch()
    @State private var backendEventRefreshTask: Task<Void, Never>?
    @State private var noReplyFollowUpRefreshTask: Task<Void, Never>?
    @State private var noReplyFollowUpRefreshRequested = false
    @State private var noReplyFollowUpRefreshGeneration = 0
    @State private var pendingBackgroundAccountIDs: Set<BrevAccount.ID> = []
    @State private var backgroundAccountRefreshTask: Task<Void, Never>?
    @State private var nextBackgroundAccountRefreshRequestID = 0
    @State private var activeBackgroundAccountRefreshRequestID: Int?
    @State private var sourceSectionsRevision = 0
    /// The window as it is now, for the actions of a message list that skipped its latest updates.
    @State private var newestWindow = MessageListNewest<BrevMailRootView>()
    @State private var listUnreadCount = MailListUnreadCount()
    @State private var sourceLoadOwnership = MailListLoadOwnership()
    @State private var isLoadingSources = false
    @State private var sourceLoadWorkTask: Task<Void, Never>?
    @State private var sourceLoadTimeoutTask: Task<Void, Never>?
    @State private var shouldRefreshAfterSheetDismissal = false
    @State private var undoQueue = UndoQueue()
    @State private var subscriptionRestorations = SubscriptionRestorations()
    @State private var triageSession: TriageSession?
    @State private var triageReaderNavigation = MailNavigationState()
    @State private var folderExportController = MailFolderExportController()
    @State private var showOfflineBanner = false
    @State private var outboxPendingCount = 0
    @State private var folderNamePrompt: MailFolderNamePrompt?
    @State private var folderConfirmation: MailFolderConfirmation?
    @State private var pendingPermanentDeleteTarget: DetachedReaderActionTarget?
    /// Targets for reader/detached-window actions that need an in-scene
    /// confirmation UI: the snooze-time picker sheet and the block-sender
    /// confirmation alert. Both are handled on the root view so detached
    /// reader windows can drive them through the owning command handler.
    @State private var pendingReaderSnoozeTarget: DetachedReaderActionTarget?
    @State private var readerSnoozeLookupTask: Task<Void, Never>?
    @State private var readerSnoozeRequestGeneration = 0
    @State private var workflowSnoozeReconciliationTask: Task<Void, Never>?
    @State private var workflowSnoozeReconciliationCoordinator =
        LocalMessageWorkflowSnoozeReconciliationCoordinator()
    @State private var pendingReaderBlockSenderTarget: DetachedReaderActionTarget?
    /// Set when blocking a sender needs an extra account permission (Gmail settings).
    @State private var readerBlockSenderPermission: AccountPermissionRequiredError?
    @State private var readerBlockSenderRetryTarget: DetachedReaderActionTarget?
    /// Last "open in new window" request — a double-click and a context-menu
    /// invocation can both fire within a fraction of a second; repeats for the
    /// same message inside the guard window are swallowed so only one
    /// detached reader (or one compact-reader push) appears.
    @State private var lastOpenInNewWindowRequest: DetachedReaderActionTarget?
    @State private var folderNameDraft = ""
    @State private var notificationCenter = BrevLocalNotificationCenter()
    @State private var hasPromptedNotificationAuthorization = false
    @State private var badgeUpdater = UnreadBadgeUpdater()
    @State private var widgetSnapshotPublishTask: Task<Void, Never>?
    @State private var readerWebViewRecycler = ThreadWebViewStoreRecycler()
    private static let widgetSnapshotPublishDelay: Duration = .milliseconds(1500)
    private static let todayDigestHeaderLimit = 500
    private static let todaySignInCodeHeaderLimit = 25
    @State private var notificationDelegate = BrevNotificationDelegate()
    @State private var isInitialMailboxSelectionPresented = false
    @BrevPreference(MailProfileStorage.storageKey) private var customProfileStorage = ""
    @BrevPreference("mail.profiles.activeID.v1") private var activeProfileID = MailProfile.allMailboxesID
    @BrevPreference(MailKeyboardPreferences.singleKeyShortcuts) private var singleKeyShortcutsEnabled = true
    @BrevPreference(MailboxSourcePreferencesStorage.storageKey) private var mailboxSourcePreferencesData = Data()
    @BrevPreference(FolderVisibilityPreferencesStorage.storageKey) private var folderVisibilityPreferencesData = Data()
    @BrevPreference(FolderAppearancePreferences.storageKey) private var folderAppearanceData = Data()
    @BrevPreference(FolderAliasPreferencesStorage.storageKey) private var folderAliasPreferencesData = Data()
    @State private var localMessageWorkflowStateData = Data()
    @BrevPreference(SmartMailboxSettings.storageKey) private var smartMailboxData = Data()
    @BrevPreference(VIPSenderSettings.Key.senders) private var vipSenderData = Data()
    @BrevPreference(AIWriterSettings.Key.isEnabled) private var aiWriterEnabled = false
    @BrevPreference(AIWriterSettings.Key.consentGiven) private var aiWriterConsentGiven = false
    @BrevPreference(AIWriterSettings.Key.proactiveOnDeviceTriageEnabled)
    private var proactiveOnDeviceTriageEnabled = false
    /// Decoded once per persisted-data change. These values are read by many
    /// sidebar/list subtrees during one SwiftUI update; decoding JSON in each
    /// computed property multiplied the work with the number of body passes.
    @State private var cachedMailboxSourcePreferences = MailboxSourcePreferencesStorage.load()
    @State private var cachedFolderVisibilityPreferences = FolderVisibilityPreferencesStorage.load()
    @State private var cachedFolderAliasPreferences = FolderAliasPreferencesStorage.load()
    @State private var cachedLocalMessageWorkflowState = LocalMessageWorkflowState.defaults
    /// Same decode-once contract as the caches above: the VIP email set feeds
    /// smart-view resolution and the custom profile list feeds sidebar/profile
    /// derivation, so both must not hit UserDefaults/JSONDecoder per body pass.
    @State private var cachedVIPSenderEmails = Set(VIPSenderSettings.load().senders.map(\.email))
    @State private var cachedCustomProfiles = MailProfileStorage.load()
    @BrevPreference(MailboxViewPreferenceKey.readingPanePlacement)
    private var readingPanePlacementRaw = MailboxReadingPanePlacement.side.rawValue
    @BrevPreference("folders.showStarred") private var showStarredFolders = true
    @BrevPreference("folders.showSnoozed") private var showSnoozedFolders = true
    @BrevPreference("folders.showScheduled") private var showScheduledFolders = true
    @BrevPreference("folders.showAllMail") private var showAllMailFolders = false
    @BrevPreference("folders.showSpam") private var showSpamFolders = true
    @BrevPreference("folders.showTrash") private var showTrashFolders = true
    @BrevPreference("folders.showArchive") private var showArchiveFolders = true
    @BrevPreference("folders.showIcons") private var showSidebarIcons = true
    @BrevPreference(FetchScheduleSettings.Key.interval) private var fetchIntervalRaw =
        FetchScheduleSettings.defaults.interval.rawValue

    private let backend: any MailBackend
    private let backends: [any MailBackend]
    private let currentBackendsProvider: @MainActor () -> [any MailBackend]
    private let aiBackend: (any AIBackend)?
    private let aiBackends: [BrevAccount.ID: any AIBackend]
    private let aiBackendsGeneration: Int
    @State private var onDeviceThreadTriageStore: OnDeviceThreadTriageStore
    private let settingsStore: SettingsPersistenceStore
    private let onChangeTheme: (BrevTheme) -> Void
    private let onOpenSettings: (() -> Void)?
    private let onOpenAISettings: (() -> Void)?
    /// Opens Settings directly to the Accounts pane from sidebar Account Settings
    /// context menus; nil falls back to generic `onOpenSettings`.
    private let onOpenAccountSettings: (() -> Void)?
    /// Opens Settings on the Profiles page from the sidebar's Manage Profiles;
    /// nil falls back to generic `onOpenSettings`. iOS has its own sheet.
    private let onOpenProfileSettings: (() -> Void)?
    /// Opens Settings on the Smart Views page from the sidebar on macOS; nil
    /// falls back to generic `onOpenSettings`.
    private let onOpenSmartViewSettings: (() -> Void)?
    /// Asks the host app to start adding a mail account, from the sidebar's
    /// Accounts "+" (#306). Nil hides the button.
    private let onAddAccount: (() -> Void)?
    /// Asks the host app to run the reconnect flow for an account whose
    /// credential was rejected — presented from the sync-health banner's
    /// "Sign In Again" action.
    private let onRequestReauthentication: ((BrevAccount) -> Void)?
    /// Opens the Calendar browsing surface (ADR-0072). Nil hides the
    /// corresponding Mac sender action.
    private let externalCalendar: (() -> Void)?

    // The Mac's docked composer owns unsaved text and attachments. Keep
    // its pane alive and use the existing secondary windows until it closes.
    private var mailWorkspace: BrevWorkspace? {
        #if os(macOS)
        if let workspace, navigation.inlineReply != nil || workspace.route.isEditing {
            let selection = Binding<BrevSection>(get: { .mail }, set: { section in
                switch section {
                case .calendar: externalCalendar?()
                case .contacts: externalContacts?()
                case .tasks: externalTasks?()
                case .mail, .settings: break
                }
            })
            return BrevWorkspace(route: workspace.route, selection: selection, organizer: workspace.organizer)
        }
        #endif
        return workspace
    }

    private var onOpenCalendar: (() -> Void)? {
        guard let workspace = mailWorkspace else { return externalCalendar }
        return { workspace.open(.calendar) }
    }

    /// Opens the Contacts browsing surface (ADR-0072). Nil hides the
    /// corresponding Mac sender action.
    private let externalContacts: (() -> Void)?
    private var onOpenContacts: (() -> Void)? {
        guard let workspace = mailWorkspace else { return externalContacts }
        return { workspace.open(.contacts) }
    }

    /// Opens the Tasks browsing surface (ADR-0072 #12). macOS also
    /// reaches the surface via the Window menu.
    private let externalTasks: (() -> Void)?
    private var onOpenTasks: (() -> Void)? {
        guard let workspace = mailWorkspace else { return externalTasks }
        return { workspace.open(.tasks) }
    }

    private let onSettingsMailboxContextChange: ((SettingsMailboxContext) -> Void)?
    private let signatureContextProvider: ((BrevAccount) -> ComposeSignatureContext)?
    private let composeSecurityDefaultsProvider: ((BrevAccount) -> ComposeSecurityDefaultState)?
    private let trustedSigningIdentityCountProvider: ((BrevAccount) -> Int)?
    private let trustedEncryptionIdentityCountProvider: ((BrevAccount) -> Int)?
    private let pendingComposePrefill: Binding<ComposePrefill?>?
    private let pendingNotificationRoute: Binding<NotificationMailRoute?>?
    private let readerCommandHandoff: ReaderCommandWindowPayload?
    private let isExternalModalPresented: Bool
    private let initialMailboxSelectionAccountID: BrevAccount.ID?
    private let onFinishInitialMailboxSelection: ((BrevAccount.ID) -> Void)?
    /// Session-owned background fetch cadence (ADR-0075). Non-nil on macOS;
    /// the root view pushes the badge unread count into it and, when the
    /// background-mail setting is on, leaves the tick loop to it.
    private let backgroundMail: BackgroundMailCoordinator?
    private let notificationActionExecutor: NotificationActionExecutor?
    private let newMailPanelController: NewMailDropDownPanelController?
    private let signInCodeArrivalController: SignInCodeArrivalController?
    private struct BriefingScope: Hashable {
        let profileID: String
        let sources: [MailSourceID]
        let restricted: Bool
    }

    private var briefingScope: BriefingScope {
        let ids = visibleSourceSections.map(\.id)
        return BriefingScope(profileID: normalizedActiveProfileID, sources: ids,
                             restricted: ids.isEmpty || normalizedActiveProfileID != MailProfile.allMailboxesID
                                 || ids.count != sourceSections.count)
    }

    @State private var loadedBriefingScope: BriefingScope?
    @State private var codeScope: BriefingScope?
    @State private var todayActiveSignInCode: SignInCodeSurfaceMatch?
    @State private var latestProactiveBriefing: TodayProactiveBriefing = .empty
    @State private var todayDailyBriefLine: String?
    @State private var todayDailyBriefAttribution: String?
    @State private var todayQuickSweepRevision = 0
    @State private var pimBriefingRevision = 0
    @State private var briefingDayBucket = BrevMailRootView.briefingDayBucket(for: Date())
    @State private var todayWaitingOnYouCount = 0
    @State private var todayYoureWaitingOnCount = 0
    @State private var todayDigestRevision: UInt64 = 0
    @State private var hasLoadedTodayBriefing = false
    @State private var todayDailyBriefRevision: UInt64 = 0
    /// Session-owned periodic sync for PIM sources the user enabled sync on.
    /// The root view hands it the fetch interval so its cadence tracks the
    /// mail schedule; once started it keeps ticking while the session lives.
    private let pimSyncScheduler: PIMSyncScheduler?
    /// Durable local-mail backend (ADR-0077). May be absent from `backends`
    /// while it has no folders — the session keeps it registered.
    private let localBackend: LocalMailBackend?
    /// Called after local folders are created/renamed/deleted or imported so
    /// the session can refresh `visibleBackends` visibility.
    private let onLocalFoldersChanged: (() -> Void)?

    /// Writable-calendar owner for Create Event from Message (#10).
    /// When nil or when it resolves no writable calendar, the command
    /// keeps the local EventKit sheet.
    private let calendarEditing: CalendarEditingModel?

    /// Writable-tasks owner for Create Task from Message (#12). When
    /// nil or when no writable task list resolves, the sheet offers
    /// only Reminders and Share.
    private let taskEditing: TasksEditingModel?

    /// Shared contact-cache actions for the sender panel (#10); nil
    /// hides the contact affordances.
    private let senderContactActions: MailSenderContactActions?

    /// Shared-calendar RSVP reconciliation for invite cards (#10);
    /// nil keeps the mail-only confirmation.
    private let inviteReconciler: CalendarInviteReconciler?

    /// The opt-in Google Drive attachment feature (#14); nil hides
    /// Drive entries in compose and attachment menus.
    private let driveFeature: GoogleDriveFeature?
    /// Opt-in on-device CoreSpotlight indexer owned by `AppSession`; nil in tests/previews.
    private let spotlightIndexer: CoreSpotlightIndexer?
    /// Encrypted sandboxed persistent Agent Memory store; nil in standalone tests/previews.
    private let agentMemoryStore: AgentMemoryStore?
    /// Cache-only provider for local calendar events and tasks; nil when PIM is disconnected.
    private let calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)?
    /// Zero-network on-device Daily Brief generator gated on `proactiveOnDeviceTriageEnabled`.
    private let proactiveDailyBriefGenerator: ProactiveDailyBriefGenerator?
    /// Session-owned shared Mail + Calendar + Tasks + Cleanup + Memory tool runtime.
    private let mailboxToolRuntime: MailboxToolRuntime?
    /// Enabled local AI provider configurations shown in the chat header switcher.
    private let availableAssistants: [AIAssistantOption]
    /// Callback when the user switches active AI provider in the chat header menu.
    private let onSelectAssistant: ((AIAssistantChoice.Assistant, String?) -> Void)?

    private let unreadCountReconciler = UnreadCountReconciler()

    /// Creates a mailbox workspace for a single account backend.
    /// - Parameters:
    ///   - readerCommandHandoff: Opaque one-use token for an in-memory detached-reader command.
    ///   - localBackend: Optional durable local-mail backend used for local-folder filing.
    public init(
        backend: any MailBackend,
        aiBackend: (any AIBackend)? = nil,
        settingsStore: SettingsPersistenceStore = .standard,
        onChangeTheme: @escaping (BrevTheme) -> Void = { _ in },
        onOpenSettings: (() -> Void)? = nil,
        onOpenAISettings: (() -> Void)? = nil,
        onOpenAccountSettings: (() -> Void)? = nil,
        onOpenProfileSettings: (() -> Void)? = nil,
        onOpenSmartViewSettings: (() -> Void)? = nil,
        onRequestReauthentication: ((BrevAccount) -> Void)? = nil,
        onOpenCalendar: (() -> Void)? = nil,
        onOpenContacts: (() -> Void)? = nil,
        onOpenTasks: (() -> Void)? = nil,
        onSettingsMailboxContextChange: ((SettingsMailboxContext) -> Void)? = nil,
        signatureContextProvider: ((BrevAccount) -> ComposeSignatureContext)? = nil,
        composeSecurityDefaultsProvider: ((BrevAccount) -> ComposeSecurityDefaultState)? = nil,
        trustedSigningIdentityCountProvider: ((BrevAccount) -> Int)? = nil,
        trustedEncryptionIdentityCountProvider: ((BrevAccount) -> Int)? = nil,
        pendingComposePrefill: Binding<ComposePrefill?>? = nil,
        pendingNotificationRoute: Binding<NotificationMailRoute?>? = nil,
        readerCommandHandoff: ReaderCommandWindowPayload? = nil,
        isExternalModalPresented: Bool = false,
        initialMailboxSelectionAccountID: BrevAccount.ID? = nil,
        onFinishInitialMailboxSelection: ((BrevAccount.ID) -> Void)? = nil,
        backgroundMail: BackgroundMailCoordinator? = nil,
        notificationActionExecutor: NotificationActionExecutor? = nil,
        newMailPanelController: NewMailDropDownPanelController? = nil,
        signInCodeArrivalController: SignInCodeArrivalController? = nil,
        pimSyncScheduler: PIMSyncScheduler? = nil,
        localBackend: LocalMailBackend? = nil,
        onLocalFoldersChanged: (() -> Void)? = nil,
        calendarEditing: CalendarEditingModel? = nil,
        taskEditing: TasksEditingModel? = nil,
        senderContactActions: MailSenderContactActions? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        driveFeature: GoogleDriveFeature? = nil,
        spotlightIndexer: CoreSpotlightIndexer? = nil,
        agentMemoryStore: AgentMemoryStore? = nil,
        calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)? = nil,
        proactiveDailyBriefGenerator: ProactiveDailyBriefGenerator? = nil,
        mailboxToolRuntime: MailboxToolRuntime? = nil,
        availableAssistants: [AIAssistantOption] = [],
        onSelectAssistant: ((AIAssistantChoice.Assistant, String?) -> Void)? = nil
    ) {
        self.init(
            backends: [backend],
            aiBackend: aiBackend,
            settingsStore: settingsStore,
            onChangeTheme: onChangeTheme,
            onOpenSettings: onOpenSettings,
            onOpenAISettings: onOpenAISettings,
            onOpenAccountSettings: onOpenAccountSettings,
            onOpenProfileSettings: onOpenProfileSettings,
            onOpenSmartViewSettings: onOpenSmartViewSettings,
            onRequestReauthentication: onRequestReauthentication,
            onOpenCalendar: onOpenCalendar,
            onOpenContacts: onOpenContacts,
            onOpenTasks: onOpenTasks,
            onSettingsMailboxContextChange: onSettingsMailboxContextChange,
            signatureContextProvider: signatureContextProvider,
            composeSecurityDefaultsProvider: composeSecurityDefaultsProvider,
            trustedSigningIdentityCountProvider: trustedSigningIdentityCountProvider,
            trustedEncryptionIdentityCountProvider: trustedEncryptionIdentityCountProvider,
            pendingComposePrefill: pendingComposePrefill,
            pendingNotificationRoute: pendingNotificationRoute,
            readerCommandHandoff: readerCommandHandoff,
            isExternalModalPresented: isExternalModalPresented,
            initialMailboxSelectionAccountID: initialMailboxSelectionAccountID,
            onFinishInitialMailboxSelection: onFinishInitialMailboxSelection,
            backgroundMail: backgroundMail,
            notificationActionExecutor: notificationActionExecutor,
            newMailPanelController: newMailPanelController,
            signInCodeArrivalController: signInCodeArrivalController,
            pimSyncScheduler: pimSyncScheduler,
            localBackend: localBackend,
            onLocalFoldersChanged: onLocalFoldersChanged,
            calendarEditing: calendarEditing,
            taskEditing: taskEditing,
            senderContactActions: senderContactActions,
            inviteReconciler: inviteReconciler,
            driveFeature: driveFeature,
            spotlightIndexer: spotlightIndexer,
            agentMemoryStore: agentMemoryStore,
            calendarSnapshotProvider: calendarSnapshotProvider,
            proactiveDailyBriefGenerator: proactiveDailyBriefGenerator,
            mailboxToolRuntime: mailboxToolRuntime,
            availableAssistants: availableAssistants,
            onSelectAssistant: onSelectAssistant
        )
    }

    /// Creates a mailbox workspace sharing navigation across multiple account backends.
    /// - Parameters:
    ///   - currentBackendsProvider: Reads the host session's current backend instances.
    ///   - readerCommandHandoff: Opaque one-use token for an in-memory detached-reader command.
    ///   - localBackend: Optional durable local-mail backend used for local-folder filing.
    public init(
        backends: [any MailBackend],
        currentBackendsProvider: (@MainActor () -> [any MailBackend])? = nil,
        aiBackend: (any AIBackend)? = nil,
        aiBackends: [BrevAccount.ID: any AIBackend] = [:],
        aiBackendsGeneration: Int = 0,
        onDeviceThreadTriageStore: OnDeviceThreadTriageStore? = nil,
        settingsStore: SettingsPersistenceStore = .standard,
        onChangeTheme: @escaping (BrevTheme) -> Void = { _ in },
        onOpenSettings: (() -> Void)? = nil,
        onOpenAISettings: (() -> Void)? = nil,
        onOpenAccountSettings: (() -> Void)? = nil,
        onOpenProfileSettings: (() -> Void)? = nil,
        onOpenSmartViewSettings: (() -> Void)? = nil,
        onRequestReauthentication: ((BrevAccount) -> Void)? = nil,
        onOpenCalendar: (() -> Void)? = nil,
        onOpenContacts: (() -> Void)? = nil,
        onOpenTasks: (() -> Void)? = nil,
        onSettingsMailboxContextChange: ((SettingsMailboxContext) -> Void)? = nil,
        onAddAccount: (() -> Void)? = nil,
        signatureContextProvider: ((BrevAccount) -> ComposeSignatureContext)? = nil,
        composeSecurityDefaultsProvider: ((BrevAccount) -> ComposeSecurityDefaultState)? = nil,
        trustedSigningIdentityCountProvider: ((BrevAccount) -> Int)? = nil,
        trustedEncryptionIdentityCountProvider: ((BrevAccount) -> Int)? = nil,
        pendingComposePrefill: Binding<ComposePrefill?>? = nil,
        pendingNotificationRoute: Binding<NotificationMailRoute?>? = nil,
        readerCommandHandoff: ReaderCommandWindowPayload? = nil,
        isExternalModalPresented: Bool = false,
        initialMailboxSelectionAccountID: BrevAccount.ID? = nil,
        onFinishInitialMailboxSelection: ((BrevAccount.ID) -> Void)? = nil,
        backgroundMail: BackgroundMailCoordinator? = nil,
        notificationActionExecutor: NotificationActionExecutor? = nil,
        newMailPanelController: NewMailDropDownPanelController? = nil,
        signInCodeArrivalController: SignInCodeArrivalController? = nil,
        pimSyncScheduler: PIMSyncScheduler? = nil,
        localBackend: LocalMailBackend? = nil,
        onLocalFoldersChanged: (() -> Void)? = nil,
        calendarEditing: CalendarEditingModel? = nil,
        taskEditing: TasksEditingModel? = nil,
        senderContactActions: MailSenderContactActions? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        driveFeature: GoogleDriveFeature? = nil,
        spotlightIndexer: CoreSpotlightIndexer? = nil,
        agentMemoryStore: AgentMemoryStore? = nil,
        calendarSnapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)? = nil,
        proactiveDailyBriefGenerator: ProactiveDailyBriefGenerator? = nil,
        mailboxToolRuntime: MailboxToolRuntime? = nil,
        availableAssistants: [AIAssistantOption] = [],
        onSelectAssistant: ((AIAssistantChoice.Assistant, String?) -> Void)? = nil
    ) {
        let firstBackend = backends[0]
        backend = firstBackend
        self.backends = backends
        self.currentBackendsProvider = currentBackendsProvider ?? { backends }
        self.aiBackend = aiBackend
        if aiBackends.isEmpty, let aiBackend {
            self.aiBackends = [firstBackend.account.id: aiBackend]
        } else {
            self.aiBackends = aiBackends
        }
        self.aiBackendsGeneration = aiBackendsGeneration
        _onDeviceThreadTriageStore = State(initialValue: onDeviceThreadTriageStore ?? OnDeviceThreadTriageStore())
        self.settingsStore = settingsStore
        let workflowStateData = settingsStore.data(forKey: LocalMessageWorkflowStateStorage.storageKey) ?? Data()
        _localMessageWorkflowStateData = State(initialValue: workflowStateData)
        _cachedLocalMessageWorkflowState = State(
            initialValue: LocalMessageWorkflowStateStorage.decode(workflowStateData) ?? .defaults
        )
        self.onChangeTheme = onChangeTheme
        self.onOpenSettings = onOpenSettings
        self.onOpenAISettings = onOpenAISettings
        self.onOpenAccountSettings = onOpenAccountSettings
        self.onOpenProfileSettings = onOpenProfileSettings
        self.onOpenSmartViewSettings = onOpenSmartViewSettings
        self.onRequestReauthentication = onRequestReauthentication
        externalCalendar = onOpenCalendar
        externalContacts = onOpenContacts
        externalTasks = onOpenTasks
        self.onSettingsMailboxContextChange = onSettingsMailboxContextChange
        self.onAddAccount = onAddAccount
        self.signatureContextProvider = signatureContextProvider
        self.composeSecurityDefaultsProvider = composeSecurityDefaultsProvider
        self.trustedSigningIdentityCountProvider = trustedSigningIdentityCountProvider
        self.trustedEncryptionIdentityCountProvider = trustedEncryptionIdentityCountProvider
        self.pendingComposePrefill = pendingComposePrefill
        self.pendingNotificationRoute = pendingNotificationRoute
        self.readerCommandHandoff = readerCommandHandoff
        if let readerCommandHandoff, let request = ReaderCommandHandoff.peek(readerCommandHandoff) {
            let initialNavigation = MailNavigationState()
            initialNavigation.selectedSourceID = request.sourceID
            initialNavigation.selectedFolderID = request.header.folderID
            initialNavigation.replaceCurrentFolderHeaders([request.header])
            initialNavigation.selectedMessageID = request.header.id
            _navigation = State(initialValue: initialNavigation)
        }
        #if os(iOS)
        // Seed once. Refreshing accounts or returning to Mail must never steal an open reader.
        if readerCommandHandoff == nil, initialMailboxSelectionAccountID == nil,
           pendingNotificationRoute?.wrappedValue == nil, pendingComposePrefill?.wrappedValue == nil,
           UserDefaults.standard.bool(forKey: MailNavigationState.launchHomeKey) {
            let home = MailNavigationState()
            home.selectHome()
            _navigation = State(initialValue: home)
            _preferredCompactColumn = State(initialValue: .content)
            _isCompactListPresented = State(initialValue: true)
        }
        #endif
        self.isExternalModalPresented = isExternalModalPresented
        self.initialMailboxSelectionAccountID = initialMailboxSelectionAccountID
        self.onFinishInitialMailboxSelection = onFinishInitialMailboxSelection
        self.backgroundMail = backgroundMail
        self.notificationActionExecutor = notificationActionExecutor
        self.newMailPanelController = newMailPanelController
        self.signInCodeArrivalController = signInCodeArrivalController
        self.pimSyncScheduler = pimSyncScheduler
        self.localBackend = localBackend
        self.onLocalFoldersChanged = onLocalFoldersChanged
        self.calendarEditing = calendarEditing
        self.taskEditing = taskEditing
        self.senderContactActions = senderContactActions
        self.inviteReconciler = inviteReconciler
        self.driveFeature = driveFeature
        self.spotlightIndexer = spotlightIndexer
        self.agentMemoryStore = agentMemoryStore
        self.calendarSnapshotProvider = calendarSnapshotProvider
        self.proactiveDailyBriefGenerator = proactiveDailyBriefGenerator
        self.mailboxToolRuntime = mailboxToolRuntime
        self.availableAssistants = availableAssistants
        self.onSelectAssistant = onSelectAssistant
    }

    /// Internal test seam allowing unit tests to drive navigation state
    /// (for example `requestSearchFocus()`) without synthetic AppKit mouse events.
    init(
        testingBackend backend: any MailBackend,
        navigation: MailNavigationState,
        settingsStore: SettingsPersistenceStore = .standard,
        onChangeTheme: @escaping (BrevTheme) -> Void = { _ in }
    ) {
        self.init(
            backend: backend,
            settingsStore: settingsStore,
            onChangeTheme: onChangeTheme
        )
        _navigation = State(initialValue: navigation)
    }

    public var body: some View {
        // Size each pane's content before attaching its toolbar. Inheriting
        // compact controls at the split-view root squeezes native toolbar pills.
        // On iPhone the reader is pushed onto the message list's navigation
        // stack as the split view's detail column, not layered over the workspace.
        // A view body takes a declaration here, not an assignment.
        // swiftlint:disable:next redundant_discardable_let
        let _ = newestWindow.update(self)
        mailRootContent
            .environment(\.mailboxChatProfileID, normalizedActiveProfileID)
            .onAppear { newestWindow.appear(self) }
            .onDisappear { newestWindow.disappear() }
            .onChange(of: selectedMessageDestinationUnreadCount, initial: true) { _, count in
                listUnreadCount.value = count
            }
        #if os(macOS)
            // The quick-reply bar keeps its text in memory: closing the main
            // window or quitting saves it as a draft, like a docked reply.
            .background {
                MacDockedComposeTeardownBridge { saveQuickRepliesForTeardown() }
                    .frame(width: 0, height: 0)
            }
        #endif
    }

    private var mailRootContent: some View {
        MailRenderStage { mailRootPresentationContent }
            .mailRootStatusBannerActions(
                onRetryRootStatus: {
                    Task { await retryRootStatusAction() }
                },
                onDismissRootStatus: {
                    clearRootStatus()
                },
                onRetryOffline: {
                    Task { await refreshVisibleMail() }
                },
                onReviewHeldSends: {
                    navigation.presentedSheet = .outbox
                },
                onImportBannerAction: { action in
                    Task { await runImportBannerAction(action) }
                }
            )
            .onChange(of: statusBannerPresentationContext, initial: true) { _, context in
                statusBannerState.setPresentationContext(
                    accountName: context.accountName,
                    placesRetryInSidebar: context.placesRetryInSidebar
                )
            }
            .task(id: ObjectIdentifier(selectedBackend)) {
                outboxPendingCount = 0
                statusBannerState.setHeldSends(nil)
                await refreshOutboxCount()
            }
        #if os(iOS)
            // An uncached link may resolve only after its Inbox page arrives.
            .onChange(of: pendingCompactActivity == nil ? nil : navigation.selectedHeader) { _, header in
                guard let pendingCompactActivity, let header else { return }
                self.pendingCompactActivity = nil
                guard horizontalSizeClass == .compact, navigation.selectedSourceID == pendingCompactActivity.sourceID,
                      header.folderID == pendingCompactActivity.folderID, header.id == pendingCompactActivity.messageID
                else { return }
                openCompactReader(header)
            }
            // A back swipe or the Back button pops the detail column; the
            // system reports it by moving the preferred column off `.detail`.
            .onChange(of: preferredCompactColumn) { _, column in
                // Back to Mailboxes on the cover should also pop the inner list.
                if horizontalSizeClass == .compact, unfoldedEditor == nil {
                    showsUnfoldedList = column != .sidebar
                }
                if column != .detail, compactReaderHeader != nil {
                    compactReaderHeader = nil
                }
                let shouldPresentList = column != .sidebar
                if isCompactListPresented != shouldPresentList {
                    isCompactListPresented = shouldPresentList
                }
                if column != .detail, isCompactReaderDestinationPresented {
                    isCompactReaderDestinationPresented = false
                }
            }
            .onChange(of: isCompactReaderDestinationPresented) { _, isPresented in
                if !isPresented, compactReaderHeader != nil || preferredCompactColumn == .detail {
                    closeCompactReader()
                }
            }
            .onChange(of: isCompactListPresented) { _, isPresented in
                if !isPresented {
                    if isCompactReaderDestinationPresented {
                        isCompactReaderDestinationPresented = false
                    }
                    if compactReaderHeader != nil {
                        compactReaderHeader = nil
                    }
                    if preferredCompactColumn != .sidebar {
                        preferredCompactColumn = .sidebar
                    }
                }
            }
            // Keep reading continuity across live fold/unfold transitions
            // (e.g. iPhone Duo outer cover <-> inner display, iPad Slide Over).
            .onChange(of: workspaceLayout) { previous, current in
                if current.usesDrawer, !previous.usesDrawer {
                    showsPortraitDrawer = unfoldedEditor == .search || navigation.isInSelectionMode
                        || (navigation.selectedMessageID == nil && compactReaderHeader == nil && unfoldedEditor != .reply)
                }
                let browsing = previous.usesDrawer && showsPortraitDrawer
                guard let outcome = MailRootSizeClassTransitionPolicy.transition(
                    from: previous.sizeClass,
                    to: current.sizeClass,
                    compactReaderHeader: compactReaderHeader,
                    selectedHeader: browsing || unfoldedEditor == .search ? nil : navigation.selectedHeader,
                    selectedMessageID: navigation.selectedMessageID,
                    hasSelectedMessageDestination: hasSelectedMessageDestination,
                    readingPanePresentation: readingPanePresentation,
                    currentSplitViewVisibility: splitViewVisibility,
                    wasUsingHingePanes: previous.usesHingePanes,
                    showingMailboxes: !showsUnfoldedList && unfoldedEditor == nil
                ) else { return }
                if let messageID = outcome.selectedMessageIDToPreserve,
                   navigation.selectedMessageID != messageID {
                    navigation.selectedMessageID = messageID
                }
                compactReaderHeader = outcome.compactReaderHeader
                if let column = outcome.preferredCompactColumn {
                    preferredCompactColumn = column
                }
                let shouldPresentReader = outcome.compactReaderHeader != nil
                if isCompactReaderDestinationPresented != shouldPresentReader {
                    isCompactReaderDestinationPresented = shouldPresentReader
                }
                let effectiveColumn = outcome.preferredCompactColumn ?? preferredCompactColumn
                let shouldPresentList = effectiveColumn != .sidebar || shouldPresentReader
                if isCompactListPresented != shouldPresentList {
                    isCompactListPresented = shouldPresentList
                }
                if let visibility = outcome.splitViewVisibility {
                    splitViewVisibility = visibility
                }
            }
        #endif
    }

    private struct StatusBannerPresentationContext: Equatable {
        let accountName: String?
        let placesRetryInSidebar: Bool
    }

    private var statusBannerPresentationContext: StatusBannerPresentationContext {
        #if os(macOS)
        let placesRetryInSidebar = !isMailSidebarHidden && triageSession == nil
        #else
        let placesRetryInSidebar = false
        #endif
        return StatusBannerPresentationContext(
            accountName: selectedSourceSection?.mailbox.email,
            placesRetryInSidebar: placesRetryInSidebar
        )
    }

    /// The status rail rendered inside its own child view so transitions and
    /// sync-progress ticks remain isolated from the 3-pane split hierarchy.
    private var animatedTopChromeStatusRail: some View {
        MailRootTopChromeStatusRail(
            statusBannerState: statusBannerState,
            monitor: monitor
        )
    }

    private var mailRootCacheContent: some View {
        MailRenderStage { mailRootStatusLayout }
        #if os(iOS)
            // Mail and organizers use the same window coordinates for the fold.
            .background {
                HingeDivisionRegionObserver { rootHingeObservation = $0 }
            }
        #endif
            .task(id: visibleSelectedSourceID) {
                await observeImportSyncHealth()
                await loadSelectedSearchSyntax()
            }
            .onDisappear {
                readerSnoozeRequestGeneration += 1
                readerSnoozeLookupTask?.cancel()
                workflowSnoozeReconciliationCoordinator.cancel()
                workflowSnoozeReconciliationTask?.cancel()
                workflowSnoozeReconciliationTask = nil
                stopImportSyncHealthPolling()
                sourceLoadTimeoutTask?.cancel()
                sourceLoadWorkTask?.cancel()
                backendEventRefreshTask?.cancel()
                backendEventRefreshTask = nil
                backgroundAccountRefreshTask?.cancel()
                backgroundAccountRefreshTask = nil
                activeBackgroundAccountRefreshRequestID = nil
                pendingBackgroundAccountIDs.removeAll()
                noReplyFollowUpRefreshTask?.cancel()
                noReplyFollowUpRefreshGeneration += 1
                noReplyFollowUpRefreshRequested = false
                noReplyFollowUpRefreshTask = nil
            }
            .onChange(of: mailboxSourcePreferencesData) { _, data in
                cachedMailboxSourcePreferences = MailboxSourcePreferencesStorage.decode(data) ?? .defaults
            }
            .onChange(of: folderVisibilityPreferencesData) { _, data in
                cachedFolderVisibilityPreferences = FolderVisibilityPreferencesStorage.decode(data) ?? .defaults
            }
            .onChange(of: folderAliasPreferencesData) { _, data in
                cachedFolderAliasPreferences = FolderAliasPreferencesStorage.decode(data) ?? .defaults
            }
            .onChange(of: localMessageWorkflowStateData) { _, data in
                cachedLocalMessageWorkflowState = LocalMessageWorkflowStateStorage.decode(data) ?? .defaults
                scheduleWorkflowSnoozeReconciliation()
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevLocalMessageWorkflowStateDidChange)) { _ in
                let data = settingsStore.data(forKey: LocalMessageWorkflowStateStorage.storageKey) ?? Data()
                if data != localMessageWorkflowStateData { localMessageWorkflowStateData = data }
            }
            .onChange(of: customProfileStorage) { _, rawValue in
                let profiles = MailProfileStorage.decode(rawValue)
                guard profiles != cachedCustomProfiles else { return }
                // Settings changed them: show what the active profile holds now.
                cachedCustomProfiles = profiles
                normalizeActiveProfileID()
                applyActiveProfileSelection()
            }
            .onChange(of: vipSenderData) { _, data in
                cachedVIPSenderEmails = Set(
                    (VIPSenderSettings.decode(data) ?? .defaults).senders.map(\.email)
                )
            }
    }

    private var mailRootLoadingContent: some View {
        MailRenderStage { mailRootCacheContent }
            .task {
                monitor.start()
                scheduleWorkflowSnoozeReconciliation()
            }
            .onChange(of: backendSessionIDs) { previous, _ in handleBackendSessionChange(previousIDs: previous) }
            .onChange(of: sourceSectionsRevision) { _, _ in scheduleWorkflowSnoozeReconciliation() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                scheduleWorkflowSnoozeReconciliation()
            }
            .task(id: backendSessionIDs) { await loadWorkspace(supersedingActiveLoads: true) }
            .task(id: fetchIntervalRaw) { await runPeriodicFetchScheduler() }
            .task(id: rootWorkBlockSnapshot) {
                await recoverFromStaleRootWorkBlockIfNeeded(snapshot: rootWorkBlockSnapshot)
            }
            .onChange(of: navigation.hasCurrentFolderHeaders) { _, hasRows in
                if hasRows, startupPhase.phase == .cachedUsable { startupPhase.advance(to: .interactive) }
            }
            .task(id: startupPhase.phase) {
                switch startupPhase.phase {
                case .cachedUsable:
                    // Empty and uncached folders still need live sync. A cached first page
                    // opens the gate immediately and cancels this fallback.
                    if !navigation.hasCurrentFolderHeaders {
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    if !Task.isCancelled { startupPhase.advance(to: .interactive) }
                case .interactive:
                    try? await Task.sleep(for: .milliseconds(750))
                    if !Task.isCancelled { startupPhase.advance(to: .background) }
                case .cold, .background:
                    break
                }
            }
            // A timeout can leave only some accounts available. A successful
            // retry runs maintenance for the newly available sources.
            .task(id: initialRetentionRevision) {
                guard initialRetentionRevision != nil, !Task.isCancelled else { return }
                await applyRetentionSweep(initial: true)
            }
            // Live change streams start only after first usable content,
            // tear down cleanly on macOS sleep or iOS backgrounding, and
            // reconnect fresh after wake or foregrounding.
            .task(id: liveChangeSubscriptionTaskID) {
                guard startupPhase.allows(.interactive) else { return }
                #if os(macOS)
                guard !isSystemAsleep else { return }
                #else
                guard scenePhase != .background else { return }
                #endif
                await startLiveChangeSubscriptionIfNeeded()
            }
        #if os(macOS)
            .task {
                await observeSystemSleepWake()
            }
        #endif
            // Non-critical startup work waits for background phase.
            .task(id: backendTaskID) {
                guard startupPhase.allows(.background) else { return }
                await bootstrapAvatarPreferences()
                await setupNotifications()
                await refreshOutboxCount()
                await startDeferredBackendStartupWorkIfNeeded()
                await observeMailboxSyncSettingsChanges()
            }
    }

    private func handleBackendSessionChange(previousIDs: [ObjectIdentifier]) {
        if !Set(previousIDs).isSubset(of: Set(backendSessionIDs)) {
            undoQueue.discardAll()
        }
        folderExportController.reconcileSessions(previous: previousIDs, current: backendSessionIDs)
        sourceSectionsRevision += 1
        invalidateSourceLoading()
        backgroundAccountRefreshTask?.cancel()
        backgroundAccountRefreshTask = nil
        activeBackgroundAccountRefreshRequestID = nil
        pendingBackgroundAccountIDs.removeAll()
        let available = Set(sourceSections.filter { backendAccountIDs.contains($0.account.id) }.map(\.id))
        if let source = navigation.selectedSourceID, !backendAccountIDs.contains(source.accountID) {
            navigation.presentedSheet = nil
        }
        navigation.reconcileReaderSources(available)
        sourceSections.removeAll { !backendAccountIDs.contains($0.account.id) }
        if let section = selectedSourceSection {
            applySelectedSourceSection(section)
        } else {
            folders = []
            mailboxes = []
            activeMailboxID = nil
        }
    }

    /// Kept out of `mailRootObservedContent`: one more modifier in that chain
    /// is more than Swift 6.1 type-checks in time.
    private var mailRootSettingsContextStage: some View {
        MailRenderStage { mailRootLoadingContent }
            .onChange(of: initialMailboxSelectionAccountID) { _, accountID in
                guard accountID != nil else { return }
                workspace?.open(.mail)
                presentInitialMailboxSelectionIfNeeded(for: sourceSections)
            }
            // Hiding a mailbox or switching profile moves the account colours
            // in the sidebar, and Settings shows the same ones.
            .onChange(of: visibleSourceSections.map(\.id)) { _, _ in
                onSettingsMailboxContextChange?(settingsMailboxContext)
            }
        #if os(macOS)
            .onChange(of: readyMenuRequest, initial: true) { _, request in
                guard let request, let menu = backgroundMail?.menu, menu.pendingRequest == request else { return }
                switch request {
                case .newMessage:
                    menu.pendingRequest = nil
                    workspace?.open(.mail)
                    presentNewMessage()
                case .inbox, .composeFrom:
                    guard let target = menu.takeTarget(in: sidebarSourceSections),
                          currentBackendsProvider().contains(where: { $0.account.id == target.sourceID.accountID })
                    else { return }
                    workspace?.open(.mail)
                    if case .composeFrom = request {
                        navigation.presentNewMessage(prefill: ComposePrefill(), sourceID: target.sourceID)
                    } else {
                        navigation.searchText = ""
                        navigation.selectFolder(target.folderID, in: target.sourceID)
                    }
                }
            }
            .onChange(of: briefingScope, initial: true) { _, scope in
                backgroundMail?.menu.update(
                    sections: sidebarSourceSections, settings: .load(), allowsCalendar: !scope.restricted
                )
            }
        #endif
    }

    #if os(macOS)
    /// Wait for the target account when a new window loads several accounts in parallel.
    private var readyMenuRequest: BackgroundMailMenu.Request? {
        guard let request = backgroundMail?.menu.pendingRequest, controlActiveState == .key,
              !isExternalModalPresented, canPresentCompose() else { return nil }
        if let source = request.source, isLoadingSources,
           !sourceSections.contains(where: { $0.id == source }) { return nil }
        return request
    }
    #endif

    private var mailRootCoreObservedContent: some View {
        mailRootSettingsContextStage
            .onChange(of: sourceSectionsRevision, initial: true) { _, _ in
                onSettingsMailboxContextChange?(settingsMailboxContext)
                requestNoReplyFollowUpRefresh()
            }
            .onChange(of: sourceSections.map(\.id), initial: true) { _, _ in
                requestNoReplyFollowUpRefresh()
            }
            .modifier(externalInputConsumer)
            .modifier(systemIntegrationModifier)
            .onChange(of: navigation.composePresentationID) {
                handleComposePresentationChange()
            }
            .onChange(of: folderVisibility) {
                handleFolderVisibilityChange()
            }
            .onChange(of: navigation.presentedSheet) { oldSheet, newSheet in
                handlePresentedSheetChange(oldSheet: oldSheet, newSheet: newSheet)
            }
            .onChange(of: navigation.inlineReply != nil) { _, isDocked in
                handleInlineReplyChange(isDocked: isDocked)
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in
                requestNoReplyFollowUpRefresh()
                Task {
                    await notificationCenter.cancelInactiveFollowUpReminders(
                        settingsProvider: { settingsStore.followUpSettings() }
                    )
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevNotificationSettingsDidChange)) { _ in
                // Badge + widget snapshot re-derive from the saved
                // settings, so a previews-off toggle republishes a
                // counts-only widget snapshot immediately (ADR-0083).
                updateUnreadBadge()
            }
            .onReceive(NotificationCenter.default.publisher(for: NotificationActionExecutor.didMutateNotification)) { _ in
                navigation.requestReload()
                updateUnreadBadge()
            }
    }

    private var mailRootObservedContent: some View {
        mailRootCoreObservedContent
            .onReceive(NotificationCenter.default.publisher(for: AppSession.didRequestPanelReplyNotification)) { _ in
                consumePendingPanelReplyRouteIfReady()
            }
            .onAppear {
                consumePendingPanelReplyRouteIfReady()
            }
            .onChange(of: canPresentCompose()) { _, canPresent in
                if canPresent {
                    consumePendingPanelReplyRouteIfReady()
                }
            }
        #if os(iOS)
            // The pushed reader covers the list, and its chevrons follow the loaded order.
            .onNavigationChange(of: \.selectedMessageID, in: navigation) { _ in prepareNextMessage() }
        #endif
            // Read in its own body: read here, every message marked read
            // re-ran this body and the whole window below it (#269).
            .onNavigationChange(of: \.lastLocalUnreadCountDelta, in: navigation) { delta in
                guard let delta else { return }
                applyUnreadCountChange(
                    folderID: delta.folderID,
                    sourceID: delta.sourceID,
                    delta: delta.delta
                )
            }
            .onChange(of: navigation.selectedSourceID) {
                handleSelectedSourceChange()
                onSettingsMailboxContextChange?(settingsMailboxContext)
                Task { await refreshOutboxCount() }
            }
            .onChange(of: navigation.hasActiveSearch) { _, isActive in
                if !isActive {
                    navigation.restoreSearchOriginIfNeeded()
                    navigation.searchFieldScope = .all
                    navigation.searchAllMailboxes = true
                    navigation.isCrossAccountSearchListActive = false
                    syncSelectedFolderForCurrentSource()
                }
            }
            .onChange(of: isCrossAccountFolderSearchActive, initial: true) { wasActive, isActive in
                navigation.isCrossAccountSearchListActive = isActive
                if wasActive, !isActive {
                    syncSelectedFolderForCurrentSource()
                }
            }
            .onChange(of: activeMailboxID) {
                Task { await refreshOutboxCount() }
            }
            .onChange(of: monitor.isOnline) { wasOnline, isOnline in
                handleNetworkStatusChange(wasOnline: wasOnline, isOnline: isOnline)
            }
            .onChange(of: scenePhase) { previousPhase, newPhase in
                handleScenePhaseChange(previousPhase: previousPhase, newPhase: newPhase)
                if newPhase == .active { requestNoReplyFollowUpRefresh() }
            }
            .onChange(of: BrevIntentHandoff.shared.refreshRequestCount) { _, _ in
                // Check Mail enqueues here because openAppWhenRun fires no
                // scene-phase transition when the app is already active.
                Task { await refreshVisibleMail() }
            }
            .onChange(of: navigation.selectedFolderID) { _, selectedFolderID in
                #if os(iOS)
                guard MailCrossAccountSearchPolicy.shouldNavigateCompactOnFolderChange(in: navigation) else { return }
                if selectedFolderID != nil {
                    if navigation.isHomeSelected, compactReaderHeader != nil { return }
                    openSelectedMessagesOnCompact()
                } else {
                    preferredCompactColumn = .sidebar
                    splitViewVisibility = .all
                }
                #endif
            }
    }

    private var mailRootBriefingObservedContent: some View {
        mailRootObservedContent
            .onReceive(NotificationCenter.default.publisher(for: .pimEventsCacheDidChange)) { _ in
                pimBriefingRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .pimTasksCacheDidChange)) { _ in
                pimBriefingRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                syncBriefingDayBucket()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                syncBriefingDayBucket()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
                syncBriefingDayBucket()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    syncBriefingDayBucket()
                }
            }
            .task {
                await observeLocalDayBoundaryForBriefing()
            }
            .onChange(of: briefingScope) { _, scope in
                if loadedBriefingScope != scope {
                    latestProactiveBriefing = .empty
                    hasLoadedTodayBriefing = false
                    invalidateTodayDailyBriefImmediately()
                }
                if codeScope != scope { todayActiveSignInCode = nil }
                #if os(iOS)
                showsHomeAssistant = false
                #endif
            }
            .onChange(of: dailyBriefSettingsKey) { _, newKey in
                if !newKey.isPermitted {
                    invalidateTodayDailyBriefImmediately()
                }
            }
    }

    private var mailRootPresentationContent: some View {
        MailRenderStage { mailRootBriefingObservedContent }
            .accessibilityHidden(isMailBackgroundAccessibilityHidden)
            .modifier(
                MailAuxiliaryPresentationModifier(sheet: sheetBinding) { sheet, close in
                    AnyView(sheetContent(for: sheet, onClose: close))
                }
            )
            .modifier(
                InitialMailboxSelectionPresentationModifier(
                    isPresented: $isInitialMailboxSelectionPresented,
                    sourceSections: initialMailboxSelectionSourceSections,
                    initialPreferences: mailboxSourcePreferences,
                    theme: theme,
                    onSave: saveInitialMailboxSelection,
                    onSkip: finishInitialMailboxSelection
                )
            )
            .alert(folderNamePromptTitle, isPresented: isFolderNamePromptPresented) {
                TextField(folderNameTextFieldTitle, text: $folderNameDraft)
                Button(folderNamePromptActionTitle) {
                    guard let prompt = folderNamePrompt else { return }
                    let name = folderNameDraft
                    folderNamePrompt = nil
                    folderNameDraft = ""
                    Task {
                        await runFolderNamePrompt(prompt, name: name)
                    }
                }
                .disabled(folderNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    folderNamePrompt = nil
                    folderNameDraft = ""
                }
            } message: {
                Text(folderNamePromptMessage)
            }
            .alert(folderConfirmationTitle, isPresented: isFolderConfirmationPresented) {
                Button(folderConfirmationActionTitle, role: .destructive) {
                    guard let confirmation = folderConfirmation else { return }
                    folderConfirmation = nil
                    Task {
                        await runFolderConfirmation(confirmation)
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    folderConfirmation = nil
                }
            } message: {
                Text(folderConfirmationMessage)
            }
            .deleteMailAlert(
                isPresented: isPermanentDeleteAlertPresented,
                item: pendingPermanentDeleteTarget,
                confirmation: { target in
                    MailDeleteConfirmation(
                        headers: [target.header],
                        folders: moveFolders(for: target.sourceID ?? navigation.selectedSourceID)
                    )
                },
                onDelete: { target in
                    pendingPermanentDeleteTarget = nil
                    Task {
                        guard canStartCommandMutation() else {
                            rootStatus = MailRootStatus(message: String(
                                localized: "Another mail action is still running. Wait for it to finish and try again.",
                                bundle: .module
                            ))
                            return
                        }
                        guard prepareDetachedCommandContext(
                            .init(command: .delete, header: target.header, sourceID: target.sourceID),
                            isPermanentDeleteConfirmed: true
                        ) else { return }
                        await trash(header: target.header, confirmedPermanent: true)
                    }
                }
            )
            .sheet(item: $pendingReaderSnoozeTarget) { target in
                // Snooze-time picker for detached-window / consolidated-reader
                // snooze actions; hosted here for the owning reader command handler.
                SnoozePickerView(
                    header: target.header,
                    sourceID: readerWorkflowSourceID(for: target.sourceID),
                    onConfirm: { wakeAt in
                        pendingReaderSnoozeTarget = nil
                        readerSnooze(header: target.header, sourceID: target.sourceID, until: wakeAt)
                    },
                    onCancel: {
                        pendingReaderSnoozeTarget = nil
                    }
                )
                .brevSheetAppearance(theme)
            }
            .blockSenderAlert(
                isPresented: isReaderBlockSenderAlertPresented,
                item: pendingReaderBlockSenderTarget,
                address: \.header.from.email,
                // Dismissal clears the pending target before an asynchronous action can read it.
                onBlock: { target in Task { await confirmReaderBlockSender(target: target, afterGrant: false) } }
            )
            .accountPermissionPrompt($readerBlockSenderPermission) {
                guard let target = readerBlockSenderRetryTarget else { return }
                readerBlockSenderRetryTarget = nil
                await confirmReaderBlockSender(target: target, afterGrant: true)
            }
            .confirmationDialog(
                String(localized: "importMail.action", bundle: .module),
                isPresented: isImportDestinationPromptPresented,
                titleVisibility: .visible
            ) {
                if let request = pendingImportRequest {
                    // ADR-0077: local folder is the default destination.
                    Button {
                        pendingImportRequest = nil
                        Task { await runImport(request, destination: .local) }
                    } label: {
                        Text(
                            String(
                                localized: "New local folder “\(request.folderName(avoiding: []))”",
                                bundle: .module
                            )
                        )
                    }
                    Button {
                        pendingImportRequest = nil
                        Task { await runImport(request, destination: .account) }
                    } label: {
                        Text(
                            String(
                                localized: "New folder in \(selectedBackend.account.displayName)",
                                bundle: .module
                            )
                        )
                    }
                    Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                        pendingImportRequest = nil
                    }
                }
            } message: {
                Text(String(localized: "Choose where to import these messages.", bundle: .module))
            }
    }

    // Keep the session, draft and refresh tasks above the switch. Only the
    // visible Mail panes should publish mail-specific keyboard commands.
    @ViewBuilder
    private var mailRootStatusLayout: some View {
        #if os(macOS)
        workspacePanes
            // Measured here, where the view outlives a switch to Calendar or triage.
            .onGeometryChange(for: Bool.self) { proxy in
                MailContextColumnVisibility.isNarrow(width: proxy.size.width)
            } action: { isNarrowWindow = $0 }
            .onChange(of: usesInspectorOverlay) { inspectorOverlayPresented = false }
            .workspaceDock(selection: switcherWorkspace?.selection, width: switcherWidth)
        #else
        workspacePanes.workspaceDock(
            selection: switcherWorkspace?.selection,
            placement: workspaceDockPlacement,
            action: dockHostsCompose ? WorkspaceDockAction(
                title: String(localized: "Compose", bundle: .module),
                symbol: "square.and.pencil",
                isEnabled: canPresentCompose(),
                perform: presentNewMessage
            ) : nil
        )
        #endif
    }

    #if os(iOS)
    private var workspaceDockPlacement: WorkspaceDockPlacement {
        workspace == nil ? .bottom : .resolve(
            size: rootHingeObservation.containerSize, isPad: UIDevice.current.userInterfaceIdiom == .pad,
            division: rootHingeObservation.organizerDivision?.orientation
        )
    }

    /// Whether New Message sits beside the dock, so no Mail toolbar repeats it. An open
    /// message hides the dock but leaves this as it is: the list below must not change its
    /// toolbar while the message slides over it.
    private var dockHostsCompose: Bool {
        guard let workspace, workspace.route.section == .mail, triageSession == nil, unfoldedEditor == nil else {
            return false
        }
        return WorkspaceDockAction.fits(workspaceDockPlacement)
    }
    #endif

    // All sections use one window-level switcher.
    private var switcherWorkspace: BrevWorkspace? {
        guard let workspace else { return nil }
        guard workspace.route.section == .mail else { return workspace }
        guard triageSession == nil else { return nil }
        #if os(macOS)
        return navigation.isReadingFocused ? nil : mailWorkspace
        #else
        guard !navigation.isInSelectionMode, !isCompactReaderPresented,
              unfoldedEditor == nil else { return nil }
        return workspace
        #endif
    }

    @ViewBuilder
    private var workspacePanes: some View {
        // Read the observable route here. The switcher's binding updates its
        // selection, but does not invalidate a parent that only holds the binding.
        if let workspace, workspace.route.section != .mail {
            workspace.screen(for: workspace.route.section)
            #if os(iOS)
                .environment(\.organizerHinge, rootHingeObservation)
            #endif
        } else {
            mailRootCommandContextContent
                .environment(\.brevWorkspace, mailWorkspace)
        }
    }

    private var mailPaneLayout: some View {
        #if os(macOS)
        // NavigationSplitView does not consistently propagate a top safe-area
        // inset to every desktop column. Stack the rail so it reserves space.
        VStack(spacing: 0) {
            animatedTopChromeStatusRail
            mailWorkspaceChrome
        }
        #else
        // iOS mounts the rail inside each pane (`topChromeStatusRailInset`):
        // a safe-area inset around the whole split view lands inside the
        // nav-bar band on iOS 26+, covering that column's back button, title
        // and actions — invisible to VoiceOver and dead to touch.
        mailWorkspaceChrome
        #endif
    }

    private var mailRootCommandContextContent: some View {
        MailRenderStage { mailPaneLayout }
        #if os(macOS)
            .focusedSceneValue(\.mailPaletteMailboxContext, MailPaletteMailboxContext(
                sections: { sidebarSourceSections },
                select: { source, folderID in
                    guard navigation.presentedSheet == nil, !isCommandMutationBlocked,
                          let section = sidebarSourceSections.first(where: { $0.id == source }), section.loadError == nil,
                          section.folders.contains(where: { $0.id == folderID }) else { return }
                    if triageSession != nil {
                        exitTriage()
                    }
                    navigation.selectFolder(folderID, in: source)
                },
                workspaceDestinations: { mailPaletteWorkspaceDestinations() }
            ))
        #endif
            .focusedSceneValue(\.mailNavigation, triageSession == nil ? navigation : triageReaderNavigation)
            .focusedSceneValue(\.mailBackend, selectedBackend)
            .focusedSceneValue(\.mailFolders, folders)
            .focusedSceneValue(\.refreshSelectedMailFolder, mailRefreshAction)
            .focusedSceneValue(\.mailMessageCommandActions, mailMessageCommandActions)
            .focusedSceneValue(\.mailComposePresentationActions, composeActions(forReader: triageSession == nil))
            .focusedSceneValue(\.mailImportAction, mailImportAction)
            .focusedSceneValue(\.mailFolderExportAction, mailFolderExportAction)
            .focusedSceneValue(\.mailContextColumnAction, mailContextCommandAction)
            .focusedSceneValue(\.mailTriageAction, mailTriageAction)
            // iPadOS Help menu opens the shortcuts reference as a sheet (#79).
            .focusedSceneValue(\.mailHelpActions, MailHelpActions(
                keyboardShortcuts: {
                    guard navigation.presentedSheet == nil else { return }
                    navigation.presentedSheet = .keyboardShortcuts
                }
            ))
            .environment(\.undoQueue, undoQueue)
            // Published on iOS too: `MailUndoCommands` registers ⌘Z for iPad
            // hardware keyboards from the same focused value.
            .focusedSceneValue(\.mailUndoActions, MailUndoCommandActions(
                canUndo: { undoQueue.canUndo && !isCommandMutationBlocked && activeCommandMutationRequest == nil },
                onUndo: { performUndo() }
            ))
            .readerCommandHandler(handleDetachedMessageCommand)
            .overlay(alignment: .bottom) { undoToastOverlay }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MailRootFolderExportInset(controller: folderExportController)
            }
    }

    private func performUndo(retry: Bool = false) {
        guard !isCommandMutationBlocked, activeCommandMutationRequest == nil else { return }
        let task = retry ? undoQueue.retry() : undoQueue.undo()
        guard let task else { return }
        Task {
            if await task.value {
                navigation.requestReload()
                await loadFolders()
            }
        }
    }

    /// The workspace-level toast. On iPhone the pushed reader hosts its own
    /// copy above its bottom bar, so this one steps aside while it is open.
    @ViewBuilder
    private var undoToastOverlay: some View {
        #if os(iOS)
        if isCompactReaderPresented || undoToastSitsInReaderColumn {
            EmptyView()
        } else {
            // Clears the workspace dock or the selection toolbar instead of
            // covering it (the bar is about 56 pt tall plus its margin).
            undoToastContent(bottomPadding: BrevSpacing.xl + 40)
        }
        #else
        if !undoToastSitsInReaderColumn { undoToastContent() }
        #endif
    }

    /// Beside a list the toast belongs to the message column. Centered in the window it
    /// would lie across the line between the two.
    private var undoToastSitsInReaderColumn: Bool {
        guard triageSession == nil, (workspace?.route.section ?? .mail) == .mail,
              !navigation.isAssistantSelected else { return false }
        #if os(iOS)
        return horizontalSizeClass == .regular && unfoldedDivision == nil && unfoldedEditor == nil
            && readingPanePresentation == .splitDetailColumn
        #else
        // Subscriptions and All Attachments fill the window without a reader.
        return !showsStandaloneBrowser
        #endif
    }

    /// Changes whenever a different toast should replace the visible one.
    private var undoToastIdentity: String {
        "\(undoQueue.current?.id.uuidString ?? "-")|\(undoQueue.errorMessage ?? "-")|\(toastState.ephemeralToast?.id.uuidString ?? "-")"
    }

    private func undoToastContent(bottomPadding: CGFloat = BrevSpacing.xl) -> some View {
        MailRootToastOverlay(
            undoQueue: undoQueue,
            toastState: toastState,
            isCommandBlocked: isCommandMutationBlocked || activeCommandMutationRequest != nil,
            bottomPadding: bottomPadding,
            onUndo: { performUndo() },
            onRetry: { performUndo(retry: true) }
        )
    }

    #if os(iOS)
    /// The assistant offers one Undo for a bulk archive, so its sheets show the toast too.
    private func hostingUndoToast(_ content: some View) -> some View {
        content.mailSheetToast {
            undoToastContent(bottomPadding: BrevSpacing.sm)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: undoToastIdentity)
        }
    }
    #endif

    @ViewBuilder
    private var mailWorkspaceChrome: some View {
        #if os(macOS)
        mailContextWorkspace
            .background {
                nativeToolbarBridge
            }
        #else
        ZStack {
            if let triageSession {
                triageWorkspace(triageSession)
            } else if unfoldedDivision != nil || unfoldedEditor != nil {
                MailHingePanes(division: unfoldedDivision, editor: $unfoldedEditor, showsDrawer: $showsPortraitDrawer) {
                    unfoldedMailboxPane
                } reader: {
                    readingPaneDetailPane
                }
            } else {
                mailSplitView
            }
        }
        .background {
            nativeToolbarBridge
        }
        .sheet(isPresented: $showsHomeAssistant) {
            NavigationStack {
                hostingUndoToast(assistantDestinationPane)
                    .navigationTitle(Text("Ask Brev", bundle: .module))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done", bundle: .module)) { showsHomeAssistant = false }
                        }
                    }
            }
            .brevSheetAppearance(theme)
        }
        .sheet(isPresented: $isMailContextSheetPresented) {
            // iOS has no trailing column to host the Mail Context; the
            // mailbox chat half of the shared column presents as a sheet
            // instead, with the same scope/search wiring the macOS
            // inspector uses.
            let chatBackend = selectedBackend
            NavigationStack {
                hostingUndoToast(MailboxChatPanel(
                    scope: MailContextColumnScopePolicy.chatScope(
                        selectedHeader: navigation.selectedHeader,
                        focusedFolder: selectedFolder
                    ),
                    sourceID: navigation.selectedSourceID,
                    senderDisplayName: navigation.selectedHeader?.from.name,
                    aiBackend: chatAIBackend,
                    aiRouteRevision: aiBackendsGeneration,
                    actionFolders: mailboxActionFolders(for: navigation.selectedSourceID),
                    focusedFolder: selectedFolder,
                    focusedFolderDisplayName: selectedFolder.flatMap { mailContextFolderNameByID[$0.id] },
                    actionSourceScope: mailboxActionSourceScope(for: navigation.selectedSourceID),
                    supportsAllMailArchive: backend(for: navigation.selectedSourceID).capabilities.contains(.labels),
                    executeAction: { plan in
                        try await executeMailboxAction(plan: plan)
                    },
                    toolRuntime: briefingScope.restricted ? nil : mailboxToolRuntime,
                    memoryStore: briefingScope.restricted ? nil : agentMemoryStore,
                    activeContext: MailboxAgentActiveContext(
                        accountID: navigation.selectedSourceID?.accountID,
                        sourceID: navigation.selectedSourceID,
                        selectedMessageID: navigation.selectedHeader?.id,
                        selectedThreadID: navigation.selectedHeader?.threadID,
                        selectedSenderName: navigation.selectedHeader?.from.name,
                        selectedSenderEmail: navigation.selectedHeader?.from.email,
                        selectedFolderID: navigation.selectedHeader?.folderID ?? selectedFolder?.id,
                        selectedFolderName: selectedFolder?.name
                    ),
                    undoQueue: undoQueue,
                    search: { query, sourceID in
                        if let sourceID {
                            return try await chatBackend.search(query, sourceID: sourceID)
                        }
                        return try await chatBackend.search(query)
                    },
                    threadSearch: MailboxChatSearchBridge.threadSearch(
                        backend: chatBackend, anchor: navigation.selectedHeader, sourceID: navigation.selectedSourceID
                    ),
                    onOpenCitation: { citation in
                        openMailContextMessage(citation.recentItem)
                    },
                    onOpenSettings: onOpenSettings,
                    onScheduleFollowUpReminder: scheduleCommittedFollowUpReminder
                ))
                .navigationTitle(Text("Ask Brev", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            isMailContextSheetPresented = false
                        } label: {
                            Text("Done", bundle: .module)
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .brevSheetAppearance(theme)
        }
        #endif
    }

    #if os(iOS)
    /// iOS presents the Mail Context column as a sheet (no trailing column).
    @State private var isMailContextSheetPresented = false
    @BrevPreference(MailNavigationState.launchHomeKey) private var opensHomeAtLaunch = false
    @State private var showsHomeAssistant = false
    #endif

    private var mailContextCommandAction: MailContextColumnAction {
        #if os(macOS)
        MailContextColumnAction(isPresented: showsMailInspector, action: toggleMailInspector)
        #else
        MailContextColumnAction(isPresented: isMailContextColumnPresented) {
            isMailContextColumnPresented.toggle()
        }
        #endif
    }

    private var mailTriageAction: MailTriageAction {
        MailTriageAction(
            isActive: triageSession != nil,
            isAvailable: triageSession != nil
                || (!sidebarSourceSections.isEmpty && !isCommandMutationBlocked && navigation.inlineReply == nil),
            toggle: {
                if triageSession != nil {
                    exitTriage()
                } else {
                    Task { await startTriage() }
                }
            }
        )
    }

    #if os(macOS)
    private func mailPaletteWorkspaceDestinations() -> [MailPaletteWorkspaceDestination] {
        guard navigation.presentedSheet == nil, !isCommandMutationBlocked else { return [] }
        return MailPaletteWorkspaceDestination.build(
            canOpenAssistant: selectedAIBackend != nil && navigation.inlineReply == nil,
            canStartTriage: triageSession == nil && !sidebarSourceSections.isEmpty && navigation.inlineReply == nil,
            openAssistant: {
                guard navigation.presentedSheet == nil, !isCommandMutationBlocked,
                      selectedAIBackend != nil, navigation.inlineReply == nil else { return }
                let preservedSourceID = navigation.selectedSourceID
                    ?? preferredDefaultSection(in: visibleSourceSections)?.id
                if triageSession != nil {
                    exitTriage()
                }
                navigation.selectAssistantDestination(preserving: preservedSourceID)
            },
            openToday: {
                guard navigation.presentedSheet == nil, !isCommandMutationBlocked else { return }
                if triageSession != nil {
                    exitTriage()
                }
                navigation.selectTodaySmartView()
            },
            startTriage: {
                guard navigation.presentedSheet == nil, !isCommandMutationBlocked,
                      triageSession == nil, navigation.inlineReply == nil else { return }
                Task { await startTriage() }
            },
            openSubscriptions: {
                guard navigation.presentedSheet == nil, !isCommandMutationBlocked else { return }
                if triageSession != nil {
                    exitTriage()
                }
                navigation.selectSubscriptionsSmartView()
            }
        )
    }
    #endif

    private func triageArchiveFolder(for item: TriageItem) -> Folder? {
        let sourceFolders = sidebarSourceSections.first { $0.id == item.sourceID }?.folders ?? folders
        return MailArchiveFolderPolicy.resolve(
            in: sourceFolders,
            capabilities: backend(for: item.sourceID).capabilities
        )
    }

    private func triageSourceFolder(for item: TriageItem) -> Folder {
        let sourceFolders = sidebarSourceSections.first { $0.id == item.sourceID }?.folders ?? folders
        return sourceFolders.first { $0.id == item.header.folderID }
            ?? Folder(id: item.header.folderID, name: item.header.folderID, role: .custom)
    }

    private func triageCanSnooze(_ item: TriageItem?) -> Bool {
        guard let item else { return false }
        let role = triageSourceFolder(for: item).role
        return role != .drafts && role != .trash && role != .spam
    }

    @ViewBuilder
    private func triageWorkspace(_ session: TriageSession) -> some View {
        let current = session.currentItem
        let currentOwner = current.map { backend(for: $0.sourceID) } ?? selectedBackend
        let currentUnfilteredSection = current.flatMap { item in
            visibleSourceSections.first { $0.id == item.sourceID }
        }
        let currentUnfilteredFolders = currentUnfilteredSection?.folders ?? folders
        let canArchive = current.map { item in
            guard let archive = triageArchiveFolder(for: item),
                  !item.threadHeaders.contains(where: \.isOnlyOnThisDevice) else { return false }
            return item.header.folderID != archive.id
        } ?? false
        let canReply = current != nil && currentOwner.capabilities.contains(.smtpOAuth)
        let isKeySuspended = navigation.presentedSheet != nil
            || isCommandMutationBlocked
            || pendingReaderSnoozeTarget != nil
            || pendingReaderBlockSenderTarget != nil

        TriageView(
            session: session,
            canArchive: canArchive,
            canSnooze: triageCanSnooze(current),
            canReply: canReply,
            isKeyHandlingSuspended: isKeySuspended,
            onArchive: {
                Task { await archiveTriageItem(in: session) }
            },
            onSnooze: {
                snoozeTriageItem(in: session)
            },
            onReply: {
                replyTriageItem(in: session)
            },
            onSkip: {
                session.skipCurrent(registeringUndoIn: undoQueue)
            },
            onDone: {
                exitTriage()
            },
            onUndo: {
                performUndo()
            },
            onPreloadNext: {
                preloadNextTriageItem(in: session)
            }
        ) { item, preloadedBody in
            let owner = backend(for: item.sourceID)
            let sourceSection = sidebarSourceSections.first { $0.id == item.sourceID }
            let sourceFolders = sourceSection?.folders ?? folders
            Group {
                if owner.groupsMessagesIntoThreads, item.threadHeaders.count > 1 {
                    ThreadConversationView(
                        threadHeaders: item.threadHeaders,
                        backend: owner,
                        sourceID: item.sourceID,
                        mailboxLabel: sourceSection?.mailbox.email,
                        navigation: triageReaderNavigation,
                        isWorkBlocked: isCommandMutationBlocked || isReaderComposeBlocked,
                        allFolders: sourceFolders,
                        canFileLocally: localBackend != nil,
                        aiBackend: aiBackend(for: owner.account),
                        triageStore: onDeviceThreadTriageStore,
                        calendarSnapshotProvider: calendarSnapshotProvider,
                        inviteReconciler: inviteReconciler,
                        readerFooter: nil
                    )
                } else {
                    MessageDetailView(
                        backend: owner,
                        sourceID: item.sourceID,
                        header: item.header,
                        navigation: triageReaderNavigation,
                        allFolders: sourceFolders,
                        isWorkBlocked: isMessageWorkBlocked || isReaderComposeBlocked,
                        isMutationWorkBlocked: isCommandMutationBlocked,
                        canFileLocally: localBackend != nil,
                        inviteReconciler: inviteReconciler,
                        contactActions: senderContactActions,
                        driveFeature: driveFeature,
                        readerFooter: nil,
                        preloadedBody: preloadedBody
                    )
                }
            }
        }
        .modifier(SenderWarningHistoryModifier(
            backend: currentOwner,
            sourceID: current?.sourceID,
            folders: currentUnfilteredFolders,
            mailboxEmail: currentUnfilteredSection?.mailbox.email,
            contactActions: senderContactActions
        ))
        .onChange(of: session.currentItem?.id) { _, _ in
            session.syncReaderNavigation(triageReaderNavigation)
        }
    }

    private func startTriage() async {
        guard triageSession == nil, navigation.inlineReply == nil else { return }
        let returnPosition = TriageReturnPosition(
            selectedSourceID: navigation.selectedSourceID,
            selectedFolderID: navigation.selectedFolderID,
            selectedMessageID: navigation.selectedMessageID,
            isUnifiedInboxSelected: navigation.isUnifiedInboxSelected,
            isSmartViewSelected: navigation.isSmartViewSelected
        )

        var entries: [(MailSourceID, MessageHeader)] = []
        if !navigation.currentFolderHeaders.isEmpty {
            let fallbackSource = navigation.selectedSourceID
                ?? preferredDefaultSection(in: visibleSourceSections)?.id
                ?? MailSourceID(accountID: selectedBackend.account.id, mailboxID: selectedBackend.account.id)
            entries = navigation.currentFolderHeaders.map { (fallbackSource, $0) }
        } else {
            // Strictly cache-only: entering Triage never triggers unrequested
            // provider network fetches (ADR-0006).
            for section in sidebarSourceSections {
                let owner = backend(for: section.id)
                guard let inbox = section.folders.first(where: { $0.role == .inbox }) else { continue }
                if let cached = try? await owner.cachedMessageHeaders(in: inbox, sourceID: section.id), !cached.isEmpty {
                    entries.append(contentsOf: cached.map { (section.id, $0) })
                }
            }
            entries.sort { lhs, rhs in
                if lhs.1.date != rhs.1.date { return lhs.1.date > rhs.1.date }
                return lhs.1.id < rhs.1.id
            }
        }

        let items = TriageQueueBuilder.build(
            entries: entries,
            workflowState: localMessageWorkflowStateBinding.wrappedValue
        )
        let session = TriageSession(items: items, returnPosition: returnPosition)
        session.syncReaderNavigation(triageReaderNavigation)
        triageSession = session
    }

    private func exitTriage() {
        guard let session = triageSession else { return }
        session.cancelPreload()
        triageSession = nil
        let ret = session.returnPosition
        // Restore browsing state if a reader context-menu action shifted
        // `navigation` away from Unified Inbox or the original folder during Triage.
        if ret.isUnifiedInboxSelected, !navigation.isUnifiedInboxSelected {
            navigation.restoreUnifiedInbox(
                sourceID: ret.selectedSourceID,
                folderID: ret.selectedFolderID,
                messageID: ret.selectedMessageID
            )
        } else if !ret.isUnifiedInboxSelected, !ret.isSmartViewSelected,
                  navigation.selectedFolderID != ret.selectedFolderID || navigation.selectedSourceID != ret.selectedSourceID {
            navigation.selectFolder(ret.selectedFolderID, in: ret.selectedSourceID)
            navigation.selectedMessageID = ret.selectedMessageID
        }
        navigation.requestReload()
    }

    private func archiveTriageItem(in session: TriageSession) async {
        guard let item = session.currentItem,
              let archiveFolder = triageArchiveFolder(for: item),
              item.header.folderID != archiveFolder.id
        else { return }
        let owner = backend(for: item.sourceID)
        let originalFolder = triageSourceFolder(for: item)
        let messageIDs = item.threadHeaders.map(\.id)

        let succeeded = await session.archiveCurrent(undoQueue: undoQueue) { _ in
            let receipt = try await owner.moveWithUndo(
                messageIDs: messageIDs,
                from: originalFolder,
                to: archiveFolder,
                sourceID: item.sourceID
            )
            guard let receipt else { return nil }
            return {
                try await receipt.restore()
            }
        }
        if succeeded {
            navigation.removeHeaders(ids: Set(messageIDs))
            await loadFolders()
            preloadNextTriageItem(in: session)
        }
    }

    private func snoozeTriageItem(in session: TriageSession) {
        let didSnooze = session.snoozeCurrentUntilTomorrow(undoQueue: undoQueue) { item, wakeDate in
            let previousState = localMessageWorkflowStateBinding.wrappedValue
            var updated = previousState
            for member in item.threadHeaders {
                updated = LocalMessageWorkflowStatePolicy.snoozing(
                    SourceMessageID(sourceID: item.sourceID, messageID: member.id),
                    until: wakeDate,
                    in: updated
                )
            }
            localMessageWorkflowStateBinding.wrappedValue = updated
            return {
                localMessageWorkflowStateBinding.wrappedValue = previousState
            }
        }
        if didSnooze {
            preloadNextTriageItem(in: session)
        }
    }

    private func replyTriageItem(in session: TriageSession) {
        guard let item = session.currentItem else { return }
        presentReply(to: item.header, sourceID: item.sourceID)
    }

    private func preloadNextTriageItem(in session: TriageSession) {
        guard let next = session.nextItem else { return }
        let owner = backend(for: next.sourceID)
        guard let cacheProvider = owner.extensionService(CachedMessageBodyProviding.self) else { return }
        let messageID = next.header.id
        let sourceID = next.sourceID
        session.schedulePreloadNext { _ in
            await cacheProvider.cachedBody(for: messageID, sourceID: sourceID)
        }
    }

    private var mailRefreshAction: MailRefreshAction {
        MailRefreshAction(
            isRefreshing: activeRefreshRequest != nil,
            isBlocked: isRefreshBlocked || visibleRefreshTarget == nil
        ) {
            await refreshVisibleMail()
        }
    }

    private var mailMessageCommandActions: MailMessageCommandActions {
        MailMessageCommandActions(
            isPerformingMutation: activeCommandMutationRequest != nil,
            isBlocked: isCommandMutationBlocked || triageSession != nil,
            canFileLocally: localBackend != nil,
            toggleRead: { header in
                await toggleRead(for: header)
            },
            toggleStar: { header in
                await toggleStar(for: header)
            },
            archive: { header in
                await archive(header: header)
            },
            move: { header, destination in
                await move(header: header, to: destination)
            },
            setJunk: { header, isJunk in
                await setJunk(isJunk, for: header)
            },
            delete: { header in
                await trash(header: header)
            }
        )
    }

    private var mailFolderExportAction: MailFolderExportAction? {
        guard !navigation.isUnifiedInboxSelected, !navigation.isSmartViewSelected,
              let folder = selectedFolder, let section = selectedSourceSection else { return nil }
        let owner = backend(for: section.id)
        let exporter = MailFolderExporter(backend: owner, sourceID: section.id, folder: folder)
        let title = "\(folder.name) · \(section.title)"
        let sessionToken = folderExportController.sessionToken
        return MailFolderExportAction(folderName: folder.name, sourceTitle: title,
                                      isAvailable: owner.extendedCapabilities.contains(.rawMessageBytes)
                                          && !folderExportController.isRunning && !isCommandMutationBlocked) { url in
            folderExportController.start(exporter, to: url, format: .mbox, sourceTitle: title, sessionToken: sessionToken)
        }
    }

    private var mailImportAction: MailImportAction {
        MailImportAction(isBlocked: isCommandMutationBlocked) { request in
            Task {
                await importMail(request)
            }
        }
    }

    private func handleComposePresentationChange() {
        guard navigation.presentedSheet == .compose else { return }
        startComposeCompletionRequest(composePresentationID: navigation.composePresentationID)
    }

    /// The docked reply opened or closed (#302). While it is open the reading
    /// pane keeps its layout, because switching layouts would rebuild the
    /// composer and lose unsaved text. Closing it refreshes like closing the
    /// compose sheet.
    private func handleInlineReplyChange(isDocked: Bool) {
        #if os(macOS)
        workspace?.route.hasDockedReply = isDocked
        #endif
        if isDocked {
            dockedReadingPanePresentation = MailRootReadingPanePresentationPolicy.presentation(
                for: readingPanePlacementRaw
            )
            return
        }
        dockedReadingPanePresentation = nil
        Task { await refreshAfterSheetDismissalIfNeeded() }
        Task { await refreshOutboxCount() }
    }

    private func handleFolderVisibilityChange() {
        syncSelectedFolderForCurrentSource()
    }

    private func handlePresentedSheetChange(
        oldSheet: MailNavigationState.Sheet?,
        newSheet: MailNavigationState.Sheet?
    ) {
        if newSheet != .compose {
            activeComposeCompletionRequest = nil
        }
        if newSheet == nil {
            Task { await refreshAfterSheetDismissalIfNeeded() }
            Task { await refreshOutboxCount() }
        }
    }

    private func handleSelectedSourceChange() {
        if activeFolderLoadRequest?.sourceID != navigation.selectedSourceID { activeFolderLoadRequest = nil }
        if activeMailboxLoadRequest?.sourceID != navigation.selectedSourceID { activeMailboxLoadRequest = nil }
        if let request = activeCommandMutationRequest, request.sourceID != navigation.selectedSourceID {
            finishCommandMutation(request)
        }
        // Drop any in-flight sync indicator from the previous account so it
        // doesn't linger over the newly selected one.
        syncProgress = nil
        selectedSearchSyntaxDescription = nil
        syncSelectedSourceState()
    }

    private func handleNetworkStatusChange(wasOnline: Bool, isOnline: Bool) {
        if wasOnline == false, isOnline == true {
            Task { await refreshVisibleMail() }
            Task { await refreshOutboxCount() }
        }
    }

    private func handleScenePhaseChange(previousPhase: ScenePhase, newPhase: ScenePhase) {
        #if os(iOS)
        if newPhase == .background {
            // Quick replies live in memory, and iOS may end Brev any time now.
            saveQuickReplies(isTeardown: false)
            ComposeBackgroundTime.finishPendingSaves()
        }
        #endif
        let now = Date()
        guard MailRootForegroundRefreshPolicy.shouldRefresh(
            wasActive: previousPhase == .active,
            isActive: newPhase == .active,
            lastRefreshAt: lastAutomaticForegroundRefreshAt,
            now: now
        ) else {
            return
        }
        lastAutomaticForegroundRefreshAt = now
        Task { await refreshVisibleMail() }
    }

    private var mailSplitView: some View {
        mailSplitViewColumns
        #if os(iOS)
        // In portrait the automatic iPad style can launch into a full-screen
        // empty reader. Give the message list a column while room permits.
        .navigationSplitViewStyle(.balanced)
        .task {
            // In portrait, iPadOS restores the two-column split before it
            // can present an open Mailboxes overlay on return from an organizer.
            guard horizontalSizeClass == .regular, splitViewVisibility == .all,
                  UIDevice.current.userInterfaceIdiom == .pad else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            splitViewVisibility = .all
        }
        #else
        .modifier(ReaderFocusVisibility(
                visibility: $splitViewVisibility, focused: navigation.isReadingFocused, columns: mailSplitColumnCount
            ))
            .onChange(of: mailSplitColumnCount) { oldCount, newCount in
                navigation.isReadingFocused = false
                splitViewVisibility = MailRootSidebarTogglePolicy.normalized(
                    splitViewVisibility,
                    fromColumnCount: oldCount,
                    toColumnCount: newCount
                )
            }
        #endif
    }

    /// Opening a browser row switches to its owning folder. Leave the reader mounted for an open draft.
    private var showsStandaloneBrowser: Bool {
        #if os(macOS)
        (navigation.isSubscriptionsSelected || navigation.isAllAttachmentsSelected
            || selectedSavedSearch?.kind == .attachmentSearch)
            && navigation.inlineReply == nil && navigation.selectedMessageID == nil
        #else
        false
        #endif
    }

    @ViewBuilder
    private var mailSplitViewColumns: some View {
        if navigation.isAssistantSelected || showsStandaloneBrowser {
            NavigationSplitView(
                columnVisibility: $splitViewVisibility,
                preferredCompactColumn: $preferredCompactColumn
            ) {
                sidebarPane
            } detail: {
                Group {
                    if showsStandaloneBrowser {
                        messageListPane
                    } else {
                        assistantDestinationPane
                        #if os(macOS)
                        .padding(.bottom, switcherInset(in: .assistant))
                        #else
                        .workspaceColumnDock(visible: dockColumn == .assistant)
                        #endif
                        #if os(macOS) && compiler(>=6.2)
                        .brevMailFallbackToolbar { sidebarToggleToolbar(in: .assistant) }
                        #endif
                    }
                }
                #if os(macOS)
                .modifier(mailInspector)
                #endif
            }
        } else {
            switch readingPanePresentation {
            case .splitDetailColumn:
                #if os(iOS)
                if horizontalSizeClass == .compact {
                    // iOS 27's 3-column `NavigationSplitView` caches one compact
                    // detail hosting controller whose SwiftUI `.task` / `.onAppear`
                    // lifecycle stalls on subsequent pushes after a pop. Driving
                    // compact iPhone navigation with `NavigationStack` and `$state`
                    // bindings (never `Binding(get:set:)`, which SwiftUI invalidates
                    // on every environment pass) pushes a fresh destination controller
                    // on every message open while keeping regular-width split intact.
                    NavigationStack {
                        sidebarPane
                            .accessibilityHidden(isCompactListPresented)
                            .navigationDestination(isPresented: $isCompactListPresented) {
                                messageListPane
                                    .accessibilityHidden(isCompactReaderDestinationPresented)
                                    .background {
                                        CompactReaderWebViewPrewarmer(recycler: readerWebViewRecycler)
                                    }
                                    .navigationDestination(isPresented: $isCompactReaderDestinationPresented) {
                                        MailRenderStage { compactReaderDestinationContent }
                                    }
                            }
                    }
                } else {
                    NavigationSplitView(
                        columnVisibility: $splitViewVisibility,
                        preferredCompactColumn: $preferredCompactColumn
                    ) {
                        sidebarPane
                    } content: {
                        messageListPane
                    } detail: {
                        splitDetailPane
                    }
                }
                #else
                NavigationSplitView(
                    columnVisibility: $splitViewVisibility,
                    preferredCompactColumn: $preferredCompactColumn
                ) {
                    sidebarPane
                } content: {
                    messageListPane
                } detail: {
                    splitDetailPane
                        .padding(.bottom, switcherInset(in: .reader))
                        .anchorPreference(key: ReaderEdgeKey.self, value: .bounds) { $0 }
                        .background(ReaderListCollapse(focused: navigation.isReadingFocused))
                        .frame(minWidth: readerMinimumWidth)
                        .modifier(mailInspector)
                        .navigationSplitViewColumnWidth(min: readerMinimumWidth ?? 300, ideal: 560)
                }
                .overlayPreferenceValue(ReaderEdgeKey.self) { edge in
                    if let edge, !navigation.isReadingFocused {
                        ReaderSplitHairline(edge: edge)
                    }
                }
                #endif
            case .bottomStack:
                NavigationSplitView(
                    columnVisibility: $splitViewVisibility,
                    preferredCompactColumn: $preferredCompactColumn
                ) {
                    sidebarPane
                } detail: {
                    bottomReadingPane
                    #if os(iOS)
                    .workspaceColumnDock(visible: dockColumn == .list)
                    #else
                    .padding(.bottom, switcherInset(in: .list))
                    // VSplitView includes both sidebar insets in its fitting
                    // width. Let the outer detail column set the width once.
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .modifier(mailInspector)
                    .navigationSplitViewColumnWidth(min: readerMinimumWidth ?? 300, ideal: 560)
                    #endif
                }
            }
        }
    }

    private var resolvedAssistantSourceID: MailSourceID? {
        let candidate = navigation.isAssistantSelected ? navigation.assistantSourceID : navigation.selectedSourceID
        let sections = visibleSourceSections
        return sections.first { $0.id == candidate }?.id ?? preferredDefaultSection(in: sections)?.id
    }

    private func assistantSettings() {
        #if os(iOS)
        showsHomeAssistant = false
        #endif
        (onOpenAISettings ?? onOpenSettings)?()
    }

    private func handleHomeCard(_ card: AssistantConversationCard, reply: Bool) {
        guard let source = card.sourceID ?? resolvedAssistantSourceID,
              source == resolvedAssistantSourceID,
              let owner = currentBackendsProvider().first(where: { $0.account.id == source.accountID }) else { return }
        #if os(iOS)
        showsHomeAssistant = false
        #endif
        let revision = navigation.readerSelectionRevision
        Task { @MainActor in
            let cached = await owner.extensionService(CachedMessageHeaderProviding.self)?
                .cachedMessageHeader(messageID: card.messageID, folderID: card.folderID)
            guard revision == navigation.readerSelectionRevision, source == resolvedAssistantSourceID else { return }
            // A citation's From field cannot stand in for Reply-To or the original thread.
            guard let header = cached else {
                presentEphemeralToast(MailRootEphemeralToast(
                    message: String(localized: "Message unavailable.", bundle: .module), tone: .warning
                ))
                return
            }
            if reply {
                presentReply(to: header, sourceID: source)
            } else {
                openHomeMessage(header, source: source)
            }
        }
    }

    private var assistantDestinationPane: some View {
        let scope = briefingScope
        let resolvedSource = resolvedAssistantSourceID
        let resolvedOwner = backend(for: resolvedSource)
        let provider = aiBackend(for: resolvedOwner.account)
        // The full agent can consult global memory and unlinked calendars. Restrict a
        // profile to the source-aware mailbox search path, never downgrade ACP to plain chat.
        let restrictedAgent = scope.restricted && provider?.capabilities.contains(.externalAgentSession) == true
        let resolvedAIBackend = resolvedSource == nil || restrictedAgent ? nil : provider
        let currentBackends = currentBackendsProvider
        let assistantSearch = MailboxChatSearchBridge.makeSearch { sourceID in
            guard let sourceID, sourceID == resolvedSource,
                  let owner = currentBackends().first(where: { $0.account.id == sourceID.accountID })
            else { throw MailboxToolError.accountUnavailable }
            return owner
        }
        let anchorSource = navigation.isAssistantSelected ? navigation.assistantSourceID : navigation.selectedSourceID
        let anchorHeader = anchorSource == resolvedSource && resolvedSource != nil
            ? navigation.selectedHeader ?? navigation.assistantAnchorHeader : nil
        return AssistantDestinationView(
            sourceID: resolvedSource,
            aiBackend: resolvedAIBackend,
            aiRouteRevision: aiBackendsGeneration,
            actionFolders: mailboxActionFolders(for: resolvedSource),
            focusedFolder: selectedFolder,
            actionSourceScope: mailboxActionSourceScope(for: resolvedSource),
            supportsAllMailArchive: resolvedOwner.capabilities.contains(.labels),
            executeAction: { plan in
                try await executeMailboxAction(plan: plan)
            },
            toolRuntime: scope.restricted ? nil : mailboxToolRuntime,
            memoryStore: scope.restricted ? nil : agentMemoryStore,
            activeContext: MailboxAgentActiveContext(
                accountID: resolvedSource?.accountID,
                sourceID: resolvedSource,
                selectedMessageID: anchorHeader?.id,
                selectedThreadID: anchorHeader?.threadID,
                selectedSenderName: anchorHeader?.from.name,
                selectedSenderEmail: anchorHeader?.from.email,
                selectedFolderID: anchorHeader?.folderID ?? selectedFolder?.id,
                selectedFolderName: selectedFolder?.name
            ),
            undoQueue: undoQueue,
            search: assistantSearch,
            threadSearch: MailboxChatSearchBridge.threadSearch(
                backend: resolvedOwner, anchor: anchorHeader, sourceID: resolvedSource
            ),
            onOpenCard: { card in
                #if os(iOS)
                handleHomeCard(card, reply: false)
                #else
                openMailContextMessage(card.citation.recentItem)
                #endif
            },
            onReplyCard: { card in handleHomeCard(card, reply: true) },
            onOpenSettings: assistantSettings,
            onScheduleFollowUpReminder: scheduleCommittedFollowUpReminder,
            availableAssistants: availableAssistants,
            onSelectAssistant: onSelectAssistant.map { handler in
                { providerID in
                    handler(providerID, resolvedSource?.accountID)
                }
            },
            proactiveBriefing: scope == loadedBriefingScope && !latestProactiveBriefing.isEmpty
                ? latestProactiveBriefing : nil,
            onOpenBriefingMessage: { sourceID, header in
                #if os(iOS)
                showsHomeAssistant = false
                #endif
                openHomeMessage(header, source: sourceID)
            }
        )
        .id(scope)
        .task(id: Self.proactiveBriefingRefreshKey(
            sidebarSourceSections,
            quickSweepRevision: todayQuickSweepRevision,
            pimRevision: pimBriefingRevision,
            dayBucket: briefingDayBucket
        )) {
            await refreshProactiveBriefing(for: sidebarSourceSections)
        }
    }

    private var readingPanePresentation: MailRootReadingPanePresentation {
        #if os(iOS)
        // The phone has no room for a bottom reading pane: the reader is always
        // the split view's detail column, pushed over the list.
        if horizontalSizeClass == .compact { return .splitDetailColumn }
        #endif
        if let dockedReadingPanePresentation { return dockedReadingPanePresentation }
        return MailRootReadingPanePresentationPolicy.presentation(for: readingPanePlacementRaw)
    }

    #if os(macOS)
    // Keep the inspector inside the detail column. Around the entire split view,
    // AppKit counts its width again as a trailing safe area when sizing the reader.
    private var mailInspector: MailContextInspectorModifier {
        MailContextInspectorModifier(
            isPresented: Binding(
                get: { !usesInspectorOverlay && showsMailInspector },
                set: { if !usesInspectorOverlay { setMailInspector($0) } }
            ),
            selectedTab: $mailContextTab,
            onToggle: toggleMailInspector,
            platform: mailPanePlatform,
            selectedHeader: { navigation.selectedHeader },
            sourceID: navigation.selectedSourceID,
            backend: selectedBackend,
            aiBackend: chatAIBackend,
            aiRouteRevision: aiBackendsGeneration,
            actionFolders: mailboxActionFolders(for: navigation.selectedSourceID),
            focusedFolder: selectedFolder,
            actionSourceScope: mailboxActionSourceScope(for: navigation.selectedSourceID),
            supportsAllMailArchive: backend(for: navigation.selectedSourceID).capabilities.contains(.labels),
            executeAction: { plan in
                try await executeMailboxAction(plan: plan)
            },
            folderNameByID: mailContextFolderNameByID,
            composeActions: composePresentationActions,
            onOpenMessage: openMailContextMessage,
            onShowAllFromSender: showAllMailFromSender,
            onOpenSettings: onOpenSettings,
            contactActions: senderContactActions,
            onOpenCalendar: onOpenCalendar,
            onOpenContacts: onOpenContacts,
            showsOverlay: usesInspectorOverlay && showsMailInspector,
            onScheduleFollowUpReminder: scheduleCommittedFollowUpReminder,
            toolRuntime: briefingScope.restricted ? nil : mailboxToolRuntime,
            memoryStore: briefingScope.restricted ? nil : agentMemoryStore,
            undoQueue: undoQueue
        )
    }
    #endif

    private var mailContextWorkspace: some View {
        // The scroll edge blur is mounted per pane (see
        // `brevMailPaneScrollEdgeBlur`), not as one overlay here: a full-width
        // band backdrop-sampled the split divider too and blurred away its top.
        Group {
            if let triageSession {
                triageWorkspace(triageSession)
            } else {
                #if os(macOS)
                mailSplitView
                    .modifier(MailInspectorChatSession(route: .init(
                        sourceID: navigation.selectedSourceID, provider: selectedAIBackend?.identifier,
                        revision: aiBackendsGeneration
                    )))
                    .environment(\.openReaderSender, OpenReaderSenderAction {
                        mailContextTab = .sender
                        setMailInspector(true)
                    })
                #else
                mailSplitView
                #endif
            }
        }
        #if !os(macOS)
        // macOS hosts `.mainWindow` in `BrevApp` and each split column owns its
        // own `.brevMailPaneSurface`; adding a `.content` fill here compounded
        // `surfaceOpacity` twice over the mail list and reader.
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        #endif
    }

    private var sidebarPane: some View {
        FolderSidebar(
            navigation: navigation,
            folders: sidebarFolders,
            loadError: folderLoadError,
            sourceSections: sidebarSourceSections,
            profiles: profiles,
            activeProfileID: normalizedActiveProfileID,
            mailboxes: mailboxes,
            activeMailboxID: activeMailboxID,
            isSwitchingMailbox: activeMailboxSwitchRequest != nil,
            isMailboxSwitchBlocked: isMailboxSwitchBlocked,
            capabilitiesForSource: { sourceID in
                backend(for: sourceID).capabilities
            },
            foldersAreLabels: { foldersAreLabels(in: $0) },
            isFolderActionBlocked: isCommandMutationBlocked,
            folderAliasPreferences: folderAliasPreferences,
            onSelectProfile: { profileID in
                selectMailProfile(profileID)
            },
            onManageProfiles: {
                #if os(macOS)
                (onOpenProfileSettings ?? onOpenSettings)?()
                #else
                navigation.presentedSheet = .profiles
                #endif
            },
            onManageSmartViews: onOpenSmartViewSettings ?? onOpenSettings,
            onSwitchMailbox: { id in
                Task { await switchMailbox(to: id) }
            },
            onDropMessages: { messageIDs, folder in
                let sourceFolder = selectedFolder
                Task {
                    await handleDroppedMessages(
                        messageIDs: messageIDs,
                        sourceFolder: sourceFolder,
                        to: folder
                    )
                }
            },
            onDropSourceMessages: { messageIDs, sourceID, folder in
                let sourceFolder = selectedFolder
                Task {
                    await handleDroppedMessages(
                        messageIDs: messageIDs,
                        sourceID: sourceID,
                        sourceFolder: sourceFolder,
                        to: folder
                    )
                }
            },
            onCreateSubfolder: { folder, sourceID in
                presentCreateSubfolderPrompt(for: folder, sourceID: sourceID)
            },
            onMarkFolderAsRead: { folder, sourceID in
                Task {
                    await markFolderAsRead(folder, sourceID: sourceID)
                }
            },
            onSetFolderLocalName: { folder, sourceID in
                presentSetFolderLocalNamePrompt(for: folder, sourceID: sourceID)
            },
            onClearFolderLocalName: { folder, sourceID in
                clearFolderLocalName(folder, sourceID: sourceID)
            },
            onRenameFolder: { folder, sourceID in
                presentRenameFolderPrompt(for: folder, sourceID: sourceID)
            },
            onDeleteFolder: { folder, sourceID in
                presentDeleteFolderConfirmation(for: folder, sourceID: sourceID)
            },
            onFlushFolder: { folder, sourceID in
                presentFlushFolderConfirmation(for: folder, sourceID: sourceID)
            },
            onHideFolder: { folder, sourceID in
                hideFolderFromSidebar(folder, sourceID: sourceID)
            },
            onRefreshFolder: { folder, sourceID in
                Task {
                    await refreshFolderFromSidebar(folder, sourceID: sourceID)
                }
            },
            onRetryLoad: {
                Task {
                    await loadWorkspace()
                }
            },
            folderVisibility: folderVisibility,
            outboxPendingCount: outboxPendingCount,
            onOpenOutbox: {
                navigation.presentedSheet = .outbox
            },
            onOpenSettings: MailRootSettingsToolbarPolicy.sidebarSettingsAction(
                platform: toolbarPlatform,
                hasExternalSettingsHandler: onOpenSettings != nil,
                presentSettings: { presentSettings() }
            ),
            onOpenMessages: {
                #if os(macOS)
                // Activating a mailbox hands the keyboard to its message
                // list — the same focus hand-off Apple Mail performs.
                navigation.requestMessageListFocus()
                #endif
                openSelectedMessagesOnCompact()
            },
            onNewLocalFolder: localBackend == nil ? nil : {
                folderNamePrompt = .createLocalFolder
                folderNameDraft = ""
            },
            onNewFolder: { sourceID in
                presentCreateFolderPrompt(sourceID: sourceID)
            }
        )
        .onDropRoute { route, destinationFolder in
            let messageIDs: [MessageHeader.ID]
            let routeSourceID: MailSourceID?
            let sourceFolderID: Folder.ID?
            switch route {
            case .plain(let ids, let folderID):
                messageIDs = ids
                routeSourceID = nil
                sourceFolderID = folderID
            case .source(let sourceID, let ids, let folderID):
                messageIDs = ids
                routeSourceID = sourceID
                sourceFolderID = folderID
            }
            let sourceFolder = MessageDropSourceFolderPolicy.resolve(
                sourceID: routeSourceID,
                sourceFolderID: sourceFolderID,
                selectedFolder: selectedFolder,
                selectedSourceID: navigation.selectedSourceID,
                isUnifiedInboxSelected: navigation.isUnifiedInboxSelected,
                sourceSections: sidebarSourceSections,
                fallbackFolders: folders
            )
            Task {
                await handleDroppedMessages(
                    messageIDs: messageIDs,
                    sourceID: routeSourceID,
                    sourceFolder: sourceFolder,
                    to: destinationFolder
                )
            }
        }
        #if os(macOS)
        .sidebarChrome(
            onOpenAssistant: selectedAIBackend == nil || navigation.inlineReply != nil ? nil : {
                navigation.selectAssistantDestination(
                    preserving: navigation.selectedSourceID ?? preferredDefaultSection(in: visibleSourceSections)?.id
                )
            },
            onAddAccount: onAddAccount,
            onOpenAccountSettings: onOpenAccountSettings,
            footer: FolderSidebarFooter(
                identity: FolderSidebarFooterIdentity(accounts: backends.map(\.account)),
                status: sidebarSyncStatus,
                retryNotice: sidebarRetryNotice,
                retryAvailableAt: statusBannerState.retryAvailableAt,
                accountName: selectedSourceSection?.mailbox.email,
                onRetry: { Task { await runImportBannerAction(.retry) } },
                onOpenSettings: onOpenSettings
            )
        )
        #else
        .mailboxStatus(showsSidebarActions ? sidebarSyncStatus.title : nil)
        #endif
        // Before the toolbar modifiers, so window chrome stays System (ADR-0086).
        .brevFontSection(.sidebar)
        #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                BrevButton("New Message", systemImage: "square.and.pencil", bundle: .module, expands: true) {
                    presentNewMessage()
                }
                .disabled(!canPresentCompose())
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.sm)
            }
            .padding(.bottom, switcherInset(in: .sidebar))
            .brevMacSidebarPaneSurface()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                let bounds = MailPaneColumnWidthPolicy.macSidebar
                guard !isMailSidebarHidden, (bounds.minimum ... bounds.maximum).contains(width) else { return }
                switcherWidth = width
            }
        #else
            .workspaceColumnDock(visible: dockColumn == .sidebar, surface: .sidebar)
            .brevMailPaneSurface(.sidebar)
        #endif
        #if os(iOS)
        .navigationTitle(Text(verbatim: FolderSidebarPresentation.navigationTitle(
            activeProfileID: normalizedActiveProfileID,
            profiles: profiles
        )))
        .safeAreaInset(edge: .top, spacing: 0) {
            // Compact shows a single column; the message-list copy covers
            // regular width, so mounting here too would duplicate it.
            if horizontalSizeClass == .compact {
                animatedTopChromeStatusRail
            }
        }
        #endif
        .brevDesktopSizing()
        .brevMailFallbackToolbar { toolbarSidebar }
        #if os(macOS)
            .modifier(MacSystemSidebarToggleRemoval())
            .brevMacSidebarScrollEdgeChrome()
        #else
            .brevMailPaneScrollEdgeBlur()
        #endif
            // Outermost, after the surface wrapper. `navigationSplitViewColumnWidth`
            // configures the enclosing `NSSplitViewItem`, and the surface wrapper
            // puts the column inside a `.frame(maxWidth: .infinity)` — applied
            // underneath that frame the bounds never reached the split view, so
            // the divider dragged past the minimum and the content stretched.
            .brevMailPaneColumnWidth(folderSidebarColumnWidth)
    }

    private func threadHeadersForSelection(fallbackHeader: MessageHeader? = nil) -> [MessageHeader] {
        guard let fallbackHeader else {
            return navigation.selectedThreadHeaders
        }
        if fallbackHeader.id == navigation.selectedHeader?.id {
            return navigation.selectedThreadHeaders
        }
        return readerThreadMemo.headers(
            in: navigation.currentFolderHeaders,
            threadID: fallbackHeader.threadID
        )
    }

    /// Identity of the conversation anchor the reader resolves cached and
    /// remote snapshots around (ADR-0074). Includes the backend identity so an
    /// account/source switch re-evaluates capabilities and discards stale work.
    private struct ConversationAnchorKey: Equatable {
        let sourceID: MailSourceID?
        let folderID: Folder.ID?
        let headerID: MessageHeader.ID?
        let backendID: ObjectIdentifier
    }

    private func conversationAnchorKey(fallbackHeader: MessageHeader?) -> ConversationAnchorKey {
        let header = navigation.selectedHeader ?? fallbackHeader
        return ConversationAnchorKey(
            sourceID: navigation.selectedSourceID,
            folderID: header?.folderID,
            headerID: header?.id,
            backendID: ObjectIdentifier(selectedBackend)
        )
    }

    #if os(macOS)
    private func showsRelatedConversationBar(fallbackHeader: MessageHeader?) -> Bool {
        guard hasValidSelectedSourceBackend,
              navigation.selectedHeader ?? fallbackHeader != nil else { return false }
        // Only show the inline bar on macOS when a lookup is actively running,
        // failed, or partial; idle "Load Related Mail" lives in the reader More menu.
        return RelatedConversationBarPresentation(controller: relatedConversation).status != nil
    }
    #endif

    private func replyPolicy(owner: MailSourceID?) -> MailRootQuickReplyPolicy {
        let sections = visibleSourceSections
        let ownerBackend = backend(for: owner)
        let accounts = Set(sections.map(\.account.id)).union([ownerBackend.account.id])
        var ownAliases = Set<String>()
        for backend in backends where accounts.contains(backend.account.id) {
            if let senders = backend.quickReplySenders { ownAliases.formUnion(senders.aliasAddresses) }
        }
        return MailRootQuickReplyPolicy(
            sections: sections, owner: owner,
            defaultSourceID: preferredDefaultSection(in: sections)?.id,
            accountEmail: ownerBackend.account.emailAddress, ownAliases: ownAliases
        )
    }

    private func readerReplyTarget(
        for anchor: MessageHeader,
        thread: [MessageHeader],
        mode: ComposeReplyMode = .sender
    ) -> MailRootReplyTarget? {
        let policy = replyPolicy(owner: navigation.selectedSourceID)
        guard selectedBackend.groupsMessagesIntoThreads else { return policy.reply(to: anchor, mode: mode) }
        return policy.target(
            in: thread, anchor: anchor, explicitID: navigation.readerExpansionSelectionID,
            pinned: quickReplyDraft.pinnedHeader(for: anchor, owner: policy.owner ?? policy.defaultSourceID), mode: mode
        )
    }

    /// The backend a quick reply to `target` goes through, or nil when that
    /// account can't send one and Reply has to open the composer.
    private func backendForQuickReply(to target: MailRootReplyTarget) -> (any MailBackend)? {
        let accountID = target.routing.sendingSourceID?.accountID ?? selectedBackend.account.id
        return connectedBackend(forAccountID: accountID).flatMap { $0.quickReplySenders == nil ? nil : $0 }
    }

    /// - Parameter quickReplyDisclosure: Set by the pushed iPhone reader, which shows the reply field on request.
    @ViewBuilder
    private func readingPaneContent(
        fallbackHeader: MessageHeader? = nil,
        quickReplyDisclosure: ReaderQuickReplyDisclosure? = nil
    ) -> some View {
        VStack(spacing: 0) {
            let threadHeaders = relatedConversation.mergedThreadHeaders(
                loaded: threadHeadersForSelection(fallbackHeader: fallbackHeader)
            )
            let usesThreadReader = selectedBackend.groupsMessagesIntoThreads && threadHeaders.count > 1
            let anchor = navigation.selectedHeader ?? fallbackHeader
            let target = anchor.flatMap { readerReplyTarget(for: $0, thread: threadHeaders) }
            let quickReplyFooter: ReaderQuickReplyFooter? = {
                guard let target, navigation.inlineReply == nil,
                      let quickReplyBackend = backendForQuickReply(to: target),
                      let senders = quickReplyBackend.quickReplySenders else { return nil }
                let quickReplySourceID = target.routing.sendingSourceID
                let accountID = quickReplyBackend.account.id
                let reply = quickReplyDraft.resolvingSender(for: target, with: senders)
                let category = quickReplySourceID.flatMap {
                    MailIdentityColorPolicy.sourceCategory(sourceID: $0, orderedSourceIDs: visibleSourceSections.map(\.id))
                }
                let draft = quickReplyDraft.binding(
                    to: reply,
                    isConversation: navigation.readerExpansionSelectionID != anchor?.id,
                    accountID: accountID
                )
                return ReaderQuickReplyFooter(
                    targetID: reply.draftID,
                    bar: ReaderQuickReplyBar(
                        targetID: reply.draftID,
                        recipientName: quickReplyRecipientName(for: reply),
                        fromAddress: reply.fromAddress,
                        accountCategory: category,
                        onSend: { text in
                            guard quickReplyDraft.beginDelivery(of: reply.draftID) else { return false }
                            defer { quickReplyDraft.endDelivery() }
                            var outcome = NotificationInlineReplyOutcome.failed(draftWasSaved: false)
                            // Tracked so quitting Brev waits for a send under way.
                            await ComposeDismissalSaveTracker.shared.perform {
                                outcome = await sendQuickReply(
                                    text,
                                    reply: reply,
                                    backend: quickReplyBackend
                                )
                            }
                            quickReplyFailureMessage = outcome.quickReplyFailureMessage
                            return outcome == .sent
                        },
                        onExpand: { text in
                            guard canPresentCompose() else { return }
                            #if os(macOS)
                            // macOS grows the bar into the full composer in
                            // place (#302); iOS keeps the compose sheet.
                            // Pin both sending and message-owner accounts now so
                            // cross-account replies always quote from the owner.
                            navigation.presentInlineReply(
                                to: reply.header,
                                sourceID: quickReplySourceID,
                                quotedMessageSourceID: reply.routing.quotedMessageSourceID,
                                prefillBodyText: text,
                                quickReplyAlias: reply.senderAlias,
                                quickReplyRecipients: reply.recipients
                            )
                            #else
                            presentResolvedReply(reply, mode: .sender, prefillBodyText: text)
                            #endif
                            quickReplyDraft.moveSavedDraft(
                                for: reply.draftID, text: text, toComposer: navigation.composePresentationID
                            )
                            draft.wrappedValue = ""
                        },
                        isDisabled: isCommandMutationBlocked || isComposePresentationBlocked || quickReplyDraft.isDelivering,
                        disclosure: quickReplyDisclosure,
                        failureMessage: $quickReplyFailureMessage,
                        draft: draft
                    )
                )
            }()
            #if os(macOS)
            if showsRelatedConversationBar(fallbackHeader: fallbackHeader) {
                RelatedConversationBar(controller: relatedConversation)
            }
            #endif
            Group {
                if !hasValidSelectedSourceBackend {
                    Text("This mailbox is no longer connected.", bundle: .module)
                        .foregroundStyle(theme.textSecondary.color)
                } else if usesThreadReader {
                    ThreadConversationView(
                        threadHeaders: threadHeaders,
                        backend: selectedBackend,
                        sourceID: navigation.selectedSourceID,
                        mailboxLabel: selectedSourceSection?.mailbox.email,
                        navigation: navigation,
                        isWorkBlocked: isCommandMutationBlocked || isReaderComposeBlocked,
                        allFolders: folders,
                        canFileLocally: localBackend != nil,
                        aiBackend: selectedAIBackend,
                        triageStore: onDeviceThreadTriageStore,
                        calendarSnapshotProvider: calendarSnapshotProvider,
                        inviteReconciler: inviteReconciler,
                        quickReplyFooter: quickReplyFooter
                    )
                } else {
                    MessageDetailView(
                        backend: selectedBackend,
                        sourceID: navigation.selectedSourceID,
                        header: navigation.selectedHeader ?? fallbackHeader,
                        navigation: navigation,
                        allFolders: folders,
                        isWorkBlocked: isMessageWorkBlocked || isReaderComposeBlocked,
                        isMutationWorkBlocked: isCommandMutationBlocked,
                        canFileLocally: localBackend != nil,
                        inviteReconciler: inviteReconciler,
                        contactActions: senderContactActions,
                        driveFeature: driveFeature,
                        quickReplyFooter: quickReplyFooter,
                        composeFromPlaceholder: placeholderComposeAction
                    )
                }
            }
            if let anchor, navigation.readerExpansionSelectionID == anchor.id, target == nil,
               navigation.inlineReply == nil, hasValidSelectedSourceBackend {
                Text(MailRootQuickReplyPolicy.invalidRecipientMessage)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(BrevSpacing.sm)
            }
        }
        .modifier(ReaderTools(navigation: navigation))
        .modifier(SenderWarningHistoryModifier(
            backend: selectedBackend,
            sourceID: navigation.selectedSourceID,
            folders: selectedSourceSection?.folders ?? folders,
            mailboxEmail: selectedSourceSection?.mailbox.email,
            contactActions: senderContactActions
        ))
        // The compact iPhone reader is a sibling of the background workspace,
        // so install the owner here as well as on the root command context.
        .environment(\.localMessageWorkflowReaderState, localMessageWorkflowStateBinding.wrappedValue)
        .environment(\.relatedConversationController, relatedConversation)
        .environment(\.readerWebViewStoreRecycler, readerWebViewRecycler)
        .readerCommandHandler(handleDetachedMessageCommand)
        #if os(iOS)
            // The phone reader has no coverage bar: its overflow menu carries the
            // related-mail actions and a footnote reports loading/failure.
            .readerAskAIAction { isMailContextSheetPresented = true }
        #endif
            .onChange(of: conversationAnchorKey(fallbackHeader: fallbackHeader), initial: true) { _, _ in
                relatedConversation.updateAnchor(
                    header: navigation.selectedHeader ?? fallbackHeader,
                    sourceID: navigation.selectedSourceID,
                    backend: selectedBackend
                )
            }
    }

    /// The reader and its toolbar read the selection. Reading it in their own
    /// body keeps a selection step from rebuilding the sidebar and message list
    /// that share the split view with them (#269).
    private var readingPaneDetailPane: some View {
        ObservationScope { readingPaneDetailPaneContent }
    }

    private var readingPaneDetailPaneContent: some View {
        VStack(spacing: 0) {
            // Isolate per-message selection reads inside the content column so
            // stepping between messages does not re-run the detail pane's
            // toolbar, geometry observer, or surface modifiers (#269).
            ObservationScope { backgroundReadingPaneContent }
            #if os(macOS)
                .overlay(alignment: .bottom) {
                    ObservationScope {
                        if undoToastSitsInReaderColumn {
                            // Clears the reply field and the address above it.
                            undoToastContent(bottomPadding: BrevSpacing.xl + 56)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: undoToastIdentity)
                        }
                    }
                }
            #endif
            #if os(macOS)
            // Docked here, outside the reader, so it stays open while other
            // messages, the Today page or a bulk selection take the pane.
            if let inlineReply = navigation.inlineReply {
                inlineReplyDock(inlineReply)
            }
            #endif
        }
        #if !os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
            .background {
                HingeDivisionRegionObserver(
                    syncsSplitViewTiling: true,
                    splitViewVisibility: splitViewVisibility
                ) { observation in
                    readerHingeObservation = observation
                }
                .ignoresSafeArea()
            }
            .environment(\.mailPaneReaderHingeInsets, readerHingeInsets)
            .environment(\.readerBarActions, MessageCommandPresentation.columnReaderBarActions)
        #endif
        #else
            // The empty reader's hint must not set the window's minimum
            // height; a short English window quit at launch (#407).
            .brevMailPaneFlexibleHeight()
            .mailToolbarScrollUnder()
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                // Teardown reports collapsing widths; acting on them would flip
                // the toolbar mid-quit. The pane's own minimum (less rounding
                // slack) is the floor of every width worth remembering.
                guard width >= (readerMinimumWidth ?? 420) - 1 else { return }
                settleReaderPaneWidth(width)
            }
        #endif
            // Before the toolbar modifiers, so window chrome stays System (ADR-0086).
            .brevFontSection(.reader)
            .brevMailPaneSurface(.content)
        #if os(iOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                // A regular-width split view can collapse to detailOnly, which
                // hides the list column — and its copy of the rail — entirely;
                // mount one here for exactly that state so auth/offline banners
                // stay reachable.
                if horizontalSizeClass == .regular && splitViewVisibility == .detailOnly {
                    animatedTopChromeStatusRail
                }
            }
        #endif
            .brevDesktopSizing()
            .brevMailFallbackToolbar { toolbarDetailChrome }
    }

    @ViewBuilder
    private var backgroundReadingPaneContent: some View {
        #if os(iOS)
        if compactReaderHeader == nil || horizontalSizeClass == .regular || unfoldedEditor == .reply {
            readingPaneContent()
        } else {
            Color.clear
        }
        #else
        if MessageBulkSelectionPresentation.showsPane(forSelectionCount: navigation.bulkSelection.count) {
            MessageBulkSelectionPane(
                count: navigation.bulkSelection.count,
                actions: navigation.bulkSelectionActions,
                isDisabled: isCommandMutationBlocked
            )
        } else if !navigation.hasSelectedMessage, !navigation.isTodaySmartViewSelected,
                  navigation.isSmartViewSelected || navigation.selectedSavedSearchID != nil
                  || navigation.isSubscriptionsSelected || navigation.isAllAttachmentsSelected {
            if hasSelectableSmartViewRows { readingPaneContent() } else { Color.clear }
        } else if !navigation.hasSelectedMessage,
                  !navigation.isAwaitingFolderHeaders,
                  hasValidSelectedSourceBackend,
                  !sidebarSourceSections.isEmpty {
            if navigation.isTodaySmartViewSelected {
                todayPage
            } else if navigation.hasCurrentFolderHeaders {
                readingPaneContent()
            } else {
                Color.clear
            }
        } else {
            readingPaneContent()
        }
        #endif
    }

    #if os(macOS)
    /// The reply docked under the reader (#302): the full composer, built like
    /// the compose sheet, for the account it was opened from. It closes only
    /// through the composer's own Close or Send, which save or discard the
    /// Draft exactly as the sheet does.
    private func inlineReplyDock(_ context: InlineReplyContext) -> some View {
        let ownerSourceID = context.quotedMessageSourceID ?? context.sourceID
        return composeEditor(
            anchorSourceID: context.sourceID,
            activeBackend: backend(for: context.sourceID),
            quotedMessageSourceID: ownerSourceID,
            quotedMessageBackend: backend(for: ownerSourceID),
            replyingTo: context.replyTo,
            replyMode: .sender,
            forwardingFrom: nil,
            prefill: context.prefill,
            existingDraft: nil,
            existingDraftAttachments: [],
            existingDraftIsServerSourced: false,
            hostStyle: .inline,
            onClose: { navigation.dismissInlineReply() }
        )
        .id(context.presentationID)
        .frame(maxWidth: .infinity)
        .frame(height: MailRootInlineReplyLayout.height)
        .overlay(alignment: .top) {
            BrevHairline(theme.border.color)
        }
    }

    #endif

    private func openHomeMessage(_ header: MessageHeader, source: MailSourceID) {
        guard visibleSourceSections.contains(where: { $0.id == source }) else { return }
        #if os(macOS)
        navigation.selectFolder(header.folderID, in: source)
        #endif
        navigation.selectMessage(header, in: source, headers: [header])
        openSelectedMessageOnCompact(header: header)
    }

    private func openHomeInbox() {
        let inboxes = sidebarSourceSections.filter { $0.folders.contains { $0.role == .inbox } }
        if inboxes.count == 1, let section = inboxes.first,
           let inbox = section.folders.first(where: { $0.role == .inbox }) {
            navigation.selectFolder(inbox.id, in: section.id)
        } else {
            navigation.selectUnifiedInbox()
        }
        openSelectedMessagesOnCompact()
    }

    private func askFromHome() {
        #if os(iOS)
        showsHomeAssistant = true
        #else
        navigation.selectAssistantDestination(preserving: resolvedAssistantSourceID)
        #endif
    }

    /// Shared with the Mac Today reading pane. Home keeps its list when opening a message.
    private var todayPage: some View {
        let sections = sidebarSourceSections
        let scope = briefingScope
        let current = scope == loadedBriefingScope
        let refreshKey = Self.todayRefreshKey(
            sections,
            quickSweepRevision: todayQuickSweepRevision,
            pimRevision: pimBriefingRevision,
            dayBucket: briefingDayBucket
        )
        return TodayPageView(
            displayName: sections.first?.account.displayName,
            refreshKey: refreshKey,
            load: { publish in await loadTodayDigest(sections, publish: publish) },
            onOpen: { row in openHomeMessage(row.header, source: row.sourceID) },
            onAsk: navigation.inlineReply == nil && resolvedAssistantSourceID != nil ? askFromHome : nil,
            onOpenInbox: navigation.inlineReply == nil ? openHomeInbox : nil,
            profileName: scope.restricted ? profiles.first { $0.id == scope.profileID }?.name : nil,
            selection: navigation.selectedSourceID.flatMap { source in
                navigation.selectedMessageID.map { SourceMessageID(sourceID: source, messageID: $0) }
            },
            onStartTriage: navigation.inlineReply == nil && !navigation.isHomeSelected ? {
                Task { await startTriage() }
            } : nil,
            onOpenCalendar: onOpenCalendar,
            onOpenTasks: onOpenTasks,
            onSweep: { action in
                Task { await executeQuickSweep(action) }
            },
            dailyBriefLine: current ? todayDailyBriefLine : nil,
            dailyBriefAttribution: current ? todayDailyBriefAttribution : nil,
            activeSignInCode: codeScope == scope ? todayActiveSignInCode : nil
        )
        .id(scope)
        .task(id: refreshKey) {
            let code = await loadTodayActiveSignInCode(sections)
            guard !Task.isCancelled, scope == briefingScope else { return }
            codeScope = scope
            todayActiveSignInCode = code
        }
        .task(id: DailyBriefRequest(settings: dailyBriefSettingsKey, digestRevision: todayDigestRevision)) {
            await refreshTodayDailyBrief()
        }
    }

    /// Scans cached Inbox headers of opted-in accounts for the newest active
    /// sign-in code with zero network calls (#239, ADR-0088). Returns `nil`
    /// immediately when no account has `codesEnabled`.
    private func loadTodayActiveSignInCode(_ sections: [MailSourceSection]) async -> SignInCodeSurfaceMatch? {
        let settings = SignInCodeSettings.load(from: .standard)
        var newest: SignInCodeSurfaceMatch?
        for section in sections where settings.accountOverride(for: section.account.id).codesEnabled {
            guard !Task.isCancelled else { return nil }
            let owner = backend(for: section.id)
            guard let inbox = section.folders.first(where: { $0.role == .inbox }),
                  let headers = try? await Self.cachedBoundedMessageHeaders(
                      from: owner,
                      in: inbox,
                      sourceID: section.id,
                      limit: Self.todaySignInCodeHeaderLimit,
                      since: nil
                  )
            else { continue }
            if let candidate = SignInCodeSurfacePolicy.newestActiveCode(
                headers: headers,
                sourceID: section.id,
                accountID: section.account.id,
                settings: settings
            ) {
                if newest == nil || candidate.sentAt > newest!.sentAt {
                    newest = candidate
                }
            }
        }
        return newest
    }

    /// Changes when any Inbox/Sent folder count, Quick Sweep revision, cached PIM
    /// calendar/task revision, or local calendar day changes so Today re-reads the cache promptly.
    static func todayRefreshKey(
        _ sections: [MailSourceSection],
        quickSweepRevision: Int = 0,
        pimRevision: Int = 0,
        dayBucket: Date = BrevMailRootView.briefingDayBucket(for: Date())
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(quickSweepRevision)
        hasher.combine(pimRevision)
        hasher.combine(dayBucket)
        for section in sections {
            hasher.combine(section.id)
            for folder in section.folders where folder.role == .inbox || folder.role == .sent {
                hasher.combine(folder.id)
                hasher.combine(folder.unreadCount)
                hasher.combine(folder.totalCount)
            }
        }
        return hasher.finalize()
    }

    /// Publishes complete cached sources as they finish, without contacting the provider.
    private func loadTodayDigest(
        _ sections: [MailSourceSection], publish: @MainActor @Sendable (TodayDigest) -> Void
    ) async -> TodayDigest? {
        let now = Date()
        let noReplyReminders = settingsStore.followUpSettings().reminders
        let defaultCutoff = now.addingTimeInterval(-TodayDigestBuilder.window)
        let activeNoReplyDates = noReplyReminders.compactMap { reminder -> Date? in
            guard reminder.isAutomaticNoReply, !reminder.isDismissed, !reminder.isCompleted else { return nil }
            return reminder.noReplyMetadata?.sentAt
        }
        let earliestCutoff = min(defaultCutoff, activeNoReplyDates.min() ?? defaultCutoff)

        let addresses = Set(backends.map(\.account.emailAddress) + sections.map(\.mailbox.email))
        let inputs = Dictionary(sections.map { ($0.id, ($0, backend(for: $0.id))) }, uniquingKeysWith: { first, _ in first })
        let limit = Self.todayDigestHeaderLimit
        let vipSenders = Set(cachedVIPSenderEmails.map { $0.lowercased() })
        let scope = briefingScope
        let memoryEntries = scope.restricted ? [] : await (try? agentMemoryStore?.entries(includeExpired: false, now: now)) ?? []
        let calendarSnapshot = scope.restricted ? .empty : await calendarSnapshotProvider?() ?? .empty
        let incomingInvites = calendarSnapshot.events.isEmpty ? [] : await loadCachedIncomingInvites(for: sections, now: now)

        let loaded = await TodayDigestLoader.load(
            sources: sections.map(\.id),
            addresses: addresses,
            now: now,
            reminders: noReplyReminders,
            vipSenders: vipSenders,
            memoryEntries: memoryEntries,
            calendarSnapshot: calendarSnapshot,
            incomingInvites: incomingInvites,
            read: { source in
                guard let (section, owner) = inputs[source], section.loadError == nil else { return nil }
                var mail = TodayDigestLoader.Mail()
                for folder in section.folders where folder.role == .inbox || folder.role == .sent {
                    guard !Task.isCancelled, let headers = try? await Self.cachedBoundedMessageHeaders(
                        from: owner, in: folder, sourceID: source, limit: limit, since: earliestCutoff
                    ) else { return nil }
                    if folder.role == .inbox { mail.inbox += headers } else { mail.sent += headers }
                }
                return mail
            },
            publish: publish
        )

        guard !Task.isCancelled, scope == briefingScope else { return nil }
        if let loaded {
            loadedBriefingScope = scope
            latestProactiveBriefing = loaded.briefing
            todayWaitingOnYouCount = loaded.waitingOnYouCount
            todayYoureWaitingOnCount = loaded.youreWaitingOnCount
            // Publish the cached rows immediately. Inference runs in the view's cancellable task.
            hasLoadedTodayBriefing = true
            todayDigestRevision &+= 1
        }
        return loaded
    }

    /// Executes a user-confirmed reversible Quick Sweep (Archive or Move to Trash) via `UndoQueue`.
    private func executeQuickSweep(_ action: QuickSweepAction) async {
        guard !action.items.isEmpty else { return }
        let groupedBySource = Dictionary(grouping: action.items, by: \.sourceID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        var receipts: [MailMoveUndo] = []
        var missingUndoCount = 0
        var movedCount = 0
        var missingDestinationCount = 0
        var providerFailureCount = 0
        var firstProviderError: String?
        defer {
            if !receipts.isEmpty, missingUndoCount == 0 {
                undoQueue.registerMoves(receipts, description: WorkflowUndoText.cleanedUp(movedCount), lease: undoLease)
            }
            undoQueue.endMutation(undoLease)
        }

        for (sourceID, items) in groupedBySource {
            guard visibleSourceSections.contains(where: { $0.id == sourceID }),
                  let owner = currentBackendsProvider().first(where: { $0.account.id == sourceID.accountID }) else {
                missingDestinationCount += items.count
                continue
            }
            let folders: [Folder]
            do {
                folders = try await owner.folders(in: sourceID)
            } catch {
                providerFailureCount += items.count
                if firstProviderError == nil {
                    firstProviderError = error.localizedDescription
                }
                continue
            }
            let destination: Folder?
            switch action.disposition {
            case .archive:
                destination = NotificationActionExecutor.archiveDestinationFolder(in: folders)
            case .moveToTrash:
                destination = folders.first { $0.role == .trash }
            }
            guard let destination else {
                missingDestinationCount += items.count
                continue
            }

            let byFolder = Dictionary(grouping: items, by: \.header.folderID)
            for (folderID, folderItems) in byFolder where folderID != destination.id {
                let sourceFolder = folders.first { $0.id == folderID }
                    ?? Folder(id: folderID, name: folderID, role: .custom)
                let ids = folderItems.map(\.header.id)
                do {
                    if let receipt = try await owner.moveWithUndo(
                        messageIDs: ids,
                        from: sourceFolder,
                        to: destination,
                        sourceID: sourceID
                    ) {
                        receipts.append(receipt)
                    } else {
                        missingUndoCount += ids.count
                    }
                    movedCount += ids.count
                } catch {
                    let moved = (error as? PartialMutationError)?.completedMessageIDs.count ?? 0
                    movedCount += moved
                    missingUndoCount += moved
                    providerFailureCount += ids.count - moved
                    if firstProviderError == nil {
                        firstProviderError = error.localizedDescription
                    }
                }
            }
        }

        if movedCount > 0 {
            todayQuickSweepRevision &+= 1
        }
        if let toast = QuickSweepOutcomeToastPolicy.toast(
            movedCount: movedCount,
            missingDestinationCount: missingDestinationCount,
            providerFailureCount: providerFailureCount,
            missingUndoCount: missingUndoCount,
            firstProviderError: firstProviderError
        ) {
            presentEphemeralToast(toast)
        }
    }

    private struct DailyBriefRequest: Equatable {
        let settings: DailyBriefSettingsKey
        let digestRevision: UInt64
    }

    private struct DailyBriefSettingsKey: Equatable {
        let aiWriterEnabled: Bool
        let aiWriterConsentGiven: Bool
        let proactiveOnDeviceTriageEnabled: Bool
        let aiBackendIdentifier: String?
        let aiBackendIsOnDeviceZeroNetwork: Bool

        var isPermitted: Bool {
            aiWriterEnabled
                && aiWriterConsentGiven
                && proactiveOnDeviceTriageEnabled
                && aiBackendIsOnDeviceZeroNetwork
        }
    }

    private var dailyBriefSettingsKey: DailyBriefSettingsKey {
        DailyBriefSettingsKey(
            aiWriterEnabled: aiWriterEnabled,
            aiWriterConsentGiven: aiWriterConsentGiven,
            proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled,
            aiBackendIdentifier: selectedAIBackend?.identifier,
            aiBackendIsOnDeviceZeroNetwork: selectedAIBackend?.isOnDeviceZeroNetwork ?? false
        )
    }

    private func invalidateTodayDailyBriefImmediately() {
        todayDailyBriefRevision &+= 1
        todayDailyBriefLine = nil
        todayDailyBriefAttribution = nil
        let generator = proactiveDailyBriefGenerator
        Task { await generator?.clear() }
    }

    private func refreshTodayDailyBrief() async {
        todayDailyBriefRevision &+= 1
        let requestRevision = todayDailyBriefRevision
        let key = dailyBriefSettingsKey
        guard key.isPermitted else {
            todayDailyBriefLine = nil
            todayDailyBriefAttribution = nil
            await proactiveDailyBriefGenerator?.clear()
            return
        }
        guard hasLoadedTodayBriefing, loadedBriefingScope == briefingScope else { return }
        let aiSettings = AIWriterSettings(
            isEnabled: aiWriterEnabled,
            consentGiven: aiWriterConsentGiven,
            proactiveOnDeviceTriageEnabled: proactiveOnDeviceTriageEnabled
        )
        let candidateBackend = selectedAIBackend
        let brief = await proactiveDailyBriefGenerator?.generateBrief(
            for: latestProactiveBriefing,
            waitingOnYouCount: todayWaitingOnYouCount,
            youreWaitingOnCount: todayYoureWaitingOnCount,
            aiBackend: candidateBackend,
            settings: aiSettings
        )
        guard !Task.isCancelled,
              requestRevision == todayDailyBriefRevision,
              dailyBriefSettingsKey == key,
              key.isPermitted
        else {
            return
        }
        if let brief {
            todayDailyBriefLine = brief
            todayDailyBriefAttribution = candidateBackend?.transparencyLabel
        } else {
            todayDailyBriefLine = nil
            todayDailyBriefAttribution = nil
        }
    }

    /// Returns the local start-of-day bucket used to invalidate open briefings across midnight or timezone changes.
    static func briefingDayBucket(for now: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: now)
    }

    /// Computes seconds remaining until just after the next local midnight (DST-aware, minimum 1 second).
    static func secondsUntilNextLocalDay(from now: Date, calendar: Calendar = .current) -> TimeInterval {
        let startOfToday = calendar.startOfDay(for: now)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(86400)
        return max(1, ceil(nextMidnight.timeIntervalSince(now)) + 1)
    }

    private func syncBriefingDayBucket() {
        let current = Self.briefingDayBucket(for: Date())
        if current != briefingDayBucket {
            briefingDayBucket = current
        }
    }

    private func observeLocalDayBoundaryForBriefing() async {
        while !Task.isCancelled {
            let delay = Self.secondsUntilNextLocalDay(from: Date())
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            syncBriefingDayBucket()
        }
    }

    /// Schedules (or replaces) a local notification for a follow-up reminder saved from chat.
    private func scheduleCommittedFollowUpReminder(_ reminder: FollowUpReminder, subject: String) {
        let reminderSourceID: MailSourceID? = if let accountID = reminder.accountID {
            MailSourceID(accountID: accountID, mailboxID: reminder.mailboxID ?? accountID)
        } else {
            nil
        }
        notificationCenter.cancelFollowUpReminder(
            messageID: reminder.messageID,
            sourceID: reminderSourceID
        )
        Task {
            await requestNotificationPermission(isWanted: true)
            await notificationCenter.scheduleFollowUpReminder(reminder, subject: subject)
        }
    }

    /// Cross-platform refresh key for proactive Today & Assistant briefings.
    static func proactiveBriefingRefreshKey(
        _ sections: [MailSourceSection],
        quickSweepRevision: Int = 0,
        pimRevision: Int = 0,
        dayBucket: Date = BrevMailRootView.briefingDayBucket(for: Date())
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(quickSweepRevision)
        hasher.combine(pimRevision)
        hasher.combine(dayBucket)
        for section in sections {
            hasher.combine(section.id)
            for folder in section.folders where folder.role == .inbox || folder.role == .sent {
                hasher.combine(folder.id)
                hasher.combine(folder.unreadCount)
                hasher.combine(folder.totalCount)
            }
        }
        return hasher.finalize()
    }

    /// Cross-platform, strictly zero-network proactive briefing refresh used by Assistant on both
    /// macOS and iOS (even when the user opens Assistant directly without visiting Today first).
    private func refreshProactiveBriefing(for sections: [MailSourceSection]) async {
        let now = Date()
        let cutoff = now.addingTimeInterval(-ProactiveAssistantEngine.alertScanWindow)
        let addresses = Set(backends.map(\.account.emailAddress) + sections.map(\.mailbox.email))
        let vipSenders = Set(cachedVIPSenderEmails.map { $0.lowercased() })
        let scope = briefingScope
        let memoryEntries = scope.restricted ? [] : await (try? agentMemoryStore?.entries(includeExpired: false, now: now)) ?? []
        let calendarSnapshot = scope.restricted ? .empty : await calendarSnapshotProvider?() ?? .empty

        var inboxBySource: [(MailSourceID, [MessageHeader])] = []
        for section in sections where section.loadError == nil {
            guard !Task.isCancelled else { return }
            let owner = backend(for: section.id)
            var headers: [MessageHeader] = []
            for folder in section.folders where folder.role == .inbox {
                if let cached = try? await Self.cachedBoundedMessageHeaders(
                    from: owner,
                    in: folder,
                    sourceID: section.id,
                    limit: 120,
                    since: cutoff
                ) {
                    headers.append(contentsOf: cached)
                }
            }
            if !headers.isEmpty {
                inboxBySource.append((section.id, headers))
            }
        }
        guard !Task.isCancelled else { return }

        let incomingInvites = calendarSnapshot.events.isEmpty
            ? [] : await loadCachedIncomingInvites(for: sections, inbox: inboxBySource, now: now)
        guard !Task.isCancelled else { return }

        let overrides = InboxCategoryOverrideStore()
        guard scope == briefingScope else { return }
        loadedBriefingScope = scope
        latestProactiveBriefing = ProactiveAssistantEngine.buildBriefing(
            inbox: inboxBySource,
            calendarSnapshot: calendarSnapshot,
            memoryEntries: memoryEntries,
            vipSenders: vipSenders,
            myAddresses: addresses,
            now: now,
            incomingInvites: incomingInvites,
            classify: { header, sourceID in
                InboxClassificationPolicy.classification(for: header, sourceID: sourceID, overrideStore: overrides).category
            }
        )
    }

    /// Scans already-cached Inbox message bodies for inline iCalendar invitations without hitting the network.
    private func loadCachedIncomingInvites(
        for sections: [MailSourceSection],
        inbox: [(MailSourceID, [MessageHeader])]? = nil,
        now: Date
    ) async -> [ProactiveIncomingInvite] {
        let cutoff = now.addingTimeInterval(-ProactiveAssistantEngine.alertScanWindow)
        let headersBySource: [(MailSourceID, [MessageHeader])]
        if let inbox {
            headersBySource = inbox
        } else {
            let inputs = sections.filter { $0.loadError == nil }.map { ($0, backend(for: $0.id)) }
            headersBySource = await MailConcurrentWork.map(inputs) { section, owner in
                var headers: [MessageHeader] = []
                for folder in section.folders where folder.role == .inbox {
                    if let cached = try? await Self.cachedBoundedMessageHeaders(
                        from: owner,
                        in: folder,
                        sourceID: section.id,
                        limit: 40,
                        since: cutoff
                    ) {
                        headers.append(contentsOf: cached)
                    }
                }
                return (section.id, headers)
            }
        }

        // Today waits for this, so read the accounts side by side and off the main thread.
        let owners = headersBySource.map { ($0.0, $0.1, backend(for: $0.0)) }
        return await MailConcurrentWork.map(owners) { sourceID, headers, owner in
            await Self.cachedIncomingInvites(in: headers, sourceID: sourceID, owner: owner)
        }.flatMap { $0 }
    }

    private nonisolated static func cachedIncomingInvites(
        in headers: [MessageHeader], sourceID: MailSourceID, owner: any MailBackend
    ) async -> [ProactiveIncomingInvite] {
        guard let bodyProvider = owner.extensionService(CachedMessageBodyProviding.self) else { return [] }
        var invites: [ProactiveIncomingInvite] = []
        for header in headers.prefix(25) {
            guard !Task.isCancelled else { return invites }
            guard let body = await bodyProvider.cachedBody(for: header.id, sourceID: sourceID) else { continue }
            if let invite = await ProactiveAssistantEngine.extractCachedIncomingInvite(
                header: header,
                body: body,
                sourceID: sourceID,
                cachedAttachmentData: { attachment in
                    await bodyProvider.cachedAttachmentData(attachment, sourceID: sourceID)
                }
            ) {
                invites.append(invite)
            }
        }
        return invites
    }

    private nonisolated static func cachedBoundedMessageHeaders(
        from owner: any MailBackend,
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader] {
        if let bounded = owner.extensionService(BoundedCachedHeaderProviding.self) {
            return try await bounded.cachedMessageHeaders(
                in: folder,
                sourceID: sourceID,
                limit: limit,
                since: since
            )
        }
        return try await owner.cachedMessageHeaders(in: folder, sourceID: sourceID)
    }

    /// Builds the Subscriptions catalog strictly from locally cached headers
    /// and cached `List-Unsubscribe` metadata — zero network calls (#295, ADR-0006).
    private func loadSubscriptionsCatalog(_ sections: [MailSourceSection]) async -> [SubscriptionSenderGroup] {
        var candidates: [SubscriptionsCandidate] = []
        var cachedIDs: [MailSourceID: Set<MessageHeader.ID>] = [:]
        for section in sections {
            let owner = backend(for: section.id)
            guard let unsubscribeProvider = owner.extensionService(CachedListUnsubscribeProviding.self) else {
                continue
            }
            let archiveScope = SubscriptionsArchiveScope(folders: section.folders, capabilities: owner.capabilities)
            var memberships: [MessageHeader] = []
            for folder in section.folders
                where folder.role != .trash && folder.role != .spam && folder.role != .drafts && folder.role != .sent {
                guard !Task.isCancelled else { return [] }
                if let headers = try? await owner.cachedMessageHeaders(in: folder, sourceID: section.id) {
                    memberships.append(contentsOf: headers)
                }
            }
            let options = await unsubscribeProvider.cachedListUnsubscribe(
                for: Set(memberships.map(\.id)), sourceID: section.id
            )
            guard !Task.isCancelled else { return [] }
            cachedIDs[section.id] = []
            for header in memberships {
                let isArchived = archiveScope?.isArchived(folderID: header.folderID) ?? false
                if !isArchived { cachedIDs[section.id]?.insert(header.id) }
                if let value = options[header.id], !value.methods.isEmpty {
                    candidates.append(SubscriptionsCandidate(
                        sourceID: section.id, header: header, listUnsubscribe: value, isArchived: isArchived
                    ))
                }
            }
        }
        return subscriptionRestorations.merge(
            into: SubscriptionsCatalogBuilder.build(candidates: candidates), cachedIDs: cachedIDs
        )
    }

    private func archiveAllSubscriptionMessages(in group: SubscriptionSenderGroup) async -> Bool {
        guard let section = sidebarSourceSections.first(where: { $0.id == group.sourceID }) else {
            return false
        }
        let owner = backend(for: group.sourceID)
        let succeeded = await SubscriptionsActions.archiveAllMessages(
            in: group,
            folders: section.folders,
            backend: owner,
            undoQueue: undoQueue,
            onUndone: { subscriptionRestorations.add($0) }
        )
        if succeeded { subscriptionRestorations.remove(id: group.id) }
        // The page takes the sender away when this returns. Waiting for the folders first
        // could take away a sender that Undo has brought back in the meantime.
        Task {
            await loadFolders()
            navigation.requestReload()
        }
        return succeeded
    }

    /// The split view's detail column at regular width and on macOS.
    private var splitDetailPane: some View {
        readingPaneDetailPane
        #if os(iOS)
        .overlay(alignment: .bottom) {
            if undoToastSitsInReaderColumn {
                // Clears the reply field at the bottom of the message.
                undoToastContent(bottomPadding: BrevSpacing.xl + 40)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: undoToastIdentity)
            }
        }
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var compactReaderDestinationContent: some View {
        // Isolate `navigation.selectedHeader` inside `ObservationScope` on
        // iPhone just like `readingPaneDetailPane` does on iPad/macOS so
        // pushing or popping a message never invalidates `FolderSidebar`
        // or `MessageListView` mid-transition.
        ObservationScope {
            if let header = compactReaderHeader ?? navigation.selectedHeader {
                compactReadingPaneDetailPane(fallbackHeader: header)
            } else {
                Color.clear.brevMailPaneSurface(.content)
            }
        }
    }

    private func compactReadingPaneDetailPane(fallbackHeader: MessageHeader) -> some View {
        // Keep the reader mounted across prev/next and message switches so
        // `MessageDetailView` reuses its warm `HTMLBodyWebViewStore` /
        // `WKWebView` instead of tearing down WebKit on every tap.
        readingPaneContent(fallbackHeader: fallbackHeader, quickReplyDisclosure: compactQuickReply)
            .environment(\.readerBarActions, MessageCommandPresentation.pushedReaderBarActions)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .brevFontSection(.reader)
            .brevMailPaneSurface(.content)
            // The pushed reader is its own navigation context, so it mounts its
            // own copy of the rail below its nav bar.
            .safeAreaInset(edge: .top, spacing: 0) {
                animatedTopChromeStatusRail
            }
            // Feedback for archive/delete/move sits above the bottom bar, not
            // over it, and survives the reader popping back to the list.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                undoToastContent(bottomPadding: BrevSpacing.sm)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: undoToastIdentity)
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .brevMailFallbackToolbar { compactReaderToolbar }
    }

    /// Whether the phone's pushed reader is on screen.
    private var isCompactReaderPresented: Bool {
        compactReaderHeader != nil && horizontalSizeClass == .compact
    }

    /// Pushes the reader for `header` onto the compact navigation stack.
    private func openCompactReader(_ header: MessageHeader) {
        unfoldedEditor = nil
        compactQuickReply.close()
        compactReaderHeader = header
        preferredCompactColumn = .detail
        isCompactListPresented = true
        isCompactReaderDestinationPresented = true
    }

    /// Pops the pushed reader back to the message list.
    private func closeCompactReader() {
        compactQuickReply.close()
        compactReaderHeader = nil
        isCompactReaderDestinationPresented = false
        preferredCompactColumn = .content
        isCompactListPresented = true
    }
    #endif

    @ViewBuilder
    private var bottomReadingPane: some View {
        #if os(macOS)
        VSplitView {
            messageListPane
                .frame(minWidth: 0, maxWidth: .infinity,
                       minHeight: navigation.isReadingFocused ? 0 : 220,
                       maxHeight: navigation.isReadingFocused ? 0 : .infinity)
                .accessibilityHidden(navigation.isReadingFocused)
            readingPaneDetailPane
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 260)
        }
        #else
        VStack(spacing: 0) {
            if let horizontalSplit = bottomStackHingeSplit {
                messageListPane
                    .frame(height: horizontalSplit.topPaneHeight)
                Divider()
                Spacer()
                    .frame(height: horizontalSplit.hingeGap)
                readingPaneDetailPane
                    .frame(maxHeight: .infinity)
            } else {
                messageListPane
                    .frame(minHeight: 220)
                Divider()
                readingPaneDetailPane
                    .frame(minHeight: 260)
            }
        }
        #endif
    }

    private func openSelectedMessageOnCompact(header: MessageHeader) {
        #if os(iOS)
        switch MailRootReadingPanePresentationPolicy.messageSelectionPresentation(
            horizontalSizeClass: horizontalSizeClass
        ) {
        case .compactOverlay:
            openCompactReader(header)
        case .splitInPlace:
            if workspaceLayout.usesDrawer { showsPortraitDrawer = false }
        }
        #endif
    }

    /// The enabled persisted saved search currently selected in the sidebar, if any.
    /// Reads `smartMailboxData` so edits to the saved-search store re-resolve.
    private var selectedSavedSearch: SmartMailbox? {
        _ = smartMailboxData
        guard let id = navigation.selectedSavedSearchID else { return nil }
        return SmartMailboxSettings.load().mailboxes.first { $0.id == id && $0.isEnabled }
    }

    /// Executes a selected saved search: attachment searches open the All
    /// Attachments surface seeded with the saved filter; message searches reuse
    /// the unified list filtered by the saved query (ADR-0041).
    @ViewBuilder
    private func savedSearchPane(_ mailbox: SmartMailbox) -> some View {
        switch mailbox.kind {
        case .attachmentSearch:
            AllAttachmentsView(
                provider: CachedAttachmentSearchRecordProvider(
                    backends: backends, sourceSections: visibleSourceSections
                ),
                navigation: navigation,
                initialFilter: AttachmentSearchFilter(
                    query: mailbox.query.text,
                    sender: mailbox.query.from,
                    folderID: mailbox.query.folderID
                ),
                onOpen: { route in openAttachmentRoute(route) }
            )
            .id(mailbox.id)
            .id(visibleSourceSections.map(\.id))
        case .messageSearch:
            UnifiedInboxListView(
                navigation: navigation,
                backends: backends,
                sourceSections: visibleSourceSections,
                canFileLocally: localBackend != nil,
                savedSearchID: mailbox.id,
                savedSearchTitle: mailbox.name,
                paneTitle: selectedMessageDestinationTitle,
                unreadCount: listUnreadCount,
                savedSearchQuery: mailbox.query,
                localMessageWorkflowState: listWorkflowStateBinding,
                currentWorkflowStateProvider: { current.currentLocalMessageWorkflowState() },
                isWorkBlocked: isMessageWorkBlocked,
                isMutationWorkBlocked: isCommandMutationBlocked,
                composeActions: listComposeActions,
                onSelectMessage: { header in
                    #if os(iOS)
                    current.openSelectedMessageOnCompact(header: header)
                    #endif
                },
                onOpenInNewWindow: canDetachReaderWindow ? { item in
                    current.openMessageInNewWindow(item.header, sourceID: item.sourceID)
                } : nil,
                onMutation: { event in
                    await current.handleMessageListMutation(event)
                },
                currentBackendsProvider: { current.currentBackendsProvider() },
                sourceSectionsRevisionProvider: { current.sourceSectionsRevision },
                isSourceAvailable: { sourceID in current.sourceSections.contains { $0.id == sourceID } }
            )
            .equatable()
        }
    }

    private static func subscriptionsRefreshKey(_ sections: [MailSourceSection], restorations: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(restorations)
        for section in sections {
            hasher.combine(section.id)
            for folder in section.folders where folder.role == .inbox {
                hasher.combine(folder.id)
                hasher.combine(folder.unreadCount)
                hasher.combine(folder.totalCount)
            }
        }
        return hasher.finalize()
    }

    @ViewBuilder
    private var subscriptionsPane: some View {
        SubscriptionsView(
            refreshKey: Self.subscriptionsRefreshKey(
                sidebarSourceSections, restorations: subscriptionRestorations.revision
            ),
            load: { await loadSubscriptionsCatalog(sidebarSourceSections) },
            canArchive: { group in
                guard let section = sidebarSourceSections.first(where: { $0.id == group.sourceID }) else {
                    return false
                }
                return MailArchiveFolderPolicy.resolve(
                    in: section.folders,
                    capabilities: backend(for: group.sourceID).capabilities
                ) != nil
            },
            onArchiveAll: { group in
                await archiveAllSubscriptionMessages(in: group)
            },
            onConfirmedUnsubscribe: { _, method in
                switch method {
                case .https(let url, _), .mailto(let url):
                    openURL(url)
                }
            },
            onSelectMessage: { sourceID, header in
                navigation.selectFolder(header.folderID, in: sourceID)
                navigation.selectedMessageID = header.id
                navigation.endSelection()
                #if os(iOS)
                if workspaceLayout.usesDrawer { showsPortraitDrawer = false }
                #endif
            }
        )
    }

    private var isCrossAccountFolderSearchActive: Bool {
        MailCrossAccountSearchPolicy.isActive(
            searchText: navigation.hasActiveSearch ? "x" : "",
            searchAllMailboxes: navigation.searchAllMailboxes,
            visibleSourceCount: visibleSourceSections.count,
            isSpecialDestination: navigation.isUnifiedInboxSelected
                || navigation.isSmartViewSelected
                || selectedSavedSearch != nil
                || navigation.isSubscriptionsSelected
                || navigation.isAllAttachmentsSelected
        )
    }

    @ViewBuilder
    private var messageListPane: some View {
        #if os(iOS)
        if navigation.isHomeSelected {
            todayPage
                .padding(.trailing, messageListHingeTrailingClearance)
                .workspaceColumnDock(visible: dockColumn == .list && mailSplitColumnCount == 3)
                .brevMailPaneSurface(.messageList)
                .navigationTitle(Text("Home", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) { animatedTopChromeStatusRail }
                .toolbar {
                    if !dockHostsCompose {
                        ToolbarItem(placement: .primaryAction) { composeToolbarButton }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Toggle(isOn: $opensHomeAtLaunch) {
                                Text("Open Home at launch", bundle: .module)
                            }
                        } label: {
                            Label(String(localized: "Home options", bundle: .module), systemImage: BrevSymbol.more)
                        }
                        .brevBarButton()
                    }
                }
                .brevMailPaneColumnWidth(messageListColumnWidth)
        } else {
            mailboxListPane
        }
        #else
        mailboxListPane
        #endif
    }

    private var mailboxListPane: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if showsMailboxSearchControl, isSearchBarVisible {
                macListSearchBar
            }
            #else
            if showsPortraitListHeading {
                MailDrawerHeading(title: selectedMessageDestinationTitle, subtitle: selectedMessageDestinationSubtitle)
            }
            #endif
            Group {
                if navigation.isSubscriptionsSelected {
                    subscriptionsPane
                } else if navigation.isAllAttachmentsSelected {
                    AllAttachmentsView(
                        provider: CachedAttachmentSearchRecordProvider(
                            backends: backends, sourceSections: visibleSourceSections
                        ),
                        navigation: navigation,
                        onOpen: { route in openAttachmentRoute(route) }
                    )
                    .id(visibleSourceSections.map(\.id))
                } else if let savedSearch = selectedSavedSearch {
                    savedSearchPane(savedSearch)
                } else if navigation.isUnifiedInboxSelected || navigation
                    .isSmartViewSelected || isCrossAccountFolderSearchActive {
                    UnifiedInboxListView(
                        navigation: navigation,
                        backends: backends,
                        sourceSections: visibleSourceSections,
                        currentSourceSectionsProvider: { current.visibleSourceSections },
                        followUpSettingsProvider: { current.settingsStore.followUpSettings() },
                        sourceSectionsRevision: sourceSectionsRevision,
                        currentSourceSectionsRevisionProvider: { current.sourceSectionsRevision },
                        canFileLocally: localBackend != nil,
                        accountOwnedMailboxEmailsByAccountID: accountOwnedMailboxEmailsByAccountID,
                        smartView: isCrossAccountFolderSearchActive ? nil : selectedSmartView,
                        isCrossAccountFolderSearch: isCrossAccountFolderSearchActive,
                        paneTitle: selectedMessageDestinationTitle,
                        unreadCount: listUnreadCount,
                        localMessageWorkflowState: listWorkflowStateBinding,
                        currentWorkflowStateProvider: { current.currentLocalMessageWorkflowState() },
                        isWorkBlocked: isMessageWorkBlocked,
                        isMutationWorkBlocked: isCommandMutationBlocked,
                        composeActions: listComposeActions,
                        onSelectMessage: { header in
                            #if os(iOS)
                            current.openSelectedMessageOnCompact(header: header)
                            #endif
                        },
                        onOpenInNewWindow: canDetachReaderWindow ? { item in
                            current.openMessageInNewWindow(item.header, sourceID: item.sourceID)
                        } : nil,
                        onMutation: { event in
                            await current.handleMessageListMutation(event)
                        },
                        onRefresh: listPullToRefresh,
                        currentBackendsProvider: { current.currentBackendsProvider() },
                        sourceSectionsRevisionProvider: { current.sourceSectionsRevision },
                        isSourceAvailable: { sourceID in current.sourceSections.contains { $0.id == sourceID } },
                        aiBackendsByAccountID: aiBackends,
                        aiBackendRevision: aiBackendsGeneration,
                        triageStore: onDeviceThreadTriageStore
                    )
                    .equatable()
                } else {
                    Group {
                        MessageListView(
                            navigation: navigation,
                            backend: selectedBackend,
                            sourceID: navigation.selectedSourceID,
                            canFileLocally: localBackend != nil,
                            accountOwnedMailboxEmails: accountOwnedMailboxEmailsByAccountID[
                                selectedBackend.account.id
                            ] ?? [],
                            folder: selectedFolder,
                            paneTitle: selectedMessageDestinationTitle,
                            paneContext: selectedMessageDestinationContext,
                            unreadCount: listUnreadCount,
                            allFolders: folders,
                            searchSyntaxDescription: selectedSearchSyntaxDescription,
                            localMessageWorkflowState: listWorkflowStateBinding,
                            currentWorkflowStateProvider: { current.currentLocalMessageWorkflowState() },
                            isWorkBlocked: isMessageWorkBlocked,
                            isMutationWorkBlocked: isCommandMutationBlocked,
                            composeActions: listComposeActions,
                            onSelectMessage: { header in
                                #if os(iOS)
                                current.openSelectedMessageOnCompact(header: header)
                                #endif
                            },
                            onMutation: { event in
                                await current.handleMessageListMutation(event)
                            },
                            onUnreadCountChanged: { folderID, delta in
                                current.applyUnreadCountChange(folderID: folderID, delta: delta)
                            },
                            onOpenInNewWindow: canDetachReaderWindow ? { header in
                                current.openMessageInNewWindow(header, sourceID: navigation.selectedSourceID)
                            } : nil,
                            onRefresh: listPullToRefresh,
                            currentBackendsProvider: { current.currentBackendsProvider() },
                            sourceSectionsRevisionProvider: { current.sourceSectionsRevision },
                            isSourceAvailable: { sourceID in current.sourceSections.contains { $0.id == sourceID } },
                            aiBackend: selectedAIBackend,
                            aiBackendRevision: aiBackendsGeneration,
                            triageStore: onDeviceThreadTriageStore
                        )
                        .equatable()
                    }
                }
            }
        }
        #if os(iOS)
        .padding(.trailing, messageListHingeTrailingClearance)
        .workspaceColumnDock(visible: dockColumn == .list && mailSplitColumnCount == 3)
        #else
        .padding(.bottom, mailSplitColumnCount == 3 || showsStandaloneBrowser ? switcherInset(in: .list) : 0)
        .workspaceDockBoundary(visible: sidebarToggleHost == .list)
        #endif
        .brevFontSection(.messageList)
        .brevMailPaneSurface(.messageList)
        // iPhone keeps Search in the toolbar, iPad above the
        // mailbox actions. macOS places a collapsible magnifying-glass button in this
        // column's toolbar section (see `toolbarList`) that reveals an in-pane
        // `NSSearchField` directly above the list, keeping search input, scope
        // controls, and results together without crowding the reader toolbar.
        #if os(iOS)
            .mailListSearch(navigation: navigation, configuration: listSearchConfiguration)
            .onGeometryChange(for: CGFloat?.self) { [measuresListHeadingColumn] proxy in
                measuresListHeadingColumn ? proxy.size.width.rounded(.down) : nil
            } action: { width in
                listHeadingColumnWidth = width
            }
            .navigationTitle(Text(verbatim: showsPortraitListHeading ? "" : selectedMessageDestinationTitle))
            .navigationBarTitleDisplayMode(.inline)
            .mailListNavigationSubtitle(nativeListSubtitle)
            .navigationBarBackButtonHidden(navigation.isInSelectionMode)
            // The rail lives inside the pane so it lays out below this
            // column's navigation bar; the list column is present in every
            // presentation, so its copy alone covers regular width.
            .safeAreaInset(edge: .top, spacing: 0) {
                animatedTopChromeStatusRail
            }
        #endif
            .brevDesktopSizing()
        #if os(macOS)
            // A full-width page has no reader column. One toolbar keeps its title
            // at the leading edge, with the actions after it.
            .brevMailFallbackToolbar {
                toolbarList
                if showsStandaloneBrowser {
                    toolbarDetailChrome
                }
            }
        #else
            .brevMailFallbackToolbar { toolbarList }
        #endif
        // Each list owns its header inset and blur, keeping the footer outside
        // the scroll viewport and the controls above the passing rows.
        #if os(macOS)
        .onPreferenceChange(SmartViewRowsAvailable.self) { hasSelectableSmartViewRows = $0 }
        // Edit > Search Mail has to open the collapsed bar, not just
        // ask an unrendered field for focus.
        .onChange(of: navigation.searchFocusRequestID) {
            if showsMailboxSearchControl {
                isSearchFieldToggledOpen = true
            }
        }
        #endif
        // Outermost, for the same reason as the folder sidebar's bounds.
        .brevMailPaneColumnWidth(messageListColumnWidth)
    }

    @ViewBuilder
    private var nativeToolbarBridge: some View {
        #if os(macOS)
        if BrevMailToolbarRuntime.usesNativeToolbar {
            BrevMailNativeToolbarBridge(
                state: BrevMailNativeToolbarState(
                    selectedHeader: navigation.selectedHeader,
                    hasSelectedFolder: selectedFolder != nil,
                    canArchive: folder(role: .archive) != nil,
                    hasPresentedSheet: navigation.presentedSheet != nil,
                    isRefreshing: activeRefreshRequest != nil,
                    isSwitchingMailbox: activeMailboxSwitchRequest != nil,
                    isPerformingCommandMutation: activeCommandMutationRequest != nil,
                    isComposeBlocked: isComposePresentationBlocked,
                    isSettingsBlocked: !canPresentSettings(),
                    canCreateTask: !isMessageWorkBlocked && navigation.presentedSheet == nil,
                    canFollowUp: navigation.presentedSheet == nil,
                    canMove: !folders.isEmpty && !isMessageWorkBlocked,
                    usesExternalSettingsWindow: onOpenSettings != nil,
                    isMailContextPresented: showsMailInspector
                ),
                actions: BrevMailNativeToolbarActions(
                    compose: {
                        presentNewMessage()
                    },
                    refresh: {
                        await refreshVisibleMail()
                    },
                    reply: { header in
                        presentReaderReply(to: header)
                    },
                    replyAll: { header in
                        presentReaderReply(to: header, mode: .all)
                    },
                    forward: { header in
                        presentForward(of: header)
                    },
                    toggleRead: { header in
                        await toggleRead(for: header)
                    },
                    toggleStar: { header in
                        await toggleStar(for: header)
                    },
                    archive: { header in
                        await archive(header: header)
                    },
                    delete: { header in
                        await trash(header: header)
                    },
                    createTask: { header in
                        presentCreateTask(for: header)
                    },
                    followUp: { header in
                        presentFollowUp(for: header)
                    },
                    move: { header in
                        presentMoveToFolder(for: header)
                    },
                    settings: {
                        presentSettings()
                    },
                    toggleMailContext: toggleMailInspector
                )
            )
            .frame(width: 0, height: 0)
        }
        #endif
    }

    #if os(macOS)
    private var sidebarRetryNotice: ImportProgressBannerPresentation? {
        guard case .importProgress(let notice) = MailRootChromeStatusPolicy.resolve(
            rootStatus: rootStatus,
            isOnline: monitor.isOnline,
            importHealth: importSyncHealth,
            folderSyncProgress: syncProgress
        ), notice.action == .retry else { return nil }
        return notice
    }
    #endif

    private var sidebarSyncStatus: FolderSidebarSyncStatus {
        FolderSidebarSyncStatus(
            isOnline: monitor.isOnline,
            isRefreshing: activeRefreshRequest != nil,
            progress: syncProgress.map { ($0.completed, $0.total) },
            health: importSyncHealth?.state
        )
    }

    #if os(iOS)
    private var showsSidebarActions: Bool {
        MailRootSettingsToolbarPolicy.showsSidebarActions(
            platform: toolbarPlatform,
            hasContent: !profiles.isEmpty || !sourceSections.isEmpty,
            isCompactWidth: horizontalSizeClass == .compact
        )
    }
    #endif

    @ToolbarContentBuilder
    private var toolbarSidebar: some ToolbarContent {
        if MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .sidebar,
            platform: toolbarPlatform
        ) {
            ToolbarItem(placement: .primaryAction) {
                settingsToolbarButton
            }
        }
        // Brev's flat sidebar toggle where the system's glass one was: the
        // trailing edge of the sidebar's toolbar section (#405).
        #if os(macOS) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if !BrevMailToolbarRuntime.usesNativeToolbar, sidebarToggleHost == .sidebar {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    sidebarToggleButton
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        #endif
        #if os(iOS)
        if showsSidebarActions, !dockHostsCompose {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: presentNewMessage) {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(theme.accent.color)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canPresentCompose())
                .brevDisabledFade(!canPresentCompose())
                .accessibilityLabel(String(localized: "Compose", bundle: .module))
                .help(String(localized: "Compose", bundle: .module))
            }
        }
        #endif
    }

    /// Presents the selected mailbox list. An iPad in landscape keeps its columns. In
    /// portrait the sidebar lies over the mail, so it closes once a mailbox is chosen.
    private func openSelectedMessagesOnCompact() {
        #if os(iOS)
        if unfoldedDivision != nil {
            showsUnfoldedList = true
            return
        }
        if horizontalSizeClass == .regular,
           MailRootSidebarTogglePolicy.sidebarCoversMessages(in: rootHingeObservation.containerSize) {
            splitViewVisibility = navigation.isAssistantSelected ? .detailOnly : .doubleColumn
            return
        }
        guard hasSelectedMessageDestination,
              MailRootReadingPanePresentationPolicy.usesCompactReaderPresentation(
                  horizontalSizeClass: horizontalSizeClass
              )
        else { return }
        Task { @MainActor in
            // Compact NavigationSplitView can ignore a column mutation made in
            // the same update as a row selection. Yield once before requesting
            // the selected mailbox so both a new selection and reselecting the
            // active row always escape the sidebar.
            await Task.yield()
            // A result may have opened while the request to show the list was queued.
            guard hasSelectedMessageDestination else { return }
            if compactReaderHeader != nil,
               navigation.isHomeSelected || !MailCrossAccountSearchPolicy.shouldNavigateCompactOnFolderChange(in: navigation) {
                return
            }
            preferredCompactColumn =
                MailRootReadingPanePresentationPolicy.compactColumnAfterSelectingFolder(
                    presentation: readingPanePresentation
                )
            splitViewVisibility = .detailOnly
        }
        #endif
    }

    private var hasSelectedMessageDestination: Bool {
        navigation.selectedFolderID != nil
            || navigation.isUnifiedInboxSelected
            || navigation.isSmartViewSelected
            || navigation.selectedSavedSearchID != nil
            || navigation.isSubscriptionsSelected
            || navigation.isAllAttachmentsSelected
    }

    private var selectedMessageDestinationTitle: String {
        if navigation.isUnifiedInboxSelected {
            return String(localized: "All Inboxes", bundle: .module)
        }
        if let smartView = MailboxSmartView.selected(for: navigation) {
            return smartView.title
        }
        if navigation.isSubscriptionsSelected {
            return String(localized: "Subscriptions", bundle: .module)
        }
        if navigation.isAllAttachmentsSelected {
            return String(localized: "All Attachments", bundle: .module)
        }
        if let selectedSavedSearch {
            return selectedSavedSearch.name
        }
        if let origin = navigation.searchOriginSourceFolderID,
           let section = sourceSections.first(where: { $0.id == origin.sourceID }),
           let folder = section.folders.first(where: { $0.id == origin.folderID }) {
            return MailRootMessageListTitlePolicy.folderTitle(
                folder: folder,
                sourceID: origin.sourceID,
                aliasPreferences: folderAliasPreferences,
                capabilities: backend(for: origin.sourceID).capabilities
            )
        }
        if let folder = selectedFolder {
            return MailRootMessageListTitlePolicy.folderTitle(
                folder: folder,
                sourceID: navigation.selectedSourceID,
                aliasPreferences: folderAliasPreferences,
                capabilities: backend(for: navigation.selectedSourceID).capabilities
            )
        }
        return String(localized: "Messages", bundle: .module)
    }

    private var selectedMessageDestinationContext: String? {
        guard MailRootMessageListTitlePolicy.showsAccountContext(
            hasSelectedFolder: navigation.selectedFolderID != nil,
            isUnifiedInboxSelected: navigation.isUnifiedInboxSelected,
            isSmartViewSelected: navigation.isSmartViewSelected,
            isAllAttachmentsSelected: navigation.isAllAttachmentsSelected,
            hasSelectedSavedSearch: selectedSavedSearch != nil
        ) else { return nil }
        let account = selectedSourceSection?.account ?? selectedBackend.account
        let mailbox = selectedSourceSection?.mailbox
            ?? mailboxes.first { $0.id == activeMailboxID }
        return MailRootMessageListTitlePolicy.accountContext(
            mailboxDisplayName: mailbox?.displayName ?? "",
            accountDisplayName: account.displayName,
            mailboxEmail: mailbox?.email ?? account.emailAddress
        )
    }

    private var selectedMessageDestinationUnreadCount: Int? {
        MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: navigation.isUnifiedInboxSelected,
            isSmartViewSelected: navigation.isSmartViewSelected,
            isAllAttachmentsSelected: navigation.isAllAttachmentsSelected,
            hasSelectedSavedSearch: selectedSavedSearch != nil,
            selectedFolderUnreadCount: selectedFolder?.unreadCount,
            unifiedInboxUnreadCounts: visibleSourceSections.map {
                $0.folders.first { $0.role == .inbox }?.unreadCount ?? 0
            }
        )
    }

    private func quickReplyRecipientName(for reply: MailRootReplyTarget) -> String {
        let header = reply.header
        guard let recipientEmail = reply.recipients.first else { return header.from.displayName }
        let recipient = (header.replyTo + [header.from]).first {
            $0.email.caseInsensitiveCompare(recipientEmail) == .orderedSame
        }
        return recipient?.displayName ?? recipientEmail
    }

    /// Columns in the current split view, for the sidebar toggle's states.
    private var mailSplitColumnCount: Int {
        if showsStandaloneBrowser { return 2 }
        return MailRootSidebarTogglePolicy.columnCount(
            isAssistantSelected: navigation.isAssistantSelected,
            readingPane: readingPanePresentation
        )
    }

    #if os(iOS)
    /// The column that shows the sections on an iPad in landscape: the leftmost one on screen.
    private var dockColumn: MailRootSidebarToggleHost {
        MailRootSidebarTogglePolicy.host(
            for: splitViewVisibility,
            columnCount: mailSplitColumnCount,
            isAssistantSelected: navigation.isAssistantSelected
        )
    }
    #endif

    #if os(macOS)
    private var isMailSidebarHidden: Bool {
        MailRootSidebarTogglePolicy.isSidebarHidden(splitViewVisibility, columnCount: mailSplitColumnCount)
    }

    private func switcherInset(in pane: MailRootSidebarToggleHost) -> CGFloat {
        sidebarToggleHost == pane && switcherWorkspace != nil ? BrevSectionSwitcher.desktopHeight : 0
    }

    private var sidebarToggleHost: MailRootSidebarToggleHost {
        MailRootSidebarTogglePolicy.host(
            for: splitViewVisibility,
            columnCount: mailSplitColumnCount,
            isAssistantSelected: navigation.isAssistantSelected
        )
    }

    /// The flat mailbox-sidebar toggle that replaces the system's glass one on
    /// macOS 26 (#405). View > Hide Sidebar and Control-Command-S still go
    /// through `toggleSidebar:`; the split view reports that back through
    /// `splitViewVisibility`, which moves this button with it.
    private var sidebarToggleButton: some View {
        let isHidden = isMailSidebarHidden
        let title = MailRootSidebarTogglePolicy.title(isSidebarHidden: isHidden)
        return Button {
            withAnimation(reduceMotion ? nil : .default) {
                if navigation.isReadingFocused {
                    navigation.isReadingFocused = false
                    return
                }
                splitViewVisibility = MailRootSidebarTogglePolicy.toggled(
                    splitViewVisibility,
                    columnCount: mailSplitColumnCount
                )
            }
        } label: {
            Label(title, systemImage: MailRootSidebarTogglePolicy.symbolName)
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isHidden
            ? String(localized: "Hidden", bundle: .module)
            : String(localized: "Shown", bundle: .module))
        .help(title)
    }

    #if compiler(>=6.2)
    /// The toggle at the leading edge of `host`'s toolbar section while the
    /// mailboxes are hidden and `host` is the leftmost column on screen. Older
    /// toolchains lack `sharedBackgroundVisibility` and keep the system toggle;
    /// the whole builder is compiled out because they reject an empty one.
    @ToolbarContentBuilder
    private func sidebarToggleToolbar(in host: MailRootSidebarToggleHost) -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            if !BrevMailToolbarRuntime.usesNativeToolbar, host != .sidebar, sidebarToggleHost == host {
                ToolbarItem(placement: .primaryAction) {
                    sidebarToggleButton
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }
    #endif

    private var macToolbarDestinationTitle: some View {
        MailListTitle(
            title: selectedMessageDestinationTitle,
            context: selectedMessageDestinationContext,
            unreadCount: selectedMessageDestinationUnreadCount,
            inToolbar: true
        )
        // The toolbar kept the previous page's name for VoiceOver.
        .id(selectedMessageDestinationTitle)
        .environment(\.brevTheme, theme)
        .help(selectedMessageDestinationSubtitle ?? selectedMessageDestinationTitle)
    }
    #endif

    @ToolbarContentBuilder
    private var toolbarList: some ToolbarContent {
        #if os(macOS)
        // While the mailboxes are hidden, the sidebar toggle leads the list's
        // section, where the system toggle used to move to (#405).
        #if compiler(>=6.2)
        sidebarToggleToolbar(in: .list)
        #endif
        // The mailbox name leads the list column and the filter sits at its
        // trailing edge (#405). Neither draws the Liquid Glass capsule macOS 26
        // puts behind toolbar items: a title is not a control, and the filter
        // matches the flat reader actions.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) {
                macToolbarDestinationTitle
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) {
                macToolbarDestinationTitle
            }
        }
        #else
        ToolbarItem(placement: .primaryAction) {
            macToolbarDestinationTitle
        }
        #endif
        // Keeps the section occupied so the detail column's action cluster does
        // not slide left across the message list.
        ToolbarItem(placement: .primaryAction) {
            Spacer()
        }
        if showsListTrailingToolbarControls {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .primaryAction) {
                    listTrailingToolbarControls
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    listTrailingToolbarControls
                }
            }
            #else
            ToolbarItem(placement: .primaryAction) {
                listTrailingToolbarControls
            }
            #endif
        }
        #else
        if !navigation.isInSelectionMode {
            if usesThemedListHeading {
                ToolbarItem(placement: .principal) {
                    MailCompactListHeading(
                        title: selectedMessageDestinationTitle,
                        subtitle: horizontalSizeClass == .compact ? selectedMessageDestinationSubtitle : unreadFirstSubtitle,
                        unreadCount: selectedMessageDestinationUnreadCount,
                        isCompactWidth: horizontalSizeClass == .compact,
                        maxWidth: listHeadingMaxWidth
                    )
                }
            }
            if !dockHostsCompose {
                ToolbarItem(placement: .primaryAction) {
                    composeToolbarButton
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if showsMailboxFilterControl {
                    mailboxFilterToolbarControl
                }

                // iOS and iPadOS rely on pull-to-refresh and ⌘R, keeping the
                // list toolbar focused on Filter, which also holds Select (#398).
                if MailRootMailboxActionToolbarPolicy.showsListRefreshButton(platform: toolbarPlatform),
                   MailRootMailboxActionToolbarPolicy.showsMailboxActions(
                       on: .messageList,
                       platform: toolbarPlatform
                   ) {
                    refreshToolbarButton
                }

                if MailRootSettingsToolbarPolicy.showsSettingsButton(
                    on: .messageList,
                    platform: toolbarPlatform
                ) {
                    settingsToolbarButton
                }
            }
        }
        #endif
    }

    #if os(iOS)
    /// What the system search field offers for the list on screen.
    private var listSearchConfiguration: MailListSearchConfiguration? {
        guard showsMailSearch else { return nil }
        if navigation.isSubscriptionsSelected {
            return MailListSearchConfiguration(
                showsMailboxScope: false,
                offersFieldTokens: false,
                offersSuggestions: false,
                availableExecutions: []
            )
        }
        if selectedSavedSearch != nil {
            return MailListSearchConfiguration(
                showsMailboxScope: false,
                offersFieldTokens: false,
                offersSuggestions: true,
                availableExecutions: []
            )
        }
        if navigation.isUnifiedInboxSelected || navigation.isSmartViewSelected {
            let backendsByAccountID = Dictionary(backends.map { ($0.account.id, $0) }) { _, latest in latest }
            return MailListSearchConfiguration(
                showsMailboxScope: false,
                offersFieldTokens: false,
                offersSuggestions: true,
                availableExecutions: UnifiedInboxSearchPolicy.availableExecutions(from: visibleSourceSections) {
                    backendsByAccountID[$0.accountID]?.capabilities ?? []
                }
            )
        }
        if isCrossAccountFolderSearchActive {
            let backendsByAccountID = Dictionary(backends.map { ($0.account.id, $0) }) { _, latest in latest }
            return MailListSearchConfiguration(
                showsMailboxScope: true,
                offersFieldTokens: true,
                offersSuggestions: true,
                availableExecutions: UnifiedInboxSearchPolicy.availableExecutions(from: visibleSourceSections) {
                    backendsByAccountID[$0.accountID]?.capabilities ?? []
                }
            )
        }
        return MailListSearchConfiguration(
            showsMailboxScope: true,
            offersFieldTokens: true,
            offersSuggestions: true,
            availableExecutions: MessageListSearchExecutionPolicy.availableExecutions(
                capabilities: selectedBackend.capabilities
            )
        )
    }

    /// Pull to refresh runs the same refresh as the Refresh command. It runs in its own task
    /// so the list view re-rendering after the refresh cannot cancel it mid-fetch.
    private var listPullToRefresh: (() async -> Bool?)? {
        {
            await Task { await current.refreshVisibleMail() }.value
        }
    }
    #else
    private var listPullToRefresh: (() async -> Bool?)? { nil }
    #endif

    #if os(iOS)
    // The navigation stack keeps its collapsed title when rotating from landscape.
    private var showsPortraitListHeading: Bool {
        workspaceLayout.usesDrawer && !navigation.isInSelectionMode && unfoldedEditor != .search
    }

    // Use the same themed secondary text and adaptive unread count on iPad and iPhone.
    // A portrait drawer already draws its own heading below the toolbar.
    private var usesThemedListHeading: Bool {
        !showsPortraitListHeading && !navigation.hasActiveSearch && !navigation.isInSelectionMode
    }

    private var measuresListHeadingColumn: Bool {
        MailRootMessageListTitlePolicy.measuresListColumn(
            regularWidth: horizontalSizeClass == .regular, accessibilitySize: dynamicTypeSize.isAccessibilitySize,
            unfolded: unfoldedDivision != nil
        )
    }

    private var listHeadingMaxWidth: CGFloat? {
        if measuresListHeadingColumn {
            return MailRootMessageListTitlePolicy.regularAccessibilityHeadingWidth(
                columnWidth: listHeadingColumnWidth ?? messageListColumnWidth?.minimum ?? 280,
                showsCompose: !dockHostsCompose
            )
        }
        return MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            isVerticalSplit: unfoldedDivision?.orientation == .vertical,
            roomyContainerWidth: dockHostsCompose ? rootHingeObservation.containerSize.width : nil
        )
    }

    private var nativeListSubtitle: String? {
        guard !showsPortraitListHeading, !usesThemedListHeading, !navigation.isInSelectionMode else { return nil }
        return unreadFirstSubtitle
    }

    private var unreadFirstSubtitle: String? {
        MailRootMessageListTitlePolicy.subtitle(
            context: selectedMessageDestinationContext, unreadCount: selectedMessageDestinationUnreadCount, unreadFirst: true
        )
    }
    #endif

    private var selectedMessageDestinationSubtitle: String? {
        MailRootMessageListTitlePolicy.subtitle(
            context: selectedMessageDestinationContext, unreadCount: selectedMessageDestinationUnreadCount
        )
    }

    /// Refreshes the visible mailbox.
    private var refreshToolbarButton: some View {
        Button {
            Task { await refreshVisibleMail() }
        } label: {
            // `Label` + `.iconOnly`, not a bare `Image`: iPhone toolbars drop
            // the accessibility element of image-only buttons, so VoiceOver
            // and UI automation saw an unlabeled button even with an explicit
            // `accessibilityLabel` (the related feature request). The label's title is the
            // accessibility name; the explicit label stays for the state note.
            Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                .labelStyle(.iconOnly)
        }
        .disabled(visibleRefreshTarget == nil || !canStartRefresh())
        .brevBarButton()
        .accessibilityLabel(String(localized: "Refresh", bundle: .module))
        .help(String(localized: "Refresh", bundle: .module))
    }

    private var showsMailSearch: Bool {
        MessageListSearchFieldPolicy.showsMailSearch(
            isAllAttachments: navigation.isAllAttachmentsSelected,
            savedSearchKind: selectedSavedSearch?.kind
        )
    }

    #if os(macOS)
    /// Whether the visible list column accepts the message-list search bar.
    private var showsMailboxSearchControl: Bool {
        showsMailSearch && !navigation.isSubscriptionsSelected
    }

    private var isSearchBarVisible: Bool {
        isSearchFieldToggledOpen || navigation.hasActiveSearch
    }

    private var isSearchButtonActive: Bool {
        navigation.hasActiveSearch
    }

    private var showsListTrailingToolbarControls: Bool {
        showsMailboxSearchControl
            || (MailboxFilterControlPolicy.usesToolbarControl(platform: toolbarPlatform)
                && showsMailboxFilterControl)
    }

    /// Compact Search + Filter cluster hosted in a single list-column toolbar item
    /// so both controls stay strictly to the left of the list/reader divider even
    /// when the list column is narrow.
    private var listTrailingToolbarControls: some View {
        HStack(spacing: BrevSpacing.xs) {
            if showsMailboxSearchControl {
                searchToolbarButton
            }
            if MailboxFilterControlPolicy.usesToolbarControl(platform: toolbarPlatform),
               showsMailboxFilterControl {
                mailboxFilterToolbarControl
            }
        }
    }

    /// Magnifying-glass trigger in the list column's toolbar, paired beside Filter.
    private var searchToolbarButton: some View {
        Button(action: handleSearchToolbarButtonTap) {
            Label(
                isSearchButtonActive
                    ? String(localized: "Search messages, filter active", bundle: .module)
                    : String(localized: "Search messages", bundle: .module),
                systemImage: isSearchButtonActive ? "magnifyingglass.circle.fill" : "magnifyingglass"
            )
            .labelStyle(.iconOnly)
            .foregroundStyle(isSearchButtonActive ? theme.accent.color : theme.textPrimary.color)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(isSearchButtonActive ? theme.accent.color : nil)
        .accessibilityLabel(isSearchButtonActive
            ? String(localized: "Search messages, filter active", bundle: .module)
            : String(localized: "Search messages", bundle: .module))
        .help(isSearchButtonActive
            ? String(localized: "Search Mail (filter active)", bundle: .module)
            : String(localized: "Search Mail", bundle: .module))
    }

    /// Full-width search field pinned directly at the top of the mail list.
    /// Hosted in a dedicated leaf view so `$navigation.searchText` keystrokes do not
    /// invalidate `BrevMailRootView`'s three-pane split layout or toolbars.
    private var macListSearchBar: some View {
        MacListSearchBarLeaf(
            navigation: navigation,
            isInbox: selectedFolder?.role == .inbox,
            isSearchFieldToggledOpen: $isSearchFieldToggledOpen,
            lastEmptySearchAutoCollapseAt: $lastEmptySearchAutoCollapseAt
        )
    }

    private func handleSearchToolbarButtonTap() {
        switch MessageListSearchExpansionPolicy.toolbarButtonAction(
            isToggledOpen: isSearchFieldToggledOpen,
            query: navigation.searchText
        ) {
        case .openAndFocus:
            if let collapsedAt = lastEmptySearchAutoCollapseAt,
               Date().timeIntervalSince(collapsedAt) < 0.25 {
                lastEmptySearchAutoCollapseAt = nil
                return
            }
            lastEmptySearchAutoCollapseAt = nil
            isSearchFieldToggledOpen = true
            navigation.requestSearchFocus()
        case .focus:
            lastEmptySearchAutoCollapseAt = nil
            isSearchFieldToggledOpen = true
            navigation.requestSearchFocus()
        case .collapse:
            lastEmptySearchAutoCollapseAt = nil
            isSearchFieldToggledOpen = false
        }
    }
    #endif

    /// Sort and filter for the visible message list. macOS hosts it in the
    /// window toolbar above the column it filters — where Mail puts it; iOS
    /// hosts it in the navigation bar, where it also starts selection and
    /// leads to Home, so the mailbox name keeps the rest of the bar.
    private var mailboxFilterToolbarControl: some View {
        MailboxFilterMenu(
            navigation: navigation,
            lockedFilters: selectedSmartView?.query.activeFilters ?? [],
            homeNavigation: toolbarPlatform == .iOS && !navigation.hasActiveSearch ? navigation : nil,
            offersSelection: toolbarPlatform == .iOS
        )
    }

    /// Attachment and Subscriptions surfaces are not standard message lists, so
    /// quick filters would be inert there.
    private var showsMailboxFilterControl: Bool {
        showsMailSearch && !navigation.isSubscriptionsSelected
    }

    private var placeholderComposeAction: (() -> Void)? {
        #if os(iOS)
        if horizontalSizeClass == .regular, navigation.selectedHeader == nil,
           !navigation.isInSelectionMode, unfoldedEditor == nil, canPresentCompose() {
            return presentNewMessage
        }
        #endif
        return nil
    }

    /// New Message. Placed by `MailRootMailboxActionToolbarPolicy`.
    private var composeToolbarButton: some View {
        Button {
            presentNewMessage()
        } label: {
            Label(String(localized: "Compose", bundle: .module), systemImage: "square.and.pencil")
                .labelStyle(.iconOnly)
        }
        .disabled(!canPresentCompose())
        .accessibilityLabel(String(localized: "Compose", bundle: .module))
        .help(String(localized: "Compose", bundle: .module))
    }

    /// The reader's actions as flat icons on macOS 26 (#405). The Liquid Glass
    /// capsule behind each group was the window's strongest Apple Mail cue,
    /// and it widened the cluster until it ran into the sender panel. The
    /// fixed spacers between groups still keep reply and filing apart.
    @ToolbarContentBuilder
    private var toolbarDetailChrome: some ToolbarContent {
        #if os(macOS) && compiler(>=6.2)
        // Reader-only window: the reader is the leftmost column (#405).
        sidebarToggleToolbar(in: .reader)
        if #available(macOS 26.0, *) {
            toolbarDetail
                .sharedBackgroundVisibility(.hidden)
        } else {
            toolbarDetail
        }
        #else
        toolbarDetail
        #endif
    }

    @ToolbarContentBuilder
    private var toolbarDetail: some ToolbarContent {
        // Compose leads the reader's cluster and stays available with nothing
        // selected, unlike the primary message actions that follow it.
        if MailRootMailboxActionToolbarPolicy.showsMailboxActions(
            on: .detail,
            platform: toolbarPlatform
        ) {
            // Push the reader's actions to the trailing edge so they sit with
            // the search field instead of ending wherever the list column
            // happens to stop on a wide window.
            #if os(macOS) && compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            #endif
            if toolbarPlatform != .macOS {
                ToolbarItem(placement: .primaryAction) {
                    refreshToolbarButton
                }
            }
            ToolbarItem(placement: .primaryAction) {
                composeToolbarButton
            }
            #if os(macOS) && compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            #endif
        }

        if navigation.hasSelectedHeader {
            if MailRootDetailToolbarPolicy.usesCondensedLayout(platform: toolbarPlatform) {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button {
                            guard let header = navigation.selectedHeader else { return }
                            presentReaderReply(to: header, mode: .all)
                        } label: {
                            Label(
                                String(localized: "Reply All", bundle: .module),
                                systemImage: "arrowshape.turn.up.left.2"
                            )
                        }
                        Button {
                            guard let header = navigation.selectedHeader else { return }
                            presentForward(of: header)
                        } label: {
                            Label(
                                String(localized: "Forward", bundle: .module),
                                systemImage: "arrowshape.turn.up.right"
                            )
                        }
                    } label: {
                        Label(
                            String(localized: "Reply", bundle: .module),
                            systemImage: "arrowshape.turn.up.left"
                        )
                        .labelStyle(.iconOnly)
                    } primaryAction: {
                        guard let header = navigation.selectedHeader else { return }
                        presentReaderReply(to: header)
                    }
                    .disabled(!canPresentCompose())
                    .brevBarButton()
                    .accessibilityLabel(String(localized: "Reply", bundle: .module))
                    .help(MailSingleKeyShortcut.reply.help(
                        String(localized: "Reply", bundle: .module),
                        enabled: showsSingleKeyHints
                    ))
                }
                // Reply and filing actions read as two capsules (#306); macOS 26
                // and iPadOS 26 otherwise draw adjacent groups in one container.
                #if os(macOS) && compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                #elseif os(iOS) && compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                #endif
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        Task { await archive(header: header) }
                    } label: {
                        #if os(iOS)
                        Label(String(localized: "Archive", bundle: .module), systemImage: "archivebox")
                            .labelStyle(.iconOnly)
                        #else
                        Image(systemName: "archivebox")
                        #endif
                    }
                    .disabled(folder(role: .archive) == nil || !canStartCommandMutation())
                    .brevBarButton()
                    .accessibilityLabel(String(localized: "Archive", bundle: .module))
                    .help(MailSingleKeyShortcut.archive.help(
                        String(localized: "Archive", bundle: .module),
                        enabled: showsSingleKeyHints
                    ))

                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        Task { await trash(header: header) }
                    } label: {
                        #if os(iOS)
                        Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
                            .labelStyle(.iconOnly)
                        #else
                        Image(systemName: "trash")
                        #endif
                    }
                    .disabled(!canStartCommandMutation())
                    .brevBarButton()
                    .accessibilityLabel(String(localized: "Delete", bundle: .module))
                    .help(MailSingleKeyShortcut.delete.help(
                        String(localized: "Delete", bundle: .module),
                        enabled: showsSingleKeyHints
                    ))

                    #if os(macOS)
                    if MailRootDetailToolbarPolicy.showsFilingActions(
                        platform: toolbarPlatform,
                        readerWidth: readerPaneWidth
                    ) {
                        if !folders.isEmpty {
                            Button {
                                guard let header = navigation.selectedHeader else { return }
                                presentMoveToFolder(for: header)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .disabled(isMessageWorkBlocked)
                            .accessibilityLabel(String(localized: "Move", bundle: .module))
                            .help(String(localized: "Move to folder", bundle: .module))
                        }

                        ReaderToolbarSnoozeButton(
                            navigation: navigation,
                            hasAnySnoozes: !currentLocalMessageWorkflowState().snoozes.isEmpty,
                            isDisabled: isMessageWorkBlocked || navigation.presentedSheet != nil,
                            showsSingleKeyHints: showsSingleKeyHints,
                            isSnoozed: { isReaderSnoozed($0) },
                            onToggle: { header in
                                readerToggleSnooze(header: header, sourceID: navigation.selectedSourceID)
                            }
                        )
                    }
                    #endif

                    if MailRootDetailToolbarPolicy.showsFlagButton(
                        platform: toolbarPlatform,
                        readerWidth: readerPaneWidth
                    ) {
                        ReaderToolbarFlagButton(
                            navigation: navigation,
                            isDisabled: !canStartCommandMutation(),
                            showsSingleKeyHints: showsSingleKeyHints
                        ) { header in
                            Task { await toggleStar(for: header) }
                        }
                    } else if MailRootDetailToolbarPolicy.showsRootOverflowMenu(platform: toolbarPlatform) {
                        Menu {
                            ReaderToolbarDeferredMenu {
                                detailToolbarOverflowMenuContent
                            }
                        } label: {
                            Image(systemName: BrevSymbol.more)
                        }
                        .menuIndicator(.hidden)
                        .brevBarButton()
                        .accessibilityLabel(String(localized: "More message actions", bundle: .module))
                        .help(String(localized: "More message actions", bundle: .module))
                    }
                }
            } else {
                ToolbarItemGroup(placement: .primaryAction) {
                    ReaderToolbarFlagButton(
                        navigation: navigation,
                        isDisabled: !canStartCommandMutation(),
                        showsSingleKeyHints: false
                    ) { header in
                        Task { await toggleStar(for: header) }
                    }

                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        presentReaderReply(to: header)
                    } label: {
                        Image(systemName: "arrowshape.turn.up.left")
                    }
                    .disabled(!canPresentCompose())
                    .accessibilityLabel(String(localized: "Reply", bundle: .module))

                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        presentForward(of: header)
                    } label: {
                        Image(systemName: "arrowshape.turn.up.right")
                    }
                    .disabled(!canPresentCompose())
                    .accessibilityLabel(String(localized: "Forward", bundle: .module))

                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        Task { await archive(header: header) }
                    } label: {
                        Image(systemName: "archivebox")
                    }
                    .disabled(folder(role: .archive) == nil || !canStartCommandMutation())
                    .accessibilityLabel(String(localized: "Archive", bundle: .module))

                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        Task { await trash(header: header) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(!canStartCommandMutation())
                    .accessibilityLabel(String(localized: "Delete", bundle: .module))
                }
            }

            // Retain the customizable direct workflow items when policy opts
            // into them; the default policy keeps them in More.
            #if os(macOS)
            if MailRootDetailToolbarPolicy.showsMessageOrganizerActions(
                platform: toolbarPlatform,
                readerWidth: readerPaneWidth
            ) {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                #endif
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        presentCreateTask(for: header)
                    } label: {
                        Image(systemName: "checklist")
                    }
                    .disabled(isMessageWorkBlocked || navigation.presentedSheet != nil)
                    .accessibilityLabel(String(localized: "Create Task", bundle: .module))
                    .help(String(localized: "createTask.lower", bundle: .module))
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        guard let header = navigation.selectedHeader else { return }
                        presentFollowUp(for: header)
                    } label: {
                        Image(systemName: FollowUpReminderPresentation.symbolName)
                    }
                    .disabled(navigation.presentedSheet != nil)
                    .accessibilityLabel(String(localized: "Follow Up", bundle: .module))
                    .help(String(localized: "Follow Up", bundle: .module))
                }
                ToolbarItem(placement: .primaryAction) {
                    ReaderToolbarSnoozeButton(
                        navigation: navigation,
                        hasAnySnoozes: !currentLocalMessageWorkflowState().snoozes.isEmpty,
                        isDisabled: isMessageWorkBlocked || navigation.presentedSheet != nil,
                        showsSingleKeyHints: false,
                        isSnoozed: { isReaderSnoozed($0) },
                        onToggle: { header in
                            readerToggleSnooze(header: header, sourceID: navigation.selectedSourceID)
                        }
                    )
                }
                if !folders.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            guard let header = navigation.selectedHeader else { return }
                            presentMoveToFolder(for: header)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .disabled(isMessageWorkBlocked)
                        .accessibilityLabel(String(localized: "Move", bundle: .module))
                        .help(String(localized: "Move to folder", bundle: .module))
                    }
                }
            }
            #endif
        }

        #if os(macOS)
        if !navigation.hasSelectedHeader {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        Task { await refreshVisibleMail() }
                    } label: {
                        Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                    }
                    .disabled(visibleRefreshTarget == nil || !canStartRefresh())
                } label: {
                    Image(systemName: BrevSymbol.more)
                }
                .menuIndicator(.hidden)
                .accessibilityLabel(String(localized: "More message actions", bundle: .module))
                .help(String(localized: "More message actions", bundle: .module))
            }
        }
        #endif

        if MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .detail,
            platform: toolbarPlatform
        ), !navigation.hasSelectedHeader
            || !MailRootDetailToolbarPolicy.usesCondensedLayout(platform: toolbarPlatform) {
            ToolbarItem(placement: .primaryAction) {
                settingsToolbarButton
            }
        }
    }

    @ViewBuilder
    private var detailToolbarOverflowMenuContent: some View {
        if let header = navigation.selectedHeader {
            #if os(macOS)
            CopyMessageLinkButton(header: header, accountID: selectedBackend.account.id, sourceID: navigation.selectedSourceID)
            TranslateMessageButton(
                selection: navigation.translation,
                target: .init(header, sourceID: navigation.selectedSourceID, accountID: selectedBackend.account.id)
            )
            Button {
                Task { await refreshVisibleMail() }
            } label: {
                Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
            }
            .disabled(visibleRefreshTarget == nil || !canStartRefresh())

            Divider()

            Button {
                Task { await toggleRead(for: header) }
            } label: {
                Label(
                    MessageCommandPresentation.readToggleTitle(for: header),
                    systemImage: header.isRead ? "envelope.badge" : "envelope.open"
                )
            }
            .disabled(!canStartCommandMutation())

            Button {
                Task { await toggleStar(for: header) }
            } label: {
                Label(
                    MessageCommandPresentation.flagToggleTitle(for: header),
                    systemImage: MessageCommandPresentation.flagToggleSymbolName(for: header)
                )
            }
            .disabled(!canStartCommandMutation())
            #endif

            if toolbarPlatform == .macOS,
               !MailRootDetailToolbarPolicy.showsMessageOrganizerActions(
                   platform: toolbarPlatform,
                   readerWidth: readerPaneWidth
               ) {
                // Workflow actions stay secondary to the core
                // reader actions.
                Button {
                    presentCreateTask(for: header)
                } label: {
                    Label(String(localized: "createTask.menu", bundle: .module), systemImage: "checklist")
                }
                .disabled(isMessageWorkBlocked || navigation.presentedSheet != nil)

                Button {
                    presentFollowUp(for: header)
                } label: {
                    Label(
                        FollowUpReminderPresentation.menuTitle.askingFirst,
                        systemImage: FollowUpReminderPresentation.symbolName
                    )
                }
                .disabled(navigation.presentedSheet != nil)

                if !MailRootDetailToolbarPolicy.showsFilingActions(
                    platform: toolbarPlatform,
                    readerWidth: readerPaneWidth
                ) {
                    Button {
                        readerToggleSnooze(header: header, sourceID: navigation.selectedSourceID)
                    } label: {
                        Label(snoozeMenuTitle(for: header), systemImage: snoozeMenuSymbolName(for: header))
                    }
                    .disabled(isMessageWorkBlocked || navigation.presentedSheet != nil)

                    if !folders.isEmpty {
                        Button {
                            presentMoveToFolder(for: header)
                        } label: {
                            Label(String(localized: "move.menu", bundle: .module), systemImage: "folder")
                        }
                        .disabled(isMessageWorkBlocked)
                    }
                }

                let relatedPresentation = RelatedConversationBarPresentation(
                    controller: relatedConversation
                )
                if relatedPresentation.actions.contains(.loadRelatedMail) {
                    Button {
                        relatedConversation.loadRelatedMail()
                    } label: {
                        Label(
                            String(localized: "Load Related Mail", bundle: .module),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                    }
                    .disabled(isMessageWorkBlocked)
                }
                if relatedPresentation.actions.contains(.includeSpamAndTrash) {
                    Button {
                        relatedConversation.includeSpamAndTrash()
                    } label: {
                        Label(
                            String(localized: "Include Spam and Trash", bundle: .module),
                            systemImage: "tray.full"
                        )
                    }
                    .disabled(isMessageWorkBlocked)
                }
            }

            if MailRootSettingsToolbarPolicy.showsSettingsButton(
                on: .detail,
                platform: toolbarPlatform
            ) {
                Button {
                    presentSettings()
                } label: {
                    Label(String(localized: "Settings", bundle: .module), systemImage: "gearshape")
                }
                .disabled(!canPresentSettings())
            }
        }
    }

    #if os(iOS)
    /// The pushed reader's chrome, mirroring iOS Mail (`CompactReaderChromePolicy`):
    /// an explicitly labeled Back chevron (avoiding the unlabeled system back
    /// element on iOS 27.2's folded iPhone Duo action rail, #385), previous/next
    /// chevrons in the navigation bar, and one bottom bar with Archive, Delete,
    /// Move and Reply. The one ••• menu is mounted by the reader
    /// itself (`MessageDetailView`, `ThreadConversationView`) because its
    /// inventory depends on that view.
    @ToolbarContentBuilder
    private var compactReaderToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                closeCompactReader()
            } label: {
                Label(
                    CompactReaderChromePolicy.backButtonAccessibilityLabel,
                    systemImage: "chevron.backward"
                )
                .labelStyle(.iconOnly)
            }
            .brevBarButton()
            .accessibilityLabel(CompactReaderChromePolicy.backButtonAccessibilityLabel)
        }

        if let header = navigation.selectedHeader ?? compactReaderHeader {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showCompactReaderMessage(navigation.previousHeaderID)
                } label: {
                    Label(String(localized: "Previous Message", bundle: .module), systemImage: "chevron.up")
                        .labelStyle(.iconOnly)
                }
                .disabled(navigation.previousHeaderID == nil)
                .brevBarButton()
                .accessibilityLabel(String(localized: "Previous Message", bundle: .module))

                Button {
                    showCompactReaderMessage(navigation.nextHeaderID)
                } label: {
                    Label(String(localized: "Next Message", bundle: .module), systemImage: "chevron.down")
                        .labelStyle(.iconOnly)
                }
                .disabled(navigation.nextHeaderID == nil)
                .brevBarButton()
                .accessibilityLabel(String(localized: "Next Message", bundle: .module))
            }

            // Landscape: the floating `.bottomBar` capsule's hit region covers
            // the nav-leading Back button on iOS 26+; move the actions into
            // the top bar when height is compact instead.
            let placement: ToolbarItemPlacement = verticalSizeClass == .compact
                ? .topBarTrailing : .bottomBar
            ToolbarItemGroup(placement: placement) {
                ForEach(
                    CompactReaderChromePolicy.bottomBarActions(
                        hasArchiveFolder: folder(role: .archive) != nil && !header.isOnlyOnThisDevice,
                        hasMoveTargets: !header.isOnlyOnThisDevice && !MessageCommandPresentation.moveFolderCandidates(
                            from: folders,
                            currentFolderID: header.folderID
                        ).isEmpty
                    ),
                    id: \.self
                ) { action in
                    if action == .replyMenu, verticalSizeClass != .compact {
                        Spacer()
                    }
                    compactReaderBottomBarButton(action, header: header)
                        .brevBarButton()
                }
            }
        }
    }

    @ViewBuilder
    private func compactReaderBottomBarButton(
        _ action: CompactReaderBottomBarAction,
        header: MessageHeader
    ) -> some View {
        switch action {
        case .archive:
            Button {
                Task { await archive(header: header) }
            } label: {
                Label(String(localized: "Archive", bundle: .module), systemImage: "archivebox")
                    .labelStyle(.iconOnly)
            }
            .disabled(folder(role: .archive) == nil || !canStartCommandMutation())
            .accessibilityLabel(String(localized: "Archive", bundle: .module))
        case .trash:
            Button {
                Task { await trash(header: header) }
            } label: {
                Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
            .disabled(!canStartCommandMutation())
            .accessibilityLabel(String(localized: "Delete", bundle: .module))
        case .move:
            Button {
                presentMoveToFolder(for: header)
            } label: {
                Label(String(localized: "Move", bundle: .module), systemImage: "folder")
                    .labelStyle(.iconOnly)
            }
            .disabled(isMessageWorkBlocked)
            .accessibilityLabel(String(localized: "Move", bundle: .module))
        case .replyMenu:
            Menu {
                ForEach(CompactReaderChromePolicy.replyMenuActions, id: \.self) { replyAction in
                    switch replyAction {
                    case .reply:
                        Button {
                            presentReaderReply(to: header)
                        } label: {
                            Label(String(localized: "Reply", bundle: .module), systemImage: "arrowshape.turn.up.left")
                        }
                    case .replyAll:
                        Button {
                            presentReaderReply(to: header, mode: .all)
                        } label: {
                            Label(String(localized: "Reply All", bundle: .module), systemImage: "arrowshape.turn.up.left.2")
                        }
                    case .forward:
                        Button {
                            presentForward(of: header)
                        } label: {
                            Label(String(localized: "Forward", bundle: .module), systemImage: "arrowshape.turn.up.right")
                        }
                    }
                }
            } label: {
                Label(String(localized: "Reply", bundle: .module), systemImage: "arrowshape.turn.up.left")
                    .labelStyle(.iconOnly)
            } primaryAction: {
                openCompactQuickReply(to: header)
            }
            .disabled(!canPresentCompose())
            .accessibilityLabel(String(localized: "Reply", bundle: .module))
        case .overflow:
            EmptyView()
        }
    }

    /// Opens the reply field above the bottom bar, or the composer when the
    /// account rules out a quick reply.
    private func openCompactQuickReply(to fallback: MessageHeader) {
        guard canPresentCompose() else { return }
        let anchor = navigation.selectedHeader ?? fallback
        let thread = relatedConversation.mergedThreadHeaders(loaded: threadHeadersForSelection(fallbackHeader: anchor))
        if navigation.inlineReply == nil,
           let target = readerReplyTarget(for: anchor, thread: thread),
           backendForQuickReply(to: target) != nil {
            compactQuickReply.open()
        } else {
            presentReaderReply(to: fallback)
        }
    }

    /// Fetches the message that the reader's down chevron opens, for people who made recent mail searchable.
    private func prepareNextMessage() {
        guard let backgroundIndexing, backgroundIndexing.mayPrepareNext else { return }
        backgroundIndexing.prepareNext(
            navigation.loadedHeader(navigation.nextHeaderID), sourceID: navigation.selectedSourceID,
            folders: sourceSections.first { $0.id == navigation.selectedSourceID }?.folders ?? []
        )
    }

    /// Moves the pushed reader to a neighbouring loaded message (the chevrons).
    private func showCompactReaderMessage(_ id: MessageHeader.ID?) {
        guard let id else { return }
        compactQuickReply.close()
        withAnimation(reduceMotion ? nil : .default) {
            navigation.readerExpansionSelectionID = id
            navigation.selectedMessageID = id
            compactReaderHeader = navigation.selectedHeader
            isCompactReaderDestinationPresented = compactReaderHeader != nil
        }
    }

    #endif

    /// Applies the after-archive policy once a message left the open folder.
    /// - Parameters:
    ///   - removed: Messages that just left the folder.
    ///   - selection: The selection `MailNavigationState` settled on after the removal.
    private func settleCompactReaderAfterRemoval(of removed: Set<MessageHeader.ID>, selection: MessageHeader.ID?) {
        guard let shown = compactReaderHeader else { return }
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: shown.id,
            removedMessageIDs: removed,
            selectionAfterRemoval: selection
        )
        withAnimation(reduceMotion ? nil : .default) {
            switch outcome {
            case .stay:
                break
            case .show(let id):
                #if os(iOS)
                compactQuickReply.close()
                #endif
                compactReaderHeader = navigation.currentFolderHeaders.first { $0.id == id }
                #if os(iOS)
                isCompactReaderDestinationPresented = compactReaderHeader != nil
                #endif
            case .returnToList:
                #if os(iOS)
                closeCompactReader()
                #else
                compactReaderHeader = nil
                #endif
            }
        }
    }

    private var settingsToolbarButton: some View {
        Button {
            presentSettings()
        } label: {
            Label(String(localized: "Settings", bundle: .module), systemImage: "gearshape")
                .labelStyle(.iconOnly)
        }
        .disabled(!canPresentSettings())
        .brevBarButton()
        .accessibilityLabel(String(localized: "Settings", bundle: .module))
    }

    private var toolbarPlatform: MailRootToolbarPlatform {
        #if os(iOS)
        .iOS
        #else
        .macOS
        #endif
    }

    private var externalInputConsumer: MailExternalInputConsumerModifier {
        MailExternalInputConsumerModifier(
            pendingComposePrefill: pendingComposePrefill,
            pendingNotificationRoute: pendingNotificationRoute,
            canPresentCompose: canPresentCompose(),
            onComposePrefill: consumePendingComposePrefill,
            onNotificationRoute: consumePendingNotificationRoute
        )
    }

    private var systemIntegrationModifier: MailRootSystemIntegrationModifier {
        MailRootSystemIntegrationModifier(
            navigation: navigation,
            onIndexHeaders: { headers in indexVisibleCachedHeaders(headers) },
            onSpotlightSettingsChanged: { handleSpotlightSettingsChanged() },
            onSpotlightActivity: { itemID in
                openActivityMessage(
                    accountID: itemID.accountID,
                    folderID: itemID.folderID,
                    messageID: itemID.messageID
                )
            },
            onViewMessageHandoff: { payload in
                openActivityMessage(
                    accountID: payload.accountID,
                    folderID: payload.folderID,
                    messageID: payload.messageID
                )
            },
            onComposeHandoff: { payload in openHandoffCompose(payload) }
        )
    }

    private func indexVisibleCachedHeaders(_ headers: [MessageHeader]) {
        guard let spotlightIndexer, !headers.isEmpty else { return }
        let activeAccountID = selectedSourceSection?.account.id ?? selectedBackend.account.id
        let activeFolders = selectedSourceSection?.folders ?? folders
        Task(priority: .background) {
            await spotlightIndexer.scheduleIndexCachedHeaders(
                headers,
                accountID: activeAccountID,
                folders: activeFolders
            )
        }
    }

    private func handleSpotlightSettingsChanged() {
        guard let spotlightIndexer else { return }
        if SpotlightIndexingSettings.load().isEnabled {
            indexVisibleCachedHeaders(navigation.currentFolderHeaders)
        } else {
            Task { await spotlightIndexer.purgeAll() }
        }
    }

    private func removeFromSpotlight(
        accountID: BrevAccount.ID,
        folderID: Folder.ID,
        messageIDs: [MessageHeader.ID]
    ) {
        guard let spotlightIndexer, !messageIDs.isEmpty else { return }
        Task {
            await spotlightIndexer.removeMessages(
                accountID: accountID,
                folderID: folderID,
                messageIDs: messageIDs
            )
        }
    }

    private func openActivityMessage(
        accountID: BrevAccount.ID,
        folderID: Folder.ID,
        messageID: MessageHeader.ID,
        sourceID: MailSourceID? = nil
    ) {
        guard let route = MailActivityRoutingPolicy.resolveMessageRoute(
            accountID: accountID,
            folderID: folderID,
            messageID: messageID,
            availableAccountIDs: Set(backends.map(\.account.id)),
            visibleSections: visibleSourceSections,
            sourceID: sourceID
        ) else {
            return
        }

        workspace?.open(.mail)
        #if os(iOS)
        pendingCompactActivity = nil
        #endif
        let isSameUnfilteredFolder = navigation.selectedSourceID == route.sourceID
            && navigation.selectedFolderID == route.folderID
            && navigation.selectedCollectionFolderID == nil
            && navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && navigation.mailboxFilter == .none

        if isSameUnfilteredFolder,
           let existingHeader = navigation.currentFolderHeaders.first(where: { $0.id == route.messageID }) {
            navigation.openActivityMessage(
                folderID: route.folderID,
                in: route.sourceID,
                messageID: route.messageID,
                resolvedHeader: existingHeader
            )
            #if os(iOS)
            if horizontalSizeClass == .compact {
                openCompactReader(existingHeader)
            }
            #endif
            return
        }

        let targetBackend = backend(for: route.sourceID)
        guard targetBackend.account.id == route.sourceID.accountID else { return }
        let folder = visibleSourceSections.first { $0.id == route.sourceID }?.folders.first { $0.id == route.folderID }
        let initialSourceID = navigation.selectedSourceID
        let initialFolderID = navigation.selectedFolderID
        let initialMessageID = navigation.selectedMessageID
        let initialSelectionRevision = navigation.readerSelectionRevision

        Task { @MainActor in
            let cachedHeader: MessageHeader?
            if targetBackend.capabilities.contains(.multipleMailboxes) {
                guard let folder else { return }
                let headers = try? await targetBackend.cachedMessageHeaders(in: folder, sourceID: route.sourceID)
                cachedHeader = headers?.first { $0.id == route.messageID }
            } else {
                cachedHeader = await targetBackend
                    .extensionService(CachedMessageHeaderProviding.self)?
                    .cachedMessageHeader(messageID: route.messageID, folderID: route.folderID)
            }
            guard navigation.selectedSourceID == initialSourceID,
                  navigation.selectedFolderID == initialFolderID,
                  navigation.selectedMessageID == initialMessageID,
                  navigation.readerSelectionRevision == initialSelectionRevision
            else {
                return
            }
            navigation.openActivityMessage(
                folderID: route.folderID,
                in: route.sourceID,
                messageID: route.messageID,
                resolvedHeader: cachedHeader
            )
            #if os(iOS)
            if horizontalSizeClass == .compact {
                if let cachedHeader {
                    openCompactReader(cachedHeader)
                } else {
                    closeCompactReader()
                    pendingCompactActivity = route
                }
            }
            #endif
        }
    }

    private func openHandoffCompose(_ payload: HandoffComposePayload) {
        guard canPresentCompose(),
              let route = MailActivityRoutingPolicy.resolveComposeRoute(
                  payload: payload,
                  availableAccountIDs: Set(backends.map(\.account.id)),
                  visibleSections: visibleSourceSections
              )
        else {
            return
        }
        workspace?.open(.mail)
        switch route.target {
        case .prefill(let prefill):
            navigation.presentNewMessage(prefill: prefill, sourceID: route.sourceID)
        case .replyDraft(let draft):
            navigation.presentDraft(draft, sourceID: route.sourceID)
        }
    }

    private var sheetBinding: Binding<MailNavigationState.Sheet?> {
        Binding(
            get: { navigation.presentedSheet },
            set: { newValue in
                if newValue == nil {
                    navigation.composeReplyTo = nil
                    navigation.composeReplyMode = .sender
                    navigation.composeForwardOf = nil
                    navigation.composePrefill = nil
                    navigation.composeDraft = nil
                }
                navigation.presentedSheet = newValue
            }
        )
    }

    private var selectedBackend: any MailBackend {
        let sourceID = navigation.selectedSourceID ?? preferredDefaultSection(in: visibleSourceSections)?.id
        return backends.first { $0.account.id == sourceID?.accountID } ?? backend
    }

    /// A restricted profile has no broker for global tools or cross-profile memory.
    private var chatAIBackend: (any AIBackend)? {
        guard let provider = selectedAIBackend,
              !(briefingScope.restricted && provider.capabilities.contains(.externalAgentSession))
        else { return nil }
        return provider
    }

    private var selectedAIBackend: (any AIBackend)? {
        aiBackend(for: selectedBackend.account)
    }

    private func aiBackend(for account: BrevAccount) -> (any AIBackend)? {
        AIBackendAccountRouter(
            backendsByAccountID: aiBackends,
            fallback: backends.count == 1 ? aiBackend : nil
        )
        .backend(for: account)
    }

    private func backend(for sourceID: MailSourceID?) -> any MailBackend {
        guard let sourceID,
              let match = currentBackendsProvider().first(where: { $0.account.id == sourceID.accountID })
        else { return selectedBackend }
        return match
    }

    private var selectedSourceSection: MailSourceSection? {
        guard let sourceID = navigation.selectedSourceID else { return nil }
        return visibleSourceSections.first { $0.id == sourceID }
    }

    private var visibleSelectedSourceID: MailSourceID? {
        selectedSourceSection?.id
    }

    private var selectedSmartView: MailboxSmartView? {
        guard let view = MailboxSmartView.selected(for: navigation) else { return nil }
        return view.resolvingVIPEmails(cachedVIPSenderEmails)
    }

    private var localMessageWorkflowStateBinding: Binding<LocalMessageWorkflowState> {
        Binding(
            get: { cachedLocalMessageWorkflowState },
            set: { state in
                cachedLocalMessageWorkflowState = state
                let data = LocalMessageWorkflowStateStorage.encode(state) ?? Data()
                settingsStore.saveData(data, forKey: LocalMessageWorkflowStateStorage.storageKey)
                localMessageWorkflowStateData = data
            }
        )
    }

    private func currentLocalMessageWorkflowState() -> LocalMessageWorkflowState {
        LocalMessageWorkflowStateStorage.decode(
            settingsStore.data(forKey: LocalMessageWorkflowStateStorage.storageKey) ?? Data()
        ) ?? .defaults
    }

    private var customProfiles: [MailProfile] {
        cachedCustomProfiles
    }

    private var profiles: [MailProfile] {
        MailProfileSelectionPolicy.resolvedProfiles(
            customProfiles: customProfiles,
            availableSourceIDs: enabledSourceSections.map(\.id)
        )
    }

    /// Leaves a stored profile that no longer exists. Every stored setting updates the
    /// whole window, so this stores nothing while the profile stays the same.
    private func normalizeActiveProfileID() {
        let profileID = normalizedActiveProfileID
        if activeProfileID != profileID { activeProfileID = profileID }
    }

    private var normalizedActiveProfileID: MailProfile.ID {
        MailProfileSelectionPolicy.selectedProfileID(activeProfileID, profiles: profiles)
    }

    private var visibleSourceSections: [MailSourceSection] {
        MailProfileSelectionPolicy.visibleSections(
            from: enabledSourceSections,
            activeProfileID: activeProfileID,
            profiles: profiles
        )
    }

    private var accountOwnedMailboxEmailsByAccountID: [BrevAccount.ID: Set<String>] {
        Dictionary(grouping: sourceSections, by: { $0.account.id })
            .mapValues { sections in Set(sections.map(\.mailbox.email)) }
    }

    private var sidebarSourceSections: [MailSourceSection] {
        visibleSourceSections.map { section in
            MailSourceSection(
                id: section.id,
                account: section.account,
                mailbox: section.mailbox,
                folders: visibleFolders(section.folders, sourceID: section.id),
                loadError: section.loadError
            )
        }
    }

    private var sidebarFolders: [Folder] {
        visibleFolders(folders, sourceID: navigation.selectedSourceID)
    }

    private var mailContextFolderNameByID: [String: String] {
        let sourceID = navigation.selectedSourceID
        let aliasPreferences = folderAliasPreferences
        let capabilities = selectedBackend.capabilities
        return Dictionary(
            moveFolders(for: sourceID).map { folder in
                (
                    folder.id,
                    FolderSidebarPresentation.displayName(
                        for: folder,
                        sourceID: sourceID,
                        aliasPreferences: aliasPreferences,
                        capabilities: capabilities
                    )
                )
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    private func mailboxActionFolders(for sourceID: MailSourceID?) -> [Folder] {
        moveFolders(for: sourceID)
    }

    private func mailboxActionSourceScope(for sourceID: MailSourceID?) -> MailboxActionAgentSourceScope {
        MailboxMailContextScopeWiring.actionSourceScope(
            sourceID: sourceID,
            sourceSections: sourceSections
        )
    }

    private func moveFolders(for sourceID: MailSourceID?) -> [Folder] {
        guard let sourceID,
              let sourceSection = sourceSections.first(where: { $0.id == sourceID })
        else { return folders }
        return sourceSection.folders
    }

    private var enabledSourceSections: [MailSourceSection] {
        let enabledSourceIDs = Set(MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: sourceSections.map(\.id),
            preferences: mailboxSourcePreferences
        ))
        return sourceSections.filter { enabledSourceIDs.contains($0.id) }
    }

    private var initialMailboxSelectionSourceSections: [MailSourceSection] {
        guard let initialMailboxSelectionAccountID else { return [] }
        return sourceSections.filter { $0.account.id == initialMailboxSelectionAccountID }
    }

    private var mailboxSourcePreferences: MailboxSourcePreferences {
        cachedMailboxSourcePreferences
    }

    private var folderVisibilityPreferences: FolderVisibilityPreferences {
        cachedFolderVisibilityPreferences
    }

    private var folderAliasPreferences: FolderAliasPreferences {
        cachedFolderAliasPreferences
    }

    private var selectedFolder: Folder? {
        guard let id = navigation.selectedFolderID else { return nil }
        if let selectedSourceSection {
            return selectedSourceSection.folders.first { $0.id == id }
        }
        return folders.first { $0.id == id }
    }

    private var visibleRefreshTarget: MailRootVisibleRefreshTarget? {
        MailRootVisibleRefreshPolicy.target(
            selectedFolderID: selectedFolder?.id,
            isUnifiedInbox: navigation.isUnifiedInboxSelected
        )
    }

    private var folderVisibility: FolderSidebarVisibilityPreferences {
        FolderSidebarVisibilityPreferences(
            showStarred: showStarredFolders,
            showSnoozed: showSnoozedFolders,
            showScheduled: showScheduledFolders,
            showAllMail: showAllMailFolders,
            showSpam: showSpamFolders,
            showTrash: showTrashFolders,
            showArchive: showArchiveFolders,
            showIcons: showSidebarIcons
        )
    }

    private var folderNamePromptTitle: String {
        folderNamePrompt?.title ?? ""
    }

    private var folderNamePromptActionTitle: String {
        folderNamePrompt?.actionTitle ?? ""
    }

    private var folderNameTextFieldTitle: String {
        folderNamePrompt?.textFieldTitle ?? ""
    }

    private var folderNamePromptMessage: String {
        folderNamePrompt?.message ?? ""
    }

    private var isFolderNamePromptPresented: Binding<Bool> {
        Binding(
            get: { folderNamePrompt != nil },
            set: { isPresented in
                if !isPresented {
                    folderNamePrompt = nil
                    folderNameDraft = ""
                }
            }
        )
    }

    private var isImportDestinationPromptPresented: Binding<Bool> {
        Binding(
            get: { pendingImportRequest != nil },
            set: { if !$0 { pendingImportRequest = nil } }
        )
    }

    private var folderConfirmationTitle: String {
        folderConfirmation?.title ?? ""
    }

    private var folderConfirmationActionTitle: String {
        folderConfirmation?.actionTitle ?? ""
    }

    private var folderConfirmationMessage: String {
        folderConfirmation?.message ?? ""
    }

    private var isFolderConfirmationPresented: Binding<Bool> {
        Binding(
            get: { folderConfirmation != nil },
            set: { isPresented in
                if !isPresented {
                    folderConfirmation = nil
                }
            }
        )
    }

    private var isRefreshBlocked: Bool {
        activeFolderLoadRequest != nil
            || activeMailboxLoadRequest != nil
            || activeCommandMutationRequest != nil
            || activeMailboxSwitchRequest != nil
            || activeComposeCompletionRequest != nil
            || navigation.presentedSheet != nil
    }

    private var hasMailContext: Bool {
        MailRootWorkBlockPolicy.hasMailContext(
            visibleSourceCount: visibleSourceSections.count,
            hasAnySources: !sourceSections.isEmpty,
            hasFallbackFolders: !folders.isEmpty,
            isAllMailboxesProfile: normalizedActiveProfileID == MailProfile.allMailboxesID
        )
    }

    private var isCommandMutationBlocked: Bool {
        if !hasMailContext { return true }
        return undoQueue.isUndoing
            || activeFolderLoadRequest != nil
            || activeMailboxLoadRequest != nil
            || activeRefreshRequest != nil
            || activeMailboxSwitchRequest != nil
            || activeComposeCompletionRequest != nil
            || navigation.presentedSheet != nil
    }

    private var isMailboxSwitchBlocked: Bool {
        activeFolderLoadRequest != nil
            || activeMailboxLoadRequest != nil
            || activeRefreshRequest != nil
            || activeCommandMutationRequest != nil
            || activeComposeCompletionRequest != nil
    }

    private var rootWorkBlockSnapshot: MailRootWorkBlockSnapshot {
        MailRootWorkBlockSnapshot(
            folderLoadID: activeFolderLoadRequest?.id,
            mailboxLoadID: activeMailboxLoadRequest?.id,
            refreshID: activeRefreshRequest?.id,
            mailboxSwitchID: activeMailboxSwitchRequest?.id,
            commandMutationID: activeCommandMutationRequest?.id,
            composeCompletionID: activeComposeCompletionRequest?.id
        )
    }

    /// Toolbar tooltips name the Mac single-key shortcut while the setting is on (#300).
    private var showsSingleKeyHints: Bool {
        #if os(macOS)
        singleKeyShortcutsEnabled
        #else
        false
        #endif
    }

    private var isMessageWorkBlocked: Bool {
        if !hasMailContext { return true }
        return MailRootWorkBlockPolicy.isMessageWorkBlocked(
            hasPresentedSheet: navigation.presentedSheet != nil,
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeRefreshRequest: activeRefreshRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest,
            activeCommandMutationRequest: activeCommandMutationRequest,
            hasUsableContent: navigation.hasCurrentFolderHeaders || !visibleSourceSections.isEmpty
        )
    }

    private var isComposePresentationBlocked: Bool {
        !canPresentCompose()
    }

    /// The reader's share of the compose block: a docked reply does not stop
    /// other messages from loading (#302).
    private var isReaderComposeBlocked: Bool {
        !canPresentCompose(ignoringDockedReply: true)
    }

    private var isMailBackgroundAccessibilityHidden: Bool {
        return MailRootSheetPresentationPolicy.hidesBackgroundAccessibility(
            hasPresentedSheet: navigation.presentedSheet != nil,
            hasInitialMailboxSelection: isInitialMailboxSelectionPresented,
            hasFolderPrompt: folderNamePrompt != nil,
            hasFolderConfirmation: folderConfirmation != nil,
            hasExternalModal: isExternalModalPresented
        )
    }

    private var messageListColumnWidth: MailPaneColumnWidth? {
        #if os(iOS)
        MailPaneHingeLayoutPolicy.messageListColumnWidth(
            platform: mailPanePlatform,
            containerSize: rootHingeObservation.containerSize,
            divisionRect: rootHingeObservation.divisionRect,
            splitViewVisibility: splitViewVisibility
        )
        #else
        // Only the side-by-side list owns a horizontal split item.
        mailSplitColumnCount == 3 ? MailPaneColumnWidthPolicy.messageList(platform: mailPanePlatform) : nil
        #endif
    }

    #if os(iOS)
    // Observe the outgoing layout. By the time the size class becomes compact,
    // unfoldedDivision already returns nil, even on a folding Duo.
    private struct WorkspaceLayout: Equatable {
        let sizeClass: UserInterfaceSizeClass?
        let usesHingePanes: Bool
        let usesDrawer: Bool
    }

    private var workspaceLayout: WorkspaceLayout {
        WorkspaceLayout(
            sizeClass: horizontalSizeClass,
            usesHingePanes: triageSession == nil && unfoldedDivision != nil,
            usesDrawer: triageSession == nil && unfoldedDivision?.drawerWidth != nil
        )
    }

    private var unfoldedDivision: MailPaneDivisionGeometry? {
        guard horizontalSizeClass == .regular, !navigation.isAssistantSelected,
              readingPanePresentation == .splitDetailColumn else { return nil }
        return rootHingeObservation.organizerDivision
    }

    private var unfoldedMailboxPane: some View {
        NavigationStack {
            sidebarPane
                .navigationDestination(isPresented: $showsUnfoldedList) {
                    messageListPane
                        .environment(\.mailListHasUnfoldedReader, true)
                }
        }
    }

    private var messageListHingeTrailingClearance: CGFloat {
        MailPaneHingeLayoutPolicy.messageListTrailingClearance(
            containerSize: rootHingeObservation.containerSize,
            divisionRect: rootHingeObservation.divisionRect,
            splitViewVisibility: splitViewVisibility
        )
    }

    private var readerHingeInsets: MailPaneReaderHingeInsets {
        MailPaneHingeLayoutPolicy.readerInsets(
            readerSize: readerHingeObservation.containerSize,
            localDivisionRect: readerHingeObservation.divisionRect
        )
    }

    private var bottomStackHingeSplit: MailPaneHorizontalHingeSplit? {
        MailPaneHingeLayoutPolicy.bottomStackSplit(
            containerSize: rootHingeObservation.containerSize,
            divisionRect: rootHingeObservation.divisionRect
        )
    }
    #endif

    private var folderSidebarColumnWidth: MailPaneColumnWidth? {
        MailPaneColumnWidthPolicy.folderSidebar(platform: mailPanePlatform)
    }

    private var readerMinimumWidth: CGFloat? {
        MailPaneColumnWidthPolicy.readerMinimumWidth(platform: mailPanePlatform)
    }

    private var mailPanePlatform: MailPanePlatform {
        #if os(iOS)
        // The width modifier wraps the list in a different view for compact
        // columns. Keep it stable while the folded editor still owns the stack.
        unfoldedEditor != nil ? .iPad : MailPanePlatformPolicy.iOSPlatform(horizontalSizeClass: horizontalSizeClass)
        #else
        .macOS
        #endif
    }

    private var composePresentationActions: MailComposePresentationActions {
        composeActions(forReader: false)
    }

    /// The window as it is now. A message list that shows nothing new keeps the closures it got earlier, and they
    /// must not act on an account or a setting from back then.
    private var current: BrevMailRootView { newestWindow.list ?? self }

    private var listComposeActions: MailComposePresentationActions {
        MailComposePresentationActions(
            isBlocked: isComposePresentationBlocked,
            newMessage: { current.presentNewMessage() },
            reply: { current.presentReply(to: $0, sourceID: $1) },
            replyAll: { current.presentReplyAll(to: $0, sourceID: $1) },
            forward: { current.presentForward(of: $0, sourceID: $1) },
            openDraft: { current.openDraft($0, sourceID: $1) }
        )
    }

    private var listWorkflowStateBinding: Binding<LocalMessageWorkflowState> {
        Binding(
            get: { current.localMessageWorkflowStateBinding.wrappedValue },
            set: { current.localMessageWorkflowStateBinding.wrappedValue = $0 }
        )
    }

    private func composeActions(forReader: Bool) -> MailComposePresentationActions {
        MailComposePresentationActions(
            isBlocked: isComposePresentationBlocked,
            newMessage: {
                presentNewMessage()
            },
            reply: { header, sourceID in
                if forReader {
                    presentReaderReply(to: header)
                } else {
                    presentReply(to: header, sourceID: sourceID)
                }
            },
            replyAll: { header, sourceID in
                if forReader {
                    presentReaderReply(to: header, mode: .all)
                } else {
                    presentReplyAll(to: header, sourceID: sourceID)
                }
            },
            forward: { header, sourceID in
                presentForward(of: header, sourceID: sourceID)
            },
            openDraft: { header, sourceID in
                openDraft(header, sourceID: sourceID)
            }
        )
    }

    private var isComposeWorkBlocked: Bool {
        if !hasMailContext { return true }
        return MailRootWorkBlockPolicy.isComposeWorkBlocked(
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeRefreshRequest: activeRefreshRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest,
            activeCommandMutationRequest: activeCommandMutationRequest
        )
    }

    /// - Parameter ignoringDockedReply: true for the reader, which keeps
    ///   loading other mail while a reply is docked (#302).
    private func canPresentCompose(ignoringDockedReply: Bool = false) -> Bool {
        guard hasMailContext else { return false }
        let hasDockedReply = !ignoringDockedReply && navigation.inlineReply != nil
        return MailRootComposePresentationPolicy.canPresentCompose(
            // A docked reply holds the composer like a sheet does (#302).
            hasPresentedSheet: navigation.presentedSheet != nil || hasDockedReply,
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeRefreshRequest: activeRefreshRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest,
            activeCommandMutationRequest: activeCommandMutationRequest,
            activeComposeCompletionRequest: activeComposeCompletionRequest
        )
    }

    private func canPresentSettings() -> Bool {
        MailRootSheetPresentationPolicy.canOpenSettings(
            hasPresentedSheet: navigation.presentedSheet != nil,
            usesExternalSettingsWindow: onOpenSettings != nil
        )
    }

    private func presentNewMessage() {
        guard canPresentCompose() else { return }
        #if os(iOS)
        if shouldDetachCompose {
            // Compose from the selected account/mailbox, not just backends.first.
            openWindow(value: ComposeWindowPayload(kind: .new(sourceID: navigation.selectedSourceID)))
            return
        }
        #endif
        navigation.presentNewMessage()
    }

    private var settingsMailboxContext: SettingsMailboxContext {
        SettingsMailboxContext(
            selectedSourceID: MailRootSettingsScopePolicy.effectiveSourceID(
                selectedSourceID: navigation.selectedSourceID,
                defaultSectionID: preferredDefaultSection(in: visibleSourceSections)?.id
            ),
            mailboxes: sourceSections.map {
                SettingsMailbox(account: $0.account, mailbox: $0.mailbox, folders: $0.folders)
            },
            sidebarSourceIDs: visibleSourceSections.map(\.id)
        )
    }

    private func presentSettings() {
        guard canPresentSettings() else { return }
        onOpenSettings?()
    }

    private func presentCreateTask(for header: MessageHeader) {
        guard !isMessageWorkBlocked, navigation.presentedSheet == nil else { return }
        navigation.presentedSheet = .createTask(
            header: header,
            sourceID: navigation.selectedSourceID
        )
    }

    private func presentFollowUp(for header: MessageHeader) {
        guard navigation.presentedSheet == nil else { return }
        navigation.presentedSheet = .followUp(
            header: header,
            sourceID: navigation.selectedSourceID
        )
    }

    private func presentMoveToFolder(for header: MessageHeader) {
        guard !isMessageWorkBlocked, navigation.presentedSheet == nil, !blocksFiling(header) else { return }
        navigation.presentedSheet = .moveTo(
            messageIDs: [header.id],
            sourceID: navigation.selectedSourceID,
            currentFolderID: header.folderID,
            sender: header.from.email
        )
    }

    /// Toolbar and keyboard actions share the footer's target. A row or card menu
    /// already supplies a specific message and must never be redirected here.
    private func presentReaderReply(to fallback: MessageHeader, mode: ComposeReplyMode = .sender) {
        guard canPresentCompose(), !quickReplyDraft.isDelivering else { return }
        let anchor = navigation.selectedHeader ?? fallback
        let thread = relatedConversation.mergedThreadHeaders(loaded: threadHeadersForSelection(fallbackHeader: anchor))
        let reply = readerReplyTarget(for: anchor, thread: thread, mode: mode).map { target in
            guard mode == .sender,
                  let senders = backend(for: target.routing.sendingSourceID).quickReplySenders else { return target }
            return quickReplyDraft.resolvingSender(for: target, with: senders)
        }
        // Carry text into Reply only when the full recipient identity matches.
        // Reply All must never inherit a private note intended for one person.
        let draft = mode == .sender ? reply.map { quickReplyDraft.binding(to: $0, isConversation: false) } : nil
        let text = draft?.wrappedValue
        presentResolvedReply(reply, mode: mode, prefillBodyText: text)
        guard let reply, let draft, let text else { return }
        quickReplyDraft.moveSavedDraft(for: reply.draftID, text: text, toComposer: navigation.composePresentationID)
        draft.wrappedValue = ""
    }

    private func presentReply(to header: MessageHeader, sourceID: MailSourceID? = nil) {
        let policy = replyPolicy(owner: sourceID ?? navigation.selectedSourceID)
        presentResolvedReply(policy.reply(to: header), mode: .sender)
    }

    private func presentReplyAll(to header: MessageHeader, sourceID: MailSourceID? = nil) {
        let policy = replyPolicy(owner: sourceID ?? navigation.selectedSourceID)
        presentResolvedReply(policy.reply(to: header, mode: .all), mode: .all)
    }

    private func presentResolvedReply(
        _ reply: MailRootReplyTarget?,
        mode: ComposeReplyMode,
        prefillBodyText: String? = nil
    ) {
        guard canPresentCompose() else { return }
        guard let reply else {
            presentEphemeralToast(MailRootEphemeralToast(
                message: MailRootQuickReplyPolicy.invalidRecipientMessage, tone: .warning
            ))
            return
        }
        let sourceID = reply.routing.quotedMessageSourceID
        #if os(iOS)
        if shouldDetachCompose {
            openWindow(value: ComposeWindowPayload(
                kind: mode == .all
                    ? .replyAll(messageID: reply.header.id, sourceID: sourceID)
                    : .reply(messageID: reply.header.id, sourceID: sourceID),
                prefillBodyText: prefillBodyText
            ))
            return
        }
        #endif
        if mode == .all {
            navigation.presentReplyAll(to: reply.header, sourceID: sourceID)
        } else {
            navigation.presentReply(
                to: reply.header, sourceID: sourceID, prefillBodyText: prefillBodyText,
                quickReplyAlias: reply.senderAlias, quickReplyRecipients: reply.recipients
            )
        }
    }

    private func presentForward(of header: MessageHeader, sourceID: MailSourceID? = nil) {
        guard canPresentCompose() else { return }
        #if os(iOS)
        if shouldDetachCompose {
            openWindow(value: ComposeWindowPayload(
                kind: .forward(messageID: header.id, sourceID: sourceID ?? navigation.selectedSourceID)
            ))
            return
        }
        #endif
        navigation.presentForward(of: header, sourceID: sourceID ?? navigation.selectedSourceID)
    }

    /// Reopens a drafts-folder message in the composer. The staged/body
    /// resolution is async, so the sheet is presented once it completes.
    private func openDraft(_ header: MessageHeader, sourceID: MailSourceID? = nil) {
        guard canPresentCompose() else { return }
        let resolvedSourceID = sourceID ?? navigation.selectedSourceID
        let draftBackend = backend(for: resolvedSourceID)
        let presentationID = navigation.composePresentationID
        let selectedSourceID = navigation.selectedSourceID
        Task {
            do {
                let restored = try await ComposeDraftRestoration.resolve(
                    header: header, backend: draftBackend, sourceID: resolvedSourceID
                )
                guard canPresentCompose(), presentationID == navigation.composePresentationID,
                      selectedSourceID == navigation.selectedSourceID else { return }
                let serverID = restored.draft.remoteID.map {
                    ComposeOpenDrafts.ServerID(
                        sourceID: resolvedSourceID
                            ?? MailSourceID(accountID: draftBackend.account.id, mailboxID: draftBackend.account.id),
                        remoteID: $0
                    )
                }
                if let inUse = ComposeOpenDrafts.shared.showHolder(of: restored.draft.id, serverID: serverID) {
                    presentEphemeralToast(MailRootEphemeralToast(message: inUse.localizedDescription, tone: .warning))
                    return
                }
                navigation.presentDraft(
                    restored.draft,
                    sourceID: resolvedSourceID,
                    attachments: restored.attachments,
                    isServerSourced: restored.isServerSourced
                )
            } catch {
                guard canPresentCompose(), presentationID == navigation.composePresentationID,
                      selectedSourceID == navigation.selectedSourceID else { return }
                rootStatus = MessageCommandPresentation.mutationErrorStatus(for: error)
            }
        }
    }

    #if os(iOS)
    /// Returns `true` only when compose should leave the current window. No
    /// call site asks for that yet, so Reply and New Message present a form
    /// sheet over the split view on iPad, as iPadOS Mail does.
    private var shouldDetachCompose: Bool {
        MailRootComposePresentationPolicy.surface(
            idiom: MailWindowIdiom(UIDevice.current.userInterfaceIdiom),
            isRegularWidth: horizontalSizeClass == .regular
        ) == .detachedWindow
    }
    #endif

    private func consumePendingComposePrefill(_ prefill: ComposePrefill?) {
        // An empty prefill is still an explicit open-composer request
        // (bare brev://compose from a Shortcut), so present it.
        guard let prefill, canPresentCompose() else { return }
        workspace?.open(.mail)
        navigation.presentNewMessage(prefill: prefill)
        pendingComposePrefill?.wrappedValue = nil
    }

    private func consumePendingNotificationRoute(_ route: NotificationMailRoute?) {
        // A URL can arrive before the first account snapshot during a cold start.
        guard let route, MailActivityRoutingPolicy.isSourceLoaded(for: route, in: sourceSections) else { return }
        pendingNotificationRoute?.wrappedValue = nil
        openActivityMessage(
            accountID: route.accountID, folderID: route.folderID,
            messageID: route.messageID, sourceID: route.sourceID
        )
    }

    private func presentCreateSubfolderPrompt(for folder: Folder, sourceID: MailSourceID?) {
        guard canStartCommandMutation() else { return }
        clearRootStatus()
        folderConfirmation = nil
        folderNamePrompt = .createSubfolder(
            MailFolderActionTarget(folder: folder, sourceID: sourceID),
            isLabel: foldersAreLabels(in: sourceID)
        )
        folderNameDraft = ""
    }

    private func presentCreateFolderPrompt(sourceID: MailSourceID?) {
        guard canStartCommandMutation() else { return }
        clearRootStatus()
        folderConfirmation = nil
        let accountName = sourceID.flatMap { id in sourceSections.first { $0.id == id }?.title }
            ?? selectedBackend.account.displayName
        folderNamePrompt = .createFolder(
            sourceID: sourceID,
            accountName: accountName,
            isLabel: foldersAreLabels(in: sourceID)
        )
        folderNameDraft = ""
    }

    private func presentRenameFolderPrompt(for folder: Folder, sourceID: MailSourceID?) {
        guard canStartCommandMutation() else { return }
        clearRootStatus()
        folderConfirmation = nil
        folderNamePrompt = .renameFolder(
            MailFolderActionTarget(folder: folder, sourceID: sourceID),
            isLabel: foldersAreLabels(in: sourceID)
        )
        folderNameDraft = folder.name
    }

    /// Presents the prompt for a Brev-local folder alias. Unlike rename, this
    /// never touches the provider, so it is not gated on command-mutation
    /// state. Prefills with the existing alias or the current display name.
    private func presentSetFolderLocalNamePrompt(for folder: Folder, sourceID: MailSourceID) {
        clearRootStatus()
        folderConfirmation = nil
        folderNamePrompt = .setLocalName(MailFolderActionTarget(folder: folder, sourceID: sourceID))
        folderNameDraft = FolderAliasPreferencesPolicy.alias(
            for: folder.id,
            sourceID: sourceID,
            preferences: folderAliasPreferences
        ) ?? FolderSidebarPresentation.displayName(
            for: folder,
            sourceID: sourceID,
            aliasPreferences: folderAliasPreferences
        )
    }

    /// Stores a Brev-local display alias for a folder.
    private func setFolderLocalName(_ target: MailFolderActionTarget, name: String) {
        guard let sourceID = target.sourceID else { return }
        persistFolderAliasPreferences(
            FolderAliasPreferencesPolicy.settingAlias(
                name,
                folderID: target.folder.id,
                sourceID: sourceID,
                in: folderAliasPreferences
            )
        )
    }

    /// Removes a folder's Brev-local display alias, reverting to the server name.
    private func clearFolderLocalName(_ folder: Folder, sourceID: MailSourceID) {
        clearRootStatus()
        persistFolderAliasPreferences(
            FolderAliasPreferencesPolicy.settingAlias(
                nil,
                folderID: folder.id,
                sourceID: sourceID,
                in: folderAliasPreferences
            )
        )
    }

    private func persistFolderAliasPreferences(_ preferences: FolderAliasPreferences) {
        cachedFolderAliasPreferences = preferences
        FolderAliasPreferencesStorage.save(preferences)
        folderAliasPreferencesData = FolderAliasPreferencesStorage.encode(preferences) ?? Data()
    }

    private func presentDeleteFolderConfirmation(for folder: Folder, sourceID: MailSourceID?) {
        guard canStartCommandMutation() else { return }
        clearRootStatus()
        folderNamePrompt = nil
        folderNameDraft = ""
        let owner = backend(for: sourceID)
        folderConfirmation = .deleteFolder(MailFolderActionTarget(
            folder: folder,
            sourceID: sourceID,
            deletion: FolderDeletion(accountID: owner.account.id, capabilities: owner.extendedCapabilities)
        ))
    }

    /// Whether the account calls its folders labels.
    private func foldersAreLabels(in sourceID: MailSourceID?) -> Bool {
        backend(for: sourceID).extendedCapabilities.contains(.foldersAreLabels)
    }

    private func presentFlushFolderConfirmation(for folder: Folder, sourceID: MailSourceID?) {
        guard canStartCommandMutation() else { return }
        clearRootStatus()
        folderNamePrompt = nil
        folderNameDraft = ""
        folderConfirmation = .flushFolder(MailFolderActionTarget(folder: folder, sourceID: sourceID))
    }

    private func runFolderNamePrompt(_ prompt: MailFolderNamePrompt, name: String) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        switch prompt {
        case .createSubfolder(let target, _):
            await performFolderMutation(sourceFolderID: target.folder.id) {
                let created = try await createFolder(
                    name: trimmedName,
                    parentID: target.folder.id,
                    sourceID: target.sourceID
                )
                selectCreatedFolder(created, sourceID: target.sourceID)
            }
        case .createFolder(let sourceID, _, _):
            await performFolderMutation(sourceFolderID: navigation.selectedFolderID ?? "") {
                let created = try await createFolder(name: trimmedName, parentID: nil, sourceID: sourceID)
                selectCreatedFolder(created, sourceID: sourceID)
            }
        case .renameFolder(let target, _):
            await performFolderMutation(sourceFolderID: target.folder.id) {
                let priorFolders = sourceSections.first { $0.id == target.sourceID }?.folders ?? []
                let renamed = try await renameFolder(
                    id: target.folder.id,
                    name: trimmedName,
                    sourceID: target.sourceID
                )
                if let source = target.sourceID, renamed.id != target.folder.id {
                    var preferences = FolderAppearancePreferences(data: folderAppearanceData)
                    preferences.move(
                        SourceFolderID(sourceID: source, folderID: target.folder.id),
                        to: renamed.id,
                        in: priorFolders
                    )
                    folderAppearanceData = preferences.data
                }
            }
        case .setLocalName(let target):
            setFolderLocalName(target, name: trimmedName)
        case .createLocalFolder:
            await performFolderMutation(sourceFolderID: navigation.selectedFolderID ?? "") {
                guard let localBackend else {
                    throw MailBackendError.notSupported([.folderCreate])
                }
                _ = try await localBackend.createFolder(name: trimmedName, parentID: nil)
                onLocalFoldersChanged?()
            }
        }
    }

    private func selectCreatedFolder(_ created: Folder, sourceID: MailSourceID?) {
        if let sourceID {
            navigation.selectFolder(created.id, in: sourceID)
        } else {
            navigation.selectFolder(created.id, in: nil)
            navigation.selectedMessageID = nil
            navigation.currentFolderHeaders = []
            navigation.endSelection()
        }
    }

    private func runFolderConfirmation(_ confirmation: MailFolderConfirmation) async {
        switch confirmation {
        case .deleteFolder(let target):
            await performFolderMutation(sourceFolderID: target.folder.id) {
                try await deleteFolder(id: target.folder.id, sourceID: target.sourceID)
                if let source = target.sourceID {
                    var preferences = FolderAppearancePreferences(data: folderAppearanceData)
                    preferences[SourceFolderID(sourceID: source, folderID: target.folder.id)] = FolderAppearance()
                    folderAppearanceData = preferences.data
                }
            }
        case .flushFolder(let target):
            await performFolderMutation(sourceFolderID: target.folder.id) {
                try await flushFolder(id: target.folder.id, sourceID: target.sourceID)
                if navigation.selectedFolderID == target.folder.id,
                   navigation.selectedSourceID == target.sourceID {
                    navigation.requestReload()
                }
            }
        }
    }

    private func refreshFolderFromSidebar(_ folder: Folder, sourceID: MailSourceID?) async {
        await performFolderMutation(sourceFolderID: folder.id) {
            try await refresh(folder: folder, sourceID: sourceID)
        }
    }

    private func markFolderAsRead(_ folder: Folder, sourceID: MailSourceID?) async {
        await performFolderMutation(sourceFolderID: folder.id) {
            let unreadMessageIDs = try await unreadMessageIDs(in: folder, sourceID: sourceID)
            guard !unreadMessageIDs.isEmpty else { return }
            navigation.updateHeaders(ids: Set(unreadMessageIDs)) { $0.isRead = true }
            do {
                try await setRead(true, for: unreadMessageIDs, sourceID: sourceID)
            } catch {
                let completed = (error as? PartialMutationError)?.completedMessageIDs ?? []
                navigation.updateHeaders(ids: Set(unreadMessageIDs).subtracting(completed)) { $0.isRead = false }
                throw error
            }
            if navigation.selectedFolderID == folder.id,
               navigation.selectedSourceID == sourceID {
                navigation.requestReload()
            }
        }
    }

    private func performFolderMutation(
        sourceFolderID: Folder.ID,
        operation: @escaping () async throws -> Void
    ) async {
        guard canStartCommandMutation() else { return }
        let request = startCommandMutationRequest(sourceFolderID: sourceFolderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        clearRootStatus()
        // The selected-folder check in `canApplyCommandMutationResponse` would skip the
        // sidebar reload after a rename or delete of another folder, or a create.
        let canApply = {
            MailRootCommandMutationResponsePolicy.canApplyFolderMutationResponse(
                request: request,
                activeRequest: activeCommandMutationRequest
            )
        }
        do {
            try await operation()
            undoQueue.discardPendingUndo(lease: undoLease)
            guard canApply() else {
                finishCommandMutation(request)
                return
            }
            await reloadFoldersAfterSidebarMutation()
            finishCommandMutation(request)
        } catch {
            guard canApply() else {
                finishCommandMutation(request)
                return
            }
            handleFolderMutationFailure(error)
            finishCommandMutation(request)
        }
    }

    private enum MailImportDestination {
        /// New folder on the synthetic local account (ADR-0077 default).
        case local
        /// New folder on the currently selected account (pre-ADR-0077 path).
        case account
    }

    @State private var pendingImportRequest: MailImportRequest?

    private func importMail(_ importRequest: MailImportRequest) async {
        // ADR-0077: mail goes to a new local folder by default. Ask only when
        // the account can take it too, which most cannot.
        guard localBackend != nil else {
            await runImport(importRequest, destination: .account)
            return
        }
        guard selectedBackend.extensionService(MailImporting.self) != nil else {
            await runImport(importRequest, destination: .local)
            return
        }
        pendingImportRequest = importRequest
    }

    private func runImport(
        _ importRequest: MailImportRequest,
        destination destinationKind: MailImportDestination
    ) async {
        guard canStartCommandMutation() else { return }
        let mutationRequest = startCommandMutationRequest(sourceFolderID: navigation.selectedFolderID)
        clearRootStatus()

        do {
            let importer: any MailImporting
            let destination: Folder
            let destinationSourceID: MailSourceID?
            switch destinationKind {
            case .local:
                guard let localBackend,
                      let localImporter = localBackend.extensionService(MailImporting.self) else {
                    throw MailRootImportError.importingUnsupported
                }
                let localFolders = await (try? localBackend.folders()) ?? []
                destination = try await localBackend.createFolder(
                    name: importRequest.folderName(avoiding: localFolders.map(\.name)),
                    parentID: nil
                )
                importer = localImporter
                destinationSourceID = await localBackend.sourceID(
                    for: (try? localBackend.currentMailbox())
                        ?? Mailbox(id: localBackend.account.id, email: "", displayName: localBackend.account.displayName)
                )
            case .account:
                let sourceID = visibleSelectedSourceID
                let targetBackend = selectedBackend
                guard let accountImporter = targetBackend.extensionService(MailImporting.self) else {
                    throw MailRootImportError.importingUnsupported
                }
                destination = try await createFolder(
                    name: importRequest.folderName(avoiding: folders.map(\.name)),
                    parentID: nil,
                    sourceID: sourceID
                )
                importer = accountImporter
                destinationSourceID = navigation.selectedSourceID
            }
            let summary = try await importRequest.importMessages(into: destination, using: importer)
            guard activeCommandMutationRequest == mutationRequest else {
                finishCommandMutation(mutationRequest)
                return
            }
            if summary.messageCount == 0 {
                throw MailRootImportError.emptySource(importRequest.url.lastPathComponent)
            }
            if destinationKind == .local {
                onLocalFoldersChanged?()
            }
            navigation.selectFolder(destination.id, in: destinationSourceID)
            navigation.requestReload()
            await reloadFoldersAfterSidebarMutation()
            rootStatus = MailRootStatus(
                message: importStatusMessage(
                    count: summary.messageCount,
                    destinationName: destination.name,
                    parseErrorCount: summary.parseErrors.count
                ),
                tone: summary.parseErrors.isEmpty ? .success : .warning
            )
            finishCommandMutation(mutationRequest)
        } catch {
            guard activeCommandMutationRequest == mutationRequest else {
                finishCommandMutation(mutationRequest)
                return
            }
            rootStatus = MailRootStatus(
                message: String(localized: "Couldn't import mail.", bundle: .module).explained(by: error),
                actionTitle: String(localized: "Refresh", bundle: .module)
            )
            shouldRetryMailboxLoad = false
            shouldRetryFolderLoad = false
            finishCommandMutation(mutationRequest)
        }
    }

    private func importStatusMessage(
        count: Int,
        destinationName: String,
        parseErrorCount: Int
    ) -> String {
        let message = String(localized: "\(count) messages are now in “\(destinationName)”.", bundle: .module)
        guard parseErrorCount > 0 else { return message }
        return message + " " + String(localized: "\(parseErrorCount) couldn't be read.", bundle: .module)
    }

    private func reloadFoldersAfterSidebarMutation() async {
        if !sourceSections.isEmpty {
            await loadSourceSections()
        } else {
            await loadFolders()
        }
    }

    private func handleFolderMutationFailure(_ error: any Error) {
        rootStatus = MailRootStatus(
            message: String(localized: "Couldn't change the folder.", bundle: .module).explained(by: error),
            actionTitle: String(localized: "Refresh", bundle: .module)
        )
        shouldRetryMailboxLoad = false
        shouldRetryFolderLoad = false
    }

    private func visibleFolders(
        _ folders: [Folder],
        sourceID: MailSourceID?
    ) -> [Folder] {
        let effectiveVisibility = FolderSidebarPresentation.effectiveVisibility(
            capabilities: backend(for: sourceID).capabilities,
            persisted: folderVisibility
        )
        let roleVisibleFolders = FolderSidebarPresentation.visibleFolders(
            folders,
            visibility: effectiveVisibility
        )
        return FolderVisibilityPreferencesPolicy.visibleFolders(
            roleVisibleFolders,
            sourceID: sourceID,
            preferences: folderVisibilityPreferences
        )
    }

    private func visibleFolderID(
        in folders: [Folder],
        sourceID: MailSourceID?,
        currentID: Folder.ID?
    ) -> Folder.ID? {
        FolderSelectionPolicy.selectedFolderID(
            afterLoading: visibleFolders(folders, sourceID: sourceID),
            currentID: currentID
        )
    }

    private func syncSelectedFolderID(
        for folders: [Folder],
        sourceID: MailSourceID?,
        currentID: Folder.ID?
    ) {
        guard navigation.browsingFolderID == nil,
              MailCrossAccountSearchPolicy.shouldSyncSelectedFolder(
                  isCrossAccountSearchActive: isCrossAccountFolderSearchActive,
                  searchOriginSourceFolderID: navigation.searchOriginSourceFolderID
              ) else { return }
        let selectedFolderID = visibleFolderID(
            in: folders,
            sourceID: sourceID,
            currentID: currentID
        )
        guard selectedFolderID != navigation.selectedFolderID else { return }
        navigation.currentFolderHeaders = []
        navigation.selectedMessageID = nil
        navigation.endSelection()
        navigation.selectedFolderID = selectedFolderID
    }

    private func syncSelectedFolderForCurrentSource() {
        guard navigation.browsingFolderID == nil,
              MailCrossAccountSearchPolicy.shouldSyncSelectedFolder(
                  isCrossAccountSearchActive: isCrossAccountFolderSearchActive,
                  searchOriginSourceFolderID: navigation.searchOriginSourceFolderID
              ) else { return }
        if let section = selectedSourceSection {
            syncSelectedFolderID(
                for: section.folders,
                sourceID: section.id,
                currentID: navigation.selectedFolderID
            )
        } else if !sourceSections.isEmpty {
            syncSelectedFolderID(
                for: folders,
                sourceID: navigation.selectedSourceID,
                currentID: navigation.selectedFolderID
            )
        }
    }

    /// The composer for the compose sheet and the reply docked under the
    /// reader (#302). Both get the same sender resolution, Draft recovery and
    /// completion handling; only the host differs.
    @ViewBuilder
    private func composeEditor(
        anchorSourceID: MailSourceID?,
        activeBackend: any MailBackend,
        quotedMessageSourceID: MailSourceID? = nil,
        quotedMessageBackend: (any MailBackend)? = nil,
        replyingTo: MessageHeader?,
        replyMode: ComposeReplyMode,
        forwardingFrom: MessageHeader?,
        prefill: ComposePrefill?,
        existingDraft: Draft?,
        existingDraftAttachments: [MIMEMessageAttachment],
        existingDraftIsServerSourced: Bool,
        hostStyle: ComposeHostStyle,
        onClose: (() -> Void)?
    ) -> some View {
        let completionRequest = activeComposeCompletionRequest
        let composePresentationID = navigation.composePresentationID
        // Like the sheet's request, a docked reply's results only apply to
        // the mailbox it was opened in.
        let dockMailboxID = activeMailboxID
        let selectedSourceID = anchorSourceID
        // A docked reply keeps its account even if a profile switch hides it.
        let candidateSections = hostStyle == .inline ? sourceSections : visibleSourceSections
        let preservesPinnedInlineSender = hostStyle == .inline && selectedSourceID != nil
        let effectiveSelectedSourceID = ComposeReplyAccountRouting.effectiveComposeSourceID(
            hostStyle: hostStyle,
            anchorSourceID: selectedSourceID,
            candidateSections: candidateSections,
            defaultSourceID: preferredDefaultSection(in: candidateSections)?.id,
            replyingTo: replyingTo
        )
        let effectiveAccountID = effectiveSelectedSourceID?.accountID ?? activeBackend.account.id
        let effectiveAccountBackend = effectiveSelectedSourceID.map { backend(for: $0) } ?? activeBackend
        let senderSections = candidateSections.filter { $0.account.id == effectiveAccountID }
        let senderResolution = ComposeSenderIdentity.resolution(
            from: senderSections,
            fallbackAccount: effectiveAccountBackend.account,
            selectedSourceID: effectiveSelectedSourceID,
            defaultSourceID: preferredDefaultSection(in: senderSections)?.id,
            replyingTo: preservesPinnedInlineSender ? nil : replyingTo
        )
        let sourceID = senderResolution.sourceID
        let composeBackend = sourceID.map { backend(for: $0) } ?? effectiveAccountBackend
        // A reopened existing draft must not also seed crash-recovery —
        // the two restore paths seed the same fields.
        let recoveredDraft = existingDraft == nil
            ? newMessageRecoverySnapshot(
                accountID: composeBackend.account.id,
                sourceID: sourceID,
                replyingTo: replyingTo,
                forwardingFrom: forwardingFrom
            )
            : nil
        let resolvedQuotedMessageSourceID = quotedMessageSourceID ?? selectedSourceID
        let resolvedQuotedMessageBackend = quotedMessageBackend ?? activeBackend
        ComposeView(
            backend: composeBackend,
            sourceID: sourceID,
            quotedMessageBackend: resolvedQuotedMessageBackend,
            quotedMessageSourceID: resolvedQuotedMessageSourceID,
            from: senderResolution.initialSender?.correspondent ?? ComposeSenderIdentity.sender(
                account: composeBackend.account,
                mailboxes: mailboxes,
                activeMailboxID: activeMailboxID
            ),
            senderOptions: senderResolution.options,
            senderSections: senderSections,
            initialSenderOption: senderResolution.initialSender,
            backendForSenderSource: { sourceID in
                backend(for: sourceID)
            },
            replyingTo: replyingTo,
            replyMode: replyMode,
            forwardingFrom: forwardingFrom,
            prefill: prefill,
            recoveredDraft: recoveredDraft,
            existingDraft: existingDraft,
            existingDraftAttachments: existingDraftAttachments,
            existingDraftIsServerSourced: existingDraftIsServerSourced,
            aiBackend: aiBackend(for: composeBackend.account),
            memoryStore: agentMemoryStore,
            signatureContext: signatureContextProvider?(composeBackend.account),
            // Pass ungated S/MIME feature settings so ComposeView can enable
            // the Security menu when the user switches From Gmail -> IMAP,
            // while gating initial toggles on the active backend's capability.
            composeSecurityDefaults: composeSecurityDefaultsProvider?(composeBackend.account) ?? .disabled,
            hasTrustedSigningIdentity: (trustedSigningIdentityCountProvider?(composeBackend.account) ?? 0) > 0,
            hasTrustedEncryptionIdentity: (trustedEncryptionIdentityCountProvider?(composeBackend.account) ?? 0) > 0,
            isWorkBlocked: isComposeWorkBlocked,
            driveFeature: driveFeature,
            hostStyle: hostStyle,
            onClose: onClose,
            onDiscard: {
                discardMovedQuickReply(ofComposer: composePresentationID)
                guard navigation.composePresentationID == composePresentationID,
                      toastState.ephemeralToast?.message == ComposeCompletionPresentation.draftSavedMessage else { return }
                clearEphemeralToast()
            },
            onAcceptedSend: { draft, result, sentSourceID, sendBackend in
                registerAcceptedNoReplyFollowUp(
                    draft: draft,
                    result: result,
                    sourceID: sentSourceID,
                    backend: sendBackend
                )
            },
            onCompletion: { completion, sourceID in
                switch completion {
                case .savedDraft, .sentMessage: discardMovedQuickReply(ofComposer: composePresentationID)
                // The server has no copy of the composer's text yet.
                case .keptDraftOnDevice: break
                }
                if hostStyle == .inline {
                    handleDockedReplyCompletion(
                        completion,
                        composePresentationID: composePresentationID,
                        mailboxID: dockMailboxID,
                        accountID: sourceID?.accountID ?? composeBackend.account.id,
                        sourceID: sourceID
                    )
                } else {
                    await handleComposeCompletion(
                        completion,
                        request: completionRequest,
                        composePresentationID: composePresentationID,
                        accountID: sourceID?.accountID ?? composeBackend.account.id,
                        sourceID: sourceID
                    )
                }
            }
        )
    }

    @ViewBuilder
    private func sheetContent(
        for sheet: MailNavigationState.Sheet,
        onClose: (() -> Void)? = nil
    ) -> some View {
        switch sheet {
        case .themePicker:
            ThemePickerView(onClose: onClose) { newTheme in
                onChangeTheme(newTheme)
            }
            .brevSheetAppearance(theme)
        case .compose:
            let composeAnchorSourceID = navigation.composeSourceID ?? navigation.selectedSourceID
            let composeActiveBackend = composeAnchorSourceID.map { backend(for: $0) } ?? selectedBackend
            composeEditor(
                anchorSourceID: composeAnchorSourceID,
                activeBackend: composeActiveBackend,
                replyingTo: navigation.composeReplyTo,
                replyMode: navigation.composeReplyMode,
                forwardingFrom: navigation.composeForwardOf,
                prefill: navigation.composePrefill,
                existingDraft: navigation.composeDraft,
                existingDraftAttachments: navigation.composeDraftAttachments,
                existingDraftIsServerSourced: navigation.composeDraftIsServerSourced,
                hostStyle: .window,
                onClose: onClose
            )
            .id(navigation.composePresentationID)
            .brevSheetAppearance(theme)
        #if os(iOS)
        case .profiles:
            // Every change is saved at once; `customProfileStorage` tells this view.
            MailProfilesSheet(
                context: settingsMailboxContext,
                settingsStore: settingsStore,
                onClose: { onClose?() }
            )
            .brevSheetAppearance(theme)
        #endif
        case .moveTo(let messageIDs, let sourceID, let currentFolderID, let sender):
            let resolvedSourceID = sourceID ?? navigation.selectedSourceID
            let currentFolderID = currentFolderID ?? (sourceID == nil ? navigation.selectedFolderID : nil)
            MoveToSheet(
                allFolders: moveFolders(for: resolvedSourceID),
                messageIDs: messageIDs,
                currentFolderID: currentFolderID,
                sourceID: resolvedSourceID,
                ruleSender: sender,
                ruleStore: settingsStore,
                onMove: { ids, folder in
                    guard let resolvedSourceID, let owner = connectedBackend(forAccountID: resolvedSourceID.accountID)
                    else { throw MailBackendError.notConnected }
                    try await owner.move(messageIDs: ids, to: folder, sourceID: resolvedSourceID)
                    navigation.presentedSheet = nil
                    finishMoveFromCompactReader(ids: ids, destination: folder)
                },
                onClose: onClose
            )
            .brevSheetAppearance(theme)
        case .copyTo(let messageIDs, let sourceID, let currentFolderID):
            let resolvedSourceID = sourceID ?? navigation.selectedSourceID
            let currentFolderID = currentFolderID ?? (sourceID == nil ? navigation.selectedFolderID : nil)
            MoveToSheet(
                allFolders: moveFolders(for: resolvedSourceID),
                messageIDs: messageIDs,
                title: String(localized: "Copy To", bundle: .module),
                currentFolderID: currentFolderID,
                sourceID: resolvedSourceID,
                onMove: { ids, folder in
                    guard let resolvedSourceID else { return }
                    try await copy(messageIDs: ids, to: folder, sourceID: resolvedSourceID)
                    navigation.presentedSheet = nil
                },
                onClose: onClose
            )
            .brevSheetAppearance(theme)
        case .copyToLocal(let messageIDs, let sourceID, let fromFolderID):
            if let localBackend {
                LocalFolderDestinationSheet(
                    localBackend: localBackend,
                    messageIDs: messageIDs,
                    title: String(localized: "Copy to Local Folder", bundle: .module),
                    onMove: { ids, folder in
                        try await performLocalTransfer(
                            messageIDs: ids, to: folder,
                            sourceID: sourceID, fromFolderID: fromFolderID, isMove: false
                        )
                    },
                    onClose: onClose
                )
                .brevSheetAppearance(theme)
            }
        case .moveToLocal(let messageIDs, let sourceID, let fromFolderID):
            if let localBackend {
                LocalFolderDestinationSheet(
                    localBackend: localBackend,
                    messageIDs: messageIDs,
                    title: String(localized: "Move to Local Folder", bundle: .module),
                    onMove: { ids, folder in
                        try await performLocalTransfer(
                            messageIDs: ids, to: folder,
                            sourceID: sourceID, fromFolderID: fromFolderID, isMove: true
                        )
                    },
                    onClose: onClose
                )
                .brevSheetAppearance(theme)
            }
        case .outbox:
            let activeBackend = selectedBackend
            let cancellationSourceID = navigation.selectedSourceID ?? activeMailboxID.map {
                MailSourceID(accountID: activeBackend.account.id, mailboxID: $0)
            }
            let cancellationBackendIdentity = ObjectIdentifier(activeBackend as AnyObject)
            OutboxView(
                backend: activeBackend,
                sourceID: cancellationSourceID,
                onClose: onClose,
                onScheduledSendCancelled: { draftID in
                    guard let cancellationSourceID,
                          let currentBackend = currentBackendsProvider().first(where: {
                              $0.account.id == cancellationSourceID.accountID
                          }),
                          NoReplyFollowUpOwnership.isCurrent(
                              sourceID: cancellationSourceID,
                              currentSourceIDs: Set(sourceSections.map(\.id)),
                              currentAccountID: currentBackend.account.id,
                              currentBackendIdentity: ObjectIdentifier(currentBackend as AnyObject),
                              expectedBackendIdentity: cancellationBackendIdentity
                          )
                    else { return }
                    var settings = settingsStore.followUpSettings()
                    let previousCount = settings.pendingNoReplyIntents.count
                    settings.removePendingNoReplyIntent(sourceID: cancellationSourceID, draftID: draftID)
                    guard settings.pendingNoReplyIntents.count != previousCount else { return }
                    settingsStore.save(settings)
                    NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
                }
            )
            .brevSheetAppearance(theme)
            .task {
                await refreshOutboxCount()
                statusBannerState.acknowledgeHeldSends()
            }
        case .keyboardShortcuts:
            // iPadOS Help menu surface (#79); the view has no dismiss
            // affordance of its own, so the sheet wraps it in a stack.
            NavigationStack {
                KeyboardShortcutsHelpView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done", bundle: .module)) {
                                onClose?()
                            }
                        }
                    }
            }
            .brevSheetAppearance(theme)
        case .createTask(let header, let sourceID):
            let accountID = sourceID?.accountID ?? selectedBackend.account.id
            if let draft = MessageTaskDraftBuilder.draft(for: header, accountID: accountID) {
                MessageTaskSheet(
                    draft: draft,
                    editing: taskEditing,
                    create: { draft in
                        switch draft.target.kind {
                        case .appleReminders:
                            return try await AppleReminderTaskCreator()
                                .createTask(from: draft)
                        case .providerTaskList:
                            guard let taskEditing else {
                                throw MessageTaskCreationError
                                    .unsupportedTarget
                            }
                            return try await PIMTaskMessageCreator(
                                editing: taskEditing
                            ).createTask(from: draft)
                        case .systemShare:
                            throw MessageTaskCreationError
                                .unsupportedTarget
                        }
                    },
                    onClose: { onClose?() }
                )
                .brevSheetAppearance(theme)
                .task { await taskEditing?.load() }
            } else {
                MessageTaskUnavailableSheet(onClose: { onClose?() })
                    .brevSheetAppearance(theme)
            }
        case .createRule(let header, let sourceID):
            // Prefilled LOCAL rule (ADR-0032); server sync stays the separate
            // opt-in in Settings → Rules.
            LocalRuleEditorSheet(
                draft: MessageRuleDraftBuilder.draft(for: header),
                loadFolders: { moveFolders(for: sourceID ?? navigation.selectedSourceID) },
                onSave: { rule in
                    // Route through the injected store (consistent with every other
                    // settings write) and notify so an open Settings → Rules window
                    // refreshes its snapshot rather than later clobbering this rule.
                    var settings = settingsStore.localRulesSettings()
                    settings.add(rule)
                    settingsStore.save(settings)
                    NotificationCenter.default.post(name: .brevLocalRulesDidChange, object: nil)
                    onClose?()
                },
                onClose: { onClose?() }
            )
            .brevSheetAppearance(theme)
        case .createMeeting(let header, let sourceID):
            // #10: prefer the shared calendar editor when the session has a
            // writable PIM calendar; the EventKit sheet stays the fallback.
            let accountID = sourceID?.accountID ?? selectedBackend.account.id
            MessageCreateEventSheet(
                editing: calendarEditing,
                header: header,
                accountID: accountID,
                onClose: { onClose?() }
            )
            .brevSheetAppearance(theme)
        case .messageNote(let header, let payloadSourceID):
            if let messageID = sourceMessageID(for: header, payloadSourceID: payloadSourceID) {
                let state = localMessageWorkflowStateBinding.wrappedValue
                MessageNoteSheet(
                    header: header,
                    note: state.note(for: messageID),
                    onSave: { body in
                        localMessageWorkflowStateBinding.wrappedValue =
                            LocalMessageWorkflowStatePolicy.savingNote(
                                for: messageID,
                                body: body,
                                in: localMessageWorkflowStateBinding.wrappedValue
                            )
                    },
                    onDelete: {
                        localMessageWorkflowStateBinding.wrappedValue =
                            LocalMessageWorkflowStatePolicy.savingNote(
                                for: messageID,
                                body: "",
                                in: localMessageWorkflowStateBinding.wrappedValue
                            )
                    },
                    onClose: { onClose?() }
                )
                .brevSheetAppearance(theme)
            } else {
                EmptyView()
            }
        case .followUp(let header, let payloadSourceID):
            let existingReminder = settingsStore.followUpSettings().reminder(
                for: header.id,
                sourceID: payloadSourceID
            )
            FollowUpDatePickerView(
                header: header,
                existingReminder: existingReminder,
                notificationsAreOff: notificationCenter.authorizationStatus == .denied,
                onConfirm: { dueAt in
                    var settings = settingsStore.followUpSettings()
                    if let existingReminder {
                        notificationCenter.cancelFollowUpReminder(existingReminder)
                    } else {
                        notificationCenter.cancelFollowUpReminder(
                            messageID: header.id,
                            sourceID: payloadSourceID
                        )
                    }
                    let reminder = FollowUpReminderPresentation.reminder(
                        for: header,
                        sourceID: payloadSourceID,
                        dueAt: dueAt
                    )
                    settings.add(reminder)
                    settingsStore.save(settings)
                    NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
                    Task {
                        await requestNotificationPermission(isWanted: true)
                        await notificationCenter.scheduleFollowUpReminder(reminder, subject: header.subject)
                    }
                    onClose?()
                },
                onRemove: {
                    var settings = settingsStore.followUpSettings()
                    settings.remove(id: existingReminder?.id ?? "")
                    settingsStore.save(settings)
                    if let existingReminder {
                        notificationCenter.cancelFollowUpReminder(existingReminder)
                    } else {
                        notificationCenter.cancelFollowUpReminder(
                            messageID: header.id,
                            sourceID: payloadSourceID
                        )
                    }
                    NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
                    onClose?()
                },
                onCancel: { onClose?() }
            )
            .brevSheetAppearance(theme)
        case .messageProperties(let header, let payloadSourceID):
            #if os(macOS)
            messageDetails(header, tab: .properties, payloadSourceID: payloadSourceID, onClose: onClose)
            #else
            MessagePropertiesSheet(header: header, onClose: { onClose?() })
                .brevSheetAppearance(theme)
            #endif
        case .viewSource(let header, let payloadSourceID):
            #if os(macOS)
            messageDetails(header, tab: .source, payloadSourceID: payloadSourceID, onClose: onClose)
            #else
            MessageRawSourceSheet(
                header: header,
                mode: .fullSource,
                loadSource: rawSourceLoader(for: header, payloadSourceID: payloadSourceID),
                onClose: { onClose?() }
            )
            .brevSheetAppearance(theme)
            #endif
        case .showHeaders(let header, let payloadSourceID):
            #if os(macOS)
            messageDetails(header, tab: .headers, payloadSourceID: payloadSourceID, onClose: onClose)
            #else
            MessageRawSourceSheet(
                header: header,
                mode: .headersOnly,
                loadSource: rawSourceLoader(for: header, payloadSourceID: payloadSourceID),
                onClose: { onClose?() }
            )
            .brevSheetAppearance(theme)
            #endif
        }
    }

    /// Loads a message's raw source from the mailbox it belongs to.
    private func rawSourceLoader(
        for header: MessageHeader,
        payloadSourceID: MailSourceID?
    ) -> () async throws -> String {
        let sourceID = payloadSourceID ?? navigation.selectedSourceID
        let backend = backend(for: sourceID)
        return {
            if let sourceID {
                return try await backend.rawSource(for: header.id, sourceID: sourceID)
            }
            return try await backend.rawSource(for: header.id)
        }
    }

    #if os(macOS)
    private func messageDetails(
        _ header: MessageHeader,
        tab: MessageDetailsTab,
        payloadSourceID: MailSourceID?,
        onClose: (() -> Void)?
    ) -> some View {
        MessageDetailsSheet(
            header: header,
            tab: tab,
            loadSource: rawSourceLoader(for: header, payloadSourceID: payloadSourceID),
            onClose: { onClose?() }
        )
        .brevSheetAppearance(theme)
    }
    #endif

    private func sourceMessageID(
        for header: MessageHeader,
        payloadSourceID: MailSourceID?
    ) -> SourceMessageID? {
        let sourceID = payloadSourceID ?? navigation.selectedSourceID
        guard let sourceID else { return nil }
        return SourceMessageID(sourceID: sourceID, messageID: header.id)
    }

    private var backendAccountIDs: [BrevAccount.ID] { backends.map(\.account.id).sorted() }

    private var backendSessionIDs: [ObjectIdentifier] { backends.map(ObjectIdentifier.init) }

    private var backendTaskID: String { "\(backendSessionIDs):\(startupPhase.phase)" }

    private var liveChangeSubscriptionTaskID: String {
        #if os(macOS)
        "\(backendSessionIDs):\(startupPhase.allows(.interactive)):\(isSystemAsleep):\(liveSubscriptionWakeGeneration)"
        #else
        "\(backendSessionIDs):\(startupPhase.allows(.interactive)):\(scenePhase == .background)"
        #endif
    }

    private func loadWorkspace(supersedingActiveLoads: Bool = false) async {
        let startedAt = Date()
        await MailRootWorkspaceLoader.load(
            loadSourceSections: { await loadSourceSections(supersedingActiveLoads: supersedingActiveLoads) },
            loadMailboxes: { await loadMailboxes() },
            loadFolders: { await loadFolders() },
            sourceSectionsEmpty: { sourceSections.isEmpty }
        )
        advanceStartupPhaseAfterWorkspaceLoad()
        consumePendingNotificationRoute(pendingNotificationRoute?.wrappedValue)
        if let readerCommandHandoff, let request = ReaderCommandHandoff.take(readerCommandHandoff) {
            if let sourceID = request.sourceID, backendAccountIDs.contains(sourceID.accountID) {
                handleDetachedMessageCommand(request)
            } else {
                rootStatus = MailRootStatus(message: String(
                    localized: "This mailbox is no longer connected. Open the message again and try once more.",
                    bundle: .module
                ))
            }
        }
        MailUIPerformanceDiagnostics.logStartupReady(
            surface: .workspace,
            usableContent: !sourceSections.isEmpty || !folders.isEmpty || !mailboxes.isEmpty,
            durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: startedAt)
        )
    }

    private func advanceStartupPhaseAfterWorkspaceLoad() {
        // Only advance on a usable local snapshot (folders or source sections).
        let hasUsableContent = !sourceSections.isEmpty || !folders.isEmpty || !mailboxes.isEmpty
        guard hasUsableContent else { return }
        startupPhase.advance(to: .cachedUsable)
    }

    private func startLiveChangeSubscriptionIfNeeded() async {
        await subscribeToChanges()
    }

    private func startDeferredBackendStartupWorkIfNeeded() async {
        let pending = backends.filter { !deferredStartupAccountIDs.contains(ObjectIdentifier($0)) }
        deferredStartupAccountIDs.formIntersection(backendSessionIDs)
        deferredStartupAccountIDs.formUnion(pending.map(ObjectIdentifier.init))
        MailRootDeferredStartup.startBackendWork(backends: pending)
    }

    /// Re-run the retention sweep whenever a settings surface changes the
    /// offline-retention policy. Uses the async notification sequence rather
    /// than `.onReceive` to keep the (already large) view body within the
    /// type-checker's budget.
    private func observeMailboxSyncSettingsChanges() async {
        let changes = NotificationCenter.default.notifications(
            named: .brevMailboxSyncSettingsDidChange
        ).map { _ in () }
        for await _ in changes {
            await applyRetentionSweep()
        }
    }

    private func observeImportSyncHealth() async {
        stopImportSyncHealthPolling()
        guard let sourceID = visibleSelectedSourceID else {
            importSyncHealth = nil
            return
        }
        let activeBackend = backend(for: sourceID)
        guard activeBackend.extensionService(SyncHealthReporting.self) != nil else {
            importSyncHealth = nil
            return
        }
        await refreshImportSyncHealth(sourceID: sourceID, backend: activeBackend)
        guard !Task.isCancelled, sourceID == visibleSelectedSourceID else { return }
        startImportSyncHealthPolling(sourceID: sourceID, backend: activeBackend)
    }

    private func refreshImportSyncHealth(
        sourceID: MailSourceID,
        backend: any MailBackend
    ) async {
        guard let reporter = backend.extensionService(SyncHealthReporting.self) else {
            importSyncHealth = nil
            return
        }
        let health = await reporter.syncHealth(for: sourceID)
        guard !Task.isCancelled, sourceID == visibleSelectedSourceID else { return }
        let retryAt = backend.extensionService(MailboxAvailabilityProviding.self)?.retryAvailableAt
        let resumed = importSyncHealth?.sourceID == sourceID && statusBannerState.retryAvailableAt != nil && retryAt == nil
        statusBannerState.setImportSyncHealth(health, retryAt: retryAt)
        // A cache-only empty folder has no row to trigger another page load.
        if resumed { navigation.requestReload() }
    }

    private func loadSelectedSearchSyntax() async {
        selectedSearchSyntaxDescription = nil
        guard let sourceID = visibleSelectedSourceID,
              let provider = backend(for: sourceID)
              .extensionService(ServerSearchSyntaxProviding.self)
        else {
            return
        }
        selectedSearchSyntaxDescription = try? await provider.serverSearchSyntax(for: sourceID)
    }

    #if os(macOS)
    /// Pauses live backend streams and health polling during macOS sleep, then
    /// restarts fresh streams and refreshes outbox/health state after wake.
    private func observeSystemSleepWake() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                let sleepEvents = NotificationCenter.default.notifications(
                    named: .brevSystemWillSleep
                ).map { _ in () }
                for await _ in sleepEvents {
                    guard !Task.isCancelled else { break }
                    isSystemAsleep = true
                    stopImportSyncHealthPolling()
                }
            }
            group.addTask { @MainActor in
                let wakeEvents = NotificationCenter.default.notifications(
                    named: .brevSystemDidWake
                ).map { _ in () }
                for await _ in wakeEvents {
                    guard !Task.isCancelled else { break }
                    isSystemAsleep = false
                    liveSubscriptionWakeGeneration &+= 1
                    scheduleWorkflowSnoozeReconciliation()
                    await observeImportSyncHealth()
                    await refreshOutboxCount()
                }
            }
        }
    }
    #endif

    private func startImportSyncHealthPolling(
        sourceID: MailSourceID,
        backend: any MailBackend
    ) {
        watchdogState.cancelImportSyncHealthPolling()
        watchdogState.importSyncHealthPollingTask = Task {
            while !Task.isCancelled {
                do {
                    if let retryAt = statusBannerState.retryAvailableAt {
                        try await Task.sleep(for: .seconds(min(60, max(0.5, retryAt.timeIntervalSinceNow))))
                    } else if let interval = ImportProgressPresentation.pollingIntervalNanoseconds(health: importSyncHealth) {
                        try await Task.sleep(nanoseconds: interval)
                    } else {
                        break
                    }
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                await refreshImportSyncHealth(sourceID: sourceID, backend: backend)
            }
        }
    }

    private func stopImportSyncHealthPolling() {
        watchdogState.cancelImportSyncHealthPolling()
    }

    private func runImportBannerAction(_ action: ImportProgressBannerAction) async {
        switch action {
        case .retry:
            await retryImportSync()
        case .reauthenticate:
            guard let sourceID = visibleSelectedSourceID else { return }
            onRequestReauthentication?(backend(for: sourceID).account)
        }
    }

    private func retryImportSync() async {
        guard let sourceID = visibleSelectedSourceID else { return }
        let activeBackend = backend(for: sourceID)
        do {
            if let repair = activeBackend.extensionService(SyncHealthRepairing.self) {
                try await repair.retrySync(for: sourceID)
            } else if let refresher = activeBackend.extensionService(MailboxBackgroundRefreshing.self) {
                try await refresher.refreshMailbox(for: sourceID)
                guard sourceID == visibleSelectedSourceID else { return }
                navigation.requestReload()
            } else { return }
            await refreshImportSyncHealth(sourceID: sourceID, backend: activeBackend)
        } catch {
            guard sourceID == visibleSelectedSourceID, !Task.isCancelled else { return }
            await refreshImportSyncHealth(sourceID: sourceID, backend: activeBackend)
            guard statusBannerState.retryAvailableAt == nil else { return }
            rootStatus = MailRootStatus(
                message: String(localized: "Couldn't sync this mailbox.", bundle: .module).explained(by: error),
                actionTitle: String(localized: "Try Again", bundle: .module)
            )
        }
    }

    private var initialRetentionRevision: Int? {
        startupPhase.retentionRevision(loadingSources: isLoadingSources, sourceRevision: sourceSectionsRevision)
    }

    /// Enforce the saved offline-retention policy across every loaded
    /// folder by pruning cached message bodies that now fall outside the
    /// window. Runs after startup has loaded the sources and again whenever
    /// the retention setting changes (`.brevMailboxSyncSettingsDidChange`).
    /// Backends without a local body cache no-op; folders with a cold
    /// header cache no-op (no dates to compare). Idempotent.
    @MainActor
    private func applyRetentionSweep(initial: Bool = false) async {
        let sections = initial ? sourceSections.filter {
            $0.loadError == nil && !$0.folders.isEmpty && startupPhase.needsInitialRetention(for: $0.id)
        } : sourceSections
        guard sourceSections.isEmpty || !sections.isEmpty else { return }
        let fallbackSourceID = sourceSections.isEmpty ? await fallbackRetentionSourceID() : nil
        if initial, let fallbackSourceID, !startupPhase.needsInitialRetention(for: fallbackSourceID) { return }
        let targets = MailRetentionSweepPlan.targets(
            sourceSections: sections,
            fallbackSourceID: fallbackSourceID,
            fallbackFolders: folders,
            settings: settingsStore.accountMailboxSyncSettings()
        )
        for (sourceID, folders) in Dictionary(grouping: targets, by: \.sourceID) {
            guard !Task.isCancelled, let backend = connectedBackend(forAccountID: sourceID.accountID) else { continue }
            if let reporter = backend.extensionService(SyncHealthReporting.self) {
                let health = await reporter.syncHealth(for: sourceID)
                guard MailRetentionSweepPlan.shouldApplyRetention(syncHealth: health) else { continue }
            }
            let pinned = MessageOfflineRetentionOverrideStore().keptOfflineMessageIDs(forSource: sourceID)
            if let batch = backend.extensionService(SourceRetentionApplying.self) {
                let policies = Dictionary(uniqueKeysWithValues: folders.map {
                    ($0.folderID, FolderBodyRetention(days: $0.retentionDays, keepsBodies: $0.keepsBodies))
                })
                try? await batch.applyRetention(policies: policies, sourceID: sourceID, keepingMessageIDs: pinned)
            } else {
                for target in folders {
                    try? await backend.applyRetention(
                        folderID: target.folderID, sourceID: sourceID, retentionDays: target.retentionDays,
                        keepsBodies: target.keepsBodies, keepingMessageIDs: pinned
                    )
                }
            }
            if initial { startupPhase.finishedInitialRetention(for: sourceID) }
        }
    }

    private func fallbackRetentionSourceID() async -> MailSourceID? {
        if let activeMailboxID {
            return MailSourceID(accountID: selectedBackend.account.id, mailboxID: activeMailboxID)
        }
        do {
            let mailbox = try await selectedBackend.currentMailbox()
            return selectedBackend.sourceID(for: mailbox)
        } catch {
            return nil
        }
    }

    private func invalidateSourceLoading() {
        sourceLoadWorkTask?.cancel()
        sourceLoadWorkTask = nil
        sourceLoadOwnership.invalidate()
        isLoadingSources = false
        sourceLoadTimeoutTask?.cancel()
        sourceLoadTimeoutTask = nil
    }

    private func loadSourceSections(supersedingActiveLoads: Bool = false) async {
        guard !isLoadingSources || supersedingActiveLoads else { return }
        let sourceRequest = sourceLoadOwnership.begin()
        isLoadingSources = true
        sourceLoadTimeoutTask?.cancel()
        sourceLoadTimeoutTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            guard sourceLoadOwnership.accepts(sourceRequest), isLoadingSources else { return }
            invalidateSourceLoading()
            shouldRetryMailboxLoad = true
            shouldRetrySourceSections = true
            rootStatus = MailRootStatus(
                message: String(localized: "Some mailboxes are taking longer than expected. Available mail is still usable.",
                                bundle: .module),
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module)
            )
        }
        defer {
            if sourceLoadOwnership.current == sourceRequest {
                isLoadingSources = false
                sourceLoadTimeoutTask?.cancel()
                sourceLoadTimeoutTask = nil
            }
        }
        let wasRetryingMailboxLoad = shouldRetryMailboxLoad
        var loadedSections: [MailSourceSection] = []
        var firstError: (any Error)?

        var loadResults: [Int: MailRootSourceLoadResult] = [:]
        var sectionsByAccount = Dictionary(grouping: sourceSections, by: { $0.account.id })
        let work = Task { @MainActor in
            await MailConcurrentWork.forEachResult(backends) { backend -> MailRootSourceLoadResult in
                do {
                    let mailboxes = try await backend.mailboxes()
                    let sections = await MailConcurrentWork.map(mailboxes) { mailbox in
                        let sourceID = backend.sourceID(for: mailbox)
                        do {
                            let folders = try await backend.folders(in: sourceID)
                            return MailSourceSection(
                                id: sourceID,
                                account: backend.account,
                                mailbox: mailbox,
                                folders: Self.sorted(folders)
                            )
                        } catch {
                            return MailSourceSection(
                                id: sourceID,
                                account: backend.account,
                                mailbox: mailbox,
                                folders: [],
                                loadError: FolderSidebarPresentation.loadErrorInfo(for: error)
                            )
                        }
                    }
                    return MailRootSourceLoadResult.sections(sections)
                } catch {
                    return MailRootSourceLoadResult.failure(
                        accountEmail: backend.account.emailAddress,
                        message: error.localizedDescription
                    )
                }
            } receive: { index, result in
                guard sourceLoadOwnership.accepts(sourceRequest) else { return }
                loadResults[index] = result
                if case .failure(_, let message) = result {
                    let accountID = backends[index].account.id
                    sectionsByAccount[accountID] = (sectionsByAccount[accountID] ?? []).map { section in
                        MailSourceSection(id: section.id, account: section.account, mailbox: section.mailbox,
                                          folders: section.folders,
                                          loadError: FolderSidebarPresentation
                                              .loadErrorInfo(for: MailBackendError.backendSpecific(message: message)))
                    }
                }
                if case .sections(let sections) = result {
                    let oldSections = sectionsByAccount[backends[index].account.id] ?? []
                    sectionsByAccount[backends[index].account.id] = sections.map { section in
                        guard section.loadError != nil,
                              let old = oldSections.first(where: { $0.id == section.id }) else { return section }
                        return MailSourceSection(id: section.id, account: section.account, mailbox: section.mailbox,
                                                 folders: old.folders, loadError: section.loadError)
                    }
                }
                let available = backends.flatMap { sectionsByAccount[$0.account.id] ?? [] }
                applyLoadedSourceSections(available)
                advanceStartupPhaseAfterWorkspaceLoad()
            }
        }
        sourceLoadWorkTask = work
        await work.value
        guard sourceLoadOwnership.accepts(sourceRequest) else { return }
        let loadSummary = MailRootSourceLoadPresentation.summary(for: backends.indices.compactMap { loadResults[$0] })
        loadedSections = backends.flatMap { sectionsByAccount[$0.account.id] ?? [] }
        for section in loadedSections {
            if let loadError = section.loadError {
                firstError = firstError ?? MailBackendError.backendSpecific(message: loadError.message)
            }
        }
        if let failure = loadSummary.failures.first {
            firstError = firstError ?? MailBackendError.backendSpecific(message: failure.message)
        }

        guard sourceLoadOwnership.accepts(sourceRequest) else { return }

        if loadedSections.isEmpty, let firstError {
            sourceSectionsRevision += 1
            sourceSections = []
            mailboxes = []
            activeMailboxID = nil
            folders = []
            folderLoadError = FolderSidebarPresentation.loadErrorInfo(for: firstError)
            shouldRetryMailboxLoad = true
            shouldRetrySourceSections = !loadSummary.failures.isEmpty
            rootStatus = MailboxLoadPresentation.loadErrorStatus(for: firstError)
            updateUnreadBadge()
        } else {
            // The final progress callback already reconciled selection, the
            // badge and the widget snapshot. Only reconcile again if the
            // sections changed while awaiting the worker, or it had no results.
            if loadResults.isEmpty || sourceSections != loadedSections {
                applyLoadedSourceSections(loadedSections)
            }
            shouldRetryMailboxLoad = !loadSummary.failures.isEmpty
            shouldRetrySourceSections = !loadSummary.failures.isEmpty
            shouldRetryFolderLoad = false
            if let partialFailureStatus = MailRootSourceLoadPresentation.partialFailureStatus(for: loadSummary) {
                rootStatus = partialFailureStatus
            } else if let failure = loadSummary.failures.first {
                rootStatus = MailboxLoadPresentation
                    .loadErrorStatus(for: MailBackendError.backendSpecific(message: failure.message))
            } else if wasRetryingMailboxLoad {
                rootStatus = nil
            }
        }
    }

    /// Refresh folder counts for a non-selected account without replacing the
    /// selected account's visible folder/list state.
    private func enqueueBackgroundAccountRefresh(for accountID: BrevAccount.ID) {
        pendingBackgroundAccountIDs.insert(accountID)
        guard backgroundAccountRefreshTask == nil else { return }

        nextBackgroundAccountRefreshRequestID += 1
        let requestID = nextBackgroundAccountRefreshRequestID
        activeBackgroundAccountRefreshRequestID = requestID
        backgroundAccountRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled,
                  activeBackgroundAccountRefreshRequestID == requestID
            else { return }

            let accountIDs = pendingBackgroundAccountIDs
            pendingBackgroundAccountIDs.removeAll()
            for accountID in accountIDs {
                guard !Task.isCancelled,
                      let backend = connectedBackend(forAccountID: accountID)
                else { continue }
                await refreshBackgroundAccountState(
                    for: backend,
                    requestID: requestID,
                    expectedSourceSectionsRevision: sourceSectionsRevision
                )
            }

            guard activeBackgroundAccountRefreshRequestID == requestID else { return }
            activeBackgroundAccountRefreshRequestID = nil
            backgroundAccountRefreshTask = nil
            if !pendingBackgroundAccountIDs.isEmpty {
                scheduleBackgroundAccountRefreshIfNeeded()
            }
        }
    }

    private func scheduleBackgroundAccountRefreshIfNeeded() {
        guard backgroundAccountRefreshTask == nil,
              let accountID = pendingBackgroundAccountIDs.first
        else { return }
        enqueueBackgroundAccountRefresh(for: accountID)
    }

    private func refreshBackgroundAccountState(
        for backend: any MailBackend,
        requestID: Int,
        expectedSourceSectionsRevision: Int
    ) async {
        let refreshedSections: [MailSourceSection]
        do {
            var sections: [MailSourceSection] = []
            for mailbox in try await backend.mailboxes() {
                let sourceID = backend.sourceID(for: mailbox)
                guard let folders = try? await backend.folders(in: sourceID) else { continue }
                sections.append(MailSourceSection(
                    id: sourceID,
                    account: backend.account,
                    mailbox: mailbox,
                    folders: Self.sorted(folders)
                ))
            }
            refreshedSections = sections
        } catch {
            return
        }

        guard !refreshedSections.isEmpty else { return }
        guard !Task.isCancelled else { return }
        guard activeBackgroundAccountRefreshRequestID == requestID,
              sourceSectionsRevision == expectedSourceSectionsRevision,
              activeFolderLoadRequest == nil,
              activeMailboxLoadRequest == nil,
              activeMailboxSwitchRequest == nil
        else {
            pendingBackgroundAccountIDs.insert(backend.account.id)
            return
        }
        let refreshedByID = Dictionary(refreshedSections.map { ($0.id, $0) }) { _, latest in latest }
        let existingSectionIDs = Set(sourceSections.map(\.id))
        let updated = sourceSections.map { refreshedByID[$0.id] ?? $0 }
            + refreshedSections.filter { section in
                !existingSectionIDs.contains(section.id)
            }
        guard updated != sourceSections else { return }
        sourceSectionsRevision += 1
        sourceSections = updated
        updateUnreadBadge()
    }

    private func loadFolders() async {
        guard canStartFolderLoad() else { return }
        let request = startFolderLoadRequest()
        defer { finishFolderLoad(request) }
        do {
            let result: [Folder]
            let sourceID = visibleSelectedSourceID
            if let sourceID {
                result = try await selectedBackend.folders(in: sourceID)
            } else {
                result = try await selectedBackend.folders()
            }
            guard canApplyFolderLoadResponse(request) else { return }
            if sourceID == nil {
                navigation.selectedSourceID = nil
            }
            applyLoadedFolders(result)
            updateUnreadBadge()
            finishFolderLoad(request)
        } catch {
            guard canApplyFolderLoadResponse(request) else { return }
            folderLoadError = FolderSidebarPresentation.loadErrorInfo(for: error)
            folders = []
            shouldRetryFolderLoad = false
            updateUnreadBadge()
            finishFolderLoad(request)
        }
    }

    private func canStartFolderLoad() -> Bool {
        MailRootFolderLoadStartPolicy.canStartLoad(
            activeRequest: activeFolderLoadRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest
        )
    }

    private func startFolderLoadRequest() -> MailRootFolderLoadRequest {
        invalidateSourceLoading()
        nextFolderLoadRequestID += 1
        let request = MailRootFolderLoadRequest(id: nextFolderLoadRequestID, sourceID: navigation.selectedSourceID)
        activeFolderLoadRequest = request
        return request
    }

    private func canApplyFolderLoadResponse(_ request: MailRootFolderLoadRequest) -> Bool {
        MailRootFolderLoadResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeFolderLoadRequest,
            currentSourceID: navigation.selectedSourceID
        )
    }

    private func finishFolderLoad(_ request: MailRootFolderLoadRequest) {
        guard activeFolderLoadRequest == request else { return }
        activeFolderLoadRequest = nil
    }

    private func applyLoadedFolders(_ result: [Folder]) {
        let sortedFolders = Self.sorted(result)
        if folders != sortedFolders { folders = sortedFolders }
        if let sourceID = navigation.selectedSourceID,
           let index = sourceSections.firstIndex(where: { $0.id == sourceID }),
           sourceSections[index].folders != sortedFolders {
            sourceSectionsRevision += 1
            let section = sourceSections[index]
            sourceSections[index] = MailSourceSection(
                id: section.id,
                account: section.account,
                mailbox: section.mailbox,
                folders: sortedFolders
            )
        }
        folderLoadError = nil
        syncSelectedFolderID(
            for: sortedFolders,
            sourceID: navigation.selectedSourceID,
            currentID: navigation.selectedFolderID
        )
        if shouldRetryFolderLoad {
            rootStatus = nil
            shouldRetryFolderLoad = false
        }
    }

    private func loadMailboxes() async {
        guard canStartMailboxLoad() else { return }
        let request = startMailboxLoadRequest()
        defer { finishMailboxLoad(request) }
        let wasRetryingMailboxLoad = shouldRetryMailboxLoad
        do {
            let all = try await selectedBackend.mailboxes()
            let active = try await selectedBackend.currentMailbox()
            guard canApplyMailboxLoadResponse(request) else { return }
            mailboxes = all
            activeMailboxID = active.id
            shouldRetryMailboxLoad = false
            if wasRetryingMailboxLoad {
                rootStatus = nil
            }
            finishMailboxLoad(request)
        } catch {
            guard canApplyMailboxLoadResponse(request) else { return }
            mailboxes = []
            activeMailboxID = nil
            mailboxSwitchRetryID = nil
            shouldRetryMailboxLoad = true
            rootStatus = MailboxLoadPresentation.loadErrorStatus(for: error)
            finishMailboxLoad(request)
        }
    }

    private func canStartMailboxLoad() -> Bool {
        MailRootMailboxLoadStartPolicy.canStartLoad(
            activeRequest: activeMailboxLoadRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest
        )
    }

    private func startMailboxLoadRequest() -> MailRootMailboxLoadRequest {
        nextMailboxLoadRequestID += 1
        let request = MailRootMailboxLoadRequest(id: nextMailboxLoadRequestID, sourceID: navigation.selectedSourceID)
        activeMailboxLoadRequest = request
        return request
    }

    private func canApplyMailboxLoadResponse(_ request: MailRootMailboxLoadRequest) -> Bool {
        MailRootMailboxLoadResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeMailboxLoadRequest,
            currentSourceID: navigation.selectedSourceID
        )
    }

    private func finishMailboxLoad(_ request: MailRootMailboxLoadRequest) {
        guard activeMailboxLoadRequest == request else { return }
        activeMailboxLoadRequest = nil
    }

    /// Conventional desktop-mail folder order: Inbox first, then
    /// other system roles in a stable order, then custom folders
    /// alphabetically.
    nonisolated static func sorted(_ folders: [Folder]) -> [Folder] {
        let priority: [FolderRole: Int] = [
            .inbox: 0,
            .starred: 1,
            .snoozed: 2,
            .drafts: 3,
            .scheduled: 4,
            .sent: 5,
            .spam: 6,
            .trash: 7,
            .archive: 8,
            .allMail: 9,
            .custom: 100
        ]
        return folders.sorted { a, b in
            let pa = priority[a.role] ?? 100
            let pb = priority[b.role] ?? 100
            if pa != pb { return pa < pb }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private func folder(role: FolderRole) -> Folder? {
        if role == .archive {
            return MailArchiveFolderPolicy.resolve(
                in: folders,
                capabilities: selectedBackend.capabilities
            )
        }
        return folders.first { $0.role == role }
    }

    private func applyLoadedSourceSections(_ sections: [MailSourceSection]) {
        defer { consumePendingNotificationRoute(pendingNotificationRoute?.wrappedValue) }
        if sourceSections != sections {
            sourceSectionsRevision += 1
            sourceSections = sections
        }
        presentInitialMailboxSelectionIfNeeded(for: sections)
        normalizeActiveProfileID()
        let visibleSections = visibleSourceSections
        navigation.reconcileReaderSources(Set(visibleSections.map(\.id)))
        if let selectedSourceID = navigation.selectedSourceID,
           let selected = visibleSections.first(where: { $0.id == selectedSourceID }) {
            applySelectedSourceSection(selected)
            return
        }

        if navigation.isUnifiedInboxSelected {
            folders = []
            folderLoadError = nil
            mailboxes = visibleSections.map(\.mailbox)
            activeMailboxID = nil
            return
        }

        if navigation.isMailboxIndependentDestinationSelected {
            folders = []
            folderLoadError = nil
            mailboxes = visibleSections.map(\.mailbox)
            activeMailboxID = nil
            return
        }

        guard let fallback = preferredDefaultSection(in: visibleSections) ?? visibleSections.first(where: { section in
            section.folders.contains { $0.role == .inbox }
        }) ?? visibleSections.first else {
            folders = []
            folderLoadError = nil
            mailboxes = []
            activeMailboxID = nil
            navigation.resetForMailboxSwitch()
            return
        }

        let selectedFolderID = FolderSelectionPolicy.selectedFolderID(
            afterLoading: visibleFolders(fallback.folders, sourceID: fallback.id),
            currentID: nil
        )
        navigation.resetForMailboxSwitch()
        navigation.selectedSourceID = fallback.id
        navigation.selectedFolderID = selectedFolderID
        navigation.selectedMessageID = nil
        navigation.currentFolderHeaders = []
        navigation.endSelection()
        applySelectedSourceSection(fallback)
    }

    private func syncSelectedSourceState() {
        switch MailRootSelectedSourceSyncPolicy.action(
            hasMatchingSection: selectedSourceSection != nil,
            isSpecificSourceSelected: navigation.selectedSourceID != nil
        ) {
        case .applySection:
            if let selectedSourceSection {
                applySelectedSourceSection(selectedSourceSection)
            }
        case .clearStaleFolders:
            // #193: the freshly selected source (e.g. a just-added account
            // mid-restore) has no loaded section yet. Clear the previous
            // account's folders instead of letting them show through; the
            // section load re-populates via applyLoadedSourceSections.
            folders = []
            folderLoadError = nil
        case .keep:
            break
        }
    }

    private func preferredDefaultSection(in sections: [MailSourceSection]) -> MailSourceSection? {
        let preferredProviderDefault = sections.first { $0.mailbox.isPrimary }?.id
        guard let defaultSourceID = MailboxSourcePreferencesPolicy.defaultSourceID(
            availableSourceIDs: sections.map(\.id),
            preferences: mailboxSourcePreferences,
            preferredDefaultSourceID: preferredProviderDefault
        ) else {
            return nil
        }
        return sections.first { $0.id == defaultSourceID }
    }

    private func applySelectedSourceSection(_ section: MailSourceSection) {
        folders = section.folders
        folderLoadError = section.loadError
        mailboxes = visibleSourceSections
            .filter { $0.account.id == section.account.id }
            .map(\.mailbox)
        activeMailboxID = section.mailbox.id
        syncSelectedFolderID(
            for: section.folders,
            sourceID: section.id,
            currentID: navigation.selectedFolderID
        )
        updateUnreadBadge()
    }

    private func updateUnreadBadge() {
        let settings = NotificationSettings.load()
        badgeUpdater.updateBadge(
            folders: folders,
            sourceSections: visibleSourceSections,
            settings: settings
        )
        backgroundMail?.unreadCount = badgeUpdater.lastAppliedCount
        #if os(macOS)
        backgroundMail?.menu.update(
            sections: sidebarSourceSections,
            settings: settings,
            allowsCalendar: !briefingScope.restricted
        )
        #endif
        // Widgets render an App Group snapshot file, never our stores
        // (ADR-0083); coalesce publishes off the immediate selection/read path
        // so rapid navigation does not storm SQLite with repeated widget queries.
        let snapshotFolders = folders
        let snapshotSections = visibleSourceSections
        let snapshotBackends = backends
        widgetSnapshotPublishTask?.cancel()
        widgetSnapshotPublishTask = Task { @MainActor in
            try? await Task.sleep(for: Self.widgetSnapshotPublishDelay)
            guard !Task.isCancelled else { return }
            await WidgetSnapshotPublisher.shared.publish(
                folders: snapshotFolders,
                sourceSections: snapshotSections,
                backends: snapshotBackends,
                settings: settings
            )
        }
    }

    private func applyMailboxSourcePreferenceUpdate() {
        normalizeActiveProfileID()
        applyActiveProfileSelection()
        updateUnreadBadge()
    }

    private func applyFolderVisibilityPreferenceUpdate() {
        let preferences = FolderVisibilityPreferencesStorage.load()
        cachedFolderVisibilityPreferences = preferences
        folderVisibilityPreferencesData = FolderVisibilityPreferencesStorage.encode(preferences) ?? Data()
        syncSelectedFolderForCurrentSource()
        updateUnreadBadge()
    }

    private func hideFolderFromSidebar(_ folder: Folder, sourceID: MailSourceID) {
        let next = FolderVisibilityPreferencesPolicy.settingHidden(
            true,
            folderID: folder.id,
            sourceID: sourceID,
            in: folderVisibilityPreferences
        )
        FolderVisibilityPreferencesStorage.save(next)
        cachedFolderVisibilityPreferences = next
        folderVisibilityPreferencesData = FolderVisibilityPreferencesStorage.encode(next) ?? Data()
        syncSelectedFolderForCurrentSource()
        updateUnreadBadge()
    }

    private func presentInitialMailboxSelectionIfNeeded(for sections: [MailSourceSection]) {
        switch MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: initialMailboxSelectionAccountID,
            sourceIDs: sections.map(\.id),
            preferences: mailboxSourcePreferences
        ) {
        case .ignore:
            return
        case .present:
            isInitialMailboxSelectionPresented = true
        case .finishWithoutPresentation:
            finishInitialMailboxSelection()
        }
    }

    private func saveInitialMailboxSelection(_ selection: MailboxSourcePreferences) {
        let preferences = mergedInitialMailboxSelection(selection)
        cachedMailboxSourcePreferences = preferences
        MailboxSourcePreferencesStorage.save(preferences)
        mailboxSourcePreferencesData = MailboxSourcePreferencesStorage.encode(preferences) ?? Data()
        finishInitialMailboxSelection()
        if let defaultSourceID = preferences.defaultSourceID,
           let backend = backends.first(where: { $0.account.id == defaultSourceID.accountID }) {
            Task {
                try? await backend.switchMailbox(id: defaultSourceID.mailboxID)
            }
        }
        applyMailboxSourcePreferenceUpdate()
    }

    private func finishInitialMailboxSelection() {
        isInitialMailboxSelectionPresented = false
        guard let initialMailboxSelectionAccountID else { return }
        onFinishInitialMailboxSelection?(initialMailboxSelectionAccountID)
    }

    private func mergedInitialMailboxSelection(_ selection: MailboxSourcePreferences) -> MailboxSourcePreferences {
        guard let initialMailboxSelectionAccountID else { return selection }

        let availableSourceIDs = sourceSections.map(\.id)
        let existingEnabledSourceIDs = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: mailboxSourcePreferences
        )
        .filter { $0.accountID != initialMailboxSelectionAccountID }
        let selectedSetupSourceIDs = selection.enabledSourceIDs.filter {
            $0.accountID == initialMailboxSelectionAccountID
        }

        return MailboxSourcePreferencesPolicy.normalized(
            availableSourceIDs: availableSourceIDs,
            enabledSourceIDs: existingEnabledSourceIDs + selectedSetupSourceIDs,
            defaultSourceID: selection.defaultSourceID,
            preferredDefaultSourceID: sourceSections.first { $0.mailbox.isPrimary }?.id
        )
    }

    /// Optimistic unread-count reconciliation invoked by
    /// `MessageListView` after a successful bulk mutation
    /// (mark-read, mark-unread, bulk move). Adjusts the matching
    /// folder in both the flat `folders` array and any
    /// `MailSourceSection` containing it, then refreshes the dock
    /// badge. Counts are clamped to `>= 0` and a future folder-list
    /// refresh from the backend will correct any drift
    /// (The related feature request).
    /// Performs an action requested by a standalone (detached) message window
    /// through the main window's normal command handlers, so undo, optimistic UI,
    /// and folder refresh all apply. Resolve the message's source context before
    /// dispatch so destinations cannot come from a previously selected account.
    private func handleDetachedMessageCommand(_ request: DetachedMessageCommandRequest) {
        _ = acceptDetachedMessageCommand(request)
    }

    private func acceptDetachedMessageCommand(_ request: DetachedMessageCommandRequest) -> Bool {
        let hasPresentation = navigation.presentedSheet != nil || pendingReaderSnoozeTarget != nil
            || pendingReaderBlockSenderTarget != nil || pendingPermanentDeleteTarget != nil
        guard request.command.canBeAccepted(
            hasPresentation: hasPresentation,
            canStartMutation: !hasPresentation && canStartCommandMutation()
        ) else { return false }
        if [.reply, .replyAll, .forward].contains(request.command), !canPresentCompose() { return false }
        if [.copyToLocalFolder, .moveToLocalFolder].contains(request.command), localBackend == nil { return false }
        guard prepareDetachedCommandContext(request) else { return false }
        workspace?.open(.mail)
        performDetachedCommand(request.command, header: request.header,
                               sourceID: request.sourceID ?? navigation.selectedSourceID)
        return true
    }

    private func prepareDetachedCommandContext(
        _ request: DetachedMessageCommandRequest,
        isBlockSenderConfirmed: Bool = false,
        isPermanentDeleteConfirmed: Bool = false
    ) -> Bool {
        let sourceID = request.sourceID ?? navigation.selectedSourceID
        guard sourceID.map({ backendAccountIDs.contains($0.accountID) }) ?? true,
              ReaderCommandSourceHandoff.prepare(
                  request, navigation: navigation, sections: sourceSections,
                  isBlockSenderConfirmed: isBlockSenderConfirmed,
                  isPermanentDeleteConfirmed: isPermanentDeleteConfirmed,
                  applySection: { section in
                      handleSelectedSourceChange()
                      applySelectedSourceSection(section)
                  }
              ) else {
            rootStatus = MailRootStatus(message: String(
                localized: "The folders haven't loaded yet. Try again in a moment.",
                bundle: .module
            ))
            return false
        }
        return true
    }

    /// Performs a message action on behalf of a detached reader window or the
    /// reader's consolidated overflow menu. The caller has already activated
    /// the message's account when `sourceID` is non-nil, so the shared command
    /// handlers (`toggleRead`, `archive`, …) resolve against the right backend.
    private func performDetachedCommand( // swiftlint:disable:this cyclomatic_complexity
        _ command: DetachedMessageCommand,
        header: MessageHeader,
        sourceID: MailSourceID?
    ) {
        if command.needsServerCopy, blocksFiling(header) { return }
        switch command {
        case .reply:
            presentReply(to: header, sourceID: sourceID)
        case .replyAll:
            presentReplyAll(to: header, sourceID: sourceID)
        case .forward:
            presentForward(of: header, sourceID: sourceID)
        case .toggleRead:
            performDetachedMutation(sourceID: sourceID) { await toggleRead(for: header) }
        case .toggleFlag:
            performDetachedMutation(sourceID: sourceID) { await toggleStar(for: header) }
        case .toggleSnooze:
            readerToggleSnooze(header: header, sourceID: sourceID)
        case .toggleDone:
            readerToggleDone(header: header, sourceID: sourceID)
        case .archive:
            performDetachedMutation(sourceID: sourceID) { await archive(header: header) }
        case .delete:
            if ReaderCommandSourceHandoff.requiresPermanentDeleteConfirmation(
                .init(command: command, header: header, sourceID: sourceID),
                navigation: navigation, sections: sourceSections
            ) {
                pendingPermanentDeleteTarget = DetachedReaderActionTarget(header: header, sourceID: sourceID)
            } else {
                performDetachedMutation(sourceID: sourceID) { await trash(header: header) }
            }
        case .move:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .moveTo(
                messageIDs: [header.id],
                sourceID: sourceID,
                currentFolderID: header.folderID,
                sender: header.from.email
            )
        case .copyToFolder:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .copyTo(
                messageIDs: [header.id],
                sourceID: sourceID,
                currentFolderID: header.folderID
            )
        case .copyToLocalFolder:
            guard localBackend != nil, navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .copyToLocal(
                messageIDs: [header.id],
                sourceID: sourceID,
                fromFolderID: header.folderID
            )
        case .moveToLocalFolder:
            guard localBackend != nil, navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .moveToLocal(
                messageIDs: [header.id],
                sourceID: sourceID,
                fromFolderID: header.folderID
            )
        case .setJunk:
            let isInSpam = folders.first { $0.id == header.folderID }?.role == .spam
            performDetachedMutation(sourceID: sourceID) { await setJunk(!isInSpam, for: header) }
        case .blockSender:
            pendingReaderBlockSenderTarget = DetachedReaderActionTarget(header: header, sourceID: sourceID)
        case .saveAs:
            saveMessageAsEML(header, sourceID: sourceID)
        case .createTask:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .createTask(header: header, sourceID: sourceID)
        case .createRule:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .createRule(header: header, sourceID: sourceID)
        case .createMeeting:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .createMeeting(header: header, sourceID: sourceID)
        case .addNote:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .messageNote(header: header, sourceID: sourceID)
        case .followUp:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .followUp(header: header, sourceID: sourceID)
        case .downloadOffline:
            toggleReaderKeepOffline(header: header, sourceID: sourceID)
        case .properties:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .messageProperties(header: header, sourceID: sourceID)
        case .showHeaders:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .showHeaders(header: header, sourceID: sourceID)
        case .viewSource:
            guard navigation.presentedSheet == nil else { return }
            navigation.presentedSheet = .viewSource(header: header, sourceID: sourceID)
        case .openInNewWindow:
            openMessageInNewWindow(header, sourceID: sourceID)
        }
    }

    private func performDetachedMutation(
        sourceID: MailSourceID?,
        operation: @escaping @MainActor () async -> Void
    ) {
        Task { @MainActor in
            // A queued action must not follow a later user selection to another source.
            guard navigation.selectedSourceID == sourceID else { return }
            await operation()
        }
    }

    /// Maps a consolidated reader-menu action onto the detached-command
    /// dispatcher. Print/PDF are intentionally absent — they are performed
    /// locally by `MessageDetailView`, which owns the loaded body.
    private func performReaderMenuAction(
        _ action: MessageContextMenuAction,
        header: MessageHeader,
        sourceID: MailSourceID?
    ) {
        if let command = DetachedMessageCommand(menuAction: action) {
            handleDetachedMessageCommand(.init(command: command, header: header, sourceID: sourceID))
        }
    }

    /// Whether the list surfaces should offer "Open in New Window" at all.
    /// iPhone and compact-width iPad can't detach a scene (ADR-0033), so the
    /// item is hidden there rather than rendered as a dead or misleading entry.
    private var canDetachReaderWindow: Bool {
        #if os(macOS)
        true
        #else
        MailDetachWindowPolicy.shouldDetach(
            idiom: UIDevice.current.userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        )
        #endif
    }

    private func openMessageInNewWindow(_ header: MessageHeader, sourceID: MailSourceID? = nil) {
        let request = DetachedReaderActionTarget(header: header, sourceID: sourceID)
        if lastOpenInNewWindowRequest == request {
            return
        }
        lastOpenInNewWindowRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if lastOpenInNewWindowRequest == request {
                lastOpenInNewWindowRequest = nil
            }
        }
        #if os(macOS)
        DetachedMessageWindow.open(
            header: header,
            backend: backend(for: sourceID ?? navigation.selectedSourceID),
            sourceID: sourceID ?? navigation.selectedSourceID,
            allFolders: moveFolders(for: sourceID ?? navigation.selectedSourceID),
            canFileLocally: localBackend != nil,
            contactActions: senderContactActions,
            theme: theme,
            onCommand: acceptDetachedMessageCommand
        )
        #else
        // iPad at regular width opens a detached reader scene; iPhone and
        // compact-width iPad fall back to the in-place compact reader (the
        // sheet-equivalent surface) rather than pretending a second window
        // exists (ADR-0033).
        if MailDetachWindowPolicy.shouldDetach(
            idiom: UIDevice.current.userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        ) {
            openWindow(value: DetachedReaderWindowPayload(
                sourceID: sourceID ?? navigation.selectedSourceID,
                messageID: header.id,
                folderID: header.folderID
            ))
        } else {
            openCompactReader(header)
        }
        #endif
    }

    // MARK: - Reader-menu workflow actions (snooze / done / offline / block)

    /// Source scope for local workflow state, mirroring the lists'
    /// `workflowSourceID` fallback so detached commands and the unified inbox
    /// land in the same bucket.
    private func readerWorkflowSourceID(for sourceID: MailSourceID?) -> MailSourceID {
        sourceID ?? MailSourceID(
            accountID: selectedBackend.account.id,
            mailboxID: selectedBackend.account.id
        )
    }

    private func readerWorkflowLookup() -> LocalMessageWorkflowLookup {
        LocalMessageWorkflowLookup(state: currentLocalMessageWorkflowState())
    }

    private func readerConversationProjection(
        for header: MessageHeader,
        sourceID: MailSourceID?,
        state: LocalMessageWorkflowState? = nil
    ) -> LocalMessageWorkflowConversationProjection {
        let source = readerWorkflowSourceID(for: sourceID)
        let candidates = LocalMessageWorkflowReaderCandidatePolicy.candidates(
            targetSourceID: source,
            targetHeader: header,
            selectedSourceID: navigation.selectedSourceID,
            loadedHeaders: threadHeadersForSelection(fallbackHeader: header),
            relatedMembers: relatedConversation.snapshot?.members ?? []
        )
        return LocalMessageWorkflowConversationProjection(
            candidates: candidates,
            state: state ?? currentLocalMessageWorkflowState()
        )
    }

    private func scheduleWorkflowSnoozeReconciliation() {
        guard let generation = workflowSnoozeReconciliationCoordinator.request() else { return }
        workflowSnoozeReconciliationTask = Task { @MainActor in
            defer {
                if workflowSnoozeReconciliationCoordinator.owns(generation) {
                    workflowSnoozeReconciliationTask = nil
                }
            }
            while !Task.isCancelled, workflowSnoozeReconciliationCoordinator.owns(generation) {
                let sourceRevision = sourceSectionsRevision
                let baselineState = currentLocalMessageWorkflowState()
                let rulesBySource = Dictionary(grouping: baselineState.snoozes.filter { rule in
                    guard rule.isActive(), let metadata = rule.conversationMetadata else { return false }
                    return LocalMessageWorkflowConversationProjection.validSeeds(metadata) != nil
                }, by: \.messageID.sourceID)
                var candidatesBySource: [MailSourceID: [LocalMessageWorkflowCandidate]] = [:]
                var sourceBackends: [MailSourceID: ObjectIdentifier] = [:]
                var sourceFolders: [MailSourceID: Set<Folder.ID>] = [:]

                for sourceID in rulesBySource.keys.sorted(by: {
                    "\($0.accountID)\u{0}\($0.mailboxID)" < "\($1.accountID)\u{0}\($1.mailboxID)"
                }) {
                    guard let section = sourceSections.first(where: { $0.id == sourceID }),
                          !section.folders.isEmpty,
                          let backend = currentBackendsProvider().first(where: { $0.account.id == sourceID.accountID }) else {
                        continue
                    }
                    let identity = ObjectIdentifier(backend)
                    let folderIDs = Set(section.folders.map(\.id))
                    do {
                        let candidates = try await LocalMessageWorkflowConversationCache.candidates(
                            backend: backend,
                            sourceID: sourceID,
                            folders: section.folders,
                            anchors: [],
                            isCurrent: {
                                isCurrentWorkflowSnoozeReconciliation(
                                    generation: generation,
                                    sourceID: sourceID,
                                    backendIdentity: identity,
                                    folderIDs: folderIDs,
                                    sourceRevision: sourceRevision
                                )
                            }
                        )
                        guard isCurrentWorkflowSnoozeReconciliation(
                            generation: generation,
                            sourceID: sourceID,
                            backendIdentity: identity,
                            folderIDs: folderIDs,
                            sourceRevision: sourceRevision
                        ) else { continue }
                        candidatesBySource[sourceID] = candidates
                        sourceBackends[sourceID] = identity
                        sourceFolders[sourceID] = folderIDs
                    } catch {
                        if Task.isCancelled || !workflowSnoozeReconciliationCoordinator.owns(generation) { return }
                    }
                }
                guard !Task.isCancelled, workflowSnoozeReconciliationCoordinator.owns(generation) else { return }
                let readySources = candidatesBySource.keys.filter { sourceID in
                    guard let identity = sourceBackends[sourceID], let folders = sourceFolders[sourceID] else { return false }
                    return isCurrentWorkflowSnoozeReconciliation(
                        generation: generation,
                        sourceID: sourceID,
                        backendIdentity: identity,
                        folderIDs: folders,
                        sourceRevision: sourceRevision
                    )
                }
                let readyCandidates = candidatesBySource.filter { readySources.contains($0.key) }
                let readyRules = rulesBySource.filter { readySources.contains($0.key) }
                guard let transaction = LocalMessageWorkflowSnoozeTransaction.reconcilingSources(
                    candidatesBySource: readyCandidates,
                    rulesBySource: readyRules,
                    basedOn: baselineState,
                    latestState: { currentLocalMessageWorkflowState() },
                    mutation: { currentState, projection, ruleIDs in
                        let reconciled = LocalMessageWorkflowConversationMutationPolicy.reconcilingActiveSnoozes(
                            in: currentState,
                            projection: projection,
                            only: ruleIDs
                        )
                        return (state: reconciled, value: ())
                    }
                ) else { continue }
                let ownersCurrent = readySources.allSatisfy { sourceID in
                    guard let identity = sourceBackends[sourceID], let folders = sourceFolders[sourceID] else { return false }
                    return isCurrentWorkflowSnoozeReconciliation(
                        generation: generation,
                        sourceID: sourceID,
                        backendIdentity: identity,
                        folderIDs: folders,
                        sourceRevision: sourceRevision
                    )
                }
                if transaction.state != transaction.previousState, ownersCurrent {
                    localMessageWorkflowStateBinding.wrappedValue = transaction.state
                }
                guard workflowSnoozeReconciliationCoordinator.finishPass(generation: generation) else { break }
            }
        }
    }

    private func isCurrentWorkflowSnoozeReconciliation(
        generation: Int,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderIDs: Set<Folder.ID>,
        sourceRevision: Int
    ) -> Bool {
        guard !Task.isCancelled,
              workflowSnoozeReconciliationCoordinator.owns(generation),
              sourceSectionsRevision == sourceRevision,
              let section = sourceSections.first(where: { $0.id == sourceID }),
              Set(section.folders.map(\.id)) == folderIDs,
              LocalMessageWorkflowSnoozeOwnership.isCurrentBackend(
                  backendIdentity: backendIdentity,
                  sourceID: sourceID,
                  in: currentBackendsProvider()
              ) else { return false }
        return true
    }

    private func isCurrentReaderSnoozeLookup(
        generation: Int,
        sourceID: MailSourceID,
        backendIdentity: ObjectIdentifier,
        folderID: Folder.ID,
        sourceRevision: Int
    ) -> Bool {
        guard !Task.isCancelled,
              readerSnoozeRequestGeneration == generation,
              sourceSectionsRevision == sourceRevision,
              let section = sourceSections.first(where: { $0.id == sourceID }),
              section.folders.contains(where: { $0.id == folderID }),
              LocalMessageWorkflowSnoozeOwnership.isCurrentBackend(
                  backendIdentity: backendIdentity,
                  sourceID: sourceID,
                  in: currentBackendsProvider()
              ) else { return false }
        return true
    }

    private func isReaderSnoozed(_ header: MessageHeader) -> Bool {
        readerConversationProjection(for: header, sourceID: navigation.selectedSourceID).isSnoozed(
            SourceMessageID(
                sourceID: readerWorkflowSourceID(for: navigation.selectedSourceID),
                messageID: header.id
            ),
            header: header
        )
    }

    private func snoozeMenuTitle(for header: MessageHeader) -> String {
        isReaderSnoozed(header)
            ? String(localized: "Unsnooze", bundle: .module)
            : String(localized: "Snooze…", bundle: .module)
    }

    private func snoozeMenuSymbolName(for header: MessageHeader) -> String {
        isReaderSnoozed(header) ? "alarm.waves.left.and.right" : "clock"
    }

    private func readerToggleSnooze(header: MessageHeader, sourceID: MailSourceID?) {
        let messageID = SourceMessageID(
            sourceID: readerWorkflowSourceID(for: sourceID),
            messageID: header.id
        )
        let previousState = currentLocalMessageWorkflowState()
        let candidate = LocalMessageWorkflowCandidate(sourceID: messageID.sourceID, header: header)
        let projection = readerConversationProjection(for: header, sourceID: sourceID, state: previousState)
        if projection.isSnoozed(messageID, header: header) {
            localMessageWorkflowStateBinding.wrappedValue =
                LocalMessageWorkflowConversationMutationPolicy.clearingSnooze(
                    [candidate],
                    projection: projection,
                    in: previousState
                )
            pushReaderWorkflowUndo(
                description: String(localized: "Unsnoozed", bundle: .module),
                previousState: previousState
            )
        } else {
            pendingReaderSnoozeTarget = DetachedReaderActionTarget(header: header, sourceID: sourceID)
        }
    }

    private func readerSnooze(header: MessageHeader, sourceID: MailSourceID?, until wakeAt: Date) {
        let resolvedSourceID = readerWorkflowSourceID(for: sourceID)
        guard let section = sourceSections.first(where: { $0.id == resolvedSourceID }),
              let backend = currentBackendsProvider().first(where: { $0.account.id == resolvedSourceID.accountID }),
              section.folders.contains(where: { $0.id == header.folderID }) else {
            rootStatus = MailRootStatus(
                message: LocalMessageWorkflowConversationCacheError.sourceUnavailable.errorDescription ?? ""
            )
            return
        }

        readerSnoozeLookupTask?.cancel()
        readerSnoozeRequestGeneration += 1
        let generation = readerSnoozeRequestGeneration
        let expectedRevision = sourceSectionsRevision
        let expectedBackendIdentity = ObjectIdentifier(backend)
        let expectedState = currentLocalMessageWorkflowState()
        let candidate = LocalMessageWorkflowCandidate(sourceID: resolvedSourceID, header: header)
        readerSnoozeLookupTask = Task { @MainActor in
            do {
                let candidates = try await LocalMessageWorkflowConversationCache.candidates(
                    backend: backend,
                    sourceID: resolvedSourceID,
                    folders: section.folders,
                    anchors: [header],
                    isCurrent: {
                        isCurrentReaderSnoozeLookup(
                            generation: generation,
                            sourceID: resolvedSourceID,
                            backendIdentity: expectedBackendIdentity,
                            folderID: header.folderID,
                            sourceRevision: expectedRevision
                        )
                    }
                )
                guard isCurrentReaderSnoozeLookup(
                    generation: generation,
                    sourceID: resolvedSourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: header.folderID,
                    sourceRevision: expectedRevision
                ) else { return }

                guard let transaction = LocalMessageWorkflowSnoozeTransaction.applying(
                    candidates: candidates,
                    affectedCandidates: [candidate],
                    basedOn: expectedState,
                    latestState: { currentLocalMessageWorkflowState() },
                    mutation: { state, projection in
                        let result = LocalMessageWorkflowConversationMutationPolicy.snoozing(
                            [candidate], until: wakeAt, projection: projection, in: state
                        )
                        return (state: result.state, value: result)
                    }
                ) else {
                    readerSnoozeLookupTask = nil
                    rootStatus = MailRootStatus(
                        message: LocalMessageWorkflowConversationCacheError.workflowChanged.errorDescription ?? "",
                        tone: .warning
                    )
                    return
                }
                guard isCurrentReaderSnoozeLookup(
                    generation: generation,
                    sourceID: resolvedSourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: header.folderID,
                    sourceRevision: expectedRevision
                ) else { return }
                let result = transaction.value
                readerSnoozeLookupTask = nil
                localMessageWorkflowStateBinding.wrappedValue = result.state
                pushReaderWorkflowUndo(
                    description: String(localized: "Snoozed", bundle: .module),
                    previousState: transaction.previousState
                )
                if !result.limitedMessageIDs.isEmpty {
                    rootStatus = MailRootStatus(
                        message: WorkflowUndoText.snoozedWithoutConversation(1),
                        tone: .info
                    )
                }
            } catch {
                guard isCurrentReaderSnoozeLookup(
                    generation: generation,
                    sourceID: resolvedSourceID,
                    backendIdentity: expectedBackendIdentity,
                    folderID: header.folderID,
                    sourceRevision: expectedRevision
                ) else { return }
                readerSnoozeLookupTask = nil
                if !(error is CancellationError) {
                    let message = (error as? LocalMessageWorkflowConversationCacheError)?.localizedDescription
                        ?? String(localized: "Couldn't snooze the message.", bundle: .module).explained(by: error)
                    rootStatus = MailRootStatus(message: message, tone: .warning)
                }
            }
        }
    }

    private func readerToggleDone(header: MessageHeader, sourceID: MailSourceID?) {
        let messageID = SourceMessageID(
            sourceID: readerWorkflowSourceID(for: sourceID),
            messageID: header.id
        )
        let previousState = localMessageWorkflowStateBinding.wrappedValue
        let lookup = readerWorkflowLookup()
        if lookup.isDone(messageID) {
            localMessageWorkflowStateBinding.wrappedValue =
                LocalMessageWorkflowStatePolicy.clearingDone([messageID], in: previousState)
            pushReaderWorkflowUndo(
                description: String(localized: "Marked Not Done", bundle: .module),
                previousState: previousState
            )
        } else {
            localMessageWorkflowStateBinding.wrappedValue =
                LocalMessageWorkflowStatePolicy.markingDone([messageID], in: previousState)
            pushReaderWorkflowUndo(
                description: String(localized: "Marked Done", bundle: .module),
                previousState: previousState
            )
        }
    }

    private func pushReaderWorkflowUndo(
        description: String,
        previousState: LocalMessageWorkflowState
    ) {
        undoQueue.push(UndoableMutation(description: description) {
            await MainActor.run {
                localMessageWorkflowStateBinding.wrappedValue = previousState
            }
        })
    }

    /// Toggles the per-message "keep offline" pin (#268) for a reader action.
    /// Pinning triggers a best-effort body fetch so the cached copy is more
    /// likely to exist before the retention sweep consults the pin.
    private func toggleReaderKeepOffline(header: MessageHeader, sourceID: MailSourceID?) {
        _ = ReaderOfflineRetention.handle(
            .init(command: .downloadOffline, header: header, sourceID: readerWorkflowSourceID(for: sourceID)),
            backend: backend(for: sourceID)
        )
    }

    private func confirmReaderBlockSender(target: DetachedReaderActionTarget, afterGrant: Bool) async {
        guard canStartCommandMutation() else {
            rootStatus = MailRootStatus(message: String(
                localized: "Another mail action is still running. Wait for it to finish and try again.",
                bundle: .module
            ))
            return
        }
        pendingReaderBlockSenderTarget = nil
        guard prepareDetachedCommandContext(
            .init(command: .blockSender, header: target.header, sourceID: target.sourceID),
            isBlockSenderConfirmed: true
        ), canStartCommandMutation() else { return }
        let request = startCommandMutationRequest(sourceFolderID: target.header.folderID)
        defer { finishCommandMutation(request) }
        do {
            if let sourceID = target.sourceID {
                try await backend(for: sourceID).blockSender(email: target.header.from.email, sourceID: sourceID)
            } else {
                try await selectedBackend.blockSender(email: target.header.from.email)
            }
            guard canApplyCommandMutationResponse(request) else { return }
            // Blocked messages are treated like junk: drop the header from the
            // visible list and refresh so the sender's mail disappears (#262).
            navigation.removeHeaders(ids: [target.header.id])
            confirmReaderRemoval(target.header, sourceID: request.sourceID)
            await loadFolders()
        } catch {
            guard canApplyCommandMutationResponse(request) else { return }
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                readerBlockSenderRetryTarget = target
                readerBlockSenderPermission = requirement
            }
            rootStatus = MessageCommandPresentation.mutationErrorStatus(for: error)
        }
    }

    /// macOS-only .eml export from the reader overflow menu / detached window:
    /// loads the raw RFC 822 bytes and hands them to the save panel.
    private func saveMessageAsEML(_ header: MessageHeader, sourceID: MailSourceID?) {
        #if canImport(AppKit)
        Task {
            do {
                let resolvedSourceID = sourceID ?? navigation.selectedSourceID
                let backend = backend(for: resolvedSourceID)
                let rawMessageData: Data
                if let resolvedSourceID {
                    rawMessageData = try await backend.rawMessageData(
                        for: header.id,
                        sourceID: resolvedSourceID
                    )
                } else {
                    rawMessageData = try await backend.rawMessageData(for: header.id)
                }
                _ = try MessageEMLExport.presentSavePanel(
                    header: header,
                    rawMessageData: rawMessageData
                )
            } catch {
                rootStatus = MessageCommandPresentation.mutationErrorStatus(for: error)
            }
        }
        #endif
    }

    private func applyUnreadCountChange(
        folderID: Folder.ID,
        sourceID: MailSourceID? = nil,
        delta: Int
    ) {
        var didChange = false
        let appliesToSelectedFolders: Bool = if let sourceID {
            sourceID == navigation.selectedSourceID || sourceID.accountID == selectedBackend.account.id
        } else {
            true
        }
        if appliesToSelectedFolders {
            let nextFolders = unreadCountReconciler.apply(folderID: folderID, delta: delta, to: folders)
            if nextFolders != folders {
                folders = nextFolders
                didChange = true
            }
        }
        let targetSourceID = UnreadCountReconciler.targetSourceID(
            folderID: folderID,
            sourceID: sourceID,
            selectedSourceID: navigation.selectedSourceID,
            sections: sourceSections
        )
        if let targetSourceID, let index = sourceSections.firstIndex(where: { $0.id == targetSourceID }) {
            let section = sourceSections[index]
            let updatedSectionFolders = unreadCountReconciler.apply(
                folderID: folderID,
                delta: delta,
                to: section.folders
            )
            if updatedSectionFolders != section.folders {
                sourceSections[index] = MailSourceSection(
                    id: section.id,
                    account: section.account,
                    mailbox: section.mailbox,
                    folders: updatedSectionFolders,
                    loadError: section.loadError
                )
                didChange = true
            }
        }
        if didChange {
            updateUnreadBadge()
        }
    }

    private func selectMailProfile(_ profileID: MailProfile.ID) {
        activeProfileID = MailProfileSelectionPolicy.selectedProfileID(profileID, profiles: profiles)
        applyActiveProfileSelection()
    }

    private func applyActiveProfileSelection() {
        let visibleSections = visibleSourceSections
        navigation.reconcileReaderSources(Set(visibleSections.map(\.id)))
        if let selectedSourceID = navigation.selectedSourceID,
           let selected = visibleSections.first(where: { $0.id == selectedSourceID }) {
            applySelectedSourceSection(selected)
            return
        }
        if navigation.isMailboxIndependentDestinationSelected {
            folders = []
            folderLoadError = nil
            mailboxes = visibleSections.map(\.mailbox)
            activeMailboxID = nil
            return
        }
        let inboxSections = visibleSections.filter { $0.folders.contains { $0.role == .inbox } }
        if inboxSections.count > 1 {
            navigation.selectUnifiedInbox()
            folders = []
            folderLoadError = nil
            mailboxes = visibleSections.map(\.mailbox)
            activeMailboxID = nil
            return
        }
        guard let fallback = preferredDefaultSection(in: inboxSections)
            ?? preferredDefaultSection(in: visibleSections)
            ?? inboxSections.first
            ?? visibleSections.first
        else {
            folders = []
            folderLoadError = nil
            mailboxes = []
            activeMailboxID = nil
            navigation.resetForMailboxSwitch()
            return
        }
        let selectedFolderID = FolderSelectionPolicy.selectedFolderID(
            afterLoading: visibleFolders(fallback.folders, sourceID: fallback.id),
            currentID: nil
        )
        navigation.resetForMailboxSwitch()
        navigation.selectedSourceID = fallback.id
        navigation.selectedFolderID = selectedFolderID
        navigation.selectedMessageID = nil
        navigation.currentFolderHeaders = []
        navigation.endSelection()
        applySelectedSourceSection(fallback)
    }

    private func retryRootStatusAction() async {
        switch MailRootStatusRetryAction.next(
            mailboxSwitchRetryID: mailboxSwitchRetryID,
            shouldRetryMailboxLoad: shouldRetryMailboxLoad,
            shouldRetryFolderLoad: shouldRetryFolderLoad,
            isUnifiedInbox: navigation.isUnifiedInboxSelected
        ) {
        case .refreshSelectedFolder:
            await refreshSelectedFolder()
        case .refreshVisibleMail:
            await refreshVisibleMail()
        case .loadFolders:
            clearRootStatus()
            await loadFolders()
        case .loadMailboxes:
            let shouldRetryAllSourceSections = shouldRetrySourceSections
            clearRootStatus()
            if shouldRetryAllSourceSections {
                await loadSourceSections(supersedingActiveLoads: true)
            } else {
                await loadMailboxes()
            }
        case .switchMailbox(let mailboxSwitchRetryID):
            await switchMailbox(to: mailboxSwitchRetryID)
        }
    }

    private func clearRootStatus() {
        rootStatus = nil
        mailboxSwitchRetryID = nil
        shouldRetryMailboxLoad = false
        shouldRetrySourceSections = false
        shouldRetryFolderLoad = false
    }

    private func applyComposeCompletionFeedback(_ feedback: ComposeCompletionFeedback?) {
        switch feedback {
        case .topStatus(let status):
            clearEphemeralToast()
            rootStatus = status
        case .toastAndTopStatus(let status):
            rootStatus = status
            toastState.show(
                MailRootEphemeralToast(message: status.message, tone: status.tone),
                for: MailRootToastState.warningDismissDelay
            )
        case .toast(let message, let tone):
            presentEphemeralToast(MailRootEphemeralToast(message: message, tone: tone))
        case nil:
            break
        }
    }

    /// A Move chosen from the pushed reader's sheet has no optimistic path of
    /// its own: drop the message, advance or pop per the after-archive policy,
    /// and confirm with a toast the reader hosts above its bottom bar.
    private func finishMoveFromCompactReader(ids: [String], destination: Folder) {
        guard let shown = compactReaderHeader, ids.contains(shown.id) else { return }
        navigation.removeHeaders(ids: Set(ids))
        if let sourceID = navigation.selectedSourceID {
            navigation.unifiedInboxChange.send(.init(
                origin: .source(sourceID), folderID: shown.folderID, removed: Set(ids)
            ))
        }
        settleCompactReaderAfterRemoval(of: Set(ids), selection: navigation.selectedMessageID)
        presentEphemeralToast(MailRootEphemeralToast(
            message: String(localized: "Moved to \(destination.name)", bundle: .module),
            tone: .success
        ))
        navigation.requestReload()
        Task { await loadFolders() }
    }

    private func presentEphemeralToast(_ toast: MailRootEphemeralToast) {
        toastState.show(toast)
    }

    private func clearEphemeralToast() {
        toastState.dismiss()
    }

    /// Apply persisted avatar preferences to the shared resolver on
    /// launch. External sources default off per ADR-0006.
    private func bootstrapAvatarPreferences() async {
        await AvatarResolver.shared.updatePreferences(
            AvatarPreferencesBootstrap.preferences()
        )
    }

    /// Asks for permission to notify, once, when something needs it: new mail
    /// when its notifications are on, or a reminder the person sets.
    /// - Parameter isWanted: Whether there is anything to notify about.
    private func requestNotificationPermission(isWanted: Bool) async {
        await notificationCenter.currentAuthorizationStatus()
        let hasRealAccounts = backends.contains {
            $0.account.backendIdentifier != BrevAccount.demoBackendIdentifier
        }
        let isMockMode = ProcessInfo.processInfo.environment["BREV_USE_MOCK"] == "1"
            || ProcessInfo.processInfo.environment["BREV_ISOLATED_MOCK"] == "1"
        guard NotificationPermissionPromptPolicy.shouldRequestAuthorization(
            notificationsEnabled: isWanted,
            authorizationStatus: notificationCenter.authorizationStatus,
            hasRealAccounts: hasRealAccounts,
            isMockMode: isMockMode,
            hasPromptedThisSession: hasPromptedNotificationAuthorization
        ) else { return }
        hasPromptedNotificationAuthorization = true
        _ = await notificationCenter.requestAuthorization()
    }

    /// Register the notification delegate, install the new-mail
    /// category, and wire the action closures to the primary backend.
    /// Re-runs on view recreation but the delegate identity is stable
    /// (held in `@State`).
    ///
    /// If the app delegate installed a `BrevNotificationDelegate` at
    /// launch (to reduce the early-notification delivery window), this
    /// method reuses that instance instead of replacing it.
    private func setupNotifications() async {
        // Prefer a delegate the app shell registered at launch; fall back to
        // the view-owned @State instance so the view is fully self-contained.
        // The canUseSystemNotificationCenterInCurrentProcess guard is required
        // before any call to UNUserNotificationCenter.current() — the SPM test
        // runner crashes otherwise (bundleProxyForCurrentProcess is nil).
        let activeDelegate: BrevNotificationDelegate
        if BrevLocalNotificationCenter.canUseSystemNotificationCenterInCurrentProcess,
           let existing = UNUserNotificationCenter.current().delegate as? BrevNotificationDelegate {
            activeDelegate = existing
        } else {
            activeDelegate = notificationDelegate
            if BrevLocalNotificationCenter.canUseSystemNotificationCenterInCurrentProcess {
                UNUserNotificationCenter.current().delegate = activeDelegate
            }
        }

        notificationCenter.setupNotificationCategories()
        await requestNotificationPermission(isWanted: NotificationSettings.load().notificationsEnabled)
        await notificationCenter.cancelInactiveFollowUpReminders(
            settingsProvider: { settingsStore.followUpSettings() }
        )

        activeDelegate.onOpen = { route in
            Task { @MainActor in
                openNotificationRoute(route)
            }
        }
        let executor = notificationActionExecutor ?? NotificationActionExecutor(
            backendsProvider: { backends }
        )
        if activeDelegate.onMarkRead == nil {
            activeDelegate.onMarkRead = { route in
                _ = await executor.markRead(route: route)
            }
        }
        if activeDelegate.onArchive == nil {
            activeDelegate.onArchive = { route in
                _ = await executor.archive(route: route)
            }
        }
        activeDelegate.onReply = { route, userText in
            await sendInlineNotificationReply(userText, route: route)
        }
    }

    private static func archiveFolder(for backend: any MailBackend) async -> Folder? {
        let folders: [Folder]
        do {
            folders = try await backend.folders()
        } catch {
            return nil
        }
        return MailArchiveFolderPolicy.resolve(in: folders, capabilities: backend.capabilities)
    }

    /// The connected backend for `accountID`, or nil when that account is not
    /// currently connected. Deliberately has NO fallback to the active backend:
    /// notification actions must never act on a different account than the one
    /// the notification targeted.
    private func connectedBackend(forAccountID accountID: String) -> (any MailBackend)? {
        backends.first { $0.account.id == accountID }
    }

    private func sendQuickReply(
        _ userText: String,
        reply: MailRootReplyTarget,
        backend replyBackend: any MailBackend
    ) async -> NotificationInlineReplyOutcome {
        let sourceID = reply.routing.sendingSourceID
        guard replyBackend.quickReplySenders != nil else {
            return .failed(draftWasSaved: false)
        }

        // A draft save still running for this reply makes the server copy that
        // the send must replace.
        await quickReplyDraft.waitForDraftSave(of: reply.draftID)
        guard let store = try? quickReplyDraftStore(for: reply, accountID: replyBackend.account.id) else {
            return .failed(draftWasSaved: false)
        }
        let identity = await quickReplyDraft.draftIdentityForSend(of: reply.draftID, in: store)
        guard var draft = quickReplyDraftValue(
            id: identity.id, userText: userText, reply: reply, backend: replyBackend
        ) else {
            return .failed(draftWasSaved: false)
        }
        // A resend replaces the draft a failed send left, through its server copy.
        draft.remoteID = identity.remoteID

        let outcome = await NotificationInlineReplyPipeline.deliver(
            draft: draft, accountID: replyBackend.account.id,
            // A failed send leaves this draft; closing the window then updates
            // it instead of saving the text a second time.
            save: { draft in
                try await quickReplyDraft.saveForSend(draft, text: userText, for: reply.draftID, in: store) { id in
                    guard let draft = quickReplyDraftValue(
                        id: id, userText: userText, reply: reply, backend: replyBackend
                    ) else { throw MailBackendError.notConnected }
                    return draft
                }
            },
            send: { draft in
                guard let senders = replyBackend.quickReplySenders, reply.canSend(draft, with: senders) else {
                    throw DraftValidationError.senderUnavailable
                }
                if let sourceID {
                    return try await replyBackend.send(draft: draft, sourceID: sourceID)
                } else {
                    return try await replyBackend.send(draft: draft)
                }
            }
        )
        if outcome == .sent { quickReplyDraft.forgetSavedDraft(for: reply.draftID) }
        return outcome
    }

    /// The plain-text reply draft the quick-reply bar sends or saves.
    private func quickReplyDraftValue(
        id: String,
        userText: String,
        reply: MailRootReplyTarget,
        backend replyBackend: any MailBackend
    ) -> Draft? {
        let securityDefaults = (composeSecurityDefaultsProvider?(replyBackend.account) ?? .disabled)
            .gated(by: replyBackend.extendedCapabilities)
        let securityMode = OutboundMessageSecurityMode(
            signing: securityDefaults.shouldSignByDefault,
            encrypting: securityDefaults.shouldEncryptByDefault
        )
        let signatureBody = signatureContextProvider?(replyBackend.account).selectedSignature?.body
        return reply.draft(id: id, userText: userText, signatureBody: signatureBody, securityMode: securityMode)
    }

    #if os(macOS)
    /// Saves text typed in the quick-reply bar as drafts when the main window
    /// closes or Brev quits; the bar keeps it only in memory. A pending undo-send
    /// countdown is stopped and its text saved instead of sent.
    /// - Returns: `false`, so quitting after the window closed asks again and
    ///   retries a reply whose save failed. Saved replies are not saved twice.
    private func saveQuickRepliesForTeardown() -> Bool {
        saveQuickReplies(isTeardown: true)
        return false
    }
    #endif

    /// The composer that got a quick reply's text saved its own copy, sent it
    /// or deleted it, so the draft saved for that quick reply can go.
    private func discardMovedQuickReply(ofComposer presentationID: Int) {
        quickReplyDraft.discardMovedDraft(
            ofComposer: presentationID, tracker: .shared, store: quickReplyDraftStore(for:accountID:)
        )
    }

    /// Saves every quick reply not yet in Drafts under its own draft ID.
    private func saveQuickReplies(isTeardown: Bool) {
        quickReplyDraft.saveUnsavedReplies(
            isTeardown: isTeardown, tracker: .shared, store: quickReplyDraftStore(for:accountID:)
        ) { pending in
            guard var draft = try quickReplyDraftValue(
                id: pending.draftID, userText: pending.text, reply: pending.target,
                backend: quickReplyBackend(for: pending.target, accountID: pending.accountID)
            ) else { throw MailBackendError.notConnected }
            // IMAP and Gmail replace a draft through its server copy; without
            // it the save adds a second draft next to the failed send's one.
            draft.remoteID = pending.remoteID
            return draft
        }
    }

    /// The connected account a quick reply is sent from and saved in.
    private func quickReplyBackend(for reply: MailRootReplyTarget, accountID: String?) throws -> any MailBackend {
        let accountID = accountID ?? reply.routing.sendingSourceID?.accountID ?? selectedBackend.account.id
        guard let backend = connectedBackend(forAccountID: accountID) else { throw MailBackendError.notConnected }
        return backend
    }

    private func quickReplyDraftStore(for reply: MailRootReplyTarget, accountID: String?) throws -> QuickReplyDraftStore {
        try QuickReplyDraftStore(
            backend: quickReplyBackend(for: reply, accountID: accountID),
            sourceID: reply.routing.sendingSourceID
        )
    }

    /// Persist and send the text entered directly in a new-mail notification.
    ///
    /// Header resolution is cache-only: the refresh that posted the
    /// notification has already warmed the provider's header cache, and a miss
    /// must fail closed instead of guessing the sender or threading metadata.
    private func sendInlineNotificationReply(
        _ userText: String,
        route: NotificationMailRoute
    ) async {
        guard let routeBackend = connectedBackend(forAccountID: route.accountID) else {
            await notificationCenter.postReplyFailureNotification(
                route: route,
                draftWasSaved: false
            )
            return
        }

        guard routeBackend.capabilities.contains(.smtpOAuth),
              routeBackend.extendedCapabilities.contains(.cachedMessageHeaders)
        else {
            await notificationCenter.postReplyFailureNotification(
                route: route,
                draftWasSaved: false
            )
            return
        }

        let sourceID: MailSourceID?
        if let routedSourceID = route.sourceID {
            guard routedSourceID.accountID == route.accountID else {
                await notificationCenter.postReplyFailureNotification(
                    route: route,
                    draftWasSaved: false
                )
                return
            }
            sourceID = routedSourceID
        } else {
            sourceID = nil
        }

        let header = await routeBackend
            .extensionService(CachedMessageHeaderProviding.self)?
            .cachedMessageHeader(
                messageID: route.messageID,
                folderID: route.folderID
            )
        let securityDefaults = (composeSecurityDefaultsProvider?(routeBackend.account) ?? .disabled)
            .gated(by: routeBackend.extendedCapabilities)
        let securityMode = OutboundMessageSecurityMode(
            signing: securityDefaults.shouldSignByDefault,
            encrypting: securityDefaults.shouldEncryptByDefault
        )
        let signatureBody = signatureContextProvider?(routeBackend.account)
            .selectedSignature?.body

        guard let header,
              var draft = NotificationInlineReplyComposer.draft(
                  id: UUID().uuidString,
                  userText: userText,
                  header: header,
                  accountEmail: routeBackend.account.emailAddress,
                  signatureBody: signatureBody,
                  securityMode: securityMode
              )
        else {
            await notificationCenter.postReplyFailureNotification(
                route: route,
                draftWasSaved: false
            )
            return
        }
        draft.identityID = await routeBackend.fallbackIdentityID()

        let outcome = await NotificationInlineReplyPipeline.deliver(
            draft: draft, accountID: routeBackend.account.id,
            save: { draft in
                if let sourceID {
                    return try await routeBackend.save(draft: draft, sourceID: sourceID)
                }
                return try await routeBackend.save(draft: draft)
            },
            send: { draft in
                if let sourceID {
                    return try await routeBackend.send(draft: draft, sourceID: sourceID)
                } else {
                    return try await routeBackend.send(draft: draft)
                }
            }
        )
        if case .failed(let draftWasSaved, let reason) = outcome {
            await notificationCenter.postReplyFailureNotification(
                route: route,
                draftWasSaved: draftWasSaved,
                reason: reason
            )
        }
    }

    private func openNotificationRoute(_ route: NotificationMailRoute) {
        let matchingSection = visibleSourceSections.first { section in
            section.account.id == route.accountID
                && section.folders.contains { $0.id == route.folderID }
        }
        let routeFolders: [Folder]
        if let matchingSection {
            routeFolders = matchingSection.folders
        } else if selectedBackend.account.id == route.accountID {
            routeFolders = folders
        } else {
            routeFolders = []
        }

        let visibleHeaders = notificationRouteVisibleHeaders(
            route: route,
            matchingSection: matchingSection
        )
        let decision = NotificationRoutingPolicy.navigationDecision(
            for: route,
            folders: routeFolders,
            visibleHeaders: visibleHeaders
        )
        navigation.endSelection()
        navigation.searchText = ""
        navigation.presentedSheet = nil
        switch decision {
        case .message(let folderID, let messageID):
            if let matchingSection {
                navigation.selectFolder(folderID, in: matchingSection.id)
            } else {
                navigation.selectFolder(folderID, in: nil)
                navigation.currentFolderHeaders = []
            }
            navigation.selectedMessageID = messageID
        case .folder(let folderID):
            if let matchingSection {
                navigation.selectFolder(folderID, in: matchingSection.id)
            } else {
                navigation.selectFolder(folderID, in: nil)
                navigation.selectedMessageID = nil
                navigation.currentFolderHeaders = []
            }
        case .unifiedInbox:
            navigation.selectUnifiedInbox()
        }
    }

    private func notificationRouteVisibleHeaders(
        route: NotificationMailRoute,
        matchingSection: MailSourceSection?
    ) -> [MessageHeader] {
        if let matchingSection {
            guard navigation.selectedSourceID == matchingSection.id,
                  navigation.selectedFolderID == route.folderID
            else { return [] }
            return navigation.currentFolderHeaders
        }

        guard navigation.selectedSourceID == nil,
              selectedBackend.account.id == route.accountID,
              navigation.selectedFolderID == route.folderID
        else { return [] }
        return navigation.currentFolderHeaders
    }

    private func toggleStar(for header: MessageHeader) async {
        guard canStartCommandMutation() else { return }
        let newValue = !header.isFlagged
        let originalValue = header.isFlagged
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        let capturedMessageIDs = [header.id]
        let capturedBackend = selectedBackend
        let capturedSourceID = navigation.selectedSourceID
        clearRootStatus()
        navigation.updateHeader(id: header.id) { $0.isFlagged = newValue }
        do {
            try await setFlagged(newValue, for: [header.id])
            let description = MailFlagUndo.description(.flagged, value: newValue)
            undoQueue.push(UndoableMutation(description: description) {
                if let sourceID = capturedSourceID {
                    try await capturedBackend.setFlagged(
                        originalValue,
                        for: capturedMessageIDs,
                        sourceID: sourceID
                    )
                } else {
                    try await capturedBackend.setFlagged(originalValue, for: capturedMessageIDs)
                }
            }, lease: undoLease)
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            if let capturedSourceID {
                var updated = header
                updated.isFlagged = newValue
                navigation.unifiedInboxChange.send(.init(
                    origin: .source(capturedSourceID), folderID: header.folderID, updated: [header.id: updated]
                ))
            }
            navigation.requestReloadIfVisibleFolderChanged(MessageCommandRefreshPolicy.updated(header))
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private func toggleRead(for header: MessageHeader) async {
        guard canStartCommandMutation() else { return }
        let newValue = !header.isRead
        let originalValue = header.isRead
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        let capturedMessageIDs = [header.id]
        let capturedBackend = selectedBackend
        let capturedSourceID = navigation.selectedSourceID
        clearRootStatus()
        navigation.updateHeader(id: header.id) { $0.isRead = newValue }
        navigation.recordLocalReadChange(
            folderID: header.folderID,
            sourceID: capturedSourceID,
            messageIDs: [header.id],
            isRead: newValue,
            unreadDelta: 0
        )
        do {
            try await setRead(newValue, for: [header.id])
            let description = MailFlagUndo.description(.read, value: newValue)
            undoQueue.push(UndoableMutation(description: description) {
                if let sourceID = capturedSourceID {
                    try await capturedBackend.setRead(
                        originalValue,
                        for: capturedMessageIDs,
                        sourceID: sourceID
                    )
                } else {
                    try await capturedBackend.setRead(originalValue, for: capturedMessageIDs)
                }
            }, lease: undoLease)
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            navigation.requestReloadIfVisibleFolderChanged(MessageCommandRefreshPolicy.updated(header))
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private func confirmReaderRemoval(_ header: MessageHeader, sourceID: MailSourceID?) {
        if let sourceID {
            navigation.unifiedInboxChange.send(.init(
                origin: .source(sourceID), folderID: header.folderID, removed: [header.id]
            ))
        }
        navigation.requestReloadIfVisibleFolderChanged(MessageCommandRefreshPolicy.removed(header))
    }

    /// Says why a draft that exists only on this device cannot be moved, archived or reported.
    private func blocksFiling(_ header: MessageHeader) -> Bool {
        guard let message = MailFilingPolicy.blockedMessage(for: [header]) else { return false }
        rootStatus = MailRootStatus(message: message)
        return true
    }

    private func archive(header: MessageHeader) async {
        guard canStartCommandMutation(), !blocksFiling(header),
              let archive = folder(role: .archive), header.folderID != archive.id else { return }
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        // Capture original folder for undo before mutating navigation state.
        let originalFolder = folders.first { $0.id == header.folderID }
            ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
        clearRootStatus()
        navigation.removeHeaders(ids: [header.id])
        let selectionAfterRemoval = navigation.selectedMessageID
        do {
            let receipt = try await moveWithUndo(messageIDs: [header.id], from: originalFolder, to: archive)
            settleCompactReaderAfterRemoval(of: [header.id], selection: selectionAfterRemoval)
            undoQueue.registerMoves([receipt], description: String(localized: "Archived", bundle: .module), lease: undoLease)
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            confirmReaderRemoval(header, sourceID: request.sourceID)
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private func move(header: MessageHeader, to destination: Folder) async {
        guard header.folderID != destination.id, canStartCommandMutation(), !blocksFiling(header) else { return }
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        let originalFolder = folders.first { $0.id == header.folderID }
            ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
        clearRootStatus()
        navigation.removeHeaders(ids: [header.id])
        let selectionAfterRemoval = navigation.selectedMessageID
        do {
            let receipt = try await moveWithUndo(messageIDs: [header.id], from: originalFolder, to: destination)
            if !CoreSpotlightIndexer.isFolderIndexable(destination) {
                removeFromSpotlight(
                    accountID: selectedBackend.account.id,
                    folderID: header.folderID,
                    messageIDs: [header.id]
                )
            }
            settleCompactReaderAfterRemoval(of: [header.id], selection: selectionAfterRemoval)
            undoQueue.registerMoves(
                [receipt],
                description: String(localized: "Moved to \(destination.name)", bundle: .module),
                lease: undoLease
            )
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            confirmReaderRemoval(header, sourceID: request.sourceID)
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private func setJunk(_ isJunk: Bool, for header: MessageHeader) async {
        guard canStartCommandMutation(), !blocksFiling(header) else { return }
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        let capturedBackend = selectedBackend
        let capturedSourceID = navigation.selectedSourceID
        clearRootStatus()
        navigation.removeHeaders(ids: [header.id])
        let selectionAfterRemoval = navigation.selectedMessageID
        do {
            let source: MailSourceID
            if let capturedSourceID {
                source = capturedSourceID
            } else {
                source = try await capturedBackend.sourceID(for: capturedBackend.currentMailbox())
            }
            let action = try await MailJunkUndo.perform(isJunk, header: header, folders: folders,
                                                        sourceID: source, backend: capturedBackend, lease: undoLease)
            if isJunk {
                removeFromSpotlight(
                    accountID: capturedBackend.account.id,
                    folderID: header.folderID,
                    messageIDs: [header.id]
                )
            }
            settleCompactReaderAfterRemoval(of: [header.id], selection: selectionAfterRemoval)
            undoQueue.registerBatch([action], description: MailJunkUndo.description(isJunk), lease: undoLease)
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            confirmReaderRemoval(header, sourceID: request.sourceID)
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private var isReaderBlockSenderAlertPresented: Binding<Bool> {
        Binding(
            get: { pendingReaderBlockSenderTarget != nil },
            set: { isPresented in
                if !isPresented { pendingReaderBlockSenderTarget = nil }
            }
        )
    }

    private var isPermanentDeleteAlertPresented: Binding<Bool> {
        Binding(
            get: { pendingPermanentDeleteTarget != nil },
            set: { isPresented in
                if !isPresented { pendingPermanentDeleteTarget = nil }
            }
        )
    }

    private func trash(header: MessageHeader, confirmedPermanent: Bool = false) async {
        guard canStartCommandMutation() else { return }
        let originalFolder = folders.first { $0.id == header.folderID }
            ?? Folder(id: header.folderID, name: header.folderID, role: .custom)
        // Permanent deletes (no Trash on the source, already inside Trash, or a
        // draft that exists only on this device) require prior confirmation.
        if !confirmedPermanent,
           MailUndoableDelete.isPermanentDelete(of: header, from: originalFolder.id, folders: folders) {
            pendingPermanentDeleteTarget = DetachedReaderActionTarget(header: header, sourceID: navigation.selectedSourceID)
            return
        }
        let request = startCommandMutationRequest(sourceFolderID: header.folderID)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        // Capture the original folder so we can move back on undo.
        // If the message is already in Trash, a permanent delete is implied
        // and we don't offer undo (the backend's `delete` is irreversible).
        let capturedBackend = selectedBackend
        let capturedSourceID = navigation.selectedSourceID
        clearRootStatus()
        navigation.removeHeaders(ids: [header.id])
        let selectionAfterRemoval = navigation.selectedMessageID
        switch MessageDeletionOperation.operation(for: header) {
        case .delete(let messageIDs):
            do {
                let source: MailSourceID
                if let capturedSourceID {
                    source = capturedSourceID
                } else {
                    source = try await capturedBackend.sourceID(for: capturedBackend.currentMailbox())
                }
                let receipt = try await MailUndoableDelete.perform(
                    messageIDs: messageIDs, from: originalFolder, folders: folders, sourceID: source, backend: capturedBackend
                )
                removeFromSpotlight(
                    accountID: capturedBackend.account.id,
                    folderID: header.folderID,
                    messageIDs: messageIDs
                )
                settleCompactReaderAfterRemoval(of: [header.id], selection: selectionAfterRemoval)
                undoQueue.registerMoves([receipt], description: String(localized: "Deleted", bundle: .module), lease: undoLease)
                guard canApplyCommandMutationResponse(request) else {
                    finishCommandMutation(request)
                    return
                }
                confirmReaderRemoval(header, sourceID: request.sourceID)
                await loadFolders()
                finishCommandMutation(request)
            } catch {
                guard canApplyCommandMutationResponse(request) else {
                    finishCommandMutation(request)
                    return
                }
                handleCommandMutationFailure(error, rollback: rollback)
                finishCommandMutation(request)
            }
        }
    }

    /// Returns whether the refresh ran and succeeded — `nil` when the
    /// attempt never reached the backend (blocked or superseded), so the
    /// periodic scheduler's failure backoff only records real outcomes.
    @discardableResult
    private func refreshSelectedFolder() async -> Bool? {
        guard canStartRefresh(),
              let selectedFolder else { return nil }
        let request = startRefreshRequest(folderID: selectedFolder.id, mailboxID: activeMailboxID)
        clearRootStatus()
        do {
            try await refresh(folder: selectedFolder)
            guard canApplyRefreshResponse(request) else {
                finishRefresh(request)
                return nil
            }
            navigation.requestReload()
            await loadFolders()
            finishRefresh(request)
            return true
        } catch {
            guard canApplyRefreshResponse(request) else {
                finishRefresh(request)
                return nil
            }
            await observeImportSyncHealth()
            if selectedBackend.extensionService(MailboxAvailabilityProviding.self)?.retryAvailableAt == nil {
                rootStatus = MailRefreshPresentation.refreshErrorStatus(for: error)
            }
            finishRefresh(request)
            return false
        }
    }

    @discardableResult
    private func refreshVisibleMail() async -> Bool? {
        switch visibleRefreshTarget {
        case .selectedFolder:
            return await refreshSelectedFolder()
        case .unifiedInbox:
            return await refreshUnifiedInbox()
        case nil:
            return nil
        }
    }

    @discardableResult
    private func refreshUnifiedInbox() async -> Bool? {
        guard canStartRefresh() else { return nil }
        let request = startRefreshRequest(
            folderID: MailNavigationState.unifiedInboxFolderID,
            mailboxID: activeMailboxID
        )
        clearRootStatus()
        // Discover sources before selecting targets so an account omitted by
        // an earlier mailbox-load failure can participate on this very refresh.
        // Superseding prevents a stale event-driven metadata response from
        // overwriting the recovery result.
        await loadSourceSections(supersedingActiveLoads: true)
        guard canApplyRefreshResponse(request) else {
            finishRefresh(request)
            return nil
        }
        let failureMessage = await MailFetchScheduler.performVisibleInboxRefresh(
            backends: backends,
            sourceSections: enabledSourceSections
        )
        NotificationCenter.default.post(name: .brevForegroundMailDidSync, object: nil)
        guard canApplyRefreshResponse(request) else {
            finishRefresh(request)
            return nil
        }
        navigation.requestReload()
        // Rebuild every source after refresh so a mailbox whose earlier folder
        // fetch failed can rejoin Unified Inbox as soon as connectivity returns.
        // This load intentionally supersedes an event-driven metadata request
        // emitted while another source was still refreshing.
        await loadSourceSections(supersedingActiveLoads: true)
        guard canApplyRefreshResponse(request) else {
            finishRefresh(request)
            return nil
        }
        if let failureMessage {
            rootStatus = MailRefreshPresentation.refreshErrorStatus(
                for: MailBackendError.backendSpecific(message: failureMessage)
            )
        }
        finishRefresh(request)
        return failureMessage == nil
    }

    /// Runs the periodic automatic-fetch loop for the current `fetchIntervalRaw`.
    ///
    /// The task is restarted (via `.task(id: fetchIntervalRaw)`) whenever
    /// the user changes the fetch interval in settings. When the interval is
    /// manual-only the stream finishes immediately without refreshing.
    /// When background mail is enabled (ADR-0075), `AppSession.backgroundMail`
    /// owns the cadence instead so it survives the last window closing;
    /// `refreshVisibleMail` stays available for manual refreshes. Ownership is
    /// checked per tick (not once at task start) so toggling the setting
    /// mid-session hands the cadence over without waiting for an
    /// interval-change restart.
    private func runPeriodicFetchScheduler() async {
        let interval = FetchInterval(rawValue: fetchIntervalRaw) ?? FetchScheduleSettings.defaults.interval
        // Hand the session-owned PIM loop the current interval on every
        // task restart, including manual (which parks its ticks). The
        // scheduler keeps running after this view disappears — that is
        // the point of session ownership.
        pimSyncScheduler?.start(interval: interval.intervalSeconds)
        guard let baseInterval = interval.intervalSeconds else { return }
        var backoff = MailFetchBackoffSchedule()
        for await _ in MailFetchScheduler.ticks(every: baseInterval) {
            guard !Task.isCancelled else { break }
            #if os(macOS)
            guard !isSystemAsleep else { continue }
            #else
            guard scenePhase == .active else { continue }
            #endif
            guard BackgroundMailOwnershipPolicy.rootViewOwnsTicks(
                backgroundMailEnabled: NotificationSettings.load().backgroundMailEnabled
            ) else { continue }
            // Consecutive failures stretch the effective interval so a
            // stuck account is not polled at full cadence forever.
            guard backoff.permitsAttempt(at: Date(), base: baseInterval) else { continue }
            backoff.recordAttempt(at: Date())
            if let succeeded = await refreshVisibleMail() {
                backoff.recordOutcome(succeeded: succeeded)
            }
        }
    }

    private func refreshOutboxCount() async {
        let owner = selectedBackend
        let selectedSource = navigation.selectedSourceID
        let activeMailbox = activeMailboxID
        let sourceCandidate = selectedSource
            ?? activeMailbox.map { MailSourceID(accountID: owner.account.id, mailboxID: $0) }
        let sourceID = sourceCandidate.flatMap { $0.accountID == owner.account.id ? $0 : nil }
        let mutations = await owner.extensionService(OutboxManaging.self)?.pendingMutations() ?? []
        let scheduled = ScheduledOutboxSourcePolicy.visibleEntries(
            owner.extensionService(ScheduledSendManaging.self)?.pendingScheduledSends() ?? [],
            selectedSourceID: sourceID
        )
        guard !Task.isCancelled,
              ObjectIdentifier(owner) == ObjectIdentifier(selectedBackend),
              selectedSource == navigation.selectedSourceID,
              activeMailbox == activeMailboxID,
              sourceCandidate == (navigation.selectedSourceID
                  ?? activeMailboxID.map { MailSourceID(accountID: selectedBackend.account.id, mailboxID: $0) }),
              sourceID?.accountID == nil || sourceID?.accountID == owner.account.id else { return }
        outboxPendingCount = mutations.count + scheduled.count
        statusBannerState.setHeldSends(.current(entries: scheduled, accountID: owner.account.id))
    }

    private func switchMailbox(to id: Mailbox.ID) async {
        guard canStartMailboxSwitch(to: id) else { return }
        let request = startMailboxSwitchRequest(mailboxID: id)
        let rollback = MailboxSwitchRollback(activeMailboxID: activeMailboxID)
        clearRootStatus()
        activeCommandMutationRequest = nil
        activeMailboxLoadRequest = nil
        activeRefreshRequest = nil
        activeComposeCompletionRequest = nil
        activeMailboxID = id
        do {
            try await selectedBackend.switchMailbox(id: id)
            guard canApplyMailboxSwitchResponse(request) else {
                finishMailboxSwitch(request)
                return
            }
            applyMailboxSwitch(to: id)
            finishMailboxSwitch(request)
            await loadFolders()
        } catch {
            guard canApplyMailboxSwitchResponse(request) else {
                finishMailboxSwitch(request)
                return
            }
            activeMailboxID = rollback.restore()
            rootStatus = MailboxSwitchPresentation.switchErrorStatus(for: error)
            mailboxSwitchRetryID = id
            shouldRetryMailboxLoad = false
            finishMailboxSwitch(request)
        }
    }

    private func canStartMailboxSwitch(to id: Mailbox.ID) -> Bool {
        MailRootMailboxSwitchStartPolicy.canStartSwitch(
            requestedMailboxID: id,
            activeMailboxID: activeMailboxID,
            activeRequest: activeMailboxSwitchRequest,
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeRefreshRequest: activeRefreshRequest,
            activeCommandMutationRequest: activeCommandMutationRequest,
            activeComposeCompletionRequest: activeComposeCompletionRequest
        )
    }

    private func handleComposeCompletion(
        _ completion: ComposeCompletion,
        request: MailRootComposeCompletionRequest?,
        composePresentationID: Int,
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?
    ) async {
        let request = MailRootComposeCompletionResponsePolicy.requestForCompletion(
            capturedRequest: request,
            activeRequest: activeComposeCompletionRequest,
            capturedComposePresentationID: composePresentationID
        )
        let canApplyResponse = request.map(canApplyComposeCompletionResponse) ?? false
        BrevMail.updateComposeDraftRecovery(
            for: completion,
            accountID: accountID,
            sourceID: sourceID,
            isCurrentPresentation: canApplyResponse
        )
        guard let request else {
            applyOrphanedDraftSaveFeedbackIfNeeded(completion)
            return
        }
        guard canApplyResponse else {
            applyOrphanedDraftSaveFeedbackIfNeeded(completion)
            finishComposeCompletion(request)
            return
        }
        applyComposeCompletionFeedback(ComposeCompletionPresentation.feedback(for: completion))
        guard MailRootComposeCompletionResponsePolicy.shouldFinishRequest(after: completion) else {
            // Autosave and Save both report here before dismissal. A reload now
            // races the one on dismissal while the composer blocks the reader.
            shouldRefreshAfterSheetDismissal = true
            return
        }
        for event in ComposeCompletionRefreshPolicy.events(for: completion, folders: folders) {
            navigation.requestReloadIfVisibleFolderChanged(event)
        }
        finishComposeCompletion(request)
        // Refresh the folder list/counts in the background. Awaiting it here kept
        // the composer open and "sending" until a slow or blocked mailbox refresh
        // returned after a successful LIST/STATUS-like round trip, which looked
        // exactly like a stuck send window. The send already succeeded; the refresh must
        // not gate closing the composer.
        Task { await loadFolders() }
    }

    private func registerAcceptedNoReplyFollowUp(
        draft: Draft,
        result: SendResult,
        sourceID: MailSourceID?,
        backend: any MailBackend
    ) {
        guard let sourceID,
              sourceSections.contains(where: { $0.id == sourceID }),
              let currentBackend = currentBackendsProvider().first(where: { $0.account.id == sourceID.accountID })
        else { return }
        guard NoReplyFollowUpOwnership.isCurrent(
            sourceID: sourceID,
            currentSourceIDs: Set(sourceSections.map(\.id)),
            currentAccountID: currentBackend.account.id,
            currentBackendIdentity: ObjectIdentifier(currentBackend as AnyObject),
            expectedBackendIdentity: ObjectIdentifier(backend as AnyObject)
        ) else { return }

        var settings = settingsStore.followUpSettings()
        let originalSettings = settings
        if let request = draft.followUpRequest {
            settings.upsertPendingNoReplyIntent(PendingNoReplyFollowUpIntent(
                sourceID: sourceID,
                draftID: draft.id,
                expectedMessageID: request.expectedMessageID,
                sentMessageIDHint: result.sentMessageID
            ))
        } else {
            settings.removePendingNoReplyIntent(sourceID: sourceID, draftID: draft.id)
        }
        guard settings != originalSettings else { return }
        settingsStore.save(settings)
        NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
        requestNoReplyFollowUpRefresh()
    }

    private func hasActiveNoReplyFollowUps(in settings: FollowUpSettings) -> Bool {
        if !settings.pendingNoReplyIntents.isEmpty {
            return true
        }
        return settings.reminders.contains { reminder in
            reminder.isAutomaticNoReply && !reminder.isDismissed && !reminder.isCompleted
        }
    }

    private func requestNoReplyFollowUpRefresh() {
        // Fast-exit before scheduling any task when no automatic no-reply
        // reminders or pending intents exist.
        guard hasActiveNoReplyFollowUps(in: settingsStore.followUpSettings()) else {
            return
        }
        guard noReplyFollowUpRefreshTask == nil else {
            noReplyFollowUpRefreshRequested = true
            return
        }
        noReplyFollowUpRefreshGeneration += 1
        let generation = noReplyFollowUpRefreshGeneration
        noReplyFollowUpRefreshTask = Task { @MainActor in
            await reconcileNoReplyFollowUpsFromCache(generation: generation)
            guard noReplyFollowUpRefreshGeneration == generation else { return }
            let shouldRepeat = noReplyFollowUpRefreshRequested
            let isCancelled = Task.isCancelled
            noReplyFollowUpRefreshRequested = false
            noReplyFollowUpRefreshTask = nil
            if shouldRepeat, !isCancelled { requestNoReplyFollowUpRefresh() }
        }
    }

    private func reconcileNoReplyFollowUpsFromCache(generation: Int) async {
        let sourceRevision = sourceSectionsRevision
        let savedSettings = settingsStore.followUpSettings()
        guard hasActiveNoReplyFollowUps(in: savedSettings) else { return }
        let eligibleSources = Set(
            savedSettings.pendingNoReplyIntents.map(\.sourceID)
                + savedSettings.reminders.compactMap { reminder in
                    guard reminder.isAutomaticNoReply, !reminder.isDismissed, !reminder.isCompleted else { return nil }
                    return reminder.noReplyMetadata?.sourceID
                }
        )
        let sections = sourceSections.filter { eligibleSources.contains($0.id) }
        guard !sections.isEmpty else { return }

        var snapshots: [NoReplyFollowUpCacheSnapshot] = []
        var backendIdentities: [MailSourceID: ObjectIdentifier] = [:]
        for section in sections {
            guard !Task.isCancelled else { return }
            guard let owner = currentBackendsProvider().first(where: { $0.account.id == section.id.accountID }) else {
                return
            }
            let ownerIdentity = ObjectIdentifier(owner as AnyObject)
            backendIdentities[section.id] = ownerIdentity
            let sentFolders = section.folders.filter { $0.role == .sent }
            let sentFolderIDs = Set(sentFolders.map(\.id))
            let sectionPendingIntents = savedSettings.pendingNoReplyIntents.filter { $0.sourceID == section.id }
            let activeReminderDates = savedSettings.reminders.compactMap { reminder -> Date? in
                guard reminder.isAutomaticNoReply, !reminder.isDismissed, !reminder.isCompleted,
                      let metadata = reminder.noReplyMetadata, metadata.sourceID == section.id
                else { return nil }
                return metadata.sentAt
            }
            var headers: [MessageHeader] = []
            var isComplete = true
            var earliestSentAt = activeReminderDates.min()

            // First inspect Sent folders (date-bounded when only active reminders
            // exist; full Sent scan only while a pending no-reply send is awaiting
            // its Sent copy) so non-Sent folders can always be date-bounded to
            // `earliestSentAt - 24h` without ever truncating replies or marking
            // mailboxes with >=500 Sent messages incomplete.
            let sentSince = sectionPendingIntents.isEmpty
                ? earliestSentAt?.addingTimeInterval(-86400)
                : nil
            for folder in sentFolders {
                do {
                    let cachedHeaders = try await Self.cachedBoundedMessageHeaders(
                        from: owner,
                        in: folder,
                        sourceID: section.id,
                        limit: Int.max,
                        since: sentSince
                    )
                    headers.append(contentsOf: cachedHeaders)
                    if !sectionPendingIntents.isEmpty {
                        let expectedIDs = Set(sectionPendingIntents.map(\.expectedMessageID))
                        let hintIDs = Set(sectionPendingIntents.compactMap(\.sentMessageIDHint))
                        let matchedDates = cachedHeaders.compactMap { header -> Date? in
                            let matchesRFC = header.messageID.map { expectedIDs.contains($0) } ?? false
                            let matchesHint = hintIDs.contains(header.id)
                            return (matchesRFC || matchesHint) ? header.date : nil
                        }
                        if let earliestMatched = matchedDates.min() {
                            earliestSentAt = earliestSentAt.map { min($0, earliestMatched) } ?? earliestMatched
                        }
                    }
                } catch {
                    isComplete = false
                }
                if Task.isCancelled { return }
            }

            if let earliestSentAt {
                let replyWindowStart = earliestSentAt.addingTimeInterval(-86400)
                for folder in section.folders
                    where folder.role != .trash && folder.role != .spam && folder.role != .drafts
                    && !sentFolderIDs.contains(folder.id) {
                    do {
                        let cachedHeaders = try await Self.cachedBoundedMessageHeaders(
                            from: owner,
                            in: folder,
                            sourceID: section.id,
                            limit: Int.max,
                            since: replyWindowStart
                        )
                        headers.append(contentsOf: cachedHeaders)
                    } catch {
                        isComplete = false
                    }
                    if Task.isCancelled { return }
                }
            }
            snapshots.append(NoReplyFollowUpCacheSnapshot(
                sourceID: section.id,
                headers: headers,
                sentFolderIDs: sentFolderIDs,
                ownAddresses: Set(
                    [section.mailbox.email, owner.account.emailAddress]
                        + headers.filter { sentFolderIDs.contains($0.folderID) }.map { $0.from.email }
                ),
                isComplete: isComplete
            ))
        }

        guard !Task.isCancelled, noReplyFollowUpRefreshGeneration == generation,
              sourceSectionsRevision == sourceRevision else { return }
        let currentSources = Set(sourceSections.map(\.id))
        let currentBackends = currentBackendsProvider()
        let currentSnapshots = snapshots.filter { snapshot in
            guard let expectedIdentity = backendIdentities[snapshot.sourceID] else { return false }
            let currentBackend = currentBackends.first(where: { $0.account.id == snapshot.sourceID.accountID })
            return NoReplyFollowUpOwnership.canApplyRefresh(
                generation: generation,
                currentGeneration: noReplyFollowUpRefreshGeneration,
                sourceSectionsRevision: sourceRevision,
                currentSourceSectionsRevision: sourceSectionsRevision,
                sourceID: snapshot.sourceID,
                currentSourceIDs: currentSources,
                currentAccountID: currentBackend?.account.id,
                currentBackendIdentity: currentBackend.map { ObjectIdentifier($0 as AnyObject) },
                expectedBackendIdentity: expectedIdentity
            )
        }
        let latestSettings = settingsStore.followUpSettings()
        let result = NoReplyFollowUpReconciler.reconcile(settings: latestSettings, snapshots: currentSnapshots)
        let didChangeSettings = result.settings != latestSettings
        if didChangeSettings {
            settingsStore.save(result.settings)
            NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
        }
        for reminder in result.completed {
            notificationCenter.cancelFollowUpReminder(reminder)
        }
        let notificationSettings = settingsStore.followUpSettings()
        let schedulingRequests = notificationSettings.reminders.compactMap { reminder -> (FollowUpReminder, String)? in
            guard reminder.isAutomaticNoReply, !reminder.isDismissed, !reminder.isCompleted,
                  let metadata = reminder.noReplyMetadata,
                  let expectedIdentifier = NoReplyFollowUpReconciler.singleMessageIdentifier(metadata.expectedMessageID)
            else { return nil }
            let snapshot = currentSnapshots.first(where: { $0.sourceID == metadata.sourceID })
            let sentHeader = NoReplyFollowUpReconciler.resolveSentCopy(
                snapshot?.headers.filter { header in
                    snapshot?.sentFolderIDs.contains(header.folderID) == true
                        && NoReplyFollowUpReconciler.singleMessageIdentifier(header.messageID) == expectedIdentifier
                } ?? []
            )
            return (reminder, sentHeader?.subject ?? "")
        }
        await notificationCenter.ensureAutomaticFollowUpRemindersScheduled(
            schedulingRequests,
            settingsProvider: { settingsStore.followUpSettings() },
            isSourceCurrent: { sourceID in
                guard sourceSectionsRevision == sourceRevision,
                      currentSources.contains(sourceID),
                      let expectedIdentity = backendIdentities[sourceID],
                      let currentBackend = currentBackendsProvider().first(where: { $0.account.id == sourceID.accountID })
                else { return false }
                return ObjectIdentifier(currentBackend as AnyObject) == expectedIdentity
            }
        )
        guard noReplyFollowUpRefreshGeneration == generation,
              sourceSectionsRevision == sourceRevision else { return }
        await notificationCenter.cancelInactiveFollowUpReminders(
            settingsProvider: { settingsStore.followUpSettings() }
        )
        if !didChangeSettings {
            NotificationCenter.default.post(name: .brevNoReplyFollowUpCacheDidChange, object: nil)
        }
    }

    /// Send and save results from the reply docked under the reader (#302).
    /// The dock does not hold the sheet's completion request: that request
    /// blocks refreshes and mail actions, which suits a modal sheet but not a
    /// reply left open while reading. The results apply while this dock is
    /// still the open one; later ones keep only the Draft-saved notice.
    private func handleDockedReplyCompletion(
        _ completion: ComposeCompletion,
        composePresentationID: Int,
        mailboxID: Mailbox.ID?,
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?
    ) {
        let isCurrentDock = MailRootDockedReplyCompletionPolicy.isCurrent(
            completionPresentationID: composePresentationID,
            completionMailboxID: mailboxID,
            dockPresentationID: navigation.inlineReply?.presentationID,
            activeMailboxID: activeMailboxID
        )
        BrevMail.updateComposeDraftRecovery(
            for: completion,
            accountID: accountID,
            sourceID: sourceID,
            isCurrentPresentation: isCurrentDock
        )
        guard isCurrentDock else {
            applyOrphanedDraftSaveFeedbackIfNeeded(completion)
            return
        }
        for event in ComposeCompletionRefreshPolicy.events(for: completion, folders: folders) {
            navigation.requestReloadIfVisibleFolderChanged(event)
        }
        applyComposeCompletionFeedback(ComposeCompletionPresentation.feedback(for: completion))
        Task { await loadFolders() }
    }

    /// Draft autosaves that land after the compose sheet dismissed (the
    /// request is torn down on sheet change) are still real saves — apply
    /// their benign feedback so the user sees "Draft saved." Send results
    /// stay request-gated: they must not disturb a newer presentation.
    private func applyOrphanedDraftSaveFeedbackIfNeeded(_ completion: ComposeCompletion) {
        switch completion {
        case .savedDraft, .keptDraftOnDevice: break
        case .sentMessage: return
        }
        applyComposeCompletionFeedback(ComposeCompletionPresentation.feedback(for: completion))
    }

    private func newMessageRecoverySnapshot(
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        replyingTo: MessageHeader?,
        forwardingFrom: MessageHeader?
    ) -> ComposeDraftRecoverySnapshot? {
        guard replyingTo == nil,
              forwardingFrom == nil else {
            return nil
        }
        return ComposeDraftRecoveryStore.load(accountID: accountID, sourceID: sourceID)
    }

    /// Routes from an attachment search result to its message by selecting the
    /// owning source/folder and the message. The attachment's bytes are opened
    /// via the reader's existing download action, not a new network path.
    private func openAttachmentRoute(_ route: AttachmentSearchRoute) {
        navigation.selectFolder(route.folderID, in: route.sourceID)
        navigation.selectedMessageID = route.messageID
    }

    private func openMailContextMessage(_ item: SenderContextRecentItem) {
        let targetSourceID = item.sourceID ?? navigation.selectedSourceID
        let existingHeader = navigation.selectedSourceID == targetSourceID
            ? navigation.currentFolderHeaders.first(where: { $0.id == item.id && $0.folderID == item.folderID })
            : nil

        if let resolvedHeader = existingHeader ?? item.header {
            navigation.openContextMessage(
                folderID: item.folderID,
                in: targetSourceID,
                messageID: item.id,
                resolvedHeader: resolvedHeader
            )
            #if os(iOS)
            if horizontalSizeClass == .compact {
                openCompactReader(resolvedHeader)
            }
            #endif
            return
        }

        let targetBackend = targetSourceID.map { backend(for: $0) } ?? selectedBackend
        let initialSourceID = navigation.selectedSourceID
        let initialFolderID = navigation.selectedFolderID
        let initialMessageID = navigation.selectedMessageID
        let initialSelectionRevision = navigation.readerSelectionRevision

        Task { @MainActor in
            let cachedHeader = await targetBackend
                .extensionService(CachedMessageHeaderProviding.self)?
                .cachedMessageHeader(messageID: item.id, folderID: item.folderID)
            guard navigation.selectedSourceID == initialSourceID,
                  navigation.selectedFolderID == initialFolderID,
                  navigation.selectedMessageID == initialMessageID,
                  navigation.readerSelectionRevision == initialSelectionRevision
            else {
                return
            }
            navigation.openContextMessage(
                folderID: item.folderID,
                in: targetSourceID,
                messageID: item.id,
                resolvedHeader: cachedHeader
            )
            #if os(iOS)
            if horizontalSizeClass == .compact, let cachedHeader {
                openCompactReader(cachedHeader)
            }
            #endif
        }
    }

    private func showAllMailFromSender(_ email: String) {
        navigation.showAllMailFromSender(email)
    }

    private func handleMessageListMutation(_ event: MailEvent) async {
        navigation.requestReloadIfVisibleFolderChanged(event)
        pendingBackendEventRefresh.record(
            event,
            requiresSourceSectionsRefresh: navigation.isUnifiedInboxSelected
                || navigation.isSmartViewSelected
                || navigation.selectedSourceID == nil
        )
        scheduleBackendEventRefreshIfNeeded()
        scheduleWorkflowSnoozeReconciliation()
    }

    private func handleDroppedMessages(
        messageIDs: [MessageHeader.ID],
        sourceID: MailSourceID? = nil,
        sourceFolder: Folder?,
        to destinationFolder: Folder
    ) async {
        let events = FolderDropRefreshPolicy.events(
            messageIDs: messageIDs,
            from: sourceFolder,
            to: destinationFolder
        )
        guard !events.isEmpty, let sourceFolder else { return }
        guard canStartCommandMutation() else { return }
        let ownerSourceID = sourceID ?? navigation.selectedSourceID
        let owner = ownerSourceID.map { backend(for: $0) } ?? selectedBackend
        let request = startCommandMutationRequest(sourceFolderID: sourceFolder.id)
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }
        let rollback = MessageCommandMutationRollback(navigation: navigation)
        clearRootStatus()
        if ownerSourceID == nil || navigation.selectedSourceID == ownerSourceID {
            navigation.removeHeaders(ids: Set(messageIDs))
        }
        do {
            let source: MailSourceID
            if let ownerSourceID {
                source = ownerSourceID
            } else {
                source = try await owner.sourceID(for: owner.currentMailbox())
            }
            let receipt = try await owner.moveWithUndo(
                messageIDs: messageIDs, from: sourceFolder, to: destinationFolder, sourceID: source
            )
            undoQueue.registerMoves([receipt], description: String(localized: "Moved", bundle: .module), lease: undoLease)
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            navigation.unifiedInboxChange.send(.init(
                origin: .source(source), folderID: sourceFolder.id, removed: Set(messageIDs)
            ))
            for event in events {
                navigation.requestReloadIfVisibleFolderChanged(event)
            }
            await loadFolders()
            finishCommandMutation(request)

        } catch {
            guard canApplyCommandMutationResponse(request) else {
                finishCommandMutation(request)
                return
            }
            handleCommandMutationFailure(error, rollback: rollback)
            finishCommandMutation(request)
        }
    }

    private func setRead(
        _ isRead: Bool,
        for messageIDs: [String],
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            try await backend(for: sourceID).setRead(isRead, for: messageIDs, sourceID: sourceID)
        } else {
            try await selectedBackend.setRead(isRead, for: messageIDs)
        }
    }

    private func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        if let sourceID = navigation.selectedSourceID {
            try await selectedBackend.setFlagged(isFlagged, for: messageIDs, sourceID: sourceID)
        } else {
            try await selectedBackend.setFlagged(isFlagged, for: messageIDs)
        }
    }

    private func moveWithUndo(messageIDs: [String], from sourceFolder: Folder,
                              to destination: Folder) async throws -> MailMoveUndo? {
        let owner = selectedBackend
        let source: MailSourceID
        if let selected = navigation.selectedSourceID {
            source = selected
        } else {
            source = try await owner.sourceID(for: owner.currentMailbox())
        }
        return try await owner.moveWithUndo(messageIDs: messageIDs, from: sourceFolder, to: destination, sourceID: source)
    }

    private func copy(
        messageIDs: [String],
        to folder: Folder,
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            try await backend(for: sourceID).copy(messageIDs: messageIDs, to: folder, sourceID: sourceID)
        } else {
            try await selectedBackend.copy(messageIDs: messageIDs, to: folder)
        }
    }

    /// Copy/Move to Local Folder (ADR-0077 decision 4): reads each message's
    /// raw bytes from the source backend, writes them into the local folder,
    /// and — for Move only — runs the existing undoable delete on the source
    /// *after* the local write succeeds. Per-message failures are reported in
    /// the root status banner and rethrown so the sheet shows the error.
    private func performLocalTransfer(
        messageIDs: [String],
        to destination: Folder,
        sourceID explicitSourceID: MailSourceID?,
        fromFolderID: Folder.ID?,
        isMove: Bool
    ) async throws {
        guard let localBackend else { return }
        let sourceBackend: any MailBackend
        let sourceID: MailSourceID
        if let resolved = explicitSourceID ?? navigation.selectedSourceID {
            sourceID = resolved
            sourceBackend = backend(for: sourceID)
        } else {
            sourceBackend = selectedBackend
            sourceID = try await sourceBackend.sourceID(for: sourceBackend.currentMailbox())
        }

        let sourceFolders: [Folder]
        if let sectionFolders = sourceSections.first(where: { $0.id == sourceID })?.folders {
            sourceFolders = sectionFolders
        } else {
            sourceFolders = await (try? sourceBackend.folders()) ?? []
        }
        let undoLease = undoQueue.beginMutation(navigation: navigation)
        defer { undoQueue.endMutation(undoLease) }

        let transfer = LocalMailTransfer(
            fetchRaw: { id in
                try await sourceBackend.rawMessageData(for: id, sourceID: sourceID)
            },
            writeLocal: { data in
                try await localBackend.importRaw(data, into: destination)
            },
            deleteSource: { id in
                guard isMove else { return }
                guard let origin = sourceFolders.first(where: { $0.id == fromFolderID })
                    ?? sourceFolders.first else {
                    throw MailBackendError.notFound(id: fromFolderID ?? "")
                }
                if let receipt = try await MailUndoableDelete.perform(
                    messageIDs: [id],
                    from: origin,
                    folders: sourceFolders,
                    sourceID: sourceID,
                    backend: sourceBackend
                ) {
                    await undoQueue.registerMoves(
                        [receipt],
                        description: String(localized: "Moved to Local Folder", bundle: .module),
                        lease: undoLease
                    )
                }
            }
        )
        let result = isMove
            ? await transfer.move(messageIDs)
            : await transfer.copy(messageIDs)

        onLocalFoldersChanged?()
        // Only source IDs whose delete actually ran may leave the listing —
        // a copied-but-not-removed failure keeps its source row.
        navigation.removeHeaders(ids: isMove ? Set(result.removedSourceIDs) : [])
        await reloadFoldersAfterSidebarMutation()

        if !result.failures.isEmpty {
            let detail = result.failures
                .map(\.error)
                .prefix(3)
                .joined(separator: "; ")
            let problem = String(
                localized: "\(result.failures.count) messages couldn't be saved in “\(destination.name)”.",
                bundle: .module
            )
            rootStatus = MailRootStatus(message: "\(problem) \(detail)", tone: .warning)
            throw MailBackendError.backendSpecific(message: problem)
        }
        rootStatus = MailRootStatus(
            message: isMove
                ? String(localized: "Moved \(result.succeeded) messages to \(destination.name).", bundle: .module)
                : String(localized: "Copied \(result.succeeded) messages to \(destination.name).", bundle: .module),
            tone: .success
        )
        navigation.presentedSheet = nil
    }

    private func unreadMessageIDs(
        in folder: Folder,
        sourceID: MailSourceID?
    ) async throws -> [String] {
        do {
            // Reading the folder must not move live updates away from the one on screen.
            let owner = sourceID.map { backend(for: $0) } ?? selectedBackend
            return try await unreadMessageIDs { pageToken in
                if let sourceID {
                    return try await owner.enumerateMessages(in: folder, sourceID: sourceID, pageToken: pageToken)
                }
                return try await owner.enumerateMessages(in: folder, pageToken: pageToken)
            }
        } catch {
            try Task.checkCancellation()
            // Without a connection, the stored messages can still be marked. The change is sent later.
            return try await unreadMessageIDs { try await messages(in: folder, sourceID: sourceID, pageToken: $0) }
        }
    }

    private func unreadMessageIDs(
        page: (String?) async throws -> (headers: [MessageHeader], nextPageToken: String?)
    ) async throws -> [String] {
        var pageToken: String?
        var unreadIDs: [String] = []

        repeat {
            let page = try await page(pageToken)
            unreadIDs.append(contentsOf: page.headers.filter { !$0.isRead }.map(\.id))
            pageToken = page.nextPageToken
        } while pageToken != nil

        return unreadIDs
    }

    private func messages(
        in folder: Folder,
        sourceID: MailSourceID?,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        if let sourceID {
            return try await backend(for: sourceID).messages(in: folder, sourceID: sourceID, pageToken: pageToken)
        }
        return try await selectedBackend.messages(in: folder, pageToken: pageToken)
    }

    private func delete(messageIDs: [String]) async throws {
        if let sourceID = navigation.selectedSourceID {
            try await selectedBackend.delete(messageIDs: messageIDs, sourceID: sourceID)
        } else {
            try await selectedBackend.delete(messageIDs: messageIDs)
        }
    }

    private func executeMailboxAction(
        plan: MailboxActionAgentPlan
    ) async throws -> String {
        guard !plan.matchingMessageIDs.isEmpty else {
            return MailboxActionAgentCompletionPresentation.message(for: plan)
        }
        // Checked before the first folder moves, so the action never stops halfway.
        if let message = plan.filingBlockedMessage {
            throw MailBackendError.backendSpecific(message: message)
        }

        let sourceID = plan.sourceID
        let backend = backend(for: sourceID)
        switch plan.operation {
        case .delete:
            if let sourceID {
                try await backend.delete(messageIDs: plan.matchingMessageIDs, sourceID: sourceID)
            } else {
                try await backend.delete(messageIDs: plan.matchingMessageIDs)
            }
        case .move(let folder):
            if let sourceID {
                try await backend.move(messageIDs: plan.matchingMessageIDs, to: folder, sourceID: sourceID)
            } else {
                try await backend.move(messageIDs: plan.matchingMessageIDs, to: folder)
            }
        case .archive(let folder):
            let resolvedSourceID = sourceID
                ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
            try await MailboxActionArchiveExecutor.archive(
                plan: plan,
                to: folder,
                sourceID: resolvedSourceID,
                folders: mailboxActionFolders(for: resolvedSourceID),
                backend: backend,
                undoQueue: undoQueue
            )
        case .markRead:
            if let sourceID {
                try await backend.setRead(true, for: plan.matchingMessageIDs, sourceID: sourceID)
            } else {
                try await backend.setRead(true, for: plan.matchingMessageIDs)
            }
        case .markUnread:
            if let sourceID {
                try await backend.setRead(false, for: plan.matchingMessageIDs, sourceID: sourceID)
            } else {
                try await backend.setRead(false, for: plan.matchingMessageIDs)
            }
        case .flag:
            if let sourceID {
                try await backend.setFlagged(true, for: plan.matchingMessageIDs, sourceID: sourceID)
            } else {
                try await backend.setFlagged(true, for: plan.matchingMessageIDs)
            }
        case .unflag:
            if let sourceID {
                try await backend.setFlagged(false, for: plan.matchingMessageIDs, sourceID: sourceID)
            } else {
                try await backend.setFlagged(false, for: plan.matchingMessageIDs)
            }
        }

        return MailboxActionAgentCompletionPresentation.message(for: plan)
    }

    private func createFolder(
        name: String,
        parentID: Folder.ID?,
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws -> Folder {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            return try await backend(for: sourceID).createFolder(
                name: name,
                parentID: parentID,
                sourceID: sourceID
            )
        }
        return try await selectedBackend.createFolder(name: name, parentID: parentID)
    }

    private func renameFolder(
        id: Folder.ID,
        name: String,
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws -> Folder {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            return try await backend(for: sourceID).renameFolder(
                id: id,
                name: name,
                sourceID: sourceID
            )
        }
        return try await selectedBackend.renameFolder(id: id, name: name)
    }

    private func deleteFolder(
        id: Folder.ID,
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            try await backend(for: sourceID).deleteFolder(id: id, sourceID: sourceID)
        } else {
            try await selectedBackend.deleteFolder(id: id)
        }
    }

    private func flushFolder(
        id: Folder.ID,
        sourceID explicitSourceID: MailSourceID? = nil
    ) async throws {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            try await backend(for: sourceID).flushFolder(id: id, sourceID: sourceID)
        } else {
            try await selectedBackend.flushFolder(id: id)
        }
    }

    private func refresh(folder: Folder) async throws {
        try await refresh(folder: folder, sourceID: nil)
    }

    private func refresh(folder: Folder, sourceID explicitSourceID: MailSourceID?) async throws {
        if let sourceID = explicitSourceID ?? navigation.selectedSourceID {
            try await backend(for: sourceID).refresh(folder: folder, in: sourceID)
        } else {
            try await selectedBackend.refresh(folder: folder)
        }
    }

    private func startRefreshRequest(folderID: Folder.ID, mailboxID: Mailbox.ID?) -> MailRootRefreshRequest {
        nextRefreshRequestID += 1
        let request = MailRootRefreshRequest(
            id: nextRefreshRequestID,
            folderID: folderID,
            mailboxID: mailboxID
        )
        activeRefreshRequest = request
        return request
    }

    private func canStartRefresh() -> Bool {
        MailRootRefreshStartPolicy.canStartRefresh(
            activeRequest: activeRefreshRequest,
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeCommandMutationRequest: activeCommandMutationRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest,
            activeComposeCompletionRequest: activeComposeCompletionRequest,
            hasPresentedSheet: navigation.presentedSheet != nil
        )
    }

    private func canApplyRefreshResponse(_ request: MailRootRefreshRequest) -> Bool {
        MailRootRefreshResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeRefreshRequest,
            currentSelectedFolderID: navigation.selectedFolderID,
            currentMailboxID: activeMailboxID
        )
    }

    private func finishRefresh(_ request: MailRootRefreshRequest) {
        guard activeRefreshRequest == request else { return }
        activeRefreshRequest = nil
    }

    private func startMailboxSwitchRequest(mailboxID: Mailbox.ID) -> MailRootMailboxSwitchRequest {
        invalidateSourceLoading()
        nextMailboxSwitchRequestID += 1
        let request = MailRootMailboxSwitchRequest(
            id: nextMailboxSwitchRequestID,
            mailboxID: mailboxID
        )
        activeMailboxSwitchRequest = request
        return request
    }

    private func canApplyMailboxSwitchResponse(_ request: MailRootMailboxSwitchRequest) -> Bool {
        MailRootMailboxSwitchResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeMailboxSwitchRequest,
            currentMailboxID: activeMailboxID
        )
    }

    private func finishMailboxSwitch(_ request: MailRootMailboxSwitchRequest) {
        guard activeMailboxSwitchRequest == request else { return }
        activeMailboxSwitchRequest = nil
    }

    private func applyMailboxSwitch(to mailboxID: Mailbox.ID) {
        activeCommandMutationRequest = nil
        activeMailboxLoadRequest = nil
        activeFolderLoadRequest = nil
        activeRefreshRequest = nil
        activeComposeCompletionRequest = nil
        activeMailboxID = mailboxID
        navigation.resetForMailboxSwitch()
        folders = []
    }

    private func recoverFromStaleRootWorkBlockIfNeeded(snapshot: MailRootWorkBlockSnapshot) async {
        guard MailRootWorkBlockRecoveryPolicy.shouldStartWatchdog(snapshot: snapshot) else { return }

        // Poll for progress rather than blindly recovering after a fixed delay.
        // A heartbeat (`bumpRootWorkProgress`) from backend events and operation
        // milestones resets the elapsed counter, so a slow-but-progressing
        // operation is not mistaken for a stuck one. Recovery fires only after a
        // full stale timeout with no progress at all.
        var lastObservedTick = watchdogState.rootWorkProgressTick
        var nanosecondsWithoutProgress: UInt64 = 0
        while !MailRootWorkBlockRecoveryPolicy.hasExceededStaleTimeout(
            nanosecondsWithoutProgress: nanosecondsWithoutProgress
        ) {
            do {
                try await Task.sleep(
                    nanoseconds: MailRootWorkBlockRecoveryPolicy.progressPollIntervalNanoseconds
                )
            } catch {
                return
            }
            // The outstanding work finished or changed shape — `.task(id:)`
            // restarts the watchdog for the new snapshot, so stop here.
            guard rootWorkBlockSnapshot == snapshot else { return }

            let tick = watchdogState.rootWorkProgressTick
            if tick != lastObservedTick {
                lastObservedTick = tick
                nanosecondsWithoutProgress = 0
            } else {
                nanosecondsWithoutProgress += MailRootWorkBlockRecoveryPolicy
                    .progressPollIntervalNanoseconds
            }
        }

        guard MailRootWorkBlockRecoveryPolicy.shouldRecoverStaleWork(
            snapshotAtStart: snapshot,
            currentSnapshot: rootWorkBlockSnapshot,
            hasPresentedSheet: navigation.presentedSheet != nil
        ) else { return }

        clearStaleRootWorkBlock()
        navigation.requestReload()
        rootStatus = MailRootStatus(
            message: String(
                localized: "Recovered from a stuck mail operation and reloaded the current mailbox.",
                bundle: .module
            ),
            tone: .warning
        )
    }

    /// Heartbeat for the stale-work watchdog: signals that outstanding root work
    /// is making progress so the watchdog doesn't recover a slow operation.
    private func bumpRootWorkProgress() {
        watchdogState.bumpProgress()
    }

    private func clearStaleRootWorkBlock() {
        activeFolderLoadRequest = nil
        activeMailboxLoadRequest = nil
        activeRefreshRequest = nil
        activeMailboxSwitchRequest = nil
        activeCommandMutationRequest = nil
        activeComposeCompletionRequest = nil
    }

    private func startComposeCompletionRequest(composePresentationID: Int) {
        nextComposeCompletionRequestID += 1
        activeComposeCompletionRequest = MailRootComposeCompletionRequest(
            id: nextComposeCompletionRequestID,
            composePresentationID: composePresentationID,
            mailboxID: activeMailboxID
        )
    }

    private func canApplyComposeCompletionResponse(
        _ request: MailRootComposeCompletionRequest
    ) -> Bool {
        MailRootComposeCompletionResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeComposeCompletionRequest,
            currentComposePresentationID: navigation.composePresentationID,
            currentMailboxID: activeMailboxID
        )
    }

    private func finishComposeCompletion(_ request: MailRootComposeCompletionRequest) {
        guard activeComposeCompletionRequest == request else { return }
        activeComposeCompletionRequest = nil
    }

    private func startCommandMutationRequest(sourceFolderID: Folder.ID?) -> MailRootCommandMutationRequest {
        invalidateSourceLoading()
        nextCommandMutationRequestID += 1
        let request = MailRootCommandMutationRequest(
            id: nextCommandMutationRequestID,
            sourceFolderID: sourceFolderID,
            sourceID: navigation.selectedSourceID
        )
        activeCommandMutationRequest = request
        startCommandMutationWatchdog(for: request)
        return request
    }

    /// Arms the work-block watchdog for `request`. If the mutation hasn't called
    /// `finishCommandMutation` within the timeout, the request is still the active
    /// one — meaning the underlying operation wedged — so we clear it to unblock
    /// the UI and prompt a refresh (#192). A normal completion cancels this first.
    private func startCommandMutationWatchdog(for request: MailRootCommandMutationRequest) {
        commandMutationWatchdog?.cancel()
        commandMutationWatchdog = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.commandMutationWatchdogTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            recoverFromStuckCommandMutationIfNeeded(request)
        }
    }

    /// Clears a wedged command mutation. Guarded on request identity so a slow op
    /// that finished normally (and started a newer mutation) is never disturbed;
    /// the still-running hung task, if it ever returns, is ignored by
    /// `canApplyCommandMutationResponse`, so there's no double-apply.
    private func recoverFromStuckCommandMutationIfNeeded(_ request: MailRootCommandMutationRequest) {
        guard activeCommandMutationRequest?.id == request.id else { return }
        activeCommandMutationRequest = nil
        commandMutationWatchdog = nil
        rootStatus = MessageCommandPresentation.mutationTimeoutStatus()
        navigation.requestReload()
    }

    /// Upper bound on how long the UI stays work-blocked for a single mutation.
    /// Generous enough that legitimately slow moves/deletes over a poor connection
    /// complete normally; short enough that a true hang recovers without relaunch.
    private static let commandMutationWatchdogTimeoutNanoseconds: UInt64 = 60_000_000_000 // 60s

    private var hasValidSelectedSourceBackend: Bool {
        navigation.selectedSourceID.map { backendAccountIDs.contains($0.accountID) } ?? true
    }

    private func canStartCommandMutation() -> Bool {
        guard hasValidSelectedSourceBackend, hasMailContext, !undoQueue.isUndoing else { return false }
        return MailRootCommandMutationStartPolicy.canStartMutation(
            activeRequest: activeCommandMutationRequest,
            activeFolderLoadRequest: activeFolderLoadRequest,
            activeMailboxLoadRequest: activeMailboxLoadRequest,
            activeRefreshRequest: activeRefreshRequest,
            activeMailboxSwitchRequest: activeMailboxSwitchRequest,
            activeComposeCompletionRequest: activeComposeCompletionRequest,
            hasPresentedSheet: navigation.presentedSheet != nil
        )
    }

    private func canApplyCommandMutationResponse(_ request: MailRootCommandMutationRequest) -> Bool {
        MailRootCommandMutationResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeCommandMutationRequest,
            currentSelectedFolderID: navigation.selectedFolderID,
            currentSourceID: navigation.selectedSourceID
        )
    }

    private func finishCommandMutation(_ request: MailRootCommandMutationRequest) {
        guard activeCommandMutationRequest == request else { return }
        activeCommandMutationRequest = nil
        commandMutationWatchdog?.cancel()
        commandMutationWatchdog = nil
    }

    private func handleCommandMutationFailure(_ error: any Error, rollback: MessageCommandMutationRollback) {
        rollback.restore(navigation: navigation)
        rootStatus = MessageCommandPresentation.mutationErrorStatus(for: error)
        shouldRetryMailboxLoad = false
    }

    private func refreshFolderMetadataAfterChange() async {
        guard canStartFolderLoad() else { return }
        let request = startFolderLoadRequest()
        defer { finishFolderLoad(request) }
        do {
            let result: [Folder]
            let sourceID = visibleSelectedSourceID
            if let sourceID {
                result = try await selectedBackend.folders(in: sourceID)
            } else {
                result = try await selectedBackend.folders()
            }
            guard canApplyFolderLoadResponse(request) else { return }
            if sourceID == nil {
                navigation.selectedSourceID = nil
            }
            applyLoadedFolders(result)
            finishFolderLoad(request)
        } catch {
            guard canApplyFolderLoadResponse(request) else { return }
            rootStatus = FolderMetadataRefreshPresentation.refreshErrorStatus(for: error)
            mailboxSwitchRetryID = nil
            shouldRetryMailboxLoad = false
            shouldRetryFolderLoad = true
            finishFolderLoad(request)
        }
    }

    /// Batches IMAP's related header, arrival, and folder events so one server
    /// refresh produces at most one visible-list reload, metadata query, and
    /// Dock badge update per short burst.
    private func enqueueBackendEventRefresh(_ event: MailEvent) {
        pendingBackendEventRefresh.record(event)
        scheduleBackendEventRefreshIfNeeded()
    }

    private func scheduleBackendEventRefreshIfNeeded() {
        guard backendEventRefreshTask == nil else { return }
        backendEventRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            await applyPendingBackendEventRefresh()
        }
    }

    private func applyPendingBackendEventRefresh() async {
        backendEventRefreshTask = nil
        // A new compose window may have opened during the debounce interval.
        // Retain the batch and let dismissal resume it without blocking edits.
        guard !MailRootWorkBlockPolicy.shouldDeferBackendEventRefresh(
            hasPresentedSheet: navigation.presentedSheet != nil,
            activeComposeCompletionRequest: activeComposeCompletionRequest
        ) else { return }
        let batch = pendingBackendEventRefresh
        pendingBackendEventRefresh = MailRootBackendEventRefreshBatch()
        guard !batch.isEmpty else { return }
        guard canStartFolderLoad() else {
            pendingBackendEventRefresh = batch
            scheduleBackendEventRefreshIfNeeded()
            return
        }
        let reloadVisible = batch.affectsVisibleFolder(navigation.selectedFolderID)
        let draftFolderID = reloadVisible && selectedFolder?.role == .drafts ? navigation.selectedFolderID : nil
        let source = navigation.selectedSourceID
        if reloadVisible, draftFolderID == nil {
            navigation.requestReload()
        }
        if batch.requiresSourceSectionsRefresh {
            await loadSourceSections()
        } else {
            await refreshFolderMetadataAfterChange()
        }
        // Folder metadata advances the source revision. Start the Drafts list
        // and reader together after that change, in the original mailbox only.
        if let draftFolderID, navigation.selectedFolderID == draftFolderID, navigation.selectedSourceID == source {
            if navigation.presentedSheet != nil || activeComposeCompletionRequest != nil {
                shouldRefreshAfterSheetDismissal = true
            } else {
                navigation.requestReload()
            }
        }
        updateUnreadBadge()
    }

    private func refreshAfterSheetDismissalIfNeeded() async {
        guard navigation.presentedSheet == nil, activeComposeCompletionRequest == nil else { return }
        if !pendingBackendEventRefresh.isEmpty { scheduleBackendEventRefreshIfNeeded() }
        guard shouldRefreshAfterSheetDismissal else { return }
        if let folder = selectedFolder, folder.role == .drafts {
            // Coalesce the completion with late backend events. This queue also
            // retries when another folder load is still running.
            shouldRefreshAfterSheetDismissal = false
            enqueueBackendEventRefresh(.folderRefreshed(folderID: folder.id))
            return
        }
        guard canStartFolderLoad() else { return }
        shouldRefreshAfterSheetDismissal = false
        navigation.requestReload()
        await refreshFolderMetadataAfterChange()
    }

    private func subscribeToChanges() async {
        await withTaskGroup(of: Void.self) { group in
            for backend in backends {
                group.addTask {
                    for await event in backend.subscribeToChanges() {
                        await handleBackendEvent(event, from: backend)
                    }
                }
            }
        }
    }

    /// Surface a new-mail event to the local notification center. Gated
    /// on the user's `notificationsEnabled` preference and the cached
    /// authorization status — the notification center performs its own
    /// status check before scheduling, but we skip the work early when
    /// push is off.
    @MainActor
    private func postNewMailNotification(
        folderID: String,
        messageIDs: [String],
        backend: any MailBackend
    ) async {
        guard !messageIDs.isEmpty else { return }
        // Alert only for Inbox arrivals; sent mail, drafts, spam and trash
        // arrive as `.messagesAdded` in their own folders and must stay silent.
        guard let inboxFolderID = await (try? backend.folders())?
            .first(where: { $0.role == .inbox })?.id,
            NewMailNotificationPolicy.isEligibleLiveArrival(
                folderID: folderID,
                inboxFolderID: inboxFolderID,
                preview: nil
            )
        else { return }
        let settings = NotificationSettings.load()
        let decision = NewMailNotificationPolicy.decision(
            settings: settings,
            accountID: backend.account.id
        )
        #if os(macOS)
        let wantsDropDownPanel = settings.newMailPanelEnabled && newMailPanelController != nil
        #else
        let wantsDropDownPanel = false
        #endif
        guard decision.shouldDeliver || wantsDropDownPanel else { return }
        let folderName = folderDisplayName(folderID: folderID, backend: backend)
        // Populate the preview from the locally cached header. The header
        // cache is warmed by the same refresh that produced this
        // `.messagesAdded` event, so this is a fast, network-free lookup;
        // on a miss we fall back to the generic "New mail" body the
        // content policy synthesizes from an empty subject. Read through the
        // capability-gated extension service (ADR-0028) rather than a
        // concrete backend type.
        let supportsCachedHeaders = backend.extendedCapabilities.contains(.cachedMessageHeaders)
        let cachedProvider = supportsCachedHeaders
            ? backend.extensionService(CachedMessageHeaderProviding.self)
            : nil
        let mailboxID = await (try? backend.currentMailbox().id) ?? backend.account.id
        guard let candidate = await NewMailNotificationPolicy.windowAlert(
            messageIDs: messageIDs,
            folderID: folderID,
            inboxFolderID: inboxFolderID,
            filter: settings.alertFilter,
            sourceID: MailSourceID(accountID: backend.account.id, mailboxID: mailboxID),
            vipSettings: settingsStore.vipSenderSettings(),
            header: { await cachedProvider?.cachedMessageHeader(messageID: $0, folderID: folderID) }
        ) else { return }
        let messageID = candidate.messageID
        let preview = candidate.preview

        if decision.shouldDeliver {
            // A notification reply sends at once: Undo Send applies to the
            // compose window and the reader, which can show the Undo control.
            let allowsInlineReply = supportsCachedHeaders
                && backend.capabilities.contains(.smtpOAuth)
                && preview != nil
            await notificationCenter.postNewMailNotification(
                from: preview?.from ?? Correspondent(name: nil, email: ""),
                subject: preview?.subject ?? "",
                snippet: preview?.snippet ?? "",
                receivedAt: preview?.date ?? Date(),
                messageID: messageID,
                threadID: preview?.threadID,
                accountID: backend.account.id,
                folderID: folderID,
                folderName: folderName,
                showPreviews: decision.showPreviews,
                playSound: decision.playSound,
                allowsInlineReply: allowsInlineReply
            )
        }

        #if os(macOS)
        if let panelController = newMailPanelController {
            let route = NotificationMailRoute(
                accountID: backend.account.id,
                folderID: folderID,
                messageID: messageID
            )
            if let payload = NewMailPanelPolicy.payload(
                settings: settings,
                route: route,
                correspondent: preview?.from ?? Correspondent(name: nil, email: ""),
                subject: preview?.subject ?? "",
                snippet: preview?.snippet ?? "",
                receivedAt: preview?.date ?? Date()
            ) {
                let executor = notificationActionExecutor ?? NotificationActionExecutor(
                    backendsProvider: { backends }
                )
                let accountFolders: [Folder]
                if let cached = sourceSections.first(where: { $0.account.id == backend.account.id })?.folders {
                    accountFolders = cached
                } else {
                    accountFolders = await (try? backend.folders()) ?? []
                }
                let canArchive = NotificationActionExecutor.archiveDestinationFolder(in: accountFolders) != nil
                let resolvedSourceID = sourceSections
                    .first { $0.account.id == backend.account.id }?
                    .id ?? route.sourceID
                panelController.present(
                    payload: payload,
                    theme: theme,
                    canArchive: canArchive,
                    onArchive: {
                        Task { _ = await executor.archive(route: route) }
                    },
                    onMarkRead: {
                        Task { _ = await executor.markRead(route: route) }
                    },
                    onReply: {
                        NSApplication.shared.activate()
                        Task { @MainActor in
                            await openReplyComposer(for: route, cachedHeader: preview, fallbackSourceID: resolvedSourceID)
                        }
                    }
                )
            }
        }
        #endif
    }

    @MainActor
    private func consumePendingPanelReplyRouteIfReady() {
        guard canPresentCompose(),
              let route = AppSession.takePendingPanelReplyRoute() else { return }
        workspace?.open(.mail)
        Task { @MainActor in
            await openReplyComposer(
                for: route,
                cachedHeader: nil,
                fallbackSourceID: route.sourceID
            )
        }
    }

    @MainActor
    private func openReplyComposer(
        for route: NotificationMailRoute,
        cachedHeader: MessageHeader?,
        fallbackSourceID: MailSourceID?
    ) async {
        let resolvedSourceID = fallbackSourceID
            ?? sourceSections.first { $0.account.id == route.accountID }?.id
            ?? route.sourceID
        if let header = cachedHeader {
            presentReply(to: header, sourceID: resolvedSourceID)
            return
        }
        if let owner = backends.first(where: { $0.account.id == route.accountID }) {
            if let header = await owner
                .extensionService(CachedMessageHeaderProviding.self)?
                .cachedMessageHeader(messageID: route.messageID, folderID: route.folderID) {
                presentReply(to: header, sourceID: resolvedSourceID)
                return
            }
            if let resolvedSourceID,
               let folder = sourceSections
               .first(where: { $0.account.id == route.accountID })?
               .folders.first(where: { $0.id == route.folderID }),
               let cached = try? await owner.cachedMessageHeaders(in: folder, sourceID: resolvedSourceID),
               let header = cached.first(where: { $0.id == route.messageID }) {
                presentReply(to: header, sourceID: resolvedSourceID)
                return
            }
        }
        openNotificationRoute(route)
    }

    private func folderDisplayName(
        folderID: String,
        backend: any MailBackend
    ) -> String? {
        MailRootFolderNamePolicy.resolve(
            folderID: folderID,
            backendAccountID: backend.account.id,
            selectedAccountID: selectedBackend.account.id,
            selectedAccountFolders: folders,
            sourceSections: sourceSections
        )
    }

    @MainActor
    private func handleBackendEvent(_ event: MailEvent, from backend: any MailBackend) async {
        // Any backend event is a sign the session is alive — feed the watchdog's
        // heartbeat so outstanding root work isn't mistaken for stuck.
        bumpRootWorkProgress()
        switch event {
        case .outboxChanged:
            requestNoReplyFollowUpRefresh()
            guard ObjectIdentifier(backend) == ObjectIdentifier(selectedBackend) else { return }
            await refreshOutboxCount()
        case .folderRefreshed, .messagesAdded, .messagesRemoved, .messagesUpdated:
            if case .messagesRemoved(let folderID, let messageIDs) = event {
                navigation.unifiedInboxChange.send(.init(
                    origin: .backend(ObjectIdentifier(backend)), folderID: folderID, removed: Set(messageIDs)
                ))
                removeFromSpotlight(
                    accountID: backend.account.id,
                    folderID: folderID,
                    messageIDs: messageIDs
                )
            }
            if case .messagesRemoved(_, let removedIDs) = event, !removedIDs.isEmpty {
                notificationCenter.dismissDeliveredNewMailNotifications(
                    accountID: backend.account.id,
                    messageIDs: removedIDs
                )
            }
            if case .messagesUpdated(let updatedFolderID, let updatedIDs) = event,
               !updatedIDs.isEmpty,
               backend.extendedCapabilities.contains(.cachedMessageHeaders),
               let provider = backend.extensionService(CachedMessageHeaderProviding.self) {
                // One read for the whole change: a big sync can update hundreds of messages at once.
                let updates = await provider.cachedMessageHeaders(messageIDs: updatedIDs, folderID: updatedFolderID)
                let readIDs = updatedIDs.filter { updates[$0]?.isRead == true }
                if !updates.isEmpty {
                    navigation.unifiedInboxChange.send(.init(
                        origin: .backend(ObjectIdentifier(backend)), folderID: updatedFolderID, updated: updates
                    ))
                }
                if !readIDs.isEmpty {
                    notificationCenter.dismissDeliveredNewMailNotifications(
                        accountID: backend.account.id,
                        messageIDs: readIDs
                    )
                }
            }
            if case .messagesUpdated = event,
               navigation.consumeMatchingLocalReadEcho(for: event, accountID: backend.account.id) {
                return
            }
            if case .messagesAdded = event {
                signInCodeArrivalController?.handle(event, from: backend)
            }
            if case .messagesUpdated = event {
                // Flag-only updates (read/star) never add sent copies or replies.
            } else {
                requestNoReplyFollowUpRefresh()
            }
            let effects = MailRootAccountEventPolicy.mailboxEventEffects(
                for: event,
                eventAccountID: backend.account.id,
                selectedAccountID: selectedBackend.account.id
            )
            if effects.refreshBackgroundAccountState {
                if case .messagesAdded(let folderID, let messageIDs) = event,
                   effects.postNewMailNotification {
                    await postNewMailNotification(
                        folderID: folderID,
                        messageIDs: messageIDs,
                        backend: backend
                    )
                }
                enqueueBackgroundAccountRefresh(for: backend.account.id)
                return
            }
            guard effects.refreshVisibleContent else { return }
            guard !MailRootWorkBlockPolicy.shouldDeferBackendEventRefresh(
                hasPresentedSheet: navigation.presentedSheet != nil,
                activeComposeCompletionRequest: activeComposeCompletionRequest
            ) else {
                shouldRefreshAfterSheetDismissal = true
                return
            }
            enqueueBackendEventRefresh(event)
            if case .messagesAdded(let folderID, let messageIDs) = event {
                if !messageIDs.isEmpty {
                    NotificationCenter.default.post(name: .brevForegroundMailDidSync, object: nil)
                }
                if effects.postNewMailNotification {
                    await postNewMailNotification(
                        folderID: folderID,
                        messageIDs: messageIDs,
                        backend: backend
                    )
                }
            }
        case .mailboxChanged(let mailboxID):
            guard backend.account.id == selectedBackend.account.id,
                  MailRootMailboxChangedEventPolicy.shouldApplyEvent(
                      mailboxID: mailboxID,
                      currentMailboxID: activeMailboxID,
                      activeMailboxSwitchRequest: activeMailboxSwitchRequest
                  ) else {
                break
            }
            applyMailboxSwitch(to: mailboxID)
            activeMailboxSwitchRequest = nil
            await loadFolders()
        case .accountConnected, .accountDisconnected:
            // `AppSession` starts every disconnect, also when the user signs in again, and has already
            // handled it. A mail window must never sign an account out.
            break
        case .draftKeptSeparately:
            applyComposeCompletionFeedback(.topStatus(ComposeCompletionPresentation.draftKeptSeparatelyStatus))
        case .syncProgress(let completed, let total):
            // Only reflect progress for the account whose list is on screen,
            // so a background sync of another account doesn't show a bar over
            // the visible one.
            guard backend.account.id == selectedBackend.account.id else { return }
            statusBannerState.updateSyncProgress(completed: completed, total: total)
        }
    }
}

extension View {
    @ViewBuilder
    func brevMailFallbackToolbar<Content: ToolbarContent>(
        @ToolbarContentBuilder content: () -> Content
    ) -> some View {
        #if os(macOS)
        if BrevMailToolbarRuntime.usesNativeToolbar {
            self
        } else {
            toolbar(content: content)
        }
        #else
        toolbar(content: content)
        #endif
    }
}

#if os(macOS)
/// Drops SwiftUI's own sidebar toggle on macOS 26, where Brev shows a flat one
/// instead (#405). macOS 14 and 15 keep the system item, which has no glass
/// there. The modifier belongs on the column that contributes the item.
struct MacSystemSidebarToggleRemoval: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !BrevMailToolbarRuntime.usesNativeToolbar {
            content.toolbar(removing: .sidebarToggle)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
#endif

enum BrevMailToolbarRuntime {
    /// Read once: every toolbar item asks, and each look copied the whole process environment.
    static let usesNativeToolbar = usesNativeToolbar(environment: ProcessInfo.processInfo.environment)

    /// The native AppKit toolbar stays opt-in via `BREV_ENABLE_NATIVE_TOOLBAR=1`.
    ///
    /// It cannot be the default while this window also uses `.searchable`.
    /// SwiftUI's `AppKitWindowController` installs and KVO-observes the window's
    /// toolbar to host the search field; `BrevMailNativeToolbarBridge` assigns
    /// `window.toolbar` itself, so SwiftUI's later
    /// `removeObserver:forKeyPath:` throws on a toolbar it no longer owns and
    /// AppKit turns that into a launch crash. Measured at 2 crashes in 3 launches
    /// via the `open` path on macOS 26. Making this the default requires either
    /// moving search out of the toolbar or letting SwiftUI own the toolbar and
    /// contributing items to it, rather than replacing it.
    static func usesNativeToolbar(environment: [String: String]) -> Bool {
        environment["BREV_ENABLE_NATIVE_TOOLBAR"] == "1"
    }
}

extension MailRootStatus.Tone {
    var inlineStatusTone: BrevInlineStatusTone {
        switch self {
        case .info:
            return .info
        case .success:
            return .success
        case .warning:
            return .warning
        case .danger:
            return .danger
        }
    }
}

extension MailNavigationState.Sheet: Identifiable {
    public var id: Self { self }
}

/// Determinate progress of the visible account's multi-folder background
/// refresh. `completed` of `total` folders have synced.
struct MailSyncProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
}

/// Short-lived bottom toast for benign mail-root confirmations.
struct MailRootEphemeralToast: Equatable, Sendable, Identifiable {
    let id: UUID
    let message: String
    let tone: MailRootStatus.Tone

    init(id: UUID = UUID(), message: String, tone: MailRootStatus.Tone) {
        self.id = id
        self.message = message
        self.tone = tone
    }
}

/// Computes the warning/error toast shown after executing a confirmed Quick Sweep batch.
enum QuickSweepOutcomeToastPolicy {
    static func toast(
        movedCount: Int,
        missingDestinationCount: Int,
        providerFailureCount: Int,
        missingUndoCount: Int,
        firstProviderError: String?
    ) -> MailRootEphemeralToast? {
        let failedCount = missingDestinationCount + providerFailureCount
        guard failedCount > 0 || (movedCount > 0 && missingUndoCount > 0) else { return nil }
        guard movedCount > 0 else {
            let reason = missingDestinationCount > 0
                ? String(localized: "The account has no folder for them.", bundle: .module)
                : firstProviderError
            return MailRootEphemeralToast(
                message: [String(localized: "Couldn't clean up \(failedCount) messages.", bundle: .module), reason]
                    .compactMap { $0 }.joined(separator: " "),
                tone: .danger
            )
        }
        var sentences = [
            failedCount > 0
                ? String(localized: "Cleaned up \(movedCount) messages, but \(failedCount) couldn't be moved.", bundle: .module)
                : WorkflowUndoText.cleanedUp(movedCount) + "."
        ]
        if missingUndoCount >= movedCount {
            sentences.append(String(localized: "This cannot be undone.", bundle: .module))
        } else if missingUndoCount > 0 {
            sentences.append(String(localized: "\(missingUndoCount) of them can't be undone.", bundle: .module))
        }
        return MailRootEphemeralToast(message: sentences.joined(separator: " "), tone: .warning)
    }
}

/// Size of the reply docked under the reader (#302).
enum MailRootInlineReplyLayout {
    /// Tall enough for the action row, From/To/Subject and a few body lines;
    /// the reader keeps the rest of the pane.
    static let height: CGFloat = 360
}

/// Defers building the reader toolbar overflow menu until opened (#269).
private struct ReaderToolbarDeferredMenu<Content: View>: View {
    @ViewBuilder let build: () -> Content

    var body: some View {
        build()
    }
}

/// Observes only the selected message's flag state in its own leaf view so
/// stepping between unflagged messages never rebuilds the detail toolbar (#269).
private struct ReaderToolbarFlagButton: View {
    let navigation: MailNavigationState
    let isDisabled: Bool
    let showsSingleKeyHints: Bool
    let onToggle: (MessageHeader) -> Void

    var body: some View {
        let isFlagged = navigation.selectedHeaderCommandSummary?.isFlagged ?? false
        let title = isFlagged
            ? String(localized: "Unflag", bundle: .module)
            : String(localized: "Flag", bundle: .module)
        let symbol = isFlagged ? "flag.slash" : "flag"
        Button {
            guard let header = navigation.selectedHeader else { return }
            onToggle(header)
        } label: {
            Image(systemName: symbol)
        }
        .disabled(isDisabled)
        .accessibilityLabel(title)
        .help(MailSingleKeyShortcut.star.help(title, enabled: showsSingleKeyHints))
    }
}

#if os(macOS)
/// Isolates the reader toolbar's snooze toggle in its own leaf view. When no
/// messages are snoozed, it avoids observing `navigation.selectedHeader` altogether (#269).
private struct ReaderToolbarSnoozeButton: View {
    let navigation: MailNavigationState
    let hasAnySnoozes: Bool
    let isDisabled: Bool
    let showsSingleKeyHints: Bool
    let isSnoozed: (MessageHeader) -> Bool
    let onToggle: (MessageHeader) -> Void

    var body: some View {
        let snoozed = hasAnySnoozes && (navigation.selectedHeader.map(isSnoozed) ?? false)
        let title = snoozed
            ? String(localized: "Unsnooze", bundle: .module)
            : String(localized: "Snooze…", bundle: .module)
        let symbol = snoozed ? "alarm.waves.left.and.right" : "clock"
        Button {
            guard let header = navigation.selectedHeader else { return }
            onToggle(header)
        } label: {
            Image(systemName: symbol)
        }
        .disabled(isDisabled)
        .accessibilityLabel(title)
        .help(MailSingleKeyShortcut.snooze.help(title, enabled: showsSingleKeyHints))
    }
}

/// Leaf view hosting the collapsible macOS list search field so keystroke
/// mutations to `navigation.searchText` stay isolated from `BrevMailRootView`.
private struct MacListSearchBarLeaf: View {
    @Bindable var navigation: MailNavigationState
    let isInbox: Bool
    @Binding var isSearchFieldToggledOpen: Bool
    @Binding var lastEmptySearchAutoCollapseAt: Date?
    @State private var hasEditedSearch = false

    var body: some View {
        let hasActiveQuery = navigation.hasActiveSearch
        MessageListSearchField(
            text: $navigation.searchText,
            prompt: MessageListSearchFieldPolicy.searchPrompt(
                platform: .macOS,
                searchesInbox: navigation.isUnifiedInboxSelected || (isInbox && !navigation.searchAllMailboxes)
            ),
            // Programmatic queries (e.g. "Show All from Sender") reveal the bar
            // without stealing keyboard focus from the result list unless the
            // user explicitly opened or focused search.
            focusRequestID: isSearchFieldToggledOpen ? navigation.searchFocusRequestID : 0,
            onBeginEditing: {
                hasEditedSearch = true
                isSearchFieldToggledOpen = true
                navigation.cancelPendingMessageListFocusRequest()
            },
            onEndEditing: {
                // Initial window focus changes must not dismiss the default field.
                guard hasEditedSearch else { return }
                if MessageListSearchExpansionPolicy.shouldCollapseOnEndEditing(query: navigation.searchText) {
                    if isSearchFieldToggledOpen {
                        lastEmptySearchAutoCollapseAt = Date()
                    }
                    isSearchFieldToggledOpen = false
                }
            },
            onCancel: {
                isSearchFieldToggledOpen = false
            }
        )
        .padding(.horizontal, BrevSpacing.md)
        .padding(.top, BrevSpacing.xs)
        .padding(.bottom, hasActiveQuery ? BrevSpacing.xxs : BrevSpacing.sm)
    }
}
#else
struct MailCompactListHeading: View {
    let title: String
    let subtitle: String?
    let unreadCount: Int?
    let isCompactWidth: Bool
    let maxWidth: CGFloat?

    @Environment(\.brevTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: title)
                .font(isCompactWidth ? .title3.bold() : .headline)
                .minimumScaleFactor(MailRootMessageListTitlePolicy.compactHeadingTitleMinimumScaleFactor)
                .layoutPriority(1)
            if let subtitle {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: subtitle)
                    if let unread = MailRootMessageListTitlePolicy.subtitle(unreadCount: unreadCount) {
                        Text(verbatim: unread)
                    }
                    if let unreadCount, unreadCount > 0 {
                        Text(unreadCount, format: .number)
                    }
                }
                .truncationMode(.middle)
                .font(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityLabel(Text(verbatim: subtitle))
            }
        }
        .lineLimit(1)
        // A principal item taller or wider than the space between
        // toolbar controls disappears entirely at accessibility sizes.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(maxWidth: maxWidth)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Warms one shared reader `WKWebView` and its `WKContentRuleList`s while the
/// iPhone inbox sits idle, isolated in a leaf view so `BrevMailRootView` reads
/// no extra environment or preferences.
private struct CompactReaderWebViewPrewarmer: View {
    let recycler: ThreadWebViewStoreRecycler

    @Environment(\.htmlBodyRenderTarget) private var renderTarget
    @BrevPreference(MailboxViewPreferenceKey.useRichRenderer) private var useRichRenderer = true

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear {
                guard renderTarget == .webView, useRichRenderer, recycler.trackedStoreCount == 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                    guard renderTarget == .webView, useRichRenderer, recycler.trackedStoreCount == 0 else { return }
                    recycler.prewarmSpare(minimumDetachedCount: 1)
                }
            }
    }
}
#endif
