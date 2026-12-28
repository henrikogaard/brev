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

/// Where a rule runs, which decides what it can do.
private enum RuleScope: Equatable {
    /// In Brev, where a rule cannot forward mail or use the provider's own
    /// conditions and actions.
    case local
    /// On the provider's server, storing only the listed features.
    case server(ServerRuleFeatures)

    var title: String {
        switch self {
        case .local: RulesSection.localTitle
        case .server: RulesSection.serverTitle
        }
    }

    var hasName: Bool {
        switch self {
        case .local: true
        case .server(let features): features.contains(.names)
        }
    }

    func offers(_ kind: RuleEditorDraft.ConditionKind) -> Bool {
        kind != .providerPredicate || hasLabels
    }

    func offers(_ kind: RuleEditorDraft.ActionKind) -> Bool {
        switch kind {
        case .forward: self != .local
        case .addLabel, .removeLabel: hasLabels
        // Only shown for a rule that already has one.
        case .providerAction: false
        default: true
        }
    }

    private var hasLabels: Bool {
        if case .server(let features) = self { features.contains(.labels) } else { false }
    }
}

/// The dialog or sheet that edits one rule: its name, what it looks for and
/// what it does.
private struct RuleEditor: View {
    @Binding var draft: RuleEditorDraft
    let scope: RuleScope
    var problem: String?
    var isSaving = false
    let isPushed: Bool
    let loadFolders: () async throws -> [Folder]
    let onCancel: () -> Void
    let onSave: () -> Void

    @Environment(\.brevTheme) private var theme
    @State private var folders: [Folder] = []
    @State private var isLoadingFolders = true

    var body: some View {
        SettingsEditorFrame(
            title: draft.isNew
                ? String(localized: "New Rule", bundle: .module)
                : String(localized: "Edit Rule", bundle: .module),
            subtitle: scope.title,
            systemImage: "line.3.horizontal.decrease.circle",
            width: 560,
            canSave: draft.canSave,
            isSaving: isSaving,
            problem: problem,
            isPushed: isPushed,
            onCancel: onCancel,
            onSave: onSave
        ) {
            if scope.hasName {
                SettingsEditorField(String(localized: "Name (optional)", bundle: .module)) {
                    SettingsEditorTextField(
                        label: String(localized: "Rule name", bundle: .module),
                        text: $draft.name,
                        prompt: draft.suggestedName
                    )
                }
            }
            SettingsEditorField(
                String(localized: "When a message matches all of these", bundle: .module),
                note: draft.conditions.isEmpty
                    ? String(localized: "Without a condition, the rule applies to every message.", bundle: .module)
                    : nil,
                isGroup: true
            ) {
                conditionRows
                SettingsEditorAddButton(title: String(localized: "Add Condition", bundle: .module)) {
                    draft.conditions.append(.subjectContains(""))
                }
            }
            SettingsEditorField(
                String(localized: "Do this", bundle: .module),
                note: draft.actions.isEmpty ? String(localized: "Add at least one action.", bundle: .module) : nil,
                isGroup: true
            ) {
                actionRows
                SettingsEditorAddButton(title: String(localized: "Add Action", bundle: .module)) {
                    draft.actions.append(.markRead)
                }
            }
        }
        .task {
            // Without a folder list the folder can still be typed.
            folders = await (try? loadFolders()) ?? []
            isLoadingFolders = false
        }
    }

    private var conditionRows: some View {
        ForEach(Array(draft.conditions.enumerated()), id: \.offset) { index, condition in
            let kind = RuleEditorDraft.conditionKind(for: condition)
            BrevRemovableRow(removeLabel: String(localized: "Remove condition \(index + 1)", bundle: .module)) {
                draft.conditions.remove(at: index)
            } content: {
                RuleEntry {
                    Picker(String(localized: "Condition", bundle: .module), selection: $draft.conditionKind(at: index)) {
                        ForEach(RuleEditorDraft.ConditionKind.allCases.filter { scope.offers($0) || $0 == kind }) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                } value: {
                    if kind.requiresValue {
                        RuleValueField(prompt: kind.prompt, text: $draft.conditionValue(at: index))
                    }
                }
            }
        }
    }

    private var actionRows: some View {
        ForEach(Array(draft.actions.enumerated()), id: \.offset) { index, action in
            let kind = RuleEditorDraft.actionKind(for: action)
            BrevRemovableRow(removeLabel: String(localized: "Remove action \(index + 1)", bundle: .module)) {
                draft.actions.remove(at: index)
            } content: {
                RuleEntry {
                    Picker(String(localized: "Action", bundle: .module), selection: $draft.actionKind(at: index)) {
                        ForEach(RuleEditorDraft.ActionKind.allCases.filter { scope.offers($0) || $0 == kind }) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                } value: {
                    if kind.requiresFolder, isLoadingFolders || !folders.isEmpty {
                        folderPicker($draft.actionValue(at: index))
                    } else if kind.requiresValue {
                        RuleValueField(prompt: kind.prompt, text: $draft.actionValue(at: index))
                    }
                }
            }
        }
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
                    Text(verbatim: ServerRuleActionSummary.folderName(folderID.wrappedValue)).tag(folderID.wrappedValue)
                }
                ForEach(folders) { folder in
                    Text(verbatim: folder.name).tag(folder.id)
                }
            }
            .labelsHidden()
            .modifier(RuleMenuInset())
        }
    }
}

/// A menu on iPhone pads its own label. This lines it up with the field below.
private struct RuleMenuInset: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        #if os(iOS)
        content.padding(
            .leading, dynamicTypeSize.isAccessibilitySize ? -SettingsLayout.stackedMenuButtonInset : -BrevSpacing.md
        )
        #else
        content
        #endif
    }
}

/// A choice and its value: beside each other on macOS, where the choices of all
/// rows line up, and under each other on iPhone.
private struct RuleEntry<Choice: View, Value: View>: View {
    @ViewBuilder let choice: Choice
    @ViewBuilder let value: Value

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 0) {
            choice
                .labelsHidden()
                .modifier(RuleMenuInset())
            value
                .labelsHidden()
                .padding(.bottom, BrevSpacing.sm)
        }
        #else
        HStack(spacing: BrevSpacing.sm) {
            choice
                .labelsHidden()
                .frame(width: 170, alignment: .leading)
            value
        }
        #endif
    }
}

/// What a condition looks for, or what an action needs to know.
private struct RuleValueField: View {
    @Environment(\.brevTheme) private var theme
    let prompt: String
    @Binding var text: String

    var body: some View {
        #if os(iOS)
        TextField(prompt, text: $text, prompt: Text(verbatim: prompt).foregroundStyle(theme.placeholderText.color))
            .foregroundStyle(theme.textPrimary.color)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        BrevTextField(prompt, text: $text)
        #endif
    }
}

// MARK: - Server rule editor

/// Edits a rule the account's provider runs. Saving goes through the
/// `ServerRuleManaging` extension service and can fail.
public struct ServerRuleEditorView: View {
    @State private var draft: RuleEditorDraft
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var permissionRequirement: AccountPermissionRequiredError?

    private let backend: any MailBackend
    private let isPushed: Bool
    private let onSave: (ServerRule) -> Void
    private let onClose: () -> Void

    /// Opens the editor.
    /// - Parameters:
    ///   - draft: The rule to edit.
    ///   - backend: The account whose provider runs the rule.
    ///   - isPushed: Whether it is a page on a navigation stack and not a sheet.
    ///   - onSave: Receives the rule as the provider stored it.
    ///   - onClose: Closes the editor.
    public init(
        draft: RuleEditorDraft,
        backend: any MailBackend,
        isPushed: Bool = false,
        onSave: @escaping (ServerRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.backend = backend
        self.isPushed = isPushed
        self.onSave = onSave
        self.onClose = onClose
    }

    public var body: some View {
        RuleEditor(
            draft: $draft,
            scope: .server(backend.extensionService(ServerRuleManaging.self)?.ruleFeatures ?? [.names, .disabling]),
            problem: saveError,
            isSaving: isSaving,
            isPushed: isPushed,
            loadFolders: { try await backend.folders(in: sourceID) },
            onCancel: onClose,
            onSave: { Task { await save() } }
        )
        .accountPermissionPrompt($permissionRequirement) { await save(afterGrant: true) }
    }

    private var sourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    private func save(afterGrant: Bool = false) async {
        guard draft.canSave, let service = backend.extensionService(ServerRuleManaging.self) else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(service.saveServerRule(draft.makeRule(), sourceID: sourceID))
            onClose()
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                permissionRequirement = requirement
                return
            }
            saveError = String(localized: "Couldn't save the rule.", bundle: .module).explained(by: error)
        }
    }
}

// MARK: - Local rule editor

/// Edits a rule Brev runs itself.
public struct LocalRuleEditorSheet: View {
    @State private var draft: RuleEditorDraft
    private let isPushed: Bool
    private let loadFolders: () async throws -> [Folder]
    private let onSave: (ServerRule) -> Void
    private let onClose: () -> Void

    /// Opens the editor.
    /// - Parameters:
    ///   - draft: The rule to edit.
    ///   - isPushed: Whether it is a page on a navigation stack and not a sheet.
    ///   - loadFolders: Folders a rule can move mail to.
    ///   - onSave: Stores the edited rule.
    ///   - onClose: Closes the editor.
    public init(
        draft: RuleEditorDraft,
        isPushed: Bool = false,
        loadFolders: @escaping () async throws -> [Folder] = { [] },
        onSave: @escaping (ServerRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.isPushed = isPushed
        self.loadFolders = loadFolders
        self.onSave = onSave
        self.onClose = onClose
    }

    public var body: some View {
        RuleEditor(
            draft: $draft,
            scope: .local,
            isPushed: isPushed,
            loadFolders: loadFolders,
            onCancel: onClose,
            onSave: {
                onSave(draft.makeRule())
                onClose()
            }
        )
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
            case .providerPredicate: return String(localized: "For example larger:5M", bundle: .module)
            case .hasAttachment, .isUnread: return String(localized: "Value", bundle: .module)
            }
        }

        var title: String {
            switch self {
            case .senderContains: return String(localized: "Sender contains", bundle: .module)
            case .recipientContains: return String(localized: "Recipient contains", bundle: .module)
            case .subjectContains: return String(localized: "Subject contains", bundle: .module)
            case .hasAttachment: return String(localized: "Has attachment", bundle: .module)
            case .isUnread: return String(localized: "Is unread", bundle: .module)
            case .providerPredicate: return String(localized: "Matches the search", bundle: .module)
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
        case addLabel
        case removeLabel
        case forward
        case providerAction

        public var id: String { rawValue }

        /// What to type in the value field.
        var prompt: String {
            switch self {
            case .moveToFolder: return String(localized: "Folder", bundle: .module)
            case .addLabel, .removeLabel: return String(localized: "Label", bundle: .module)
            case .forward: return String(localized: "Email address", bundle: .module)
            default: return String(localized: "Value", bundle: .module)
            }
        }

        var title: String {
            switch self {
            case .moveToFolder: return String(localized: "Move to folder", bundle: .module)
            case .archive: return String(localized: "Archive", bundle: .module)
            case .markRead: return String(localized: "Mark as read", bundle: .module)
            case .markUnread: return String(localized: "Mark as unread", bundle: .module)
            case .flag: return String(localized: "Flag", bundle: .module)
            case .delete: return String(localized: "Delete", bundle: .module)
            case .forward: return String(localized: "Forward to", bundle: .module)
            case .addLabel: return String(localized: "Add label", bundle: .module)
            case .removeLabel: return String(localized: "Remove label", bundle: .module)
            case .providerAction: return String(localized: "Other", bundle: .module)
            }
        }

        var requiresValue: Bool {
            switch self {
            case .moveToFolder, .addLabel, .removeLabel, .forward, .providerAction: return true
            default: return false
            }
        }

        /// Whether the value is one of the account's folders or labels.
        var requiresFolder: Bool {
            switch self {
            case .moveToFolder, .addLabel, .removeLabel: return true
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
            case .addLabel: return .changeLabel(.add(value))
            case .removeLabel: return .changeLabel(.remove(value))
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

    /// Whether the rule does something and every condition and action has the
    /// value it needs. An empty value matches nothing in Brev and can match
    /// everything on a server.
    var canSave: Bool {
        !actions.isEmpty && conditions.allSatisfy(Self.hasValue) && actions.allSatisfy {
            !Self.actionKind(for: $0).requiresValue || !Self.isBlank(Self.actionValue(for: $0))
        }
    }

    /// What the rule is called when no name is typed: its first condition.
    var suggestedName: String {
        guard let condition = conditions.first else { return String(localized: "Every message", bundle: .module) }
        return Self.hasValue(condition)
            ? ServerRuleConditionSummary.shortLabel(for: condition)
            : Self.conditionKind(for: condition).title
    }

    private static func hasValue(_ condition: ServerRuleCondition) -> Bool {
        !conditionKind(for: condition).requiresValue || !isBlank(conditionValue(for: condition))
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
            name: "",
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
            name: Self.isBlank(name) ? suggestedName : Self.trimmed(name),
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
        case .providerAction:
            switch action.labelChange {
            case .add: return .addLabel
            case .remove: return .removeLabel
            case nil: return .providerAction
            }
        }
    }

    static func actionValue(for action: ServerRuleAction) -> String {
        switch action {
        case .moveToFolder(let id): return id
        case .forward(let value): return value
        case .providerAction(let value):
            switch action.labelChange {
            case .add(let id), .remove(let id): return id
            case nil: return value
            }
        case .archive, .markRead, .markUnread, .flag, .delete:
            return ""
        }
    }
}

// MARK: - Bindings

private extension Binding where Value == RuleEditorDraft {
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
