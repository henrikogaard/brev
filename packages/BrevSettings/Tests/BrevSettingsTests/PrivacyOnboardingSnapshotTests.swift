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

#if os(macOS)
import AppKit
import BrevAI
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SwiftUI
import Testing

@Suite("Privacy onboarding sheet macOS snapshots", .serialized)
@MainActor
struct PrivacyOnboardingSnapshotTests {
    @Test("everything is off the first time", arguments: ["light", "dark"])
    func firstRun(_ mode: String) async throws {
        try await snapshot(mode, startsWith: .allOff, canUseAppleIntelligence: true, opensFrom: .firstRun)
    }

    @Test("opened from Settings, it shows what is on, and why Apple Intelligence can't be", arguments: ["light", "dark"])
    func review(_ mode: String) async throws {
        var choices = PrivacyOnboardingChoices.allOff
        choices.useDomainAvatars = true
        choices.allowRemoteContentForTrustedSenders = true
        choices.iCloudPreferenceSyncEnabled = true
        choices.backgroundIndexingEnabled = true
        try await snapshot(mode, startsWith: choices, canUseAppleIntelligence: false, opensFrom: .reviewFromSettings)
    }

    private func snapshot(
        _ mode: String, startsWith choices: PrivacyOnboardingChoices, canUseAppleIntelligence: Bool,
        opensFrom origin: PrivacyOnboardingMode, testName: String = #function
    ) async throws {
        let suite = "PrivacyOnboardingSnapshotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        let availability: AppleIntelligenceAvailability = canUseAppleIntelligence ? .available : .deviceNotEligible
        choices.apply(to: store, relativeTo: .allOff, appleIntelligenceAvailability: availability)

        let sheet = PrivacyOnboardingSheet(
            mode: origin, settingsStore: store, appleIntelligenceAvailability: availability, onAvatarPreferencesChanged: { _ in }
        )
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(sheet.brevPreferenceStore(defaults), theme: mode == "dark" ? .brevMonoDark : .brevMonoLight),
            size: CGSize(width: 560, height: 720), showing: "Load images from people I know"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: testName)
    }
}
#endif
