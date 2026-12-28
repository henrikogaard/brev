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
import os
import SwiftUI

/// Light / dark intent declared by a theme. Mirrors `ColorScheme` but
/// is `Codable` so it survives JSON theme files.
public enum BrevThemeMode: String, Codable, Sendable, Hashable {
    case light
    case dark

    public var colorScheme: ColorScheme {
        switch self {
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// A complete theme: fifteen semantic tokens plus an avatar palette.
///
/// See ADR-0002 §Theme definition. The token set is deliberately
/// fixed; new UI roles get new tokens via a follow-up ADR rather than
/// per-view colors.
///
/// Equal themes share one stored object. SwiftUI ignores `==` and compares raw bytes
/// until it has prepared a type in the background, so an equal theme that was built
/// again would count as changed and redraw every view that reads it. On a device too
/// busy for that background work, those redraws could freeze the iPhone reader.
public struct BrevTheme: Identifiable, Codable, Sendable, Hashable {
    private let storage: Storage

    // Metadata
    public var id: String { storage.tokens.id }
    public var name: String { storage.tokens.name }
    public var mode: BrevThemeMode { storage.tokens.mode }
    public var author: String { storage.tokens.author }
    public var license: String { storage.tokens.license }

    // Surfaces
    public var bgPrimary: BrevColor { storage.tokens.bgPrimary }
    public var bgSecondary: BrevColor { storage.tokens.bgSecondary }
    public var bgTertiary: BrevColor { storage.tokens.bgTertiary }

    // Text
    public var textPrimary: BrevColor { storage.tokens.textPrimary }
    public var textSecondary: BrevColor { storage.tokens.textSecondary }
    public var textTertiary: BrevColor { storage.tokens.textTertiary }

    // Accents
    public var accent: BrevColor { storage.tokens.accent }
    var hasExplicitAccent: Bool { storage.tokens.hasExplicitAccent }
    public var accentMuted: BrevColor { storage.tokens.accentMuted }
    public var success: BrevColor { storage.tokens.success }
    public var warning: BrevColor { storage.tokens.warning }
    public var danger: BrevColor { storage.tokens.danger }
    public var info: BrevColor { storage.tokens.info }

    // Structure
    public var border: BrevColor { storage.tokens.border }
    public var separator: BrevColor { storage.tokens.separator }
    public var selection: BrevColor { storage.tokens.selection }

    // Avatar fallback palette (ADR-0003)
    public var avatarPalette: [BrevColor] { storage.tokens.avatarPalette }

    public init(
        id: String,
        name: String,
        mode: BrevThemeMode,
        author: String,
        license: String,
        bgPrimary: BrevColor,
        bgSecondary: BrevColor,
        bgTertiary: BrevColor,
        textPrimary: BrevColor,
        textSecondary: BrevColor,
        textTertiary: BrevColor,
        accent: BrevColor,
        accentMuted: BrevColor,
        success: BrevColor,
        warning: BrevColor,
        danger: BrevColor,
        info: BrevColor,
        border: BrevColor,
        separator: BrevColor,
        selection: BrevColor,
        avatarPalette: [BrevColor]
    ) {
        self.init(Tokens(
            id: id,
            name: name,
            mode: mode,
            author: author,
            license: license,
            bgPrimary: bgPrimary,
            bgSecondary: bgSecondary,
            bgTertiary: bgTertiary,
            textPrimary: textPrimary,
            textSecondary: textSecondary,
            textTertiary: textTertiary,
            accent: accent,
            accentMuted: accentMuted,
            success: success,
            warning: warning,
            danger: danger,
            info: info,
            border: border,
            separator: separator,
            selection: selection,
            avatarPalette: avatarPalette
        ))
    }

    private init(_ tokens: Tokens) {
        storage = .shared(for: tokens)
    }

    /// Reads the theme's tokens from a theme file.
    public init(from decoder: any Decoder) throws {
        try self.init(Tokens(from: decoder))
    }

    /// Writes the theme's tokens as a theme file.
    public func encode(to encoder: any Encoder) throws {
        try storage.tokens.encode(to: encoder)
    }

    /// Returns this theme with its semantic accent token replaced.
    ///
    /// All other palette roles remain unchanged so a user accent override
    /// does not silently alter surfaces, status colors, or avatar fallbacks.
    public func withAccent(_ accent: BrevColor) -> BrevTheme {
        var tokens = storage.tokens
        tokens.accent = accent
        tokens.hasExplicitAccent = true
        return BrevTheme(tokens)
    }
}

private extension BrevTheme {
    struct Tokens: Codable, Sendable, Hashable {
        let id: String
        let name: String
        let mode: BrevThemeMode
        let author: String
        let license: String
        let bgPrimary: BrevColor
        let bgSecondary: BrevColor
        let bgTertiary: BrevColor
        let textPrimary: BrevColor
        let textSecondary: BrevColor
        let textTertiary: BrevColor
        var accent: BrevColor
        // A neutral system or custom accent is intentional. Keep resolution state out of palette JSON.
        var hasExplicitAccent = false
        let accentMuted: BrevColor
        let success: BrevColor
        let warning: BrevColor
        let danger: BrevColor
        let info: BrevColor
        let border: BrevColor
        let separator: BrevColor
        let selection: BrevColor
        let avatarPalette: [BrevColor]

        private enum CodingKeys: CodingKey {
            case id, name, mode, author, license, bgPrimary, bgSecondary, bgTertiary
            case textPrimary, textSecondary, textTertiary, accent, accentMuted, success, warning, danger, info
            case border, separator, selection, avatarPalette
        }
    }

    final class Storage: Sendable, Hashable {
        let tokens: Tokens

        private static let known = OSAllocatedUnfairLock(initialState: [Tokens: Storage]())
        /// Previewing custom accents creates many themes. The ones in use stay alive without this list.
        /// After the list has been emptied, a theme that is built again counts as changed once.
        private static let limit = 64

        private init(_ tokens: Tokens) {
            self.tokens = tokens
        }

        static func shared(for tokens: Tokens) -> Storage {
            known.withLock { known in
                if let storage = known[tokens] { return storage }
                if known.count >= limit { known.removeAll() }
                let storage = Storage(tokens)
                known[tokens] = storage
                return storage
            }
        }

        static func == (lhs: Storage, rhs: Storage) -> Bool {
            lhs === rhs || lhs.tokens == rhs.tokens
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(tokens)
        }
    }
}

public extension BrevTheme {
    /// Returns this theme with an accent that is readable on both panes, controls, hover and selection.
    func withReadableAccent(increasedContrast: Bool = false) -> BrevTheme {
        let surfaces = [bgPrimary, bgSecondary, bgTertiary, selection]
        let target = increasedContrast ? 7.0 : 4.5
        if surfaces.allSatisfy({ accent.contrastRatio(against: $0) >= target }) {
            return self
        }
        let readable = Self.bestReadableAccent(
            requested: accent,
            surfaces: surfaces,
            target: target
        ) ?? (increasedContrast
            ? Self.bestReadableAccent(requested: accent, surfaces: surfaces, target: 4.5)
            : nil)
        let effective = readable?.color
            ?? Self.bestFallbackAccent(requested: accent, surfaces: surfaces)
        return withAccent(effective)
    }

    /// The effective accent color after applying the normal contrast target.
    var readableAccent: BrevColor {
        withReadableAccent().accent
    }

    /// The outline a control gets when Increase Contrast is on, or when the
    /// outline is the only cue to its boundary: WCAG 1.4.11 asks for 3:1.
    /// Fields and buttons normally use ``fieldEdge(increasedContrast:)`` and a
    /// neutral fill, like the system's own.
    ///
    /// Returns `border` unchanged when it already reaches 3:1 on both
    /// `bgPrimary` and `bgSecondary`; otherwise mixes `border` toward
    /// `textPrimary` by the smallest amount that does. The decorative
    /// `border` token itself keeps its quiet value for card and divider
    /// hairlines. ADR-0002 (2026-10 contrast contract).
    var controlBorder: BrevColor {
        let surfaces = [bgPrimary, bgSecondary]
        let target = 3.0
        if surfaces.allSatisfy({ border.contrastRatio(against: $0) >= target }) {
            return border
        }
        var lower = 0.0
        var upper = 1.0
        for _ in 0 ..< 24 {
            let middle = (lower + upper) / 2
            let candidate = border.mixed(with: textPrimary, amount: middle)
            if surfaces.allSatisfy({ candidate.contrastRatio(against: $0) >= target }) {
                upper = middle
            } else {
                lower = middle
            }
        }
        return border.mixed(with: textPrimary, amount: upper)
    }

    /// The tone for a placeholder in an empty field.
    ///
    /// Some palettes keep `textTertiary` close to `textPrimary`, which makes an
    /// empty field look filled in. This is `textTertiary` faded toward the
    /// field's own surface as far as it still reads at 4.5:1 on both
    /// `bgPrimary` and `bgSecondary`.
    var placeholderText: BrevColor {
        let surfaces = [bgPrimary, bgSecondary]
        func passes(_ color: BrevColor) -> Bool {
            surfaces.allSatisfy { color.contrastRatio(against: $0) >= 4.5 }
        }
        guard passes(textTertiary) else { return textTertiary }
        var lower = 0.0
        var upper = 1.0
        for _ in 0 ..< 24 {
            let middle = (lower + upper) / 2
            if passes(textTertiary.mixed(with: bgSecondary, amount: middle)) {
                lower = middle
            } else {
                upper = middle
            }
        }
        return textTertiary.mixed(with: bgSecondary, amount: lower)
    }

    /// Accent-coloured text for use on a surface tinted with the accent at
    /// `opacity` (selected chips, accent badges).
    ///
    /// Returns `accent` when it already reaches 4.5:1 on that tint over both
    /// `bgPrimary` and `bgSecondary`; otherwise mixes it toward `textPrimary`
    /// (or black/white when that is also too weak) by the smallest amount that
    /// does, so the text keeps the accent hue as far as legibility allows.
    /// ADR-0002 (2026-10 contrast contract).
    func accentTextOnTint(opacity: Double) -> BrevColor {
        let tints = [bgPrimary, bgSecondary].map { $0.blended(with: accent, amount: opacity) }
        let target = 4.5
        func passes(_ color: BrevColor) -> Bool {
            tints.allSatisfy { color.contrastRatio(against: $0) >= target }
        }
        if passes(accent) { return accent }
        // Some palettes (Solarized) have a primary text colour that is itself
        // under 4.5:1 on the tint, so fall back to the mode's extreme.
        let extreme = BrevColor(mode == .dark ? "#FFFFFF" : "#000000")
        let destination = passes(textPrimary) ? textPrimary : extreme
        var lower = 0.0
        var upper = 1.0
        for _ in 0 ..< 24 {
            let middle = (lower + upper) / 2
            if passes(accent.mixed(with: destination, amount: middle)) {
                upper = middle
            } else {
                lower = middle
            }
        }
        return accent.mixed(with: destination, amount: upper)
    }

    /// Foreground color with the strongest contrast against the accent.
    var onAccent: BrevColor {
        accent.contrastingForeground
    }
}

private extension BrevTheme {
    static let readableAccentSearchSteps = 1024

    struct LuminanceInterval {
        let lower: Double
        let upper: Double
    }

    struct AccentCandidate {
        let color: BrevColor
        let contrast: Double
        let movement: Double
    }

    static func bestReadableAccent(
        requested: BrevColor,
        surfaces: [BrevColor],
        target: Double
    ) -> AccentCandidate? {
        let intervals = readableLuminanceIntervals(surfaces: surfaces, target: target)
        let candidates = [false, true].flatMap { towardWhite in
            intervals.compactMap {
                firstCandidate(
                    requested: requested,
                    surfaces: surfaces,
                    interval: $0,
                    towardWhite: towardWhite,
                    target: target
                )
            }
        }
        return candidates.min { lhs, rhs in
            if lhs.movement != rhs.movement {
                return lhs.movement < rhs.movement
            }
            return lhs.contrast > rhs.contrast
        }
    }

    static func readableLuminanceIntervals(
        surfaces: [BrevColor],
        target: Double
    ) -> [LuminanceInterval] {
        var intervals = [LuminanceInterval(lower: 0, upper: 1)]
        for surface in surfaces {
            let luminance = surface.relativeLuminance
            let lowerBranch = (luminance + 0.05) / target - 0.05
            let upperBranch = target * (luminance + 0.05) - 0.05
            let surfaceIntervals = [
                LuminanceInterval(lower: 0, upper: min(1, lowerBranch)),
                LuminanceInterval(lower: max(0, upperBranch), upper: 1)
            ]
            intervals = intervals.flatMap { current in
                surfaceIntervals.compactMap { allowed in
                    let lower = max(current.lower, allowed.lower)
                    let upper = min(current.upper, allowed.upper)
                    guard lower <= upper else { return nil }
                    return LuminanceInterval(lower: lower, upper: upper)
                }
            }
        }
        return intervals
    }

    static func firstCandidate(
        requested: BrevColor,
        surfaces: [BrevColor],
        interval: LuminanceInterval,
        towardWhite: Bool,
        target: Double
    ) -> AccentCandidate? {
        let first = candidate(
            requested: requested,
            towardWhite: towardWhite,
            step: 0
        )
        let last = candidate(
            requested: requested,
            towardWhite: towardWhite,
            step: readableAccentSearchSteps
        )
        let predicate: (Double) -> Bool = towardWhite
            ? { $0 >= interval.lower }
            : { $0 <= interval.upper }
        guard predicate(first.color.relativeLuminance) || predicate(last.color.relativeLuminance) else {
            return nil
        }

        var lower = 0
        var upper = readableAccentSearchSteps
        while lower < upper {
            let middle = (lower + upper) / 2
            let luminance = candidate(
                requested: requested,
                towardWhite: towardWhite,
                step: middle
            ).color.relativeLuminance
            if predicate(luminance) {
                upper = middle
            } else {
                lower = middle + 1
            }
        }

        let result = candidate(
            requested: requested,
            towardWhite: towardWhite,
            step: lower
        )
        guard result.color.relativeLuminance >= interval.lower,
              result.color.relativeLuminance <= interval.upper,
              result.color.contrastMinimum(on: surfaces) >= target else {
            return nil
        }
        return result
    }

    static func bestFallbackAccent(
        requested: BrevColor,
        surfaces: [BrevColor]
    ) -> BrevColor {
        let surfaceLuminances = surfaces
            .map(\.relativeLuminance)
            .sorted()
        var targetLuminances = [0.0, 1.0]
        if surfaceLuminances.count > 1 {
            for index in 0 ..< (surfaceLuminances.count - 1) {
                let first = log(surfaceLuminances[index] + 0.05)
                let second = log(surfaceLuminances[index + 1] + 0.05)
                targetLuminances.append(exp((first + second) / 2) - 0.05)
            }
        }

        var candidates = [AccentCandidate]()
        for towardWhite in [false, true] {
            candidates.append(candidate(
                requested: requested,
                surfaces: surfaces,
                towardWhite: towardWhite,
                step: 0
            ))
            candidates.append(candidate(
                requested: requested,
                surfaces: surfaces,
                towardWhite: towardWhite,
                step: readableAccentSearchSteps
            ))
            for targetLuminance in targetLuminances {
                let step = nearestStep(
                    requested: requested,
                    towardWhite: towardWhite,
                    targetLuminance: targetLuminance
                )
                for nearbyStep in max(0, step - 1) ... min(readableAccentSearchSteps, step + 1) {
                    candidates.append(candidate(
                        requested: requested,
                        surfaces: surfaces,
                        towardWhite: towardWhite,
                        step: nearbyStep
                    ))
                }
            }
        }

        return candidates.max { lhs, rhs in
            if lhs.contrast != rhs.contrast {
                return lhs.contrast < rhs.contrast
            }
            return lhs.movement > rhs.movement
        }?.color ?? requested
    }

    static func nearestStep(
        requested: BrevColor,
        towardWhite: Bool,
        targetLuminance: Double
    ) -> Int {
        let first = candidate(
            requested: requested,
            towardWhite: towardWhite,
            step: 0
        ).color.relativeLuminance
        let last = candidate(
            requested: requested,
            towardWhite: towardWhite,
            step: readableAccentSearchSteps
        ).color.relativeLuminance
        if towardWhite {
            if targetLuminance <= first { return 0 }
            if targetLuminance >= last { return readableAccentSearchSteps }
        } else {
            if targetLuminance >= first { return 0 }
            if targetLuminance <= last { return readableAccentSearchSteps }
        }

        var lower = 0
        var upper = readableAccentSearchSteps
        while lower < upper {
            let middle = (lower + upper) / 2
            let luminance = candidate(
                requested: requested,
                towardWhite: towardWhite,
                step: middle
            ).color.relativeLuminance
            if towardWhite ? luminance >= targetLuminance : luminance <= targetLuminance {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return lower
    }

    static func candidate(
        requested: BrevColor,
        surfaces: [BrevColor] = [],
        towardWhite: Bool,
        step: Int
    ) -> AccentCandidate {
        let start = requested.sRGBComponents
        let progress = Double(step) / Double(readableAccentSearchSteps)
        let red = towardWhite
            ? start.red + (1 - start.red) * progress
            : start.red * (1 - progress)
        let green = towardWhite
            ? start.green + (1 - start.green) * progress
            : start.green * (1 - progress)
        let blue = towardWhite
            ? start.blue + (1 - start.blue) * progress
            : start.blue * (1 - progress)
        let color = BrevColor(
            String(
                format: "#%02X%02X%02X",
                Int((red * 255).rounded()),
                Int((green * 255).rounded()),
                Int((blue * 255).rounded())
            )
        )
        let contrast = color.contrastMinimum(on: surfaces)
        let movement = pow(color.sRGBComponents.red - start.red, 2)
            + pow(color.sRGBComponents.green - start.green, 2)
            + pow(color.sRGBComponents.blue - start.blue, 2)
        return AccentCandidate(color: color, contrast: contrast, movement: movement)
    }
}

extension BrevColor {
    /// `other` painted over this opaque colour at `amount` opacity.
    func blended(with other: BrevColor, amount: Double) -> BrevColor {
        mixed(with: other, amount: amount)
    }
}

// Internal so category colours (BrevCategoryColor.swift) can reuse the blend.
extension BrevColor {
    /// sRGB-channel blend toward `other`; `amount` 0 returns self.
    func mixed(with other: BrevColor, amount: Double) -> BrevColor {
        let start = sRGBComponents
        let end = other.sRGBComponents
        func channel(_ from: Double, _ to: Double) -> Int {
            Int(((from + (to - from) * amount) * 255).rounded())
        }
        return BrevColor(String(
            format: "#%02X%02X%02X",
            channel(start.red, end.red),
            channel(start.green, end.green),
            channel(start.blue, end.blue)
        ))
    }

    func contrastMinimum(on surfaces: [BrevColor]) -> Double {
        surfaces.map { contrastRatio(against: $0) }.min() ?? 0
    }
}
