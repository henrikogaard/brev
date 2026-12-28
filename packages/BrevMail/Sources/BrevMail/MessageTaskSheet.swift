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

/// How far a sheet that creates something outside Brev has come.
enum MessageHandoffPhase: Equatable {
    case editing
    case creating
    /// Done, with what was created and where.
    case created(String)

    var isCreating: Bool { self == .creating }

    var createdMessage: String? {
        if case .created(let message) = self { return message }
        return nil
    }
}

/// Makes a task from a message: in Reminders, in a task list that can be
/// changed, or in another app through the share sheet.
struct MessageTaskSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var draft: MessageTaskDraft
    @State private var due: TaskDueChoice
    @State private var phase = MessageHandoffPhase.editing
    @State private var errorMessage: String?

    private let create: (MessageTaskDraft) async throws -> MessageTaskCreationResult
    private let onClose: () -> Void
    /// Writable task lists for the target picker (#12); nil offers
    /// only Reminders and another app. The sheet observes the model so a
    /// late load() still updates the picker.
    private let editing: TasksEditingModel?

    init(
        draft: MessageTaskDraft,
        editing: TasksEditingModel? = nil,
        create: @escaping (MessageTaskDraft) async throws -> MessageTaskCreationResult,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        _due = State(initialValue: TaskDueChoice(date: draft.dueDate, hasTime: draft.dueHasTime))
        self.editing = editing
        self.create = create
        self.onClose = onClose
    }

    /// Picker options: the built-in targets plus the writable task
    /// lists the model has resolved.
    private var targets: [MessageTaskTarget] {
        MessageTaskTarget.all(providerTargets: editing?.targets ?? [])
    }

    private var isShared: Bool { draft.target.kind == .systemShare }

    private var canCreate: Bool { draft.isCreateEnabled && !phase.isCreating }

    var body: some View {
        platformBody
            .onChange(of: due) { _, due in
                draft.dueDate = due.isOn ? due.date : nil
                draft.dueHasTime = due.hasTime
            }
    }

    /// Reminders and other apps take a time. A task list of an account may not.
    private var keepsDueTime: Bool {
        guard case .providerTaskList(let id) = draft.target.kind else { return true }
        return editing?.target(for: id)?.keepsDueTime ?? true
    }

    private var targetPicker: some View {
        Picker(String(localized: "Save to", bundle: .module), selection: $draft.target) {
            ForEach(targets) { target in
                Text(verbatim: target.title).tag(target)
            }
        }
    }

    @ViewBuilder
    private var outcome: some View {
        if let message = phase.createdMessage {
            BrevInlineStatus(message: message, tone: .success, lineLimit: nil)
        } else if let errorMessage {
            BrevInlineStatus(message: errorMessage, tone: .danger, lineLimit: nil)
        }
    }

    #if os(iOS)
    /// iOS: a standard form sheet with Cancel / Create in the navigation bar.
    private var platformBody: some View {
        NavigationStack {
            Form {
                if phase.createdMessage != nil || errorMessage != nil {
                    Section { outcome }
                        .brevSheetRow()
                }

                Group {
                    Section {
                        TextField(String(localized: "Task title", bundle: .module), text: $draft.title)
                            .accessibilityLabel(Text("Title", bundle: .module))
                        targetPicker
                    }
                    .brevSheetRow()

                    Section { TaskDueField(due: $due, keepsTime: keepsDueTime) }
                        .brevSheetRow()

                    Section {
                        TextField(
                            String(localized: "Notes", bundle: .module), text: $draft.notes, axis: .vertical
                        )
                        .lineLimit(3...)
                    }
                    .brevSheetRow()
                }
                .brevFont(.body)
                .disabled(phase != .editing)

                Section {
                    MessageHandoffCard(source: draft.source)
                }
                .brevSheetRow()
            }
            .navigationTitle(Text("Create Task", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if phase.createdMessage == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module), action: onClose)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isShared {
                            ShareLink(item: MessageTaskSharePayload.text(for: draft)) {
                                Text("Share", bundle: .module)
                            }
                            .disabled(!canCreate)
                        } else {
                            Button {
                                Task { await createTask() }
                            } label: {
                                Text(phase.isCreating ? "Creating..." : "Create", bundle: .module)
                            }
                            .disabled(!canCreate)
                        }
                    }
                } else {
                    // Once the task exists there is nothing left to cancel or create.
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module), action: onClose)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    #if os(macOS)
    private var platformBody: some View {
        BrevDialog(String(localized: "Create Task", bundle: .module), systemImage: "checklist") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    BrevFormField(String(localized: "Title", bundle: .module)) {
                        BrevTextField(String(localized: "Task title", bundle: .module), text: $draft.title)
                    }
                    BrevFormField(String(localized: "Save to", bundle: .module)) {
                        targetPicker
                            .labelsHidden()
                            .brevFittedWidth()
                    }
                    TaskDueField(due: $due, keepsTime: keepsDueTime)
                    BrevFormField(String(localized: "Notes", bundle: .module)) {
                        TextEditor(text: $draft.notes)
                            .brevTextArea(String(localized: "Notes", bundle: .module), minHeight: 72)
                    }
                }
                .disabled(phase != .editing)
                MessageHandoffCard(source: draft.source)
                outcome
            }
        } footer: {
            MessageHandoffActions(
                phase: phase,
                createTitle: String(localized: "Create Task", bundle: .module),
                canCreate: canCreate,
                sharedText: isShared ? MessageTaskSharePayload.text(for: draft) : nil,
                onClose: onClose
            ) {
                Task { await createTask() }
            }
        }
        .brevDialogSize(width: 460)
    }
    #endif

    private func createTask() async {
        guard canCreate else { return }
        phase = .creating
        errorMessage = nil
        do {
            phase = try await .created(create(draft).message)
        } catch {
            phase = .editing
            errorMessage = MessageTaskSheetPresentation.errorMessage(for: error)
        }
    }
}

#if os(macOS)
/// The buttons under a task or meeting made from a message. When it exists,
/// Done is the only one left, so it can't be made twice.
struct MessageHandoffActions: View {
    let phase: MessageHandoffPhase
    let createTitle: String
    let canCreate: Bool
    /// Set when another app gets the text instead.
    var sharedText: String?
    let onClose: () -> Void
    let onCreate: () -> Void

    var body: some View {
        if phase.createdMessage != nil {
            BrevDialogActions(
                cancelTitle: nil,
                confirmTitle: String(localized: "Done", bundle: .module),
                onCancel: onClose,
                onConfirm: onClose
            )
        } else if let sharedText {
            HStack(spacing: BrevSpacing.sm) {
                Spacer(minLength: BrevSpacing.sm)
                BrevButton(verbatim: String(localized: "Cancel", bundle: .module), style: .secondary, action: onClose)
                    .keyboardShortcut(.cancelAction)
                ShareLink(item: sharedText) {
                    Text("Share", bundle: .module)
                }
                .buttonStyle(BrevPrimaryLinkStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        } else {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: phase.isCreating ? String(localized: "Creating...", bundle: .module) : createTitle,
                canConfirm: canCreate,
                onCancel: onClose,
                onConfirm: onCreate
            )
        }
    }
}
#endif

enum MessageTaskSheetPresentation {
    static func errorMessage(for error: any Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty
            ? String(localized: "Couldn't create this task.", bundle: .module)
            : String(localized: "Couldn't create this task: \(message)", bundle: .module)
    }
}

/// Shown when the message a task or meeting should be made from can't be found.
struct MessageHandoffUnavailableSheet: View {
    let title: String
    let systemImage: String
    let message: String
    let onClose: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(verbatim: message)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module), action: onClose)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #else
        BrevDialog(title, systemImage: systemImage, onClose: onClose) {
            BrevInlineStatus(message: message, tone: .info, lineLimit: nil)
        }
        .brevDialogSize(width: 400)
        #endif
    }
}

struct MessageTaskUnavailableSheet: View {
    let onClose: () -> Void

    var body: some View {
        MessageHandoffUnavailableSheet(
            title: String(localized: "Create Task", bundle: .module),
            systemImage: "checklist",
            message: String(localized: "Open the message again before creating a task.", bundle: .module),
            onClose: onClose
        )
    }
}
