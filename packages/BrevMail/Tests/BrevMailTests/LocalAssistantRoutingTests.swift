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
import BrevAgentKit
import BrevAI
import BrevBackend
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("An AI app on this Mac as assistant")
@MainActor
struct LocalAssistantRoutingTests {
    /// Runs scripted apps in place of Brev's helper.
    private actor Helper: AgentHelping {
        private struct Run {
            let feed: AsyncStream<Data>.Continuation
            let onEnd: @Sendable (String?) -> Void
        }

        private var bridgeUnavailable = false
        private(set) var bridgeArguments: [[String]] = []
        func breakBridge() { bridgeUnavailable = true }
        private(set) var started: [AgentClientChoice] = []
        /// The arguments of Brev's tool program in each conversation. Empty when a conversation has no tools.
        private(set) var toolArguments: [[String]] = []
        private(set) var prompts: [String] = []
        private var runs: [String: Run] = [:]

        var runningCount: Int { runs.count }

        func start(
            _ choice: AgentClientChoice, toolSocket _: String?, onEnd: @escaping @Sendable (String?) -> Void
        ) throws -> AgentRun {
            let id: String
            if case .custom(let command, let args) = choice {
                guard command.hasSuffix("/Contents/Helpers/brev-mcp") else { throw AgentLaunchError.notInstalled(command) }
                bridgeArguments.append(args)
                id = "bridge-\(bridgeArguments.count)"
            } else {
                started.append(choice)
                id = "run-\(started.count)"
            }
            let (lines, feed) = AsyncStream.makeStream(of: Data.self)
            runs[id] = Run(feed: feed, onEnd: onEnd)
            return AgentRun(id: id, folder: "/work/\(id)", lines: lines)
        }

        func send(_ line: Data, to id: String) {
            guard let run = runs[id],
                  let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let method = frame["method"] as? String, let request = frame["id"]
            else { return }
            let parameters = frame["params"] as? [String: Any]
            var result: [String: Any] = [:]
            switch method {
            case "initialize" where id.hasPrefix("bridge-"):
                result = ["protocolVersion": parameters?["protocolVersion"] as? String ?? ""]
            case "tools/list":
                result = ["tools": bridgeUnavailable ? [["name": "list_accounts"]] : []]
            case "initialize":
                result = ["protocolVersion": 1]
            case "session/new":
                let server = (parameters?["mcpServers"] as? [[String: Any]])?.first
                toolArguments.append(server?["args"] as? [String] ?? [])
                result = ["sessionId": "session-\(toolArguments.count)"]
            case "session/prompt":
                let session = parameters?["sessionId"] as? String ?? ""
                let blocks = parameters?["prompt"] as? [[String: Any]]
                prompts.append(blocks?.first?["text"] as? String ?? "")
                answer(run, ["method": "session/update", "params": [
                    "sessionId": session,
                    "update": [
                        "sessionUpdate": "agent_message_chunk",
                        "content": ["type": "text", "text": "Answer in \(session)"],
                    ],
                ] as [String: Any]])
                result = ["stopReason": "end_turn"]
            default: break
            }
            answer(run, ["id": request, "result": result])
        }

        func stop(_ id: String) {
            guard let run = runs.removeValue(forKey: id) else { return }
            run.onEnd(nil)
            run.feed.finish()
        }

        /// The app ends on its own.
        func crash() { runs.keys.forEach(stop) }

        private func answer(_ run: Run, _ frame: [String: Any]) {
            let line = frame.merging(["jsonrpc": "2.0"]) { $1 }
            if let data = try? JSONSerialization.data(withJSONObject: line) { run.feed.yield(data) }
        }

        func findClients() -> [AgentClientStatus] { [] }
        func installConnector(for _: String, progress _: @escaping @Sendable (Int64) -> Void) {}
        func removeConnector(for _: String) {}
        func runLocalModel(at _: String, instructions _: String, prompt _: String, maxTokens _: Int) -> String { "" }
        func removeOldBridge() {}
    }

    private actor Keys: AIProviderSecretStore {
        func apiKey(for _: AIProviderID) -> String? { "key" }
        func setAPIKey(_: String, for _: AIProviderID) {}
        func deleteAPIKey(for _: AIProviderID) {}
    }

    private struct NoTokens: TokenStore {
        func token(for _: String) async -> Token? { nil }
        func setToken(_: Token, for _: String) async throws {}
        func clearToken(for _: String) async {}
    }

    private static let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "work@example.org")
    private static let home = BrevAccount(id: "home", displayName: "Home", emailAddress: "home@example.org")
    private static let hosted = AIProviderID("hosted")

    private let defaults: UserDefaults
    private let choices: AIAssistantChoiceStore
    private let helper = Helper()
    private let session: AppSession

    /// Two accounts and a provider with a key. AI is on, and programs outside Brev have no access.
    init() async throws {
        let suite = "LocalAssistantRouting-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        choices = AIAssistantChoiceStore(defaults: defaults)
        var writer = AIWriterSettings.load(from: defaults)
        writer.isEnabled = true
        writer.save(to: defaults)
        try AIProviderConfigurationStore(defaults: defaults).save([#require(AIProviderConfiguration(
            id: Self.hosted, kind: .openAICompatible, displayName: "Hosted",
            endpointURL: #require(URL(string: "https://ai.example.test/v1")), modelID: "model",
            isEnabled: true, isDefault: false, assignedAccountID: nil
        ))])
        session = AppSession(
            backend: MockBackend(account: Self.work),
            accountStore: InMemoryAccountStore(accounts: [Self.work], current: Self.work),
            tokenStore: NoTokens(),
            loginCoordinator: { AppSession.LoginResult(backend: MockBackend(account: Self.home), account: Self.home) },
            restoreCoordinator: { AppSession.LoginResult(backend: MockBackend(account: $0), account: $0) },
            aiProviderBackendResolver: AIProviderBackendResolver(defaults: defaults, secretStore: Keys()),
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
            agentAccessLog: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            aiSettingsDefaults: defaults
        )
        session.useAgentHelperForTesting(helper)
        await session.signIn(requestInitialMailboxSelection: false)
    }

    private func use(_ client: String) async throws {
        try await session.localAssistantActions?.tryOut(client)
        try choices.use(.client(client), accountIDs: ["work", "home"])
        await session.reloadConfiguredAIBackends()
    }

    private func ask(as account: String) async throws -> String {
        var answer = ""
        let app = try #require(session.aiBackends[account] as? ACPAgentBackend)
        for try await event in app.streamTurn(AIAgentTurnRequest(
            messages: [.user("Hi")], sessionPartitionKey: account, sessionAccountID: account
        )) {
            if case .textDelta(let text) = event { answer += text }
        }
        return answer
    }

    /// What the tool server answers a program with this key, or without one.
    private func call(_ tool: String, _ arguments: [String: String] = [:], key: String?) async throws -> String {
        var request: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments],
        ]
        request["_brevSessionToken"] = key
        let answer = try await #require(session.localMCPBroker).handleJSONRPCData(
            JSONSerialization.data(withJSONObject: request), client: MCPClientContext(processName: "test")
        )
        return try String(decoding: #require(answer), as: UTF8.self)
    }

    private func eventually(_ condition: () async throws -> Bool) async throws {
        for _ in 0 ..< 1000 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Took too long")
    }

    @Test("Every account follows the choice on the AI page")
    func routesAccounts() async throws {
        try await use("opencode")
        #expect(session.aiBackends.mapValues(\.identifier) == ["work": "acp-opencode", "home": "acp-opencode"])
        #expect(session.availableAssistants.map(\.assistant) == [.client("opencode"), .provider(Self.hosted)])

        await session.selectAssistant(.provider(Self.hosted), forAccountID: "work")
        #expect(session.aiBackends["work"]?.identifier.contains("hosted") == true)
        #expect(session.aiBackends["home"]?.identifier == "acp-opencode")

        try choices.setException(.noAI, accountID: "home")
        await session.reloadConfiguredAIBackends()
        #expect(session.aiBackends["home"] == nil)

        await session.selectAssistant(.client("opencode"), forAccountID: "work")
        #expect(session.aiBackends["work"]?.identifier == "acp-opencode")
    }

    @Test("The app can read the account of the conversation and no other, until the user takes the account away")
    func limitsAccess() async throws {
        try await use("opencode")
        #expect(try await ask(as: "home") == "Answer in session-2")
        let arguments = await helper.toolArguments
        // Setup exercised exactly the same bridge as the agent with a one-time, no-access key.
        let bridge = await helper.bridgeArguments.first
        #expect(arguments.first == bridge)
        let probe = try #require(arguments.first?.last)
        #expect(try await call("list_accounts", key: probe).contains("has ended"))
        let key = try #require(arguments.last?.last)
        #expect(key != probe)
        #expect(try #require(arguments.last).contains("--session-token"))

        let accounts = try await call("list_accounts", key: key)
        #expect(accounts.contains("home"))
        #expect(!accounts.contains("work"))
        #expect(try await call("list_folders", ["account_id": "work"], key: key).contains("Account not found"))
        #expect(try await call("read_attachment_text", ["account_id": "home", "query": "x"], key: key)
            .contains("has not included attachments"))
        // Programs outside Brev have a switch of their own, and it is off.
        #expect(try await call("list_accounts", key: nil).contains("Agent access is disabled"))
        #expect(try await call("list_accounts", key: "guess").contains("has ended"))

        try choices.setException(.noAI, accountID: "home")
        await session.reloadConfiguredAIBackends()
        #expect(try await call("list_accounts", key: key).contains("has ended"))
    }

    @Test("A bridge that exposes tools during setup fails closed and leaves the chosen app running")
    func refusesUnsafeProbe() async throws {
        try await use("opencode")
        await helper.breakBridge()
        await #expect(throws: ACPError.mailToolsUnavailable) {
            try await session.localAssistantActions?.tryOut("codex")
        }
        let key = try #require(await helper.bridgeArguments.last?.last)
        #expect(try await call("list_accounts", key: key).contains("has ended"))
        #expect(await helper.runningCount == 1)
        #expect(await helper.started == [.known("opencode")])
        #expect(try await ask(as: "work") == "Answer in session-2")
    }

    @Test("Clearing a conversation revokes just that key even when the assistant remains open")
    func clearsOneConversation() async throws {
        try await use("opencode")
        _ = try await ask(as: "work")
        let work = try #require(await helper.toolArguments.last?.last)
        _ = try await ask(as: "home")
        let home = try #require(await helper.toolArguments.last?.last)
        let backend = try #require(session.aiBackends["work"] as? ACPAgentBackend)
        await backend.invalidateConversation(accountID: "work", partitionKey: "work")
        #expect(try await call("list_accounts", key: work).contains("has ended"))
        #expect(try await call("list_accounts", key: home).contains("home"))
        #expect(await helper.runningCount == 1)
    }

    @Test("Returning to a linked IMAP parent replays the reply and revokes superseded grants")
    func linkedReplyHistory() async throws {
        try await use("opencode")
        let backend = try #require(session.aiBackends["work"] as? ACPAgentBackend)
        let runtime = try #require(session.mailboxToolRuntime)
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let controller = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: backend, store: MailboxChatStore(fileURL: nil),
            search: { _, _ in [] }
        )
        func member(_ id: String, parent: String? = nil) -> ConversationMember {
            let identifier = "\(id)@example.org"
            return ConversationMember(sourceID: source, header: MessageHeader(
                id: id, threadID: identifier, folderID: "inbox", from: Correspondent(email: "ada@example.org"),
                subject: "Project", snippet: id, date: Date(timeIntervalSince1970: parent == nil ? 1 : 2),
                messageID: identifier, inReplyTo: parent
            ))
        }
        let first = member("root")
        let reply = member("reply", parent: first.header.messageID)
        func select(_ anchor: ConversationMember) throws {
            let snapshot = try ConversationMembershipResolver.cached(around: anchor, candidates: [first, reply])
            try #require(snapshot.members.count == 2)
            controller.configure(
                scope: .thread(id: anchor.header.threadID), sourceID: source, aiBackend: backend,
                toolRuntime: runtime, memoryStore: session.agentMemoryStore,
                activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source, selectedMessageID: anchor.header.id,
                    selectedThreadID: anchor.header.threadID, selectedFolderID: anchor.header.folderID
                ),
                thread: snapshot, search: { _, _ in [] }
            )
        }
        try select(first)
        await controller.send(userText: "What is the project about?")
        let initial = try #require(await helper.toolArguments.last?.last)
        try select(reply)
        #expect(try await call("list_accounts", key: initial).contains("work"))
        await controller.send(userText: "What changed in the reply?")
        #expect(try await call("list_accounts", key: initial).contains("has ended"))
        let second = try #require(await helper.toolArguments.last?.last)
        try select(first)
        await controller.send(userText: "Explain that change.")
        #expect(try await call("list_accounts", key: second).contains("has ended"))
        let prompts = await helper.prompts
        try #require(prompts.count == 3)
        #expect(prompts[2].contains("User: What is the project about?"))
        #expect(prompts[2].contains("User: What changed in the reply?"))
        #expect(prompts[2].contains("Assistant: Answer in session-3"))
        #expect(controller.turns.count == 6)

        // Staying on the same grant keeps the session warm without duplicate replay.
        await controller.send(userText: "What comes next?")
        #expect(await helper.toolArguments.count == 4) // Setup and three distinct conversational sessions.
        #expect(await helper.prompts.last?.contains("What changed in the reply?") == false)
    }

    @Test("Access ends as well when a restore is the first to read the changed settings")
    func endsWithRestore() async throws {
        try await use("opencode")
        _ = try await ask(as: "home")
        let key = try #require(await helper.toolArguments.last?.last)
        try choices.setException(.noAI, accountID: "home")
        await session.accountStore.add(BrevAccount(id: "new", displayName: "New", emailAddress: "new@example.org"))
        await session.restoreAllAccounts()
        #expect(Set(session.aiBackends.keys) == ["work", "new"])
        #expect(try await call("list_accounts", key: key).contains("has ended"))
    }

    @Test("Access ends when the app stops, and the next question starts it again with a new key")
    func endsWithApp() async throws {
        try await use("opencode")
        _ = try await ask(as: "work")
        let key = try #require(await helper.toolArguments.last?.last)
        await helper.crash()
        try await eventually { try await call("list_accounts", key: key).contains("has ended") }

        try await eventually { await (try? ask(as: "work")) != nil }
        #expect(await helper.started.count == 2)
        #expect(await helper.toolArguments.last?.last != key)
    }

    @Test("An app that can't be used leaves the working one in place")
    func keepsWorkingApp() async throws {
        try await use("opencode")
        var local = LocalAssistantSettings.load(from: defaults)
        local.customCommand = "/missing/tool"
        local.save(to: defaults)
        await #expect(throws: AgentLaunchError.notInstalled("/missing/tool")) {
            try await session.localAssistantActions?.tryOut(LocalAssistantSettings.customClientID)
        }
        await session.reloadConfiguredAIBackends()
        #expect(try await ask(as: "work") == "Answer in session-2")
        #expect(await helper.started == [.known("opencode")])
    }

    @Test("The app stops when the user changes to another assistant or turns AI off")
    func stopsApp() async throws {
        try await use("opencode")
        #expect(await helper.runningCount == 1)
        try await use("codex")
        #expect(await helper.runningCount == 1)
        #expect(await helper.started == [.known("opencode"), .known("codex")])

        var writer = AIWriterSettings.load(from: defaults)
        writer.isEnabled = false
        writer.save(to: defaults)
        await session.reloadConfiguredAIBackends()
        #expect(await helper.runningCount == 0)

        writer.isEnabled = true
        writer.save(to: defaults)
        try choices.use(.provider(Self.hosted), accountIDs: ["work", "home"])
        await session.reloadConfiguredAIBackends()
        #expect(session.aiBackends.values.allSatisfy { $0.identifier.contains("hosted") })
    }
}
#endif
