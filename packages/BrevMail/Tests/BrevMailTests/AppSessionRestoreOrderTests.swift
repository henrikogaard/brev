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
    /// Counts how often a key is read. Reading one takes until `releaseGate()` if the gate is closed.
    private actor AISecretStore: AIProviderSecretStore {
        private var isGated: Bool
        private var gateWaiters: [CheckedContinuation<Void, Never>] = []
        private(set) var readCount = 0

        init(isGated: Bool) { self.isGated = isGated }

        func releaseGate() {
            isGated = false
            gateWaiters.forEach { $0.resume() }
            gateWaiters.removeAll()
        }

        func apiKey(for _: AIProviderID) async throws -> String? {
            readCount += 1
            if isGated { await withCheckedContinuation { gateWaiters.append($0) } }
            return "sk-test"
        }

        func setAPIKey(_: String, for _: AIProviderID) async throws {}
        func deleteAPIKey(for _: AIProviderID) async throws {}
    }

    /// What happens while an account is being opened.
    private final class Opening {
        var action: ((BrevAccount.ID) async -> Void)?
    }

    /// Accounts that all use one AI service, before they are restored.
    private struct Stored {
        let session: AppSession
        let accounts: [BrevAccount]
        let defaults: UserDefaults
        let opening: Opening
        private let suite = "AppSessionRestoreOrder-\(UUID().uuidString)"

        /// - Parameters:
        ///   - broken: The account that can't be opened.
        ///   - withoutAI: The account the user wants no AI for.
        @MainActor
        init(count: Int, secrets: AISecretStore, broken: Int? = nil, withoutAI: Int? = nil) throws {
            let accounts = (0 ..< count).map { index in
                BrevAccount(
                    id: "imap-smtp:user\(index)@example.org", displayName: "User \(index)",
                    emailAddress: "user\(index)@example.org"
                )
            }
            let defaults = try #require(UserDefaults(suiteName: suite))
            let provider = try #require(AIProviderConfiguration(
                id: AIProviderID("shared-ai"), kind: .customOpenAICompatible, displayName: "Shared AI",
                endpointURL: URL(string: "https://ai.example.test/v1"), modelID: "mail-model", isEnabled: true,
                isDefault: true, assignedAccountID: nil
            ))
            try AIProviderConfigurationStore(defaults: defaults).save([provider])
            if let withoutAI {
                try AIAssistantChoiceStore(defaults: defaults).setException(.noAI, accountID: accounts[withoutAI].id)
            }
            let opened = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { index, account in
                (account.id, index == broken ? nil : MockBackend(account: account))
            })
            let opening = Opening()
            self.accounts = accounts
            self.defaults = defaults
            self.opening = opening
            session = AppSession(
                accountStore: InMemoryAccountStore(accounts: accounts, current: accounts[0]),
                tokenStore: StubTokenStore(),
                restoreCoordinator: { account in
                    await opening.action?(account.id)
                    return opened[account.id].flatMap(\.self).map {
                        AppSession.LoginResult(backend: $0, account: account)
                    }
                },
                aiProviderBackendResolver: AIProviderBackendResolver(
                    defaults: defaults, secretStore: secrets,
                    appleIntelligenceAvailability: { .unavailable(reason: "test") }
                ),
                agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
                aiSettingsDefaults: defaults
            )
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }

    /// What the mail window shows of a session.
    private struct Shown {
        let current: BrevAccount.ID?
        let accountsWithAI: Set<BrevAccount.ID>
        let isRestoring: Bool

        @MainActor
        init(_ session: AppSession) {
            current = session.backend?.account.id
            accountsWithAI = Set(session.aiBackends.keys)
            isRestoring = session.isRestoringSession
        }
    }

    @Test("a mailbox comes on screen with its AI, in one update of the window", arguments: [1, 3])
    func opensMailboxWithItsAI(count: Int) async throws {
        let stored = try Stored(count: count, secrets: AISecretStore(isGated: false))
        defer { stored.cleanUp() }
        let session = stored.session
        session.longestWaitForAI = 30_000_000_000
        var updates: [Shown] = []
        // This task runs as soon as the restore waits for something. Then SwiftUI would go through the window as well.
        withObservationTracking { _ = session.visibleBackends.count } onChange: {
            Task { @MainActor in updates.append(Shown(session)) }
        }
        await session.restoreAllAccounts()
        while updates.isEmpty {
            await Task.yield()
        }

        let first = try #require(updates.first)
        #expect(first.current == stored.accounts[0].id)
        #expect(first.accountsWithAI.contains(stored.accounts[0].id))
        #expect(first.isRestoring == (count > 1))
    }

    @Test("a key that is slow to read holds up no mailbox, and it is read once for all of them")
    func opensMailboxesBeforeSlowAI() async throws {
        let secrets = AISecretStore(isGated: true)
        let stored = try Stored(count: 4, secrets: secrets, withoutAI: 1)
        defer { stored.cleanUp() }
        let session = stored.session
        let restore = Task { await session.restoreAllAccounts() }
        // Tries and not seconds: on a slow machine over a thousand tests wait for the main thread together.
        for _ in 0 ..< 4000 where session.visibleBackends.count < 4 || session.isRestoringSession {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(Shown(session).current == stored.accounts[0].id)
        #expect(session.visibleBackends.count == 4)
        #expect(!session.isRestoringSession)
        #expect(session.aiBackends.isEmpty)

        await secrets.releaseGate()
        await restore.value
        #expect(await secrets.readCount == 1)
        #expect(Set(session.aiBackends.keys) == Set([0, 2, 3].map { stored.accounts[$0].id }))
        #expect(session.aiBackend?.displayName == "Shared AI")
    }

    @Test("AI settings that change while the mailboxes open hold for all of them")
    func changedSettingsHoldForEveryMailbox() async throws {
        let stored = try Stored(count: 2, secrets: AISecretStore(isGated: false))
        defer { stored.cleanUp() }
        let session = stored.session
        stored.opening.action = { [accounts = stored.accounts] accountID in
            guard accountID == accounts[1].id else { return }
            #expect(session.visibleBackends.map(\.account.id) == [accounts[0].id])
            await session.reloadConfiguredAIBackends()
        }
        await session.restoreAllAccounts()
        stored.opening.action = nil
        #expect(Set(session.aiBackends.keys) == Set(stored.accounts.map(\.id)))
    }

    @Test("an account that can't be opened gets no AI")
    func brokenAccountGetsNoAI() async throws {
        let stored = try Stored(count: 2, secrets: AISecretStore(isGated: false), broken: 1)
        defer { stored.cleanUp() }
        await stored.session.restoreAllAccounts()
        #expect(Set(stored.session.aiBackends.keys) == [stored.accounts[0].id])
        #expect(stored.session.accountRestoreErrors.keys.map(\.self) == [stored.accounts[1].id])
    }
}
