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

/// Brev's mail tools in one session of an agent.
public struct ACPSessionTools: Sendable {
    let server: ACPMCPServerSpec
    let revoke: @Sendable () async -> Void
    let allowAttachments: @Sendable (Bool) async -> Void

    /// Creates tools for one session.
    ///
    /// - Parameters:
    ///   - server: The program that offers the tools.
    ///   - revoke: Ends the session's access, even when opening it failed.
    ///   - allowAttachments: Says before and after each question whether the agent may read attachments.
    public init(
        server: ACPMCPServerSpec, revoke: @escaping @Sendable () async -> Void = {},
        allowAttachments: @escaping @Sendable (Bool) async -> Void = { _ in }
    ) {
        self.server = server
        self.revoke = revoke
        self.allowAttachments = allowAttachments
    }
}

/// Access to Brev's mail tools for one run of an agent. It ends when the agent stops.
public protocol ACPToolAccess: Sendable {
    /// Opens the tools for a session, limited to one account.
    func open(accountID: String, mailScope: AIAgentMailScope?) async -> ACPSessionTools
    /// The agent has stopped.
    func end() async
}

/// An agent that runs and is ready for sessions.
public struct ACPConnection: Sendable {
    let client: ACPClient
    /// The agent's own empty work folder.
    let folder: String
    let tools: any ACPToolAccess

    /// Creates a connection to an agent that was just started.
    public init(client: ACPClient, folder: String, tools: any ACPToolAccess) {
        self.client = client
        self.folder = folder
        self.tools = tools
    }
}

/// An AI app on this Mac, such as Claude Code or OpenCode, that Brev talks to over the Agent Client Protocol.
///
/// The app starts with the first question and stops again when it has been idle for a while. Conversations go on
/// after that: a new session gets the earlier turns.
///
/// It always reports `isOnDeviceZeroNetwork == false`, so it never works on mail nobody has asked it about.
public final class ACPAgentBackend: AIBackend, @unchecked Sendable {
    public let identifier: String
    public let displayName: String
    public let transparencyLabel: String
    public let isOnDeviceZeroNetwork = false
    public let capabilities: AICapabilities = [.streaming, .toolCalling, .externalAgentSession]

    private let sessions: ACPSessionCoordinator
    let setupTimeout: Duration

    /// Creates a backend for one app. Nothing starts yet.
    ///
    /// - Parameters:
    ///   - sessionOptions: Extra options for this app's sessions, as a JSON object.
    ///   - idleTime: How long the app keeps running after its last answer.
    ///   - setupTimeout: How long the initial connection check can take.
    ///   - connect: Starts the app. Called for the first question, and for the next one after the app has stopped.
    ///     Conversations use the connection's tools. Drafts and other single answers get none.
    public init(
        identifier: String,
        displayName: String,
        sessionOptions: String? = nil,
        idleTime: Duration = .seconds(300),
        setupTimeout: Duration = .seconds(60),
        connect: @escaping @Sendable () async throws -> ACPConnection
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.setupTimeout = setupTimeout
        transparencyLabel = String(localized: "Sent to: \(displayName)", bundle: .module)
        sessions = ACPSessionCoordinator(sessionOptions: sessionOptions, idleTime: idleTime, connect: connect)
    }

    /// Starts the app and opens a session without asking anything, to find out whether the app can be used.
    ///
    /// - Parameter probe: Optional MCP bridge with no accounts or read permissions. The caller revokes it after setup.
    public func prepare(probe: ACPMCPServerSpec? = nil) async throws {
        try await prepare(limit: setupTimeout, probe: probe)
    }

    /// Checks the connection with an explicit deadline, stopping the candidate on timeout or cancellation.
    public func prepare(limit: Duration, probe: ACPMCPServerSpec? = nil) async throws {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + limit
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                try await whileInUse {
                    let session = try await sessions.createEphemeralSession(probe: probe)
                    await session.end()
                }
            }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                throw ACPError.noAnswer
            }
            defer { group.cancelAll() }
            do {
                _ = try await group.next()
                try Task.checkCancellation()
            } catch {
                // The sleep wakes on cancellation even if setup is waiting on a shared launch.
                // Stop the candidate before joining that waiter and returning to the caller.
                if Task.isCancelled || (error as? ACPError) == .noAnswer {
                    await sessions.shutDown()
                    try Task.checkCancellation()
                }
                throw error
            }
        }
    }

    /// Stops the app for good, for example because the user has chosen another assistant.
    public func shutDown() async {
        await sessions.shutDown()
    }

    /// Streams one conversational turn through an account- and scope-partitioned external ACP session.
    public func streamTurn(_ request: AIAgentTurnRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let key = ACPSessionKey(
            accountID: request.sessionAccountID,
            mailScope: request.mailScope,
            partitionKey: request.sessionPartitionKey ?? request.sessionAccountID ?? "default"
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await whileInUse(key: key) {
                        try await streamPromptWithSessionRecovery(key: key, request: request) { event in
                            continuation.yield(event)
                        }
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

    /// Invalidates all cached and in-flight external ACP sessions associated with `accountID`
    /// (e.g. when per-account consent changes).
    public func invalidateSessions(forAccountID accountID: String) async {
        await sessions.invalidateSessions(forAccountID: accountID)
    }

    /// Ends just this conversation and its mail grant when the user clears it.
    public func invalidateConversation(accountID: String, partitionKey: String) async {
        await sessions.invalidateConversation(accountID: accountID, partitionKey: partitionKey)
    }

    /// Invalidates every cached and in-flight external ACP session across all partitions
    /// (e.g. when master consent changes).
    public func invalidateAllSessions() async {
        await sessions.invalidateAll()
    }

    /// Keeps the app running until `work` is done.
    private func whileInUse<Value: Sendable>(
        key: ACPSessionKey? = nil, _ work: () async throws -> Value
    ) async throws -> Value {
        await sessions.beginUse(key)
        do {
            let value = try await work()
            await sessions.endUse()
            return value
        } catch {
            await sessions.endUse()
            throw error
        }
    }

    private func collectEphemeralStreamText(prompt: String) async throws -> String {
        try await whileInUse {
            let session = try await sessions.createEphemeralSession()
            defer { Task { await session.end() } }
            var collected = ""
            for try await event in session.client.prompt(sessionID: session.id, text: prompt) {
                if case .textDelta(let delta) = event {
                    collected += delta
                }
            }
            return collected
        }
    }

    private func streamPromptWithSessionRecovery(
        key: ACPSessionKey,
        request: AIAgentTurnRequest,
        onEvent: (AIStreamEvent) -> Void
    ) async throws {
        let turnEpoch = await sessions.invalidationEpoch(for: key)
        var session = try await sessions.ensureSession(for: key, expectedEpoch: turnEpoch)
        var includeHistory = await sessions.consumeFreshSession(session)
        var promptText = Self.composePrompt(from: request, includeConversationHistory: includeHistory)
        var didEmitAnyEvent = false
        do {
            try await ask(promptText, in: session, mayReadAttachments: request.mayReadAttachments) { event in
                didEmitAnyEvent = true
                onEvent(event)
            }
        } catch ACPError.sessionNotInitialized where !didEmitAnyEvent {
            // If consent was invalidated while this turn waited, fail closed without recreating a session.
            guard await sessions.invalidationEpoch(for: key) == turnEpoch else {
                throw ACPError.sessionNotInitialized
            }
            // Prior cancelled prompt invalidated the session while this turn waited;
            // replace with a clean ACP session once under the SAME turnEpoch so stale consent can never recover,
            // and replay supplied conversation history into the replacement session.
            await sessions.invalidateIfMatching(session, for: key)
            session = try await sessions.ensureSession(for: key, expectedEpoch: turnEpoch)
            includeHistory = await sessions.consumeFreshSession(session)
            promptText = Self.composePrompt(from: request, includeConversationHistory: includeHistory)
            try await ask(
                promptText, in: session, mayReadAttachments: request.mayReadAttachments, onEvent: onEvent
            )
        }
    }

    /// Asks one question. The user decides for each whether the app may read attachments.
    private func ask(
        _ text: String, in session: ACPSession, mayReadAttachments: Bool, onEvent: (AIStreamEvent) -> Void
    ) async throws {
        for try await event in session.client.prompt(
            sessionID: session.id, text: text, tools: session.tools, mayReadAttachments: mayReadAttachments
        ) {
            onEvent(event)
        }
    }

    /// Test-only hook invoked right before `client.isSessionUsable` suspends inside `ensureSession`.
    func setBeforeUsabilityCheckForTesting(_ hook: (@Sendable () async -> Void)?) async {
        await sessions.setBeforeUsabilityCheckForTesting(hook)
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
    let mailScope: AIAgentMailScope?
    let partitionKey: String

    init(accountID: String?, mailScope: AIAgentMailScope?, partitionKey: String) {
        let trimmedAccount = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountID = trimmedAccount?.isEmpty == false ? trimmedAccount : nil
        self.mailScope = mailScope
        self.partitionKey = partitionKey
    }
}

private struct ACPInvalidationEpoch: Equatable, Sendable {
    let global: UInt64
    let account: UInt64
    let conversation: UInt64
}

/// A session, and the running app it lives in.
private struct ACPSession: Hashable, Sendable {
    let client: ACPClient
    let id: String
    let tools: ACPSessionTools?

    func end() async {
        await tools?.revoke()
        await client.invalidateSession(id)
    }

    static func == (left: Self, right: Self) -> Bool {
        left.client === right.client && left.id == right.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Keeps one app running while it is in use, and one session in it per account and conversation.
///
/// Sessions are coalesced per `(accountID, partitionKey)` so conversations never leak context across accounts,
/// scopes or history resets, and invalidation cancels or rejects sessions that are being opened.
private actor ACPSessionCoordinator {
    private struct InFlightInitialization {
        let generation: UInt64
        let capturedEpoch: ACPInvalidationEpoch
        let task: Task<ACPSession, Error>
    }

    private let sessionOptions: String?
    private let idleTime: Duration
    private let connect: @Sendable () async throws -> ACPConnection
    private var connection: Task<ACPConnection, Error>?
    private var isShutDown = false
    private var users = 0
    private var idleStop: Task<Void, Never>?
    private var cachedSessions: [ACPSessionKey: ACPSession] = [:]
    // Keep only a handful of warm sessions. History comes from the conversation store.
    private var recentKeys: [ACPSessionKey] = []
    private var conversationEpochs: [ACPSessionKey: UInt64] = [:]
    private var freshSessions: Set<ACPSession> = []
    private var inFlightInitializations: [ACPSessionKey: InFlightInitialization] = [:]
    private var globalInvalidationEpoch: UInt64 = 0
    private var accountInvalidationEpoch: [String: UInt64] = [:]
    private var nextInitGeneration: UInt64 = 0
    private var beforeUsabilityCheckHook: (@Sendable () async -> Void)?

    init(
        sessionOptions: String?,
        idleTime: Duration,
        connect: @escaping @Sendable () async throws -> ACPConnection
    ) {
        self.sessionOptions = sessionOptions
        self.idleTime = idleTime
        self.connect = connect
    }

    // MARK: The running app

    func beginUse(_ key: ACPSessionKey?) {
        users += 1
        if let key {
            recentKeys.removeAll { $0 == key }
            recentKeys.append(key)
        }
        idleStop?.cancel()
        idleStop = nil
    }

    func endUse() async {
        users -= 1
        guard users == 0 else { return }
        conversationEpochs.removeAll()
        recentKeys.removeAll { cachedSessions[$0] == nil }
        // Never evict out from under a prompt or a caller waiting for its turn.
        let victims = recentKeys.dropLast(8).compactMap { cachedSessions.removeValue(forKey: $0) }
        recentKeys = Array(recentKeys.suffix(8))
        freshSessions.subtract(victims)
        for session in victims {
            await session.end()
        }
        guard users == 0, let current = connection else { return }
        let canKeepAlive = try? await current.value.client.canKeepAlive
        guard users == 0, connection == current, idleStop == nil else { return }
        // A user retry after signing in needs a fresh process and fresh session grants.
        // Never restart or replay the failed question on the user's behalf.
        guard canKeepAlive == true else {
            await disconnect()
            return
        }
        idleStop = Task { [idleTime] in
            guard await (try? Task.sleep(for: idleTime)) != nil, !Task.isCancelled, users == 0 else { return }
            await disconnect()
        }
    }

    func shutDown() async {
        isShutDown = true
        idleStop?.cancel()
        await invalidateAll()
        await disconnect()
    }

    private func disconnect() async {
        guard let running = connection else { return }
        connection = nil
        let sessions = Array(cachedSessions.values)
        cachedSessions.removeAll()
        recentKeys.removeAll()
        freshSessions.removeAll()
        running.cancel()
        try? await running.value.client.close()
        for session in sessions {
            await session.end()
        }
    }

    /// The running app, started first if necessary.
    private func connected() async throws -> ACPConnection {
        while true {
            guard !isShutDown else { throw ACPError.transportClosed }
            guard let current = connection else {
                let new = Task { try await connect() }
                connection = new
                do {
                    return try await new.value
                } catch {
                    if connection == new { connection = nil }
                    throw error
                }
            }
            let running = try await current.value
            if await running.client.isConnected { return running }
            if connection == current { connection = nil }
        }
    }

    private func openSession(
        accountID: String?, mailScope: AIAgentMailScope? = nil, probe: ACPMCPServerSpec? = nil
    ) async throws -> ACPSession {
        let app = try await connected()
        try await app.client.initialize()
        try Task.checkCancellation()
        let tools: ACPSessionTools? = if let accountID {
            await app.tools.open(accountID: accountID, mailScope: mailScope)
        } else { nil }
        do {
            try Task.checkCancellation()
            let id = try await app.client.newSession(
                cwd: app.folder, toolServer: tools?.server ?? probe, options: sessionOptions
            )
            return ACPSession(client: app.client, id: id, tools: tools)
        } catch {
            await tools?.revoke()
            throw error
        }
    }

    // MARK: Sessions

    func setBeforeUsabilityCheckForTesting(_ hook: (@Sendable () async -> Void)?) {
        beforeUsabilityCheckHook = hook
    }

    func invalidationEpoch(for key: ACPSessionKey) -> ACPInvalidationEpoch {
        let accountEpoch = key.accountID.map { accountInvalidationEpoch[$0] ?? 0 } ?? 0
        return ACPInvalidationEpoch(
            global: globalInvalidationEpoch, account: accountEpoch, conversation: conversationEpochs[key] ?? 0
        )
    }

    func consumeFreshSession(_ session: ACPSession) -> Bool {
        freshSessions.remove(session) != nil
    }

    func invalidateIfMatching(_ session: ACPSession, for key: ACPSessionKey) async {
        guard cachedSessions[key] == session else { return }
        cachedSessions.removeValue(forKey: key)
        freshSessions.remove(session)
        await session.end()
    }

    func invalidateConversation(accountID: String, partitionKey: String) async {
        let keys = recentKeys.filter { $0.accountID == accountID && $0.partitionKey == partitionKey }
        var removed: [ACPSession] = []
        for key in keys {
            if users > 0 { conversationEpochs[key, default: 0] &+= 1 }
            inFlightInitializations.removeValue(forKey: key)?.task.cancel()
            if let session = cachedSessions.removeValue(forKey: key) { removed.append(session) }
        }
        freshSessions.subtract(removed)
        for session in removed {
            await session.end()
        }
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
            if let session = cachedSessions.removeValue(forKey: key) {
                freshSessions.remove(session)
                await session.end()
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
        freshSessions.removeAll()
        for session in allSessions {
            await session.end()
        }
    }

    /// One-shot answers and setup probes have no mail access and are never cached or shared.
    func createEphemeralSession(probe: ACPMCPServerSpec? = nil) async throws -> ACPSession {
        let capturedGlobalEpoch = globalInvalidationEpoch
        let session = try await openSession(accountID: nil, probe: probe)
        if globalInvalidationEpoch != capturedGlobalEpoch || Task.isCancelled {
            await session.end()
            throw ACPError.sessionNotInitialized
        }
        return session
    }

    func ensureSession(for key: ACPSessionKey, expectedEpoch: ACPInvalidationEpoch) async throws -> ACPSession {
        guard invalidationEpoch(for: key) == expectedEpoch else {
            throw ACPError.sessionNotInitialized
        }
        if let cached = cachedSessions[key] {
            if let hook = beforeUsabilityCheckHook {
                await hook()
            }
            let usable = await cached.client.isSessionUsable(cached.id)
            // Reject epoch changes immediately if invalidation occurred while suspended on usability check;
            // never fall through and initialize a fresh session for an obsolete turn.
            guard invalidationEpoch(for: key) == expectedEpoch else {
                throw ACPError.sessionNotInitialized
            }
            if usable {
                return cached
            }
            await invalidateIfMatching(cached, for: key)
        }
        guard invalidationEpoch(for: key) == expectedEpoch else {
            throw ACPError.sessionNotInitialized
        }
        if let inFlight = inFlightInitializations[key] {
            guard inFlight.capturedEpoch == expectedEpoch else {
                throw ACPError.sessionNotInitialized
            }
            let session = try await inFlight.task.value
            guard invalidationEpoch(for: key) == expectedEpoch, !Task.isCancelled else {
                await session.end()
                throw ACPError.sessionNotInitialized
            }
            if cachedSessions[key] == nil {
                cachedSessions[key] = session
                freshSessions.insert(session)
            }
            return session
        }

        nextInitGeneration &+= 1
        let initGeneration = nextInitGeneration
        let task = Task { try await openSession(accountID: key.accountID, mailScope: key.mailScope) }
        // Register ownership synchronously BEFORE any suspension so concurrent invalidation
        // always observes and cancels this initialization task.
        inFlightInitializations[key] = InFlightInitialization(
            generation: initGeneration,
            capturedEpoch: expectedEpoch,
            task: task
        )

        do {
            let session = try await task.value
            if inFlightInitializations[key]?.generation == initGeneration {
                inFlightInitializations.removeValue(forKey: key)
            }
            // Reject obsolete completions if global or per-account consent was invalidated mid-flight.
            guard invalidationEpoch(for: key) == expectedEpoch, !Task.isCancelled else {
                await session.end()
                throw ACPError.sessionNotInitialized
            }
            cachedSessions[key] = session
            freshSessions.insert(session)
            return session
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
