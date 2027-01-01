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

/// What the Notifications page says about the system permission, kept apart
/// from the view so every state can be tested.
enum NotificationPanePresentation {
    /// Nil while nothing stands in the way of an alert.
    static func permissionMessage(for status: BrevSettingsNotificationAuthStatus) -> String? {
        switch status {
        case .notDetermined:
            String(localized: "Brev needs your permission to show notifications.", bundle: .module)
        case .denied:
            settingsText(
                mac: String(localized: "Notifications from Brev are turned off in System Settings.", bundle: .module),
                phone: String(localized: "Notifications from Brev are turned off in Settings.", bundle: .module)
            )
        case .provisional:
            String(localized: "Notifications arrive quietly, without a banner or sound.", bundle: .module)
        case .authorized, .ephemeral:
            nil
        }
    }

    /// Nil while iOS lets Brev check for mail when it is closed.
    static func backgroundMessage(for status: BackgroundMailStatus) -> String? {
        switch status {
        case .available:
            nil
        case .lowPowerMode:
            String(localized: "Low Power Mode is on, so you may get no alerts while Brev is closed.", bundle: .module)
        case .off:
            String(localized: "Background App Refresh is off, so you get no alerts while Brev is closed.", bundle: .module)
        case .restricted:
            String(
                localized: "This device doesn't allow Background App Refresh, so you get no alerts while Brev is closed.",
                bundle: .module
            )
        }
    }
}
