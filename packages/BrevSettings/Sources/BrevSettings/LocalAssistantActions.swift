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
import AppKit
import BrevAgentKit
import BrevAI

/// What the AI page can do with AI apps on this Mac.
public struct LocalAssistantActions: Sendable {
    /// AI apps the sandboxed app can see by itself. Instant, so the list is there from the start.
    public let seenClients: @Sendable () -> [AgentClientStatus]
    /// Lists AI apps, including those the sandboxed app can't see by itself.
    public let findClients: @Sendable () async throws -> [AgentClientStatus]
    /// Installed programs that run models on this Mac and can answer Brev.
    public let modelServers: @Sendable () -> [AIProviderKind]
    /// Starts an app and opens a conversation without asking anything. Throws if the app can't be used.
    public let tryOut: @Sendable (_ clientID: String) async throws -> Void
    /// Checks a proposed command before replacing the saved one.
    let tryCommand: (@Sendable (LocalAssistantSettings) async throws -> Void)?
    /// Downloads the connector an app needs. `progress` gets the number of bytes so far.
    public let installConnector: @Sendable (
        _ clientID: String, _ progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Void
    /// Removes a downloaded connector.
    public let removeConnector: @Sendable (_ clientID: String) async throws -> Void

    /// Creates the actions. What Brev can see for itself looks at this Mac unless a test says otherwise.
    public init(
        seenClients: @escaping @Sendable () -> [AgentClientStatus] = { AgentClientFinder().find() },
        findClients: @escaping @Sendable () async throws -> [AgentClientStatus],
        modelServers: @escaping @Sendable () -> [AIProviderKind] = LocalAssistantActions.installedModelServers,
        tryOut: @escaping @Sendable (String) async throws -> Void,
        tryCommand: (@Sendable (LocalAssistantSettings) async throws -> Void)? = nil,
        installConnector: @escaping @Sendable (String, @escaping @Sendable (Int64) -> Void) async throws -> Void,
        removeConnector: @escaping @Sendable (String) async throws -> Void
    ) {
        self.seenClients = seenClients
        self.findClients = findClients
        self.modelServers = modelServers
        self.tryOut = tryOut
        self.tryCommand = tryCommand
        self.installConnector = installConnector
        self.removeConnector = removeConnector
    }

    /// Looks for Ollama and LM Studio, as an app or a command-line program. Nothing is started or asked.
    @Sendable
    public static func installedModelServers() -> [AIProviderKind] {
        let finder = AgentClientFinder()
        func isInstalled(app: String, program: String) -> Bool {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) != nil || finder.hasProgram(program)
        }
        var servers: [AIProviderKind] = []
        if isInstalled(app: "com.electron.ollama", program: "ollama") { servers.append(.ollamaLocal) }
        if isInstalled(app: "ai.elementlabs.lmstudio", program: "lms") { servers.append(.lmStudio) }
        return servers
    }
}
#endif
