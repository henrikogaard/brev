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

/// Texts a person can insert while writing.
struct TemplatesSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: MessageTemplateSettings
    @State private var editing: MessageTemplate?

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = []
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        _settings = State(initialValue: settingsStore.messageTemplateSettings())
    }

    static let newTitle = String(localized: "newTemplate.action", defaultValue: "New Template…", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.templates.title,
            subtitle: String(localized: "Texts you can insert while you write.", bundle: .module)
        ) {
            SettingsListGroup {
                if settings.templates.isEmpty {
                    SettingsEmptyRow(String(localized: "No templates yet.", bundle: .module))
                } else {
                    templateList
                }
            } actions: {
                SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) {
                    editing = MessageTemplate(name: "", body: "")
                }
            }
        }
        .settingsForm(item: $editing) { template, isPushed in
            TemplateEditor(template: template, isNew: !isStored(template), accounts: accounts, isPushed: isPushed) {
                editing = nil
            } onSave: { save($0) }
        }
    }

    private var templateList: some View {
        SettingsList(settings.templates, onMove: { source, destination in
            change { $0.templates.move(fromOffsets: source, toOffset: destination) }
        }) { template in
            SettingsItemRow(
                title: template.name,
                detail: detail(of: template),
                onEdit: { editing = template },
                deleteQuestion: String(localized: "Delete the template “\(template.name)”?", bundle: .module),
                onDelete: { change { $0.remove(id: template.id) } },
                leading: { EmptyView() },
                trailing: {
                    if template.isPinned {
                        Image(systemName: "pin.fill")
                            .settingsListDetail()
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityLabel(String(localized: "Pinned", bundle: .module))
                    }
                },
                menuItems: {
                    Button(
                        template.isPinned
                            ? String(localized: "Unpin", bundle: .module)
                            : String(localized: "Pin", bundle: .module),
                        systemImage: template.isPinned ? "pin.slash" : "pin"
                    ) { change { $0.togglePin(id: template.id) } }
                }
            )
        }
    }

    /// The account a template is kept for, then how it starts.
    private func detail(of template: MessageTemplate) -> String {
        let start = template.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? template.subject
        return [template.accountID.map(accountTitle(for:)), start]
            .compactMap(\.self)
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func accountTitle(for id: String) -> String {
        accounts.first { $0.id == id }?.emailAddress ?? String(localized: "Another account", bundle: .module)
    }

    private func isStored(_ template: MessageTemplate) -> Bool {
        settings.templates.contains { $0.id == template.id }
    }

    private func save(_ template: MessageTemplate) {
        change { settings in
            if settings.templates.contains(where: { $0.id == template.id }) {
                settings.update(template)
            } else {
                settings.add(template)
            }
        }
        editing = nil
    }

    private func change(_ update: (inout MessageTemplateSettings) -> Void) {
        update(&settings)
        settingsStore.save(settings)
    }
}

/// The dialog or sheet that writes one template.
struct TemplateEditor: View {
    @State private var template: MessageTemplate
    private let isNew: Bool
    private let accounts: [BrevAccount]
    private let isPushed: Bool
    private let onCancel: () -> Void
    private let onSave: (MessageTemplate) -> Void

    init(
        template: MessageTemplate,
        isNew: Bool,
        accounts: [BrevAccount],
        isPushed: Bool = false,
        onCancel: @escaping () -> Void,
        onSave: @escaping (MessageTemplate) -> Void
    ) {
        _template = State(initialValue: template)
        self.isNew = isNew
        self.accounts = accounts
        self.isPushed = isPushed
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        SettingsEditorFrame(
            title: isNew
                ? String(localized: "New Template", bundle: .module)
                : String(localized: "Edit Template", bundle: .module),
            systemImage: "doc.text",
            canSave: !template.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            isPushed: isPushed,
            onCancel: onCancel,
            onSave: { onSave(template) }
        ) {
            SettingsEditorField(String(localized: "Name", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Template name", bundle: .module),
                    text: $template.name,
                    prompt: String(localized: "Weekly report, for example", bundle: .module)
                )
            }
            SettingsEditorField(String(localized: "Subject (optional)", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Subject", bundle: .module),
                    text: Binding(get: { template.subject ?? "" }, set: { template.subject = $0.isEmpty ? nil : $0 })
                )
            }
            SettingsEditorField(String(localized: "Text", bundle: .module)) {
                SettingsEditorTextArea(label: String(localized: "Template text", bundle: .module), text: $template.body)
            }
            if accounts.count > 1 || template.accountID != nil {
                SettingsEditorField(String(localized: "Account", bundle: .module)) { accountPicker }
            }
        }
    }

    private var accountPicker: some View {
        Picker(String(localized: "Use with", bundle: .module), selection: $template.accountID) {
            Text("All accounts", bundle: .module).tag(String?.none)
            ForEach(accounts) { account in
                Text(verbatim: account.emailAddress).tag(Optional(account.id))
            }
            if let id = template.accountID, !accounts.contains(where: { $0.id == id }) {
                Text("Another account", bundle: .module).tag(Optional(id))
            }
        }
        #if os(macOS)
        .labelsHidden()
        .fixedSize()
        #endif
    }
}
