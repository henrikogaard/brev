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
import Security
import XPC

/// Brev's helper. macOS starts it when the app connects and ends it when the app lets go.
///
/// It runs outside the app's sandbox because a sandboxed app may not start other programs. It only does what
/// ``AgentHelperCommands`` allows, and every client it starts runs under ``AgentContainment``.
public final class AgentHelperService: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Added to the app's bundle identifier to name the helper.
    public static let nameSuffix = ".agent-helper"

    private let places: AgentPlaces
    private let mailTool: String?
    private let requirement: String?

    /// Creates the service.
    ///
    /// - Parameters:
    ///   - places: Where to look for clients.
    ///   - mailTool: Path of Brev's `brev-mcp`. Clients may start this program and no other of Brev's.
    ///   - requirement: What the code signature of a program must fulfil for the helper to listen to it.
    public init(
        places: AgentPlaces = AgentPlaces(), mailTool: String? = AgentHelperService.bundledMailTool(),
        requirement: String? = nil
    ) {
        self.places = places
        self.mailTool = mailTool
        self.requirement = requirement
    }

    /// Runs the helper until macOS ends it.
    public static func main() -> Never {
        AgentProcessHost.removeLeftovers()
        let service = AgentHelperService(requirement: sameTeamRequirement())
        let listener = NSXPCListener.service()
        listener.delegate = service
        listener.resume()
        exit(0)
    }

    public func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Set on each connection. The same setting on the listener crashes a helper that macOS starts from the app's bundle.
        if let requirement { connection.setCodeSigningRequirement(requirement) }
        let session = AgentHelperSession(connection: connection, places: places, mailTool: mailTool)
        connection.exportedInterface = NSXPCInterface(with: AgentHelperCommands.self)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: AgentHelperEvents.self)
        connection.invalidationHandler = { session.end() }
        connection.interruptionHandler = { session.end() }
        connection.resume()
        return true
    }

    /// `brev-mcp` in the app that holds this helper: `Brev.app/Contents/XPCServices/<helper>.xpc`.
    public static func bundledMailTool() -> String? {
        let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let tool = contents.appendingPathComponent("Helpers/brev-mcp").path
        return AgentPlaces.isProgram(tool) ? tool : nil
    }

    /// Lets only programs signed by the same team connect. `nil` for a build without a team.
    private static func sameTeamRequirement() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(
                  staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information
              ) == errSecSuccess,
              let team = (information as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String, !team.isEmpty
        else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}

/// One connection from the app. Everything it started ends with it.
private final class AgentHelperSession: NSObject, AgentHelperCommands, @unchecked Sendable {
    private weak var connection: NSXPCConnection?
    private let places: AgentPlaces
    private let mailTool: String?
    private let host = AgentProcessHost()
    private let lock = NSLock()
    private var installs: [String: Task<Void, Never>] = [:]

    init(connection: NSXPCConnection, places: AgentPlaces, mailTool: String?) {
        self.connection = connection
        self.places = places
        self.mailTool = mailTool
    }

    private var events: (any AgentHelperEvents)? {
        connection?.remoteObjectProxyWithErrorHandler { _ in } as? any AgentHelperEvents
    }

    func end() {
        host.stopAll()
        for task in lock.withLock({ defer { installs = [:] }; return Array(installs.values) }) {
            task.cancel()
        }
    }

    func findClients(reply: @escaping (Data) -> Void) {
        let answer = Reply { reply($0 ?? Data()) }
        // A slow disk must not hold up the clients that run.
        DispatchQueue.global(qos: .userInitiated).async { [places] in
            answer.send(try? JSONEncoder().encode(AgentClientFinder(places: places).find()))
        }
    }

    func start(_ data: Data, id: String, reply: @escaping (String?, Data?) -> Void) {
        do {
            let request = try JSONDecoder().decode(AgentStartRequest.self, from: data)
            let folder = try run(id: id) { scratch in
                switch request.choice {
                case .known(let clientID):
                    guard let client = AgentClientCatalog.resolve(id: clientID) else {
                        throw AgentLaunchError.notInstalled(clientID)
                    }
                    return try .make(
                        for: client, places: places, scratch: scratch, mailTool: mailTool,
                        toolSocket: request.toolSocket
                    )
                case .custom(let command, let arguments):
                    return try .make(
                        command: command, arguments: arguments, places: places, scratch: scratch, mailTool: mailTool,
                        toolSocket: request.toolSocket
                    )
                }
            } onOutput: { [weak self] line in
                self?.events?.received(line, from: id)
            } onEnd: { [weak self] problem in
                self?.events?.ended(id, problem: problem)
            }
            reply(folder, nil)
        } catch {
            reply(nil, AgentHelperFailure(error).data)
        }
    }

    func send(_ line: Data, to id: String) {
        host.send(line, to: id)
    }

    func stop(_ id: String) {
        host.stop(id: id)
    }

    func installConnector(for clientID: String, reply: @escaping (Data?) -> Void) {
        guard let client = AgentClientCatalog.client(id: clientID) else {
            return reply(AgentHelperFailure.noConnector.data)
        }
        let answer = Reply(reply)
        let task = Task { [weak self, places] in
            // Keeps macOS from ending the helper before the download is done.
            xpc_transaction_begin()
            defer { xpc_transaction_end() }
            do {
                try await AgentConnectorInstaller(places: places).install(for: client) { [weak self] bytes in
                    self?.events?.downloaded(bytes, for: clientID)
                }
                answer.send(nil)
            } catch {
                answer.send(AgentHelperFailure(error).data)
            }
        }
        lock.withLock { installs.updateValue(task, forKey: clientID) }?.cancel()
    }

    func cancelInstall(for clientID: String) {
        lock.withLock { installs[clientID] }?.cancel()
    }

    func removeConnector(for clientID: String, reply: @escaping (Data?) -> Void) {
        do {
            guard let client = AgentClientCatalog.client(id: clientID) else { throw AgentConnectorError.unavailable }
            try AgentConnectorInstaller(places: places).remove(for: client)
            reply(nil)
        } catch {
            reply(AgentHelperFailure(error).data)
        }
    }

    func runLocalModel(_ data: Data, id: String, reply: @escaping (String?, Data?) -> Void) {
        let answer = Answer(reply)
        do {
            let request = try JSONDecoder().decode(AgentLocalModel.Request.self, from: data)
            _ = try run(id: id) { scratch in
                try AgentLocalModel.plan(for: request, places: places, scratch: scratch)
            } onOutput: { answer.set($0) } onEnd: { answer.finish(problem: $0) }
        } catch {
            reply(nil, AgentHelperFailure(error).data)
        }
    }

    func removeOldBridge(reply: @escaping () -> Void) {
        OldAgentBridge(home: places.home).remove()
        reply()
    }

    /// Plans and runs a client in a new work folder, and keeps macOS from ending the helper meanwhile.
    private func run(
        id: String, plan: (_ scratch: String) throws -> AgentLaunchPlan,
        onOutput: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (String?) -> Void
    ) throws -> String {
        let scratch = try AgentProcessHost.makeScratch()
        xpc_transaction_begin()
        do {
            try host.start(plan(scratch), id: id, scratch: scratch, onOutput: onOutput) { problem in
                onEnd(problem)
                xpc_transaction_end()
            }
            return scratch
        } catch {
            xpc_transaction_end()
            try? FileManager.default.removeItem(atPath: scratch)
            throw error
        }
    }
}

/// Lets a reply block, which macOS allows on any thread, be used from another one.
private struct Reply: @unchecked Sendable {
    let send: (Data?) -> Void
    init(_ send: @escaping (Data?) -> Void) { self.send = send }
}

/// Keeps what a local model writes and replies once.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var output = Data()
    private let reply: (String?, Data?) -> Void

    init(_ reply: @escaping (String?, Data?) -> Void) { self.reply = reply }

    func set(_ output: Data) {
        lock.withLock { self.output = output }
    }

    func finish(problem: String?) {
        if let problem { return reply(nil, AgentHelperFailure.failed(problem).data) }
        reply(AgentLocalModel.answer(in: lock.withLock { output }), nil)
    }
}

/// The background program that older versions of Brev asked people to install from Terminal.
public struct OldAgentBridge: Sendable {
    static let label = "eu.brevmail.agent-bridge"
    let home: String

    /// Creates the old program's description for a home folder.
    public init(home: String = AgentPlaces.userHome) {
        self.home = home
    }

    private var file: String { home + "/Library/LaunchAgents/\(Self.label).plist" }

    /// Whether it is installed. Works in the app's sandbox.
    public var isInstalled: Bool {
        var info = stat()
        return stat(file, &info) == 0
    }

    /// Stops it and removes its file.
    func remove() {
        guard isInstalled else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/\(Self.label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil { process.waitUntilExit() }
        try? FileManager.default.removeItem(atPath: file)
    }
}
#endif
