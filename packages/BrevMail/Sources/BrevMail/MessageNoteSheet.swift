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

/// Writes or changes your own note on a message.
struct MessageNoteSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var bodyText: String
    @State private var isConfirmingDelete = false
    @FocusState private var isWriting: Bool

    private let header: MessageHeader
    private let note: LocalMessageNote?
    private let onSave: (String) -> Void
    private let onDelete: (() -> Void)?
    private let onClose: () -> Void

    init(
        header: MessageHeader,
        note: LocalMessageNote?,
        onSave: @escaping (String) -> Void,
        onDelete: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.header = header
        self.note = note
        _bodyText = State(initialValue: note?.body ?? "")
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClose = onClose
    }

    var body: some View {
        platformBody
            .onAppear { isWriting = true }
            .confirmationDialog(
                String(localized: "Delete this note?", bundle: .module),
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete Note", bundle: .module), role: .destructive, action: deleteNote)
            } message: {
                Text("This cannot be undone.", bundle: .module)
            }
    }

    private var title: String {
        note == nil
            ? String(localized: "addNote.action", bundle: .module)
            : String(localized: "editNote.action", bundle: .module)
    }

    private var subjectText: String {
        header.subject.isEmpty ? String(localized: "noSubject.plain", bundle: .module) : header.subject
    }

    private var privacyText: String {
        String(localized: "Only you can see this note. It is not sent with the message.", bundle: .module)
    }

    /// A new note needs text. Emptying an old one removes it.
    private var canSave: Bool {
        note != nil || !bodyText.allSatisfy(\.isWhitespace)
    }

    private func save() {
        onSave(bodyText)
        onClose()
    }

    private func deleteNote() {
        if let onDelete {
            onDelete()
        } else {
            onSave("")
        }
        onClose()
    }

    #if os(iOS)
    /// iOS: a standard form sheet with Cancel / Save in the navigation bar.
    private var platformBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $bodyText)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(minHeight: 160)
                        .focused($isWriting)
                        .accessibilityLabel(String(localized: "Note", bundle: .module))
                        .brevSheetRow()
                } header: {
                    Text(verbatim: subjectText)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .textCase(nil)
                        .lineLimit(2)
                } footer: {
                    Text(verbatim: privacyText)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }

                if note != nil {
                    Section {
                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            Text(verbatim: String(localized: "Delete Note", bundle: .module).askingFirst)
                                .foregroundStyle(theme.danger.color)
                        }
                        .brevSheetRow()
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
                    Button(String(localized: "Save", bundle: .module), action: save)
                        .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #else
    private var platformBody: some View {
        BrevDialog(
            title,
            subtitle: subjectText,
            systemImage: note == nil ? "note.text.badge.plus" : "note.text"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                TextEditor(text: $bodyText)
                    .focused($isWriting)
                    .brevTextArea(String(localized: "Note", bundle: .module), minHeight: 140)
                Text(verbatim: privacyText)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                canConfirm: canSave,
                onCancel: onClose,
                onConfirm: save,
                leading: {
                    if note != nil {
                        BrevButton(
                            verbatim: String(localized: "Delete Note", bundle: .module).askingFirst,
                            style: .destructive,
                            size: .compact
                        ) {
                            isConfirmingDelete = true
                        }
                    }
                }
            )
        }
        .brevDialogSize(width: 460)
    }
    #endif
}

/// Your note on a message, shown above its text in the reader.
struct MessageNoteCard: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    let note: LocalMessageNote
    let onEdit: () -> Void

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .top, spacing: BrevSpacing.md))
        layout {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Label(String(localized: "Your note", bundle: .module), systemImage: "note.text")
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                Text(verbatim: note.body)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            BrevButton(
                verbatim: String(localized: "Edit", bundle: .module).askingFirst,
                style: .secondary,
                size: .compact,
                action: onEdit
            )
            .fixedSize()
            .accessibilityLabel(String(localized: "Edit Note…", bundle: .module))
        }
        .padding(BrevSpacing.md)
        .brevQuietSurface(cornerRadius: BrevRadius.lg)
    }
}
