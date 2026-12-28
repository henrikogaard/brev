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

// MARK: - Shared form

/// The fields of a rule. Rules on this device and rules on the server use the
/// same form; ``Scope`` decides which choices it offers.
private struct RuleEditorFields: View {
    /// Where a rule runs.
    enum Scope {
        /// On this device, where a rule cannot forward mail or use the
        /// provider's own conditions and actions.
        case local
        /// On the provider's server, storing only the listed features.
        case server(ServerRuleFeatures)

        var features: ServerRuleFeatures {
            switch self {
            case .local: [.names, .disabling]
            case .server(let features): features
            }
        }

        func offers(_ kind: RuleEditorDraft.ConditionKind) -> Bool {
            if case .local = self { return kind != .providerPredicate }
            return true
        }

        func offers(_ kind: RuleEditorDraft.ActionKind) -> Bool {
            if case .local = self { return kind != .forward && kind != .providerAction }
            return true
        }
    }

    @Environment(\.brevTheme) private var theme
    @Binding var draft: RuleEditorDraft
    let scope: Scope
    let error: String?
    let loadFolders: () async throws -> [Folder]

    @State private var folders: [Folder] = []
    @State private var isLoadingFolders = true

    var body: some View {
        form
            .task {
                // Without a folder list the folder can still be typed.
                folders = await (try? loadFolders()) ?? []
                isLoadingFolders = false
            }
    }

    #if os(macOS)
    private var form: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            if let error {
                BrevInlineStatus(message: error, tone: .danger, lineLimit: nil)
            }
            if scope.features.contains(.names) {
                BrevFormField(String(localized: "Name", bundle: .module)) {
                    BrevTextField(Self.namePrompt, text: $draft.name)
                }
            }
            BrevFormField(Self.conditionsTitle, note: conditionsNote) {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    conditions
                    BrevAddRowButton(String(localized: "Add condition", bundle: .module), action: addCondition)
                }
            }
            BrevFormField(Self.actionsTitle, note: actionsNote) {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    actions
                    BrevAddRowButton(String(localized: "Add action", bundle: .module), action: addAction)
                }
            }
            if scope.features.contains(.disabling) {
                Toggle(Self.enabledTitle, isOn: $draft.isEnabled)
            }
        }
    }
    #else
    private var form: some View {
        Form {
            if let error {
                SettingsGroup {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: error, tone: .warning)
                }
            }
            if !scope.features.isEmpty {
                SettingsGroup {
                    if scope.features.contains(.names) {
                        TextField(Self.namePrompt, text: $draft.name)
                    }
                    if scope.features.contains(.disabling) {
                        SettingsToggleRow(title: Self.enabledTitle, isOn: $draft.isEnabled)
                    }
                }
            }
            SettingsGroup(title: Self.conditionsTitle, subtitle: conditionsNote ?? "") {
                conditions
                SettingsButton(String(localized: "Add condition", bundle: .module), action: addCondition)
            }
            SettingsGroup(title: Self.actionsTitle, subtitle: actionsNote ?? "") {
                actions
                SettingsButton(String(localized: "Add action", bundle: .module), action: addAction)
            }
        }
        .settingsFormChrome()
    }
    #endif

    private static let namePrompt = String(localized: "Rule name", bundle: .module)
    private static let enabledTitle = String(localized: "Enabled", bundle: .module)
    private static let conditionsTitle = String(localized: "When a message matches all of these", bundle: .module)
    private static let actionsTitle = String(localized: "Do this", bundle: .module)

    private var conditionsNote: String? {
        draft.conditions.isEmpty
            ? String(localized: "Without a condition, the rule applies to every message.", bundle: .module)
            : nil
    }

    private var actionsNote: String? {
        draft.actions.isEmpty ? String(localized: "Add at least one action.", bundle: .module) : nil
    }

    private func addCondition() {
        draft.conditions.append(.subjectContains(""))
    }

    private func addAction() {
        draft.actions.append(.markRead)
    }

    private var conditions: some View {
        ForEach(Array(draft.conditions.enumerated()), id: \.offset) { index, _ in
            conditionRow(at: index)
        }
    }

    private var actions: some View {
        ForEach(Array(draft.actions.enumerated()), id: \.offset) { index, _ in
            actionRow(at: index)
        }
    }

    private func conditionRow(at index: Int) -> some View {
        let kind = RuleEditorDraft.conditionKind(for: draft.conditions[index])
        return RuleEditorRow(removeLabel: String(localized: "Remove condition \(index + 1)", bundle: .module)) {
            draft.conditions.remove(at: index)
        } choice: {
            Picker(String(localized: "Condition", bundle: .module), selection: $draft.conditionKind(at: index)) {
                ForEach(RuleEditorDraft.ConditionKind.allCases.filter { scope.offers($0) || $0 == kind }) { choice in
                    Text(choice.title).tag(choice)
                }
            }
        } value: {
            if kind.requiresValue {
                valueField(kind.prompt, text: $draft.conditionValue(at: index))
            }
        }
    }

    private func actionRow(at index: Int) -> some View {
        let kind = RuleEditorDraft.actionKind(for: draft.actions[index])
        return RuleEditorRow(removeLabel: String(localized: "Remove action \(index + 1)", bundle: .module)) {
            draft.actions.remove(at: index)
        } choice: {
            Picker(String(localized: "Action", bundle: .module), selection: $draft.actionKind(at: index)) {
                ForEach(RuleEditorDraft.ActionKind.allCases.filter { scope.offers($0) || $0 == kind }) { choice in
                    Text(choice.title).tag(choice)
                }
            }
        } value: {
            if kind == .moveToFolder, isLoadingFolders || !folders.isEmpty {
                folderPicker($draft.actionValue(at: index))
            } else if kind.requiresValue {
                valueField(kind.prompt, text: $draft.actionValue(at: index))
            }
        }
    }

    private func valueField(_ prompt: String, text: Binding<String>) -> some View {
        #if os(macOS)
        BrevTextField(prompt, text: text)
            .accessibilityLabel(Text("Value", bundle: .module))
        #else
        SettingsTextField(prompt, text: text)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel(Text("Value", bundle: .module))
        #endif
    }

    @ViewBuilder
    private func folderPicker(_ folderID: Binding<String>) -> some View {
        if isLoadingFolders {
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Loading folders…", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } else {
            Picker(String(localized: "Folder", bundle: .module), selection: folderID) {
                if folderID.wrappedValue.isEmpty {
                    Text("Choose folder", bundle: .module).tag("")
                } else if !folders.contains(where: { $0.id == folderID.wrappedValue }) {
                    // A folder of another account, or one that is gone.
                    Text(verbatim: folderID.wrappedValue).tag(folderID.wrappedValue)
                }
                ForEach(folders) { folder in
                    Text(verbatim: folder.name).tag(folder.id)
                }
            }
            .labelsHidden()
            .ruleEditorMenu()
        }
    }
}

/// One condition or action: a menu, the value it needs and a button that
/// removes it. The value goes below the menu on iPhone and iPad.
private struct RuleEditorRow<Choice: View, Value: View>: View {
    @Environment(\.brevTheme) private var theme
    let removeLabel: String
    let onRemove: () -> Void
    @ViewBuilder let choice: Choice
    @ViewBuilder let value: Value

    var body: some View {
        #if os(macOS)
        BrevRemovableRow(removeLabel: removeLabel, onRemove: onRemove) {
            HStack(spacing: BrevSpacing.sm) {
                choice
                    .labelsHidden()
                    // The menus of all rows line up, whatever is chosen in them.
                    .frame(width: 170, alignment: .leading)
                value
            }
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.sm) {
                choice
                    .labelsHidden()
                    .ruleEditorMenu()
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(theme.danger.color)
                        .frame(
                            width: BrevHitTarget.minimum, height: BrevHitTarget.minimum, alignment: .trailing
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(removeLabel)
            }
            value
        }
        #endif
    }
}

private extension View {
    /// Starts an iPhone menu where the text of other rows does. Its button has padding of its own.
    @ViewBuilder
    func ruleEditorMenu() -> some View {
        #if os(iOS)
        modifier(RuleEditorMenu())
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct RuleEditorMenu: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.padding(.leading, dynamicTypeSize.isAccessibilitySize
            ? -SettingsLayout.stackedMenuButtonInset : -SettingsLayout.menuButtonInset)
    }
}
#endif

// MARK: - Server rule editor

/// Sheet-based editor for `ServerRule`.
///
/// The editor is intentionally non-modal: a single sheet contains a
/// list of conditions, a list of actions, and a name/enabled field at
/// the top. The sheet saves via the `ServerRuleManaging` extension
/// service and re-fetches the rule list on success.
public struct ServerRuleEditorView: View {
    @State private var draft: RuleEditorDraft
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var permissionRequirement: AccountPermissionRequiredError?

    private let backend: any MailBackend
    private let onSave: (ServerRule) -> Void
    private let onClose: () -> Void

    public init(
        draft: RuleEditorDraft,
        backend: any MailBackend,
        onSave: @escaping (ServerRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.backend = backend
        self.onSave = onSave
        self.onClose = onClose
    }

    public var body: some View {
        SettingsEditorDialog(
            title: draft.isNew
                ? String(localized: "New server rule", bundle: .module)
                : String(localized: "Edit server rule", bundle: .module),
            systemImage: "server.rack",
            height: 440,
            idealHeight: 500,
            isSaving: isSaving,
            canSave: draft.canSave(requiringName: ruleFeatures.contains(.names)) && draft.hasEveryValue && !isSaving,
            onCancel: onClose,
            onSave: { Task { await save() } }
        ) {
            RuleEditorFields(
                draft: $draft,
                scope: .server(ruleFeatures),
                error: saveError,
                loadFolders: { try await backend.folders(in: sourceID) }
            )
        }
        .accountPermissionPrompt($permissionRequirement) { await save(afterGrant: true) }
    }

    private var sourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    /// Fields the account stores; the editor hides the rest instead of dropping them on save.
    private var ruleFeatures: ServerRuleFeatures {
        backend.extensionService(ServerRuleManaging.self)?.ruleFeatures ?? [.names, .disabling]
    }

    private func save(afterGrant: Bool = false) async {
        guard draft.canSave(requiringName: ruleFeatures.contains(.names)) else { return }
        guard let service = backend.extensionService(ServerRuleManaging.self) else {
            saveError = String(localized: "Server rules are not supported by this account.", bundle: .module)
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let rule = draft.makeRule()
            let saved = try await service.saveServerRule(rule, sourceID: sourceID)
            onSave(saved)
            onClose()
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                permissionRequirement = requirement
                return
            }
            saveError = String(localized: "Couldn't save rule: \(error.localizedDescription)", bundle: .module)
        }
    }
}

// MARK: - Local rule editor

/// Sheet-based editor for a single `ServerRule` stored locally.
public struct LocalRuleEditorSheet: View {
    @State private var draft: RuleEditorDraft
    private let loadFolders: () async throws -> [Folder]
    private let onSave: (ServerRule) -> Void
    private let onClose: () -> Void

    /// Opens the editor.
    /// - Parameters:
    ///   - draft: The rule to edit.
    ///   - loadFolders: Folders a rule can move mail to.
    ///   - onSave: Stores the edited rule.
    ///   - onClose: Closes the editor.
    public init(
        draft: RuleEditorDraft,
        loadFolders: @escaping () async throws -> [Folder] = { [] },
        onSave: @escaping (ServerRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.loadFolders = loadFolders
        self.onSave = onSave
        self.onClose = onClose
    }

    public var body: some View {
        SettingsEditorDialog(
            title: draft.isNew
                ? String(localized: "New local rule", bundle: .module)
                : String(localized: "Edit local rule", bundle: .module),
            systemImage: "line.3.horizontal.decrease.circle",
            height: 420,
            idealHeight: 460,
            canSave: draft.canSave(requiringName: true) && draft.hasEveryValue,
            onCancel: onClose,
            onSave: save
        ) {
            RuleEditorFields(draft: $draft, scope: .local, error: nil, loadFolders: loadFolders)
        }
    }

    private func save() {
        var trimmed = draft
        trimmed.name = trimmed.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.name.isEmpty else { return }
        onSave(trimmed.makeRule())
        onClose()
    }
}

// MARK: - Draft

/// A rule while it is being edited, for rules on this device and on a server.
public struct RuleEditorDraft: Identifiable, Equatable {
    public enum ConditionKind: String, CaseIterable, Identifiable, Hashable {
        case senderContains
        case recipientContains
        case subjectContains
        case hasAttachment
        case isUnread
        case providerPredicate

        public var id: String { rawValue }

        /// What to type in the value field.
        var prompt: String {
            switch self {
            case .senderContains, .recipientContains: return String(localized: "Name or address", bundle: .module)
            case .subjectContains: return String(localized: "Words in the subject", bundle: .module)
            case .hasAttachment, .isUnread, .providerPredicate: return String(localized: "Value", bundle: .module)
            }
        }

        var title: String {
            switch self {
            case .senderContains: return String(localized: "Sender contains", bundle: .module)
            case .recipientContains: return String(localized: "Recipient contains", bundle: .module)
            case .subjectContains: return String(localized: "Subject contains", bundle: .module)
            case .hasAttachment: return String(localized: "Has attachment", bundle: .module)
            case .isUnread: return String(localized: "Is unread", bundle: .module)
            case .providerPredicate: return String(localized: "Provider predicate", bundle: .module)
            }
        }

        var requiresValue: Bool {
            switch self {
            case .hasAttachment, .isUnread: return false
            default: return true
            }
        }

        func makeCondition(value: String) -> ServerRuleCondition {
            switch self {
            case .senderContains: return .senderContains(value)
            case .recipientContains: return .recipientContains(value)
            case .subjectContains: return .subjectContains(value)
            case .hasAttachment: return .hasAttachment
            case .isUnread: return .isUnread
            case .providerPredicate: return .providerPredicate(value)
            }
        }
    }

    public enum ActionKind: String, CaseIterable, Identifiable, Hashable {
        case moveToFolder
        case archive
        case markRead
        case markUnread
        case flag
        case delete
        case forward
        case providerAction

        public var id: String { rawValue }

        /// What to type in the value field.
        var prompt: String {
            switch self {
            case .moveToFolder: return String(localized: "Folder", bundle: .module)
            case .forward: return String(localized: "Email address", bundle: .module)
            default: return String(localized: "Value", bundle: .module)
            }
        }

        var title: String {
            switch self {
            case .moveToFolder: return String(localized: "Move to folder", bundle: .module)
            case .archive: return String(localized: "Archive", bundle: .module)
            case .markRead: return String(localized: "Mark read", bundle: .module)
            case .markUnread: return String(localized: "Mark unread", bundle: .module)
            case .flag: return String(localized: "Flag", bundle: .module)
            case .delete: return String(localized: "Delete", bundle: .module)
            case .forward: return String(localized: "Forward to", bundle: .module)
            case .providerAction: return String(localized: "Provider action", bundle: .module)
            }
        }

        var requiresValue: Bool {
            switch self {
            case .moveToFolder, .forward, .providerAction: return true
            default: return false
            }
        }

        func makeAction(value: String) -> ServerRuleAction {
            switch self {
            case .moveToFolder: return .moveToFolder(id: value)
            case .archive: return .archive
            case .markRead: return .markRead
            case .markUnread: return .markUnread
            case .flag: return .flag
            case .delete: return .delete
            case .forward: return .forward(to: value)
            case .providerAction: return .providerAction(value)
            }
        }
    }

    public let id: String
    /// Whether the rule is not stored yet.
    public let isNew: Bool
    public var name: String
    public var isEnabled: Bool
    public var conditions: [ServerRuleCondition]
    var actions: [ServerRuleAction]

    private static let unpersistedID = "draft.newRule"

    /// Whether the draft can be saved; the name counts only when the provider stores it.
    func canSave(requiringName: Bool) -> Bool {
        if requiringName, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return !actions.isEmpty
    }

    /// Whether every condition and action that needs a value has one. An empty
    /// value matches nothing on this device and can match everything on a server.
    var hasEveryValue: Bool {
        conditions.allSatisfy {
            !Self.conditionKind(for: $0).requiresValue || !Self.isBlank(Self.conditionValue(for: $0))
        } && actions.allSatisfy {
            !Self.actionKind(for: $0).requiresValue || !Self.isBlank(Self.actionValue(for: $0))
        }
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(
        id: String,
        isNew: Bool,
        name: String,
        isEnabled: Bool,
        conditions: [ServerRuleCondition],
        actions: [ServerRuleAction]
    ) {
        self.id = id
        self.isNew = isNew
        self.name = name
        self.isEnabled = isEnabled
        self.conditions = conditions
        self.actions = actions
    }

    /// An empty rule for the server, which assigns the ID when it is saved.
    public static func newServerRule() -> RuleEditorDraft {
        RuleEditorDraft(
            id: unpersistedID,
            isNew: true,
            name: "",
            isEnabled: true,
            conditions: [.subjectContains("")],
            actions: [.markRead]
        )
    }

    /// An empty rule for this device.
    public static func newLocalRule() -> RuleEditorDraft {
        RuleEditorDraft(
            id: UUID().uuidString,
            isNew: true,
            name: String(localized: "New local rule", bundle: .module),
            isEnabled: true,
            conditions: [.subjectContains("")],
            actions: [.markRead]
        )
    }

    /// Edits a rule. Pass `isNew` for a prefilled rule that is not stored yet.
    public init(rule: ServerRule, isNew: Bool = false) {
        id = rule.id
        self.isNew = isNew
        name = rule.name
        isEnabled = rule.isEnabled
        conditions = rule.conditions
        actions = rule.actions
    }

    func makeRule() -> ServerRule {
        ServerRule(
            id: id,
            name: name,
            isEnabled: isEnabled,
            conditions: conditions.map {
                Self.conditionKind(for: $0).makeCondition(value: Self.trimmed(Self.conditionValue(for: $0)))
            },
            actions: actions.map {
                Self.actionKind(for: $0).makeAction(value: Self.trimmed(Self.actionValue(for: $0)))
            }
        )
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Kind / value helpers

    static func conditionKind(for condition: ServerRuleCondition) -> ConditionKind {
        switch condition {
        case .senderContains: return .senderContains
        case .recipientContains: return .recipientContains
        case .subjectContains: return .subjectContains
        case .hasAttachment: return .hasAttachment
        case .isUnread: return .isUnread
        case .providerPredicate: return .providerPredicate
        }
    }

    static func conditionValue(for condition: ServerRuleCondition) -> String {
        switch condition {
        case .senderContains(let value),
             .recipientContains(let value),
             .subjectContains(let value),
             .providerPredicate(let value):
            return value
        case .hasAttachment, .isUnread:
            return ""
        }
    }

    static func actionKind(for action: ServerRuleAction) -> ActionKind {
        switch action {
        case .moveToFolder: return .moveToFolder
        case .archive: return .archive
        case .markRead: return .markRead
        case .markUnread: return .markUnread
        case .flag: return .flag
        case .delete: return .delete
        case .forward: return .forward
        case .providerAction: return .providerAction
        }
    }

    static func actionValue(for action: ServerRuleAction) -> String {
        switch action {
        case .moveToFolder(let id): return id
        case .forward(let value),
             .providerAction(let value):
            return value
        case .archive, .markRead, .markUnread, .flag, .delete:
            return ""
        }
    }
}

// MARK: - Bindings

extension Binding where Value == RuleEditorDraft {
    // SwiftUI can read a row's binding once more after the row was removed, so
    // every accessor checks the index.

    func conditionKind(at index: Int) -> Binding<RuleEditorDraft.ConditionKind> {
        condition(at: index, get: RuleEditorDraft.conditionKind(for:)) { condition, kind in
            kind.makeCondition(value: RuleEditorDraft.conditionValue(for: condition))
        }
    }

    func conditionValue(at index: Int) -> Binding<String> {
        condition(at: index, get: RuleEditorDraft.conditionValue(for:)) { condition, value in
            RuleEditorDraft.conditionKind(for: condition).makeCondition(value: value)
        }
    }

    func actionKind(at index: Int) -> Binding<RuleEditorDraft.ActionKind> {
        action(at: index, get: RuleEditorDraft.actionKind(for:)) { action, kind in
            kind.makeAction(value: RuleEditorDraft.actionValue(for: action))
        }
    }

    func actionValue(at index: Int) -> Binding<String> {
        action(at: index, get: RuleEditorDraft.actionValue(for:)) { action, value in
            RuleEditorDraft.actionKind(for: action).makeAction(value: value)
        }
    }

    private func condition<T>(
        at index: Int,
        get: @escaping (ServerRuleCondition) -> T,
        set: @escaping (ServerRuleCondition, T) -> ServerRuleCondition
    ) -> Binding<T> {
        Binding<T>(
            get: { get(wrappedValue.conditions[safe: index] ?? .subjectContains("")) },
            set: { newValue in
                guard let condition = wrappedValue.conditions[safe: index] else { return }
                wrappedValue.conditions[index] = set(condition, newValue)
            }
        )
    }

    private func action<T>(
        at index: Int,
        get: @escaping (ServerRuleAction) -> T,
        set: @escaping (ServerRuleAction, T) -> ServerRuleAction
    ) -> Binding<T> {
        Binding<T>(
            get: { get(wrappedValue.actions[safe: index] ?? .markRead) },
            set: { newValue in
                guard let action = wrappedValue.actions[safe: index] else { return }
                wrappedValue.actions[index] = set(action, newValue)
            }
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
