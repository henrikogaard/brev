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

@Suite("Closed-app push relay settings & controller (#11)")
struct PushRelaySettingsTests {
    @Test("defaults are strictly off and round-trip locally without secrets or raw emails")
    @MainActor
    func defaultsOffAndLocalRoundTrip() throws {
        let suite = "PushRelaySettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Local on-device notifications default on; closed-app push relay stays strictly opt-in (off).
        #expect(NotificationSettings.defaults.notificationsEnabled)

        var settings = PushRelaySettings.load(from: defaults)
        #expect(!settings.isEnabled)
        #expect(settings.mode == .userHostedRelay)
        #expect(settings.endpointURLString.isEmpty)
        #expect(settings.webPushDeliveryURLString.isEmpty)
        #expect(settings.enabledAccountIDs.isEmpty)
        #expect(settings.opaqueAccountTokens.isEmpty)
        #expect(settings.activeRegistration == nil)
        #expect(settings.lastRegistrationError == nil)

        let imapID = BrevAccount.imapSMTPAccountID(forEmailAddress: "alice@northwind.example")
        settings.setAccount(imapID, enabled: true)
        #expect(!settings.isAccountEnabled(imapID)) // Master switch is still off.

        let opaqueToken = settings.opaqueToken(forAccountID: imapID)
        #expect(opaqueToken.hasPrefix("acct-"))
        #expect(!opaqueToken.contains("alice"))
        #expect(!opaqueToken.contains("northwind"))
        #expect(settings.resolveAccountID(forOpaqueToken: opaqueToken) == imapID)

        settings.isEnabled = true
        settings.mode = .jmapWebPush
        settings.endpointURLString = "https://jmap.example.com/api/"
        settings.webPushDeliveryURLString = "https://webpush.example.com/push/dev1"
        settings.activeRegistration = ActivePushRelayRegistration(
            mode: .jmapWebPush,
            endpointURLString: "https://jmap.example.com/api/",
            webPushDeliveryURLString: "https://webpush.example.com/push/dev1",
            subscriptionID: "sub-42",
            state: .pendingVerification,
            registeredAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        #expect(settings.isAccountEnabled(imapID))
        settings.save(to: defaults)

        let reloaded = PushRelaySettings.load(from: defaults)
        #expect(reloaded.isEnabled)
        #expect(reloaded.mode == .jmapWebPush)
        #expect(reloaded.endpointURLString == "https://jmap.example.com/api/")
        #expect(reloaded.webPushDeliveryURLString == "https://webpush.example.com/push/dev1")
        #expect(reloaded.enabledAccountIDs == [imapID])
        #expect(reloaded.resolveAccountID(forOpaqueToken: opaqueToken) == imapID)
        #expect(reloaded.activeRegistration?.subscriptionID == "sub-42")
        #expect(reloaded.activeRegistration?.state == .pendingVerification)
        #expect(!reloaded.deviceClientID.isEmpty)

        // Removing an account clears both its opt-in and opaque token mapping.
        let store = SettingsPersistenceStore(defaults: defaults)
        store.removeAccountScopedState(accountID: imapID)
        let afterRemoval = PushRelaySettings.load(from: defaults)
        #expect(!afterRemoval.enabledAccountIDs.contains(imapID))
        #expect(afterRemoval.resolveAccountID(forOpaqueToken: opaqueToken) == nil)
    }

    @Test("push relay settings are excluded from settings backups and iCloud preference sync")
    func excludedFromBackupAndPreferenceSync() throws {
        let suite = "PushRelayBackupExclusion-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var settings = PushRelaySettings.defaults
        settings.isEnabled = true
        settings.mode = .userHostedRelay
        settings.endpointURLString = "https://private-relay.example.net/hook"
        settings.setAccount("acct-push-only", enabled: true)
        settings.activeRegistration = ActivePushRelayRegistration(
            mode: .userHostedRelay,
            endpointURLString: "https://private-relay.example.net/hook",
            subscriptionID: "sub-device-local",
            state: .active
        )
        settings.save(to: defaults)

        let store = SettingsPersistenceStore(defaults: defaults)
        let relatedConsent = RelatedConversationConsentStore(defaults: defaults)
        let backup = SettingsBackupCodec.export(
            from: store,
            consentStore: relatedConsent,
            accountIDs: ["acct-push-only"]
        )
        let encoded = try JSONEncoder().encode(backup)
        let jsonText = String(decoding: encoded, as: UTF8.self)
        #expect(!jsonText.contains("pushRelay"))
        #expect(!jsonText.contains("private-relay.example.net"))
        #expect(!jsonText.contains("acct-push-only"))
        #expect(!jsonText.contains("sub-device-local"))

        let syncAllowlist = PreferenceSyncAllowlist.keys
        for key in [
            PushRelaySettings.Key.isEnabled,
            PushRelaySettings.Key.mode,
            PushRelaySettings.Key.endpointURLString,
            PushRelaySettings.Key.webPushDeliveryURLString,
            PushRelaySettings.Key.enabledAccountIDs,
            PushRelaySettings.Key.opaqueAccountTokens,
            PushRelaySettings.Key.deviceClientID,
            PushRelaySettings.Key.activeRegistration,
            PushRelaySettings.Key.subscriptionID,
            PushRelaySettings.Key.lastRegisteredAt,
            PushRelaySettings.Key.lastRegistrationError
        ] {
            #expect(!syncAllowlist.contains(key))
        }
    }

    @Test("secret store scopes bearer tokens strictly by normalized relay origin")
    func secretStoreOriginScoping() throws {
        let secretStore = InMemoryPushRelaySecretStore()
        try secretStore.saveBearerToken("token-for-a", forOrigin: "https://RELAY-A.example.com:443/v1/push")
        #expect(try secretStore.bearerToken(forOrigin: "https://relay-a.example.com/other") == "token-for-a")
        #expect(try secretStore.bearerToken(forOrigin: "https://relay-b.example.com/v1/push") == nil)
        #expect(try secretStore.bearerToken(forOrigin: "https://relay-a.example.com:8443/v1/push") == nil)

        let firstKey = try secretStore.loadOrCreateEncryptionKeyMaterial()
        let secondKey = try secretStore.loadOrCreateEncryptionKeyMaterial()
        #expect(firstKey == secondKey)

        try secretStore.saveBearerToken("   ", forOrigin: "https://relay-a.example.com")
        #expect(try secretStore.bearerToken(forOrigin: "https://relay-a.example.com") == nil)

        try secretStore.clearAll()
        #expect(try secretStore.encryptionKeyMaterial() == nil)
    }

    @Test("invalid or credential-bearing URLs are never persisted to UserDefaults")
    @MainActor
    func credentialBearingURLsNeverPersistToUserDefaults() throws {
        let suite = "PushRelayCredentialURL-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsPersistenceStore(defaults: defaults)
        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore()
        )
        controller.updateEndpointDraft("https://user:supersecretpass@relay.example.com/push")
        controller.updateWebPushDeliveryURLDraft("https://alice:anothersecret@webpush.example.com/dev")

        #expect(controller.endpointValidationError != nil)
        #expect(defaults
            .string(forKey: PushRelaySettings.Key.endpointURLString) != "https://user:supersecretpass@relay.example.com/push")
        let allDefaultsText = String(describing: defaults.dictionaryRepresentation())
        #expect(!allDefaultsText.contains("supersecretpass"))
        #expect(!allDefaultsText.contains("anothersecret"))
    }

    @Test("controller blocks registration without a real APNs token and never sends raw email IDs")
    @MainActor
    func requiresRealAPNSTokenAndSendsOpaqueTokensOnly() async throws {
        let suite = "PushRelayOpaqueAndAPNS-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let imapAccountID = BrevAccount.imapSMTPAccountID(forEmailAddress: "henrik@northwind.example")
        let store = SettingsPersistenceStore(defaults: defaults)

        // 1. Without a real APNs device token, user-hosted relay cannot register and makes zero calls.
        let unprovisionedTransport = SequencedPushTransport(responses: [])
        let unprovisioned = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: unprovisionedTransport),
            devicePushTokenProvider: { nil }
        )
        await unprovisioned.setEnabled(true)
        unprovisioned.updateEndpointDraft("https://relay.example.com/register")
        unprovisioned.setAccount(imapAccountID, enabled: true)
        #expect(!unprovisioned.canRegister)
        await unprovisioned.register()
        #expect(await unprovisionedTransport.requests().isEmpty)

        // 2. With a real APNs token, registration succeeds and sends ONLY opaque `acct-<uuid>` tokens.
        let registerJSON = Data("""
        {"subscriptionID":"sub-real-1","state":"active"}
        """.utf8)
        let transport = SequencedPushTransport(responses: [(registerJSON, 201)])
        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: transport),
            devicePushTokenProvider: { "apns-hex-device-token-99" }
        )
        #expect(controller.canRegister)
        await controller.register()

        let requests = await transport.requests()
        #expect(requests.count == 1)
        let body = try String(decoding: #require(requests[0].httpBody), as: UTF8.self)
        #expect(body.contains("apns-hex-device-token-99"))
        #expect(!body.contains("henrik@northwind.example"))
        #expect(!body.contains("imap-smtp:"))
        let opaqueToken = try #require(controller.settings.opaqueAccountTokens[imapAccountID])
        #expect(body.contains(opaqueToken))
    }

    @Test("switching relay URL creates fresh subscription, isolates bearer tokens, and unregisters old relay")
    @MainActor
    func relaySwitchIsolatesBearerTokensAndUnregistersOldTarget() async throws {
        let suite = "PushRelaySwitch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsPersistenceStore(defaults: defaults)
        let secretStore = InMemoryPushRelaySecretStore()
        let transport = SequencedPushTransport(responses: [
            (Data("""
            {"subscriptionID":"sub-on-A"}
            """.utf8), 201),
            (Data("""
            {"subscriptionID":"sub-on-B"}
            """.utf8), 201),
            (Data(), 200) // DELETE to relay A
        ])

        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: secretStore,
            client: PushRelayClient(transport: transport),
            devicePushTokenProvider: { "apns-device-token-1" }
        )

        // Register on Relay A with secret-A.
        await controller.setEnabled(true)
        controller.updateEndpointDraft("https://relay-a.example/register")
        controller.bearerTokenInput = "secret-for-relay-A"
        controller.setAccount("acct-1", enabled: true)
        await controller.register()
        #expect(controller.settings.activeRegistration?.subscriptionID == "sub-on-A")
        #expect(controller.hasSavedBearerToken)

        // Switch draft URL to Relay B (leaving bearer field empty): Relay A's secret MUST NOT leak!
        controller.updateEndpointDraft("https://relay-b.example/register")
        #expect(!controller.hasSavedBearerToken)
        await controller.register()

        let requests = await transport.requests()
        #expect(requests.count == 3)
        // Request 0: POST to Relay A with Bearer secret-for-relay-A
        #expect(requests[0].httpMethod == "POST")
        #expect(requests[0].url?.host == "relay-a.example")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-for-relay-A")
        // Request 1: FRESH POST (not PUT!) to Relay B with ZERO Authorization header
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[1].url?.host == "relay-b.example")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "X-Brev-Subscription-ID") == nil)
        // Request 2: DELETE cleanup to Relay A using Relay A's subscription ID and Relay A's bearer token
        #expect(requests[2].httpMethod == "DELETE")
        #expect(requests[2].url?.host == "relay-a.example")
        #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer secret-for-relay-A")
        #expect(requests[2].value(forHTTPHeaderField: "X-Brev-Subscription-ID") == "sub-on-A")

        #expect(controller.settings.activeRegistration?.endpointURLString == "https://relay-b.example/register")
        #expect(controller.settings.activeRegistration?.subscriptionID == "sub-on-B")
    }

    @Test("disabling push while registration is in flight immediately unregisters the returned subscription")
    @MainActor
    func concurrentDisableUnregistersInFlightSubscription() async throws {
        let suite = "PushRelayConcurrentDisable-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let gate = InFlightRequestGate()
        let transport = GatedPushTransport(
            gate: gate,
            registerResponse: (Data("""
            {"subscriptionID":"sub-race-1"}
            """.utf8), 201),
            unregisterResponse: (Data(), 200)
        )
        let controller = PushRelayRegistrationController(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: transport),
            devicePushTokenProvider: { "apns-token-race" }
        )

        await controller.setEnabled(true)
        controller.updateEndpointDraft("https://relay.example.com/register")
        controller.setAccount("acct-1", enabled: true)

        let registerTask = Task { await controller.register() }
        await gate.waitUntilRequestStarted()

        // User turns push off while register() is awaiting network response.
        await controller.setEnabled(false)
        await gate.release()
        await registerTask.value

        #expect(!controller.settings.isEnabled)
        #expect(controller.settings.activeRegistration == nil)
        let requests = await transport.requests()
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "POST")
        #expect(requests[1].httpMethod == "DELETE")
        #expect(requests[1].value(forHTTPHeaderField: "X-Brev-Subscription-ID") == "sub-race-1")
    }

    @Test("JMAP controller transitions from pendingVerification to active only after RFC 8620 §7.2.2 verify")
    @MainActor
    func jmapVerificationStateTransitionInController() async throws {
        let suite = "PushRelayJMAPVerify-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let createJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"created":{"brev-push-sub":{"id":"jmap-1"}}},"c0"]]}
        """.utf8)
        let verifyJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"updated":{"jmap-1":null}},"c0"]]}
        """.utf8)
        let refreshUpdateJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"updated":{"jmap-1":{"expires":"2027-02-01T00:00:00Z"}}},"c0"]]}
        """.utf8)
        let transport = SequencedPushTransport(responses: [
            (createJSON, 200),
            (verifyJSON, 200),
            (refreshUpdateJSON, 200)
        ])

        let controller = PushRelayRegistrationController(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: transport)
        )
        await controller.setEnabled(true)
        controller.setMode(.jmapWebPush)
        controller.updateEndpointDraft("https://jmap.example.com/api/")
        controller.updateWebPushDeliveryURLDraft("https://webpush.example.com/push/dev1")
        controller.setAccount("acct-jmap", enabled: true)
        #expect(controller.canRegister)

        await controller.register()
        #expect(controller.settings.activeRegistration?.state == .pendingVerification)
        #expect(controller.isAwaitingJMAPVerification)

        await controller.verifyActiveJMAPSubscription(code: "code-1234")
        #expect(controller.settings.activeRegistration?.state == .active)
        #expect(!controller.isAwaitingJMAPVerification)

        // Repeat Test & Register on the same verified JMAP target sends `update` and preserves `.active`.
        await controller.register()
        #expect(controller.settings.activeRegistration?.subscriptionID == "jmap-1")
        #expect(controller.settings.activeRegistration?.state == .active)
        #expect(!controller.isAwaitingJMAPVerification)

        let requests = await transport.requests()
        #expect(requests.count == 3)
        let refreshBody = try String(decoding: #require(requests[2].httpBody), as: UTF8.self)
        #expect(refreshBody.contains("\"update\""))
        #expect(refreshBody.contains("jmap-1"))
        #expect(!refreshBody.contains("\"create\""))
    }

    @Test("disabling push mid-JMAP verification or mid-failing register drains deferred disable cleanly")
    @MainActor
    func concurrentDisableDuringVerificationAndFailingRegister() async throws {
        let suite = "PushRelayDisableMidVerify-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsPersistenceStore(defaults: defaults)

        // 1. Disabling mid-verifyActiveJMAPSubscription immediately destroys the active JMAP subscription.
        let verifyGate = InFlightRequestGate()
        let verifyJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"updated":{"jmap-verify-1":null}},"c0"]]}
        """.utf8)
        let destroyJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"destroyed":["jmap-verify-1"]},"c0"]]}
        """.utf8)
        let verifyTransport = GatedPushTransport(
            gate: verifyGate,
            registerResponse: (verifyJSON, 200),
            unregisterResponse: (destroyJSON, 200)
        )

        var initialSettings = PushRelaySettings(
            isEnabled: true,
            mode: .jmapWebPush,
            endpointURLString: "https://jmap.example.com/api/",
            webPushDeliveryURLString: "https://webpush.example.com/push/dev1",
            enabledAccountIDs: ["acct-jmap"],
            opaqueAccountTokens: ["acct-jmap": "acct-opaque-jmap"],
            deviceClientID: "brev-dev-1",
            activeRegistration: ActivePushRelayRegistration(
                mode: .jmapWebPush,
                endpointURLString: "https://jmap.example.com/api/",
                webPushDeliveryURLString: "https://webpush.example.com/push/dev1",
                subscriptionID: "jmap-verify-1",
                state: .pendingVerification
            )
        )
        store.save(initialSettings)

        let verifyController = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: verifyTransport)
        )
        let verifyTask = Task { await verifyController.verifyActiveJMAPSubscription(code: "code-race") }
        await verifyGate.waitUntilRequestStarted()
        await verifyController.setEnabled(false)
        await verifyGate.release()
        await verifyTask.value

        #expect(!verifyController.settings.isEnabled)
        #expect(verifyController.settings.activeRegistration == nil)
        let verifyRequests = await verifyTransport.requests()
        #expect(verifyRequests.count == 2)
        let destroyBody = try String(decoding: #require(verifyRequests[1].httpBody), as: UTF8.self)
        #expect(destroyBody.contains("\"destroy\""))
        #expect(destroyBody.contains("jmap-verify-1"))

        // 2. Disabling while a refresh register() is in flight and errors still unregisters the prior subscription.
        let failGate = InFlightRequestGate()
        let failTransport = GatedPushTransport(
            gate: failGate,
            registerResponse: (Data(), 500),
            unregisterResponse: (Data(), 200)
        )
        initialSettings = PushRelaySettings(
            isEnabled: true,
            mode: .userHostedRelay,
            endpointURLString: "https://relay.example.com/register",
            enabledAccountIDs: ["acct-1"],
            opaqueAccountTokens: ["acct-1": "acct-opaque-1"],
            deviceClientID: "brev-dev-1",
            activeRegistration: ActivePushRelayRegistration(
                mode: .userHostedRelay,
                endpointURLString: "https://relay.example.com/register",
                subscriptionID: "sub-prior-1",
                state: .active
            )
        )
        store.save(initialSettings)

        let failController = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: failTransport),
            devicePushTokenProvider: { "apns-token-1" }
        )
        let failTask = Task { await failController.register() }
        await failGate.waitUntilRequestStarted()
        await failController.setEnabled(false)
        await failGate.release()
        await failTask.value

        #expect(!failController.settings.isEnabled)
        #expect(failController.settings.activeRegistration == nil)
        let failRequests = await failTransport.requests()
        #expect(failRequests.count == 2)
        #expect(failRequests[0].httpMethod == "PUT")
        #expect(failRequests[1].httpMethod == "DELETE")
        #expect(failRequests[1].value(forHTTPHeaderField: "X-Brev-Subscription-ID") == "sub-prior-1")
    }

    @Test("toggling an account on an open controller after background JMAP auto-verification preserves active state")
    @MainActor
    func openControllerPreservesBackgroundAutoVerificationAcrossAccountEdits() async throws {
        let suite = "PushRelayOpenControllerVerify-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsPersistenceStore(defaults: defaults)
        let pending = ActivePushRelayRegistration(
            mode: .jmapWebPush,
            endpointURLString: "https://jmap.example.com/api/",
            webPushDeliveryURLString: "https://webpush.example.com/push/dev1",
            subscriptionID: "jmap-sub-auto",
            state: .pendingVerification
        )
        store.save(
            PushRelaySettings(
                isEnabled: true,
                mode: .jmapWebPush,
                endpointURLString: "https://jmap.example.com/api/",
                webPushDeliveryURLString: "https://webpush.example.com/push/dev1",
                enabledAccountIDs: ["acct-1"],
                opaqueAccountTokens: ["acct-1": "acct-opaque-1"],
                deviceClientID: "brev-dev-1",
                activeRegistration: pending
            )
        )

        // Open controller loads while subscription is still `.pendingVerification`.
        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore()
        )
        #expect(controller.settings.activeRegistration?.state == .pendingVerification)
        #expect(controller.isAwaitingJMAPVerification)

        // Background auto-verification transitions persisted state to `.active`.
        var externallyVerified = store.pushRelaySettings()
        externallyVerified.activeRegistration?.state = .active
        store.save(externallyVerified)

        // User toggles another account on the already-open controller before UI reload:
        // MUST preserve `.active` both in memory and in persisted `UserDefaults`.
        controller.setAccount("acct-2", enabled: true)
        #expect(controller.settings.activeRegistration?.state == .active)
        #expect(!controller.isAwaitingJMAPVerification)
        #expect(store.pushRelaySettings().activeRegistration?.state == .active)
        #expect(store.pushRelaySettings().enabledAccountIDs == ["acct-1", "acct-2"])
    }

    @Test("target switch persists new JMAP subscription before old-target cleanup and preserves verification during cleanup")
    @MainActor
    func targetSwitchPersistsNewSubscriptionBeforeCleanup() async throws {
        let suite = "PushRelayTargetSwitchBeforeCleanup-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsPersistenceStore(defaults: defaults)
        store.save(
            PushRelaySettings(
                isEnabled: true,
                mode: .jmapWebPush,
                endpointURLString: "https://jmap-old.example.com/api/",
                webPushDeliveryURLString: "https://webpush-old.example.com/push/dev1",
                enabledAccountIDs: ["acct-1"],
                opaqueAccountTokens: ["acct-1": "acct-opaque-1"],
                deviceClientID: "brev-dev-1",
                activeRegistration: ActivePushRelayRegistration(
                    mode: .jmapWebPush,
                    endpointURLString: "https://jmap-old.example.com/api/",
                    webPushDeliveryURLString: "https://webpush-old.example.com/push/dev1",
                    subscriptionID: "sub-old",
                    state: .active
                )
            )
        )

        let cleanupGate = InFlightRequestGate()
        let createNewJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"created":{"brev-push-sub":{"id":"sub-new"}}},"c0"]]}
        """.utf8)
        let destroyOldJSON = Data("""
        {"methodResponses":[["PushSubscription/set",{"destroyed":["sub-old"]},"c0"]]}
        """.utf8)
        let transport = SecondRequestGatedPushTransport(
            gate: cleanupGate,
            firstResponse: (createNewJSON, 200),
            secondResponse: (destroyOldJSON, 200)
        )

        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: InMemoryPushRelaySecretStore(),
            client: PushRelayClient(transport: transport)
        )
        controller.updateEndpointDraft("https://jmap-new.example.com/api/")
        controller.updateWebPushDeliveryURLDraft("https://webpush-new.example.com/push/dev2")

        let registerTask = Task { await controller.register() }
        // Wait until old-target cleanup (request #2) is in flight.
        await cleanupGate.waitUntilRequestStarted()

        // `sub-new` MUST ALREADY be persisted before `sub-old` cleanup finishes!
        let persistedMidCleanup = store.pushRelaySettings()
        #expect(persistedMidCleanup.activeRegistration?.subscriptionID == "sub-new")
        #expect(persistedMidCleanup.activeRegistration?.state == .pendingVerification)

        // Simulate background JMAP PushVerification arriving & activating `sub-new` BEFORE cleanup completes.
        var activated = persistedMidCleanup
        activated.activeRegistration?.state = .active
        store.save(activated)

        await cleanupGate.release()
        await registerTask.value

        // After old-target cleanup completes, `sub-new` MUST remain `.active` (never reverted to `.pendingVerification`).
        #expect(controller.settings.activeRegistration?.subscriptionID == "sub-new")
        #expect(controller.settings.activeRegistration?.state == .active)
        #expect(store.pushRelaySettings().activeRegistration?.state == .active)
    }

    @Test("settings search indexes Closed-App Push and scrolls JMAP/push queries to the always-visible group title")
    func settingsSearchIndexesPushRelayWithVisibleTarget() {
        let groupTitle = String(localized: "Closed-App Push (Self-Hosted)", bundle: .module)
        let titles = SettingsSection.notifications.searchableControlTitles
        #expect(titles.contains(groupTitle))
        #expect(titles.contains(String(localized: "JMAP WebPush", bundle: .module)))

        let jmapResults = SettingsSearchResult.results(for: "JMAP", sections: [.notifications])
        #expect(jmapResults.count == 1)
        #expect(jmapResults.first?.target == groupTitle)

        let urlResults = SettingsSearchResult.results(for: "Push relay URL", sections: [.notifications])
        #expect(urlResults.first?.target == groupTitle)
    }

    @Test("controller activates and stops PushWatchManaging watches and renews before expiry")
    @MainActor
    func activatesStopsAndRenewsProviderPushWatches() async throws {
        let suite = "PushRelayWatchTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        let secretStore = InMemoryPushRelaySecretStore()

        let registerOK = Data(#"{"subscriptionID":"sub-watch-1","state":"active"}"#.utf8)
        let unregisterOK = Data("{}".utf8)
        let transport = SequencedPushTransport(responses: [(registerOK, 200), (unregisterOK, 200)])
        let client = PushRelayClient(transport: transport)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let firstExpiry = now.addingTimeInterval(7 * 24 * 60 * 60)
        let watchSpy = SpyPushWatchService(nextExpiry: firstExpiry)

        let controller = PushRelayRegistrationController(
            settingsStore: store,
            secretStore: secretStore,
            client: client,
            devicePushTokenProvider: { "deadbeef010203" },
            pushWatchProvider: { accountID in
                accountID == "gmail-api:sub-1" ? watchSpy : nil
            },
            now: { now }
        )

        await controller.setEnabled(true)
        controller.updateEndpointDraft("https://wake.example.com/register")
        controller.setAccount("gmail-api:sub-1", enabled: true)

        // Malformed topic blocks registration and is never persisted.
        controller.updateGmailPubSubTopicDraft("bad-topic-format")
        #expect(controller.gmailPubSubTopicValidationError != nil)
        #expect(!controller.canRegister)
        #expect(store.pushRelaySettings().gmailPubSubTopic.isEmpty)

        // Valid Pub/Sub topic persists, registers relay + Gmail watch, and records expiry.
        controller.updateGmailPubSubTopicDraft("projects/brev-wake/topics/gmail-inbox")
        #expect(controller.gmailPubSubTopicValidationError == nil)
        #expect(controller.canRegister)

        await controller.register()
        #expect(controller.settings.activeRegistration?.subscriptionID == "sub-watch-1")
        #expect(controller.settings.watchExpirationsByAccountID["gmail-api:sub-1"] == firstExpiry)
        let calls = await watchSpy.watchCalls()
        #expect(calls.count == 1)
        #expect(calls.first?.0 == "projects/brev-wake/topics/gmail-inbox")
        #expect(calls.first?.1 == ["INBOX"])

        // Unregistering stops the provider watch and clears recorded expirations.
        await controller.unregisterActiveRegistration()
        #expect(controller.settings.activeRegistration == nil)
        #expect(controller.settings.watchExpirationsByAccountID.isEmpty)
        #expect(await watchSpy.stopCount() == 1)
    }

    @Test("foreground watch renewal preserves concurrent opt-out and revokes stale watch")
    @MainActor
    func watchRenewalPreservesConcurrentOptOutAndRevokesWatch() async throws {
        let suite = "PushRelayWatchOptOutRace-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let active = ActivePushRelayRegistration(
            mode: .userHostedRelay,
            endpointURLString: "https://wake.example.com/register",
            subscriptionID: "sub-race-1",
            state: .active,
            registeredAt: now
        )
        let initial = PushRelaySettings(
            isEnabled: true,
            mode: .userHostedRelay,
            endpointURLString: "https://wake.example.com/register",
            enabledAccountIDs: ["gmail-api:sub-race"],
            opaqueAccountTokens: ["gmail-api:sub-race": "acct-opaque-race"],
            deviceClientID: "brev-dev-race",
            activeRegistration: active,
            gmailPubSubTopic: "projects/brev-wake/topics/gmail-inbox",
            watchExpirationsByAccountID: ["gmail-api:sub-race": now.addingTimeInterval(3600)]
        )
        store.save(initial)

        let gate = InFlightRequestGate()
        let watchSpy = GatedSpyPushWatchService(
            gate: gate,
            nextExpiry: now.addingTimeInterval(7 * 24 * 60 * 60)
        )
        let backend = WatchCapableMockBackend(
            account: BrevAccount(
                id: "gmail-api:sub-race",
                displayName: "Henrik",
                emailAddress: "henrik@ogard.no",
                backendIdentifier: BrevAccount.gmailAPIBackendIdentifier
            ),
            watchService: watchSpy
        )

        let renewalTask = Task { @MainActor in
            await PushRelayRegistrationController.renewExpiringWatchesIfNeeded(
                settingsStore: store,
                backends: [backend],
                now: now
            )
        }

        await gate.waitUntilRequestStarted()
        // User opts out while Gmail users.watch is in flight.
        var disabled = store.pushRelaySettings()
        disabled.isEnabled = false
        disabled.activeRegistration = nil
        disabled.watchExpirationsByAccountID = [:]
        store.save(disabled)

        await gate.release()
        let renewed = await renewalTask.value

        #expect(renewed == 0)
        #expect(await watchSpy.stopCount() == 1)
        let persisted = store.pushRelaySettings()
        #expect(!persisted.isEnabled)
        #expect(persisted.activeRegistration == nil)
        #expect(persisted.watchExpirationsByAccountID.isEmpty)
    }

    @Test("APNs token rotation refreshes active relay, skips unchanged token, and respects concurrent opt-out")
    @MainActor
    func deviceTokenRotationRefreshesActiveRelayAndRespectsOptOut() async throws {
        let suite = "PushRelayTokenRotation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        let secretStore = InMemoryPushRelaySecretStore(
            bearerTokensByOrigin: ["https://wake.example.com": "relay-secret"]
        )

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldToken = "aaaa000011112222333344445555666677778888"
        let rotatedToken = "bbbb000011112222333344445555666677778888"
        let active = ActivePushRelayRegistration(
            mode: .userHostedRelay,
            endpointURLString: "https://wake.example.com/register",
            subscriptionID: "sub-rot-1",
            state: .active,
            registeredAt: now
        )
        store.save(
            PushRelaySettings(
                isEnabled: true,
                mode: .userHostedRelay,
                endpointURLString: "https://wake.example.com/register",
                enabledAccountIDs: ["gmail-api:sub-rot"],
                opaqueAccountTokens: ["gmail-api:sub-rot": "acct-opaque-rot"],
                deviceClientID: "brev-dev-rot",
                activeRegistration: active,
                lastSyncedDeviceTokenDigest: PushRelayRegistrationController.deviceTokenDigest(for: oldToken)
            )
        )

        let refreshOK = Data(#"{"subscriptionID":"sub-rot-1","state":"active"}"#.utf8)
        let transport = SequencedPushTransport(responses: [(refreshOK, 200)])
        let client = PushRelayClient(transport: transport)

        // 1. Unchanged token performs zero network calls.
        let skipped = await PushRelayRegistrationController.refreshActiveRelayDeviceTokenIfNeeded(
            settingsStore: store,
            secretStore: secretStore,
            client: client,
            devicePushToken: oldToken,
            now: now.addingTimeInterval(60)
        )
        #expect(!skipped)
        #expect(await transport.requests().isEmpty)

        // 2. Rotated token refreshes active relay with PUT /register + X-Brev-Subscription-ID.
        let refreshed = await PushRelayRegistrationController.refreshActiveRelayDeviceTokenIfNeeded(
            settingsStore: store,
            secretStore: secretStore,
            client: client,
            devicePushToken: rotatedToken,
            now: now.addingTimeInterval(120)
        )
        #expect(refreshed)
        let requests = await transport.requests()
        #expect(requests.count == 1)
        #expect(requests[0].httpMethod == "PUT")
        #expect(requests[0].value(forHTTPHeaderField: "X-Brev-Subscription-ID") == "sub-rot-1")
        let body = try String(decoding: #require(requests[0].httpBody), as: UTF8.self)
        #expect(body.contains(rotatedToken))
        #expect(
            store.pushRelaySettings().lastSyncedDeviceTokenDigest
                == PushRelayRegistrationController.deviceTokenDigest(for: rotatedToken)
        )

        // 3. Concurrent opt-out during token rotation unregisters instead of reviving consent.
        let gate = InFlightRequestGate()
        let gatedTransport = GatedPushTransport(
            gate: gate,
            registerResponse: (refreshOK, 200),
            unregisterResponse: (Data("{}".utf8), 200)
        )
        let gatedClient = PushRelayClient(transport: gatedTransport)
        let thirdToken = "cccc000011112222333344445555666677778888"

        let rotateTask = Task { @MainActor in
            await PushRelayRegistrationController.refreshActiveRelayDeviceTokenIfNeeded(
                settingsStore: store,
                secretStore: secretStore,
                client: gatedClient,
                devicePushToken: thirdToken,
                now: now.addingTimeInterval(180)
            )
        }
        await gate.waitUntilRequestStarted()
        var disabled = store.pushRelaySettings()
        disabled.isEnabled = false
        disabled.activeRegistration = nil
        store.save(disabled)
        await gate.release()

        let thirdResult = await rotateTask.value
        #expect(!thirdResult)
        let gatedRequests = await gatedTransport.requests()
        #expect(gatedRequests.map(\.httpMethod) == ["PUT", "DELETE"])
        #expect(!store.pushRelaySettings().isEnabled)
        #expect(store.pushRelaySettings().activeRegistration == nil)
    }
}

private actor GatedSpyPushWatchService: PushWatchManaging {
    private let gate: InFlightRequestGate
    private let nextExpiry: Date
    private var recordedStops = 0

    init(gate: InFlightRequestGate, nextExpiry: Date) {
        self.gate = gate
        self.nextExpiry = nextExpiry
    }

    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> PushWatchRegistration {
        _ = topicName
        _ = labelIDs
        await gate.markStartedAndWait()
        return PushWatchRegistration(historyID: "h-race", expiresAt: nextExpiry)
    }

    func stopWatch() async throws {
        recordedStops += 1
    }

    func stopCount() -> Int {
        recordedStops
    }
}

private final class WatchCapableMockBackend: MailBackend, @unchecked Sendable {
    private let inner: MockBackend
    private let watchService: any PushWatchManaging

    init(account: BrevAccount, watchService: any PushWatchManaging) {
        inner = MockBackend(account: account, automaticDeliveryEnabled: false)
        self.watchService = watchService
    }

    var account: BrevAccount { inner.account }
    var capabilities: BackendCapabilities { inner.capabilities }
    var extendedCapabilities: BackendExtendedCapabilities { inner.extendedCapabilities }
    func connect() async throws { try await inner.connect() }
    func disconnect() async { await inner.disconnect() }
    func mailboxes() async throws -> [Mailbox] { try await inner.mailboxes() }
    func currentMailbox() async throws -> Mailbox { try await inner.currentMailbox() }
    func switchMailbox(id: String) async throws { try await inner.switchMailbox(id: id) }
    func folders() async throws -> [Folder] { try await inner.folders() }
    func refresh(folder: Folder) async throws { try await inner.refresh(folder: folder) }
    func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        try await inner.createFolder(name: name, parentID: parentID)
    }

    func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        try await inner.renameFolder(id: id, name: name)
    }

    func deleteFolder(id: Folder.ID) async throws { try await inner.deleteFolder(id: id) }
    func flushFolder(id: Folder.ID) async throws { try await inner.flushFolder(id: id) }
    func messages(in folder: Folder, pageToken: String?) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await inner.messages(in: folder, pageToken: pageToken)
    }

    func body(for messageID: String) async throws -> MessageBody { try await inner.body(for: messageID) }
    func downloadAttachment(_ attachment: BrevBackend.Attachment) async throws -> Data { try await inner
        .downloadAttachment(attachment)
    }

    func setRead(_ isRead: Bool, for messageIDs: [String]) async throws { try await inner.setRead(isRead, for: messageIDs) }
    func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        try await inner.setFlagged(isFlagged, for: messageIDs)
    }

    func move(messageIDs: [String], to folder: Folder) async throws { try await inner.move(messageIDs: messageIDs, to: folder) }
    func delete(messageIDs: [String]) async throws { try await inner.delete(messageIDs: messageIDs) }
    func save(draft: Draft) async throws -> Draft { try await inner.save(draft: draft) }
    func uploadAttachment(draftID: String, data: Data, filename: String, mimeType: String) async throws -> String {
        try await inner.uploadAttachment(draftID: draftID, data: data, filename: filename, mimeType: mimeType)
    }

    func discard(draftID: String) async throws { try await inner.discard(draftID: draftID) }
    func send(draft: Draft) async throws -> SendResult { try await inner.send(draft: draft) }
    func search(_ query: SearchQuery) async throws -> [MessageHeader] { try await inner.search(query) }
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        try await inner.calendarEvent(from: attachmentID)
    }

    func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        try await inner.replyToCalendarInvite(messageID: messageID, response: response)
    }

    func subscribeToChanges() -> AsyncStream<MailEvent> { inner.subscribeToChanges() }

    func extensionService<Service>(_ type: Service.Type) -> Service? {
        if type == PushWatchManaging.self {
            return watchService as? Service
        }
        return inner.extensionService(type)
    }
}

private actor SpyPushWatchService: PushWatchManaging {
    private var nextExpiry: Date
    private var recordedWatches: [(String, [String])] = []
    private var recordedStops = 0

    init(nextExpiry: Date) {
        self.nextExpiry = nextExpiry
    }

    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> PushWatchRegistration {
        recordedWatches.append((topicName, labelIDs))
        return PushWatchRegistration(historyID: "h-100", expiresAt: nextExpiry)
    }

    func stopWatch() async throws {
        recordedStops += 1
    }

    func watchCalls() -> [(String, [String])] {
        recordedWatches
    }

    func stopCount() -> Int {
        recordedStops
    }
}

private actor SequencedPushTransport: PushRelayHTTPTransport {
    private var queued: [(Data, Int)]
    private var recorded: [URLRequest] = []

    init(responses: [(Data, Int)]) {
        queued = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let next = queued.isEmpty ? (Data(), 200) : queued.removeFirst()
        let url = request.url ?? URL(string: "https://relay.example.com")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: next.1,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (next.0, response)
    }

    func requests() -> [URLRequest] {
        recorded
    }
}

private actor InFlightRequestGate {
    private var started = false
    private var released = false
    private var startedContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func markStartedAndWait() async {
        started = true
        for cont in startedContinuations {
            cont.resume()
        }
        startedContinuations.removeAll()
        guard !released else { return }
        await withCheckedContinuation { cont in
            releaseContinuations.append(cont)
        }
    }

    func waitUntilRequestStarted() async {
        guard !started else { return }
        await withCheckedContinuation { cont in
            startedContinuations.append(cont)
        }
    }

    func release() {
        released = true
        for cont in releaseContinuations {
            cont.resume()
        }
        releaseContinuations.removeAll()
    }
}

private actor GatedPushTransport: PushRelayHTTPTransport {
    private let gate: InFlightRequestGate
    private let registerResponse: (Data, Int)
    private let unregisterResponse: (Data, Int)
    private var recorded: [URLRequest] = []

    init(
        gate: InFlightRequestGate,
        registerResponse: (Data, Int),
        unregisterResponse: (Data, Int)
    ) {
        self.gate = gate
        self.registerResponse = registerResponse
        self.unregisterResponse = unregisterResponse
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let isFirst = recorded.count == 1
        if isFirst {
            await gate.markStartedAndWait()
        }
        let next = isFirst ? registerResponse : unregisterResponse
        let url = request.url ?? URL(string: "https://relay.example.com")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: next.1,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (next.0, response)
    }

    func requests() -> [URLRequest] {
        recorded
    }
}

private actor SecondRequestGatedPushTransport: PushRelayHTTPTransport {
    private let gate: InFlightRequestGate
    private let firstResponse: (Data, Int)
    private let secondResponse: (Data, Int)
    private var recorded: [URLRequest] = []

    init(
        gate: InFlightRequestGate,
        firstResponse: (Data, Int),
        secondResponse: (Data, Int)
    ) {
        self.gate = gate
        self.firstResponse = firstResponse
        self.secondResponse = secondResponse
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let index = recorded.count
        if index == 2 {
            await gate.markStartedAndWait()
        }
        let next = index == 1 ? firstResponse : secondResponse
        let url = request.url ?? URL(string: "https://jmap.example.com/api/")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: next.1,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (next.0, response)
    }
}
