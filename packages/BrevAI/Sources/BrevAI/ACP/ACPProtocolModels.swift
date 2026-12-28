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
#if os(macOS)
import Darwin
#endif

/// Resolves bundle-isolated Unix domain socket paths and helper locations for
/// Brev's app-sandbox-safe `brev-agent-bridge` (Slice 5).
///
/// Mirrors `AgentAccessSocketConfiguration` (`mcp.sock`): zero TCP/UDP ports,
/// strict `0600` socket / `0700` parent permissions, same-UID `getpeereid` checks
/// on both ends, and strict `<= 100`-byte `sun_path` enforcement.
public enum ACPBridgeSocketConfiguration {
    public static let appGroupIdentifier = "group.eu.brevmail.brev"
    public static let stableBundleIdentifier = "eu.brevmail.brev"
    public static let launchAgentLabel = "eu.brevmail.agent-bridge"
    public static let maxSocketPathUTF8Bytes = 100

    /// Computes the bundle-isolated `acp-bridge.sock` path within the 104-byte `sun_path` limit.
    public static func defaultSocketURL(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        groupContainerURL: URL? = nil,
        temporaryDirectoryURL: URL? = nil
    ) -> URL {
        let names = socketFileNames(forBundleIdentifier: bundleIdentifier)
        #if os(macOS)
        let fallbackBase = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent(appGroupIdentifier, isDirectory: true)
        #else
        let fallbackBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        let groupContainer = groupContainerURL
            ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
            ?? fallbackBase

        for filename in [names.primary, names.compact] {
            let candidate = groupContainer.appendingPathComponent(filename, isDirectory: false)
            if candidate.path.utf8.count <= maxSocketPathUTF8Bytes {
                return candidate
            }
        }

        let tempBase = temporaryDirectoryURL ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        #if os(macOS)
        let uid = getuid()
        #else
        let uid: UInt32 = 0
        #endif
        let tempCandidate = tempBase
            .appendingPathComponent("ba-\(uid)-\(names.shortTag).sock", isDirectory: false)
        if tempCandidate.path.utf8.count <= maxSocketPathUTF8Bytes {
            return tempCandidate
        }

        return URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("ba-\(uid)", isDirectory: true)
            .appendingPathComponent("\(names.shortTag).sock", isDirectory: false)
    }

    /// Default path to the bundled `brev-agent-bridge` helper inside `Brev.app`.
    public static func defaultHelperPath(bundle: Bundle = .main) -> String {
        if let helper = bundle.url(forAuxiliaryExecutable: "brev-agent-bridge")?.path {
            return helper
        }
        let helpersCandidate = bundle.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("brev-agent-bridge", isDirectory: false)
        if FileManager.default.isExecutableFile(atPath: helpersCandidate.path) {
            return helpersCandidate.path
        }
        return "/Applications/Brev.app/Contents/Helpers/brev-agent-bridge"
    }

    /// One-line Terminal command installing and launching the user LaunchAgent bridge.
    public static func installCommand(
        helperPath: String = defaultHelperPath(),
        socketPath: String? = nil
    ) -> String {
        let escapedHelper = shellQuoted(helperPath)
        if let socketPath, !socketPath.isEmpty {
            return "\(escapedHelper) install --socket \(shellQuoted(socketPath))"
        }
        return "\(escapedHelper) install"
    }

    /// One-line Terminal command removing the user LaunchAgent bridge cleanly.
    public static func uninstallCommand(helperPath: String = defaultHelperPath()) -> String {
        "\(shellQuoted(helperPath)) uninstall"
    }

    private static func shellQuoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func socketFileNames(
        forBundleIdentifier bundleID: String?
    ) -> (primary: String, compact: String, shortTag: String) {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == stableBundleIdentifier {
            return ("acp-bridge.sock", "ab.sock", "s")
        }
        if trimmed.hasSuffix(".nightly") {
            return ("acp-bridge-nightly.sock", "ab-n.sock", "n")
        }
        let hash = fnv1a6Hex(trimmed)
        return ("acp-bridge-\(hash).sock", "ab-\(hash).sock", hash)
    }

    private static func fnv1a6Hex(_ input: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in input.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(format: "%06x", hash & 0x00FF_FFFF)
    }
}

// MARK: - Bridge multiplexer models

/// Handshake payload sent by `brev-agent-bridge` immediately upon connecting to `acp-bridge.sock`.
public struct ACPBridgeHello: Codable, Equatable, Sendable {
    public let bridgeVersion: String
    public let bridgePID: Int32
    public let protocolVersion: Int

    /// Creates a bridge handshake announcement.
    public init(bridgeVersion: String, bridgePID: Int32, protocolVersion: Int = 1) {
        self.bridgeVersion = bridgeVersion
        self.bridgePID = bridgePID
        self.protocolVersion = protocolVersion
    }
}

/// Detection result for one known local ACP CLI harness reported by `bridge/detect_agents`.
public struct ACPBridgeDetectedAgent: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let command: String
    public let arguments: [String]
    public let resolvedPath: String?
    public let isInstalled: Bool
    public let installHint: String?

    /// Creates a detected-agent entry.
    public init(
        id: String,
        displayName: String,
        command: String,
        arguments: [String],
        resolvedPath: String?,
        isInstalled: Bool,
        installHint: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.command = command
        self.arguments = arguments
        self.resolvedPath = resolvedPath
        self.isInstalled = isInstalled
        self.installHint = installHint
    }
}

/// Launch specification sent over `bridge/spawn_agent` to start an ACP CLI child process.
public struct ACPBridgeSpawnSpec: Codable, Equatable, Sendable {
    public let sessionID: String
    public let command: String
    public let arguments: [String]
    /// Environment variable keys to remove from the child process (for example `MISTRAL_API_KEY`
    /// when the user explicitly selects Mistral Vibe subscription auth over API key override).
    public let droppedEnvironmentKeys: [String]
    /// Extra environment variables passed to the spawned child process.
    public let extraEnvironment: [String: String]

    /// Creates an agent spawn request for `brev-agent-bridge`.
    public init(
        sessionID: String,
        command: String,
        arguments: [String] = [],
        droppedEnvironmentKeys: [String] = [],
        extraEnvironment: [String: String] = [:]
    ) {
        self.sessionID = sessionID
        self.command = command
        self.arguments = arguments
        self.droppedEnvironmentKeys = droppedEnvironmentKeys
        self.extraEnvironment = extraEnvironment
    }
}

// MARK: - ACP JSON-RPC 2.0 protocol models

/// Auth method advertised by an ACP agent during `initialize`.
public struct ACPAuthMethod: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String?

    /// Creates an ACP auth method descriptor.
    public init(id: String, name: String, description: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
    }
}

/// Agent identity and auth methods returned by ACP `initialize`.
public struct ACPInitializeResult: Equatable, Sendable {
    public let protocolVersion: Int
    public let agentName: String?
    public let agentVersion: String?
    public let authMethods: [ACPAuthMethod]

    /// Creates a parsed ACP initialization result.
    public init(
        protocolVersion: Int,
        agentName: String? = nil,
        agentVersion: String? = nil,
        authMethods: [ACPAuthMethod] = []
    ) {
        self.protocolVersion = protocolVersion
        self.agentName = agentName
        self.agentVersion = agentVersion
        self.authMethods = authMethods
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

/// Errors produced by `ACPClient` or `ACPBridgeHost`.
public enum ACPError: Error, LocalizedError, Equatable, Sendable {
    case bridgeNotConnected
    case transportClosed
    case invalidJSONRPC(String)
    case remoteError(code: Int, message: String)
    case sessionNotInitialized
    /// The agent isn't installed, or isn't set up in Settings.
    case agentUnavailable
    case authenticationRequired([ACPAuthMethod])

    public var errorDescription: String? {
        switch self {
        case .bridgeNotConnected:
            return String(
                localized: "Brev can't reach its helper for AI agents. Check the agent in Settings → AI Writer.",
                bundle: .module
            )
        case .transportClosed:
            return String(localized: "The agent stopped unexpectedly. Try again.", bundle: .module)
        case .invalidJSONRPC(let detail):
            return String(localized: "The agent sent an answer Brev can't read: \(detail)", bundle: .module)
        case .remoteError(_, let message):
            return String(localized: "The agent answered with an error: \(message)", bundle: .module)
        case .sessionNotInitialized:
            return String(localized: "The agent isn't ready yet. Try again.", bundle: .module)
        case .agentUnavailable:
            return String(
                localized: "This agent isn't installed or isn't set up. Check it in Settings → AI Writer.",
                bundle: .module
            )
        case .authenticationRequired:
            return String(localized: "Sign in to this agent first, in Settings → AI Writer.", bundle: .module)
        }
    }
}
