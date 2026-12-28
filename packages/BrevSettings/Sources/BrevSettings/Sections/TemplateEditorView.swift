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
import SwiftUI

/// Edits one template: its name, the accounts it is for and the text it inserts.
struct TemplateEditorView: View {
    @State private var draft: MessageTemplate
    private let isNew: Bool
    private let isPushed: Bool
    private let accounts: [BrevAccount]
    private let onSave: (MessageTemplate) -> Void
    private let onClose: () -> Void

    /// Opens the editor.
    /// - Parameters:
    ///   - template: The template to edit. One without a name is new.
    ///   - accounts: Accounts the template can be limited to.
    ///   - isPushed: Whether the editor is a page on the Settings stack on iPhone.
    ///   - onSave: Stores the edited template.
    ///   - onClose: Closes the editor.
    init(
        template: MessageTemplate,
        accounts: [BrevAccount],
        isPushed: Bool = false,
        onSave: @escaping (MessageTemplate) -> Void,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: template)
        isNew = template.name.isEmpty
        self.accounts = accounts
        self.isPushed = isPushed
        self.onSave = onSave
        self.onClose = onClose
    }

    var body: some View {
        SettingsEditorDialog(
            title: isNew
                ? String(localized: "New template", bundle: .module)
                : String(localized: "Edit template", bundle: .module),
            systemImage: "doc.on.doc",
            height: 460,
            idealHeight: 520,
            isPushed: isPushed,
            canSave: !trimmedName.isEmpty,
            onCancel: onClose,
            onSave: save
        ) {
            fields
        }
    }

    #if os(macOS)
    private var fields: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            BrevFormField(String(localized: "Name", bundle: .module)) {
                BrevTextField(Self.namePrompt, text: $draft.name)
            }
            BrevFormField(Self.accountTitle) {
                Picker(Self.accountTitle, selection: $draft.accountID) { accountChoices }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
            }
            BrevFormField(Self.subjectTitle, note: Self.subjectNote) {
                BrevTextField(Self.subjectTitle, text: subject, prompt: "")
            }
            BrevFormField(Self.bodyTitle, note: Self.bodyNote) {
                TextEditor(text: $draft.body)
                    .brevTextArea(Self.bodyTitle, minHeight: 140)
            }
        }
    }
    #else
    private var fields: some View {
        Form {
            SettingsGroup {
                TextField(Self.namePrompt, text: $draft.name)
                SettingsPickerRow(title: Self.accountTitle, selection: $draft.accountID) { accountChoices }
            }
            SettingsGroup(title: Self.subjectTitle, subtitle: Self.subjectNote) {
                TextField(Self.subjectTitle, text: subject, prompt: Text(verbatim: ""))
            }
            SettingsGroup(title: Self.bodyTitle, subtitle: Self.bodyNote) {
                TextEditor(text: $draft.body)
                    .frame(minHeight: 160)
                    // The editor's own space around the text, so that it starts where the other rows do.
                    .padding(.horizontal, -5)
                    .accessibilityLabel(Self.bodyTitle)
            }
        }
        .settingsFormChrome()
    }
    #endif

    private static let namePrompt = String(localized: "Template name", bundle: .module)
    private static let accountTitle = String(localized: "Account", bundle: .module)
    private static let subjectTitle = String(localized: "Subject (optional)", bundle: .module)
    private static let subjectNote = String(localized: "Pre-fills the subject line when inserting.", bundle: .module)
    private static let bodyTitle = String(localized: "Body", bundle: .module)
    private static let bodyNote = String(
        localized: "Plain text. Leave blank for subject-only templates.", bundle: .module
    )

    @ViewBuilder
    private var accountChoices: some View {
        Text("All accounts", bundle: .module).tag(String?.none)
        ForEach(accounts) { account in
            Text(account.displayName.isEmpty ? account.emailAddress : account.displayName)
                .tag(String?.some(account.id))
        }
        if let accountID = draft.accountID, !accounts.contains(where: { $0.id == accountID }) {
            Text("Account scoped", bundle: .module).tag(String?.some(accountID))
        }
    }

    private var subject: Binding<String> {
        Binding(get: { draft.subject ?? "" }, set: { draft.subject = $0.isEmpty ? nil : $0 })
    }

    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        draft.name = trimmedName
        onSave(draft)
        onClose()
    }
}
