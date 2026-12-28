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

    public var body: some View {
        #if os(iOS)
        iOSBody
        #else
        macBody
        #endif
    }

    @State private var confirmsDelete = false

    private var deleteQuestion: String { String(localized: "Delete this Smart View?", bundle: .module) }
    private var deleteNote: String {
        String(localized: "Messages are not deleted. Only the saved search is removed.", bundle: .module)
    }

    #if os(iOS)
    /// Cancel and Save are in the bar, and Delete is at the bottom.
    @ViewBuilder
    private var iOSBody: some View {
        if isPushed {
            iOSForm.navigationBarBackButtonHidden()
        } else {
            NavigationStack { iOSForm }
                .tint(theme.accent.color)
        }
    }

    private var iOSForm: some View {
        Form {
            Section {
                SettingsEditorTextField(
                    label: String(localized: "Name", bundle: .module),
                    text: $presentation.name,
                    prompt: String(localized: "Invoices, for example", bundle: .module)
                )
                Picker(String(localized: "Show", bundle: .module), selection: $presentation.kind) {
                    Text("Messages", bundle: .module).tag(SmartMailboxKind.messageSearch)
                    Text("Attachments", bundle: .module).tag(SmartMailboxKind.attachmentSearch)
                }
                Toggle(String(localized: "Show in sidebar", bundle: .module), isOn: $presentation.isEnabled)
            } header: {
                Text("Name", bundle: .module).brevGroupCaption()
            }
            .listRowBackground(theme.bgPrimary.color)

            if presentation.kind == .messageSearch {
                iOSMessageConditions
            } else {
                iOSAttachmentConditions
            }

            if editingID != nil {
                Section {
                    Button(String(localized: "Delete Smart View", bundle: .module).askingFirst, role: .destructive) {
                        confirmsDelete = true
                    }
                    .settingsConfirmation(
                        deleteQuestion, message: deleteNote,
                        confirm: String(localized: "Delete", bundle: .module), isPresented: $confirmsDelete, action: delete
                    )
                }
                .listRowBackground(theme.bgPrimary.color)
            }
        }
        .settingsFormChrome()
        .navigationTitle(editingID == nil ? String(localized: "New Smart View", bundle: .module)
            : String(localized: "Edit Smart View", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel", bundle: .module), action: onFinished)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Save", bundle: .module)) { save() }
                    .disabled(!presentation.isValid)
            }
        }
    }

    @ViewBuilder
    private var iOSMessageConditions: some View {
        Section {
            BrevSegmentedControl(
                String(localized: "Match conditions", bundle: .module), selection: $presentation.matchMode,
                segments: [
                    .init(
                        String(localized: "matchAll.option", defaultValue: "all", bundle: .module),
                        value: SmartViewMatchMode.all
                    ),
                    .init(String(localized: "any", bundle: .module), value: .any)
                ]
            )
            ForEach($presentation.conditions) { $condition in
                SmartViewConditionRow(condition: $condition, mailboxes: mailboxes) {
                    presentation.conditions.removeAll { $0.id == condition.id }
                }
            }
            Button {
                presentation.conditions.append(.init())
            } label: {
                Label(String(localized: "Add Condition", bundle: .module), systemImage: "plus")
            }
        } header: {
            Text("Match all or any of these conditions", bundle: .module).brevGroupCaption()
        }
        .listRowBackground(theme.bgPrimary.color)

        Section {
            Toggle(String(localized: "Include messages in Trash", bundle: .module), isOn: $presentation.includeTrash)
            Toggle(String(localized: "Include messages in Sent", bundle: .module), isOn: $presentation.includeSent)
        } footer: {
            Text(
                "Searches the mail on this device for the accounts in this profile. Message preview looks in the subject, the people and the first lines.",
                bundle: .module
            )
            .brevGroupCaption()
        }
        .listRowBackground(theme.bgPrimary.color)
    }

    @ViewBuilder
    private var iOSAttachmentConditions: some View {
        Section {
            SettingsEditorTextField(
                label: String(localized: "Attachment name or subject", bundle: .module),
                text: $presentation.queryText,
                prompt: String(localized: "Attachment name or subject", bundle: .module)
            )
            SettingsEditorTextField(
                label: String(localized: "From", bundle: .module),
                text: $presentation.fromText,
                prompt: String(localized: "From", bundle: .module)
            )
        } footer: {
            Text("Looks at the names of attachments on this device, not inside them.", bundle: .module)
                .brevGroupCaption()
        }
        .listRowBackground(theme.bgPrimary.color)
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        BrevDialog(
            editingID == nil
                ? String(localized: "New Smart View", bundle: .module)
                : String(localized: "Edit Smart View", bundle: .module),
            systemImage: "line.3.horizontal.decrease.circle"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                BrevFormField(String(localized: "Name", bundle: .module)) {
                    BrevTextField(
                        String(localized: "Name", bundle: .module),
                        text: $presentation.name,
                        prompt: String(localized: "Invoices, for example", bundle: .module)
                    )
                }
                BrevFormField(String(localized: "Show", bundle: .module)) {
                    HStack(spacing: BrevSpacing.lg) {
                        Picker(String(localized: "Show", bundle: .module), selection: $presentation.kind) {
                            Text("Messages", bundle: .module).tag(SmartMailboxKind.messageSearch)
                            Text("Attachments", bundle: .module).tag(SmartMailboxKind.attachmentSearch)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Toggle(String(localized: "Show in sidebar", bundle: .module), isOn: $presentation.isEnabled)
                    }
                }
                if presentation.kind == .messageSearch {
                    messageConditions
                } else {
                    attachmentConditions
                }
            }
            .tint(theme.accent.color)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                canConfirm: presentation.isValid,
                onCancel: onFinished,
                onConfirm: save
            ) {
                if editingID != nil {
                    BrevButton(
                        verbatim: String(localized: "Delete", bundle: .module).askingFirst,
                        style: .destructive,
                        size: .compact
                    ) { confirmsDelete = true }
                        .settingsConfirmation(
                            deleteQuestion, message: deleteNote,
                            confirm: String(localized: "Delete", bundle: .module), isPresented: $confirmsDelete, action: delete
                        )
                }
            }
        }
        .brevDialogSize(width: 640, maxHeight: 680)
    }

    @ViewBuilder
    private var messageConditions: some View {
        BrevFormField(String(localized: "Match", bundle: .module)) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                Picker(String(localized: "Match conditions", bundle: .module), selection: $presentation.matchMode) {
                    Text("All of these conditions", bundle: .module).tag(SmartViewMatchMode.all)
                    Text("Any of these conditions", bundle: .module).tag(SmartViewMatchMode.any)
                }
                .labelsHidden()
                .fixedSize()
                ForEach($presentation.conditions) { $condition in
                    SmartViewConditionRow(condition: $condition, mailboxes: mailboxes) {
                        presentation.conditions.removeAll { $0.id == condition.id }
                    }
                }
                BrevAddRowButton(String(localized: "Add Condition", bundle: .module)) {
                    presentation.conditions.append(.init())
                }
            }
        }
        BrevFormField(
            String(localized: "Also search", bundle: .module),
            note: String(
                localized: "Searches the mail on this device for the accounts in this profile. Message preview looks in the subject, the people and the first lines.",
                bundle: .module
            )
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Toggle(String(localized: "Include messages in Trash", bundle: .module), isOn: $presentation.includeTrash)
                Toggle(String(localized: "Include messages in Sent", bundle: .module), isOn: $presentation.includeSent)
            }
        }
    }

    @ViewBuilder
    private var attachmentConditions: some View {
        BrevFormField(String(localized: "smartView.contains", bundle: .module)) {
            BrevTextField(
                String(localized: "Attachment name or subject", bundle: .module),
                text: $presentation.queryText
            )
        }
        BrevFormField(
            String(localized: "From", bundle: .module),
            note: String(
                localized: "Looks at the names of attachments on this device, not inside them.",
                bundle: .module
            )
        ) {
            BrevTextField(String(localized: "Name or address", bundle: .module), text: $presentation.fromText)
        }
    }
    #endif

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

private struct SmartViewConditionRow: View {
    @Binding var condition: SmartViewCondition
    let mailboxes: [SettingsMailbox]
    let onRemove: () -> Void

    var body: some View {
        rowLayout
            .onChange(of: condition.field) { _, field in
                condition.comparison = field.comparisons[0]
                condition.value = field == .received ? "7" : ""
                condition.sourceID = nil
            }
    }

    @ViewBuilder
    private var rowLayout: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack { fieldPicker; Spacer(minLength: 0); removeButton }
            HStack { comparisonPicker; Spacer(minLength: 0); valueControl }
        }
        #else
        BrevRemovableRow(removeLabel: String(localized: "Remove condition", bundle: .module), onRemove: onRemove) {
            HStack(spacing: BrevSpacing.sm) {
                fieldPicker.frame(width: 160, alignment: .leading)
                comparisonPicker.frame(width: 150, alignment: .leading)
                valueControl.frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
            }
        }
        #endif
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
            Spacer(minLength: 0)
        case .received:
            if condition.comparison == .inLastDays {
                HStack {
                    TextField(String(localized: "Number of days", bundle: .module), text: $condition.value)
                        .smartViewValueField()
                    Text("days.lower", bundle: .module)
                }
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
            }.labelsHidden()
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
            }.labelsHidden()
        default:
            TextField(String(localized: "Value", bundle: .module), text: $condition.value)
                .smartViewValueField()
        }
    }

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

    #if os(iOS)
    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "minus.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(String(localized: "Remove condition", bundle: .module))
        .help(String(localized: "Remove condition", bundle: .module))
    }
    #endif
}

private extension View {
    /// The dialog's text field on macOS, the native one on iOS.
    @ViewBuilder
    func smartViewValueField() -> some View {
        #if os(macOS)
        brevTextField()
        #else
        textFieldStyle(.roundedBorder)
        #endif
    }
}
