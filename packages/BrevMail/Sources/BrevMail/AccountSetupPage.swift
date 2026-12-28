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

/// The mark on top of an account setup step.
enum AccountSetupMark: Equatable {
    case mail
    case google
    case microsoft
}

/// The frame every step of adding or repairing a mail account uses, so the
/// provider list, the address, the password and the server details read as one
/// flow: a mark, a title and one line on top, the fields, one full-width main
/// button, and the way out at the bottom.
///
/// macOS draws Back and Cancel in the last row. iOS leaves both to the
/// navigation bar.
struct AccountSetupPage<Content: View, Actions: View, Notes: View>: View {
    @Environment(\.brevTheme) private var theme

    /// A step that can outgrow the window keeps its main button in view.
    enum Length {
        case short
        case long
    }

    let mark: AccountSetupMark?
    let title: String
    let detail: String?
    let length: Length
    /// Goes to the step before this one. `nil` on the first step.
    let back: (() -> Void)?
    /// Closes the whole setup. `nil` on the last step, where nothing is left to undo.
    let cancel: (() -> Void)?
    let content: Content
    let actions: Actions
    let notes: Notes

    /// Creates a step.
    /// - Parameters:
    ///   - mark: `nil` leaves the mark out, for a long form.
    ///   - title: Already-localized name of the step.
    ///   - detail: One line under the title, for example the address.
    ///   - length: Whether the step scrolls with its main button pinned.
    ///   - back: Goes to the step before this one.
    ///   - cancel: Closes the whole setup. `nil` when the main button does.
    ///   - content: The fields.
    ///   - actions: The latest message and the main button.
    ///   - notes: Quiet links and one privacy line under the main button.
    init(
        mark: AccountSetupMark?,
        title: String,
        detail: String? = nil,
        length: Length = .short,
        back: (() -> Void)? = nil,
        cancel: (() -> Void)?,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions,
        @ViewBuilder notes: () -> Notes
    ) {
        self.mark = mark
        self.title = title
        self.detail = detail
        self.length = length
        self.back = back
        self.cancel = cancel
        self.content = content()
        self.actions = actions()
        self.notes = notes()
    }

    var body: some View {
        layout
            .controlSize(.large)
            .brevInlineStatusPlacement(.form)
            .background(theme.bgPrimary.color.ignoresSafeArea())
    }

    @ViewBuilder
    private var layout: some View {
        #if os(macOS)
        switch length {
        case .short:
            VStack(spacing: BrevSpacing.xl) {
                header
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    content
                    actions
                }
                notes
                exits
            }
            .padding(.horizontal, BrevSpacing.xxl)
            .padding(.top, BrevSpacing.xxl)
            .padding(.bottom, BrevSpacing.xl)
            .frame(width: AccountSetupLayout.width)
        case .long:
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: BrevSpacing.xl) {
                        header
                        content
                        notes
                    }
                    // A fixed width keeps the fields in line with the button
                    // under them when the scroller takes room of its own.
                    .frame(width: AccountSetupLayout.width - 2 * BrevSpacing.xxl)
                    .padding(.vertical, BrevSpacing.xl)
                    .padding(.leading, BrevSpacing.xxl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // As tall as the form, up to what a small laptop screen shows.
                .frame(maxHeight: AccountSetupLayout.longFormMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                BrevDivider()
                VStack(spacing: BrevSpacing.md) {
                    actions
                    exits
                }
                .padding(.horizontal, BrevSpacing.xxl)
                .padding(.top, BrevSpacing.lg)
                .padding(.bottom, BrevSpacing.lg)
            }
            .frame(width: AccountSetupLayout.width)
        }
        #else
        ScrollView {
            VStack(spacing: BrevSpacing.xl) {
                header
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    content
                    if length == .short { actions }
                }
                notes
            }
            .frame(maxWidth: AccountSetupLayout.width)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, BrevSpacing.xl)
            .padding(.top, BrevSpacing.sm)
            .padding(.bottom, BrevSpacing.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if length == .long {
                VStack(spacing: 0) {
                    BrevDivider()
                    VStack(spacing: BrevSpacing.sm) { actions }
                        .frame(maxWidth: AccountSetupLayout.width)
                        .padding(.horizontal, BrevSpacing.xl)
                        .padding(.vertical, BrevSpacing.md)
                }
                .frame(maxWidth: .infinity)
                .background(theme.bgPrimary.color.ignoresSafeArea())
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if back == nil, let cancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: cancel)
                        .brevBarButton()
                }
            }
        }
        #endif
    }

    private var header: some View {
        VStack(spacing: BrevSpacing.lg) {
            if let mark {
                AccountSetupMarkTile(mark: mark)
            }
            VStack(spacing: BrevSpacing.sm) {
                Text(verbatim: title)
                    .brevFont(mark == nil ? .title : .largeTitle)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(verbatim: detail)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    #if os(macOS)
    @ViewBuilder
    private var exits: some View {
        if let cancel {
            HStack {
                if let back {
                    AccountSetupLink(String(localized: "Back", bundle: .module), action: back)
                }
                Spacer(minLength: BrevSpacing.lg)
                AccountSetupLink(String(localized: "Cancel", bundle: .module), action: cancel)
                    .keyboardShortcut(.cancelAction)
                if back == nil {
                    // Alone in its row, Cancel sits in the middle as in the provider list.
                    Spacer(minLength: BrevSpacing.lg)
                }
            }
        }
    }
    #endif
}

/// Measures the setup steps share with the provider list.
enum AccountSetupLayout {
    /// The provider list has the same width, so moving between steps only
    /// changes the height.
    static let width: CGFloat = 440
    static let longFormMaxHeight: CGFloat = 520
}

/// The rounded tile with the kind of account being added.
struct AccountSetupMarkTile: View {
    @Environment(\.brevTheme) private var theme
    let mark: AccountSetupMark

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Group {
            switch mark {
            case .mail:
                Image(systemName: "envelope")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(theme.textPrimary.color)
            case .google:
                Image("GoogleMark", bundle: .module).resizable().scaledToFit()
            case .microsoft:
                Image("MicrosoftMark", bundle: .module).resizable().scaledToFit()
            }
        }
        .frame(width: 32, height: 32)
        .frame(width: 64, height: 64)
        .background(shape.fill(theme.bgSecondary.color))
        .overlay { shape.strokeBorder(theme.border.color, lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

/// One labelled field in account setup. macOS uses the dialogs' own field.
struct AccountSetupField: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let prompt: String
    private let isSecure: Bool
    @Binding private var text: String

    /// Creates a field.
    /// - Parameters:
    ///   - title: Already-localized name, shown above the field.
    ///   - text: What is typed.
    ///   - prompt: What the empty field shows.
    ///   - isSecure: Hides what is typed.
    init(_ title: String, text: Binding<String>, prompt: String, isSecure: Bool = false) {
        self.title = title
        self.prompt = prompt
        self.isSecure = isSecure
        _text = text
    }

    var body: some View {
        #if os(macOS)
        BrevFormField(title) {
            BrevTextField(title, text: $text, prompt: prompt, isSecure: isSecure)
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            AccountSetupFieldLabel(title: title)
            field
                .textFieldStyle(.plain)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.md)
                .frame(minHeight: 48)
                .accountSetupFieldSurface(theme: theme)
        }
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var field: some View {
        let prompt = Text(verbatim: prompt).foregroundStyle(theme.placeholderText.color)
        if isSecure {
            SecureField(title, text: $text, prompt: prompt)
        } else {
            TextField(title, text: $text, prompt: prompt)
        }
    }
    #endif
}

/// The name above a field on iOS. The field carries the same name for
/// VoiceOver, so the visible one is not read a second time.
struct AccountSetupFieldLabel: View {
    @Environment(\.brevTheme) private var theme
    let title: String

    var body: some View {
        Text(verbatim: title)
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            .accessibilityHidden(true)
    }
}

/// A choice shown as a field: its name above and the chosen option in a menu.
struct AccountSetupMenuField<Value: Hashable, Options: View>: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    @Binding private var selection: Value
    private let options: Options

    /// Creates a menu field from an already-localized name.
    init(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.options = options()
    }

    var body: some View {
        #if os(macOS)
        BrevFormField(title) {
            picker
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            AccountSetupFieldLabel(title: title)
            HStack(spacing: 0) {
                picker
                    .tint(theme.textPrimary.color)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 48)
            .accountSetupFieldSurface(theme: theme)
        }
        #endif
    }

    private var picker: some View {
        Picker(title, selection: $selection) { options }
            .pickerStyle(.menu)
            .labelsHidden()
    }
}

/// A quiet text button under the main one.
struct AccountSetupLink: View {
    @Environment(\.brevTheme) private var theme
    private let title: String
    private let action: () -> Void

    /// Creates a link from an already-localized title.
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .brevFont(.body)
                .foregroundStyle(theme.accent.color)
                .accountSetupTouchTarget()
        }
        .brevPlainButtonStyle(disabledOpacity: 0.5)
    }
}

/// The privacy line of a step.
struct AccountSetupNote: View {
    @Environment(\.brevTheme) private var theme
    private let text: String
    private let systemImage: String?

    /// Creates a note from an already-localized text.
    init(_ text: String, systemImage: String? = nil) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .brevFont(.footnote)
        .foregroundStyle(theme.textSecondary.color)
        .multilineTextAlignment(.center)
    }
}

extension View {
    /// Gives a text button the 44 pt target iOS asks for.
    @ViewBuilder
    func accountSetupTouchTarget() -> some View {
        #if os(iOS)
        frame(minHeight: 44)
            .contentShape(Rectangle())
        #else
        contentShape(Rectangle())
        #endif
    }

    #if os(iOS)
    func accountSetupFieldSurface(theme: BrevTheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
        return background(shape.fill(theme.bgSecondary.color))
            .overlay { shape.strokeBorder(theme.border.color, lineWidth: 1) }
    }
    #endif
}
