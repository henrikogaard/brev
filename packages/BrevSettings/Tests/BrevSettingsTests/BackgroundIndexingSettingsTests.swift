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
import Foundation
import Testing

@Suite("BackgroundIndexingSettings")
struct BackgroundIndexingSettingsTests {
    private func makeDefaults(_ suffix: String) throws -> (UserDefaults, String) {
        let suite = "BackgroundIndexingSettingsTests-\(suffix)-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test("defaults keep background indexing strictly off with conservative sub-options")
    func defaultsAreStrictlyOptIn() throws {
        let (defaults, suite) = try makeDefaults("defaults")
        defer { defaults.removePersistentDomain(forName: suite) }

        let loaded = BackgroundIndexingSettings.load(from: defaults)
        #expect(loaded == .defaults)
        #expect(loaded.isEnabled == false)
        #expect(loaded.windowDays == .days90)
        #expect(loaded.indexAttachments == true)
        #expect(loaded.requireUnmeteredNetworkAndPower == true)
    }

    @Test("settings persist and round-trip across all lookback windows")
    func persistenceRoundTrip() throws {
        let (defaults, suite) = try makeDefaults("roundtrip")
        defer { defaults.removePersistentDomain(forName: suite) }

        for window in BackgroundIndexingWindow.allCases {
            let expected = BackgroundIndexingSettings(
                isEnabled: true,
                windowDays: window,
                indexAttachments: window != .days365,
                requireUnmeteredNetworkAndPower: window == .days30
            )
            expected.save(to: defaults)
            #expect(BackgroundIndexingSettings.load(from: defaults) == expected)
        }
    }

    @Test("SettingsBackupCodec restores preferences without silently enabling background indexing")
    func backupCodecRoundTrip() throws {
        let (sourceDefaults, sourceSuite) = try makeDefaults("backup-src")
        let (targetDefaults, targetSuite) = try makeDefaults("backup-dst")
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        let sourceStore = SettingsPersistenceStore(defaults: sourceDefaults)
        let targetStore = SettingsPersistenceStore(defaults: targetDefaults)
        let custom = BackgroundIndexingSettings(
            isEnabled: true,
            windowDays: .days365,
            indexAttachments: false,
            requireUnmeteredNetworkAndPower: false
        )
        sourceStore.save(custom)

        let payload = SettingsBackupCodec.export(from: sourceStore)
        #expect(payload.backgroundIndexing == BackgroundIndexingBackupSettings(custom))
        #expect(SettingsBackupPayload.knownKeys.contains("backgroundIndexing"))

        // Target starts with default (isEnabled == false): restore must NOT flip isEnabled to true.
        SettingsBackupCodec.apply(payload, to: targetStore, mode: .replace)
        let restored = targetStore.backgroundIndexingSettings()
        #expect(restored.isEnabled == false)
        #expect(restored.windowDays == .days365)
        #expect(restored.indexAttachments == false)
        #expect(restored.requireUnmeteredNetworkAndPower == false)

        // When target already opted in locally, restore preserves local isEnabled == true.
        targetStore.save(BackgroundIndexingSettings(isEnabled: true, windowDays: .days30))
        SettingsBackupCodec.apply(payload, to: targetStore, mode: .replace)
        let preserved = targetStore.backgroundIndexingSettings()
        #expect(preserved.isEnabled == true)
        #expect(preserved.windowDays == .days365)
    }

    @Test("background indexing keys stay excluded from iCloud preference sync")
    func excludedFromICloudPreferenceSync() {
        let syncedKeys = Set(PreferenceSyncAllowlist.keys)
        #expect(!syncedKeys.contains(BackgroundIndexingSettings.Key.isEnabled))
        #expect(!syncedKeys.contains(BackgroundIndexingSettings.Key.windowDays))
        #expect(!syncedKeys.contains(BackgroundIndexingSettings.Key.indexAttachments))
        #expect(!syncedKeys.contains(BackgroundIndexingSettings.Key.requireUnmeteredNetworkAndPower))
    }

    @Test("progress store persists per-account state and clears on account removal")
    @MainActor
    func progressStoreLifecycle() throws {
        let (defaults, suite) = try makeDefaults("progress")
        defer { defaults.removePersistentDomain(forName: suite) }

        let progressStore = BackgroundIndexingProgressStore(defaults: defaults)
        let timestamp = Date(timeIntervalSince1970: 1_750_000_000)
        let progress = BackgroundIndexingAccountProgress(
            indexedBodyMessageIDs: ["m1", "m2"],
            indexedAttachmentMessageIDs: ["m1"],
            ftsIndexedAttachmentIDsByMessage: ["m1": ["a1"]],
            skippedAttachmentIDsByMessage: ["m2": ["a2"]],
            lastIndexedAt: timestamp
        )
        progressStore.save(progress, accountID: "acct-a")
        #expect(progressStore.load(accountID: "acct-a") == progress)
        #expect(progressStore.latestIndexedAt() == timestamp)

        progressStore.clearAttachmentProgress(accountID: "acct-a")
        let afterAttachmentClear = progressStore.load(accountID: "acct-a")
        #expect(afterAttachmentClear.indexedBodyMessageIDs == ["m1", "m2"])
        #expect(afterAttachmentClear.indexedAttachmentMessageIDs.isEmpty)
        #expect(afterAttachmentClear.ftsIndexedAttachmentIDsByMessage.isEmpty)
        #expect(afterAttachmentClear.skippedAttachmentIDsByMessage.isEmpty)

        SettingsPersistenceStore(defaults: defaults).removeAccountScopedState(accountID: "acct-a")
        #expect(progressStore.load(accountID: "acct-a") == .empty)
    }

    @Test("the status says in plain words what the download is doing or waiting for")
    func statusPresentationFormatting() {
        func summary(_ state: BackgroundIndexingState) -> String {
            BackgroundIndexingStatusPresentation.summary(status: BackgroundIndexingStatus(state: state))
        }
        #expect(summary(.idle) == "Starts in a moment.")
        #expect(summary(.running(completed: 5, total: 20)) == "Downloading 5 of 20 messages…")
        #expect(summary(.running(completed: 0, total: 0)) == "Looking for mail to download…")
        #expect(summary(.paused(.offline)) == "Waiting for a connection.")
        #expect(summary(.paused(.meteredNetwork)) == "Waiting for Wi-Fi.")
        #expect(summary(.paused(.lowPowerMode)).contains("Low Power Mode"))
        #expect(summary(.failed("network timeout")).contains("network timeout"))

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let checked = BackgroundIndexingStatus(state: .idle, lastIndexedAt: now.addingTimeInterval(-600))
        #expect(BackgroundIndexingStatusPresentation.summary(status: checked, now: now).hasPrefix("Last checked"))
        let completed = BackgroundIndexingStatus(state: .completed, indexedMessagesCount: 14, indexedAttachmentsCount: 3)
        #expect(BackgroundIndexingStatusPresentation.summary(status: completed) != summary(.completed))
    }

    @Test("only a download that stopped is a problem")
    func problems() {
        #expect(BackgroundIndexingStatusPresentation.isProblem(.failed("network timeout")))
        for state in [BackgroundIndexingState.idle, .running(completed: 1, total: 2), .paused(.offline), .completed] {
            #expect(!BackgroundIndexingStatusPresentation.isProblem(state))
        }
    }

    @Test("settings search finds background indexing")
    func settingsSearchFindsBackgroundIndexing() {
        let results = SettingsSearch.results(for: "recent mail", in: SettingsSearch.entries(availability: .v1Default))
        #expect(results.contains { $0.place == SettingsPlace(.storageDetails) })
    }
}
