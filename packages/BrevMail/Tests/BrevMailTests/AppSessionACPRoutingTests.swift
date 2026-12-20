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
import BrevAI
import BrevBackend
@testable import BrevMail
import BrevSettings
import Darwin
import Dispatch
import Foundation
import Testing

@Suite("AppSession ACP Per-Account Routing & Broker Session Isolation")
@MainActor
struct AppSessionACPRoutingTests {
    private actor InMemorySecretStore: AIProviderSecretStore {
        private var keys: [AIProviderID: String] = [:]

        func apiKey(for providerID: AIProviderID) async throws -> String? {
            keys[providerID]
        }

        func setAPIKey(_ apiKey: String, for providerID: AIProviderID) async throws {
            keys[providerID] = apiKey
        }

        func deleteAPIKey(for providerID: AIProviderID) async throws {
            keys.removeValue(forKey: providerID)
        }
    }

    private actor StubTokenStore: TokenStore {
        private var tokens: [String: Token] = [:]

        func token(for accountID: String) async -> Token? {
            tokens[accountID]
        }

        func setToken(_ token: Token, for accountID: String) async throws {
            tokens[accountID] = token
        }

        func clearToken(for accountID: String) async {
            tokens.removeValue(forKey: accountID)
        }
    }

    /// Minimal fake `brev-agent-bridge` peer handling `bridge/detect_agents`, `bridge/spawn`,
    /// `bridge/stop`, and forwarded ACP `initialize` / `session/new` / `session/prompt` frames.
    private final class FakeACPBridgePeer: @unchecked Sendable {
        private let fd: Int32
        private let lock = NSLock()
        private var capturedSessionMCPArgs: [[String]] = []
        private var nextSessionCounter = 0
        private var readerActive = false
        private var shutdownRequested = false
        private var closed = false

        init(socketURL: URL) throws {
            let clientFD = socket(AF_UNIX, SOCK_STREAM, 0)
            guard clientFD >= 0 else {
                throw NSError(domain: "FakeACPBridgePeer", code: Int(errno))
            }
            // Closing the bridge while a test response is in flight must not terminate the runner.
            var noSigPipe: Int32 = 1
            guard setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                let err = errno
                close(clientFD)
                throw NSError(domain: "FakeACPBridgePeer", code: Int(err))
            }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketURL.path.utf8)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0)
                for (index, byte) in pathBytes.enumerated() {
                    raw[index] = byte
                }
            }
            let result = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    connect(clientFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else {
                let err = errno
                close(clientFD)
                throw NSError(domain: "FakeACPBridgePeer", code: Int(err))
            }
            fd = clientFD
            sendJSON([
                "jsonrpc": "2.0",
                "method": "bridge/hello",
                "params": ["bridgeVersion": "1.0.0", "bridgePID": 4242, "protocolVersion": 1],
            ])
            // Run the blocking POSIX read(2) loop on GCD so it never pins threads in Swift's cooperative pool.
            readerActive = true
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                readLoop()
            }
        }

        func snapshotSessionMCPArgs() -> [[String]] {
            lock.withLock { capturedSessionMCPArgs }
        }

        func closePeer() {
            lock.withLock {
                guard !closed else { return }
                if !shutdownRequested {
                    shutdownRequested = true
                    _ = Darwin.shutdown(fd, SHUT_RDWR)
                }
                if !readerActive {
                    Darwin.close(fd)
                    closed = true
                }
            }
        }

        private func readLoop() {
            defer {
                lock.withLock {
                    readerActive = false
                    if shutdownRequested, !closed {
                        Darwin.close(fd)
                        closed = true
                    }
                }
            }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &chunk, chunk.count)
                if count <= 0 { break }
                buffer.append(contentsOf: chunk[0 ..< count])
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.subdata(in: 0 ..< newline)
                    buffer.removeSubrange(0 ... newline)
                    guard !line.isEmpty,
                          let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                    else { continue }
                    handleFrame(frame)
                }
            }
        }

        private func handleFrame(_ frame: [String: Any]) {
            guard let method = frame["method"] as? String else { return }
            let id = frame["id"]
            let params = (frame["params"] as? [String: Any]) ?? [:]
            switch method {
            case "bridge/detect_agents":
                sendJSON([
                    "jsonrpc": "2.0",
                    "id": id as Any,
                    "result": [
                        "agents": [[
                            "id": "opencode",
                            "displayName": "OpenCode",
                            "command": "opencode",
                            "arguments": ["acp"],
                            "resolvedPath": "/opt/homebrew/bin/opencode",
                            "isInstalled": true,
                        ]],
                    ],
                ])
            case "bridge/spawn_agent":
                if (params["command"] as? String) == "broken-cli" {
                    sendJSON([
                        "jsonrpc": "2.0",
                        "id": id as Any,
                        "error": ["code": -32000, "message": "Executable not found on PATH: broken-cli"],
                    ])
                } else {
                    sendJSON([
                        "jsonrpc": "2.0",
                        "id": id as Any,
                        "result": ["cwd": "/tmp/brev-fake-scratch"],
                    ])
                }
            case "bridge/stop_agent":
                sendJSON([
                    "jsonrpc": "2.0",
                    "id": id as Any,
                    "result": ["stopped": true],
                ])
            case "acp/send":
                guard let sessionID = params["sessionID"] as? String,
                      let lineStr = params["line"] as? String,
                      let payloadData = lineStr.data(using: .utf8),
                      let acpObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
                      let acpMethod = acpObj["method"] as? String
                else { return }
                handleACPFrame(bridgeSessionID: sessionID, acpObj: acpObj, method: acpMethod)
            default:
                break
            }
        }

        private func handleACPFrame(bridgeSessionID: String, acpObj: [String: Any], method: String) {
            let acpID = acpObj["id"]
            let params = (acpObj["params"] as? [String: Any]) ?? [:]
            switch method {
            case "initialize":
                emitACP(bridgeSessionID: bridgeSessionID, payload: [
                    "jsonrpc": "2.0",
                    "id": acpID as Any,
                    "result": [
                        "protocolVersion": 1,
                        "agentInfo": ["name": "fake-opencode", "version": "1.0.0"],
                        "authMethods": [],
                    ],
                ])
            case "session/new":
                let mcpServers = (params["mcpServers"] as? [[String: Any]]) ?? []
                let args = (mcpServers.first?["args"] as? [String]) ?? []
                let assignedSessionID: String
                lock.lock()
                capturedSessionMCPArgs.append(args)
                nextSessionCounter += 1
                assignedSessionID = "acp-sess-\(nextSessionCounter)"
                lock.unlock()
                emitACP(bridgeSessionID: bridgeSessionID, payload: [
                    "jsonrpc": "2.0",
                    "id": acpID as Any,
                    "result": ["sessionId": assignedSessionID],
                ])
            case "session/prompt":
                let sid = (params["sessionId"] as? String) ?? "acp-sess-0"
                emitACP(bridgeSessionID: bridgeSessionID, payload: [
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sid,
                        "update": [
                            "sessionUpdate": "agent_message_chunk",
                            "content": ["type": "text", "text": "Reply from \(sid)"],
                        ],
                    ],
                ])
                emitACP(bridgeSessionID: bridgeSessionID, payload: [
                    "jsonrpc": "2.0",
                    "id": acpID as Any,
                    "result": ["stopReason": "end_turn"],
                ])
            default:
                break
            }
        }

        private func emitACP(bridgeSessionID: String, payload: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let text = String(data: data, encoding: .utf8)
            else { return }
            sendJSON([
                "jsonrpc": "2.0",
                "method": "acp/receive",
                "params": ["sessionID": bridgeSessionID, "line": text],
            ])
        }

        private func sendJSON(_ object: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
            data.append(0x0A)
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = write(fd, base, raw.count)
            }
        }
    }

    @Test(
        "M-04 & H-03: per-account ACP participation survives reload, ACP sessions bind scoped MCP tokens, and consent change revokes/invalidates them"
    )
    func perAccountACPRoutingAndBrokerSessionScope() async throws {
        let suiteName = "AppSessionACPRouting-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let socketDir = URL(fileURLWithPath: "/tmp/brev-s6t-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: socketDir) }
        let socketURL = socketDir.appendingPathComponent("ab.sock", isDirectory: false)
        let host = ACPBridgeHost(socketURL: socketURL)

        let secretStore = InMemorySecretStore()
        let hostedProviderID = AIProviderID("hosted-openai")
        let hostedConfig = try #require(AIProviderConfiguration(
            id: hostedProviderID,
            kind: .openAICompatible,
            displayName: "OpenAI Hosted",
            endpointURL: URL(string: "https://ai.example.test/v1")!,
            modelID: "gpt-4.1-mini",
            isEnabled: true,
            isDefault: false,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([hostedConfig])
        try await secretStore.setAPIKey("sk-hosted-test", for: hostedProviderID)

        let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secretStore)

        let accountA = BrevAccount(id: "acct-a", displayName: "Account A", emailAddress: "a@example.org")
        let accountB = BrevAccount(id: "acct-b", displayName: "Account B", emailAddress: "b@example.org")
        let backendA = MockBackend(account: accountA)
        let backendB = MockBackend(account: accountB)

        AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: ["acct-a", "acct-b"],
            allowCalendarAndTasksRead: false,
            allowAgentMemoryRead: false
        ).save(to: defaults)

        let session = AppSession(
            backend: backendA,
            accountStore: InMemoryAccountStore(accounts: [accountA], current: accountA),
            tokenStore: StubTokenStore(),
            loginCoordinator: {
                AppSession.LoginResult(backend: backendB, account: accountB)
            },
            aiProviderBackendResolver: resolver,
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
            aiSettingsDefaults: defaults
        )
        session.setACPBridgeHostForTesting(host)
        await session.signIn(requestInitialMailboxSelection: false)
        #expect(session.visibleBackends.count == 2)

        // Start bridge listener and connect our fake peer.
        let controller = session.localCLIAgentsController()
        _ = try await controller.setBridgeListenerEnabled(true)
        let peer = try FakeACPBridgePeer(socketURL: socketURL)
        defer {
            peer.closePeer()
            Task { await host.stop() }
        }
        for _ in 0 ..< 40 {
            if await host.isBridgeConnected { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await host.isBridgeConnected)

        // Activate OpenCode ACP -> both acct-a and acct-b participate.
        let preSwitchSnapshot = try await controller.activateHarness("opencode")
        #expect(session.aiBackends["acct-a"]?.identifier == "acp-opencode")
        #expect(session.aiBackends["acct-b"]?.identifier == "acp-opencode")

        // Switch ONLY acct-a to hosted OpenAI -> acct-b remains on ACP.
        await session.selectActiveAIProvider(hostedProviderID, forAccountID: "acct-a")
        #expect(session.aiBackends["acct-a"]?.identifier.contains("hosted-openai") == true)
        #expect(session.aiBackends["acct-b"]?.identifier == "acp-opencode")

        // R4-M5: Editing an unrelated preference from a stale Settings snapshot taken BEFORE the
        // account switch must preserve the freshly persisted per-account exclusion (`participatingAccountIDs`).
        var staleSettings = preSwitchSnapshot.settings
        staleSettings.mistralVibePreferSubscriptionAuth = false
        staleSettings.customCommand = "custom-cli"
        let mergedSnapshot = try await controller.updateSettings(staleSettings)
        #expect(mergedSnapshot.settings.mistralVibePreferSubscriptionAuth == false)
        #expect(mergedSnapshot.settings.customCommand == "custom-cli")
        #expect(mergedSnapshot.settings.participatingAccountIDs == ["acct-b"])

        // M-04: Reloading routes (e.g. after bridge reconnect or restart) must NOT overwrite acct-a back to ACP.
        await session.reloadConfiguredAIBackends()
        #expect(session.aiBackends["acct-a"]?.identifier.contains("hosted-openai") == true)
        #expect(session.aiBackends["acct-b"]?.identifier == "acp-opencode")

        // H-03: Stream a prompt on acct-b via ACP and verify session/new received a scoped --session-token.
        let acpBackend = try #require(session.aiBackends["acct-b"] as? ACPAgentBackend)
        var replyText = ""
        for try await event in acpBackend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Summarize B")],
            sessionPartitionKey: "acct-b::inbox",
            sessionAccountID: "acct-b"
        )) {
            if case .textDelta(let delta) = event {
                replyText += delta
            }
        }
        #expect(replyText == "Reply from acp-sess-1")

        let capturedArgs = peer.snapshotSessionMCPArgs()
        #expect(capturedArgs.count == 1)
        let tokenFlagIdx = try #require(capturedArgs[0].firstIndex(of: "--session-token"))
        let sessionToken = capturedArgs[0][tokenFlagIdx + 1]
        #expect(!sessionToken.isEmpty)

        // Verify the minted broker token restricts list_accounts strictly to acct-b (cannot see acct-a!).
        let broker = try #require(session.localMCPBroker)
        let listPayload = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 1,
            "_brevSessionToken": sessionToken,
            "method": "tools/call",
            "params": ["name": "list_accounts", "arguments": [:]],
        ])
        let listResponseData = try #require(
            await broker.handleJSONRPCData(listPayload, client: MCPClientContext(processName: "brev-mcp-test"))
        )
        let listResponse = try #require(
            JSONSerialization.jsonObject(with: listResponseData) as? [String: Any]
        )
        let listResult = try #require(listResponse["result"] as? [String: Any])
        let listContent = try #require(listResult["content"] as? [[String: Any]])
        let firstItem = try #require(listContent.first)
        let listText = try #require(firstItem["text"] as? String)
        #expect(listText.contains("acct-b"))
        #expect(!listText.contains("acct-a"))

        // H-03: Changing AgentAccessSettings for acct-b revokes its broker token AND invalidates its ACP session.
        AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: ["acct-a"],
            allowCalendarAndTasksRead: false,
            allowAgentMemoryRead: false
        ).save(to: defaults)
        await session.reconcileLocalMCPServerAndSessions()

        // The previously minted session token must now fail closed at the broker (sees zero accounts & rejects folder reads).
        let revokedPayload = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 2,
            "_brevSessionToken": sessionToken,
            "method": "tools/call",
            "params": ["name": "list_accounts", "arguments": [:]],
        ])
        let revokedResponseData = try #require(
            await broker.handleJSONRPCData(revokedPayload, client: MCPClientContext(processName: "brev-mcp-test"))
        )
        let revokedResponse = try #require(
            JSONSerialization.jsonObject(with: revokedResponseData) as? [String: Any]
        )
        let revokedResult = try #require(revokedResponse["result"] as? [String: Any])
        let revokedContent = try #require(revokedResult["content"] as? [[String: Any]])
        let revokedFirst = try #require(revokedContent.first)
        let revokedText = try #require(revokedFirst["text"] as? String)
        #expect(!revokedText.contains("acct-a"))
        #expect(!revokedText.contains("acct-b"))

        let revokedFoldersPayload = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 3,
            "_brevSessionToken": sessionToken,
            "method": "tools/call",
            "params": ["name": "list_folders", "arguments": ["account_id": "acct-b"]],
        ])
        let revokedFoldersData = try #require(
            await broker.handleJSONRPCData(revokedFoldersPayload, client: MCPClientContext(processName: "brev-mcp-test"))
        )
        let revokedFoldersResponse = try #require(
            JSONSerialization.jsonObject(with: revokedFoldersData) as? [String: Any]
        )
        #expect(revokedFoldersResponse["error"] != nil)

        // Re-enabling acct-b and sending another prompt on the same partition must open a brand-new ACP session (acp-sess-2).
        AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: ["acct-a", "acct-b"],
            allowCalendarAndTasksRead: false,
            allowAgentMemoryRead: false
        ).save(to: defaults)
        await session.reconcileLocalMCPServerAndSessions()

        var secondReply = ""
        for try await event in acpBackend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Second prompt")],
            sessionPartitionKey: "acct-b::inbox",
            sessionAccountID: "acct-b"
        )) {
            if case .textDelta(let delta) = event {
                secondReply += delta
            }
        }
        #expect(secondReply == "Reply from acp-sess-2")
        #expect(peer.snapshotSessionMCPArgs().count == 2)
        await host.stop()
    }

    @Test(
        "failed replacement harness spawn preserves existing active ACP routes, and attaching a local server updates account assignments"
    )
    func failedReplacementSpawnPreservesWorkingRoutesAndAttachRoutesAllAccounts() async throws {
        let suiteName = "AppSessionACPFailover-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let socketDir = URL(fileURLWithPath: "/tmp/brev-s6f-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: socketDir) }
        let socketURL = socketDir.appendingPathComponent("ab.sock", isDirectory: false)
        let host = ACPBridgeHost(socketURL: socketURL)

        let secretStore = InMemorySecretStore()
        let hostedProviderID = AIProviderID("hosted-openai")
        let hostedConfig = try #require(AIProviderConfiguration(
            id: hostedProviderID,
            kind: .openAICompatible,
            displayName: "OpenAI Hosted",
            endpointURL: URL(string: "https://ai.example.test/v1")!,
            modelID: "gpt-4.1-mini",
            isEnabled: true,
            isDefault: false,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([hostedConfig])
        try await secretStore.setAPIKey("sk-hosted-test", for: hostedProviderID)

        let accountA = BrevAccount(id: "acct-explicit", displayName: "Explicit", emailAddress: "a@example.org")
        let accountB = BrevAccount(id: "acct-builtin", displayName: "BuiltIn", emailAddress: "b@example.org")
        var initialAssignments = AIProviderAccountAssignments()
        initialAssignments.assign(providerID: hostedProviderID, toAccountID: accountA.id)
        try AIProviderAccountAssignmentStore(defaults: defaults).save(initialAssignments)

        let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secretStore)
        let backendA = MockBackend(account: accountA)
        let backendB = MockBackend(account: accountB)
        let builtInAI = StubBuiltInAIBackend()

        let session = AppSession(
            backend: backendA,
            accountStore: InMemoryAccountStore(accounts: [accountA], current: accountA),
            tokenStore: StubTokenStore(),
            loginCoordinator: {
                AppSession.LoginResult(backend: backendB, account: accountB, aiBackend: builtInAI)
            },
            aiProviderBackendResolver: resolver,
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
            aiSettingsDefaults: defaults
        )
        session.setACPBridgeHostForTesting(host)
        await session.signIn(requestInitialMailboxSelection: false)

        let controller = session.localCLIAgentsController()
        _ = try await controller.setBridgeListenerEnabled(true)
        let peer = try FakeACPBridgePeer(socketURL: socketURL)
        defer {
            peer.closePeer()
            Task { await host.stop() }
        }
        for _ in 0 ..< 40 {
            if await host.isBridgeConnected { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await host.isBridgeConnected)

        // 1. Activate working OpenCode ACP harness.
        _ = try await controller.activateHarness("opencode")
        #expect(session.aiBackends[accountA.id]?.identifier == "acp-opencode")
        #expect(session.aiBackends[accountB.id]?.identifier == "acp-opencode")

        // 2. Configure an unlaunchable custom command and try switching to it -> MUST fail AND keep OpenCode live!
        var brokenSettings = LocalACPAgentSettings.load(from: defaults)
        brokenSettings.customCommand = "broken-cli"
        _ = try await controller.updateSettings(brokenSettings)

        await #expect(throws: Error.self) {
            _ = try await controller.activateHarness("custom")
        }
        #expect(LocalACPAgentSettings.load(from: defaults).activeHarnessID == "opencode")
        #expect(session.aiBackends[accountA.id]?.identifier == "acp-opencode")
        #expect(session.aiBackends[accountB.id]?.identifier == "acp-opencode")

        // Confirm the existing OpenCode ACP client was NOT closed and still serves prompts cleanly.
        let preservedBackend = try #require(session.aiBackends[accountA.id] as? ACPAgentBackend)
        var preservedReply = ""
        for try await event in preservedBackend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Still working?")],
            sessionPartitionKey: "acct-explicit::inbox",
            sessionAccountID: accountA.id
        )) {
            if case .textDelta(let delta) = event {
                preservedReply += delta
            }
        }
        #expect(preservedReply == "Reply from acp-sess-1")

        // 3. Attach a direct loopback server -> MUST route BOTH the explicitly-assigned account
        //    AND the built-in AI account to the newly attached local server (not revert to old providers!).
        let localServer = ACPLocalServerDetection(
            id: "ollama",
            displayName: "Ollama Local",
            baseURL: URL(string: "http://127.0.0.1:11434/v1")!,
            isReachable: true,
            modelCount: 1,
            modelIDs: ["qwen2.5:7b"]
        )
        let message = try await controller.attachLocalServer(localServer)
        #expect(message.contains("Ollama Local"))
        #expect(LocalACPAgentSettings.load(from: defaults).activeHarnessID == nil)
        #expect(session.aiBackends[accountA.id]?.identifier.contains("local-server-ollama") == true)
        #expect(session.aiBackends[accountB.id]?.identifier.contains("local-server-ollama") == true)

        let persistedAssignments = try AIProviderAccountAssignmentStore(defaults: defaults).load()
        #expect(persistedAssignments.providerID(forAccountID: accountA.id) == AIProviderID("local-server-ollama"))
        #expect(persistedAssignments.providerID(forAccountID: accountB.id) == AIProviderID("local-server-ollama"))
        await host.stop()
    }

    @Test("AppSession replaces unused ACP backend when a new bridge connection replaces the previous connection")
    func bridgeReplacementBeforeFirstTurnSpawnsFreshBackend() async throws {
        let suiteName = "AppSessionACPRoutingTests.bridgeReplace.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let account = BrevAccount(id: "acct-bridge-replace", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let backend = MockBackend(account: account)

        let shortDir = URL(fileURLWithPath: "/tmp/brev-acpr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: shortDir) }
        let socketURL = shortDir.appendingPathComponent("ab.sock", isDirectory: false)
        let host = ACPBridgeHost(socketURL: socketURL)
        let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: InMemorySecretStore())

        let session = AppSession(
            backend: backend,
            accountStore: InMemoryAccountStore(accounts: [account], current: account),
            tokenStore: StubTokenStore(),
            loginCoordinator: {
                AppSession.LoginResult(backend: backend, account: account, aiBackend: nil)
            },
            aiProviderBackendResolver: resolver,
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
            aiSettingsDefaults: defaults
        )
        session.setACPBridgeHostForTesting(host)
        await session.reloadConfiguredAIBackends()

        let controller = session.localCLIAgentsController()
        _ = try await controller.setBridgeListenerEnabled(true)
        let peer1 = try FakeACPBridgePeer(socketURL: socketURL)
        var peer2: FakeACPBridgePeer?
        defer {
            peer1.closePeer()
            peer2?.closePeer()
            Task { await host.stop() }
        }
        for _ in 0 ..< 40 {
            if await host.isBridgeConnected { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await host.isBridgeConnected)
        let firstGeneration = try #require(await host.activeBridgeConnectionGeneration)

        // A first connection has no agent to restore. Its callback must leave account routes untouched.
        let beforeConnection = session.aiBackendsGeneration
        await session.acpBridgeConnectionDidChange()
        #expect(session.aiBackendsGeneration == beforeConnection)

        // Activate OpenCode on peer1, and intentionally DO NOT send a chat turn yet
        // (so ACPClient's lazy reader has not started observing stream termination).
        _ = try await controller.activateHarness("opencode")
        let firstBackend = try #require(session.aiBackends[account.id] as? ACPAgentBackend)

        // A delayed callback for the connection already used by activation is also a no-op.
        let afterActivation = session.aiBackendsGeneration
        await session.acpBridgeConnectionDidChange()
        #expect(session.aiBackendsGeneration == afterActivation)
        #expect(session.aiBackends[account.id] as? ACPAgentBackend === firstBackend)

        // Connect a replacement bridge peer directly (without disconnecting peer1 first),
        // simulating a LaunchAgent restart replacing the socket connection.
        peer2 = try FakeACPBridgePeer(socketURL: socketURL)
        for _ in 0 ..< 50 {
            if let gen = await host.activeBridgeConnectionGeneration,
               gen > firstGeneration,
               let current = session.aiBackends[account.id] as? ACPAgentBackend,
               current !== firstBackend {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let secondGeneration = try #require(await host.activeBridgeConnectionGeneration)
        #expect(secondGeneration > firstGeneration)
        let replacementBackend = try #require(session.aiBackends[account.id] as? ACPAgentBackend)
        #expect(replacementBackend !== firstBackend)

        // The very first chat turn MUST succeed over peer2 instead of failing with transportClosed.
        var reply = ""
        for try await event in replacementBackend.streamTurn(AIAgentTurnRequest(
            messages: [.user("Hello after reconnect")],
            sessionPartitionKey: "acct-bridge-replace::inbox",
            sessionAccountID: account.id
        )) {
            if case .textDelta(let delta) = event {
                reply += delta
            }
        }
        #expect(reply == "Reply from acp-sess-1")

        // A full disconnect retires the live route but keeps the user's selection for the next connection.
        peer2?.closePeer()
        for _ in 0 ..< 50 {
            if session.aiBackends[account.id] == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(session.aiBackends[account.id] == nil)
        #expect(LocalACPAgentSettings.load(from: defaults).activeHarnessID == "opencode")

        let reconnectedPeer = try FakeACPBridgePeer(socketURL: socketURL)
        defer { reconnectedPeer.closePeer() }
        for _ in 0 ..< 50 {
            if session.aiBackends[account.id] is ACPAgentBackend { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let restoredBackend = try #require(session.aiBackends[account.id] as? ACPAgentBackend)
        #expect(restoredBackend !== replacementBackend)
        #expect(restoredBackend.identifier == "acp-opencode")
        await host.stop()
    }
}

private actor StubBuiltInAIBackend: AIBackend {
    nonisolated let identifier = "provider-hosted"
    nonisolated let displayName = "Built-in AI"
    nonisolated let transparencyLabel = "Sent to: Built-in AI"

    func generateReply(to _: [AIMessage], instruction _: String?) async throws -> AIResponse {
        AIResponse(text: "Built-in reply")
    }

    func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse {
        AIResponse(text: text)
    }
}
#endif
