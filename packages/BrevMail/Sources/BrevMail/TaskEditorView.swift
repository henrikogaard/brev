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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// The task editor sheet (ADR-0072 #12).
///
/// Create and edit share one form: title, notes, due date, and the target
/// list picker (writable collections only). A task that exists has a status
/// too. Saves go through TasksEditingModel so capability checks, provider
/// dispatch, and conflict errors stay off the view.
///
/// On iOS this is a standard form sheet: a navigation stack with Cancel and
/// Add or Save in the bar (audit finding P4). macOS keeps its dialog layout.
public struct TaskEditorView: View {
    @State private var draft: TaskDraft
    @State private var due: TaskDueChoice
    /// The task being edited; nil on create.
    private let editing: PIMTask?
    private let model: TasksEditingModel
    private let calendar: Calendar
    private let onSaved: () async -> Void
    private let onClose: () -> Void

    /// - Parameters:
    ///   - model: The authoring model; its targets drive the list picker.
    ///   - task: The cached task to edit; nil creates a new task.
    ///   - defaultTargetID: Pre-selected list for a new task.
    ///   - calendar: The user's calendar. A due day without a time is shown as that day in it.
    ///   - onSaved: Called after a successful save so the caller reloads.
    ///   - onClose: Dismisses the sheet.
    public init(
        model: TasksEditingModel,
        task: PIMTask? = nil,
        defaultTargetID: String? = nil,
        calendar: Calendar = .current,
        onSaved: @escaping () async -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.model = model
        self.calendar = calendar
        editing = task
        self.onSaved = onSaved
        self.onClose = onClose
        var draft = task.map(TaskDraft.init) ?? TaskDraft()
        if task == nil {
            draft.targetID = defaultTargetID ?? model.defaultTarget?.id
        }
        let dueDate = draft.due.map { TaskDraft.initialPickerDueDate(for: task, calendar: calendar, defaultDate: $0) }
        _draft = State(initialValue: draft)
        _due = State(initialValue: TaskDueChoice(
            date: dueDate, hasTime: dueDate != nil && !draft.resolvedDueIsDateOnly, calendar: calendar
        ))
    }

    public var body: some View {
        platformBody
            .environment(\.calendar, calendar)
            .onChange(of: due) { applyDue() }
            .onChange(of: draft.targetID) { applyDue() }
    }

    private var availableTargets: [TaskWriteTarget] {
        model.availableTargets(for: editing)
    }

    private var target: TaskWriteTarget? {
        availableTargets.first { $0.id == draft.targetID }
    }

    /// Whether the draft can be saved right now.
    private var canSave: Bool {
        !model.isSaving && draft.isSaveEnabled && target != nil
    }

    private var title: String {
        editing == nil ? String(localized: "New Task", bundle: .module) : String(localized: "Edit Task", bundle: .module)
    }

    /// Leaves a due date the user has not touched as the server sent it.
    private func applyDue() {
        guard due.isOn || draft.due != nil else { return }
        draft.setDue(
            due.isOn ? due.date : nil, hasTime: due.hasTime && target?.keepsDueTime ?? true, calendar: calendar
        )
    }

    // MARK: - iOS

    #if os(iOS)
    private var platformBody: some View {
        NavigationStack {
            Form {
                if let lastError = model.lastError {
                    // Save failures surface at the top of the form so a
                    // conflict is visible without scrolling past Notes.
                    Section {
                        BrevInlineStatus(message: lastError, tone: .danger, lineLimit: nil)
                    }
                    .brevSheetRow()
                }
                Section {
                    BrevFormTextField(
                        String(localized: "Task title", bundle: .module), text: $draft.title,
                        name: String(localized: "Title", bundle: .module)
                    )
                    listPicker
                }
                .brevSheetRow()
                Section { TaskDueField(due: $due, keepsTime: target?.keepsDueTime ?? true) }
                    .brevSheetRow()
                if editing != nil {
                    Section { statusPicker }
                        .brevSheetRow()
                }
                Section {
                    BrevFormTextField(String(localized: "Notes", bundle: .module), text: $draft.notes, axis: .vertical)
                        .lineLimit(4...)
                }
                .brevSheetRow()
            }
            .brevFont(.body)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: onClose)
                        .brevBarButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        editing == nil
                            ? String(localized: "Add", bundle: .module)
                            : String(localized: "Save", bundle: .module)
                    ) {
                        Task { await save() }
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    // MARK: - macOS

    #if os(macOS)
    private var platformBody: some View {
        BrevDialog(title) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                // Save failures surface at the top of the form so a
                // conflict is visible without scrolling past Notes.
                if let lastError = model.lastError {
                    BrevInlineStatus(message: lastError, tone: .danger, lineLimit: nil)
                }
                BrevFormField(String(localized: "Title", bundle: .module)) {
                    BrevTextField(String(localized: "Title", bundle: .module), text: $draft.title, prompt: "")
                }
                BrevFormField(String(localized: "List", bundle: .module)) {
                    listPicker
                        .labelsHidden()
                        .brevFittedWidth()
                }
                TaskDueField(due: $due, keepsTime: target?.keepsDueTime ?? true)
                if editing != nil {
                    BrevFormField(String(localized: "Status", bundle: .module)) {
                        statusPicker
                            .labelsHidden()
                            .brevFittedWidth()
                    }
                }
                BrevFormField(String(localized: "Notes", bundle: .module)) {
                    TextEditor(text: $draft.notes)
                        .brevTextArea(String(localized: "Notes", bundle: .module), minHeight: 96)
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: editing == nil
                    ? String(localized: "Create Task", bundle: .module)
                    : String(localized: "Save", bundle: .module),
                canConfirm: canSave,
                onCancel: onClose
            ) {
                Task { await save() }
            }
        }
        .brevDialogSize(width: 460)
    }
    #endif

    // MARK: - Shared

    private var listPicker: some View {
        Picker(String(localized: "List", bundle: .module), selection: $draft.targetID) {
            ForEach(availableTargets) { target in
                Text(verbatim: target.title).tag(target.id as String?)
            }
        }
        .brevMenuPicker()
    }

    /// The states the list can store, and the one the task has now.
    private var statusPicker: some View {
        let offered = target?.statuses ?? PIMTaskStatus.allCases
        return Picker(String(localized: "Status", bundle: .module), selection: $draft.status) {
            ForEach(PIMTaskStatus.allCases.filter { offered.contains($0) || $0 == draft.status }, id: \.self) { status in
                Text(verbatim: statusTitle(status)).tag(status)
            }
        }
        .brevMenuPicker()
    }

    private func statusTitle(_ status: PIMTaskStatus) -> String {
        switch status {
        case .needsAction:
            String(localized: "Not started", bundle: .module)
        case .inProcess:
            String(localized: "In progress", bundle: .module)
        case .completed:
            String(localized: "Completed", bundle: .module)
        case .cancelled:
            String(localized: "Cancelled", bundle: .module)
        }
    }

    private func save() async {
        do {
            if let editing {
                _ = try await model.update(draft, for: editing)
            } else {
                _ = try await model.create(draft)
            }
            await onSaved()
            onClose()
        } catch {
            // The model carries the displayable error.
        }
    }
}
