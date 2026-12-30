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
import BrevAgentKit
import CryptoKit
import Foundation

/// What Brev asks of its helper, which runs AI apps outside Brev's sandbox. ``AgentHelperLink`` is the real one.
public protocol AgentHelping: Sendable {
    /// AI apps on this Mac.
    func findClients() async throws -> [AgentClientStatus]
    /// Starts an app. `onEnd` gets its last words if it failed.
    func start(
        _ choice: AgentClientChoice, toolSocket: String?, onEnd: @escaping @Sendable (String?) -> Void
    ) async throws -> AgentRun
    /// Sends one line to an app.
    func send(_ line: Data, to id: String) async
    /// Stops an app.
    func stop(_ id: String) async
    /// Downloads the connector an app needs. `progress` gets the number of bytes so far.
    func installConnector(for clientID: String, progress: @escaping @Sendable (Int64) -> Void) async throws
    /// Removes a downloaded connector.
    func removeConnector(for clientID: String) async throws
    /// Asks a downloaded model for one answer.
    func runLocalModel(at modelPath: String, instructions: String, prompt: String, maxTokens: Int) async throws -> String
    /// Removes the background program of older versions of Brev.
    func removeOldBridge() async throws
}

extension AgentHelperLink: AgentHelping {}

/// An XPC launch can outlive a caller's deadline. Only the first completion may claim the
/// process. If cancellation already won, the launch task is responsible for stopping it.
private actor AgentLaunchResult {
    private var result: Result<AgentRun, Error>?
    private var waiter: CheckedContinuation<AgentRun, Error>?

    func wait() async throws -> AgentRun {
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    @discardableResult
    func finish(_ result: Result<AgentRun, Error>) -> Bool {
        guard self.result == nil else { return false }
        self.result = result
        waiter?.resume(with: result)
        waiter = nil
        return true
    }
}

public extension AgentHelping {
    /// Starts a contained app with a deadline even when its XPC service ignores cancellation.
    func startWithDeadline(
        _ choice: AgentClientChoice, toolSocket: String, limit: Duration = .seconds(20),
        onEnd: @escaping @Sendable (String?) -> Void
    ) async throws -> AgentRun {
        let outcome = AgentLaunchResult()
        let launch = Task {
            do {
                let run = try await start(choice, toolSocket: toolSocket, onEnd: onEnd)
                if await !outcome.finish(.success(run)) { await stop(run.id) }
            } catch {
                await outcome.finish(.failure(error))
            }
        }
        let timer = Task {
            guard await (try? Task.sleep(for: limit)) != nil else { return }
            await outcome.finish(.failure(ACPError.timedOut("start")))
        }
        defer {
            timer.cancel()
            launch.cancel()
        }
        return try await withTaskCancellationHandler {
            try await outcome.wait()
        } onCancel: {
            Task { await outcome.finish(.failure(CancellationError())) }
        }
    }
}

public extension LocalAssistantSettings {
    /// The app in use, as the helper knows it. `nil` without an app.
    var choice: AgentClientChoice? { clientID.flatMap(choice(for:)) }

    /// An app as the helper knows it. `nil` for the user's own command while there is none.
    func choice(for clientID: String) -> AgentClientChoice? {
        guard clientID == Self.customClientID else { return .known(clientID) }
        let command = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : .custom(command: command, arguments: customArgumentList)
    }

    /// The name of an app.
    func name(for clientID: String) -> String {
        clientID == Self.customClientID ? customName : AgentClientCatalog.resolve(id: clientID)?.name ?? clientID
    }
}

private extension AgentClientChoice {
    // A cold import of Vibe's Python dependencies can take over a minute on slow storage.
    var setupTimeout: Duration { self == .known("mistral-vibe") ? .seconds(150) : .seconds(60) }
}

public extension ACPAgentBackend {
    /// Creates a backend for an AI app that Brev's helper runs.
    ///
    /// - Parameters:
    ///   - choice: The app.
    ///   - displayName: The app's name.
    ///   - toolSocket: The socket Brev's mail tools answer on. The app can reach no other program's socket.
    ///   - tools: Gives each run of the app its own access to Brev's mail tools.
    convenience init(
        choice: AgentClientChoice,
        displayName: String,
        helper: any AgentHelping,
        toolSocket: String,
        tools: @escaping @Sendable () -> any ACPToolAccess
    ) {
        let client: AgentClient? = if case .known(let id) = choice { AgentClientCatalog.client(id: id) } else { nil }
        let name = switch choice {
        case .known(let id): id
        case .custom(let command, let arguments):
            Self.customIdentifier(command: command, arguments: arguments)
        }
        self.init(
            identifier: "acp-\(name)",
            displayName: displayName,
            sessionOptions: client?.sessionOptions,
            setupTimeout: choice.setupTimeout
        ) {
            try await AgentHelperTransport.connect(
                to: choice, helper: helper, toolSocket: toolSocket, tools: tools()
            )
        }
    }

    /// Custom commands can point at different providers even with the same executable. Bind
    /// history to the exact argument list without putting command text in the conversation key.
    private static func customIdentifier(command: String, arguments: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode([command] + arguments) else { return UUID().uuidString }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(LocalAssistantSettings.customClientID)-\(digest)"
    }
}

/// Carries messages between Brev and an app that runs in the helper.
private final class AgentHelperTransport: ACPTransport {
    /// Keeps the last words of an app until somebody asks for them.
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var words: String?

        var lastWords: String? { lock.withLock { words } }

        func set(_ words: String?) { lock.withLock { self.words = words } }
    }

    private let helper: any AgentHelping
    private let run: AgentRun
    private let ending: Ending

    private init(helper: any AgentHelping, run: AgentRun, ending: Ending) {
        self.helper = helper
        self.run = run
        self.ending = ending
    }

    static func connect(
        to choice: AgentClientChoice, helper: any AgentHelping, toolSocket: String, tools: any ACPToolAccess
    ) async throws -> ACPConnection {
        let ending = Ending()
        let run = try await helper.startWithDeadline(choice, toolSocket: toolSocket) { lastWords in
            ending.set(lastWords)
            Task { await tools.end() }
        }
        let transport = AgentHelperTransport(helper: helper, run: run, ending: ending)
        let id: String? = if case .known(let name) = choice { name } else { nil }
        // Cold Python and Node launches can exceed a normal request deadline.
        // Give catalog apps the existing setup budget for their first response.
        let client = ACPClient(transport: transport, clientID: id, initializationTimeout: id == nil ? nil : choice.setupTimeout)
        return ACPConnection(client: client, folder: run.folder, tools: tools)
    }

    var lastWords: String? { get async { ending.lastWords } }

    func sendLine(_ data: Data) async throws { await helper.send(data, to: run.id) }

    func incomingLines() -> AsyncStream<Data> { run.lines }

    func close() async { await helper.stop(run.id) }
}

extension AgentLaunchError: LocalizedError {
    /// What went wrong, in words for the user.
    public var errorDescription: String? {
        switch self {
        case .notInstalled(let name):
            String(localized: "\(name) isn't installed on this Mac.", bundle: .module)
        case .missingInterpreter(let name):
            String(localized: "\(name) is missing on this Mac. Install it and try again.", bundle: .module)
        case .failed(""):
            String(localized: "The assistant app didn't start. Try again.", bundle: .module)
        case .failed(let detail):
            String(localized: "The assistant app didn't start: \(detail)", bundle: .module)
        }
    }
}

extension AgentConnectorError: LocalizedError {
    /// What went wrong, in words for the user.
    public var errorDescription: String? {
        switch self {
        case .unavailable:
            String(localized: "There is no connector for this app on this Mac.", bundle: .module)
        case .download(let detail):
            String(localized: "The connector couldn't be downloaded. \(detail)", bundle: .module)
        case .unexpectedFile:
            String(localized: "The downloaded file isn't the one Brev expects, so it was removed.", bundle: .module)
        case .unpack:
            String(localized: "The connector couldn't be unpacked.", bundle: .module)
        }
    }
}
#endif
