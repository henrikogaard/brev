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

/// Semantic treatment for compact inline status surfaces.
public enum BrevInlineStatusTone: Sendable, Hashable, CaseIterable {
    case info
    case success
    case warning
    case danger

    var symbolName: String {
        switch self {
        case .info:
            return "info.circle"
        case .success:
            return "checkmark.circle"
        case .warning:
            return "exclamationmark.triangle"
        case .danger:
            return "xmark.octagon"
        }
    }

    func color(in theme: BrevTheme) -> Color {
        switch self {
        case .info:
            return theme.info.color
        case .success:
            return theme.success.color
        case .warning:
            return theme.warning.color
        case .danger:
            return theme.danger.color
        }
    }

    /// The tint behind a message in a form. Information stays neutral, so only
    /// something that went right or wrong gets a colour.
    func formFill(in theme: BrevTheme) -> Color {
        switch self {
        case .info:
            return theme.textPrimary.color.opacity(0.06)
        case .success, .warning, .danger:
            return color(in: theme).opacity(theme.mode == .dark ? 0.18 : 0.10)
        }
    }
}

/// Where a ``BrevInlineStatus`` sits. The place decides its shape, so a message
/// never brings a toolbar's bar into the middle of a form.
public enum BrevInlineStatusPlacement: Sendable, Hashable {
    /// Under a toolbar or above a list, from edge to edge, with a hairline.
    case bar
    /// Between fields: a rounded tinted shape that lines up with them.
    case form
    /// Inside a list row that already has a surface: only the symbol and the text.
    case row
}

private struct BrevInlineStatusPlacementKey: EnvironmentKey {
    static let defaultValue = BrevInlineStatusPlacement.bar
}

public extension EnvironmentValues {
    /// The shape ``BrevInlineStatus`` takes here.
    var brevInlineStatusPlacement: BrevInlineStatusPlacement {
        get { self[BrevInlineStatusPlacementKey.self] }
        set { self[BrevInlineStatusPlacementKey.self] = newValue }
    }
}

public extension View {
    /// Tells every ``BrevInlineStatus`` inside where it sits. `BrevDialog` sets
    /// ``BrevInlineStatusPlacement/form`` for its content by itself.
    func brevInlineStatusPlacement(_ placement: BrevInlineStatusPlacement) -> some View {
        environment(\.brevInlineStatusPlacement, placement)
    }
}

/// The symbol before a message. Symbols differ in width, so in a form they share one and the texts line up.
struct BrevStatusSymbol: View {
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 26
    #else
    private let width: CGFloat = 20
    #endif

    let name: String
    let color: Color
    var isAligned = true

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(color)
            .frame(width: isAligned ? width : nil)
            .accessibilityHidden(true)
    }
}

/// Compact, theme-aware status banner for retryable or dismissible
/// states inside mail surfaces.
public struct BrevInlineStatus: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.brevInlineStatusPlacement) private var placement
    @Environment(\.colorSchemeContrast) private var contrast

    private let message: String
    private let tone: BrevInlineStatusTone
    private let actionTitle: String?
    private let onAction: (() -> Void)?
    private let onDismiss: (() -> Void)?
    private let lineLimit: Int?
    private let inset: Bool
    private let combinesInteractiveAccessibilityChildren = false

    public init(
        message: String,
        tone: BrevInlineStatusTone = .info,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil,
        lineLimit: Int? = 2,
        inset: Bool = false
    ) {
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.onDismiss = onDismiss
        self.lineLimit = lineLimit
        self.inset = inset
    }

    public var body: some View {
        Group {
            switch placement {
            case .bar: bar
            case .form: form
            case .row: stacked
            }
        }
        .accessibilityElement(children: combinesInteractiveAccessibilityChildren ? .combine : .contain)
    }

    // MARK: - Bar

    private var bar: some View {
        HStack(spacing: BrevSpacing.sm) {
            symbol

            Text(message)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: BrevSpacing.sm)

            actionButton
            dismissButton
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
        .background {
            if inset {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(theme.bgSecondary.color)
            } else {
                Rectangle().fill(theme.bgSecondary.color)
            }
        }
        .overlay(alignment: .bottom) {
            if !inset {
                Rectangle()
                    .fill(BrevSeparator.color(for: theme))
                    .frame(height: 0.5)
            }
        }
        .padding(.horizontal, inset ? BrevSpacing.sm : 0)
        .padding(.top, inset ? BrevSpacing.xxs : 0)
    }

    // MARK: - Form

    private var form: some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
        return stacked
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, 10)
            .background(shape.fill(tone.formFill(in: theme)))
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(tone.color(in: theme), lineWidth: 1)
                }
            }
    }

    /// The whole message, with its button after it, or under it when the message
    /// needs more than one line. A message in a form is read before the next
    /// step, so it is never cut short.
    private var stacked: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            symbol
            #if os(macOS)
            if let actionTitle, let onAction {
                let button = BrevButton(verbatim: actionTitle, style: .secondary, size: .compact, action: onAction)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
                        messageText
                        Spacer(minLength: 0)
                        button
                    }
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        messageText
                        button
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                messageText.frame(maxWidth: .infinity, alignment: .leading)
            }
            #else
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                messageText
                actionButton
                    .brevFont(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            dismissButton
        }
    }

    private var messageText: some View {
        Text(message)
            .brevFont(.callout)
            .foregroundStyle(theme.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Parts

    private var symbol: some View {
        BrevStatusSymbol(name: tone.symbolName, color: tone.color(in: theme), isAligned: placement == .form)
    }

    @ViewBuilder
    private var actionButton: some View {
        if let actionTitle,
           let onAction {
            #if os(iOS)
            Button(actionTitle, action: onAction)
                .buttonStyle(.borderless)
                .foregroundStyle(theme.accent.color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #else
            // The borderless style of macOS draws its title in the colour of plain text.
            Button(action: onAction) {
                Text(actionTitle)
                    .brevFont(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.accent.color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #endif
        }
    }

    @ViewBuilder
    private var dismissButton: some View {
        if let onDismiss {
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .accessibilityHidden(true)
                #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                #endif
            }
            .buttonStyle(.borderless)
            .foregroundStyle(theme.textTertiary.color)
            .accessibilityLabel(Text("Dismiss", bundle: .module))
        }
    }
}
