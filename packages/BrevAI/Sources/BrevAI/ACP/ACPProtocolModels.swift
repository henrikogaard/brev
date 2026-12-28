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

    /// Creates a parsed ACP initialization result.
    public init(
        protocolVersion: Int,
        agentName: String? = nil,
        agentVersion: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.agentName = agentName
        self.agentVersion = agentVersion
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
    /// The agent runs but says nothing, like a program that isn't an agent.
    case noAnswer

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
        case .signInRequired:
            String(
                localized: "The assistant app isn't signed in. Open it in Terminal, sign in there and try again.",
                bundle: .module
            )
        case .noAnswer:
            String(
                localized: "The assistant app didn't answer. Check in Terminal that it works and that you're signed in, then try again.",
                bundle: .module
            )
        }
    }
}
