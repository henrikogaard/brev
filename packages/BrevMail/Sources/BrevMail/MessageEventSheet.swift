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

/// Makes a meeting from a message in Apple Calendar, for an account without a
/// calendar Brev can write to.
struct MessageEventSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var draft: MessageEventDraft
    @State private var phrase = SchedulePhrase()
    @State private var phase = MessageHandoffPhase.editing
    @State private var errorMessage: String?

    private let create: (MessageEventDraft) async throws -> MessageEventCreationResult
    private let onClose: () -> Void

    init(
        draft: MessageEventDraft,
        create: @escaping (MessageEventDraft) async throws -> MessageEventCreationResult,
        onClose: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.create = create
        self.onClose = onClose
    }

    private var canCreate: Bool {
        draft.isCreateEnabled && !phase.isCreating && !phrase.isPending
    }

    var body: some View {
        platformBody
            .onChange(of: draft.startDate) { _, newValue in
                phrase = SchedulePhrase()
                if draft.endDate < newValue {
                    draft.endDate = newValue.addingTimeInterval(3600)
                }
            }
    }

    private var timeField: some View {
        SchedulePhraseField(phrase: $phrase) { date in
            let duration = draft.endDate.timeIntervalSince(draft.startDate)
            draft.startDate = date
            draft.endDate = date.addingTimeInterval(duration > 0 ? duration : 3600)
        }
    }

    private var startPicker: some View {
        DatePicker(
            String(localized: "Starts", bundle: .module),
            selection: $draft.startDate,
            displayedComponents: [.date, .hourAndMinute]
        )
    }

    private var endPicker: some View {
        DatePicker(
            String(localized: "Ends", bundle: .module),
            selection: $draft.endDate,
            in: draft.startDate...,
            displayedComponents: [.date, .hourAndMinute]
        )
    }

    private var messageCard: some View {
        MessageHandoffCard(
            source: draft.source,
            detail: MessageEventSheetPresentation.peopleNote(draft.people)
        )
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
                        BrevFormTextField(
                            String(localized: "Meeting title", bundle: .module), text: $draft.title,
                            name: String(localized: "Title", bundle: .module)
                        )
                    }
                    .brevSheetRow()

                    Section {
                        timeField
                        startPicker
                        endPicker
                    }
                    .brevSheetRow()

                    Section {
                        BrevFormTextField(
                            String(localized: "Notes", bundle: .module), text: $draft.notes, axis: .vertical
                        )
                        .lineLimit(3...)
                    }
                    .brevSheetRow()
                }
                .brevFont(.body)
                .disabled(phase != .editing)

                Section { messageCard }
                    .brevSheetRow()
            }
            .navigationTitle(Text("Create Meeting", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if phase.createdMessage == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module), action: onClose)
                            .brevBarButton()
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task { await createEvent() }
                        } label: {
                            Text(phase.isCreating ? "Creating…" : "Create", bundle: .module)
                        }
                        .disabled(!canCreate)
                    }
                } else {
                    // Once the meeting exists there is nothing left to cancel or create.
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
        BrevDialog(String(localized: "Create Meeting", bundle: .module), systemImage: "calendar.badge.plus") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    BrevFormField(String(localized: "Title", bundle: .module)) {
                        BrevTextField(String(localized: "Title", bundle: .module), text: $draft.title, prompt: "")
                    }
                    BrevFormField(String(localized: "Time", bundle: .module)) {
                        timeField
                    }
                    HStack(alignment: .top, spacing: BrevSpacing.md) {
                        BrevFormField(String(localized: "Starts", bundle: .module)) { startPicker.labelsHidden() }
                        BrevFormField(String(localized: "Ends", bundle: .module)) { endPicker.labelsHidden() }
                    }
                    BrevFormField(String(localized: "Notes", bundle: .module)) {
                        TextEditor(text: $draft.notes)
                            .brevTextArea(String(localized: "Notes", bundle: .module), minHeight: 72)
                    }
                }
                .disabled(phase != .editing)
                messageCard
                outcome
            }
        } footer: {
            MessageHandoffActions(
                phase: phase,
                createTitle: String(localized: "Create Meeting", bundle: .module),
                canCreate: canCreate,
                onClose: onClose
            ) {
                Task { await createEvent() }
            }
        }
        .brevDialogSize(width: 460)
    }
    #endif

    private func createEvent() async {
        guard canCreate else { return }
        phase = .creating
        errorMessage = nil
        do {
            phase = try await .created(create(draft).message)
        } catch {
            phase = .editing
            errorMessage = MessageEventSheetPresentation.errorMessage(for: error)
        }
    }
}

enum MessageEventSheetPresentation {
    /// Says whose addresses are saved with the meeting. A long list ends with how many more there are.
    static func peopleNote(_ people: [String], locale: Locale = .current) -> String? {
        guard !people.isEmpty else { return nil }
        let shown = people.count > 4 ? Array(people.prefix(3)) : people
        let rest = people.count - shown.count
        let more = String(localized: "handoff.morePeople", defaultValue: "\(rest) more", bundle: .module)
        let names = rest == 0 ? shown : shown + [more]
        let list = names.formatted(.list(type: .and).locale(locale))
        return String(localized: "These addresses are saved too, but nobody is invited: \(list).", bundle: .module)
    }

    static func errorMessage(for error: any Error) -> String {
        String(localized: "Couldn't create this meeting.", bundle: .module).explained(by: error)
    }
}

struct MessageEventUnavailableSheet: View {
    let onClose: () -> Void

    var body: some View {
        MessageHandoffUnavailableSheet(
            title: String(localized: "Create Meeting", bundle: .module),
            systemImage: "calendar.badge.plus",
            message: String(localized: "Open the message again before creating a meeting.", bundle: .module),
            onClose: onClose
        )
    }
}
