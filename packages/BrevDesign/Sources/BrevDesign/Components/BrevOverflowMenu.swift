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

/// The “…” at the end of a row, with what can be done to that row.
public struct BrevOverflowMenu<Content: View>: View {
    @Environment(\.brevTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 14
    #if os(macOS)
    @State private var isHovered = false
    #endif

    private let label: String
    private let content: Content

    /// Creates a menu.
    /// - Parameters:
    ///   - label: Already-localized text saying what the menu belongs to, for
    ///     VoiceOver and the macOS tooltip.
    ///   - content: The menu's items.
    public init(label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        Menu {
            content
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(theme.textSecondary.color)
            #if os(iOS)
                .frame(minWidth: BrevHitTarget.minimum, minHeight: BrevHitTarget.minimum)
            #else
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                        .fill(theme.textPrimary.color.opacity(isHovered ? 0.08 : 0))
                )
            #endif
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #if os(macOS)
            .onHover { isHovered = $0 }
            .help(label)
        #endif
            .accessibilityLabel(Text(verbatim: label))
    }
}
