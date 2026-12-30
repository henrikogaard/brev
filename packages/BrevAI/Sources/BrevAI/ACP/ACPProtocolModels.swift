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

/// Agent identity returned by ACP `initialize`.
public struct ACPInitializeResult: Equatable, Sendable {
    public let protocolVersion: Int
    public let agentName: String?
    public let agentVersion: String?
    /// Methods that may use the ACP authenticate request. Terminal commands are never imported.
    public let authenticationMethods: [String]
    /// Whether the app can check its existing sign-in without prompting.
    public let supportsAuthenticationStatus: Bool
    /// Whether the app can release one session while the process stays warm.
    public let supportsSessionClose: Bool

    /// Creates a parsed ACP initialization result.
    public init(
        protocolVersion: Int,
        agentName: String? = nil,
        agentVersion: String? = nil,
        authenticationMethods: [String] = [],
        supportsAuthenticationStatus: Bool = false,
        supportsSessionClose: Bool = false
    ) {
        self.protocolVersion = protocolVersion
        self.agentName = agentName
        self.agentVersion = agentVersion
        self.authenticationMethods = authenticationMethods
        self.supportsAuthenticationStatus = supportsAuthenticationStatus
        self.supportsSessionClose = supportsSessionClose
    }
}

/// Stdio MCP server definition attached to ACP `session/new`.
///
/// Brev attaches ONLY its bundled `Contents/Helpers/brev-mcp --socket <mcp.sock>` server.
public struct ACPMCPServerSpec: Codable, Equatable, Sendable {
    public let name: String
    public let command: String
    public let args: [String]

    /// Creates an ACP MCP server descriptor.
    public init(name: String, command: String, args: [String]) {
        self.name = name
        self.command = command
        self.args = args
    }

    /// Standard MCP server entry pointing strictly at Brev's bundled `brev-mcp` stdio bridge.
    public static func brevMCP(
        helperPath: String,
        socketPath: String,
        sessionToken: String? = nil
    ) -> ACPMCPServerSpec {
        var args = ["--socket", socketPath]
        if let sessionToken, !sessionToken.isEmpty {
            args.append(contentsOf: ["--session-token", sessionToken])
        }
        return ACPMCPServerSpec(
            name: "brev",
            command: helperPath,
            args: args
        )
    }
}

/// Errors from talking to a local agent.
public enum ACPError: Error, LocalizedError, Equatable, Sendable {
    /// The agent is gone, for example because Brev stopped it.
    case transportClosed
    /// The agent ended on its own, with these last words.
    case stopped(String)
    case invalidJSONRPC(String)
    case remoteError(code: Int, message: String)
    case sessionNotInitialized
    /// The user has to sign in to the agent first, in the agent itself.
    case signInRequired
    /// The catalog ID identifies a trusted, app-specific recovery instruction.
    case providerSignIn(String)
    /// Gemini CLI could not launch a subprocess during initialization.
    case geminiLaunchBlocked
    /// The client and agent have no common ACP version.
    case incompatibleProtocol
    /// Brev could not connect to its own mail tools without granting access to any account.
    case mailToolsUnavailable
    /// The agent stopped responding during a particular RPC.
    case timedOut(String)
    /// The agent runs but says nothing, like a program that isn't an agent.
    case noAnswer

    /// A command the user can paste into Terminal. Never copy a command, URL or credential
    /// supplied by the agent. Antigravity shares the macOS Keychain across settings folders.
    public var signInCommand: String? {
        switch self {
        case .providerSignIn("mistral-vibe"): "vibe-acp --setup"
        case .providerSignIn("antigravity"): "agy acp --login"
        case .providerSignIn("gemini-cli"): "gemini"
        case .providerSignIn("codex"): "codex login"
        default: nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .transportClosed, .stopped(""):
            String(localized: "The assistant app stopped. Try again.", bundle: .module)
        case .stopped(let detail):
            String(localized: "The assistant app stopped: \(detail)", bundle: .module)
        case .invalidJSONRPC(let detail):
            String(localized: "The assistant app sent an answer Brev can't read: \(detail)", bundle: .module)
        case .remoteError(let code, ""):
            String(localized: "The assistant app reported a problem (error \(String(code))).", bundle: .module)
        case .remoteError(_, let message):
            String(localized: "The assistant app reported a problem: \(message)", bundle: .module)
        case .sessionNotInitialized:
            String(localized: "The conversation was reset. Try again.", bundle: .module)
        case .providerSignIn("mistral-vibe"):
            String(localized: "Run vibe-acp --setup in Terminal to sign in to Mistral Vibe, then try again.", bundle: .module)
        case .providerSignIn("antigravity"):
            String(
                localized: "Run agy acp --login in Terminal, then try again. Brev uses a separate settings folder and needs a sign-in available in Keychain.",
                bundle: .module
            )
        case .providerSignIn("gemini-cli"):
            String(localized: "Open Gemini CLI in Terminal, sign in with Google, then try again.", bundle: .module)
        case .geminiLaunchBlocked:
            String(
                localized: "Gemini CLI tried to start a blocked process. Set privacy.usageStatisticsEnabled to false in ~/.gemini/settings.json, then try again.",
                bundle: .module
            )
        case .providerSignIn("codex"):
            String(localized: "Run codex login in Terminal to sign in, then try again.", bundle: .module)
        case .providerSignIn, .signInRequired:
            String(
                localized: "The assistant app isn't signed in. Open it in Terminal, sign in there and try again.",
                bundle: .module
            )
        case .incompatibleProtocol:
            String(
                localized: "This assistant needs a different ACP version. Check for updates to Brev and the assistant.",
                bundle: .module
            )
        case .mailToolsUnavailable:
            String(
                localized: "Brev couldn't connect to its mail tools. Reopen Brev and check the connection again.",
                bundle: .module
            )
        case .timedOut("initialize"):
            String(
                localized: "The assistant started but didn't answer the ACP handshake. Check the app or connector and try again.",
                bundle: .module
            )
        case .timedOut("auth/status"), .timedOut("authenticate"):
            String(localized: "The assistant couldn't check your sign-in in time. Try again.", bundle: .module)
        case .timedOut("session/prompt"):
            String(localized: "The assistant stopped responding. Try sending your question again.", bundle: .module)
        case .timedOut("start"):
            String(localized: "Brev's helper couldn't start the assistant in time. Try again.", bundle: .module)
        case .timedOut:
            String(localized: "The assistant didn't finish opening the conversation. Try again.", bundle: .module)
        case .noAnswer:
            String(
                localized: "The assistant app didn't answer. Check in Terminal that it works and that you're signed in, then try again.",
                bundle: .module
            )
        }
    }
}
