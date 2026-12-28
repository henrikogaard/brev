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
import Foundation
import SwiftUI

/// Visual variant of `BrevButton`.
public enum BrevButtonStyle: Sendable, Hashable {
    /// Filled accent button — main CTAs (e.g. Send).
    case primary
    /// Outline button — secondary actions (Cancel, Save Draft).
    case secondary
    /// Borderless tinted-text button — tertiary actions in toolbars.
    case tertiary
    /// Filled danger button — destructive confirmations.
    case destructive
}

/// How much room a `BrevButton` takes.
public enum BrevButtonSize: Sendable, Hashable {
    /// Dialogs, sheets and the reader's main actions.
    case regular
    /// Beside other controls in a row, at about the height of a popup button.
    /// Only `primary` is filled with a colour here; `destructive` is the
    /// standard shape outlined and labelled in the danger colour, so a pane with several
    /// buttons stays quiet (#405).
    case compact
}

/// Brev's primary button primitive.
///
/// Always pulls colors from the environment theme. Per ADR-0028
/// invariant 3, views must not introduce literal colors — this
/// component is the only sanctioned way to express "the button color"
/// in user-facing surfaces.
public struct BrevButton: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlSize) private var controlSize
    @ScaledMetric(relativeTo: .headline) private var scaledMinimumHeight: CGFloat = 44
    @State private var isHovered = false

    private enum Title {
        case localized(LocalizedStringKey, bundle: Bundle?)
        case verbatim(String)
    }

    private let title: Title
    private let style: BrevButtonStyle
    private let size: BrevButtonSize
    private let systemImage: String?
    private let keyHint: String?
    private let expands: Bool
    private let action: () -> Void

    /// Creates a button whose static title participates in String Catalog
    /// extraction and runtime localization.
    ///
    /// Pass the owning package's `Bundle.module` when the title is declared
    /// in a Swift package. The default keeps app-target call sites on the
    /// normal main-bundle lookup path. `systemImage` adds a leading symbol.
    public init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        style: BrevButtonStyle = .primary,
        size: BrevButtonSize = .regular,
        bundle: Bundle? = nil,
        expands: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = .localized(title, bundle: bundle)
        keyHint = nil
        self.style = style
        self.size = size
        self.systemImage = systemImage
        self.expands = expands
        self.action = action
    }

    /// Creates a button with runtime-generated text that must not be treated
    /// as a localization key (for example, an email address or provider name).
    /// `keyHint` shows the key that does the same on the keyboard; the caller
    /// still handles the key.
    public init(
        verbatim title: String,
        systemImage: String? = nil,
        keyHint: String? = nil,
        style: BrevButtonStyle = .primary,
        size: BrevButtonSize = .regular,
        expands: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = .verbatim(title)
        self.keyHint = keyHint
        self.style = style
        self.size = size
        self.systemImage = systemImage
        self.expands = expands
        self.action = action
    }

    /// Compatibility overload for existing pre-localized strings. New
    /// runtime-generated titles should use the labeled `verbatim:` form so
    /// callers make the non-localized intent explicit.
    @_disfavoredOverload
    public init(
        _ title: String,
        style: BrevButtonStyle = .primary,
        expands: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(verbatim: title, style: style, expands: expands, action: action)
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                switch title {
                case .localized(let title, let bundle):
                    Text(title, bundle: bundle)
                case .verbatim(let title):
                    Text(verbatim: title)
                }
                if let keyHint {
                    Text(verbatim: keyHint)
                        .brevFont(.caption)
                        .padding(.horizontal, BrevSpacing.xs)
                        .overlay(
                            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                                .strokeBorder(foreground.opacity(0.45), lineWidth: 1)
                        )
                        .padding(.leading, BrevSpacing.xxs)
                        .accessibilityHidden(true)
                }
            }
            .modifier(BrevButtonLabelFont(size: size))
            .multilineTextAlignment(.center)
            .padding(.horizontal, size == .compact ? BrevSpacing.md : BrevSpacing.lg)
            .padding(.vertical, size == .compact ? BrevSpacing.xxs : BrevSpacing.sm)
            // iOS keeps the 44 pt touch-target floor and grows with Dynamic Type;
            // macOS stays compact.
            .frame(maxWidth: expands ? .infinity : nil, minHeight: minimumHeight)
            .background(background)
            .foregroundStyle(foreground)
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
            .overlay(border)
            .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
        }
        .brevPlainButtonStyle(disabledOpacity: disabledOpacity)
        .onHover { isHovered = $0 && size == .compact }
    }

    /// macOS shows a filled button that cannot be pressed as a neutral shape. A
    /// faded colour with a faded label on it could not be read.
    private var showsNeutralFill: Bool {
        #if os(macOS)
        !isEnabled && (style == .primary || (style == .destructive && size == .regular))
        #else
        false
        #endif
    }

    @ViewBuilder
    private var background: some View {
        switch (style, size) {
        case _ where showsNeutralFill:
            theme.textPrimary.color.opacity(
                BrevStateOpacity.neutralFill(isHovered: false, increasedContrast: contrast == .increased)
            )
        case (.primary, _):
            theme.accent.color
        case (.destructive, .regular):
            theme.danger.color
        case (.secondary, .compact):
            // Translucent, so the button also stands out on a tinted row.
            theme.textPrimary.color.opacity(
                BrevStateOpacity.neutralFill(isHovered: isHovered && isEnabled, increasedContrast: contrast == .increased)
            )
        case (.destructive, .compact):
            // No resting fill: red text on grey is too faint in many themes.
            theme.danger.color.opacity(
                BrevStateOpacity.destructiveFill(isHovered: isHovered && isEnabled, increasedContrast: contrast == .increased)
            )
        case (.tertiary, .compact):
            // The main window's row hover, so a quiet button answers the pointer.
            theme.textPrimary.color.opacity(isHovered && isEnabled ? 0.08 : 0)
        case (.secondary, .regular), (.tertiary, .regular):
            Color.clear
        }
    }

    /// The plain style already dims a disabled label on macOS; fading the
    /// button as well made it too faint to read.
    private var disabledOpacity: Double {
        #if os(macOS)
        1
        #else
        0.5
        #endif
    }

    /// With Increase Contrast the pointer thickens the outline, because a
    /// stronger fill takes contrast from the label.
    private var outlineWidth: CGFloat {
        contrast == .increased && isHovered && isEnabled ? 2 : 1
    }

    private var minimumHeight: CGFloat {
        #if os(iOS)
        BrevHitTarget.resolved(scaled: scaledMinimumHeight)
        #else
        size == .compact ? 24 : controlSize == .large ? 36 : 32
        #endif
    }

    private var foreground: Color {
        if showsNeutralFill { return theme.textPrimary.color }
        switch (style, size) {
        case (.primary, _):
            return theme.onAccent.color
        case (.destructive, .regular):
            return theme.bgPrimary.color
        case (.destructive, .compact):
            return theme.danger.color
        case (.secondary, _):
            return theme.textPrimary.color
        case (.tertiary, .regular):
            return theme.accent.color
        case (.tertiary, .compact):
            return theme.semanticAccent.color
        }
    }

    @ViewBuilder
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
        switch (style, size) {
        case (.secondary, .regular):
            shape.strokeBorder(theme.controlBorder.color, lineWidth: 1)
        case (.secondary, .compact):
            if contrast == .increased {
                shape.strokeBorder(theme.controlBorder.color, lineWidth: outlineWidth)
            } else {
                shape.strokeBorder(theme.border.color.opacity(0.6), lineWidth: 0.5)
            }
        case (.destructive, .compact):
            shape.strokeBorder(theme.danger.color.opacity(contrast == .increased ? 1 : 0.5), lineWidth: outlineWidth)
        case (.primary, _), (.destructive, .regular), (.tertiary, _):
            EmptyView()
        }
    }
}

private struct BrevButtonLabelFont: ViewModifier {
    let size: BrevButtonSize

    func body(content: Content) -> some View {
        switch size {
        case .regular: content.brevFont(.headline)
        case .compact: content.brevFont(.body).fontWeight(.medium)
        }
    }
}

/// Gives a `Link` or `ShareLink` the shape of a regular primary ``BrevButton``,
/// for the few main actions that open something outside Brev.
public struct BrevPrimaryLinkStyle: ButtonStyle {
    /// Creates the style.
    public init() {}

    /// Draws the label on the theme's accent.
    public func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.brevTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            configuration.label
                .brevFont(.headline)
                .foregroundStyle(theme.onAccent.color)
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.vertical, BrevSpacing.sm)
            #if os(iOS)
                .frame(minHeight: 44)
            #else
                .frame(minHeight: 32)
            #endif
                .background(theme.accent.color, in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
                .opacity(isEnabled ? configuration.isPressed ? 0.8 : 1 : 0.5)
        }
    }
}

/// Gives a system control that draws its own button, such as `PhotosPicker` or
/// `ShareLink`, the shape of a compact secondary ``BrevButton``.
public struct BrevCompactButtonStyle: ButtonStyle {
    /// Creates the style.
    public init() {}

    /// Draws the label on a quiet neutral fill.
    public func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.brevTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovered = false
        let configuration: Configuration

        private var fill: Double {
            BrevStateOpacity.neutralFill(isHovered: isHovered && isEnabled, increasedContrast: contrast == .increased)
        }

        var body: some View {
            configuration.label
                .modifier(BrevButtonLabelFont(size: .compact))
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xxs)
            #if os(iOS)
                .frame(minHeight: 44)
            #else
                .frame(minHeight: 24)
            #endif
                .background(
                    theme.textPrimary.color.opacity(fill),
                    in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                )
                .contentShape(Rectangle())
                .opacity(isEnabled ? configuration.isPressed ? 0.7 : 1 : 0.5)
                .onHover { isHovered = $0 }
        }
    }
}
