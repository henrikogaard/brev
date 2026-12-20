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

import Foundation

public extension BrevColor {
    /// Whether the colour is a neutral grey, black or white: its sRGB channels
    /// spread by at most 12 of 255. An unparsable hex counts as chromatic.
    var isAchromatic: Bool {
        let channels = sRGBComponents
        let highest = max(channels.red, channels.green, channels.blue)
        let lowest = min(channels.red, channels.green, channels.blue)
        return ((highest - lowest) * 255).rounded() <= 12
    }
}

public extension BrevTheme {
    /// Resolve the action color once at the app boundary so native and themed controls agree.
    var withActionAccent: BrevTheme {
        guard !hasExplicitAccent else { return self }
        // Give the two dark Mono palettes a clearer blue than their muted status tint.
        if id == Self.brevMonoGrey.id || id == Self.brevMonoDark.id {
            return withAccent(BrevColor("#89BEFF"))
        }
        return semanticAccent == accent ? self : withAccent(semanticAccent)
    }

    /// Only the original Mono themes use their blue info token for actions.
    /// Neutral accents in other themes and custom overrides are intentional.
    var semanticAccent: BrevColor {
        guard !hasExplicitAccent else { return accent }
        switch id {
        case "brev-mono-light", "brev-mono-grey", "brev-mono-dark": return info
        default: return accent
        }
    }
}
