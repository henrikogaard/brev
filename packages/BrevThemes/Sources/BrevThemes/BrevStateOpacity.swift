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

    /// What a neutral filled control is doing.
    public enum FillState: Sendable, Hashable, CaseIterable {
        case normal
        case hovered
        case pressed
        case disabled
    }

    /// `textPrimary` under a neutral filled button, as strong as the fill of the system's own buttons. With
    /// Increase Contrast the pointer strengthens the outline instead of the fill.
    public static func neutralFill(mode: BrevThemeMode, state: FillState, increasedContrast: Bool) -> Double {
        let normal = mode == .dark ? 0.11 : 0.07
        if increasedContrast { return normal }
        return switch state {
        case .normal: normal
        case .hovered: normal + 0.03
        case .pressed: normal + 0.08
        case .disabled: normal / 2
        }
    }

    /// `textPrimary` under the chosen segment, on top of the neutral fill that the segments share.
    public static func chosenSegmentFill(mode: BrevThemeMode) -> Double {
        mode == .dark ? 0.16 : 0.12
    }

    /// `textPrimary` under a group of rows, a card or a callout, which has no outline of its own.
    public static func groupFill(mode: BrevThemeMode) -> Double {
        mode == .dark ? 0.06 : 0.04
    }

    /// The accent under the selected tab of a joined control. With Increase
    /// Contrast the tab's outline marks it alone: the stronger accent of that
    /// setting takes too much contrast from the label.
    public static func selectedTabFill(mode: BrevThemeMode, increasedContrast: Bool) -> Double {
        if increasedContrast { return 0 }
        return mode == .dark ? 0.36 : 0.19
    }
}
