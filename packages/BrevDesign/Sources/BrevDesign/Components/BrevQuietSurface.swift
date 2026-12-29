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

/// The one surface for something set apart on a page: a card, a group of rows or a callout.
///
/// It is a faint neutral fill without an outline, like the groups in the system's own settings and sheets. A
/// ``BrevInlineStatus`` on it shows only its symbol and text, so there is never a box in a box. Increase Contrast
/// adds an edge that can be seen.
public struct BrevQuietSurface: ViewModifier {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    private let cornerRadius: CGFloat

    /// Creates a quiet inset surface with the supplied corner radius.
    public init(cornerRadius: CGFloat = BrevRadius.group) {
        self.cornerRadius = cornerRadius
    }

    /// Puts the fill behind the content and cuts both to the rounded shape.
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .brevInlineStatusPlacement(.row)
            .background(theme.groupFill)
            .clipShape(shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(theme.controlBorder.color, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

public extension View {
    /// Sets the content apart from the page, as a card, a group of rows or a callout. Prefer this over a
    /// hand-made background and outline.
    func brevQuietSurface(cornerRadius: CGFloat = BrevRadius.group) -> some View {
        modifier(BrevQuietSurface(cornerRadius: cornerRadius))
    }
}
