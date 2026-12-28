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

/// Input passed into `ComposeLinkSheet` from the compose toolbar.
///
/// Pre-fill is derived from the current selection in the text view: if text is
/// selected and an existing `.link` attribute is present, both fields are
/// pre-populated; if only text is selected, the display text is pre-filled.
struct ComposeLinkSheetInput: Identifiable {
    /// Unique instance ID so `sheet(item:)` can distinguish successive presentations.
    let id = UUID()
    /// Text to pre-fill in the URL field; empty means the field starts blank.
    var urlString: String
    /// Text to pre-fill in the display-text field; empty means use the URL as display text.
    var displayText: String
    /// Whether a link already exists at the selection (enabling the Remove button).
    var hasExistingLink: Bool
}

/// The sheet presented when the user clicks the "Insert Link" toolbar button.
///
/// Validates the URL via `ComposeLinkPolicy.normalizedURL(from:)` and calls
/// `onConfirm` with the normalized URL and display text, or `onRemove` when the
/// user wants to clear an existing link.
struct ComposeLinkSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let input: ComposeLinkSheetInput
    /// Called with a valid URL and display text on confirm.
    let onConfirm: (URL, String) -> Void
    /// Called when the user removes an existing link.
    let onRemove: () -> Void

    @State private var urlString: String
    @State private var displayText: String
    @State private var validationError: String?

    init(
        input: ComposeLinkSheetInput,
        onConfirm: @escaping (URL, String) -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.input = input
        self.onConfirm = onConfirm
        self.onRemove = onRemove
        _urlString = State(initialValue: input.urlString)
        _displayText = State(initialValue: input.displayText)
    }

    var body: some View {
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    #if os(iOS)
    private func example(_ text: String) -> Text {
        Text(verbatim: text).foregroundStyle(theme.placeholderText.color)
    }

    /// iOS: a standard form sheet with Cancel / Insert in the navigation bar.
    private var nativeBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(addressPrompt, text: $urlString, prompt: example(addressPrompt))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .url)
                        .onSubmit { focusedField = .displayText }
                        .accessibilityLabel(Text("Address", bundle: .module))
                } header: {
                    Text("Address", bundle: .module).brevGroupCaption()
                } footer: {
                    if let validationError {
                        Text(validationError)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.danger.color)
                    }
                }
                .brevSheetRow()

                Section {
                    TextField(urlString, text: $displayText, prompt: example(urlString))
                        .submitLabel(.done)
                        .focused($focusedField, equals: .displayText)
                        .onSubmit { attemptConfirm() }
                        .accessibilityLabel(Text("Text", bundle: .module))
                } header: {
                    Text("Text", bundle: .module).brevGroupCaption()
                } footer: {
                    Text(textNote).brevGroupCaption()
                }
                .brevSheetRow()

                if input.hasExistingLink {
                    Section {
                        Button(role: .destructive) {
                            onRemove()
                            dismiss()
                        } label: {
                            Text("Remove Link", bundle: .module)
                                .foregroundStyle(theme.danger.color)
                        }
                    }
                    .brevSheetRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.bgPrimary.color)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel", bundle: .module)
                    }
                    .brevBarButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        attemptConfirm()
                    } label: {
                        Text(confirmTitle)
                    }
                    .disabled(urlString.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focusedField = .url }
    }

    private enum LinkField: Hashable {
        case url
        case displayText
    }

    @FocusState private var focusedField: LinkField?
    #endif

    #if os(macOS)
    private var desktopBody: some View {
        BrevDialog(
            title,
            systemImage: "link"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                BrevFormField(String(localized: "Address", bundle: .module), problem: validationError) {
                    BrevTextField(
                        String(localized: "Address", bundle: .module),
                        text: $urlString,
                        prompt: addressPrompt
                    )
                }
                BrevFormField(String(localized: "Text", bundle: .module), note: textNote) {
                    BrevTextField(
                        String(localized: "Text", bundle: .module),
                        text: $displayText,
                        prompt: urlString
                    )
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: confirmTitle,
                canConfirm: !urlString.trimmingCharacters(in: .whitespaces).isEmpty,
                onCancel: { dismiss() },
                onConfirm: attemptConfirm
            ) {
                if input.hasExistingLink {
                    BrevButton("Remove Link", style: .secondary, size: .compact, bundle: .module) {
                        onRemove()
                        dismiss()
                    }
                }
            }
        }
        .brevDialogSize(width: 440)
    }
    #endif

    private var title: String {
        input.hasExistingLink
            ? String(localized: "Edit Link", bundle: .module)
            : String(localized: "Insert Link", bundle: .module)
    }

    private var confirmTitle: String {
        input.hasExistingLink
            ? String(localized: "Save", bundle: .module)
            : String(localized: "Insert", bundle: .module)
    }

    private var addressPrompt: String {
        String(localized: "example.com or name@example.com", bundle: .module)
    }

    private var textNote: String {
        String(localized: "Leave this empty to show the address itself.", bundle: .module)
    }

    private func attemptConfirm() {
        let raw = urlString.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else {
            validationError = String(localized: "Enter an address.", bundle: .module)
            return
        }
        guard let url = ComposeLinkPolicy.normalizedURL(from: raw) else {
            validationError = String(
                localized: "Enter a web address that starts with https:// or http://, or an email address.",
                bundle: .module
            )
            return
        }
        validationError = nil
        onConfirm(url, displayText)
        dismiss()
    }
}
