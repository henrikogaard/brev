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

/// Resolves the user's local provider preferences into account-scoped AI backends.
///
/// Constructing a backend is local-only. The backend contacts its configured
/// endpoint only after an explicit AI action invokes `AIBackend`.
public actor AIProviderBackendResolver {
    private let configurationStore: AIProviderConfigurationStore
    private let assignmentStore: AIProviderAccountAssignmentStore
    private let secretStore: any AIProviderSecretStore
    private let appleIntelligenceAvailability: @Sendable () -> AppleIntelligenceAvailability
    private let appleIntelligenceGenerator: any AppleIntelligenceTextGenerating
    private let localModelDownloadManager: LocalModelDownloadManager
    private let localModelRuntime: any LocalModelInferenceRuntime
    private let chatGPTOAuthConfiguration: ChatGPTOAuthConfiguration
    private let oauthCoordinator: ChatGPTOAuthTokenCoordinator
    private let oauthURLSession: URLSession
    private let responsesURLSession: URLSession
    private let now: @Sendable () -> Date

    /// Creates a resolver backed by device-local provider metadata and Keychain secrets.
    public init(
        defaults: UserDefaults = .standard,
        secretStore: any AIProviderSecretStore = AIProviderKeychainSecretStore(),
        appleIntelligenceAvailability: @escaping @Sendable () -> AppleIntelligenceAvailability = { .current() },
        appleIntelligenceGenerator: any AppleIntelligenceTextGenerating = SystemAppleIntelligenceGenerator(),
        localModelDownloadManager: LocalModelDownloadManager = .shared,
        localModelRuntime: any LocalModelInferenceRuntime = DefaultLocalModelInferenceRuntime(),
        chatGPTOAuthConfiguration: ChatGPTOAuthConfiguration = .fromBundle(),
        oauthCoordinator: ChatGPTOAuthTokenCoordinator = .shared,
        oauthURLSession: URLSession = AIProviderModelDiscovery.sharedInferenceSession,
        responsesURLSession: URLSession = AIProviderModelDiscovery.sharedInferenceSession,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        configurationStore = AIProviderConfigurationStore(defaults: defaults)
        assignmentStore = AIProviderAccountAssignmentStore(defaults: defaults)
        self.secretStore = secretStore
        self.appleIntelligenceAvailability = appleIntelligenceAvailability
        self.appleIntelligenceGenerator = appleIntelligenceGenerator
        self.localModelDownloadManager = localModelDownloadManager
        self.localModelRuntime = localModelRuntime
        self.chatGPTOAuthConfiguration = chatGPTOAuthConfiguration
        self.oauthCoordinator = oauthCoordinator
        self.oauthURLSession = oauthURLSession
        self.responsesURLSession = responsesURLSession
        self.now = now
    }

    /// Resolves one backend per account without making a network request.
    ///
    /// An explicit account assignment wins over the default. A selected provider
    /// with a missing Keychain key produces no backend instead of silently
    /// falling back to another provider. A built-in account backend remains the
    /// default for that account unless the user has assigned a configured provider.
    public func backends(
        forAccountIDs accountIDs: [String],
        builtInBackends: [String: any AIBackend]
    ) async -> [String: any AIBackend] {
        let configurations = (try? configurationStore.load()) ?? []
        let assignments = (try? assignmentStore.load()) ?? AIProviderAccountAssignments()
        let providerResolver = AIProviderResolver(
            settings: AIWriterSettings(isEnabled: true, consentGiven: true),
            assignments: assignments,
            providerConfigurations: configurations
        )

        let configurationsByID = Dictionary(configurations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resolvedByProviderID: [AIProviderID: (any AIBackend)?] = [:]
        var resolvedBackends: [String: any AIBackend] = [:]
        resolvedBackends.reserveCapacity(accountIDs.count)
        for accountID in accountIDs {
            let builtInBackend = builtInBackends[accountID]
            let resolution = providerResolver.resolve(
                accountID: accountID,
                accountBackendIdentifier: "",
                backendSupportsAIWriter: builtInBackend != nil
            )

            switch resolution.source {
            case .builtInProvider:
                if let builtInBackend {
                    resolvedBackends[accountID] = builtInBackend
                }
            case .configuredProvider:
                guard let providerID = resolution.providerID,
                      let configuration = configurationsByID[providerID]
                else { continue }
                let backend: (any AIBackend)?
                if let cached = resolvedByProviderID[providerID] {
                    backend = cached
                } else {
                    let created = await configuredBackend(for: configuration)
                    resolvedByProviderID[providerID] = created
                    backend = created
                }
                if let backend {
                    resolvedBackends[accountID] = backend
                }
            case .none:
                continue
            }
        }
        return resolvedBackends
    }

    /// Returns all currently enabled, valid provider configurations stored locally (zero network calls).
    public func availableEnabledProviders() -> [AIProviderConfiguration] {
        let configurations = (try? configurationStore.load()) ?? []
        return configurations.filter { configuration in
            guard configuration.isEnabled, configuration.validationIssues.isEmpty else { return false }
            if configuration.kind == .appleIntelligence {
                switch appleIntelligenceAvailability() {
                case .unsupportedOS, .deviceNotEligible:
                    return false
                case .available, .modelNotReady, .appleIntelligenceNotEnabled, .unavailable:
                    return true
                }
            }
            return true
        }
    }

    /// Resolves a specific configured provider by ID without making any network calls.
    public func backend(for providerID: AIProviderID) async -> (any AIBackend)? {
        let configurations = (try? configurationStore.load()) ?? []
        guard let configuration = configurations.first(where: { $0.id == providerID }) else {
            return nil
        }
        return await configuredBackend(for: configuration)
    }

    private func configuredBackend(
        for configuration: AIProviderConfiguration
    ) async -> (any AIBackend)? {
        guard configuration.isEnabled,
              configuration.validationIssues.isEmpty
        else { return nil }

        if configuration.kind == .appleIntelligence {
            switch appleIntelligenceAvailability() {
            case .unsupportedOS, .deviceNotEligible:
                return nil
            case .available, .modelNotReady, .appleIntelligenceNotEnabled, .unavailable:
                return AppleIntelligenceAIBackend(
                    displayName: configuration.displayName,
                    transparencyLabel: configuration.transparencyLabel,
                    availability: appleIntelligenceAvailability,
                    generator: appleIntelligenceGenerator
                )
            }
        }

        if configuration.kind == .onDeviceDownloadedModel {
            return LocalDownloadedModelAIBackend(
                modelID: configuration.modelID,
                displayName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                downloadManager: localModelDownloadManager,
                runtime: localModelRuntime
            )
        }

        // Enforce HTTPS for non-loopback endpoints fail-closed even for previously persisted records.
        guard AIProviderConfiguration.isAllowedEndpointURL(configuration.endpointURL) else {
            return nil
        }

        let resolvedSecret: String?
        if configuration.requiresAPIKey {
            guard let storedSecret = try? await secretStore.apiKey(for: configuration.id),
                  !storedSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            if configuration.kind == .chatGPTOAuth,
               let bundle = ChatGPTOAuthTokenBundle.decodeStoredSecret(storedSecret) {
                resolvedSecret = bundle.accessToken
            } else {
                resolvedSecret = storedSecret
            }
        } else {
            resolvedSecret = nil
        }

        switch configuration.kind {
        case .anthropic:
            guard let apiKey = resolvedSecret else { return nil }
            return AnthropicMessagesBackend(
                providerName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                baseURL: configuration.endpointURL,
                apiKey: apiKey,
                modelID: configuration.modelID,
                profileID: configuration.id.rawValue,
                urlSession: responsesURLSession
            )
        case .openAIResponses:
            guard let apiKey = resolvedSecret else { return nil }
            return OpenAIResponsesBackend(
                providerName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                baseURL: configuration.endpointURL,
                apiKey: apiKey,
                modelID: configuration.modelID,
                profileID: configuration.id.rawValue,
                urlSession: responsesURLSession
            )
        case .chatGPTOAuth:
            guard let apiKey = resolvedSecret else { return nil }
            let providerID = configuration.id
            let store = secretStore
            let oauthConfig = chatGPTOAuthConfiguration
            let coordinator = oauthCoordinator
            let session = oauthURLSession
            let clock = now
            return OpenAIResponsesBackend(
                providerName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                baseURL: configuration.endpointURL,
                apiKey: apiKey,
                tokenProvider: {
                    try await coordinator.validAccessToken(
                        providerID: providerID,
                        secretStore: store,
                        configuration: oauthConfig,
                        urlSession: session,
                        now: clock
                    )
                },
                modelID: configuration.modelID,
                profileID: configuration.id.rawValue,
                urlSession: responsesURLSession
            )
        case .gemini:
            guard let apiKey = resolvedSecret else { return nil }
            return GeminiGenerateContentBackend(
                providerName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                baseURL: configuration.endpointURL,
                apiKey: apiKey,
                modelID: configuration.modelID,
                profileID: configuration.id.rawValue,
                urlSession: responsesURLSession
            )
        case .openAICompatible, .openRouter, .openCode, .mistral,
             .ollamaLocal, .lmStudio, .customOpenAICompatible:
            return OpenAICompatibleBackend(
                providerName: configuration.displayName,
                transparencyLabel: configuration.transparencyLabel,
                baseURL: configuration.endpointURL,
                apiKey: resolvedSecret,
                modelID: configuration.modelID,
                profileID: configuration.id.rawValue,
                maxOutputTokens: configuration.maxOutputTokens,
                urlSession: responsesURLSession
            )
        case .appleIntelligence, .onDeviceDownloadedModel:
            return nil
        }
    }
}

/// Single-flight coordinator for ChatGPT OAuth token expiration checks and refresh-token rotation
/// per provider so concurrent chat turns and model-discovery requests share one in-flight refresh
/// and never burn the same rotating refresh token twice.
public actor ChatGPTOAuthTokenCoordinator {
    /// Shared app-wide coordinator used by `AIProviderBackendResolver` and Settings model discovery.
    public static let shared = ChatGPTOAuthTokenCoordinator()

    private var inFlightRefreshes: [AIProviderID: Task<String, Error>] = [:]

    /// Creates an isolated token refresh coordinator (tests can instantiate a fresh coordinator).
    public init() {}

    /// Returns a non-expired access token for `providerID`, coalescing secret reads, expiry checks,
    /// token rotation, and persistence into a single in-flight task per provider.
    public func validAccessToken(
        providerID: AIProviderID,
        secretStore: any AIProviderSecretStore,
        configuration: ChatGPTOAuthConfiguration = .fromBundle(),
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> String {
        if let existingTask = inFlightRefreshes[providerID] {
            return try await existingTask.value
        }

        // Register the single-flight task synchronously BEFORE any `await` (including the initial
        // secret read) so concurrent callers cannot both observe a stale expired token bundle.
        let refreshTask = Task<String, Error> {
            guard let stored = try await secretStore.apiKey(for: providerID),
                  !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw AIBackendError.signInExpired
            }
            guard let bundle = ChatGPTOAuthTokenBundle.decodeStoredSecret(stored) else {
                return stored
            }
            let currentNow = now()
            if !bundle.isExpired(now: currentNow) {
                return bundle.accessToken
            }
            guard let refreshToken = bundle.refreshToken, !refreshToken.isEmpty else {
                throw AIBackendError.signInExpired
            }
            do {
                let refreshed = try await ChatGPTOAuthFlow.refreshAccessToken(
                    refreshToken: refreshToken,
                    configuration: configuration,
                    urlSession: urlSession,
                    now: currentNow
                )
                let merged = ChatGPTOAuthTokenBundle(
                    accessToken: refreshed.accessToken,
                    refreshToken: refreshed.refreshToken ?? refreshToken,
                    expiresAt: refreshed.expiresAt
                )
                let encoded = try merged.encodeStoredSecret()
                try await secretStore.setAPIKey(encoded, for: providerID)
                return merged.accessToken
            } catch let error as URLError {
                // Without a connection the sign-in is as good as it was.
                throw AIBackendError.networkError(error.localizedDescription)
            } catch ChatGPTOAuthFlowError.tokenExchangeFailed(statusCode: 429) {
                throw AIBackendError.rateLimited
            } catch ChatGPTOAuthFlowError.tokenExchangeFailed(let status) where status >= 500 {
                throw AIBackendError.serverError(statusCode: status, message: "")
            } catch {
                throw AIBackendError.signInExpired
            }
        }
        inFlightRefreshes[providerID] = refreshTask
        defer {
            inFlightRefreshes[providerID] = nil
        }
        return try await refreshTask.value
    }
}
