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
import BrevDesign
import BrevThemes
import SwiftUI

// MARK: - RulesSection

/// Top-level rules section. The Mac lists the rules it runs itself and the
/// ones the provider runs on one page. iPhone and iPad switch between them.
///
/// The section needs access to a `MailBackend` so it can call the
/// `ServerRuleManaging` extension service. The caller passes a
/// `backendProvider` closure; the section uses the active account
/// id to look up the matching backend.
public struct RulesSection: View {
    @Environment(\.brevTheme) private var theme
    #if os(iOS)
    @Environment(\.settingsSearchTarget) private var searchTarget
    @State private var selectedTab: RulesTab = .local
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    private let currentAccountID: BrevAccount.ID?
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    public init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        currentAccountID: BrevAccount.ID?,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.currentAccountID = currentAccountID
        self.backendProvider = backendProvider
    }

    #if os(macOS)
    public var body: some View {
        SectionScaffold(
            title: String(localized: "Rules", bundle: .module),
            subtitle: String(
                localized: "Let Brev or your mail provider sort new mail for you, such as moving newsletters to a folder.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                if let backend = activeBackend {
                    LocalRulesPane(settingsStore: settingsStore, backend: backend)
                        .id(backend.account.id)
                    ServerRulesPane(
                        backend: backend,
                        accounts: accounts,
                        currentAccountID: currentAccountID,
                        backendProvider: backendProvider
                    )
                } else {
                    signInCallout
                }
            }
        }
    }
    #else
    public var body: some View {
        SectionScaffold(
            title: String(localized: "Rules", bundle: .module),
            subtitle: String(
                localized: "Provider-side filters and local-only rules. Local rules run regardless of server support.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                tabPicker
                if let backend = activeBackend {
                    tabContent(for: backend)
                } else {
                    signInCallout
                }
            }
        }
        .onChange(of: searchTarget, initial: true) {
            if let searchTarget {
                selectedTab = searchTarget == RulesTab.server.title ? .server : .local
            }
        }
    }
    #endif

    private var signInCallout: some View {
        SettingsInfoCallout(
            symbolName: "person.crop.circle.badge.questionmark",
            message: String(localized: "Sign in to an account to manage rules.", bundle: .module),
            tone: .info
        )
    }

    private var activeBackend: (any MailBackend)? {
        guard let currentAccountID else { return nil }
        return backendProvider(currentAccountID)
    }

    #if os(iOS)
    private var tabPicker: some View {
        Section {
            rulesSourcePicker
        }
        .listRowBackground(theme.bgPrimary.color)
    }

    private var rulesSourcePicker: some View {
        Picker(String(localized: "Rules source", bundle: .module), selection: $selectedTab) {
            ForEach(RulesTab.allCases) { tab in
                Text(tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private func tabContent(for backend: any MailBackend) -> some View {
        switch selectedTab {
        case .server:
            ServerRulesPane(
                backend: backend,
                accounts: accounts,
                currentAccountID: currentAccountID,
                backendProvider: backendProvider
            )
        case .local:
            LocalRulesPane(
                settingsStore: settingsStore,
                backend: backend
            )
            .id(backend.account.id)
        }
    }
    #endif
}

private enum RulesTab: String, CaseIterable, Identifiable, Hashable {
    case local
    case server

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return String(localized: "Local rules", bundle: .module)
        case .server: return String(localized: "Server rules", bundle: .module)
        }
    }
}

// MARK: - Server rules pane

private struct ServerRulesPane: View {
    @Environment(\.brevTheme) private var theme
    let backend: any MailBackend
    let accounts: [BrevAccount]
    let currentAccountID: BrevAccount.ID?
    let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    @State private var rules: [ServerRule] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var editorDraft: RuleEditorDraft?
    @State private var newRuleDraft: RuleEditorDraft?
    @State private var pendingDeleteID: ServerRule.ID?
    @State private var statusMessage: String?
    @State private var permissionRequirement: AccountPermissionRequiredError?
    @State private var pendingAction: PendingRuleAction?

    private enum PendingRuleAction {
        case toggle(ServerRule, isEnabled: Bool)
        case delete(ServerRule.ID)

        var ruleID: ServerRule.ID {
            switch self {
            case .toggle(let rule, _): rule.id
            case .delete(let ruleID): ruleID
            }
        }
    }

    var body: some View {
        SettingsGroupStack {
            #if os(iOS)
            capabilityGroup.id(RulesTab.server.title)
            #endif
            listGroup
        }
        .task(id: backend.account.id) { await reload() }
    }

    private func editor(for draft: RuleEditorDraft, onClose: @escaping () -> Void) -> some View {
        ServerRuleEditorView(
            draft: draft,
            backend: backend,
            onSave: { saved in
                // Providers without in-place edits answer with a new ID.
                rules.removeAll { $0.id == draft.id && $0.id != saved.id }
                upsertRule(saved)
                statusMessage = String(localized: "Saved \"\(saved.name)\".", bundle: .module)
            },
            onClose: onClose
        )
    }

    private var isServerRulesSupported: Bool {
        backend.capabilities.contains(.serverRules)
    }

    #if os(iOS)
    private var capabilityGroup: some View {
        SettingsGroup(
            title: String(localized: "Account support", bundle: .module),
            subtitle: isServerRulesSupported ? "" : String(
                localized: "Server-side rules are not supported by this account.", bundle: .module
            ),
            symbolName: "server.rack"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if isServerRulesSupported {
                    SettingsInfoCallout(
                        symbolName: "checkmark.seal",
                        message: String(
                            localized: "Server rules are evaluated before mail reaches your device. Local rules still run on top of them.",
                            bundle: .module
                        ),
                        tone: .info
                    )
                } else {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: String(localized: "Use local rules instead — they work for every account.", bundle: .module),
                        tone: .warning
                    )
                }
            }
        }
    }

    #endif

    #if os(macOS)
    private var listTitle: String { RulesTab.server.title }

    private var listSubtitle: String {
        isServerRulesSupported
            ? String(
                localized: "\(backend.account.emailAddress) runs these before mail reaches this Mac, from top to bottom. Change the order on your provider's website.",
                bundle: .module
            )
            : String(
                localized: "\(backend.account.emailAddress) does not let Brev manage rules on the server. Use local rules instead.",
                bundle: .module
            )
    }
    #else
    private let listTitle = String(localized: "Configured rules", bundle: .module)
    private let listSubtitle = String(
        localized: "Rules run from top to bottom. Change the order on your provider's website.",
        bundle: .module
    )
    #endif

    @ViewBuilder
    private var listGroup: some View {
        #if os(macOS)
        if isServerRulesSupported {
            configuredRules
        } else {
            // One line is enough: there is nothing to do here.
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(listTitle)
                    .id(listTitle)
                    .brevFont(.headline, desktopSize: SettingsLayout.groupTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(listSubtitle)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #else
        configuredRules
        #endif
    }

    private var configuredRules: some View {
        SettingsGroup(title: listTitle, subtitle: listSubtitle, symbolName: "list.bullet.rectangle") {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if !isServerRulesSupported {
                    notSupportedCallout
                } else if isLoading && rules.isEmpty {
                    HStack(spacing: BrevSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading server rules…", bundle: .module)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                } else if let loadError {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: loadError,
                        tone: .warning
                    )
                } else if rules.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "checklist.unchecked",
                        message: String(
                            localized: "No server rules yet. Add one to filter mail before it reaches your device.",
                            bundle: .module
                        ),
                        tone: .info
                    )
                } else {
                    SettingsList(rules) { rule in
                        ServerRuleRow(
                            rule: rule,
                            showsEnabledToggle: backend.extensionService(ServerRuleManaging.self)?.ruleFeatures
                                .contains(.disabling) ?? true,
                            onToggle: { isEnabled in toggle(rule: rule, isEnabled: isEnabled) },
                            onEdit: { editorDraft = RuleEditorDraft(rule: rule) },
                            onDelete: { pendingDeleteID = rule.id }
                        )
                        .sheet(item: editorBinding(for: rule)) { draft in
                            editor(for: draft) { editorDraft = nil }
                        }
                        .confirmationDialog(
                            String(localized: "Delete server rule?", bundle: .module),
                            isPresented: deleteDialogBinding(for: rule)
                        ) {
                            Button(String(localized: "Delete rule", bundle: .module), role: .destructive) {
                                confirmDelete(ruleID: rule.id)
                            }
                            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { pendingDeleteID = nil }
                        } message: {
                            Text(
                                "Server rule \"\(rule.name)\" will be removed. Local rules are not affected.",
                                bundle: .module
                            )
                        }
                        .accountPermissionPrompt(permissionBinding(for: rule), retry: retryPendingAction)
                    }
                }

                SettingsButtonRow {
                    SettingsButton(
                        String(localized: "Add rule", bundle: .module),
                        systemImage: SettingsButton.addSymbol,
                        style: .secondary
                    ) {
                        newRuleDraft = RuleEditorDraft.newServerRule()
                    }
                    .disabled(!isServerRulesSupported)
                    .sheet(item: $newRuleDraft) { draft in
                        editor(for: draft) { newRuleDraft = nil }
                    }
                    SettingsButton(
                        String(localized: "Refresh", bundle: .module),
                        systemImage: Self.refreshSymbol,
                        style: .tertiary
                    ) {
                        Task { await reload(force: true) }
                    }
                    .disabled(isLoading || !isServerRulesSupported)
                }

                if let statusMessage {
                    SettingsInfoCallout(
                        symbolName: "checkmark.circle",
                        message: statusMessage,
                        tone: .success
                    )
                }
            }
        }
    }

    /// The refresh arrow of the macOS button; iOS rows carry text alone.
    private static let refreshSymbol: String? = {
        #if os(macOS)
        "arrow.clockwise"
        #else
        nil
        #endif
    }()

    /// iOS only: macOS hides the list when the account has no server rules.
    @ViewBuilder
    private var notSupportedCallout: some View {
        #if os(iOS)
        SettingsInfoCallout(
            symbolName: "exclamationmark.triangle",
            message: String(
                localized: "Server rules are not supported by this account. The list below is read-only.",
                bundle: .module
            ),
            tone: .warning
        )
        #else
        EmptyView()
        #endif
    }

    // Each rule presents its own editor and dialogs, see `SettingsGroup`.

    private func editorBinding(for rule: ServerRule) -> Binding<RuleEditorDraft?> {
        Binding(
            get: { editorDraft?.id == rule.id ? editorDraft : nil },
            set: { editorDraft = $0 }
        )
    }

    private func deleteDialogBinding(for rule: ServerRule) -> Binding<Bool> {
        Binding(
            get: { pendingDeleteID == rule.id },
            set: { if !$0 { pendingDeleteID = nil } }
        )
    }

    private func permissionBinding(for rule: ServerRule) -> Binding<AccountPermissionRequiredError?> {
        Binding(
            get: { pendingAction?.ruleID == rule.id ? permissionRequirement : nil },
            set: { permissionRequirement = $0 }
        )
    }

    private func retryPendingAction() async {
        switch pendingAction {
        case .toggle(let rule, let isEnabled): await toggleNow(rule: rule, isEnabled: isEnabled, afterGrant: true)
        case .delete(let ruleID): await deleteNow(ruleID: ruleID, afterGrant: true)
        case nil: break
        }
    }

    private func reload(force: Bool = false) async {
        guard isServerRulesSupported else {
            rules = []
            loadError = nil
            return
        }
        guard let service = backend.extensionService(ServerRuleManaging.self) else {
            rules = []
            loadError = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let sourceID = currentSourceID
            let fetched = try await service.serverRules(for: sourceID)
            rules = fetched
            loadError = nil
            _ = force // explicit no-op; placeholder for future cache-busting
        } catch {
            loadError = String(localized: "Couldn't load server rules: \(error.localizedDescription)", bundle: .module)
        }
    }

    private var currentSourceID: MailSourceID {
        // Prefer the active source for the backend; fall back to a
        // synthesized source id matching the account + its first
        // available mailbox id.
        let mailboxID = backend.account.id
        return MailSourceID(accountID: backend.account.id, mailboxID: mailboxID)
    }

    private func toggle(rule: ServerRule, isEnabled: Bool) {
        Task { await toggleNow(rule: rule, isEnabled: isEnabled) }
    }

    private func toggleNow(rule: ServerRule, isEnabled: Bool, afterGrant: Bool = false) async {
        guard let service = backend.extensionService(ServerRuleManaging.self),
              isServerRulesSupported else { return }
        var updated = rule
        updated.isEnabled = isEnabled
        do {
            let saved = try await service.saveServerRule(updated, sourceID: currentSourceID)
            rules.removeAll { $0.id == rule.id && $0.id != saved.id }
            upsertRule(saved)
            statusMessage = isEnabled
                ? String(localized: "Enabled \"\(saved.name)\".", bundle: .module)
                : String(localized: "Disabled \"\(saved.name)\".", bundle: .module)
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingAction = .toggle(rule, isEnabled: isEnabled)
                permissionRequirement = requirement
                return
            }
            loadError = String(localized: "Couldn't update rule: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func upsertRule(_ saved: ServerRule) {
        if let index = rules.firstIndex(where: { $0.id == saved.id }) {
            rules[index] = saved
        } else {
            rules.append(saved)
        }
    }

    private func confirmDelete(ruleID: ServerRule.ID) {
        pendingDeleteID = nil
        Task { await deleteNow(ruleID: ruleID) }
    }

    private func deleteNow(ruleID: ServerRule.ID, afterGrant: Bool = false) async {
        guard let service = backend.extensionService(ServerRuleManaging.self),
              isServerRulesSupported else { return }
        let name = rules.first(where: { $0.id == ruleID })?.name ?? String(localized: "rule.lower", bundle: .module)
        do {
            try await service.deleteServerRule(id: ruleID, sourceID: currentSourceID)
            rules.removeAll { $0.id == ruleID }
            statusMessage = String(localized: "Deleted \"\(name)\".", bundle: .module)
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingAction = .delete(ruleID)
                permissionRequirement = requirement
                return
            }
            loadError = String(localized: "Couldn't delete rule: \(error.localizedDescription)", bundle: .module)
        }
    }
}

private struct ServerRuleRow: View {
    @Environment(\.brevTheme) private var theme
    let rule: ServerRule
    /// False when the provider's rules cannot be turned off (Gmail filters).
    let showsEnabledToggle: Bool
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.sm) {
                if showsEnabledToggle {
                    SettingsSwitch(
                        label: rule.name,
                        isOn: Binding(
                            get: { rule.isEnabled },
                            set: { onToggle($0) }
                        )
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                    Text(conditionSummary)
                        .settingsListDetail()
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }

                Spacer(minLength: BrevSpacing.sm)

                SettingsButton(String(localized: "Edit", bundle: .module), style: .tertiary) { onEdit() }
                SettingsDeleteButton(
                    label: String(localized: "Delete rule \(rule.name)", bundle: .module),
                    action: onDelete
                )
            }

            HStack(spacing: BrevSpacing.xs) {
                ForEach(Array(rule.actions.enumerated()), id: \.offset) { _, action in
                    ActionBadge(action: action)
                }
                if rule.actions.isEmpty {
                    Text("No actions", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textTertiary.color)
                }
            }
        }
        #if os(iOS)
        .padding(BrevSpacing.md)
        #endif
    }

    private var conditionSummary: String {
        if rule.conditions.isEmpty {
            return String(localized: "Always", bundle: .module)
        }
        return rule.conditions
            .map(ServerRuleConditionSummary.shortLabel(for:))
            .joined(separator: " · ")
    }
}

private struct ActionBadge: View {
    @Environment(\.brevTheme) private var theme
    let action: ServerRuleAction

    var body: some View {
        Text(ServerRuleActionSummary.shortLabel(for: action))
            .brevFont(.caption)
            .foregroundStyle(action.isDestructive ? theme.danger.color : theme.textSecondary.color)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xxs)
            .background(theme.bgSecondary.color)
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
    }
}

// MARK: - Local rules pane

private struct LocalRulesPane: View {
    @Environment(\.brevTheme) private var theme
    let settingsStore: SettingsPersistenceStore
    let backend: any MailBackend

    @State private var senderMoves: [SenderMoveRule]
    @State private var settings: LocalRulesSettings
    @State private var editorDraft: RuleEditorDraft?
    @State private var newRuleDraft: RuleEditorDraft?
    @State private var statusMessage: String?
    @State private var syncErrorMessage: String?
    @State private var isSyncingServerRules = false
    @State private var pendingDeleteID: ServerRule.ID?

    init(
        settingsStore: SettingsPersistenceStore,
        backend: any MailBackend
    ) {
        self.settingsStore = settingsStore
        self.backend = backend
        _senderMoves = State(initialValue: SenderMoveRule.load(accountID: backend.account.id, store: settingsStore))
        _settings = State(initialValue: settingsStore.localRulesSettings())
    }

    var body: some View {
        SettingsGroupStack {
            #if os(iOS)
            controlsGroup.id(RulesTab.local.title)
            #else
            listGroup
            #endif
            if !senderMoves.isEmpty {
                SettingsGroup(
                    title: String(localized: "Move by sender", bundle: .module),
                    subtitle: String(
                        localized: "These moves run separately when the inbox refreshes on this device.",
                        bundle: .module
                    ),
                    symbolName: "folder"
                ) {
                    SettingsList(senderMoves) { rule in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: rule.sender)
                                Label(rule.folderName, systemImage: "folder")
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer()
                            Button(String(localized: "Stop moving", bundle: .module)) {
                                rule.remove(from: settingsStore)
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            listGroup
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevLocalRulesDidChange)) { _ in
            senderMoves = SenderMoveRule.load(accountID: backend.account.id, store: settingsStore)
            settings = settingsStore.localRulesSettings()
            statusMessage = String(localized: "Local rules refreshed.", bundle: .module)
            syncErrorMessage = nil
        }
    }

    #if os(iOS)
    private var controlsGroup: some View {
        SettingsGroup(
            title: String(localized: "Automatic filtering", bundle: .module),
            subtitle: "",
            symbolName: "line.3.horizontal.decrease.circle"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                automaticExecutionRow
                manageSieveSyncControls
            }
        }
    }
    #endif

    private var automaticExecutionRow: some View {
        SettingsToggleRow(
            symbolName: "bolt.badge.clock",
            title: String(localized: "Run local rules automatically", bundle: .module),
            subtitle: String(localized: "Apply enabled local rules whenever a folder reloads.", bundle: .module),
            isOn: automaticExecutionBinding
        )
    }

    #if os(macOS)
    private let listTitle = RulesTab.local.title
    #else
    private let listTitle = String(localized: "Configured rules", bundle: .module)
    #endif

    @ViewBuilder
    private var manageSieveSyncControls: some View {
        if isManageSieveAvailable {
            SettingsInfoCallout(
                symbolName: "server.rack",
                message: String(
                    localized: "This account can push compatible local rules to a Brev-owned server script.",
                    bundle: .module
                ),
                tone: .info
            )
            SettingsButtonRow {
                SettingsButton(
                    isSyncingServerRules ? String(localized: "Syncing...", bundle: .module) : String(
                        localized: "Sync to server",
                        bundle: .module
                    ),
                    style: .secondary
                ) {
                    syncLocalRulesToServer()
                }
                .disabled(isSyncingServerRules || settings.rules.isEmpty)
            }
            if let syncErrorMessage {
                SettingsInfoCallout(
                    symbolName: "exclamationmark.triangle",
                    message: syncErrorMessage,
                    tone: .warning
                )
            }
        }
    }

    private var listGroup: some View {
        SettingsGroup(
            title: listTitle,
            subtitle: String(
                localized: "Brev runs these on this device while it is open, from top to bottom. Every rule that matches applies, until one deletes the message.",
                bundle: .module
            ),
            symbolName: "list.bullet.rectangle"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                #if os(macOS)
                automaticExecutionRow
                if settings.rules.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "line.3.horizontal.decrease.circle",
                        message: String(
                            localized: "No rules yet. A rule looks at the sender, recipient or subject and then moves, archives, flags or marks the message.",
                            bundle: .module
                        ),
                        tone: .info
                    )
                }
                #endif
                if !settings.rules.isEmpty {
                    SettingsList(settings.rules) { rule in
                        LocalRuleRow(
                            rule: rule,
                            isFirst: rule.id == settings.rules.first?.id,
                            isLast: rule.id == settings.rules.last?.id,
                            onToggle: { isEnabled in
                                settings.setEnabled(isEnabled, id: rule.id)
                                persist()
                            },
                            onEdit: { editorDraft = RuleEditorDraft(rule: rule) },
                            onMoveUp: {
                                settings.moveUp(id: rule.id)
                                persist()
                            },
                            onMoveDown: {
                                settings.moveDown(id: rule.id)
                                persist()
                            },
                            onDelete: { pendingDeleteID = rule.id }
                        )
                        .sheet(item: editorBinding(for: rule)) { draft in
                            editor(for: draft) { editorDraft = nil }
                        }
                        .confirmationDialog(
                            String(localized: "Delete local rule?", bundle: .module),
                            isPresented: deleteDialogBinding(for: rule)
                        ) {
                            Button(String(localized: "Delete rule", bundle: .module), role: .destructive) {
                                confirmDelete(ruleID: rule.id)
                            }
                            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { pendingDeleteID = nil }
                        } message: {
                            Text("Local rule \"\(rule.name)\" will be removed.", bundle: .module)
                        }
                    }
                }

                SettingsButtonRow {
                    SettingsButton(
                        String(localized: "Add rule", bundle: .module),
                        systemImage: SettingsButton.addSymbol,
                        style: .secondary
                    ) {
                        newRuleDraft = RuleEditorDraft.newLocalRule()
                    }
                    .sheet(item: $newRuleDraft) { draft in
                        editor(for: draft) { newRuleDraft = nil }
                    }
                }
                #if os(macOS)
                manageSieveSyncControls
                #endif

                if let statusMessage {
                    SettingsInfoCallout(
                        symbolName: "checkmark.circle",
                        message: statusMessage,
                        tone: .success
                    )
                }
            }
        }
    }

    private func editor(for draft: RuleEditorDraft, onClose: @escaping () -> Void) -> some View {
        LocalRuleEditorSheet(
            draft: draft,
            loadFolders: { try await backend.folders(in: currentSourceID) },
            onSave: { rule in
                if settings.rules.contains(where: { $0.id == rule.id }) {
                    settings.update(rule)
                } else {
                    settings.add(rule)
                }
                persist()
            },
            onClose: onClose
        )
    }

    private var automaticExecutionBinding: Binding<Bool> {
        Binding(
            get: { settings.isAutomaticExecutionEnabled },
            set: { newValue in
                settings.isAutomaticExecutionEnabled = newValue
                persist()
            }
        )
    }

    private var isManageSieveAvailable: Bool {
        backend.capabilities.contains(.manageSieve)
            && backend.extensionService(ManageSieveRuleSyncing.self) != nil
    }

    private var currentSourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    // Each rule presents its own editor and dialog, see `SettingsGroup`.

    private func editorBinding(for rule: ServerRule) -> Binding<RuleEditorDraft?> {
        Binding(
            get: { editorDraft?.id == rule.id ? editorDraft : nil },
            set: { editorDraft = $0 }
        )
    }

    private func deleteDialogBinding(for rule: ServerRule) -> Binding<Bool> {
        Binding(
            get: { pendingDeleteID == rule.id },
            set: { if !$0 { pendingDeleteID = nil } }
        )
    }

    private func persist() {
        settingsStore.save(settings)
        statusMessage = String(localized: "Local rules saved.", bundle: .module)
        syncErrorMessage = nil
    }

    private func confirmDelete(ruleID: ServerRule.ID) {
        let name = settings.rules.first(where: { $0.id == ruleID })?.name ?? String(localized: "rule.lower", bundle: .module)
        settings.remove(id: ruleID)
        persist()
        statusMessage = String(localized: "Deleted \"\(name)\".", bundle: .module)
        pendingDeleteID = nil
    }

    private func syncLocalRulesToServer() {
        guard let service = backend.extensionService(ManageSieveRuleSyncing.self),
              isManageSieveAvailable else {
            syncErrorMessage = String(localized: "Server-side filter sync is not available for this account.", bundle: .module)
            return
        }
        isSyncingServerRules = true
        syncErrorMessage = nil
        Task {
            defer { isSyncingServerRules = false }
            do {
                let plan = try await service.syncLocalRulesToServer(
                    settings.rules,
                    sourceID: currentSourceID
                )
                let omittedCount = plan.unsupportedRules.count
                let syncedCount = max(0, settings.rules.count - omittedCount)
                statusMessage = omittedCount == 0
                    ? String(localized: "Synced \(syncedCount) local rules to the server.", bundle: .module)
                    : String(
                        localized: "Synced \(syncedCount) compatible rules. \(omittedCount) rules stayed local.",
                        bundle: .module
                    )
            } catch {
                syncErrorMessage = String(localized: "Couldn't sync local rules: \(error.localizedDescription)", bundle: .module)
            }
        }
    }
}

struct LocalRuleRow: View {
    @Environment(\.brevTheme) private var theme
    let rule: ServerRule
    let isFirst: Bool
    let isLast: Bool
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Group {
            #if os(iOS)
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                details
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: BrevSpacing.sm) {
                    enabledControl
                    Spacer(minLength: 0)
                    SettingsButton(String(localized: "Edit", bundle: .module), style: .tertiary) { onEdit() }
                    Menu {
                        Button(String(localized: "Move Rule Up", bundle: .module), action: onMoveUp)
                            .disabled(isFirst)
                        Button(String(localized: "Move Rule Down", bundle: .module), action: onMoveDown)
                            .disabled(isLast)
                        Button(String(localized: "Delete", bundle: .module), role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityLabel(String(localized: "Rule actions", bundle: .module))
                }
            }
            #else
            HStack(spacing: BrevSpacing.sm) {
                enabledControl
                details
                Spacer(minLength: BrevSpacing.sm)
                SettingsIconButton(
                    systemName: "chevron.up",
                    label: String(localized: "Move Rule Up", bundle: .module)
                ) {
                    onMoveUp()
                }
                .disabled(isFirst)
                SettingsIconButton(
                    systemName: "chevron.down",
                    label: String(localized: "Move Rule Down", bundle: .module)
                ) {
                    onMoveDown()
                }
                .disabled(isLast)
                SettingsButton(String(localized: "Edit", bundle: .module), style: .tertiary) { onEdit() }
                SettingsDeleteButton(
                    label: String(localized: "Delete rule \(rule.name)", bundle: .module),
                    action: onDelete
                )
            }
            #endif
        }
        #if os(iOS)
        .padding(BrevSpacing.sm)
        #endif
    }

    private var enabledControl: some View {
        SettingsSwitch(label: rule.name, isOn: Binding(get: { rule.isEnabled }, set: { onToggle($0) }))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(rule.name)
                .settingsListTitle()
                .foregroundStyle(theme.textPrimary.color)
            Text("\(conditionSummary) → \(actionSummary)", bundle: .module)
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
    }

    private var conditionSummary: String {
        if rule.conditions.isEmpty { return String(localized: "Always", bundle: .module) }
        return rule.conditions
            .map(ServerRuleConditionSummary.shortLabel(for:))
            .joined(separator: " + ")
    }

    private var actionSummary: String {
        if rule.actions.isEmpty { return String(localized: "No action", bundle: .module) }
        return rule.actions
            .map(ServerRuleActionSummary.shortLabel(for:))
            .joined(separator: " + ")
    }
}

// MARK: - Shared rule summaries

enum ServerRuleConditionSummary {
    static func shortLabel(for condition: ServerRuleCondition) -> String {
        switch condition {
        case .senderContains(let value):
            return String(localized: "Sender contains \"\(value)\"", bundle: .module)
        case .recipientContains(let value):
            return String(localized: "Recipient contains \"\(value)\"", bundle: .module)
        case .subjectContains(let value):
            return String(localized: "Subject contains \"\(value)\"", bundle: .module)
        case .hasAttachment:
            return String(localized: "Has attachment", bundle: .module)
        case .isUnread:
            return String(localized: "Is unread", bundle: .module)
        case .providerPredicate(let value):
            return String(localized: "Provider predicate \"\(value)\"", bundle: .module)
        }
    }

    static var allLabels: [String] {
        ["Sender contains", "Recipient contains", "Subject contains", "Has attachment", "Is unread", "Provider predicate"]
    }
}

enum ServerRuleActionSummary {
    static func shortLabel(for action: ServerRuleAction) -> String {
        switch action {
        case .moveToFolder(let id):
            return String(localized: "Move to \(id)", bundle: .module)
        case .archive:
            return String(localized: "Archive", bundle: .module)
        case .markRead:
            return String(localized: "Mark read", bundle: .module)
        case .markUnread:
            return String(localized: "Mark unread", bundle: .module)
        case .flag:
            return String(localized: "Flag", bundle: .module)
        case .delete:
            return String(localized: "Delete", bundle: .module)
        case .forward(let value):
            return String(localized: "Forward to \(value)", bundle: .module)
        case .providerAction(let value):
            return String(localized: "Provider action \(value)", bundle: .module)
        }
    }

    static var allLabels: [String] {
        ["Move to folder", "Archive", "Mark read", "Mark unread", "Flag", "Delete", "Forward", "Provider action"]
    }
}
