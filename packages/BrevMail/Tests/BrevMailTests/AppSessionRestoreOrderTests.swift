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
import BrevBackend
@testable import BrevMail
import Foundation
import Testing

private actor StubTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]

    func token(for accountID: String) -> Token? {
        tokens[accountID]
    }

    func setToken(_ token: Token, for accountID: String) {
        tokens[accountID] = token
    }

    func clearToken(for accountID: String) {
        tokens[accountID] = nil
    }
}

@MainActor
struct AppSessionRestoreOrderTests {
    private actor GatedCountingAISecretStore: AIProviderSecretStore {
        private var keys: [AIProviderID: String] = [:]
        private var isGated = true
        private var gateWaiters: [CheckedContinuation<Void, Never>] = []
        private var firstReadArrived: CheckedContinuation<Void, Never>?
        private(set) var readCount = 0

        func waitUntilFirstRead() async {
            if readCount > 0 { return }
            await withCheckedContinuation { firstReadArrived = $0 }
        }

        func releaseGate() {
            isGated = false
            let pending = gateWaiters
            gateWaiters.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }

        func apiKey(for providerID: AIProviderID) async throws -> String? {
            readCount += 1
            if let waiter = firstReadArrived {
                firstReadArrived = nil
                waiter.resume()
            }
            if isGated {
                await withCheckedContinuation { gateWaiters.append($0) }
            }
            return keys[providerID]
        }

        func setAPIKey(_ apiKey: String, for providerID: AIProviderID) async throws {
            keys[providerID] = apiKey
        }

        func deleteAPIKey(for providerID: AIProviderID) async throws {
            keys[providerID] = nil
        }
    }

    @Test("all mailboxes are open before the key of their AI is read, and it is read once")
    func opensMailboxesBeforeAI() async throws {
        let suiteName = "AppSessionRestoreOrder-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let provider = try #require(AIProviderConfiguration(
            id: AIProviderID("shared-ai"),
            kind: .customOpenAICompatible,
            displayName: "Shared AI",
            endpointURL: URL(string: "https://ai.example.test/v1"),
            modelID: "mail-model",
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([provider])

        let secrets = GatedCountingAISecretStore()
        try await secrets.setAPIKey("sk-test", for: provider.id)
        try AIAssistantChoiceStore(defaults: defaults).setException(.noAI, accountID: "imap-smtp:user2@example.org")
        let resolver = AIProviderBackendResolver(
            defaults: defaults,
            secretStore: secrets,
            appleIntelligenceAvailability: { .unavailable(reason: "test") }
        )

        let accounts = (1 ... 4).map { idx in
            BrevAccount(
                id: "imap-smtp:user\(idx)@example.org",
                displayName: "User \(idx)",
                emailAddress: "user\(idx)@example.org"
            )
        }
        let backendsByID = Dictionary(uniqueKeysWithValues: accounts.map { account in
            (account.id, MockBackend(account: account))
        })

        let session = AppSession(
            accountStore: InMemoryAccountStore(accounts: accounts, current: accounts[0]),
            tokenStore: StubTokenStore(),
            restoreCoordinator: { account in
                guard let backend = backendsByID[account.id] else { return nil }
                return AppSession.LoginResult(backend: backend, account: account)
            },
            aiProviderBackendResolver: resolver,
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
            aiSettingsDefaults: defaults
        )

        let restoreTask = Task { @MainActor in
            await session.restoreAllAccounts()
        }

        await secrets.waitUntilFirstRead()
        #expect(session.backend?.account.id == accounts[0].id)
        #expect(session.visibleBackends.count == 4)
        #expect(!session.isRestoringSession)
        #expect(session.aiBackends.isEmpty)

        await secrets.releaseGate()
        await restoreTask.value

        #expect(await secrets.readCount == 1)
        #expect(Set(session.aiBackends.keys) == Set([accounts[0], accounts[2], accounts[3]].map(\.id)))
        #expect(session.aiBackend?.displayName == "Shared AI")
    }
}
