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

@testable import BrevAI
import Foundation
import Testing

@Suite("Which assistant helps with which account")
struct AIAssistantChoiceTests {
    private let defaults: UserDefaults
    private let store: AIAssistantChoiceStore
    private let accounts = ["work", "home", "club"]
    private let cloud = AIProviderID("cloud")
    private let local = AIProviderID("local")

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "AIAssistantChoice-\(UUID().uuidString)"))
        store = AIAssistantChoiceStore(defaults: defaults)
        try AIProviderConfigurationStore(defaults: defaults).save([Self.configuration(cloud), Self.configuration(local)])
    }

    private static func configuration(_ id: AIProviderID) -> AIProviderConfiguration {
        AIProviderConfiguration(
            id: id, kind: .openAICompatible, displayName: id.rawValue,
            endpointURL: URL(string: "https://\(id.rawValue).example.test/v1"), modelID: "model",
            isEnabled: false, isDefault: false, assignedAccountID: nil
        )!
    }

    private var choice: AIAssistantChoice { store.load(accountIDs: accounts) }

    @Test("Nothing helps until something is chosen")
    func startsEmpty() {
        #expect(choice == AIAssistantChoice())
        #expect(choice.assistant(for: "work") == nil)
    }

    @Test("A chosen provider is switched on and helps with every account")
    func usesProvider() throws {
        try store.use(.provider(cloud), accountIDs: accounts)
        #expect(choice == AIAssistantChoice(main: .provider(cloud)))
        let providers = try AIProviderConfigurationStore(defaults: defaults).load()
        #expect(providers.filter(\.isEnabled).map(\.id) == [cloud])

        try store.use(.provider(local), accountIDs: accounts)
        #expect(choice == AIAssistantChoice(main: .provider(local)))
        // The provider wins over AI that comes with an account.
        let assignments = try AIProviderAccountAssignmentStore(defaults: defaults).load()
        #expect(accounts.allSatisfy { assignments.providerID(forAccountID: $0) == local })
    }

    @Test("An app on this Mac helps with every account, also one that is added later")
    func usesClient() throws {
        try store.use(.provider(cloud), accountIDs: accounts)
        try store.use(.client("opencode"), accountIDs: accounts)
        #expect(choice == AIAssistantChoice(main: .client("opencode")))
        #expect(store.load(accountIDs: accounts + ["new"]).assistant(for: "new") == .client("opencode"))
    }

    @Test("An account keeps its own choice when the main assistant changes")
    func keepsExceptions() throws {
        try store.use(.provider(cloud), accountIDs: accounts)
        try store.setException(.provider(local), accountID: "home")
        try store.setException(.noAI, accountID: "club")
        #expect(choice.exceptions == ["home": .provider(local), "club": .noAI])

        for main in [AIAssistantChoice.Assistant.client("codex"), .provider(cloud), .client("opencode")] {
            try store.use(main, accountIDs: accounts)
            #expect(choice.assistant(for: "work") == main)
            #expect(choice.assistant(for: "home") == .provider(local))
            #expect(choice.assistant(for: "club") == nil)
        }
    }

    @Test("An account can follow the main assistant again")
    func removesExceptions() throws {
        for main in [AIAssistantChoice.Assistant.provider(cloud), .client("codex")] {
            try store.use(main, accountIDs: accounts)
            for exception in [AIAssistantChoice.Exception.provider(local), .noAI] {
                try store.setException(exception, accountID: "home")
                #expect(choice.exceptions == ["home": exception])
                try store.setException(nil, accountID: "home")
                #expect(choice == AIAssistantChoice(main: main))
            }
        }
    }

    @Test("Choosing the main assistant for one account is no exception")
    func sameAsMainIsNoException() throws {
        try store.use(.provider(cloud), accountIDs: accounts)
        try store.setException(.provider(cloud), accountID: "home")
        #expect(choice.exceptions.isEmpty)
    }

    @Test("An account never silently moves to another provider when its own is switched off")
    func switchedOffProviderStays() throws {
        try store.use(.provider(cloud), accountIDs: accounts)
        try store.setException(.provider(local), accountID: "home")
        let providers = AIProviderConfigurationStore(defaults: defaults)
        try providers.save(providers.load().map { provider in
            var provider = provider
            if provider.id == local { provider.isEnabled = false }
            return provider
        })
        #expect(choice.assistant(for: "home") == .provider(local))
    }

    @Test("A provider that every account uses is the main one, also without being the default")
    func sharedProviderIsMain() throws {
        for account in accounts {
            try store.setException(.provider(local), accountID: account)
        }
        #expect(choice == AIAssistantChoice(main: .provider(local)))
    }

    @Test("A removed account leaves nothing behind")
    func removesAccount() throws {
        try store.use(.client("codex"), accountIDs: accounts)
        try store.setException(.provider(local), accountID: "home")
        try store.setException(.noAI, accountID: "club")
        store.removeAccount("home")
        store.removeAccount("club")
        #expect(choice == AIAssistantChoice(main: .client("codex")))
        #expect(store.accountsWithoutAI.isEmpty)
    }

    @Test("Settings from older versions of Brev keep their meaning", arguments: [
        (#"{"isBridgeListenerEnabled":true,"activeHarnessID":"opencode"}"#, ["work", "home", "club"]),
        (#"{"isBridgeListenerEnabled":true,"activeHarnessID":"opencode","participatingAccountIDs":["home"]}"#, ["home"]),
        (#"{"isBridgeListenerEnabled":false,"activeHarnessID":"opencode"}"#, []),
    ])
    func readsOlderSettings(json: String, included: [String]) throws {
        defaults.set(Data(json.utf8), forKey: LocalAssistantSettings.key)
        #expect(accounts.filter { choice.assistant(for: $0) == .client("opencode") } == included)
        // The stored form can be read back.
        LocalAssistantSettings.load(from: defaults).save(to: defaults)
        #expect(accounts.filter { choice.assistant(for: $0) == .client("opencode") } == included)
        // A new choice is for every account again.
        try store.use(.client("codex"), accountIDs: accounts)
        #expect(choice == AIAssistantChoice(main: .client("codex")))
    }

    @Test("Quotes keep the words of an argument together")
    func splitsArguments() {
        let settings = LocalAssistantSettings(customArguments: #"--mode "mail only"  --quiet '' 'it "works"'"#)
        #expect(settings.customArgumentList == ["--mode", "mail only", "--quiet", "", #"it "works""#])
        #expect(LocalAssistantSettings().customArgumentList.isEmpty)
    }
}
