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

import AppKit
import AuthenticationServices
import BrevBackend
import BrevCalendar
import BrevDesign
import BrevExamplePlugin
import BrevGmail
import BrevMail
import BrevMicrosoftGraph
import BrevPlugins
import BrevSettings
import BrevSyncEngine
import BrevThemes
import BrevWidgets
import SwiftUI
import UserNotifications

/// Brev's macOS app entry point.
///
/// Uses the IMAP/SMTP backend (ADR-0001). The app holds an `AppSession`
/// that swaps between `LoginView` and `BrevMailRootView` once a
/// real `MailBackend` is connected.
struct BrevApp: App {
    @NSApplicationDelegateAdaptor(BrevMacOSAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var session: AppSession
    @State private var updateController = MacUpdateController()
    @State private var networkMonitor = NetworkReachabilityMonitor()
    @State private var launch = LaunchProgress()
    @State private var isShowingPrivacyOnboardingSheet = false
    @State private var settingsMailboxContextStore = SettingsMailboxContextStore()
    /// Finds the mail window that shows Settings when a menu or another window asks for it.
    @State private var mailWindowSettings = MailWindowSettings()
    /// A link for the Settings window of its own.
    @State private var settingsSectionRequest: SettingsSection?
    @State private var accountSetupRequest: MailAccountSetupRequest?
    @State private var pendingComposePrefill: ComposePrefill?
    @State private var pendingNotificationRoute: NotificationMailRoute?
    @State private var showRestoreErrorAlert = false
    /// Menu-bar presence mirrors the per-device setting (ADR-0075); reconciled
    /// on launch and whenever the background-mail or fetch-interval keys change.
    @State private var backgroundMailInserted = NotificationSettings.load().backgroundMailEnabled
    /// Hoisted so brev://event deep links can reveal a record in the
    /// shared instance (#10); the Calendar window renders this model.
    @State private var calendarBrowsingModel: CalendarBrowsingModel
    /// Hoisted so brev://contact deep links can reveal a record in the
    /// shared instance (#10); the Contacts window renders this model.
    @State private var contactsBrowsingModel: ContactsBrowsingModel
    /// Hoisted so brev://task deep links can reveal a record in the
    /// shared instance (#12); the Tasks window renders this model.
    @State private var tasksBrowsingModel: TasksBrowsingModel
    @State private var calendarEditingModel: CalendarEditingModel
    @State private var contactsEditingModel: ContactsEditingModel
    @State private var tasksEditingModel: TasksEditingModel
    @State private var senderContactActions: MailSenderContactActions
    @State private var inviteReconciler: CalendarInviteReconciler
    private let browserLinkOpener = BrowserLinkOpener()

    init() {
        ContactsAccessPolicy.applyProcessWidePolicy()
        // Opt-in iCloud preference sync (ADR-0056); a no-op until the
        // user enables it in Settings → Privacy.
        if !IsolatedMockConfiguration.isRequested() {
            PreferenceSyncController.standard.activate()
        }
        let session = AppSession.makeDefault()
        _session = State(initialValue: session)
        _calendarBrowsingModel = State(
            initialValue: CalendarBrowsingModel(
                coordinator: session.pimSourceCoordinator,
                collectionService: session.pimCollectionService,
                eventSyncService: session.pimEventSyncService
            )
        )
        _contactsBrowsingModel = State(
            initialValue: ContactsBrowsingModel(
                coordinator: session.pimSourceCoordinator,
                collectionService: session.pimCollectionService,
                contactSyncService: session.pimContactSyncService
            )
        )
        _tasksBrowsingModel = State(
            initialValue: TasksBrowsingModel(
                coordinator: session.pimSourceCoordinator,
                collectionService: session.pimCollectionService,
                taskSyncService: session.pimTaskSyncService
            )
        )
        let contactsEditing = ContactsEditingModel(
            writeService: session.pimContactWriteService,
            coordinator: session.pimSourceCoordinator,
            collectionService: session.pimCollectionService
        )
        _calendarEditingModel = State(
            initialValue: CalendarEditingModel(
                writeService: session.pimEventWriteService,
                coordinator: session.pimSourceCoordinator,
                collectionService: session.pimCollectionService,
                driveFeature: session.googleDriveFeature
            )
        )
        _contactsEditingModel = State(initialValue: contactsEditing)
        _tasksEditingModel = State(
            initialValue: TasksEditingModel(
                writeService: session.pimTaskWriteService,
                coordinator: session.pimSourceCoordinator,
                collectionService: session.pimCollectionService
            )
        )
        _senderContactActions = State(
            initialValue: MailSenderContactActions(
                coordinator: session.pimSourceCoordinator,
                contactSyncService: session.pimContactSyncService,
                collectionService: session.pimCollectionService,
                editing: contactsEditing
            )
        )
        _inviteReconciler = State(
            initialValue: CalendarInviteReconciler(
                coordinator: session.pimSourceCoordinator,
                eventSyncService: session.pimEventSyncService,
                collectionService: session.pimCollectionService,
                writeService: session.pimEventWriteService
            )
        )
    }

    private var isShowingAddAccountSheet: Bool { accountSetupRequest != nil }

    var body: some Scene {
        WindowGroup(id: BrevWindowID.main) {
            Group {
                if AppSessionRestorePresentationPolicy.shouldShowMailboxRoot(
                    visibleBackendCount: session.visibleBackends.count,
                    isRestoringSession: session.isRestoringSession
                ) {
                    BrevMailRootView(
                        backends: session.visibleBackends,
                        currentBackendsProvider: { session.visibleBackends },
                        aiBackends: session.aiBackends,
                        aiBackendsGeneration: session.aiBackendsGeneration,
                        onDeviceThreadTriageStore: session.onDeviceThreadTriageStore,
                        onChangeTheme: { newTheme in
                            session.theme = newTheme
                        },
                        onOpenSettings: { openSettings() },
                        onOpenAISettings: { openSettings(.aiWriter) },
                        onOpenAccountSettings: { openSettings(.accounts) },
                        onOpenProfileSettings: { openSettings(.profiles) },
                        onOpenSmartViewSettings: { openSettings(.smartViews) },
                        onRequestReauthentication: { account in
                            guard session.reauthenticate(account: account) == .credentialsRequired else {
                                return
                            }
                            accountSetupRequest = MailAccountSetupRequest(emailAddress: account.emailAddress)
                        },
                        onOpenCalendar: { openWindow(id: BrevWindowID.calendar) },
                        onOpenContacts: { openWindow(id: BrevWindowID.contacts) },
                        onOpenTasks: { openWindow(id: BrevWindowID.tasks) },
                        onSettingsMailboxContextChange: { settingsMailboxContextStore.update($0) },
                        onAddAccount: {
                            accountSetupRequest = MailAccountSetupRequest()
                        },
                        signatureContextProvider: { account in
                            AppSessionFactory.composeSignatureContext(for: account)
                        },
                        composeSecurityDefaultsProvider: { account in
                            AppSessionFactory.composeSecurityDefaults(for: account)
                        },
                        trustedSigningIdentityCountProvider: { account in
                            AppSessionFactory.trustedSigningIdentityCount(for: account)
                        },
                        trustedEncryptionIdentityCountProvider: { account in
                            AppSessionFactory.trustedEncryptionIdentityCount(for: account)
                        },
                        pendingComposePrefill: $pendingComposePrefill,
                        pendingNotificationRoute: $pendingNotificationRoute,
                        initialMailboxSelectionAccountID: session.pendingInitialMailboxSelectionAccountID,
                        onFinishInitialMailboxSelection: session.finishInitialMailboxSelection(for:),
                        backgroundMail: session.backgroundMail,
                        notificationActionExecutor: session.notificationActionExecutor,
                        newMailPanelController: session.newMailPanelController,
                        signInCodeArrivalController: session.signInCodeArrivalController,
                        pimSyncScheduler: session.pimSyncScheduler,
                        localBackend: session.localBackend,
                        onLocalFoldersChanged: { session.refreshLocalFolders() },
                        calendarEditing: calendarEditingModel,
                        senderContactActions: senderContactActions,
                        inviteReconciler: inviteReconciler,
                        driveFeature: session.googleDriveFeature,
                        spotlightIndexer: session.spotlightIndexer,
                        agentMemoryStore: session.agentMemoryStore,
                        calendarSnapshotProvider: { await session.cachedCalendarSnapshot() },
                        proactiveDailyBriefGenerator: session.proactiveDailyBriefGenerator,
                        mailboxToolRuntime: session.mailboxToolRuntime,
                        availableAssistants: session.availableAssistants,
                        onSelectAssistant: { assistant, accountID in
                            Task {
                                await session.selectAssistant(assistant, forAccountID: accountID)
                            }
                        }
                    )
                    .frame(minWidth: 960, minHeight: 600)
                    .settingsInMailWindow(mailWindowSettings) { host, sectionRequest in
                        settingsView(sectionRequest: sectionRequest).hosted(in: host)
                    }
                    .brevWorkspace(
                        session: session, calendar: calendarBrowsingModel, contacts: contactsBrowsingModel,
                        tasks: tasksBrowsingModel,
                        onOpenSettings: { openSettings($0) }
                    )
                    .environment(\.openURL, browserOpenURLAction)
                    .networkMonitor(networkMonitor)
                } else if AppSessionRestorePresentationPolicy.shouldShowRestoreProgress(
                    visibleBackendCount: session.visibleBackends.count,
                    isRestoringSession: session.isRestoringSession,
                    sessionRestoreAttempted: launch.sessionRestoreAttempted
                ) {
                    BrevProgressSurface(label: "Restoring mailbox…")
                        .frame(minWidth: 960, minHeight: 600)
                } else {
                    LoginView(session: session)
                        .frame(minWidth: 960, minHeight: 600)
                }
            }
            .brevRootAppearance(session: session)
            .brevRestoresWindowFrame(named: "BrevMainWindow")
            .background(BrevWindowSurfaceBackground(role: .mainWindow).ignoresSafeArea())
            .brevWindowTranslucency(windowRole: .mainWindow)
            .brevTransparentWindowToolbarBackground(theme: session.theme)
            .brevHiddenWindowTitle()
            .alert(
                String(localized: "Couldn't connect all your accounts"),
                isPresented: $showRestoreErrorAlert
            ) {
                Button(String(localized: "Open Settings")) {
                    session.clearAccountRestoreErrors()
                    openSettings(.accounts, isClosingAlert: true)
                }
                Button(String(localized: "Dismiss"), role: .cancel) {
                    session.clearAccountRestoreErrors()
                }
            } message: {
                Text(
                    String(
                        localized: "Sign in to them again or remove them in Settings → Accounts."
                    )
                )
            }
            .sheet(item: $accountSetupRequest) { request in
                MailAccountSetupSheet(session: session, initialEmailAddress: request.emailAddress) {
                    accountSetupRequest = nil
                }
                .brevRootAppearance(session: session)
            }
            .accountSourceOnboarding(session: session, isAvailable: !isShowingAddAccountSheet)
            .sheet(
                isPresented: $isShowingPrivacyOnboardingSheet,
                onDismiss: {
                    if !PrivacyOnboardingSettings.load().hasCompletedOnboarding {
                        PrivacyOnboardingChoices.keepPrivacyDefaults()
                    }
                }
            ) {
                PrivacyOnboardingSheet(
                    mode: .firstRun,
                    onAIProviderConfigurationChanged: {
                        await session.reloadConfiguredAIBackends()
                    },
                    onDismiss: {
                        isShowingPrivacyOnboardingSheet = false
                    }
                )
                .brevTheme(session.theme)
            }
            .sheet(
                item: Binding(
                    get: { session.mcpApprovalCoordinator.activeRequest },
                    set: { next in
                        if next == nil {
                            session.mcpApprovalCoordinator.denyActiveRequest()
                        }
                    }
                )
            ) { request in
                MCPApprovalSheetView(
                    request: request,
                    onApprove: { session.mcpApprovalCoordinator.approveActiveRequest() },
                    onDeny: { session.mcpApprovalCoordinator.denyActiveRequest() }
                )
                .brevTheme(session.theme)
            }
            .task {
                // A mailto: launch URL can arrive in the app delegate before
                // this view subscribes to the notification below; drain it here.
                consumePendingMailtoURL()
                consumePendingBrevURL()
                // An App Intent can enqueue a compose request while the
                // app was still launching; drain it once accounts exist.
                consumeIntentHandoff()
                await session.ensureAccountsRestored()
                launch.sessionRestoreAttempted = true
                let storedAccountBackendIdentifiers = await (session.accountStore.accounts).map(\.backendIdentifier)
                // Runs before anything can be sent, using the stored accounts as the
                // existing-install marker.
                ComposeUndoSendDefaultMigration.run(
                    hasExistingAccounts: storedAccountBackendIdentifiers.contains { $0 != BrevAccount.demoBackendIdentifier }
                )
                launch.didStartWithoutAccounts = PrivacyOnboardingPresentationPolicy.didStartWithoutAccounts(
                    storedAccountBackendIdentifiers: storedAccountBackendIdentifiers,
                    visibleBackendIdentifiers: session.visibleBackends.map(\.account.backendIdentifier),
                    demoBackendIdentifier: BrevAccount.demoBackendIdentifier,
                    accountRestoreErrorCount: session.accountRestoreErrors.count,
                    canRetrySessionRestore: session.canRetrySessionRestore
                )
                session.installNotificationActionHandlers(on: appDelegate.notificationDelegate)
                appDelegate.notificationDelegate.onOpenSettings = {
                    Task { @MainActor in
                        NSApplication.shared.activate()
                        openSettings(.notifications)
                    }
                }
                session.startReconnectMutationReplay(monitor: networkMonitor)
                if !IsolatedMockConfiguration.isRequested() {
                    session.startSleepWakeLifecycle()
                }
                session.openMainWindowForPanelReply = showMailWindow
                session.syncBackgroundPanelSubscriptions()
                session.syncSignInCodeArrivalSubscriptions()
                BrevMacOSAppDelegate.currentSession = session
                if !session.accountRestoreErrors.isEmpty,
                   !session.visibleBackends.isEmpty {
                    showRestoreErrorAlert = true
                }
                // Out of the way of the launch: the window fills now, and these
                // read the Keychain.
                try? await Task.sleep(for: .seconds(3))
                reconcileBackgroundMail()
                if !IsolatedMockConfiguration.isRequested() {
                    Task.detached(priority: .utility) {
                        await RetiredSecurityMaterialMigration.run()
                        RetiredPushRelayCleanup.run()
                    }
                    await session.removeOldAgentBridge()
                }
            }
            .task {
                // Out of the way of the launch, and on its own: a mailbox that
                // can't be opened must not keep Brev from updating.
                try? await Task.sleep(for: .seconds(3))
                updateController.startIfConfigured()
            }
            .onAppear {
                session.mailboxWindowDidOpen()
            }
            .onDisappear {
                session.mailboxWindowDidClose()
            }
            .onChange(of: session.visibleBackends.map(\.account.id)) { _, _ in
                BrevMacOSAppDelegate.currentSession = session
                session.syncBackgroundPanelSubscriptions()
                session.syncSignInCodeArrivalSubscriptions()
                presentPrivacyOnboardingIfNeeded()
            }
            .onChange(of: session.pendingInitialMailboxSelectionAccountID) { _, _ in
                presentPrivacyOnboardingIfNeeded()
            }
            .onChange(of: session.pendingSourceSetupAccountID) { _, _ in
                presentPrivacyOnboardingIfNeeded()
            }
            .onChange(of: session.isSigningIn) { _, _ in
                presentPrivacyOnboardingIfNeeded()
            }
            .onChange(of: session.isRestoringSession) { _, _ in
                presentPrivacyOnboardingIfNeeded()
            }
            .onChange(of: isShowingAddAccountSheet) { _, isPresented in
                if !isPresented {
                    presentPrivacyOnboardingIfNeeded()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .brevDidReceiveMailtoURL)
            ) { _ in
                consumePendingMailtoURL()
            }
            .onChange(of: BrevIntentHandoff.shared.pendingComposePrefill) { _, _ in
                consumeIntentHandoff()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .brevDidReceiveDeepLinkURL)
            ) { _ in
                consumePendingBrevURL()
            }
            .modifier(BackgroundMailSettingsListener { reconcileBackgroundMail() })
            .onReceive(
                NotificationCenter.default.publisher(for: .brevNotificationSettingsDidChange)
            ) { _ in
                reconcileBackgroundMail()
            }
        }
        .defaultSize(width: 1440, height: 820)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button(String(localized: "Settings…")) {
                    openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appSettings) {
                Button(String(localized: "Check for Updates…")) {
                    updateController.settingsActions.performManualCheckIfAvailable()
                }
                .disabled(!updateController.settingsActions.isManualCheckAvailable)
            }
            // Window scenes register themselves in the Window menu's window
            // list automatically — a manual group here produced duplicates.
            BrevMailCommands(theme: session.theme, settingsSections: settingsSectionAvailability.visibleSections) {
                openSettings($0)
            }
        }

        Window("Calendar", id: BrevWindowID.calendar) {
            CalendarRootView(
                model: calendarBrowsingModel,
                editing: calendarEditingModel,
                onOpenSettings: { openSettings($0) }
            )
            .brevWindowTranslucency(windowRole: .settings)
            .brevTransparentWindowToolbarBackground(theme: session.theme)
            .brevHiddenWindowTitle()
            .environment(\.openURL, browserOpenURLAction)
            .brevRootAppearance(session: session)
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)

        Window("Contacts", id: BrevWindowID.contacts) {
            ContactsRootView(
                model: contactsBrowsingModel,
                editing: contactsEditingModel,
                onOpenSettings: { openSettings($0) }
            )
            .brevWindowTranslucency(windowRole: .settings)
            .brevTransparentWindowToolbarBackground(theme: session.theme)
            .brevHiddenWindowTitle()
            .environment(\.openURL, browserOpenURLAction)
            .brevRootAppearance(session: session)
        }
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)

        Window("Tasks", id: BrevWindowID.tasks) {
            TasksRootView(
                model: tasksBrowsingModel,
                editing: tasksEditingModel,
                onOpenSettings: { openSettings($0) }
            )
            .brevWindowTranslucency(windowRole: .settings)
            .brevTransparentWindowToolbarBackground(theme: session.theme)
            .brevHiddenWindowTitle()
            .environment(\.openURL, browserOpenURLAction)
            .brevRootAppearance(session: session)
        }
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)

        Window("Brev Settings", id: BrevWindowID.settings) {
            BuiltWhenShown { settingsView(sectionRequest: $settingsSectionRequest) }
                .brevWindowTranslucency(windowRole: .settings)
                .brevTransparentWindowToolbarBackground(theme: session.theme)
                .brevHiddenWindowTitle()
                .environment(\.openURL, browserOpenURLAction)
                .brevRootAppearance(session: session)
        }
        .defaultSize(width: 1020, height: 720)
        .windowResizability(.contentMinSize)

        Window("Keyboard Shortcuts", id: BrevWindowID.keyboardShortcuts) {
            KeyboardShortcutsHelpView()
                .brevRootAppearance(session: session)
        }
        .windowResizability(.contentSize)

        // ADR-0075: the visible proof that background checking is active.
        MenuBarExtra(isInserted: $backgroundMailInserted) {
            BuiltWhenShown {
                BackgroundMailStatusView(
                    presentation: BackgroundMailStatusPresentation(coordinator: session.backgroundMail),
                    onOpenInbox: { source in
                        session.backgroundMail.requestInbox(source)
                        showMailWindow()
                    },
                    onNewMessage: session.visibleBackends.isEmpty ? nil : { source in
                        session.backgroundMail.requestNewMessage(from: source)
                        showMailWindow()
                    },
                    onCheckNow: {
                        Task { await session.backgroundMail.refreshNow() }
                    },
                    onOpenBrev: showMailWindow,
                    onQuitBrev: {
                        // Goes through `applicationShouldTerminate`, keeping the
                        // scheduled-send warning and the bounded cache flush.
                        NSApp.terminate(nil)
                    }
                )
            }
            .environment(\.openURL, browserOpenURLAction)
        } label: {
            BuiltWhenShown {
                let unread = session.backgroundMail.menuUnreadCount
                Image(systemName: "envelope")
                    .accessibilityLabel("Brev")
                if unread > 0 {
                    Text(verbatim: String(unread))
                }
            }
        }
        .menuBarExtraStyle(.menu)
    }

    /// Shows Settings in the mail window, at `section` or where someone left it. Settings
    /// gets a window of its own while nobody is signed in, or while a reply, an editor or
    /// a sheet needs the mail window.
    private func openSettings(_ section: SettingsSection? = nil, isClosingAlert: Bool = false) {
        let section = section.map(settingsSectionAvailability.fallback(for:))
        let hasOwnWindow = NSApp.windows.contains {
            $0.identifier?.rawValue.hasPrefix(BrevWindowID.settings) == true && $0.isVisible
        }
        if !hasOwnWindow, mailWindowSettings.open(section, isClosingAlert: isClosingAlert) { return }
        settingsSectionRequest = section
        openWindow(id: BrevWindowID.settings)
    }

    private func settingsView(sectionRequest: Binding<SettingsSection?>) -> SettingsView {
        SettingsView(
            accountStore: session.accountStore,
            activeTheme: $session.theme,
            sectionAvailability: settingsSectionAvailability,
            sectionRequest: sectionRequest,
            initialAccounts: session.visibleBackends.map(\.account),
            initialCurrentAccountID: session.backend?.account.id,
            mailboxContext: settingsMailboxContextStore.context,
            updateActions: updateController.settingsActions,
            updateRing: updateController.releaseRing,
            developerActions: DeveloperSettingsActions { _ in
                restartForDeveloperModeChange()
            },
            backendProvider: { accountID in session.backends[accountID] },
            pimSourceCoordinator: session.pimSourceCoordinator,
            pimCollectionService: session.pimCollectionService,
            pimEventSyncService: session.pimEventSyncService,
            pimContactSyncService: session.pimContactSyncService,
            pimTaskSyncService: session.pimTaskSyncService,
            onEnableGooglePIMFeature: { accountID, kind, allowEditing in
                _ = try await session.enableGooglePIMFeature(accountID: accountID, kind: kind, allowEditing: allowEditing)
            },
            onEnableGooglePIMWrite: { accountID, kind in
                _ = try await session.enableGooglePIMWriteFeature(accountID: accountID, kind: kind)
            },
            onReauthorizeGooglePIMSource: { accountID, kind in
                _ = try await session.reauthorizeGooglePIMSource(accountID: accountID, kind: kind)
            },
            onAddAccount: { accountSetupRequest = MailAccountSetupRequest() },
            onSignOut: { account in await session.signOut(account: account) },
            onRemoveAccount: { account, deleteLinkedSourceCache in
                await session.removeAccount(
                    account,
                    deleteLinkedSourceCache: deleteLinkedSourceCache
                )
            },
            linkedSourcesProvider: { accountID in
                await session.linkedPIMSources(for: accountID)
            },
            affectsOtherDevicesProvider: { account in
                await session.revokesProviderAccessOnRemoval(of: account)
            },
            onSignInRestoredAccount: { entry in
                accountSetupRequest = MailAccountSetupRequest(emailAddress: entry.account.emailAddress)
            },
            onAIProviderConfigurationChanged: {
                await session.reloadConfiguredAIBackends()
            },
            agentMemoryController: session.agentMemoryStore.settingsController(),
            onSignInCodeConsentChanged: { accountID in
                session.cancelSignInCodeArrival(accountID: accountID)
            },
            backgroundIndexingModel: session.backgroundIndexing.statusModel,
            onLocalFoldersChanged: { session.refreshLocalFolders() }
        )
        .localAssistant(session.localAssistantActions)
    }

    /// Reuse an existing mail window, including a minimized one.
    private func showMailWindow() {
        if let existing = NSApp.orderedWindows.first(where: {
            $0.identifier?.rawValue.hasPrefix(BrevWindowID.main) == true && ($0.isVisible || $0.isMiniaturized)
        }) {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: BrevWindowID.main)
        }
        NSApp.activate()
    }

    /// Mirrors `notifications.backgroundMailEnabled` into the menu-bar item
    /// and starts/stops the session's `BackgroundMailCoordinator` at the
    /// configured fetch interval. Restart-on-change is handled inside
    /// `start(interval:)`'s same-interval no-op.
    @MainActor
    private func reconcileBackgroundMail() {
        let settings = NotificationSettings.load()
        backgroundMailInserted = settings.backgroundMailEnabled
        if settings.backgroundMailEnabled {
            session.backgroundMail.start(
                interval: FetchScheduleSettings.load().interval.intervalSeconds
            )
        } else {
            session.backgroundMail.stop()
        }
        // PIM sources the user enabled sync on ride the same fetch
        // cadence, independent of the background-mail toggle — the
        // session-owned scheduler keeps sources fresh even while the
        // app only lives in the menu bar.
        session.pimSyncScheduler.start(
            interval: FetchScheduleSettings.load().interval.intervalSeconds
        )
    }

    @MainActor
    private func presentPrivacyOnboardingIfNeeded() {
        guard launch.sessionRestoreAttempted, !isShowingPrivacyOnboardingSheet else { return }
        let isDeveloperBuild: Bool = {
            #if DEBUG
            true
            #else
            false
            #endif
        }()
        let hasRealAccount = session.visibleBackends.contains {
            $0.account.backendIdentifier != BrevAccount.demoBackendIdentifier
        }
        let isDemoSession = !session.visibleBackends.isEmpty && !hasRealAccount
        let shouldPresent = PrivacyOnboardingPresentationPolicy.shouldPresentAfterFirstAccountSetup(
            hasCompletedOnboarding: PrivacyOnboardingSettings.load().hasCompletedOnboarding,
            isSuppressedByEnvironment: PrivacyOnboardingPresentationPolicy.isSuppressedByEnvironment(
                isDeveloperBuild: isDeveloperBuild
            ),
            isDemoSession: isDemoSession,
            didStartWithoutAccounts: launch.didStartWithoutAccounts,
            hasVisibleRealAccount: hasRealAccount,
            isSigningIn: session.isSigningIn,
            isRestoringSession: session.isRestoringSession,
            hasPendingInitialMailboxSelection: session.pendingInitialMailboxSelectionAccountID != nil,
            hasOtherModalPresented: isShowingAddAccountSheet
                || session.pendingSourceSetupAccountID != nil
                || showRestoreErrorAlert
                || session.mcpApprovalCoordinator.activeRequest != nil,
            hasExistingCustomizedSettings: PrivacyOnboardingChoices.hasExistingCustomizedSettings()
        )
        if shouldPresent {
            isShowingPrivacyOnboardingSheet = true
        }
    }

    private var browserOpenURLAction: OpenURLAction {
        OpenURLAction { url in
            if url.scheme?.lowercased() == "brev" {
                return handleIncomingURL(url) ? .handled : .discarded
            }
            if url.scheme?.lowercased() == "mailto",
               let prefill = ComposePrefill(mailtoURL: url) {
                pendingComposePrefill = prefill
                return .handled
            }
            return browserLinkOpener.open(url)
        }
    }

    /// Drains a compose request an App Intent left on the in-process
    /// handoff into the normal compose-prefill presentation path.
    private func consumeIntentHandoff() {
        if let prefill = BrevIntentHandoff.shared.pendingComposePrefill {
            pendingComposePrefill = prefill
            BrevIntentHandoff.shared.clearComposePrefill()
        }
    }

    /// Turns a `mailto:` URL handed to the app delegate (Brev as default
    /// email reader, or `open mailto:...`) into a pending compose prefill.
    private func consumePendingMailtoURL() {
        guard let url = BrevMacOSAppDelegate.takePendingMailtoURL(),
              let prefill = ComposePrefill(mailtoURL: url) else {
            return
        }
        pendingComposePrefill = prefill
    }

    /// Parses a Brev deep link using the same shared compose/message routing
    /// policy as iOS. Invalid or unsupported routes are ignored safely.
    @discardableResult
    private func handleIncomingURL(_ url: URL) -> Bool {
        if let prefill = SharedComposePayload.prefill(from: url) {
            pendingComposePrefill = prefill
            return true
        }
        if let prefill = ComposePrefill(mailtoURL: url) {
            pendingComposePrefill = prefill
            return true
        }
        if let route = NotificationRoutingPolicy.route(from: url) {
            pendingNotificationRoute = route
            return true
        }
        if let link = PIMDeepLinkPolicy.link(from: url) {
            // The window opens first so the reveal lands on a live
            // surface; the models are shared, so a link delivered while
            // the window is closed still selects the record for when
            // it opens.
            switch link {
            case .event(let id):
                openWindow(id: BrevWindowID.calendar)
                Task { await calendarBrowsingModel.revealEvent(id: id) }
            case .contact(let id):
                openWindow(id: BrevWindowID.contacts)
                Task { await contactsBrowsingModel.revealContact(id: id) }
            case .task(let id):
                openWindow(id: BrevWindowID.tasks)
                Task { await tasksBrowsingModel.revealTask(id: id) }
            }
            return true
        }
        return false
    }

    private func consumePendingBrevURL() {
        guard let url = BrevMacOSAppDelegate.takePendingBrevURL() else { return }
        handleIncomingURL(url)
    }

    private var settingsSectionAvailability: SettingsSectionAvailability {
        #if DEBUG
        .macOSDeveloperDirectDownload
        #else
        .macOSDirectDownload
        #endif
    }

    @MainActor
    private func restartForDeveloperModeChange() {
        #if DEBUG
        let clearEnvironment = Process()
        clearEnvironment.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        clearEnvironment.arguments = ["unsetenv", "BREV_USE_MOCK"]
        try? clearEnvironment.run()
        clearEnvironment.waitUntilExit()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundleURL.path]
        try? process.run()
        NSApplication.shared.terminate(nil)
        #else
        // The developer section is only offered in DEBUG builds
        // (`settingsSectionAvailability`); a release build must never
        // self-relaunch or mutate the launchd environment.
        assertionFailure("Developer-mode restart is unavailable outside DEBUG builds")
        #endif
    }
}

/// What the app has found out during this launch.
///
/// Observed, so a change only updates a view that is showing it. A state of the app updates the whole mail window.
@MainActor
@Observable
private final class LaunchProgress {
    var sessionRestoreAttempted = false
    var didStartWithoutAccounts = false
}

/// Builds the content of a window or the menu bar item in a body of its own, once it is on screen.
///
/// SwiftUI builds what is in `Window` and `MenuBarExtra` together with the app's body, even while it is closed.
/// Each change to something it reads there would go through the app and the whole mail window again.
private struct BuiltWhenShown<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
    }
}

/// Runs an action when background mail is switched on or off, or when its interval changes.
///
/// SwiftUI can't follow a single setting whose key has a dot in it. Whatever holds the `AppStorage` is updated at every
/// write to any setting. Here that is only this modifier. In the app it was the whole mail window.
private struct BackgroundMailSettingsListener: ViewModifier {
    @AppStorage(NotificationSettings.backgroundMailEnabledStorageKey) private var isEnabled = false
    @AppStorage(FetchScheduleSettings.Key.interval) private var interval = FetchScheduleSettings.defaults.interval.rawValue
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isEnabled) { action() }
            .onChange(of: interval) { action() }
    }
}

enum BrevWindowID {
    static let main = "brev-main"
    static let settings = "brev-settings"
    static let calendar = "brev-calendar"
    static let contacts = "brev-contacts"
    static let tasks = "brev-tasks"
    static let keyboardShortcuts = "brev-keyboard-shortcuts"
}

final class BrevMacOSAppDelegate: NSObject, NSApplicationDelegate {
    /// Updated by `BrevApp` whenever the session or its visible backends change.
    /// Used by the background activity scheduler to know which accounts to poll.
    @MainActor static var currentSession: AppSession?

    /// Most recent `mailto:` URL delivered by Launch Services and not yet
    /// consumed by `BrevApp`. Held statically because the URL can arrive
    /// during a cold launch before the SwiftUI scene has subscribed to
    /// `.brevDidReceiveMailtoURL`.
    @MainActor private static var pendingMailtoURL: URL?
    @MainActor private static var pendingBrevURL: URL?

    /// Returns and clears the pending `mailto:` URL, if any.
    @MainActor static func takePendingMailtoURL() -> URL? {
        defer { pendingMailtoURL = nil }
        return pendingMailtoURL
    }

    /// Returns and clears a pending `brev://` URL, including one delivered
    /// before SwiftUI subscribed during a cold launch.
    @MainActor static func takePendingBrevURL() -> URL? {
        defer { pendingBrevURL = nil }
        return pendingBrevURL
    }

    private var backgroundScheduler: NSBackgroundActivityScheduler?

    /// Installed as `UNUserNotificationCenter.current().delegate` at launch so
    /// notification actions delivered during app startup are not silently dropped.
    /// `BrevMailRootView.setupNotifications()` detects this instance and wires
    /// its callbacks on it rather than replacing it.
    let notificationDelegate = BrevNotificationDelegate()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        #if DEBUG
        let isDeveloperBuild = true
        #else
        let isDeveloperBuild = false
        #endif
        if DeveloperSettings.isExamplePluginEnabled(isDeveloperBuild: isDeveloperBuild) {
            BrevPluginRegistry.shared.register(BrevExamplePlugin())
        }
        startBackgroundScheduler()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            Self.currentSession?.stopSleepWakeLifecycle()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { @MainActor in
            await BrevMacOSNotificationLifecycle.handleAppDidBecomeActive()
        }
    }

    // `applicationDidEnterBackground` is a UIKit method that AppKit never calls;
    // `applicationDidResignActive` is the NSApplicationDelegate counterpart to
    // `applicationDidBecomeActive` above. Wiring the handoff here is what
    // actually schedules the inbox-refresh reminder when the app stops being
    // active on macOS.
    func applicationDidResignActive(_ notification: Notification) {
        Task { @MainActor in
            await BrevMacOSNotificationLifecycle.handleAppDidEnterBackground()
        }
    }

    // MARK: URL handling

    /// Receives external URLs and keeps the existing main window in charge
    /// instead of letting SwiftUI spawn a new `WindowGroup` instance.
    ///
    /// Every matching URL is stored (last of each scheme wins, matching the
    /// single prefill/route slots downstream), so a `mailto:` and a `brev://`
    /// delivered in one open event both survive.
    func application(_ application: NSApplication, open urls: [URL]) {
        let matchingURLs = urls.filter { url in
            let scheme = url.scheme?.lowercased()
            return scheme == "mailto" || scheme == "brev"
        }
        guard !matchingURLs.isEmpty else { return }
        Task { @MainActor in
            for url in matchingURLs {
                switch url.scheme?.lowercased() {
                case "mailto":
                    Self.pendingMailtoURL = url
                    NotificationCenter.default.post(name: .brevDidReceiveMailtoURL, object: nil)
                case "brev":
                    Self.pendingBrevURL = url
                    NotificationCenter.default.post(name: .brevDidReceiveDeepLinkURL, object: nil)
                default:
                    continue
                }
            }
            NSApplication.shared.activate()
        }
    }

    // Brev sends scheduled mail while it runs, so quitting puts it off until the
    // next launch. Mail that needs a decision in the Outbox waits either way.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = Self.currentSession else { return .terminateNow }
        let waitingCount = MainActor.assumeIsolated {
            let backends: [any MailBackend] = Array(session.backends.values)
            return backends
                .compactMap { $0.extensionService(ScheduledSendManaging.self) }
                .reduce(0) { $0 + $1.pendingScheduledSends().count { $0.state != .needsReview } }
        }
        guard let message = ScheduleSendReliabilityPresentation.quitWarningMessage(waitingCount: waitingCount) else {
            flushLocalCachesThenTerminate(session)
            return .terminateLater
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit Brev?")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else {
            return .terminateCancel
        }
        flushLocalCachesThenTerminate(session)
        return .terminateLater
    }

    private var isFlushingBeforeTerminate = false

    /// `disconnect()` is only called on account switch/removal, so quit is the
    /// last chance to flush debounced header-cache writes. Best-effort: the
    /// flush races a 2-second budget so a stalled write can never block quit.
    /// Open compose windows are closed first so unsaved text is saved as a
    /// draft; that save gets its own bounded budget.
    private func flushLocalCachesThenTerminate(_ session: AppSession) {
        guard !isFlushingBeforeTerminate else { return }
        isFlushingBeforeTerminate = true
        Task { @MainActor in
            await MacComposeWindowTermination.closeComposeWindowsAndWaitForSaves(timeout: .seconds(5))
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await session.flushLocalCaches() }
                group.addTask { try? await Task.sleep(for: .seconds(2)) }
                await group.next()
                group.cancelAll()
            }
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
    }

    func applicationShouldSaveApplicationState(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldRestoreApplicationState(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: Background refresh

    private func startBackgroundScheduler() {
        // NSBackgroundActivityScheduler fires while the app is running
        // (including when it is not the frontmost app), but macOS does not
        // suspend apps the way iOS does, so this fires roughly every 15 min
        // while Brev is open. Closed-app delivery remains best effort (ADR-0037).
        let scheduler = NSBackgroundActivityScheduler(identifier: "eu.brevmail.background-refresh")
        scheduler.repeats = true
        scheduler.interval = 15 * 60
        scheduler.tolerance = 5 * 60
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            guard self != nil else {
                completion(.finished)
                return
            }
            Task { @MainActor in
                if let session = BrevMacOSAppDelegate.currentSession {
                    await session.notificationCoordinator.performBackgroundRefreshWithNotifications(
                        backends: session.visibleBackends
                    )
                }
                completion(.finished)
            }
        }
        backgroundScheduler = scheduler
    }
}

/// macOS-only bridge between the app delegate's lifecycle hooks and the
/// BrevMail notification surface.
@MainActor
enum BrevMacOSNotificationLifecycle {
    static func handleAppDidBecomeActive() async {
        let center = BrevLocalNotificationCenter()
        await center.currentAuthorizationStatus()
        center.clearAllDelivered()
        // Cancel any queued background "Checking for new mail…" reminder so it
        // doesn't fire as a banner while the user is actively in the app.
        center.cancelInboxRefreshReminder()
    }

    static func handleAppDidEnterBackground() async {
        // Real new-mail alerts are delivered directly by live sync and
        // `NewMailNotificationCoordinator`; avoid scheduling synthetic
        // "Checking for new mail…" banners on focus loss.
        let center = BrevLocalNotificationCenter()
        center.cancelInboxRefreshReminder()
    }
}

extension Notification.Name {
    /// Posted by `BrevMacOSAppDelegate` after storing an incoming `mailto:` URL.
    static let brevDidReceiveMailtoURL = Notification.Name("eu.brevmail.mailto.didReceive")
    /// Posted by `BrevMacOSAppDelegate` after storing an incoming `brev://` URL.
    static let brevDidReceiveDeepLinkURL = Notification.Name("eu.brevmail.deepLink.didReceive")
}

private extension View {
    func brevTransparentWindowToolbarBackground(theme: BrevTheme) -> some View {
        modifier(BrevWindowToolbarBackgroundModifier(theme: theme))
    }

    @ViewBuilder
    func brevHiddenWindowTitle() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            background(BrevWindowTitleVisibilityBridge())
        }
    }
}

private struct BrevWindowTitleVisibilityBridge: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        WindowTitleVisibilityView()
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        (nsView as? WindowTitleVisibilityView)?.hideWindowTitle()
    }

    private final class WindowTitleVisibilityView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideWindowTitle()
        }

        func hideWindowTitle() {
            window?.titleVisibility = .hidden
        }
    }
}

extension AppSession {
    /// Default session for the macOS app.
    @MainActor
    static func makeDefault() -> AppSession {
        #if DEBUG
        if IsolatedMockConfiguration.isRequested() {
            return AppSessionFactory.makeIsolatedMock(
                mockPersistenceDirectory: applicationSupportURL
                    .appendingPathComponent("Brev/MockScheduledSends/Isolated", isDirectory: true)
            )
        }
        #endif
        let gmailConfigurationStore = UserDefaultsGmailAccountConfigurationStore()
        let gmailConnector = GmailAccountConnector.standard(
            applicationSupportURL: applicationSupportURL,
            configurationStore: gmailConfigurationStore,
            tokenStore: KeychainTokenStore(),
            localSearchIndexFactory: { accountID in
                try? BrevSyncEngine(
                    databaseURL: BrevSyncEngine.defaultDatabaseURL(accountID: accountID),
                    cipher: .deviceKeychain()
                )
            },
            outboundMessagePreparer: OutboundMessagePreparerFactory.makeStandard()
        )
        let microsoftGraphConnector = MicrosoftGraphAccountConnector.standard(
            applicationSupportURL: applicationSupportURL,
            configurationStore: UserDefaultsMicrosoftGraphAccountConfigurationStore(),
            tokenStore: KeychainTokenStore()
        )
        return AppSessionFactory.makeDefault(
            configuration: AppSessionFactory.Configuration(
                applicationSupportURL: applicationSupportURL,
                oauthPresentationAnchor: oauthPresentationAnchor,
                localSearchIndex: { accountID in
                    try? BrevSyncEngine(
                        databaseURL: BrevSyncEngine.defaultDatabaseURL(accountID: accountID),
                        cipher: .deviceKeychain()
                    )
                },
                makeDemoBackend: {
                    let extraCount = MockBackend.configuredExtraMessageCount
                    let seeded = MockBackend.highVolumeSeed(
                        extraCount: extraCount,
                        baseFolders: MockBackend.previewFolders,
                        baseMessages: MockBackend.previewMessages,
                        accountEmail: BrevAccount.preview.emailAddress
                    )
                    return MockBackend(
                        capabilities: .full.union(.smtpOAuth),
                        folders: seeded.folders,
                        messagesByFolder: seeded.messagesByFolder,
                        persistenceDirectory: applicationSupportURL
                            .appendingPathComponent("Brev/MockScheduledSends/Demo", isDirectory: true)
                    )
                },
                googleOAuthAccountProvisioningCoordinator: { result in
                    let connected = try await gmailConnector.provision(result)
                    return AppSession.LoginResult(
                        backend: connected.backend,
                        account: connected.account
                    )
                },
                googleOAuthRestoreCoordinator: { account in
                    guard let connected = try await gmailConnector.restore(account) else { return nil }
                    return AppSession.LoginResult(
                        backend: connected.backend,
                        account: connected.account
                    )
                },
                googleOAuthRemovalCoordinator: { accountID in
                    try await gmailConnector.remove(accountID: accountID)
                },
                googlePIMEnablementCoordinator: { accountID, kind, write in
                    try await gmailConnector.enablePIMFeature(
                        accountID: accountID,
                        additionalScopes: GooglePIMScopes.scopes(for: kind, write: write),
                        authorize: { scopes in
                            try await GoogleOAuthFlow().signIn(
                                presentationContext: oauthPresentationAnchor(),
                                additionalScopes: scopes
                            )
                        }
                    )
                },
                googlePIMAccessTokenProvider: { accountID in
                    try await gmailConnector.accessToken(for: accountID)
                },
                // #14: Drive rides the shared grant — the drive.file
                // scope is unioned in only when the user confirms the
                // opt-in from an attachment action.
                googleDriveEnablementCoordinator: { accountID in
                    try await gmailConnector.enablePIMFeature(
                        accountID: accountID,
                        additionalScopes: [GoogleDriveClient.scope],
                        authorize: { scopes in
                            try await GoogleOAuthFlow().signIn(
                                presentationContext: oauthPresentationAnchor(),
                                additionalScopes: scopes
                            )
                        }
                    )
                },
                // Gmail auto-reply, filters and Block Sender need the settings
                // scope, which is requested only after the user confirms the prompt.
                googleMailSettingsEnablementCoordinator: { accountID in
                    try await gmailConnector.enablePIMFeature(
                        accountID: accountID,
                        additionalScopes: [gmailSettingsBasicScope],
                        authorize: { scopes in
                            try await GoogleOAuthFlow().signIn(
                                presentationContext: oauthPresentationAnchor(),
                                additionalScopes: scopes
                            )
                        }
                    )
                },
                googleDriveConfigurationProvider: { accountID in
                    await gmailConfigurationStore.configuration(for: accountID)
                },
                googleDrivePickerDeveloperKey:
                Bundle.main.object(
                    forInfoDictionaryKey: "BREV_GOOGLE_API_KEY"
                ) as? String ?? "",
                googleDrivePickerAppID:
                Bundle.main.object(
                    forInfoDictionaryKey: "BREV_GOOGLE_APP_ID"
                ) as? String ?? "",
                microsoftOAuthAccountProvisioningCoordinator: { result in
                    let connected = try await microsoftGraphConnector.provision(result)
                    return AppSession.LoginResult(
                        backend: connected.backend,
                        account: connected.account
                    )
                },
                microsoftOAuthRestoreCoordinator: { account in
                    guard let connected = try await microsoftGraphConnector.restore(account) else { return nil }
                    return AppSession.LoginResult(
                        backend: connected.backend,
                        account: connected.account
                    )
                },
                microsoftOAuthRemovalCoordinator: { accountID in
                    try await microsoftGraphConnector.remove(accountID: accountID)
                },
                microsoftOAuthScopes: MicrosoftGraphOAuthScopes.coreMailScopes
            )
        )
    }

    @MainActor
    private static func oauthPresentationAnchor() throws -> ASPresentationAnchor {
        guard let window = NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first else {
            throw MailBackendError.backendSpecific(message: String(localized: "Open a Brev window before you sign in."))
        }
        return window
    }
}

private var applicationSupportURL: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
}

private struct BrevWindowToolbarBackgroundModifier: ViewModifier {
    let theme: BrevTheme
    @AppStorage("window.transparentMainTitlebar") private var unifiedTitlebar = true

    @ViewBuilder
    func body(content: Content) -> some View {
        // A separate title bar needs its native backdrop; hiding it exposes
        // the clear window backing outside the SwiftUI content bounds.
        if #available(macOS 15.0, *) {
            content
                .toolbarBackground(theme.bgPrimary.color, for: .windowToolbar)
                .toolbarBackgroundVisibility(unifiedTitlebar ? .hidden : .visible, for: .windowToolbar)
        } else {
            content
                .toolbarBackground(theme.bgPrimary.color, for: .windowToolbar)
                .toolbarBackground(unifiedTitlebar ? .hidden : .visible, for: .windowToolbar)
        }
    }
}
