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

/// What a message is about. It decides the symbol and its colour, never the colour of the surface.
public enum BrevInlineStatusTone: Sendable, Hashable, CaseIterable {
    case info
    case success
    case warning
    case danger

    var symbolName: String {
        switch self {
        case .info:
            return "info.circle.fill"
        case .success:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .danger:
            return "exclamationmark.circle.fill"
        }
    }

    /// The clear red, yellow and green people know from the system. A theme's own status colours are made for
    /// text, and in several themes they are close to it.
    func symbolColor(in theme: BrevTheme) -> Color {
        switch self {
        case .info:
            return theme.textSecondary.color
        case .success:
            return theme.categoryColor(.green).color
        case .warning:
            return theme.categoryColor(theme.mode == .dark ? .yellow : .orange).color
        case .danger:
            return theme.categoryColor(.red).color
        }
    }
}

/// Where a ``BrevInlineStatus`` sits. The place decides its shape, so a message
/// never brings a toolbar's bar into the middle of a form.
public enum BrevInlineStatusPlacement: Sendable, Hashable {
    /// Under a toolbar or above a list, from edge to edge, with a hairline.
    case bar
    /// Between fields or on a page: a quiet group that lines up with them.
    case form
    /// Inside a card or a list row that already has a surface: only the symbol and the text.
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
    /// ``BrevInlineStatusPlacement/form`` for its content by itself, and `brevQuietSurface()` sets
    /// ``BrevInlineStatusPlacement/row``.
    func brevInlineStatusPlacement(_ placement: BrevInlineStatusPlacement) -> some View {
        environment(\.brevInlineStatusPlacement, placement)
    }
}

/// The symbol before a message. A row that tells about a problem without a whole ``BrevInlineStatus`` uses it too, so
/// a warning has one shape and one colour in the whole app.
public struct BrevStatusSymbol: View {
    @Environment(\.brevTheme) private var theme
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 26
    #else
    private let width: CGFloat = 20
    #endif

    private let tone: BrevInlineStatusTone
    private let name: String
    private let isAligned: Bool

    /// Creates the symbol of a tone, as wide as it is.
    public init(_ tone: BrevInlineStatusTone) {
        self.init(tone, name: nil, isAligned: false)
    }

    /// Symbols differ in width, so in a form they share one and the texts line up.
    init(_ tone: BrevInlineStatusTone, name: String? = nil, isAligned: Bool) {
        self.tone = tone
        self.name = name ?? tone.symbolName
        self.isAligned = isAligned
    }

    /// Draws the symbol in the colour of its tone. The words beside it say the same to VoiceOver.
    public var body: some View {
        Image(systemName: name)
            .foregroundStyle(tone.symbolColor(in: theme))
            .frame(width: isAligned ? width : nil)
            .accessibilityHidden(true)
    }
}

/// Compact, theme-aware status banner for retryable or dismissible
/// states inside mail surfaces.
public struct BrevInlineStatus: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.brevInlineStatusPlacement) private var placement

    private let message: String
    private let tone: BrevInlineStatusTone
    private let actionTitle: String?
    private let onAction: (() -> Void)?
    private let onDismiss: (() -> Void)?
    private let lineLimit: Int?
    private let combinesInteractiveAccessibilityChildren = false

    /// Creates a message.
    /// - Parameters:
    ///   - message: Already-localized text that says what there is to know.
    ///   - tone: Decides the symbol and its colour.
    ///   - actionTitle: The title of the button. It shows only together with `onAction`.
    ///   - onAction: What the button does.
    ///   - onDismiss: Adds a cross that removes the message.
    ///   - lineLimit: How many lines a server's own explanation can take in a bar. Elsewhere the message is always whole.
    public init(
        message: String,
        tone: BrevInlineStatusTone = .info,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil,
        lineLimit: Int? = 4
    ) {
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.onDismiss = onDismiss
        self.lineLimit = lineLimit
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

    /// The buttons stand after a message of one or two lines. A longer one gets the whole width and has its button
    /// under it, so "Try Again" never takes the room the reason needs.
    private var bar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                symbol
                TwoLineWidth { messageText }
                Spacer(minLength: BrevSpacing.sm)
                #if os(macOS)
                if let actionTitle, let onAction {
                    BrevButton(verbatim: actionTitle, style: .secondary, size: .compact, action: onAction)
                }
                #else
                actionButton
                #endif
                dismissButton
            }
            stacked
                .lineLimit(lineLimit)
            #if os(macOS)
                .padding(.vertical, BrevSpacing.xs)
            #else
                // The area around a button that answers a finger is room enough.
                .padding(.top, onDismiss == nil ? BrevSpacing.sm : 0)
                .padding(.bottom, actionTitle == nil || onAction == nil ? BrevSpacing.sm : 0)
            #endif
        }
        .padding(.horizontal, BrevSpacing.md)
        #if os(macOS)
            // As tall with a button as without one.
            .padding(.vertical, BrevSpacing.xs)
            .frame(minHeight: 32)
        #else
            .padding(.vertical, 6)
        #endif
            .background(theme.groupFill)
            .background(theme.bgPrimary.color)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(BrevSeparator.color(for: theme))
                    .frame(height: 0.5)
            }
    }

    // MARK: - Form

    private var form: some View {
        stacked
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, 10)
            .brevQuietSurface()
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
            VStack(alignment: .leading, spacing: placement == .form ? BrevSpacing.sm : BrevSpacing.xs) {
                messageText
                if placement == .form, let actionTitle, let onAction {
                    BrevButton(verbatim: actionTitle, style: .secondary, size: .compact, action: onAction)
                } else {
                    actionButton
                }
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
        BrevStatusSymbol(tone, isAligned: placement == .form)
    }

    #if os(iOS)
    @ViewBuilder
    private var actionButton: some View {
        if let actionTitle, let onAction {
            Button(actionTitle, action: onAction)
                .buttonStyle(.borderless)
                .brevFont(.callout)
                .foregroundStyle(theme.accent.color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }
    #endif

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

/// Tells a `ViewThatFits` how narrow a text can be and still need no more than two lines.
private struct TwoLineWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        guard proposal.width == nil else { return text.sizeThatFits(proposal) }
        let line = text.sizeThatFits(.unspecified)
        // Words don't break in the middle, so half the width is rarely enough.
        for width in stride(from: line.width / 2, to: line.width, by: 8) {
            let size = text.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if size.height < line.height * 2.5 { return CGSize(width: width, height: size.height) }
        }
        return line
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
