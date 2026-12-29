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
import BrevAI
@testable import BrevSettings
import Foundation
import Testing

private typealias EntryID = AIAssistantsModel.Entry.ID
private let anthropic = SettingsFixture.anthropic
private let work = SettingsFixture.work.id
private let personal = SettingsFixture.personal.id

/// A Mac with sample AI apps and services. Nothing on the real one is started or asked.
@MainActor
private final class SampleMac {
    /// What the model asked for, in order.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
    }

    let fixture: SettingsFixture
    let secrets: SettingsFixture.Secrets
    let calls = Calls()

    init(keys: [AIProviderID: String] = [anthropic.id: "sample"]) throws {
        fixture = try SettingsFixture(isEmpty: true)
        secrets = SettingsFixture.Secrets(keys)
    }

    /// The AI page's model. Several of them share what is stored, like Settings opened again.
    /// - Parameters:
    ///   - models: What a model server has. Nil when it doesn't answer.
    ///   - download: Stands in for the download of a connector and gets its progress handler.
    func model(
        clients: [AgentClientStatus] = SettingsFixture.clients,
        providers: [AIProviderConfiguration]? = nil,
        availability: AppleIntelligenceAvailability = .available,
        canRunDownloadedModels: Bool = true,
        models: [String]? = ["nomic-embed-text", "llama3.2"],
        startProblem: String? = nil,
        hasHelper: Bool = true,
        download: @escaping @Sendable (@Sendable (Int64) -> Void) async throws -> Void = { _ in }
    ) throws -> AIAssistantsModel {
        if let providers { try fixture.store.saveAIProviderConfigurations(providers) }
        let calls = calls
        let model = AIAssistantsModel(
            settingsStore: fixture.store,
            secretStore: secrets,
            localAssistant: LocalAssistantActions(
                seenClients: { clients },
                findClients: {
                    calls.add("look")
                    guard hasHelper else { throw Problem(errorDescription: "no helper") }
                    return clients
                },
                modelServers: { [.ollamaLocal] },
                tryOut: {
                    calls.add("start \($0)")
                    if let startProblem { throw Problem(errorDescription: startProblem) }
                },
                tryCommand: {
                    calls.add("start \($0.customName)")
                    if let startProblem { throw Problem(errorDescription: startProblem) }
                },
                installConnector: {
                    calls.add("download \($0)")
                    try await download($1)
                },
                removeConnector: { calls.add("remove \($0)") }
            ),
            system: AIAssistantsModel.System(
                availability: { availability },
                canRunDownloadedModels: { canRunDownloadedModels },
                models: { _ in
                    guard let models else { throw Problem(errorDescription: "no answer") }
                    return models.map { AIProviderDiscoveredModel(id: $0) }
                }
            ),
            accountIDs: { [personal, work] },
            onChange: { calls.add("change") }
        )
        model.load()
        return model
    }

    func cleanUp() { fixture.cleanUp() }
}

@Suite("AI assistants")
@MainActor
struct AIAssistantsModelTests {
    private static let codex = EntryID.assistant(.client("codex"))
    private static let provider = EntryID.assistant(.provider(anthropic.id))
    private static let builtIn = EntryID.assistant(AIAssistantsModel.appleIntelligence)

    // MARK: - The list

    @Test("the list has what is installed first, then what is set up, and no AI last")
    func list() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.refresh()
        #expect(model.entries.map(\.name) == [
            "OpenCode", "Claude Code", "Codex", "Mistral Vibe", "Gemini CLI", "Ollama", "Apple Intelligence", "Anthropic",
            "No AI",
        ])
        #expect(model.entries.map(\.state) == [
            .ready, .needsConnector(bytes: 226_018_613), .ready, .ready, .needsNode, .needsConnection, .ready, .ready, .ready,
        ])
        #expect(model.entries.filter(model.isInUse).map(\.id) == [.off])
    }

    @Test("apps Brev can see by itself are listed when the helper can't look")
    func withoutHelper() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(hasHelper: false)
        let seen = model.entries.map(\.name)
        await model.refresh()
        #expect(seen.contains("Codex"))
        #expect(model.entries.map(\.name).filter { $0 != "Apple Intelligence" } == seen)
    }

    @Test("an app in use that is gone stays in the list and says so")
    func missingApp() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        try await mac.model().use(Self.codex)
        let model = try mac.model(clients: [])
        func codex() throws -> AIAssistantsModel.Entry { try #require(model.entries.first { $0.id == Self.codex }) }
        // Until the helper has looked, the app may well be there.
        #expect(try codex().status == "Checking…")
        await model.refresh()
        #expect(try codex().status == "Not found on this Mac")
        #expect(try codex().state == .unavailable)
        #expect(try model.isInUse(codex()))
    }

    private static let builtInStates: [(AppleIntelligenceAvailability, Bool, AIAssistantsModel.Entry.State?)] = [
        (.available, false, .ready), (.appleIntelligenceNotEnabled, false, .unavailable),
        (.deviceNotEligible, true, .unavailable), (.deviceNotEligible, false, nil),
    ]

    @Test("Apple Intelligence shows where it can be used or is set up", arguments: builtInStates)
    func appleIntelligence(
        availability: AppleIntelligenceAvailability, isSetUp: Bool, state: AIAssistantsModel.Entry.State?
    ) async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(
            providers: isSetUp ? [.appleIntelligence(isEnabled: true, isDefault: false)] : [], availability: availability
        )
        await model.refresh()
        #expect(model.entries.first { $0.id == Self.builtIn }?.state == state)
    }

    // MARK: - Choosing

    @Test("choosing an app starts it and turns AI on")
    func choosing() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        #expect(model.isOff)
        #expect(model.entries.first { $0.id == Self.codex }?.status == "Installed")
        await model.use(Self.codex)
        #expect(model.entries.first { $0.id == Self.codex }?.status == "Connection checked")
        #expect(mac.calls.all == ["start codex", "change"])
        #expect(model.current == .client("codex"))
        #expect(model.settings.isAvailable)
        #expect(model.problem == nil)
        #expect(model.busyID == nil)
        #expect(try mac.model().current == .client("codex"))
    }

    @Test("an app that doesn't start leaves everything as it was")
    func failedStart() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic], startProblem: "Codex is not signed in.")
        let problem = AIAssistantsModel.Problem(id: Self.codex, message: "Codex is not signed in.")
        await model.use(Self.codex)
        #expect(model.problem == problem)
        #expect(model.isOff)
        #expect(mac.calls.all == ["start codex"])

        await model.use(Self.provider)
        #expect(model.problem == nil)
        await model.use(Self.codex)
        #expect(model.problem == problem)
        #expect(model.current == .provider(anthropic.id))
    }

    @Test("a provider that lost its key says so and is not used")
    func missingKey() async throws {
        let mac = try SampleMac(keys: [:])
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(Self.provider)
        #expect(model.problem?.message == AIAssistantError.noKey.errorDescription)
        #expect(model.isOff)
    }

    @Test("turning AI off takes the consent back and keeps what is set up")
    func turningOff() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(Self.provider)
        model.setting(\.composeVoiceMatchingEnabled).wrappedValue = true
        model.setting(\.isDraftingEnabled).wrappedValue = false
        await model.use(.off)
        #expect(model.isOff)
        #expect(model.current == nil)
        #expect(mac.calls.all == ["change", "change"])
        let stored = mac.fixture.store.aiWriterSettings()
        #expect(!stored.isEnabled)
        #expect(!stored.consentGiven)
        #expect(stored.composeVoiceMatchingEnabled)
        #expect(!stored.isDraftingEnabled)
        #expect(await mac.secrets.apiKey(for: anthropic.id) == "sample")

        await model.use(Self.provider)
        #expect(model.current == .provider(anthropic.id))
    }

    @Test("one account can have its own assistant or none")
    func exceptions() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(Self.codex)
        await model.setException(.provider(anthropic.id), accountID: work)
        #expect(model.choice.assistant(for: work) == .provider(anthropic.id))
        #expect(model.choice.assistant(for: personal) == .client("codex"))
        await model.setException(.noAI, accountID: work)
        #expect(model.accountsWithAI == [personal])
        // Another main assistant doesn't let an account without AI back in.
        await model.use(Self.builtIn)
        #expect(model.accountsWithAI == [personal])
        await model.setException(nil, accountID: work)
        #expect(model.choice.assistant(for: work) == AIAssistantsModel.appleIntelligence)
    }

    @Test("Brev summarises by itself only with AI that runs here")
    func summaries() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [.appleIntelligence(isEnabled: true, isDefault: false)])
        await model.refresh()
        #expect(!model.canSummarize)
        await model.use(Self.codex)
        #expect(!model.canSummarize)
        await model.setException(.provider(AppleIntelligenceAIBackend.providerID), accountID: work)
        #expect(model.canSummarize)

        let olderMac = try mac.model(availability: .deviceNotEligible)
        await olderMac.refresh()
        #expect(!olderMac.canSummarize)
    }

    // MARK: - Setting up

    @Test("a model server is set up with its first model that can write")
    func modelServer() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        await model.use(.server(.ollamaLocal))
        let provider = try #require(model.providers.first)
        #expect(provider.kind == .ollamaLocal)
        #expect(provider.modelID == "llama3.2")
        #expect(model.current == .provider(provider.id))
        #expect(model.entries.filter { $0.name == "Ollama" }.map(\.id) == [.assistant(.provider(provider.id))])
    }

    private static let serverProblems: [([String]?, AIAssistantError)] = [
        (nil, .noAnswer("Ollama")), (["nomic-embed-text"], .noModels("Ollama")),
    ]

    @Test("a model server that can't help says why", arguments: serverProblems)
    func modelServerProblem(models: [String]?, error: AIAssistantError) async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(models: models)
        await model.use(.server(.ollamaLocal))
        #expect(model.problem?.message == error.errorDescription)
        #expect(model.providers.isEmpty)
        #expect(model.isOff)
    }

    @Test("an app that needs a connector is used as soon as it has one")
    func connector() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let model = try mac.model(clients: [
            AgentClientStatus(id: "claude-code", name: "Claude Code", state: .ready, hasDownloadedConnector: true),
        ], download: { progress in
            for bytes in [10, 30, 20] as [Int64] {
                progress(bytes)
            }
            for await _ in gate {}
        })
        let download = Task { try await model.installConnector(for: "claude-code") }
        // Messages about the progress may arrive late, but the number never goes down.
        var seen: [Int64] = []
        for _ in 0 ..< 2000 where seen.last != 30 {
            try await Task.sleep(for: .milliseconds(1))
            if let bytes = model.downloadedBytes, seen.last != bytes { seen.append(bytes) }
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.downloadedBytes == 30)
        #expect(seen == seen.sorted())
        open.finish()
        try await download.value
        #expect(model.downloadedBytes == nil)
        #expect(model.current == .client("claude-code"))
        #expect(mac.calls.all == ["download claude-code", "look", "start claude-code", "change"])
    }

    @Test("a download without a usable connector never changes the user's working assistant")
    func connectorMissingAfterDownload() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        await model.use(Self.codex)
        await #expect(throws: AIAssistantError.connectorNotFound) { try await model.installConnector(for: "claude-code") }
        #expect(model.current == .client("codex"))
        #expect(!mac.calls.all.contains("start claude-code"))
    }

    @Test("a connector that doesn't arrive changes nothing")
    func failedConnector() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(download: { _ in throw SampleMac.Problem(errorDescription: "no network") })
        await #expect(throws: SampleMac.Problem.self) { try await model.installConnector(for: "claude-code") }
        #expect(model.downloadedBytes == nil)
        #expect(model.isOff)
        #expect(mac.calls.all == ["download claude-code"])
    }

    @Test("stopping a download doesn't start the app")
    func stoppedConnector() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        // A download may be done just as someone stops it.
        let model = try mac.model(download: { _ in try? await Task.sleep(for: .seconds(60)) })
        let download = Task { try await model.installConnector(for: "claude-code") }
        for _ in 0 ..< 2000 where mac.calls.all.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        download.cancel()
        await #expect(throws: CancellationError.self) { try await download.value }
        #expect(model.isOff)
        #expect(mac.calls.all == ["download claude-code"])
    }

    @Test("a command of one's own is listed by the name of its program")
    func ownCommand() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        await model.useOwnCommand("/opt/tools/my-agent", arguments: "acp --quiet")
        let id = EntryID.assistant(.client(LocalAssistantSettings.customClientID))
        #expect(model.entries.first { $0.id == id }?.name == "my-agent")
        #expect(model.entries.filter(model.isInUse).map(\.id) == [id])
        #expect(try mac.model().localSettings.customArgumentList == ["acp", "--quiet"])
    }

    @Test("a failed command check leaves the previous command and arguments available after relaunch")
    func replacingOwnCommand() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        try await mac.model().useOwnCommand("/opt/tools/working", arguments: "acp")
        let model = try mac.model(startProblem: "Not signed in")
        await model.useOwnCommand("/opt/tools/broken", arguments: "--other")
        #expect(model.problem?.message == "Not signed in")
        let reopened = try mac.model()
        #expect(reopened.current == .client(LocalAssistantSettings.customClientID))
        #expect(reopened.localSettings.customName == "working")
        #expect(reopened.localSettings.customArguments == "acp")
    }

    @Test("a downloaded model needs a program that can run it")
    func downloadedModel() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        let downloaded = try #require(LocalModelCatalog.curatedModels.first)
        try await model.useDownloadedModel(downloaded.id)
        #expect(model.downloadedModelID == downloaded.id)
        #expect(model.canSummarize)

        let withoutProgram = try mac.model(canRunDownloadedModels: false)
        let entry = try #require(withoutProgram.entries.first { $0.name == downloaded.displayName })
        #expect(entry.state == .unavailable)
        #expect(!withoutProgram.canSummarize)
    }

    // MARK: - Removing

    @Test("removing a provider leaves its accounts without AI instead of giving them another")
    func removing() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(Self.codex)
        await model.setException(.provider(anthropic.id), accountID: work)
        try await model.removeProvider(anthropic.id)
        #expect(model.choice.assistant(for: work) == nil)
        #expect(model.choice.assistant(for: personal) == .client("codex"))
        #expect(model.providers.isEmpty)
        #expect(await mac.secrets.apiKey(for: anthropic.id) == nil)
    }

    @Test("AI is off when the only assistant is removed")
    func removingLast() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(Self.provider)
        try await model.removeProvider(anthropic.id)
        #expect(model.isOff)
        #expect(!mac.fixture.store.aiWriterSettings().consentGiven)
    }
}

@Suite("Setting up a provider")
@MainActor
struct AIProviderEditorModelTests {
    @Test("a new provider needs a key and is used at once")
    func newProvider() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        let editor = AIProviderEditorModel(kind: .mistral, assistants: model)
        #expect(editor.host == "api.mistral.ai")
        #expect(!editor.canSave)
        editor.draft.pendingAPIKey = " key "
        #expect(editor.canSave)
        #expect(await editor.save())
        #expect(model.current == .provider(editor.draft.id))
        #expect(await mac.secrets.apiKey(for: editor.draft.id) == "key")
    }

    @Test("a service without a name is called what its address says")
    func namedAfterAddress() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model()
        let editor = AIProviderEditorModel(kind: .customOpenAICompatible, assistants: model)
        editor.draft.endpointURLString = "https://ai.example.org/v1"
        editor.draft.modelID = "mixtral"
        editor.draft.pendingAPIKey = "key"
        #expect(editor.canSave)
        #expect(await editor.save())
        let entry = try #require(model.entries.first { model.isInUse($0) })
        #expect(entry.name == "ai.example.org")
        #expect(entry.status == "ai.example.org · mixtral")
    }

    @Test("a key typed for one address isn't sent to another")
    func keyStaysWithItsAddress() throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let editor = try AIProviderEditorModel(kind: .mistral, assistants: mac.model())
        editor.draft.pendingAPIKey = "key"
        editor.draft.endpointURLString = "https://ai.example.org/v1"
        #expect(!editor.hasCredential)
        #expect(!editor.canSave)
    }

    @Test("changing a provider keeps its key and doesn't choose it")
    func changing() async throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let model = try mac.model(providers: [anthropic])
        await model.use(.assistant(.client("codex")))
        let editor = AIProviderEditorModel(id: anthropic.id, assistants: model)
        await editor.load()
        #expect(editor.canSave)
        editor.draft.modelID = "another-model"
        #expect(await editor.save())
        #expect(model.providers.map(\.modelID) == ["another-model"])
        #expect(model.current == .client("codex"))
        #expect(await mac.secrets.apiKey(for: anthropic.id) == "sample")
    }
}

@Suite("AI that can be added")
@MainActor
struct AIAssistantOfferTests {
    @Test("apps that are installed already are not offered")
    func offers() throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let groups = try AIAssistantOfferGroup.all(for: mac.model())
        #expect(groups.map(\.title) == ["AI apps for Mac", "With your own key or sign-in", "Without internet"])
        #expect(groups[0].offers.map(\.name) == ["GitHub Copilot"])
        #expect(Set(groups.flatMap(\.offers).map(\.id)).count == groups.flatMap(\.offers).count)
    }

    @Test("a search looks at names and at what each offer takes")
    func search() throws {
        let mac = try SampleMac()
        defer { mac.cleanUp() }
        let groups = try AIAssistantOfferGroup.all(for: mac.model())
        func find(_ query: String) -> [String] {
            AIAssistantOfferGroup.matching(query, in: groups).flatMap(\.offers).map(\.name)
        }
        #expect(find("mistral") == ["Mistral"])
        #expect(find("KEY gemini") == ["Google Gemini"])
        #expect(find("your own") == ["Ollama", "LM Studio"])
        #expect(find("zz").isEmpty)
        #expect(find(" ").count == groups.flatMap(\.offers).count)
    }

    @Test("the tile of an app has the capitals of its name", arguments: [
        ("OpenCode", "OC"), ("Claude Code", "CC"), ("Codex", "C"), ("LM Studio", "LM"), ("ai.example.org", "A"),
    ])
    func tile(name: String, letters: String) {
        #expect(AIAssistantTile.monogram(for: name) == letters)
    }
}
#endif
