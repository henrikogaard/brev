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

struct MessageEventSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var draft: MessageEventDraft
    @State private var phrase = SchedulePhrase()
    @State private var isCreating = false
    @State private var statusMessage: String?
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

    var body: some View {
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    private var timeField: some View {
        SchedulePhraseField(phrase: $phrase) { date in
            let duration = draft.endDate.timeIntervalSince(draft.startDate)
            draft.startDate = date
            draft.endDate = date.addingTimeInterval(duration > 0 ? duration : 3600)
        }
        .onChange(of: draft.startDate) { phrase = SchedulePhrase() }
    }

    #if os(iOS)
    /// iOS: a standard form sheet with Cancel / Create in the navigation bar.
    private var nativeBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "Meeting title", bundle: .module), text: $draft.title)
                        .brevFont(.body)
                        .accessibilityLabel(Text("Title", bundle: .module))
                }
                .brevSheetRow()

                Section {
                    timeField
                    DatePicker(
                        String(localized: "Starts", bundle: .module),
                        selection: $draft.startDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .onChange(of: draft.startDate) { _, newValue in
                        if draft.endDate < newValue {
                            draft.endDate = newValue.addingTimeInterval(3600)
                        }
                    }
                    DatePicker(
                        String(localized: "Ends", bundle: .module),
                        selection: $draft.endDate,
                        in: draft.startDate...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
                .brevFont(.body)
                .brevSheetRow()

                if !draft.attendees.isEmpty {
                    Section {
                        Text(draft.attendees.joined(separator: ", "))
                            .brevFont(.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .textSelection(.enabled)
                    } header: {
                        sectionHeader("Attendees")
                    }
                    .brevSheetRow()
                }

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
            .navigationTitle(Text("Create Meeting", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onClose()
                    } label: {
                        // Once the meeting exists there is nothing left to cancel.
                        Text(statusMessage == nil ? LocalizedStringKey("Cancel") : LocalizedStringKey("Done"), bundle: .module)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await createEvent() }
                    } label: {
                        Text(isCreating ? LocalizedStringKey("Creating...") : LocalizedStringKey("Create"), bundle: .module)
                    }
                    .disabled(isCreating || !draft.isCreateEnabled || phrase.isPending)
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
        VStack(alignment: .leading, spacing: 0) {
            header
            BrevDivider()
            form
            BrevDivider()
            footer
        }
        .frame(minWidth: 380, idealWidth: 460, minHeight: 460, idealHeight: 560)
        .background(theme.bgPrimary.color)
        .presentationDetents([.medium, .large])
    }

    private var header: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "calendar.badge.plus")
                .foregroundStyle(theme.accent.color)
            Text("Create Meeting", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Spacer()
            BrevIconButton(
                systemName: "xmark.circle.fill",
                accessibilityLabel: "Close",
                bundle: .module,
                iconSize: 18
            ) {
                onClose()
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                fieldGroup("Title") {
                    TextField(String(localized: "Meeting title", bundle: .module), text: $draft.title)
                        .textFieldStyle(.roundedBorder)
                }

                fieldGroup("Starts") {
                    timeField
                    DatePicker(
                        String(localized: "Starts", bundle: .module),
                        selection: $draft.startDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .onChange(of: draft.startDate) { _, newValue in
                        if draft.endDate < newValue {
                            draft.endDate = newValue.addingTimeInterval(3600)
                        }
                    }
                }

                fieldGroup("Ends") {
                    DatePicker(
                        String(localized: "Ends", bundle: .module),
                        selection: $draft.endDate,
                        in: draft.startDate...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                }

                if !draft.attendees.isEmpty {
                    fieldGroup("Attendees") {
                        Text(draft.attendees.joined(separator: ", "))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .textSelection(.enabled)
                    }
                }

                fieldGroup("Notes") {
                    TextEditor(text: $draft.notes)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 120)
                        .padding(BrevSpacing.xs)
                        .background(theme.bgSecondary.color)
                        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous))
                }

                if let statusMessage {
                    BrevInlineStatus(message: statusMessage, tone: .success)
                }
                if let errorMessage {
                    BrevInlineStatus(message: errorMessage, tone: .danger)
                }
            }
            .padding(BrevSpacing.md)
        }
    }

    private var footer: some View {
        HStack(spacing: BrevSpacing.sm) {
            Spacer()
            BrevButton("Cancel", style: .secondary, bundle: .module) {
                onClose()
            }
            .keyboardShortcut(.cancelAction)
            BrevButton(isCreating ? "Creating..." : "Create Meeting", style: .primary, bundle: .module) {
                Task { await createEvent() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isCreating || !draft.isCreateEnabled || phrase.isPending)
        }
        .padding(BrevSpacing.md)
    }

    private func fieldGroup<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text(title, bundle: .module)
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
            content()
        }
    }

    #endif

    private func createEvent() async {
        isCreating = true
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try await create(draft)
            statusMessage = result.message
        } catch {
            errorMessage = MessageEventSheetPresentation.errorMessage(for: error)
        }
        isCreating = false
    }
}

enum MessageEventSheetPresentation {
    static func errorMessage(for error: any Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty
            ? String(localized: "Couldn't create this meeting.", bundle: .module)
            : String(localized: "Couldn't create this meeting: \(message)", bundle: .module)
    }
}

struct MessageEventUnavailableSheet: View {
    @Environment(\.brevTheme) private var theme
    let onClose: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            List {
                BrevInlineStatus(
                    message: String(
                        localized: "Open the message again before creating a meeting.",
                        bundle: .module
                    ),
                    tone: .info
                )
                .brevSheetRow()
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text("Create Meeting", bundle: .module))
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
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: "calendar.badge.plus")
                    .foregroundStyle(theme.textTertiary.color)
                Text("Create Meeting", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                BrevIconButton(
                    systemName: "xmark.circle.fill",
                    accessibilityLabel: "Close",
                    bundle: .module,
                    iconSize: 18
                ) {
                    onClose()
                }
            }
            BrevInlineStatus(
                message: String(
                    localized: "Open the message again before creating a meeting.",
                    bundle: .module
                ),
                tone: .info
            )
            BrevButton("Close", style: .secondary, bundle: .module) {
                onClose()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(BrevSpacing.md)
        .frame(minWidth: 340, idealWidth: 400)
        .background(theme.bgPrimary.color)
    }
    #endif
}
