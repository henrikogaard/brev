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

/// A client that runs, seen from the app.
public struct AgentRun: Sendable {
    /// Identifies the run.
    public let id: String
    /// The client's own empty work folder.
    public let folder: String
    /// Lines from the client, in order. Ends when the client does.
    public let lines: AsyncStream<Data>

    /// Creates a run.
    public init(id: String, folder: String, lines: AsyncStream<Data>) {
        self.id = id
        self.folder = folder
        self.lines = lines
    }
}

/// The app's link to Brev's helper.
///
/// It connects when something is asked of the helper and lets go when nothing is left to do, so the helper only
/// runs while it is in use.
public actor AgentHelperLink {
    private let makeConnection: @Sendable () -> NSXPCConnection
    private var connection: NSXPCConnection?
    private var users = 0
    private let events = AgentHelperEventRelay()

    /// Creates a link to the helper in the app's bundle.
    public init() {
        makeConnection = {
            NSXPCConnection(serviceName: (Bundle.main.bundleIdentifier ?? "") + AgentHelperService.nameSuffix)
        }
    }

    /// Creates a link to another listener, for tests.
    init(endpoint: NSXPCListenerEndpoint) {
        let endpoint = Endpoint(value: endpoint)
        makeConnection = { NSXPCConnection(listenerEndpoint: endpoint.value) }
    }

    /// Clients on this Mac, including those only the helper can see.
    public func findClients() async throws -> [AgentClientStatus] {
        let data = try await ask { helper, answer in helper.findClients { answer.send($0) } }
        return try JSONDecoder().decode([AgentClientStatus].self, from: data)
    }

    /// Starts a client.
    ///
    /// - Parameters:
    ///   - toolSocket: The socket Brev's mail tools answer on. The client can reach no other program's socket.
    ///   - onEnd: Called once when a started client has ended, with its last words if it failed.
    public func start(
        _ choice: AgentClientChoice, toolSocket: String? = nil,
        onEnd: @escaping @Sendable (String?) -> Void = { _ in }
    ) async throws -> AgentRun {
        let id = UUID().uuidString
        let request = try JSONEncoder().encode(AgentStartRequest(choice: choice, toolSocket: toolSocket))
        let (lines, feed) = AsyncStream.makeStream(of: Data.self)
        retain()
        events.add(id, feed: feed) { [weak self] problem in
            onEnd(problem)
            Task { await self?.release() }
        }
        do {
            let answer = HelperAnswer<String>()
            let folder = try await withTaskCancellationHandler {
                try await ask(answer) { helper, answer in
                    helper.start(request, id: id) { answer.send($0, or: $1) }
                }
            } onCancel: {
                answer.fail(CancellationError())
            }
            return AgentRun(id: id, folder: folder, lines: lines)
        } catch {
            guard events.drop(id) else { throw error }
            // Nobody waits any more, but the client may still be on its way.
            stop(id)
            release()
            throw error
        }
    }

    /// Sends one line to a client.
    public func send(_ line: Data, to id: String) {
        (connection?.remoteObjectProxyWithErrorHandler { _ in } as? any AgentHelperCommands)?.send(line, to: id)
    }

    /// Stops a client.
    public func stop(_ id: String) {
        (connection?.remoteObjectProxyWithErrorHandler { _ in } as? any AgentHelperCommands)?.stop(id)
        events.end(id, problem: nil)
    }

    /// Downloads and installs the connector for a client.
    ///
    /// - Parameter progress: Receives the number of bytes downloaded so far.
    public func installConnector(
        for clientID: String, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        events.setProgress(progress, for: clientID)
        defer { events.setProgress(nil, for: clientID) }
        try await withTaskCancellationHandler {
            _ = try await ask { helper, answer in
                helper.installConnector(for: clientID) { answer.send("", or: $0) }
            }
        } onCancel: {
            Task { await self.cancelInstall(for: clientID) }
        }
    }

    /// Removes the connector for a client.
    public func removeConnector(for clientID: String) async throws {
        _ = try await ask { helper, answer in helper.removeConnector(for: clientID) { answer.send("", or: $0) } }
    }

    /// Asks a downloaded model for one answer.
    public func runLocalModel(
        at modelPath: String, instructions: String, prompt: String, maxTokens: Int
    ) async throws -> String {
        let id = UUID().uuidString
        let request = try JSONEncoder().encode(AgentLocalModel.Request(
            modelPath: modelPath, instructions: instructions, prompt: prompt, maxTokens: maxTokens
        ))
        return try await withTaskCancellationHandler {
            try await ask { helper, answer in
                helper.runLocalModel(request, id: id) { answer.send($0, or: $1) }
            }
        } onCancel: {
            Task { await self.stop(id) }
        }
    }

    /// Removes the background program from older versions of Brev.
    public func removeOldBridge() async throws {
        _ = try await ask { helper, answer in helper.removeOldBridge { answer.send("") } }
    }

    private func cancelInstall(for clientID: String) {
        (connection?.remoteObjectProxyWithErrorHandler { _ in } as? any AgentHelperCommands)?
            .cancelInstall(for: clientID)
    }

    // MARK: Connection

    /// Sends one request and waits for its answer. Fails if the helper goes away meanwhile.
    private func ask<Value: Sendable>(
        _ answer: HelperAnswer<Value> = HelperAnswer(),
        _ request: (any AgentHelperCommands, HelperAnswer<Value>) -> Void
    ) async throws -> Value {
        retain()
        defer { release() }
        let connection = connection ?? connect()
        return try await withCheckedThrowingContinuation { continuation in
            guard answer.wait(continuation) else { return }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                answer.fail(AgentLaunchError.failed(error.localizedDescription))
            }
            guard let helper = proxy as? any AgentHelperCommands else {
                return answer.fail(AgentLaunchError.failed(""))
            }
            request(helper, answer)
        }
    }

    private func connect() -> NSXPCConnection {
        let new = makeConnection()
        new.remoteObjectInterface = NSXPCInterface(with: AgentHelperCommands.self)
        new.exportedInterface = NSXPCInterface(with: AgentHelperEvents.self)
        new.exportedObject = events
        let identity = ObjectIdentifier(new)
        let lost: @Sendable () -> Void = { [weak self] in Task { await self?.lost(identity) } }
        new.interruptionHandler = lost
        new.invalidationHandler = lost
        new.resume()
        connection = new
        return new
    }

    private func lost(_ identity: ObjectIdentifier) {
        guard let current = connection, ObjectIdentifier(current) == identity else { return }
        connection = nil
        current.invalidate()
        events.endAll()
    }

    private func retain() { users += 1 }

    private func release() {
        users -= 1
        guard users == 0, let connection else { return }
        self.connection = nil
        connection.invalidate()
    }
}

/// Listener endpoints are safe to share, but not marked so.
private struct Endpoint: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
}

/// The answer to one request: the first of a reply, a lost connection and, for some, the end of the wait.
private final class HelperAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?

    /// Starts waiting. Returns `false` if there is an answer already, so nothing needs to be asked.
    func wait(_ continuation: CheckedContinuation<Value, Error>) -> Bool {
        let result = lock.withLock {
            if self.result == nil { self.continuation = continuation }
            return self.result
        }
        if let result { continuation.resume(with: result) }
        return result == nil
    }

    func send(_ value: Value) { finish(.success(value)) }

    func fail(_ error: any Error) { finish(.failure(error)) }

    func send(_ value: Value?, or failure: Data?) {
        if let value, failure == nil { return send(value) }
        fail(failure.map(AgentHelperFailure.decode) ?? AgentLaunchError.failed(""))
    }

    private func finish(_ result: Result<Value, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, Error>? in
            guard self.result == nil else { return nil }
            self.result = result
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}

/// Hands the helper's messages to whoever waits for them. Lines keep their order.
private final class AgentHelperEventRelay: NSObject, AgentHelperEvents, @unchecked Sendable {
    private struct Listener {
        let feed: AsyncStream<Data>.Continuation
        let onEnd: @Sendable (String?) -> Void
    }

    private let lock = NSLock()
    private var listeners: [String: Listener] = [:]
    private var progress: [String: @Sendable (Int64) -> Void] = [:]

    func add(_ id: String, feed: AsyncStream<Data>.Continuation, onEnd: @escaping @Sendable (String?) -> Void) {
        lock.withLock { listeners[id] = Listener(feed: feed, onEnd: onEnd) }
    }

    func setProgress(_ handler: (@Sendable (Int64) -> Void)?, for clientID: String) {
        lock.withLock { progress[clientID] = handler }
    }

    func received(_ line: Data, from id: String) {
        lock.withLock { listeners[id] }?.feed.yield(line)
    }

    func ended(_ id: String, problem: String?) { end(id, problem: problem) }

    func downloaded(_ bytes: Int64, for clientID: String) {
        lock.withLock { progress[clientID] }?(bytes)
    }

    /// Forgets a client that never started. Returns `false` if it is gone already.
    func drop(_ id: String) -> Bool {
        lock.withLock { listeners.removeValue(forKey: id) } != nil
    }

    func end(_ id: String, problem: String?) {
        guard let listener = lock.withLock({ listeners.removeValue(forKey: id) }) else { return }
        // In this order, so whoever reads the lines finds the reason when they end.
        listener.onEnd(problem)
        listener.feed.finish()
    }

    func endAll() {
        for id in lock.withLock({ Array(listeners.keys) }) {
            end(id, problem: nil)
        }
    }
}
#endif
