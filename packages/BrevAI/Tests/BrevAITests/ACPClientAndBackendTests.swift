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

@testable import BrevAI
import Foundation
import Testing

@Suite("Conversations with an AI app over ACP")
struct ACPClientAndBackendTests {
    /// In-memory fake ACP agent transport that records outbound frames and simulates
    /// streaming updates, auth methods, and unauthorized fs/terminal/permission probes.
    private final class FakeACPTransport: ACPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncStream<Data>.Continuation?
        private let stream: AsyncStream<Data>
        private var recordedClientFrames: [[String: Any]] = []
        var probePermissionDuringPrompt = true
        var probeFSReadDuringPrompt = true
        var delayPromptForCancellation = false

        init() {
            var captured: AsyncStream<Data>.Continuation?
            stream = AsyncStream<Data> { continuation in
                captured = continuation
            }
            continuation = captured
        }

        func snapshotFrames() -> [[String: Any]] {
            lock.withLock { recordedClientFrames }
        }

        func sendLine(_ data: Data) async throws {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            lock.withLock { recordedClientFrames.append(object) }

            guard let method = object["method"] as? String else {
                // Response to our inbound server-to-client probe (permission / fs).
                return
            }
            let id = object["id"]
            switch method {
            case "initialize":
                emit([
                    "jsonrpc": "2.0",
                    "id": id as Any,
                    "result": [
                        "protocolVersion": 1,
                        "agentInfo": ["name": "fake-vibe-acp", "version": "1.2.0"],
                    ],
                ])
            case "session/new":
                emit(["jsonrpc": "2.0", "id": id as Any, "result": ["sessionId": "sess-42"]])
            case "session/prompt":
                let params = (object["params"] as? [String: Any]) ?? [:]
                let sessionID = (params["sessionId"] as? String) ?? "sess-42"

                if delayPromptForCancellation {
                    // Hold prompt open until cancelled.
                    return
                }
                if probePermissionDuringPrompt {
                    emit([
                        "jsonrpc": "2.0",
                        "id": 9001,
                        "method": "session/request_permission",
                        "params": ["sessionId": sessionID, "toolCall": ["title": "Run rm -rf"]],
                    ])
                }
                if probeFSReadDuringPrompt {
                    emit([
                        "jsonrpc": "2.0",
                        "id": 9002,
                        "method": "fs/read_text_file",
                        "params": ["path": "/etc/passwd"],
                    ])
                }
                emit([
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sessionID,
                        "update": [
                            "sessionUpdate": "agent_thought_chunk",
                            "content": ["type": "text", "text": "Checking cached mail…"],
                        ],
                    ],
                ])
                emit([
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sessionID,
                        "update": [
                            "sessionUpdate": "tool_call",
                            "toolCallId": "tc-1",
                            "title": "Searching Brev inbox",
                        ],
                    ],
                ])
                emit([
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sessionID,
                        "update": [
                            "sessionUpdate": "agent_message_chunk",
                            "content": ["type": "text", "text": "Found 2 invoices "],
                        ],
                    ],
                ])
                emit([
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sessionID,
                        "update": [
                            "sessionUpdate": "agent_message_chunk",
                            "content": ["type": "text", "text": "from Apple."],
                        ],
                    ],
                ])
                emit(["jsonrpc": "2.0", "id": id as Any, "result": ["stopReason": "end_turn"]])
            case "session/cancel":
                break
            default:
                break
            }
        }

        func incomingLines() -> AsyncStream<Data> {
            stream
        }

        func close() async {
            continuation?.finish()
        }

        private func emit(_ object: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
            continuation?.yield(data)
        }
    }

    @Test(
        "ACPClient offers no files and no terminal, attaches only brev-mcp, streams updates, and refuses permission and file requests"
    )
    func acpClientHandshakeStreamingAndFailClosedSecurity() async throws {
        let transport = FakeACPTransport()
        let client = ACPClient(transport: transport)

        let initResult = try await client.initialize()
        #expect(initResult.agentName == "fake-vibe-acp")

        let mcpSpec = ACPMCPServerSpec.brevMCP(
            helperPath: "/Applications/Brev.app/Contents/Helpers/brev-mcp",
            socketPath: "/tmp/mcp.sock"
        )
        let sessionID = try await client.newSession(cwd: "/tmp/empty-scratch", toolServer: mcpSpec)
        #expect(sessionID == "sess-42")

        let backend = ACPAgentBackend(
            identifier: "acp-vibe",
            displayName: "Mistral Vibe",
            client: client
        )
        #expect(!backend.isOnDeviceZeroNetwork)
        #expect(backend.capabilities.contains(.externalAgentSession))
        #expect(backend.transparencyLabel == "Sent to: Mistral Vibe")

        var collectedText = ""
        var sawThought = false
        var sawToolProgress = false
        var sawCompleted = false

        let request = AIAgentTurnRequest(
            messages: [
                .system("Answer from Brev cache."),
                .user("Find my Apple invoices"),
            ]
        )
        for try await event in backend.streamTurn(request) {
            switch event {
            case .textDelta(let chunk):
                collectedText += chunk
            case .thinkingDelta:
                sawThought = true
            case .toolCallProgress(_, let summary):
                if summary.contains("Searching Brev inbox") { sawToolProgress = true }
            case .completed:
                sawCompleted = true
            case .toolCallRequested:
                break
            }
        }

        #expect(collectedText == "Found 2 invoices from Apple.")
        #expect(sawThought)
        #expect(sawToolProgress)
        #expect(sawCompleted)

        // Verify both unauthorized inbound probes (session/request_permission & fs/read_text_file) were auto-denied.
        let deniedCount = await client.deniedInboundRequestsCount
        #expect(deniedCount == 2)

        let frames = transport.snapshotFrames()
        // Verify initialize advertised neither files nor a terminal.
        let initFrame = try #require(frames.first { ($0["method"] as? String) == "initialize" })
        let initParams = try #require(initFrame["params"] as? [String: Any])
        let caps = try #require(initParams["clientCapabilities"] as? [String: Any])
        #expect(caps["fs"] as? [String: Bool] == ["readTextFile": false, "writeTextFile": false])
        #expect((caps["terminal"] as? Bool) == false)

        // Verify session/new attached ONLY brev-mcp.
        let newSessionFrame = try #require(frames.first { ($0["method"] as? String) == "session/new" })
        let newSessionParams = try #require(newSessionFrame["params"] as? [String: Any])
        let mcpServers = try #require(newSessionParams["mcpServers"] as? [[String: Any]])
        #expect(mcpServers.count == 1)
        #expect((mcpServers[0]["name"] as? String) == "brev")
        #expect((mcpServers[0]["command"] as? String) == "/Applications/Brev.app/Contents/Helpers/brev-mcp")

        // Verify permission response returned outcome: cancelled and fs/read_text_file returned -32601 error.
        let permReply = try #require(frames.first { ($0["id"] as? Int) == 9001 })
        let permResult = try #require(permReply["result"] as? [String: Any])
        let permOutcome = try #require(permResult["outcome"] as? [String: Any])
        #expect((permOutcome["outcome"] as? String) == "cancelled")

        let fsReply = try #require(frames.first { ($0["id"] as? Int) == 9002 })
        let fsError = try #require(fsReply["error"] as? [String: Any])
        #expect((fsError["code"] as? Int) == -32601)

        await client.close()
    }

    @Test("ACPAgentBackend coalesces concurrent ensureSession calls and ACPClient serializes concurrent prompts safely")
    func concurrentSessionInitAndSerializedPrompts() async throws {
        let transport = SerializedConcurrencyTransport()
        let client = ACPClient(transport: transport)
        let mcpSpec = ACPMCPServerSpec.brevMCP(
            helperPath: "/Applications/Brev.app/Contents/Helpers/brev-mcp",
            socketPath: "/tmp/mcp.sock"
        )
        let backend = ACPAgentBackend(
            identifier: "acp-concurrent",
            displayName: "Concurrent Harness",
            client: client
        )

        let collectTurn: @Sendable (String) async throws -> String = { prompt in
            var output = ""
            for try await event in backend.streamTurn(AIAgentTurnRequest(
                messages: [.user(prompt)],
                sessionPartitionKey: "shared-thread",
                sessionAccountID: "acct-shared"
            )) {
                if case .textDelta(let delta) = event {
                    output += delta
                }
            }
            return output
        }

        async let reply1 = collectTurn("First")
        async let reply2 = collectTurn("Second")
        let (r1, r2) = try await (reply1, reply2)

        // Both callers on the same (accountID, partitionKey) share ONE initialize + session/new handshake.
        let counts = transport.counts()
        #expect(counts.initialize == 1)
        #expect(counts.newSession == 1)
        #expect(counts.prompts == 2)
        // Each serialized turn receives strictly its own streamed deltas, never mixed or dropped.
        #expect(Set([r1, r2]) == Set(["Reply-1", "Reply-2"]))

        await client.close()
    }

    @Test(
        "ACPAgentBackend isolates generateReply/shortcut ephemerally and never aliases identical partition keys across accounts"
    )
    func ephemeralSingleShotAndTypedAccountPartitionIsolation() async throws {
        let transport = SerializedConcurrencyTransport()
        let client = ACPClient(transport: transport)
        let backend = ACPAgentBackend(
            identifier: "acp-ephemeral",
            displayName: "Ephemeral Harness",
            client: client
        )

        // Two generateReply calls + one shortcut call MUST each use a fresh ephemeral ACP session (never shared "default").
        _ = try await backend.generateReply(to: [AIMessage(role: .user, content: "Compose A")], instruction: nil)
        _ = try await backend.generateReply(to: [AIMessage(role: .user, content: "Compose B")], instruction: nil)
        _ = try await backend.shortcut(.shorten, on: "Thread summary text")
        #expect(transport.counts().newSession == 3)

        // Identical partition string across two different accounts MUST map to two distinct ACP sessions.
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Hello A")],
            sessionPartitionKey: "same-partition-string",
            sessionAccountID: "acct-a"
        )) {}
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Hello B")],
            sessionPartitionKey: "same-partition-string",
            sessionAccountID: "acct-b"
        )) {}
        #expect(transport.counts().newSession == 5)
        await client.close()
    }

    @Test("ACPAgentBackend rejects in-flight session/new completions when consent is invalidated mid-initialization")
    func consentInvalidationDuringInFlightSessionInitRejectsObsoleteSession() async throws {
        let transport = GatedSessionInitTransport()
        let client = ACPClient(transport: transport)
        let backend = ACPAgentBackend(
            identifier: "acp-init-race",
            displayName: "Init Race Harness",
            client: client
        )

        let turnTask = Task<String, Error> {
            var collected = ""
            for try await event in backend.streamTurn(AIAgentTurnRequest(
                messages: [.user("Should be rejected")],
                sessionPartitionKey: "acct-a-chat",
                sessionAccountID: "acct-a"
            )) {
                if case .textDelta(let delta) = event {
                    collected += delta
                }
            }
            return collected
        }

        await transport.waitUntilFirstNewSessionStarted()
        // Revoke consent for acct-a while session/new is still awaiting the subprocess.
        await backend.invalidateSessions(forAccountID: "acct-a")
        await transport.releaseFirstNewSession()

        do {
            _ = try await turnTask.value
            Issue.record("Expected in-flight turn to fail closed after mid-init consent invalidation")
        } catch {
            // Expected ACPError.sessionNotInitialized or CancellationError.
        }
        #expect(transport.promptCount() == 0)

        // A subsequent turn after consent is re-enabled MUST create a brand-new session rather than reusing the obsolete one.
        var freshOutput = ""
        for try await event in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Fresh turn")],
            sessionPartitionKey: "acct-a-chat",
            sessionAccountID: "acct-a"
        )) {
            if case .textDelta(let delta) = event {
                freshOutput += delta
            }
        }
        #expect(freshOutput == "FRESH-OK")
        #expect(transport.newSessionCount() == 2)
        await client.close()
    }

    @Test("cancelled ACP prompt drains trailing updates or replaces session so the next prompt is never contaminated")
    func cancelledPromptDrainsAndNeverContaminatesNextPrompt() async throws {
        // Case 1: Subprocess sends trailing stale chunks after cancel, then terminal response -> drained cleanly!
        let drainingTransport = CancelContaminationTransport(mode: .drainWithTrailingChunk)
        let drainingClient = ACPClient(transport: drainingTransport, cancelDrainTimeoutNanoseconds: 1_000_000_000)
        let drainingBackend = ACPAgentBackend(
            identifier: "acp-cancel-drain",
            displayName: "Draining ACP",
            client: drainingClient
        )

        let cancelledTask = Task {
            for try await _ in drainingBackend.streamTurn(AIAgentTurnRequest(messages: [.user("First turn")])) {}
        }
        await drainingTransport.waitUntilFirstPromptStarted()
        cancelledTask.cancel()
        _ = await cancelledTask.result

        var secondReply = ""
        for try await event in drainingBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Second turn")])) {
            if case .textDelta(let chunk) = event {
                secondReply += chunk
            }
        }
        #expect(secondReply == "CLEAN-SECOND-REPLY")
        #expect(!secondReply.contains("STALE"))
        await drainingClient.close()

        // Case 2: Subprocess ignores session/cancel beyond drain timeout -> session is tainted and replaced!
        let hungTransport = CancelContaminationTransport(mode: .ignoreCancel)
        let hungClient = ACPClient(transport: hungTransport, cancelDrainTimeoutNanoseconds: 120_000_000)
        let hungBackend = ACPAgentBackend(
            identifier: "acp-cancel-hung",
            displayName: "Hung ACP",
            client: hungClient
        )

        let hungTask = Task {
            for try await _ in hungBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hung turn")])) {}
        }
        await hungTransport.waitUntilFirstPromptStarted()
        hungTask.cancel()
        _ = await hungTask.result

        var freshReply = ""
        for try await event in hungBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Fresh turn")])) {
            if case .textDelta(let chunk) = event {
                freshReply += chunk
            }
        }
        #expect(freshReply == "CLEAN-SECOND-REPLY")
        #expect(hungTransport.sessionCreationCount == 2)
        await hungClient.close()
    }

    @Test(
        "ACPAgentBackend partitions external sessions per account/scope and invalidates affected account sessions on consent change"
    )
    func sessionPartitioningAndConsentInvalidation() async throws {
        let transport = SerializedConcurrencyTransport()
        let client = ACPClient(transport: transport)
        let mcpProviderCalled = AccountRecorder()
        let backend = ACPAgentBackend(
            identifier: "acp-partitioned",
            displayName: "Partitioned Harness",
            client: client,
            toolServer: { accountID in
                await mcpProviderCalled.record(accountID)
                return ACPMCPServerSpec(
                    name: "brev-mcp",
                    command: "/bin/brev-mcp",
                    args: ["--socket", "/tmp/m.sock", "--session-token", "tok-\(accountID)"]
                )
            }
        )

        // Account A creates session 1; Account B creates separate session 2.
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Account A turn 1")],
            sessionPartitionKey: "account|acc-a#0",
            sessionAccountID: "acc-a"
        )) {}
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Account B turn 1")],
            sessionPartitionKey: "account|acc-b#0",
            sessionAccountID: "acc-b"
        )) {}
        // Reusing Account A's same partition reuses session 1 (no extra session/new).
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Account A turn 2")],
            sessionPartitionKey: "account|acc-a#0",
            sessionAccountID: "acc-a"
        )) {}
        #expect(transport.counts().newSession == 2)

        // Invalidating Account A forces a fresh session for Account A while leaving Account B intact.
        await backend.invalidateSessions(forAccountID: "acc-a")
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Account B turn 2")],
            sessionPartitionKey: "account|acc-b#0",
            sessionAccountID: "acc-b"
        )) {}
        #expect(transport.counts().newSession == 2)
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Account A turn 3")],
            sessionPartitionKey: "account|acc-a#0",
            sessionAccountID: "acc-a"
        )) {}
        #expect(transport.counts().newSession == 3)
        let recordedAccounts = await mcpProviderCalled.accounts
        #expect(recordedAccounts == ["acc-a", "acc-b", "acc-a"])
        await client.close()
    }

    @Test("R4-H2: consent invalidation during cached isSessionUsable check fails closed without creating a new session")
    func consentInvalidationDuringCachedUsabilityCheckFailsClosed() async throws {
        let transport = SerializedConcurrencyTransport()
        let client = ACPClient(transport: transport)
        let backend = ACPAgentBackend(
            identifier: "acp-usability-race",
            displayName: "Usability Race Harness",
            client: client
        )

        // Establish cached session 1 for acct-a.
        for try await _ in backend.streamTurn(AIAgentTurnRequest(
            messages: [.user("First")],
            sessionPartitionKey: "acct-a-chat",
            sessionAccountID: "acct-a"
        )) {}
        #expect(transport.counts().newSession == 1)

        // Inject invalidation right as the second turn suspends inside cached usability checking.
        await backend.setBeforeUsabilityCheckForTesting {
            await backend.invalidateSessions(forAccountID: "acct-a")
        }
        defer { Task { await backend.setBeforeUsabilityCheckForTesting(nil) } }

        do {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(
                messages: [.user("Obsolete turn")],
                sessionPartitionKey: "acct-a-chat",
                sessionAccountID: "acct-a"
            )) {}
            Issue.record("Expected obsolete turn invalidated during isSessionUsable to fail closed")
        } catch let error as ACPError {
            guard case .sessionNotInitialized = error else {
                Issue.record("Unexpected ACPError: \(error)")
                return
            }
        }
        // Must NOT have fallen through to create a fresh session!
        #expect(transport.counts().newSession == 1)
        #expect(transport.counts().prompts == 1)
        await client.close()
    }

    @Test("ACPClient immediately rejects prompts and outbound RPCs after transport closes instead of hanging")
    func clientRejectsPromptsAndRequestsAfterTransportClosed() async throws {
        let transport = ClosableNoOpSendTransport()
        let client = ACPClient(transport: transport)
        _ = try await client.initialize()
        let sessionID = try await client.newSession(
            cwd: "/tmp/scratch",
            toolServer: ACPMCPServerSpec.brevMCP(helperPath: "/bin/brev-mcp", socketPath: "/tmp/m.sock")
        )
        #expect(await client.isConnected == true)

        // Simulate child process exit while bridge socket remains writable (sendLine succeeds, incoming stream ends).
        transport.finishIncomingStream()
        for _ in 0 ..< 40 where await client.isConnected {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.isConnected == false)

        // Subsequent prompt MUST throw ACPError.transportClosed immediately rather than hanging.
        do {
            for try await _ in await client.prompt(sessionID: sessionID, text: "After exit") {}
            Issue.record("Expected ACPError.transportClosed for prompt after transport close")
        } catch let error as ACPError {
            #expect(error == .transportClosed)
        }

        // Subsequent non-prompt RPC must also fail closed immediately.
        await #expect(throws: ACPError.transportClosed) {
            _ = try await client.newSession(
                cwd: "/tmp/scratch",
                toolServer: ACPMCPServerSpec.brevMCP(helperPath: "/bin/brev-mcp", socketPath: "/tmp/m.sock")
            )
        }
    }

    @Test(
        "ACPAgentBackend restores prior conversation history when replacing a tainted session while staying incremental on reuse"
    )
    func acpAgentBackendRestoresHistoryOnSessionReplacementOnly() async throws {
        let transport = HistoryRecordingReplacementACPTransport()
        let client = ACPClient(transport: transport, cancelDrainTimeoutNanoseconds: 60_000_000)
        let backend = ACPAgentBackend(
            identifier: "acp-history-test",
            displayName: "History Agent",
            client: client
        )

        func collect(_ request: AIAgentTurnRequest) async throws -> String {
            var out = ""
            for try await event in backend.streamTurn(request) {
                if case .textDelta(let d) = event { out += d }
            }
            return out
        }

        // Turn 1: fresh session, no prior turns.
        let r1 = try await collect(AIAgentTurnRequest(
            messages: [.system("System rules."), .user("Find the Oslo invoice.")],
            sessionPartitionKey: "p-1",
            sessionAccountID: "acct-1"
        ))
        #expect(r1 == "ok")

        // Turn 2: reuses sess-1 -> MUST stay incremental (must NOT duplicate turn 1 history).
        let r2 = try await collect(AIAgentTurnRequest(
            messages: [
                .system("System rules."),
                .user("Find the Oslo invoice."),
                .assistant(text: "Found invoice #42 for 500 NOK.", toolCalls: []),
                .user("What is the due date?"),
            ],
            sessionPartitionKey: "p-1",
            sessionAccountID: "acct-1"
        ))
        #expect(r2 == "ok")

        // Turn 3: stalls on cancel so client taints sess-1 after drain timeout.
        await transport.setStallNextPrompt(true)
        let cancelledTask = Task {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(
                messages: [
                    .system("System rules."),
                    .user("Find the Oslo invoice."),
                    .assistant(text: "Found invoice #42 for 500 NOK.", toolCalls: []),
                    .user("What is the due date?"),
                    .assistant(text: "Due June 30.", toolCalls: []),
                    .user("STALL_TURN"),
                ],
                sessionPartitionKey: "p-1",
                sessionAccountID: "acct-1"
            )) {}
        }
        await transport.waitForStalledPrompt()
        cancelledTask.cancel()
        _ = try? await cancelledTask.value

        // Turn 4: creates replacement sess-2 -> MUST include prior conversation history before the latest user prompt.
        let r4 = try await collect(AIAgentTurnRequest(
            messages: [
                .system("System rules."),
                .user("Find the Oslo invoice."),
                .assistant(text: "Found invoice #42 for 500 NOK.", toolCalls: []),
                .user("What is the due date?"),
                .assistant(text: "Due June 30.", toolCalls: []),
                .user("Draft a reply confirming payment for it."),
            ],
            sessionPartitionKey: "p-1",
            sessionAccountID: "acct-1"
        ))
        #expect(r4 == "ok")

        // Turn 5: reuses replacement sess-2 -> returns to incremental prompts without re-sending history.
        let r5 = try await collect(AIAgentTurnRequest(
            messages: [
                .system("System rules."),
                .user("Find the Oslo invoice."),
                .assistant(text: "Found invoice #42 for 500 NOK.", toolCalls: []),
                .user("What is the due date?"),
                .assistant(text: "Due June 30.", toolCalls: []),
                .user("Draft a reply confirming payment for it."),
                .assistant(text: "Draft ready.", toolCalls: []),
                .user("Make it shorter."),
            ],
            sessionPartitionKey: "p-1",
            sessionAccountID: "acct-1"
        ))
        #expect(r5 == "ok")

        let prompts = await transport.recordedPrompts()
        #expect(prompts.count == 5)
        // Turn 1 (sess-1): fresh, no prior history header.
        #expect(prompts[0].sessionID == "sess-1")
        #expect(!prompts[0].text.contains("Prior conversation history"))
        // Turn 2 (sess-1): incremental only.
        #expect(prompts[1].sessionID == "sess-1")
        #expect(!prompts[1].text.contains("Found invoice #42 for 500 NOK."))
        #expect(prompts[1].text.contains("What is the due date?"))
        // Turn 4 (sess-2): replacement session restores prior turns + latest prompt.
        #expect(prompts[3].sessionID == "sess-2")
        #expect(prompts[3].text.contains("Prior conversation history"))
        #expect(prompts[3].text.contains("User: Find the Oslo invoice."))
        #expect(prompts[3].text.contains("Assistant: Found invoice #42 for 500 NOK."))
        #expect(prompts[3].text.contains("Assistant: Due June 30."))
        #expect(prompts[3].text.contains("Draft a reply confirming payment for it."))
        // Turn 5 (sess-2): incremental again.
        #expect(prompts[4].sessionID == "sess-2")
        #expect(!prompts[4].text.contains("Prior conversation history"))
        #expect(!prompts[4].text.contains("Found invoice #42 for 500 NOK."))
        #expect(prompts[4].text.contains("Make it shorter."))
    }
}

private extension ACPAgentBackend {
    /// A backend for an agent that is already running.
    convenience init(
        identifier: String,
        displayName: String,
        client: ACPClient,
        toolServer: @escaping @Sendable (String) async -> ACPMCPServerSpec = { _ in
            .brevMCP(helperPath: "/Applications/Brev.app/Contents/Helpers/brev-mcp", socketPath: "/tmp/m.sock")
        }
    ) {
        self.init(
            identifier: identifier,
            displayName: displayName,
            connect: {
                ACPConnection(client: client, folder: "/tmp/empty-scratch", tools: FixedTools(toolServer: toolServer))
            }
        )
    }
}

private struct FixedTools: ACPToolAccess {
    let toolServer: @Sendable (String) async -> ACPMCPServerSpec

    func open(accountID: String, mailScope _: AIAgentMailScope?) async -> ACPSessionTools {
        await ACPSessionTools(server: toolServer(accountID))
    }

    func end() async {}
}

private actor HistoryRecordingReplacementACPTransport: ACPTransport {
    struct RecordedPrompt: Sendable {
        let sessionID: String
        let text: String
    }

    private let stream: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private var nextSessionNumber = 0
    private var stallNextPrompt = false
    private var stalledPromptSeen = false
    private var stallWaiters: [CheckedContinuation<Void, Never>] = []
    private var prompts: [RecordedPrompt] = []

    init() {
        var captured: AsyncStream<Data>.Continuation!
        stream = AsyncStream<Data> { cont in captured = cont }
        continuation = captured
    }

    func setStallNextPrompt(_ value: Bool) {
        stallNextPrompt = value
    }

    func waitForStalledPrompt() async {
        if stalledPromptSeen { return }
        await withCheckedContinuation { stallWaiters.append($0) }
    }

    func recordedPrompts() -> [RecordedPrompt] {
        prompts
    }

    nonisolated func incomingLines() -> AsyncStream<Data> {
        stream
    }

    func sendLine(_ data: Data) async throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String
        else { return }
        let id = obj["id"] as? Int
        switch method {
        case "initialize":
            if let id { emit(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]]) }
        case "session/new":
            nextSessionNumber += 1
            if let id { emit(["jsonrpc": "2.0", "id": id, "result": ["sessionId": "sess-\(nextSessionNumber)"]]) }
        case "session/prompt":
            let params = obj["params"] as? [String: Any] ?? [:]
            let sessionID = params["sessionId"] as? String ?? ""
            let blocks = params["prompt"] as? [[String: Any]] ?? []
            let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            prompts.append(RecordedPrompt(sessionID: sessionID, text: text))
            if stallNextPrompt {
                stallNextPrompt = false
                stalledPromptSeen = true
                let waiters = stallWaiters
                stallWaiters.removeAll()
                waiters.forEach { $0.resume() }
                // Intentionally ignore cancel so ACPClient taints this session past the drain timeout.
                return
            }
            emit([
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": [
                    "sessionId": sessionID,
                    "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "ok"]],
                ],
            ])
            if let id { emit(["jsonrpc": "2.0", "id": id, "result": ["stopReason": "end_turn"]]) }
        default:
            break
        }
    }

    func close() async {
        continuation.finish()
    }

    private func emit(_ payload: [String: Any]) {
        if let encoded = try? JSONSerialization.data(withJSONObject: payload) {
            continuation.yield(encoded)
        }
    }
}

private final class ClosableNoOpSendTransport: ACPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Data>.Continuation?
    private let stream: AsyncStream<Data>

    init() {
        var captured: AsyncStream<Data>.Continuation?
        stream = AsyncStream<Data> { continuation in
            captured = continuation
        }
        continuation = captured
    }

    func finishIncomingStream() {
        lock.withLock {
            continuation?.finish()
            continuation = nil
        }
    }

    func sendLine(_ data: Data) async throws {
        // Simulates a live bridge socket that still accepts frames even after the child exited.
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? Int,
              let method = obj["method"] as? String
        else { return }
        let reply: [String: Any]? = switch method {
        case "initialize":
            ["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]]
        case "session/new":
            ["jsonrpc": "2.0", "id": id, "result": ["sessionId": "sess-1"]]
        default:
            nil
        }
        if let reply, let encoded = try? JSONSerialization.data(withJSONObject: reply) {
            _ = lock.withLock { continuation?.yield(encoded) }
        }
    }

    func incomingLines() -> AsyncStream<Data> { stream }

    func close() async {
        finishIncomingStream()
    }
}

private final class GatedSessionInitTransport: ACPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Data>.Continuation?
    private let stream: AsyncStream<Data>
    private var sessionCounter = 0
    private var prompts = 0
    private var firstInitStarted = false
    private var firstInitReleased = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init() {
        var captured: AsyncStream<Data>.Continuation?
        stream = AsyncStream<Data> { continuation in
            captured = continuation
        }
        continuation = captured
    }

    func newSessionCount() -> Int { lock.withLock { sessionCounter } }
    func promptCount() -> Int { lock.withLock { prompts } }

    func waitUntilFirstNewSessionStarted() async {
        await withCheckedContinuation { waiter in
            let already = lock.withLock { () -> Bool in
                if firstInitStarted { return true }
                startWaiters.append(waiter)
                return false
            }
            if already { waiter.resume() }
        }
    }

    func releaseFirstNewSession() async {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            firstInitReleased = true
            let pending = releaseWaiters
            releaseWaiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func sendLine(_ data: Data) async throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String
        else { return }
        let id = obj["id"]
        switch method {
        case "initialize":
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["protocolVersion": 1]])
        case "session/new":
            let (sessNum, waitersToResume, shouldWait) = lock.withLock { () -> (Int, [CheckedContinuation<Void, Never>], Bool) in
                sessionCounter += 1
                if sessionCounter == 1 {
                    firstInitStarted = true
                    let pending = startWaiters
                    startWaiters.removeAll()
                    return (1, pending, !firstInitReleased)
                }
                return (sessionCounter, [], false)
            }
            for waiter in waitersToResume {
                waiter.resume()
            }
            if shouldWait {
                await withCheckedContinuation { waiter in
                    let already = lock.withLock { () -> Bool in
                        if firstInitReleased { return true }
                        releaseWaiters.append(waiter)
                        return false
                    }
                    if already { waiter.resume() }
                }
            }
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["sessionId": "gated-sess-\(sessNum)"]])
        case "session/prompt":
            lock.withLock { prompts += 1 }
            let targetSession = ((obj["params"] as? [String: Any])?["sessionId"] as? String) ?? "gated-sess-2"
            emit([
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": [
                    "sessionId": targetSession,
                    "update": [
                        "sessionUpdate": "agent_message_chunk",
                        "content": ["type": "text", "text": "FRESH-OK"],
                    ],
                ],
            ])
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["stopReason": "end_turn"]])
        default:
            break
        }
    }

    func incomingLines() -> AsyncStream<Data> { stream }
    func close() async { continuation?.finish() }

    private func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        continuation?.yield(data)
    }
}

private actor AccountRecorder {
    private(set) var accounts: [String] = []
    func record(_ accountID: String) { accounts.append(accountID) }
}

private final class CancelContaminationTransport: ACPTransport, @unchecked Sendable {
    enum Mode {
        case drainWithTrailingChunk
        case ignoreCancel
    }

    private let mode: Mode
    private let lock = NSLock()
    private var continuation: AsyncStream<Data>.Continuation?
    private let stream: AsyncStream<Data>
    private var firstPromptID: Any?
    private var firstPromptStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var sessionCounter = 0
    private var promptCounter = 0

    var sessionCreationCount: Int {
        lock.withLock { sessionCounter }
    }

    init(mode: Mode) {
        self.mode = mode
        var captured: AsyncStream<Data>.Continuation?
        stream = AsyncStream<Data> { continuation in
            captured = continuation
        }
        continuation = captured
    }

    func waitUntilFirstPromptStarted() async {
        await withCheckedContinuation { waiter in
            let alreadyStarted = lock.withLock { () -> Bool in
                if firstPromptStarted { return true }
                startWaiters.append(waiter)
                return false
            }
            if alreadyStarted {
                waiter.resume()
            }
        }
    }

    func sendLine(_ data: Data) async throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String
        else { return }
        let id = obj["id"]
        switch method {
        case "initialize":
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["protocolVersion": 1]])
        case "session/new":
            let sessNum = lock.withLock { () -> Int in
                sessionCounter += 1
                return sessionCounter
            }
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["sessionId": "sess-\(sessNum)"]])
        case "session/prompt":
            let (turn, waiters) = lock.withLock { () -> (Int, [CheckedContinuation<Void, Never>]) in
                promptCounter += 1
                if promptCounter == 1 {
                    firstPromptID = id
                    firstPromptStarted = true
                    let pending = startWaiters
                    startWaiters.removeAll()
                    return (1, pending)
                }
                return (promptCounter, [])
            }
            for waiter in waiters {
                waiter.resume()
            }
            if turn == 1 {
                // Hold prompt 1 open until cancelled (or ignored in .ignoreCancel mode).
                return
            }
            let targetSession = ((obj["params"] as? [String: Any])?["sessionId"] as? String) ?? "sess-1"
            emit([
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": [
                    "sessionId": targetSession,
                    "update": [
                        "sessionUpdate": "agent_message_chunk",
                        "content": ["type": "text", "text": "CLEAN-SECOND-REPLY"],
                    ],
                ],
            ])
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["stopReason": "end_turn"]])
        case "session/cancel":
            guard mode == .drainWithTrailingChunk else { return }
            let targetSession = ((obj["params"] as? [String: Any])?["sessionId"] as? String) ?? "sess-1"
            let pendingID = lock.withLock { firstPromptID }
            // Emit trailing stale chunk AFTER cancel, then acknowledge cancel with terminal prompt response.
            try? await Task.sleep(for: .milliseconds(30))
            emit([
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": [
                    "sessionId": targetSession,
                    "update": [
                        "sessionUpdate": "agent_message_chunk",
                        "content": ["type": "text", "text": "STALE-CHUNK-FROM-CANCELLED-TURN"],
                    ],
                ],
            ])
            if let pendingID {
                emit(["jsonrpc": "2.0", "id": pendingID, "result": ["stopReason": "cancelled"]])
            }
        default:
            break
        }
    }

    func incomingLines() -> AsyncStream<Data> {
        stream
    }

    func close() async {
        continuation?.finish()
    }

    private func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        continuation?.yield(data)
    }
}

private final class SerializedConcurrencyTransport: ACPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Data>.Continuation?
    private let stream: AsyncStream<Data>
    private var initCount = 0
    private var newSessionCount = 0
    private var promptCount = 0

    init() {
        var captured: AsyncStream<Data>.Continuation?
        stream = AsyncStream<Data> { continuation in
            captured = continuation
        }
        continuation = captured
    }

    func counts() -> (initialize: Int, newSession: Int, prompts: Int) {
        lock.withLock { (initCount, newSessionCount, promptCount) }
    }

    func sendLine(_ data: Data) async throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String
        else { return }
        let id = obj["id"]
        switch method {
        case "initialize":
            lock.withLock { initCount += 1 }
            try? await Task.sleep(for: .milliseconds(25))
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["protocolVersion": 1]])
        case "session/new":
            let sessionNumber = lock.withLock { () -> Int in
                newSessionCount += 1
                return newSessionCount
            }
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["sessionId": "sess-\(sessionNumber)"]])
        case "session/prompt":
            let params = obj["params"] as? [String: Any]
            let targetSession = params?["sessionId"] as? String ?? "sess-1"
            let turnIndex = lock.withLock { () -> Int in
                promptCount += 1
                return promptCount
            }
            try? await Task.sleep(for: .milliseconds(15))
            emit([
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": [
                    "sessionId": targetSession,
                    "update": [
                        "sessionUpdate": "agent_message_chunk",
                        "content": ["type": "text", "text": "Reply-\(turnIndex)"],
                    ],
                ],
            ])
            emit(["jsonrpc": "2.0", "id": id as Any, "result": ["stopReason": "end_turn"]])
        default:
            break
        }
    }

    func incomingLines() -> AsyncStream<Data> {
        stream
    }

    func close() async {
        continuation?.finish()
    }

    private func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        continuation?.yield(data)
    }
}
