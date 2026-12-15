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

@testable import BrevSettings
import BrevThemes
import Testing

@Suite("Appearance theme picker")
struct ThemePickerTests {
    @Test("All Themes searches both modes, keeps each palette in its group, and respects the slot filter")
    func search() {
        var draft = ThemePickerDraft(filter: nil)
        let themes = BrevThemeGroup.allCases.flatMap { draft.candidates(in: $0) }
        #expect(themes.count == BrevTheme.brevBuiltIns.count)
        #expect(Set(themes) == Set(BrevTheme.brevBuiltIns))
        draft.query = "  SoLaRiZeD "
        let matches = BrevThemeGroup.allCases.flatMap { draft.candidates(in: $0) }
        #expect(Set(matches) == Set([BrevTheme.solarizedLight, .solarizedDark]))
        draft.filter = .light
        #expect(draft.candidates(in: BrevTheme.solarizedLight.group) == [.solarizedLight])
        draft.query = "no such theme"
        #expect(BrevThemeGroup.allCases.allSatisfy { draft.candidates(in: $0).isEmpty })
    }

    @Test("Comparing and resetting a slot do not write either saved choice")
    func preview() {
        var saved = AppearanceThemeSettings.defaults
        saved.mode = .alwaysLight
        saved.selectTheme(.carbonNight)
        var draft = ThemePickerDraft(filter: .dark)
        draft.select(.basaltShore)
        draft.select(.solarizedLight)
        let preview = draft.applying(to: saved)
        #expect(preview.selectedTheme(for: .light) == .solarizedLight)
        #expect(preview.selectedTheme(for: .dark) == .basaltShore)
        #expect(preview.preview(of: .basaltShore, increasedContrast: false).id == BrevTheme.basaltShore.id)
        draft.reset(.dark)
        let applied = draft.applying(to: saved)
        #expect(applied.lightThemeID == BrevTheme.solarizedLight.id)
        #expect(applied.darkThemeID == AppearanceThemeSettings.defaults.darkThemeID)
        #expect(applied.mode == .alwaysLight)
        #expect(saved.darkThemeID == BrevTheme.carbonNight.id)
        #expect(saved.lightThemeID == AppearanceThemeSettings.defaults.lightThemeID)
    }

    @Test("Applying a palette preserves the other slot and accent changed while the sheet was open")
    func independentEdits() {
        var draft = ThemePickerDraft(filter: .dark)
        draft.select(.carbonNight)
        var saved = AppearanceThemeSettings.defaults
        saved.lightThemeID = "imported-palette"
        saved.accentSource = .custom
        saved.accentHex = "#888888"
        let applied = draft.applying(to: saved)
        saved.selectTheme(.carbonNight)
        #expect(applied == saved)
    }

    @Test("A preset keeps the saved gray and Custom restores it", arguments: AppearanceAccentPreset.allCases)
    func accent(preset: AppearanceAccentPreset) {
        var settings = AppearanceThemeSettings.defaults
        settings.accentHex = "#777777"
        AppearanceAccentChoice.preset(preset).apply(to: &settings, fallbackHex: "#EFEFEF")
        #expect(settings.accentSource == .custom)
        #expect(settings.accentPreset == preset)
        #expect(AppearanceAccentChoice(settings) == .preset(preset))
        AppearanceAccentChoice.source(.theme).apply(to: &settings, fallbackHex: "#EFEFEF")
        #expect(AppearanceAccentChoice(settings) == .source(.theme))
        AppearanceAccentChoice.source(.custom).apply(to: &settings, fallbackHex: "#EFEFEF")
        #expect(settings.accentPreset == nil)
        #expect(settings.accentHex == "#777777")
        #expect(AppearanceAccentChoice(settings) == .source(.custom))
    }
}
