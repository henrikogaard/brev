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

/// Asks what a message should say before AI Writer writes it. The description
/// stays until its text is used, so it can be changed and tried again.
struct ComposeDescriptionSheet: View {
    @Environment(\.brevTheme) private var theme
    @FocusState private var isWriting: Bool

    @Binding var description: String
    /// Says where the description is processed.
    let serviceLabel: String
    let onWrite: () -> Void
    let onClose: () -> Void

    var body: some View {
        platformBody
            .onAppear { isWriting = true }
    }

    private var title: String { ComposeAIAction.draftFromPrompt.title }

    private var question: String {
        String(localized: "What should the message say?", bundle: .module)
    }

    private var example: String {
        String(localized: "For example: thank Maya for the meeting and suggest lunch on Tuesday.", bundle: .module)
    }

    private var confirmTitle: String { String(localized: "Write", bundle: .module) }

    private var canWrite: Bool { !description.allSatisfy(\.isWhitespace) }

    private func write() {
        onClose()
        onWrite()
    }

    #if os(iOS)
    private var platformBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $description)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(minHeight: 120)
                        .focused($isWriting)
                        .accessibilityLabel(question)
                        .brevSheetRow()
                } header: {
                    line(question)
                } footer: {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        line(example)
                        line(serviceLabel)
                    }
                }
            }
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: onClose)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: write)
                        .disabled(!canWrite)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .textCase(nil)
    }
    #else
    private var platformBody: some View {
        BrevDialog(title, subtitle: serviceLabel, systemImage: "sparkles") {
            BrevFormField(question, note: example) {
                TextEditor(text: $description)
                    .focused($isWriting)
                    .brevTextArea(question, minHeight: 120)
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: confirmTitle,
                canConfirm: canWrite,
                onCancel: onClose,
                onConfirm: write
            )
        }
        .brevDialogSize(width: 460)
    }
    #endif
}
