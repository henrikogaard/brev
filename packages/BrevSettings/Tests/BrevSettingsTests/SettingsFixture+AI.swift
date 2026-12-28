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

#if os(macOS)
import BrevAgentKit
#endif
import BrevAI
import BrevBackend
@testable import BrevSettings
import Foundation

/// The assistants, keys and memory the sample pages show. None of it asks this device or anyone else.
extension SettingsFixture {
    /// Keeps keys in memory instead of in the Keychain.
    actor Secrets: AIProviderSecretStore {
        private var keys: [AIProviderID: String]
        init(_ keys: [AIProviderID: String] = [:]) { self.keys = keys }
        func apiKey(for id: AIProviderID) -> String? { keys[id] }
        func setAPIKey(_ key: String, for id: AIProviderID) { keys[id] = key }
        func deleteAPIKey(for id: AIProviderID) { keys[id] = nil }
    }

    static let anthropic = AIProviderConfiguration(
        id: AIProviderID("anthropic"), kind: .anthropic, displayName: "Anthropic",
        endpointURL: URL(string: "https://api.anthropic.com/v1"), modelID: "claude-sonnet-5-6",
        isEnabled: true, isDefault: false, assignedAccountID: nil
    )!

    #if os(macOS)
    static let clients: [AgentClientStatus] = [
        client("opencode", .ready), client("claude-code", .needsConnector(bytes: 226_018_613)),
        client("codex", .ready, hasDownloadedConnector: true), client("mistral-vibe", .ready),
        client("gemini-cli", .needsNode), client("copilot", .missing),
    ]

    private static func client(
        _ id: String, _ state: AgentClientStatus.State, hasDownloadedConnector: Bool = false
    ) -> AgentClientStatus {
        AgentClientStatus(
            id: id, name: AgentClientCatalog.all.first { $0.id == id }?.name ?? id, state: state,
            hasDownloadedConnector: hasDownloadedConnector
        )
    }

    /// The app the sample accounts use.
    private static let usual = AIAssistantChoice.Assistant.client("codex")
    #else
    private static let usual = AIAssistantChoice.Assistant.provider(anthropic.id)
    #endif

    func fillAssistants() throws {
        try store.saveAIProviderConfigurations([.appleIntelligence(isEnabled: true, isDefault: false), Self.anthropic])
        let choices = AIAssistantChoiceStore(defaults: store.defaults)
        try choices.use(Self.usual, accountIDs: Self.accounts.map(\.id))
        try choices.setException(.provider(AppleIntelligenceAIBackend.providerID), accountID: Self.work.id)
        var settings = store.aiWriterSettings()
        settings.setAvailable(true)
        store.save(settings)
        AgentAccessSettings(isEnabled: true, enabledAccountIDs: [Self.personal.id]).save(to: store.defaults)
    }

    #if os(macOS)
    /// What an app says when it doesn't start.
    struct StartProblem: LocalizedError {
        let errorDescription: String?
    }

    /// The assistants as the AI page shows them, with everything loaded.
    /// - Parameter startProblem: Why no app can be started, if that is what a test is about.
    func assistants(
        clients: [AgentClientStatus] = SettingsFixture.clients,
        servers: [AIProviderKind] = [.ollamaLocal],
        availability: AppleIntelligenceAvailability = .available,
        canRunDownloadedModels: Bool = true,
        startProblem: String? = nil
    ) -> AIAssistantsModel {
        let model = AIAssistantsModel(
            settingsStore: store,
            secretStore: Secrets([Self.anthropic.id: "sample"]),
            localAssistant: LocalAssistantActions(
                seenClients: { clients }, findClients: { clients }, modelServers: { servers },
                tryOut: { _ in if let startProblem { throw StartProblem(errorDescription: startProblem) } },
                installConnector: { _, _ in }, removeConnector: { _ in }
            ),
            system: AIAssistantsModel.System(
                availability: { availability }, canRunDownloadedModels: { canRunDownloadedModels }, models: { _ in [] }
            ),
            accountIDs: { Self.accounts.map(\.id) }
        )
        model.load()
        return model
    }

    /// One model here, one on its way and the rest not downloaded.
    var modelStates: [String: LocalModelDownloadState] {
        let ids = LocalModelCatalog.curatedModels.map(\.id)
        return Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            switch index {
            case 0: (id, .installed(installedAt: Date(timeIntervalSince1970: 1_760_000_000), fileSizeBytes: 2_104_932_736))
            case 1: (id, .downloading(progress: 0.52, bytesWritten: 1_050_076_402, totalBytes: 2_019_377_696))
            default: (id, .notDownloaded)
            }
        })
    }
    #else
    /// The assistants as the AI page shows them, with everything loaded.
    func assistants() -> AIAssistantsModel {
        let model = AIAssistantsModel(
            settingsStore: store,
            secretStore: Secrets([Self.anthropic.id: "sample"]),
            system: AIAssistantsModel.System(
                availability: { .available }, canRunDownloadedModels: { false }, models: { _ in [] }
            ),
            accountIDs: { Self.accounts.map(\.id) }
        )
        model.load()
        return model
    }
    #endif

    var memory: AgentMemorySettingsController {
        var facts: [(String, AgentMemorySettingsCategory, Bool)] = [
            ("Prefers short replies in Norwegian to local customers", .identityAndStyle, true),
            ("Kim Dahl is the contact at Example AS", .keyPeople, false),
            ("No meetings before ten on Fridays", .schedulingPreferences, false),
        ]
        facts += (0 ..< projectFacts).map { ("Project \($0 + 1) is due in June", .activeProjects, false) }
        let entries = facts.enumerated().map { index, fact in
            AgentMemorySettingsEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)")!, fact: fact.0, category: fact.1,
                pinned: fact.2, updatedAt: Date(timeIntervalSince1970: 1_780_000_000)
            )
        }
        let shown = AgentMemorySettingsSnapshot(isPaused: false, entries: isEmpty ? [] : entries)
        return AgentMemorySettingsController(
            load: { shown }, addFact: { _, _ in shown }, updateFact: { _, _, _, _ in shown }, deleteFact: { _ in shown },
            setPaused: { _ in shown }, clearAll: { shown }
        )
    }
}
