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
    /// Filled with the accent: the one thing a page or dialog is there for (Send, Save).
    case primary
    /// A neutral fill: everything else that is pressed (Cancel, Try Again).
    case secondary
    /// Only the title, in the accent, for an action that should stay in the background.
    case tertiary
    /// Filled with the danger colour in a confirmation. In a row it is a neutral button with a red title.
    case destructive
}

/// How much room a `BrevButton` takes.
public enum BrevButtonSize: Sendable, Hashable {
    /// Dialogs, sheets and the main action of a page.
    case regular
    /// Beside other controls in a row, as tall as a pop-up button.
    case compact
}

/// Brev's push button.
///
/// It has the shape, the height and the quiet fill of the system's own buttons, in the colours of the theme.
/// Views never draw a button's fill, outline or shape themselves. A `Link`, a `ShareLink` or a picker that
/// brings its own button gets the same look with ``BrevPushButtonStyle``.
public struct BrevButton: View {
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
            HStack(spacing: 5) {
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
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(BrevPushButtonStyle(style, size: size, expands: expands))
    }
}

/// The look of ``BrevButton`` for a control that draws its own button, such as `Link`, `ShareLink` or `PhotosPicker`.
///
/// Sizes, shapes and fills follow the system's own push buttons: a capsule on macOS 26 and iOS 26, a rounded
/// rectangle on earlier systems and in rows on the Mac. Nothing has an outline until Increase Contrast asks for one.
public struct BrevPushButtonStyle: ButtonStyle {
    private let style: BrevButtonStyle
    private let size: BrevButtonSize
    private let expands: Bool

    /// Creates the look.
    /// - Parameters:
    ///   - style: What the button is for.
    ///   - size: How much room it takes.
    ///   - expands: Fills the width it is offered.
    public init(_ style: BrevButtonStyle = .primary, size: BrevButtonSize = .regular, expands: Bool = false) {
        self.style = style
        self.size = size
        self.expands = expands
    }

    /// Draws the label on the button's fill.
    public func makeBody(configuration: Configuration) -> some View {
        BrevPushButtonFace(configuration: configuration, style: style, size: size, expands: expands)
    }
}

/// The measures of the system's push buttons.
struct BrevPushButtonMetrics {
    let height: CGFloat
    let padding: CGFloat
    let cornerRadius: CGFloat

    init(size: BrevButtonSize, controlSize: ControlSize, expands: Bool) {
        #if os(iOS)
        switch size {
        case .regular:
            (height, padding, cornerRadius) = (expands ? 50 : 44, 20, Self.capsule(orElse: BrevRadius.lg))
        case .compact:
            (height, padding, cornerRadius) = (34, 14, BrevRadius.pill)
        }
        #else
        switch size {
        case .regular where controlSize == .large || controlSize == .extraLarge:
            (height, padding, cornerRadius) = (36, 18, Self.capsule(orElse: BrevRadius.md))
        case .regular:
            (height, padding, cornerRadius) = (28, 14, Self.capsule(orElse: 7))
        case .compact:
            (height, padding, cornerRadius) = (24, BrevSpacing.md, 6)
        }
        #endif
    }

    private static func capsule(orElse radius: CGFloat) -> CGFloat {
        if #available(macOS 26, iOS 26, *) { BrevRadius.pill } else { radius }
    }
}

private struct BrevPushButtonFace: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlSize) private var controlSize
    /// Grows with the text size on iOS.
    @ScaledMetric(relativeTo: .headline) private var scale: CGFloat = 1
    @State private var isHovered = false

    let configuration: ButtonStyleConfiguration
    let style: BrevButtonStyle
    let size: BrevButtonSize
    let expands: Bool

    var body: some View {
        let metrics = BrevPushButtonMetrics(size: size, controlSize: controlSize, expands: expands)
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
        configuration.label
            .modifier(BrevButtonLabelFont(size: size))
            .multilineTextAlignment(.center)
            .foregroundStyle(ink)
            .padding(.horizontal, metrics.padding)
            .padding(.vertical, BrevSpacing.xs)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: metrics.height * max(1, scale))
            .background(fill, in: shape)
            .overlay {
                if let outline {
                    shape.strokeBorder(outline, lineWidth: isActive ? 2 : 1)
                }
            }
            .contentShape(shape)
        #if os(iOS)
            // The button stays as small as it looks. Only the area that answers a finger is larger.
            .frame(minHeight: BrevHitTarget.minimum)
            .contentShape(Rectangle())
        #endif
            // Everything else shows its state with its own colours. This setting asks for a fade that keeps the label readable.
            .opacity(isContrastIncreased && !isEnabled ? BrevStateOpacity.disabled(increasedContrast: true) : 1)
            .onHover { isHovered = $0 }
    }

    private var isContrastIncreased: Bool { contrast == .increased }

    /// Under the pointer or pressed.
    private var isActive: Bool { isEnabled && (isHovered || configuration.isPressed) }

    /// The colour the button is filled with and the one of its title, for the main action and a deletion. One that
    /// cannot be used yet is as grey as any other button, so the colour only appears when there is something to press.
    private var solid: (fill: BrevColor, title: BrevColor)? {
        guard isEnabled || isContrastIncreased else { return nil }
        return switch (style, size) {
        case (.primary, _): (theme.accent, theme.onAccent)
        case (.destructive, .regular): (theme.dangerFill, theme.titleOnDangerFill)
        case (.secondary, _), (.tertiary, _), (.destructive, .compact): nil
        }
    }

    private var fill: Color {
        if let solid {
            return (configuration.isPressed ? theme.pressedFill(solid.fill, under: solid.title) : solid.fill).color
        }
        if style == .tertiary, !isActive { return .clear }
        return theme.neutralFill(
            !isEnabled ? .disabled : configuration.isPressed ? .pressed : isHovered ? .hovered : .normal,
            increasedContrast: isContrastIncreased
        )
    }

    private var ink: Color {
        if let solid { return solid.title.color }
        guard isEnabled || isContrastIncreased else {
            return theme.textPrimary.color.opacity(BrevStateOpacity.disabled(increasedContrast: false))
        }
        return switch style {
        case .primary, .secondary: theme.textOnNeutralFill.color
        case .tertiary: theme.semanticAccent.color
        case .destructive: theme.dangerOnNeutralFill.color
        }
    }

    /// Increase Contrast asks for an edge you can see. Without it the fill is enough, as on the system's buttons.
    private var outline: Color? {
        guard isContrastIncreased, solid == nil, style != .tertiary else { return nil }
        return (style == .destructive ? theme.danger : theme.controlBorder).color
    }
}

private struct BrevButtonLabelFont: ViewModifier {
    let size: BrevButtonSize

    func body(content: Content) -> some View {
        #if os(iOS)
        switch size {
        case .regular: content.brevFont(.headline)
        case .compact: content.brevFont(.subheadline).fontWeight(.medium)
        }
        #else
        content.brevFont(.body).fontWeight(.medium)
        #endif
    }
}
