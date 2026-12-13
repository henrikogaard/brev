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
import CryptoKit
import Foundation
import Security
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Errors produced by `OpenRouterOAuthFlow`.
public enum OpenRouterOAuthFlowError: Error, LocalizedError, Equatable, Sendable {
    case userCancelled
    case missingCodeInCallback
    case authorizationFailed(error: String)
    case keyExchangeFailed(statusCode: Int)
    case malformedKeyResponse
    case presentationContextUnavailable

    public var errorDescription: String? {
        switch self {
        case .userCancelled:
            return String(localized: "OpenRouter sign-in was cancelled.", bundle: .module)
        case .missingCodeInCallback:
            return String(localized: "OpenRouter did not return an authorization code.", bundle: .module)
        case .authorizationFailed(let error):
            return String(localized: "OpenRouter rejected sign-in (\(error)).", bundle: .module)
        case .keyExchangeFailed(let code):
            return String(localized: "OpenRouter rejected the key exchange (HTTP \(code)).", bundle: .module)
        case .malformedKeyResponse:
            return String(localized: "OpenRouter returned an unreadable API key response.", bundle: .module)
        case .presentationContextUnavailable:
            return String(localized: "Brev could not open the OpenRouter sign-in sheet.", bundle: .module)
        }
    }
}

/// PKCE verifier + SHA-256 S256 challenge pair used for OAuth 2.0 public clients.
public struct AIOAuthPKCEPair: Equatable, Sendable {
    public let codeVerifier: String
    public let codeChallenge: String

    /// Generates a cryptographically random RFC 7636 PKCE verifier and S256 challenge.
    public static func generate() -> AIOAuthPKCEPair {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64URLEncode(Data(bytes))
        return make(codeVerifier: verifier)
    }

    /// Computes the deterministic S256 PKCE challenge for a supplied verifier (used in tests).
    public static func make(codeVerifier: String) -> AIOAuthPKCEPair {
        let digest = SHA256.hash(data: Data(codeVerifier.utf8))
        let challenge = base64URLEncode(Data(digest))
        return AIOAuthPKCEPair(codeVerifier: codeVerifier, codeChallenge: challenge)
    }

    /// Generates a random opaque OAuth `state` parameter.
    public static func generateState() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Drives OpenRouter's 1-click OAuth PKCE key-exchange flow via `ASWebAuthenticationSession`.
///
/// Direct device-to-OpenRouter exchange (`https://openrouter.ai/auth` →
/// `POST https://openrouter.ai/api/v1/auth/keys`); zero Brev proxy server.
@MainActor
public final class OpenRouterOAuthFlow {
    public nonisolated static let authorizationEndpoint = URL(string: "https://openrouter.ai/auth")!
    public nonisolated static let keyExchangeEndpoint = URL(string: "https://openrouter.ai/api/v1/auth/keys")!
    public nonisolated static let callbackScheme = "brev"
    public nonisolated static let callbackURLString = "brev://oauth/openrouter"

    private let urlSession: URLSession
    private var pendingSession: ASWebAuthenticationSession?
    private var pendingPresentationProvider: AIOAuthPresentationAnchorProvider?

    /// Creates an OpenRouter PKCE flow controller.
    public init(urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()) {
        self.urlSession = urlSession
    }

    /// Builds the OpenRouter browser authorization URL with the PKCE S256 challenge.
    public nonisolated static func authorizationURL(
        codeChallenge: String,
        callbackURL: String = callbackURLString
    ) -> URL {
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "callback_url", value: callbackURL),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return components.url!
    }

    /// Extracts the OpenRouter authorization `code` from a `brev://oauth/openrouter` callback URL.
    public nonisolated static func parseCallbackURL(_ callbackURL: URL) throws -> String {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw OpenRouterOAuthFlowError.missingCodeInCallback
        }
        let items = components.queryItems ?? []
        if let errorValue = items.first(where: { $0.name == "error" })?.value, !errorValue.isEmpty {
            throw OpenRouterOAuthFlowError.authorizationFailed(error: errorValue)
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw OpenRouterOAuthFlowError.missingCodeInCallback
        }
        return code
    }

    /// Exchanges an authorization code + PKCE verifier for a user-scoped OpenRouter API key.
    public nonisolated static func exchangeCodeForKey(
        code: String,
        codeVerifier: String,
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) async throws -> String {
        var request = URLRequest(url: keyExchangeEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload: [String: String] = [
            "code": code,
            "code_verifier": codeVerifier,
            "code_challenge_method": "S256",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenRouterOAuthFlowError.malformedKeyResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            // Raw response body is deliberately omitted so token fragments never appear in errors.
            throw OpenRouterOAuthFlowError.keyExchangeFailed(statusCode: http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = object["key"] as? String,
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw OpenRouterOAuthFlowError.malformedKeyResponse
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs the interactive OpenRouter browser sign-in flow and returns a fresh API key for Keychain storage.
    public func signIn() async throws -> String {
        let pkce = AIOAuthPKCEPair.generate()
        let authURL = Self.authorizationURL(codeChallenge: pkce.codeChallenge)
        let callbackURL = try await startWebAuthSession(url: authURL, callbackScheme: Self.callbackScheme)
        let code = try Self.parseCallbackURL(callbackURL)
        return try await Self.exchangeCodeForKey(
            code: code,
            codeVerifier: pkce.codeVerifier,
            urlSession: urlSession
        )
    }

    private func startWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
        guard let provider = AIOAuthPresentationAnchorProvider.activeWindowProvider() else {
            throw OpenRouterOAuthFlowError.presentationContextUnavailable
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
                        continuation.resume(throwing: OpenRouterOAuthFlowError.userCancelled)
                    } else {
                        continuation
                            .resume(throwing: OpenRouterOAuthFlowError.authorizationFailed(error: nsError.localizedDescription))
                    }
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: OpenRouterOAuthFlowError.missingCodeInCallback)
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = provider
            session.prefersEphemeralWebBrowserSession = false
            pendingSession = session
            if !session.start() {
                continuation.resume(throwing: OpenRouterOAuthFlowError.presentationContextUnavailable)
            }
        }
    }
}

@MainActor
final class AIOAuthPresentationAnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor

    init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
    }

    static func activeWindowProvider() -> AIOAuthPresentationAnchorProvider? {
        #if canImport(AppKit)
        guard let window = NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first else {
            return nil
        }
        return AIOAuthPresentationAnchorProvider(anchor: window)
        #elseif canImport(UIKit)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first else {
            return nil
        }
        return AIOAuthPresentationAnchorProvider(anchor: window)
        #else
        return nil
        #endif
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        _ = session
        return anchor
    }
}
