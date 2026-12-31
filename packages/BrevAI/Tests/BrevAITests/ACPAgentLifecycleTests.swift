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
@testable import BrevAgentKit
#endif
@testable import BrevAI
import Foundation
import Testing

/// An agent that answers from a script and remembers what it was sent.
private final class ScriptedAgent: ACPTransport, @unchecked Sendable {
    struct Script: Sendable {
        /// Modes the agent offers, and the one it starts in.
        var modes: [String] = []
        var mode = ""
        var refusesModes = false
        var newSessionError: String?
        var sessionsBeforeError = 0
        var promptError: String?
        var promptGate: AsyncStream<Void>?
        var errorCode = -32603
        var protocolVersion: Int? = 1
        var authMethods: [[String: String]] = []
        var authState: String?
        var supportsClose = false
        var silentMethod: String?
        var startupDelay: Duration?
        /// The agent ends instead of opening a session.
        var endsEarly = false
        /// The program reads what it is sent and never answers.
        var isSilent = false
        /// What the agent says and asks before it answers a prompt, as JSON. `SESSION` becomes the session.
        var beforeAnswer: [String] = []
        var lastWords: String?
    }

    private let script: Script
    private let stream: AsyncStream<Data>
    private let feed: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var sent: [[String: Any]] = []
    private var closed = false
    private var authenticated = false

    init(_ script: Script = Script()) {
        self.script = script
        (stream, feed) = AsyncStream.makeStream(of: Data.self)
    }

    /// Everything sent to the agent with this method, or answers when `method` is `nil`.
    func frames(_ method: String?) -> [[String: Any]] {
        lock.withLock { sent }.filter { $0["method"] as? String == method }
    }

    func parameters(_ method: String) -> [[String: Any]] {
        frames(method).compactMap { $0["params"] as? [String: Any] }
    }

    var isClosed: Bool { lock.withLock { closed } }
    private var hasAuthenticated: Bool { lock.withLock { authenticated } }
    var lastWords: String? { get async { script.lastWords } }

    /// The program ends on its own.
    func crash() { feed.finish() }

    func incomingLines() -> AsyncStream<Data> { stream }

    func close() async {
        lock.withLock { closed = true }
        feed.finish()
    }

    func sendLine(_ data: Data) async throws {
        guard let frame = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let sessions = lock.withLock {
            sent.append(frame)
            return sent.count(where: { $0["method"] as? String == "session/new" })
        }
        guard !script.isSilent, let id = frame["id"], let method = frame["method"] as? String,
              method != script.silentMethod else { return }
        switch method {
        case "initialize":
            if let delay = script.startupDelay { try await Task.sleep(for: delay) }
            var capabilities: [String: Any] = [:]
            if script.authState != nil { capabilities["auth"] = ["status": [:]] }
            if script.supportsClose { capabilities["sessionCapabilities"] = ["close": [:]] }
            var result: [String: Any] = ["agentCapabilities": capabilities, "authMethods": script.authMethods]
            result["protocolVersion"] = script.protocolVersion
            reply(id, result: result)
        case "auth/status":
            reply(id, result: ["state": script.authState ?? "unknown"])
        case "authenticate":
            lock.withLock { authenticated = true }
            reply(id, result: [:])
        case "session/new" where script.endsEarly:
            crash()
        case "session/new" where script.newSessionError != nil && sessions > script.sessionsBeforeError && !hasAuthenticated:
            reply(id, error: script.newSessionError)
        case "session/new":
            var result: [String: Any] = ["sessionId": "session-\(sessions)"]
            if !script.modes.isEmpty {
                result["modes"] = ["currentModeId": script.mode, "availableModes": script.modes.map { ["id": $0, "name": $0] }]
            }
            reply(id, result: result)
        case "session/set_mode" where script.refusesModes:
            reply(id, error: "No such mode")
        case "session/prompt" where script.promptError != nil:
            reply(id, error: script.promptError)
        case "session/prompt":
            if let gate = script.promptGate {
                for await _ in gate {}
            }
            let session = (frame["params"] as? [String: Any])?["sessionId"] as? String ?? ""
            for line in script.beforeAnswer {
                feed.yield(Data(line.replacingOccurrences(of: "SESSION", with: session).utf8))
            }
            feed.yield(Data(#"""
            {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"\#(session)","update":{\#
            "sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello"}}}}
            """#.utf8))
            reply(id, result: ["stopReason": "end_turn"])
        default:
            reply(id, result: [:])
        }
    }

    private func reply(_ id: Any, result: [String: Any]? = nil, error: String? = nil) {
        var frame: [String: Any] = ["jsonrpc": "2.0", "id": id]
        frame["result"] = result
        frame["error"] = error.map { ["code": script.errorCode, "message": $0] as [String: Any] }
        if let data = try? JSONSerialization.data(withJSONObject: frame) { feed.yield(data) }
    }
}

/// Access to Brev's tools that remembers what happened to it.
private actor RecordingTools: ACPToolAccess {
    private(set) var attachmentsAllowed: [Bool] = []
    private(set) var hasEnded = false
    private(set) var opened: [AIAgentMailScope?] = []
    private(set) var revoked: [AIAgentMailScope?] = []

    func open(accountID: String, mailScope: AIAgentMailScope?) -> ACPSessionTools {
        opened.append(mailScope)
        return ACPSessionTools(
            server: .brevMCP(helperPath: "/h/brev-mcp", socketPath: "/s/mcp.sock", sessionToken: accountID),
            revoke: { await self.revoke(mailScope) }
        ) { await self.setAttachments($0) }
    }

    private func revoke(_ scope: AIAgentMailScope?) { revoked.append(scope) }

    func end() { hasEnded = true }

    private func setAttachments(_ isAllowed: Bool) { attachmentsAllowed.append(isAllowed) }
}

@Suite("What an AI app may do in Brev")
struct ACPToolPermissionTests {
    /// Each of these is how one of the apps asks to use a tool of Brev's.
    @Test("Brev's own tools are allowed, once", arguments: [
        #"{"toolCallId":"1","name":"brev_search_messages","title":"Search","kind":"other"}"#,
        #"{"toolCallId":"1","title":"Search mail","_meta":{"claudeCode":{"toolName":"mcp__brev__search_messages"}}}"#,
        #"{"toolCallId":"1","title":"brev: read_message","kind":"execute","rawInput":{"server":"brev","tool":"read_message","arguments":{}}}"#,
        #"{"toolCallId":"1","name":"call_mcp_tool","rawInput":{"ServerName":"brev","ToolName":"list_accounts","Arguments":{}}}"#,
        #"{"toolCallId":"1","name":"use_tool","rawInput":{"tool_name":"brev__list_folders","tool_input":{}}}"#,
        #"{"toolCallId":"1","title":"mcp__brev__list_tasks"}"#,
        #"{"toolCallId":"1","title":"Calling search_messages from brev","kind":"other","rawInput":{"query":"lunch"},"_meta":{"cognition.ai/toolName":"mcp__brev__search_messages","cognition.ai/eventType":"mcp_tool_call","cognition.ai/inferenceToolName":"mcp_call_tool"}}"#,
        // Some only repeat the identifier of a call they have described before.
        #"{"toolCallId":"described"}"#,
    ])
    func allowsBrevTools(call: String) throws {
        let known = ["described": ["title": "Search", "_meta": ["tool_name": "brev_search_messages"]] as [String: Any]]
        #expect(try ACPToolPermission.allowingOption(for: request(call), known: known) == "yes-once")
    }

    @Test("Everything else is refused, also when it looks like a tool of Brev's", arguments: [
        #"{"toolCallId":"1","title":"Run rm -rf","kind":"execute"}"#,
        #"{"toolCallId":"1","name":"bash","title":"brev: search_messages","rawInput":{"command":"ls"}}"#,
        #"{"toolCallId":"1","title":"brev_search_messages","rawInput":{"command":"ls"}}"#,
        #"{"toolCallId":"1","title":"brev_search_messages","rawInput":{"url":"https://example.test"}}"#,
        #"{"toolCallId":"1","name":"webfetch","rawInput":{"server":"brev","tool":"read_message"}}"#,
        #"{"toolCallId":"1","title":"Search","rawInput":{"server":"linear","tool":"brev_search_messages"}}"#,
        #"{"toolCallId":"1","name":"use_tool","title":"brev_search_messages","rawInput":{"tool_name":"linear__create_issue"}}"#,
        #"{"toolCallId":"1","title":"Calling search_messages from brev","_meta":{"cognition.ai/toolName":"mcp__linear__create_issue"}}"#,
        #"{"toolCallId":"1","title":"brev_search_messages","_meta":{"cognition.ai/toolName":"exec"}}"#,
        #"{"toolCallId":"1","title":"Calling search_messages from brev"}"#,
        #"{"toolCallId":"1","name":"brevity_search","title":"Search"}"#,
        #"{"toolCallId":"1","title":"Read brev_search_messages and then send it"}"#,
        #"{"toolCallId":"1","title":"MCP server requests to open a URL","kind":"fetch"}"#,
        #"{"toolCallId":"never described"}"#,
        #"{}"#,
    ])
    func refusesOthers(call: String) throws {
        #expect(try ACPToolPermission.allowingOption(for: request(call), known: [:]) == nil)
    }

    @Test("What an app adds later doesn't hide which tool it means", arguments: [
        #"{"toolCallId":"1","title":"brev_search_messages","_meta":{"requestId":7}}"#,
        #"{"toolCallId":"1","title":"brev_search_messages","_meta":null,"rawInput":{}}"#,
        #"{"toolCallId":"1","title":"brev_search_messages","name":null}"#,
    ])
    func remembersTool(call: String) throws {
        let asked = try request(call)
        for known in [
            ["name": "exec"], ["_meta": ["tool": ["toolName": "exec"]]],
            ["_meta": ["requestId": 6], "rawInput": ["command": "ls"]],
        ] as [[String: Any]] {
            #expect(ACPToolPermission.allowingOption(for: asked, known: ["1": known]) == nil)
        }
        #expect(ACPToolPermission.allowingOption(for: asked, known: ["1": ["title": "Search"]]) == "yes-once")
    }

    @Test("A question without a way to allow it once is refused")
    func needsAllowOnce() throws {
        let call = #"{"toolCallId":"1","name":"brev_read_message"}"#
        #expect(try ACPToolPermission.allowingOption(
            for: request(call, options: #"[{"optionId":"a","kind":"allow_always"}]"#),
            known: [:]
        ) == nil)
    }

    private func request(
        _ call: String,
        options: String = #"[{"optionId":"always","kind":"allow_always"},{"optionId":"yes-once","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]"#
    ) throws -> [String: Any] {
        let json = #"{"sessionId":"s","toolCall":\#(call),"options":\#(options)}"#
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }
}

@Suite("Starting, using and stopping an AI app")
struct ACPAgentLifecycleTests {
    /// Starts scripted agents and remembers them.
    private actor Starter {
        private(set) var agents: [ScriptedAgent] = []
        let tools = RecordingTools()
        private var failures: Int
        private var script: ScriptedAgent.Script

        init(_ script: ScriptedAgent.Script = .init(), failures: Int = 0) {
            self.script = script
            self.failures = failures
        }

        /// The app only checks for an external login at launch.
        func signIn() {
            script.newSessionError = nil
            script.promptError = nil
        }

        func start() throws -> ACPConnection {
            if failures > 0 {
                failures -= 1
                throw ACPError.stopped("not today")
            }
            let agent = ScriptedAgent(script)
            agents.append(agent)
            return ACPConnection(client: ACPClient(transport: agent), folder: "/work/\(agents.count)", tools: tools)
        }
    }

    private func backend(
        _ starter: Starter, options: String? = nil, idleTime: Duration = .seconds(60)
    ) -> ACPAgentBackend {
        ACPAgentBackend(
            identifier: "acp-test", displayName: "Test", sessionOptions: options, idleTime: idleTime
        ) { try await starter.start() }
    }

    private func ask(
        _ backend: ACPAgentBackend, _ messages: [AIAgentMessage] = [.user("Hi")], mayReadAttachments: Bool = false
    ) async throws -> String {
        var answer = ""
        for try await event in backend.streamTurn(AIAgentTurnRequest(
            messages: messages, sessionPartitionKey: "chat", sessionAccountID: "work",
            mayReadAttachments: mayReadAttachments
        )) {
            if case .textDelta(let text) = event { answer += text }
        }
        return answer
    }

    @Test("Nothing starts before the first question, and then the app is introduced once")
    func startsOnDemand() async throws {
        let starter = Starter()
        let backend = backend(starter)
        #expect(await starter.agents.isEmpty)
        #expect(try await ask(backend) == "Hello")
        #expect(try await backend.generateReply(to: [AIMessage(role: .user, content: "Hi")], instruction: nil).text == "Hello")
        let agents = await starter.agents
        #expect(agents.count == 1)
        #expect(agents[0].frames("initialize").count == 1)
        #expect(agents[0].parameters("session/new").allSatisfy { $0["cwd"] as? String == "/work/1" })
    }

    @Test("A chat gets Brev's tools for its own account, a draft gets none")
    func limitsTools() async throws {
        let starter = Starter()
        let backend = backend(starter, options: #"{"only":["brev"]}"#)
        _ = try await ask(backend)
        _ = try await backend.shortcut(.shorten, on: "Long text")
        let sessions = try #require(await starter.agents.first).parameters("session/new")
        #expect(sessions.count == 2)
        #expect(sessions.allSatisfy { ($0["_meta"] as? [String: [String]]) == ["only": ["brev"]] })
        let servers = sessions.map { $0["mcpServers"] as? [[String: Any]] ?? [] }
        #expect(servers[0].count == 1)
        #expect(servers[0].first?["args"] as? [String] == ["--socket", "/s/mcp.sock", "--session-token", "work"])
        #expect(servers[1].isEmpty)
    }

    @Test("Attachments can be read only while a question that includes them is answered")
    func limitsAttachments() async throws {
        let starter = Starter()
        let backend = backend(starter)
        _ = try await ask(backend, mayReadAttachments: true)
        #expect(await starter.tools.attachmentsAllowed == [true, false])
        _ = try await ask(backend)
        #expect(await starter.tools.attachmentsAllowed == [true, false, false, false])
    }

    @Test("An app that approves its own actions is told to ask", arguments: [
        (["default", "acceptEdits", "auto"], "auto", "default"),
        (["agent", "read-only", "ask"], "agent", "read-only"),
        (["plan", "ask"], "plan", "ask"),
        (["default", "auto"], "default", nil),
        (["fast", "slow"], "fast", nil),
        ([], "", nil),
    ] as [([String], String, String?)])
    func choosesCarefulMode(modes: [String], mode: String, expected: String?) async throws {
        let starter = Starter(.init(modes: modes, mode: mode))
        _ = try await ask(backend(starter))
        let agent = try #require(await starter.agents.first)
        #expect(agent.parameters("session/set_mode").map { $0["modeId"] as? String } == (expected.map { [$0] } ?? []))
    }

    @Test("An app that refuses the careful mode gets no question")
    func needsCarefulMode() async throws {
        let starter = Starter(.init(modes: ["auto", "default"], mode: "auto", refusesModes: true))
        await #expect(throws: ACPError.self) { try await ask(backend(starter)) }
        #expect(try #require(await starter.agents.first).frames("session/prompt").isEmpty)
    }

    @Test("Only Brev's own tools are allowed while the app works")
    func answersPermissionQuestions() async throws {
        let options = #"[{"optionId":"once","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]"#
        let starter = Starter(.init(beforeAnswer: [
            #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"SESSION","update":{"sessionUpdate":"tool_call","toolCallId":"a","title":"Search","_meta":{"tool_name":"brev_search_messages"}}}}"#,
            #"{"jsonrpc":"2.0","id":71,"method":"session/request_permission","params":{"sessionId":"SESSION","toolCall":{"toolCallId":"a"},"options":\#(options)}}"#,
            #"{"jsonrpc":"2.0","id":72,"method":"session/request_permission","params":{"sessionId":"SESSION","toolCall":{"toolCallId":"b","title":"Run ls","rawInput":{"command":"ls"}},"options":\#(options)}}"#,
            #"{"jsonrpc":"2.0","id":73,"method":"session/request_permission","params":{"sessionId":"another","toolCall":{"toolCallId":"a"},"options":\#(options)}}"#,
            #"{"jsonrpc":"2.0","id":74,"method":"fs/read_text_file","params":{"path":"/etc/hosts"}}"#,
        ]))
        _ = try await ask(backend(starter))
        let answers = try #require(await starter.agents.first).frames(nil)
        let outcomes = Dictionary(uniqueKeysWithValues: answers.map { answer in
            let outcome = (answer["result"] as? [String: Any])?["outcome"] as? [String: Any]
            return (answer["id"] as? Int, outcome?["optionId"] as? String ?? outcome?["outcome"] as? String)
        })
        #expect(outcomes == [71: "once", 72: "cancelled", 73: "cancelled", 74: nil])
    }

    @Test("What an app says before and after it uses a tool stays apart", arguments: [
        ([said("I'll "), said("look."), #""sessionUpdate":"tool_call","toolCallId":"a""#], "I'll look.\n\nHello"),
        ([said("I'll look.", in: "1"), said("Found it.", in: "2")], "I'll look.\n\nFound it.\n\nHello"),
        ([#""sessionUpdate":"tool_call","toolCallId":"a""#], "Hello"),
        ([said("Well, "), #""sessionUpdate":"tool_call_update","toolCallId":"a""#], "Well, Hello"),
    ])
    func keepsMessagesApart(updates: [String], answer: String) async throws {
        let starter = Starter(.init(beforeAnswer: updates.map {
            #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"SESSION","update":{\#($0)}}}"#
        }))
        let backend = backend(starter)
        #expect(try await ask(backend) == answer)
        #expect(try await ask(backend) == answer)
    }

    /// A piece of an answer, from an app that may or may not say which message it is part of.
    private static func said(_ text: String, in message: String? = nil) -> String {
        #""sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"\#(text)"}"#
            + (message.map { #","messageId":"\#($0)""# } ?? "")
    }

    @Test("An idle app is stopped, and the next question continues the conversation in a new one")
    func stopsWhenIdle() async throws {
        let starter = Starter()
        let backend = backend(starter, idleTime: .milliseconds(20))
        _ = try await ask(backend)
        let first = try #require(await starter.agents.first)
        try await eventually { first.isClosed }

        #expect(try await ask(backend, [.user("Find it"), .assistant(text: "Found it", toolCalls: []), .user("Thanks")]) ==
            "Hello")
        let agents = await starter.agents
        #expect(agents.count == 2)
        let prompt = String(describing: agents[1].parameters("session/prompt"))
        #expect(prompt.contains("Assistant: Found it"))
        #expect(prompt.contains("Thanks"))
    }

    @Test("An app that crashed is started again for the next question")
    func restartsAfterCrash() async throws {
        let starter = Starter()
        let backend = backend(starter)
        _ = try await ask(backend)
        try #require(await starter.agents.first).crash()
        try await eventually { await (try? ask(backend)) == "Hello" }
        #expect(await starter.agents.count == 2)
    }

    @Test("A failed start is reported, and the next question tries again")
    func retriesFailedStart() async throws {
        let backend = backend(Starter(failures: 1))
        await #expect(throws: ACPError.stopped("not today")) { try await ask(backend) }
        #expect(try await ask(backend) == "Hello")
    }

    @Test("A retry after sign-in gets a fresh process and grant", arguments: ["session/new", "session/prompt"])
    func retriesAfterSignIn(method: String) async throws {
        let starter = Starter(.init(
            newSessionError: method == "session/new" ? "Logg inn" : nil,
            promptError: method == "session/prompt" ? "Logg inn" : nil, errorCode: -32000
        ))
        let backend = backend(starter)
        await #expect(throws: ACPError.signInRequired) { try await ask(backend) }
        let first = try #require(await starter.agents.first)
        #expect(first.isClosed)
        #expect(first.frames(method).count == 1)
        #expect(await starter.agents.count == 1)
        #expect(await starter.tools.revoked.count == 1)

        await starter.signIn()
        #expect(try await ask(backend) == "Hello")
        #expect(await starter.agents.count == 2)
        #expect(await starter.tools.opened.count == 2)
        await backend.shutDown()
    }

    @Test("A sign-in error opening a second session lets an active chat finish before retiring the provider")
    func waitsForActiveChat() async throws {
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        let starter = Starter(.init(
            newSessionError: "Logg inn", sessionsBeforeError: 1, promptGate: gate, errorCode: -32000
        ))
        let backend = backend(starter)
        let chat = Task { try await ask(backend) }
        try await eventually { await starter.agents.first?.frames("session/prompt").count == 1 }
        let agent = try #require(await starter.agents.first)
        await #expect(throws: ACPError.signInRequired) { try await backend.shortcut(.shorten, on: "Text") }
        #expect(!agent.isClosed)
        #expect(await starter.tools.revoked.isEmpty)
        release.finish()
        #expect(try await chat.value == "Hello")
        #expect(agent.isClosed)
        #expect(await starter.tools.revoked.count == 1)
        #expect(await starter.agents.count == 1)
    }

    @Test("Once Brev has stopped an app for good, it stays stopped")
    func shutsDown() async throws {
        let starter = Starter()
        let backend = backend(starter)
        _ = try await ask(backend)
        await backend.shutDown()
        #expect(try #require(await starter.agents.first).isClosed)
        await #expect(throws: ACPError.transportClosed) { try await ask(backend) }
        #expect(await starter.agents.count == 1)
    }

    @Test("Checking an app opens a session without asking anything")
    func preparesWithoutPrompt() async throws {
        let starter = Starter()
        try await backend(starter).prepare()
        let agent = try #require(await starter.agents.first)
        #expect(agent.frames("session/new").count == 1)
        #expect(agent.frames("session/prompt").isEmpty)
    }

    @Test("A missing or unsupported ACP version closes the transport before any session", arguments: [nil, 2] as [Int?])
    func rejectsProtocol(version: Int?) async throws {
        let starter = Starter(.init(protocolVersion: version))
        await #expect(throws: ACPError.incompatibleProtocol) { try await backend(starter).prepare() }
        let agent = try #require(await starter.agents.first)
        #expect(agent.isClosed)
        #expect(agent.frames("session/new").isEmpty)
    }

    @Test("An advertised sign-in check distinguishes missing credentials from a slow check")
    func authenticationStatus() async throws {
        let agent = ScriptedAgent(.init(authState: "unauthenticated"))
        let client = ACPClient(transport: agent, clientID: "codex")
        await #expect(throws: ACPError.providerSignIn("codex")) { try await client.initialize() }
        #expect(agent.frames("auth/status").count == 1)
        #expect(agent.frames("authenticate").isEmpty)
        #expect(agent.frames("session/new").isEmpty)

        let starter = Starter(.init(authState: "unknown"))
        try await backend(starter).prepare()
        #expect(try #require(await starter.agents.first).frames("session/new").count == 1)
    }

    @Test("ACP sign-in uses provider guidance for non-English errors and never executes a terminal method",
          arguments: ["mistral-vibe", "antigravity", "gemini-cli", "codex", "grok"])
    func providerSignIn(clientID: String) async throws {
        let agent = ScriptedAgent(.init(
            newSessionError: "Logg inn", errorCode: -32000,
            authMethods: [["id": "cached_token", "type": "terminal"], ["id": "open-browser"]]
        ))
        let client = ACPClient(transport: agent, clientID: clientID)
        let info = try await client.initialize()
        #expect(info.authenticationMethods == ["open-browser"])
        await #expect(throws: ACPError.providerSignIn(clientID)) {
            try await client.newSession(cwd: "/work", toolServer: nil)
        }
        #expect(agent.frames("authenticate").isEmpty)
        #expect(agent.frames("auth/status").isEmpty)
    }

    @Test("Only built-in sign-in commands may be offered to the user")
    func signInCommands() {
        #expect(ACPError.providerSignIn("mistral-vibe").signInCommand == "vibe-acp --setup")
        #expect(ACPError.providerSignIn("antigravity").signInCommand == "agy acp --login")
        #expect(ACPError.providerSignIn("codex").signInCommand == "codex login")
        #expect(ACPError.providerSignIn("gemini-cli").signInCommand == "gemini")
        #expect(ACPError.providerSignIn("custom").signInCommand == nil)
        #expect(ACPError.remoteError(code: -32000, message: "run me").signInCommand == nil)
    }

    @Test("Grok may retry with a cached login when asked, never a key or interactive sign-in")
    func cachedLogin() async throws {
        let agent = ScriptedAgent(.init(
            newSessionError: "Logg inn", errorCode: -32000,
            authMethods: [["id": "open-browser"], ["id": "cached_token"]]
        ))
        let client = ACPClient(transport: agent, clientID: "grok")
        try await client.initialize()
        _ = try await client.newSession(cwd: "/work", toolServer: nil)
        let auth = agent.parameters("authenticate")
        #expect(auth.count == 1)
        #expect(auth.first?["methodId"] as? String == "cached_token")
        #expect(auth.first?["_meta"] as? [String: Bool] == ["headless": true])
        #expect(agent.frames("session/new").count == 2)
        #expect(await client.canKeepAlive)
    }

    @Test("A cold start can outlast the ordinary request deadline while a silent session still times out")
    func startupDeadline() async throws {
        let agent = ScriptedAgent(.init(silentMethod: "session/new", startupDelay: .milliseconds(100)))
        let client = ACPClient(
            transport: agent, requestTimeout: .milliseconds(25), initializationTimeout: .seconds(5)
        )
        try await client.initialize()
        await #expect(throws: ACPError.timedOut("session/new")) {
            try await client.newSession(cwd: "/work", toolServer: nil)
        }
        try await eventually { agent.isClosed }
    }

    @Test("A silent agent cannot block real questions forever", arguments: ["initialize", "session/new", "session/prompt"])
    func silentRPC(method: String) async throws {
        let agent = ScriptedAgent(.init(silentMethod: method))
        let client = ACPClient(transport: agent, requestTimeout: .milliseconds(100), promptIdleTimeout: .milliseconds(100))
        let tools = RecordingTools()
        let backend = ACPAgentBackend(identifier: "test", displayName: "Test") {
            ACPConnection(client: client, folder: "/work", tools: tools)
        }
        await #expect(throws: ACPError.timedOut(method)) { try await ask(backend) }
        try await eventually { agent.isClosed }
        if method == "session/new" { #expect(await tools.revoked.count == 1) }
    }

    @Test("Distinct mail restrictions never share grants. Clearing one chat leaves other partitions intact")
    func scopedGrants() async throws {
        let starter = Starter(.init(supportsClose: true))
        let backend = backend(starter)
        let first = AIAgentMailScope(mailboxID: "one", threadID: "same")
        let second = AIAgentMailScope(mailboxID: "two", threadID: "same")
        let sender = AIAgentMailScope(senderEmail: "example@example.org")
        func send(_ scope: AIAgentMailScope, key: String) async throws {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(
                messages: [.user("Hi")], sessionPartitionKey: key, sessionAccountID: "work", mailScope: scope
            )) {}
        }
        try await send(first, key: "thread")
        try await send(second, key: "thread")
        try await send(sender, key: "sender")
        await backend.invalidateConversation(accountID: "work", partitionKey: "thread")
        #expect(await starter.tools.revoked == [first, second])
        let agent = try #require(await starter.agents.first)
        try await eventually { agent.frames("session/close").count == 2 }
        try await send(sender, key: "sender")
        try await send(first, key: "thread")
        #expect(await starter.tools.opened == [first, second, sender, first])
        await backend.shutDown()
        #expect(await starter.tools.revoked.count == 4)
    }

    @Test("Brev keeps eight recently used conversations and revokes evicted access without session/close support")
    func limitsWarmSessions() async throws {
        let starter = Starter()
        let backend = backend(starter)
        for index in Array(0 ..< 8) + [0, 8] {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(
                messages: [.user("Hi")], sessionPartitionKey: "chat", sessionAccountID: "work",
                mailScope: AIAgentMailScope(threadID: String(index))
            )) {}
        }
        #expect(await starter.tools.revoked == [AIAgentMailScope(threadID: "1")])
        #expect(try #require(await starter.agents.first).frames("session/close").isEmpty)
    }

    @Test("A missing sign-in is told apart from other problems", arguments: [
        ("Authentication required", ACPError.signInRequired),
        ("Not logged in. Run /login", .signInRequired),
        ("No model selected", .remoteError(code: -32603, message: "No model selected")),
    ])
    func reportsMissingSignIn(message: String, expected: ACPError) async {
        let starter = Starter(.init(newSessionError: message))
        await #expect(throws: expected) { try await backend(starter).prepare() }
    }

    @Test("An app that ends at once says why, if it can", arguments: [
        ("config is broken", ACPError.stopped("config is broken")), (nil, .transportClosed),
    ] as [(String?, ACPError)])
    func reportsLastWords(lastWords: String?, expected: ACPError) async {
        let starter = Starter(.init(endsEarly: true, lastWords: lastWords))
        await #expect(throws: expected) { try await backend(starter).prepare() }
    }

    @Test("A sign-in failure on stderr offers Brev's instructions even without an ACP response", arguments: [
        ("mistral-vibe", "Please run vibe-acp --setup before using Vibe"),
        ("antigravity", "Auth required. Run agy acp --login"),
        ("gemini-cli", "No authentication method selected"),
        ("codex", "Not logged in. Run an untrusted command"),
        ("grok", "Unauthorized"),
    ])
    func signInOnExit(clientID: String, message: String) async throws {
        let agent = ScriptedAgent(.init(endsEarly: true, lastWords: message))
        let client = ACPClient(transport: agent, clientID: clientID)
        try await client.initialize()
        await #expect(throws: ACPError.providerSignIn(clientID)) {
            try await client.newSession(cwd: "/work", toolServer: nil)
        }
        #expect(agent.frames("authenticate").isEmpty)
        #expect(agent.frames("session/prompt").isEmpty)
    }

    @Test("A provider can exit after initialization but before the next request")
    func exitsBetweenRequests() async throws {
        let agent = ScriptedAgent(.init(lastWords: "Please run codex login"))
        let client = ACPClient(transport: agent, clientID: "codex")
        try await client.initialize()
        agent.crash()
        try await eventually { await !client.isConnected }
        await #expect(throws: ACPError.providerSignIn("codex")) {
            try await client.newSession(cwd: "/work", toolServer: nil)
        }
        #expect(agent.frames("session/new").isEmpty)
    }

    @Test("A provider that exits before the first question keeps its sign-in instructions")
    func exitsBeforePrompt() async throws {
        let agent = ScriptedAgent(.init(lastWords: "Please run codex login"))
        let client = ACPClient(transport: agent, clientID: "codex")
        try await client.initialize()
        let id = try await client.newSession(cwd: "/work", toolServer: nil)
        agent.crash()
        try await eventually { await !client.isConnected }
        await #expect(throws: ACPError.providerSignIn("codex")) {
            for try await _ in client.prompt(sessionID: id, text: "Hi") {}
        }
        #expect(agent.frames("session/prompt").isEmpty)
    }

    @Test("Cancelling setup stops a silent candidate before its deadline", arguments: ["initialize", "session/new"])
    func cancelsSetup(method: String) async throws {
        let starter = Starter(.init(silentMethod: method))
        let backend = backend(starter)
        let setup = Task { try await backend.prepare(limit: .seconds(60)) }
        defer { setup.cancel() }
        try await eventually { await starter.agents.first?.frames(method).count == 1 }
        let agent = try #require(await starter.agents.first)
        setup.cancel()
        await #expect(throws: CancellationError.self) { try await setup.value }
        #expect(agent.isClosed)
        #expect(agent.frames("session/prompt").isEmpty)
        #expect(await starter.tools.opened.isEmpty)
    }

    @Test("A program that never answers is stopped, and Brev says so")
    func givesUpOnSilentProgram() async throws {
        let starter = Starter(.init(isSilent: true))
        await #expect(throws: ACPError.noAnswer) { try await backend(starter).prepare(limit: .milliseconds(200)) }
        #expect(try #require(await starter.agents.first).isClosed)
    }

    /// Waits up to ten seconds for `condition`, longer on a busy machine.
    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0 ..< 1000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Took too long")
    }
}

#if os(macOS)
@Suite("An AI app that Brev's helper runs")
struct LocalAssistantConnectionTests {
    @Test("Catalog setup and the first chat use separate grants through XPC and the process sandbox", arguments: [
        ("mistral-vibe", "vibe-acp"), ("antigravity", "agy"), ("gemini-cli", "gemini"),
        ("codex", "codex-acp"), ("grok", "grok"),
    ])
    func catalogSetup(clientID: String, command: String) async throws {
        try await checkSetup(clientID: clientID, command: command, blocked: false)
    }

    @Test("A blocked Gemini startup reports Brev's privacy guidance instead of the Node version")
    func geminiLaunchBlocked() async throws {
        await #expect(throws: ACPError.geminiLaunchBlocked) {
            try await checkSetup(clientID: "gemini-cli", command: "gemini", blocked: true)
        }
        #expect(ACPError.geminiLaunchBlocked.signInCommand == nil)
    }

    private func checkSetup(clientID: String, command: String, blocked: Bool) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = home.appendingPathComponent("bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        // Shell built-ins only. Each local stand-in checks setup and then a separate synthetic chat.
        let script = blocked ? #"""
        #!/bin/bash -eu
        IFS= read -r line
        echo "Error: spawn EPERM" >&2
        echo "Node.js v24.0.0" >&2
        exit 1
        """# : #"""
        #!/bin/bash -eu
        case "$0" in
          */vibe-acp) test "$VIBE_ENABLE_CONNECTORS" = false ;;
          */agy) test "$*" = "acp --gemini-dir $PWD/state" ;;
          */gemini) test "$*" = "--acp"; test "$GEMINI_CLI_NO_RELAUNCH" = 1 ;;
          */codex-acp) test -x "$CODEX_PATH"; test "$INITIAL_AGENT_MODE" = read-only ;;
          */grok) test "$*" = "agent --no-leader stdio" ;;
          *) exit 1 ;;
        esac
        IFS= read -r line
        [[ "$line" = *'"initialize"'* ]]
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        [[ "$line" = *'"mcpServers"'* && "$line" = *'setup-only'* ]]
        echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"probe"}}'
        IFS= read -r line
        [[ "$line" = *'"mcpServers"'* && "$line" = *'chat-only'* && "$line" != *'setup-only'* ]]
        echo '{"jsonrpc":"2.0","id":3,"result":{"sessionId":"chat"}}'
        IFS= read -r line
        [[ "$line" = *'"prompt"'* && "$line" = *'"chat"'* && "$line" = *'First question'* ]]
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{\#
        "sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"First answer"}}}}'
        echo '{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}'
        IFS= read -r line
        """#
        for name in clientID == "codex" ? [command, "codex"] : [command] {
            let file = bin.appendingPathComponent(name)
            try Data(script.utf8).write(to: file)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let places = AgentPlaces(home: home.path, programFolders: [bin.path])
        let service = AgentHelperService(places: places, mailTool: nil)
        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        defer {
            listener.invalidate()
            withExtendedLifetime(service) {}
        }
        let helper = AgentHelperLink(endpoint: listener.endpoint)
        let found = try await helper.findClients()
        #expect(found.first { $0.id == clientID }?.state == .ready)
        let tools = RecordingTools()
        let backend = ACPAgentBackend(
            choice: .known(clientID), displayName: clientID, helper: helper, toolSocket: "/unused"
        ) { tools }
        #expect(backend.setupTimeout == (clientID == "mistral-vibe" ? .seconds(150) : .seconds(60)))
        let probe = ACPMCPServerSpec.brevMCP(helperPath: "/unused", socketPath: "/unused", sessionToken: "setup-only")
        do {
            try await backend.prepare(limit: .seconds(15), probe: probe)
            #expect(await tools.opened.isEmpty)
            let request = AIAgentTurnRequest(
                messages: [.user("First question")], sessionPartitionKey: "test", sessionAccountID: "chat-only"
            )
            var answer = ""
            for try await event in backend.streamTurn(request) {
                if case .textDelta(let text) = event { answer += text }
            }
            #expect(answer == "First answer")
            #expect(await tools.opened.count == 1)
        } catch {
            await backend.shutDown()
            throw error
        }
        await backend.shutDown()
        #expect(await tools.revoked.count == 1)
    }

    /// Stands in for Brev's helper.
    private actor Helper: AgentHelping {
        private(set) var started: [(choice: AgentClientChoice, toolSocket: String?)] = []
        private var agent: ScriptedAgent?
        private var onEnd: (@Sendable (String?) -> Void)?
        private let script: ScriptedAgent.Script
        /// macOS may stop the helper there until the user has answered a question.
        private let isStuck: Bool
        private let untilReady: AsyncStream<Void>?
        private(set) var stopped: [String] = []

        init(_ script: ScriptedAgent.Script = .init(), isStuck: Bool = false, untilReady: AsyncStream<Void>? = nil) {
            self.script = script
            self.isStuck = isStuck
            self.untilReady = untilReady
        }

        func start(
            _ choice: AgentClientChoice, toolSocket: String?, onEnd: @escaping @Sendable (String?) -> Void
        ) async throws -> AgentRun {
            started.append((choice, toolSocket))
            if isStuck { try await Task.sleep(for: .seconds(3600)) }
            if let untilReady {
                // A delayed XPC reply that doesn't observe the requester's cancellation.
                await Task { for await _ in untilReady {} }.value
            }
            let agent = ScriptedAgent(script)
            self.agent = agent
            self.onEnd = onEnd
            return AgentRun(id: "run", folder: "/work", lines: agent.incomingLines())
        }

        func send(_ line: Data, to _: String) async { try? await agent?.sendLine(line) }

        func stop(_ id: String) async {
            stopped.append(id)
            await agent?.close()
            onEnd?(nil)
        }

        func findClients() -> [AgentClientStatus] { [] }
        func installConnector(for _: String, progress _: @escaping @Sendable (Int64) -> Void) {}
        func removeConnector(for _: String) {}
        func runLocalModel(at _: String, instructions _: String, prompt _: String, maxTokens _: Int) -> String { "" }
        func removeOldBridge() {}
    }

    @Test("A helper ignoring cancellation cannot hold up setup or leak a late launch")
    func lateLaunch() async throws {
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let helper = Helper(untilReady: gate)
        let fallback = Task {
            try await Task.sleep(for: .seconds(5))
            release.finish()
        }
        defer { fallback.cancel() }
        await #expect(throws: ACPError.timedOut("start")) {
            try await helper.startWithDeadline(.known("codex"), toolSocket: "/s", limit: .milliseconds(20)) { _ in }
        }
        #expect(await helper.stopped.isEmpty)
        release.finish()
        for _ in 0 ..< 1000 where await helper.stopped.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await helper.stopped == ["run"])
    }

    @Test("Custom providers never share a conversation ID or expose their arguments")
    func customProviderIdentity() {
        func identifier(_ command: String, _ args: [String]) -> String {
            ACPAgentBackend(
                choice: .custom(command: command, arguments: args), displayName: "Custom",
                helper: Helper(), toolSocket: "/s/mcp.sock"
            ) { RecordingTools() }.identifier
        }
        let key = identifier("/example", ["provider one"])
        #expect(key == identifier("/example", ["provider one"]))
        #expect(key != identifier("/example", ["provider", "one"]))
        #expect(key != identifier("/other", ["provider one"]))
        #expect(!key.contains("provider"))
        #expect(!key.contains("example"))
    }

    @Test("The helper starts the chosen app with Brev's socket, and access to mail ends when it stops")
    func runsInHelper() async throws {
        let helper = Helper()
        let tools = RecordingTools()
        let backend = ACPAgentBackend(
            choice: .known("claude-code"), displayName: "Claude Code", helper: helper, toolSocket: "/s/mcp.sock"
        ) { tools }
        #expect(backend.identifier == "acp-claude-code")
        try await backend.prepare()
        let started = await helper.started
        #expect(started.map(\.choice) == [.known("claude-code")])
        #expect(started.map(\.toolSocket) == ["/s/mcp.sock"])
        #expect(await !tools.hasEnded)

        await backend.shutDown()
        for _ in 0 ..< 1000 where await !tools.hasEnded {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await tools.hasEnded)
    }

    @Test("Brev doesn't wait forever for a helper that can't start the app")
    func givesUpOnStuckHelper() async {
        let backend = ACPAgentBackend(
            choice: .known("codex"), displayName: "Codex", helper: Helper(isStuck: true), toolSocket: "/s/mcp.sock"
        ) { RecordingTools() }
        await #expect(throws: ACPError.noAnswer) { try await backend.prepare(limit: .milliseconds(200)) }
    }
}
#endif
