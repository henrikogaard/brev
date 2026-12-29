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

/// The surface of something that floats over other content: a toast, a small bar or a panel in a window of its own.
public struct BrevFloatingSurface: ViewModifier {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    private let cornerRadius: CGFloat
    private let castsShadow: Bool

    /// Creates the surface.
    /// - Parameters:
    ///   - cornerRadius: `BrevRadius.pill` gives round ends.
    ///   - castsShadow: `false` in a window that has a shadow of its own.
    public init(cornerRadius: CGFloat = BrevRadius.lg, castsShadow: Bool = true) {
        self.cornerRadius = cornerRadius
        self.castsShadow = castsShadow
    }

    /// Puts the surface behind the content.
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // A shadow in the light text of a dark theme would glow. There the lighter surface is enough.
        let shadow = castsShadow && theme.mode == .light ? 0.16 : 0
        content.background {
            shape.fill((theme.mode == .dark ? theme.bgTertiary : theme.fieldFill).color)
                .shadow(color: theme.textPrimary.color.opacity(shadow), radius: 8, y: 2)
            shape.strokeBorder(
                theme.fieldEdge(increasedContrast: contrast == .increased).color,
                lineWidth: contrast == .increased ? 1 : 0.5
            )
        }
    }
}

public extension View {
    /// Lets the content float over what is behind it.
    func brevFloatingSurface(cornerRadius: CGFloat = BrevRadius.lg, castsShadow: Bool = true) -> some View {
        modifier(BrevFloatingSurface(cornerRadius: cornerRadius, castsShadow: castsShadow))
    }
}
