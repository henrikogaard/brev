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
import BrevCalendar
import BrevDesign
import BrevPlugins
import BrevThemes
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Settings. On the Mac it is a section of the mail window, or a window of its own
/// while nobody is signed in. iPhone and iPad present it as a sheet.
///
/// `SettingsPage` lists the pages and `SettingsSubpage` what is one click further in.
public struct SettingsView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Binding private var sectionRequest: SettingsSection?
    @Binding private var activeTheme: BrevTheme
    @State private(set) var navigation: SettingsNavigationState
    @State private var accountsModel: AccountsSettingsModel
    @State private var assistants: AIAssistantsModel
    @State private var pimSourceModel: PIMSourceSettingsModel?
    @State private var folderExportController = MailFolderExportController()
    /// The mailbox the page of a single account or mailbox starts with.
    @State private var selectedSourceID: MailSourceID?

    private let accountStore: any AccountStore
    private let sectionAvailability: SettingsSectionAvailability
    private let accountIDs: @MainActor () -> [BrevAccount.ID]
    private let settingsStore: SettingsPersistenceStore
    private let mailboxContext: SettingsMailboxContext
    private let updateActions: SettingsUpdateActions
    private let updateRing: UpdateRing
    private let developerActions: DeveloperSettingsActions
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let onAIProviderConfigurationChanged: () async -> Void
    private let agentMemoryController: AgentMemorySettingsController?
    #if os(macOS)
    private var host: SettingsHost?
    #endif
    private let onSignInCodeConsentChanged: (BrevAccount.ID) -> Void
    private let backgroundIndexingModel: BackgroundIndexingStatusModel?
    private let onClose: (() -> Void)?

    /// Creates Settings.
    /// - Parameters:
    ///   - sectionRequest: A link to open while Settings is on screen. It is set back to nil.
    ///   - initialSection: The link to start with.
    ///   - pushesInitialSection: Whether a phone starts on that page and not on the list of pages.
    ///   - mailboxContext: The mailboxes and folders the mail window has loaded.
    ///   - onClose: Closes Settings. Without it, Settings dismisses itself.
    public init(
        accountStore: any AccountStore,
        activeTheme: Binding<BrevTheme>,
        sectionAvailability: SettingsSectionAvailability = .v1Default,
        sectionRequest: Binding<SettingsSection?> = .constant(nil),
        initialSection: SettingsSection = .accounts,
        pushesInitialSection: Bool = false,
        initialAccounts: [BrevAccount] = [],
        initialCurrentAccountID: BrevAccount.ID? = nil,
        mailboxContext: SettingsMailboxContext = .init(),
        settingsStore: SettingsPersistenceStore = .standard,
        updateActions: SettingsUpdateActions = .unavailable,
        updateRing: UpdateRing = .stable,
        developerActions: DeveloperSettingsActions = .unavailable,
        backendProvider: @MainActor @escaping (BrevAccount.ID) -> (any MailBackend)? = { _ in nil },
        pimSourceCoordinator: PIMSourceCoordinator? = nil,
        pimCollectionService: PIMCollectionService? = nil,
        pimEventSyncService: PIMEventSyncService? = nil,
        pimContactSyncService: PIMContactSyncService? = nil,
        pimTaskSyncService: PIMTaskSyncService? = nil,
        onEnableGooglePIMFeature: ((BrevAccount.ID, PIMSourceKind, Bool) async throws -> Void)? = nil,
        onEnableGooglePIMWrite: ((BrevAccount.ID, PIMSourceKind) async throws -> Void)? = nil,
        onReauthorizeGooglePIMSource: ((BrevAccount.ID, PIMSourceKind) async throws -> Void)? = nil,
        isAddAccountAvailable: Bool = true,
        onAddAccount: @escaping () async -> Void = {},
        onSetDefaultAccount: ((BrevAccount) async -> Void)? = nil,
        onSignOut: @escaping (BrevAccount) async -> Void = { _ in },
        onRemoveAccount: ((BrevAccount, Bool) async -> Void)? = nil,
        linkedSourcesProvider: @MainActor @escaping (BrevAccount.ID) async -> [PIMSource] = { _ in [] },
        affectsOtherDevicesProvider: @MainActor @escaping (BrevAccount) async -> Bool = { _ in false },
        onSignInRestoredAccount: @escaping (AccountBackupEntry) -> Void = { _ in },
        onAIProviderConfigurationChanged: @escaping () async -> Void = {},
        agentMemoryController: AgentMemorySettingsController? = nil,
        onSignInCodeConsentChanged: @escaping (BrevAccount.ID) -> Void = { _ in },
        backgroundIndexingModel: BackgroundIndexingStatusModel? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.accountStore = accountStore
        self.sectionAvailability = sectionAvailability
        self.settingsStore = settingsStore
        self.mailboxContext = mailboxContext
        self.updateActions = updateActions
        self.updateRing = updateRing
        self.developerActions = developerActions
        self.backendProvider = backendProvider
        self.onAIProviderConfigurationChanged = onAIProviderConfigurationChanged
        self.agentMemoryController = agentMemoryController
        self.onSignInCodeConsentChanged = onSignInCodeConsentChanged
        self.backgroundIndexingModel = backgroundIndexingModel
        self.onClose = onClose
        _activeTheme = activeTheme
        _sectionRequest = sectionRequest
        _selectedSourceID = State(initialValue: mailboxContext.selectedSourceID)
        _navigation = State(initialValue: SettingsNavigationState(
            selected: sectionRequest.wrappedValue ?? initialSection,
            availability: sectionAvailability, showsPage: pushesInitialSection
        ))
        let sourceModel = pimSourceCoordinator.map {
            PIMSourceSettingsModel(
                coordinator: $0,
                collectionService: pimCollectionService,
                eventSyncService: pimEventSyncService,
                contactSyncService: pimContactSyncService,
                taskSyncService: pimTaskSyncService,
                googleFeatureHandler: onEnableGooglePIMFeature,
                googleWriteFeatureHandler: onEnableGooglePIMWrite,
                googleReauthorizeHandler: onReauthorizeGooglePIMSource
            )
        }
        _pimSourceModel = State(initialValue: sourceModel)
        let accountsModel = AccountsSettingsModel(
            accounts: initialAccounts,
            currentAccountID: SettingsInitialAccountSelection.currentAccountID(
                from: initialCurrentAccountID, accounts: initialAccounts
            ),
            isAddAvailable: isAddAccountAvailable,
            settingsStore: settingsStore,
            actions: AccountsSettingsModel.Actions(
                add: onAddAccount,
                setDefault: onSetDefaultAccount ?? { await accountStore.setCurrent($0.id) },
                signOut: onSignOut,
                remove: onRemoveAccount ?? { account, _ in await accountStore.remove(account.id) },
                linkedSources: linkedSourcesProvider,
                affectsOtherDevices: affectsOtherDevicesProvider,
                unsyncedChangeCount: { await sourceModel?.unsyncedChangeCount(for: $0) ?? 0 },
                signInRestored: onSignInRestoredAccount
            ),
            backend: backendProvider
        )
        _accountsModel = State(initialValue: accountsModel)
        accountIDs = { accountsModel.accounts.map(\.id) }
        _assistants = State(initialValue: AIAssistantsModel(
            settingsStore: settingsStore,
            accountIDs: accountIDs,
            onChange: onAIProviderConfigurationChanged
        ))
    }

    #if os(macOS)
    /// Shows Settings in the columns of another window, such as the mail window.
    public func hosted(in host: SettingsHost) -> SettingsView {
        var view = self
        view.host = host
        if sectionRequest == nil, let place = host.lastPlace.place {
            view._navigation = State(initialValue: SettingsNavigationState(
                place: place, availability: sectionAvailability, accountIDs: Set(accountIDs())
            ))
        }
        return view
    }

    /// Lets the AI page find and set up the AI apps on this Mac.
    public func localAssistant(_ actions: LocalAssistantActions?) -> SettingsView {
        var view = self
        view._assistants = State(initialValue: AIAssistantsModel(
            settingsStore: settingsStore,
            localAssistant: actions,
            accountIDs: accountIDs,
            onChange: onAIProviderConfigurationChanged
        ))
        return view
    }
    #endif

    public var body: some View {
        columns
            .environment(navigation)
            .environment(\.settingsAccountSources, accountSourceOrder)
            .brevDesktopSizing()
            .defaultAppStorage(settingsStore.defaults)
        #if os(macOS)
            .onChange(of: navigation.place, initial: true) { _, place in host?.lastPlace.place = place }
        #else
            .safeAreaInset(edge: .bottom, spacing: 0) { exportStatus }
        #endif
            .tint(theme.accent.color)
            .onChange(of: exportBackendSessionIDs) { previous, current in
                folderExportController.reconcileSessions(previous: previous, current: current)
            }
            .onChange(of: mailboxContext) { previous, next in
                selectedSourceID = next.selection(replacing: previous, current: selectedSourceID)
            }
            .onChange(of: sectionRequest, initial: true) { _, section in
                guard let section else { return }
                navigation.select(section)
                sectionRequest = nil
            }
            .onChange(of: accountsModel.accounts.map(\.id)) { _, accountIDs in
                navigation.keepAccounts(Set(accountIDs))
            }
            .task { await accountsModel.observe(accountStore) }
    }

    // MARK: - Columns

    @ViewBuilder
    private var columns: some View {
        #if os(macOS)
        macColumns
        #else
        if SettingsLayoutPolicy.layout(for: horizontalSizeClass, device: device) == .split {
            tabletColumns
        } else {
            phoneStack
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private var macColumns: some View {
        if let host {
            // The mail window has its own surface and its own smallest size.
            NavigationSplitView {
                host.sidebarColumn(AnyView(sidebar))
            } detail: {
                host.detailColumn(AnyView(macDetail))
            }
        } else {
            NavigationSplitView {
                sidebar
                    .background(BrevWindowSurfaceBackground(role: .sidebar).ignoresSafeArea())
                    .background(BrevSplitViewColumnTransparencyFixer())
                    .frame(minWidth: 236, idealWidth: 248)
                    // SwiftUI adds a sidebar toggle to any macOS split view. Without
                    // the list there is no way to another page, so it always stays.
                    // The modifier belongs on the column that contributes the item.
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                macDetail
                    .frame(minWidth: 620, idealWidth: 740, minHeight: 540)
            }
            .frame(minWidth: 900, minHeight: 600)
            .background(BrevWindowSurfaceBackground(role: .settings).ignoresSafeArea())
        }
    }

    private var sidebar: some View {
        SettingsSidebar(
            navigation: navigation,
            accounts: accountsModel.accounts,
            extensionPages: extensionPages,
            backTitle: host?.backTitle,
            back: host?.back
        )
    }

    private var macDetail: some View {
        macPage.safeAreaInset(edge: .bottom, spacing: 0) { exportStatus }
    }

    /// The last page someone opened, with a link to the one before it.
    @ViewBuilder
    private var macPage: some View {
        if let page = navigation.extensionPage {
            extensionScreen(page)
        } else {
            let place = navigation.place
            Group {
                if let subpage = place.path.last {
                    screen(for: subpage)
                } else {
                    screen(for: place.page)
                }
            }
            .environment(\.settingsSearchTarget, navigation.searchTarget)
            .environment(\.settingsBackLink, place.path.isEmpty ? nil : SettingsBackLink(
                title: title(of: SettingsPlace(place.page, path: place.path.dropLast())),
                action: { [navigation] in navigation.back() }
            ))
            // Another page starts from its top, with nothing left from this one.
            .id(place)
        }
    }
    #else
    private var device: SettingsDeviceIdiom {
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
    }

    private var phoneStack: some View {
        NavigationStack(path: $navigation.phonePath) {
            SettingsPhoneList(
                navigation: navigation, accounts: accountsModel.accounts, extensionPages: extensionPages
            )
            .toolbar { doneButton }
            .navigationDestination(for: SettingsRoute.self) { screen(for: $0) }
        }
        .background(BrevWindowSurfaceBackground(role: .settings).ignoresSafeArea())
    }

    private var tabletColumns: some View {
        NavigationSplitView {
            SettingsSidebar(
                navigation: navigation, accounts: accountsModel.accounts, extensionPages: extensionPages
            )
            .background(BrevWindowSurfaceBackground(role: .sidebar).ignoresSafeArea())
            .frame(minWidth: 260, idealWidth: 300)
        } detail: {
            NavigationStack(path: $navigation.tabletPath) {
                Group {
                    if let page = navigation.extensionPage {
                        extensionScreen(page)
                            .navigationTitle(page.displayName)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { doneButton }
                    } else {
                        screen(for: SettingsRoute.page(navigation.place.page))
                            .id(navigation.place.page)
                    }
                }
                .navigationDestination(for: SettingsRoute.self) { screen(for: $0) }
            }
        }
        // ~640 fits the narrowest regular-width iPad split scene (~678 pt).
        .frame(minWidth: 640, idealWidth: 820, minHeight: 480)
        .background(BrevWindowSurfaceBackground(role: .settings).ignoresSafeArea())
    }

    /// One page of the stack, with its name in the navigation bar.
    @ViewBuilder
    private func screen(for route: SettingsRoute) -> some View {
        let isLast = route == (navigation.place.path.last.map(SettingsRoute.subpage) ?? .page(navigation.place.page))
        Group {
            switch route {
            case .page(let page):
                screen(for: page)
                    .navigationTitle(page.title)
                    .navigationBarTitleDisplayMode(.large)
            case .subpage(let subpage):
                screen(for: subpage)
                    .navigationTitle(title(of: subpage))
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .environment(\.settingsSearchTarget, isLast ? navigation.searchTarget : nil)
        .background(theme.bgSecondary.color.ignoresSafeArea())
        .toolbar { doneButton }
    }

    @ToolbarContentBuilder
    private var doneButton: some ToolbarContent {
        if SettingsDismissButtonPolicy.showsDismissButton(device: device) {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Done", bundle: .module), action: close)
                    .accessibilityLabel(String(localized: "Close Settings", bundle: .module))
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
    #endif

    private func title(of place: SettingsPlace) -> String {
        place.path.last.map(title(of:)) ?? place.page.title
    }

    /// An account's page is named after the account.
    private func title(of subpage: SettingsSubpage) -> String {
        guard case .account(let id) = subpage, let account = accountsModel.account(id) else { return subpage.title }
        return AccountsSectionPresentation.title(for: account)
    }

    // MARK: - Pages

    @ViewBuilder
    private func screen(for page: SettingsPage) -> some View {
        switch page {
        case .accounts:
            AccountsSection(model: accountsModel, sourceModel: pimSourceModel, settingsStore: settingsStore)
        case .appearance:
            AppearanceSection(activeTheme: $activeTheme, settingsStore: settingsStore)
        case .mailboxes:
            MailboxViewSection(
                settingsStore: settingsStore, showsProfiles: navigation.availability.contains(SettingsSubpage.profiles)
            )
        case .writing:
            ComposeSection(settingsStore: settingsStore)
        case .notifications:
            NotificationSection(settingsStore: settingsStore, accounts: accountsModel.accounts)
        case .rules:
            RulesOverviewSection(settingsStore: settingsStore)
        case .ai:
            AISection(model: assistants, settingsStore: settingsStore, memoryController: agentMemoryController)
        case .privacy:
            PrivacySection(
                settingsStore: settingsStore, onAIProviderConfigurationChanged: onAIProviderConfigurationChanged
            )
        case .storage:
            StorageSection(
                accounts: accountsModel.accounts, backendProvider: backendProvider, settingsStore: settingsStore
            )
        case .general:
            GeneralSection(settingsStore: settingsStore, updateActions: updateActions)
        case .developer:
            DeveloperSection(settingsStore: settingsStore, actions: developerActions)
        }
    }

    @ViewBuilder
    private func screen(for subpage: SettingsSubpage) -> some View {
        switch subpage {
        case .account, .autoReply, .folders, .otherSources: accountScreen(for: subpage)
        case .importMail, .exportMail, .backup, .storageDetails: storageScreen(for: subpage)
        case .notificationAccounts:
            NotificationAccountsSection(settingsStore: settingsStore, accounts: accountsModel.accounts)
        case .signInCodes: signInCodesScreen
        case .mailRules:
            RulesSection(
                settingsStore: settingsStore,
                accounts: accountsModel.accounts,
                mailboxes: mailboxContext.mailboxes,
                currentAccountID: currentAccountID,
                backendProvider: backendProvider
            )
        case .followUps: FollowUpsSection(settingsStore: settingsStore)
        case .vipSenders: VIPSendersSection(settingsStore: settingsStore)
        case .trustedSenders: TrustedSendersSection(settingsStore: settingsStore)
        case .blockedSenders: BlockedSendersSection(settingsStore: settingsStore)
        case .aiAccounts, .aiMemory, .aiDetails, .agentAccess: aiScreen(for: subpage)
        case .about:
            AboutSection(
                updateActions: updateActions,
                // The App Store has one version of its apps and updates them itself.
                ring: navigation.availability.contains(SettingsSection.updates) ? updateRing : nil
            )
        default: mailScreen(for: subpage)
        }
    }

    @ViewBuilder
    private func aiScreen(for subpage: SettingsSubpage) -> some View {
        switch subpage {
        case .aiAccounts: AIAccountsSection(model: assistants, accounts: accountsModel.accounts)
        case .aiMemory:
            if let agentMemoryController { AIMemorySection(controller: agentMemoryController) }
        #if os(macOS)
        case .aiDetails: AIDetailsSection(model: assistants)
        case .agentAccess: AgentAccessSection(settingsStore: settingsStore, accounts: accountsModel.accounts)
        #endif
        default: EmptyView()
        }
    }

    /// How mail looks, is written and is kept private.
    @ViewBuilder
    private func mailScreen(for subpage: SettingsSubpage) -> some View {
        switch subpage {
        case .appearanceDetails: AppearanceDetailsSection(settingsStore: settingsStore)
        case .sidebarFolders: SidebarFoldersSection(settingsStore: settingsStore)
        case .smartViews: SmartViewsSection(mailboxes: mailboxContext.mailboxes, settingsStore: settingsStore)
        #if os(macOS)
        case .profiles: MailProfilesSection(mailboxes: mailboxContext.mailboxes, settingsStore: settingsStore)
        #endif
        case .signatures: SignatureSection(settingsStore: settingsStore, accounts: accountsModel.accounts)
        case .templates: TemplatesSection(settingsStore: settingsStore, accounts: accountsModel.accounts)
        case .writingDetails: WritingDetailsSection(settingsStore: settingsStore)
        case .senderImages: SenderImagesSection(settingsStore: settingsStore)
        case .encryption: SecuritySection(settingsStore: settingsStore)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func accountScreen(for subpage: SettingsSubpage) -> some View {
        switch subpage {
        case .account(let id):
            if let account = accountsModel.account(id) {
                AccountSection(
                    account: account, model: accountsModel, sourceModel: pimSourceModel, settingsStore: settingsStore
                )
            }
        case .autoReply(let id):
            VacationResponderSection(
                settingsStore: settingsStore,
                accounts: accountsModel.accounts.filter { id == nil || $0.id == id },
                backendProvider: backendProvider
            )
        case .folders(let id):
            FolderSyncSettingsSection(
                mailboxes: mailboxContext.mailboxes.filter { id == nil || $0.account.id == id },
                initialSourceID: selectedSourceID,
                backendProvider: backendProvider,
                settingsStore: settingsStore
            )
        case .otherSources:
            CalendarContactsSection(model: pimSourceModel, accounts: accountsModel.accounts)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func storageScreen(for subpage: SettingsSubpage) -> some View {
        switch subpage {
        #if os(macOS)
        case .importMail:
            ImportMailSection(
                accounts: accountsModel.accounts,
                initialAccountID: currentAccountID,
                backendProvider: backendProvider,
                exportController: folderExportController
            )
        #endif
        case .exportMail:
            ExportMailSection(
                accounts: accountsModel.accounts,
                initialAccountID: currentAccountID,
                backendProvider: backendProvider,
                exportController: folderExportController
            )
        case .backup:
            BackupSection(
                settingsStore: settingsStore,
                accounts: accountsModel.accounts,
                localBackendProvider: { localBackend }
            )
        case .storageDetails:
            StorageDetailsSection(
                accounts: accountsModel.accounts,
                initialAccountID: currentAccountID,
                backendProvider: backendProvider,
                settingsStore: settingsStore,
                localBackend: localBackend,
                backgroundIndexingModel: backgroundIndexingModel
            )
        default: EmptyView()
        }
    }

    private var signInCodesScreen: some View {
        SignInCodesSection(
            accounts: accountsModel.accounts,
            settingsStore: settingsStore,
            isAvailable: {
                backendProvider($0)?.extendedCapabilities.contains(.trustedSignInAssessment) ?? false
            },
            isArchiveAvailable: { accountID in
                // Mirrors the Archive destination the notification executor uses.
                // Nil while the account is not connected, so the page shows the stored choice.
                guard let backend = backendProvider(accountID), let folders = try? await backend.folders() else {
                    return nil
                }
                return folders.contains { $0.role == .archive || $0.role == .allMail }
            },
            onChange: onSignInCodeConsentChanged
        )
    }

    // MARK: - Extensions

    private var extensionPages: [RegisteredContribution] {
        SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            BrevPluginRegistry.shared.registeredContributions(for: .settingsPanel),
            defaults: settingsStore.defaults
        )
    }

    @ViewBuilder
    private func extensionScreen(_ page: RegisteredContribution) -> some View {
        if let view = BrevPluginRegistry.shared.view(for: page) {
            view.environment(\.brevTheme, theme)
        }
    }

    // MARK: - Accounts

    private var currentAccountID: BrevAccount.ID? {
        selectedSourceID?.accountID ?? accountsModel.currentAccountID
    }

    private var localBackend: LocalMailBackend? {
        backendProvider(LocalMailBackend.accountID) as? LocalMailBackend
    }

    /// Accounts in the mail sidebar's order, so each keeps its colour here. Until
    /// the mail window has loaded, the account list's own order.
    private var accountSourceOrder: [MailSourceID] {
        mailboxContext.mailboxes.isEmpty
            ? accountsModel.accounts.map { MailSourceID(accountID: $0.id, mailboxID: "") }
            : mailboxContext.colorOrder
    }

    // MARK: - Folder export

    /// An export goes on while someone looks at another page.
    @ViewBuilder
    private var exportStatus: some View {
        if folderExportController.state != .idle {
            MailFolderExportStatusView(
                state: folderExportController.state,
                sourceTitle: folderExportController.sourceTitle,
                onCancel: { folderExportController.cancel() },
                onDismiss: { folderExportController.dismiss() }
            )
            .padding(BrevSpacing.sm)
        }
    }

    private var exportBackendSessionIDs: [ObjectIdentifier] {
        // An export can still belong to account A after someone chose account B.
        accountsModel.accounts.compactMap { backendProvider($0.id).map { ObjectIdentifier($0) } }
    }
}

enum SettingsInitialAccountSelection {
    static func currentAccountID(
        from requestedID: BrevAccount.ID?,
        accounts: [BrevAccount]
    ) -> BrevAccount.ID? {
        guard !accounts.isEmpty else { return nil }
        if let requestedID,
           accounts.contains(where: { $0.id == requestedID }) {
            return requestedID
        }
        return accounts[0].id
    }
}
