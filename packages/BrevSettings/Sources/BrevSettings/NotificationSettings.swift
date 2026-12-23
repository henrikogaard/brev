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
import UserNotifications

public extension Notification.Name {
    static let brevNotificationSettingsDidChange = Notification.Name(
        "eu.brevmail.settings.notifications.changed"
    )
}

public enum NotificationBadgePolicy: String, CaseIterable, Sendable, Codable {
    case allUnread
    case inboxUnread
    case selectedSources
    case off

    var title: String {
        switch self {
        case .allUnread: return String(localized: "All unread", bundle: .module)
        case .inboxUnread: return String(localized: "Inbox unread", bundle: .module)
        case .selectedSources: return String(localized: "Selected accounts", bundle: .module)
        case .off: return String(localized: "Off", bundle: .module)
        }
    }

    var subtitle: String {
        switch self {
        case .allUnread:
            return String(localized: "Count unread mail across every visible folder.", bundle: .module)
        case .inboxUnread:
            return String(localized: "Count unread mail in Inbox folders only.", bundle: .module)
        case .selectedSources:
            return String(localized: "Count unread mail only for accounts enabled below.", bundle: .module)
        case .off:
            return String(localized: "Do not show unread badges.", bundle: .module)
        }
    }
}

/// Controls which incoming Inbox messages produce a new-mail alert.
public enum NotificationAlertFilter: String, CaseIterable, Sendable, Codable, Identifiable {
    case allInbox
    case primaryAndVIPs
    case vipsOnly

    public var id: String { rawValue }

    /// Short picker label shown in Settings → Notifications.
    public var title: String {
        switch self {
        case .allInbox:
            return String(localized: "All Inbox mail", bundle: .module)
        case .primaryAndVIPs:
            return String(localized: "People & VIPs", bundle: .module)
        case .vipsOnly:
            return String(localized: "VIPs only", bundle: .module)
        }
    }

    /// One-line description of what triggers an alert under this filter.
    public var subtitle: String {
        switch self {
        case .allInbox:
            return String(localized: "Alert for every new message arriving in Inbox.", bundle: .module)
        case .primaryAndVIPs:
            return String(
                localized: "Alert for direct messages and VIP senders, skipping newsletters and automated updates.",
                bundle: .module
            )
        case .vipsOnly:
            return String(localized: "Alert only when a VIP sender emails you.", bundle: .module)
        }
    }
}

/// The device's incoming mail tone. Quiet hours and account overrides still decide whether to play it.
public enum NewMailSound: String, CaseIterable, Codable, Sendable {
    case system
    case chime
    case ripple
    case tap

    /// Localized name used by the notification picker.
    public var title: String {
        switch self {
        case .system: String(localized: "System Default", bundle: .module)
        case .chime: String(localized: "Chime", bundle: .module)
        case .ripple: String(localized: "Ripple", bundle: .module)
        case .tap: String(localized: "Tap", bundle: .module)
        }
    }

    var fileName: String? {
        switch self {
        case .system: nil
        case .chime: "BrevChime.wav"
        case .ripple: "BrevRipple.wav"
        case .tap: "BrevTap.wav"
        }
    }

    /// Reads only the tone so delivery does not decode all account overrides for each message.
    public static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: NotificationSettings.Key.newMailSound).flatMap(Self.init(rawValue:)) ?? .system
    }

    /// Lets the system play the alert once, falling back to its default if a resource is missing.
    public func notificationSound(enabled: Bool, bundle: Bundle = .main) -> UNNotificationSound? {
        guard enabled else { return nil }
        guard let fileName, bundle.url(forResource: fileName, withExtension: nil) != nil else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(rawValue: fileName))
    }
}

public struct NotificationSettings: Equatable, Sendable, Codable {
    public struct AccountOverride: Codable, Equatable, Sendable, Identifiable {
        public var id: String { accountID }

        public var accountID: String
        public var notificationsEnabled: Bool
        public var badgeEnabled: Bool
        public var soundEnabled: Bool
    }

    public enum Key {
        // Keep the existing storage key so users' notification preference
        // survives the remote-push retirement (ADR-0037).
        static let notificationsEnabled = "notifications.pushEnabled"
        static let badgeEnabled = "notifications.badgeEnabled"
        static let badgePolicy = "notifications.badgePolicy"
        static let soundEnabled = "notifications.soundEnabled"
        static let newMailSound = "notifications.newMailSound"
        static let showPreviews = "notifications.showPreviews"
        static let accountOverrides = "notifications.accountOverrides"
        static let quietHoursEnabled = "notifications.quietHoursEnabled"
        static let quietHoursStart = "notifications.quietHoursStart"
        static let quietHoursEnd = "notifications.quietHoursEnd"
        static let alertFilter = "notifications.alertFilter"
        // Per-device process behavior (ADR-0075): deliberately not part of the
        // ADR-0056 iCloud key-value allowlist in `PreferenceSyncAllowlist`.
        static let backgroundMailEnabled = "notifications.backgroundMailEnabled"
        static let launchAtLogin = "notifications.launchAtLogin"
        static let newMailPanelEnabled = "notifications.newMailPanelEnabled"
    }

    /// Stable `UserDefaults` key for background mail presence (`@AppStorage` binding).
    public static let backgroundMailEnabledStorageKey = Key.backgroundMailEnabled

    public var notificationsEnabled: Bool
    public var badgeEnabled: Bool
    public var badgePolicy: NotificationBadgePolicy
    public var soundEnabled: Bool
    public var showPreviews: Bool
    public var accountOverrides: [String: AccountOverride]
    public var quietHoursEnabled: Bool
    public var quietHoursStart: Int
    public var quietHoursEnd: Int
    /// Controls which incoming Inbox messages produce alerts (defaults to all Inbox mail).
    public var alertFilter: NotificationAlertFilter = .allInbox
    /// Keeps the fetch loop and menu-bar status alive with no window open
    /// (ADR-0075). macOS only; off by default.
    public var backgroundMailEnabled = false
    /// Records that the user asked for launch-at-login. The rendered state
    /// always comes from `SMAppService.mainApp.status`, not this flag.
    public var launchAtLoginRequested = false
    /// Opt-in macOS drop-down panel at the top of the screen for incoming
    /// messages with quick Archive, Mark as read, and Reply buttons (#307).
    /// Off by default; per-device only.
    public var newMailPanelEnabled = false
    /// Incoming mail tone for this device, independent of muting or restoring a backup.
    public var newMailSound: NewMailSound = .system

    public static let defaults = NotificationSettings(
        notificationsEnabled: true,
        badgeEnabled: true,
        badgePolicy: .inboxUnread,
        soundEnabled: true,
        showPreviews: true,
        accountOverrides: [:],
        quietHoursEnabled: false,
        quietHoursStart: 22,
        quietHoursEnd: 7,
        alertFilter: .allInbox
    )

    public var quietHoursStartLabel: String {
        formatHour(quietHoursStart)
    }

    public var quietHoursEndLabel: String {
        formatHour(quietHoursEnd)
    }

    public static func load(from defaults: UserDefaults = .standard) -> NotificationSettings {
        NotificationSettings(
            notificationsEnabled: bool(
                for: Key.notificationsEnabled,
                defaultValue: Self.defaults.notificationsEnabled,
                defaults: defaults
            ),
            badgeEnabled: bool(
                for: Key.badgeEnabled,
                defaultValue: Self.defaults.badgeEnabled,
                defaults: defaults
            ),
            badgePolicy: enumValue(
                NotificationBadgePolicy.self,
                for: Key.badgePolicy,
                defaultValue: Self.defaults.badgePolicy,
                defaults: defaults
            ),
            soundEnabled: bool(
                for: Key.soundEnabled,
                defaultValue: Self.defaults.soundEnabled,
                defaults: defaults
            ),
            showPreviews: bool(
                for: Key.showPreviews,
                defaultValue: Self.defaults.showPreviews,
                defaults: defaults
            ),
            accountOverrides: accountOverrides(from: defaults),
            quietHoursEnabled: bool(
                for: Key.quietHoursEnabled,
                defaultValue: Self.defaults.quietHoursEnabled,
                defaults: defaults
            ),
            quietHoursStart: defaults.object(forKey: Key.quietHoursStart) != nil
                ? defaults.integer(forKey: Key.quietHoursStart) : Self.defaults.quietHoursStart,
            quietHoursEnd: defaults.object(forKey: Key.quietHoursEnd) != nil
                ? defaults.integer(forKey: Key.quietHoursEnd) : Self.defaults.quietHoursEnd,
            alertFilter: enumValue(
                NotificationAlertFilter.self,
                for: Key.alertFilter,
                defaultValue: Self.defaults.alertFilter,
                defaults: defaults
            ),
            backgroundMailEnabled: bool(
                for: Key.backgroundMailEnabled,
                defaultValue: Self.defaults.backgroundMailEnabled,
                defaults: defaults
            ),
            launchAtLoginRequested: bool(
                for: Key.launchAtLogin,
                defaultValue: Self.defaults.launchAtLoginRequested,
                defaults: defaults
            ),
            newMailPanelEnabled: bool(
                for: Key.newMailPanelEnabled,
                defaultValue: Self.defaults.newMailPanelEnabled,
                defaults: defaults
            ),
            newMailSound: NewMailSound.load(from: defaults)
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(notificationsEnabled, forKey: Key.notificationsEnabled)
        defaults.set(badgeEnabled, forKey: Key.badgeEnabled)
        defaults.set(badgePolicy.rawValue, forKey: Key.badgePolicy)
        defaults.set(soundEnabled, forKey: Key.soundEnabled)
        defaults.set(newMailSound.rawValue, forKey: Key.newMailSound)
        defaults.set(showPreviews, forKey: Key.showPreviews)
        if let data = try? JSONEncoder().encode(accountOverrides) {
            defaults.set(data, forKey: Key.accountOverrides)
        }
        defaults.set(quietHoursEnabled, forKey: Key.quietHoursEnabled)
        defaults.set(quietHoursStart, forKey: Key.quietHoursStart)
        defaults.set(quietHoursEnd, forKey: Key.quietHoursEnd)
        defaults.set(alertFilter.rawValue, forKey: Key.alertFilter)
        defaults.set(backgroundMailEnabled, forKey: Key.backgroundMailEnabled)
        defaults.set(launchAtLoginRequested, forKey: Key.launchAtLogin)
        defaults.set(newMailPanelEnabled, forKey: Key.newMailPanelEnabled)
    }

    public mutating func setAccountOverride(
        accountID: String,
        notificationsEnabled: Bool,
        badgeEnabled: Bool,
        soundEnabled: Bool
    ) {
        accountOverrides[accountID] = AccountOverride(
            accountID: accountID,
            notificationsEnabled: notificationsEnabled,
            badgeEnabled: badgeEnabled,
            soundEnabled: soundEnabled
        )
    }

    public mutating func removeAccountOverride(accountID: String) {
        accountOverrides.removeValue(forKey: accountID)
    }

    public func accountOverride(for accountID: String) -> AccountOverride {
        accountOverrides[accountID] ?? AccountOverride(
            accountID: accountID,
            notificationsEnabled: true,
            badgeEnabled: true,
            soundEnabled: true
        )
    }

    private static func bool(
        for key: String,
        defaultValue: Bool,
        defaults: UserDefaults
    ) -> Bool {
        guard let value = defaults.object(forKey: key) as? Bool else { return defaultValue }
        return value
    }

    private static func enumValue<Value>(
        _ type: Value.Type,
        for key: String,
        defaultValue: Value,
        defaults: UserDefaults
    ) -> Value where Value: RawRepresentable, Value.RawValue == String {
        guard let rawValue = defaults.string(forKey: key),
              let value = Value(rawValue: rawValue) else {
            return defaultValue
        }
        return value
    }

    private static func accountOverrides(from defaults: UserDefaults) -> [String: AccountOverride] {
        guard let data = defaults.data(forKey: Key.accountOverrides),
              let overrides = try? JSONDecoder().decode([String: AccountOverride].self, from: data) else {
            return Self.defaults.accountOverrides
        }
        return overrides
    }

    private func formatHour(_ hour: Int) -> String {
        Self.hourLabel(hour)
    }

    /// On-the-hour label for a 0...23 value, for the quiet-hours pickers.
    public static func hourLabel(_ hour: Int) -> String {
        let clamped = hour % 24
        if clamped == 0 { return String(localized: "12:00 AM", bundle: .module) }
        if clamped == 12 { return String(localized: "12:00 PM", bundle: .module) }
        if clamped < 12 { return String(localized: "\(clamped):00 AM", bundle: .module) }
        return String(localized: "\(clamped - 12):00 PM", bundle: .module)
    }
}
