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
    /// Shows a `Picker` as its current choice that opens a menu, in the neutral colours of every other control.
    ///
    /// Without it the system fills the control with the accent, so each choice on a page looks like a main button.
    /// The Mac gets the grey pop-up button of the system. iPhone and iPad write the choice in the colour of a value.
    func brevMenuPicker() -> some View {
        modifier(BrevMenuPicker())
    }

    /// A `Toggle` as a switch in the accent of the theme.
    func brevSwitchStyle() -> some View {
        modifier(BrevSwitch())
    }

    /// A `Toggle` in a form or a sheet: a checkbox on the Mac, and a switch on iPhone and iPad.
    func brevFormToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        brevSwitchStyle()
        #endif
    }
}

private struct BrevMenuPicker: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        #if os(macOS)
        content.pickerStyle(.menu).tint(nil)
        #else
        content.pickerStyle(.menu).tint(theme.textSecondary.color)
        #endif
    }
}

private struct BrevSwitch: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        #if os(macOS)
        content.toggleStyle(.switch).tint(theme.switchFill.color)
        #else
        // A toggle is already a switch on iPhone and iPad.
        content.tint(theme.switchFill.color)
        #endif
    }
}
