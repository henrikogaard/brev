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

/// Picker categories are independent of the light and dark appearance slots.
public enum BrevThemeGroup: String, CaseIterable, Sendable {
    case neutrals, warm, color, highContrast
}

public extension BrevTheme {
    /// Prefer theme ink for initials, with a neutral fallback on midtone swatches.
    func avatarForeground(on swatch: BrevColor) -> BrevColor {
        if textPrimary.contrastRatio(against: swatch) >= 4.5 { return textPrimary }
        if bgPrimary.contrastRatio(against: swatch) >= 4.5 { return bgPrimary }
        return swatch.contrastingForeground
    }

    /// Grouping for the shared theme browser. Custom palettes remain discoverable.
    var group: BrevThemeGroup {
        switch id {
        case "graphite", "carbon", "ash", "brev-mono-light", "brev-mono-grey",
             "zenwritten-light", "zenwritten-dark", "tomorrow-day", "tomorrow-night", "pearl-light":
            .neutrals
        case "paper", "brev-paper", "gruvbox-light", "gruvbox-dark", "solarized-light",
             "amber-terminal", "mirage-ember", "tender":
            .warm
        case "obsidian", "brev-mono-dark", "carbon-night", "midnight-terminal":
            .highContrast
        default:
            .color
        }
    }

    /// Everyday graphite with a silver action color.
    static let graphite = workspace(
        "Graphite", canvas: "#1C1C1D", control: "#262627", hover: "#333334", selected: "#39393B",
        text: "#F3F2F0", detail: "#BBBBC0", action: "#C9C9CD", danger: "#F2B69D"
    )

    /// Deep neutral charcoal.
    static let carbon = workspace(
        "Carbon", canvas: "#101011", control: "#1C1C1E", hover: "#272729", selected: "#2D2D30",
        text: "#EEEDEF", detail: "#B3B1B6", action: "#CECDD2", danger: "#F6AE98"
    )

    /// Near-black with high-contrast typography.
    static let obsidian = workspace(
        "Obsidian", canvas: "#080808", control: "#161616", hover: "#202020", selected: "#292929",
        text: "#F3F3F3", detail: "#B9B9B9", action: "#E5E5E5", danger: "#EBA893"
    )

    /// Soft gray with a warm neutral highlight.
    static let ash = workspace(
        "Ash", canvas: "#292929", control: "#333333", hover: "#424242", selected: "#464646",
        text: "#F9F9F9", detail: "#CCCCCC", action: "#E2D4BE", danger: "#FFC3A5"
    )

    /// Muted violet with a lilac action color.
    static let plum = workspace(
        "Plum", canvas: "#211E23", control: "#2D2930", hover: "#3C353F", selected: "#43394A",
        text: "#F2EEF4", detail: "#C9BECE", action: "#D5BFE2", danger: "#FFC3A5"
    )

    /// Warm light canvas, independent of the original Brev Paper palette.
    static let paper = workspace(
        "Paper", mode: .light, canvas: "#FAF9F6", control: "#EFEDE8", hover: "#E5E3DC", selected: "#E1DFD8",
        text: "#232220", detail: "#5D5A53", action: "#75552F", danger: "#92432C"
    )

    private static func workspace(
        _ name: String, mode: BrevThemeMode = .dark, canvas: String, control: String, hover: String, selected: String,
        text: String, detail: String, action: String, danger: String
    ) -> BrevTheme {
        let base = BrevColor(canvas)
        let ink = BrevColor(text)
        let selection = BrevColor(selected)
        let secondary = BrevColor(detail)
        let dark = mode == .dark
        let subdued = secondary.mixed(with: base, amount: 0.13)
            .adjustedToward(ink, reaching: 4.5, on: [selection])
        return BrevTheme(
            id: name.lowercased(), name: name, mode: mode, author: "Brev contributors", license: "MIT",
            bgPrimary: base, bgSecondary: BrevColor(control), bgTertiary: BrevColor(hover),
            textPrimary: ink, textSecondary: secondary, textTertiary: subdued,
            accent: BrevColor(action), accentMuted: secondary,
            success: BrevColor(dark ? "#B7C9B4" : "#3A5F46"), warning: BrevColor(dark ? "#DEC395" : "#73512B"),
            danger: BrevColor(danger), info: BrevColor(dark ? "#C6B8E7" : "#644A8D"),
            border: base.mixed(with: ink, amount: 0.21), separator: base.mixed(with: ink, amount: 0.11),
            selection: selection,
            avatarPalette: [0.10, 0.15, 0.12, 0.18, 0.14, 0.11, 0.16, 0.13].map { base.mixed(with: ink, amount: $0) }
        )
    }
}

extension BrevTheme {
    /// Keep each legacy palette's canvas and hues. Bring saturated swatches
    /// back toward that canvas, then check text against all four surfaces.
    func withWorkspaceRoles() -> BrevTheme {
        let selected = bgPrimary.mixed(with: textPrimary, amount: mode == .dark ? 0.14 : 0.11)
        let surfaces = [bgPrimary, bgSecondary, bgTertiary, selected]
        let extreme = BrevColor(mode == .dark ? "#FFFFFF" : "#000000")
        func legible(_ color: BrevColor) -> BrevColor {
            color.adjustedToward(extreme, reaching: 4.5, on: surfaces)
        }
        return BrevTheme(
            id: id, name: name, mode: mode, author: author, license: license,
            bgPrimary: bgPrimary, bgSecondary: bgSecondary, bgTertiary: bgTertiary,
            textPrimary: legible(textPrimary), textSecondary: legible(textSecondary), textTertiary: legible(textTertiary),
            accent: accent, accentMuted: accentMuted, success: success, warning: legible(warning),
            danger: legible(danger), info: info, border: border, separator: separator, selection: selected,
            avatarPalette: avatarPalette.map { bgPrimary.mixed(with: $0, amount: 0.24) }
        )
    }
}
