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
import SwiftUI
import Testing

@Suite("Built-in themes")
struct BuiltInThemeTests {
    @Test("all palettes keep small text readable across normal, hover, and selected surfaces",
          arguments: BrevTheme.brevBuiltIns)
    func defaultContrast(theme: BrevTheme) {
        for background in [theme.bgPrimary, theme.bgSecondary, theme.bgTertiary, theme.selection] {
            for foreground in [theme.textPrimary, theme.textSecondary, theme.textTertiary] {
                #expect(Self.contrast(foreground, background) >= 4.5,
                        "\(theme.id): \(foreground.hex) on \(background.hex)")
            }
        }
        #expect(Self.contrast(theme.textPrimary, theme.selection) >= 3)
        #expect(Self.contrast(theme.textSecondary, theme.selection) >= 3)
    }

    @Test("built-in metadata text stays readable on primary and secondary surfaces")
    func builtInMetadataContrast() {
        for theme in BrevTheme.brevBuiltIns {
            for background in [theme.bgPrimary, theme.bgSecondary] {
                for foreground in [theme.textSecondary, theme.textTertiary] {
                    #expect(Self.contrast(foreground, background) >= 4.5,
                            "\(theme.id): \(foreground.hex) on \(background.hex)")
                }
            }
        }
    }

    @Test("built-in accent, warning and danger stay readable as text on primary and secondary surfaces",
          arguments: BrevTheme.brevBuiltIns)
    func builtInStatusTextContrast(theme: BrevTheme) {
        for background in [theme.bgPrimary, theme.bgSecondary] {
            for (role, foreground) in [
                ("accent", theme.accent),
                ("warning", theme.warning),
                ("danger", theme.danger)
            ] {
                #expect(foreground.contrastRatio(against: background) >= 4.5,
                        "\(theme.id) \(role): \(foreground.hex) on \(background.hex)")
            }
        }
    }

    @Test("built-in success and info glyph colors meet the 3:1 non-text contrast",
          arguments: BrevTheme.brevBuiltIns)
    func builtInStatusGlyphContrast(theme: BrevTheme) {
        for background in [theme.bgPrimary, theme.bgSecondary] {
            for (role, foreground) in [("success", theme.success), ("info", theme.info)] {
                #expect(foreground.contrastRatio(against: background) >= 3,
                        "\(theme.id) \(role): \(foreground.hex) on \(background.hex)")
            }
        }
    }

    @Test("control borders meet the 3:1 non-text contrast on every built-in theme",
          arguments: BrevTheme.brevBuiltIns)
    func builtInControlBorderContrast(theme: BrevTheme) {
        for background in [theme.bgPrimary, theme.bgSecondary] {
            #expect(theme.controlBorder.contrastRatio(against: background) >= 3,
                    "\(theme.id): \(theme.controlBorder.hex) on \(background.hex)")
        }
    }

    @Test("control border only strengthens a border that is below 3:1",
          arguments: BrevTheme.brevBuiltIns)
    func controlBorderOnlyStrengthensWhenNeeded(theme: BrevTheme) {
        let borderPasses = [theme.bgPrimary, theme.bgSecondary]
            .allSatisfy { theme.border.contrastRatio(against: $0) >= 3 }
        if borderPasses {
            #expect(theme.controlBorder == theme.border, "\(theme.id)")
        } else {
            #expect(theme.controlBorder != theme.border, "\(theme.id)")
        }
    }

    /// Every palette as views receive it with Increase Contrast on, light and dark.
    private static let increasedContrastThemes = BrevTheme.brevBuiltIns
        .map { $0.withActionAccent.withReadableAccent(increasedContrast: true) }

    @Test("Increase Contrast keeps the caret at 7:1 on both panes", arguments: increasedContrastThemes)
    func increasedContrastCaret(theme: BrevTheme) {
        for surface in [theme.bgPrimary, theme.bgSecondary] {
            #expect(theme.accent.contrastRatio(against: surface) >= 7, "\(theme.id) on \(surface.hex)")
        }
    }

    @Test("Increase Contrast keeps labels readable while the pointer is over a control",
          arguments: increasedContrastThemes)
    func increasedContrastHover(theme: BrevTheme) {
        let neutral = BrevStateOpacity.neutralFill(isHovered: true, increasedContrast: true)
        let destructive = BrevStateOpacity.destructiveFill(isHovered: true, increasedContrast: true)
        for surface in [theme.bgPrimary, theme.bgSecondary] {
            let hovered = surface.blended(with: theme.textPrimary, amount: neutral)
            #expect(theme.textPrimary.contrastRatio(against: hovered) >= 4.5, "\(theme.id) label on \(hovered.hex)")
            #expect(theme.semanticAccent.contrastRatio(against: hovered) >= 4.5, "\(theme.id) accent on \(hovered.hex)")
            // Icon buttons: 3:1, as for other graphics.
            #expect(theme.textSecondary.contrastRatio(against: hovered) >= 3, "\(theme.id) icon on \(hovered.hex)")
            #expect(theme.danger.contrastRatio(against: hovered) >= 3, "\(theme.id) danger icon on \(hovered.hex)")

            let danger = surface.blended(with: theme.danger, amount: destructive)
            #expect(theme.danger.contrastRatio(against: danger) >= 4.5, "\(theme.id) danger on \(danger.hex)")
        }
        // Rows and attachment cards use the tertiary surface under the pointer and while pressed.
        for text in [theme.textPrimary, theme.textSecondary, theme.textTertiary] {
            #expect(text.contrastRatio(against: theme.bgTertiary) >= 4.5, "\(theme.id) \(text.hex) on a hovered row")
        }
    }

    @Test("Increase Contrast keeps pressed and disabled controls at 3:1", arguments: increasedContrastThemes)
    func increasedContrastPressedAndDisabled(theme: BrevTheme) {
        let pressed = BrevStateOpacity.pressed(increasedContrast: true)
        let disabled = BrevStateOpacity.disabled(increasedContrast: true)
        for surface in [theme.bgPrimary, theme.bgSecondary] {
            for (state, amount) in [("pressed", pressed), ("disabled", disabled)] {
                for ink in [theme.textPrimary, theme.textSecondary, theme.textTertiary, theme.accent, theme.danger] {
                    let faded = surface.blended(with: ink, amount: amount)
                    #expect(faded.contrastRatio(against: surface) >= 3, "\(theme.id) \(state) \(ink.hex) on \(surface.hex)")
                }
                // Filled buttons fade as a whole, label and fill together.
                for (fill, label) in [(theme.accent, theme.onAccent), (theme.danger, theme.bgPrimary)] {
                    let fadedFill = surface.blended(with: fill, amount: amount)
                    let fadedLabel = surface.blended(with: label, amount: amount)
                    #expect(fadedLabel.contrastRatio(against: fadedFill) >= 3, "\(theme.id) \(state) label on \(fill.hex)")
                }
            }
        }
        // The disabled Send button swaps its colours instead of fading.
        #expect(theme.textTertiary.contrastRatio(against: theme.bgSecondary) >= 4.5, "\(theme.id) disabled Send")
    }

    @Test("Increase Contrast keeps the selected tab readable", arguments: increasedContrastThemes)
    func increasedContrastSelectedTab(theme: BrevTheme) {
        let amount = BrevStateOpacity.selectedTabFill(mode: theme.mode, increasedContrast: true)
        for surface in [theme.bgPrimary, theme.bgSecondary] {
            // The strongest track under a tab is `textPrimary` at 8%.
            let tab = surface.blended(with: theme.textPrimary, amount: 0.08).blended(with: theme.semanticAccent, amount: amount)
            #expect(theme.textPrimary.contrastRatio(against: tab) >= 4.5, "\(theme.id) on \(tab.hex)")
        }
    }

    @Test("Increase Contrast only changes control states when it is on")
    func standardStateOpacities() {
        #expect(BrevStateOpacity.disabled(increasedContrast: false) == 0.45)
        #expect(BrevStateOpacity.disabled(standard: 0.5, increasedContrast: false) == 0.5)
        #expect(BrevStateOpacity.pressed(increasedContrast: false) == 0.6)
        #expect(BrevStateOpacity.neutralFill(isHovered: true, increasedContrast: false) == 0.14)
        #expect(BrevStateOpacity.neutralFill(isHovered: false, increasedContrast: false) == 0.08)
        #expect(BrevStateOpacity.destructiveFill(isHovered: true, increasedContrast: false) == 0.12)
        #expect(BrevStateOpacity.selectedTabFill(mode: .dark, increasedContrast: false) == 0.36)
        #expect(BrevStateOpacity.selectedTabFill(mode: .light, increasedContrast: false) == 0.19)
    }

    @Test("avatar initials stay legible on every built-in swatch",
          arguments: BrevTheme.brevBuiltIns)
    func avatarInitialsContrast(theme: BrevTheme) {
        for swatch in theme.avatarPalette + [theme.accent] {
            #expect(theme.avatarForeground(on: swatch).contrastRatio(against: swatch) >= 4.5,
                    "\(theme.id): \(swatch.hex)")
            #expect(swatch.contrastingForeground.contrastRatio(against: swatch) >= 4.5,
                    "\(theme.id): \(swatch.hex)")
        }
    }

    @Test("accent text on its own tint reaches 4.5:1 on every built-in theme",
          arguments: BrevTheme.brevBuiltIns)
    func accentTextOnTintContrast(theme: BrevTheme) {
        let opacity = 0.18
        let text = theme.accentTextOnTint(opacity: opacity)
        for surface in [theme.bgPrimary, theme.bgSecondary] {
            let tinted = surface.blended(with: theme.accent, amount: opacity)
            #expect(text.contrastRatio(against: tinted) >= 4.5,
                    "\(theme.id): \(text.hex) on \(tinted.hex)")
        }
    }

    @Test("accent text on tint keeps the accent when it is already readable")
    func accentTextOnTintKeepsReadableAccent() {
        let theme = BrevTheme.brevMonoLight
        #expect(theme.accentTextOnTint(opacity: 0.18) == theme.accent)
    }

    private static func contrast(_ first: BrevColor, _ second: BrevColor) -> Double {
        func luminance(_ color: BrevColor) -> Double {
            let rgb = UInt32(color.hex.dropFirst(), radix: 16)!
            func linearChannel(_ value: UInt32) -> Double {
                let normalized = Double(value) / 255.0
                if normalized <= 0.04045 {
                    return normalized / 12.92
                }
                return pow((normalized + 0.055) / 1.055, 2.4)
            }
            let red = linearChannel((rgb >> 16) & 255)
            let green = linearChannel((rgb >> 8) & 255)
            let blue = linearChannel(rgb & 255)
            return red * 0.2126 + green * 0.7152 + blue * 0.0722
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    @Test("built-in theme IDs stay unique")
    func builtInThemeIDsStayUnique() {
        let ids = BrevTheme.brevBuiltIns.map(\.id)

        #expect(Set(ids).count == ids.count)
    }

    @Test("developer packs are included in display order")
    func developerPacksAreIncludedInDisplayOrder() {
        let developerPackIDs = BrevTheme.brevBuiltIns.suffix(21).map(\.id)

        #expect(developerPackIDs == [
            "forge-light",
            "forge-dark",
            "one-dark-pro",
            "command-dark",
            "blurple-night",
            "midnight-terminal",
            "cobalt-night",
            "code-candy-dark",
            "pearl-light",
            "evergreen-night",
            "ink-wave",
            "mirage-ember",
            "oceanic-dark",
            "amber-terminal",
            "owl-blue",
            "synthwave-dusk",
            "zenwritten-light",
            "zenwritten-dark",
            "tender",
            "tomorrow-day",
            "tomorrow-night"
        ])
    }

    @Test("Nordic is grouped next to Nord")
    func nordicIsGroupedNextToNord() {
        let ids = BrevTheme.brevBuiltIns.map(\.id)

        #expect(ids.firstIndex(of: "nordic") == ids.firstIndex(of: "nord").map { $0 + 1 })
    }

    @Test("built-in themes cover light and dark choices")
    func builtInThemesCoverLightAndDarkChoices() {
        #expect(BrevTheme.brevBuiltIns.count == 45)
        #expect(BrevTheme.brevBuiltIns.filter { $0.mode == .light }.count == 11)
        #expect(BrevTheme.brevBuiltIns.filter { $0.mode == .dark }.count == 34)
    }

    @Test("neutral canvases, selections and action accents follow the design study")
    func studioColors() throws {
        let themes = BrevTheme.brevBuiltIns
        #expect(Set(themes.map(\.group)) == Set(BrevThemeGroup.allCases))
        for (id, canvas, selected, action) in [
            ("graphite", "#1C1C1D", "#39393B", "#C9C9CD"),
            ("carbon", "#101011", "#2D2D30", "#CECDD2"),
            ("obsidian", "#080808", "#292929", "#E5E5E5"),
            ("ash", "#292929", "#464646", "#E2D4BE"),
            ("plum", "#211E23", "#43394A", "#D5BFE2"),
            ("paper", "#FAF9F6", "#E1DFD8", "#75552F")
        ] {
            let theme = try #require(themes.first { $0.id == id })
            #expect(theme.bgPrimary.hex == canvas)
            #expect(theme.selection.hex == selected)
            #expect(theme.withActionAccent.withReadableAccent().accent.hex == action)
            #expect(theme.semanticAccent.hex == action)
            for surface in [theme.bgPrimary, theme.bgSecondary, theme.bgTertiary, theme.selection] {
                for text in [theme.textPrimary, theme.textSecondary, theme.textTertiary, theme.accent, theme.danger] {
                    #expect(text.contrastRatio(against: surface) >= 4.5, "\(id) \(text.hex) on \(surface.hex)")
                }
            }
        }
    }

    @Test("terminal palettes retain their base colors and provide legible content on selections")
    func terminalPalettes() throws {
        for (id, background, accent) in [
            ("basalt-shore", "#14181A", "#7FD8C4"), ("carbon-night", "#0A0C10", "#71B7FF")
        ] {
            let theme = try #require(BrevTheme.brevBuiltIns.first { $0.id == id })
            #expect(theme.mode == .dark)
            #expect(theme.bgPrimary.hex == background)
            #expect(theme.accent.hex == accent)
            for text in [theme.textPrimary, theme.textSecondary, theme.textTertiary] {
                #expect(text.contrastRatio(against: theme.selection) >= 4.5)
            }
        }
    }

    @Test("built-in themes define complete avatar palettes")
    func builtInThemesDefineCompleteAvatarPalettes() {
        for theme in BrevTheme.brevBuiltIns {
            #expect(theme.avatarPalette.count == 8, "\(theme.id) should expose eight avatar colors")
        }
    }

    @Test("accent overrides preserve the rest of the theme")
    func accentOverridePreservesTheRestOfTheTheme() {
        let theme = BrevTheme.brevSlate
        let overridden = theme.withAccent(BrevColor("#E85D75"))

        #expect(overridden.accent.hex == "#E85D75")
        #expect(overridden.id == theme.id)
        #expect(overridden.bgPrimary == theme.bgPrimary)
        #expect(overridden.selection == theme.selection)
        #expect(overridden.avatarPalette == theme.avatarPalette)
    }

    @Test("BrevColor reports WCAG contrast for sRGB colors")
    func colorContrastRatio() {
        #expect(BrevColor("#000000").contrastRatio(against: BrevColor("#FFFFFF")) >= 20.99)
        #expect(BrevColor("#777777").contrastRatio(against: BrevColor("#FFFFFF")) >= 4.47)
    }

    @Test("readable accents adjust black and white for light and dark surfaces")
    func readableAccentsMeetNormalContrast() {
        for theme in [BrevTheme.brevMonoLight, BrevTheme.brevMonoGrey] {
            for accent in [BrevColor("#000000"), BrevColor("#FFFFFF")] {
                let readable = theme.withAccent(accent).withReadableAccent()
                for surface in [theme.bgPrimary, theme.bgSecondary, theme.bgTertiary] {
                    #expect(
                        readable.accent.contrastRatio(against: surface) >= 4.5,
                        "\(theme.id): \(readable.accent.hex) on \(surface.hex)"
                    )
                }
            }
        }
    }

    @Test("increased contrast prefers the seven to one target")
    func readableAccentsMeetIncreasedContrastWhenFeasible() {
        for theme in [BrevTheme.brevMonoLight, BrevTheme.brevMonoGrey] {
            let readable = theme
                .withAccent(BrevColor("#808080"))
                .withReadableAccent(increasedContrast: true)

            for surface in [theme.bgPrimary, theme.bgSecondary, theme.bgTertiary] {
                #expect(readable.accent.contrastRatio(against: surface) >= 7)
            }
        }
    }

    @Test("readable accent transformation preserves non-accent palette roles")
    func readableAccentPreservesPalette() {
        let theme = BrevTheme.brevSlate
        let readable = theme.withAccent(BrevColor("#808080")).withReadableAccent()

        #expect(readable.bgPrimary == theme.bgPrimary)
        #expect(readable.selection == theme.selection)
        #expect(readable.success == theme.success)
        #expect(readable.avatarPalette == theme.avatarPalette)
    }

    @Test("original Mono pair uses monochrome chrome and semantic state colors")
    func originalMonoPairUsesMonochromeChrome() {
        #expect(BrevTheme.brevMonoLight.bgPrimary.hex == "#FFFFFF")
        #expect(BrevTheme.brevMonoLight.accent.hex == "#1F1F1F")
        #expect(BrevTheme.brevMonoLight.success.hex == "#3B6B4C")
        #expect(BrevTheme.brevMonoGrey.bgPrimary.hex == "#292929")
        #expect(BrevTheme.brevMonoGrey.accent.hex == "#E6E6E6")
    }

    @Test("BrevColor pre-parses Color eagerly while keeping hex-based equality, hashing, and Codable")
    func brevColorEagerColorAndCodable() throws {
        let primary = BrevColor("#3B6B4C")
        let duplicate = BrevColor("#3B6B4C")
        let lowercase = BrevColor("#3b6b4c")

        #expect(primary == duplicate)
        #expect(primary.hashValue == duplicate.hashValue)
        #expect(primary != lowercase)
        #expect(primary.color == Color(brevHex: "#3B6B4C"))

        let encoded = try JSONEncoder().encode(primary)
        let decoded = try JSONDecoder().decode(BrevColor.self, from: encoded)
        #expect(decoded == primary)
        #expect(decoded.color == primary.color)
    }
}
