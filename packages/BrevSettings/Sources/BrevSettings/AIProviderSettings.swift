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

import BrevAI
import Foundation

struct AIProviderSettingsDraft: Equatable, Sendable {
    var id: AIProviderID
    var kind: AIProviderKind {
        didSet {
            guard kind != oldValue else { return }
            invalidatePendingCredentialIfIncompatible()
        }
    }

    var displayName: String
    var endpointURLString: String {
        didSet {
            guard endpointURLString != oldValue else { return }
            invalidatePendingCredentialIfIncompatible()
        }
    }

    var modelID: String
    var isEnabled: Bool
    var isDefault: Bool
    var assignedAccountID: String?
    var pendingAPIKey: String {
        didSet {
            if pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingCredentialKind = nil
                pendingCredentialOrigin = nil
            } else {
                pendingCredentialKind = kind
                pendingCredentialOrigin = Self.normalizedOrigin(from: endpointURLString)
            }
        }
    }

    /// Provider kind bound to `pendingAPIKey` when entered or obtained via OAuth.
    var pendingCredentialKind: AIProviderKind?
    /// Normalized endpoint origin (`scheme://host:port`) bound to `pendingAPIKey`.
    var pendingCredentialOrigin: String?
    var hasSavedAPIKey: Bool
    /// Provider kind that owns the currently saved Keychain secret (prevents cross-provider reuse).
    var savedCredentialKind: AIProviderKind?
    /// Normalized endpoint origin (`scheme://host:port`) that owns the saved Keychain secret.
    var savedCredentialOrigin: String?

    init(
        id: AIProviderID,
        kind: AIProviderKind,
        displayName: String,
        endpointURLString: String,
        modelID: String,
        isEnabled: Bool,
        isDefault: Bool,
        assignedAccountID: String?,
        pendingAPIKey: String = "",
        pendingCredentialKind: AIProviderKind? = nil,
        pendingCredentialOrigin: String? = nil,
        hasSavedAPIKey: Bool = false,
        savedCredentialKind: AIProviderKind? = nil,
        savedCredentialOrigin: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.endpointURLString = endpointURLString
        self.modelID = modelID
        self.isEnabled = isEnabled
        self.isDefault = isDefault
        self.assignedAccountID = assignedAccountID
        self.pendingAPIKey = pendingAPIKey
        let hasPendingKey = !pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.pendingCredentialKind = hasPendingKey ? (pendingCredentialKind ?? kind) : nil
        self.pendingCredentialOrigin = hasPendingKey
            ? (pendingCredentialOrigin ?? Self.normalizedOrigin(from: endpointURLString))
            : nil
        self.hasSavedAPIKey = hasSavedAPIKey
        self.savedCredentialKind = hasSavedAPIKey ? (savedCredentialKind ?? kind) : nil
        self.savedCredentialOrigin = hasSavedAPIKey
            ? (savedCredentialOrigin ?? Self.normalizedOrigin(from: endpointURLString))
            : nil
    }

    /// Returns `true` only when a pending API key / OAuth token is present AND still matches the
    /// active provider kind and normalized endpoint origin (`scheme://host:port`).
    var canUsePendingAPIKey: Bool {
        guard !pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard pendingCredentialKind == kind,
              let boundOrigin = pendingCredentialOrigin,
              let currentOrigin = Self.normalizedOrigin(from: endpointURLString)
        else { return false }
        return boundOrigin == currentOrigin
    }

    /// Captures the initiating provider identity, kind, and permitted endpoint origin before
    /// launching an interactive OAuth flow so mid-flight edits or rebases cannot redirect the
    /// returned credential to another provider or endpoint.
    struct OAuthInitiationBinding: Equatable, Sendable {
        let providerID: AIProviderID
        let kind: AIProviderKind
        let expectedOrigin: String
    }

    /// Captures the initiating provider identity, kind, and normalized endpoint identity when
    /// on-demand model discovery begins so stale responses never populate a modified draft.
    struct ModelDiscoveryBinding: Equatable, Sendable {
        let providerID: AIProviderID
        let kind: AIProviderKind
        let normalizedEndpointIdentity: String
    }

    /// Captures a validated discovery binding for the current draft before invoking `/models`.
    func modelDiscoveryBinding() -> ModelDiscoveryBinding? {
        guard kind.supportsModelDiscovery,
              let url = URL(string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              AIProviderConfiguration.isAllowedEndpointURL(url),
              let endpointIdentity = Self.normalizedEndpointIdentity(url: url, kind: kind)
        else {
            return nil
        }
        return ModelDiscoveryBinding(
            providerID: id,
            kind: kind,
            normalizedEndpointIdentity: endpointIdentity
        )
    }

    /// Returns `true` only if this draft still matches `binding` (same provider ID, kind, and endpoint).
    func matchesModelDiscoveryBinding(_ binding: ModelDiscoveryBinding) -> Bool {
        modelDiscoveryBinding() == binding
    }

    /// Normalizes the exact `/models` request URL built by `AIProviderModelDiscovery.modelsEndpoint`
    /// (`scheme://[userinfo@]host:port` + verbatim `percentEncodedPath` + optional `?percentEncodedQuery`)
    /// so every distinct discovery request path (including `/v1`, `//v1`, `/v1//`, `/v1/models/`,
    /// `/v1?tenant=A`, and `/v1%3Ftenant=A`) produces a distinct binding without slash collapsing.
    static func normalizedEndpointIdentity(url: URL, kind: AIProviderKind) -> String? {
        let modelsURL = AIProviderModelDiscovery.modelsEndpoint(baseURL: url, kind: kind)
        guard let scheme = modelsURL.scheme?.lowercased(),
              let host = modelsURL.host?.lowercased(),
              !host.isEmpty,
              let components = URLComponents(url: modelsURL, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        let port = modelsURL.port ?? (scheme == "https" ? 443 : (scheme == "http" ? 80 : 0))
        let userInfo = if let user = components.percentEncodedUser {
            if let password = components.percentEncodedPassword {
                "\(user):\(password)@"
            } else {
                "\(user)@"
            }
        } else {
            ""
        }
        let base = "\(scheme)://\(userInfo)\(host):\(port)\(components.percentEncodedPath)"
        if let encodedQuery = components.percentEncodedQuery {
            return "\(base)?\(encodedQuery)"
        }
        return base
    }

    /// Returns a validated initiation binding for `expectedKind` only when the draft matches
    /// that OAuth kind AND its configured endpoint matches the provider's permitted origin.
    func oauthInitiationBinding(for expectedKind: AIProviderKind) -> OAuthInitiationBinding? {
        guard kind == expectedKind,
              let permittedOrigin = Self.normalizedOrigin(from: expectedKind.defaultEndpointString),
              let currentOrigin = Self.normalizedOrigin(from: endpointURLString),
              currentOrigin == permittedOrigin
        else {
            return nil
        }
        return OAuthInitiationBinding(
            providerID: id,
            kind: kind,
            expectedOrigin: permittedOrigin
        )
    }

    /// Applies an OAuth credential only if this draft still matches the initiating `binding`'s
    /// identity, kind, and permitted origin; otherwise discards the credential and returns `false`.
    @discardableResult
    mutating func applyOAuthCredential(_ rawSecret: String, matching binding: OAuthInitiationBinding) -> Bool {
        guard id == binding.providerID,
              kind == binding.kind,
              let currentOrigin = Self.normalizedOrigin(from: endpointURLString),
              currentOrigin == binding.expectedOrigin
        else {
            return false
        }
        setPendingAPIKey(rawSecret)
        return true
    }

    /// Records a newly entered API key or acquired OAuth credential bound to the current kind & origin.
    mutating func setPendingAPIKey(_ rawKey: String) {
        pendingAPIKey = rawKey
    }

    /// Updates `endpointURLString` and clears any pending credential bound to a different origin.
    mutating func updateEndpointURLString(_ newValue: String) {
        endpointURLString = newValue
    }

    private mutating func invalidatePendingCredentialIfIncompatible() {
        if !pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !canUsePendingAPIKey {
            pendingAPIKey = ""
            pendingCredentialKind = nil
            pendingCredentialOrigin = nil
        }
    }

    /// Returns `true` only when a Keychain credential exists AND still matches the active provider kind
    /// and normalized endpoint origin (`scheme://host:port`).
    var canUseSavedAPIKey: Bool {
        guard hasSavedAPIKey, savedCredentialKind == kind else { return false }
        guard let savedOrigin = savedCredentialOrigin,
              let currentOrigin = Self.normalizedOrigin(from: endpointURLString)
        else { return false }
        return savedOrigin == currentOrigin
    }

    /// Normalizes a URL string to its strict origin (`scheme://host:port`) for credential binding.
    static func normalizedOrigin(from urlString: String) -> String? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return normalizedOrigin(url: url)
    }

    /// Normalizes a URL to its strict origin (`scheme://host:port`) for credential binding.
    static func normalizedOrigin(url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : (scheme == "http" ? 80 : 0))
        return "\(scheme)://\(host):\(port)"
    }

    init(
        configuration: AIProviderConfiguration,
        hasSavedAPIKey: Bool,
        pendingAPIKey: String = ""
    ) {
        self.init(
            id: configuration.id,
            kind: configuration.kind,
            displayName: configuration.displayName,
            endpointURLString: configuration.endpointURL.absoluteString,
            modelID: configuration.modelID,
            isEnabled: configuration.isEnabled,
            isDefault: configuration.isDefault,
            assignedAccountID: configuration.assignedAccountID,
            pendingAPIKey: pendingAPIKey,
            hasSavedAPIKey: hasSavedAPIKey
        )
    }

    static func new(kind: AIProviderKind) -> AIProviderSettingsDraft {
        let providerID: AIProviderID
        switch kind {
        case .appleIntelligence:
            providerID = AppleIntelligenceAIBackend.providerID
        case .onDeviceDownloadedModel:
            providerID = LocalDownloadedModelAIBackend.providerID
        case .openRouter, .openCode, .chatGPTOAuth, .anthropic, .openAIResponses,
             .openAICompatible, .mistral, .gemini, .ollamaLocal, .lmStudio,
             .openCodeLocalServer, .customOpenAICompatible:
            providerID = AIProviderID("provider-\(UUID().uuidString)")
        }
        return AIProviderSettingsDraft(
            id: providerID,
            kind: kind,
            displayName: kind.settingsDisplayName,
            endpointURLString: kind.defaultEndpointString,
            modelID: kind.defaultModelID,
            isEnabled: false,
            isDefault: true,
            assignedAccountID: nil
        )
    }

    var requiresAPIKey: Bool {
        !kind.isLocalServer && !kind.isOnDevice
    }

    var validationIssues: [AIProviderConfigurationValidationIssue] {
        var issues: [AIProviderConfigurationValidationIssue] = []
        if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.displayNameRequired)
        }
        if !kind.isOnDevice, !hasValidHTTPEndpoint {
            issues.append(.httpEndpointRequired)
        }
        if kind != .appleIntelligence,
           modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.modelIDRequired)
        }
        return issues
    }

    var configuration: AIProviderConfiguration? {
        guard validationIssues.isEmpty else { return nil }
        let resolvedEndpoint: URL?
        let resolvedModelID: String
        switch kind {
        case .appleIntelligence:
            resolvedEndpoint = AIProviderConfiguration.appleIntelligenceEndpointURL
            resolvedModelID = "system-default"
        case .onDeviceDownloadedModel:
            resolvedEndpoint = AIProviderConfiguration.onDeviceDownloadedModelEndpointURL
            let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedModelID = trimmed.isEmpty ? LocalModelCatalog.defaultModelID : trimmed
        case .openRouter, .openCode, .chatGPTOAuth, .anthropic, .openAIResponses,
             .openAICompatible, .mistral, .gemini, .ollamaLocal, .lmStudio,
             .openCodeLocalServer, .customOpenAICompatible:
            resolvedEndpoint = URL(string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines))
            resolvedModelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return AIProviderConfiguration(
            id: id,
            kind: kind,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            endpointURL: resolvedEndpoint,
            modelID: resolvedModelID,
            isEnabled: isEnabled,
            isDefault: isDefault,
            assignedAccountID: assignedAccountID
        )
    }

    var transparencyPreview: String {
        if kind.isOnDevice {
            return OnDeviceAIPlatformLabel.transparencyLabel
        }
        let providerName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? kind.settingsDisplayName
            : displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointHost = URL(
            string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        )?.host(percentEncoded: false) ?? String(localized: "endpoint not set", bundle: .module)
        return String(localized: "Sent to: \(providerName) (\(endpointHost))", bundle: .module)
    }

    var apiKeyStatusText: String {
        if kind.isOnDevice {
            return String(localized: "Runs on this device with no API key or network requests.", bundle: .module)
        }
        if !requiresAPIKey {
            return String(localized: "No API key required for local providers.", bundle: .module)
        }
        if kind == .chatGPTOAuth {
            if canUsePendingAPIKey {
                return String(localized: "ChatGPT session token ready to save in Keychain.", bundle: .module)
            }
            if canUseSavedAPIKey {
                return String(localized: "Signed in with ChatGPT (stored in Keychain on this device only).", bundle: .module)
            }
            return String(localized: "Sign in with ChatGPT to connect this provider.", bundle: .module)
        }
        if canUsePendingAPIKey {
            return String(localized: "New key will be saved in Keychain.", bundle: .module)
        }
        if canUseSavedAPIKey {
            return String(localized: "Saved in Keychain.", bundle: .module)
        }
        return String(localized: "API key required for hosted providers.", bundle: .module)
    }

    var redactedKeyPresentation: String {
        guard requiresAPIKey else { return "Not required" }
        if canUseSavedAPIKey {
            return String(localized: "savedInKeychain.badge", bundle: .module)
        }
        return String(localized: "Not saved", bundle: .module)
    }

    var platformCaveatMessage: String? {
        kind.platformCaveatMessage
    }

    var transportWarning: String? {
        guard let endpoint = URL(
            string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        ), endpoint.scheme?.lowercased() == "http",
        let host = endpoint.host?.lowercased(),
        !["localhost", "127.0.0.1", "::1"].contains(host)
        else { return nil }
        return String(
            localized: "This plaintext endpoint can expose message content and your API key on its network. Use HTTPS unless you trust that local network.",
            bundle: .module
        )
    }

    mutating func applyPreset(_ newKind: AIProviderKind) {
        // Keep each on-device profile separate from generic HTTP profiles
        // so switching presets never overwrites another profile's identity, routing, or API key,
        // while still allowing an on-device profile to restore its own default preset.
        guard kind == newKind || (!kind.isOnDevice && !newKind.isOnDevice) else { return }
        let kindChanged = kind != newKind
        kind = newKind
        displayName = newKind.settingsDisplayName
        endpointURLString = newKind.defaultEndpointString
        modelID = newKind.defaultModelID
        pendingAPIKey = ""
        pendingCredentialKind = nil
        pendingCredentialOrigin = nil
        if kindChanged || newKind.isLocalServer || newKind.isOnDevice {
            hasSavedAPIKey = false
            savedCredentialKind = nil
            savedCredentialOrigin = nil
        }
    }

    private var hasValidHTTPEndpoint: Bool {
        guard let url = URL(string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return AIProviderConfiguration.isAllowedEndpointURL(url)
    }
}

enum AIProviderSettingsPersistence {
    static func loadDraft(
        providerID: AIProviderID? = nil,
        settingsStore: SettingsPersistenceStore,
        secretStore: any AIProviderSecretStore
    ) async -> AIProviderSettingsDraft {
        let configurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        guard let configuration = configurations.first(where: { $0.id == providerID })
            ?? configurations.first
        else {
            return .new(kind: .openAICompatible)
        }
        let savedKey = await configuration.requiresAPIKey
            ? (try? secretStore.apiKey(for: configuration.id)) ?? nil
            : nil
        return AIProviderSettingsDraft(
            configuration: configuration,
            hasSavedAPIKey: savedKey?.isEmpty == false
        )
    }

    @discardableResult
    static func save(
        _ draft: AIProviderSettingsDraft,
        settingsStore: SettingsPersistenceStore,
        secretStore: any AIProviderSecretStore,
        beforeMetadataCommit: (() throws -> Void)? = nil
    ) async throws -> AIProviderConfiguration {
        guard let configuration = draft.configuration else {
            throw AIProviderSettingsError.validation(draft.validationIssues)
        }

        var configurations = try settingsStore.aiProviderConfigurations()
        let previousConfiguration = configurations.first { $0.id == configuration.id }
        let credentialScopeChanged: Bool = if let previousConfiguration {
            previousConfiguration.kind != configuration.kind
                || AIProviderSettingsDraft.normalizedOrigin(url: previousConfiguration.endpointURL)
                != AIProviderSettingsDraft.normalizedOrigin(url: configuration.endpointURL)
        } else {
            false
        }
        let rawPendingKey = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawPendingKey.isEmpty, !draft.canUsePendingAPIKey {
            throw AIProviderSettingsError.credentialRequiredAfterOriginChange
        }
        let pendingKey = draft.canUsePendingAPIKey ? rawPendingKey : ""
        if configuration.requiresAPIKey, credentialScopeChanged, pendingKey.isEmpty {
            throw AIProviderSettingsError.credentialRequiredAfterOriginChange
        }

        let originalConfigurations = configurations
        let willModifySecret = (configuration.requiresAPIKey && !pendingKey.isEmpty) || !configuration.requiresAPIKey
        let previousSecret: String? = if willModifySecret {
            try await secretStore.apiKey(for: configuration.id)
        } else {
            nil
        }

        // Persist or remove the Keychain secret BEFORE committing updated provider metadata so a
        // failed Keychain write can never associate an old credential with a new provider/origin.
        if configuration.requiresAPIKey {
            if !pendingKey.isEmpty {
                try await secretStore.setAPIKey(pendingKey, for: configuration.id)
            }
        } else {
            try await secretStore.deleteAPIKey(for: configuration.id)
        }

        configurations.removeAll { $0.id == configuration.id }
        configurations.append(configuration)
        if configuration.isDefault {
            configurations = configurations.map { existing in
                var updated = existing
                updated.isDefault = existing.id == configuration.id
                return updated
            }
        }
        do {
            try beforeMetadataCommit?()
            try settingsStore.saveAIProviderConfigurations(configurations)
            try saveAssignment(
                for: configuration,
                previousConfiguration: previousConfiguration,
                settingsStore: settingsStore
            )
        } catch {
            // Roll back persisted metadata & Keychain secret (for both replacement and deletion)
            // and surface any rollback failure explicitly.
            var rollbackFailures: [String] = []
            do {
                try settingsStore.saveAIProviderConfigurations(originalConfigurations)
            } catch let rollbackError {
                rollbackFailures.append(rollbackError.localizedDescription)
            }
            if willModifySecret {
                do {
                    if let previousSecret {
                        try await secretStore.setAPIKey(previousSecret, for: configuration.id)
                    } else if configuration.requiresAPIKey, !pendingKey.isEmpty {
                        try await secretStore.deleteAPIKey(for: configuration.id)
                    }
                } catch let rollbackError {
                    rollbackFailures.append(rollbackError.localizedDescription)
                }
            }
            if !rollbackFailures.isEmpty {
                throw AIProviderSettingsError.rollbackFailed(
                    primary: error.localizedDescription,
                    rollback: rollbackFailures.joined(separator: "; ")
                )
            }
            throw error
        }
        return configuration
    }

    private static func saveAssignment(
        for configuration: AIProviderConfiguration,
        previousConfiguration: AIProviderConfiguration?,
        settingsStore: SettingsPersistenceStore
    ) throws {
        var assignments = try settingsStore.aiProviderAssignments()
        if let previousAccountID = previousConfiguration?.assignedAccountID,
           previousAccountID != configuration.assignedAccountID,
           assignments.providerID(forAccountID: previousAccountID) == configuration.id {
            assignments.removeAccount(previousAccountID)
        }
        if let accountID = configuration.assignedAccountID {
            assignments.assign(providerID: configuration.id, toAccountID: accountID)
        }
        try settingsStore.saveAIProviderAssignments(assignments)
    }

    static func disable(
        providerID: AIProviderID,
        settingsStore: SettingsPersistenceStore
    ) throws {
        let configurations = try settingsStore.aiProviderConfigurations().map { existing in
            var updated = existing
            if existing.id == providerID {
                updated.isEnabled = false
            }
            return updated
        }
        try settingsStore.saveAIProviderConfigurations(configurations)
    }

    static func delete(
        providerID: AIProviderID,
        settingsStore: SettingsPersistenceStore,
        secretStore: any AIProviderSecretStore
    ) async throws {
        let configurations = try settingsStore.aiProviderConfigurations()
            .filter { $0.id != providerID }
        try settingsStore.saveAIProviderConfigurations(configurations)
        try settingsStore.removeAIProviderAssignments(providerID: providerID)
        try await secretStore.deleteAPIKey(for: providerID)
    }
}

enum AIProviderSettingsError: Error, LocalizedError, Sendable {
    case validation([AIProviderConfigurationValidationIssue])
    case credentialRequiredAfterOriginChange
    case rollbackFailed(primary: String, rollback: String)

    var errorDescription: String? {
        switch self {
        case .validation(let issues):
            return issues.map(\.message).joined(separator: " ")
        case .credentialRequiredAfterOriginChange:
            return String(
                localized: "Enter a fresh API key or sign in again after changing the provider or endpoint.",
                bundle: .module
            )
        case .rollbackFailed(let primary, let rollback):
            return String(
                localized: "Saving provider failed (\(primary)) and restoring previous credentials also failed (\(rollback)). Review provider credentials in Settings.",
                bundle: .module
            )
        }
    }
}

/// Evaluates platform and installation gates before saving a provider draft in Settings.
enum AIProviderEditorValidation {
    static func blockingReason(
        for draft: AIProviderSettingsDraft,
        appleIntelligenceAvailability: AppleIntelligenceAvailability,
        isLocalModelPlatformSupported: Bool,
        installedLocalModelIDs: Set<String>
    ) -> String? {
        switch draft.kind {
        case .appleIntelligence:
            return appleIntelligenceAvailability.isSelectable
                ? nil
                : appleIntelligenceAvailability.settingsStatusMessage
        case .onDeviceDownloadedModel:
            guard draft.isEnabled else { return nil }
            if !isLocalModelPlatformSupported {
                return DefaultLocalModelInferenceRuntime.platformUnsupportedMessage
            }
            if !installedLocalModelIDs.contains(draft.modelID) {
                return String(
                    localized: "Download this model in Local Models below before enabling it.",
                    bundle: .module
                )
            }
            return nil
        case .chatGPTOAuth:
            guard draft.isEnabled else { return nil }
            if !ChatGPTOAuthConfiguration.fromBundle().isConfigured,
               !draft.canUseSavedAPIKey,
               !draft.canUsePendingAPIKey {
                return ChatGPTOAuthFlowError.missingClientID.errorDescription
            }
            return nil
        case .openRouter, .openCode, .anthropic, .openAIResponses,
             .openAICompatible, .mistral, .gemini, .ollamaLocal, .lmStudio,
             .openCodeLocalServer, .customOpenAICompatible:
            return nil
        }
    }
}

extension AIProviderSetupCategory {
    var settingsTitle: String {
        switch self {
        case .onDevice:
            return String(localized: "On this device (Zero network)", bundle: .module)
        case .subscriptionsAndSignIn:
            return String(localized: "Subscriptions & One-Click Sign-In", bundle: .module)
        case .apiKeysAndLocalServers:
            return String(localized: "API Keys & Local Servers", bundle: .module)
        }
    }

    var settingsSubtitle: String {
        switch self {
        case .onDevice:
            return String(localized: "Runs completely locally with no API keys or cloud requests.", bundle: .module)
        case .subscriptionsAndSignIn:
            return String(localized: "Connect with OAuth sign-in or subscription presets.", bundle: .module)
        case .apiKeysAndLocalServers:
            return String(localized: "Direct HTTPS API providers or local servers on your machine.", bundle: .module)
        }
    }

    var providerKinds: [AIProviderKind] {
        AIProviderKind.allCases.filter { $0.setupCategory == self }
    }
}

extension AIProviderKind {
    var settingsDisplayName: String {
        switch self {
        case .appleIntelligence:
            return OnDeviceAIPlatformLabel.appleIntelligenceDisplayName
        case .onDeviceDownloadedModel:
            return OnDeviceAIPlatformLabel.downloadedModelDisplayName
        case .openRouter:
            return String(localized: "OpenRouter", bundle: .module)
        case .openCode:
            return String(localized: "OpenCode", bundle: .module)
        case .chatGPTOAuth:
            return String(localized: "ChatGPT", bundle: .module)
        case .anthropic:
            return String(localized: "Anthropic", bundle: .module)
        case .openAIResponses:
            return String(localized: "OpenAI (Responses)", bundle: .module)
        case .openAICompatible:
            return String(localized: "OpenAI", bundle: .module)
        case .mistral:
            return String(localized: "Mistral", bundle: .module)
        case .gemini:
            return String(localized: "Google Gemini", bundle: .module)
        case .ollamaLocal:
            return String(localized: "Ollama", bundle: .module)
        case .lmStudio:
            return String(localized: "LM Studio", bundle: .module)
        case .openCodeLocalServer:
            return String(localized: "OpenCode Server", bundle: .module)
        case .customOpenAICompatible:
            return String(localized: "Custom endpoint", bundle: .module)
        }
    }

    var settingsTitle: String {
        switch self {
        case .appleIntelligence:
            return OnDeviceAIPlatformLabel.appleIntelligenceDisplayName
        case .onDeviceDownloadedModel:
            return OnDeviceAIPlatformLabel.downloadedModelDisplayName
        case .openRouter:
            return String(localized: "OpenRouter (1-click sign-in)", bundle: .module)
        case .openCode:
            return String(localized: "OpenCode (Go / Zen)", bundle: .module)
        case .chatGPTOAuth:
            return String(localized: "ChatGPT (Sign in with OpenAI)", bundle: .module)
        case .anthropic:
            return String(localized: "Anthropic (Claude)", bundle: .module)
        case .openAIResponses:
            return String(localized: "OpenAI (Responses API)", bundle: .module)
        case .openAICompatible:
            return String(localized: "OpenAI-compatible", bundle: .module)
        case .mistral:
            return String(localized: "Mistral AI", bundle: .module)
        case .gemini:
            return String(localized: "Google Gemini", bundle: .module)
        case .ollamaLocal:
            return String(localized: "Ollama/local", bundle: .module)
        case .lmStudio:
            return String(localized: "LM Studio (local)", bundle: .module)
        case .openCodeLocalServer:
            return String(localized: "OpenCode Server (127.0.0.1)", bundle: .module)
        case .customOpenAICompatible:
            return String(localized: "Custom endpoint", bundle: .module)
        }
    }

    var settingsSubtitle: String {
        switch self {
        case .appleIntelligence:
            return String(localized: "Built-in on-device language model; works offline with no API key.", bundle: .module)
        case .onDeviceDownloadedModel:
            return String(
                localized: "Open-weights model downloaded on demand; verified by SHA-256 and runs offline with no API key.",
                bundle: .module
            )
        case .openRouter:
            return String(
                localized: "Sign in with OpenRouter via OAuth PKCE to mint a Keychain-stored API key automatically.",
                bundle: .module
            )
        case .openCode:
            return String(
                localized: "Pre-filled OpenCode Go / Zen endpoint with live on-demand model discovery.",
                bundle: .module
            )
        case .chatGPTOAuth:
            return String(
                localized: "Official OAuth 2.0 + PKCE sign-in for ChatGPT subscriptions via OpenAI Responses API.",
                bundle: .module
            )
        case .anthropic:
            return String(
                localized: "Native Anthropic Messages API with streaming, tool calling, and ephemeral prompt caching.",
                bundle: .module
            )
        case .openAIResponses:
            return String(localized: "Native OpenAI Responses API with streaming and structured tool calling.", bundle: .module)
        case .openAICompatible:
            return String(localized: "Hosted provider with a compatible chat-completions API.", bundle: .module)
        case .mistral:
            return String(localized: "Direct HTTPS Mistral AI endpoint with streaming and tool calling.", bundle: .module)
        case .gemini:
            return String(
                localized: "Native Google Gemini streaming API with header-only x-goog-api-key authentication.",
                bundle: .module
            )
        case .ollamaLocal:
            return String(localized: "Local OpenAI-compatible endpoint; no API key by default.", bundle: .module)
        case .lmStudio:
            return String(localized: "Local LM Studio server on localhost:1234; no API key by default.", bundle: .module)
        case .openCodeLocalServer:
            return String(
                localized: "Attach directly to a running local opencode serve instance on 127.0.0.1:4096.",
                bundle: .module
            )
        case .customOpenAICompatible:
            return String(localized: "Self-hosted or OpenAI-compatible endpoint.", bundle: .module)
        }
    }

    var platformCaveatMessage: String? {
        switch self {
        case .ollamaLocal, .lmStudio, .openCodeLocalServer:
            return String(
                localized: "On macOS, localhost is this Mac. On iOS devices and Simulator, localhost may not be your Mac-hosted server.",
                bundle: .module
            )
        case .appleIntelligence, .onDeviceDownloadedModel, .openRouter, .openCode,
             .chatGPTOAuth, .anthropic, .openAIResponses, .openAICompatible,
             .mistral, .gemini, .customOpenAICompatible:
            return nil
        }
    }

    var defaultEndpointString: String {
        defaultEndpointURLString
    }
}
