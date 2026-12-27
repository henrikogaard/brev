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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail warm cache-first restore off Keychain and lazy attachment index", .serialized)
struct GmailWarmRestorePerformanceTests {
    private actor SpyTokenStore: TokenStore {
        private var tokens: [String: Token]
        private let delayNanoseconds: UInt64
        private(set) var readCount = 0

        init(tokens: [String: Token] = [:], delayNanoseconds: UInt64 = 0) {
            self.tokens = tokens
            self.delayNanoseconds = delayNanoseconds
        }

        func token(for accountID: String) async -> Token? {
            readCount += 1
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            return tokens[accountID]
        }

        func setToken(_ token: Token, for accountID: String) async {
            tokens[accountID] = token
        }

        func clearToken(for accountID: String) async {
            tokens[accountID] = nil
        }

        func resetReadCount() {
            readCount = 0
        }
    }

    private actor GatedGmailTransport: GmailAPITransporting {
        private let tokenProvider: any GmailAccessTokenProvider
        private let delayNanoseconds: UInt64
        private(set) var profileCallCount = 0
        private var gateContinuations: [UUID: CheckedContinuation<Void, Error>] = [:]
        private var isGated: Bool

        init(
            tokenProvider: any GmailAccessTokenProvider,
            delayNanoseconds: UInt64 = 0,
            isGated: Bool = false
        ) {
            self.tokenProvider = tokenProvider
            self.delayNanoseconds = delayNanoseconds
            self.isGated = isGated
        }

        func releaseGate() {
            isGated = false
            let pending = Array(gateContinuations.values)
            gateContinuations.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }

        private func cancelWaiter(_ id: UUID) {
            if let continuation = gateContinuations.removeValue(forKey: id) {
                continuation.resume(throwing: CancellationError())
            }
        }

        private func waitForGate(id: UUID) async throws {
            guard isGated else { return }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if !isGated || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    gateContinuations[id] = continuation
                }
            }
        }

        private func awaitGateAndAuth() async throws {
            if isGated {
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await self.waitForGate(id: id)
                } onCancel: {
                    Task { await self.cancelWaiter(id) }
                }
            }
            if delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            }
            _ = try await tokenProvider.accessToken()
        }

        func profile() async throws -> GmailProfile {
            profileCallCount += 1
            try await awaitGateAndAuth()
            return GmailProfile(emailAddress: "warm@example.org", historyID: "42")
        }

        func listLabels() async throws -> [GmailLabel] {
            try await awaitGateAndAuth()
            return [GmailLabel(id: "INBOX", name: "Inbox", type: "system")]
        }

        func listMessages(
            labelID _: String?,
            query _: String?,
            pageToken _: String?,
            maxResults _: Int
        ) async throws -> GmailMessagePage {
            try await awaitGateAndAuth()
            return GmailMessagePage()
        }

        func getMessage(messageID: String, format _: GmailMessageFormat) async throws -> GmailMessage {
            try await awaitGateAndAuth()
            return GmailMessage(id: messageID, threadID: "t-\(messageID)", labelIDs: ["INBOX"])
        }

        func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
            try await awaitGateAndAuth()
            return GmailAttachment(id: attachmentID, messageID: messageID, data: "")
        }
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        var count: Int { lock.withLock { value } }

        func increment() {
            lock.withLock { value += 1 }
        }
    }

    @Test("warm Gmail restore mounts cached Inbox before Keychain reads and defers localSearchIndex opening")
    func warmRestoreSkipsStartupKeychainAndIndexOpen() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryGmailAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))

        let store = try await Self.makeWarmStore(for: account)
        let tokenStore = SpyTokenStore(tokens: [account.id: Self.makeToken()])
        let indexOpenCount = AtomicCounter()
        let storeOpenCount = AtomicCounter()
        var capturedTransport: GatedGmailTransport?

        let connector = GmailAccountConnector(
            configurationStore: configStore,
            tokenStore: tokenStore,
            storeFactory: { _ in
                storeOpenCount.increment()
                return store
            },
            transportFactory: { _, provider in
                let transport = GatedGmailTransport(tokenProvider: provider, isGated: true)
                capturedTransport = transport
                return transport
            },
            refresher: OAuthTokenRefresher(tokenStore: tokenStore),
            platform: .macOS,
            localSearchIndexFactory: { _ in
                indexOpenCount.increment()
                return nil
            }
        )

        let restored = try #require(try await connector.restore(account))
        let inbox = try #require(try await restored.backend.folders().first(where: { $0.role == .inbox }))
        let (headers, _) = try await restored.backend.messages(in: inbox, pageToken: nil)

        // Cached Inbox is mounted with 0 Keychain reads, 0 eager localSearchIndex opens, and 1 SQLite store open.
        #expect(headers.map(\.id) == ["msg-1"])
        #expect(await tokenStore.readCount == 0)
        #expect(indexOpenCount.count == 0)
        #expect(storeOpenCount.count == 1)

        await capturedTransport?.releaseGate()
        await restored.backend.initialSyncSettled()
        #expect(await tokenStore.readCount >= 1)
        #expect(indexOpenCount.count == 0)
        await restored.backend.disconnect()
    }

    @Test(
        "missing Keychain token keeps warm cached mail readable and reports authenticationRequired, while cold restore throws missingToken"
    )
    func missingTokenWarmVsColdBehavior() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryGmailAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))
        let emptyTokenStore = SpyTokenStore(tokens: [:])

        // Warm restore with missing Keychain token succeeds from cache and surfaces authenticationRequired in sync health.
        let warmStore = try await Self.makeWarmStore(for: account)
        let warmConnector = GmailAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokenStore,
            storeFactory: { _ in warmStore },
            transportFactory: { _, provider in
                GatedGmailTransport(tokenProvider: provider, isGated: false)
            },
            refresher: OAuthTokenRefresher(tokenStore: emptyTokenStore),
            platform: .macOS
        )
        let restored = try #require(try await warmConnector.restore(account))
        let inbox = try #require(try await restored.backend.folders().first(where: { $0.role == .inbox }))
        let (headers, _) = try await restored.backend.messages(in: inbox, pageToken: nil)
        #expect(headers.map(\.id) == ["msg-1"])

        await restored.backend.initialSyncSettled()
        let health = await restored.backend.syncHealth(
            for: MailSourceID(accountID: account.id, mailboxID: account.id)
        )
        #expect(health.state == .authenticationRequired)
        await restored.backend.disconnect()

        // Cold restore (empty store) with missing token still fails closed with .missingToken.
        let coldStore = InMemoryGmailAccountStore()
        let coldConnector = GmailAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokenStore,
            storeFactory: { _ in coldStore },
            transportFactory: { _, provider in
                GatedGmailTransport(tokenProvider: provider, isGated: false)
            },
            refresher: OAuthTokenRefresher(tokenStore: emptyTokenStore),
            platform: .macOS
        )
        await #expect(throws: GmailAccountConnectorError.missingToken) {
            _ = try await coldConnector.restore(account)
        }
    }

    @Test("alternating Release benchmark: eager Keychain+index warm restore vs deferred cache-first Gmail restore")
    func alternatingWarmRestoreBenchmark() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryGmailAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))
        let warmStore = try await Self.makeWarmStore(for: account)
        let clock = ContinuousClock()
        let delayNs: UInt64 = 10_000_000 // 10 ms simulated Keychain / local-index open latency

        func measureBeforeEagerRestore() async throws -> (ms: Double, keyReads: Int, indexOpens: Int) {
            let tokens = SpyTokenStore(tokens: [account.id: Self.makeToken()], delayNanoseconds: delayNs)
            let indexOpens = AtomicCounter()
            let indexFactory: @Sendable (String) -> (any MailLocalSearchIndex)? = { _ in
                indexOpens.increment()
                usleep(10000)
                return nil
            }
            let connector = GmailAccountConnector(
                configurationStore: configStore,
                tokenStore: tokens,
                storeFactory: { _ in warmStore },
                transportFactory: { _, provider in
                    GatedGmailTransport(tokenProvider: provider, isGated: true)
                },
                refresher: OAuthTokenRefresher(tokenStore: tokens),
                platform: .macOS,
                localSearchIndexFactory: indexFactory
            )
            let start = clock.now
            // Pre-change path eagerly read Keychain and opened BrevSyncEngine before connect().
            _ = await tokens.token(for: account.id)
            _ = indexFactory(account.id)
            let connected = try #require(try await connector.restore(account))
            let inbox = try #require(try await connected.backend.folders().first(where: { $0.role == .inbox }))
            let (headers, _) = try await connected.backend.messages(in: inbox, pageToken: nil)
            let elapsed = clock.now - start
            #expect(headers.count == 1)
            let keyReads = await tokens.readCount
            await connected.backend.disconnect()
            return (Self.milliseconds(elapsed), keyReads, indexOpens.count)
        }

        func measureWarmCacheFirstRestore() async throws -> (ms: Double, keyReads: Int, indexOpens: Int) {
            let tokens = SpyTokenStore(tokens: [account.id: Self.makeToken()], delayNanoseconds: delayNs)
            let indexOpens = AtomicCounter()
            let connector = GmailAccountConnector(
                configurationStore: configStore,
                tokenStore: tokens,
                storeFactory: { _ in warmStore },
                transportFactory: { _, provider in
                    GatedGmailTransport(tokenProvider: provider, isGated: true)
                },
                refresher: OAuthTokenRefresher(tokenStore: tokens),
                platform: .macOS,
                localSearchIndexFactory: { _ in
                    indexOpens.increment()
                    usleep(10000)
                    return nil
                }
            )
            let start = clock.now
            let connected = try #require(try await connector.restore(account))
            let inbox = try #require(try await connected.backend.folders().first(where: { $0.role == .inbox }))
            let (headers, _) = try await connected.backend.messages(in: inbox, pageToken: nil)
            let elapsed = clock.now - start
            #expect(headers.count == 1)
            let keyReads = await tokens.readCount
            await connected.backend.disconnect()
            return (Self.milliseconds(elapsed), keyReads, indexOpens.count)
        }

        // Warm once.
        _ = try await measureBeforeEagerRestore()
        _ = try await measureWarmCacheFirstRestore()

        let runs = 7
        var blockingMs: [Double] = []
        var warmMs: [Double] = []
        var blockingKeyReads = 0
        var warmKeyReads = 0
        var blockingIndexOpens = 0
        var warmIndexOpens = 0

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let b = try await measureBeforeEagerRestore()
                blockingMs.append(b.ms)
                blockingKeyReads += b.keyReads
                blockingIndexOpens += b.indexOpens
                let w = try await measureWarmCacheFirstRestore()
                warmMs.append(w.ms)
                warmKeyReads += w.keyReads
                warmIndexOpens += w.indexOpens
            } else {
                let w = try await measureWarmCacheFirstRestore()
                warmMs.append(w.ms)
                warmKeyReads += w.keyReads
                warmIndexOpens += w.indexOpens
                let b = try await measureBeforeEagerRestore()
                blockingMs.append(b.ms)
                blockingKeyReads += b.keyReads
                blockingIndexOpens += b.indexOpens
            }
        }

        #expect(warmKeyReads == 0)
        #expect(warmIndexOpens == 0)
        let blockMed = Self.median(blockingMs)
        let warmMed = Self.median(warmMs)
        print(
            String(
                format: "PERF gmail.warm-restore runs=%d eager_ms_med=%.2f [%.2f..%.2f] deferred_ms_med=%.2f [%.2f..%.2f] speedup=%.1fx key_reads=%d->%d index_opens=%d->%d",
                runs,
                blockMed,
                blockingMs.min() ?? 0,
                blockingMs.max() ?? 0,
                warmMed,
                warmMs.min() ?? 0,
                warmMs.max() ?? 0,
                blockMed / max(warmMed, 0.001),
                blockingKeyReads,
                warmKeyReads,
                blockingIndexOpens,
                warmIndexOpens
            )
        )
    }

    private static func makeAccount() -> BrevAccount {
        BrevAccount(
            id: "gmail-api:sub-warm",
            displayName: "Warm Gmail",
            emailAddress: "warm@example.org",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
            backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
        )
    }

    private static func makeConfiguration(for account: BrevAccount) -> GoogleOAuthAccountConfiguration {
        GoogleOAuthAccountConfiguration(
            subject: "sub-warm",
            email: account.emailAddress,
            hostedDomain: nil,
            grantedScopes: ["openid", "email", "https://mail.google.com/"],
            platform: .macOS,
            providerMode: .gmailAPI
        )
    }

    private static func makeToken() -> Token {
        Token(
            accessToken: "valid-token",
            refreshToken: "refresh-token",
            expiresAt: Date(timeIntervalSinceNow: 3600),
            oauthMetadata: OAuthTokenMetadata(providerMode: .gmailAPI, googleSubject: "sub-warm")
        )
    }

    private static func makeWarmStore(for account: BrevAccount) async throws -> InMemoryGmailAccountStore {
        let store = InMemoryGmailAccountStore()
        let snapshot = GmailAccountSnapshot(
            accountID: account.id,
            state: GmailAccountState(accountID: account.id, emailAddress: account.emailAddress, historyID: "42"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 1, messagesUnread: 1)],
            messages: [
                GmailMessage(
                    id: "msg-1",
                    threadID: "t-1",
                    labelIDs: ["INBOX", "UNREAD"],
                    snippet: "Cached snippet",
                    internalDate: "1780000000000",
                    payload: GmailMessagePart(headers: [
                        GmailMessageHeader(name: "From", value: "alice@example.org"),
                        GmailMessageHeader(name: "Subject", value: "Cached subject"),
                        GmailMessageHeader(name: "Date", value: "Sun, 27 Dec 2026 12:00:00 +0000")
                    ])
                )
            ]
        )
        try await store.replaceSnapshot(snapshot)
        return store
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let (sec, atto) = duration.components
        return Double(sec) * 1000.0 + Double(atto) / 1e15
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
