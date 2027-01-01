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

import BrevDesign
@testable import BrevSettings
import BrevThemes
import Foundation
import Testing

@Suite("AppearanceThemeSettings")
struct AppearanceThemeSettingsTests {
    @Test("defaults follow system with Brev light and dark themes")
    func defaultsFollowSystemWithBrevThemePair() throws {
        let defaults = try Self.makeDefaults()

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings.mode == .followSystem)
        #expect(settings.lightThemeID == "paper")
        #expect(settings.darkThemeID == "ash")
        #expect(settings.resolvedThemeID(prefersDark: false) == "paper")
        #expect(settings.resolvedThemeID(prefersDark: true) == "ash")
        #expect(settings.followsSystemAppearance)
    }

    @Test("theme accents are legible across the three app surfaces")
    func resolvedActionContrast() {
        for candidate in BrevTheme.brevBuiltIns {
            var settings = AppearanceThemeSettings.defaults
            settings.selectTheme(candidate)
            let resolved = settings.resolvedTheme(prefersDark: candidate.mode == .dark)
            #expect(resolved.id == candidate.id)
            #expect(resolved.accent == resolved.semanticAccent)
            #expect(resolved.onAccent.contrastRatio(against: resolved.accent) >= 4.5)
            for surface in [resolved.bgPrimary, resolved.bgSecondary, resolved.bgTertiary] {
                #expect(resolved.accent.contrastRatio(against: surface) >= 4.5, "\(candidate.id)")
            }
        }
    }

    @Test("dark mode starts in a neutral gray, and a saved Graphite stays")
    func darkModeStartsInGray() throws {
        let canvas = AppearanceThemeSettings.defaults.resolvedTheme(prefersDark: true).bgPrimary
        #expect(canvas.hex == "#292929")

        let defaults = try Self.makeDefaults()
        var chosen = AppearanceThemeSettings.defaults
        chosen.selectTheme(.graphite)
        chosen.save(to: defaults)
        #expect(AppearanceThemeSettings.load(from: defaults).resolvedTheme(prefersDark: true).id == "graphite")
    }

    @Test("The default pair distinguishes actions from text and informational status")
    func defaultActionColors() {
        let settings = AppearanceThemeSettings.defaults
        for (dark, expected) in [(false, "#0755B4"), (true, "#E2D4BE")] {
            let theme = settings.resolvedTheme(prefersDark: dark)
            #expect(theme.accent.hex == expected)
            #expect(!theme.accent.isAchromatic)
            #expect(theme.accent != theme.textPrimary)
            #expect(theme.accent != theme.info)
        }
    }

    @Test("dark mode honors Increase Contrast and custom grays")
    func darkActionContrast() {
        var settings = AppearanceThemeSettings.defaults
        let high = settings.resolvedTheme(prefersDark: true, increasedContrast: true)
        #expect(high.accent.contrastRatio(against: high.bgTertiary) >= 7)
        settings.accentSource = .custom
        for gray in ["#BDBDBD", "#E6E6E6"] {
            settings.accentHex = gray
            let custom = settings.resolvedTheme(prefersDark: true)
            #expect(custom.accent.hex == gray)
            #expect(custom.accent.isAchromatic)
            #expect(custom.semanticAccent == custom.accent)
        }
    }

    @Test("editing a preset keeps the original theme and custom hex through backup and restore")
    func presetPersistence() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("carbon-night", forKey: "appearance.themeID")
        var settings = AppearanceThemeSettings.load(from: defaults)
        #expect(settings.mode == .alwaysDark)
        #expect(settings.darkThemeID == "carbon-night")
        #expect(!AppearanceThemeSettings.hasSavedValue(in: defaults))
        settings.accentHex = "#E9AB93"
        settings.accentSource = .custom
        settings.accentPreset = .clay
        settings.save(to: defaults)
        let data = try JSONEncoder().encode(AppearanceThemeSettings.load(from: defaults))
        let decoded = try JSONDecoder().decode(AppearanceThemeSettings.self, from: data)
        #expect(decoded == settings)
        settings.mode = .followSystem
        #expect(settings.resolvedTheme(prefersDark: false).accent.hex == "#864432")
        #expect(settings.resolvedTheme(prefersDark: true).accent.hex == "#E9AB93")
        settings.accentPreset = nil
        settings.save(to: defaults)
        #expect(AppearanceThemeSettings.load(from: defaults).accentPreset == nil)
        #expect(settings.accentHex == "#E9AB93")
    }

    @Test("each preset is legible without recoloring identities or selection")
    func presetContrast() {
        for theme in BrevTheme.brevBuiltIns {
            var settings = AppearanceThemeSettings.defaults
            settings.selectTheme(theme)
            settings.accentSource = .custom
            for preset in AppearanceAccentPreset.allCases {
                settings.accentPreset = preset
                let result = settings.resolvedTheme(prefersDark: theme.mode == .dark)
                #expect(result.avatarPalette == theme.avatarPalette)
                #expect(result.selection == theme.selection)
                #expect(result.danger == theme.danger)
                #expect(result.onAccent.contrastRatio(against: result.accent) >= 4.5)
                for surface in [theme.bgPrimary, theme.bgSecondary, theme.bgTertiary, theme.selection] {
                    #expect(result.accent.contrastRatio(against: surface) >= 4.5, "\(theme.id) \(preset)")
                }
            }
        }
    }

    @Test("saving and loading preserves appearance theme settings")
    func savingAndLoadingPreservesAppearanceThemeSettings() throws {
        let defaults = try Self.makeDefaults()
        let settings = AppearanceThemeSettings(
            mode: .alwaysDark,
            lightThemeID: "solarized-light",
            darkThemeID: "tokyo-night"
        )

        settings.save(to: defaults)
        let restored = AppearanceThemeSettings.load(from: defaults)

        #expect(restored == settings)
        #expect(!restored.followsSystemAppearance)
        #expect(restored.resolvedThemeID(prefersDark: false) == "tokyo-night")
        #expect(AppearanceThemeSettings.hasSavedValue(in: defaults))
    }

    @Test("saved Mono Dark remains selected after the default changes")
    func preservesSavedDarkTheme() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("brev-mono-dark", forKey: AppearanceThemeSettings.Key.darkThemeID)
        let settings = AppearanceThemeSettings.load(from: defaults)
        #expect(settings.resolvedTheme(prefersDark: true).id == BrevTheme.brevMonoDark.id)
        #expect(settings.resolvedTheme(prefersDark: false).id == BrevTheme.paper.id)
    }

    @Test("saving and resolving preserves a custom accent override")
    func savingAndResolvingPreservesCustomAccentOverride() throws {
        let defaults = try Self.makeDefaults()
        var settings = AppearanceThemeSettings.defaults
        settings.accentHex = "#E85D75"
        settings.accentSource = .custom

        settings.save(to: defaults)
        let restored = AppearanceThemeSettings.load(from: defaults)
        let resolved = restored.resolvedTheme(
            in: BrevTheme.brevBuiltIns,
            prefersDark: true
        )

        #expect(restored.accentHex == "#E85D75")
        #expect(restored.accentSource == .custom)
        #expect(
            [resolved.bgPrimary, resolved.bgSecondary, resolved.bgTertiary]
                .allSatisfy { resolved.accent.contrastRatio(against: $0) >= 4.5 }
        )
        #expect(resolved.bgPrimary == BrevTheme.ash.bgPrimary)

        var reset = restored
        reset.accentHex = nil
        reset.accentSource = .theme
        reset.save(to: defaults)

        #expect(AppearanceThemeSettings.load(from: defaults).accentHex == nil)
        #expect(AppearanceThemeSettings.load(from: defaults).accentSource == .theme)
        #expect(
            AppearanceThemeSettings.load(from: defaults)
                .resolvedTheme(in: BrevTheme.brevBuiltIns, prefersDark: true)
                .accent == BrevTheme.ash.withActionAccent.accent
        )
    }

    @Test("legacy saved accents infer the custom source")
    func legacySavedAccentsInferCustomSource() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("#e85d75", forKey: AppearanceThemeSettings.Key.accentHex)

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings.accentSource == .custom)
        #expect(settings.accentHex == "#E85D75")
    }

    @Test("legacy defaults without a valid accent use the theme source")
    func legacyDefaultsWithoutValidAccentUseThemeSource() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("invalid", forKey: AppearanceThemeSettings.Key.accentHex)

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings.accentHex == nil)
        #expect(settings.accentSource == .theme)
    }

    @Test("invalid accent source preserves a valid custom accent")
    func invalidAccentSourcePreservesValidAccent() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("#E85D75", forKey: AppearanceThemeSettings.Key.accentHex)
        defaults.set("invalid", forKey: AppearanceThemeSettings.Key.accentSource)

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings.accentSource == .custom)
        #expect(settings.accentHex == "#E85D75")
    }

    @Test("invalid accent source without a valid accent falls back to theme")
    func invalidAccentSourceWithoutValidAccentFallsBackToTheme() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("invalid", forKey: AppearanceThemeSettings.Key.accentHex)
        defaults.set("unknown", forKey: AppearanceThemeSettings.Key.accentSource)

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings.accentHex == nil)
        #expect(settings.accentSource == .theme)
    }

    @Test("legacy JSON without a source infers the custom source")
    func legacyJSONInfersCustomSource() throws {
        let data = Data(
            """
            {
              "mode": "followSystem",
              "lightThemeID": "brev-mono-light",
              "darkThemeID": "brev-mono-grey",
              "accentHex": "#E85D75"
            }
            """.utf8
        )

        let settings = try JSONDecoder().decode(AppearanceThemeSettings.self, from: data)

        #expect(settings.accentSource == .custom)
        #expect(settings.accentHex == "#E85D75")
    }

    @Test("legacy JSON without a valid accent uses the theme source")
    func legacyJSONWithoutValidAccentUsesThemeSource() throws {
        let data = Data(
            """
            {
              "mode": "followSystem",
              "lightThemeID": "brev-mono-light",
              "darkThemeID": "brev-mono-grey",
              "accentHex": "invalid"
            }
            """.utf8
        )

        let settings = try JSONDecoder().decode(AppearanceThemeSettings.self, from: data)

        #expect(settings.accentHex == nil)
        #expect(settings.accentSource == .theme)
    }

    @Test("source changes preserve the saved custom accent")
    func sourceChangesPreserveSavedCustomAccent() throws {
        var settings = AppearanceThemeSettings.defaults
        settings.accentHex = "#E85D75"
        settings.accentSource = .custom

        settings.accentSource = .theme
        #expect(settings.accentHex == "#E85D75")
        settings.accentSource = .system
        #expect(settings.accentHex == "#E85D75")
    }

    @Test("settings transfer round-trip preserves accent source and saved hex")
    func settingsTransferRoundTripsAccentSource() throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        var settings = AppearanceThemeSettings.defaults
        settings.accentHex = "#E85D75"
        settings.accentSource = .custom
        store.save(settings)

        let payload = SettingsBackupCodec.export(from: store)
        let data = try BackupWriter.encoder.encode(payload)
        let restored = try BackupWriter.decoder.decode(SettingsBackupPayload.self, from: data)

        #expect(restored.appearanceTheme == settings)
    }

    #if os(macOS)
    @Test("injected system accents resolve through the readable accent transform")
    func injectedSystemAccentResolvesAtTheThemeBoundary() {
        var settings = AppearanceThemeSettings.defaults
        settings.accentSource = .system
        let resolved = settings.resolvedTheme(
            in: BrevTheme.brevBuiltIns,
            prefersDark: false,
            systemAccent: BrevColor("#FF0000")
        )

        #expect(resolved.accent != BrevColor("#FF0000"))
        #expect(
            [resolved.bgPrimary, resolved.bgSecondary, resolved.bgTertiary]
                .allSatisfy { resolved.accent.contrastRatio(against: $0) >= 4.5 }
        )
    }
    #endif

    #if os(iOS)
    @Test("imported system source falls back to the selected theme on iOS")
    func importedSystemSourceFallsBackToThemeOnIOS() {
        var settings = AppearanceThemeSettings.defaults
        settings.accentSource = .system

        let resolved = settings.resolvedTheme(
            in: BrevTheme.brevBuiltIns,
            prefersDark: false
        )

        #expect(resolved.accent == BrevTheme.paper.withActionAccent.readableAccent)
    }
    #endif

    @Test("invalid persisted values fall back to defaults")
    func invalidPersistedValuesFallBackToDefaults() throws {
        let defaults = try Self.makeDefaults()
        defaults.set("neon", forKey: AppearanceThemeSettings.Key.mode)
        defaults.set("", forKey: AppearanceThemeSettings.Key.lightThemeID)
        defaults.set("   ", forKey: AppearanceThemeSettings.Key.darkThemeID)
        defaults.set("#GGGGGG", forKey: AppearanceThemeSettings.Key.accentHex)

        let settings = AppearanceThemeSettings.load(from: defaults)

        #expect(settings == .defaults)
    }

    @Test("selecting built-in themes updates the matching light or dark slot")
    func selectingBuiltInThemesUpdatesMatchingThemeSlot() {
        var settings = AppearanceThemeSettings.defaults

        settings.selectTheme(.catppuccinLatte)
        settings.selectTheme(.tokyoNight)

        #expect(settings.lightThemeID == "catppuccin-latte")
        #expect(settings.darkThemeID == "tokyo-night")
        #expect(settings.resolvedTheme(in: BrevTheme.brevBuiltIns, prefersDark: false).id == BrevTheme.catppuccinLatte.id)
        #expect(settings.resolvedTheme(in: BrevTheme.brevBuiltIns, prefersDark: true).id == BrevTheme.tokyoNight.id)
    }

    @Test("selected themes provide their own accent until a custom override is set")
    func selectedThemesProvideTheirOwnAccentByDefault() {
        var settings = AppearanceThemeSettings.defaults
        settings.selectTheme(.catppuccinLatte)
        settings.selectTheme(.tokyoNight)

        #expect(settings.selectedTheme(for: .light) == .catppuccinLatte)
        #expect(settings.selectedTheme(for: .dark) == .tokyoNight)
        #expect(settings.resolvedTheme(prefersDark: false).accent == BrevTheme.catppuccinLatte.readableAccent)
        #expect(settings.resolvedTheme(prefersDark: true).accent == BrevTheme.tokyoNight.readableAccent)

        settings.accentHex = "#E85D75"
        settings.accentSource = .custom

        #expect(settings.resolvedTheme(prefersDark: false).accent.hex != "#E85D75")
        #expect(settings.resolvedTheme(prefersDark: true).accent.hex != "#E85D75")
    }

    @Test("effective theme mode determines the initial theme picker tab")
    func effectiveThemeModeDeterminesInitialThemePickerTab() {
        var settings = AppearanceThemeSettings.defaults

        #expect(settings.resolvedThemeMode(prefersDark: false) == .light)
        #expect(settings.resolvedThemeMode(prefersDark: true) == .dark)

        settings.mode = .alwaysLight
        #expect(settings.resolvedThemeMode(prefersDark: true) == .light)

        settings.mode = .alwaysDark
        #expect(settings.resolvedThemeMode(prefersDark: false) == .dark)
    }

    @Test("resolved built-in theme falls back when a stored id is missing or has the wrong mode")
    func resolvedBuiltInThemeFallsBackWhenStoredIDIsMissingOrWrongMode() {
        let settings = AppearanceThemeSettings(
            mode: .followSystem,
            lightThemeID: "tokyo-night",
            darkThemeID: "missing-dark"
        )

        #expect(settings.resolvedTheme(in: BrevTheme.brevBuiltIns, prefersDark: false).id == BrevTheme.paper.id)
        #expect(settings.resolvedTheme(in: BrevTheme.brevBuiltIns, prefersDark: true).id == BrevTheme.ash.id)
    }

    @Test("unsaved appearance theme settings are distinguishable from defaults")
    func unsavedAppearanceThemeSettingsAreDistinguishableFromDefaults() throws {
        let defaults = try Self.makeDefaults()

        #expect(AppearanceThemeSettings.hasSavedValue(in: defaults) == false)
    }

    @Test("Reset to Defaults restores every Appearance preference")
    func resetRestoresAppearanceDefaults() throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        var custom = AppearanceThemeSettings.defaults
        custom.mode = .alwaysDark
        custom.accentSource = .custom
        custom.accentHex = "#FF0000"
        store.save(custom)
        defaults.set(false, forKey: AppearancePreferenceKey.transparentMainTitlebar)

        AppearanceReset.apply(to: store)

        #expect(store.appearanceThemeSettings() == AppearanceThemeSettings.defaults)
        #expect(defaults.bool(forKey: AppearancePreferenceKey.transparentMainTitlebar))
    }

    @Test("Reset to Defaults clears window appearance override keys instead of writing explicit Off")
    func resetClearsWindowAppearanceOverrides() throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        store.save(WindowAppearancePreferences(
            mode: .glass,
            scope: .sidebarOnly,
            surfaceOpacity: 0.75,
            sidebarOpacity: 0.4,
            messageContentOpacityMode: .opaque,
            messageContentOpacity: 1
        ))

        AppearanceReset.apply(to: store)

        #expect(store.windowAppearancePreferences() == WindowAppearancePreferences.defaults)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.mode) == nil)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.scope) == nil)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.surfaceOpacity) == nil)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.sidebarOpacity) == nil)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.messageContentOpacityMode) == nil)
        #expect(defaults.object(forKey: WindowAppearancePreferenceKey.messageContentOpacity) == nil)
    }

    @Test("Reset to Defaults clears every section font and the legacy message font")
    func resetClearsSectionFonts() throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        defaults.set(MailboxFontFamily.monospaced.rawValue, forKey: MailboxViewPreferenceKey.fontFamily)
        FontSettingsRows.applyToAll(.serif, in: defaults)

        AppearanceReset.apply(to: store)

        for section in BrevFontSection.allCases {
            #expect(defaults.object(forKey: section.preferenceKey) == nil)
            #expect(section.resolvedFamily(in: defaults) == .system)
        }
    }

    @Test("Use one font everywhere writes every section")
    func applyToAllWritesEverySection() throws {
        let defaults = try Self.makeDefaults()

        FontSettingsRows.applyToAll(.rounded, in: defaults)

        for section in BrevFontSection.allCases {
            #expect(section.resolvedFamily(in: defaults) == .rounded)
        }
    }

    @Test("one font is shown only while every part has the same")
    func sharedFont() {
        #expect(FontSettingsRows.sharedFamily(of: [.serif, .serif, .serif]) == .serif)
        #expect(FontSettingsRows.sharedFamily(of: [.serif, .system, .serif]) == nil)
        #expect(FontSettingsRows.sharedFamily(of: []) == nil)
    }

    private static func makeDefaults() throws -> UserDefaults {
        let suiteName = "AppearanceThemeSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
