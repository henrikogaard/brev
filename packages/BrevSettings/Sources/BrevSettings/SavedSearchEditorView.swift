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

/// Shared compact condition editor used from Mail and Settings.
public struct SavedSearchEditorView: View {
    @Environment(\.brevTheme) private var theme
    @State private var presentation: SavedSearchEditorPresentation
    private let editingID: SmartMailbox.ID?
    private let mailboxes: [SettingsMailbox]
    private let settingsStore: SettingsPersistenceStore
    private let isPushed: Bool
    private let onFinished: () -> Void

    /// Opens a new or existing Smart View.
    /// - Parameters:
    ///   - editing: The Smart View to change, or nothing for a new one.
    ///   - mailboxes: The mailboxes and folders a condition can name.
    ///   - settingsStore: Where Smart Views are kept.
    ///   - isPushed: Whether it is a page on a navigation stack and not a sheet.
    ///   - onFinished: Closes the editor.
    public init(
        editing: SmartMailbox? = nil,
        mailboxes: [SettingsMailbox] = [],
        settingsStore: SettingsPersistenceStore = .standard,
        isPushed: Bool = false,
        onFinished: @escaping () -> Void
    ) {
        _presentation = State(initialValue: editing.map(SavedSearchEditorPresentation.init)
            ?? SavedSearchEditorPresentation(kind: .messageSearch))
        editingID = editing?.id
        self.mailboxes = mailboxes
        self.settingsStore = settingsStore
        self.isPushed = isPushed
        self.onFinished = onFinished
    }

    @State private var confirmsDelete = false

    private var title: String {
        editingID == nil
            ? String(localized: "New Smart View", bundle: .module)
            : String(localized: "Edit Smart View", bundle: .module)
    }

    #if os(iOS)
    public var body: some View {
        SettingsEditorFrame(
            title: title,
            systemImage: Self.symbolName,
            canSave: presentation.isValid,
            isPushed: isPushed,
            onCancel: onFinished,
            onSave: save
        ) {
            fields
            if editingID != nil {
                Section { deleteButton }
            }
        }
    }
    #else
    public var body: some View {
        BrevDialog(title, systemImage: Self.symbolName) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) { fields }
                .tint(theme.accent.color)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                canConfirm: presentation.isValid,
                onCancel: onFinished,
                onConfirm: save
            ) {
                if editingID != nil { deleteButton }
            }
        }
        .brevDialogSize(width: 640, maxHeight: 680)
    }
    #endif

    private static let symbolName = "line.3.horizontal.decrease.circle"

    private var deleteButton: some View {
        Group {
            #if os(iOS)
            Button(String(localized: "Delete Smart View", bundle: .module).askingFirst, role: .destructive) {
                confirmsDelete = true
            }
            #else
            BrevButton(
                verbatim: String(localized: "Delete", bundle: .module).askingFirst,
                style: .destructive,
                size: .compact
            ) { confirmsDelete = true }
            #endif
        }
        .settingsConfirmation(
            String(localized: "Delete this Smart View?", bundle: .module),
            message: String(localized: "No mail is deleted.", bundle: .module),
            confirm: String(localized: "Delete", bundle: .module),
            isPresented: $confirmsDelete,
            action: delete
        )
    }

    // MARK: Fields

    @ViewBuilder
    private var fields: some View {
        SettingsEditorField(String(localized: "Name", bundle: .module)) {
            SettingsEditorTextField(
                label: String(localized: "Name", bundle: .module),
                text: $presentation.name,
                prompt: String(localized: "Invoices, for example", bundle: .module)
            )
        }
        #if os(iOS)
        Section {
            kindPicker
            sidebarToggle
        }
        #else
        BrevFormField(String(localized: "Show", bundle: .module)) {
            HStack(spacing: BrevSpacing.lg) {
                kindPicker
                    .labelsHidden()
                    .fixedSize()
                sidebarToggle
            }
        }
        #endif
        if presentation.kind == .messageSearch {
            messageConditions
        } else {
            attachmentConditions
        }
    }

    private var kindPicker: some View {
        Picker(String(localized: "Show", bundle: .module), selection: $presentation.kind) {
            Text("Messages", bundle: .module).tag(SmartMailboxKind.messageSearch)
            Text("Attachments", bundle: .module).tag(SmartMailboxKind.attachmentSearch)
        }
    }

    private var sidebarToggle: some View {
        Toggle(String(localized: "Show in sidebar", bundle: .module), isOn: $presentation.isEnabled)
    }

    @ViewBuilder
    private var messageConditions: some View {
        SettingsEditorField(String(localized: "Match", bundle: .module), isGroup: true) {
            matchPicker
            conditionRows
            SettingsEditorAddButton(title: String(localized: "Add Condition", bundle: .module)) {
                presentation.conditions.append(.init())
            }
        }
        SettingsEditorField(
            String(localized: "Also search", bundle: .module),
            note: String(
                localized: "Searches the mail on this device for the accounts in this profile. Message preview looks in the subject, the people and the first lines.",
                bundle: .module
            ),
            isGroup: true
        ) {
            Toggle(String(localized: "Trash", bundle: .module), isOn: $presentation.includeTrash)
            Toggle(String(localized: "Sent", bundle: .module), isOn: $presentation.includeSent)
        }
    }

    /// Goes on from the heading: "Match all of these conditions".
    private var matchPicker: some View {
        Picker(String(localized: "Match conditions", bundle: .module), selection: $presentation.matchMode) {
            Text("All of these conditions", bundle: .module).tag(SmartViewMatchMode.all)
            Text("Any of these conditions", bundle: .module).tag(SmartViewMatchMode.any)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        #if os(macOS)
            .fixedSize()
        #else
            .settingsEditorMenuInset()
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }

    private var conditionRows: some View {
        ForEach(Array(presentation.conditions.enumerated()), id: \.element.id) { index, condition in
            SmartViewConditionRow(
                condition: binding(to: condition),
                removeLabel: String(localized: "Remove condition \(index + 1)", bundle: .module),
                mailboxes: mailboxes
            ) {
                presentation.conditions.removeAll { $0.id == condition.id }
            }
        }
    }

    /// SwiftUI can read a row once more after its condition was removed, so the condition is looked up each time.
    private func binding(to condition: SmartViewCondition) -> Binding<SmartViewCondition> {
        Binding {
            presentation.conditions.first { $0.id == condition.id } ?? condition
        } set: { changed in
            guard let index = presentation.conditions.firstIndex(where: { $0.id == condition.id }) else { return }
            presentation.conditions[index] = changed
        }
    }

    @ViewBuilder
    private var attachmentConditions: some View {
        SettingsEditorField(String(localized: "smartView.contains", bundle: .module)) {
            SettingsEditorTextField(
                label: String(localized: "Attachment name or subject", bundle: .module),
                text: $presentation.queryText,
                prompt: String(localized: "Attachment name or subject", bundle: .module)
            )
        }
        SettingsEditorField(
            String(localized: "From", bundle: .module),
            note: String(localized: "Looks at the names of attachments on this device, not inside them.", bundle: .module)
        ) {
            SettingsEditorTextField(
                label: String(localized: "From", bundle: .module),
                text: $presentation.fromText,
                prompt: String(localized: "Name or address", bundle: .module)
            )
        }
    }

    // MARK: Changes

    private func save() {
        var settings = SmartMailboxSettings.load(from: settingsStore.defaults)
        let mailbox = presentation.makeSmartMailbox()
        if editingID == nil { settings.add(mailbox) } else { settings.update(mailbox) }
        settings.save(to: settingsStore.defaults)
        onFinished()
    }

    private func delete() {
        guard let editingID else { return }
        var settings = SmartMailboxSettings.load(from: settingsStore.defaults)
        settings.remove(id: editingID)
        settings.save(to: settingsStore.defaults)
        onFinished()
    }
}

/// One condition: what to look at, how to compare it and with what.
private struct SmartViewConditionRow: View {
    @Environment(\.brevTheme) private var theme
    @Binding var condition: SmartViewCondition
    let removeLabel: String
    let mailboxes: [SettingsMailbox]
    let onRemove: () -> Void

    var body: some View {
        BrevRemovableRow(removeLabel: removeLabel, onRemove: onRemove) {
            #if os(iOS)
            SettingsEditorEntry {
                // One after the other as in a sentence, as long as both fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: -BrevSpacing.sm) { fieldPicker; comparisonPicker }.fixedSize()
                    VStack(alignment: .leading, spacing: 0) { fieldPicker; comparisonPicker }
                }
                .pickerStyle(.menu)
            } value: {
                valueControl
            }
            #else
            HStack(spacing: BrevSpacing.sm) {
                fieldPicker.frame(width: 160, alignment: .leading)
                comparisonPicker.frame(width: 150, alignment: .leading)
                valueControl.frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
            }
            #endif
        }
        .onChange(of: condition.field) { _, field in
            condition.comparison = field.comparisons[0]
            condition.value = field == .received ? "7" : ""
            condition.sourceID = nil
        }
    }

    private var fieldPicker: some View {
        Picker(String(localized: "Condition field", bundle: .module), selection: $condition.field) {
            ForEach(SmartViewCondition.Field.allCases, id: \.self) { field in
                Text(field.title).tag(field)
            }
        }.labelsHidden()
    }

    private var comparisonPicker: some View {
        Picker(String(localized: "Comparison", bundle: .module), selection: $condition.comparison) {
            ForEach(condition.field.comparisons, id: \.self) { comparison in
                Text(comparison.title).tag(comparison)
            }
        }.labelsHidden()
    }

    @ViewBuilder
    private var valueControl: some View {
        switch condition.field {
        case .isRead, .isFlagged, .isAnswered, .hasAttachments:
            EmptyView()
        case .received:
            if condition.comparison == .inLastDays {
                daysField
            } else {
                DatePicker(String(localized: "Date", bundle: .module), selection: $condition.date, displayedComponents: .date)
                    .labelsHidden()
            }
        case .mailbox:
            Picker(String(localized: "Mailbox", bundle: .module), selection: $condition.sourceID) {
                Text("Choose mailbox", bundle: .module).tag(MailSourceID?.none)
                if let source = condition.sourceID, !mailboxes.contains(where: { $0.id == source }) {
                    Text("Unavailable mailbox", bundle: .module).tag(Optional(source))
                }
                ForEach(mailboxes) { mailbox in
                    Text(verbatim: mailbox.mailbox.displayName + " · " + mailbox.mailbox.email).tag(Optional(mailbox.id))
                }
            }
            .labelsHidden()
            .settingsEditorMenuInset()
        case .folder:
            Picker(String(localized: "Folder", bundle: .module), selection: folderSelection) {
                Text("Choose folder", bundle: .module).tag("")
                if !condition.value.isEmpty {
                    Text(verbatim: currentFolderTitle).tag(folderKey(source: condition.sourceID, folder: condition.value))
                }
                let aliases = FolderAliasPreferencesStorage.load()
                ForEach(mailboxes) { mailbox in
                    ForEach(mailbox.folders) { folder in
                        if mailbox.id != condition.sourceID || folder.id != condition.value {
                            Text(verbatim: mailbox.mailbox.displayName + " / " + folder.sidebarName(
                                in: mailbox.id,
                                aliases: aliases
                            ))
                            .tag(folderKey(source: mailbox.id, folder: folder.id))
                        }
                    }
                }
            }
            .labelsHidden()
            .settingsEditorMenuInset()
        default:
            SettingsEditorValueField(prompt: condition.field.prompt, text: $condition.value)
        }
    }

    private var daysField: some View {
        HStack(spacing: BrevSpacing.sm) {
            #if os(iOS)
            TextField(
                Self.daysName,
                text: $condition.value,
                prompt: Text(verbatim: "7").foregroundStyle(theme.placeholderText.color)
            )
            .keyboardType(.numberPad)
            .fixedSize()
            #else
            BrevTextField(Self.daysName, text: $condition.value, prompt: "7")
                .frame(width: 64)
            #endif
            Text("days.lower", bundle: .module)
        }
        .foregroundStyle(theme.textPrimary.color)
    }

    private static let daysName = String(localized: "Number of days", bundle: .module)

    private var currentFolderTitle: String {
        if let mailbox = mailboxes.first(where: { $0.id == condition.sourceID }),
           let folder = mailbox.folders.first(where: { $0.id == condition.value }) {
            let aliases = FolderAliasPreferencesStorage.load()
            return mailbox.mailbox.displayName + " / " + folder.sidebarName(in: mailbox.id, aliases: aliases)
        }
        return condition.value
    }

    private func folderKey(source: MailSourceID?, folder: String) -> String {
        // Encode components so provider IDs containing punctuation cannot collide.
        let parts = [source?.accountID ?? "", source?.mailboxID ?? "", folder]
        return (try? JSONEncoder().encode(parts).base64EncodedString()) ?? ""
    }

    private var folderSelection: Binding<String> {
        Binding(get: {
            condition.value.isEmpty ? "" : folderKey(source: condition.sourceID, folder: condition.value)
        }, set: { key in
            guard let data = Data(base64Encoded: key),
                  let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 3 else {
                condition.value = ""
                condition.sourceID = nil
                return
            }
            condition.sourceID = parts[0].isEmpty ? nil : MailSourceID(accountID: parts[0], mailboxID: parts[1])
            condition.value = parts[2]
        })
    }
}
