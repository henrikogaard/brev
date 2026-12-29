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

/// Shared icon-only button with a guaranteed 44-point minimum hit target on
/// touch platforms. The glyph and the tappable area scale with Dynamic Type.
/// Always provide an accessibility label — icon-only controls have no
/// readable text for VoiceOver.
public struct BrevIconButton: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    private let systemName: String
    private let accessibilityLabel: Text
    private let help: Text?
    @ScaledMetric private var scaledIconSize: CGFloat
    @ScaledMetric(relativeTo: .body) private var scaledHitSize: CGFloat = 44
    private let macHitSize: CGFloat
    private let isDestructive: Bool
    @State private var isHovered = false
    private let action: () -> Void

    /// Creates an icon-only button.
    /// - Parameters:
    ///   - systemName: SF Symbol name.
    ///   - accessibilityLabel: VoiceOver label. Pass `bundle:` from package call sites.
    ///   - help: Optional macOS tooltip; defaults to the accessibility label.
    ///   - iconSize: Glyph point size at the default text size. The glyph and the
    ///     hit area scale with Dynamic Type; the hit area never drops below 44 pt on iOS.
    ///   - macHitSize: Side of the clickable square on macOS, with a hover
    ///     fill. Zero, the default, keeps the target at the glyph's own size.
    ///   - isDestructive: Turns the glyph red under the pointer. At rest it
    ///     stays quiet, so a list is not a column of red bins.
    public init(
        systemName: String,
        accessibilityLabel: LocalizedStringKey,
        bundle: Bundle? = nil,
        help: LocalizedStringKey? = nil,
        iconSize: CGFloat = 14,
        macHitSize: CGFloat = 0,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.accessibilityLabel = Text(accessibilityLabel, bundle: bundle)
        self.help = help.map { Text($0, bundle: bundle) }
        _scaledIconSize = ScaledMetric(wrappedValue: iconSize, relativeTo: .body)
        self.macHitSize = macHitSize
        self.isDestructive = isDestructive
        self.action = action
    }

    /// Creates an icon-only button from already-localized text, for labels that
    /// name the row they act on. The label is also the macOS tooltip.
    public init(
        systemName: String,
        verbatimLabel: String,
        iconSize: CGFloat = 14,
        macHitSize: CGFloat = 0,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        accessibilityLabel = Text(verbatim: verbatimLabel)
        help = nil
        _scaledIconSize = ScaledMetric(wrappedValue: iconSize, relativeTo: .body)
        self.macHitSize = macHitSize
        self.isDestructive = isDestructive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: scaledIconSize, weight: .medium))
                .foregroundStyle((isDestructive && isHovered ? theme.danger : theme.textSecondary).color)
                .frame(minWidth: minimumHitSize, minHeight: minimumHitSize)
                .background(
                    RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                        .fill(theme.textPrimary.color.opacity(isHovered && isEnabled ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .brevPlainButtonStyle()
        .onHover { isHovered = $0 && macHitSize > 0 }
        .accessibilityLabel(accessibilityLabel)
        .help(help ?? accessibilityLabel)
    }

    private var minimumHitSize: CGFloat {
        #if os(iOS)
        BrevHitTarget.resolved(scaled: scaledHitSize)
        #else
        macHitSize
        #endif
    }
}
