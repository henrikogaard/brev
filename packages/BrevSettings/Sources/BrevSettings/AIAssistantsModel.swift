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
import Foundation
import Observation
import SwiftUI
#if os(macOS)
import BrevAgentKit
#endif

/// The assistants on the AI page and which of them is in use.
///
/// Settings keeps one while it is open, so a start or a download goes on while another page shows.
@MainActor
@Observable
final class AIAssistantsModel {
    /// One choice in the list.
    struct Entry: Identifiable, Equatable {
        enum ID: Hashable {
            case assistant(AIAssistantChoice.Assistant)
            /// A model server on this Mac that Brev isn't connected to yet.
            case server(AIProviderKind)
            /// No AI at all.
            case off
        }

        /// What it takes to use it.
        enum State: Equatable {
            case ready
            /// Needs a connector of this many bytes first.
            case needsConnector(bytes: Int64)
            /// Its connector runs in Node.js, which is missing.
            case needsNode
            /// Installed, but Brev hasn't asked it for its models yet.
            case needsConnection
            /// Can't be used now. The status says why.
            case unavailable
        }

        /// How much the status should stand out.
        enum Tone {
            case plain, good, attention
        }

        let id: ID
        let name: String
        /// What it needs, or where the text goes.
        let status: String
        var tone = Tone.plain
        var state = State.ready
        /// Whether Brev has downloaded a connector that can be removed again.
        var hasConnector = false
    }

    /// Why an assistant could not be used.
    struct Problem: Equatable {
        let id: Entry.ID
        let message: String
        var signInCommand: String?
    }

    static let appleIntelligence = AIAssistantChoice.Assistant.provider(AppleIntelligenceAIBackend.providerID)

    private(set) var settings = AIWriterSettings.defaults
    private(set) var choice = AIAssistantChoice()
    private(set) var providers: [AIProviderConfiguration] = []
    /// Whether this device can run Apple Intelligence. `nil` until Brev knows.
    private(set) var availability: AppleIntelligenceAvailability?
    /// Whether downloaded models can run here.
    private(set) var canRunDownloadedModels = false
    /// The assistant Brev is starting or connecting to.
    private(set) var busyID: Entry.ID?
    private(set) var problem: Problem?
    /// How much of a connector has arrived, while it is on its way.
    private(set) var downloadedBytes: Int64?
    #if os(macOS)
    private(set) var clients: [AgentClientStatus] = []
    private(set) var localSettings = LocalAssistantSettings()
    private var servers: [AIProviderKind] = []
    /// Whether the helper has looked too. Until then an app may be there without Brev seeing it.
    private var hasFoundClients = false
    /// A discovered executable says nothing about the sign-in or the ACP handshake.
    private var checkedClient: String?
    @ObservationIgnored let localAssistant: LocalAssistantActions?
    #endif

    @ObservationIgnored let settingsStore: SettingsPersistenceStore
    @ObservationIgnored let secretStore: any AIProviderSecretStore
    @ObservationIgnored let accountIDs: @MainActor () -> [BrevAccount.ID]
    @ObservationIgnored private let system: System
    @ObservationIgnored private let onChange: () async -> Void

    /// What the model asks this device and its model servers.
    struct System: Sendable {
        var availability: @Sendable () async -> AppleIntelligenceAvailability = { await SettingsModelAvailability.read() }
        var canRunDownloadedModels: @Sendable () -> Bool = {
            DefaultLocalModelInferenceRuntime.isInferenceRuntimeInstalled
        }

        var models: @Sendable (AIProviderKind) async throws -> [AIProviderDiscoveredModel] = { kind in
            guard let address = URL(string: kind.defaultEndpointURLString) else { return [] }
            return try await AIProviderModelDiscovery.fetchModels(kind: kind, baseURL: address, apiKey: nil)
        }
    }

    #if os(macOS)
    /// - Parameters:
    ///   - localAssistant: Nil in sessions without AI apps, such as tests of other pages.
    ///   - onChange: Runs after a change that decides who gets which mail.
    init(
        settingsStore: SettingsPersistenceStore = .standard,
        secretStore: any AIProviderSecretStore = AIProviderKeychainSecretStore(),
        localAssistant: LocalAssistantActions? = nil,
        system: System = System(),
        accountIDs: @escaping @MainActor () -> [BrevAccount.ID] = { [] },
        onChange: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.secretStore = secretStore
        self.localAssistant = localAssistant
        self.system = system
        self.accountIDs = accountIDs
        self.onChange = onChange
    }
    #else
    /// - Parameter onChange: Runs after a change that decides who gets which mail.
    init(
        settingsStore: SettingsPersistenceStore = .standard,
        secretStore: any AIProviderSecretStore = AIProviderKeychainSecretStore(),
        system: System = System(),
        accountIDs: @escaping @MainActor () -> [BrevAccount.ID] = { [] },
        onChange: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.secretStore = secretStore
        self.system = system
        self.accountIDs = accountIDs
        self.onChange = onChange
    }
    #endif

    // MARK: - Loading

    /// Reads what is stored and what Brev can see without asking anyone.
    func load() {
        settings = settingsStore.aiWriterSettings()
        choice = AIAssistantChoiceStore(defaults: settingsStore.defaults).load(accountIDs: accountIDs())
        providers = (try? settingsStore.aiProviderConfigurations()) ?? []
        canRunDownloadedModels = system.canRunDownloadedModels()
        #if os(macOS)
        localSettings = LocalAssistantSettings.load(from: settingsStore.defaults)
        guard let localAssistant, !hasFoundClients else { return }
        clients = localAssistant.seenClients()
        servers = localAssistant.modelServers()
        #endif
    }

    /// Asks the system and the helper what is available now.
    func refresh() async {
        #if os(macOS)
        async let clients: Void = findClients()
        #endif
        availability = await system.availability()
        #if os(macOS)
        await clients
        #endif
    }

    #if os(macOS)
    /// Someone may have installed an app since the last look. If the helper can't look, the list stays as it is.
    private func findClients() async {
        guard let localAssistant else { return }
        servers = localAssistant.modelServers()
        if let found = try? await localAssistant.findClients() { clients = found }
        hasFoundClients = true
    }
    #endif

    // MARK: - The list

    /// The assistant in use, or `nil` while AI is off.
    var current: AIAssistantChoice.Assistant? { settings.isAvailable ? choice.main : nil }

    /// Whether no assistant sees any mail.
    var isOff: Bool { !settings.isAvailable || (choice.main == nil && accountsWithAI.isEmpty) }

    /// Whether this is the choice in use.
    func isInUse(_ entry: Entry) -> Bool {
        switch entry.id {
        case .assistant(let assistant): assistant == current
        case .server: false
        case .off: isOff
        }
    }

    /// The accounts an assistant may see.
    var accountsWithAI: [BrevAccount.ID] { accountIDs().filter { choice.assistant(for: $0) != nil } }

    /// Everything that can help, and last the choice of no help: first the apps on this Mac, then what is set up in Brev.
    var entries: [Entry] {
        var entries: [Entry] = []
        #if os(macOS)
        entries += clientEntries
        entries += servers
            .filter { server in !providers.contains { $0.kind == server } }
            .map { server in
                Entry(
                    id: .server(server),
                    name: server.settingsDisplayName,
                    status: String(localized: "Installed, runs models on this Mac", bundle: .module),
                    state: .needsConnection
                )
            }
        #endif
        if let appleIntelligenceEntry { entries.append(appleIntelligenceEntry) }
        entries += providers.filter { $0.kind != .appleIntelligence }.map(entry(for:))
        entries.append(Entry(
            id: .off,
            name: String(localized: "No AI", bundle: .module),
            status: isOff
                ? String(localized: "AI is off", bundle: .module)
                : String(localized: "Nothing is sent to anyone", bundle: .module)
        ))
        return entries
    }

    /// The name of an assistant, for example of the one in use.
    func name(of assistant: AIAssistantChoice.Assistant) -> String {
        entries.first { $0.id == .assistant(assistant) }?.name ?? ""
    }

    private var appleIntelligenceEntry: Entry? {
        let id = Entry.ID.assistant(Self.appleIntelligence)
        let isSetUp = providers.contains { $0.kind == .appleIntelligence }
        switch availability {
        case .unsupportedOS, .deviceNotEligible, nil:
            guard isSetUp else { return nil }
        case .available, .appleIntelligenceNotEnabled, .modelNotReady, .unavailable:
            break
        }
        let builtIn = settingsText(
            mac: String(localized: "Built into macOS", bundle: .module),
            phone: String(localized: "Built into iOS", bundle: .module)
        )
        let isUsable = availability?.isSelectable ?? true
        return Entry(
            id: id,
            name: "Apple Intelligence",
            status: isUsable ? builtIn : availability?.settingsStatusMessage ?? builtIn,
            tone: isUsable ? .plain : .attention,
            state: isUsable ? .ready : .unavailable
        )
    }

    private func entry(for provider: AIProviderConfiguration) -> Entry {
        let id = Entry.ID.assistant(.provider(provider.id))
        let here = OnDeviceAIPlatformLabel.transparencyLabel
        if provider.kind == .onDeviceDownloadedModel {
            let model = LocalModelCatalog.curatedModels.first { $0.id == provider.modelID }
            return Entry(
                id: id,
                name: model?.displayName ?? provider.modelID,
                status: canRunDownloadedModels ? here : String(localized: "Needs llama.cpp", bundle: .module),
                tone: canRunDownloadedModels ? .plain : .attention,
                state: canRunDownloadedModels ? .ready : .unavailable
            )
        }
        let host = provider.endpointURL.host() ?? ""
        let place = Self.isThisDevice(host) ? here : host
        return Entry(id: id, name: provider.displayName, status: "\(place) · \(provider.modelID)")
    }

    /// Whether an address leads back to the device itself, so nothing is sent anywhere.
    static func isThisDevice(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
    }

    #if os(macOS)
    private var clientEntries: [Entry] {
        let used = localSettings.clientID
        var entries = clients.filter { $0.state != .missing || $0.id == used }.map(entry(for:))
        if !localSettings.customName.isEmpty {
            entries.append(Entry(
                id: .assistant(.client(LocalAssistantSettings.customClientID)),
                name: localSettings.customName,
                status: String(localized: "Your own command", bundle: .module)
            ))
        }
        if let used, !entries.contains(where: { $0.id == .assistant(.client(used)) }) {
            entries.append(entry(for: AgentClientStatus(
                id: used, name: localSettings.name(for: used), state: .missing
            )))
        }
        return entries
    }

    private func entry(for client: AgentClientStatus) -> Entry {
        let (status, tone, state): (String, Entry.Tone, Entry.State) = switch client.state {
        case .ready where checkedClient == client.id:
            (String(localized: "Connection checked", bundle: .module), .good, .ready)
        case .ready: (String(localized: "Installed", bundle: .module), .plain, .ready)
        case .needsConnector(let bytes):
            (
                String(localized: "Installed, needs a connector", bundle: .module),
                .attention, .needsConnector(bytes: bytes)
            )
        case .needsNode: (String(localized: "Installed, needs Node.js", bundle: .module), .attention, .needsNode)
        case .missing where hasFoundClients:
            (String(localized: "Not found on this Mac", bundle: .module), .attention, .unavailable)
        case .missing: (String(localized: "Checking…", bundle: .module), .plain, .unavailable)
        }
        return Entry(
            id: .assistant(.client(client.id)),
            name: client.name,
            status: status,
            tone: tone,
            state: state,
            hasConnector: client.hasDownloadedConnector
        )
    }
    #endif

    // MARK: - Choosing

    /// Starts using an assistant. If it doesn't work, the one in use stays and ``problem`` says why.
    func use(_ id: Entry.ID, command: LocalAssistantSettings? = nil) async {
        guard busyID == nil else { return }
        guard id != .off else { return await turnOff() }
        busyID = id
        problem = nil
        defer { busyID = nil }
        do {
            try await makeMain(prepare(id, command: command))
        } catch is CancellationError {
            return
        } catch let error as ACPError {
            problem = Problem(id: id, message: error.localizedDescription, signInCommand: error.signInCommand)
        } catch {
            problem = Problem(id: id, message: error.localizedDescription)
        }
    }

    /// Turns AI off everywhere. What is set up stays, and choosing an assistant turns AI on again.
    func turnOff() async {
        problem = nil
        update {
            $0.isEnabled = false
            $0.consentGiven = false
        }
        await onChange()
    }

    /// Gives one account another assistant or none, or, with `nil`, the same as the others.
    func setException(_ exception: AIAssistantChoice.Exception?, accountID: BrevAccount.ID) async {
        try? AIAssistantChoiceStore(defaults: settingsStore.defaults).setException(exception, accountID: accountID)
        await changed()
    }

    /// Checks that an assistant can answer and returns it.
    private func prepare(_ id: Entry.ID, command: LocalAssistantSettings?) async throws -> AIAssistantChoice.Assistant {
        switch id {
        case .server(let kind):
            return try await .provider(connect(to: kind))
        case .assistant(Self.appleIntelligence):
            if !providers.contains(where: { $0.kind == .appleIntelligence }) {
                try settingsStore.saveAIProviderConfigurations(
                    providers + [.appleIntelligence(isEnabled: true, isDefault: false)]
                )
            }
            return Self.appleIntelligence
        case .assistant(let assistant):
            switch assistant {
            case .client(let clientID):
                #if os(macOS)
                guard let localAssistant else { throw AIAssistantError.helperUnavailable }
                checkedClient = nil
                if clientID == LocalAssistantSettings.customClientID, let command {
                    guard let tryCommand = localAssistant.tryCommand else { throw AIAssistantError.helperUnavailable }
                    try await tryCommand(command)
                    var stored = LocalAssistantSettings.load(from: settingsStore.defaults)
                    stored.customCommand = command.customCommand
                    stored.customArguments = command.customArguments
                    stored.save(to: settingsStore.defaults)
                } else {
                    try await localAssistant.tryOut(clientID)
                }
                checkedClient = clientID
                #endif
            case .provider(let id):
                let needsKey = providers.first { $0.id == id }?.requiresAPIKey == true
                if needsKey, try await secretStore.apiKey(for: id)?.isEmpty != false { throw AIAssistantError.noKey }
            }
            return assistant
        case .off:
            throw CancellationError()
        }
    }

    /// Choosing an assistant is also the consent to send it what someone asks about.
    private func makeMain(_ assistant: AIAssistantChoice.Assistant) async throws {
        try AIAssistantChoiceStore(defaults: settingsStore.defaults).use(assistant, accountIDs: accountIDs())
        update { $0.setAvailable(true) }
        await changed()
    }

    private func changed() async {
        load()
        await onChange()
    }

    /// Asks a model server on this Mac for its models and sets it up with the first that can write.
    private func connect(to kind: AIProviderKind) async throws -> AIProviderID {
        guard let models = try? await system.models(kind) else {
            throw AIAssistantError.noAnswer(kind.settingsDisplayName)
        }
        guard let model = models.first(where: { !$0.id.localizedCaseInsensitiveContains("embed") }) else {
            throw AIAssistantError.noModels(kind.settingsDisplayName)
        }
        var draft = AIProviderSettingsDraft.new(kind: kind)
        draft.id = AIProviderID("local-server-\(kind.rawValue)")
        draft.modelID = model.id
        try await store(draft)
        return draft.id
    }

    // MARK: - What it helps with

    /// Whether the assistant of any account runs on this device. Only then may Brev summarise mail by itself.
    var canSummarize: Bool {
        guard settings.isAvailable else { return false }
        let assistants = accountIDs().isEmpty ? [choice.main] : accountIDs().map(choice.assistant(for:))
        return assistants.contains(where: runsOnDevice)
    }

    private func runsOnDevice(_ assistant: AIAssistantChoice.Assistant?) -> Bool {
        guard case .provider(let id) = assistant, let provider = providers.first(where: { $0.id == id }) else {
            return false
        }
        switch provider.kind {
        case .appleIntelligence: return availability?.isSelectable ?? true
        case .onDeviceDownloadedModel: return canRunDownloadedModels
        default: return false
        }
    }

    /// The binding of one switch.
    func setting(_ keyPath: WritableKeyPath<AIWriterSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { isOn in self.update { $0[keyPath: keyPath] = isOn } }
        )
    }

    /// Changes what is stored now, which another window or page may have changed since the last look.
    private func update(_ change: (inout AIWriterSettings) -> Void) {
        var stored = settingsStore.aiWriterSettings()
        change(&stored)
        settingsStore.save(stored)
        settings = stored
    }

    // MARK: - Setting up

    /// Saves a new provider and uses it, or the changes to one that is set up already.
    func save(_ draft: AIProviderSettingsDraft, isNew: Bool) async throws {
        if isNew {
            try await store(draft)
            try await makeMain(.provider(draft.id))
        } else {
            try await AIProviderSettingsPersistence.save(draft, settingsStore: settingsStore, secretStore: secretStore)
            await changed()
        }
        problem = nil
    }

    /// Saves a provider as ready to use, without making it the main one yet.
    private func store(_ draft: AIProviderSettingsDraft) async throws {
        var draft = draft
        draft.isEnabled = true
        draft.isDefault = false
        try await AIProviderSettingsPersistence.save(draft, settingsStore: settingsStore, secretStore: secretStore)
    }

    /// Removes a provider and its key. Accounts that used it are left without AI, not moved to another one.
    func removeProvider(_ id: AIProviderID) async throws {
        let choices = AIAssistantChoiceStore(defaults: settingsStore.defaults)
        for (accountID, exception) in choice.exceptions where exception == .provider(id) {
            try choices.setException(.noAI, accountID: accountID)
        }
        try await AIProviderSettingsPersistence.delete(
            providerID: id, settingsStore: settingsStore, secretStore: secretStore
        )
        problem = nil
        await changed()
        if isOff, settings.isAvailable { await turnOff() }
    }

    #if os(macOS)
    /// Downloads the connector for an app and starts using the app. Cancelling the task stops the download.
    func installConnector(for clientID: String) async throws {
        guard let localAssistant, downloadedBytes == nil else { return }
        downloadedBytes = 0
        do {
            try await localAssistant.installConnector(clientID) { [weak self] bytes in
                Task { @MainActor in
                    // Messages may arrive out of order, or after the last one.
                    guard let self, let soFar = self.downloadedBytes else { return }
                    self.downloadedBytes = max(soFar, bytes)
                }
            }
            downloadedBytes = nil
        } catch {
            downloadedBytes = nil
            throw error
        }
        try Task.checkCancellation()
        clients = try await localAssistant.findClients()
        hasFoundClients = true
        guard clients.contains(where: { $0.id == clientID && $0.state == .ready }) else {
            throw AIAssistantError.connectorNotFound
        }
        try Task.checkCancellation()
        await use(.assistant(.client(clientID)))
    }

    /// Removes a connector Brev has downloaded.
    func removeConnector(for clientID: String) async {
        do {
            try await localAssistant?.removeConnector(clientID)
        } catch {
            problem = Problem(id: .assistant(.client(clientID)), message: error.localizedDescription)
        }
        await findClients()
    }

    /// Keep a working command available until the replacement passes setup.
    func useOwnCommand(_ command: String, arguments: String) async {
        let candidate = LocalAssistantSettings(customCommand: command, customArguments: arguments)
        await use(.assistant(.client(LocalAssistantSettings.customClientID)), command: candidate)
    }
    #endif

    /// Uses a model that is downloaded to this device.
    func useDownloadedModel(_ modelID: String) async throws {
        var draft = AIProviderSettingsDraft.new(kind: .onDeviceDownloadedModel)
        draft.modelID = modelID
        try await save(draft, isNew: true)
    }

    /// The downloaded model that is set up as an assistant.
    var downloadedModelID: String? {
        providers.first { $0.kind == .onDeviceDownloadedModel }?.modelID
    }
}

/// Why an assistant can't be used.
enum AIAssistantError: LocalizedError, Equatable {
    case helperUnavailable
    case connectorNotFound
    /// The key of a provider is gone, for example after moving to a new device.
    case noKey
    /// The named model server is not running.
    case noAnswer(String)
    /// The named model server has nothing to run.
    case noModels(String)

    var errorDescription: String? {
        switch self {
        case .helperUnavailable:
            String(localized: "Brev couldn't reach the assistant helper. Reopen Brev and try again.", bundle: .module)
        case .connectorNotFound:
            String(
                localized: "The download finished, but Brev couldn't find a usable connector. Try downloading it again.",
                bundle: .module
            )
        case .noKey:
            String(localized: "The key is missing. Edit this assistant to add it.", bundle: .module)
        case .noAnswer(let name):
            String(localized: "\(name) doesn't answer. Open it, start its server and try again.", bundle: .module)
        case .noModels(let name):
            String(localized: "\(name) has no models yet. Download one there and try again.", bundle: .module)
        }
    }
}
