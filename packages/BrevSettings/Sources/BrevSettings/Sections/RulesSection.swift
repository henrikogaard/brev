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
import Observation
import SwiftUI

// MARK: - RulesSection

/// The rules that sort new mail: the ones Brev runs itself, then the ones the
/// mail service runs before the mail gets here.
public struct RulesSection: View {
    @State private var accountID: BrevAccount.ID?
    @State private var serverRules: ServerRulesModel?
    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    /// Creates the page.
    /// - Parameters:
    ///   - currentAccountID: The account whose rules show first.
    ///   - backendProvider: Finds the connection that lists an account's folders and server rules.
    public init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        currentAccountID: BrevAccount.ID?,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.backendProvider = backendProvider
        _accountID = State(initialValue: SettingsAccountPickerGroup.initialSelection(currentAccountID, among: accounts))
    }

    public var body: some View {
        let backend = accountID.flatMap(backendProvider)
        SectionScaffold(title: SettingsSubpage.mailRules.title) {
            SettingsGroupStack {
                SettingsAccountPickerGroup(accounts: accounts, selection: $accountID)
                if let backend {
                    LocalRulesPane(settingsStore: settingsStore, backend: backend)
                        .id(backend.account.id)
                    if let serverRules, serverRules.backend.account.id == backend.account.id {
                        ServerRulesPane(model: serverRules)
                    }
                } else {
                    SettingsGroup {
                        SettingsEmptyRow(String(localized: "Sign in to an account to manage rules.", bundle: .module))
                    }
                }
            }
        }
        // The page loads the list once. Rows load nothing, see `SettingsGroup`.
        .task(id: backend?.account.id) {
            guard let backend else { return serverRules = nil }
            let model = ServerRulesModel(backend: backend)
            serverRules = model
            await model.load()
        }
    }
}

// MARK: - Server rules

/// The rules one account's mail service runs, and the changes made to them.
@MainActor
@Observable
private final class ServerRulesModel {
    /// A change that waits for a permission the account has not given Brev.
    enum PendingChange {
        case toggle(ServerRule, isEnabled: Bool)
        case delete(ServerRule.ID)

        var ruleID: ServerRule.ID {
            switch self {
            case .toggle(let rule, _): rule.id
            case .delete(let ruleID): ruleID
            }
        }
    }

    let backend: any MailBackend
    private(set) var rules: [ServerRule] = []
    private(set) var isLoading: Bool
    private(set) var errorMessage: String?
    private(set) var pendingChange: PendingChange?
    var permissionRequirement: AccountPermissionRequiredError?

    init(backend: any MailBackend) {
        self.backend = backend
        isLoading = backend.capabilities.contains(.serverRules)
    }

    var isSupported: Bool { service != nil }

    /// Whether the service lets a rule be off without deleting it. Gmail's filters cannot be.
    var canTurnRulesOff: Bool { service?.ruleFeatures.contains(.disabling) ?? true }

    private var service: (any ServerRuleManaging)? {
        backend.capabilities.contains(.serverRules) ? backend.extensionService(ServerRuleManaging.self) : nil
    }

    private var sourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    func load() async {
        defer { isLoading = false }
        guard let service else { return }
        isLoading = true
        do {
            rules = try await service.serverRules(for: sourceID)
            errorMessage = nil
        } catch is CancellationError {
            // The page closed or shows another account.
        } catch {
            errorMessage = String(localized: "Couldn't load server rules: \(error.localizedDescription)", bundle: .module)
        }
    }

    /// Shows a rule the editor saved. Services without in-place edits answer with a new ID.
    func replace(_ ruleID: ServerRule.ID?, with saved: ServerRule) {
        errorMessage = nil
        if let index = rules.firstIndex(where: { $0.id == ruleID || $0.id == saved.id }) {
            rules[index] = saved
        } else {
            rules.append(saved)
        }
    }

    func setEnabled(_ isEnabled: Bool, _ rule: ServerRule) {
        Task { await setEnabled(isEnabled, rule, afterGrant: false) }
    }

    func delete(_ ruleID: ServerRule.ID) {
        Task { await delete(ruleID, afterGrant: false) }
    }

    /// Makes the change that waited for a permission.
    func retryPendingChange() async {
        switch pendingChange {
        case .toggle(let rule, let isEnabled): await setEnabled(isEnabled, rule, afterGrant: true)
        case .delete(let ruleID): await delete(ruleID, afterGrant: true)
        case nil: break
        }
    }

    private func setEnabled(_ isEnabled: Bool, _ rule: ServerRule, afterGrant: Bool) async {
        guard let service else { return }
        var updated = rule
        updated.isEnabled = isEnabled
        do {
            try await replace(rule.id, with: service.saveServerRule(updated, sourceID: sourceID))
        } catch {
            guard !asksForPermission(error, .toggle(rule, isEnabled: isEnabled), afterGrant: afterGrant) else { return }
            errorMessage = String(localized: "Couldn't update rule: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func delete(_ ruleID: ServerRule.ID, afterGrant: Bool) async {
        guard let service else { return }
        do {
            try await service.deleteServerRule(id: ruleID, sourceID: sourceID)
            rules.removeAll { $0.id == ruleID }
            errorMessage = nil
        } catch {
            guard !asksForPermission(error, .delete(ruleID), afterGrant: afterGrant) else { return }
            errorMessage = String(localized: "Couldn't delete rule: \(error.localizedDescription)", bundle: .module)
        }
    }

    /// Whether the change can go on once the account grants a permission. Asks only once.
    private func asksForPermission(_ error: any Error, _ change: PendingChange, afterGrant: Bool) -> Bool {
        guard !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) else { return false }
        pendingChange = change
        permissionRequirement = requirement
        return true
    }
}

private struct ServerRulesPane: View {
    @Bindable var model: ServerRulesModel
    @State private var editorDraft: RuleEditorDraft?
    @State private var newRuleDraft: RuleEditorDraft?
    @State private var pendingDeleteID: ServerRule.ID?

    var body: some View {
        SettingsGroupStack {
            SettingsGroup(title: String(localized: "Server rules", bundle: .module), subtitle: subtitle) {
                if !model.isSupported {
                    SettingsEmptyRow(String(
                        localized: "\(model.backend.account.emailAddress) does not let Brev manage rules on the server. Use local rules instead.",
                        bundle: .module
                    ))
                } else if model.isLoading, model.rules.isEmpty {
                    SettingsProgressRow(String(localized: "Loading server rules…", bundle: .module))
                } else if model.rules.isEmpty, model.errorMessage == nil {
                    SettingsEmptyRow(String(localized: "No rules yet.", bundle: .module))
                }
                SettingsList(model.rules) { row($0) }
                if let errorMessage = model.errorMessage {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: errorMessage, tone: .warning)
                }
            }
            if model.isSupported { actions }
        }
    }

    private var subtitle: String {
        guard model.isSupported else { return "" }
        return settingsText(
            mac: String(
                localized: "\(model.backend.account.emailAddress) runs these before mail reaches this Mac, from top to bottom. Change the order on your provider's website.",
                bundle: .module
            ),
            phone: String(
                localized: "Rules run from top to bottom. Change the order on your provider's website.", bundle: .module
            )
        )
    }

    private func row(_ rule: ServerRule) -> some View {
        ServerRuleRow(
            rule: rule,
            showsEnabledToggle: model.canTurnRulesOff,
            onToggle: { model.setEnabled($0, rule) },
            onEdit: { editorDraft = RuleEditorDraft(rule: rule) },
            onDelete: { pendingDeleteID = rule.id }
        )
        // Each rule presents its own editor and dialogs, see `SettingsGroup`.
        .sheet(item: $editorDraft.forRule(rule.id)) { draft in
            editor(for: draft) { editorDraft = nil }
        }
        .confirmationDialog(
            String(localized: "Delete server rule?", bundle: .module),
            isPresented: $pendingDeleteID.isRule(rule.id)
        ) {
            Button(String(localized: "Delete rule", bundle: .module), role: .destructive) { model.delete(rule.id) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text("Server rule \"\(rule.name)\" will be removed. Local rules are not affected.", bundle: .module)
        }
        .accountPermissionPrompt(permissionBinding(for: rule)) { await model.retryPendingChange() }
    }

    private var actions: some View {
        SettingsButtonRow {
            SettingsButton(String(localized: "Add rule", bundle: .module), systemImage: SettingsButton.addSymbol) {
                newRuleDraft = RuleEditorDraft.newServerRule()
            }
            .sheet(item: $newRuleDraft) { draft in
                editor(for: draft) { newRuleDraft = nil }
            }
            SettingsButton(String(localized: "Refresh", bundle: .module), style: .tertiary) {
                Task { await model.load() }
            }
            .disabled(model.isLoading)
        }
    }

    private func editor(for draft: RuleEditorDraft, onClose: @escaping () -> Void) -> some View {
        ServerRuleEditorView(
            draft: draft,
            backend: model.backend,
            onSave: { model.replace(draft.id, with: $0) },
            onClose: onClose
        )
    }

    private func permissionBinding(for rule: ServerRule) -> Binding<AccountPermissionRequiredError?> {
        Binding(
            get: { model.pendingChange?.ruleID == rule.id ? model.permissionRequirement : nil },
            set: { model.permissionRequirement = $0 }
        )
    }
}

// Each rule presents its own editor and dialogs, see `SettingsGroup`.

private extension Binding where Value == RuleEditorDraft? {
    /// The draft while it edits this rule.
    func forRule(_ ruleID: ServerRule.ID) -> Binding<RuleEditorDraft?> {
        Binding(get: { wrappedValue?.id == ruleID ? wrappedValue : nil }, set: { wrappedValue = $0 })
    }
}

private extension Binding where Value == ServerRule.ID? {
    /// Whether this rule is the one asked about.
    func isRule(_ ruleID: ServerRule.ID) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue == ruleID }, set: { if !$0 { wrappedValue = nil } })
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

// MARK: - Local rules

private struct LocalRulesPane: View {
    @Environment(\.brevTheme) private var theme
    let settingsStore: SettingsPersistenceStore
    let backend: any MailBackend

    @State private var senderMoves: [SenderMoveRule]
    @StoredSettings private var settings: LocalRulesSettings
    @State private var editorDraft: RuleEditorDraft?
    @State private var newRuleDraft: RuleEditorDraft?
    @State private var pendingDeleteID: ServerRule.ID?
    @State private var isSyncing = false
    @State private var syncResult: String?
    @State private var syncError: String?

    init(settingsStore: SettingsPersistenceStore, backend: any MailBackend) {
        self.settingsStore = settingsStore
        self.backend = backend
        _senderMoves = State(initialValue: SenderMoveRule.load(accountID: backend.account.id, store: settingsStore))
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SettingsGroupStack {
            SettingsGroup(
                title: String(localized: "Local rules", bundle: .module),
                subtitle: String(
                    localized: "Brev runs these on this device while it is open, from top to bottom. Every rule that matches applies, until one deletes the message.",
                    bundle: .module
                )
            ) {
                SettingsToggleRow(
                    title: String(localized: "Run local rules automatically", bundle: .module),
                    subtitle: String(localized: "Apply enabled local rules whenever a folder reloads.", bundle: .module),
                    isOn: Binding(
                        get: { settings.isAutomaticExecutionEnabled },
                        set: { isEnabled in change { $0.isAutomaticExecutionEnabled = isEnabled } }
                    )
                )
                // Rules change elsewhere too, such as from a message or the chat.
                .onReceive(NotificationCenter.default.publisher(for: .brevLocalRulesDidChange)) { _ in reload() }
                if settings.rules.isEmpty {
                    SettingsEmptyRow(String(
                        localized: "No rules yet. A rule looks at the sender, recipient or subject and then moves, archives, flags or marks the message.",
                        bundle: .module
                    ))
                }
                SettingsList(settings.rules) { row($0) }
            }
            actions
            if !senderMoves.isEmpty { senderMovesGroup }
        }
    }

    private func row(_ rule: ServerRule) -> some View {
        LocalRuleRow(
            rule: rule,
            isFirst: rule.id == settings.rules.first?.id,
            isLast: rule.id == settings.rules.last?.id,
            onToggle: { isEnabled in change { $0.setEnabled(isEnabled, id: rule.id) } },
            onEdit: { editorDraft = RuleEditorDraft(rule: rule) },
            onMoveUp: { change { $0.moveUp(id: rule.id) } },
            onMoveDown: { change { $0.moveDown(id: rule.id) } },
            onDelete: { pendingDeleteID = rule.id }
        )
        .sheet(item: $editorDraft.forRule(rule.id)) { draft in
            editor(for: draft) { editorDraft = nil }
        }
        .confirmationDialog(
            String(localized: "Delete local rule?", bundle: .module),
            isPresented: $pendingDeleteID.isRule(rule.id)
        ) {
            Button(String(localized: "Delete rule", bundle: .module), role: .destructive) {
                change { $0.remove(id: rule.id) }
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text("Local rule \"\(rule.name)\" will be removed.", bundle: .module)
        }
    }

    @ViewBuilder
    private var actions: some View {
        SettingsButtonRow {
            SettingsButton(String(localized: "Add rule", bundle: .module), systemImage: SettingsButton.addSymbol) {
                newRuleDraft = RuleEditorDraft.newLocalRule()
            }
            .sheet(item: $newRuleDraft) { draft in
                editor(for: draft) { newRuleDraft = nil }
            }
            if ruleSync != nil {
                SettingsButton(
                    isSyncing
                        ? String(localized: "Syncing...", bundle: .module)
                        : String(localized: "Sync to server", bundle: .module),
                    style: .tertiary,
                    action: syncToServer
                )
                .help(String(
                    localized: "This account can push compatible local rules to a Brev-owned server script.", bundle: .module
                ))
                .disabled(isSyncing || settings.rules.isEmpty)
            }
        }
        if let syncError {
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: syncError, tone: .warning)
        } else if let syncResult {
            SettingsInfoCallout(symbolName: "checkmark.circle", message: syncResult, tone: .success)
        }
    }

    private var senderMovesGroup: some View {
        SettingsGroup(
            title: String(localized: "Move by sender", bundle: .module),
            subtitle: String(
                localized: "These moves run separately when the inbox refreshes on this device.", bundle: .module
            )
        ) {
            SettingsList(senderMoves) { rule in
                HStack(spacing: BrevSpacing.sm) {
                    SettingsRowLabel(title: rule.sender, subtitle: rule.folderName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsButton(String(localized: "Stop moving", bundle: .module), style: .tertiary) {
                        rule.remove(from: settingsStore)
                    }
                }
            }
        }
    }

    private func editor(for draft: RuleEditorDraft, onClose: @escaping () -> Void) -> some View {
        LocalRuleEditorSheet(
            draft: draft,
            loadFolders: { try await backend.folders(in: sourceID) },
            onSave: { rule in
                change { settings in
                    if settings.rules.contains(where: { $0.id == rule.id }) {
                        settings.update(rule)
                    } else {
                        settings.add(rule)
                    }
                }
            },
            onClose: onClose
        )
    }

    private var sourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    private func change(_ change: (inout LocalRulesSettings) -> Void) {
        $settings.update(change)
        syncResult = nil
        syncError = nil
    }

    private func reload() {
        senderMoves = SenderMoveRule.load(accountID: backend.account.id, store: settingsStore)
        $settings.reload()
    }

    private var ruleSync: (any ManageSieveRuleSyncing)? {
        backend.capabilities.contains(.manageSieve) ? backend.extensionService(ManageSieveRuleSyncing.self) : nil
    }

    private func syncToServer() {
        guard let ruleSync else { return }
        isSyncing = true
        syncError = nil
        Task {
            defer { isSyncing = false }
            do {
                let plan = try await ruleSync.syncLocalRulesToServer(settings.rules, sourceID: sourceID)
                let omittedCount = plan.unsupportedRules.count
                let syncedCount = max(0, settings.rules.count - omittedCount)
                syncResult = omittedCount == 0
                    ? String(localized: "Synced \(syncedCount) local rules to the server.", bundle: .module)
                    : String(
                        localized: "Synced \(syncedCount) compatible rules. \(omittedCount) rules stayed local.",
                        bundle: .module
                    )
            } catch {
                syncError = String(localized: "Couldn't sync local rules: \(error.localizedDescription)", bundle: .module)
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
