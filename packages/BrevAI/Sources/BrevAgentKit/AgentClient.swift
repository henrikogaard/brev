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
import Foundation

/// An AI assistant on this Mac that Brev can talk to over the Agent Client Protocol (ACP).
public struct AgentClient: Identifiable, Equatable, Sendable {
    /// A program, and the arguments that make it speak ACP.
    struct Command: Equatable, Sendable {
        let program: String
        var arguments: [String] = []
    }

    /// What a client uses in the home folder. A trailing `*` matches every name that starts the same way.
    struct Folders: Equatable, Sendable {
        /// The client's own folders, which it may read and write.
        var own: [String] = []
        /// Settings among those folders. A client that Brev starts can read them, never change them.
        var settings: [String] = []
        /// Other folders it may only read.
        var readable: [String] = []
    }

    /// Stable identifier, also used in stored settings.
    public let id: String
    /// Product name.
    public let name: String
    /// Who makes it.
    public let maker: String
    /// Where to get the client.
    public let website: URL?
    /// Extra options for `session/new`, as a JSON object. They switch off the client's own tools.
    public let sessionOptions: String?
    /// Programs that speak ACP themselves, best first.
    let commands: [Command]
    /// The connector for a client that does not speak ACP itself.
    let connector: AgentConnector?
    let folders: Folders
    /// System programs the client needs, such as the one that reads its sign-in from the keychain.
    let helpers: [String]
    /// Settings passed as environment variables. `{scratch}` becomes the client's empty work folder and
    /// `{noOwnServers}` the settings that switch off what ``ownServers`` lists.
    let environment: [String: String]
    /// The settings file that lists the user's own tool servers, for a client that has to be told by name to leave
    /// them out. Text in a mail must not reach them.
    let ownServers: String?

    init(
        id: String,
        name: String,
        maker: String = "",
        website: String,
        commands: [Command] = [],
        connector: AgentConnector? = nil,
        folders: Folders? = nil,
        helpers: [String] = [AgentClient.keychainReader],
        environment: [String: String] = [:],
        ownServers: String? = nil,
        sessionOptions: String? = nil
    ) {
        self.id = id
        self.name = name
        self.maker = maker
        self.website = URL(string: website)
        self.commands = commands
        self.connector = connector
        self.folders = folders ?? .usual(for: commands.first?.program ?? id)
        self.helpers = helpers
        self.environment = environment
        self.ownServers = ownServers
        self.sessionOptions = sessionOptions
    }

    static let keychainReader = "/usr/bin/security"

    /// The server its connector is downloaded from, or `nil` for a client that needs none.
    public var connectorHost: String? { connector?.download?.url.host() }
}

extension AgentClient.Folders {
    /// The places a command-line program normally keeps its files.
    static func usual(for program: String) -> Self {
        let name = program.hasSuffix("-acp") ? String(program.dropLast(4)) : program
        return Self(own: [
            ".\(name)", ".config/\(name)", ".cache/\(name)", ".local/share/\(name)", ".local/state/\(name)",
            "Library/Application Support/\(name)", "Library/Caches/\(name)", "Library/Keychains",
        ])
    }

    /// The folders of a command the user has typed. The name decides which they are, so a program gets them only if
    /// it was installed. Brev could have written any other file itself and called it `ssh`.
    static func typed(_ program: String, places: AgentPlaces) -> Self {
        let name = (program as NSString).lastPathComponent
        return places.hasInstalled(program) && !generalTools.contains(name.lowercased()) ? .usual(for: name) : Self()
    }

    /// Tools whose folders hold keys, or settings that make other programs run something.
    private static let generalTools: Set = ["bash", "emacs", "fish", "git", "nvim", "ssh", "tmux", "vim", "zsh"]
}

/// The clients Brev knows by name.
public enum AgentClientCatalog {
    /// Name of Brev's mail tools in every client.
    public static let toolServer = "brev"

    /// Every known client, the most common first.
    public static let all: [AgentClient] = tested + others

    /// Returns the client with `id`.
    public static func client(id: String) -> AgentClient? {
        all.first { $0.id == id }
    }

    /// Identifier for a program that Brev found by its `-acp` name.
    static let foundPrefix = "program:"

    /// A client for an installed program that is not in the catalog but has the usual `-acp` name.
    static func found(program: String) -> AgentClient {
        let words = program.dropLast(4).split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return AgentClient(
            id: foundPrefix + program,
            name: words.joined(separator: " "),
            website: "https://agentclientprotocol.com",
            commands: [.init(program: program)]
        )
    }

    /// Returns a known client, or the one an identifier from ``found(program:)`` stands for.
    public static func resolve(id: String) -> AgentClient? {
        if let client = client(id: id) { return client }
        guard id.hasPrefix(foundPrefix) else { return nil }
        let program = String(id.dropFirst(foundPrefix.count))
        guard program.hasSuffix("-acp"), program.count > 4, !program.contains("/") else { return nil }
        return found(program: program)
    }

    // MARK: Clients whose limits are tested

    private static let tested: [AgentClient] = [
        AgentClient(
            id: "opencode",
            name: "OpenCode",
            maker: "Anomaly",
            website: "https://opencode.ai",
            commands: [.init(program: "opencode", arguments: ["acp"])],
            folders: .init(
                own: [
                    ".opencode", ".config/opencode", ".local/share/opencode", ".cache/opencode", ".local/state/opencode",
                ],
                settings: [".opencode", ".config/opencode"]
            ),
            helpers: [],
            environment: [
                "OPENCODE_CONFIG_CONTENT": #"{"permission":{"*":"deny","brev_*":"allow"}}"#,
                "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
                "OPENCODE_DISABLE_CLAUDE_CODE": "1",
                "OPENCODE_DISABLE_AUTOUPDATE": "1",
            ]
        ),
        AgentClient(
            id: "claude-code",
            name: "Claude Code",
            maker: "Anthropic",
            website: "https://claude.com/product/claude-code",
            connector: .claude,
            folders: .init(
                own: [".claude", ".claude.json*", ".local/share/claude", "Library/Keychains"],
                settings: [
                    ".claude/settings.json", ".claude/settings.local.json", ".claude/CLAUDE.md", ".claude/hooks",
                    ".claude/commands", ".claude/agents", ".claude/skills", ".claude/plugins", ".local/share/claude",
                ]
            ),
            environment: [
                "CLAUDE_CODE_TMPDIR": "{scratch}/tmp",
                "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            ],
            sessionOptions: """
            {"disableBuiltInTools":true,"claudeCode":{"options":{"settingSources":[],"strictMcpConfig":true,\
            "skills":[],"tools":[],"allowedTools":["mcp__brev__*"],"allowDangerouslySkipPermissions":false,\
            "settings":{"disableAllHooks":true}}}}
            """
        ),
        AgentClient(
            id: "codex",
            name: "Codex",
            maker: "OpenAI",
            website: "https://openai.com/codex/",
            connector: .codex,
            folders: .init(
                own: [".codex", "Library/Keychains"],
                settings: [
                    ".codex/config.toml", ".codex/hooks.json", ".codex/AGENTS.md", ".codex/rules", ".codex/skills",
                    ".codex/packages",
                ]
            ),
            environment: [
                "INITIAL_AGENT_MODE": "read-only",
                // Brev's tools win over a server the user has called the same.
                "DISABLE_MCP_CONFIG_FILTERING": "true",
                "CODEX_CONFIG": """
                {"mcp_servers":{noOwnServers},"web_search":"disabled","features":{"shell_tool":false,"unified_exec":false,"apps":false,\
                "browser_use":false,"computer_use":false,"image_generation":false,"plugins":false,"hooks":false,\
                "view_image":false}}
                """,
            ],
            ownServers: ".codex/config.toml",
            // For any other session the connector has a second conversation, to name it, and that one gets the user's
            // connected apps. Codex doesn't store a temporary session either.
            sessionOptions: #"{"codex":{"ephemeral":true}}"#
        ),
        AgentClient(
            id: "mistral-vibe",
            name: "Mistral Vibe",
            maker: "Mistral AI",
            website: "https://mistral.ai/products/vibe",
            commands: [.init(program: "vibe-acp")],
            folders: .init(
                own: [".vibe", "Library/Keychains"],
                settings: [
                    ".vibe/config.toml", ".vibe/AGENTS.md", ".vibe/agents", ".vibe/skills", ".vibe/tools",
                    ".vibe/plugins",
                ],
                readable: [".agents/skills"]
            ),
            environment: ["VIBE_ENABLED_TOOLS": #"["brev_*"]"#, "VIBE_ENABLE_CONNECTORS": "false"]
        ),
        AgentClient(
            id: "antigravity",
            name: "Antigravity",
            maker: "Google",
            website: "https://antigravity.google",
            // With an empty settings folder it brings neither the user's own tool servers nor saved approvals.
            commands: [.init(program: "agy", arguments: ["acp", "--gemini-dir", "{scratch}/state"])],
            folders: .init(own: ["Library/Keychains"]),
            sessionOptions: #"{"antigravity":{"eagerMcpServers":["brev"]}}"#
        ),
        AgentClient(
            id: "grok",
            name: "Grok Build",
            maker: "xAI",
            website: "https://x.ai/cli",
            commands: [.init(program: "grok", arguments: ["agent", "--no-leader", "stdio"])],
            folders: .init(
                own: [".grok", "Library/Keychains"],
                settings: [
                    ".grok/config.toml", ".grok/bin", ".grok/downloads", ".grok/hooks", ".grok/plugins",
                    ".grok/installed-plugins", ".grok/skills", ".grok/agents", ".grok/rules",
                ]
            ),
            environment: [
                "GROK_CONFIG": #"{"disable_web_search":true}"#,
                "GROK_DISABLE_AUTOUPDATER": "1",
                "GROK_MEMORY": "0",
                "GROK_CLAUDE_HOOKS_ENABLED": "0",
                "GROK_CLAUDE_MCPS_ENABLED": "0",
                "GROK_CURSOR_HOOKS_ENABLED": "0",
                "GROK_CURSOR_MCPS_ENABLED": "0",
            ],
            // Grok reaches every connected tool through these two.
            sessionOptions: """
            {"agentProfile":{"name":"brev","description":"Mail assistant in Brev","tools":["search_tool","use_tool"]}}
            """
        ),
        AgentClient(
            id: "devin",
            name: "Devin",
            maker: "Cognition",
            website: "https://docs.devin.ai/cli",
            commands: [.init(program: "devin", arguments: ["acp", "--process-model", "in-process"])],
            folders: .init(
                own: [
                    ".config/devin", ".local/share/devin", ".cache/devin", ".local/state/devin", "Library/Keychains",
                ],
                settings: [
                    ".config/devin", ".local/share/devin/cli/_versions", ".local/share/devin/mcp",
                    ".cache/devin/cli/tools",
                ]
            )
        ),
    ]

    // MARK: Other clients from the open ACP registry

    private static let others: [AgentClient] = [
        AgentClient(
            id: "gemini-cli",
            name: "Gemini CLI",
            maker: "Google",
            website: "https://geminicli.com",
            commands: [.init(program: "gemini", arguments: ["--acp"])],
            folders: .init(
                own: [".gemini", "Library/Keychains"],
                settings: [".gemini/settings.json", ".gemini/GEMINI.md", ".gemini/extensions", ".gemini/skills"]
            ),
            // Gemini's launcher otherwise tries to start a second Node process before reading ACP.
            environment: ["GEMINI_CLI_NO_RELAUNCH": "1"]
        ),
        AgentClient(
            id: "copilot",
            name: "GitHub Copilot",
            maker: "GitHub",
            website: "https://github.com/features/copilot/cli/",
            commands: [.init(program: "copilot", arguments: ["--acp"])]
        ),
        AgentClient(
            id: "cursor",
            name: "Cursor",
            maker: "Anysphere",
            website: "https://cursor.com/cli",
            commands: [.init(program: "cursor-agent", arguments: ["acp"])],
            folders: .init(own: [".cursor", ".config/cursor", ".local/share/cursor-agent", "Library/Keychains"])
        ),
        AgentClient(
            id: "goose",
            name: "Goose",
            maker: "Block",
            website: "https://block.github.io/goose/",
            commands: [.init(program: "goose", arguments: ["acp"])],
            environment: ["GOOSE_MODE": "approve"]
        ),
        AgentClient(
            id: "kimi",
            name: "Kimi Code",
            maker: "Moonshot AI",
            website: "https://moonshotai.github.io/kimi-code/",
            commands: [.init(program: "kimi", arguments: ["acp"])]
        ),
        AgentClient(
            id: "qwen-code",
            name: "Qwen Code",
            maker: "Alibaba",
            website: "https://qwenlm.github.io/qwen-code-docs/",
            commands: [.init(program: "qwen", arguments: ["--acp"])]
        ),
        AgentClient(
            id: "kilo",
            name: "Kilo",
            maker: "Kilo Code",
            website: "https://kilo.ai/",
            commands: [.init(program: "kilo", arguments: ["acp"])]
        ),
        AgentClient(
            id: "kiro",
            name: "Kiro",
            maker: "Amazon",
            website: "https://kiro.dev",
            commands: [.init(program: "kiro-cli", arguments: ["acp"])],
            folders: .init(own: [".kiro", "Library/Application Support/kiro-cli", "Library/Keychains"])
        ),
        AgentClient(
            id: "cline",
            name: "Cline",
            maker: "Cline Bot",
            website: "https://cline.bot/cli",
            commands: [.init(program: "cline", arguments: ["--acp"])]
        ),
        AgentClient(
            id: "auggie",
            name: "Auggie",
            maker: "Augment Code",
            website: "https://www.augmentcode.com/",
            commands: [.init(program: "auggie", arguments: ["--acp"])],
            folders: .init(own: [".augment", "Library/Keychains"])
        ),
    ]
}
#endif
