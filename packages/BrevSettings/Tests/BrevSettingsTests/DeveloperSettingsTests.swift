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

import BrevPlugins
@testable import BrevSettings
import Foundation
import Testing

@Suite("Developer settings")
struct DeveloperSettingsTests {
    @Test("defaults keep demo mode and example plugin disabled")
    func defaultsKeepDemoModeDisabled() throws {
        let defaults = try temporaryDefaults()

        let settings = DeveloperSettings.load(from: defaults)

        #expect(settings.demoModeEnabled == false)
        #expect(settings.showExamplePlugin == false)
    }

    @Test("saving demo mode and example plugin flag round-trips through defaults")
    func savingDemoModeRoundTrips() throws {
        let defaults = try temporaryDefaults()

        DeveloperSettings(demoModeEnabled: true, showExamplePlugin: true).save(to: defaults)

        let loaded = DeveloperSettings.load(from: defaults)
        #expect(loaded.demoModeEnabled)
        #expect(loaded.showExamplePlugin)
    }

    @Test("example plugin stays hidden outside developer builds and defaults off in developer builds")
    func examplePluginVisibilityGating() throws {
        let defaults = try temporaryDefaults()
        DeveloperSettings(showExamplePlugin: true).save(to: defaults)

        #expect(DeveloperSettings.isExamplePluginEnabled(
            environment: ["BREV_SHOW_EXAMPLE_PLUGIN": "1"],
            defaults: defaults,
            isDeveloperBuild: false
        ) == false)

        #expect(DeveloperSettings.isExamplePluginEnabled(
            environment: [:],
            defaults: defaults,
            isDeveloperBuild: true
        ))

        #expect(DeveloperSettings.isExamplePluginEnabled(
            environment: ["BREV_SHOW_EXAMPLE_PLUGIN": "0"],
            defaults: defaults,
            isDeveloperBuild: true
        ) == false)

        let freshDefaults = try temporaryDefaults()
        #expect(DeveloperSettings.isExamplePluginEnabled(
            environment: [:],
            defaults: freshDefaults,
            isDeveloperBuild: true
        ) == false)

        let exampleContribution = RegisteredContribution(
            pluginID: DeveloperSettings.examplePluginIdentifier,
            definition: ContributionDefinition(
                id: "settings-panel",
                kind: .settingsPanel,
                displayName: "Example Plugin",
                sfSymbolName: "puzzlepiece.extension"
            )
        )
        let customContribution = RegisteredContribution(
            pluginID: "com.thirdparty.plugin",
            definition: ContributionDefinition(
                id: "custom-settings",
                kind: .settingsPanel,
                displayName: "Custom Plugin",
                sfSymbolName: "gearshape"
            )
        )

        let defaultVisible = SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            [exampleContribution, customContribution],
            isDebugBuild: true,
            defaults: freshDefaults,
            environment: [:]
        )
        #expect(defaultVisible.map(\.pluginID) == ["com.thirdparty.plugin"])

        let enabledVisible = SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            [exampleContribution, customContribution],
            isDebugBuild: true,
            defaults: defaults,
            environment: [:]
        )
        #expect(enabledVisible.map(\.pluginID) == [
            DeveloperSettings.examplePluginIdentifier,
            "com.thirdparty.plugin"
        ])

        // iOS default availability omits the Developer section, yet a DEBUG
        // launch with BREV_SHOW_EXAMPLE_PLUGIN=1 must still surface the panel.
        #expect(SettingsSectionAvailability.v1Default.contains(.developer) == false)
        let iosDebugOptedIn = SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            [exampleContribution, customContribution],
            isDebugBuild: true,
            defaults: freshDefaults,
            environment: ["BREV_SHOW_EXAMPLE_PLUGIN": "1"]
        )
        #expect(iosDebugOptedIn.map(\.pluginID) == [
            DeveloperSettings.examplePluginIdentifier,
            "com.thirdparty.plugin"
        ])

        let releaseOptedIn = SettingsPluginVisibilityPolicy.visibleSettingsContributions(
            [exampleContribution, customContribution],
            isDebugBuild: false,
            defaults: defaults,
            environment: ["BREV_SHOW_EXAMPLE_PLUGIN": "1"]
        )
        #expect(releaseOptedIn.map(\.pluginID) == ["com.thirdparty.plugin"])
    }

    @Test("demo launch request is ignored outside developer builds")
    func demoLaunchRequestIsIgnoredOutsideDeveloperBuilds() throws {
        let defaults = try temporaryDefaults()
        DeveloperSettings(demoModeEnabled: true).save(to: defaults)

        #expect(DeveloperSettings.isDemoModeRequested(
            environment: ["BREV_USE_MOCK": "1"],
            defaults: defaults,
            isDeveloperBuild: false
        ) == false)
    }

    @Test("developer builds honor persisted demo mode unless environment overrides it")
    func developerBuildsHonorPersistedDemoMode() throws {
        let defaults = try temporaryDefaults()
        DeveloperSettings(demoModeEnabled: true).save(to: defaults)

        #expect(DeveloperSettings.isDemoModeRequested(
            environment: [:],
            defaults: defaults,
            isDeveloperBuild: true
        ))

        #expect(DeveloperSettings.isDemoModeRequested(
            environment: ["BREV_USE_MOCK": "0"],
            defaults: defaults,
            isDeveloperBuild: true
        ) == false)
    }

    private func temporaryDefaults() throws -> UserDefaults {
        let suiteName = "DeveloperSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
