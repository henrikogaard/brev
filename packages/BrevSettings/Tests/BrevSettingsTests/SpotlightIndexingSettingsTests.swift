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

import BrevBackend
@testable import BrevSettings
import Foundation
import Testing

@Suite("SpotlightIndexingSettings")
struct SpotlightIndexingSettingsTests {
    @Test("Spotlight indexing defaults to off")
    func defaultsOff() throws {
        let suite = "SpotlightIndexingSettings-defaults-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!SpotlightIndexingSettings.defaults.isEnabled)
        #expect(!SpotlightIndexingSettings.load(from: defaults).isEnabled)
        #expect(!SettingsPersistenceStore(defaults: defaults).spotlightIndexingSettings().isEnabled)
    }

    @Test("Persistence writes only the supplied local defaults and fails closed on malformed values")
    func persistenceAndFailClosed() throws {
        let suite = "SpotlightIndexingSettings-persist-\(UUID().uuidString)"
        let otherSuite = suite + "-other"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let other = try #require(UserDefaults(suiteName: otherSuite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            other.removePersistentDomain(forName: otherSuite)
        }

        let standardBefore = UserDefaults.standard.object(forKey: SpotlightIndexingSettings.Key.isEnabled) as? NSObject
        let store = SettingsPersistenceStore(defaults: defaults)
        store.save(SpotlightIndexingSettings(isEnabled: true))

        #expect(SpotlightIndexingSettings.load(from: defaults).isEnabled)
        #expect(store.spotlightIndexingSettings().isEnabled)
        #expect(!SpotlightIndexingSettings.load(from: other).isEnabled)
        #expect(UserDefaults.standard.object(forKey: SpotlightIndexingSettings.Key.isEnabled) as? NSObject == standardBefore)

        store.save(SpotlightIndexingSettings(isEnabled: false))
        #expect(!SpotlightIndexingSettings.load(from: defaults).isEnabled)

        defaults.set("yes", forKey: SpotlightIndexingSettings.Key.isEnabled)
        #expect(!SpotlightIndexingSettings.load(from: defaults).isEnabled)
    }

    @Test("Excluded from iCloud preference sync allowlist and backup payloads", arguments: [BackupRestoreMode.merge, .replace])
    func excludedFromSyncAndBackup(_ mode: BackupRestoreMode) throws {
        let suite = "SpotlightIndexingSettings-backup-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!PreferenceSyncAllowlist.keys.contains(SpotlightIndexingSettings.Key.isEnabled))
        #expect(!SettingsBackupPayload.knownKeys.contains("spotlightIndexing"))

        let store = SettingsPersistenceStore(defaults: defaults)
        let relatedConsent = RelatedConversationConsentStore(defaults: defaults)
        store.save(SpotlightIndexingSettings(isEnabled: true))

        let exported = SettingsBackupCodec.export(from: store, consentStore: relatedConsent)
        let data = try JSONEncoder().encode(exported)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("spotlightIndexing"))
        #expect(!json.contains(SpotlightIndexingSettings.Key.isEnabled))

        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["spotlightIndexing"] = ["isEnabled": false]
        object[SpotlightIndexingSettings.Key.isEnabled] = false
        let imported = try JSONDecoder().decode(
            SettingsBackupPayload.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        SettingsBackupCodec.apply(imported, to: store, mode: mode, consentStore: relatedConsent)
        #expect(store.spotlightIndexingSettings().isEnabled)

        defaults.removeObject(forKey: SpotlightIndexingSettings.Key.isEnabled)
        var enableObject = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        enableObject["spotlightIndexing"] = ["isEnabled": true]
        enableObject[SpotlightIndexingSettings.Key.isEnabled] = true
        let enableImported = try JSONDecoder().decode(
            SettingsBackupPayload.self,
            from: JSONSerialization.data(withJSONObject: enableObject)
        )
        SettingsBackupCodec.apply(enableImported, to: store, mode: mode, consentStore: relatedConsent)
        #expect(defaults.object(forKey: SpotlightIndexingSettings.Key.isEnabled) == nil)
        #expect(!store.spotlightIndexingSettings().isEnabled)
    }
}
