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

public extension View {
    /// The plain button style with Brev's fade for a button that is disabled.
    ///
    /// `disabledOpacity` is the fade with normal contrast. macOS halves the
    /// label of a disabled plain button on top of it, also with Increase
    /// Contrast, so that setting uses a style that fades the label only once.
    /// Apply this inside `.disabled(_:)`.
    func brevPlainButtonStyle(disabledOpacity: Double = 0.45) -> some View {
        modifier(BrevPlainButtonModifier(disabledOpacity: disabledOpacity))
    }

    /// Fades a menu or another control that is disabled, less with Increase Contrast.
    func brevDisabledFade(_ isDisabled: Bool, opacity: Double = 0.45) -> some View {
        modifier(BrevDisabledFade(isDisabled: isDisabled, opacity: opacity))
    }
}

private struct BrevPlainButtonModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    let disabledOpacity: Double

    @ViewBuilder
    func body(content: Content) -> some View {
        if contrast == .increased {
            content.buttonStyle(IncreasedContrastPlainButtonStyle(isEnabled: isEnabled))
        } else {
            content
                .buttonStyle(.plain)
                .opacity(isEnabled ? 1 : disabledOpacity)
        }
    }
}

private struct IncreasedContrastPlainButtonStyle: ButtonStyle {
    let isEnabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(
            !isEnabled ? BrevStateOpacity.disabled(increasedContrast: true)
                : configuration.isPressed ? BrevStateOpacity.pressed(increasedContrast: true) : 1
        )
    }
}

private struct BrevDisabledFade: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let isDisabled: Bool
    let opacity: Double

    func body(content: Content) -> some View {
        content.opacity(
            isDisabled
                ? BrevStateOpacity.disabled(standard: opacity, increasedContrast: contrast == .increased)
                : 1
        )
    }
}
