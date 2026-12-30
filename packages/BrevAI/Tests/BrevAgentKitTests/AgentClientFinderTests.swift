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

    @Test("An installed npm connector still needs Node while a standalone one does not")
    func installedCodexConnector() throws {
        let home = try TestHome()
        try home.program("codex")
        try home.program("codex-acp", "standalone")
        #expect(state("codex", home) == .ready)
        let script = try home.write("#!/usr/bin/env node\n", to: "node_modules/codex-acp/index.js", isProgram: true)
        try home.link(".local/bin/codex-acp", to: script)
        #expect(state("codex", home) == .needsNode)
        try home.program("node")
        #expect(state("codex", home) == .ready)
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

    /// macOS asks the user before Brev may open another disk or Documents, and Brev waits for the answer.
    @Test("A link is followed inside the home folder, but not to another disk or to Documents")
    func linkedFolders() throws {
        let home = try TestHome(), disk = try TestHome()
        try disk.program("hermes-acp")
        try disk.program("opencode")
        try home.write("#!/bin/bash\n", to: "dotfiles/nvm/versions/node/v24.1.0/bin/vibe-acp", isProgram: true)
        try home.write("#!/bin/bash\n", to: "Documents/fnm/node-versions/v22.0.0/installation/bin/node", isProgram: true)
        try home.link("bin", to: disk.path + "/.local/bin")
        try home.link(".nvm", to: home.path + "/dotfiles/nvm")
        try home.link(".local/share/fnm", to: home.path + "/Documents/fnm")
        try home.link(".bun/bin", to: home.path + "/Documents")

        #expect(AgentPlaces.names(in: disk.path + "/.local/bin", home: disk.path).count == 2)
        #expect(AgentPlaces.names(in: home.path + "/bin", home: home.path).isEmpty)
        #expect(AgentPlaces.names(in: home.path + "/.bun/bin", home: home.path).isEmpty)
        let places = AgentPlaces(home: home.path)
        #expect(places.programFolders.contains(home.path + "/.nvm/versions/node/v24.1.0/bin"))
        #expect(!places.programFolders.contains { $0.contains("fnm") })
        // The programs Brev knows are found on the other disk too.
        let found = AgentClientFinder(places: places).find()
        #expect(found.first { $0.id == "opencode" }?.state == .ready)
        #expect(!found.contains { $0.id == "program:hermes-acp" })
    }

    /// What mise puts in the program folder is a link to mise, which goes by the name it is started with.
    @Test("A program of a version manager is found where it really is")
    func versionManagers() throws {
        let home = try TestHome()
        let mise = try home.write("binary", to: ".local/bin/mise", isProgram: true)
        for name in ["node", "brev-test-agent", "brev-test-removed"] {
            try home.link(".local/share/mise/shims/" + name, to: mise)
        }
        let installs = ".local/share/mise/installs"
        try home.write("binary", to: installs + "/github-maker-agent/1.2.0/brev-test-agent", isProgram: true)
        try home.link(installs + "/github-maker-agent/latest", to: "./1.2.0")
        try home.write("binary", to: installs + "/node/24.1.0/bin/node", isProgram: true)
        try home.link(installs + "/node/latest", to: "./24.1.0")
        let others = [".asdf/installs/nodejs/24.1.0/bin", ".volta/tools/image/node/24.1.0/bin"]
        for folder in others {
            try home.write("binary", to: folder + "/node", isProgram: true)
        }

        let places = AgentPlaces(home: home.path), folder = home.path + "/" + installs
        #expect(places.program("brev-test-agent") == folder + "/github-maker-agent/latest/brev-test-agent")
        #expect(places.program("node") == folder + "/node/latest/bin/node")
        #expect(places.program("brev-test-removed") == nil)
        #expect(others.allSatisfy { places.programFolders.contains(home.path + "/" + $0) })

        // On another disk, only what has a fixed place is found.
        let linked = try TestHome()
        try linked.link(".local/share/mise", to: home.path + "/.local/share/mise")
        #expect(AgentPlaces(home: linked.path).program("node") == linked.path + "/" + installs + "/node/latest/bin/node")
        #expect(AgentPlaces(home: linked.path).program("brev-test-agent") == nil)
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
        #expect(plan.environment["GEMINI_CLI_NO_RELAUNCH"] == "1")
        #expect(plan.containment.programFolders == [home.path + "/.node/lib/node_modules/@google/gemini-cli"])
        #expect(plan.containment.readable.contains(home.path + "/.node"))
        #expect(plan.containment.programs == [plan.program, "/usr/bin/security", "/bin/mail"])
    }

    @Test("Gemini's interpreter flags precede the script, and the ACP option follows it")
    func interpreterArguments() throws {
        let home = try TestHome()
        let node = try home.program("node", "binary")
        let script = try home.program("gemini", "#!/usr/bin/env\t-S node --no-warnings\r\n")
        let client = try #require(AgentClientCatalog.client(id: "gemini-cli"))
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
        #expect(plan.program == node)
        #expect(plan.arguments == ["--no-warnings", script, "--acp"])
        #expect(plan.containment.programs == [node, "/usr/bin/security"])
    }

    @Test("A relative interpreter path is never resolved against the helper's working directory")
    func relativeInterpreter() throws {
        let home = try TestHome()
        let script = try home.program("gemini", "#!/usr/bin/env -S ./node --no-warnings\n")
        #expect(throws: AgentLaunchError.failed(script)) {
            try AgentLaunchPlan.Start.find(script, arguments: [], places: home.places)
        }
    }

    @Test("A virtual environment cannot grant access through a library link to a different folder")
    func linkedEnvironmentLibrary() throws {
        let home = try TestHome()
        try home.write("", to: "tool/pyvenv.cfg")
        try home.link("tool/bin/python", to: "/bin/bash")
        try home.link("tool/lib", to: home.path)
        let start = AgentLaunchPlan.Start.script("/tmp/x", in: home.path + "/tool/bin/python", places: home.places)
        #expect(start.readable.contains(home.path + "/tool/pyvenv.cfg"))
        #expect(!start.readable.contains(home.path + "/tool/lib"))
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

    @Test("Codex may start the program it runs its tools through, and nothing else that lies next to it")
    func codexCompanion() throws {
        let home = try TestHome()
        let folder = ".codex/packages/standalone/releases/1/bin"
        let codex = try home.write("binary", to: folder + "/codex", isProgram: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.local/bin/codex", withDestinationPath: codex
        )
        let host = try home.write("binary", to: folder + "/codex-code-mode-host", isProgram: true)
        let other = try home.write("binary", to: folder + "/codex-exec-server", isProgram: true)
        let plan = try codexPlan(in: home)
        #expect(plan.environment["CODEX_PATH"] == codex)
        #expect(Set([codex, host]).isSubset(of: plan.containment.programs))
        #expect(!plan.containment.programs.contains(other))
        #expect(plan.containment.programFolders.isEmpty)

        // Older versions don't have it.
        try FileManager.default.removeItem(atPath: host)
        #expect(try !codexPlan(in: home).containment.programs.contains(host))
    }

    @Test("Codex from npm is a script, which needs Node.js and the programs in its package")
    func codexFromPackage() throws {
        let home = try TestHome()
        let package = ".node/lib/node_modules/@openai/codex"
        let script = try home.write("#!/usr/bin/env -S node --no-warnings\n", to: package + "/bin/codex.js", isProgram: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.local/bin/codex", withDestinationPath: script
        )
        let plan = try codexPlan(in: home)
        #expect(plan.environment["CODEX_PATH"] == script)
        #expect(Set([script, "/usr/bin/env", home.path + "/.local/bin/node"]).isSubset(of: plan.containment.programs))
        #expect(!plan.containment.programs.contains("--no-warnings"))
        #expect(plan.containment.programFolders == [home.path + "/" + package])
        #expect(plan.containment.readable.contains(home.path + "/" + package))
    }

    @Test("An interpreter in a folder of many programs doesn't open the folder above it", arguments: [
        (".local/bin/node", nil, nil),
        ("bin/node", nil, nil),
        ("Library/pnpm/node", nil, nil),
        ("dotfiles/bin/node", "bin", "dotfiles/bin"),
        ("dotfiles/local/bin/node", ".local", "dotfiles/local"),
        (".node/24/bin/node", ".local/bin/node", ".node/24/bin/node"),
    ] as [(String, String?, String?)])
    func sharedFolder(file: String, link: String?, target: String?) throws {
        let home = try TestHome()
        let node = try home.write("binary", to: file, isProgram: true)
        if let link, let target { try home.link(link, to: home.path + "/" + target) }
        let start = AgentLaunchPlan.Start.script("/tmp/x.js", in: node, places: home.places)
        let above = ((node as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        #expect(start.readable == ["/tmp/x.js", file.hasPrefix(".node") ? above : above + "/lib"])
    }

    /// Plans Codex with a downloaded connector and Node.js.
    private func codexPlan(in home: TestHome) throws -> AgentLaunchPlan {
        try home.program("node", "binary")
        try home.write("//", to: "Library/Application Support/Brev/Connectors/codex/"
            + "\(AgentConnector.codex.version)/package/dist/index.js")
        let client = try #require(AgentClientCatalog.client(id: "codex"))
        return try AgentLaunchPlan.make(for: client, places: home.places, scratch: "/tmp/x", mailTool: nil)
    }

    @Test("Codex leaves out the user's own tool servers")
    func ownServers() throws {
        let home = try TestHome()
        try home.program("codex", "binary")
        try home.write("""
        model = "x"
        [mcp_servers.linear]
        url = "https://example.org"
          [mcp_servers.linear.env]
        [mcp_servers."my server"]
        [mcp_servers.brev]
        [mcp_serversx.other]
        """, to: ".codex/config.toml")
        let config = try #require(try codexPlan(in: home).environment["CODEX_CONFIG"])
        let json = try #require(try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])
        #expect(json["mcp_servers"] as? [String: [String: Bool]]
            == ["linear": ["enabled": false], "my server": ["enabled": false]])
        #expect(json["web_search"] as? String == "disabled")
        // In any other session the connector also has a conversation without these settings.
        #expect(AgentClientCatalog.client(id: "codex")?.sessionOptions == #"{"codex":{"ephemeral":true}}"#)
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
