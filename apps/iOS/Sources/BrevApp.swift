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

import AuthenticationServices
import BackgroundTasks
import BrevBackend
import BrevCalendar
import BrevExamplePlugin
import BrevGmail
import BrevMail
import BrevMicrosoftGraph
import BrevPlugins
import BrevSettings
import BrevSyncEngine
import BrevThemes
import os
import SwiftUI
import UIKit
import UserNotifications

/// Brev's iOS app entry point.
///
/// Holds the `AppSession` (ADR-0066). When no account is signed in
/// the user sees `LoginView`; otherwise the mail UI. Account setup
/// uses the standards-first IMAP/SMTP backend per ADR-0028/ADR-0029.
@main
struct BrevApp: App {
    @UIApplicationDelegateAdaptor(BrevIOSAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: AppSession
    @State private var showSettings = false
    /// The Settings pane to open first, and whether compact Settings pushes it
    /// immediately. Set by the PIM covers' empty-state button (audit P1).
    @State private var settingsInitialSection: SettingsSection = .accounts
    @State private var settingsPushesInitialSection = false
    @State private var showCalendar = false
    @State private var showContacts = false
    @State private var showTasks = false
    @State private var networkMonitor = NetworkReachabilityMonitor()
    @State private var pendingComposePrefill: ComposePrefill?
    @State private var pendingNotificationRoute: NotificationMailRoute?
    @State private var sessionRestoreAttempted = false
    @State private var didStartWithoutAccounts = false
    @State private var isShowingPrivacyOnboardingSheet = false
    @State private var settingsMailboxContext = SettingsMailboxContext()
    @State private var isShowingAddAccountSheet = false
    @State private var showRestoreErrorAlert = false
    /// Hoisted so brev://event deep links can reveal a record in the
    /// shared instance (#10); the Calendar cover renders this model.
    @State private var calendarBrowsingModel: CalendarBrowsingModel
    /// Hoisted so brev://contact deep links can reveal a record in the
    /// shared instance (#10); the Contacts cover renders this model.
    @State private var contactsBrowsingModel: ContactsBrowsingModel
    /// Hoisted so brev://task deep links can reveal a record in the
    /// shared instance (#12); the Tasks cover renders this model.
    @State private var tasksBrowsingModel: TasksBrowsingModel
    private let browserLinkOpener = BrowserLinkOpener()

    init() {
        // ADR-0082 Layer A: protect the on-device store before any
        // store opens it so children inherit the protection class.
        BrevStoreProtection.applyProtection()
        ContactsAccessPolicy.applyProcessWidePolicy()
        // Opt-in iCloud preference sync (ADR-0056); a no-op until the
        // user enables it in Settings → Privacy.
        PreferenceSyncController.standard.activate()
        let session = BrevIOSAppDelegate.sharedSession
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
    }

    /// Closes the Calendar, Contacts or Tasks cover and opens Settings on the
    /// pane that connects sources. Settings is a sheet on the same view as the
    /// covers, so it waits for the cover's dismissal to finish.
    private func openSettingsFromPIMCover(_ section: SettingsSection) {
        settingsInitialSection = section
        settingsPushesInitialSection = true
        showCalendar = false
        showContacts = false
        showTasks = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            showSettings = true
        }
    }

    /// Settings open as a sheet over the mailbox, so the list selection and
    /// scroll position underneath survive opening and closing Settings. The
    /// sheet resolves the persisted theme itself because it is presented from
    /// outside `.brevRootAppearance`.
    private var settingsSheet: some View {
        SettingsView(
            accountStore: session.accountStore,
            activeTheme: $session.theme,
            initialSection: settingsInitialSection,
            pushesInitialSection: settingsPushesInitialSection,
            initialAccounts: session.visibleBackends.map(\.account),
            initialCurrentAccountID: session.backend?.account.id,
            mailboxContext: settingsMailboxContext,
            backendProvider: { accountID in session.backends[accountID] },
            pimSourceCoordinator: session.pimSourceCoordinator,
            pimCollectionService: session.pimCollectionService,
            pimEventSyncService: session.pimEventSyncService,
            pimContactSyncService: session.pimContactSyncService,
            pimTaskSyncService: session.pimTaskSyncService,
            onEnableGooglePIMFeature: { accountID, kind in
                _ = try await session.enableGooglePIMFeature(accountID: accountID, kind: kind)
            },
            onEnableGooglePIMWrite: { accountID, kind in
                _ = try await session.enableGooglePIMWriteFeature(accountID: accountID, kind: kind)
            },
            onReauthorizeGooglePIMSource: { accountID, kind in
                _ = try await session.reauthorizeGooglePIMSource(accountID: accountID, kind: kind)
            },
            onAddAccount: { isShowingAddAccountSheet = true },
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
            onAIProviderConfigurationChanged: {
                await session.reloadConfiguredAIBackends()
            },
            agentMemoryController: session.agentMemoryStore.settingsController(),
            onSignInCodeConsentChanged: { accountID in
                session.cancelSignInCodeArrival(accountID: accountID)
            },
            backgroundIndexingModel: session.backgroundIndexing.statusModel,
            onClose: { showSettings = false }
        )
        .environment(\.openURL, browserOpenURLAction)
        .brevRootAppearance(session: session)
        .sheet(isPresented: $isShowingAddAccountSheet) { addAccountSheet }
    }

    private var addAccountSheet: some View {
        MailAccountSetupSheet(
            session: session,
            initialEmailAddress: session.authFailedIMAPAccountEmail ?? ""
        ) {
            isShowingAddAccountSheet = false
        }
        // Presented from outside `.brevRootAppearance`, so it resolves the
        // persisted theme and color scheme itself.
        .brevRootAppearance(session: session)
    }

    var body: some Scene {
        WindowGroup(for: ReaderCommandWindowPayload.self) { $readerCommandHandoff in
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
                        onSignOut: { await session.signOut() },
                        onChangeTheme: { newTheme in
                            session.theme = newTheme
                        },
                        onOpenSettings: {
                            readerCommandHandoff = nil
                            showSettings = true
                        },
                        onRequestReauthentication: { account in
                            guard session.reauthenticate(account: account) == .credentialsRequired else {
                                return
                            }
                            isShowingAddAccountSheet = true
                        },
                        onOpenCalendar: {
                            showCalendar = true
                        },
                        onOpenContacts: {
                            showContacts = true
                        },
                        onOpenTasks: {
                            showTasks = true
                        },
                        onSettingsMailboxContextChange: { settingsMailboxContext = $0 },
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
                        readerCommandHandoff: readerCommandHandoff,
                        initialMailboxSelectionAccountID: session.pendingInitialMailboxSelectionAccountID,
                        onFinishInitialMailboxSelection: session.finishInitialMailboxSelection(for:),
                        notificationActionExecutor: session.notificationActionExecutor,
                        signInCodeArrivalController: session.signInCodeArrivalController,
                        pimSyncScheduler: session.pimSyncScheduler,
                        localBackend: session.localBackend,
                        onLocalFoldersChanged: { session.refreshLocalFolders() },
                        calendarEditing: CalendarEditingModel(
                            writeService: session.pimEventWriteService,
                            coordinator: session.pimSourceCoordinator,
                            collectionService: session.pimCollectionService,
                            driveFeature: session.googleDriveFeature
                        ),
                        taskEditing: TasksEditingModel(
                            writeService: session.pimTaskWriteService,
                            coordinator: session.pimSourceCoordinator,
                            collectionService: session.pimCollectionService
                        ),
                        senderContactActions: MailSenderContactActions(
                            coordinator: session.pimSourceCoordinator,
                            contactSyncService: session.pimContactSyncService,
                            collectionService: session.pimCollectionService,
                            editing: ContactsEditingModel(
                                writeService: session.pimContactWriteService,
                                coordinator: session.pimSourceCoordinator,
                                collectionService: session.pimCollectionService
                            )
                        ),
                        inviteReconciler: CalendarInviteReconciler(
                            coordinator: session.pimSourceCoordinator,
                            eventSyncService: session.pimEventSyncService,
                            collectionService: session.pimCollectionService,
                            writeService: session.pimEventWriteService
                        ),
                        driveFeature: session.googleDriveFeature,
                        spotlightIndexer: session.spotlightIndexer,
                        agentMemoryStore: session.agentMemoryStore,
                        calendarSnapshotProvider: { await session.cachedCalendarSnapshot() },
                        proactiveDailyBriefGenerator: session.proactiveDailyBriefGenerator,
                        mailboxToolRuntime: session.mailboxToolRuntime,
                        availableAIProviders: session.availableAIProviders,
                        onSelectAIProvider: { providerID, accountID in
                            Task {
                                await session.selectActiveAIProvider(providerID, forAccountID: accountID)
                            }
                        }
                    )
                    .environment(\.openURL, browserOpenURLAction)
                    .networkMonitor(networkMonitor)
                } else if AppSessionRestorePresentationPolicy.shouldShowRestoreProgress(
                    visibleBackendCount: session.visibleBackends.count,
                    isRestoringSession: session.isRestoringSession,
                    sessionRestoreAttempted: sessionRestoreAttempted
                ) {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LoginView(session: session)
                }
            }
            .brevRootAppearance(session: session)
            // Presented above the mailbox-root decision so the restore-error
            // alert's "Open Settings" action works even when every account
            // failed to restore and the window shows the login screen. A
            // detached command scene never presents the shared Settings
            // surface, so it keeps its mailbox.
            .sheet(isPresented: Binding(
                get: {
                    AppSessionRestorePresentationPolicy.shouldShowSettings(
                        isRequested: showSettings,
                        hasReaderCommandHandoff: readerCommandHandoff != nil
                    )
                },
                set: { showSettings = $0 }
            ), onDismiss: {
                settingsInitialSection = .accounts
                settingsPushesInitialSection = false
            }) {
                settingsSheet
            }
            .alert(
                String(localized: "Account error"),
                isPresented: $showRestoreErrorAlert
            ) {
                Button(String(localized: "Open Settings")) {
                    session.clearAccountRestoreErrors()
                    readerCommandHandoff = nil
                    showSettings = true
                }
                Button(String(localized: "Dismiss"), role: .cancel) {
                    session.clearAccountRestoreErrors()
                }
            } message: {
                Text(
                    "One or more accounts couldn't be restored. Open Settings → Accounts to update credentials or remove the affected account."
                )
            }
            .alert(
                session.signInCodeNotificationPresenter.pendingLinkConfirmation?.alertTitle ?? "",
                isPresented: Binding(
                    get: { session.signInCodeNotificationPresenter.pendingLinkConfirmation != nil },
                    set: { isPresented in
                        if !isPresented {
                            session.signInCodeNotificationPresenter.clearPendingLinkConfirmation()
                        }
                    }
                ),
                presenting: session.signInCodeNotificationPresenter.pendingLinkConfirmation
            ) { confirmation in
                Button(confirmation.openButtonTitle) {
                    if let url = confirmation.destinationURL {
                        _ = browserLinkOpener.open(url)
                    }
                    session.signInCodeNotificationPresenter.clearPendingLinkConfirmation()
                }
                Button(confirmation.cancelButtonTitle, role: .cancel) {
                    session.signInCodeNotificationPresenter.clearPendingLinkConfirmation()
                }
            } message: { confirmation in
                Text(confirmation.alertMessage)
            }
            // While Settings is open it presents the add-account sheet itself.
            .sheet(isPresented: Binding(
                get: { isShowingAddAccountSheet && !showSettings },
                set: { isShowingAddAccountSheet = $0 }
            )) {
                addAccountSheet
            }
            .sheet(
                isPresented: Binding(
                    get: {
                        isShowingPrivacyOnboardingSheet
                            && !showSettings
                            && !isShowingAddAccountSheet
                            && readerCommandHandoff == nil
                    },
                    set: { isShowingPrivacyOnboardingSheet = $0 }
                ),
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
                .brevRootAppearance(session: session)
            }
            .fullScreenCover(isPresented: $showCalendar) {
                // No NavigationStack wrapper: the root view is itself a
                // NavigationSplitView, which renders nothing when nested
                // inside a stack on iOS.
                CalendarRootView(
                    model: calendarBrowsingModel,
                    editing: CalendarEditingModel(
                        writeService: session.pimEventWriteService,
                        coordinator: session.pimSourceCoordinator,
                        collectionService: session.pimCollectionService,
                        driveFeature: session.googleDriveFeature
                    ),
                    onDismiss: { showCalendar = false },
                    onOpenSettings: openSettingsFromPIMCover
                )
                .brevRootAppearance(session: session)
                .environment(\.openURL, browserOpenURLAction)
            }
            .fullScreenCover(isPresented: $showContacts) {
                ContactsRootView(
                    model: contactsBrowsingModel,
                    editing: ContactsEditingModel(
                        writeService: session.pimContactWriteService,
                        coordinator: session.pimSourceCoordinator,
                        collectionService: session.pimCollectionService
                    ),
                    onDismiss: { showContacts = false },
                    onOpenSettings: openSettingsFromPIMCover
                )
                .brevRootAppearance(session: session)
                .environment(\.openURL, browserOpenURLAction)
            }
            .fullScreenCover(isPresented: $showTasks) {
                TasksRootView(
                    model: tasksBrowsingModel,
                    editing: TasksEditingModel(
                        writeService: session.pimTaskWriteService,
                        coordinator: session.pimSourceCoordinator,
                        collectionService: session.pimCollectionService
                    ),
                    onDismiss: { showTasks = false },
                    onOpenSettings: openSettingsFromPIMCover
                )
                .brevRootAppearance(session: session)
                .environment(\.openURL, browserOpenURLAction)
            }
            .task {
                await RetiredSecurityMaterialMigration.run()
                resetRetiredAlternateAppIcon()
                await session.ensureAccountsRestored()
                sessionRestoreAttempted = true
                let storedAccountBackendIdentifiers = await (session.accountStore.accounts).map(\.backendIdentifier)
                didStartWithoutAccounts = PrivacyOnboardingPresentationPolicy.didStartWithoutAccounts(
                    storedAccountBackendIdentifiers: storedAccountBackendIdentifiers,
                    visibleBackendIdentifiers: session.visibleBackends.map(\.account.backendIdentifier),
                    demoBackendIdentifier: BrevAccount.demoBackendIdentifier,
                    accountRestoreErrorCount: session.accountRestoreErrors.count,
                    canRetrySessionRestore: session.canRetrySessionRestore
                )
                session.installNotificationActionHandlers(on: appDelegate.notificationDelegate)
                session.attachNetworkMonitor(networkMonitor)
                BrevIOSAppDelegate.currentBackends = session.visibleBackends
                if session.visibleBackends.isEmpty {
                    installUnavailableNotificationReplyHandler()
                }
                // An App Intent can enqueue a compose request while the
                // app was still launching; drain it once accounts exist.
                consumeIntentHandoff()
                if AppSessionRestorePresentationPolicy.shouldShowRestoreErrorAlert(
                    accountRestoreErrorCount: session.accountRestoreErrors.count
                ) {
                    showRestoreErrorAlert = true
                }
            }
            .onChange(of: networkMonitor.isOnline) { wasOnline, isOnline in
                guard isOnline, !wasOnline else { return }
                let backends = session.visibleBackends
                Task {
                    for backend in backends {
                        await backend.replayOfflineMutations()
                    }
                }
            }
            .onChange(of: session.visibleBackends.map(\.account.id)) { _, _ in
                BrevIOSAppDelegate.currentBackends = session.visibleBackends
                presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: readerCommandHandoff != nil)
            }
            .onChange(of: session.pendingInitialMailboxSelectionAccountID) { _, _ in
                presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: readerCommandHandoff != nil)
            }
            .onChange(of: session.isSigningIn) { _, _ in
                presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: readerCommandHandoff != nil)
            }
            .onChange(of: session.isRestoringSession) { _, _ in
                presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: readerCommandHandoff != nil)
            }
            .onChange(of: isShowingAddAccountSheet) { _, isPresented in
                if !isPresented {
                    presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: readerCommandHandoff != nil)
                }
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onChange(of: BrevIntentHandoff.shared.pendingComposePrefill) { _, _ in
                consumeIntentHandoff()
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    // Foreground: cancel any pending background-refresh request and
                    // let the foreground MailFetchScheduler drive refreshes instead.
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: BrevBackgroundRefreshCoordinator.taskIdentifier)
                    session.signInCodeNotificationPresenter.pruneExpired()
                    Task { @MainActor in
                        _ = await PushRelayRegistrationController.renewExpiringWatchesIfNeeded(
                            backends: session.visibleBackends
                        )
                    }
                case .background:
                    // Background: flush deferred cache writes before suspension
                    // (disconnect() never runs), keep the delegate's backend list
                    // current, then schedule the next background refresh window.
                    Task { await session.flushLocalCaches() }
                    BrevIOSAppDelegate.currentBackends = session.visibleBackends
                    BrevBackgroundRefreshCoordinator.scheduleNextRefresh()
                default:
                    break
                }
            }
        }
        .commands {
            MailCommands()
            // iPad hardware-keyboard ⌘Z for mail undo (ADR-0033 era follow-up):
            // text editors keep their own responder-chain undo ahead of this
            // scene key command.
            MailUndoCommands()
        }

        // iPad detached reader window — opened via openWindow(value:) in
        // MessageDetailView when the user taps "Open in New Window" on a
        // regular-width iPad scene (ADR-0033).
        WindowGroup(for: DetachedReaderWindowPayload.self) { $payload in
            if let payload {
                DetachedReaderWindowView(
                    payload: payload,
                    backends: session.visibleBackends,
                    canFileLocally: session.localBackend != nil,
                    contactActions: MailSenderContactActions(
                        coordinator: session.pimSourceCoordinator,
                        contactSyncService: session.pimContactSyncService,
                        collectionService: session.pimCollectionService,
                        editing: ContactsEditingModel(
                            writeService: session.pimContactWriteService,
                            coordinator: session.pimSourceCoordinator,
                            collectionService: session.pimCollectionService
                        )
                    )
                )
                .environment(\.openURL, browserOpenURLAction)
                // A detached scene is its own root, so it resolves the persisted
                // theme and color scheme itself like the main and PIM scenes.
                .brevRootAppearance(session: session)
            }
        }

        // iPad detached compose window — opened via openWindow(value:) in
        // BrevMailRootView only on an explicit request. Reply and New Message
        // present a form sheet over the main window, so nothing creates this
        // scene and a relaunch no longer brings a stray compose window back.
        WindowGroup(for: ComposeWindowPayload.self) { $payload in
            if let payload {
                DetachedComposeWindowView(
                    payload: payload,
                    backends: session.visibleBackends,
                    currentBackendsProvider: { session.visibleBackends },
                    aiBackends: session.aiBackends,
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
                    }
                )
                .brevRootAppearance(session: session)
            }
        }
    }

    private var browserOpenURLAction: OpenURLAction {
        OpenURLAction { url in
            if url.scheme?.lowercased() == "brev" {
                handleIncomingURL(url)
                return .handled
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

    private func handleIncomingURL(_ url: URL) {
        if let prefill = SharedComposePayload.prefill(from: url) {
            pendingComposePrefill = prefill
            return
        }
        // Brev as the default mail app (iOS Settings > Default Mail App).
        if let prefill = ComposePrefill(mailtoURL: url) {
            pendingComposePrefill = prefill
            return
        }
        if let route = NotificationRoutingPolicy.route(from: url) {
            pendingNotificationRoute = route
        }
        if let link = PIMDeepLinkPolicy.link(from: url) {
            // The cover presents first so the reveal lands on a live
            // surface; the models are shared, so a link delivered while
            // the cover is closed still selects the record for when it
            // opens.
            switch link {
            case .event(let id):
                showCalendar = true
                Task { await calendarBrowsingModel.revealEvent(id: id) }
            case .contact(let id):
                showContacts = true
                Task { await contactsBrowsingModel.revealContact(id: id) }
            case .task(let id):
                showTasks = true
                Task { await tasksBrowsingModel.revealTask(id: id) }
            }
        }
    }

    @MainActor
    private func presentPrivacyOnboardingIfNeeded(hasReaderCommandHandoff: Bool) {
        guard sessionRestoreAttempted, !isShowingPrivacyOnboardingSheet, !hasReaderCommandHandoff else { return }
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
            didStartWithoutAccounts: didStartWithoutAccounts,
            hasVisibleRealAccount: hasRealAccount,
            isSigningIn: session.isSigningIn,
            isRestoringSession: session.isRestoringSession,
            hasPendingInitialMailboxSelection: session.pendingInitialMailboxSelectionAccountID != nil,
            hasOtherModalPresented: isShowingAddAccountSheet
                || showSettings
                || showRestoreErrorAlert
                || showCalendar
                || showContacts
                || showTasks,
            hasExistingCustomizedSettings: PrivacyOnboardingChoices.hasExistingCustomizedSettings()
        )
        if shouldPresent {
            isShowingPrivacyOnboardingSheet = true
        }
    }

    @MainActor
    private func installUnavailableNotificationReplyHandler() {
        let notificationCenter = BrevLocalNotificationCenter()
        appDelegate.notificationDelegate.onReply = { route, _ in
            await notificationCenter.postReplyFailureNotification(
                route: route,
                draftWasSaved: false
            )
        }
    }
}

final class BrevIOSAppDelegate: NSObject, UIApplicationDelegate {
    /// Process-wide `AppSession` shared between `BrevApp` and scene-less
    /// background notification wakes so Mark-as-read and Archive actions drain
    /// even when iOS launches the process without connecting a SwiftUI scene (#307).
    @MainActor
    static let sharedSession: AppSession = {
        BrevStoreProtection.applyProtection()
        return AppSession.makeDefault()
    }()

    /// The most-recently-known set of connected backends.
    ///
    /// Updated by `BrevApp` when the scene transitions to `.background`
    /// so the `BGAppRefreshTask` handler can reach live backend instances
    /// without needing a direct reference to the SwiftUI `@State`.
    /// MainActor-isolated: writes happen in scene-phase callbacks, and the
    /// BGTask handler reads it through `MainActor.run`.
    @MainActor
    static var currentBackends: [any MailBackend] = []

    /// Installed as `UNUserNotificationCenter.current().delegate` at launch
    /// so notification actions delivered during startup are not silently
    /// dropped. `BrevMailRootView.setupNotifications()` detects this instance
    /// and wires its callbacks onto it rather than replacing it.
    let notificationDelegate = BrevNotificationDelegate()
    private var pushRelayObserver: PushRelayObserverToken?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        Self.sharedSession.installNotificationActionHandlers(on: notificationDelegate)
        #if DEBUG
        let isDeveloperBuild = true
        #else
        let isDeveloperBuild = false
        #endif
        if DeveloperSettings.isExamplePluginEnabled(isDeveloperBuild: isDeveloperBuild) {
            BrevPluginRegistry.shared.register(BrevExamplePlugin())
        }
        BrevBackgroundRefreshCoordinator.register()
        syncOptInRemotePushRegistration(for: application)
        let rawObserver = NotificationCenter.default.addObserver(
            forName: .brevPushRelaySettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self, weak application] _ in
            guard let self, let application else { return }
            Task { @MainActor in
                self.syncOptInRemotePushRegistration(for: application)
            }
        }
        pushRelayObserver = PushRelayObserverToken(rawObserver)
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        _ = application
        // Retain only in memory while closed-app push remains opted in.
        guard PushRelaySettings.load().isEnabled else {
            PushDeviceTokenStore.shared.clear()
            return
        }
        PushDeviceTokenStore.shared.update(deviceTokenData: deviceToken)
        if let updatedHex = PushDeviceTokenStore.shared.currentTokenHex {
            Task { @MainActor in
                _ = await PushRelayRegistrationController.refreshActiveRelayDeviceTokenIfNeeded(
                    devicePushToken: updatedHex
                )
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        _ = application
        PushDeviceTokenStore.shared.recordRegistrationFailure(error.localizedDescription)
        Logger().notice(
            "Remote push registration unavailable: \(error.localizedDescription, privacy: .public)"
        )
    }

    @MainActor
    private func syncOptInRemotePushRegistration(for application: UIApplication) {
        let pushSettings = PushRelaySettings.load()
        if pushSettings.isEnabled, pushSettings.mode == .userHostedRelay {
            application.registerForRemoteNotifications()
        } else {
            if application.isRegisteredForRemoteNotifications {
                application.unregisterForRemoteNotifications()
            }
            PushDeviceTokenStore.shared.clear()
        }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let payload = PushWakePayload(userInfo: userInfo) else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            let result = await Self.sharedSession.pushWakeCoordinator.handleWake(payload)
            switch result.fetchOutcome {
            case .newData:
                completionHandler(.newData)
            case .noData:
                completionHandler(.noData)
            case .failed:
                completionHandler(.failed)
            }
        }
    }
}

private final class PushRelayObserverToken: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

/// Encapsulates the `BGAppRefreshTask` identifier, registration, and scheduling
/// for Brev's background mailbox refresh.
///
/// Registration must happen during `application(_:didFinishLaunchingWithOptions:)`,
/// before the system has a chance to launch the app for a background fetch. The
/// handler reaches the live backends through `BrevIOSAppDelegate.currentBackends`,
/// which `BrevApp` updates on every foreground→background scene-phase transition.
enum BrevBackgroundRefreshCoordinator {
    /// The task identifier registered in `BGTaskSchedulerPermittedIdentifiers`.
    static let taskIdentifier = "no.brev.app.mailRefresh"

    /// Registers the `BGAppRefreshTask` handler with the system.
    ///
    /// Must be called before the app finishes launching. Safe to call multiple
    /// times; subsequent calls after the first are no-ops because
    /// `BGTaskScheduler` ignores re-registration of the same identifier.
    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handleRefresh(refreshTask)
        }
    }

    /// Minimum delay before the system may begin the next refresh window.
    static let minimumRefreshDelay: TimeInterval = 15 * 60

    /// Builds the request submitted for the next background refresh window.
    ///
    /// - Parameter now: The reference date `earliestBeginDate` is offset from.
    static func makeRefreshRequest(now: Date = Date()) -> BGAppRefreshTaskRequest {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = now.addingTimeInterval(minimumRefreshDelay)
        return request
    }

    /// Submits a `BGAppRefreshTaskRequest` with a 15-minute earliest-begin date.
    ///
    /// Call this when the app transitions to the background so the system can
    /// grant a background execution window after the specified minimum delay.
    /// If scheduling fails (e.g. the identifier is not registered), the error
    /// is logged and silently swallowed — a missed background refresh is not a
    /// critical failure.
    ///
    /// - Parameter submit: The scheduler seam; defaults to `BGTaskScheduler.shared`.
    static func scheduleNextRefresh(
        submit: (BGAppRefreshTaskRequest) throws -> Void = { try BGTaskScheduler.shared.submit($0) }
    ) {
        do {
            try submit(makeRefreshRequest())
        } catch {
            Logger().warning(
                "BGTaskScheduler: failed to schedule mailRefresh: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    // MARK: Private

    private static func handleRefresh(_ task: BGAppRefreshTask) {
        // `setTaskCompleted` must be called exactly once; calling it twice
        // terminates the app. The work Task and the expirationHandler both want
        // to complete the task, and `performBackgroundRefresh` swallows
        // cancellation (so the work still finishes "successfully" after an
        // expiration), so funnel both through a one-shot guard.
        let completion = OneShotBGCompletion(task)
        // Reschedule for the next cycle before doing the work.
        scheduleNextRefresh()

        let work = Task {
            var backends = await MainActor.run {
                BrevIOSAppDelegate.currentBackends
            }
            if backends.isEmpty {
                guard !Task.isCancelled else { return }
                await BrevIOSAppDelegate.sharedSession.ensureAccountsRestored()
                guard !Task.isCancelled else { return }
                backends = await MainActor.run {
                    BrevIOSAppDelegate.sharedSession.visibleBackends
                }
            }
            guard !Task.isCancelled else { return }
            guard !backends.isEmpty else {
                completion.complete(success: true)
                return
            }
            // Also flushes overdue "send later" drafts (`ScheduledSendManaging`),
            // diffs newly arrived unread Inbox mail for local alerts, dismisses
            // alerts read elsewhere, and refreshes the app-icon unread badge.
            await BrevIOSAppDelegate.sharedSession.notificationCoordinator
                .performBackgroundRefreshWithNotifications(backends: backends)
            completion.complete(success: true)
        }

        task.expirationHandler = {
            work.cancel()
            completion.complete(success: false)
        }
    }
}

/// Ensures `BGTask.setTaskCompleted` is invoked at most once, whichever of the
/// work or the expiration handler reaches it first. A second call would raise
/// the system's "marked complete multiple times" exception and crash the app.
final class OneShotBGCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var didComplete = false
    private let finish: (Bool) -> Void

    /// Creates a completion that forwards the first `complete` call to `finish`.
    ///
    /// - Parameter finish: Receives the first `success` value; later calls are dropped.
    init(finish: @escaping (Bool) -> Void) {
        self.finish = finish
    }

    /// Creates a completion that calls `task.setTaskCompleted` exactly once.
    convenience init(_ task: BGTask) {
        self.init { success in
            task.setTaskCompleted(success: success)
        }
    }

    func complete(success: Bool) {
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        didComplete = true
        lock.unlock()
        finish(success)
    }
}

/// Returns installs that picked one of the retired alternate icons to the
/// primary icon. A no-op once no alternate icon is active.
@MainActor
private func resetRetiredAlternateAppIcon() {
    guard UIApplication.shared.alternateIconName != nil else { return }

    UIApplication.shared.setAlternateIconName(nil) { error in
        if let error {
            let message = error.localizedDescription
            Logger().error("Failed to restore the primary app icon: \(message, privacy: .public)")
        }
    }
}

extension AppSession {
    /// Default session for the iOS app.
    @MainActor
    static func makeDefault() -> AppSession {
        let gmailConfigurationStore = UserDefaultsGmailAccountConfigurationStore()
        let gmailConnector = GmailAccountConnector.standard(
            applicationSupportURL: applicationSupportURL,
            configurationStore: gmailConfigurationStore,
            tokenStore: KeychainTokenStore(),
            localSearchIndexFactory: { accountID in
                makeLocalSearchIndex(accountID: accountID)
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
                    makeLocalSearchIndex(accountID: accountID)
                },
                makeDemoBackend: {
                    MockBackend(
                        capabilities: .full.union(.smtpOAuth),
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
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap { $0.keyWindow ?? $0.windows.first }
            .first
        guard let window else {
            throw MailBackendError.backendSpecific(message: String(localized: "OAuth sign-in needs an active window."))
        }
        return window
    }
}

private var applicationSupportURL: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
}

/// Builds the per-account local search index, logging instead of silently
/// disabling search when the sync database can't be opened.
private func makeLocalSearchIndex(accountID: BrevAccount.ID) -> (any MailLocalSearchIndex)? {
    do {
        return try BrevSyncEngine(
            databaseURL: BrevSyncEngine.defaultDatabaseURL(accountID: accountID),
            cipher: .deviceKeychain()
        )
    } catch {
        Logger().error(
            "Failed to open the local search database for \(String(describing: accountID), privacy: .private(mask: .hash)) — local search is disabled for this account: \(error.localizedDescription, privacy: .public)"
        )
        return nil
    }
}
