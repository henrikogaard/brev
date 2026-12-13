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

/// Unsandboxed user-installed companion CLI (`Contents/Helpers/brev-agent-bridge`)
/// connecting local ACP CLI agents (OpenCode, Mistral Vibe, Claude Code, Codex,
/// Antigravity, Gemini CLI, Goose, or custom commands) and optional local `llama-cli`
/// inference to sandboxed `Brev.app` over a user-private `0600` Unix domain socket.
///
/// Security invariants:
/// - Zero TCP/UDP ports: communicates exclusively over `acp-bridge.sock` (`AF_UNIX`).
/// - Same-UID verification via `getpeereid(fd) == geteuid()` on BOTH ends.
/// - Never executes untrusted binaries during `bridge/detect_agents` (file presence only).
/// - Spawns every ACP agent inside an empty `0700` scratch `cwd`, with caller-requested
///   environment drops (e.g., `MISTRAL_API_KEY` when using Vibe subscription login).
/// - Passes `llama-cli` prompts via private `0600` temp files (never CLI arguments).
enum BrevAgentBridgeCLI {
    private static let bridgeVersion = "1.0.0"
    private static let appGroupIdentifier = "group.eu.brevmail.brev"
    private static let stableBundleIdentifier = "eu.brevmail.brev"
    private static let launchAgentLabel = "eu.brevmail.agent-bridge"
    private static let maxSocketPathUTF8Bytes = 100

    private struct HarnessCandidate {
        let id: String
        let displayName: String
        let binary: String
        let arguments: [String]
        let installHint: String?
    }

    private static let knownHarnesses: [HarnessCandidate] = [
        HarnessCandidate(
            id: "opencode",
            displayName: "OpenCode",
            binary: "opencode",
            arguments: ["acp"],
            installHint: "brew install opencode"
        ),
        HarnessCandidate(
            id: "mistral-vibe",
            displayName: "Mistral Vibe",
            binary: "vibe-acp",
            arguments: [],
            installHint: "uv tool install mistral-vibe"
        ),
        HarnessCandidate(
            id: "antigravity",
            displayName: "Antigravity",
            binary: "antigravity-acp",
            arguments: [],
            installHint: "Install Antigravity CLI (agy / antigravity-acp)"
        ),
        HarnessCandidate(
            id: "claude-code",
            displayName: "Claude Code",
            binary: "claude-agent-acp",
            arguments: [],
            installHint: "npm install -g @agentclientprotocol/claude-agent-acp"
        ),
        HarnessCandidate(
            id: "codex",
            displayName: "Codex CLI",
            binary: "codex-acp",
            arguments: [],
            installHint: "npm install -g @agentclientprotocol/codex-acp"
        ),
        HarnessCandidate(
            id: "gemini-cli",
            displayName: "Gemini CLI",
            binary: "gemini",
            arguments: ["--experimental-acp"],
            installHint: "npm install -g @google/gemini-cli"
        ),
        HarnessCandidate(
            id: "goose",
            displayName: "Goose",
            binary: "goose",
            arguments: ["acp"],
            installHint: "brew install block-goose-cli"
        ),
    ]

    static func main() {
        #if os(macOS)
        let args = Array(CommandLine.arguments.dropFirst())
        let command = args.first ?? "help"
        switch command {
        case "install":
            exit(installLaunchAgent(arguments: Array(args.dropFirst())))
        case "uninstall":
            exit(uninstallLaunchAgent())
        case "status":
            exit(printStatus(arguments: Array(args.dropFirst())))
        case "serve":
            serveLoop(socketPath: resolveSocketPath(arguments: args))
        default:
            printUsage()
            exit(command == "help" || command == "--help" ? 0 : 2)
        }
        #endif
    }

    #if os(macOS)
    private static func printUsage() {
        let usage = """
        brev-agent-bridge — Local ACP agent bridge for sandboxed Brev.app

        Usage:
          brev-agent-bridge install [--socket <path>]   Install and start the user LaunchAgent
          brev-agent-bridge uninstall                   Stop and remove the user LaunchAgent
          brev-agent-bridge status [--socket <path>]    Check LaunchAgent and Brev socket status
          brev-agent-bridge serve [--socket <path>]     Run bridge in foreground (used by launchd)
        """
        print(usage)
    }

    private static var launchAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist", isDirectory: false)
    }

    private static func installLaunchAgent(arguments: [String]) -> Int32 {
        let executablePath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        var programArgs = [executablePath, "serve"]
        if let idx = arguments.firstIndex(of: "--socket"), idx + 1 < arguments.count {
            programArgs.append(contentsOf: ["--socket", arguments[idx + 1]])
        }

        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Brev", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        _ = chmod(logDir.path, mode_t(0o700))

        let plistDict: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": programArgs,
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": logDir.appendingPathComponent("agent-bridge.log").path,
            "StandardErrorPath": logDir.appendingPathComponent("agent-bridge.err.log").path,
        ]
        do {
            let launchAgentsDir = launchAgentPlistURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
            try data.write(to: launchAgentPlistURL, options: [.atomic])
            _ = chmod(launchAgentPlistURL.path, mode_t(0o600))
        } catch {
            fputs("Failed to write LaunchAgent plist: \(error.localizedDescription)\n", stderr)
            return 1
        }

        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
        let status = runLaunchctl(["bootstrap", "gui/\(uid)", launchAgentPlistURL.path])
        if status != 0 {
            fputs("launchctl bootstrap exited with code \(status)\n", stderr)
            return status
        }
        print("Installed and started \(launchAgentLabel). Return to Brev Settings to connect local CLI agents.")
        return 0
    }

    private static func uninstallLaunchAgent() -> Int32 {
        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
        try? FileManager.default.removeItem(at: launchAgentPlistURL)
        print("Removed \(launchAgentLabel).")
        return 0
    }

    private static func printStatus(arguments: [String]) -> Int32 {
        let plistInstalled = FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
        let socketPath = resolveSocketPath(arguments: arguments)
        let socketExists = FileManager.default.fileExists(atPath: socketPath)
        print("LaunchAgent installed: \(plistInstalled ? "yes" : "no") (\(launchAgentPlistURL.path))")
        print("Brev bridge socket: \(socketExists ? "present" : "waiting for Brev") (\(socketPath))")
        return 0
    }

    @discardableResult
    private static func runLaunchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return 1
        }
    }

    // MARK: - Reverse-mux socket serve loop

    private static func serveLoop(socketPath: String) {
        signal(SIGPIPE, SIG_IGN)
        let sessionManager = BridgeSessionManager()

        while true {
            guard let fd = connectUnixSocket(path: socketPath) else {
                Thread.sleep(forTimeInterval: 1.5)
                continue
            }

            let connection = BridgeSocketConnection(fd: fd)
            let sendFrame: @Sendable ([String: Any]) -> Void = { frame in
                connection.sendFrame(frame)
            }

            sendFrame([
                "jsonrpc": "2.0",
                "method": "bridge/hello",
                "params": [
                    "bridgeVersion": bridgeVersion,
                    "bridgePID": Int(getpid()),
                    "protocolVersion": 1,
                ],
            ])

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &chunk, chunk.count)
                if count <= 0 { break }
                buffer.append(contentsOf: chunk[0 ..< count])
                while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0 ..< newlineIndex)
                    buffer.removeSubrange(0 ... newlineIndex)
                    guard !lineData.isEmpty else { continue }
                    handleFrame(lineData, sessionManager: sessionManager, connection: connection)
                }
            }

            // Invalidate all callback writers and drain in-flight writes before closing
            // the descriptor so an old stdout/local-model callback can never write into a
            // reused descriptor after reconnection.
            connection.invalidateAndClose()
            sessionManager.terminateAll()
            Thread.sleep(forTimeInterval: 1.0)
        }
    }

    private enum JSONRPCID: Sendable {
        case int(Int)
        case string(String)

        init?(raw: Any?) {
            if let value = raw as? Int {
                self = .int(value)
            } else if let value = raw as? String {
                self = .string(value)
            } else {
                return nil
            }
        }

        var jsonValue: Any {
            switch self {
            case .int(let value): value
            case .string(let value): value
            }
        }
    }

    private final class LockedDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func set(_ data: Data) {
            lock.withLock { storage = data }
        }

        func get() -> Data {
            lock.withLock { storage }
        }
    }

    private static func handleFrame(
        _ lineData: Data,
        sessionManager: BridgeSessionManager,
        connection: BridgeSocketConnection
    ) {
        let sendFrame: @Sendable ([String: Any]) -> Void = { frame in
            connection.sendFrame(frame)
        }
        guard let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let method = object["method"] as? String
        else { return }
        let params = (object["params"] as? [String: Any]) ?? [:]
        let requestID = JSONRPCID(raw: object["id"])

        switch method {
        case "bridge/detect_agents":
            let agents = detectInstalledAgents()
            if let requestID {
                sendFrame([
                    "jsonrpc": "2.0",
                    "id": requestID.jsonValue,
                    "result": ["agents": agents],
                ])
            }
        case "bridge/spawn_agent":
            guard let sessionID = params["sessionID"] as? String,
                  let command = params["command"] as? String
            else {
                if let requestID {
                    sendFrame(errorFrame(id: requestID.jsonValue, code: -32602, message: "Missing sessionID or command"))
                }
                return
            }
            let arguments = (params["arguments"] as? [String]) ?? []
            let droppedEnv = (params["droppedEnvironmentKeys"] as? [String]) ?? []
            let extraEnv = (params["extraEnvironment"] as? [String: String]) ?? [:]
            do {
                let scratchCWD = try sessionManager.spawn(
                    sessionID: sessionID,
                    command: command,
                    arguments: arguments,
                    droppedEnvironmentKeys: droppedEnv,
                    extraEnvironment: extraEnv,
                    searchPaths: resolvedSearchPaths(),
                    onLine: { line in
                        sendFrame([
                            "jsonrpc": "2.0",
                            "method": "acp/receive",
                            "params": ["sessionID": sessionID, "line": line],
                        ])
                    },
                    onExit: {
                        sendFrame([
                            "jsonrpc": "2.0",
                            "method": "acp/exited",
                            "params": ["sessionID": sessionID],
                        ])
                    }
                )
                if let requestID {
                    sendFrame([
                        "jsonrpc": "2.0",
                        "id": requestID.jsonValue,
                        "result": ["sessionID": sessionID, "cwd": scratchCWD],
                    ])
                }
            } catch {
                if let requestID {
                    sendFrame(errorFrame(id: requestID.jsonValue, code: -32000, message: error.localizedDescription))
                }
            }
        case "bridge/stop_agent":
            if let sessionID = params["sessionID"] as? String {
                sessionManager.stop(sessionID: sessionID)
            }
            if let requestID {
                sendFrame(["jsonrpc": "2.0", "id": requestID.jsonValue, "result": ["stopped": true]])
            }
        case "acp/send":
            if let sessionID = params["sessionID"] as? String,
               let line = params["line"] as? String {
                sessionManager.sendLine(line, to: sessionID)
            }
        case "bridge/run_local_model":
            guard let modelPath = params["modelPath"] as? String,
                  let prompt = params["prompt"] as? String
            else {
                if let requestID {
                    sendFrame(errorFrame(id: requestID.jsonValue, code: -32602, message: "Missing modelPath or prompt"))
                }
                return
            }
            let maxTokens = (params["maxTokens"] as? Int) ?? 512
            let rawInferenceID = (params["inferenceID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let inferenceID = (rawInferenceID?.isEmpty == false ? rawInferenceID : nil) ?? "llm-\(UUID().uuidString)"
            sessionManager.beginAuxiliaryRun(id: inferenceID)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { sessionManager.finishAuxiliaryRun(id: inferenceID) }
                guard connection.isActive, !sessionManager.isAuxiliaryRunCancelled(id: inferenceID) else { return }
                do {
                    let output = try runLocalLlamaCLI(
                        inferenceID: inferenceID,
                        modelPath: modelPath,
                        prompt: prompt,
                        maxTokens: maxTokens,
                        searchPaths: resolvedSearchPaths(),
                        sessionManager: sessionManager,
                        isConnectionActive: { connection.isActive }
                    )
                    if let requestID, !sessionManager.isAuxiliaryRunCancelled(id: inferenceID) {
                        sendFrame(["jsonrpc": "2.0", "id": requestID.jsonValue, "result": ["output": output]])
                    }
                } catch {
                    if let requestID, connection.isActive {
                        sendFrame(errorFrame(id: requestID.jsonValue, code: -32000, message: error.localizedDescription))
                    }
                }
            }
        case "bridge/cancel_local_model":
            if let inferenceID = params["inferenceID"] as? String, !inferenceID.isEmpty {
                sessionManager.cancelAuxiliaryRun(id: inferenceID)
            }
            if let requestID {
                sendFrame(["jsonrpc": "2.0", "id": requestID.jsonValue, "result": ["cancelled": true]])
            }
        default:
            if let requestID {
                sendFrame(errorFrame(id: requestID.jsonValue, code: -32601, message: "Unknown bridge method: \(method)"))
            }
        }
    }

    private static func errorFrame(id: Any, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message],
        ]
    }

    // MARK: - Safe CLI discovery (file presence only, never executes untrusted binaries)

    private static func resolvedSearchPaths() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths: [String] = []
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            paths.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        paths.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.opencode/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.volta/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
            "/bin",
        ])
        var seen: Set<String> = []
        return paths.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func findExecutable(_ name: String, in searchPaths: [String]) -> String? {
        if name.contains("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        for dir in searchPaths {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
                .path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func detectInstalledAgents() -> [[String: Any]] {
        let searchPaths = resolvedSearchPaths()
        return knownHarnesses.map { harness in
            let resolved = findExecutable(harness.binary, in: searchPaths)
            var dict: [String: Any] = [
                "id": harness.id,
                "displayName": harness.displayName,
                "command": harness.binary,
                "arguments": harness.arguments,
                "isInstalled": resolved != nil,
            ]
            if let resolved {
                dict["resolvedPath"] = resolved
            }
            if let hint = harness.installHint {
                dict["installHint"] = hint
            }
            return dict
        }
    }

    // MARK: - Offline llama-cli runner (prompt via private 0600 temp file)

    private static func runLocalLlamaCLI(
        inferenceID: String,
        modelPath: String,
        prompt: String,
        maxTokens: Int,
        searchPaths: [String],
        sessionManager: BridgeSessionManager,
        isConnectionActive: @Sendable () -> Bool
    ) throws -> String {
        guard isConnectionActive(), !sessionManager.isAuxiliaryRunCancelled(id: inferenceID) else {
            throw NSError(
                domain: "BrevAgentBridge",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Local model inference cancelled before launch."]
            )
        }
        guard let binary = findExecutable("llama-completion", in: searchPaths)
            ?? findExecutable("llama-cli", in: searchPaths)
        else {
            throw NSError(
                domain: "BrevAgentBridge",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "llama-cli is not installed. Install with: brew install llama.cpp"]
            )
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-llm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        _ = chmod(tempDir.path, mode_t(0o700))
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let promptFile = tempDir.appendingPathComponent("prompt.txt")
        try Data(prompt.utf8).write(to: promptFile, options: [.atomic])
        _ = chmod(promptFile.path, mode_t(0o600))

        guard isConnectionActive(), !sessionManager.isAuxiliaryRunCancelled(id: inferenceID) else {
            throw NSError(
                domain: "BrevAgentBridge",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Local model inference cancelled before launch."]
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [
            "-m", modelPath,
            "-f", promptFile.path,
            "-n", "\(max(32, min(maxTokens, 2048)))",
            "--no-display-prompt",
            "-no-cnv",
        ]
        process.currentDirectoryURL = tempDir
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        if !sessionManager.attachRunningAuxiliaryProcess(process, id: inferenceID) {
            sessionManager.forceTerminate(process)
        }
        let outBox = LockedDataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()

        guard !sessionManager.isAuxiliaryRunCancelled(id: inferenceID) else {
            throw NSError(
                domain: "BrevAgentBridge",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Local model inference cancelled."]
            )
        }
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "BrevAgentBridge",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "llama-cli exited with status \(process.terminationStatus)"]
            )
        }
        return String(decoding: outBox.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Socket resolution & same-UID connect

    static func resolveSocketPath(arguments: [String]) -> String {
        if let index = arguments.firstIndex(of: "--socket"), index + 1 < arguments.count {
            return arguments[index + 1]
        }
        if let env = ProcessInfo.processInfo.environment["BREV_ACP_BRIDGE_SOCKET"], !env.isEmpty {
            return env
        }
        let bundleID = hostAppBundleIdentifier(executablePath: CommandLine.arguments.first)
        let names = socketFileNames(forBundleIdentifier: bundleID)
        let groupContainer = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent(appGroupIdentifier, isDirectory: true)

        for name in [names.primary, names.compact] {
            let candidate = groupContainer.appendingPathComponent(name, isDirectory: false).path
            if candidate.utf8.count <= maxSocketPathUTF8Bytes {
                return candidate
            }
        }
        let tempCandidate = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ba-\(getuid())-\(names.shortTag).sock", isDirectory: false)
            .path
        if tempCandidate.utf8.count <= maxSocketPathUTF8Bytes {
            return tempCandidate
        }
        return URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("ba-\(getuid())", isDirectory: true)
            .appendingPathComponent("\(names.shortTag).sock", isDirectory: false)
            .path
    }

    private static func hostAppBundleIdentifier(executablePath: String?) -> String? {
        guard let executablePath, !executablePath.isEmpty else { return nil }
        let contentsURL = URL(fileURLWithPath: executablePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty
        else { return nil }
        return bundleID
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

    private static func connectUnixSocket(path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in bytes.enumerated() {
                rawBuffer[index] = byte
            }
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            close(fd)
            return nil
        }
        return fd
    }

    fileprivate static func writeAll(_ payload: Data, to fd: Int32) -> Bool {
        payload.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            var total = 0
            while total < payload.count {
                let written = write(fd, base.advanced(by: total), payload.count - total)
                if written <= 0 {
                    if written < 0, errno == EINTR { continue }
                    return false
                }
                total += written
            }
            return true
        }
    }
    #endif
}

#if os(macOS)
/// Lifetime-managed writer for a single reverse-mux bridge socket connection.
///
/// Rejects writes after `invalidateAndClose()` begins and waits for any in-flight
/// socket write to finish before closing the descriptor so stale callbacks from
/// earlier connections can never write into a reused descriptor after reconnection.
private final class BridgeSocketConnection: @unchecked Sendable {
    private let stateCondition = NSCondition()
    private let writeLock = NSLock()
    private var fd: Int32
    private var isInvalidated = false
    private var activeWriters = 0

    init(fd: Int32) {
        self.fd = fd
    }

    var isActive: Bool {
        stateCondition.lock()
        defer { stateCondition.unlock() }
        return !isInvalidated && fd >= 0
    }

    func sendFrame(_ frame: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: frame) else { return }
        data.append(0x0A)

        stateCondition.lock()
        guard !isInvalidated, fd >= 0 else {
            stateCondition.unlock()
            return
        }
        let targetFD = fd
        activeWriters += 1
        stateCondition.unlock()

        defer {
            stateCondition.lock()
            activeWriters -= 1
            if activeWriters == 0 {
                stateCondition.broadcast()
            }
            stateCondition.unlock()
        }

        writeLock.lock()
        defer { writeLock.unlock() }
        _ = BrevAgentBridgeCLI.writeAll(data, to: targetFD)
    }

    func invalidateAndClose() {
        stateCondition.lock()
        guard !isInvalidated else {
            stateCondition.unlock()
            return
        }
        isInvalidated = true
        let targetFD = fd
        if targetFD >= 0 {
            // Wake any writer blocked in kernel send so it returns EPIPE promptly.
            _ = shutdown(targetFD, SHUT_RDWR)
        }
        while activeWriters > 0 {
            stateCondition.wait()
        }
        fd = -1
        stateCondition.unlock()

        if targetFD >= 0 {
            close(targetFD)
        }
    }
}

/// Bounded asynchronous stdin writer dedicated to one spawned ACP child process.
///
/// Decouples pipe writes from the bridge's socket receive loop so an unresponsive
/// agent with a full stdin pipe can never stall control frames, cancellation, or
/// disconnect handling.
private final class SessionStdinWriter: @unchecked Sendable {
    static let maxPendingFrames = 64
    static let maxPendingBytes = 2 * 1024 * 1024

    private let condition = NSCondition()
    private let stdinPipe: Pipe
    private var queue: [Data] = []
    private var pendingBytes = 0
    private var isClosed = false
    private let onWriteFailure: @Sendable () -> Void

    init(
        sessionID: String,
        stdinPipe: Pipe,
        onWriteFailure: @escaping @Sendable () -> Void
    ) {
        self.stdinPipe = stdinPipe
        self.onWriteFailure = onWriteFailure
        let writerQueue = DispatchQueue(label: "no.brev.agent-bridge.stdin.\(sessionID)", qos: .userInitiated)
        writerQueue.async { [weak self] in
            self?.drainLoop()
        }
    }

    /// Enqueues `payload` without blocking on pipe I/O. Returns `false` if the
    /// writer is already closed or its bounded queue overflowed.
    func enqueue(_ payload: Data) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !isClosed else { return false }
        guard queue.count < Self.maxPendingFrames,
              pendingBytes + payload.count <= Self.maxPendingBytes
        else {
            isClosed = true
            queue.removeAll()
            pendingBytes = 0
            condition.broadcast()
            return false
        }
        queue.append(payload)
        pendingBytes += payload.count
        condition.signal()
        return true
    }

    func close() {
        condition.lock()
        isClosed = true
        queue.removeAll()
        pendingBytes = 0
        condition.broadcast()
        condition.unlock()
    }

    private func drainLoop() {
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        defer {
            try? stdinPipe.fileHandleForWriting.close()
        }
        while true {
            condition.lock()
            while queue.isEmpty && !isClosed {
                condition.wait()
            }
            guard !isClosed, !queue.isEmpty else {
                condition.unlock()
                return
            }
            let payload = queue.removeFirst()
            pendingBytes -= payload.count
            condition.unlock()

            if !BrevAgentBridgeCLI.writeAll(payload, to: fd) {
                close()
                onWriteFailure()
                return
            }
        }
    }
}

private final class BridgeSessionManager: @unchecked Sendable {
    private struct ActiveSession {
        let process: Process
        let stdinWriter: SessionStdinWriter
        let scratchDir: URL
    }

    private enum AuxiliaryRunState {
        case pending
        case running(Process)
        case cancelled
    }

    private let lock = NSLock()
    private var sessions: [String: ActiveSession] = [:]
    private var auxiliaryRuns: [String: AuxiliaryRunState] = [:]

    func beginAuxiliaryRun(id: String) {
        lock.withLock { auxiliaryRuns[id] = .pending }
    }

    func isAuxiliaryRunCancelled(id: String) -> Bool {
        lock.withLock {
            switch auxiliaryRuns[id] {
            case .pending, .running:
                return false
            case .cancelled, .none:
                return true
            }
        }
    }

    func attachRunningAuxiliaryProcess(_ process: Process, id: String) -> Bool {
        lock.withLock {
            guard case .pending = auxiliaryRuns[id] else {
                return false
            }
            auxiliaryRuns[id] = .running(process)
            return true
        }
    }

    func cancelAuxiliaryRun(id: String) {
        let processToKill: Process? = lock.withLock {
            switch auxiliaryRuns[id] {
            case .pending:
                auxiliaryRuns[id] = .cancelled
                return nil
            case .running(let process):
                auxiliaryRuns[id] = .cancelled
                return process
            case .cancelled, .none:
                return nil
            }
        }
        if let processToKill {
            terminateProcess(processToKill, forceKillIfUnresponsive: true)
        }
    }

    func finishAuxiliaryRun(id: String) {
        _ = lock.withLock { auxiliaryRuns.removeValue(forKey: id) }
    }

    func forceTerminate(_ process: Process) {
        terminateProcess(process, forceKillIfUnresponsive: true)
    }

    func spawn(
        sessionID: String,
        command: String,
        arguments: [String],
        droppedEnvironmentKeys: [String],
        extraEnvironment: [String: String],
        searchPaths: [String],
        onLine: @escaping @Sendable (String) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) throws -> String {
        stop(sessionID: sessionID)

        let resolvedBinary: String
        if command.contains("/") {
            guard FileManager.default.isExecutableFile(atPath: command) else {
                throw NSError(
                    domain: "BrevAgentBridge",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Executable not found: \(command)"]
                )
            }
            resolvedBinary = command
        } else {
            guard let match = searchPaths.compactMap({ dir -> String? in
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(command).path
                return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
            }).first else {
                throw NSError(
                    domain: "BrevAgentBridge",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Executable not found on PATH: \(command)"]
                )
            }
            resolvedBinary = match
        }

        // Empty private 0700 scratch directory so the agent has zero project/home workspace visibility.
        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-acp-\(sessionID)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        _ = chmod(scratchDir.path, mode_t(0o700))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolvedBinary)
        process.arguments = arguments
        process.currentDirectoryURL = scratchDir

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPaths.joined(separator: ":")
        for key in droppedEnvironmentKeys {
            env.removeValue(forKey: key)
        }
        for (key, value) in extraEnvironment {
            env[key] = value
        }
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdinWriter = SessionStdinWriter(
            sessionID: sessionID,
            stdinPipe: stdinPipe,
            onWriteFailure: { [weak self] in
                self?.stop(sessionID: sessionID, expectedProcess: process)
            }
        )
        let active = ActiveSession(process: process, stdinWriter: stdinWriter, scratchDir: scratchDir)
        lock.withLock { sessions[sessionID] = active }

        // Drain stderr continuously so verbose CLIs never deadlock on pipe buffer fill.
        DispatchQueue.global(qos: .utility).async {
            while !stderrPipe.fileHandleForReading.availableData.isEmpty {}
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var pending = Data()
            while true {
                let chunk = stdoutPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let idx = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: 0 ..< idx)
                    pending.removeSubrange(0 ... idx)
                    if !lineData.isEmpty {
                        onLine(String(decoding: lineData, as: UTF8.self))
                    }
                }
            }
            self?.cleanup(sessionID: sessionID, expectedProcess: process)
            onExit()
        }

        return scratchDir.path
    }

    func sendLine(_ line: String, to sessionID: String) {
        let session = lock.withLock { sessions[sessionID] }
        guard let session else { return }
        var data = Data(line.utf8)
        if data.last != 0x0A {
            data.append(0x0A)
        }
        if !session.stdinWriter.enqueue(data) {
            stop(sessionID: sessionID, expectedProcess: session.process, forceKillIfUnresponsive: true)
        }
    }

    func stop(
        sessionID: String,
        expectedProcess: Process? = nil,
        forceKillIfUnresponsive: Bool = true
    ) {
        let session = lock.withLock { () -> ActiveSession? in
            if let expectedProcess,
               let current = sessions[sessionID],
               current.process !== expectedProcess {
                return nil
            }
            return sessions.removeValue(forKey: sessionID)
        }
        guard let session else { return }
        session.stdinWriter.close()
        terminateProcess(session.process, forceKillIfUnresponsive: forceKillIfUnresponsive)
        try? FileManager.default.removeItem(at: session.scratchDir)
    }

    func terminateAll() {
        let (allSessions, allAuxiliary) = lock.withLock { () -> ([ActiveSession], [Process]) in
            let sessionValues = Array(sessions.values)
            let auxValues = auxiliaryRuns.values.compactMap { state -> Process? in
                if case .running(let process) = state { return process }
                return nil
            }
            sessions.removeAll()
            auxiliaryRuns.removeAll()
            return (sessionValues, auxValues)
        }
        for session in allSessions {
            session.stdinWriter.close()
            terminateProcess(session.process, forceKillIfUnresponsive: true)
            try? FileManager.default.removeItem(at: session.scratchDir)
        }
        for process in allAuxiliary {
            terminateProcess(process, forceKillIfUnresponsive: true)
        }
    }

    private func terminateProcess(_ process: Process, forceKillIfUnresponsive: Bool) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        guard forceKillIfUnresponsive, pid > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            if process.isRunning {
                _ = kill(pid, SIGKILL)
            }
        }
    }

    private func cleanup(sessionID: String, expectedProcess: Process) {
        let session = lock.withLock { () -> ActiveSession? in
            guard let current = sessions[sessionID], current.process === expectedProcess else {
                return nil
            }
            return sessions.removeValue(forKey: sessionID)
        }
        session?.stdinWriter.close()
        if let scratch = session?.scratchDir {
            try? FileManager.default.removeItem(at: scratch)
        }
    }
}
#endif

BrevAgentBridgeCLI.main()
