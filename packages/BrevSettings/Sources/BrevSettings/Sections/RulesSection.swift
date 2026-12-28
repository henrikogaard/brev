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

/// The rules Brev runs itself and the ones an account's provider runs, on one
/// page.
///
/// Rules on the server go through the account's `ServerRuleManaging` extension
/// service, which the caller's `backendProvider` finds.
public struct RulesSection: View {
    @State private var localRules: LocalRulesModel
    @State private var serverRules = ServerRulesModel()
    @State private var serverAccountID: BrevAccount.ID?
    @State private var editor: Editor?

    private let accounts: [BrevAccount]
    private let currentAccountID: BrevAccount.ID?
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    /// The rule that is open for editing, and where it runs.
    private enum Editor: Identifiable {
        case local(RuleEditorDraft)
        case server(RuleEditorDraft)

        var id: String {
            switch self {
            case .local(let draft): "local." + draft.id
            case .server(let draft): "server." + draft.id
            }
        }
    }

    /// Creates the page.
    /// - Parameters:
    ///   - settingsStore: Where the rules Brev runs are kept.
    ///   - accounts: The signed-in accounts.
    ///   - currentAccountID: The account whose rules on the server show first.
    ///   - backendProvider: Finds an account's backend.
    public init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        currentAccountID: BrevAccount.ID?,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?
    ) {
        _localRules = State(initialValue: LocalRulesModel(store: settingsStore, accountIDs: accounts.map(\.id)))
        self.accounts = accounts
        self.currentAccountID = currentAccountID
        self.backendProvider = backendProvider
    }

    public var body: some View {
        SectionScaffold(
            title: String(localized: "Rules", bundle: .module),
            subtitle: String(
                localized: "Sort new mail automatically, such as moving newsletters to a folder.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                localGroup
                if !localRules.senderMoves.isEmpty { senderMovesGroup }
                if let backend = serverBackend { serverGroup(backend) }
            }
        }
        .task(id: serverBackend?.account.id) { await serverRules.load(from: serverBackend) }
        .onReceive(NotificationCenter.default.publisher(for: .brevLocalRulesDidChange)) { _ in localRules.reload() }
        .sheet(item: $editor) { editor in sheet(for: editor) }
        .accountPermissionPrompt($serverRules.permission) { await serverRules.retry() }
    }

    // MARK: Rules in Brev

    static let localTitle = String(localized: "Rules in Brev", bundle: .module)
    static let automaticTitle = String(localized: "Run rules automatically", bundle: .module)

    private var localGroup: some View {
        SettingsGroup(
            title: Self.localTitle,
            subtitle: String(localized: "Brev runs these from top to bottom while it is open.", bundle: .module),
            symbolName: "line.3.horizontal.decrease.circle"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if !localRules.settings.rules.isEmpty {
                    SettingsToggleRow(
                        symbolName: "bolt.badge.clock",
                        title: Self.automaticTitle,
                        subtitle: "",
                        isOn: $localRules.settings.isAutomaticExecutionEnabled
                    )
                    SettingsList(localRules.settings.rules, onMove: { localRules.move(from: $0, to: $1) }) { rule in
                        RuleRow(
                            rule: rule,
                            onToggle: { localRules.settings.setEnabled($0, id: rule.id) },
                            onEdit: { editor = .local(RuleEditorDraft(rule: rule)) },
                            onDelete: { localRules.settings.remove(id: rule.id) }
                        )
                    }
                }
                newRuleButton { editor = .local(.newLocalRule()) }
            }
        }
    }

    private var senderMovesGroup: some View {
        SettingsGroup(
            title: String(localized: "Move by sender", bundle: .module),
            subtitle: String(localized: "New mail from these senders goes straight to the folder.", bundle: .module),
            symbolName: "folder"
        ) {
            SettingsList(localRules.senderMoves) { rule in
                SettingsItemRow(
                    title: rule.sender,
                    detail: rule.folderName,
                    deleteTitle: String(localized: "Stop Moving", bundle: .module),
                    onDelete: { localRules.stop(rule) }
                )
            }
        }
    }

    // MARK: Rules on the server

    static let serverTitle = String(localized: "Rules on the server", bundle: .module)

    private var serverBackend: (any MailBackend)? {
        let id = serverAccountID ?? currentAccountID ?? accounts.first?.id
        return id.flatMap(backendProvider)
    }

    private func serverGroup(_ backend: any MailBackend) -> some View {
        SettingsGroup(
            title: Self.serverTitle,
            subtitle: serverNote(backend),
            symbolName: "server.rack"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if accounts.count > 1 {
                    SettingsPickerRow(
                        symbolName: "person.crop.circle",
                        title: String(localized: "Account", bundle: .module),
                        subtitle: "",
                        selection: Binding(get: { backend.account.id }, set: { serverAccountID = $0 })
                    ) {
                        ForEach(accounts) { account in
                            Text(verbatim: account.emailAddress).tag(account.id)
                        }
                    }
                }
                if serverRules.isSupported { serverRuleRows }
                if serverRules.canCopy, !localRules.settings.rules.isEmpty { copyRow }
            }
        }
    }

    private func serverNote(_ backend: any MailBackend) -> String {
        serverRules.isSupported || serverRules.canCopy
            ? String(localized: "Your mail provider runs these, also when Brev is closed.", bundle: .module)
            : String(localized: "\(backend.account.emailAddress) doesn’t let Brev manage rules on the server.", bundle: .module)
    }

    @ViewBuilder
    private var serverRuleRows: some View {
        if let problem = serverRules.problem {
            BrevInlineStatus(
                message: problem,
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { Task { await serverRules.load(from: serverBackend) } },
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
        if serverRules.isLoading, serverRules.rules.isEmpty {
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Loading rules…", bundle: .module)
                    .settingsListDetail()
            }
        }
        if !serverRules.rules.isEmpty {
            SettingsList(serverRules.rules) { rule in
                RuleRow(
                    rule: rule,
                    folderNames: serverRules.folderNames,
                    onToggle: serverRules.features.contains(.disabling)
                        ? { isOn in Task { await serverRules.setEnabled(isOn, rule) } }
                        : nil,
                    onEdit: { editor = .server(RuleEditorDraft(rule: rule)) },
                    onDelete: { Task { await serverRules.delete(rule) } }
                )
            }
        }
        newRuleButton { editor = .server(.newServerRule()) }
    }

    /// For a server that takes a copy of Brev's rules but does not list its own.
    @ViewBuilder
    private var copyRow: some View {
        HStack(spacing: BrevSpacing.md) {
            SettingsRowLabel(
                symbolName: "square.and.arrow.up",
                title: String(localized: "Copy the rules in Brev to the server", bundle: .module),
                subtitle: serverRules.copyNote ?? ""
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsButton(
                serverRules.isCopying
                    ? String(localized: "Copying…", bundle: .module)
                    : String(localized: "Copy", bundle: .module)
            ) {
                Task { await serverRules.copy(localRules.settings.rules) }
            }
            .disabled(serverRules.isCopying)
            .fixedSize()
        }
        if let problem = serverRules.copyProblem {
            BrevInlineStatus(message: problem, tone: .warning, lineLimit: nil)
                .settingsStatusPlacement()
        }
    }

    // MARK: Editing

    private func newRuleButton(action: @escaping () -> Void) -> some View {
        SettingsButtonRow {
            SettingsButton(
                String(localized: "newRule.action", defaultValue: "New Rule…", bundle: .module),
                systemImage: SettingsButton.addSymbol,
                action: action
            )
        }
    }

    @ViewBuilder
    private func sheet(for editor: Editor) -> some View {
        switch editor {
        case .local(let draft):
            LocalRuleEditorSheet(
                draft: draft,
                loadFolders: { try await ServerRulesModel.folders(of: serverBackend) },
                onSave: { localRules.save($0) },
                onClose: { self.editor = nil }
            )
        case .server(let draft):
            if let backend = serverBackend {
                ServerRuleEditorView(
                    draft: draft,
                    backend: backend,
                    onSave: { serverRules.replace(draft.id, with: $0) },
                    onClose: { self.editor = nil }
                )
            }
        }
    }
}

// MARK: - Models

/// The rules Brev runs on this device. Every change is stored right away.
@Observable
@MainActor
final class LocalRulesModel {
    var settings: LocalRulesSettings {
        didSet { if settings != oldValue { store.save(settings) } }
    }

    private(set) var senderMoves: [SenderMoveRule]
    @ObservationIgnored private let store: SettingsPersistenceStore
    @ObservationIgnored private let accountIDs: [BrevAccount.ID]

    init(store: SettingsPersistenceStore, accountIDs: [BrevAccount.ID]) {
        self.store = store
        self.accountIDs = accountIDs
        settings = store.localRulesSettings()
        senderMoves = accountIDs.flatMap { SenderMoveRule.load(accountID: $0, store: store) }
    }

    /// Reads what another window stored.
    func reload() {
        settings = store.localRulesSettings()
        senderMoves = accountIDs.flatMap { SenderMoveRule.load(accountID: $0, store: store) }
    }

    func save(_ rule: ServerRule) {
        if settings.rules.contains(where: { $0.id == rule.id }) {
            settings.update(rule)
        } else {
            settings.add(rule)
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        settings.rules.move(fromOffsets: source, toOffset: destination)
    }

    /// Stops filing one sender's mail. The change comes back through `reload`.
    func stop(_ rule: SenderMoveRule) {
        rule.remove(from: store)
    }
}

/// The rules one account's provider runs, and what went wrong with them.
@Observable
@MainActor
final class ServerRulesModel {
    private(set) var rules: [ServerRule] = []
    /// Folder names by ID. Providers store the ID in a rule.
    private(set) var folderNames: [Folder.ID: String] = [:]
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var isCopying = false
    private(set) var copyNote: String?
    private(set) var copyProblem: String?
    /// The permission a change needs before it can be made.
    var permission: AccountPermissionRequiredError?

    private var backend: (any MailBackend)?
    @ObservationIgnored private var pendingChange: Change?

    private enum Change {
        case save(ServerRule)
        case delete(ServerRule)
    }

    /// Whether Brev can list and change this account's rules.
    var isSupported: Bool {
        backend?.capabilities.contains(.serverRules) == true && service != nil
    }

    /// Whether the server takes a copy of the rules in Brev.
    var canCopy: Bool {
        backend?.capabilities.contains(.manageSieve) == true && copyService != nil
    }

    /// What this provider stores about a rule.
    var features: ServerRuleFeatures { service?.ruleFeatures ?? [] }

    private var service: (any ServerRuleManaging)? { backend?.extensionService(ServerRuleManaging.self) }
    private var copyService: (any ManageSieveRuleSyncing)? { backend?.extensionService(ManageSieveRuleSyncing.self) }

    private static func sourceID(of backend: any MailBackend) -> MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    /// The folders a rule can move mail to.
    static func folders(of backend: (any MailBackend)?) async throws -> [Folder] {
        guard let backend else { return [] }
        return try await backend.folders(in: sourceID(of: backend))
    }

    func load(from backend: (any MailBackend)?) async {
        if backend?.account.id != self.backend?.account.id {
            rules = []
            folderNames = [:]
            copyNote = nil
            copyProblem = nil
        }
        self.backend = backend
        problem = nil
        guard let backend, isSupported, let service else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await service.serverRules(for: Self.sourceID(of: backend))
            guard backend.account.id == self.backend?.account.id else { return }
            rules = loaded
        } catch {
            guard backend.account.id == self.backend?.account.id else { return }
            problem = String(localized: "Couldn't load server rules: \(error.localizedDescription)", bundle: .module)
        }
        // A rule reads well enough without the folder's name.
        let folders = await (try? Self.folders(of: backend)) ?? []
        folderNames = Dictionary(folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    func setEnabled(_ isEnabled: Bool, _ rule: ServerRule) async {
        var updated = rule
        updated.isEnabled = isEnabled
        await perform(.save(updated))
    }

    func delete(_ rule: ServerRule) async {
        await perform(.delete(rule))
    }

    /// Repeats the change that asked for a permission.
    func retry() async {
        guard let pendingChange else { return }
        await perform(pendingChange, afterGrant: true)
    }

    /// Shows a saved rule. Providers without in-place edits answer with a new ID.
    func replace(_ id: ServerRule.ID, with saved: ServerRule) {
        if let index = rules.firstIndex(where: { $0.id == id || $0.id == saved.id }) {
            rules[index] = saved
            rules = rules.enumerated().filter { $0.offset == index || $0.element.id != saved.id }.map(\.element)
        } else {
            rules.append(saved)
        }
    }

    private func perform(_ change: Change, afterGrant: Bool = false) async {
        guard let backend, let service else { return }
        problem = nil
        do {
            switch change {
            case .save(let rule):
                try await replace(rule.id, with: service.saveServerRule(rule, sourceID: Self.sourceID(of: backend)))
            case .delete(let rule):
                try await service.deleteServerRule(id: rule.id, sourceID: Self.sourceID(of: backend))
                rules.removeAll { $0.id == rule.id }
            }
            pendingChange = nil
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingChange = change
                permission = requirement
                return
            }
            problem = switch change {
            case .save: String(localized: "Couldn't update rule: \(error.localizedDescription)", bundle: .module)
            case .delete: String(localized: "Couldn't delete rule: \(error.localizedDescription)", bundle: .module)
            }
        }
    }

    /// Copies the rules in Brev that this server understands.
    func copy(_ localRules: [ServerRule]) async {
        guard let backend, let copyService else { return }
        isCopying = true
        copyNote = nil
        copyProblem = nil
        defer { isCopying = false }
        do {
            let plan = try await copyService.syncLocalRulesToServer(localRules, sourceID: Self.sourceID(of: backend))
            let left = plan.unsupportedRules.count
            copyNote = left == 0
                ? String(localized: "The rules are on the server.", bundle: .module)
                : String(localized: "\(left) rules use something this server can’t do. They still run in Brev.", bundle: .module)
        } catch {
            copyProblem = String(localized: "Couldn’t copy the rules: \(error.localizedDescription)", bundle: .module)
        }
    }
}

// MARK: - Row

/// One rule: its name, what it does, its switch and its menu.
struct RuleRow: View {
    let rule: ServerRule
    var folderNames: [Folder.ID: String] = [:]
    /// Left out when the provider's rules cannot be turned off (Gmail filters).
    let onToggle: ((Bool) -> Void)?
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        SettingsItemRow(
            title: rule.name,
            detail: summary,
            onEdit: onEdit,
            deleteQuestion: String(localized: "Delete the rule “\(rule.name)”?", bundle: .module),
            onDelete: onDelete
        ) {
            if let onToggle {
                SettingsSwitch(label: rule.name, isOn: Binding(get: { rule.isEnabled }, set: { onToggle($0) }))
            }
        }
    }

    private var summary: String {
        let conditions = rule.conditions.isEmpty
            ? [String(localized: "Always", bundle: .module)]
            : rule.conditions.map(ServerRuleConditionSummary.shortLabel(for:))
        let actions = rule.actions.isEmpty
            ? [String(localized: "No action", bundle: .module)]
            : rule.actions.map { ServerRuleActionSummary.shortLabel(for: $0, folderNames: folderNames) }
        return conditions.joined(separator: " + ") + " → " + actions.joined(separator: " + ")
    }
}

// MARK: - Shared rule summaries

enum ServerRuleConditionSummary {
    static func shortLabel(for condition: ServerRuleCondition) -> String {
        switch condition {
        case .senderContains(let value):
            return String(localized: "Sender contains “\(value)”", bundle: .module)
        case .recipientContains(let value):
            return String(localized: "Recipient contains “\(value)”", bundle: .module)
        case .subjectContains(let value):
            return String(localized: "Subject contains “\(value)”", bundle: .module)
        case .hasAttachment:
            return String(localized: "Has attachment", bundle: .module)
        case .isUnread:
            return String(localized: "Is unread", bundle: .module)
        case .providerPredicate(let value):
            return String(localized: "Matches the search “\(value)”", bundle: .module)
        }
    }
}

enum ServerRuleActionSummary {
    /// - Parameter folderNames: Names for the folder IDs a provider stores.
    static func shortLabel(for action: ServerRuleAction, folderNames: [Folder.ID: String] = [:]) -> String {
        switch action {
        case .moveToFolder(let id):
            return String(localized: "Move to \(folderNames[id] ?? folderName(id))", bundle: .module)
        case .archive:
            return String(localized: "Archive", bundle: .module)
        case .markRead:
            return String(localized: "Mark as read", bundle: .module)
        case .markUnread:
            return String(localized: "Mark as unread", bundle: .module)
        case .flag:
            return String(localized: "Flag", bundle: .module)
        case .delete:
            return String(localized: "Delete", bundle: .module)
        case .forward(let value):
            return String(localized: "Forward to \(value)", bundle: .module)
        case .providerAction(let value):
            switch action.labelChange {
            case .add(let id):
                return String(localized: "Add label \(folderNames[id] ?? folderName(id))", bundle: .module)
            case .remove(let id):
                return String(localized: "Remove label \(folderNames[id] ?? folderName(id))", bundle: .module)
            case nil:
                return value
            }
        }
    }

    /// A readable name for a folder that is not in the folder list. Gmail's own
    /// labels have technical names, for example “CATEGORY_PROMOTIONS”.
    static func folderName(_ id: Folder.ID) -> String {
        let category = "CATEGORY_"
        if id.hasPrefix(category) { return id.dropFirst(category.count).capitalized }
        return gmailLabels.contains(id) ? id.capitalized : id
    }

    private static let gmailLabels: Set<Folder.ID> = [
        "INBOX", "IMPORTANT", "SPAM", "TRASH", "STARRED", "UNREAD", "SENT", "DRAFT", "CHAT"
    ]
}
