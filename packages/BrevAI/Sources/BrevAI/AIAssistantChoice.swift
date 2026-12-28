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

/// Which assistant helps with which account.
public struct AIAssistantChoice: Equatable, Sendable {
    /// An assistant the user can choose.
    public enum Assistant: Hashable, Sendable {
        /// An AI app on this Mac, by its identifier.
        case client(String)
        /// A provider set up in Brev.
        case provider(AIProviderID)
    }

    /// What one account has instead of the main assistant.
    public enum Exception: Hashable, Sendable {
        /// Another provider.
        case provider(AIProviderID)
        /// No AI at all.
        case noAI
    }

    /// The assistant for every account without an exception.
    public let main: Assistant?
    /// Exceptions by account.
    public let exceptions: [String: Exception]

    /// Creates a choice.
    public init(main: Assistant? = nil, exceptions: [String: Exception] = [:]) {
        self.main = main
        self.exceptions = exceptions
    }

    /// What helps with `accountID`.
    public func assistant(for accountID: String) -> Assistant? {
        switch exceptions[accountID] {
        case .provider(let id): .provider(id)
        case .noAI: nil
        case nil: main
        }
    }
}

/// An assistant, as a menu shows it.
public struct AIAssistantOption: Equatable, Identifiable, Sendable {
    /// The assistant.
    public let assistant: AIAssistantChoice.Assistant
    /// Its name.
    public let name: String
    /// Where the text goes, in a few words.
    public let label: String

    public var id: AIAssistantChoice.Assistant { assistant }

    /// Creates an option.
    public init(assistant: AIAssistantChoice.Assistant, name: String, label: String) {
        self.assistant = assistant
        self.name = name
        self.label = label
    }
}

/// Reads and changes which assistant helps with which account.
///
/// Several older settings hold the choice together: the app in use on this Mac, the default provider, and the
/// providers assigned to single accounts.
public struct AIAssistantChoiceStore {
    private static let accountsWithoutAIKey = "ai.accounts.withoutAI.v1"

    private let defaults: UserDefaults
    private var providers: AIProviderConfigurationStore { AIProviderConfigurationStore(defaults: defaults) }
    private var assignmentStore: AIProviderAccountAssignmentStore { AIProviderAccountAssignmentStore(defaults: defaults) }

    /// Creates a store on top of `defaults`.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Accounts whose mail no assistant may see.
    public var accountsWithoutAI: Set<String> {
        Set(defaults.stringArray(forKey: Self.accountsWithoutAIKey) ?? [])
    }

    /// The choice for `accountIDs`.
    public func load(accountIDs: some Collection<String>) -> AIAssistantChoice {
        let local = LocalAssistantSettings.load(from: defaults)
        let configured = (try? providers.load()) ?? []
        let enabled = configured.filter(\.isEnabled)
        let assignments = (try? assignmentStore.load()) ?? AIProviderAccountAssignments()
        // An assignment to a provider that is switched off still counts. The account must not silently get another.
        func assigned(_ account: String) -> AIProviderID? {
            assignments.providerID(forAccountID: account).flatMap { id in configured.first { $0.id == id }?.id }
        }
        // Without a default, a provider that every account uses is the main one in practice.
        let shared = Set(accountIDs.map(assigned))
        let mainProvider = enabled.first(where: \.isDefault)?.id
            ?? (shared.count == 1 ? shared.first?.flatMap { id in enabled.first { $0.id == id }?.id } : nil)
        let main = local.clientID.map(AIAssistantChoice.Assistant.client)
            ?? mainProvider.map(AIAssistantChoice.Assistant.provider)

        let withoutAI = accountsWithoutAI
        var exceptions: [String: AIAssistantChoice.Exception] = [:]
        for account in accountIDs {
            let own = assigned(account)
            if withoutAI.contains(account) {
                exceptions[account] = .noAI
            } else if local.clientID != nil {
                guard !local.includes(accountID: account) else { continue }
                exceptions[account] = (own ?? mainProvider).map { .provider($0) } ?? .noAI
            } else if let own, own != mainProvider {
                exceptions[account] = .provider(own)
            }
        }
        return AIAssistantChoice(main: main, exceptions: exceptions)
    }

    /// Makes `assistant` the main one. Accounts with an exception keep it.
    public func use(_ assistant: AIAssistantChoice.Assistant, accountIDs: some Collection<String>) throws {
        let others = load(accountIDs: accountIDs).exceptions.filter {
            if case .provider(let id) = $0.value { return .provider(id) != assistant }
            return false
        }
        var local = LocalAssistantSettings.load(from: defaults)
        switch assistant {
        case .client(let id):
            local.use(id, optedOut: local.optedOutAccountIDs.subtracting(accountIDs).union(others.keys))
        case .provider(let id):
            local.use(nil, optedOut: [])
            try enable(id, asDefault: true)
            // An assignment also wins over AI that comes with an account.
            var assignments = try assignmentStore.load()
            for account in accountIDs where others[account] == nil {
                assignments.assign(providerID: id, toAccountID: account)
            }
            try assignmentStore.save(assignments)
        }
        local.save(to: defaults)
    }

    /// Gives one account something else than the main assistant, or, with `nil`, the same again.
    public func setException(_ exception: AIAssistantChoice.Exception?, accountID: String) throws {
        let main = load(accountIDs: [accountID]).main
        var withoutAI = accountsWithoutAI
        guard exception != .noAI else {
            withoutAI.insert(accountID)
            return save(accountsWithoutAI: withoutAI)
        }
        withoutAI.remove(accountID)
        save(accountsWithoutAI: withoutAI)

        var local = LocalAssistantSettings.load(from: defaults)
        var assignments = try assignmentStore.load()
        if case .provider(let id) = exception, .provider(id) != main {
            try enable(id, asDefault: false)
            assignments.assign(providerID: id, toAccountID: accountID)
            local.setIncluded(false, accountID: accountID)
        } else {
            assignments.removeAccount(accountID)
            if case .provider(let id) = main { assignments.assign(providerID: id, toAccountID: accountID) }
            local.setIncluded(true, accountID: accountID)
        }
        try assignmentStore.save(assignments)
        local.save(to: defaults)
    }

    /// Forgets an account that is no longer in Brev.
    public func removeAccount(_ accountID: String) {
        save(accountsWithoutAI: accountsWithoutAI.subtracting([accountID]))
        var local = LocalAssistantSettings.load(from: defaults)
        local.setIncluded(true, accountID: accountID)
        local.save(to: defaults)
        try? assignmentStore.removeAccount(accountID)
    }

    private func save(accountsWithoutAI: Set<String>) {
        defaults.set(accountsWithoutAI.sorted(), forKey: Self.accountsWithoutAIKey)
    }

    private func enable(_ id: AIProviderID, asDefault: Bool) throws {
        try providers.save(providers.load().map { provider in
            var provider = provider
            if provider.id == id { provider.isEnabled = true }
            if asDefault { provider.isDefault = provider.id == id }
            return provider
        })
    }
}
