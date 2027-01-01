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
        case "paper", "graphite", "carbon", "ash", "brev-mono-light", "brev-mono-grey",
             "zenwritten-light", "zenwritten-dark", "tomorrow-day", "tomorrow-night", "pearl-light":
            .neutrals
        case "brev-paper", "gruvbox-light", "gruvbox-dark", "solarized-light",
             "amber-terminal", "mirage-ember", "tender":
            .warm
        case "obsidian", "brev-mono-dark", "carbon-night", "midnight-terminal":
            .highContrast
        default:
            .color
        }
    }

    /// Paper and Graphite separate navigation surfaces from the reading canvas.
    var usesLayeredSurfaces: Bool { id == "graphite" || id == "paper" }

    /// Keep selection visible after the keyboard moves to another pane.
    var inactiveSelection: BrevColor {
        // Ash is the default in dark mode. Its control gray alone is too close to the canvas to show a selection.
        if id == "ash" { return bgSecondary.mixed(with: selection, amount: 0.5) }
        guard usesLayeredSurfaces else { return bgSecondary }
        return bgTertiary.mixed(with: textPrimary, amount: mode == .dark ? 0.065 : 0.055)
    }

    /// Cool charcoal with a blue action color.
    static let graphite = workspace(
        "Graphite", canvas: "#171B22", control: "#202630", hover: "#2B3340", selected: "#213D60",
        text: "#F3F6FA", detail: "#C1CCDC", action: "#91C3FF", danger: "#FF998F"
    )

    /// Deep neutral charcoal.
    static let carbon = workspace(
        "Carbon", canvas: "#101011", control: "#1C1C1E", hover: "#272729", selected: "#2D2D30",
        text: "#EEEDEF", detail: "#B3B1B6", action: "#CECDD2", danger: "#FF7F76"
    )

    /// Near-black with high-contrast typography.
    static let obsidian = workspace(
        "Obsidian", canvas: "#080808", control: "#161616", hover: "#202020", selected: "#292929",
        text: "#F3F3F3", detail: "#B9B9B9", action: "#E5E5E5", danger: "#FF7F76"
    )

    /// Soft gray with a warm neutral highlight. The default in dark mode.
    static let ash = workspace(
        "Ash", canvas: "#292929", control: "#333333", hover: "#424242", selected: "#464646",
        text: "#F9F9F9", detail: "#CCCCCC", action: "#E2D4BE", danger: "#FF9A92"
    )

    /// Muted violet with a lilac action color.
    static let plum = workspace(
        "Plum", canvas: "#211E23", control: "#2D2930", hover: "#3C353F", selected: "#43394A",
        text: "#F2EEF4", detail: "#C9BECE", action: "#D5BFE2", danger: "#FF8A80"
    )

    /// White reading canvas and a cool, softly shaded sidebar.
    static let paper = workspace(
        "Paper", mode: .light, canvas: "#FFFFFF", control: "#F2F5FA", hover: "#E9EFF6", selected: "#D8E8FF",
        text: "#182234", detail: "#46556A", action: "#0755B4", danger: "#B3261E"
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
        let layered = name == "Graphite" || name == "Paper"
        let inactive = BrevColor(hover).mixed(with: ink, amount: dark ? 0.065 : 0.055)
        let surfaces = layered ? [selection, inactive, BrevColor(control), BrevColor(hover)] : [selection]
        let subdued = secondary.mixed(with: base, amount: 0.13)
            .adjustedToward(ink, reaching: 4.5, on: surfaces)
        return BrevTheme(
            id: name.lowercased(), name: name, mode: mode, author: "Brev contributors", license: "MIT",
            bgPrimary: base, bgSecondary: BrevColor(control), bgTertiary: BrevColor(hover),
            textPrimary: ink, textSecondary: secondary, textTertiary: subdued,
            accent: BrevColor(action), accentMuted: secondary,
            success: BrevColor(dark ? "#7ED796" : "#24753F"), warning: BrevColor(dark ? "#F2C94C" : "#8A5200"),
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
