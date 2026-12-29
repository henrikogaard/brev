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

// MARK: - Configuration store

/// Persists non-secret Microsoft Graph account metadata (never access or refresh tokens).
public protocol MicrosoftGraphAccountConfigurationStore: Sendable {
    /// Reads stored metadata for `accountID`, or `nil` when absent.
    func configuration(for accountID: String) async -> MicrosoftGraphAccountConfiguration?
    /// Persists non-secret account metadata.
    func setConfiguration(_ configuration: MicrosoftGraphAccountConfiguration) async throws
    /// Removes stored metadata for `accountID`.
    func clearConfiguration(for accountID: String) async
}

/// `UserDefaults`-backed store for non-secret Microsoft Graph account metadata.
public final class UserDefaultsMicrosoftGraphAccountConfigurationStore:
    MicrosoftGraphAccountConfigurationStore, @unchecked Sendable {
    private static let storageKey = "brev.microsoftGraph.accountConfigurations.v1"

    private let lock = NSLock()
    private let defaults: UserDefaults

    /// Creates a `UserDefaults`-backed configuration store.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func configuration(for accountID: String) async -> MicrosoftGraphAccountConfiguration? {
        lock.withLock {
            loadAll()[accountID]
        }
    }

    public func setConfiguration(_ configuration: MicrosoftGraphAccountConfiguration) async throws {
        try lock.withLock {
            var all = loadAll()
            all[configuration.accountID] = configuration
            let data = try JSONEncoder().encode(all)
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    public func clearConfiguration(for accountID: String) async {
        lock.withLock {
            var all = loadAll()
            all.removeValue(forKey: accountID)
            if let data = try? JSONEncoder().encode(all) {
                defaults.set(data, forKey: Self.storageKey)
            }
        }
    }

    private func loadAll() -> [String: MicrosoftGraphAccountConfiguration] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: MicrosoftGraphAccountConfiguration].self, from: data)
        else {
            return [:]
        }
        return decoded
    }
}

/// In-memory configuration store for isolated unit tests.
public actor InMemoryMicrosoftGraphAccountConfigurationStore: MicrosoftGraphAccountConfigurationStore {
    private var configurations: [String: MicrosoftGraphAccountConfiguration] = [:]

    /// Creates an empty in-memory configuration store.
    public init() {}

    public func configuration(for accountID: String) async -> MicrosoftGraphAccountConfiguration? {
        configurations[accountID]
    }

    public func setConfiguration(_ configuration: MicrosoftGraphAccountConfiguration) async throws {
        configurations[configuration.accountID] = configuration
    }

    public func clearConfiguration(for accountID: String) async {
        configurations.removeValue(forKey: accountID)
    }
}

// MARK: - Connector types & errors

/// A connected native Microsoft Graph account paired with its `MailBackend` adapter.
public struct MicrosoftGraphConnectedAccount: Sendable {
    /// Provider-neutral account metadata consumed by `AppSession`.
    public let account: BrevAccount
    /// Connected native Microsoft Graph backend.
    public let backend: MicrosoftGraphBackend

    /// Creates a connected Microsoft Graph account result.
    public init(account: BrevAccount, backend: MicrosoftGraphBackend) {
        self.account = account
        self.backend = backend
    }
}

/// Errors raised while provisioning, restoring, or removing a native Microsoft Graph account.
public enum MicrosoftGraphAccountConnectorError: Error, Sendable, Equatable, LocalizedError, IMAPFallbackEligibleError {
    /// Microsoft did not provide a valid email address in the OAuth result.
    case missingEmail
    /// The account is not a `microsoft-graph` account.
    case unsupportedAccount
    /// No Keychain OAuth token exists for the account.
    case missingToken
    /// Saved metadata is missing or does not match the requested account.
    case configurationMismatch
    /// Local SQLite or Keychain cleanup failed; account state is retained so removal can be retried safely.
    case removalCleanupFailed
    /// Rolling back previous credentials after a failed provision did not succeed.
    case provisioningRollbackFailed

    /// Only policy/provisioning blocks qualify for explicit IMAP fallback; local cleanup errors never do.
    public var isIMAPFallbackEligible: Bool { false }

    /// Safe user-facing localized error description.
    public var errorDescription: String? {
        switch self {
        case .missingEmail:
            return String(localized: "Microsoft didn't say which address this account has. Try again.", bundle: .module)
        case .unsupportedAccount:
            return String(localized: "Microsoft 365 isn't turned on for this account.", bundle: .module)
        case .missingToken:
            return String(
                localized: "Brev can't use your Microsoft 365 sign-in right now. Sign in to the account again in Settings → Accounts.",
                bundle: .module
            )
        case .configurationMismatch:
            return String(
                localized: "The settings for this Microsoft 365 account are damaged. Remove the account and add it again.",
                bundle: .module
            )
        case .removalCleanupFailed:
            return String(
                localized: "Brev couldn't remove this account's mail from this device. Remove the account once more.",
                bundle: .module
            )
        case .provisioningRollbackFailed:
            return String(
                localized: "Brev couldn't bring back your earlier Microsoft 365 sign-in. Connect the account again.",
                bundle: .module
            )
        }
    }
}

// MARK: - OAuth access token provider

/// Supplies and refreshes OAuth bearer tokens for one Microsoft Graph account using `TokenStore`
/// and `OAuthTokenRefresher`.
public struct MicrosoftGraphOAuthAccessTokenProvider: MicrosoftGraphAccessTokenProvider, Sendable {
    private let accountID: String
    private let tokenStore: any TokenStore
    private let refresher: OAuthTokenRefresher

    /// Creates a token provider bound to one `microsoft-graph:` account ID.
    public init(
        accountID: String,
        tokenStore: any TokenStore,
        refresher: OAuthTokenRefresher
    ) {
        self.accountID = accountID
        self.tokenStore = tokenStore
        self.refresher = refresher
    }

    /// Returns a current bearer access token, refreshing through Microsoft Entra ID when expired or forced.
    public func accessToken(forceRefresh: Bool) async throws -> String {
        guard let token = await tokenStore.token(for: accountID) else {
            throw MicrosoftGraphError.missingAccessToken
        }
        if !forceRefresh, !token.isExpired, !token.accessToken.isEmpty {
            return token.accessToken
        }
        let refreshed: Token
        do {
            refreshed = try await refresher.refresh(for: accountID)
        } catch let error as OAuthRefreshError {
            switch error {
            case .reauthenticationRequired, .missingRefreshToken, .malformedResponse:
                throw MicrosoftGraphError.reauthenticationRequired
            case .refreshFailed(let statusCode, _)
                where statusCode == 408 || statusCode == 429 || (500 ... 599).contains(statusCode):
                throw MicrosoftGraphError.rateLimited(retryAfter: nil)
            case .refreshFailed(let statusCode, _) where (400 ..< 500).contains(statusCode):
                throw MicrosoftGraphError.reauthenticationRequired
            default:
                throw MicrosoftGraphError.networkFailure
            }
        } catch {
            throw MicrosoftGraphError.networkFailure
        }
        guard !refreshed.accessToken.isEmpty else {
            throw MicrosoftGraphError.missingAccessToken
        }
        return refreshed.accessToken
    }
}

// MARK: - Account connector

/// Provisions, restores, and removes native `microsoft-graph:` accounts with Keychain token
/// management, SQLite per-account cache purge, and fail-closed removal.
public struct MicrosoftGraphAccountConnector: Sendable {
    /// Creates the SQLite (or test) store for an account.
    public typealias StoreFactory = @Sendable (String) throws -> any MicrosoftGraphAccountStore
    /// Creates the Graph client for an account and its token provider.
    public typealias ClientFactory =
        @Sendable (String, any MicrosoftGraphAccessTokenProvider) throws -> any MicrosoftGraphClientProtocol

    private let configurationStore: any MicrosoftGraphAccountConfigurationStore
    private let tokenStore: any TokenStore
    private let storeFactory: StoreFactory
    private let clientFactory: ClientFactory
    private let refresher: OAuthTokenRefresher

    /// Creates a connector with injected persistence, token, client, and refresh seams.
    public init(
        configurationStore: any MicrosoftGraphAccountConfigurationStore,
        tokenStore: any TokenStore,
        storeFactory: @escaping StoreFactory,
        clientFactory: @escaping ClientFactory,
        refresher: OAuthTokenRefresher
    ) {
        self.configurationStore = configurationStore
        self.tokenStore = tokenStore
        self.storeFactory = storeFactory
        self.clientFactory = clientFactory
        self.refresher = refresher
    }

    /// Creates the production connector backed by `UserDefaults`, `KeychainTokenStore`,
    /// `SQLiteMicrosoftGraphAccountStore`, and `URLSessionMicrosoftGraphHTTPTransport.shared`.
    public static func standard(
        applicationSupportURL: URL,
        configurationStore: any MicrosoftGraphAccountConfigurationStore = UserDefaultsMicrosoftGraphAccountConfigurationStore(),
        tokenStore: any TokenStore = KeychainTokenStore(),
        microsoftClientID: String = OutlookOAuthClientID,
        storeCipher: LocalStoreCipher = .defaultForDiskStore()
    ) -> MicrosoftGraphAccountConnector {
        let refreshCoordinator = OAuthRefreshCoordinator()
        let refresher = MicrosoftGraphOAuthScopes.makeTokenRefresher(
            tokenStore: tokenStore,
            clientID: microsoftClientID,
            coordinator: refreshCoordinator
        )
        let databaseURL = defaultStoreURL(applicationSupportURL: applicationSupportURL)
        return MicrosoftGraphAccountConnector(
            configurationStore: configurationStore,
            tokenStore: tokenStore,
            storeFactory: { _ in try SQLiteMicrosoftGraphAccountStore(databaseURL: databaseURL, cipher: storeCipher) },
            clientFactory: { _, tokenProvider in
                try MicrosoftGraphClient(
                    transport: URLSessionMicrosoftGraphHTTPTransport.shared,
                    tokenProvider: tokenProvider
                )
            },
            refresher: refresher
        )
    }

    /// Default per-device SQLite cache URL (`Application Support/Brev/microsoft-graph-cache.sqlite`).
    public static func defaultStoreURL(applicationSupportURL: URL) -> URL {
        SQLiteMicrosoftGraphAccountStore.defaultDatabaseURL(applicationSupportURL: applicationSupportURL)
    }

    /// Provisions and connects a native Microsoft 365 (Graph) account from a verified OAuth result.
    ///
    /// Rolls back Keychain token and configuration writes if `backend.connect()` fails.
    public func provision(_ result: OutlookOAuthResult) async throws -> MicrosoftGraphConnectedAccount {
        let email = result.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, email.contains("@") else {
            throw MicrosoftGraphAccountConnectorError.missingEmail
        }
        let accountID = BrevAccount.microsoftGraphAccountID(forEmailAddress: email)
        let existingConfiguration = await configurationStore.configuration(for: accountID)
        let previousToken = await tokenStore.token(for: accountID)

        let installedToken = result.asToken()
        let initialConfiguration = MicrosoftGraphAccountConfiguration(
            accountID: accountID,
            emailAddress: email,
            displayName: existingConfiguration?.displayName ?? email,
            subject: result.subject ?? existingConfiguration?.subject,
            tenantID: result.tenantID ?? existingConfiguration?.tenantID,
            grantedScopes: result.grantedScopes.isEmpty
                ? (existingConfiguration?.grantedScopes ?? Set(MicrosoftGraphOAuthScopes.coreMailScopes))
                : result.grantedScopes,
            sharedMailboxes: existingConfiguration?.sharedMailboxes ?? []
        )

        do {
            try await tokenStore.setToken(installedToken, for: accountID)
            try await configurationStore.setConfiguration(initialConfiguration)
            let connected = try await connect(
                configuration: initialConfiguration,
                preopenedStore: nil,
                allowCacheFirst: false
            )

            if let profileName = connected.backend.currentProfile?.displayName?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !profileName.isEmpty,
                profileName != initialConfiguration.displayName {
                let enriched = MicrosoftGraphAccountConfiguration(
                    accountID: accountID,
                    emailAddress: connected.backend.currentProfile?.effectiveEmail ?? email,
                    displayName: profileName,
                    subject: initialConfiguration.subject,
                    tenantID: initialConfiguration.tenantID,
                    grantedScopes: initialConfiguration.grantedScopes,
                    sharedMailboxes: initialConfiguration.sharedMailboxes
                )
                try? await configurationStore.setConfiguration(enriched)
                let updatedAccount = BrevAccount(
                    id: accountID,
                    displayName: enriched.displayName,
                    emailAddress: enriched.emailAddress,
                    backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
                    backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
                )
                return MicrosoftGraphConnectedAccount(account: updatedAccount, backend: connected.backend)
            }
            return connected
        } catch {
            do {
                try await rollback(
                    previousConfiguration: existingConfiguration,
                    previousToken: previousToken,
                    installedConfiguration: initialConfiguration,
                    installedToken: installedToken,
                    accountID: accountID
                )
            } catch {
                throw MicrosoftGraphAccountConnectorError.provisioningRollbackFailed
            }
            throw error
        }
    }

    /// Restores a previously provisioned `microsoft-graph:` account.
    ///
    /// When cached primary folders are already persisted locally, the mailbox
    /// mounts immediately before reading Keychain or contacting Graph; missing
    /// or expired credentials surface through sync health once the background
    /// initial sync runs. Cold restores with an empty cache still verify the
    /// Keychain token and fail closed with `.missingToken`.
    public func restore(_ account: BrevAccount) async throws -> MicrosoftGraphConnectedAccount? {
        guard account.backendIdentifier == BrevAccount.microsoftGraphBackendIdentifier else {
            return nil
        }
        guard let configuration = await configurationStore.configuration(for: account.id),
              configuration.accountID == account.id
        else {
            throw MicrosoftGraphAccountConnectorError.configurationMismatch
        }
        let store = try storeFactory(account.id)
        let cachedPrimaryFolders = await (try? store.folders(
            accountID: account.id,
            mailboxKey: MicrosoftGraphMailboxScope.me.mailboxKey
        )) ?? []
        if cachedPrimaryFolders.isEmpty {
            guard await tokenStore.token(for: account.id) != nil else {
                throw MicrosoftGraphAccountConnectorError.missingToken
            }
        }
        return try await connect(
            configuration: configuration,
            preopenedStore: store,
            allowCacheFirst: true
        )
    }

    /// Safely removes a `microsoft-graph:` account: purges SQLite rows, clears Keychain tokens,
    /// and clears metadata. Fails closed (retaining remaining state for retry) if SQLite or Keychain cleanup fails.
    public func remove(accountID: String) async throws {
        let store: any MicrosoftGraphAccountStore
        do {
            store = try storeFactory(accountID)
        } catch {
            throw MicrosoftGraphAccountConnectorError.removalCleanupFailed
        }
        do {
            try await store.removeAccount(accountID: accountID)
        } catch {
            throw MicrosoftGraphAccountConnectorError.removalCleanupFailed
        }
        do {
            try await tokenStore.clearTokenChecked(for: accountID)
        } catch {
            throw MicrosoftGraphAccountConnectorError.removalCleanupFailed
        }
        await configurationStore.clearConfiguration(for: accountID)
    }

    private func connect(
        configuration: MicrosoftGraphAccountConfiguration,
        preopenedStore: (any MicrosoftGraphAccountStore)? = nil,
        allowCacheFirst: Bool = false
    ) async throws -> MicrosoftGraphConnectedAccount {
        let account = BrevAccount(
            id: configuration.accountID,
            displayName: configuration.displayName,
            emailAddress: configuration.emailAddress,
            backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
            backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
        )
        let store = try preopenedStore ?? storeFactory(configuration.accountID)
        let tokenProvider = MicrosoftGraphOAuthAccessTokenProvider(
            accountID: configuration.accountID,
            tokenStore: tokenStore,
            refresher: refresher
        )
        let client = try clientFactory(configuration.accountID, tokenProvider)
        let backend = MicrosoftGraphBackend(
            account: account,
            client: client,
            store: store,
            grantedScopes: configuration.grantedScopes,
            liveSyncConfiguration: .live()
        )
        try await backend.connect(allowCacheFirst: allowCacheFirst)
        return MicrosoftGraphConnectedAccount(account: account, backend: backend)
    }

    private func rollback(
        previousConfiguration: MicrosoftGraphAccountConfiguration?,
        previousToken: Token?,
        installedConfiguration: MicrosoftGraphAccountConfiguration,
        installedToken: Token,
        accountID: String
    ) async throws {
        do {
            if let previousToken {
                try await tokenStore.setToken(previousToken, for: accountID)
            } else {
                try await tokenStore.clearTokenChecked(for: accountID)
            }
            if let previousConfiguration {
                try await configurationStore.setConfiguration(previousConfiguration)
            } else {
                await configurationStore.clearConfiguration(for: accountID)
            }
        } catch {
            try? await tokenStore.setToken(installedToken, for: accountID)
            try? await configurationStore.setConfiguration(installedConfiguration)
            throw error
        }
    }
}
