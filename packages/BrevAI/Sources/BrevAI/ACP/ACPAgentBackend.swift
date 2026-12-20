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
        transparencyLabel = String(
            localized: "Via local agent: \(displayName)",
            bundle: .module
        )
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
        let key = ACPSessionKey(
            accountID: request.sessionAccountID,
            partitionKey: request.sessionPartitionKey ?? request.sessionAccountID ?? "default"
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await streamPromptWithSessionRecovery(
                        key: key,
                        request: request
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
        // Single-shot reply generation (Compose) MUST run in an isolated ephemeral ACP session
        // that is never cached or shared across accounts or subsequent turns.
        let text = try await collectEphemeralStreamText(prompt: promptParts.joined(separator: "\n\n"))
        return AIResponse(text: text)
    }

    public func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
        let prompt = "\(AIShortcutPromptText.systemPrompt(for: action))\n\n\(text)"
        // Single-shot shortcuts (e.g., Thread Summaries, rewrites) MUST run in an isolated
        // ephemeral ACP session so context never leaks between accounts or threads.
        let output = try await collectEphemeralStreamText(prompt: prompt)
        return AIResponse(text: output)
    }

    /// Returns `true` when the underlying ACP client transport is still live and connected.
    public func isHealthy() async -> Bool {
        await client.isConnected
    }

    /// Invalidates all cached and in-flight external ACP sessions associated with `accountID`
    /// (e.g. when per-account consent changes).
    public func invalidateSessions(forAccountID accountID: String) async {
        await sessionCoordinator.invalidateSessions(forAccountID: accountID)
    }

    /// Invalidates every cached and in-flight external ACP session across all partitions
    /// (e.g. when master consent changes).
    public func invalidateAllSessions() async {
        await sessionCoordinator.invalidateAll()
    }

    private func collectEphemeralStreamText(prompt: String) async throws -> String {
        let sessionID = try await sessionCoordinator.createEphemeralSession()
        defer {
            let client = client
            Task {
                await client.invalidateSession(sessionID)
            }
        }
        var collected = ""
        for try await event in client.prompt(sessionID: sessionID, text: prompt) {
            if case .textDelta(let delta) = event {
                collected += delta
            }
        }
        return collected
    }

    private func streamPromptWithSessionRecovery(
        key: ACPSessionKey,
        request: AIAgentTurnRequest,
        onEvent: (AIStreamEvent) -> Void
    ) async throws {
        let turnEpoch = await sessionCoordinator.invalidationEpoch(for: key)
        var sessionID = try await sessionCoordinator.ensureSession(for: key, expectedEpoch: turnEpoch)
        var includeHistory = await sessionCoordinator.consumeFreshSession(sessionID)
        var promptText = Self.composePrompt(from: request, includeConversationHistory: includeHistory)
        var didEmitAnyEvent = false
        do {
            for try await event in client.prompt(sessionID: sessionID, text: promptText) {
                didEmitAnyEvent = true
                onEvent(event)
            }
        } catch ACPError.sessionNotInitialized where !didEmitAnyEvent {
            // If consent was invalidated while this turn waited, fail closed without recreating a session.
            guard await sessionCoordinator.invalidationEpoch(for: key) == turnEpoch else {
                throw ACPError.sessionNotInitialized
            }
            // Prior cancelled prompt invalidated the session while this turn waited;
            // replace with a clean ACP session once under the SAME turnEpoch so stale consent can never recover,
            // and replay supplied conversation history into the replacement session.
            await sessionCoordinator.invalidateIfMatching(sessionID, for: key)
            sessionID = try await sessionCoordinator.ensureSession(for: key, expectedEpoch: turnEpoch)
            includeHistory = await sessionCoordinator.consumeFreshSession(sessionID)
            promptText = Self.composePrompt(from: request, includeConversationHistory: includeHistory)
            for try await event in client.prompt(sessionID: sessionID, text: promptText) {
                onEvent(event)
            }
        }
    }

    /// Test-only hook invoked right before `client.isSessionUsable` suspends inside `ensureSession`.
    func setBeforeUsabilityCheckForTesting(_ hook: (@Sendable () async -> Void)?) async {
        await sessionCoordinator.setBeforeUsabilityCheckForTesting(hook)
    }

    private static func composePrompt(
        from request: AIAgentTurnRequest,
        includeConversationHistory: Bool
    ) -> String {
        var sections: [String] = []
        for message in request.messages {
            if case .system(let text) = message,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(text)
            }
        }
        let latestUserIndex = request.messages.lastIndex { message in
            if case .user(let text) = message {
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }
        if includeConversationHistory, let latestUserIndex {
            let priorTurns: [String] = request.messages[..<latestUserIndex].compactMap { message in
                switch message {
                case .user(let text):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : "User: \(trimmed)"
                case .assistant(let text, _):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : "Assistant: \(trimmed)"
                case .system, .toolResult:
                    return nil
                }
            }
            if !priorTurns.isEmpty {
                sections.append(
                    "Prior conversation history (restored for continuity after session reset):\n"
                        + priorTurns.joined(separator: "\n")
                )
            }
        }
        if let latestUserIndex, case .user(let text) = request.messages[latestUserIndex] {
            sections.append(text)
        }
        return sections.joined(separator: "\n\n")
    }
}

/// Typed `(accountID, partitionKey)` session isolation key so identical partition strings
/// from different accounts can never alias the same external ACP session.
private struct ACPSessionKey: Hashable, Sendable {
    let accountID: String?
    let partitionKey: String

    init(accountID: String?, partitionKey: String) {
        let trimmedAccount = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountID = trimmedAccount?.isEmpty == false ? trimmedAccount : nil
        self.partitionKey = partitionKey
    }
}

private struct ACPInvalidationEpoch: Equatable, Sendable {
    let global: UInt64
    let account: UInt64
}

/// Coalesces concurrent ACP session initialization per `(accountID, partitionKey)` so external
/// conversations never leak context across accounts, scopes, or history resets, and invalidation
/// cancels/rejects in-flight `session/new` initializations deterministically.
private actor ACPSessionCoordinator {
    private struct InFlightInitialization {
        let generation: UInt64
        let capturedEpoch: ACPInvalidationEpoch
        let task: Task<String, Error>
    }

    private let client: ACPClient
    private let sessionCWD: String
    private let mcpServerProvider: @Sendable (String?) async -> ACPMCPServerSpec
    private var cachedSessions: [ACPSessionKey: String] = [:]
    private var freshSessionIDs: Set<String> = []
    private var inFlightInitializations: [ACPSessionKey: InFlightInitialization] = [:]
    private var globalInvalidationEpoch: UInt64 = 0
    private var accountInvalidationEpoch: [String: UInt64] = [:]
    private var nextInitGeneration: UInt64 = 0
    private var beforeUsabilityCheckHook: (@Sendable () async -> Void)?

    init(
        client: ACPClient,
        sessionCWD: String,
        mcpServerProvider: @escaping @Sendable (String?) async -> ACPMCPServerSpec
    ) {
        self.client = client
        self.sessionCWD = sessionCWD
        self.mcpServerProvider = mcpServerProvider
    }

    func setBeforeUsabilityCheckForTesting(_ hook: (@Sendable () async -> Void)?) {
        beforeUsabilityCheckHook = hook
    }

    func invalidationEpoch(for key: ACPSessionKey) -> ACPInvalidationEpoch {
        let accountEpoch = key.accountID.map { accountInvalidationEpoch[$0] ?? 0 } ?? 0
        return ACPInvalidationEpoch(global: globalInvalidationEpoch, account: accountEpoch)
    }

    func consumeFreshSession(_ sessionID: String) -> Bool {
        freshSessionIDs.remove(sessionID) != nil
    }

    func invalidateIfMatching(_ sessionID: String, for key: ACPSessionKey) {
        if cachedSessions[key] == sessionID {
            cachedSessions.removeValue(forKey: key)
        }
        freshSessionIDs.remove(sessionID)
    }

    func invalidateSessions(forAccountID accountID: String) async {
        let normalized = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        accountInvalidationEpoch[normalized, default: 0] &+= 1

        let affectedInFlight = inFlightInitializations.keys.filter { $0.accountID == normalized }
        for key in affectedInFlight {
            if let pending = inFlightInitializations.removeValue(forKey: key) {
                pending.task.cancel()
            }
        }

        let affectedCached = cachedSessions.keys.filter { $0.accountID == normalized }
        for key in affectedCached {
            if let sessionID = cachedSessions.removeValue(forKey: key) {
                freshSessionIDs.remove(sessionID)
                await client.invalidateSession(sessionID)
            }
        }
    }

    func invalidateAll() async {
        globalInvalidationEpoch &+= 1

        let pendingTasks = Array(inFlightInitializations.values)
        inFlightInitializations.removeAll()
        for pending in pendingTasks {
            pending.task.cancel()
        }

        let allSessions = Array(cachedSessions.values)
        cachedSessions.removeAll()
        freshSessionIDs.removeAll()
        for sessionID in allSessions {
            await client.invalidateSession(sessionID)
        }
    }

    /// Creates a one-shot ephemeral ACP session that is never cached or shared across calls.
    func createEphemeralSession() async throws -> String {
        let capturedGlobalEpoch = globalInvalidationEpoch
        let client = client
        let cwd = sessionCWD
        let provider = mcpServerProvider
        _ = try await client.initialize()
        let mcpSpec = await provider(nil)
        let sessionID = try await client.newSession(cwd: cwd, brevMCPServer: mcpSpec)
        if globalInvalidationEpoch != capturedGlobalEpoch || Task.isCancelled {
            await client.invalidateSession(sessionID)
            throw ACPError.sessionNotInitialized
        }
        return sessionID
    }

    func ensureSession(for key: ACPSessionKey, expectedEpoch: ACPInvalidationEpoch) async throws -> String {
        guard invalidationEpoch(for: key) == expectedEpoch else {
            throw ACPError.sessionNotInitialized
        }
        if let cachedSessionID = cachedSessions[key] {
            if let hook = beforeUsabilityCheckHook {
                await hook()
            }
            let usable = await client.isSessionUsable(cachedSessionID)
            // Reject epoch changes immediately if invalidation occurred while suspended on usability check;
            // never fall through and initialize a fresh session for an obsolete turn.
            guard invalidationEpoch(for: key) == expectedEpoch else {
                throw ACPError.sessionNotInitialized
            }
            if usable {
                return cachedSessionID
            }
            if cachedSessions[key] == cachedSessionID {
                cachedSessions.removeValue(forKey: key)
            }
            freshSessionIDs.remove(cachedSessionID)
        }
        guard invalidationEpoch(for: key) == expectedEpoch else {
            throw ACPError.sessionNotInitialized
        }
        if let inFlight = inFlightInitializations[key] {
            guard inFlight.capturedEpoch == expectedEpoch else {
                throw ACPError.sessionNotInitialized
            }
            let sessionID = try await inFlight.task.value
            guard invalidationEpoch(for: key) == expectedEpoch, !Task.isCancelled else {
                await client.invalidateSession(sessionID)
                throw ACPError.sessionNotInitialized
            }
            if cachedSessions[key] == nil {
                cachedSessions[key] = sessionID
                freshSessionIDs.insert(sessionID)
            }
            return sessionID
        }

        nextInitGeneration &+= 1
        let initGeneration = nextInitGeneration
        let client = client
        let cwd = sessionCWD
        let provider = mcpServerProvider
        let accountID = key.accountID
        let task = Task<String, Error> {
            _ = try await client.initialize()
            try Task.checkCancellation()
            let mcpSpec = await provider(accountID)
            try Task.checkCancellation()
            return try await client.newSession(cwd: cwd, brevMCPServer: mcpSpec)
        }
        // Register ownership synchronously BEFORE any suspension so concurrent invalidation
        // always observes and cancels this initialization task.
        inFlightInitializations[key] = InFlightInitialization(
            generation: initGeneration,
            capturedEpoch: expectedEpoch,
            task: task
        )

        do {
            let sessionID = try await task.value
            if inFlightInitializations[key]?.generation == initGeneration {
                inFlightInitializations.removeValue(forKey: key)
            }
            // Reject obsolete completions if global or per-account consent was invalidated mid-flight.
            guard invalidationEpoch(for: key) == expectedEpoch, !Task.isCancelled else {
                await client.invalidateSession(sessionID)
                throw ACPError.sessionNotInitialized
            }
            cachedSessions[key] = sessionID
            freshSessionIDs.insert(sessionID)
            return sessionID
        } catch {
            if inFlightInitializations[key]?.generation == initGeneration {
                inFlightInitializations.removeValue(forKey: key)
            }
            if error is CancellationError, invalidationEpoch(for: key) != expectedEpoch {
                throw ACPError.sessionNotInitialized
            }
            throw error
        }
    }
}
