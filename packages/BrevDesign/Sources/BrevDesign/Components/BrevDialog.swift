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

import BrevThemes
import SwiftUI

#if os(macOS)
/// The one frame every Mac dialog and utility window uses: a symbol and a title
/// on top, scrolling content, and the buttons at the bottom trailing edge.
///
/// A dialog with buttons is left through Cancel. A dialog that is only read has
/// no buttons and shows a round close button in the header instead, so there is
/// always exactly one way out besides the window's own controls.
///
/// iOS presents the same tasks as native form sheets, so this type is macOS
/// only.
public struct BrevDialog<Content: View, Footer: View>: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let subtitle: String?
    private let systemImage: String
    private let scrolls: Bool
    private let onClose: (() -> Void)?
    private let content: Content
    private let footer: Footer?

    /// Creates a dialog with buttons.
    /// - Parameters:
    ///   - title: Already-localized title.
    ///   - subtitle: What the dialog is about, for example the message subject.
    ///   - systemImage: SF Symbol shown before the title.
    ///   - scrolls: Pass `false` for content that scrolls itself or sets its own
    ///     margins, such as a list.
    ///   - content: The dialog's body. Scrolling content gets the standard margins.
    ///   - footer: The buttons, usually a ``BrevDialogActions``.
    public init(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String,
        scrolls: Bool = true,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.scrolls = scrolls
        onClose = nil
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            BrevDivider()
            Group {
                if scrolls {
                    ScrollView {
                        content
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(BrevSpacing.lg)
                    }
                } else {
                    content
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .brevInlineStatusPlacement(.form)
            .datePickerStyle(.compact)
            if let footer {
                BrevDivider()
                footer
                    .padding(.horizontal, BrevSpacing.lg)
                    .padding(.vertical, BrevSpacing.md)
            }
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }

    private var header: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent.color)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(subtitle)
                }
            }
            Spacer(minLength: BrevSpacing.sm)
            if let onClose {
                BrevIconButton(
                    systemName: "xmark.circle.fill",
                    accessibilityLabel: "Close",
                    bundle: .module,
                    iconSize: 18,
                    action: onClose
                )
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.md)
    }
}

public extension BrevDialog where Footer == EmptyView {
    /// Creates a dialog without buttons, for content that is only read or where
    /// choosing a row finishes the task.
    /// - Parameters:
    ///   - title: Already-localized title.
    ///   - subtitle: What the dialog is about, for example the message subject.
    ///   - systemImage: SF Symbol shown before the title.
    ///   - scrolls: Pass `false` for content that scrolls itself or sets its own
    ///     margins, such as a list.
    ///   - onClose: Runs for the close button and Escape.
    ///   - content: The dialog's body. Scrolling content gets the standard margins.
    init(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String,
        scrolls: Bool = true,
        onClose: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.scrolls = scrolls
        self.onClose = onClose
        self.content = content()
        footer = nil
    }
}

public extension View {
    /// Sizes a ``BrevDialog`` whose content scrolls: a set width, and as tall as
    /// the content needs. Content that would not fit a small screen scrolls.
    /// - Parameters:
    ///   - width: The dialog's width.
    ///   - maxHeight: Where the dialog stops growing.
    func brevDialogSize(width: CGFloat, maxHeight: CGFloat = 640) -> some View {
        frame(width: width).frame(maxHeight: maxHeight)
    }
}

/// A dialog's button row: anything extra on the leading side, then Cancel and
/// the main action together on the trailing side.
public struct BrevDialogActions<Leading: View>: View {
    private let cancelTitle: String?
    private let confirmTitle: String
    private let isDestructive: Bool
    private let canConfirm: Bool
    private let canCancel: Bool
    private let onCancel: () -> Void
    private let onConfirm: () -> Void
    private let leading: Leading

    /// Creates the button row from already-localized titles.
    /// - Parameters:
    ///   - cancelTitle: Pass `nil` when there is nothing to cancel.
    ///   - confirmTitle: Names what happens, for example “Create Task”.
    ///   - isDestructive: Fills the main button with the danger role.
    ///   - canConfirm: Whether the main button can be pressed.
    ///   - canCancel: Whether Cancel can be pressed, false while saving.
    ///   - onCancel: Runs for Cancel and Escape.
    ///   - onConfirm: Runs for the main button and Return.
    ///   - leading: Extra controls, such as Remove or Share.
    public init(
        cancelTitle: String?,
        confirmTitle: String,
        isDestructive: Bool = false,
        canConfirm: Bool = true,
        canCancel: Bool = true,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading
    ) {
        self.cancelTitle = cancelTitle
        self.confirmTitle = confirmTitle
        self.isDestructive = isDestructive
        self.canConfirm = canConfirm
        self.canCancel = canCancel
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.leading = leading()
    }

    public var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            leading
            Spacer(minLength: BrevSpacing.sm)
            if let cancelTitle {
                BrevButton(verbatim: cancelTitle, style: .secondary, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!canCancel)
            }
            BrevButton(
                verbatim: confirmTitle,
                style: isDestructive ? .destructive : .primary,
                action: onConfirm
            )
            .keyboardShortcut(.defaultAction)
            .disabled(!canConfirm)
        }
    }
}

public extension BrevDialogActions where Leading == EmptyView {
    /// Creates a button row without extra leading controls.
    init(
        cancelTitle: String?,
        confirmTitle: String,
        isDestructive: Bool = false,
        canConfirm: Bool = true,
        canCancel: Bool = true,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.init(
            cancelTitle: cancelTitle,
            confirmTitle: confirmTitle,
            isDestructive: isDestructive,
            canConfirm: canConfirm,
            canCancel: canCancel,
            onCancel: onCancel,
            onConfirm: onConfirm,
            leading: { EmptyView() }
        )
    }
}

/// One labelled field in a Mac dialog: a small heading with the control under
/// it, both starting at the same leading edge.
///
/// The control keeps its own accessibility label. The visible heading is hidden
/// from VoiceOver, so it is not read twice.
public struct BrevFormField<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let note: String?
    private let problem: String?
    private let content: Content

    /// Creates a field from an already-localized heading.
    /// - Parameters:
    ///   - title: Names the control.
    ///   - note: One short line under the control that explains it.
    ///   - problem: What is wrong with the value. Replaces the note, so the
    ///     field that needs a change is the one that says so.
    ///   - content: The control.
    public init(
        _ title: String,
        note: String? = nil,
        problem: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.note = note
        self.problem = problem
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text(verbatim: title)
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            content
            if let line = problem ?? note {
                Text(verbatim: line)
                    .brevFont(.caption)
                    .foregroundStyle((problem == nil ? theme.textSecondary : theme.danger).color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One entry in an editable list inside a dialog: the entry's own controls and
/// a remove button at the trailing edge.
public struct BrevRemovableRow<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    private let removeLabel: String
    private let onRemove: () -> Void
    private let content: Content

    /// Creates a row.
    /// - Parameters:
    ///   - removeLabel: Already-localized name of the remove button, for example
    ///     “Remove reminder”.
    ///   - onRemove: Runs when the remove button is pressed.
    ///   - content: The entry.
    public init(removeLabel: String, onRemove: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.removeLabel = removeLabel
        self.onRemove = onRemove
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(removeLabel)
            .accessibilityLabel(Text(verbatim: removeLabel))
        }
    }
}

/// Adds one more entry to an editable list inside a dialog.
public struct BrevAddRowButton: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let action: () -> Void

    /// Creates the button from an already-localized title, for example “Add email”.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: "plus.circle")
            }
            .brevFont(.body)
            .foregroundStyle(theme.accent.color)
            .contentShape(Rectangle())
        }
        .brevPlainButtonStyle(disabledOpacity: 0.5)
    }
}

/// A one-line text field in a dialog. The placeholder is always dimmer than
/// typed text, so an empty field never looks filled in.
public struct BrevTextField: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    private let title: String
    private let prompt: String
    private let isSecure: Bool
    @Binding private var text: String

    /// Creates a field from already-localized text.
    /// - Parameters:
    ///   - title: The field's name for VoiceOver, and its placeholder unless
    ///     `prompt` is set.
    ///   - text: What is typed.
    ///   - prompt: A placeholder that differs from the name.
    ///   - isSecure: Hides what is typed, for passwords and tokens.
    public init(_ title: String, text: Binding<String>, prompt: String? = nil, isSecure: Bool = false) {
        self.title = title
        self.prompt = prompt ?? title
        self.isSecure = isSecure
        _text = text
    }

    public var body: some View {
        field
            .foregroundStyle(isEnabled ? theme.textPrimary.color : theme.textSecondary.color)
            .brevTextField()
    }

    @ViewBuilder
    private var field: some View {
        let prompt = Text(verbatim: prompt).foregroundStyle(theme.placeholderText.color)
        if isSecure {
            SecureField(title, text: $text, prompt: prompt)
        } else {
            TextField(title, text: $text, prompt: prompt)
        }
    }
}

public extension View {
    /// Gives a one-line text field in a dialog the theme's field surface, a
    /// visible edge and a focus ring in the theme's accent. Prefer
    /// ``BrevTextField``, which dims its placeholder too.
    func brevTextField() -> some View {
        textFieldStyle(.plain).modifier(BrevFieldSurfaceModifier(minHeight: nil))
    }

    /// Gives a multi-line text editor in a dialog the same surface as
    /// ``brevTextField()``, with room around the text.
    /// - Parameters:
    ///   - label: Already-localized name for VoiceOver.
    ///   - minHeight: Height at rest. The editor grows with the dialog.
    func brevTextArea(_ label: String, minHeight: CGFloat = 96) -> some View {
        scrollContentBackground(.hidden)
            // With a mouse connected, the Mac draws an empty track inside the border.
            .scrollIndicators(.never)
            .modifier(BrevFieldSurfaceModifier(minHeight: minHeight))
            .accessibilityLabel(Text(verbatim: label))
    }

    /// Keeps a menu in a dialog as wide as its text. A text that is too long for
    /// the dialog is shortened, and never pushes the dialog wider.
    func brevFittedWidth() -> some View {
        ViewThatFits(in: .horizontal) {
            fixedSize()
            self
        }
    }
}

private struct BrevFieldSurfaceModifier: ViewModifier {
    @Environment(\.brevTheme) private var theme
    @Environment(\.controlSize) private var controlSize
    @FocusState private var isFocused: Bool
    /// Set for an editor with several lines.
    let minHeight: CGFloat?

    /// Large controls get a field as tall as the main button beside or under it.
    private var isRoomy: Bool { minHeight == nil && controlSize == .large }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
        content
            .brevFont(.body)
            .focused($isFocused)
            .frame(minHeight: minHeight)
            .padding(.horizontal, isRoomy ? 10 : minHeight == nil ? BrevSpacing.sm : BrevSpacing.xs)
            .padding(.vertical, isRoomy ? 10 : minHeight == nil ? 6 : BrevSpacing.xs)
            .background(shape.fill(theme.bgSecondary.color))
            .overlay {
                shape.strokeBorder(
                    isFocused ? theme.accent.color : theme.controlBorder.color,
                    lineWidth: isFocused ? 2 : 1
                )
                .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture { isFocused = true }
    }
}
#endif
