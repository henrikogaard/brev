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
    func tryOut(_ clientID: String) async throws {
        guard let choice = LocalAssistantSettings.load(from: defaults).choice(for: clientID) else {
            throw AgentLaunchError.notInstalled("")
        }
        let backend = makeBackend(for: choice)
        do {
            try await backend.prepare()
        } catch {
            await backend.shutDown()
            throw error
        }
        await replace(with: (choice, backend))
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
            tryOut: { [weak self] in try await self?.tryOut($0) },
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
        case .custom: settings.name(for: LocalAssistantSettings.customClientID)
        }
        let socketPath = AgentAccessSocketConfiguration.defaultSocketURL().path
        return ACPAgentBackend(
            choice: choice, displayName: name, helper: helper, toolSocket: socketPath
        ) { [broker] in
            AssistantToolAccess(broker: broker, socketPath: socketPath)
        }
    }
}

/// The keys to Brev's mail tools for one run of an app. They open nothing once the app has stopped.
private actor AssistantToolAccess: ACPToolAccess {
    private let broker: LocalMCPBroker
    private let socketPath: String
    private var tokens: [String] = []
    private var hasEnded = false

    init(broker: LocalMCPBroker, socketPath: String) {
        self.broker = broker
        self.socketPath = socketPath
    }

    func open(accountID: String) async -> ACPSessionTools {
        let token = await broker.openAssistantSession(accountID: accountID)
        if hasEnded {
            await broker.endAssistantSession(token: token)
        } else {
            tokens.append(token)
        }
        return ACPSessionTools(server: .brevMCP(
            helperPath: AgentAccessSocketConfiguration.defaultHelperPath(),
            socketPath: socketPath,
            sessionToken: token
        )) { [broker] isAllowed in
            await broker.setAttachmentReading(isAllowed, sessionToken: token)
        }
    }

    func end() async {
        hasEnded = true
        for token in tokens {
            await broker.endAssistantSession(token: token)
        }
    }
}
#endif
