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

/// Which client the app wants to talk to.
public enum AgentClientChoice: Codable, Equatable, Sendable {
    /// A client from ``AgentClientFinder``, by identifier. The helper finds the program itself.
    case known(String)
    /// A command the user has typed.
    case custom(command: String, arguments: [String])
}

/// What the helper needs to start a client.
struct AgentStartRequest: Codable, Equatable, Sendable {
    let choice: AgentClientChoice
    /// The socket Brev's mail tools answer on.
    let toolSocket: String?
}

/// What the app can ask the helper to do. Requests and replies are JSON.
@objc protocol AgentHelperCommands {
    /// Lists clients. Replies with `[AgentClientStatus]`.
    func findClients(reply: @escaping (Data) -> Void)
    /// Starts a client. Replies with its work folder, or an ``AgentHelperFailure``.
    func start(_ request: Data, id: String, reply: @escaping (String?, Data?) -> Void)
    /// Sends a line to a client.
    func send(_ line: Data, to id: String)
    /// Stops a client.
    func stop(_ id: String)
    /// Downloads and installs the connector for a client.
    func installConnector(for clientID: String, reply: @escaping (Data?) -> Void)
    /// Stops a download.
    func cancelInstall(for clientID: String)
    /// Removes the connector for a client.
    func removeConnector(for clientID: String, reply: @escaping (Data?) -> Void)
    /// Asks a downloaded model for one answer.
    func runLocalModel(_ request: Data, id: String, reply: @escaping (String?, Data?) -> Void)
    /// Removes the background program that older versions of Brev asked people to install from Terminal.
    func removeOldBridge(reply: @escaping () -> Void)
}

/// What the helper tells the app.
@objc protocol AgentHelperEvents {
    /// A client sent a line.
    func received(_ line: Data, from id: String)
    /// A client ended. Holds its last words if it failed.
    func ended(_ id: String, problem: String?)
    /// A connector download has come this far.
    func downloaded(_ bytes: Int64, for clientID: String)
}

/// A failure that travels from the helper to the app.
enum AgentHelperFailure: Codable, Equatable {
    case notInstalled(String)
    case missingInterpreter(String)
    case failed(String)
    case noConnector
    case download(String)
    case unexpectedFile
    case unpack
    case cancelled

    init(_ error: any Error) {
        self = switch error {
        case AgentLaunchError.notInstalled(let name): .notInstalled(name)
        case AgentLaunchError.missingInterpreter(let name): .missingInterpreter(name)
        case AgentLaunchError.failed(let detail): .failed(detail)
        case AgentConnectorError.unavailable: .noConnector
        case AgentConnectorError.download(let detail): .download(detail)
        case AgentConnectorError.unexpectedFile: .unexpectedFile
        case AgentConnectorError.unpack: .unpack
        case is CancellationError: .cancelled
        default: .failed(error.localizedDescription)
        }
    }

    var error: any Error {
        switch self {
        case .notInstalled(let name): AgentLaunchError.notInstalled(name)
        case .missingInterpreter(let name): AgentLaunchError.missingInterpreter(name)
        case .failed(let detail): AgentLaunchError.failed(detail)
        case .noConnector: AgentConnectorError.unavailable
        case .download(let detail): AgentConnectorError.download(detail)
        case .unexpectedFile: AgentConnectorError.unexpectedFile
        case .unpack: AgentConnectorError.unpack
        case .cancelled: CancellationError()
        }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    static func decode(_ data: Data) -> any Error {
        (try? JSONDecoder().decode(Self.self, from: data))?.error ?? AgentLaunchError.failed("")
    }
}
#endif
