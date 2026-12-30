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
import Testing

@Suite("Category colours (#405)")
struct CategoryColorTests {
    @Test("every theme resolves eight distinct category colours")
    func distinctColours() {
        for theme in BrevTheme.brevBuiltIns {
            let hexes = BrevCategoryColor.allCases.map { theme.categoryColor($0).hex }
            #expect(hexes.count == 8)
            #expect(Set(hexes).count == 8, "\(theme.id) repeats a category colour")
        }
    }

    @Test("light and dark themes use their own tones")
    func modeSpecificTones() {
        let light = BrevTheme.brevMonoLight.categoryColor(.blue)
        let dark = BrevTheme.brevMonoDark.categoryColor(.blue)
        #expect(light != dark)
        // Dark-mode tones are the lighter ones.
        #expect(dark.relativeLuminance > light.relativeLuminance)
    }

    @Test("calendar dots keep the provider colour unless it blends into the day cell")
    func calendarMarkerContrast() {
        let blue = BrevColor("#4A7FB5")
        for theme in BrevTheme.brevBuiltIns {
            for selected in [false, true] {
                let surface = selected ? theme.selection : theme.bgPrimary
                let marker = theme.calendarMarkerColor(blue.hex, selected: selected)
                #expect(marker.contrastRatio(against: surface) >= 3)
                if blue.contrastRatio(against: surface) >= 3 { #expect(marker == blue) }
                #expect(theme.calendarMarkerColor(nil, selected: selected).contrastRatio(against: surface) >= 3)
                #expect(theme.calendarMarkerColor(surface.hex, selected: selected).contrastRatio(against: surface) >= 3)
            }
        }
        let marker = BrevTheme.graphite.calendarMarkerColor("#4A7FB500", selected: true)
        #expect(marker == BrevTheme.graphite.calendarMarkerColor(blue.hex, selected: true))
    }

    @Test("category icons reach 3:1 on the sidebar, list and selected-row surfaces of every built-in theme")
    func iconContrast() {
        for theme in BrevTheme.brevBuiltIns {
            for category in BrevCategoryColor.allCases {
                let color = theme.categoryColor(category)
                for surface in [theme.bgPrimary, theme.bgSecondary, theme.selection] {
                    #expect(
                        color.contrastRatio(against: surface) >= 3,
                        "\(theme.id) \(category) \(color.hex) on \(surface.hex)"
                    )
                }
            }
        }
    }

    @Test("readable category text reaches 4.5:1 on every surface it sits on, chips included")
    func readableTextContrast() {
        for theme in BrevTheme.brevBuiltIns {
            for category in BrevCategoryColor.allCases {
                let text = theme.readableCategoryColor(category)
                let chipFill = theme.categoryChipFill(category)
                for surface in [theme.bgPrimary, theme.bgSecondary, chipFill] {
                    #expect(
                        text.contrastRatio(against: surface) >= 4.5,
                        "\(theme.id) \(category) \(text.hex) on \(surface.hex)"
                    )
                }
            }
        }
    }

    @Test("account order starts blue then red, like Personal and Work in Mimestream")
    func accountOrder() {
        #expect(BrevCategoryColor.accountOrder.prefix(2) == [.blue, .red])
        #expect(Set(BrevCategoryColor.accountOrder) == Set(BrevCategoryColor.allCases))
    }
}
