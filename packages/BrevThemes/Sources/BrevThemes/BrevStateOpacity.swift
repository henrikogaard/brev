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

/// How strongly the state of a control fades its label or tints its surface.
///
/// Every value has a variant for Increase Contrast that keeps the label
/// readable in all built-in themes; `BuiltInThemeTests` measures them.
public enum BrevStateOpacity {
    /// Label and fill of a control that cannot be used. `standard` is the
    /// control's own fade when Increase Contrast is off.
    public static func disabled(standard: Double = 0.45, increasedContrast: Bool) -> Double {
        increasedContrast ? 0.75 : standard
    }

    /// Label of a control without a fill while it is pressed.
    public static func pressed(increasedContrast: Bool) -> Double {
        increasedContrast ? 0.75 : 0.6
    }

    /// `textPrimary` under a neutral filled button. With Increase Contrast the
    /// pointer strengthens the outline instead of the fill.
    public static func neutralFill(isHovered: Bool, increasedContrast: Bool) -> Double {
        isHovered && !increasedContrast ? 0.14 : 0.08
    }

    /// `danger` under an outlined destructive button. With Increase Contrast
    /// the pointer strengthens the outline instead of the fill.
    public static func destructiveFill(isHovered: Bool, increasedContrast: Bool) -> Double {
        isHovered && !increasedContrast ? 0.12 : 0
    }

    /// The accent under the selected tab of a joined control. With Increase
    /// Contrast the tab's outline marks it alone: the stronger accent of that
    /// setting takes too much contrast from the label.
    public static func selectedTabFill(mode: BrevThemeMode, increasedContrast: Bool) -> Double {
        if increasedContrast { return 0 }
        return mode == .dark ? 0.36 : 0.19
    }
}
