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

public extension BrevTheme {
    /// The fill of a neutral control: a grey button, a chip, a tag or a count.
    func neutralFill(_ state: BrevStateOpacity.FillState = .normal, increasedContrast: Bool = false) -> Color {
        textPrimary.color.opacity(
            BrevStateOpacity.neutralFill(mode: mode, state: state, increasedContrast: increasedContrast)
        )
    }

    /// The fill of a group of rows, a card or a callout.
    var groupFill: Color {
        textPrimary.color.opacity(BrevStateOpacity.groupFill(mode: mode))
    }

    /// What a text field is filled with: lighter than a light page and darker than a dark one, like the system's own.
    var fieldFill: BrevColor {
        mode == .dark
            ? bgPrimary.mixed(with: BrevColor("#000000"), amount: 0.25)
            : bgPrimary.mixed(with: BrevColor("#FFFFFF"), amount: 0.7)
    }

    /// The edge of a text field: a hairline, like the system's own, until Increase Contrast asks for one at 3:1.
    func fieldEdge(increasedContrast: Bool) -> BrevColor {
        increasedContrast ? controlBorder : bgPrimary.mixed(with: textPrimary, amount: mode == .dark ? 0.2 : 0.16)
    }

    /// The fill of a button that deletes: the theme's red, deep enough for a white title. The red of a dark theme
    /// is made for text on a dark page and is too pale to carry one.
    var dangerFill: BrevColor {
        danger.adjustedToward(BrevColor("#A10000"), reaching: 4.5, on: [titleOnDangerFill])
    }

    /// The title of a button that deletes.
    var titleOnDangerFill: BrevColor { BrevColor("#FFFFFF") }

    /// A filled button while it is pressed: `fill` a little further from the title on it.
    func pressedFill(_ fill: BrevColor, under title: BrevColor) -> BrevColor {
        let isTitleLighter = title.relativeLuminance > fill.relativeLuminance
        return fill.mixed(with: BrevColor(isTitleLighter ? "#000000" : "#FFFFFF"), amount: 0.15)
    }

    /// The track of a switch that is on: the accent, as dark as it takes for the white knob to stand out on it.
    var switchFill: BrevColor {
        accent.adjustedToward(BrevColor("#000000"), reaching: 3, on: [BrevColor("#FFFFFF")])
    }

    /// A title on a neutral filled button, also while it is pressed.
    var textOnNeutralFill: BrevColor {
        readable(textPrimary, on: neutralAmount(.pressed))
    }

    /// Quieter text on a neutral fill: a tag, a count, or a chip or segment that isn't the chosen one.
    var secondaryTextOnNeutralFill: BrevColor {
        readable(textSecondary, on: neutralAmount(.normal))
    }

    /// The title of the chosen segment.
    var textOnChosenSegment: BrevColor {
        readable(textPrimary, on: neutralAmount(.normal), BrevStateOpacity.chosenSegmentFill(mode: mode))
    }

    /// The danger colour as a title on a neutral filled button.
    var dangerOnNeutralFill: BrevColor {
        readable(danger, on: neutralAmount(.hovered))
    }

    private func neutralAmount(_ state: BrevStateOpacity.FillState) -> Double {
        BrevStateOpacity.neutralFill(mode: mode, state: state, increasedContrast: false)
    }

    /// `ink` only as much stronger as the fills ask for, on a page, on a sidebar and on a card. Most themes keep it
    /// as it is.
    private func readable(_ ink: BrevColor, on fills: Double...) -> BrevColor {
        DerivedColorCache.shared.color(.ink(ink, on: fills), in: self) {
            let card = bgPrimary.blended(with: textPrimary, amount: BrevStateOpacity.groupFill(mode: mode))
            return ink.adjustedToward(
                BrevColor(mode == .dark ? "#FFFFFF" : "#000000"),
                reaching: 4.5,
                on: [bgPrimary, bgSecondary, card].map { surface in
                    fills.reduce(surface) { $0.blended(with: textPrimary, amount: $1) }
                }
            )
        }
    }
}
