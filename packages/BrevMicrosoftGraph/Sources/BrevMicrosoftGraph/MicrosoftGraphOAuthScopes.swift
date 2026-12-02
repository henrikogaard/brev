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
import Foundation

/// Incremental delegated Microsoft Graph OAuth 2.0 scopes for native Microsoft 365 mail access.
///
/// Keeps Graph API scopes strictly separated from `OutlookOAuthFlow.scopes` so existing
/// Outlook OAuth-over-IMAP/SMTP accounts continue authenticating without regression.
public enum MicrosoftGraphOAuthScopes {
    /// OpenID Connect identity scope.
    public static let openid = "openid"
    /// OpenID Connect profile scope.
    public static let profile = "profile"
    /// OpenID Connect email scope.
    public static let email = "email"
    /// Refresh-token grant scope.
    public static let offlineAccess = "offline_access"
    /// Read signed-in user profile metadata via `GET /me`.
    public static let userRead = "User.Read"
    /// Read, organize, categorize, and draft mail in the signed-in mailbox.
    public static let mailReadWrite = "Mail.ReadWrite"
    /// Send mail as the signed-in user.
    public static let mailSend = "Mail.Send"
    /// Opt-in scope to read and manage mail in shared or delegated mailboxes.
    public static let mailReadWriteShared = "Mail.ReadWrite.Shared"
    /// Opt-in scope to send mail from shared or delegated mailboxes.
    public static let mailSendShared = "Mail.Send.Shared"

    /// Core delegated scopes requested during initial Microsoft 365 (Graph) sign-in.
    public static let coreMailScopes: [String] = [
        openid,
        profile,
        email,
        offlineAccess,
        userRead,
        mailReadWrite,
        mailSend
    ]

    /// Additional opt-in delegated scopes requested only when enabling shared mailboxes.
    public static let sharedMailboxScopes: [String] = [
        mailReadWriteShared,
        mailSendShared
    ]

    private static let graphScopePrefixes = [
        "https://graph.microsoft.com/",
        "https://graph.microsoft.com/v1.0/"
    ]

    /// Builds a deduplicated, deterministic Graph scope list with optional shared-mailbox opt-in.
    ///
    /// Legacy `https://outlook.office.com/...` IMAP/SMTP scopes are never mixed into Graph requests
    /// because Microsoft Entra ID v2.0 rejects multi-resource token requests in one authorization call.
    ///
    /// - Parameters:
    ///   - includeSharedMailboxes: When `true`, appends `Mail.ReadWrite.Shared` and `Mail.Send.Shared`.
    ///   - existingGranted: Previously granted Graph scopes to preserve on incremental re-consent.
    public static func scopes(
        includeSharedMailboxes: Bool = false,
        existingGranted: Set<String> = []
    ) -> [String] {
        var ordered: [String] = []
        var seen: Set<String> = []

        func appendIfNew(_ rawScope: String) {
            let trimmed = rawScope.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let canonical = normalizeScope(trimmed)
            guard !isLegacyOutlookIMAPScope(trimmed), seen.insert(canonical.lowercased()).inserted else {
                return
            }
            ordered.append(canonical)
        }

        for scope in coreMailScopes {
            appendIfNew(scope)
        }
        if includeSharedMailboxes {
            for scope in sharedMailboxScopes {
                appendIfNew(scope)
            }
        }
        for scope in existingGranted.sorted() {
            appendIfNew(scope)
        }
        return ordered
    }

    /// Normalizes a Microsoft Graph scope by stripping any `https://graph.microsoft.com/` URI prefix.
    public static func normalizeScope(_ rawScope: String) -> String {
        let trimmed = rawScope.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        for prefix in graphScopePrefixes where lowered.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }

    /// Returns whether `grantedScopes` contains the required core Graph mail scopes (`Mail.ReadWrite` and `Mail.Send`).
    public static func hasCoreMailAccess(_ grantedScopes: Set<String>) -> Bool {
        let normalized = normalizedScopeSet(grantedScopes)
        return normalized.contains(mailReadWrite.lowercased())
            && normalized.contains(mailSend.lowercased())
    }

    /// Returns whether `grantedScopes` includes `Mail.ReadWrite.Shared`.
    public static func hasSharedMailboxAccess(_ grantedScopes: Set<String>) -> Bool {
        normalizedScopeSet(grantedScopes).contains(mailReadWriteShared.lowercased())
    }

    /// Returns whether `grantedScopes` includes `Mail.Send.Shared`.
    public static func hasSharedMailboxSendAccess(_ grantedScopes: Set<String>) -> Bool {
        normalizedScopeSet(grantedScopes).contains(mailSendShared.lowercased())
    }

    /// Creates an `OutlookOAuthFlow` configured with Microsoft Graph scopes without modifying
    /// `OutlookOAuthFlow.scopes` used by IMAP/SMTP accounts.
    @MainActor
    public static func makeOAuthFlow(
        clientID: String = OutlookOAuthClientID,
        includeSharedMailboxes: Bool = false,
        existingGranted: Set<String> = [],
        urlSession: URLSession = .shared
    ) -> OutlookOAuthFlow {
        OutlookOAuthFlow(
            clientID: clientID,
            scopes: scopes(
                includeSharedMailboxes: includeSharedMailboxes,
                existingGranted: existingGranted
            ),
            urlSession: urlSession
        )
    }

    /// Creates an `OAuthTokenRefresher` bound to Microsoft Entra ID's v2.0 token endpoint for Graph scopes.
    public static func makeTokenRefresher(
        tokenStore: any TokenStore,
        clientID: String = OutlookOAuthClientID,
        includeSharedMailboxes: Bool = false,
        existingGranted: Set<String> = [],
        urlSession: URLSession = .shared,
        coordinator: OAuthRefreshCoordinator = OAuthRefreshCoordinator()
    ) -> OAuthTokenRefresher {
        let scopeString = scopes(
            includeSharedMailboxes: includeSharedMailboxes,
            existingGranted: existingGranted
        ).joined(separator: " ")
        return OAuthTokenRefresher.outlook(
            tokenStore: tokenStore,
            clientID: clientID,
            scope: scopeString,
            urlSession: urlSession,
            coordinator: coordinator
        )
    }

    private static func normalizedScopeSet(_ scopes: Set<String>) -> Set<String> {
        Set(scopes.map { normalizeScope($0).lowercased() })
    }

    private static func isLegacyOutlookIMAPScope(_ scope: String) -> Bool {
        scope.lowercased().hasPrefix("https://outlook.office.com/")
    }
}
