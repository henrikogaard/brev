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
import BrevBackend
@testable import BrevSettings
import BrevThemes
import SwiftUI
import Testing

/// The switches for background indexing in each of their states. The page they are on shows only the first.
@Suite("Background indexing settings macOS snapshots", .serialized)
@MainActor
struct BackgroundIndexingSettingsSnapshotTests {
    private static let now = Date(timeIntervalSince1970: 1_750_000_000)

    @Test("disabled state renders single opt-in toggle")
    func off() async throws {
        try await snapshot("off", settings: .defaults, status: .idle, height: 150, showing: "Index recent mail")
    }

    @Test("enabled running state renders window, toggles, progress, and actions")
    func running() async throws {
        let status = BackgroundIndexingStatus(
            state: .running(completed: 12, total: 40), indexedMessagesCount: 12, indexedAttachmentsCount: 4,
            pendingCount: 28, lastIndexedAt: Self.now.addingTimeInterval(-600)
        )
        try await snapshot(
            "running", settings: Self.enabled(.days90), status: status, height: 450, showing: "12 of 40"
        )
    }

    @Test("paused state says what holds it back and offers to resume")
    func paused() async throws {
        let status = BackgroundIndexingStatus(
            state: .paused(.lowPowerMode), indexedMessagesCount: 24, indexedAttachmentsCount: 6,
            pendingCount: 16, lastIndexedAt: Self.now.addingTimeInterval(-3600)
        )
        try await snapshot(
            "paused", settings: Self.enabled(.days365), status: status, height: 450, showing: "Low Power Mode"
        )
    }

    private static func enabled(_ window: BackgroundIndexingWindow) -> BackgroundIndexingSettings {
        BackgroundIndexingSettings(
            isEnabled: true, windowDays: window, indexAttachments: true, requireUnmeteredNetworkAndPower: true
        )
    }

    private func snapshot(
        _ name: String, settings: BackgroundIndexingSettings, status: BackgroundIndexingStatus,
        height: CGFloat, showing text: String, testName: String = #function
    ) async throws {
        let suite = "BackgroundIndexing-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.save(to: defaults)

        for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
            let group = BackgroundIndexingSettingsGroup(
                settingsStore: SettingsPersistenceStore(defaults: defaults),
                statusModel: BackgroundIndexingStatusModel(status: status),
                referenceDate: Self.now
            )
            .padding(24)
            .frame(width: 600, height: height, alignment: .topLeading)
            .defaultAppStorage(defaults)
            let image = try await LoadedSettingsImage.capture(
                MacSettingsFixture.host(group, theme: theme), size: CGSize(width: 600, height: height), showing: text
            )
            LoadedSettingsImage.assert(
                image, named: name + (theme.mode == .dark ? "-dark" : "-light"), testName: testName
            )
        }
    }
}
#endif
