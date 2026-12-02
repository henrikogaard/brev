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

import Foundation

public extension Notification.Name {
    /// Posted when the device-local Spotlight indexing preference changes on `UserDefaults.standard`.
    static let brevSpotlightIndexingSettingsDidChange = Notification.Name(
        "eu.brevmail.settings.spotlightIndexing.changed"
    )
}

/// Per-device opt-in for on-device CoreSpotlight indexing of cached mail.
///
/// Deliberately excluded from iCloud preference sync (`PreferenceSyncAllowlist`)
/// and `.brevbackup` exports/restores so enabling Spotlight indexing on one
/// device never silently enables it on another.
public struct SpotlightIndexingSettings: Equatable, Sendable {
    /// Storage keys in local `UserDefaults`.
    public enum Key {
        /// Boolean opt-in flag (`false` by default).
        public static let isEnabled = "privacy.spotlightIndexing.enabled"
    }

    /// `true` when the user opted in to indexing already-cached mail headers in Spotlight on this device.
    public var isEnabled: Bool

    /// Default settings keep Spotlight indexing turned off.
    public static let defaults = SpotlightIndexingSettings(isEnabled: false)

    /// Creates device-local Spotlight indexing settings.
    /// - Parameter isEnabled: Whether on-device Spotlight indexing is enabled (`false` by default).
    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    /// Loads Spotlight indexing settings from local defaults, failing closed on missing or non-boolean values.
    public static func load(from defaults: UserDefaults = .standard) -> SpotlightIndexingSettings {
        guard let stored = defaults.object(forKey: Key.isEnabled) as? Bool else {
            return Self.defaults
        }
        return SpotlightIndexingSettings(isEnabled: stored)
    }

    /// Persists the Spotlight indexing preference to local defaults and notifies listeners on `.standard`.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Key.isEnabled)
        if defaults === UserDefaults.standard {
            NotificationCenter.default.post(
                name: .brevSpotlightIndexingSettingsDidChange,
                object: nil
            )
        }
    }
}
