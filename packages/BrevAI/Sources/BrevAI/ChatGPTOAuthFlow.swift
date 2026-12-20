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

import AuthenticationServices
import Foundation

/// Build-time configuration for official "Sign in with ChatGPT" OAuth 2.0 + PKCE.
///
/// Mirrors Brev's Google and Microsoft OAuth pattern: reads `BREV_OPENAI_OAUTH_CLIENT_ID`
/// from `Info.plist` (empty by default until an official OpenAI `oaiapp_` client ID is
/// provisioned). Never reuses Codex CLI tokens or browser session cookies.
public struct ChatGPTOAuthConfiguration: Equatable, Sendable {
    public static let infoPlistClientIDKey = "BREV_OPENAI_OAUTH_CLIENT_ID"
    public static let authorizationEndpoint = URL(string: "https://auth.openai.com/oauth/authorize")!
    public static let tokenEndpoint = URL(string: "https://auth.openai.com/oauth/token")!
    public static let callbackScheme = "brev"
    public static let redirectURI = "brev://oauth/openai"
    public static let defaultScopes = ["openid", "profile", "email", "offline_access"]

    public let clientID: String
    public let redirectURI: String
    public let callbackScheme: String
    public let scopes: [String]

    /// Creates a ChatGPT OAuth configuration.
    public init(
        clientID: String,
        redirectURI: String = ChatGPTOAuthConfiguration.redirectURI,
        callbackScheme: String = ChatGPTOAuthConfiguration.callbackScheme,
        scopes: [String] = ChatGPTOAuthConfiguration.defaultScopes
    ) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.redirectURI = redirectURI
        self.callbackScheme = callbackScheme
        self.scopes = scopes
    }

    /// Loads the build-time client ID from `bundle`'s `Info.plist`.
    public static func fromBundle(_ bundle: Bundle = .main) -> ChatGPTOAuthConfiguration {
        let raw = (bundle.object(forInfoDictionaryKey: infoPlistClientIDKey) as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ignore unexpanded Xcode build-setting placeholders.
        let clean = trimmed.hasPrefix("$(") ? "" : trimmed
        return ChatGPTOAuthConfiguration(clientID: clean)
    }

    /// Whether this build includes an official OpenAI OAuth client ID.
    public var isConfigured: Bool {
        !clientID.isEmpty
    }
}

/// Serializable OAuth token bundle stored encrypted in the device-only Keychain via `AIProviderSecretStore`.
public struct ChatGPTOAuthTokenBundle: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?

    private static let storagePrefix = "brev-oauth-v1:"

    /// Creates an OAuth token bundle.
    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Returns `true` when this bundle's access token has expired or is within `leeway` seconds of expiring.
    public func isExpired(leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= leeway
    }

    /// Encodes this bundle into an opaque string for `AIProviderSecretStore` Keychain storage.
    public func encodeStoredSecret() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(self)
        return Self.storagePrefix + data.base64EncodedString()
    }

    /// Decodes a previously stored Keychain secret back into a `ChatGPTOAuthTokenBundle`.
    public static func decodeStoredSecret(_ secret: String) -> ChatGPTOAuthTokenBundle? {
        guard secret.hasPrefix(storagePrefix) else { return nil }
        let base64 = String(secret.dropFirst(storagePrefix.count))
        guard let data = Data(base64Encoded: base64) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ChatGPTOAuthTokenBundle.self, from: data)
    }
}

/// Errors produced by `ChatGPTOAuthFlow`.
public enum ChatGPTOAuthFlowError: Error, LocalizedError, Equatable, Sendable {
    case missingClientID
    case userCancelled
    case stateMismatch
    case missingCodeInCallback
    case authorizationFailed(error: String)
    case tokenExchangeFailed(statusCode: Int)
    case malformedTokenResponse
    case presentationContextUnavailable

    public var errorDescription: String? {
        switch self {
        case .missingClientID:
            #if os(macOS)
            return String(
                localized: "Sign in with ChatGPT is not configured in this build. You can use an OpenAI API key, or connect your local Codex CLI once the local agent bridge is enabled.",
                bundle: .module
            )
            #else
            return String(
                localized: "Sign in with ChatGPT is not configured in this build. You can use an OpenAI API key, OpenCode, or OpenRouter instead.",
                bundle: .module
            )
            #endif
        case .userCancelled:
            return String(localized: "ChatGPT sign-in was cancelled.", bundle: .module)
        case .stateMismatch:
            return String(localized: "ChatGPT sign-in returned an unexpected security state.", bundle: .module)
        case .missingCodeInCallback:
            return String(localized: "ChatGPT did not return an authorization code.", bundle: .module)
        case .authorizationFailed(let error):
            return String(localized: "ChatGPT rejected sign-in (\(error)).", bundle: .module)
        case .tokenExchangeFailed(let code):
            return String(localized: "ChatGPT rejected the token exchange (HTTP \(code)).", bundle: .module)
        case .malformedTokenResponse:
            return String(localized: "ChatGPT returned an unreadable token response.", bundle: .module)
        case .presentationContextUnavailable:
            return String(localized: "Brev could not open the ChatGPT sign-in sheet.", bundle: .module)
        }
    }
}

/// Drives official "Sign in with ChatGPT" OAuth 2.0 + PKCE using `ASWebAuthenticationSession`.
@MainActor
public final class ChatGPTOAuthFlow {
    private let configuration: ChatGPTOAuthConfiguration
    private let urlSession: URLSession
    private var pendingSession: ASWebAuthenticationSession?
    private var pendingPresentationProvider: AIOAuthPresentationAnchorProvider?

    /// Creates a ChatGPT OAuth flow controller.
    public init(
        configuration: ChatGPTOAuthConfiguration = .fromBundle(),
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) {
        self.configuration = configuration
        self.urlSession = urlSession
    }

    /// Builds the OAuth 2.0 authorization URL with PKCE S256 challenge and CSRF state.
    public nonisolated static func authorizationURL(
        configuration: ChatGPTOAuthConfiguration,
        codeChallenge: String,
        state: String
    ) throws -> URL {
        guard configuration.isConfigured else {
            throw ChatGPTOAuthFlowError.missingClientID
        }
        var components = URLComponents(
            url: ChatGPTOAuthConfiguration.authorizationEndpoint,
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "scope", value: configuration.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return components.url!
    }

    /// Validates callback `state` and extracts the authorization `code`.
    public nonisolated static func parseCallbackURL(
        _ callbackURL: URL,
        expectedState: String
    ) throws -> String {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw ChatGPTOAuthFlowError.missingCodeInCallback
        }
        let items = components.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            throw ChatGPTOAuthFlowError.authorizationFailed(error: error)
        }
        guard let state = items.first(where: { $0.name == "state" })?.value,
              state == expectedState
        else {
            throw ChatGPTOAuthFlowError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw ChatGPTOAuthFlowError.missingCodeInCallback
        }
        return code
    }

    /// Exchanges the authorization code + PKCE verifier directly with `auth.openai.com/oauth/token`.
    public nonisolated static func exchangeCodeForTokens(
        code: String,
        codeVerifier: String,
        configuration: ChatGPTOAuthConfiguration,
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession(),
        now: Date = Date()
    ) async throws -> ChatGPTOAuthTokenBundle {
        guard configuration.isConfigured else {
            throw ChatGPTOAuthFlowError.missingClientID
        }
        return try await postTokenRequest(
            parameters: [
                ("grant_type", "authorization_code"),
                ("client_id", configuration.clientID),
                ("code", code),
                ("redirect_uri", configuration.redirectURI),
                ("code_verifier", codeVerifier),
            ],
            urlSession: urlSession,
            now: now
        )
    }

    /// Refreshes an expired ChatGPT OAuth access token using a Keychain-stored refresh token.
    public nonisolated static func refreshAccessToken(
        refreshToken: String,
        configuration: ChatGPTOAuthConfiguration,
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession(),
        now: Date = Date()
    ) async throws -> ChatGPTOAuthTokenBundle {
        guard configuration.isConfigured else {
            throw ChatGPTOAuthFlowError.missingClientID
        }
        return try await postTokenRequest(
            parameters: [
                ("grant_type", "refresh_token"),
                ("client_id", configuration.clientID),
                ("refresh_token", refreshToken),
            ],
            urlSession: urlSession,
            now: now
        )
    }

    /// Runs the interactive browser OAuth 2.0 + PKCE flow and returns a token bundle for Keychain storage.
    public func signIn() async throws -> ChatGPTOAuthTokenBundle {
        guard configuration.isConfigured else {
            throw ChatGPTOAuthFlowError.missingClientID
        }
        let pkce = AIOAuthPKCEPair.generate()
        let state = AIOAuthPKCEPair.generateState()
        let authURL = try Self.authorizationURL(
            configuration: configuration,
            codeChallenge: pkce.codeChallenge,
            state: state
        )
        let callbackURL = try await startWebAuthSession(
            url: authURL,
            callbackScheme: configuration.callbackScheme
        )
        let code = try Self.parseCallbackURL(callbackURL, expectedState: state)
        return try await Self.exchangeCodeForTokens(
            code: code,
            codeVerifier: pkce.codeVerifier,
            configuration: configuration,
            urlSession: urlSession
        )
    }

    private nonisolated static func postTokenRequest(
        parameters: [(String, String)],
        urlSession: URLSession,
        now: Date
    ) async throws -> ChatGPTOAuthTokenBundle {
        var request = URLRequest(url: ChatGPTOAuthConfiguration.tokenEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var form = URLComponents()
        form.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ChatGPTOAuthFlowError.malformedTokenResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw ChatGPTOAuthFlowError.tokenExchangeFailed(statusCode: http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = object["access_token"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw ChatGPTOAuthFlowError.malformedTokenResponse
        }
        let refreshToken = object["refresh_token"] as? String
        let expiresIn = (object["expires_in"] as? Double)
            ?? (object["expires_in"] as? Int).map(Double.init)
        let expiresAt = expiresIn.map { now.addingTimeInterval($0) }
        return ChatGPTOAuthTokenBundle(
            accessToken: accessToken.trimmingCharacters(in: .whitespacesAndNewlines),
            refreshToken: refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines),
            expiresAt: expiresAt
        )
    }

    private func startWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
        guard let provider = AIOAuthPresentationAnchorProvider.activeWindowProvider() else {
            throw ChatGPTOAuthFlowError.presentationContextUnavailable
        }
        pendingPresentationProvider = provider
        defer {
            pendingSession = nil
            pendingPresentationProvider = nil
        }

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                if let error {
                    let nsError = error as NSError
                    if nsError.domain == ASWebAuthenticationSessionErrorDomain,
                       nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        continuation.resume(throwing: ChatGPTOAuthFlowError.userCancelled)
                    } else {
                        continuation
                            .resume(throwing: ChatGPTOAuthFlowError.authorizationFailed(error: nsError.localizedDescription))
                    }
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: ChatGPTOAuthFlowError.missingCodeInCallback)
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = provider
            session.prefersEphemeralWebBrowserSession = false
            pendingSession = session
            if !session.start() {
                continuation.resume(throwing: ChatGPTOAuthFlowError.presentationContextUnavailable)
            }
        }
    }
}
