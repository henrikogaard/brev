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
        brevMCPServer: ACPMCPServerSpec,
        sessionMCPServerProvider: (@Sendable (_ accountID: String?) async -> ACPMCPServerSpec)? = nil
    ) {
        self.identifier = identifier
        self.displayName = displayName
        transparencyLabel = "Via local agent: \(displayName)"
        self.client = client
        let resolvedProvider: @Sendable (String?) async -> ACPMCPServerSpec = sessionMCPServerProvider
            ?? { _ in brevMCPServer }
        sessionCoordinator = ACPSessionCoordinator(
            client: client,
            sessionCWD: sessionCWD,
            mcpServerProvider: resolvedProvider
        )
    }

    /// Streams one conversational turn through an account- and scope-partitioned external ACP session.
    public func streamTurn(_ request: AIAgentTurnRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let promptText = Self.composePrompt(from: request)
        let partitionKey = request.sessionPartitionKey ?? request.sessionAccountID ?? "default"
        let accountID = request.sessionAccountID
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await streamPromptWithSessionRecovery(
                        partitionKey: partitionKey,
                        accountID: accountID,
                        promptText: promptText
                    ) { event in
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
        let text = try await collectStreamText(
            partitionKey: "default",
            accountID: nil,
            prompt: promptParts.joined(separator: "\n\n")
        )
        return AIResponse(text: text)
    }

    public func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
        let prompt = "\(AIShortcutPromptText.systemPrompt(for: action))\n\n\(text)"
        let output = try await collectStreamText(
            partitionKey: "default",
            accountID: nil,
            prompt: prompt
        )
        return AIResponse(text: output)
    }

    /// Returns `true` when the underlying ACP client transport is still live and connected.
    public func isHealthy() async -> Bool {
        await client.isConnected
    }

    /// Invalidates all cached external ACP sessions associated with `accountID` (e.g. when consent changes).
    public func invalidateSessions(forAccountID accountID: String) async {
        await sessionCoordinator.invalidateSessions(forAccountID: accountID)
    }

    /// Invalidates every cached external ACP session across all partitions (e.g. when master consent changes).
    public func invalidateAllSessions() async {
        await sessionCoordinator.invalidateAll()
    }

    private func ensureSession(partitionKey: String, accountID: String?) async throws -> String {
        try await sessionCoordinator.ensureSession(partitionKey: partitionKey, accountID: accountID)
    }

    private func collectStreamText(
        partitionKey: String,
        accountID: String?,
        prompt: String
    ) async throws -> String {
        var collected = ""
        try await streamPromptWithSessionRecovery(
            partitionKey: partitionKey,
            accountID: accountID,
            promptText: prompt
        ) { event in
            if case .textDelta(let delta) = event {
                collected += delta
            }
        }
        return collected
    }

    private func streamPromptWithSessionRecovery(
        partitionKey: String,
        accountID: String?,
        promptText: String,
        onEvent: (AIStreamEvent) -> Void
    ) async throws {
        var sessionID = try await ensureSession(partitionKey: partitionKey, accountID: accountID)
        var didEmitAnyEvent = false
        do {
            for try await event in client.prompt(sessionID: sessionID, text: promptText) {
                didEmitAnyEvent = true
                onEvent(event)
            }
        } catch ACPError.sessionNotInitialized where !didEmitAnyEvent {
            // Prior cancelled prompt or consent change invalidated the session while this turn waited;
            // replace with a clean ACP session once so stale updates can never contaminate this turn.
            await sessionCoordinator.invalidateIfMatching(sessionID, partitionKey: partitionKey)
            sessionID = try await ensureSession(partitionKey: partitionKey, accountID: accountID)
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

/// Coalesces concurrent ACP session initialization per `(accountID, scope)` partition so external
/// conversations never leak context across accounts, scopes, or history resets.
private actor ACPSessionCoordinator {
    private let client: ACPClient
    private let sessionCWD: String
    private let mcpServerProvider: @Sendable (String?) async -> ACPMCPServerSpec
    private var cachedSessionsByPartition: [String: String] = [:]
    private var accountIDByPartition: [String: String] = [:]
    private var inFlightTasksByPartition: [String: Task<String, Error>] = [:]

    init(
        client: ACPClient,
        sessionCWD: String,
        mcpServerProvider: @escaping @Sendable (String?) async -> ACPMCPServerSpec
    ) {
        self.client = client
        self.sessionCWD = sessionCWD
        self.mcpServerProvider = mcpServerProvider
    }

    func invalidateIfMatching(_ sessionID: String, partitionKey: String) {
        if cachedSessionsByPartition[partitionKey] == sessionID {
            cachedSessionsByPartition.removeValue(forKey: partitionKey)
        }
    }

    func invalidateSessions(forAccountID accountID: String) async {
        let affectedPartitions = accountIDByPartition.compactMap { key, mappedAccount in
            mappedAccount == accountID ? key : nil
        }
        for key in affectedPartitions {
            if let sessionID = cachedSessionsByPartition.removeValue(forKey: key) {
                await client.invalidateSession(sessionID)
            }
            accountIDByPartition.removeValue(forKey: key)
        }
    }

    func invalidateAll() async {
        let allSessions = Array(cachedSessionsByPartition.values)
        cachedSessionsByPartition.removeAll()
        accountIDByPartition.removeAll()
        for sessionID in allSessions {
            await client.invalidateSession(sessionID)
        }
    }

    func ensureSession(partitionKey: String, accountID: String?) async throws -> String {
        if let cachedSessionID = cachedSessionsByPartition[partitionKey] {
            if await client.isSessionUsable(cachedSessionID) {
                return cachedSessionID
            }
            cachedSessionsByPartition.removeValue(forKey: partitionKey)
        }
        if let inFlight = inFlightTasksByPartition[partitionKey] {
            return try await inFlight.value
        }
        let client = client
        let cwd = sessionCWD
        let provider = mcpServerProvider
        let task = Task<String, Error> {
            _ = try await client.initialize()
            let mcpSpec = await provider(accountID)
            return try await client.newSession(cwd: cwd, brevMCPServer: mcpSpec)
        }
        inFlightTasksByPartition[partitionKey] = task
        do {
            let sessionID = try await task.value
            cachedSessionsByPartition[partitionKey] = sessionID
            if let accountID, !accountID.isEmpty {
                accountIDByPartition[partitionKey] = accountID
            }
            inFlightTasksByPartition.removeValue(forKey: partitionKey)
            return sessionID
        } catch {
            inFlightTasksByPartition.removeValue(forKey: partitionKey)
            throw error
        }
    }
}
