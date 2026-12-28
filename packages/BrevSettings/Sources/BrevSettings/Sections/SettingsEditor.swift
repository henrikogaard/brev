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

/// The frame around an editor that is left with Cancel or Save: a dialog on
/// macOS, a sheet with both in its bar on iPad and a page with the same bar on
/// iPhone. Open it with `settingsForm` and fill it with
/// ``SettingsEditorField``s; they fit all of them.
struct SettingsEditorFrame<Content: View>: View {
    let title: String
    /// What the item belongs to, shown under the title on macOS.
    var subtitle: String?
    let systemImage: String
    var width: CGFloat = 480
    /// Names what happens when it is not saving.
    var confirmTitle: String?
    /// Something the user has is lost by confirming.
    var isDestructive = false
    let canSave: Bool
    var isSaving = false
    /// Why the last save failed.
    var problem: String?
    /// Whether it is a page on a navigation stack, as `settingsForm` says.
    var isPushed = false
    let onCancel: () -> Void
    let onSave: () -> Void
    @ViewBuilder let content: Content
    #if os(iOS)
    @Environment(\.brevTheme) private var theme
    #endif

    private var saveTitle: String {
        confirmTitle
            ?? (isSaving ? String(localized: "Saving…", bundle: .module) : String(localized: "Save", bundle: .module))
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(title, subtitle: subtitle, systemImage: systemImage) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let problem { BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil) }
                content
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: saveTitle,
                isDestructive: isDestructive,
                canConfirm: canSave && !isSaving,
                onCancel: onCancel,
                onConfirm: onSave
            )
        }
        .brevDialogSize(width: width)
    }
    #else
    @ViewBuilder
    var body: some View {
        if isPushed {
            // Cancel takes the place of the back button, so nobody loses what
            // they wrote by swiping back.
            form.navigationBarBackButtonHidden()
        } else {
            NavigationStack { form }
        }
    }

    private var form: some View {
        Form {
            Group {
                if let problem {
                    Section {
                        BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                            .brevInlineStatusPlacement(.row)
                    }
                }
                content
            }
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .brevBarButton()
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saveTitle, action: onSave)
                    .disabled(!canSave || isSaving)
            }
        }
    }
    #endif
}

/// One heading in an editor, with the rows under it.
struct SettingsEditorField<Content: View>: View {
    let title: String
    let note: String?
    let isGroup: Bool
    let content: Content

    /// Creates a field from an already-localized heading.
    /// - Parameters:
    ///   - title: Names the control.
    ///   - note: One short line under the control, when it is not clear by itself.
    ///   - isGroup: Whether the field holds several rows with names of their own.
    ///   - content: The control, or several rows.
    init(_ title: String, note: String? = nil, isGroup: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.isGroup = isGroup
        self.content = content()
    }

    var body: some View {
        #if os(macOS)
        BrevFormField(title, note: note, isGroup: isGroup) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) { content }
        }
        #else
        Section {
            content
        } header: {
            Text(verbatim: title).brevGroupCaption()
        } footer: {
            if let note { Text(verbatim: note).brevGroupCaption() }
        }
        #endif
    }
}

/// A one-line field in an editor.
struct SettingsEditorTextField: View {
    @Environment(\.brevTheme) private var theme
    /// The field's name for VoiceOver.
    let label: String
    @Binding var text: String
    var prompt: String?
    /// Hides what is typed, for a password.
    var isSecure = false

    var body: some View {
        #if os(macOS)
        BrevTextField(label, text: $text, prompt: prompt, isSecure: isSecure)
        #else
        // The heading above names the field, so the field itself only holds an example.
        let example = Text(verbatim: prompt ?? "").foregroundStyle(theme.placeholderText.color)
        Group {
            if isSecure {
                SecureField(label, text: $text, prompt: example)
            } else {
                TextField(label, text: $text, prompt: example)
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .accessibilityLabel(Text(verbatim: label))
        #endif
    }
}

/// A text with several lines in an editor.
struct SettingsEditorTextArea: View {
    @Environment(\.brevTheme) private var theme
    /// The field's name for VoiceOver.
    let label: String
    @Binding var text: String
    var minHeight: CGFloat = 140

    var body: some View {
        TextEditor(text: $text)
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
        #if os(macOS)
            .brevTextArea(label, minHeight: minHeight)
        #else
            .scrollContentBackground(.hidden)
            .frame(minHeight: minHeight)
            .accessibilityLabel(Text(verbatim: label))
        #endif
    }
}

/// Adds one more row to a list in an editor.
struct SettingsEditorAddButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        BrevAddRowButton(title, action: action)
        #else
        Button(title, systemImage: "plus", action: action)
        #endif
    }
}

/// One entry of a list in an editor, such as a condition: a choice and what
/// belongs to it. They stand beside each other on macOS, where the choices of
/// all rows line up, and under each other on iPhone and iPad.
struct SettingsEditorEntry<Choice: View, Value: View>: View {
    @ViewBuilder let choice: Choice
    @ViewBuilder let value: Value

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 0) {
            choice
                .labelsHidden()
                .settingsEditorMenuInset()
            value
                .labelsHidden()
                .padding(.bottom, BrevSpacing.sm)
        }
        #else
        HStack(spacing: BrevSpacing.sm) {
            choice
                .labelsHidden()
                .frame(width: 170, alignment: .leading)
            value
        }
        #endif
    }
}

/// Text that belongs to a choice: what a condition looks for, or what an
/// action needs to know.
struct SettingsEditorValueField: View {
    @Environment(\.brevTheme) private var theme
    /// Says what to type, and names the field.
    let prompt: String
    @Binding var text: String

    var body: some View {
        #if os(iOS)
        TextField(prompt, text: $text, prompt: Text(verbatim: prompt).foregroundStyle(theme.placeholderText.color))
            .foregroundStyle(theme.textPrimary.color)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        BrevTextField(prompt, text: $text)
        #endif
    }
}

extension View {
    /// Lines a menu up with the text above and below it on iPhone and iPad,
    /// where a menu pads its own label.
    func settingsEditorMenuInset() -> some View {
        modifier(SettingsEditorMenuInset())
    }
}

private struct SettingsEditorMenuInset: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        #if os(iOS)
        content.padding(
            .leading, dynamicTypeSize.isAccessibilitySize ? -SettingsLayout.stackedMenuButtonInset : -BrevSpacing.md
        )
        #else
        content
        #endif
    }
}
