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

@testable import BrevBackend
import Foundation

/// Serves one folder over a fake socket, so the real transport, line buffer and client run against it.
final class FakeIMAPServer: MailSocketConnection, @unchecked Sendable {
    struct Folder {
        var uids: [Int]
        var uidValidity = 7
    }

    private let lock = NSLock()
    private var folder: Folder
    private var input = Data()
    private var output = Data("* OK [CAPABILITY IMAP4rev1] ready\r\n".utf8)
    private var receivedCommands: [String] = []
    private var sentByteCount = 0
    private var readCallCount = 0
    private let respond: (@Sendable (_ tag: String, _ command: String) -> Data?)?

    /// - Parameter respond: Overrides the answer to a command. `nil` falls back to the folder.
    init(uids: [Int] = [], respond: (@Sendable (_ tag: String, _ command: String) -> Data?)? = nil) {
        folder = Folder(uids: uids)
        self.respond = respond
    }

    /// Commands after sign-in and SELECT, without their tags.
    var commands: [String] {
        lock.withLock { receivedCommands.filter { !$0.hasPrefix("LOGIN") && !$0.hasPrefix("SELECT") } }
    }

    var bytesSent: Int { lock.withLock { sentByteCount } }
    var readCalls: Int { lock.withLock { readCallCount } }

    func update(_ change: (inout Folder) -> Void) {
        lock.withLock { change(&folder) }
    }

    func makeClient(responseTimeoutNanoseconds: UInt64 = 30_000_000_000) -> IMAPSessionClient {
        IMAPSessionClient(
            transport: FakeServerTransport(server: self),
            responseTimeoutNanoseconds: responseTimeoutNanoseconds,
            reusesAuthenticatedSession: true
        )
    }

    /// Starts a new connection with a new greeting.
    func reconnect() {
        lock.withLock {
            input = Data()
            output = Data("* OK [CAPABILITY IMAP4rev1] ready\r\n".utf8)
        }
    }

    func connect() async throws {}
    func close() async {}

    func read(maxLength: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            let chunk = lock.withLock { () -> Data in
                let chunk = Data(output.prefix(maxLength))
                output.removeFirst(chunk.count)
                sentByteCount += chunk.count
                if !chunk.isEmpty { readCallCount += 1 }
                return chunk
            }
            if !chunk.isEmpty { return chunk }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func write(_ data: Data) async throws {
        lock.withLock {
            input.append(data)
            while let end = input.firstRange(of: Data("\r\n".utf8)) {
                let line = String(decoding: input[input.startIndex ..< end.lowerBound], as: UTF8.self)
                input = Data(input[end.upperBound...])
                let tag = String(line.prefix { $0 != " " })
                let command = String(line.dropFirst(tag.count + 1))
                receivedCommands.append(command)
                output.append(respond?(tag, command) ?? answer(tag: tag, command: command))
            }
        }
    }

    private func answer(tag: String, command: String) -> Data {
        var lines: [String] = []
        if command.hasPrefix("SELECT") {
            lines = ["* OK [UIDVALIDITY \(folder.uidValidity)] valid"]
        } else if command.hasPrefix("UID SEARCH") {
            var matches = folder.uids
            if let range = command.range(of: "UID 1:"), let last = Int(command[range.upperBound...].prefix(while: \.isNumber)) {
                matches.removeAll { $0 > last }
            }
            lines = ["* SEARCH" + matches.map { " \($0)" }.joined()]
        } else if command.hasPrefix("UID FETCH") {
            let requested = command.split(separator: " ")[2].split(separator: ",").compactMap { Int($0) }
            lines = Set(requested).intersection(folder.uids).sorted().map {
                "* \($0) FETCH (UID \($0) FLAGS () ENVELOPE (\"Sat, 06 Jun 2026 12:00:00 +0000\" \"Mail \($0)\" "
                    + "((NIL NIL \"ada\" \"example.org\")) NIL NIL NIL NIL NIL NIL \"<\($0)@example.org>\"))"
            }
        }
        return Data((lines + ["\(tag) OK done"]).map { $0 + "\r\n" }.joined().utf8)
    }

    static let configuration = IMAPAccountConfiguration(
        accountID: "imap-smtp:person@example.org", emailAddress: "person@example.org", displayName: "Person",
        incoming: MailServerSettings(
            kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
        ),
        outgoing: MailServerSettings(
            kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
        ),
        credentialID: "imap-smtp:person@example.org"
    )

    static func credential(username: String = "person@example.org", secret: String = "secret") -> MailAccountCredential {
        MailAccountCredential(
            incomingUsername: username, outgoingUsername: username, secret: secret, authentication: .password
        )
    }
}

/// The network transport on top of `FakeIMAPServer` instead of a real connection.
private final class FakeServerTransport: IMAPSessionTransport, @unchecked Sendable {
    private let server: FakeIMAPServer
    private let lock = NSLock()
    private var current: NetworkIMAPSessionTransport?

    init(server: FakeIMAPServer) {
        self.server = server
    }

    private var transport: NetworkIMAPSessionTransport {
        get throws {
            guard let transport = lock.withLock({ current }) else { throw IMAPClientError.transport("Not connected.") }
            return transport
        }
    }

    func connect(to _: MailServerSettings) async throws {
        server.reconnect()
        lock.withLock {
            current = NetworkIMAPSessionTransport(configuration: IMAPConfiguration(host: "imap.example.org"), socket: server)
        }
    }

    func readLine() async throws -> String { try await transport.readLine() }
    func readData(maxLength: Int) async throws -> Data { try await transport.readData(maxLength: maxLength) }
    func bufferedLine() async -> String? { await (try? transport)?.bufferedLine() }
    func bufferedData(maxLength: Int) async -> Data? { await (try? transport)?.bufferedData(maxLength: maxLength) }
    func writeLine(_ line: String) async throws { try await transport.writeLine(line) }
    func writeData(_ data: Data) async throws { try await transport.writeData(data) }
    func disconnect() async { await (try? transport)?.disconnect() }
}
