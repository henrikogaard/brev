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

/// Bidirectional newline-delimited JSON-RPC transport for an ACP agent session.
public protocol ACPTransport: Sendable {
    /// Sends one UTF-8 JSON-RPC frame (newline-terminated by the transport if needed).
    func sendLine(_ data: Data) async throws
    /// Stream of inbound JSON-RPC lines emitted by the agent process.
    func incomingLines() -> AsyncStream<Data>
    /// Closes the underlying transport or terminates the spawned child session.
    func close() async
    /// What the agent said when it ended on its own, if anything.
    var lastWords: String? { get async }
}

public extension ACPTransport {
    var lastWords: String? {
        get async { nil }
    }
}

/// Zero-dependency Agent Client Protocol (ACP) JSON-RPC 2.0 client actor.
///
/// Security invariants:
/// - Tells the agent that Brev offers neither files nor a terminal, and refuses `fs/*` and `terminal/*` anyway.
/// - Allows an agent to use Brev's own mail tools and refuses every other permission it asks for
///   (see ``ACPToolPermission``). Changes to mail are approved inside Brev.
/// - Attaches at most one tool server to a session: Brev's.
/// - Starts every session in the most careful mode the agent offers.
public actor ACPClient {
    public static let protocolVersion = 1

    private let transport: any ACPTransport
    private let clientID: String?
    private let requestTimeout: Duration
    private let initializationTimeout: Duration
    private let promptIdleTimeout: Duration
    private var lastPromptProgress = ContinuousClock.now
    private var negotiated: ACPInitializeResult?
    private let cancelDrainTimeoutNanoseconds: UInt64
    private var nextRequestID = 1
    private var pendingResponses: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var drainingCancelledPromptIDs: Set<Int> = []
    private var pendingPromptDrainWaiters: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var isPromptInFlight = false
    private var promptWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var activePromptToken: UUID?
    private var activePromptRequestID: Int?
    private var activePromptSessionID: String?
    private var activeStreamContinuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation?
    private var activeSessionID: String?
    private var taintedSessionIDs: Set<String> = []
    private var transportFailure: ACPError?
    private var isTransportClosed: Bool { transportFailure != nil }
    private var needsSignIn = false
    private var readerTask: Task<Void, Never>?
    private var initialization: Task<ACPInitializeResult, Error>?
    /// What the agent has said about the tool calls of the current prompt, by identifier.
    private var toolCalls: [String: [String: Any]] = [:]
    private var answer = ACPAnswerText()
    /// Count of inbound permission/fs/terminal requests automatically denied fail-closed.
    public private(set) var deniedInboundRequestsCount = 0

    /// Creates an ACP client bound to `transport`.
    /// A separate initialization timeout lets a local runtime load its dependencies
    /// without extending the deadlines for subsequent requests.
    public init(
        transport: any ACPTransport,
        clientID: String? = nil,
        requestTimeout: Duration = .seconds(30),
        initializationTimeout: Duration? = nil,
        promptIdleTimeout: Duration = .seconds(90),
        cancelDrainTimeoutNanoseconds: UInt64 = 2_000_000_000
    ) {
        self.transport = transport
        self.clientID = clientID
        self.requestTimeout = requestTimeout
        self.initializationTimeout = initializationTimeout ?? requestTimeout
        self.promptIdleTimeout = promptIdleTimeout
        self.cancelDrainTimeoutNanoseconds = cancelDrainTimeoutNanoseconds
    }

    /// Returns `true` while the underlying ACP transport has not closed.
    public var isConnected: Bool {
        !isTransportClosed
    }

    /// Some providers only load the user's login at launch. Don't keep a signed-out process warm.
    var canKeepAlive: Bool {
        isConnected && !needsSignIn
    }

    /// Marks `sessionID` unusable so future prompts cannot reuse it (e.g. after consent revocation).
    public func invalidateSession(_ sessionID: String) {
        guard taintedSessionIDs.insert(sessionID).inserted else { return }
        if activeSessionID == sessionID {
            activeSessionID = nil
        }
        guard negotiated?.supportsSessionClose == true, !isTransportClosed else { return }
        // Access has already been revoked locally. Cleanup must never delay switching conversations.
        Task { _ = try? await sendRequest(method: "session/close", params: ["sessionId": sessionID]) }
    }

    /// Returns `true` when `sessionID` is still valid and has not been tainted by an unacknowledged cancel timeout.
    public func isSessionUsable(_ sessionID: String) -> Bool {
        !isTransportClosed && !taintedSessionIDs.contains(sessionID)
    }

    deinit {
        readerTask?.cancel()
    }

    /// Introduces Brev to the agent. Asked once for each connection, however often this is called.
    @discardableResult
    public func initialize(clientName: String = "Brev", clientVersion: String = "0.3.0") async throws -> ACPInitializeResult {
        if let initialization { return try await initialization.value }
        let task = Task { try await sendInitialize(clientName: clientName, clientVersion: clientVersion) }
        initialization = task
        do {
            return try await task.value
        } catch {
            initialization = nil
            throw error
        }
    }

    private func sendInitialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult {
        ensureReaderStarted()
        let response = try await sendRequest(method: "initialize", params: [
            "protocolVersion": Self.protocolVersion,
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false,
            ] as [String: Any],
            "clientInfo": ["name": clientName, "version": clientVersion],
        ])
        guard let result = response["result"] as? [String: Any], let version = result["protocolVersion"] as? Int,
              version == Self.protocolVersion else {
            await close()
            throw ACPError.incompatibleProtocol
        }
        let agent = result["agentInfo"] as? [String: Any]
        let capabilities = result["agentCapabilities"] as? [String: Any]
        let auth = capabilities?["auth"] as? [String: Any]
        let sessions = capabilities?["sessionCapabilities"] as? [String: Any]
        let methods = (result["authMethods"] as? [[String: Any]] ?? []).compactMap { method -> String? in
            guard (method["type"] as? String ?? "agent") == "agent" else { return nil }
            return method["id"] as? String
        }
        let info = ACPInitializeResult(
            protocolVersion: version,
            agentName: agent?["name"] as? String,
            agentVersion: agent?["version"] as? String,
            authenticationMethods: methods,
            supportsAuthenticationStatus: auth?["status"] is [String: Any],
            supportsSessionClose: sessions?["close"] is [String: Any]
        )
        negotiated = info
        if info.supportsAuthenticationStatus {
            let status = try await sendRequest(method: "auth/status", params: [:])
            // "unknown" is normal when credential lookup is still in progress.
            if (status["result"] as? [String: Any])?["state"] as? String == "unauthenticated" {
                await close()
                throw signInError
            }
        }
        return info
    }

    private var signInError: ACPError {
        clientID.map(ACPError.providerSignIn) ?? .signInRequired
    }

    /// Only the catalog's Grok supports this headless reuse of a cached login. Never select an
    /// arbitrary advertised method, start a browser, or execute a command supplied by a provider.
    private func requestSession(_ params: [String: Any]) async throws -> [String: Any] {
        do {
            return try await sendRequest(method: "session/new", params: params)
        } catch ACPError.providerSignIn("grok") where negotiated?.authenticationMethods.contains("cached_token") == true {
            _ = try await sendRequest(method: "authenticate", params: [
                "methodId": "cached_token", "_meta": ["headless": true],
            ])
            needsSignIn = false
            return try await sendRequest(method: "session/new", params: params)
        }
    }

    /// Modes in which an agent asks before it uses a tool, the most careful first.
    private static let askingModes = ["read-only", "ask", "default"]

    /// Creates a session in the agent's empty work folder.
    ///
    /// - Parameters:
    ///   - toolServer: Brev's mail tools, or `nil` for a session without tools.
    ///   - options: Extra options for this kind of agent, as a JSON object.
    @discardableResult
    public func newSession(
        cwd: String,
        toolServer: ACPMCPServerSpec?,
        options: String? = nil
    ) async throws -> String {
        ensureReaderStarted()
        var params: [String: Any] = [
            "cwd": cwd,
            "mcpServers": [toolServer].compactMap { $0 }.map { server -> [String: Any] in
                ["name": server.name, "command": server.command, "args": server.args, "env": [String]()]
            },
        ]
        if let options {
            params["_meta"] = try JSONSerialization.jsonObject(with: Data(options.utf8))
        }
        let response = try await requestSession(params)
        guard let result = response["result"] as? [String: Any],
              let sessionID = result["sessionId"] as? String,
              !sessionID.isEmpty
        else {
            throw ACPError.invalidJSONRPC("session/new missing sessionId")
        }
        // The user may have set the agent to approve its own actions. That must not apply to mail.
        let modes = result["modes"] as? [String: Any]
        let available = (modes?["availableModes"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        if let mode = Self.askingModes.first(where: available.contains), mode != modes?["currentModeId"] as? String {
            do {
                _ = try await sendRequest(method: "session/set_mode", params: ["sessionId": sessionID, "modeId": mode])
            } catch {
                invalidateSession(sessionID)
                throw error
            }
        }
        taintedSessionIDs.remove(sessionID)
        activeSessionID = sessionID
        return sessionID
    }

    /// Sends an ACP `session/prompt` turn and streams `AIStreamEvent` deltas until completion or cancellation.
    ///
    /// Concurrent prompts on the same client are serialized FIFO so streaming updates and cancellation
    /// for one prompt can never overwrite or drop another prompt's stream.
    public nonisolated func prompt(
        sessionID: String? = nil,
        text: String
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        prompt(sessionID: sessionID, text: text, tools: nil, mayReadAttachments: false)
    }

    nonisolated func prompt(
        sessionID: String?, text: String, tools: ACPSessionTools?, mayReadAttachments: Bool
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let runner = Task {
                do {
                    try await self.executePrompt(
                        sessionID: sessionID,
                        text: text,
                        tools: tools,
                        mayReadAttachments: mayReadAttachments,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                runner.cancel()
            }
        }
    }

    /// Sends an ACP `session/cancel` notification for the active session.
    public func cancelActivePrompt(sessionID: String? = nil) async {
        await sendCancelNotification(sessionID: sessionID)
    }

    /// Closes the underlying transport and fails any pending requests.
    public func close() async {
        readerTask?.cancel()
        readerTask = nil
        failAllPending(ACPError.transportClosed)
        await transport.close()
    }

    // MARK: - Private JSON-RPC machinery

    private func acquirePromptTurn() async throws -> UUID {
        try Task.checkCancellation()
        if let transportFailure { throw transportFailure }
        if !isPromptInFlight {
            isPromptInFlight = true
            let token = UUID()
            activePromptToken = token
            return token
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if let transportFailure {
                    continuation.resume(throwing: transportFailure)
                    return
                }
                promptWaiters.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelPromptWaiter(id: waiterID)
            }
        }
        if let transportFailure { throw transportFailure }
        let token = UUID()
        activePromptToken = token
        return token
    }

    private func cancelPromptWaiter(id: UUID) {
        guard let index = promptWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = promptWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func releasePromptTurn(token: UUID) {
        if activePromptToken == token {
            activePromptToken = nil
            activeStreamContinuation = nil
        }
        if !promptWaiters.isEmpty {
            let next = promptWaiters.removeFirst()
            next.continuation.resume(returning: ())
        } else {
            isPromptInFlight = false
        }
    }

    private func executePrompt(
        sessionID: String?,
        text: String,
        tools: ACPSessionTools?,
        mayReadAttachments: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws {
        ensureReaderStarted()
        let token = try await acquirePromptTurn()
        defer { releasePromptTurn(token: token) }

        if let transportFailure { throw transportFailure }
        guard let targetSessionID = sessionID ?? activeSessionID else {
            throw ACPError.sessionNotInitialized
        }
        guard !taintedSessionIDs.contains(targetSessionID) else {
            throw ACPError.sessionNotInitialized
        }
        activePromptSessionID = targetSessionID
        activeStreamContinuation = continuation
        toolCalls = [:]
        answer = ACPAnswerText()
        defer {
            if activePromptToken == token {
                activeStreamContinuation = nil
                activePromptSessionID = nil
            }
        }

        let params: [String: Any] = [
            "sessionId": targetSessionID,
            "prompt": [
                [
                    "type": "text",
                    "text": text,
                ],
            ],
        ]

        // Issue `session/prompt` with cancel-aware draining: if the caller cancels mid-turn,
        // `markPromptCancelled` detaches the stream continuation immediately and wakes this task
        // while keeping `drainingCancelledPromptIDs[id]` tracked. We send `session/cancel` and
        // continue holding the prompt turn until the cancelled RPC's terminal JSON-RPC response
        // arrives (or the drain timeout expires and taints the session for replacement).
        let requestID = nextRequestID
        nextRequestID += 1
        activePromptRequestID = requestID
        defer {
            if activePromptRequestID == requestID {
                activePromptRequestID = nil
            }
        }
        // The permission is for this turn alone. Never enable it while another prompt holds the queue.
        await tools?.allowAttachments(mayReadAttachments)
        do {
            try Task.checkCancellation()
            guard !taintedSessionIDs.contains(targetSessionID) else { throw ACPError.sessionNotInitialized }
            _ = try await sendPromptRequest(id: requestID, params: params)
            await tools?.allowAttachments(false)
            continuation.yield(.completed(usage: nil))
        } catch is CancellationError {
            await tools?.allowAttachments(false)
            if activePromptRequestID == requestID {
                activeStreamContinuation = nil
            }
            await sendCancelNotification(sessionID: targetSessionID)
            let drained = await waitForCancelledPromptDrain(id: requestID)
            if !drained {
                taintedSessionIDs.insert(targetSessionID)
                if activeSessionID == targetSessionID {
                    activeSessionID = nil
                }
            }
            throw CancellationError()
        } catch {
            await tools?.allowAttachments(false)
            throw error
        }
    }

    private func sendPromptRequest(id: Int, params: [String: Any]) async throws -> [String: Any] {
        if let transportFailure { throw transportFailure }
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/prompt",
            "params": params,
        ]
        let data = try JSONSerialization.data(withJSONObject: frame)
        lastPromptProgress = .now
        let timer = watchdog(id: id, method: "session/prompt")
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
                if let transportFailure {
                    continuation.resume(throwing: transportFailure)
                    return
                }
                pendingResponses[id] = continuation
                Task {
                    do {
                        try await transport.sendLine(data)
                    } catch {
                        self.failPending(id: id, error: error)
                    }
                }
            }
        } onCancel: {
            Task {
                await self.markPromptCancelled(id: id)
            }
        }
    }

    private func markPromptCancelled(id: Int) {
        // Validate request ownership before modifying stream state so a delayed cancellation
        // callback after terminal response completion can never detach a successor prompt's stream.
        guard let continuation = pendingResponses.removeValue(forKey: id) else { return }
        if activePromptRequestID == id {
            activeStreamContinuation = nil
        }
        drainingCancelledPromptIDs.insert(id)
        continuation.resume(throwing: CancellationError())
    }

    private func waitForCancelledPromptDrain(id: Int) async -> Bool {
        guard drainingCancelledPromptIDs.contains(id) else {
            return true
        }
        let timeoutNanos = cancelDrainTimeoutNanoseconds
        // Await on an unstructured Task so the caller's already-cancelled task cannot abort the drain.
        return await Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await awaitDrainOrTimeout(id: id, timeoutNanos: timeoutNanos)
        }.value
    }

    private func awaitDrainOrTimeout(id: Int, timeoutNanos: UInt64) async -> Bool {
        guard drainingCancelledPromptIDs.contains(id) else {
            return true
        }
        return await withCheckedContinuation { continuation in
            pendingPromptDrainWaiters[id] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanos)
                await self?.finishDrainTimeout(id: id)
            }
        }
    }

    private func finishDrainTimeout(id: Int) {
        drainingCancelledPromptIDs.remove(id)
        guard let waiter = pendingPromptDrainWaiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: false)
    }

    private func sendCancelNotification(sessionID: String?) async {
        guard !isTransportClosed, let targetSessionID = sessionID ?? activeSessionID else { return }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": targetSessionID],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? await transport.sendLine(data)
        }
    }

    private func ensureReaderStarted() {
        guard !isTransportClosed, readerTask == nil else { return }
        let stream = transport.incomingLines()
        readerTask = Task { [weak self] in
            for await line in stream {
                guard let self else { break }
                await handleIncomingLine(line)
            }
            await self?.transportDidEnd()
        }
    }

    private func sendRequest(method: String, params: [String: Any]) async throws -> [String: Any] {
        if let transportFailure { throw transportFailure }
        let id = nextRequestID
        nextRequestID += 1
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        let data = try JSONSerialization.data(withJSONObject: frame)
        let timer = watchdog(id: id, method: method)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
                if let transportFailure {
                    continuation.resume(throwing: transportFailure)
                    return
                }
                pendingResponses[id] = continuation
                Task {
                    do {
                        try await transport.sendLine(data)
                    } catch {
                        self.failPending(id: id, error: error)
                    }
                }
            }
        } onCancel: {
            Task {
                await self.failPending(id: id, error: CancellationError())
            }
        }
    }

    /// A steady stream may run for minutes. One timer per request checks the last update rather
    /// than allocating a new task for every token. A silent process is discarded so retry starts clean.
    private func watchdog(id: Int, method: String) -> Task<Void, Never> {
        Task {
            let isPrompt = method == "session/prompt"
            let timeout = method == "initialize" ? initializationTimeout : requestTimeout
            var deadline = ContinuousClock.now + (isPrompt ? promptIdleTimeout : timeout)
            while !Task.isCancelled {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard pendingResponses[id] != nil else { return }
                if isPrompt {
                    deadline = lastPromptProgress + promptIdleTimeout
                    if deadline > .now { continue }
                }
                if isPrompt { activeStreamContinuation?.finish(throwing: ACPError.timedOut(method)) }
                failPending(id: id, error: ACPError.timedOut(method))
                if method != "session/close" { await close() }
                return
            }
        }
    }

    private func transportDidEnd() async {
        let lastWords = await transport.lastWords
        guard !isTransportClosed else { return }
        // Some clients exit before returning an ACP error. Offer only Brev's built-in instructions.
        if clientID == "gemini-cli", lastWords == "spawn EPERM", negotiated == nil {
            failAllPending(.geminiLaunchBlocked)
        } else if let lastWords, isAboutSigningIn(lastWords) {
            failAllPending(signInError)
        } else {
            failAllPending(lastWords.map(ACPError.stopped) ?? ACPError.transportClosed)
        }
    }

    private func failPending(id: Int, error: Error) {
        guard let continuation = pendingResponses.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func failAllPending(_ error: ACPError) {
        // The process can exit between any two requests, including before the first question.
        // Preserve the recovery action without retaining arbitrary text from the process.
        transportFailure = error == signInError || error == .geminiLaunchBlocked ? error : .transportClosed
        let pending = pendingResponses
        pendingResponses.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: error)
        }
        drainingCancelledPromptIDs.removeAll()
        let drainWaiters = pendingPromptDrainWaiters
        pendingPromptDrainWaiters.removeAll()
        for (_, waiter) in drainWaiters {
            waiter.resume(returning: false)
        }
        let waiters = promptWaiters
        promptWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: error)
        }
        activeStreamContinuation?.finish(throwing: error)
        activeStreamContinuation = nil
        activePromptToken = nil
        isPromptInFlight = false
    }

    private func handleIncomingLine(_ data: Data) async {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // 1. Response to one of our outbound client requests.
        if object["method"] == nil, let rawID = object["id"] as? Int {
            if drainingCancelledPromptIDs.remove(rawID) != nil {
                pendingPromptDrainWaiters.removeValue(forKey: rawID)?.resume(returning: true)
                return
            }
            guard let continuation = pendingResponses.removeValue(forKey: rawID) else { return }
            if let errorObj = object["error"] as? [String: Any] {
                let code = (errorObj["code"] as? Int) ?? -32603
                let message = (errorObj["message"] as? String) ?? ""
                if code == -32000 || isAboutSigningIn(message) {
                    needsSignIn = true
                    continuation.resume(throwing: signInError)
                } else {
                    continuation.resume(throwing: ACPError.remoteError(code: code, message: message))
                }
            } else {
                continuation.resume(returning: object)
            }
            return
        }

        guard let method = object["method"] as? String else { return }
        let params = (object["params"] as? [String: Any]) ?? [:]

        // 2. Inbound server-to-client requests (has `id`): only Brev's own tools are allowed.
        if let inboundID = object["id"] {
            await handleInboundServerRequest(id: inboundID, method: method, params: params)
            return
        }

        // 3. Inbound notifications (`session/update`).
        if method == "session/update" {
            handleSessionUpdate(params: params)
        }
    }

    private func isAboutSigningIn(_ message: String) -> Bool {
        let text = message.lowercased()
        if clientID == "mistral-vibe", text.contains("vibe-acp --setup") { return true }
        return ["authenticat", "unauthorized", "sign in", "signed in", "log in", "logged in", "login", "auth required"]
            .contains(where: text.contains)
    }

    private func handleInboundServerRequest(id: Any, method: String, params: [String: Any]) async {
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if method == "session/request_permission",
           let activePromptSessionID, params["sessionId"] as? String == activePromptSessionID,
           let option = ACPToolPermission.allowingOption(for: params, known: toolCalls) {
            reply["result"] = ["outcome": ["outcome": "selected", "optionId": option]]
        } else {
            deniedInboundRequestsCount += 1
            if method == "session/request_permission" {
                reply["result"] = ["outcome": ["outcome": "cancelled"]]
            } else {
                // fs/*, terminal/* and anything else an agent may ask of an editor.
                reply["error"] = [
                    "code": -32601,
                    "message": "Client capability disabled by Brev security policy: \(method)",
                ] as [String: Any]
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: reply) {
            try? await transport.sendLine(data)
        }
    }

    private func handleSessionUpdate(params: [String: Any]) {
        if let incomingSessionID = params["sessionId"] as? String,
           let activePromptSessionID,
           incomingSessionID != activePromptSessionID {
            return
        }
        guard let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String
        else { return }
        if ["tool_call", "tool_call_update"].contains(kind), let id = update["toolCallId"] as? String {
            toolCalls[id] = ACPToolPermission.combined(toolCalls[id] ?? [:], with: update)
        }
        guard let continuation = activeStreamContinuation else { return }
        lastPromptProgress = .now

        switch kind {
        case "agent_message_chunk":
            let content = update["content"] as? [String: Any]
            guard let text = (content?["text"] ?? update["text"]) as? String, !text.isEmpty else { return }
            continuation.yield(.textDelta(answer.adding(text, messageID: update["messageId"] as? String)))
        case "agent_thought_chunk":
            if let content = update["content"] as? [String: Any],
               let text = content["text"] as? String, !text.isEmpty {
                continuation.yield(.thinkingDelta(text))
            }
        case "tool_call", "tool_call_update":
            if kind == "tool_call" { answer.pause() }
            let id = (update["toolCallId"] as? String) ?? UUID().uuidString
            let title = (update["title"] as? String)
                ?? (update["kind"] as? String)
                ?? String(localized: "Working…", bundle: .module)
            continuation.yield(.toolCallProgress(id: id, summary: title))
        default:
            break
        }
    }
}
