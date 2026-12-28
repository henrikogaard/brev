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

struct TemplatesSection: View {
    @Environment(\.brevTheme) private var theme
    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    @State private var templateSettings: MessageTemplateSettings
    @State private var edited: MessageTemplate?
    @State private var pendingDeleteID: MessageTemplate.ID?

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = []
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        _templateSettings = State(initialValue: settingsStore.messageTemplateSettings())
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.templates.title,
            subtitle: String(localized: "Reusable compose text for repeated replies and common messages.", bundle: .module)
        ) {
            templateListGroup
        }
        .settingsForm(item: $edited) { template, isPushed in
            TemplateEditorView(
                template: template, accounts: accounts, isPushed: isPushed, onSave: save, onClose: { edited = nil }
            )
        }
        .alert(String(localized: "Delete template?", bundle: .module), isPresented: isPendingDeletePresented) {
            Button(String(localized: "Delete", bundle: .module), role: .destructive) { confirmDelete() }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { pendingDeleteID = nil }
        } message: {
            if let id = pendingDeleteID,
               let name = templateSettings.templates.first(where: { $0.id == id })?.name {
                Text("Delete \"\(name)\"?", bundle: .module)
            } else {
                Text("Delete this template?", bundle: .module)
            }
        }
    }

    // MARK: - Template list

    private var templateListGroup: some View {
        SettingsGroup(
            title: String(localized: "Saved templates", bundle: .module),
            subtitle: String(localized: "Templates appear in the compose toolbar for quick insertion.", bundle: .module)
        ) {
            if templateSettings.templates.isEmpty {
                Text("No templates yet. Add one to speed up repetitive replies.", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                SettingsList(templateSettings.templates) { template in
                    TemplateRow(
                        template: template,
                        scopeTitle: scopeTitle(for: template.accountID),
                        onPin: { togglePin(template.id) },
                        onMoveUp: { moveTemplate(template.id, direction: .up) },
                        onMoveDown: { moveTemplate(template.id, direction: .down) },
                        canMoveUp: templateSettings.canMoveTemplate(id: template.id, direction: .up),
                        canMoveDown: templateSettings.canMoveTemplate(id: template.id, direction: .down),
                        onEdit: { edited = template },
                        onDelete: { pendingDeleteID = template.id }
                    )
                }
            }

            SettingsButtonRow {
                SettingsButton(
                    String(localized: "New template", bundle: .module),
                    systemImage: SettingsButton.addSymbol,
                    style: .secondary
                ) { edited = MessageTemplate(name: "", body: "") }
            }

            SettingsInfoCallout(
                symbolName: "info.circle",
                message: String(
                    localized: "Templates are saved on this device, and in iCloud if you sync preferences.",
                    bundle: .module
                ),
                tone: .info
            )
        }
    }

    // MARK: - Private helpers

    private var isPendingDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingDeleteID != nil },
            set: { if !$0 { pendingDeleteID = nil } }
        )
    }

    private func save(_ template: MessageTemplate) {
        if templateSettings.templates.contains(where: { $0.id == template.id }) {
            templateSettings.update(template)
        } else {
            templateSettings.add(template)
        }
        settingsStore.save(templateSettings)
    }

    private func togglePin(_ id: MessageTemplate.ID) {
        templateSettings.togglePin(id: id)
        settingsStore.save(templateSettings)
    }

    private func moveTemplate(
        _ id: MessageTemplate.ID,
        direction: MessageTemplateMoveDirection
    ) {
        templateSettings.moveTemplate(id: id, direction: direction)
        settingsStore.save(templateSettings)
    }

    private func confirmDelete() {
        guard let id = pendingDeleteID else { return }
        templateSettings.remove(id: id)
        settingsStore.save(templateSettings)
        pendingDeleteID = nil
    }

    private func scopeTitle(for accountID: String?) -> String {
        guard let accountID else { return String(localized: "All accounts", bundle: .module) }
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            return String(localized: "Account scoped", bundle: .module)
        }
        if account.displayName.isEmpty {
            return account.emailAddress
        }
        return "\(account.displayName) · \(account.emailAddress)"
    }
}

// MARK: - Row

struct TemplateRow: View {
    @Environment(\.brevTheme) private var theme
    let template: MessageTemplate
    let scopeTitle: String
    let onPin: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    #if os(iOS)
    var body: some View {
        SettingsListRow(menuLabel: String(localized: "Template actions", bundle: .module), edit: onEdit) {
            details
        } control: {
            pinControl
        } actions: {
            Button(String(localized: "Move Template Up", bundle: .module), action: onMoveUp)
                .disabled(!canMoveUp)
            Button(String(localized: "Move Template Down", bundle: .module), action: onMoveDown)
                .disabled(!canMoveDown)
            Button(String(localized: "Delete", bundle: .module), role: .destructive, action: onDelete)
        }
    }
    #else
    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            pinControl
            details
            Spacer(minLength: BrevSpacing.sm)
            SettingsIconButton(
                systemName: "chevron.up",
                label: String(localized: "Move Template Up", bundle: .module)
            ) {
                onMoveUp()
            }
            .disabled(!canMoveUp)

            SettingsIconButton(
                systemName: "chevron.down",
                label: String(localized: "Move Template Down", bundle: .module)
            ) {
                onMoveDown()
            }
            .disabled(!canMoveDown)

            SettingsButton(String(localized: "Edit", bundle: .module), style: .tertiary) { onEdit() }
            SettingsDeleteButton(
                label: String(localized: "Delete template \(template.name)", bundle: .module),
                action: onDelete
            )
        }
    }
    #endif

    @ViewBuilder
    private var pinControl: some View {
        #if os(macOS)
        SettingsIconButton(
            systemName: template.isPinned ? "pin.fill" : "pin",
            label: template.isPinned
                ? String(localized: "Unpin template", bundle: .module)
                : String(localized: "Pin template", bundle: .module),
            action: onPin
        )
        .accessibilityAddTraits(template.isPinned ? .isSelected : [])
        #else
        Button(action: onPin) {
            Image(systemName: template.isPinned ? "pin.fill" : "pin")
                .foregroundStyle(template.isPinned ? theme.accent.color : theme.textTertiary.color)
                .imageScale(.medium)
                .frame(
                    minWidth: BrevHitTarget.minimum, minHeight: BrevHitTarget.minimum, alignment: .leading
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            template.isPinned
                ? String(localized: "Unpin template", bundle: .module)
                : String(localized: "Pin template", bundle: .module)
        )
        .accessibilityAddTraits(template.isPinned ? .isSelected : [])
        .help(
            template.isPinned
                ? String(localized: "Unpin template", bundle: .module)
                : String(localized: "Pin template", bundle: .module)
        )
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(template.name)
                .settingsListTitle()
                .foregroundStyle(theme.textPrimary.color)
            Text(scopeTitle)
                .settingsListDetail()
                .foregroundStyle(theme.textTertiary.color)
            if let subject = template.subject {
                Text("Subject: \(subject)", bundle: .module)
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
            }
            Text(template.body.prefix(60).description + (template.body.count > 60 ? "…" : ""))
                .settingsListDetail()
                .foregroundStyle(theme.textTertiary.color)
                .lineLimit(1)
        }
    }
}
