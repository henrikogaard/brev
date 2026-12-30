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

/// One of eight hues that tell categories apart: mailbox types, labels and
/// accounts (#405).
///
/// These are identity colours, not status colours. They are derived from the
/// theme's mode and surfaces rather than stored per theme, so every built-in and
/// JSON theme gets them without a schema change. See
/// `docs/design/design-system-and-ui.md` § Category colours.
public enum BrevCategoryColor: Int, CaseIterable, Sendable, Hashable {
    case blue
    case teal
    case green
    case yellow
    case orange
    case red
    case pink
    case purple

    /// The order accounts take colours in: the first account is blue and the
    /// second red, so two accounts read as clearly different.
    public static let accountOrder: [BrevCategoryColor] = [
        .blue, .red, .green, .purple, .orange, .teal, .pink, .yellow
    ]

    /// Saturated tone for light themes, before contrast adjustment.
    var lightTone: BrevColor {
        switch self {
        case .blue: BrevColor("#2F6FDB")
        case .teal: BrevColor("#138A96")
        case .green: BrevColor("#2E9450")
        case .yellow: BrevColor("#C28F00")
        case .orange: BrevColor("#DE6F12")
        case .red: BrevColor("#D64545")
        case .pink: BrevColor("#CC3D78")
        case .purple: BrevColor("#8350D6")
        }
    }

    /// Lifted tone for dark themes, before contrast adjustment.
    var darkTone: BrevColor {
        switch self {
        case .blue: BrevColor("#5B9BFF")
        case .teal: BrevColor("#4CC3CF")
        case .green: BrevColor("#5CCB84")
        case .yellow: BrevColor("#F2C94C")
        case .orange: BrevColor("#FF9F4A")
        case .red: BrevColor("#FF6B6B")
        case .pink: BrevColor("#FF7EB3")
        case .purple: BrevColor("#B48CFF")
        }
    }
}

public extension BrevTheme {
    /// The category hue for icons and dots: at least 3:1 against `bgPrimary`,
    /// `bgSecondary` and `selection`, since a selected sidebar row keeps its
    /// icon colour (WCAG 1.4.11 for graphical objects).
    func categoryColor(_ category: BrevCategoryColor) -> BrevColor {
        DerivedColorCache.shared.color(.icon(category), in: self) {
            let tone = mode == .dark ? category.darkTone : category.lightTone
            return tone.adjustedToward(categoryContrastTarget, reaching: 3.0, on: [bgPrimary, bgSecondary, selection])
        }
    }

    /// Preserve the calendar's hue while keeping small event dots visible on the day cell.
    func calendarMarkerColor(_ providerHex: String?, selected: Bool) -> BrevColor {
        let hex = providerHex ?? info.hex
        return DerivedColorCache.shared.color(.calendarMarker(hex, selected: selected), in: self) {
            let surface = selected ? selection : bgPrimary
            // A provider can include alpha. The marker needs an opaque fill.
            let rgb = hex.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" })
            let tone = BrevColor(rgb.count == 8 ? String(rgb.prefix(6)) : hex)
            return tone.adjustedToward(surface.contrastingForeground, reaching: 3, on: [surface])
        }
    }

    /// The tinted background of a category chip (label chips).
    func categoryChipFill(_ category: BrevCategoryColor) -> BrevColor {
        DerivedColorCache.shared.color(.chipFill(category), in: self) {
            categoryColor(category).mixed(with: bgSecondary, amount: mode == .dark ? 0.78 : 0.86)
        }
    }

    /// Category-coloured text: at least 4.5:1 on `bgPrimary`, `bgSecondary`
    /// and the category's own chip fill.
    func readableCategoryColor(_ category: BrevCategoryColor) -> BrevColor {
        DerivedColorCache.shared.color(.text(category), in: self) {
            categoryColor(category).adjustedToward(
                categoryContrastTarget,
                reaching: 4.5,
                on: [bgPrimary, bgSecondary, categoryChipFill(category)]
            )
        }
    }
}

private extension BrevTheme {
    /// Black or white rather than `textPrimary`: a few themes (Solarized Light)
    /// ship body text below 4.5:1, so blending toward it cannot reach the target.
    var categoryContrastTarget: BrevColor {
        BrevColor(mode == .dark ? "#FFFFFF" : "#000000")
    }
}

extension BrevColor {
    /// Mixes toward `target` by the smallest amount that reaches `ratio`
    /// against every surface; unchanged when it already does.
    func adjustedToward(_ target: BrevColor, reaching ratio: Double, on surfaces: [BrevColor]) -> BrevColor {
        if contrastMinimum(on: surfaces) >= ratio {
            return self
        }
        var lower = 0.0
        var upper = 1.0
        for _ in 0 ..< 20 {
            let middle = (lower + upper) / 2
            if mixed(with: target, amount: middle).contrastMinimum(on: surfaces) >= ratio {
                upper = middle
            } else {
                lower = middle
            }
        }
        return mixed(with: target, amount: upper)
    }
}

/// Category colours and button titles are read once per list row or button, so
/// the contrast search runs once per theme and role rather than on every render.
final class DerivedColorCache: @unchecked Sendable {
    enum Role: Hashable {
        case icon(BrevCategoryColor)
        case calendarMarker(String, selected: Bool)
        case chipFill(BrevCategoryColor)
        case text(BrevCategoryColor)
        /// A text colour on fills of `textPrimary` that lie on top of each other.
        case ink(BrevColor, on: [Double])
    }

    private struct Key: Hashable {
        let role: Role
        let mode: BrevThemeMode
        let bgPrimary: String
        let bgSecondary: String
        let selection: String
        let textPrimary: String
    }

    static let shared = DerivedColorCache()

    private let lock = NSLock()
    private var colors: [Key: BrevColor] = [:]

    func color(_ role: Role, in theme: BrevTheme, compute: () -> BrevColor) -> BrevColor {
        let key = Key(
            role: role,
            mode: theme.mode,
            bgPrimary: theme.bgPrimary.hex,
            bgSecondary: theme.bgSecondary.hex,
            selection: theme.selection.hex,
            textPrimary: theme.textPrimary.hex
        )
        lock.lock()
        if let cached = colors[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let computed = compute()
        lock.lock()
        colors[key] = computed
        lock.unlock()
        return computed
    }
}
