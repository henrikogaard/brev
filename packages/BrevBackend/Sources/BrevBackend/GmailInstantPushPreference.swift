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

/// Device-local opt-in preference for opening a direct, read-only IMAP `IDLE`
/// wake connection to `imap.gmail.com:993` alongside native Gmail REST sync.
///
/// Kept off by default and excluded from iCloud preference sync and portable
/// `.brevbackup` files so a new external host (`imap.gmail.com`) is never
/// contacted without explicit per-device opt-in.
public enum GmailInstantPushPreference {
    /// `UserDefaults` key storing the device-local opt-in flag.
    public static let userDefaultsKey = "fetch.gmailInstantIdlePushEnabled.v1"

    /// Notification posted on the default center whenever the flag changes.
    public static let didChangeNotification = Notification.Name(
        "eu.brevmail.fetch.gmailInstantIdlePush.changed"
    )

    /// Returns whether direct Gmail IMAP `IDLE` wake notifications are enabled on this device.
    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: userDefaultsKey)
    }

    /// Persists the device-local opt-in flag and notifies active Gmail sessions.
    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: userDefaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: defaults)
    }
}
