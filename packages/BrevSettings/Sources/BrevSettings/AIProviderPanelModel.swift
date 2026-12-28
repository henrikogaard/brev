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
import BrevDesign
import Foundation
import Observation

/// One line in the list of who does the writing in AI Writer.
struct AIProviderChoice: Identifiable, Equatable {
    enum Kind: Hashable {
        /// Apple's model, built into the system.
        case appleIntelligence
        /// A model the user has downloaded to this Mac.
        case downloadedModel(id: String)
        /// A service or server the user has added.
        case provider(AIProviderID)
        /// An agent that runs in a terminal on this Mac.
        case agent(id: String)
    }

    let kind: Kind
    let title: String
    let detail: String
    /// The detail tells about something to fix before this one can write.
    var needsAttention = false
    /// Whether this one does the writing now.
    let isSelected: Bool
    var canSelect = true

    var id: Kind { kind }

    /// The configuration that writes for this choice. An agent has none.
    var providerID: AIProviderID? {
        switch kind {
        case .appleIntelligence: AppleIntelligenceAIBackend.providerID
        case .downloadedModel: LocalDownloadedModelAIBackend.providerID
        case .provider(let id): id
        case .agent: nil
        }
    }

    /// Everything the user can choose from: this device first, then the
    /// downloaded models, the added providers in the order they were added, and
    /// the agents on this Mac.
    static func all(
        configurations: [AIProviderConfiguration],
        appleIntelligence: AppleIntelligenceAvailability,
        installedModels: [LocalModelDescriptor],
        isModelHelperInstalled: Bool,
        providersWithoutKey: Set<AIProviderID>,
        agents: [(id: String, name: String)] = [],
        activeAgentID: String? = nil
    ) -> [AIProviderChoice] {
        // An agent in use writes instead of the provider that is set up.
        let active = activeAgentID != nil ? nil : configurations.first {
            $0.isDefault && $0.isEnabled && $0.validationIssues.isEmpty
        }
        let builtIn = AIProviderChoice(
            kind: .appleIntelligence,
            title: OnDeviceAIPlatformLabel.transparencyLabel,
            detail: appleIntelligence.isSelectable
                ? String(localized: "Apple Intelligence. Free, and works offline.", bundle: .module)
                : appleIntelligence.settingsStatusMessage,
            isSelected: active?.kind == .appleIntelligence && appleIntelligence.isSelectable,
            canSelect: appleIntelligence.isSelectable
        )
        let models = installedModels.map { model in
            AIProviderChoice(
                kind: .downloadedModel(id: model.id),
                title: model.displayName,
                detail: isModelHelperInstalled
                    ? String(localized: "Downloaded. Free, and works offline.", bundle: .module)
                    : LocalModelCopy.helperMissing,
                needsAttention: !isModelHelperInstalled,
                isSelected: active?.kind == .onDeviceDownloadedModel && active?.modelID == model.id
            )
        }
        let providers = configurations.filter { !$0.kind.isOnDevice }.map { configuration in
            let needsKey = providersWithoutKey.contains(configuration.id)
            return AIProviderChoice(
                kind: .provider(configuration.id),
                title: configuration.displayName,
                detail: needsKey
                    ? String(localized: "Sign in or add an API key to use it.", bundle: .module)
                    : [configuration.endpointURL.host(percentEncoded: false), configuration.modelID]
                    .compactMap(\.self).joined(separator: " · "),
                needsAttention: needsKey,
                isSelected: active?.id == configuration.id
            )
        }
        let agentChoices = agents.map { agent in
            AIProviderChoice(
                kind: .agent(id: agent.id),
                title: agent.name,
                detail: String(localized: "Runs on this Mac with its own sign-in.", bundle: .module),
                isSelected: agent.id == activeAgentID
            )
        }
        return [builtIn] + models + providers + agentChoices
    }
}

/// The AI providers in Settings: which one does the writing, for which account,
/// and the form that adds or changes one.
@MainActor
@Observable
final class AIProviderPanelModel {
    /// What the form last did, shown at its top.
    struct FormStatus: Equatable {
        let message: String
        let tone: BrevInlineStatusTone
    }

    private(set) var configurations: [AIProviderConfiguration] = []
    private(set) var assignments = AIProviderAccountAssignments()
    private(set) var installedModelIDs: Set<String> = []
    private(set) var providersWithoutKey: Set<AIProviderID> = []
    private(set) var isWorking = false
    /// Why the last choice in the list could not be made.
    private(set) var listProblem: String?

    /// The provider in the form.
    var draft = AIProviderSettingsDraft.new(kind: .openAIResponses)
    private(set) var isNewProvider = true
    private(set) var formStatus: FormStatus?
    private(set) var discoveredModels: [AIProviderDiscoveredModel] = []
    private(set) var isLoadingModels = false
    /// Answers that arrive after the form has closed are dropped.
    private var isEditing = false
    private var modelDiscoveryGeneration: UInt64 = 0

    let accounts: [BrevAccount]
    let appleIntelligence: AppleIntelligenceAvailability
    let isModelHelperInstalled: Bool
    let isLocalModelPlatformSupported: Bool
    let downloadManager: LocalModelDownloadManager
    #if os(macOS)
    /// Agents on this Mac, which can write instead of a provider.
    let agents: LocalCLIAgentsModel?
    #endif
    private let settingsStore: SettingsPersistenceStore
    private let secretStore: any AIProviderSecretStore
    private let onChange: () async -> Void

    init(
        settingsStore: SettingsPersistenceStore,
        secretStore: any AIProviderSecretStore,
        accounts: [BrevAccount] = [],
        appleIntelligence: AppleIntelligenceAvailability = .current(),
        downloadManager: LocalModelDownloadManager = .shared,
        isLocalModelPlatformSupported: Bool = DefaultLocalModelInferenceRuntime.isPlatformSupported,
        isModelHelperInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled,
        installedModelIDs: Set<String> = [],
        agentsController: Any? = nil,
        onChange: @escaping () async -> Void = {}
    ) {
        #if os(macOS)
        agents = (agentsController as? LocalCLIAgentsSettingsController).map(LocalCLIAgentsModel.init(controller:))
        #else
        _ = agentsController
        #endif
        self.settingsStore = settingsStore
        self.secretStore = secretStore
        self.accounts = accounts
        self.appleIntelligence = appleIntelligence
        self.downloadManager = downloadManager
        self.isLocalModelPlatformSupported = isLocalModelPlatformSupported
        self.isModelHelperInstalled = isModelHelperInstalled
        self.installedModelIDs = installedModelIDs
        self.onChange = onChange
        reload()
    }

    // MARK: - The list

    var choices: [AIProviderChoice] {
        #if os(macOS)
        let availableAgents = agents?.available ?? []
        let activeAgentID = agents?.activeID
        #else
        let availableAgents: [(id: String, name: String)] = []
        let activeAgentID: String? = nil
        #endif
        return AIProviderChoice.all(
            configurations: configurations,
            appleIntelligence: appleIntelligence,
            installedModels: isLocalModelPlatformSupported
                ? LocalModelCatalog.curatedModels.filter { installedModelIDs.contains($0.id) } : [],
            isModelHelperInstalled: isModelHelperInstalled,
            providersWithoutKey: providersWithoutKey,
            agents: availableAgents,
            activeAgentID: activeAgentID
        )
    }

    /// The accounts an agent writes for, whatever provider is set up for them.
    private var agentAccountIDs: Set<String> {
        #if os(macOS)
        Set(accounts.map(\.id).filter { agents?.writes(forAccountID: $0) == true })
        #else
        []
        #endif
    }

    /// What the rest of the AI Writer page needs to know about the providers.
    var summary: AIWriterSectionProviderSummary {
        AIWriterSectionProviderSummary.evaluate(
            configurations: configurations,
            assignments: assignments,
            accounts: accounts,
            appleIntelligenceAvailability: appleIntelligence,
            isLocalInferenceRuntimeInstalled: isModelHelperInstalled,
            agentAccountIDs: agentAccountIDs
        )
    }

    /// Reads everything again, also what takes a moment to look up.
    func load() async {
        reload()
        #if os(macOS)
        await agents?.load()
        #endif
        await refreshInstalledModels()
        await refreshMissingKeys()
    }

    func refreshInstalledModels() async {
        installedModelIDs = await Set(downloadManager.installedModels().map(\.id))
    }

    private func reload() {
        configurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        assignments = (try? settingsStore.aiProviderAssignments()) ?? AIProviderAccountAssignments()
    }

    private func refreshMissingKeys() async {
        var missing: Set<AIProviderID> = []
        for configuration in configurations where configuration.requiresAPIKey {
            let key = try? await secretStore.apiKey(for: configuration.id)
            if key?.isEmpty != false { missing.insert(configuration.id) }
        }
        providersWithoutKey = missing
    }

    private func didChange() async {
        reload()
        await refreshMissingKeys()
        await onChange()
    }

    /// Lets this choice do the writing.
    func select(_ choice: AIProviderChoice) async {
        guard choice.canSelect, !choice.isSelected, !isWorking else { return }
        #if os(macOS)
        if case .agent(let id) = choice.kind {
            // An account with a choice of its own keeps it: its mail may have
            // been kept on this Mac on purpose.
            await agents?.use(
                id, exceptAccountIDs: Set(accounts.map(\.id).filter { assignedChoice(accountID: $0) != nil })
            )
            return
        }
        #endif
        guard let providerID = choice.providerID else { return }
        await change { [settingsStore] in
            try await use(choice.kind, asDefault: true)
            try AIProviderSettingsPersistence.choose(providerID: providerID, settingsStore: settingsStore)
        }
        await stopAgent()
    }

    /// A provider that was chosen writes instead of the agent in use.
    private func stopAgent() async {
        #if os(macOS)
        if agents?.activeID != nil { await agents?.stopUsing() }
        #endif
    }

    /// The choice that writes for one account, or `nil` when it follows the list.
    func assignedChoice(accountID: String) -> AIProviderChoice.Kind? {
        var assignedID = assignments.providerID(forAccountID: accountID)
        #if os(macOS)
        if let agents, agents.activeID != nil {
            guard !agents.writes(forAccountID: accountID) else { return nil }
            // An account added after the agent was chosen still has the provider.
            assignedID = assignedID ?? configurations.first { $0.isDefault && $0.isEnabled }?.id
        }
        #endif
        guard let id = assignedID else { return nil }
        let matches = choices.filter { $0.providerID == id }
        // All downloaded models share one configuration, which names the one in use.
        let modelID = configurations.first { $0.id == id }?.modelID
        return (matches.first { $0.kind == .downloadedModel(id: modelID ?? "") } ?? matches.first)?.kind
    }

    /// Lets one account use something else than the choice in the list.
    func assign(_ kind: AIProviderChoice.Kind?, toAccountID accountID: String) async {
        await change { [settingsStore] in
            let providerID = kind.flatMap { kind in choices.first { $0.kind == kind }?.providerID }
            if let kind { try await use(kind, asDefault: false) }
            try AIProviderSettingsPersistence.assign(
                providerID: providerID, toAccountID: accountID, settingsStore: settingsStore
            )
        }
        #if os(macOS)
        await agents?.setWrites(kind == nil, forAccountID: accountID)
        #endif
    }

    /// Stores the configuration of a choice that has none until it is used.
    private func use(_ kind: AIProviderChoice.Kind, asDefault: Bool) async throws {
        let configuration: AIProviderConfiguration
        switch kind {
        case .appleIntelligence:
            let existing = configurations.first { $0.id == AppleIntelligenceAIBackend.providerID }
            configuration = .appleIntelligence(
                isEnabled: true,
                isDefault: asDefault || existing?.isDefault == true,
                assignedAccountID: existing?.assignedAccountID
            )
        case .downloadedModel(let modelID):
            let existing = configurations.first { $0.id == LocalDownloadedModelAIBackend.providerID }
            configuration = .onDeviceDownloadedModel(
                modelID: modelID,
                isEnabled: true,
                isDefault: asDefault || existing?.isDefault == true,
                assignedAccountID: existing?.assignedAccountID
            )
        case .provider, .agent:
            return
        }
        try await AIProviderSettingsPersistence.save(
            AIProviderSettingsDraft(configuration: configuration, hasSavedAPIKey: false),
            settingsStore: settingsStore,
            secretStore: secretStore
        )
    }

    private func change(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await work()
            listProblem = nil
        } catch {
            listProblem = message(for: error)
        }
        await didChange()
    }

    func dismissListProblem() { listProblem = nil }

    // MARK: - Downloaded models

    /// The downloaded model that does the writing now.
    var activeModelID: String? {
        choices.lazy.filter(\.isSelected).compactMap { choice in
            if case .downloadedModel(let id) = choice.kind { id } else { nil }
        }.first
    }

    func useDownloadedModel(id: String) async {
        guard isLocalModelPlatformSupported else { return }
        await refreshInstalledModels()
        guard let choice = choices.first(where: { $0.kind == .downloadedModel(id: id) }) else { return }
        await select(choice)
    }

    /// A deleted model can't write any more, so nothing keeps pointing at it.
    func didDeleteModel(id: String) async {
        await refreshInstalledModels()
        guard let configuration = configurations.first(where: { $0.kind == .onDeviceDownloadedModel }),
              configuration.modelID == id, configuration.isEnabled
        else { return }
        await change { [settingsStore] in
            try AIProviderSettingsPersistence.disable(providerID: configuration.id, settingsStore: settingsStore)
        }
    }

    // MARK: - The form

    func beginAdding(_ kind: AIProviderKind) {
        var draft = AIProviderSettingsDraft.new(kind: kind)
        draft.isEnabled = true
        open(draft, isNew: true)
    }

    func beginEditing(_ providerID: AIProviderID) async {
        await open(
            AIProviderSettingsPersistence.loadDraft(
                providerID: providerID, settingsStore: settingsStore, secretStore: secretStore
            ),
            isNew: false
        )
    }

    private func open(_ draft: AIProviderSettingsDraft, isNew: Bool) {
        self.draft = draft
        isNewProvider = isNew
        isEditing = true
        formStatus = nil
        forgetModels()
    }

    func endEditing() {
        isEditing = false
        forgetModels()
    }

    /// Whether the provider can be used with what the form holds.
    var hasCredential: Bool {
        !draft.requiresAPIKey || draft.canUsePendingAPIKey || draft.canUseSavedAPIKey
    }

    var canSave: Bool { !isWorking && draft.validationIssues.isEmpty && hasCredential }

    /// Stores the form. A new provider does the writing from then on.
    func save() async -> Bool {
        guard canSave else { return false }
        var saved = draft
        saved.isEnabled = true
        if isNewProvider { saved.isDefault = true }
        let isSaved = await runForm {
            try await AIProviderSettingsPersistence.save(
                saved, settingsStore: settingsStore, secretStore: secretStore
            )
        }
        if isSaved, isNewProvider { await stopAgent() }
        return isSaved
    }

    func delete() async -> Bool {
        await runForm {
            try await AIProviderSettingsPersistence.delete(
                providerID: draft.id, settingsStore: settingsStore, secretStore: secretStore
            )
        }
    }

    private func runForm(_ work: () async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await work()
        } catch {
            formStatus = FormStatus(message: message(for: error), tone: .danger)
            return false
        }
        await didChange()
        return true
    }

    /// Fills the address and the model with what the provider normally uses.
    func restoreDefaults() {
        draft.applyPreset(draft.kind)
        forgetModels()
        formStatus = nil
    }

    var endpoint: String {
        get { draft.endpointURLString }
        set {
            let previous = draft.modelDiscoveryBinding()
            draft.updateEndpointURLString(newValue)
            if draft.modelDiscoveryBinding() != previous { forgetModels() }
        }
    }

    var apiKey: String {
        get { draft.pendingAPIKey }
        set { draft.setPendingAPIKey(newValue) }
    }

    // MARK: - Signing in

    /// Whether the provider's own sign-in can be used in this build.
    var canSignIn: Bool {
        draft.kind != .chatGPTOAuth || ChatGPTOAuthConfiguration.fromBundle().isConfigured
    }

    /// Signs in on the provider's own page and keeps the answer in the form
    /// until it is saved.
    func signIn() async {
        guard isEditing, let binding = draft.oauthInitiationBinding(for: draft.kind) else {
            formStatus = FormStatus(
                message: String(
                    localized: "Signing in needs the provider’s own address. Use the standard address and try again.",
                    bundle: .module
                ),
                tone: .warning
            )
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let credential = switch draft.kind {
            case .openRouter: try await OpenRouterOAuthFlow().signIn()
            case .chatGPTOAuth: try await ChatGPTOAuthFlow().signIn().encodeStoredSecret()
            default: ""
            }
            guard !credential.isEmpty else { return }
            guard isEditing, draft.applyOAuthCredential(credential, matching: binding) else {
                formStatus = FormStatus(
                    message: String(
                        localized: "The provider was changed while you signed in. Sign in again.", bundle: .module
                    ),
                    tone: .warning
                )
                return
            }
            formStatus = nil
        } catch OpenRouterOAuthFlowError.userCancelled {
            formStatus = nil
        } catch ChatGPTOAuthFlowError.userCancelled {
            formStatus = nil
        } catch {
            formStatus = FormStatus(message: message(for: error), tone: .danger)
        }
    }

    // MARK: - Models

    private func forgetModels() {
        modelDiscoveryGeneration &+= 1
        discoveredModels = []
        isLoadingModels = false
    }

    /// Lists what a server on this Mac has as soon as its form opens. Nothing
    /// leaves the Mac, so the user need not ask first.
    func loadModelsOnThisMac() async {
        #if os(macOS)
        guard isEditing, draft.kind.isLocalServer, discoveredModels.isEmpty,
              let host = URL(string: draft.endpointURLString)?.host(percentEncoded: false),
              AIProviderConfiguration.isLoopbackHost(host)
        else { return }
        await loadModels()
        guard formStatus?.tone == .danger else { return }
        formStatus = FormStatus(
            message: String(
                localized: "\(draft.kind.settingsTitle) isn’t answering. Start it, then press Show models.",
                bundle: .module
            ),
            tone: .info
        )
        #endif
    }

    /// Asks the provider which models it has. Runs only when the user asks.
    func loadModels() async {
        guard isEditing,
              let binding = draft.modelDiscoveryBinding(),
              let endpointURL = URL(string: draft.endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            formStatus = FormStatus(
                message: AIProviderModelDiscoveryError.invalidEndpoint.errorDescription ?? "", tone: .warning
            )
            return
        }
        modelDiscoveryGeneration &+= 1
        let generation = modelDiscoveryGeneration
        // The form may have moved on, to another address or provider, meanwhile.
        func isCurrent() -> Bool {
            isEditing && modelDiscoveryGeneration == generation && draft.matchesModelDiscoveryBinding(binding)
        }
        let kind = draft.kind
        isLoadingModels = true
        defer { if modelDiscoveryGeneration == generation { isLoadingModels = false } }
        do {
            let key = try await discoveryKey()
            guard isCurrent() else { return }
            let models = try await AIProviderModelDiscovery.fetchModels(kind: kind, baseURL: endpointURL, apiKey: key)
            guard isCurrent() else { return }
            discoveredModels = models
            if draft.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = models.first {
                draft.modelID = first.id
            }
            formStatus = models.isEmpty
                ? FormStatus(
                    message: String(localized: "The provider has no models to choose from.", bundle: .module),
                    tone: .warning
                )
                : nil
        } catch {
            guard isCurrent() else { return }
            formStatus = FormStatus(message: message(for: error), tone: .danger)
        }
    }

    /// The key typed into the form, or else the saved one, as the provider wants it.
    private func discoveryKey() async throws -> String? {
        if draft.canUsePendingAPIKey {
            let pending = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard draft.kind == .chatGPTOAuth else { return pending }
            return ChatGPTOAuthTokenBundle.decodeStoredSecret(pending)?.accessToken ?? pending
        }
        guard draft.canUseSavedAPIKey else { return nil }
        guard draft.kind == .chatGPTOAuth else { return try? await secretStore.apiKey(for: draft.id) }
        return try await ChatGPTOAuthTokenCoordinator.shared.validAccessToken(
            providerID: draft.id, secretStore: secretStore
        )
    }

    /// An error's own words, without the key the user has typed.
    private func message(for error: any Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let key = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? text : text.replacingOccurrences(of: key, with: "[redacted]")
    }
}
