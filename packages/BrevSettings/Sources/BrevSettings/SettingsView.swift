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

/// Top-level settings view. macOS mounts this inside `Settings { … }`,
/// iOS presents it modally or via a navigation push from the sidebar
/// gear button. See ADR-0012.
public struct SettingsView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Binding private var sectionRequest: SettingsSection?
    @State private var navigation: SettingsNavigationState
    /// The pane the compact stack pushes on first appearance (deep link).
    @State private var compactDeepLinkedSection: SettingsSection?
    @State private var selectedPluginContribution: RegisteredContribution?
    @State private var accounts: [BrevAccount] = []
    @State private var currentAccountID: BrevAccount.ID?
    private var interfaceDensity: MailboxListDensity { MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable }
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    @State private var searchText = ""
    #if os(macOS)
    @State private var searchFocusRequest = 0
    #else
    @FocusState private var searchFocused: Bool
    #endif
    @State private var searchTarget: String?
    /// The search result that opened the pane on screen. Two results can share
    /// a scroll target, so the target alone does not say which one it was.
    @State private var openedResultID: SettingsSearchResult.ID?
    @State private var selectedSourceID: MailSourceID?
    /// Mirrors the mail sidebar's icons preference (Settings → Mailbox View →
    /// Show folder icons) so one toggle compacts every icon rail.
    @AppStorage(FolderPreferences.Key.showIcons) private var showSidebarIcons = true
    @State private var folderExportController = MailFolderExportController()
    @State private var pimSourceModel: PIMSourceSettingsModel?
    private let mailboxContext: SettingsMailboxContext

    private let accountStore: any AccountStore
    private let settingsStore: SettingsPersistenceStore
    private let updateActions: SettingsUpdateActions
    private let updateRing: UpdateRing
    private let developerActions: DeveloperSettingsActions
    @Binding private var activeTheme: BrevTheme
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let isAddAccountAvailable: Bool
    private let onAddAccount: () async -> Void
    private let onSetDefaultAccount: (BrevAccount) async -> Void
    private let onSignOut: (BrevAccount) async -> Void
    private let onRemoveAccount: (BrevAccount, Bool) async -> Void
    private let linkedSourcesProvider: @MainActor (BrevAccount.ID) async -> [PIMSource]
    private let affectsOtherDevicesProvider: @MainActor (BrevAccount) async -> Bool
    private let onSignInRestoredAccount: (AccountBackupEntry) -> Void
    private let onAIProviderConfigurationChanged: () async -> Void
    private let agentMemoryController: AgentMemorySettingsController?
    #if os(macOS)
    private let localCLIAgentsController: LocalCLIAgentsSettingsController?
    #endif
    private let onSignInCodeConsentChanged: (BrevAccount.ID) -> Void
    private let backgroundIndexingModel: BackgroundIndexingStatusModel?
    private let onClose: (() -> Void)?
    private let allFolders: [Folder]
    private let currentFolderSourceID: MailSourceID?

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
        allFolders: [Folder] = [],
        currentFolderSourceID: MailSourceID? = nil,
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
        localCLIAgentsController: Any? = nil,
        onSignInCodeConsentChanged: @escaping (BrevAccount.ID) -> Void = { _ in },
        backgroundIndexingModel: BackgroundIndexingStatusModel? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.accountStore = accountStore
        self.mailboxContext = mailboxContext
        _selectedSourceID = State(initialValue: mailboxContext.selectedSourceID)
        self.settingsStore = settingsStore
        _interfaceDensityRaw = AppStorage(wrappedValue: MailboxListDensity.platformDefault.rawValue,
                                          MailboxViewPreferenceKey.listDensity, store: settingsStore.defaults)
        self.updateActions = updateActions
        self.updateRing = updateRing
        self.developerActions = developerActions
        _activeTheme = activeTheme
        _sectionRequest = sectionRequest
        _accounts = State(initialValue: initialAccounts)
        _currentAccountID = State(
            initialValue: SettingsInitialAccountSelection.currentAccountID(
                from: initialCurrentAccountID,
                accounts: initialAccounts
            )
        )
        _navigation = State(
            initialValue: SettingsNavigationState(
                selected: initialSection,
                availability: sectionAvailability
            )
        )
        _compactDeepLinkedSection = State(
            initialValue: pushesInitialSection ? sectionAvailability.fallback(for: initialSection) : nil
        )
        self.allFolders = allFolders
        self.currentFolderSourceID = currentFolderSourceID
        self.backendProvider = backendProvider
        _pimSourceModel = State(
            initialValue: pimSourceCoordinator.map {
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
        )
        self.isAddAccountAvailable = isAddAccountAvailable
        self.onAddAccount = onAddAccount
        self.onSetDefaultAccount = onSetDefaultAccount ?? { account in
            await accountStore.setCurrent(account.id)
        }
        self.onSignOut = onSignOut
        self.onRemoveAccount = onRemoveAccount ?? { account, _ in
            await accountStore.remove(account.id)
        }
        self.linkedSourcesProvider = linkedSourcesProvider
        self.affectsOtherDevicesProvider = affectsOtherDevicesProvider
        self.onAIProviderConfigurationChanged = onAIProviderConfigurationChanged
        self.agentMemoryController = agentMemoryController
        #if os(macOS)
        self.localCLIAgentsController = localCLIAgentsController as? LocalCLIAgentsSettingsController
        #else
        _ = localCLIAgentsController
        #endif
        self.onSignInCodeConsentChanged = onSignInCodeConsentChanged
        self.backgroundIndexingModel = backgroundIndexingModel
        self.onSignInRestoredAccount = onSignInRestoredAccount
        self.onClose = onClose
    }

    public var body: some View {
        settingsContent
            .brevDesktopSizing()
            .defaultAppStorage(settingsStore.defaults)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if folderExportController.state != .idle {
                    MailFolderExportStatusView(
                        state: folderExportController.state, sourceTitle: folderExportController.sourceTitle,
                        onCancel: { folderExportController.cancel() }, onDismiss: { folderExportController.dismiss() }
                    )
                    .padding(BrevSpacing.sm)
                }
            }
            .background(BrevWindowSurfaceBackground(role: .settings).ignoresSafeArea())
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
            .task {
                accounts = await accountStore.accounts
                currentAccountID = await accountStore.current?.id
                for await snapshot in accountStore.subscribe() {
                    accounts = snapshot
                    currentAccountID = await accountStore.current?.id
                }
            }
    }

    private var exportBackendSessionIDs: [ObjectIdentifier] {
        // Export can still own account A after switching account or settings page.
        accounts.compactMap { backendProvider($0.id).map { ObjectIdentifier($0) } }
    }

    @ViewBuilder
    private var settingsContent: some View {
        switch settingsLayout {
        case .split:
            splitSettingsContent
        case .stack:
            compactSettingsContent
        }
    }

    private var settingsLayout: SettingsLayoutKind {
        #if os(iOS)
        SettingsLayoutPolicy.layout(
            for: horizontalSizeClass,
            device: settingsDevice
        )
        #else
        .split
        #endif
    }

    #if os(iOS)
    private var settingsDevice: SettingsDeviceIdiom {
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
    }

    @ToolbarContentBuilder
    private var settingsDismissToolbar: some ToolbarContent {
        if SettingsDismissButtonPolicy.showsDismissButton(device: settingsDevice) {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Done", bundle: .module)) {
                    closeSettings()
                }
                .accessibilityLabel(String(localized: "Close Settings", bundle: .module))
                .foregroundStyle(theme.textPrimary.color)
            }
        }
    }

    #endif

    private func closeSettings() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private var splitSettingsContent: some View {
        #if os(iOS)
        NavigationSplitView {
            sidebar
                .frame(minWidth: 260, idealWidth: 300)
        } detail: {
            selectedDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.bgSecondary.color.ignoresSafeArea())
                .navigationTitle(selectedPluginContribution?.displayName ?? navigation.selected.category.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { settingsDismissToolbar }
        }
        // ~640 fits the narrowest regular-width iPad split scene (~678 pt);
        // the macOS window keeps its wider floor below.
        .frame(minWidth: 640, idealWidth: 820, minHeight: 480)
        #else
        NavigationSplitView {
            sidebar
                .frame(minWidth: 236, idealWidth: 248)
                // SwiftUI adds a sidebar toggle to any macOS
                // `NavigationSplitView`. Settings windows do not have one —
                // System Settings, Mail, and Xcode all keep the pane list
                // permanently visible, because collapsing it strands the user
                // in a detail pane with no way back to the list. The modifier
                // belongs on the column that contributes the item, not on the
                // split view.
                .toolbar(removing: .sidebarToggle)
        } detail: {
            selectedDetail
                .frame(minWidth: 620, idealWidth: 740, minHeight: 540)
        }
        .frame(minWidth: 900, minHeight: 600)
        #endif
    }

    private var compactSettingsContent: some View {
        NavigationStack {
            List {
                if !normalizedSearchText.isEmpty {
                    ForEach(searchResults) { result in
                        NavigationLink {
                            compactPane(for: result.section)
                                .environment(\.settingsSearchTarget, result.target)
                        } label: {
                            searchResultLabel(result, selected: false)
                        }
                        .settingsNavigationRow(theme: theme)
                    }
                } else {
                    compactRootSections
                }
                if !normalizedSearchText.isEmpty, searchResults.isEmpty {
                    settingsSearchEmptyState
                        .settingsNavigationRow(theme: theme)
                }
                if normalizedSearchText.isEmpty {
                    pluginSettingsGroup
                }
            }
            .navigationTitle(String(localized: "Settings", bundle: .module))
            .navigationDestination(item: $compactDeepLinkedSection) { section in
                compactPane(for: section)
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) { phoneSearch }
            .toolbar { settingsDismissToolbar }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .environment(\.defaultMinListRowHeight, BrevHitTarget.minimum)
            .settingsScrollEdgeChrome()
            #else
            .listStyle(.plain)
            #endif
            .scrollContentBackground(.hidden)
            .background(theme.bgSecondary.color.ignoresSafeArea())
        }
    }

    #if os(iOS)
    /// Keep the bottom field on its own opaque surface, clear of scrolling row labels.
    private var phoneSearch: some View {
        HStack(spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                if !searchFocused || !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "magnifyingglass")
                        .brevFont(.body)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .accessibilityHidden(true)
                }
                TextField(
                    String(localized: "Search Settings", bundle: .module),
                    text: $searchText,
                    prompt: Text("Search Settings", bundle: .module).foregroundColor(theme.textSecondary.color)
                )
                .textFieldStyle(.plain)
                .foregroundStyle(theme.textPrimary.color)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searchFocused = false }
                .padding(.vertical, BrevSpacing.xs)
                if !searchText.isEmpty {
                    BrevIconButton(systemName: "xmark.circle.fill", accessibilityLabel: "Clear search", bundle: .module) {
                        searchText = ""
                        searchFocused = true
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            }
            .foregroundStyle(theme.textSecondary.color)
            .padding(.leading, BrevSpacing.lg)
            .padding(.trailing, searchText.isEmpty ? BrevSpacing.lg : BrevSpacing.xs)
            .frame(minHeight: BrevHitTarget.minimum)
            .background(theme.bgPrimary.color, in: Capsule())
            .contentShape(Rectangle())
            .onTapGesture { searchFocused = true }
            .overlay {
                Capsule()
                    .strokeBorder(searchFocused ? theme.semanticAccent.color : theme.border.color)
                    .allowsHitTesting(false)
            }
            if searchFocused {
                Button(String(localized: "Cancel", bundle: .module)) {
                    searchFocused = false
                    searchText = ""
                }
                .frame(minHeight: BrevHitTarget.minimum)
            }
        }
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
    }
    #endif

    /// Compact-width links go straight to the pane. Keep the group headings
    /// for scanning and VoiceOver navigation, even when icons are hidden.
    @ViewBuilder
    private var compactRootSections: some View {
        ForEach(navigation.availability.groupedVisibleSections(matching: ""), id: \.group) { entry in
            Section {
                ForEach(entry.sections) { section in
                    NavigationLink {
                        compactPane(for: section)
                    } label: {
                        sectionRow(section)
                    }
                    .settingsNavigationRow(theme: theme)
                }
            } header: {
                if let label = entry.group.headerLabel {
                    Text(label)
                        .textCase(nil)
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func compactPane(for section: SettingsSection) -> some View {
        scopedDetail(for: section)
            .navigationTitle(section.compactTitle)
            .onAppear { navigation.select(section) }
        #if os(iOS)
            .navigationBarTitleDisplayMode(section == .calendarContacts ? .inline : .large)
            .onAppear { searchFocused = false }
            .toolbar { settingsDismissToolbar }
        #endif
    }

    @ViewBuilder
    private var sidebar: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            BrevSearchField(
                text: $searchText,
                prompt: String(localized: "Search Settings", bundle: .module),
                focusRequestID: searchFocusRequest
            )
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
            #endif
            if !normalizedSearchText.isEmpty {
                Button { searchText = "" } label: {
                    if let selectedPluginContribution {
                        sidebarRowChrome(pluginSettingsRow(selectedPluginContribution), selected: true)
                    } else {
                        sidebarRowChrome(categoryRow(navigation.selected.category, selected: true), selected: true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isSelected)
                .accessibilityHint(Text("Clear search", bundle: .module))
                .padding(.horizontal, BrevSpacing.md)
                List {
                    if searchResults.isEmpty { settingsSearchEmptyState }
                    ForEach(searchResults) { searchResultRow($0) }
                }
            } else {
                List {
                    Section { sidebarCategoryRows(supplementary: false) }
                    Section { sidebarCategoryRows(supplementary: true) }
                    if filteredSettingsGroups.isEmpty {
                        settingsSearchEmptyState
                    }
                    if normalizedSearchText.isEmpty {
                        pluginSettingsGroup
                    }
                }
            }
        }
        .listStyle(.sidebar)
        #if os(iOS)
            .searchable(
                text: $searchText,
                placement: .sidebar,
                prompt: String(localized: "Search Settings", bundle: .module)
            )
            .settingsScrollEdgeChrome()
        #endif
            .scrollContentBackground(.hidden)
            .background(BrevWindowSurfaceBackground(role: .sidebar).ignoresSafeArea())
        #if os(macOS)
            .background(BrevSplitViewColumnTransparencyFixer())
            // Handle arrows when the native sidebar list itself holds keyboard focus.
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let offset = press.key == .downArrow ? 1 : -1
                guard normalizedSearchText.isEmpty else {
                    return openSearchResult(offset: offset) ? .handled : .ignored
                }
                let categories = navigation.availability.visibleCategories
                guard let index = categories.firstIndex(of: navigation.selected.category) else { return .ignored }
                let next = min(max(index + offset, 0), categories.count - 1)
                selectCategory(categories[next])
                return .handled
            }
            // Return and the arrows typed in the search field itself.
            .background(SettingsSearchKeyMonitor { handleSearchKey($0) })
        #endif
    }

    #if os(macOS)
    /// The arrows step through the results, opening each; Return opens the
    /// best match unless a result is already open.
    private func handleSearchKey(_ key: SettingsSearchKey) -> Bool {
        guard key == .focus || !normalizedSearchText.isEmpty else { return false }
        switch key {
        case .focus:
            searchFocusRequest += 1
            return true
        case .down: return openSearchResult(offset: 1)
        case .up: return openSearchResult(offset: -1)
        case .submit:
            guard let best = searchResults.first else { return false }
            if !searchResults.contains(where: isShowing) { open(best) }
            return true
        }
    }
    #endif

    @ViewBuilder
    private func searchResultRow(_ result: SettingsSearchResult) -> some View {
        let selected = isShowing(result)
        Button { open(result) } label: {
            sidebarRowChrome(searchResultLabel(result, selected: selected), selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(sidebarRowInsets)
    }

    private func searchResultLabel(_ result: SettingsSearchResult, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(result.title)
                .fontWeight(sidebarRowWeight(selected: selected))
                .foregroundStyle(theme.textPrimary.color)
            if !result.path.isEmpty {
                Text(result.path)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    private func open(_ result: SettingsSearchResult) {
        searchTarget = result.target
        openedResultID = result.id
        selectedPluginContribution = nil
        navigation.select(result.section)
    }

    #if os(macOS)
    /// Opens the result `offset` rows from the one on screen, or the first one.
    private func openSearchResult(offset: Int) -> Bool {
        let results = searchResults
        guard !results.isEmpty else { return false }
        let next = results.firstIndex(where: isShowing).map { min(max($0 + offset, 0), results.count - 1) } ?? 0
        open(results[next])
        return true
    }
    #endif

    /// Whether the pane on screen was opened from this search result.
    private func isShowing(_ result: SettingsSearchResult) -> Bool {
        selectedPluginContribution == nil
            && navigation.selected == result.section
            && openedResultID == result.id
    }

    private func clearSearchTarget() {
        searchTarget = nil
        openedResultID = nil
    }

    private func selectCategory(_ category: SettingsCategory) {
        guard let section = category.sections(in: navigation.availability).first else { return }
        selectedPluginContribution = nil
        clearSearchTarget()
        navigation.select(section)
    }

    private func categoryRow(_ category: SettingsCategory, selected: Bool) -> some View {
        HStack(spacing: BrevSpacing.md) {
            if showSidebarIcons {
                Image(systemName: category.symbolName)
                    .brevFont(.body, desktopSize: 16)
                #if os(iOS)
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .accessibilityHidden(true)
                #endif
                    .foregroundStyle(categoryIconColor(category))
                    .frame(width: SettingsLayout.symbolWidth)
            }
            Text(category.sidebarTitle)
                .accessibilityLabel(category.title)
                .lineLimit(nil)
                .brevFont(.body, desktopSize: 14)
                .fontWeight(sidebarRowWeight(selected: selected))
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func categoryIconColor(_ category: SettingsCategory) -> Color {
        category.identityColor.map { theme.categoryColor($0).color } ?? theme.textSecondary.color
    }

    /// The selection fill alone is nearly the sidebar's own colour in some themes.
    private func sidebarRowWeight(selected: Bool) -> Font.Weight? {
        #if os(macOS)
        selected ? .semibold : .regular
        #else
        selected ? .semibold : nil
        #endif
    }

    private func sidebarCategoryRows(supplementary: Bool) -> some View {
        ForEach(navigation.availability.visibleCategories.filter { $0.isSupplementary == supplementary }) { category in
            let selected = selectedPluginContribution == nil && navigation.selected.category == category
            Button { selectCategory(category) } label: {
                sidebarRowChrome(categoryRow(category, selected: selected), selected: selected)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(category.title)
            .listRowInsets(sidebarRowInsets)
        }
    }

    /// Selection pill shared by category and extension rows so every sidebar
    /// icon sits on one column under the search field's glyph.
    private func sidebarRowChrome(_ row: some View, selected: Bool) -> some View {
        row
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, interfaceDensity.desktopSpacing(BrevSpacing.xs))
        #if os(iOS)
            .frame(maxWidth: .infinity, minHeight: BrevHitTarget.minimum, alignment: .leading)
        #else
            .frame(maxWidth: .infinity, minHeight: 26 + interfaceDensity.desktopSpacing(BrevSpacing.sm), alignment: .leading)
        #endif
            .background(selected ? theme.semanticAccent.color.opacity(theme.mode == .dark ? 0.28 : 0.16) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: sidebarRowCornerRadius, style: .continuous))
            .contentShape(Rectangle())
    }

    private var sidebarRowCornerRadius: CGFloat {
        #if os(macOS)
        SettingsLayout.sidebarSelectionCornerRadius
        #else
        BrevRadius.md
        #endif
    }

    /// The sidebar list insets rows a few points inside the search field;
    /// pull the pill out so both share the same leading and trailing edges.
    private var sidebarRowInsets: EdgeInsets {
        #if os(macOS)
        EdgeInsets(top: 1, leading: -BrevSpacing.xs, bottom: 1, trailing: -BrevSpacing.xs)
        #else
        EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0)
        #endif
    }

    @ViewBuilder
    private var pluginSettingsGroup: some View {
        let contributions = SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            BrevPluginRegistry.shared.registeredContributions(for: .settingsPanel),
            defaults: settingsStore.defaults
        )
        if !contributions.isEmpty {
            Section {
                ForEach(contributions) { contribution in
                    #if os(iOS)
                    NavigationLink {
                        if let view = BrevPluginRegistry.shared.view(for: contribution) {
                            view
                                .environment(\.brevTheme, theme)
                                .navigationTitle(contribution.displayName)
                        }
                    } label: {
                        pluginSettingsRow(contribution)
                    }
                    .settingsNavigationRow(theme: theme)
                    #else
                    Button {
                        selectedPluginContribution = contribution
                    } label: {
                        sidebarRowChrome(
                            pluginSettingsRow(contribution)
                                .fontWeight(sidebarRowWeight(selected: selectedPluginContribution == contribution)),
                            selected: selectedPluginContribution == contribution
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedPluginContribution == contribution ? .isSelected : [])
                    .listRowInsets(sidebarRowInsets)
                    #endif
                }
            } header: {
                Text("Extensions", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                #if os(macOS)
                    .padding(.leading, BrevSpacing.sm)
                #endif
            }
        }
    }

    private func pluginSettingsRow(_ contribution: RegisteredContribution) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            if showSidebarIcons {
                Image(systemName: contribution.sfSymbolName)
                    .symbolRenderingMode(.hierarchical)
                    .brevFont(.body)
                #if os(iOS)
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .accessibilityHidden(true)
                #endif
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: SettingsLayout.symbolWidth)
            }
            Text(contribution.displayName)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func detail(for section: SettingsSection) -> some View {
        switch section {
        case .accounts:
            AccountsSection(
                accounts: accounts,
                currentAccountID: currentAccountID,
                backendProvider: backendProvider,
                isAddAccountAvailable: isAddAccountAvailable,
                onAddAccount: onAddAccount,
                onSetDefault: onSetDefaultAccount,
                onSignOut: onSignOut,
                onRemoveAccount: onRemoveAccount,
                linkedSourcesProvider: linkedSourcesProvider,
                affectsOtherDevicesProvider: affectsOtherDevicesProvider,
                unsyncedChangeCountProvider: { [pimSourceModel] sourceIDs in
                    await pimSourceModel?.unsyncedChangeCount(for: sourceIDs) ?? 0
                },
                onSignInRestoredAccount: onSignInRestoredAccount
            )
        case .appearance:
            AppearanceSection(
                activeTheme: $activeTheme,
                settingsStore: settingsStore
            )
        case .mailboxView:
            MailboxViewSection(settingsStore: settingsStore)
        case .signature:
            SignatureSection(settingsStore: settingsStore, accounts: accounts)
        case .compose:
            ComposeSection(settingsStore: settingsStore)
        case .templates:
            TemplatesSection(settingsStore: settingsStore, accounts: accounts)
        case .vipAndReminders:
            VIPAndRemindersSection(settingsStore: settingsStore)
        case .profiles:
            #if os(macOS)
            MailProfilesSection(mailboxes: mailboxContext.mailboxes, settingsStore: settingsStore)
            #else
            // Not in the iOS section list: the mailbox list opens its own sheet.
            EmptyView()
            #endif
        case .smartViews:
            SmartViewsSection(mailboxes: mailboxContext.mailboxes, settingsStore: settingsStore)
        case .rules:
            RulesSection(
                settingsStore: settingsStore,
                accounts: accounts,
                currentAccountID: selectedSourceID?.accountID ?? currentAccountID,
                backendProvider: backendProvider
            )
        case .autoReply:
            VacationResponderSection(
                settingsStore: settingsStore,
                accounts: accounts,
                backendProvider: backendProvider
            )
        case .folderSync:
            FolderSyncSettingsSection(
                folders: selectedMailbox?.folders ?? allFolders,
                sourceID: selectedMailbox?.id ?? currentFolderSourceID,
                backend: currentBackend,
                settingsStore: settingsStore
            )
            .id(selectedSourceID)
        case .mailStorage:
            MailStorageSection(
                account: currentAccount,
                backend: currentBackend,
                settingsStore: settingsStore,
                localBackend: backendProvider(LocalMailBackend.accountID) as? LocalMailBackend,
                backgroundIndexingModel: backgroundIndexingModel
            )
            .id(selectedSourceID?.accountID)
        case .calendarContacts:
            CalendarContactsSection(
                model: pimSourceModel,
                googleAccounts: accounts.filter {
                    $0.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier
                }
            )
        case .importExport:
            ImportExportSection(
                backendProvider: backendProvider,
                accounts: accounts,
                currentAccountID: selectedSourceID?.accountID ?? currentAccountID,
                exportController: folderExportController,
                allFolders: allFolders,
                settingsStore: settingsStore,
                localBackendProvider: {
                    backendProvider(LocalMailBackend.accountID) as? LocalMailBackend
                }
            )
        case .security:
            SecuritySection(settingsStore: settingsStore)
        case .agentAccess:
            AgentAccessSection(
                settingsStore: settingsStore,
                accounts: accounts
            )
        case .preferenceSync:
            #if os(macOS)
            PreferenceSyncSection(
                settingsStore: settingsStore,
                accounts: accounts,
                localBackendProvider: { backendProvider(LocalMailBackend.accountID) as? LocalMailBackend }
            )
            #else
            PreferenceSyncSection(settingsStore: settingsStore)
            #endif
        case .privacy:
            PrivacySection(
                settingsStore: settingsStore,
                onAIProviderConfigurationChanged: onAIProviderConfigurationChanged
            )
        case .notifications:
            NotificationSection(
                settingsStore: settingsStore,
                accounts: accounts,
                signInAssessmentAvailable: { accountID in
                    backendProvider(accountID)?.extendedCapabilities
                        .contains(.trustedSignInAssessment) ?? false
                },
                signInArchiveAvailable: { accountID in
                    // Mirrors the Archive destination the notification executor uses.
                    // nil while the account is not connected, so Settings shows the stored choice.
                    guard let backend = backendProvider(accountID),
                          let folders = try? await backend.folders()
                    else { return nil }
                    return folders.contains { $0.role == .archive || $0.role == .allMail }
                },
                onSignInCodeConsentChanged: onSignInCodeConsentChanged
            )
        case .updates:
            UpdatesSection(
                settingsStore: settingsStore,
                updateActions: updateActions,
                ring: updateRing
            )
        case .aiWriter:
            AIWriterSection(
                settingsStore: settingsStore,
                accounts: accounts,
                agentMemoryController: agentMemoryController,
                localCLIAgentsController: {
                    #if os(macOS)
                    return localCLIAgentsController
                    #else
                    return nil
                    #endif
                }(),
                onProviderConfigurationChanged: onAIProviderConfigurationChanged
            )
        case .developer:
            DeveloperSection(settingsStore: settingsStore, actions: developerActions)
        case .about:
            AboutSection()
        }
    }

    @ViewBuilder
    private var selectedDetail: some View {
        if let contribution = selectedPluginContribution,
           let view = BrevPluginRegistry.shared.view(for: contribution) {
            view
                .environment(\.brevTheme, theme)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                let category = navigation.selected.category
                let sections = category.sections(in: navigation.availability)
                if sections.count > 1 {
                    VStack(alignment: .leading, spacing: BrevSpacing.md) {
                        #if os(macOS)
                        SettingsPaneTitle(title: category.sidebarTitle)
                        #endif
                        ViewThatFits(in: .horizontal) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                #if os(macOS)
                                sectionTabs(category: category, sections: sections)
                                #else
                                sectionPicker(category: category, sections: sections)
                                    .pickerStyle(.segmented)
                                    .fixedSize(horizontal: true, vertical: false)
                                #endif
                            }
                            sectionPicker(category: category, sections: sections)
                                .pickerStyle(.menu)
                        }
                    }
                    .padding(.horizontal, SettingsLayout.paneHorizontalInset(interfaceDensity))
                    #if os(iOS)
                        .padding(.vertical, BrevSpacing.lg)
                    #else
                        // The page below adds its own margin above the first line.
                        .padding(.top, BrevSpacing.lg)
                        .padding(.bottom, BrevSpacing.sm)
                    #endif
                    #if os(macOS)
                    // Match the scroll pane’s tint over the window material, including behind the title bar.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea(edges: .top))
                    #endif
                    #if os(iOS)
                    BrevDivider()
                        .padding(.horizontal, SettingsLayout.paneHorizontalInset(interfaceDensity))
                    #endif
                }
                scopedDetail(for: navigation.selected)
                    .environment(\.settingsSearchTarget, searchTarget)
                #if os(macOS)
                    .environment(\.settingsTabNamesPane, sections.count > 1)
                    .environment(\.settingsAccountSources, accountSourceOrder)
                #endif
            }
        }
    }

    #if os(macOS)
    /// The category's panes.
    private func sectionTabs(category: SettingsCategory, sections: [SettingsSection]) -> some View {
        SettingsChipPicker(label: category.title, options: sections, title: \.title, selection: selectedSection)
    }

    /// Accounts in the mail sidebar's order, so each keeps its colour here;
    /// the account list's own order until the mail window has loaded.
    private var accountSourceOrder: [MailSourceID] {
        mailboxContext.mailboxes.isEmpty
            ? accounts.map { MailSourceID(accountID: $0.id, mailboxID: "") }
            : mailboxContext.colorOrder
    }
    #endif

    private var selectedSection: Binding<SettingsSection> {
        Binding(
            get: { navigation.selected },
            set: { section in clearSearchTarget(); navigation.select(section) }
        )
    }

    private func sectionPicker(category: SettingsCategory, sections: [SettingsSection]) -> some View {
        Picker(category.title, selection: selectedSection) {
            ForEach(sections) { section in Text(section.title).tag(section) }
        }
        .labelsHidden()
    }

    private func scopedDetail(for section: SettingsSection) -> some View {
        #if os(iOS)
        // iPhone panes scroll the scope with their content so the large
        // navigation title flows straight into the pane, as in iOS Settings.
        detail(for: section)
            .environment(\.settingsScopeCaption, settingsScopeCaption(for: section))
            .environment(\.settingsScopeAccessory, inlineSettingsScope(for: section))
            .background(theme.bgSecondary.color.ignoresSafeArea())
        #else
        VStack(spacing: 0) {
            settingsScope(for: section)
                .background(BrevWindowSurfaceBackground(role: .content))
            detail(for: section)
        }
        .environment(\.settingsScopeCaption, settingsScopeCaption(for: section))
        #endif
    }

    #if os(iOS)
    private func inlineSettingsScope(for section: SettingsSection) -> AnyView? {
        switch section {
        case .mailStorage:
            AnyView(
                SettingsRowLabel(
                    symbolName: "person.crop.circle",
                    title: currentAccount?.emailAddress ?? String(localized: "No account selected", bundle: .module),
                    subtitle: String(localized: "Storage and repair actions apply to this entire account.", bundle: .module)
                )
            )
        case .folderSync:
            AnyView(inlineMailboxPicker)
        default:
            nil
        }
    }

    @ViewBuilder
    private var inlineMailboxPicker: some View {
        if mailboxContext.mailboxes.isEmpty {
            SettingsRowLabel(
                symbolName: "tray",
                title: String(localized: "Mailbox", bundle: .module),
                subtitle: String(localized: "Open a mailbox in Mail to choose its settings.", bundle: .module)
            )
        } else {
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: BrevSpacing.md) {
                        mailboxRowTitle
                        Spacer(minLength: BrevSpacing.sm)
                        mailboxMenu.fixedSize()
                            .padding(.trailing, -SettingsLayout.menuButtonInset)
                    }
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    mailboxRowTitle
                    wrappingMailboxMenu
                        .settingsStackedControl()
                }
            }
            .frame(minHeight: 44)
        }
    }

    private var mailboxRowTitle: some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: "tray")
            Text("Mailbox", bundle: .module)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
    }

    /// The system menu button clips a wrapped label, so accessibility sizes
    /// use a plain menu whose label can grow onto a second line.
    private var wrappingMailboxMenu: some View {
        Menu {
            mailboxPicker.pickerStyle(.inline)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xxs) {
                Text(selectedMailbox.map(mailboxPickerTitle) ?? String(localized: "Choose mailbox", bundle: .module))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
            .brevFont(.body)
            .foregroundStyle(theme.textSecondary.color)
        }
        .accessibilityLabel(String(localized: "Settings mailbox", bundle: .module))
    }

    private var mailboxMenu: some View {
        mailboxPicker
            .pickerStyle(.menu)
            .accessibilityLabel(String(localized: "Settings mailbox", bundle: .module))
    }

    private var mailboxPicker: some View {
        Picker(String(localized: "Mailbox", bundle: .module), selection: $selectedSourceID) {
            if selectedMailbox == nil {
                Text("Choose mailbox", bundle: .module).tag(MailSourceID?.none)
            }
            ForEach(mailboxContext.mailboxes) { item in
                Text(verbatim: mailboxPickerTitle(item)).tag(Optional(item.id))
            }
        }
        .labelsHidden()
    }
    #endif

    private func settingsScopeCaption(for section: SettingsSection) -> String? {
        [.mailboxView, .compose, .vipAndReminders, .privacy, .preferenceSync].contains(section)
            ? String(localized: "Applies to all mailboxes", bundle: .module)
            : nil
    }

    private var selectedMailbox: SettingsMailbox? {
        mailboxContext.mailboxes.first { $0.id == selectedSourceID }
    }

    @ViewBuilder
    private func settingsScope(for section: SettingsSection) -> some View {
        if section == .mailStorage || section == .folderSync {
            Group {
                if mailboxContext.mailboxes.isEmpty {
                    SettingsRowLabel(
                        symbolName: "tray",
                        title: section == .mailStorage
                            ? currentAccount?.emailAddress ?? String(localized: "No account selected", bundle: .module)
                            : String(localized: "Mailbox", bundle: .module),
                        subtitle: section == .mailStorage
                            ? String(localized: "Storage and repair actions apply to this entire account.", bundle: .module)
                            : String(localized: "Open a mailbox in Mail to choose its settings.", bundle: .module)
                    )
                } else {
                    SettingsPickerRow(
                        symbolName: "tray",
                        title: String(localized: "Mailbox", bundle: .module),
                        subtitle: section == .mailStorage
                            ? String(localized: "Storage and repair actions apply to this entire account.", bundle: .module)
                            : String(localized: "These settings apply only to the selected mailbox.", bundle: .module),
                        selection: $selectedSourceID,
                        mailbox: selectedMailbox
                    ) {
                        if selectedMailbox == nil {
                            Text("Choose mailbox", bundle: .module).tag(MailSourceID?.none)
                        }
                        ForEach(mailboxContext.mailboxes) { item in
                            Text(verbatim: mailboxPickerTitle(item))
                                .tag(Optional(item.id))
                        }
                    }
                    .accessibilityLabel(String(localized: "Settings mailbox", bundle: .module))
                }
            }
            // The same content column as the pane below it.
            .frame(maxWidth: SettingsLayout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, SettingsLayout.paneHorizontalInset(interfaceDensity))
            .padding(.vertical, BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.separator.color).frame(height: 1)
            }
        }
    }

    /// Display names stay short in the scope menu; the address is only added
    /// when two mailboxes would otherwise read the same.
    private func mailboxPickerTitle(_ item: SettingsMailbox) -> String {
        let name = item.mailbox.displayName
        let isAmbiguous = name.isEmpty
            || mailboxContext.mailboxes.filter { $0.mailbox.displayName == name }.count > 1
        return isAmbiguous ? item.mailbox.email : name
    }

    private var currentBackend: (any MailBackend)? {
        guard let accountID = currentAccount?.id else { return nil }
        return backendProvider(accountID)
    }

    private var currentAccount: BrevAccount? {
        guard let currentAccountID = selectedSourceID?.accountID ?? currentAccountID else { return accounts.first }
        return accounts.first { $0.id == currentAccountID }
    }

    private func sectionRow(_ section: SettingsSection) -> some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            if showSidebarIcons {
                // Fixed icon column so wide SF Symbols (paintpalette, calendar.badge…)
                // don't push labels out of vertical alignment with narrower glyphs.
                SettingsSymbol(
                    symbolName: section.symbolName,
                    color: section.category.identityColor.map { theme.categoryColor($0) }
                )
                .brevFont(.body)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            Text(section.title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var searchResults: [SettingsSearchResult] {
        SettingsSearchResult.results(for: normalizedSearchText, sections: navigation.availability.visibleSections)
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSettingsGroups: [(group: SettingsSectionGroup, sections: [SettingsSection])] {
        navigation.availability.groupedVisibleSections(matching: normalizedSearchText)
    }

    private var settingsSearchEmptyState: some View {
        VStack(spacing: BrevSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme.textTertiary.color)
            Text("No Settings Found", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Try a setting name, action, or provider.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, BrevSpacing.lg)
    }
}

private extension View {
    func settingsNavigationRow(theme: BrevTheme) -> some View {
        listRowInsets(EdgeInsets(
            top: BrevSpacing.sm, leading: BrevSpacing.lg, bottom: BrevSpacing.sm, trailing: BrevSpacing.lg
        ))
        .listRowBackground(theme.bgPrimary.color)
        .listRowSeparatorTint(theme.separator.color)
    }
}

enum SettingsPluginVisibilityPolicy {
    static let defaultIsDebugBuild: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    /// Filters settings panel contributions so the built-in Example Plugin stays
    /// hidden from default/production Settings unless running a debug build with
    /// an explicit opt-in (`BREV_SHOW_EXAMPLE_PLUGIN=1` or Developer → Show
    /// Example Plugin).
    static func visibleSettingsContributions(
        _ contributions: [RegisteredContribution],
        isDebugBuild: Bool = defaultIsDebugBuild,
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [RegisteredContribution] {
        let allowsExamplePlugin = DeveloperSettings.isExamplePluginEnabled(
            environment: environment,
            defaults: defaults,
            isDeveloperBuild: isDebugBuild
        )
        return contributions.filter { contribution in
            contribution.pluginID != DeveloperSettings.examplePluginIdentifier || allowsExamplePlugin
        }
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

private struct RoadmapSection: View {
    let title: String
    let subtitle: String

    var body: some View {
        SectionScaffold(title: title, subtitle: subtitle) {
            EmptyView()
        }
    }
}
