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
import Security
import Testing

@Suite("RetiredPushRelayCleanup (#428)")
struct RetiredPushRelayCleanupTests {
    /// Keys the retired push relay settings wrote in earlier builds.
    private static let leftoverKeys = [
        "notifications.pushRelay.isEnabled.v1",
        "notifications.pushRelay.mode.v1",
        "notifications.pushRelay.endpointURL.v1",
        "notifications.pushRelay.webPushDeliveryURL.v1",
        "notifications.pushRelay.enabledAccountIDs.v1",
        "notifications.pushRelay.opaqueAccountTokens.v1",
        "notifications.pushRelay.deviceClientID.v1",
        "notifications.pushRelay.activeRegistration.v1",
        "notifications.pushRelay.subscriptionID.v1",
        "notifications.pushRelay.lastRegisteredAt.v1",
        "notifications.pushRelay.lastRegistrationError.v1",
        "notifications.pushRelay.gmailPubSubTopic.v1",
        "notifications.pushRelay.watchExpirations.v1",
        "notifications.pushRelay.lastSyncedDeviceTokenDigest.v1"
    ]

    @Test("removes leftover relay preferences and Keychain secrets, keeps other settings, and runs once")
    func removesLeftoversOnce() throws {
        let suiteName = "RetiredPushRelayCleanup-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for key in Self.leftoverKeys {
            defaults.set("leftover", forKey: key)
        }
        defaults.set(true, forKey: NotificationSettings.Key.notificationsEnabled)
        var deletedServices: [String] = []

        let didFinish = RetiredPushRelayCleanup.run(
            defaults: defaults,
            keychainService: "eu.brevmail.test.pushRelay"
        ) { service in
            deletedServices.append(service)
            return errSecSuccess
        }

        #expect(didFinish)
        #expect(deletedServices == ["eu.brevmail.test.pushRelay"])
        for key in Self.leftoverKeys {
            #expect(defaults.object(forKey: key) == nil, "\(key) should be removed")
        }
        #expect(defaults.bool(forKey: NotificationSettings.Key.notificationsEnabled))

        // A finished cleanup never touches the Keychain again.
        defaults.set("late", forKey: "notifications.pushRelay.isEnabled.v1")
        #expect(RetiredPushRelayCleanup.run(defaults: defaults, keychainService: "unused") { _ in
            Issue.record("Keychain cleanup should run only once")
            return errSecSuccess
        })
    }

    @Test("an empty Keychain counts as cleaned")
    func emptyKeychainCountsAsCleaned() throws {
        let suiteName = "RetiredPushRelayCleanupEmpty-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(RetiredPushRelayCleanup.run(defaults: defaults, keychainService: "svc") { _ in errSecItemNotFound })
        #expect(RetiredPushRelayCleanup.run(defaults: defaults, keychainService: "svc") { _ in
            Issue.record("Keychain cleanup should not repeat after success")
            return errSecSuccess
        })
    }

    @Test("a failed Keychain delete retries on the next launch")
    func failedKeychainDeleteRetries() throws {
        let suiteName = "RetiredPushRelayCleanupRetry-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "notifications.pushRelay.isEnabled.v1")

        #expect(!RetiredPushRelayCleanup.run(defaults: defaults, keychainService: "svc") { _ in
            errSecInteractionNotAllowed
        })
        // Preferences are local and go at once; only the Keychain step retries.
        #expect(defaults.object(forKey: "notifications.pushRelay.isEnabled.v1") == nil)

        var attempts = 0
        #expect(RetiredPushRelayCleanup.run(defaults: defaults, keychainService: "svc") { _ in
            attempts += 1
            return errSecSuccess
        })
        #expect(attempts == 1)
    }
}
