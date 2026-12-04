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
@testable import BrevThemes
import Foundation
import Testing

@Suite("Semantic accent (#398, #405)")
struct BrevSemanticAccentTests {
    @Test("greys count as achromatic, tinted colours do not")
    func achromatic() {
        #expect(BrevColor("#000000").isAchromatic)
        #expect(BrevColor("#E6E6E8").isAchromatic)
        #expect(!BrevColor("#2F6FDE").isAchromatic)
    }

    @Test("monochrome themes use their blue, every other theme keeps its accent")
    func semanticAccent() {
        for theme in BrevTheme.brevBuiltIns {
            let expected = theme.accent.isAchromatic && !theme.info.isAchromatic ? theme.info : theme.accent
            #expect(theme.semanticAccent == expected, "\(theme.id)")
        }
        #expect(BrevTheme.brevMonoLight.semanticAccent == BrevTheme.brevMonoLight.info)
        #expect(BrevTheme.brevMonoGrey.semanticAccent == BrevTheme.brevMonoGrey.info)
    }

    /// The fill and the colours are those of the compact `BrevButton`. Solarized
    /// ships low-contrast body text on purpose, so the neutral title's floor is lower.
    @Test("compact button titles are readable on the window, on cards and on the button fill")
    func textContrast() {
        for theme in BrevTheme.brevBuiltIns {
            for surface in [theme.bgPrimary, theme.bgSecondary] {
                let fill = Self.blend(theme.textPrimary, over: surface, opacity: 0.08)
                let pairs: [(name: String, title: BrevColor, background: BrevColor, minimum: Double)] = [
                    ("accent", theme.semanticAccent, surface, 4.5),
                    ("danger", theme.danger, surface, 4.5),
                    ("text", theme.textPrimary, fill, 3.5)
                ]
                for (name, title, background, minimum) in pairs {
                    let ratio = title.contrastRatio(against: background)
                    #expect(ratio >= minimum, "\(theme.id) \(name) \(title.hex) on \(background.hex): \(ratio)")
                }
            }
        }
    }

    // Typed one channel at a time: Swift 6.1 gave up on the single expression.
    private static func blend(_ top: BrevColor, over bottom: BrevColor, opacity: Double) -> BrevColor {
        let first = top.sRGBComponents
        let second = bottom.sRGBComponents
        func channel(_ upper: Double, _ lower: Double) -> Int {
            let mixed: Double = upper * opacity + lower * (1 - opacity)
            return Int((mixed * 255).rounded())
        }
        let red = channel(first.red, second.red)
        let green = channel(first.green, second.green)
        let blue = channel(first.blue, second.blue)
        return BrevColor(String(format: "#%02X%02X%02X", red, green, blue))
    }
}
