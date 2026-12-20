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

/// Known local ACP CLI harness metadata and spawn/auth policy (Slice 6).
public struct ACPHarnessDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let command: String
    public let arguments: [String]
    public let authSummary: String
    public let installHint: String
    /// Environment keys dropped when subscription login is preferred over API-key overrides.
    public let subscriptionDroppedEnvKeys: [String]

    /// Creates a harness descriptor.
    public init(
        id: String,
        displayName: String,
        command: String,
        arguments: [String],
        authSummary: String,
        installHint: String,
        subscriptionDroppedEnvKeys: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.command = command
        self.arguments = arguments
        self.authSummary = authSummary
        self.installHint = installHint
        self.subscriptionDroppedEnvKeys = subscriptionDroppedEnvKeys
    }
}

/// Curated local CLI harness catalog and spawn builder for macOS `brev-agent-bridge`.
public enum ACPHarnessCatalog {
    public static let mistralVibeID = "mistral-vibe"
    public static let customID = "custom"

    /// Canonical known local CLI harnesses supported by Brev's ACP client.
    public static let knownHarnesses: [ACPHarnessDescriptor] = [
        ACPHarnessDescriptor(
            id: "opencode",
            displayName: "OpenCode",
            command: "opencode",
            arguments: ["acp"],
            authSummary: "Uses your OpenCode /connect providers (OpenCode Go/Zen, ChatGPT, Anthropic, etc.).",
            installHint: "brew install opencode"
        ),
        ACPHarnessDescriptor(
            id: mistralVibeID,
            displayName: "Mistral Vibe",
            command: "vibe-acp",
            arguments: [],
            authSummary: "Uses Vibe keyring (Le Chat Pro / Team) or ACP authenticate (vibe-setup).",
            installHint: "uv tool install mistral-vibe",
            subscriptionDroppedEnvKeys: ["MISTRAL_API_KEY"]
        ),
        ACPHarnessDescriptor(
            id: "antigravity",
            displayName: "Antigravity",
            command: "antigravity-acp",
            arguments: [],
            authSummary: "Uses your existing Antigravity login or ACP authenticate.",
            installHint: "Install Antigravity CLI (agy / antigravity-acp)"
        ),
        ACPHarnessDescriptor(
            id: "claude-code",
            displayName: "Claude Code",
            command: "claude-agent-acp",
            arguments: [],
            authSummary: "Uses your official Claude CLI login (Claude Pro/Max or API key).",
            installHint: "npm install -g @agentclientprotocol/claude-agent-acp"
        ),
        ACPHarnessDescriptor(
            id: "codex",
            displayName: "Codex CLI",
            command: "codex-acp",
            arguments: [],
            authSummary: "Uses your codex login ChatGPT Plus/Pro/Team/Enterprise session or API key.",
            installHint: "npm install -g @agentclientprotocol/codex-acp"
        ),
        ACPHarnessDescriptor(
            id: "gemini-cli",
            displayName: "Gemini CLI",
            command: "gemini",
            arguments: ["--experimental-acp"],
            authSummary: "Uses your Gemini CLI Google account or API key.",
            installHint: "npm install -g @google/gemini-cli"
        ),
        ACPHarnessDescriptor(
            id: "goose",
            displayName: "Goose",
            command: "goose",
            arguments: ["acp"],
            authSummary: "Uses your local Goose provider configuration.",
            installHint: "brew install block-goose-cli"
        ),
    ]

    /// Returns the descriptor matching `id`, if known.
    public static func descriptor(for id: String) -> ACPHarnessDescriptor? {
        knownHarnesses.first { $0.id == id }
    }

    /// Builds a sanitized `ACPBridgeSpawnSpec` honoring Mistral Vibe's subscription-over-env-key guard.
    public static func spawnSpec(
        sessionID: String,
        harnessID: String,
        detectedAgent: ACPBridgeDetectedAgent? = nil,
        settings: LocalACPAgentSettings
    ) -> ACPBridgeSpawnSpec? {
        if harnessID == customID {
            let trimmedCommand = settings.customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCommand.isEmpty else { return nil }
            let args = splitArguments(settings.customArguments)
            return ACPBridgeSpawnSpec(
                sessionID: sessionID,
                command: trimmedCommand,
                arguments: args
            )
        }

        let descriptor = descriptor(for: harnessID)
        let command = detectedAgent?.resolvedPath
            ?? detectedAgent?.command
            ?? descriptor?.command
        guard let command, !command.isEmpty else { return nil }
        let arguments = detectedAgent?.arguments ?? descriptor?.arguments ?? []

        var droppedEnv: [String] = []
        if harnessID == mistralVibeID, settings.mistralVibePreferSubscriptionAuth {
            // Prevent a shell-exported MISTRAL_API_KEY from silently overriding Vibe's Le Chat subscription keyring.
            droppedEnv.append("MISTRAL_API_KEY")
        }

        return ACPBridgeSpawnSpec(
            sessionID: sessionID,
            command: command,
            arguments: arguments,
            droppedEnvironmentKeys: droppedEnv
        )
    }

    /// Splits a simple space-separated argument string (supporting quoted segments) for custom ACP commands.
    public static func splitArguments(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoteChar: Character?
        for char in raw {
            if let activeQuote = quoteChar {
                if char == activeQuote {
                    quoteChar = nil
                } else {
                    current.append(char)
                }
            } else if char == "\"" || char == "'" {
                quoteChar = char
            } else if char.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}

/// Device-local settings for Brev's optional macOS ACP CLI agent bridge.
///
/// Off by default, stored only on this Mac, and excluded from iCloud sync and `.brevbackup`.
public struct LocalACPAgentSettings: Codable, Equatable, Sendable {
    public enum Key {
        public static let settings = "ai.acp.localBridgeSettings.v1"
    }

    public var isBridgeListenerEnabled: Bool
    public var activeHarnessID: String?
    public var customCommand: String
    public var customArguments: String
    public var mistralVibePreferSubscriptionAuth: Bool
    /// Explicit set of accounts participating in the active ACP harness route (`nil` means all accounts
    /// until an individual account opts out or explicit scoping is recorded).
    public var participatingAccountIDs: Set<String>?

    /// Default off-by-default device-local ACP settings.
    public static let defaults = LocalACPAgentSettings(
        isBridgeListenerEnabled: false,
        activeHarnessID: nil,
        customCommand: "",
        customArguments: "",
        mistralVibePreferSubscriptionAuth: true,
        participatingAccountIDs: nil
    )

    /// Creates local ACP agent settings.
    public init(
        isBridgeListenerEnabled: Bool = false,
        activeHarnessID: String? = nil,
        customCommand: String = "",
        customArguments: String = "",
        mistralVibePreferSubscriptionAuth: Bool = true,
        participatingAccountIDs: Set<String>? = nil
    ) {
        self.isBridgeListenerEnabled = isBridgeListenerEnabled
        self.activeHarnessID = activeHarnessID
        self.customCommand = customCommand
        self.customArguments = customArguments
        self.mistralVibePreferSubscriptionAuth = mistralVibePreferSubscriptionAuth
        self.participatingAccountIDs = participatingAccountIDs
    }

    private enum CodingKeys: String, CodingKey {
        case isBridgeListenerEnabled
        case activeHarnessID
        case customCommand
        case customArguments
        case mistralVibePreferSubscriptionAuth
        case participatingAccountIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isBridgeListenerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isBridgeListenerEnabled) ?? false
        activeHarnessID = try container.decodeIfPresent(String.self, forKey: .activeHarnessID)
        customCommand = try container.decodeIfPresent(String.self, forKey: .customCommand) ?? ""
        customArguments = try container.decodeIfPresent(String.self, forKey: .customArguments) ?? ""
        mistralVibePreferSubscriptionAuth =
            try container.decodeIfPresent(Bool.self, forKey: .mistralVibePreferSubscriptionAuth) ?? true
        participatingAccountIDs = try container.decodeIfPresent(Set<String>.self, forKey: .participatingAccountIDs)
    }

    /// Returns whether `accountID` should be routed to the active ACP harness.
    public func includes(accountID: String) -> Bool {
        guard let activeHarnessID, !activeHarnessID.isEmpty else { return false }
        guard let participatingAccountIDs else { return true }
        return participatingAccountIDs.contains(accountID)
    }

    /// Removes `accountID` from ACP route participation, returning `true` if at least one sibling account still participates.
    @discardableResult
    public mutating func exclude(
        accountID: String,
        knownAccountIDs: some Collection<String>
    ) -> Bool {
        guard activeHarnessID != nil else {
            participatingAccountIDs = nil
            return false
        }
        var remaining = participatingAccountIDs ?? Set(knownAccountIDs)
        remaining.remove(accountID)
        if remaining.isEmpty {
            activeHarnessID = nil
            participatingAccountIDs = nil
            return false
        }
        participatingAccountIDs = remaining
        return true
    }

    /// Loads local ACP settings from `defaults`.
    public static func load(from defaults: UserDefaults = .standard) -> LocalACPAgentSettings {
        guard let data = defaults.data(forKey: Key.settings),
              let decoded = try? JSONDecoder().decode(LocalACPAgentSettings.self, from: data)
        else { return .defaults }
        return decoded
    }

    /// Persists local ACP settings to `defaults`.
    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Key.settings)
    }
}

/// Result of probing a user-run OpenAI-compatible loopback HTTP server (Ollama / LM Studio).
public struct ACPLocalServerDetection: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let baseURL: URL
    public let isReachable: Bool
    public let modelCount: Int
    public let modelIDs: [String]

    /// Creates a loopback local-server probe result.
    public init(
        id: String,
        displayName: String,
        baseURL: URL,
        isReachable: Bool,
        modelCount: Int,
        modelIDs: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.isReachable = isReachable
        self.modelCount = modelCount
        self.modelIDs = modelIDs
    }
}

/// Strictly loopback-only (`127.0.0.1` / `localhost`) probe for already-running OpenAI-compatible
/// local servers (such as Ollama on `127.0.0.1:11434` or LM Studio on `127.0.0.1:1234`),
/// requiring zero companion bridge.
///
/// Invoked ONLY on explicit user button press — never runs in the background.
public enum ACPLocalServerProbe {
    public static let ollamaLocalURL = URL(string: "http://127.0.0.1:11434/v1")!
    public static let lmStudioLocalURL = URL(string: "http://127.0.0.1:1234/v1")!

    /// Verifies that `url` targets strictly a loopback host (`127.0.0.1`, `localhost`, or `::1`).
    public static func isStrictlyLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    /// Probes Ollama and LM Studio OpenAI-compatible servers on loopback only.
    public static func probeKnownLocalServers(
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) async -> [ACPLocalServerDetection] {
        let targets: [(id: String, name: String, url: URL)] = [
            ("ollama", "Ollama (127.0.0.1:11434)", ollamaLocalURL),
            ("lm-studio", "LM Studio (127.0.0.1:1234)", lmStudioLocalURL),
        ]
        var results: [ACPLocalServerDetection] = []
        for target in targets {
            let result = await probe(
                id: target.id,
                displayName: target.name,
                baseURL: target.url,
                urlSession: urlSession
            )
            results.append(result)
        }
        return results
    }

    /// Probes a single loopback server's `/models` endpoint; fails closed on non-loopback hosts.
    public static func probe(
        id: String,
        displayName: String,
        baseURL: URL,
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) async -> ACPLocalServerDetection {
        guard isStrictlyLoopback(baseURL) else {
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: false,
                modelCount: 0
            )
        }
        let modelsURL = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 2.5
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200 ..< 300).contains(http.statusCode)
            else {
                return ACPLocalServerDetection(
                    id: id,
                    displayName: displayName,
                    baseURL: baseURL,
                    isReachable: false,
                    modelCount: 0
                )
            }
            let models = try AIProviderModelDiscovery.parseModels(data: data, kind: .customOpenAICompatible)
            guard !models.isEmpty else {
                return ACPLocalServerDetection(
                    id: id,
                    displayName: displayName,
                    baseURL: baseURL,
                    isReachable: false,
                    modelCount: 0,
                    modelIDs: []
                )
            }
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: true,
                modelCount: models.count,
                modelIDs: models.map(\.id)
            )
        } catch {
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: false,
                modelCount: 0
            )
        }
    }
}
