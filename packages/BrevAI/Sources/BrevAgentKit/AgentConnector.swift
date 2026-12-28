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

/// A small program that lets Brev talk to a client that does not speak ACP itself.
///
/// Brev only downloads a connector when the user asks for it. Address, size and checksum are fixed here.
public struct AgentConnector: Equatable, Sendable {
    /// The file to download for one kind of Mac.
    struct Download: Equatable, Sendable {
        enum Checksum: Equatable, Sendable {
            /// Hexadecimal SHA-256.
            case sha256(String)
            /// Base64 SHA-512, as npm publishes it.
            case sha512(String)
        }

        let url: URL
        let bytes: Int64
        let checksum: Checksum
    }

    /// How the connector is started.
    enum Start: Equatable, Sendable {
        /// The archive holds one ready-made program with this name. Other files in it are left out.
        case program(String)
        /// The archive holds a script at this path for an interpreter on the Mac.
        case script(String, interpreter: String)
    }

    /// Names of the same connector when the user has installed it.
    let installedNames: [String]
    /// The client's own program.
    let clientProgram: String
    /// Environment variable that tells the connector where that program is.
    let clientVariable: String
    /// Programs next to the client's own that it runs its tools through.
    var clientCompanions: [String] = []
    /// The version Brev is tested with.
    public let version: String
    /// Downloads by machine type, `arm64` or `x86_64`.
    let downloads: [String: Download]
    let start: Start

    /// The download for this Mac.
    var download: Download? {
        #if arch(arm64)
        downloads["arm64"]
        #else
        downloads["x86_64"]
        #endif
    }

    /// Number of bytes to download on this Mac.
    public var downloadSize: Int64? {
        download?.bytes
    }

    static let claude = AgentConnector(
        installedNames: ["claude-agent-acp", "claude-code-acp"],
        clientProgram: "claude",
        clientVariable: "CLAUDE_CODE_EXECUTABLE",
        version: "0.120.1",
        downloads: [
            "arm64": Download(
                url: claudeRelease("claude-agent-acp-darwin-arm64.zip"),
                bytes: 226_018_613,
                checksum: .sha256("5321eed994dba4b8cdf382fd7f81440de799751b8db9a5229a03e4850a299aa8")
            ),
            "x86_64": Download(
                url: claudeRelease("claude-agent-acp-darwin-x64.zip"),
                bytes: 230_907_040,
                checksum: .sha256("f800e0484c9b55f1acd3dc3e1008c88289aca5eb11fe1e0bace77c0757edaebd")
            ),
        ],
        start: .program("claude-agent-acp")
    )

    static let codex: AgentConnector = {
        let download = Download(
            url: URL(string: "https://registry.npmjs.org/@agentclientprotocol/codex-acp/-/codex-acp-2.18.0.tgz")!,
            bytes: 483_396,
            checksum: .sha512(
                "OXeyd7mG8ZOIGGiW+ZwoW6G6Exm1VC/+UH9gVGKa/PwH50fY4e3zTCccPgpFhYVDs1CbfC7cJIQTdE+M0FyPNg=="
            )
        )
        return AgentConnector(
            installedNames: ["codex-acp"],
            clientProgram: "codex",
            clientVariable: "CODEX_PATH",
            clientCompanions: ["codex-code-mode-host"],
            version: "2.18.0",
            downloads: ["arm64": download, "x86_64": download],
            start: .script("package/dist/index.js", interpreter: "node")
        )
    }()

    private static func claudeRelease(_ file: String) -> URL {
        URL(string: "https://github.com/agentclientprotocol/claude-agent-acp/releases/download/v0.120.1/\(file)")!
    }
}
#endif
