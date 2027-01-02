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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

@Suite("Microsoft Graph warm cache-first restore off Keychain and network", .serialized)
struct MicrosoftGraphWarmRestoreTests {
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
    }

    private actor GatedGraphClient: MicrosoftGraphClientProtocol {
        private let tokenProvider: any MicrosoftGraphAccessTokenProvider
        private let delayNanoseconds: UInt64
        private var isGated: Bool
        private var gateContinuations: [UUID: CheckedContinuation<Void, Error>] = [:]
        private(set) var profileCallCount = 0

        init(
            tokenProvider: any MicrosoftGraphAccessTokenProvider,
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
            _ = try await tokenProvider.accessToken(forceRefresh: false)
        }

        func fetchProfile(scope _: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphUserProfile {
            profileCallCount += 1
            try await awaitGateAndAuth()
            return MicrosoftGraphUserProfile(
                id: "u-1",
                displayName: "Warm User",
                mail: "warm@contoso.com",
                userPrincipalName: "warm@contoso.com"
            )
        }

        func listFolders(scope _: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphMailFolder] {
            try await awaitGateAndAuth()
            return [MicrosoftGraphMailFolder(id: "inbox", displayName: "Inbox", unreadItemCount: 1, totalItemCount: 1)]
        }

        func deltaFolders(
            scope _: MicrosoftGraphMailboxScope,
            deltaLink _: String?
        ) async throws -> MicrosoftGraphFolderDeltaResult {
            try await awaitGateAndAuth()
            return MicrosoftGraphFolderDeltaResult(
                upserted: [MicrosoftGraphMailFolder(id: "inbox", displayName: "Inbox", unreadItemCount: 1, totalItemCount: 1)],
                removedIDs: [],
                deltaLink: "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=next"
            )
        }

        func wellKnownFolderID(_: String, scope _: MicrosoftGraphMailboxScope) async throws -> String? {
            nil
        }

        func createFolder(
            name _: String,
            parentID _: String?,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMailFolder {
            throw MicrosoftGraphError.invalidResponse
        }

        func renameFolder(
            id _: String,
            name _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMailFolder {
            throw MicrosoftGraphError.invalidResponse
        }

        func deleteFolder(id _: String, scope _: MicrosoftGraphMailboxScope) async throws {
            throw MicrosoftGraphError.invalidResponse
        }

        func listMessages(
            folderID _: String,
            scope _: MicrosoftGraphMailboxScope,
            pageSize _: Int,
            nextLink _: String?
        ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
            try await awaitGateAndAuth()
            return ([], nil)
        }

        func deltaMessages(
            folderID _: String,
            scope _: MicrosoftGraphMailboxScope,
            deltaLink _: String?,
            pageSize _: Int
        ) async throws -> MicrosoftGraphMessageDeltaResult {
            try await awaitGateAndAuth()
            return MicrosoftGraphMessageDeltaResult(upserted: [], removedIDs: [], deltaLink: nil)
        }

        func fetchMessage(
            id _: String,
            scope _: MicrosoftGraphMailboxScope,
            includeBody _: Bool
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func fetchRawMIME(messageID _: String, scope _: MicrosoftGraphMailboxScope) async throws -> Data {
            throw MicrosoftGraphError.invalidResponse
        }

        func listAttachments(
            messageID _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> [MicrosoftGraphAttachment] {
            []
        }

        func fetchAttachment(
            messageID _: String,
            attachmentID _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphAttachment {
            throw MicrosoftGraphError.invalidResponse
        }

        func updateMessage(
            id _: String,
            patch _: MicrosoftGraphMessagePatch,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func moveMessage(
            id _: String,
            destinationFolderID _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func copyMessage(
            id _: String,
            destinationFolderID _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func deleteMessage(id _: String, scope _: MicrosoftGraphMailboxScope) async throws {}

        func createDraft(
            _: MicrosoftGraphDraftPayload,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func createReply(messageID _: String, scope _: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func updateDraft(
            id _: String,
            payload _: MicrosoftGraphDraftPayload,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphMessage {
            throw MicrosoftGraphError.invalidResponse
        }

        func addAttachment(
            messageID _: String,
            attachment _: MicrosoftGraphFileAttachmentUpload,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphAttachment {
            throw MicrosoftGraphError.invalidResponse
        }

        func deleteAttachment(
            messageID _: String,
            attachmentID _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws {}

        func sendDraft(id _: String, scope _: MicrosoftGraphMailboxScope) async throws {}

        func sendMail(
            _: MicrosoftGraphSendMailRequest,
            scope _: MicrosoftGraphMailboxScope
        ) async throws {}

        func findMessages(
            _: MicrosoftGraphMessageQuery,
            folderID _: String?,
            scope _: MicrosoftGraphMailboxScope,
            pageSize _: Int,
            nextLink _: String?
        ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
            ([], nil)
        }

        func listCategories(scope _: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphOutlookCategory] {
            try await awaitGateAndAuth()
            return []
        }

        func createCategory(
            displayName _: String,
            colorPreset _: String?,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphOutlookCategory {
            throw MicrosoftGraphError.invalidResponse
        }

        func updateCategory(
            id _: String,
            colorPreset _: String,
            scope _: MicrosoftGraphMailboxScope
        ) async throws -> MicrosoftGraphOutlookCategory {
            throw MicrosoftGraphError.invalidResponse
        }

        func deleteCategory(id _: String, scope _: MicrosoftGraphMailboxScope) async throws {}
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    private final class ClientBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: GatedGraphClient?
        func set(_ client: GatedGraphClient) { lock.withLock { value = client } }
        func get() -> GatedGraphClient? { lock.withLock { value } }
    }

    @Test("warm Graph restore mounts cached folders and Inbox before Keychain or network calls")
    func warmRestoreSkipsKeychainAndNetwork() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryMicrosoftGraphAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))
        let store = try await Self.makeWarmStore(for: account)
        let tokens = SpyTokenStore(tokens: [account.id: Self.makeToken()])
        let storeOpens = AtomicCounter()
        let clientBox = ClientBox()

        let connector = MicrosoftGraphAccountConnector(
            configurationStore: configStore,
            tokenStore: tokens,
            storeFactory: { _ in
                storeOpens.increment()
                return store
            },
            clientFactory: { _, tokenProvider in
                let client = GatedGraphClient(tokenProvider: tokenProvider, isGated: true)
                clientBox.set(client)
                return client
            },
            refresher: MicrosoftGraphOAuthScopes.makeTokenRefresher(
                tokenStore: tokens,
                coordinator: OAuthRefreshCoordinator()
            )
        )

        let restored = try #require(try await connector.restore(account))
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        let folders = try await restored.backend.cachedFolders(in: source)
        let inbox = try #require(folders.first(where: { $0.role == .inbox }))
        let headers = try await restored.backend.cachedMessageHeaders(in: inbox, sourceID: source)

        #expect(headers.map(\.id) == ["m-cached-1"])
        #expect(await tokens.readCount == 0)
        #expect(storeOpens.count == 1)

        await clientBox.get()?.releaseGate()
        await restored.backend.initialSyncSettled()
        #expect(await tokens.readCount >= 1)
        #expect(restored.backend.currentProfile?.displayName == "Warm User")
        await restored.backend.disconnect()
    }

    @Test(
        "missing token keeps warm Graph cache readable with authenticationRequired health, while cold restore throws missingToken"
    )
    func missingTokenWarmVsCold() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryMicrosoftGraphAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))
        let emptyTokens = SpyTokenStore(tokens: [:])

        let warmStore = try await Self.makeWarmStore(for: account)
        let warmConnector = MicrosoftGraphAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokens,
            storeFactory: { _ in warmStore },
            clientFactory: { _, provider in GatedGraphClient(tokenProvider: provider, isGated: false) },
            refresher: MicrosoftGraphOAuthScopes.makeTokenRefresher(
                tokenStore: emptyTokens,
                coordinator: OAuthRefreshCoordinator()
            )
        )
        let restored = try #require(try await warmConnector.restore(account))
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        let inbox = try #require(try await restored.backend.cachedFolders(in: source).first(where: { $0.role == .inbox }))
        #expect(try await restored.backend.cachedMessageHeaders(in: inbox, sourceID: source).map(\.id) == ["m-cached-1"])

        await restored.backend.initialSyncSettled()
        let health = await restored.backend.syncHealth(for: source)
        #expect(health.state == .authenticationRequired)
        await restored.backend.disconnect()

        let coldStore = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let coldConnector = MicrosoftGraphAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokens,
            storeFactory: { _ in coldStore },
            clientFactory: { _, provider in GatedGraphClient(tokenProvider: provider, isGated: false) },
            refresher: MicrosoftGraphOAuthScopes.makeTokenRefresher(
                tokenStore: emptyTokens,
                coordinator: OAuthRefreshCoordinator()
            )
        )
        await #expect(throws: MicrosoftGraphAccountConnectorError.missingToken) {
            _ = try await coldConnector.restore(account)
        }
    }

    @Test("alternating Release benchmark: blocking Keychain+network restore vs cache-first warm Graph restore")
    func alternatingWarmRestoreBenchmark() async throws {
        let account = Self.makeAccount()
        let configStore = InMemoryMicrosoftGraphAccountConfigurationStore()
        try await configStore.setConfiguration(Self.makeConfiguration(for: account))
        let warmStore = try await Self.makeWarmStore(for: account)
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        let clock = ContinuousClock()
        let delayNs: UInt64 = 10_000_000

        func measureBlocking() async throws -> (ms: Double, keyReads: Int, profileCalls: Int) {
            let tokens = SpyTokenStore(tokens: [account.id: Self.makeToken()], delayNanoseconds: delayNs)
            let tokenProvider = MicrosoftGraphOAuthAccessTokenProvider(
                accountID: account.id,
                tokenStore: tokens,
                refresher: MicrosoftGraphOAuthScopes.makeTokenRefresher(
                    tokenStore: tokens,
                    coordinator: OAuthRefreshCoordinator()
                )
            )
            let client = GatedGraphClient(tokenProvider: tokenProvider, delayNanoseconds: delayNs, isGated: false)
            let backend = MicrosoftGraphBackend(account: account, client: client, store: warmStore)
            let start = clock.now
            _ = await tokens.token(for: account.id)
            try await backend.connect(allowCacheFirst: false)
            let inbox = try #require(try await backend.cachedFolders(in: source).first(where: { $0.role == .inbox }))
            let headers = try await backend.cachedMessageHeaders(in: inbox, sourceID: source)
            let elapsed = clock.now - start
            #expect(headers.count == 1)
            let reads = await tokens.readCount
            let profiles = await client.profileCallCount
            await backend.disconnect()
            return (Self.milliseconds(elapsed), reads, profiles)
        }

        func measureCacheFirst() async throws -> (ms: Double, keyReads: Int, profileCalls: Int) {
            let tokens = SpyTokenStore(tokens: [account.id: Self.makeToken()], delayNanoseconds: delayNs)
            let clientBox = ClientBox()
            let connector = MicrosoftGraphAccountConnector(
                configurationStore: configStore,
                tokenStore: tokens,
                storeFactory: { _ in warmStore },
                clientFactory: { _, provider in
                    let client = GatedGraphClient(tokenProvider: provider, delayNanoseconds: delayNs, isGated: true)
                    clientBox.set(client)
                    return client
                },
                refresher: MicrosoftGraphOAuthScopes.makeTokenRefresher(
                    tokenStore: tokens,
                    coordinator: OAuthRefreshCoordinator()
                )
            )
            let start = clock.now
            let restored = try #require(try await connector.restore(account))
            let inbox = try #require(try await restored.backend.cachedFolders(in: source).first(where: { $0.role == .inbox }))
            let headers = try await restored.backend.cachedMessageHeaders(in: inbox, sourceID: source)
            let elapsed = clock.now - start
            #expect(headers.count == 1)
            let reads = await tokens.readCount
            let profiles = await clientBox.get()?.profileCallCount ?? 0
            await restored.backend.disconnect()
            return (Self.milliseconds(elapsed), reads, profiles)
        }

        _ = try await measureBlocking()
        _ = try await measureCacheFirst()

        let runs = 7
        var blockingMs: [Double] = []
        var warmMs: [Double] = []
        var blockingKeyReads = 0
        var warmKeyReads = 0

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let b = try await measureBlocking()
                let w = try await measureCacheFirst()
                blockingMs.append(b.ms)
                blockingKeyReads += b.keyReads
                warmMs.append(w.ms)
                warmKeyReads += w.keyReads
            } else {
                let w = try await measureCacheFirst()
                let b = try await measureBlocking()
                warmMs.append(w.ms)
                warmKeyReads += w.keyReads
                blockingMs.append(b.ms)
                blockingKeyReads += b.keyReads
            }
        }

        #expect(warmKeyReads == 0)
        let blockMed = Self.median(blockingMs)
        let warmMed = Self.median(warmMs)
        print(
            String(
                format: "PERF graph.warm-restore runs=%d blocking_ms_med=%.2f [%.2f..%.2f] warm_ms_med=%.2f [%.2f..%.2f] speedup=%.1fx key_reads=%d->%d",
                runs,
                blockMed, blockingMs.min() ?? 0, blockingMs.max() ?? 0,
                warmMed, warmMs.min() ?? 0, warmMs.max() ?? 0,
                blockMed / max(warmMed, 0.001),
                blockingKeyReads, warmKeyReads
            )
        )
    }

    private static func makeAccount() -> BrevAccount {
        BrevAccount(
            id: "microsoft-graph:warm@contoso.com",
            displayName: "Warm User",
            emailAddress: "warm@contoso.com",
            backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
            backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
        )
    }

    private static func makeConfiguration(for account: BrevAccount) -> MicrosoftGraphAccountConfiguration {
        MicrosoftGraphAccountConfiguration(
            accountID: account.id,
            emailAddress: account.emailAddress,
            displayName: account.displayName,
            subject: "oid-warm",
            tenantID: "tid-warm",
            grantedScopes: Set(MicrosoftGraphOAuthScopes.coreMailScopes)
        )
    }

    private static func makeToken() -> Token {
        Token(
            accessToken: "graph-valid-token",
            refreshToken: "graph-refresh-token",
            expiresAt: Date(timeIntervalSinceNow: 3600)
        )
    }

    private static func makeWarmStore(for account: BrevAccount) async throws -> SQLiteMicrosoftGraphAccountStore {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        try await store.replaceFolders(
            [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 1, totalCount: 1)],
            accountID: account.id,
            mailboxKey: MicrosoftGraphMailboxScope.me.mailboxKey
        )
        let header = MessageHeader(
            id: "m-cached-1",
            threadID: "c-1",
            folderID: "inbox",
            from: Correspondent(name: "Alice", email: "alice@contoso.com"),
            subject: "Cached Graph mail",
            snippet: "Immediate offline render",
            date: Date(timeIntervalSince1970: 1_780_000_000)
        )
        try await store.upsertMessages(
            [header],
            accountID: account.id,
            mailboxKey: MicrosoftGraphMailboxScope.me.mailboxKey
        )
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
