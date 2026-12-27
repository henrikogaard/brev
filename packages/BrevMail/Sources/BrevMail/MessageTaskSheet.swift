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

import BrevDesign
import BrevThemes
import SwiftUI

struct MessageTaskSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var draft: MessageTaskDraft
    @State private var includesDueDate: Bool
    @State private var selectedDueDate: Date
    @State private var isCreating = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private let create: (MessageTaskDraft) async throws -> MessageTaskCreationResult
    private let onClose: () -> Void
    /// Writable task lists for the target picker (#12); nil offers
    /// only Reminders and Share. The sheet observes the model so a
    /// late load() still updates the picker.
    private let editing: TasksEditingModel?

    init(
        draft: MessageTaskDraft,
        editing: TasksEditingModel? = nil,
        create: @escaping (MessageTaskDraft) async throws -> MessageTaskCreationResult,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        _includesDueDate = State(initialValue: draft.dueDate != nil)
        _selectedDueDate = State(initialValue: draft.dueDate ?? Date().addingTimeInterval(86400))
        self.editing = editing
        self.create = create
        self.onClose = onClose
    }

    /// Picker options: the built-in targets plus the writable task
    /// lists the model has resolved.
    private var targets: [MessageTaskTarget] {
        MessageTaskTarget.all(providerTargets: editing?.targets ?? [])
    }

    var body: some View {
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    #if os(iOS)
    /// iOS: a standard form sheet with Cancel / Create in the navigation bar.
    private var nativeBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "Task title", bundle: .module), text: $draft.title)
                        .brevFont(.body)
                        .accessibilityLabel(Text("Title", bundle: .module))
                    Picker(selection: $draft.target) {
                        ForEach(targets) { target in
                            Text(target.title).tag(target)
                        }
                    } label: {
                        Text("Target", bundle: .module)
                    }
                    .brevFont(.body)
                }
                .brevSheetRow()

                Section {
                    Toggle(isOn: $includesDueDate) {
                        Text("Add due date", bundle: .module)
                    }
                    .onChange(of: includesDueDate) { _, newValue in
                        draft.dueDate = newValue ? selectedDueDate : nil
                    }
                    if includesDueDate {
                        DatePicker(
                            String(localized: "Due date", bundle: .module),
                            selection: $selectedDueDate,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .onChange(of: selectedDueDate) { _, newValue in
                            draft.dueDate = newValue
                        }
                    }
                }
                .brevFont(.body)
                .brevSheetRow()

                Section {
                    TextEditor(text: $draft.notes)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(minHeight: 120)
                        .accessibilityLabel(Text("Notes", bundle: .module))
                } header: {
                    sectionHeader("Notes")
                }
                .brevSheetRow()

                Section {
                    Text(draft.deepLink.absoluteString)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    if draft.target.kind == .systemShare {
                        ShareLink(item: MessageTaskSharePayload.text(for: draft)) {
                            Label {
                                Text("Share", bundle: .module)
                            } icon: {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                    }
                } header: {
                    sectionHeader("Link")
                }
                .brevSheetRow()

                if statusMessage != nil || errorMessage != nil {
                    Section {
                        if let statusMessage {
                            BrevInlineStatus(message: statusMessage, tone: .success)
                        }
                        if let errorMessage {
                            BrevInlineStatus(message: errorMessage, tone: .danger)
                        }
                    }
                    .brevSheetRow()
                }
            }
            .navigationTitle(Text("Create Task", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onClose()
                    } label: {
                        // Once the task exists there is nothing left to cancel.
                        Text(statusMessage == nil ? LocalizedStringKey("Cancel") : LocalizedStringKey("Done"), bundle: .module)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await createTask() }
                    } label: {
                        Text(isCreating ? LocalizedStringKey("Creating...") : LocalizedStringKey("Create"), bundle: .module)
                    }
                    .disabled(
                        isCreating || !draft.isCreateEnabled
                            || draft.target.kind == .systemShare
                    )
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        Text(key, bundle: .module)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .textCase(nil)
    }
    #endif

    #if os(macOS)
    private var desktopBody: some View {
        BrevDialog(String(localized: "Create Task", bundle: .module), systemImage: "checklist") {
            form
        } footer: {
            footer
        }
        .frame(minWidth: 380, idealWidth: 460, minHeight: 440, idealHeight: 520)
        .presentationDetents([.medium, .large])
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            BrevFormField(String(localized: "Title", bundle: .module)) {
                BrevTextField(String(localized: "Task title", bundle: .module), text: $draft.title)
            }

            BrevFormField(String(localized: "Target", bundle: .module)) {
                Picker(String(localized: "Target", bundle: .module), selection: $draft.target) {
                    ForEach(targets) { target in
                        Text(target.title).tag(target)
                    }
                }
                .labelsHidden()
            }

            BrevFormField(String(localized: "dueDate.title", bundle: .module)) {
                Toggle(String(localized: "Add due date", bundle: .module), isOn: $includesDueDate)
                    .onChange(of: includesDueDate) { _, newValue in
                        draft.dueDate = newValue ? selectedDueDate : nil
                    }
                if includesDueDate {
                    DatePicker(
                        String(localized: "Due date", bundle: .module),
                        selection: $selectedDueDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .onChange(of: selectedDueDate) { _, newValue in
                        draft.dueDate = newValue
                    }
                }
            }

            BrevFormField(String(localized: "Notes", bundle: .module)) {
                TextEditor(text: $draft.notes)
                    .brevTextArea(String(localized: "Notes", bundle: .module), minHeight: 110)
            }

            Label {
                Text("A link back to the message is added.", bundle: .module)
            } icon: {
                Image(systemName: "link")
            }
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)

            if let statusMessage {
                BrevInlineStatus(message: statusMessage, tone: .success)
            }
            if let errorMessage {
                BrevInlineStatus(message: errorMessage, tone: .danger)
            }
        }
    }

    private var footer: some View {
        BrevDialogActions(
            // Once the task exists there is nothing left to cancel.
            cancelTitle: statusMessage == nil
                ? String(localized: "Cancel", bundle: .module)
                : String(localized: "Done", bundle: .module),
            confirmTitle: isCreating
                ? String(localized: "Creating...", bundle: .module)
                : String(localized: "Create Task", bundle: .module),
            canConfirm: !isCreating && draft.isCreateEnabled && draft.target.kind != .systemShare,
            onCancel: onClose,
            onConfirm: { Task { await createTask() } },
            leading: {
                if draft.target.kind == .systemShare {
                    ShareLink(item: MessageTaskSharePayload.text(for: draft)) {
                        Label(String(localized: "Share", bundle: .module), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
            }
        )
    }
    #endif

    private func createTask() async {
        isCreating = true
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try await create(draft)
            statusMessage = result.message
        } catch {
            errorMessage = MessageTaskSheetPresentation.errorMessage(for: error)
        }
        isCreating = false
    }
}

enum MessageTaskSheetPresentation {
    static func errorMessage(for error: any Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty
            ? String(localized: "Couldn't create this task.", bundle: .module)
            : String(localized: "Couldn't create this task: \(message)", bundle: .module)
    }
}

struct MessageTaskUnavailableSheet: View {
    let onClose: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            List {
                BrevInlineStatus(
                    message: String(
                        localized: "Open the message again before creating a task.",
                        bundle: .module
                    ),
                    tone: .info
                )
                .brevSheetRow()
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text("Create Task", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onClose()
                    } label: {
                        Text("Done", bundle: .module)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #else
        desktopBody
        #endif
    }

    #if os(macOS)
    private var desktopBody: some View {
        BrevDialog(
            String(localized: "Create Task", bundle: .module),
            systemImage: "checklist",
            onClose: onClose
        ) {
            BrevInlineStatus(
                message: String(
                    localized: "Open the message again before creating a task.",
                    bundle: .module
                ),
                tone: .info,
                lineLimit: nil
            )
        }
        .frame(minWidth: 340, idealWidth: 400)
    }
    #endif
}
