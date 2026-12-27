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

struct MessageNoteSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var bodyText: String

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
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    private var subjectText: String {
        header.subject.isEmpty ? String(localized: "noSubject.plain", bundle: .module) : header.subject
    }

    #if os(iOS)
    /// iOS: a standard form sheet with Cancel / Save in the navigation bar.
    private var nativeBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $bodyText)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(minHeight: 180)
                        .accessibilityLabel(String(localized: "Note body", bundle: .module))
                        .brevSheetRow()
                } header: {
                    Text(verbatim: subjectText)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .textCase(nil)
                        .lineLimit(2)
                }

                if note != nil {
                    Section {
                        Button(role: .destructive) {
                            deleteNote()
                        } label: {
                            Text("Delete Note", bundle: .module)
                                .foregroundStyle(theme.danger.color)
                        }
                        .accessibilityHint(
                            String(localized: "Removes the local note from this message", bundle: .module)
                        )
                        .brevSheetRow()
                    }
                }
            }
            .navigationTitle(
                note == nil
                    ? Text("addNote.action", bundle: .module)
                    : Text("editNote.action", bundle: .module)
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onClose()
                    } label: {
                        Text("Cancel", bundle: .module)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(bodyText)
                        onClose()
                    } label: {
                        Text("Save", bundle: .module)
                    }
                    .accessibilityHint(
                        String(localized: "Saves the note body to local message workflow state", bundle: .module)
                    )
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    private func deleteNote() {
        if let onDelete {
            onDelete()
        } else {
            onSave("")
        }
        onClose()
    }

    #if os(macOS)
    private var desktopBody: some View {
        BrevDialog(
            note == nil
                ? String(localized: "addNote.action", bundle: .module)
                : String(localized: "editNote.action", bundle: .module),
            subtitle: subjectText,
            systemImage: note == nil ? "note.text.badge.plus" : "note.text"
        ) {
            TextEditor(text: $bodyText)
                .brevTextArea(String(localized: "Note body", bundle: .module), minHeight: 180)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                onCancel: onClose,
                onConfirm: {
                    onSave(bodyText)
                    onClose()
                },
                leading: {
                    if note != nil {
                        BrevButton("Delete Note", style: .destructive, size: .compact, bundle: .module) {
                            deleteNote()
                        }
                        .accessibilityHint(String(localized: "Removes the local note from this message", bundle: .module))
                    }
                }
            )
        }
        .frame(minWidth: 380, idealWidth: 460, minHeight: 320, idealHeight: 360)
        .presentationDetents([.medium, .large])
    }
    #endif
}
