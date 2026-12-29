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
import BrevSettings
import Foundation

/// Runs the AI app on this Mac that the user has chosen as assistant.
@MainActor
final class LocalAssistant {
    private let helper: any AgentHelping
    private let defaults: UserDefaults
    private let broker: LocalMCPBroker
    private var current: (choice: AgentClientChoice, backend: ACPAgentBackend)?

    init(helper: any AgentHelping = AgentHelperLink(), defaults: UserDefaults, broker: LocalMCPBroker) {
        self.helper = helper
        self.defaults = defaults
        self.broker = broker
    }

    /// The chosen app, or `nil`. It starts with the first question, not here.
    func backend() async -> ACPAgentBackend? {
        let choice = LocalAssistantSettings.load(from: defaults).choice
        if let current, current.choice == choice, AIWriterSettings.load(from: defaults).isEnabled {
            return current.backend
        }
        await replace(with: choice.map { ($0, makeBackend(for: $0)) })
        return current?.backend
    }

    /// Starts an app and makes it the current one if it can be used. Otherwise the previous one keeps working.
    func tryOut(_ clientID: String, command: LocalAssistantSettings? = nil) async throws {
        let settings = command ?? LocalAssistantSettings.load(from: defaults)
        guard let choice = settings.choice(for: clientID) else {
            throw AgentLaunchError.notInstalled("")
        }
        let backend = makeBackend(for: choice)
        do {
            try await verify(backend)
            try Task.checkCancellation()
        } catch {
            await backend.shutDown()
            throw error
        }
        await replace(with: (choice, backend))
    }

    private func verify(_ backend: ACPAgentBackend) async throws {
        guard let token = try? broker.openAssistantProbe() else { throw ACPError.mailToolsUnavailable }
        defer { broker.endAssistantSession(token: token) }
        let socket = AgentAccessSocketConfiguration.defaultSocketURL().path
        let server = assistantBridge(socket: socket, token: token)
        // Some apps defer starting MCP until the first question. Check the actual bundled
        // bridge and socket ourselves, then exercise session/new with the exact same descriptor.
        try await helper.checkBridge(server, socket: socket, version: LocalMCPBroker.protocolVersion)
        try await backend.prepare(probe: server)
    }

    /// Ends every conversation about an account, for example when the user no longer wants AI for it.
    func endSessions(accountID: String) async {
        broker.endAssistantSessions(accountID: accountID)
        await current?.backend.invalidateSessions(forAccountID: accountID)
    }

    /// What the AI page in Settings can do with AI apps.
    var actions: LocalAssistantActions {
        LocalAssistantActions(
            findClients: { [helper] in try await helper.findClients() },
            tryOut: { [weak self] in
                guard let self else { throw ACPError.transportClosed }
                try await tryOut($0)
            },
            tryCommand: { [weak self] in
                guard let self else { throw ACPError.transportClosed }
                try await tryOut(LocalAssistantSettings.customClientID, command: $0)
            },
            installConnector: { [helper] in try await helper.installConnector(for: $0, progress: $1) },
            removeConnector: { [helper] in try await helper.removeConnector(for: $0) }
        )
    }

    /// Removes the background program that older versions of Brev asked people to install from Terminal.
    func removeOldBridge() async {
        guard OldAgentBridge().isInstalled else { return }
        try? await helper.removeOldBridge()
    }

    private func replace(with new: (choice: AgentClientChoice, backend: ACPAgentBackend)?) async {
        let old = current
        current = new
        await old?.backend.shutDown()
    }

    private func makeBackend(for choice: AgentClientChoice) -> ACPAgentBackend {
        let settings = LocalAssistantSettings.load(from: defaults)
        let name = switch choice {
        case .known(let id): settings.name(for: id)
        case .custom(let command, _): URL(fileURLWithPath: command).lastPathComponent
        }
        let socketPath = AgentAccessSocketConfiguration.defaultSocketURL().path
        return ACPAgentBackend(
            choice: choice, displayName: name, helper: helper, toolSocket: socketPath
        ) { [broker] in
            AssistantToolAccess(broker: broker, socketPath: socketPath)
        }
    }
}

/// Always use the helper in the running app, including Nightly and isolated test builds.
private func assistantBridge(socket: String, token: String) -> ACPMCPServerSpec {
    .brevMCP(
        helperPath: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/brev-mcp").path,
        socketPath: socket, sessionToken: token
    )
}

private extension AgentHelping {
    func checkBridge(_ server: ACPMCPServerSpec, socket: String, version: String) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let choice = AgentClientChoice.custom(command: server.command, arguments: server.args)
                let run = try await startWithDeadline(choice, toolSocket: socket, limit: .seconds(5), onEnd: { _ in })
                do {
                    try await checkTools(in: run, version: version)
                } catch {
                    await stop(run.id)
                    throw error
                }
                await stop(run.id)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw ACPError.mailToolsUnavailable
            }
            defer { group.cancelAll() }
            do {
                _ = try await group.next()
            } catch {
                try Task.checkCancellation()
                throw ACPError.mailToolsUnavailable
            }
        }
    }

    func checkTools(in run: AgentRun, version: String) async throws {
        var lines = run.lines.makeAsyncIterator()
        let initialize: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
                "protocolVersion": version, "capabilities": [:], "clientInfo": ["name": "Brev", "version": "1"],
            ] as [String: Any],
        ]
        try await send(JSONSerialization.data(withJSONObject: initialize), to: run.id)
        guard let first = await lines.next(),
              let response = try JSONSerialization.jsonObject(with: first) as? [String: Any],
              response["id"] as? Int == 1,
              let info = response["result"] as? [String: Any], info["protocolVersion"] as? String == version
        else { throw ACPError.mailToolsUnavailable }
        await send(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), to: run.id)
        await send(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8), to: run.id)
        guard let second = await lines.next(),
              let listing = try JSONSerialization.jsonObject(with: second) as? [String: Any],
              listing["id"] as? Int == 2,
              let result = listing["result"] as? [String: Any], (result["tools"] as? [Any])?.isEmpty == true
        else { throw ACPError.mailToolsUnavailable }
    }
}

/// The keys to Brev's mail tools for one run of an app. They open nothing once the app has stopped.
private actor AssistantToolAccess: ACPToolAccess {
    private let broker: LocalMCPBroker
    private let socketPath: String
    private var tokens: Set<String> = []
    private var hasEnded = false

    init(broker: LocalMCPBroker, socketPath: String) {
        self.broker = broker
        self.socketPath = socketPath
    }

    func open(accountID: String, mailScope: AIAgentMailScope?) async -> ACPSessionTools {
        let token = await broker.openAssistantSession(accountID: accountID, mailScope: mailScope)
        if hasEnded {
            await broker.endAssistantSession(token: token)
        } else {
            tokens.insert(token)
        }
        return ACPSessionTools(
            server: assistantBridge(socket: socketPath, token: token),
            revoke: { [weak self] in await self?.revoke(token) }
        ) { [broker] isAllowed in
            await broker.setAttachmentReading(isAllowed, sessionToken: token)
        }
    }

    private func revoke(_ token: String) async {
        guard tokens.remove(token) != nil else { return }
        await broker.endAssistantSession(token: token)
    }

    func end() async {
        hasEnded = true
        for token in tokens {
            await revoke(token)
        }
    }
}
#endif
