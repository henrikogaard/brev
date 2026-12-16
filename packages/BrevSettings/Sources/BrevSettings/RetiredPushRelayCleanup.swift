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
import Security

/// Deletes the preferences and Keychain secrets that the retired closed-app
/// push relay left on devices running earlier builds (#428). Local only: it
/// never contacts a relay, Apple, or a mail provider. Gmail watches registered
/// by earlier builds are left to expire on their own within seven days.
public enum RetiredPushRelayCleanup {
    private static let retiredDefaultsPrefix = "notifications.pushRelay."
    private static let completionKey = "notifications.retiredRelayCleanup.v1"

    /// Keychain service the retired relay stored bearer tokens and WebPush keys under.
    public static var defaultKeychainService: String {
        "\(Bundle.main.bundleIdentifier ?? "eu.brevmail.brev").pushRelay"
    }

    /// Removes leftover relay state once per install.
    ///
    /// Preferences are removed on every incomplete pass. The pass is marked
    /// done only when the Keychain delete succeeds or finds nothing, so a
    /// locked Keychain is retried on the next launch.
    /// - Parameters:
    ///   - defaults: The preference store the relay settings lived in.
    ///   - keychainService: The Keychain service to clear.
    ///   - deleteKeychainItems: Deletes every generic password for a service; tests inject a fake.
    /// - Returns: `true` when nothing is left to clean.
    @discardableResult
    public static func run(
        defaults: UserDefaults = .standard,
        keychainService: String = defaultKeychainService,
        deleteKeychainItems: (String) -> OSStatus = deleteGenericPasswords(service:)
    ) -> Bool {
        guard !defaults.bool(forKey: completionKey) else { return true }

        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(retiredDefaultsPrefix) {
            defaults.removeObject(forKey: key)
        }
        let status = deleteKeychainItems(keychainService)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        defaults.set(true, forKey: completionKey)
        return true
    }

    /// Deletes every generic-password Keychain item stored under `service`.
    public static func deleteGenericPasswords(service: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        return SecItemDelete(query as CFDictionary)
    }
}
