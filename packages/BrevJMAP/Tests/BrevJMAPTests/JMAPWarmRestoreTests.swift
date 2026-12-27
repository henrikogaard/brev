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
@testable import BrevJMAP
import Foundation
import Testing

@Suite("JMAP warm cache-first restore", .serialized)
struct JMAPWarmRestoreTests {
    private static let sessionURL = URL(string: "https://api.fastmail.com/jmap/session")!
    private static let apiURL = URL(string: "https://api.fastmail.com/jmap/api/")!

    private actor GatedTokenStore: TokenStore {
        private var tokens: [String: Token] = [:]
        private var delayNanoseconds: UInt64 = 0
        private var gateContinuation: CheckedContinuation<Void, Never>?
        private var isGated = false
        private(set) var readCount = 0

        func setGate(enabled: Bool) {
            isGated = enabled
            if !enabled {
                gateContinuation?.resume()
                gateContinuation = nil
            }
        }

        func setDelay(nanoseconds: UInt64) {
            delayNanoseconds = nanoseconds
        }

        func resetReadCount() {
            readCount = 0
        }

        func token(for accountID: String) async -> Token? {
            readCount += 1
            if isGated {
                await withCheckedContinuation { continuation in
                    if isGated {
                        gateContinuation = continuation
                    } else {
                        continuation.resume()
                    }
                }
            }
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            return tokens[accountID]
        }

        func setToken(_ token: Token, for accountID: String) throws {
            tokens[accountID] = token
        }

        func clearToken(for accountID: String) {
            tokens.removeValue(forKey: accountID)
        }
    }

    private actor RequestCounter {
        private(set) var sessionRequests = 0
        private(set) var apiRequests = 0

        func recordSession() { sessionRequests += 1 }
        func recordAPI() { apiRequests += 1 }
        func reset() {
            sessionRequests = 0
            apiRequests = 0
        }
    }

    private static func makeSessionJSON() -> Data {
        Data("""
        {
          "capabilities": {
            "urn:ietf:params:jmap:core": {
              "maxSizeUpload": 50000000,
              "maxCallsInRequest": 32,
              "maxObjectsInGet": 500
            },
            "urn:ietf:params:jmap:mail": {},
            "urn:ietf:params:jmap:submission": {}
          },
          "accounts": {
            "u123": {
              "name": "henrik@fastmail.com",
              "isPersonal": true,
              "isReadOnly": false,
              "accountCapabilities": {
                "urn:ietf:params:jmap:mail": {},
                "urn:ietf:params:jmap:submission": {}
              }
            }
          },
          "primaryAccounts": {
            "urn:ietf:params:jmap:mail": "u123",
            "urn:ietf:params:jmap:submission": "u123"
          },
          "username": "henrik@fastmail.com",
          "apiUrl": "https://api.fastmail.com/jmap/api/",
          "downloadUrl": "https://api.fastmail.com/jmap/download/{accountId}/{blobId}/{name}?accept={type}",
          "uploadUrl": "https://api.fastmail.com/jmap/upload/{accountId}/",
          "eventSourceUrl": "https://api.fastmail.com/jmap/eventsource/?types={types}&closeafter={closeafter}&ping={ping}",
          "state": "sess-1"
        }
        """.utf8)
    }

    private static func seedWarmStore(
        account: BrevAccount,
        store: SQLiteJMAPAccountStore
    ) async throws {
        try await store.saveAccountState(
            JMAPAccountSyncState(
                accountID: account.id,
                primaryAccountID: "u123",
                mailboxState: "mb-state-1",
                emailState: "em-state-1",
                identities: [],
                capabilities: [:],
                lastSuccessfulSyncAt: Date(timeIntervalSince1970: 1_780_000_000)
            )
        )
        let inbox = JMAPMailbox(
            id: "mb-inbox",
            name: "Inbox",
            role: "inbox",
            sortOrder: 1,
            totalEmails: 1,
            unreadEmails: 1
        )
        try await store.replaceMailboxes([inbox], mailboxState: "mb-state-1", accountID: account.id)
        let header = MessageHeader(
            id: "e-1",
            threadID: "t-1",
            folderID: "mb-inbox",
            from: Correspondent(name: "Alice", email: "alice@example.org"),
            to: [Correspondent(email: account.emailAddress)],
            subject: "Cached welcome",
            snippet: "Available before Keychain or network",
            date: Date(timeIntervalSince1970: 1_780_000_000),
            isRead: false
        )
        try await store.replaceFolderHeaders(
            [header],
            blobIDsByMessageID: ["e-1": "blob-1"],
            serverReceivedAtByMessageID: ["e-1": header.date],
            accountID: account.id,
            folderID: "mb-inbox"
        )
        try await store.saveBody(
            MessageBody(messageID: "e-1", plainText: "Cached body text"),
            accountID: account.id
        )
    }

    @Test("warm restore serves cached folders, headers, and bodies without waiting for Keychain or network")
    func warmRestoreServesCacheBeforeKeychainAndNetwork() async throws {
        let store = try SQLiteJMAPAccountStore.inMemory()
        let account = BrevAccount(
            id: BrevAccount.jmapAccountID(forEmailAddress: "henrik@fastmail.com"),
            displayName: "Henrik",
            emailAddress: "henrik@fastmail.com",
            backendIdentifier: BrevAccount.jmapBackendIdentifier,
            backendDisplayName: BrevAccount.jmapBackendDisplayName
        )
        try await Self.seedWarmStore(account: account, store: store)

        let configStore = InMemoryJMAPAccountConfigurationStore()
        try await configStore.setConfiguration(
            JMAPAccountConfiguration(
                accountID: account.id,
                emailAddress: account.emailAddress,
                displayName: account.displayName,
                sessionURL: Self.sessionURL,
                credentialID: "cred-1"
            )
        )
        let tokenStore = GatedTokenStore()
        try await tokenStore.setToken(
            Token(accessToken: "tok-secret", refreshToken: "", expiresAt: .distantFuture),
            for: "cred-1"
        )
        await tokenStore.setGate(enabled: true)

        let counter = RequestCounter()
        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                await counter.recordSession()
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            await counter.recordAPI()
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            switch decoded.methodCalls.first?.name {
            case "Mailbox/changes":
                let response = JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Mailbox/changes",
                            arguments: [
                                "accountId": .string("u123"),
                                "oldState": .string("mb-state-1"),
                                "newState": .string("mb-state-1"),
                                "hasMoreChanges": .bool(false),
                                "created": .array([]),
                                "updated": .array([]),
                                "destroyed": .array([])
                            ],
                            callID: "mc0"
                        )
                    ],
                    sessionState: "sess-1"
                )
                return try JMAPHTTPResponse(statusCode: 200, body: JSONEncoder().encode(response), finalURL: Self.apiURL)
            case "Email/changes":
                let response = JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/changes",
                            arguments: [
                                "accountId": .string("u123"),
                                "oldState": .string("em-state-1"),
                                "newState": .string("em-state-1"),
                                "hasMoreChanges": .bool(false),
                                "created": .array([]),
                                "updated": .array([]),
                                "destroyed": .array([])
                            ],
                            callID: "ec0"
                        )
                    ],
                    sessionState: "sess-1"
                )
                return try JMAPHTTPResponse(statusCode: 200, body: JSONEncoder().encode(response), finalURL: Self.apiURL)
            default:
                throw JMAPError.invalidResponse
            }
        }

        let connector = JMAPAccountConnector(
            configurationStore: configStore,
            tokenStore: tokenStore,
            transport: transport,
            accountStore: store
        )

        // Restore must complete while the Keychain token read is still blocked.
        let restored = try #require(try await connector.restore(account))
        #expect(restored.backend.capabilities.contains(.jmapMail))
        #expect(await counter.sessionRequests == 0)

        let folders = try await restored.backend.folders()
        let inbox = try #require(folders.first(where: { $0.role == .inbox }))
        let page = try await restored.backend.messages(in: inbox, pageToken: nil)
        #expect(page.headers.map(\.id) == ["e-1"])
        let body = try await restored.backend.body(for: "e-1")
        #expect(body.plainText == "Cached body text")
        #expect(await counter.sessionRequests == 0)
        #expect(await counter.apiRequests == 0)

        // Unblock Keychain: background discovery completes and live refresh succeeds.
        await tokenStore.setGate(enabled: false)
        await restored.backend.initialConnectSettled()
        #expect(await counter.sessionRequests == 1)

        try await restored.backend.refresh(folder: inbox)
        #expect(await counter.apiRequests >= 1)
        await restored.backend.disconnect()
    }

    @Test("warm restore with missing token keeps cache readable and surfaces reauth in sync health; cold restore throws")
    func warmRestoreMissingTokenSurfacesSyncHealthWhileColdThrows() async throws {
        let warmStore = try SQLiteJMAPAccountStore.inMemory()
        let account = BrevAccount(
            id: BrevAccount.jmapAccountID(forEmailAddress: "henrik@fastmail.com"),
            displayName: "Henrik",
            emailAddress: "henrik@fastmail.com",
            backendIdentifier: BrevAccount.jmapBackendIdentifier,
            backendDisplayName: BrevAccount.jmapBackendDisplayName
        )
        try await Self.seedWarmStore(account: account, store: warmStore)

        let configStore = InMemoryJMAPAccountConfigurationStore()
        try await configStore.setConfiguration(
            JMAPAccountConfiguration(
                accountID: account.id,
                emailAddress: account.emailAddress,
                displayName: account.displayName,
                sessionURL: Self.sessionURL,
                credentialID: "cred-missing"
            )
        )
        let emptyTokenStore = GatedTokenStore()
        let transport = MockJMAPHTTPTransport { _ in throw JMAPError.networkFailure }

        let warmConnector = JMAPAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokenStore,
            transport: transport,
            accountStore: warmStore
        )
        let restored = try #require(try await warmConnector.restore(account))
        let inbox = try #require(try await restored.backend.folders().first(where: { $0.role == .inbox }))
        #expect(try await restored.backend.messages(in: inbox, pageToken: nil).headers.map(\.id) == ["e-1"])

        await restored.backend.initialConnectSettled()
        let health = await restored.backend.syncHealth(
            for: MailSourceID(accountID: account.id, mailboxID: account.id)
        )
        #expect(health.state == .authenticationRequired)
        await restored.backend.disconnect()

        let coldStore = try SQLiteJMAPAccountStore.inMemory()
        let coldConnector = JMAPAccountConnector(
            configurationStore: configStore,
            tokenStore: emptyTokenStore,
            transport: transport,
            accountStore: coldStore
        )
        do {
            _ = try await coldConnector.restore(account)
            Issue.record("expected cold restore without token to throw authenticationRequired")
        } catch MailBackendError.authenticationRequired {
            // Expected
        }
    }

    @Test("provision still validates credentials synchronously even when warm cache already exists")
    func provisionValidatesSynchronouslyOverWarmCache() async throws {
        let store = try SQLiteJMAPAccountStore.inMemory()
        let account = BrevAccount(
            id: BrevAccount.jmapAccountID(forEmailAddress: "henrik@fastmail.com"),
            displayName: "Henrik",
            emailAddress: "henrik@fastmail.com",
            backendIdentifier: BrevAccount.jmapBackendIdentifier,
            backendDisplayName: BrevAccount.jmapBackendDisplayName
        )
        try await Self.seedWarmStore(account: account, store: store)

        let configStore = InMemoryJMAPAccountConfigurationStore()
        let tokenStore = GatedTokenStore()
        let transport = MockJMAPHTTPTransport { _ in
            JMAPHTTPResponse(statusCode: 401, body: Data(), finalURL: Self.sessionURL)
        }
        let connector = JMAPAccountConnector(
            configurationStore: configStore,
            tokenStore: tokenStore,
            transport: transport,
            accountStore: store
        )

        do {
            _ = try await connector.provision(
                JMAPAccountSetupRequest(
                    emailAddress: account.emailAddress,
                    displayName: account.displayName,
                    sessionURLString: Self.sessionURL.absoluteString,
                    bearerToken: "bad-token"
                )
            )
            Issue.record("expected provision with bad token to throw authenticationRequired")
        } catch MailBackendError.authenticationRequired {
            // Expected
        }
    }

    @Test("alternating benchmark: blocking session discovery vs cache-first warm JMAP restore")
    func benchmarkBlockingVersusCacheFirstRestore() async throws {
        let account = BrevAccount(
            id: BrevAccount.jmapAccountID(forEmailAddress: "henrik@fastmail.com"),
            displayName: "Henrik",
            emailAddress: "henrik@fastmail.com",
            backendIdentifier: BrevAccount.jmapBackendIdentifier,
            backendDisplayName: BrevAccount.jmapBackendDisplayName
        )
        let store = try SQLiteJMAPAccountStore.inMemory()
        try await Self.seedWarmStore(account: account, store: store)

        let configStore = InMemoryJMAPAccountConfigurationStore()
        try await configStore.setConfiguration(
            JMAPAccountConfiguration(
                accountID: account.id,
                emailAddress: account.emailAddress,
                displayName: account.displayName,
                sessionURL: Self.sessionURL,
                credentialID: "cred-bench"
            )
        )
        let tokenStore = GatedTokenStore()
        try await tokenStore.setToken(
            Token(accessToken: "tok-bench", refreshToken: "", expiresAt: .distantFuture),
            for: "cred-bench"
        )
        // Simulate a 20 ms Keychain + session-discovery round-trip.
        await tokenStore.setDelay(nanoseconds: 10_000_000)

        let counter = RequestCounter()
        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                await counter.recordSession()
                try? await Task.sleep(nanoseconds: 10_000_000)
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            throw JMAPError.networkFailure
        }

        let runs = 7
        var blockingMs: [Double] = []
        var cacheFirstMs: [Double] = []
        var blockingRequests = 0
        var cacheFirstRequests = 0
        let clock = ContinuousClock()

        func measureBlocking() async throws -> (ms: Double, reqs: Int) {
            await counter.reset()
            let backend = JMAPBackend(
                account: account,
                sessionURL: Self.sessionURL,
                tokenProvider: JMAPTokenStoreAccessTokenProvider(credentialID: "cred-bench", tokenStore: tokenStore),
                transport: transport,
                store: store
            )
            let start = clock.now
            try await backend.connect(allowCacheFirst: false)
            _ = try await backend.folders()
            let elapsed = clock.now - start
            let reqs = await counter.sessionRequests
            await backend.disconnect()
            return (Self.milliseconds(elapsed), reqs)
        }

        func measureCacheFirst() async throws -> (ms: Double, reqs: Int) {
            await counter.reset()
            let connector = JMAPAccountConnector(
                configurationStore: configStore,
                tokenStore: tokenStore,
                transport: transport,
                accountStore: store
            )
            let start = clock.now
            let restored = try #require(try await connector.restore(account))
            let inbox = try #require(try await restored.backend.folders().first(where: { $0.role == .inbox }))
            _ = try await restored.backend.messages(in: inbox, pageToken: nil)
            let elapsed = clock.now - start
            let reqs = await counter.sessionRequests
            await restored.backend.disconnect()
            return (Self.milliseconds(elapsed), reqs)
        }

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let b = try await measureBlocking()
                let c = try await measureCacheFirst()
                blockingMs.append(b.ms)
                blockingRequests += b.reqs
                cacheFirstMs.append(c.ms)
                cacheFirstRequests += c.reqs
            } else {
                let c = try await measureCacheFirst()
                let b = try await measureBlocking()
                cacheFirstMs.append(c.ms)
                cacheFirstRequests += c.reqs
                blockingMs.append(b.ms)
                blockingRequests += b.reqs
            }
        }

        let bSorted = blockingMs.sorted()
        let cSorted = cacheFirstMs.sorted()
        print(
            String(
                format: "PERF jmap.warm-restore runs=%d blocking_ms_med=%.2f [%.2f..%.2f] cache_first_ms_med=%.2f [%.2f..%.2f] blocking_reqs=%d cache_first_reqs=%d",
                runs,
                bSorted[runs / 2], bSorted.first ?? 0, bSorted.last ?? 0,
                cSorted[runs / 2], cSorted.first ?? 0, cSorted.last ?? 0,
                blockingRequests, cacheFirstRequests
            )
        )
        #expect(blockingRequests == runs)
        #expect(cacheFirstRequests == 0)
        #expect(cSorted[runs / 2] < bSorted[runs / 2])
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
