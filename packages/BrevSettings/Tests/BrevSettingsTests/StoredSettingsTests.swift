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

/// Pages keep their settings while they are open, and several can show parts of the same ones.
@Suite("Stored settings on open pages")
@MainActor
struct StoredSettingsTests {
    /// One page that shows the settings for notifications.
    private struct Page {
        @StoredSettings var settings: NotificationSettings

        init(_ store: SettingsPersistenceStore) { _settings = StoredSettings(store) }

        func choose(_ change: (inout NotificationSettings) -> Void) { $settings.update(change) }
    }

    @Test("a choice is saved on top of what another page has stored since")
    func openPagesDoNotUndoEachOther() throws {
        let suite = "Stored-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        NotificationSettings.defaults.save(to: defaults)

        // Both were opened before either was changed.
        let (first, second) = (Page(store), Page(store))
        first.choose { $0.soundEnabled.toggle() }
        second.choose { $0.showPreviews.toggle() }

        let stored = NotificationSettings.load(from: defaults)
        #expect(stored.soundEnabled != NotificationSettings.defaults.soundEnabled)
        #expect(stored.showPreviews != NotificationSettings.defaults.showPreviews)
    }
}
