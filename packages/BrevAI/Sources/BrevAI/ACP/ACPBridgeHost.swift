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
import Darwin
import Foundation

/// Sandboxed in-app reverse-mux Unix domain socket host for `brev-agent-bridge`.
///
/// `Brev.app` stays 100% App-Sandboxed: it creates and binds `acp-bridge.sock` (`0600`,
/// `0700` parent) and accepts incoming connections from the unsandboxed user LaunchAgent
/// `brev-agent-bridge`. Every connection is verified via `getpeereid(fd) == geteuid()`
/// before a single frame is processed. Zero TCP/UDP ports.
public actor ACPBridgeHost {
    public let socketURL: URL
    public let controlTimeoutNanoseconds: UInt64
    public let localInferenceTimeoutNanoseconds: UInt64

    private var listenFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private var activeConnection: BridgeConnection?
    private var connectionGeneration: UInt64 = 0
    private var clientConsumerTask: Task<Void, Never>?
    private var onBridgeConnected: (@Sendable () async -> Void)?
    private var onBridgeDisconnected: (@Sendable () async -> Void)?
    private var nextControlID = 1
    private var pendingControlCalls: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var controlTimeoutTasks: [Int: Task<Void, Never>] = [:]
    private var sessionStreams: [String: AsyncStream<Data>.Continuation] = [:]

    /// Live bridge connection status.
    public private(set) var isBridgeConnected = false
    /// Monotonic generation identifying the currently attached bridge connection, or `nil` when disconnected.
    public var activeBridgeConnectionGeneration: UInt64? {
        activeConnection?.generation
    }

    /// Handshake metadata from the currently connected `brev-agent-bridge` process.
    public private(set) var connectedBridgeHello: ACPBridgeHello?

    /// Creates a bridge host binding `socketURL` (defaults to the bundle-isolated App Group socket).
    public init(
        socketURL: URL = ACPBridgeSocketConfiguration.defaultSocketURL(),
        controlTimeoutNanoseconds: UInt64 = 15_000_000_000,
        localInferenceTimeoutNanoseconds: UInt64 = 300_000_000_000
    ) {
        self.socketURL = socketURL
        self.controlTimeoutNanoseconds = controlTimeoutNanoseconds
        self.localInferenceTimeoutNanoseconds = localInferenceTimeoutNanoseconds
    }

    /// Registers lifecycle callbacks invoked whenever `brev-agent-bridge` connects/reconnects or disconnects.
    public func setConnectionHandlers(
        onConnected: (@Sendable () async -> Void)?,
        onDisconnected: (@Sendable () async -> Void)?
    ) {
        onBridgeConnected = onConnected
        onBridgeDisconnected = onDisconnected
    }

    /// Starts binding and listening on the `0600` `AF_UNIX` bridge socket.
    public func start() throws {
        guard listenFD < 0 else { return }

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        _ = chmod(parentDir.path, mode_t(0o700))

        // Remove any stale socket file left by an earlier crash.
        _ = unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ACPError.invalidJSONRPC("socket() failed (\(errno))")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketURL.path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw ACPError.invalidJSONRPC("Bridge socket path exceeds sun_path limit")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawBuffer[index] = byte
            }
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw ACPError.invalidJSONRPC("bind() failed (\(err))")
        }
        _ = chmod(socketURL.path, mode_t(0o600))
        guard listen(fd, 4) == 0 else {
            let err = errno
            close(fd)
            _ = unlink(socketURL.path)
            throw ACPError.invalidJSONRPC("listen() failed (\(err))")
        }

        listenFD = fd
        let queue = DispatchQueue(label: "eu.brevmail.acp-bridge-accept", qos: .utility)
        acceptQueue = queue
        queue.async { [weak self] in
            Self.acceptLoop(listenFD: fd, host: self)
        }
    }

    /// Stops listening, disconnects the bridge, and removes the socket file cleanly.
    public func stop() {
        if listenFD >= 0 {
            let fd = listenFD
            listenFD = -1
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        disconnectCurrentBridge()
        _ = unlink(socketURL.path)
    }

    /// Queries the connected `brev-agent-bridge` for installed local CLI harnesses.
    public func detectAgents() async throws -> [ACPBridgeDetectedAgent] {
        let response = try await sendControlRequest(method: "bridge/detect_agents", params: [:])
        guard let result = response["result"] as? [String: Any],
              let rawAgents = result["agents"]
        else {
            return []
        }
        let data = try JSONSerialization.data(withJSONObject: rawAgents)
        return try JSONDecoder().decode([ACPBridgeDetectedAgent].self, from: data)
    }

    /// Spawns an ACP CLI process through `brev-agent-bridge` and returns a multiplexed `ACPTransport`.
    public func spawnAgent(_ spec: ACPBridgeSpawnSpec) async throws -> (transport: any ACPTransport, scratchCWD: String) {
        let encoded = try JSONEncoder().encode(spec)
        let params = try (JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]

        var streamContinuation: AsyncStream<Data>.Continuation?
        let stream = AsyncStream<Data> { continuation in
            streamContinuation = continuation
        }
        if let streamContinuation {
            sessionStreams[spec.sessionID] = streamContinuation
        }

        do {
            let response = try await sendControlRequest(method: "bridge/spawn_agent", params: params)
            let result = (response["result"] as? [String: Any]) ?? [:]
            let scratchCWD = (result["cwd"] as? String) ?? "/tmp"
            let transport = BridgedACPTransport(
                sessionID: spec.sessionID,
                host: self,
                stream: stream
            )
            return (transport, scratchCWD)
        } catch {
            sessionStreams.removeValue(forKey: spec.sessionID)?.finish()
            throw error
        }
    }

    /// Terminates a spawned ACP session on the bridge side.
    public func stopAgent(sessionID: String) async {
        sessionStreams.removeValue(forKey: sessionID)?.finish()
        guard isBridgeConnected else { return }
        _ = try? await sendControlRequest(
            method: "bridge/stop_agent",
            params: ["sessionID": sessionID]
        )
    }

    /// Sends one raw ACP JSON-RPC line to a spawned session via `acp/send`.
    func forwardACPLine(_ lineData: Data, sessionID: String) async throws {
        guard activeConnection != nil else { throw ACPError.bridgeNotConnected }
        let lineString = String(decoding: lineData, as: UTF8.self)
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "acp/send",
            "params": [
                "sessionID": sessionID,
                "line": lineString,
            ],
        ]
        try await writeFrameOffActor(envelope)
    }

    /// Runs a local downloaded GGUF model via Homebrew `llama-cli` on the unsandboxed bridge.
    public func runLocalModelInference(
        modelPath: String,
        prompt: String,
        maxTokens: Int
    ) async throws -> String {
        let inferenceID = "llm-\(UUID().uuidString)"
        let cancelFrame: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "bridge/cancel_local_model",
            "params": ["inferenceID": inferenceID],
        ]
        var cancelPayload = try JSONSerialization.data(withJSONObject: cancelFrame)
        cancelPayload.append(0x0A)
        let response = try await sendControlRequest(
            method: "bridge/run_local_model",
            params: [
                "inferenceID": inferenceID,
                "modelPath": modelPath,
                "prompt": prompt,
                "maxTokens": maxTokens,
            ],
            responseTimeoutNanoseconds: localInferenceTimeoutNanoseconds,
            disconnectOnResponseTimeout: false,
            cancelNotificationPayload: cancelPayload
        )
        guard let result = response["result"] as? [String: Any],
              let output = result["output"] as? String
        else {
            throw ACPError.invalidJSONRPC("bridge/run_local_model missing output")
        }
        return output
    }

    // MARK: - Socket accept & frame routing

    private nonisolated static func acceptLoop(listenFD: Int32, host: ACPBridgeHost?) {
        while true {
            var addr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(listenFD, sockPtr, &len)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }

            // Mandatory same-UID peer verification before accepting a single byte.
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
                close(clientFD)
                continue
            }

            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            guard let host else {
                close(clientFD)
                break
            }
            Task {
                await host.attachClient(fd: clientFD)
            }
        }
    }

    private func attachClient(fd: Int32) {
        disconnectCurrentBridge(notifyDisconnect: false)
        connectionGeneration &+= 1
        let generation = connectionGeneration
        let connection = BridgeConnection(fd: fd, generation: generation)
        activeConnection = connection
        isBridgeConnected = true
        if let onConnected = onBridgeConnected {
            Task { await onConnected() }
        }

        var capturedContinuation: AsyncStream<Data>.Continuation?
        let frameStream = AsyncStream<Data> { continuation in
            capturedContinuation = continuation
        }
        guard let frameContinuation = capturedContinuation else {
            connection.shutdownAndCloseWhenIdle(readerWasStarted: false)
            activeConnection = nil
            isBridgeConnected = false
            return
        }

        // Drain every parsed frame strictly FIFO in a single actor consumer before running disconnect teardown.
        clientConsumerTask = Task { [weak self] in
            for await lineData in frameStream {
                guard let self else { break }
                await handleBridgeFrame(lineData, generation: generation)
            }
            await self?.handleClientDisconnected(generation: generation)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            connection.runReadLoop(
                yield: { lineData in
                    frameContinuation.yield(lineData)
                },
                finish: {
                    frameContinuation.finish()
                }
            )
        }
    }

    private func handleClientDisconnected(generation: UInt64) {
        guard connectionGeneration == generation, activeConnection?.generation == generation else { return }
        disconnectCurrentBridge(ifGenerationMatches: generation)
    }

    private func disconnectCurrentBridge(
        notifyDisconnect: Bool = true,
        ifGenerationMatches expectedGeneration: UInt64? = nil
    ) {
        if let expectedGeneration, expectedGeneration != connectionGeneration {
            return
        }
        let wasConnected = isBridgeConnected
        clientConsumerTask?.cancel()
        clientConsumerTask = nil
        if let connection = activeConnection {
            activeConnection = nil
            connection.shutdownAndCloseWhenIdle()
        }
        isBridgeConnected = false
        connectedBridgeHello = nil

        for (_, timeoutTask) in controlTimeoutTasks {
            timeoutTask.cancel()
        }
        controlTimeoutTasks.removeAll()

        let pending = pendingControlCalls
        pendingControlCalls.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: ACPError.bridgeNotConnected)
        }
        let streams = sessionStreams
        sessionStreams.removeAll()
        for (_, continuation) in streams {
            continuation.finish()
        }
        if notifyDisconnect, wasConnected, let onDisconnected = onBridgeDisconnected {
            Task { await onDisconnected() }
        }
    }

    private func failPendingControl(
        id: Int,
        error: Error,
        disconnectIfStalled: Bool = false,
        expectedGeneration: UInt64? = nil,
        cancelNotificationPayload: Data? = nil
    ) {
        controlTimeoutTasks.removeValue(forKey: id)?.cancel()
        let continuation = pendingControlCalls.removeValue(forKey: id)
        if let continuation {
            continuation.resume(throwing: error)
        }
        if disconnectIfStalled {
            disconnectCurrentBridge(ifGenerationMatches: expectedGeneration)
        } else if continuation != nil,
                  let cancelNotificationPayload,
                  let expectedGeneration,
                  connectionGeneration == expectedGeneration,
                  let connection = activeConnection,
                  connection.generation == expectedGeneration {
            let writeTimeoutMs = Self.pollTimeoutMilliseconds(from: controlTimeoutNanoseconds)
            connection.enqueueWrite(cancelNotificationPayload, timeoutMilliseconds: writeTimeoutMs) { _ in }
        }
    }

    private func sendControlRequest(
        method: String,
        params: [String: Any],
        responseTimeoutNanoseconds: UInt64? = nil,
        disconnectOnResponseTimeout: Bool = true,
        cancelNotificationPayload: Data? = nil
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let connection = activeConnection else {
            throw ACPError.bridgeNotConnected
        }
        let generation = connection.generation
        let id = nextControlID
        nextControlID += 1
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        var encoded = try JSONSerialization.data(withJSONObject: frame)
        encoded.append(0x0A)
        let payload = encoded
        let timeoutNanos = responseTimeoutNanoseconds ?? controlTimeoutNanoseconds
        // Keep socket writes tightly bounded by the fast control timeout even for long-running inference calls.
        let writeTimeoutMs = Self.pollTimeoutMilliseconds(from: controlTimeoutNanoseconds)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingControlCalls[id] = continuation
                if timeoutNanos > 0 {
                    controlTimeoutTasks[id] = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanos)
                        guard !Task.isCancelled else { return }
                        await self?.failPendingControl(
                            id: id,
                            error: ACPError.remoteError(
                                code: -32008,
                                message: "Bridge control request '\(method)' timed out"
                            ),
                            disconnectIfStalled: disconnectOnResponseTimeout,
                            expectedGeneration: generation,
                            cancelNotificationPayload: cancelNotificationPayload
                        )
                    }
                }
                // Perform bounded non-blocking writes via the connection-owned serial queue so
                // disconnects never close or recycle `fd` underneath queued I/O.
                connection.enqueueWrite(payload, timeoutMilliseconds: writeTimeoutMs) { [weak self] ok in
                    if !ok {
                        Task {
                            await self?.failPendingControl(
                                id: id,
                                error: ACPError.bridgeNotConnected,
                                disconnectIfStalled: true,
                                expectedGeneration: generation
                            )
                        }
                    }
                }
            }
        } onCancel: {
            Task {
                await self.failPendingControl(
                    id: id,
                    error: CancellationError(),
                    disconnectIfStalled: false,
                    expectedGeneration: generation,
                    cancelNotificationPayload: cancelNotificationPayload
                )
            }
        }
    }

    private func writeFrameOffActor(_ frame: [String: Any]) async throws {
        guard let connection = activeConnection else { throw ACPError.bridgeNotConnected }
        let generation = connection.generation
        var data = try JSONSerialization.data(withJSONObject: frame)
        data.append(0x0A)
        let payload = data
        let timeoutMs = Self.pollTimeoutMilliseconds(from: controlTimeoutNanoseconds)
        let ok: Bool = await withCheckedContinuation { continuation in
            connection.enqueueWrite(payload, timeoutMilliseconds: timeoutMs) { wrote in
                continuation.resume(returning: wrote)
            }
        }
        if !ok {
            disconnectCurrentBridge(ifGenerationMatches: generation)
            throw ACPError.bridgeNotConnected
        }
    }

    private nonisolated static func pollTimeoutMilliseconds(from nanoseconds: UInt64) -> Int32 {
        guard nanoseconds > 0 else { return 5000 }
        let ms = max(UInt64(50), min(nanoseconds / 1_000_000, UInt64(Int32.max)))
        return Int32(ms)
    }

    private func handleBridgeFrame(_ data: Data, generation: UInt64) {
        // Reject frames from superseded connection generations before JSON parsing or dispatch.
        guard generation == connectionGeneration, activeConnection?.generation == generation else {
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if object["method"] == nil, let id = object["id"] as? Int {
            controlTimeoutTasks.removeValue(forKey: id)?.cancel()
            guard let continuation = pendingControlCalls.removeValue(forKey: id) else { return }
            if let errorObj = object["error"] as? [String: Any] {
                let code = (errorObj["code"] as? Int) ?? -32000
                let message = (errorObj["message"] as? String) ?? "Bridge error"
                continuation.resume(throwing: ACPError.remoteError(code: code, message: message))
            } else {
                continuation.resume(returning: object)
            }
            return
        }

        guard let method = object["method"] as? String else { return }
        let params = (object["params"] as? [String: Any]) ?? [:]

        switch method {
        case "bridge/hello":
            if let raw = try? JSONSerialization.data(withJSONObject: params),
               let hello = try? JSONDecoder().decode(ACPBridgeHello.self, from: raw) {
                connectedBridgeHello = hello
            }
        case "acp/receive":
            if let sessionID = params["sessionID"] as? String,
               let line = params["line"] as? String {
                sessionStreams[sessionID]?.yield(Data(line.utf8))
            }
        case "acp/exited":
            if let sessionID = params["sessionID"] as? String {
                sessionStreams.removeValue(forKey: sessionID)?.finish()
            }
        default:
            break
        }
    }
}

final class BridgeConnection: @unchecked Sendable {
    let generation: UInt64
    private let fd: Int32
    private let writeQueue: DispatchQueue
    private let shutdownFD: @Sendable (Int32) -> Void
    private let closeFD: @Sendable (Int32) -> Void
    private let lock = NSLock()
    private var isShutDown = false
    private var shutdownCompleted = false
    private var readerActive = true
    private var pendingWrites = 0
    private var didCloseFD = false

    init(
        fd: Int32,
        generation: UInt64,
        shutdownFD: @escaping @Sendable (Int32) -> Void = { _ = Darwin.shutdown($0, SHUT_RDWR) },
        closeFD: @escaping @Sendable (Int32) -> Void = { _ = Darwin.close($0) }
    ) {
        self.fd = fd
        self.generation = generation
        self.shutdownFD = shutdownFD
        self.closeFD = closeFD
        writeQueue = DispatchQueue(
            label: "eu.brevmail.acp-bridge-write-\(generation)",
            qos: .userInitiated
        )
    }

    func shutdownAndCloseWhenIdle(readerWasStarted: Bool = true) {
        let shouldShutdown: Bool = lock.withLock {
            if !readerWasStarted {
                readerActive = false
            }
            if isShutDown { return false }
            isShutDown = true
            return true
        }
        if shouldShutdown {
            // Execute shutdown strictly BEFORE setting `shutdownCompleted = true` so the final
            // exiting reader/writer can never close or allow kernel reuse of `fd` ahead of shutdown.
            shutdownFD(fd)
            lock.withLock {
                shutdownCompleted = true
            }
        }
        closeFDIfIdle()
    }

    func runReadLoop(
        yield: @escaping @Sendable (Data) -> Void,
        finish: @escaping @Sendable () -> Void
    ) {
        defer {
            lock.withLock {
                readerActive = false
            }
            closeFDIfIdle()
            finish()
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if lock.withLock({ isShutDown }) { break }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0 ..< count])
            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: 0 ..< newlineIndex)
                buffer.removeSubrange(0 ... newlineIndex)
                guard !lineData.isEmpty else { continue }
                if lock.withLock({ isShutDown }) { return }
                yield(lineData)
            }
        }
    }

    func enqueueWrite(
        _ payload: Data,
        timeoutMilliseconds: Int32,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let accepted: Bool = lock.withLock {
            guard !isShutDown else { return false }
            pendingWrites += 1
            return true
        }
        guard accepted else {
            completion(false)
            return
        }
        writeQueue.async { [self] in
            defer {
                lock.withLock {
                    pendingWrites -= 1
                }
                closeFDIfIdle()
            }
            guard !lock.withLock({ isShutDown }) else {
                completion(false)
                return
            }
            let wrote = Self.writeDataNonBlocking(
                payload,
                to: fd,
                timeoutMilliseconds: timeoutMilliseconds,
                shouldAbort: {
                    lock.withLock { isShutDown }
                }
            )
            completion(wrote)
        }
    }

    private func closeFDIfIdle() {
        let shouldClose: Bool = lock.withLock {
            guard isShutDown, shutdownCompleted, !readerActive, pendingWrites == 0, !didCloseFD else {
                return false
            }
            didCloseFD = true
            return true
        }
        if shouldClose {
            closeFD(fd)
        }
    }

    private static func writeDataNonBlocking(
        _ data: Data,
        to fd: Int32,
        timeoutMilliseconds: Int32,
        shouldAbort: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutMilliseconds) / 1000.0)
        return data.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            var writtenTotal = 0
            while writtenTotal < data.count {
                if shouldAbort() || deadline.timeIntervalSinceNow <= 0 {
                    return false
                }
                let remainingMs = Int32(max(1, min(Double(Int32.max), deadline.timeIntervalSinceNow * 1000.0)))
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, remainingMs)
                if shouldAbort() {
                    return false
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if ready == 0 {
                    return false
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    return false
                }
                let sent = Darwin.send(fd, base.advanced(by: writtenTotal), data.count - writtenTotal, MSG_DONTWAIT)
                if sent > 0 {
                    writtenTotal += sent
                } else if sent < 0, errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

private final class BridgedACPTransport: ACPTransport, @unchecked Sendable {
    let sessionID: String
    let host: ACPBridgeHost
    let stream: AsyncStream<Data>

    init(sessionID: String, host: ACPBridgeHost, stream: AsyncStream<Data>) {
        self.sessionID = sessionID
        self.host = host
        self.stream = stream
    }

    func sendLine(_ data: Data) async throws {
        try await host.forwardACPLine(data, sessionID: sessionID)
    }

    func incomingLines() -> AsyncStream<Data> {
        stream
    }

    func close() async {
        await host.stopAgent(sessionID: sessionID)
    }
}

/// Optional `LocalModelInferenceRuntime` routing downloaded GGUF inference through the
/// connected `brev-agent-bridge` (enabling Homebrew `llama-cli` under App Sandbox).
public struct BridgeLocalModelInferenceRuntime: LocalModelInferenceRuntime, Sendable {
    private let host: ACPBridgeHost
    private let maxTokens: Int

    /// Creates a bridge-backed local model runtime.
    public init(host: ACPBridgeHost, maxTokens: Int = 512) {
        self.host = host
        self.maxTokens = maxTokens
    }

    public func generate(
        modelURL: URL,
        descriptor: LocalModelDescriptor,
        instructions: String,
        prompt: String
    ) async throws -> String {
        _ = descriptor
        let combinedPrompt = instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? prompt
            : "\(instructions)\n\n\(prompt)"
        return try await host.runLocalModelInference(
            modelPath: modelURL.path,
            prompt: combinedPrompt,
            maxTokens: maxTokens
        )
    }
}
#endif
