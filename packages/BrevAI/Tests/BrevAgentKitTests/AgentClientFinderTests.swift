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
import Foundation
import Testing

@Suite("Finding installed AI clients")
struct AgentClientFinderTests {
    private func state(_ id: String, _ home: TestHome) -> AgentClientStatus.State? {
        AgentClientFinder(places: home.places).find().first { $0.id == id }?.state
    }

    @Test("A client that speaks ACP is ready as soon as it is installed")
    func readyClient() throws {
        let home = try TestHome()
        #expect(state("opencode", home) == .missing)
        try home.program("opencode")
        #expect(state("opencode", home) == .ready)
        try home.program("agy")
        #expect(state("antigravity", home) == .ready)
    }

    @Test("A file nobody may run is not a client")
    func plainFile() throws {
        let home = try TestHome()
        try home.write("notes", to: ".local/bin/opencode")
        #expect(state("opencode", home) == .missing)
    }

    @Test("Claude needs a connector, and the size is the real one")
    func claudeNeedsConnector() throws {
        let home = try TestHome()
        #expect(state("claude-code", home) == .missing)
        try home.program("claude")
        #expect(state("claude-code", home) == .needsConnector(bytes: AgentConnector.claude.downloadSize!))
        #expect(AgentConnector.claude.downloadSize! > 200_000_000)
    }

    @Test("The user's own connector is used as it is", arguments: ["claude-agent-acp", "claude-code-acp"])
    func installedConnector(name: String) throws {
        let home = try TestHome()
        try home.program("claude")
        try home.program(name)
        #expect(state("claude-code", home) == .ready)
    }

    @Test("Codex needs Node.js before its connector")
    func codexNeedsNode() throws {
        let home = try TestHome()
        try home.program("codex")
        #expect(state("codex", home) == .needsNode)
        try home.program("node")
        #expect(state("codex", home) == .needsConnector(bytes: 483_396))
        let folder = "Library/Application Support/Brev/Connectors/codex/\(AgentConnector.codex.version)"
        try home.write("//", to: folder + "/package/dist/index.js")
        let status = AgentClientFinder(places: home.places).find().first { $0.id == "codex" }
        #expect(status == AgentClientStatus(id: "codex", name: "Codex", state: .ready, hasDownloadedConnector: true))
    }

    @Test("Other programs that end in -acp are found by name")
    func unknownPrograms() throws {
        let home = try TestHome()
        try home.program("hermes-acp")
        try home.program("vibe-acp")
        let found = AgentClientFinder(places: home.places).find().filter { $0.id.hasPrefix("program:") }
        #expect(found == [AgentClientStatus(id: "program:hermes-acp", name: "Hermes", state: .ready)])
        #expect(AgentClientCatalog.resolve(id: "program:hermes-acp")?.commands.first?.program == "hermes-acp")
        #expect(AgentClientCatalog.resolve(id: "program:../evil-acp") == nil)
    }

    @Test("Every client in the catalog has its own identifier and a website")
    func catalog() {
        #expect(Set(AgentClientCatalog.all.map(\.id)).count == AgentClientCatalog.all.count)
        #expect(AgentClientCatalog.all.allSatisfy { $0.website?.scheme == "https" })
        for client in AgentClientCatalog.all {
            guard let options = client.sessionOptions else { continue }
            #expect((try? JSONSerialization.jsonObject(with: Data(options.utf8))) is [String: Any])
        }
        for (name, setting) in AgentClientCatalog.all.flatMap(\.environment) where setting.hasPrefix("{\"") {
            let value = setting.replacingOccurrences(of: "{noOwnServers}", with: "{}")
            #expect((try? JSONSerialization.jsonObject(with: Data(value.utf8))) is [String: Any], "\(name)")
        }
    }
}

@Suite("Planning how a client starts")
struct AgentLaunchPlanTests {
    @Test("A Node script starts through Node, with its package as its only extra program folder")
    func nodeScript() throws {
        let home = try TestHome()
        try home.write("", to: ".node/bin/node", isProgram: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.local/bin/node", withDestinationPath: home.path + "/.node/bin/node"
        )
        let script = try home.write(
            "#!/usr/bin/env node\n", to: ".node/lib/node_modules/@google/gemini-cli/dist/index.js", isProgram: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.local/bin/gemini", withDestinationPath: script
        )
        let client = try #require(AgentClientCatalog.client(id: "gemini-cli"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: "/bin/mail")
        #expect(plan.program == home.path + "/.node/bin/node")
        #expect(plan.arguments == [script, "--acp"])
        #expect(plan.containment.programFolders == [home.path + "/.node/lib/node_modules/@google/gemini-cli"])
        #expect(plan.containment.readable.contains(home.path + "/.node"))
        #expect(plan.containment.programs == [plan.program, "/usr/bin/security", "/bin/mail"])
    }

    @Test("A Python environment keeps the interpreter path that identifies it")
    func pythonEnvironment() throws {
        let home = try TestHome()
        let tool = ".local/share/uv/tools/mistral-vibe"
        try home.write("", to: ".local/share/uv/python/3.14/bin/python3.14", isProgram: true)
        try home.write("", to: tool + "/pyvenv.cfg")
        try home.write("", to: tool + "/bin/x")
        let python = home.path + "/" + tool + "/bin/python3"
        try FileManager.default.createSymbolicLink(
            atPath: python, withDestinationPath: home.path + "/.local/share/uv/python/3.14/bin/python3.14"
        )
        let script = try home.write("#!\(python)\n", to: tool + "/bin/vibe-acp", isProgram: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.local/bin/vibe-acp", withDestinationPath: script
        )
        let client = try #require(AgentClientCatalog.client(id: "mistral-vibe"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        #expect(plan.program == python)
        #expect(plan.arguments == [script])
        #expect(plan.containment.readable.contains(home.path + "/.local/share/uv/python/3.14"))
        #expect(plan.containment.readable.contains(home.path + "/" + tool))
    }

    @Test("Claude's connector is told where the user's Claude is, and gets a clean environment")
    func claudeConnector() throws {
        let home = try TestHome()
        let claude = try home.program("claude", "binary")
        let connector = try home.write(
            "binary",
            to: "Library/Application Support/Brev/Connectors/claude-code/\(AgentConnector.claude.version)/claude-agent-acp",
            isProgram: true
        )
        let client = try #require(AgentClientCatalog.client(id: "claude-code"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        #expect(plan.program == connector)
        #expect(plan.environment["CLAUDE_CODE_EXECUTABLE"] == claude)
        #expect(plan.environment["CLAUDE_CODE_TMPDIR"] == "/tmp/x/tmp")
        #expect(plan.environment["HOME"] == home.path)
        #expect(plan.environment.keys.allSatisfy { !$0.hasSuffix("_API_KEY") })
        #expect(plan.containment.programs.contains(claude))
    }

    @Test("Codex leaves out the user's own tool servers")
    func ownServers() throws {
        let home = try TestHome()
        try home.program("codex", "binary")
        try home.program("node", "binary")
        try home.write("//", to: "Library/Application Support/Brev/Connectors/codex/"
            + "\(AgentConnector.codex.version)/package/dist/index.js")
        try home.write("""
        model = "x"
        [mcp_servers.linear]
        url = "https://example.org"
          [mcp_servers.linear.env]
        [mcp_servers."my server"]
        [mcp_servers.brev]
        [mcp_serversx.other]
        """, to: ".codex/config.toml")
        let client = try #require(AgentClientCatalog.client(id: "codex"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        let config = try #require(plan.environment["CODEX_CONFIG"])
        let json = try #require(try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])
        #expect(json["mcp_servers"] as? [String: [String: Bool]]
            == ["linear": ["enabled": false], "my server": ["enabled": false]])
        #expect(json["web_search"] as? String == "disabled")
    }

    @Test("Antigravity gets an empty settings folder, and never sees the user's")
    func emptySettings() throws {
        let home = try TestHome()
        try home.program("agy", "binary")
        let client = try #require(AgentClientCatalog.client(id: "antigravity"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        #expect(plan.arguments == ["acp", "--gemini-dir", "/tmp/x/state"])
        #expect(!plan.containment.profile.contains(".gemini"))
    }

    @Test("A typed command gets its own folders only if it is installed and no general tool", arguments: [
        (".local/bin/my-agent", [".my-agent", ".config/my-agent"]),
        (".local/bin/SSH", []),
        ("Downloads/my-agent", []),
    ])
    func typedCommand(file: String, folders: [String]) throws {
        let home = try TestHome()
        let command = try home.write("#!/bin/bash\n", to: file, isProgram: true)
        let plan = try AgentLaunchPlan.make(
            command: command, arguments: [], places: home.places, scratch: "/tmp/x", mailTool: nil
        )
        let own = plan.containment.writable.filter { $0 != "/tmp/x" }
        #expect(own.isEmpty == folders.isEmpty)
        #expect(folders.allSatisfy { own.contains(home.path + "/" + $0) })
    }

    @Test("A client that is not installed cannot be planned")
    func missingClient() throws {
        let home = try TestHome()
        let client = try #require(AgentClientCatalog.client(id: "opencode"))
        #expect(throws: AgentLaunchError.notInstalled("OpenCode")) {
            try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        }
        #expect(throws: AgentLaunchError.notInstalled("nothing-here")) {
            try AgentLaunchPlan.make(
                command: "nothing-here", arguments: [], places: home.places, scratch: "/tmp/x", mailTool: nil
            )
        }
    }
}
#endif
