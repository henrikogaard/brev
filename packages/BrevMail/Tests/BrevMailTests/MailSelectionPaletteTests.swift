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

@testable import BrevMail
import BrevThemes
import Testing

struct MailSelectionPaletteTests {
    @Test("Default palettes separate hover, inactive selection and keyboard focus",
          arguments: [BrevTheme.paper, BrevTheme.graphite])
    func layeredSelection(theme: BrevTheme) {
        let active = MailSelectionPalette(theme: theme)
        let inactive = MailSelectionPalette(theme: theme, isActive: false)
        #expect(active.background != inactive.background)
        #expect(active.focusEdge == theme.accent)
        #expect(inactive.focusEdge == nil)
        #expect(inactive.edge(in: theme, increasedContrast: true) == theme.controlBorder)
        #expect(inactive.background != theme.bgTertiary)
        #expect(inactive.background != theme.bgSecondary)
        for fill in [active.background, inactive.background] {
            for ink in [theme.textPrimary, theme.textSecondary, theme.textTertiary, theme.accent] {
                #expect(ink.contrastRatio(against: fill) >= 4.5)
            }
        }
    }

    @Test("Ash, the dark default, still shows the selected row when another pane has the keyboard")
    func graySelection() {
        let theme = BrevTheme.ash
        let inactive = MailSelectionPalette(theme: theme, isActive: false).background
        #expect(inactive != theme.selection)
        #expect(inactive.contrastRatio(against: theme.bgPrimary) >= 1.3)
        for ink in [theme.textPrimary, theme.textSecondary, theme.textTertiary, theme.accent] {
            #expect(ink.contrastRatio(against: inactive) >= 4.5)
        }
    }

    @Test("accent overrides and inactive windows preserve readable selected text",
          arguments: [BrevTheme.brevMonoLight, BrevTheme.brevMonoDark])
    func selectedRoles(theme: BrevTheme) {
        let active = MailSelectionPalette(theme: theme)
        let inactive = MailSelectionPalette(theme: theme, isActive: false)
        let overridden = MailSelectionPalette(theme: theme.withAccent(BrevColor("#FFFF00")))
        #expect(active.background == theme.selection)
        #expect(active.text == theme.textPrimary)
        #expect(active.detail == theme.textSecondary)
        // Inactive (window inactive or unfocused pane) demotes the fill to the
        // quiet background — the focused-pane-owns-the-tint cue, ADR-0002.
        #expect(inactive.background == theme.bgSecondary)
        #expect(inactive.text == active.text)
        #expect(inactive.indicator == theme.textSecondary)
        #expect(overridden == active)
    }
}
