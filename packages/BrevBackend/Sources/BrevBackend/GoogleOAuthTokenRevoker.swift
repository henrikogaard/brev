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

/// Best-effort asynchronous Google OAuth token revocation hook invoked on account removal.
public typealias GoogleOAuthTokenRevocationOperation = @Sendable (Token) async -> Void

/// Outcome of a best-effort Google OAuth token revocation request.
public enum GoogleOAuthRevocationResult: Equatable, Sendable {
    /// Google accepted the revocation request (HTTP 200).
    case revoked
    /// Neither a refresh token nor an access token was present to revoke.
    case nothingToRevoke
    /// Google returned a non-200 HTTP response (for example an already-revoked token).
    case failed(statusCode: Int?)
    /// The revocation request could not reach Google (for example offline removal).
    case transportError
}

/// Revokes Google OAuth credentials at Google's RFC 7009 revocation endpoint
/// when a user removes a Google account from Brev.
///
/// Revoking the refresh token invalidates the entire grant (including derived
/// access tokens). Requests are sent strictly in an `application/x-www-form-urlencoded`
/// POST body so tokens never appear in URLs or query logs, and failures never
/// block local account erasure.
public struct GoogleOAuthTokenRevoker: Sendable {
    /// Google's OAuth 2.0 token revocation endpoint.
    public static let revocationEndpoint = URL(
        string: "https://oauth2.googleapis.com/revoke"
    )!
    /// Bounded request timeout so offline account removal finishes promptly.
    public static let defaultTimeoutInterval: TimeInterval = 10

    private let revocationEndpoint: URL
    private let urlSession: URLSession
    private let timeoutInterval: TimeInterval

    /// Creates a Google OAuth token revoker.
    ///
    /// - Parameters:
    ///   - revocationEndpoint: Google's revocation endpoint URL.
    ///   - urlSession: URLSession used for the HTTP POST request.
    ///   - timeoutInterval: Bounded timeout for best-effort revocation.
    public init(
        revocationEndpoint: URL = GoogleOAuthTokenRevoker.revocationEndpoint,
        urlSession: URLSession = .shared,
        timeoutInterval: TimeInterval = GoogleOAuthTokenRevoker.defaultTimeoutInterval
    ) {
        self.revocationEndpoint = revocationEndpoint
        self.urlSession = urlSession
        self.timeoutInterval = timeoutInterval
    }

    /// Picks the strongest credential to revoke from a stored OAuth token.
    ///
    /// Prefers the refresh token because Google revokes the entire grant and
    /// all derived access tokens when a refresh token is revoked; falls back
    /// to the access token if no refresh token is stored.
    public static func revocableCredential(from token: Token) -> String? {
        let refresh = token.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !refresh.isEmpty {
            return refresh
        }
        let access = token.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return access.isEmpty ? nil : access
    }

    /// Builds the RFC 7009 form-encoded POST request carrying the credential
    /// strictly in the HTTP body (never in the URL query string).
    public func buildRevocationRequest(credential: String) -> URLRequest {
        var request = URLRequest(url: revocationEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = OAuthFormEncoding.encode(["token": credential])
        return request
    }

    /// Sends a best-effort revocation request for the stored Google OAuth token.
    ///
    /// Never throws and never retains response bodies or token values.
    @discardableResult
    public func revoke(token: Token) async -> GoogleOAuthRevocationResult {
        guard let credential = Self.revocableCredential(from: token) else {
            return .nothingToRevoke
        }
        let request = buildRevocationRequest(credential: credential)
        do {
            let (_, response) = try await urlSession.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode
            if statusCode == 200 {
                return .revoked
            }
            return .failed(statusCode: statusCode)
        } catch {
            return .transportError
        }
    }
}
