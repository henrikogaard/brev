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
}

/// Zero-dependency Agent Client Protocol (ACP) JSON-RPC 2.0 client actor.
///
/// Security invariants:
/// - Always declares `clientCapabilities: { "fs": null, "terminal": false }` in `initialize`.
/// - Auto-denies fail-closed any inbound `session/request_permission`, `fs/*`, or `terminal/*`
///   request from the external agent (mailbox approvals happen strictly inside Brev via `brev-mcp`).
/// - Attaches ONLY Brev's `brev-mcp` server on `session/new`.
public actor ACPClient {
    public static let protocolVersion = 1

    private let transport: any ACPTransport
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
    private var isTransportClosed = false
    private var readerTask: Task<Void, Never>?
    private var initializedResult: ACPInitializeResult?
    /// Count of inbound permission/fs/terminal requests automatically denied fail-closed.
    public private(set) var deniedInboundRequestsCount = 0

    /// Creates an ACP client bound to `transport`.
    public init(
        transport: any ACPTransport,
        cancelDrainTimeoutNanoseconds: UInt64 = 2_000_000_000
    ) {
        self.transport = transport
        self.cancelDrainTimeoutNanoseconds = cancelDrainTimeoutNanoseconds
    }

    /// Returns `true` while the underlying ACP transport has not closed.
    public var isConnected: Bool {
        !isTransportClosed
    }

    /// Marks `sessionID` unusable so future prompts cannot reuse it (e.g. after consent revocation).
    public func invalidateSession(_ sessionID: String) {
        taintedSessionIDs.insert(sessionID)
        if activeSessionID == sessionID {
            activeSessionID = nil
        }
    }

    /// Returns `true` when `sessionID` is still valid and has not been tainted by an unacknowledged cancel timeout.
    public func isSessionUsable(_ sessionID: String) -> Bool {
        !isTransportClosed && !taintedSessionIDs.contains(sessionID)
    }

    deinit {
        readerTask?.cancel()
    }

    /// Starts the background reader loop and sends ACP `initialize` with zero fs/terminal capabilities.
    @discardableResult
    public func initialize(clientName: String = "Brev", clientVersion: String = "0.3.0") async throws -> ACPInitializeResult {
        ensureReaderStarted()
        let params: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "clientCapabilities": [
                "fs": NSNull(),
                "terminal": false,
            ],
            "clientInfo": [
                "name": clientName,
                "version": clientVersion,
            ],
        ]
        let response = try await sendRequest(method: "initialize", params: params)
        let resultDict = (response["result"] as? [String: Any]) ?? [:]
        let version = (resultDict["protocolVersion"] as? Int) ?? Self.protocolVersion
        let agentInfo = resultDict["agentInfo"] as? [String: Any]
        let agentName = agentInfo?["name"] as? String
        let agentVersion = agentInfo?["version"] as? String

        var authMethods: [ACPAuthMethod] = []
        if let rawMethods = resultDict["authMethods"] as? [[String: Any]] {
            for item in rawMethods {
                guard let id = item["id"] as? String,
                      let name = item["name"] as? String
                else { continue }
                authMethods.append(ACPAuthMethod(
                    id: id,
                    name: name,
                    description: item["description"] as? String
                ))
            }
        }
        let parsed = ACPInitializeResult(
            protocolVersion: version,
            agentName: agentName,
            agentVersion: agentVersion,
            authMethods: authMethods
        )
        initializedResult = parsed
        return parsed
    }

    /// Invokes ACP `authenticate` for an advertised `authMethods` entry (e.g., `vibe-setup`).
    public func authenticate(methodID: String) async throws {
        ensureReaderStarted()
        _ = try await sendRequest(method: "authenticate", params: ["methodId": methodID])
    }

    /// Creates a new ACP session constrained to an isolated scratch `cwd` and Brev's `brev-mcp` server only.
    @discardableResult
    public func newSession(
        cwd: String,
        brevMCPServer: ACPMCPServerSpec
    ) async throws -> String {
        ensureReaderStarted()
        let mcpPayload: [[String: Any]] = [[
            "name": brevMCPServer.name,
            "command": brevMCPServer.command,
            "args": brevMCPServer.args,
            "env": [],
        ]]
        let params: [String: Any] = [
            "cwd": cwd,
            "mcpServers": mcpPayload,
        ]
        let response = try await sendRequest(method: "session/new", params: params)
        guard let resultDict = response["result"] as? [String: Any],
              let sessionID = resultDict["sessionId"] as? String,
              !sessionID.isEmpty
        else {
            throw ACPError.invalidJSONRPC("session/new missing sessionId")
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
        AsyncThrowingStream { continuation in
            let runner = Task {
                do {
                    try await self.executePrompt(
                        sessionID: sessionID,
                        text: text,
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
        await transport.close()
        failAllPending(ACPError.transportClosed)
    }

    // MARK: - Private JSON-RPC machinery

    private func acquirePromptTurn() async throws -> UUID {
        try Task.checkCancellation()
        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
        if !isPromptInFlight {
            isPromptInFlight = true
            let token = UUID()
            activePromptToken = token
            return token
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !isTransportClosed else {
                    continuation.resume(throwing: ACPError.transportClosed)
                    return
                }
                promptWaiters.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelPromptWaiter(id: waiterID)
            }
        }
        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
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
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws {
        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
        ensureReaderStarted()
        let token = try await acquirePromptTurn()
        defer { releasePromptTurn(token: token) }

        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
        guard let targetSessionID = sessionID ?? activeSessionID else {
            throw ACPError.sessionNotInitialized
        }
        guard !taintedSessionIDs.contains(targetSessionID) else {
            throw ACPError.sessionNotInitialized
        }
        activePromptSessionID = targetSessionID
        activeStreamContinuation = continuation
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
        do {
            _ = try await sendPromptRequest(id: requestID, params: params)
            continuation.yield(.completed(usage: nil))
        } catch is CancellationError {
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
        }
    }

    private func sendPromptRequest(id: Int, params: [String: Any]) async throws -> [String: Any] {
        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/prompt",
            "params": params,
        ]
        let data = try JSONSerialization.data(withJSONObject: frame)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
                guard !isTransportClosed else {
                    continuation.resume(throwing: ACPError.transportClosed)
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
            await self?.failAllPending(ACPError.transportClosed)
        }
    }

    private func sendRequest(method: String, params: [String: Any]) async throws -> [String: Any] {
        guard !isTransportClosed else {
            throw ACPError.transportClosed
        }
        let id = nextRequestID
        nextRequestID += 1
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        let data = try JSONSerialization.data(withJSONObject: frame)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
                guard !isTransportClosed else {
                    continuation.resume(throwing: ACPError.transportClosed)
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

    private func failPending(id: Int, error: Error) {
        guard let continuation = pendingResponses.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func failAllPending(_ error: Error) {
        isTransportClosed = true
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
                let code = (errorObj["code"] as? Int) ?? -32000
                let message = (errorObj["message"] as? String) ?? "Unknown ACP error"
                if code == -32001 || message.lowercased().contains("auth"),
                   let methods = initializedResult?.authMethods, !methods.isEmpty {
                    continuation.resume(throwing: ACPError.authenticationRequired(methods))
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

        // 2. Inbound server-to-client requests (has `id`): FAIL CLOSED on every permission / fs / terminal call.
        if let inboundID = object["id"] {
            await handleInboundServerRequest(id: inboundID, method: method)
            return
        }

        // 3. Inbound notifications (`session/update`).
        if method == "session/update" {
            handleSessionUpdate(params: params)
        }
    }

    private func handleInboundServerRequest(id: Any, method: String) async {
        deniedInboundRequestsCount += 1
        let responseFrame: [String: Any]
        if method == "session/request_permission" {
            // Standard ACP cancelled/denied outcome — Brev never grants arbitrary host/tool permissions via ACP.
            responseFrame = [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "outcome": [
                        "outcome": "cancelled",
                    ],
                ],
            ]
        } else {
            // Explicitly deny fs/*, terminal/*, or any other client callback fail-closed.
            responseFrame = [
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": -32601,
                    "message": "Client capability disabled by Brev security policy: \(method)",
                ],
            ]
        }
        if let data = try? JSONSerialization.data(withJSONObject: responseFrame) {
            try? await transport.sendLine(data)
        }
    }

    private func handleSessionUpdate(params: [String: Any]) {
        if let incomingSessionID = params["sessionId"] as? String,
           let activePromptSessionID,
           incomingSessionID != activePromptSessionID {
            return
        }
        guard let continuation = activeStreamContinuation,
              let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String
        else { return }

        switch kind {
        case "agent_message_chunk":
            if let content = update["content"] as? [String: Any],
               let text = content["text"] as? String, !text.isEmpty {
                continuation.yield(.textDelta(text))
            } else if let text = update["text"] as? String, !text.isEmpty {
                continuation.yield(.textDelta(text))
            }
        case "agent_thought_chunk":
            if let content = update["content"] as? [String: Any],
               let text = content["text"] as? String, !text.isEmpty {
                continuation.yield(.thinkingDelta(text))
            }
        case "tool_call", "tool_call_update":
            let id = (update["toolCallId"] as? String) ?? UUID().uuidString
            let title = (update["title"] as? String)
                ?? (update["kind"] as? String)
                ?? String(localized: "Running tool…", bundle: .module)
            continuation.yield(.toolCallProgress(id: id, summary: title))
        default:
            break
        }
    }
}
