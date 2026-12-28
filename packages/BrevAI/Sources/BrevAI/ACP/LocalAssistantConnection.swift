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
        guard clientID == Self.customClientID else {
            return AgentClientCatalog.resolve(id: clientID)?.name ?? clientID
        }
        return URL(fileURLWithPath: customCommand.trimmingCharacters(in: .whitespacesAndNewlines)).lastPathComponent
    }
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
        case .custom: LocalAssistantSettings.customClientID
        }
        self.init(
            identifier: "acp-\(name)",
            displayName: displayName,
            sessionOptions: client?.sessionOptions
        ) {
            try await AgentHelperTransport.connect(
                to: choice, helper: helper, toolSocket: toolSocket, tools: tools()
            )
        }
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
        let run = try await helper.start(choice, toolSocket: toolSocket) { lastWords in
            ending.set(lastWords)
            Task { await tools.end() }
        }
        let transport = AgentHelperTransport(helper: helper, run: run, ending: ending)
        return ACPConnection(client: ACPClient(transport: transport), folder: run.folder, tools: tools)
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
            String(localized: "\(name) is not installed on this Mac.", bundle: .module)
        case .missingInterpreter(let name):
            String(localized: "\(name) is missing on this Mac. Install it and try again.", bundle: .module)
        case .failed(""):
            String(localized: "The assistant app did not start. Try again.", bundle: .module)
        case .failed(let detail):
            String(localized: "The assistant app did not start: \(detail)", bundle: .module)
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
            String(localized: "The connector could not be downloaded: \(detail)", bundle: .module)
        case .unexpectedFile:
            String(localized: "The downloaded file is not the one Brev expects, so it was removed.", bundle: .module)
        case .unpack:
            String(localized: "The connector could not be unpacked.", bundle: .module)
        }
    }
}
#endif
