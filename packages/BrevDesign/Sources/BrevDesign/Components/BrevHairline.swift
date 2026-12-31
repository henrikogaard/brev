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

import SwiftUI

/// The thinnest line the display can draw: half a point on Retina, a whole
/// pixel elsewhere. A fixed half-point frame rounds to nothing on a display at
/// 1x wherever its position lands on the wrong side of a pixel, so some of a
/// list's lines vanished and others stayed.
public struct BrevHairline: View {
    @Environment(\.displayScale) private var displayScale
    private let color: Color
    private let axis: Axis

    /// - Parameters:
    ///   - color: A `BrevSeparator` colour or a theme token.
    ///   - axis: The direction the line runs in.
    public init(_ color: Color, axis: Axis = .horizontal) {
        self.color = color
        self.axis = axis
    }

    /// Thickness in points on a display with `scale` pixels per point.
    public static func thickness(displayScale scale: CGFloat) -> CGFloat {
        max(0.5, 1 / max(scale, 1))
    }

    public var body: some View {
        let thickness = Self.thickness(displayScale: displayScale)
        Rectangle()
            .fill(color)
            .frame(
                width: axis == .vertical ? thickness : nil,
                height: axis == .horizontal ? thickness : nil
            )
            .accessibilityHidden(true)
    }
}
