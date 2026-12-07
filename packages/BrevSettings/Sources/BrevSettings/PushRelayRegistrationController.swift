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
import CryptoKit
import Foundation
import Observation

/// Coordinates device-local closed-app push relay configuration, origin-scoped
/// Keychain bearer credentials, opaque account token mapping, JMAP RFC 8620 §7.2.2
/// verification, and concurrent-disable reconciliation (#11).
@MainActor
@Observable
public final class PushRelayRegistrationController {
    /// Persisted device-local settings (always free of invalid/credential URLs).
    public private(set) var settings: PushRelaySettings
    /// Unsaved draft text for the HTTPS push relay / JMAP API endpoint URL.
    public var endpointDraft: String
    /// Unsaved draft text for the separate HTTPS JMAP WebPush delivery receiver URL.
    public var webPushDeliveryURLDraft: String
    /// Unsaved draft text for an optional Google Cloud Pub/Sub topic (`projects/<id>/topics/<name>`).
    public var gmailPubSubTopicDraft: String
    /// Unsaved draft text for a new Keychain bearer token for the current endpoint origin.
    public var bearerTokenInput = ""
    /// Unsaved draft text for an RFC 8620 §7.2.2 JMAP verification code.
    public var verificationCodeInput = ""
    /// Whether a Keychain bearer token is currently saved for `endpointDraft`'s normalized origin.
    public private(set) var hasSavedBearerToken = false
    /// Whether a registration, verification, or unregistration request is currently in flight.
    public private(set) var isWorking = false
    /// Incremented whenever the in-memory platform push device token updates so views re-evaluate.
    public private(set) var devicePushTokenRevision = 0

    private let settingsStore: SettingsPersistenceStore
    private let secretStore: any PushRelaySecretStore
    private let client: PushRelayClient
    private let devicePushTokenProvider: () -> String?
    private let devicePushErrorProvider: () -> String?
    private let pushWatchProvider: @MainActor (String) -> (any PushWatchManaging)?
    private let now: () -> Date
    private var pendingDisableCleanup = false
    private var settingsObserverToken: PushRelayNotificationObserverToken?
    private var deviceTokenObserverToken: PushRelayNotificationObserverToken?

    /// Creates a push relay controller with injectable storage, client, APNs token, and provider watch seams.
    public init(
        settingsStore: SettingsPersistenceStore = .standard,
        secretStore: any PushRelaySecretStore = PushRelayKeychainSecretStore(),
        client: PushRelayClient = PushRelayClient(),
        devicePushTokenProvider: @escaping () -> String? = { nil },
        devicePushErrorProvider: @escaping () -> String? = { PushDeviceTokenStore.shared.lastRegistrationError },
        pushWatchProvider: @MainActor @escaping (String) -> (any PushWatchManaging)? = { _ in nil },
        now: @escaping () -> Date = { Date() }
    ) {
        self.settingsStore = settingsStore
        self.secretStore = secretStore
        self.client = client
        self.devicePushTokenProvider = devicePushTokenProvider
        self.devicePushErrorProvider = devicePushErrorProvider
        self.pushWatchProvider = pushWatchProvider
        self.now = now
        let loaded = settingsStore.pushRelaySettings()
        settings = loaded
        endpointDraft = loaded.endpointURLString
        webPushDeliveryURLDraft = loaded.webPushDeliveryURLString
        gmailPubSubTopicDraft = loaded.gmailPubSubTopic
        refreshSavedBearerTokenIndicator()
        let rawToken = NotificationCenter.default.addObserver(
            forName: .brevPushRelaySettingsDidChange,
            object: settingsStore.defaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncExternalRegistrationStateFromStore()
            }
        }
        settingsObserverToken = PushRelayNotificationObserverToken(rawToken)
        let rawDeviceObserver = NotificationCenter.default.addObserver(
            forName: PushDeviceTokenStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.devicePushTokenRevision &+= 1
            }
        }
        deviceTokenObserverToken = PushRelayNotificationObserverToken(rawDeviceObserver)
    }

    /// Current platform-supplied APNs device token, if available on this build.
    public var availableDevicePushToken: String? {
        _ = devicePushTokenRevision
        let trimmed = devicePushTokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Latest platform push registration error (e.g. simulator or network refusal), if any.
    public var devicePushRegistrationError: String? {
        _ = devicePushTokenRevision
        let trimmed = devicePushErrorProvider()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Inline validation error for `gmailPubSubTopicDraft`, or `nil` when blank or valid.
    public var gmailPubSubTopicValidationError: String? {
        let trimmed = gmailPubSubTopicDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try GmailPubSubTopicValidator.validate(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Inline validation error for `endpointDraft`, or `nil` when blank or valid HTTPS without credentials.
    public var endpointValidationError: String? {
        let trimmed = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try PushRelayEndpointValidator.validate(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Inline validation error for `webPushDeliveryURLDraft` in `.jmapWebPush` mode.
    public var webPushDeliveryValidationError: String? {
        guard settings.mode == .jmapWebPush else { return nil }
        let trimmed = webPushDeliveryURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let deliveryURL = try PushRelayEndpointValidator.validate(trimmed)
            if let apiURL = try? PushRelayEndpointValidator.validate(endpointDraft),
               PushRelayEndpointValidator.representsSameDestination(apiURL, deliveryURL) {
                return PushRelayClientError.webPushDeliveryURLMatchesAPIEndpoint.errorDescription
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Whether the current draft configuration is eligible to register or refresh.
    public var canRegister: Bool {
        guard settings.isEnabled, settings.mode != .disabled else { return false }
        guard !settings.enabledAccountIDs.isEmpty else { return false }
        guard let apiURL = try? PushRelayEndpointValidator.validate(endpointDraft) else { return false }
        switch settings.mode {
        case .userHostedRelay:
            guard availableDevicePushToken != nil else { return false }
            return gmailPubSubTopicValidationError == nil
        case .jmapWebPush:
            guard let deliveryURL = try? PushRelayEndpointValidator.validate(webPushDeliveryURLDraft) else {
                return false
            }
            return !PushRelayEndpointValidator.representsSameDestination(apiURL, deliveryURL)
        case .disabled:
            return false
        }
    }

    /// Whether an active remote registration exists and can be unregistered.
    public var canUnregister: Bool {
        settings.activeRegistration != nil
    }

    /// Whether the active registration is a JMAP subscription awaiting RFC 8620 §7.2.2 verification.
    public var isAwaitingJMAPVerification: Bool {
        guard let active = settings.activeRegistration else { return false }
        return active.mode == .jmapWebPush && active.state == .pendingVerification
    }

    /// Updates `endpointDraft`, persisting ONLY when blank or valid HTTPS with zero credentials,
    /// and refreshes the origin-scoped Keychain bearer indicator.
    public func updateEndpointDraft(_ value: String) {
        let previousOrigin = try? PushRelayEndpointValidator.originKey(from: endpointDraft)
        endpointDraft = value
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            settings.endpointURLString = ""
            savePreservingLatestActiveRegistration()
        } else if let validated = try? PushRelayEndpointValidator.validate(trimmed) {
            settings.endpointURLString = validated.absoluteString
            savePreservingLatestActiveRegistration()
        }
        let nextOrigin = try? PushRelayEndpointValidator.originKey(from: value)
        if previousOrigin != nextOrigin {
            bearerTokenInput = ""
        }
        refreshSavedBearerTokenIndicator()
    }

    /// Updates `webPushDeliveryURLDraft`, persisting ONLY when blank or valid HTTPS with zero credentials.
    public func updateWebPushDeliveryURLDraft(_ value: String) {
        webPushDeliveryURLDraft = value
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            settings.webPushDeliveryURLString = ""
            savePreservingLatestActiveRegistration()
        } else if let validated = try? PushRelayEndpointValidator.validate(trimmed) {
            settings.webPushDeliveryURLString = validated.absoluteString
            savePreservingLatestActiveRegistration()
        }
    }

    /// Updates `gmailPubSubTopicDraft`, persisting ONLY when blank or a valid Pub/Sub resource name.
    public func updateGmailPubSubTopicDraft(_ value: String) {
        gmailPubSubTopicDraft = value
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            settings.gmailPubSubTopic = ""
            savePreservingLatestActiveRegistration()
        } else if let validated = try? GmailPubSubTopicValidator.validate(trimmed) {
            settings.gmailPubSubTopic = validated
            savePreservingLatestActiveRegistration()
        }
    }

    /// Updates the transport mode without clobbering `activeRegistration`.
    public func setMode(_ mode: PushRelayMode) {
        settings.mode = mode
        savePreservingLatestActiveRegistration()
    }

    /// Updates per-account opt-in, generating an opaque device-local account token when enabled.
    public func setAccount(_ accountID: String, enabled: Bool) {
        settings.setAccount(accountID, enabled: enabled)
        savePreservingLatestActiveRegistration()
    }

    /// Clears the saved Keychain bearer token strictly for the current draft endpoint's origin.
    public func clearSavedBearerTokenForCurrentOrigin() {
        guard let origin = try? PushRelayEndpointValidator.originKey(from: endpointDraft) else {
            bearerTokenInput = ""
            hasSavedBearerToken = false
            return
        }
        try? secretStore.saveBearerToken(nil, forOrigin: origin)
        bearerTokenInput = ""
        hasSavedBearerToken = false
    }

    /// Toggles closed-app push on or off, scheduling or performing clean unregistration when turned off.
    public func setEnabled(_ newValue: Bool) async {
        settings.isEnabled = newValue
        if newValue {
            pendingDisableCleanup = false
            if settings.mode == .disabled {
                settings.mode = .userHostedRelay
            }
            _ = settings.ensureDeviceClientID()
            settingsStore.save(settings)
            return
        }

        settings.lastRegistrationError = nil
        settingsStore.save(settings)

        if isWorking {
            // An in-flight register, target-switch cleanup, or JMAP verification will drain this upon completion.
            pendingDisableCleanup = true
            return
        }
        if settings.activeRegistration != nil {
            await unregisterActiveRegistration()
        }
    }

    /// Registers or refreshes the subscription against the current validated draft target.
    ///
    /// - Sends ONLY device-local opaque account tokens (`acct-<uuid>`), never raw email IDs.
    /// - Uses ONLY the Keychain bearer token scoped to the target origin.
    /// - Creates a fresh subscription when target URL/mode changed and unregisters the old target cleanly.
    /// - If push was disabled while this call was in flight, immediately unregisters the returned subscription.
    public func register() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            let endpointURL = try PushRelayEndpointValidator.validate(endpointDraft)
            let endpointOrigin = PushRelayEndpointValidator.originKey(for: endpointURL)
            let targetMode = settings.mode
            var validatedDeliveryURLString: String?

            switch targetMode {
            case .disabled:
                throw PushRelayClientError.disabled
            case .userHostedRelay:
                guard availableDevicePushToken != nil else {
                    throw PushRelayClientError.missingDevicePushToken
                }
            case .jmapWebPush:
                let deliveryURL = try PushRelayEndpointValidator.validate(webPushDeliveryURLDraft)
                guard !PushRelayEndpointValidator.representsSameDestination(endpointURL, deliveryURL) else {
                    throw PushRelayClientError.webPushDeliveryURLMatchesAPIEndpoint
                }
                validatedDeliveryURLString = deliveryURL.absoluteString
            }

            let bearerToken = try persistPendingBearerTokenIfNeeded(forOrigin: endpointOrigin)
            let keyMaterial = try secretStore.loadOrCreateEncryptionKeyMaterial()
            let publicKeys = try keyMaterial.publicKeys()

            let clientID = settings.ensureDeviceClientID()
            let opaqueTokens = settings.opaqueTokensForEnabledAccounts()
            settings.endpointURLString = endpointURL.absoluteString
            if let validatedDeliveryURLString {
                settings.webPushDeliveryURLString = validatedDeliveryURLString
            }
            settingsStore.save(settings)

            let previousActive = settings.activeRegistration
            let matchesPreviousTarget = previousActive?.matchesTarget(
                mode: targetMode,
                endpointURLString: endpointURL.absoluteString,
                webPushDeliveryURLString: validatedDeliveryURLString
            ) ?? false

            let request = PushRelayRegistrationRequest(
                mode: targetMode,
                deviceClientID: clientID,
                devicePushToken: targetMode == .userHostedRelay ? (availableDevicePushToken ?? "") : "",
                webPushDeliveryURL: validatedDeliveryURLString,
                accountIDs: opaqueTokens,
                keys: publicKeys
            )

            let response: PushRelayRegistrationResponse
            if matchesPreviousTarget, let previousActive {
                response = try await client.refresh(
                    endpointURLString: endpointURL.absoluteString,
                    subscriptionID: previousActive.subscriptionID,
                    request: request,
                    currentState: previousActive.state,
                    bearerToken: bearerToken
                )
            } else {
                response = try await client.register(
                    endpointURLString: endpointURL.absoluteString,
                    request: request,
                    bearerToken: bearerToken
                )
            }

            let newRegistration = ActivePushRelayRegistration(
                mode: targetMode,
                endpointURLString: endpointURL.absoluteString,
                webPushDeliveryURLString: validatedDeliveryURLString,
                subscriptionID: response.subscriptionID,
                state: response.state,
                registeredAt: now()
            )

            // Reconcile concurrent disable: if the user turned push off while awaiting the server,
            // immediately unregister the newly returned subscription (and any superseded previous one).
            if hasPendingDisable {
                settings.activeRegistration = newRegistration
                let superseded = (!matchesPreviousTarget && previousActive != nil) ? [previousActive!] : []
                await drainPendingDisableIfNeeded(extraRegistrationsToCleanup: superseded)
                return
            }

            // Persist the newly created/refreshed subscription BEFORE cleaning up the superseded
            // old target so incoming RFC 8620 §7.2.2 PushVerification challenges for `newRegistration`
            // can immediately match and activate it while old-target cleanup is still in flight.
            settings.activeRegistration = newRegistration
            settings.lastRegistrationError = nil
            if targetMode == .userHostedRelay, let syncedToken = availableDevicePushToken {
                settings.lastSyncedDeviceTokenDigest = Self.deviceTokenDigest(for: syncedToken)
            } else {
                settings.lastSyncedDeviceTokenDigest = nil
            }
            if let inlineCode = response.verificationCode, !inlineCode.isEmpty {
                verificationCodeInput = inlineCode
            }
            settingsStore.save(settings)

            // Activate provider push watches (e.g. Gmail `users.watch`) when opted in with a validated topic.
            var watchWarning: String?
            if targetMode == .userHostedRelay {
                watchWarning = await activateConfiguredProviderWatches()
            }

            // Target changed: clean up the superseded registration on the old relay/server.
            var cleanupWarning: String?
            if let previousActive, !matchesPreviousTarget {
                do {
                    try await performUnregister(registration: previousActive, opaqueTokens: opaqueTokens)
                } catch {
                    cleanupWarning = error.localizedDescription
                }
            }

            // Preserve any background auto-verification update that transitioned `newRegistration`
            // from `.pendingVerification` to `.active` while old-target cleanup was awaiting network.
            syncExternalRegistrationStateFromStore()
            if let combinedWarning = cleanupWarning ?? watchWarning {
                settings.lastRegistrationError = combinedWarning
                settingsStore.save(settings)
            }

            // Re-check deferred disable in case the user toggled push off during target-switch cleanup.
            if hasPendingDisable {
                await drainPendingDisableIfNeeded()
            }
        } catch {
            settings.lastRegistrationError = error.localizedDescription
            settingsStore.save(settings)
            if hasPendingDisable {
                await drainPendingDisableIfNeeded()
            }
        }
    }

    /// Completes RFC 8620 §7.2.2 JMAP verification for the active `.pendingVerification` subscription,
    /// transitioning its state to `.active` only after the JMAP server accepts the `update`.
    public func verifyActiveJMAPSubscription(code: String? = nil) async {
        guard !isWorking else { return }
        guard var active = settings.activeRegistration, active.mode == .jmapWebPush else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            let trimmedCode = (code ?? verificationCodeInput).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCode.isEmpty else {
                throw PushRelayClientError.missingVerificationCode
            }
            let origin = active.endpointOrigin
            let bearerToken = try origin.flatMap { try secretStore.bearerToken(forOrigin: $0) }
            let verified = try await client.verifyJMAPSubscription(
                endpointURLString: active.endpointURLString,
                subscriptionID: active.subscriptionID,
                verificationCode: trimmedCode,
                bearerToken: bearerToken
            )
            active.state = verified.state
            active.registeredAt = now()
            settings.activeRegistration = active
            settings.lastRegistrationError = nil
            verificationCodeInput = ""
            settingsStore.save(settings)

            if hasPendingDisable {
                await drainPendingDisableIfNeeded()
            }
        } catch {
            settings.lastRegistrationError = error.localizedDescription
            settingsStore.save(settings)
            if hasPendingDisable {
                await drainPendingDisableIfNeeded()
            }
        }
    }

    /// Unregisters the currently active remote subscription using its stored endpoint, mode,
    /// and origin-scoped bearer token. Retains `activeRegistration` if the server rejects deletion.
    public func unregisterActiveRegistration() async {
        guard !isWorking else { return }
        guard let active = settings.activeRegistration else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            let opaqueTokens = settings.opaqueTokensForEnabledAccounts()
            try await performUnregister(registration: active, opaqueTokens: opaqueTokens)
            await stopConfiguredProviderWatches()
            settings.activeRegistration = nil
            settings.lastSyncedDeviceTokenDigest = nil
            settings.lastRegistrationError = nil
            settingsStore.save(settings)
        } catch {
            settings.lastRegistrationError = error.localizedDescription
            settingsStore.save(settings)
        }
    }

    /// Renews any expiring provider push watches (e.g. Gmail's 7-day watch renewed at day 6)
    /// while closed-app push remains opted in with an active user-hosted relay subscription.
    ///
    /// Reloads persisted settings after each network call so concurrent opt-out or target
    /// changes are never overwritten; any watch activated after consent was withdrawn is
    /// immediately revoked via `stopWatch()`.
    @discardableResult
    public static func renewExpiringWatchesIfNeeded(
        settingsStore: SettingsPersistenceStore = .standard,
        backends: [any MailBackend],
        now: Date = Date()
    ) async -> Int {
        let initial = settingsStore.pushRelaySettings()
        guard initial.isEnabled,
              initial.mode == .userHostedRelay,
              let initialRegistration = initial.activeRegistration,
              initialRegistration.state == .active,
              let topic = try? GmailPubSubTopicValidator.validate(initial.gmailPubSubTopic)
        else {
            return 0
        }

        var renewedCount = 0
        for backend in backends where initial.enabledAccountIDs.contains(backend.account.id) {
            // Re-check current consent before initiating each network request.
            let beforeCall = settingsStore.pushRelaySettings()
            guard beforeCall.isEnabled,
                  beforeCall.mode == .userHostedRelay,
                  beforeCall.activeRegistration == initialRegistration,
                  beforeCall.gmailPubSubTopic == topic,
                  beforeCall.enabledAccountIDs.contains(backend.account.id)
            else {
                break
            }
            guard let watchService = backend.extensionService(PushWatchManaging.self) else { continue }
            let existingExpiry = beforeCall.watchExpirationsByAccountID[backend.account.id]
            guard PushWatchRenewalPolicy.shouldRenew(expiresAt: existingExpiry, now: now) else { continue }

            let registration: PushWatchRegistration
            do {
                registration = try await watchService.watchMailbox(topicName: topic, labelIDs: ["INBOX"])
            } catch {
                // Best-effort renewal; keep existing settings intact and retry on next launch/foreground.
                continue
            }

            // Reload persisted settings after awaiting network to preserve any concurrent opt-out or target switch.
            var latest = settingsStore.pushRelaySettings()
            let stillMatchesConsent = latest.isEnabled
                && latest.mode == .userHostedRelay
                && latest.activeRegistration == initialRegistration
                && latest.gmailPubSubTopic == topic
                && latest.enabledAccountIDs.contains(backend.account.id)

            guard stillMatchesConsent else {
                // Consent was withdrawn or target changed mid-flight; revoke the newly created watch
                // and NEVER persist the stale pre-request snapshot.
                try? await watchService.stopWatch()
                continue
            }

            latest.watchExpirationsByAccountID[backend.account.id] = registration.expiresAt
            settingsStore.save(latest)
            renewedCount += 1
        }
        return renewedCount
    }

    /// Refreshes an already-active opted-in `.userHostedRelay` subscription when the OS issues a
    /// rotated or new APNs device push token (even when Settings is closed).
    ///
    /// Skips unchanged tokens by comparing only a SHA-256 digest (never persisting raw APNs bytes),
    /// and reloads persisted settings after awaiting the relay so concurrent opt-out is never overwritten.
    @discardableResult
    public static func refreshActiveRelayDeviceTokenIfNeeded(
        settingsStore: SettingsPersistenceStore = .standard,
        secretStore: any PushRelaySecretStore = PushRelayKeychainSecretStore(),
        client: PushRelayClient = PushRelayClient(),
        devicePushToken: String,
        now: Date = Date()
    ) async -> Bool {
        let trimmedToken = devicePushToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return false }

        var initial = settingsStore.pushRelaySettings()
        guard initial.isEnabled,
              initial.mode == .userHostedRelay,
              let active = initial.activeRegistration,
              active.mode == .userHostedRelay,
              !initial.enabledAccountIDs.isEmpty
        else {
            return false
        }

        let digest = deviceTokenDigest(for: trimmedToken)
        guard initial.lastSyncedDeviceTokenDigest != digest else {
            return false
        }

        do {
            let bearerToken: String? = if let origin = active.endpointOrigin {
                try secretStore.bearerToken(forOrigin: origin)
            } else {
                nil
            }
            let keyMaterial = try secretStore.loadOrCreateEncryptionKeyMaterial()
            let publicKeys = try keyMaterial.publicKeys()
            let clientID = initial.ensureDeviceClientID()
            let opaqueTokens = initial.opaqueTokensForEnabledAccounts()
            let request = PushRelayRegistrationRequest(
                mode: .userHostedRelay,
                deviceClientID: clientID,
                devicePushToken: trimmedToken,
                webPushDeliveryURL: nil,
                accountIDs: opaqueTokens,
                keys: publicKeys
            )
            let response = try await client.refresh(
                endpointURLString: active.endpointURLString,
                subscriptionID: active.subscriptionID,
                request: request,
                currentState: active.state,
                bearerToken: bearerToken
            )

            // Reload persisted settings after network I/O to preserve concurrent opt-out or target changes.
            var latest = settingsStore.pushRelaySettings()
            let stillMatches = latest.isEnabled
                && latest.mode == .userHostedRelay
                && latest.activeRegistration == active
            guard stillMatches else {
                if !latest.isEnabled {
                    let cleanupRequest = PushRelayUnregistrationRequest(
                        deviceClientID: clientID,
                        subscriptionID: response.subscriptionID,
                        accountIDs: opaqueTokens
                    )
                    try? await client.unregister(
                        endpointURLString: active.endpointURLString,
                        request: cleanupRequest,
                        mode: .userHostedRelay,
                        bearerToken: bearerToken
                    )
                }
                return false
            }

            latest.activeRegistration = ActivePushRelayRegistration(
                mode: .userHostedRelay,
                endpointURLString: active.endpointURLString,
                webPushDeliveryURLString: nil,
                subscriptionID: response.subscriptionID,
                state: response.state,
                registeredAt: now
            )
            latest.lastSyncedDeviceTokenDigest = digest
            latest.lastRegistrationError = nil
            settingsStore.save(latest)
            return true
        } catch {
            return false
        }
    }

    /// Computes a lowercased SHA-256 hex digest of an APNs token for change detection without persisting raw bytes.
    static func deviceTokenDigest(for token: String) -> String {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private helpers

    /// Merges the latest persisted `activeRegistration` (e.g., after background JMAP
    /// auto-verification transitions `.pendingVerification` → `.active`) before saving
    /// draft/mode/account edits so an open Settings view never reverts verification state.
    private func savePreservingLatestActiveRegistration() {
        syncExternalRegistrationStateFromStore()
        settingsStore.save(settings)
    }

    private func syncExternalRegistrationStateFromStore() {
        let persisted = settingsStore.pushRelaySettings()
        if let persistedActive = persisted.activeRegistration {
            if settings.activeRegistration != persistedActive {
                settings.activeRegistration = persistedActive
            }
            if persistedActive.state == .active, persisted.lastRegistrationError == nil {
                settings.lastRegistrationError = nil
            }
        }
    }

    private var hasPendingDisable: Bool {
        pendingDisableCleanup || !settings.isEnabled || !settingsStore.pushRelaySettings().isEnabled
    }

    /// Drains any deferred disable that arrived while an async operation (`register`,
    /// target-switch cleanup, or `verifyActiveJMAPSubscription`) was in flight.
    /// Must be invoked while `isWorking == true` before `defer { isWorking = false }`.
    private func drainPendingDisableIfNeeded(
        extraRegistrationsToCleanup: [ActivePushRelayRegistration] = []
    ) async {
        guard hasPendingDisable else { return }
        pendingDisableCleanup = false
        let opaqueTokens = settings.opaqueTokensForEnabledAccounts()

        if let active = settings.activeRegistration {
            do {
                try await performUnregister(registration: active, opaqueTokens: opaqueTokens)
                await stopConfiguredProviderWatches()
                settings.activeRegistration = nil
                settings.lastSyncedDeviceTokenDigest = nil
                settings.lastRegistrationError = nil
            } catch {
                settings.lastRegistrationError = error.localizedDescription
            }
        }

        for extra in extraRegistrationsToCleanup {
            if let active = settings.activeRegistration, active == extra { continue }
            try? await performUnregister(registration: extra, opaqueTokens: opaqueTokens)
        }

        settingsStore.save(settings)
    }

    private func refreshSavedBearerTokenIndicator() {
        guard let origin = try? PushRelayEndpointValidator.originKey(from: endpointDraft) else {
            hasSavedBearerToken = false
            return
        }
        hasSavedBearerToken = (try? secretStore.bearerToken(forOrigin: origin)) != nil
    }

    private func persistPendingBearerTokenIfNeeded(forOrigin origin: String) throws -> String? {
        let trimmedInput = bearerTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInput.isEmpty {
            try secretStore.saveBearerToken(trimmedInput, forOrigin: origin)
            bearerTokenInput = ""
            hasSavedBearerToken = true
            return trimmedInput
        }
        return try secretStore.bearerToken(forOrigin: origin)
    }

    private func performUnregister(
        registration: ActivePushRelayRegistration,
        opaqueTokens: [String]
    ) async throws {
        let clientID = settings.ensureDeviceClientID()
        let bearerToken: String? = if let origin = registration.endpointOrigin {
            try secretStore.bearerToken(forOrigin: origin)
        } else {
            nil
        }
        let request = PushRelayUnregistrationRequest(
            deviceClientID: clientID,
            subscriptionID: registration.subscriptionID,
            accountIDs: opaqueTokens
        )
        try await client.unregister(
            endpointURLString: registration.endpointURLString,
            request: request,
            mode: registration.mode,
            bearerToken: bearerToken
        )
    }

    private func activateConfiguredProviderWatches() async -> String? {
        let trimmedTopic = gmailPubSubTopicDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTopic.isEmpty else {
            if !settings.watchExpirationsByAccountID.isEmpty {
                await stopConfiguredProviderWatches()
            }
            return nil
        }
        guard let validatedTopic = try? GmailPubSubTopicValidator.validate(trimmedTopic) else {
            return GmailPubSubTopicValidationError.invalidFormat.errorDescription
        }
        settings.gmailPubSubTopic = validatedTopic
        var firstError: String?
        for accountID in settings.enabledAccountIDs.sorted() {
            guard let watchService = pushWatchProvider(accountID) else { continue }
            do {
                let registration = try await watchService.watchMailbox(topicName: validatedTopic, labelIDs: ["INBOX"])
                settings.watchExpirationsByAccountID[accountID] = registration.expiresAt
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }
        settingsStore.save(settings)
        return firstError
    }

    private func stopConfiguredProviderWatches() async {
        let accountIDs = Set(settings.watchExpirationsByAccountID.keys).union(settings.enabledAccountIDs)
        for accountID in accountIDs.sorted() {
            guard let watchService = pushWatchProvider(accountID) else { continue }
            try? await watchService.stopWatch()
        }
        settings.watchExpirationsByAccountID.removeAll()
    }
}

private final class PushRelayNotificationObserverToken: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
