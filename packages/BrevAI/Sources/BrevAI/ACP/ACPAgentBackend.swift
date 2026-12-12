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

/// `AIBackend` implementation backed by a local ACP CLI harness (e.g., OpenCode,
/// Mistral Vibe, Claude Code, Codex, Antigravity) running over `ACPClient`.
///
/// Always reports `isOnDeviceZeroNetwork == false` so external ACP CLIs never run
/// automatically during proactive background triage.
public final class ACPAgentBackend: AIBackend, @unchecked Sendable {
    public let identifier: String
    public let displayName: String
    public let transparencyLabel: String
    public let isOnDeviceZeroNetwork = false
    public let capabilities: AICapabilities = [.streaming, .toolCalling, .externalAgentSession]

    private let client: ACPClient
    private let sessionCoordinator: ACPSessionCoordinator

    /// Creates an ACP-backed `AIBackend` bound to a live `ACPClient`.
    public init(
        identifier: String,
        displayName: String,
        client: ACPClient,
        sessionCWD: String,
        brevMCPServer: ACPMCPServerSpec
    ) {
        self.identifier = identifier
        self.displayName = displayName
        transparencyLabel = "Via local agent: \(displayName)"
        self.client = client
        sessionCoordinator = ACPSessionCoordinator(
            client: client,
            sessionCWD: sessionCWD,
            brevMCPServer: brevMCPServer
        )
    }

    /// Streams one conversational turn through the external ACP agent session.
    public func streamTurn(_ request: AIAgentTurnRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let promptText = Self.composePrompt(from: request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await streamPromptWithSessionRecovery(promptText: promptText) { event in
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func generateReply(to messages: [AIMessage], instruction: String?) async throws -> AIResponse {
        var promptParts: [String] = []
        if let instruction, !instruction.isEmpty {
            promptParts.append("Instruction: \(instruction)")
        }
        for message in messages {
            promptParts.append("[\(message.role.rawValue)] \(message.content)")
        }
        let text = try await collectStreamText(prompt: promptParts.joined(separator: "\n\n"))
        return AIResponse(text: text)
    }

    public func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
        let prompt = "\(AIShortcutPromptText.systemPrompt(for: action))\n\n\(text)"
        let output = try await collectStreamText(prompt: prompt)
        return AIResponse(text: output)
    }

    /// Returns `true` when the underlying ACP client transport is still live and connected.
    public func isHealthy() async -> Bool {
        await client.isConnected
    }

    private func ensureSession() async throws -> String {
        try await sessionCoordinator.ensureSession()
    }

    private func collectStreamText(prompt: String) async throws -> String {
        var collected = ""
        try await streamPromptWithSessionRecovery(promptText: prompt) { event in
            if case .textDelta(let delta) = event {
                collected += delta
            }
        }
        return collected
    }

    private func streamPromptWithSessionRecovery(
        promptText: String,
        onEvent: (AIStreamEvent) -> Void
    ) async throws {
        var sessionID = try await ensureSession()
        var didEmitAnyEvent = false
        do {
            for try await event in client.prompt(sessionID: sessionID, text: promptText) {
                didEmitAnyEvent = true
                onEvent(event)
            }
        } catch ACPError.sessionNotInitialized where !didEmitAnyEvent {
            // Prior cancelled prompt tainted the session while this turn was waiting in queue;
            // replace with a clean ACP session once so stale updates can never contaminate this turn.
            await sessionCoordinator.invalidateIfMatching(sessionID)
            sessionID = try await ensureSession()
            for try await event in client.prompt(sessionID: sessionID, text: promptText) {
                onEvent(event)
            }
        }
    }

    private static func composePrompt(from request: AIAgentTurnRequest) -> String {
        var sections: [String] = []
        for message in request.messages {
            if case .system(let text) = message,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(text)
            }
        }
        for message in request.messages.reversed() {
            if case .user(let text) = message,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(text)
                break
            }
        }
        return sections.joined(separator: "\n\n")
    }
}

/// Coalesces concurrent ACP session initialization onto a single `initialize` + `session/new` handshake.
private actor ACPSessionCoordinator {
    private let client: ACPClient
    private let sessionCWD: String
    private let brevMCPServer: ACPMCPServerSpec
    private var cachedSessionID: String?
    private var inFlightTask: Task<String, Error>?

    init(client: ACPClient, sessionCWD: String, brevMCPServer: ACPMCPServerSpec) {
        self.client = client
        self.sessionCWD = sessionCWD
        self.brevMCPServer = brevMCPServer
    }

    func invalidateIfMatching(_ sessionID: String) {
        if cachedSessionID == sessionID {
            cachedSessionID = nil
        }
    }

    func ensureSession() async throws -> String {
        if let cachedSessionID {
            if await client.isSessionUsable(cachedSessionID) {
                return cachedSessionID
            }
            self.cachedSessionID = nil
        }
        if let inFlightTask {
            return try await inFlightTask.value
        }
        let client = client
        let cwd = sessionCWD
        let mcp = brevMCPServer
        let task = Task<String, Error> {
            _ = try await client.initialize()
            return try await client.newSession(cwd: cwd, brevMCPServer: mcp)
        }
        inFlightTask = task
        do {
            let sessionID = try await task.value
            cachedSessionID = sessionID
            inFlightTask = nil
            return sessionID
        } catch {
            inFlightTask = nil
            throw error
        }
    }
}
