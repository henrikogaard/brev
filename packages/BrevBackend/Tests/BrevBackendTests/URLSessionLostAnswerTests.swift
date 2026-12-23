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

import BrevBackend
import Foundation
import Network
import Testing

@Suite("Lost answers")
struct URLSessionLostAnswerTests {
    /// Port 1 on this device, where nobody listens.
    private static let closedPort = URL(string: "http://127.0.0.1:1/")!

    private static func message(to url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("Subject: Hello\r\n\r\nHello".utf8)
        return request
    }

    @Test("a request that the server has read is never reported as unsent")
    func wholeRequestLeft() async throws {
        // The answer points to a place that can't be reached, so URLSession alone says that it could not connect.
        let server = try await RedirectingServer(target: Self.closedPort)
        defer { server.stop() }
        let request = Self.message(to: server.url)

        let plain = await #expect(throws: URLError.self) { _ = try await URLSession.shared.data(for: request) }
        #expect(plain?.code == .cannotConnectToHost)
        let error = await #expect(throws: URLError.self) {
            _ = try await URLSession.shared.dataReportingLostAnswer(for: request)
        }
        #expect(error?.code == .networkConnectionLost)
    }

    @Test("a request that nobody received keeps its error")
    func nothingLeft() async {
        let error = await #expect(throws: URLError.self) {
            _ = try await URLSession.shared.dataReportingLostAnswer(for: Self.message(to: Self.closedPort))
        }
        #expect(error?.code == .cannotConnectToHost)
    }
}

/// Reads a request to the end of its body, and then sends the client on to `target`. Only this device can reach it.
private final class RedirectingServer: Sendable {
    let url: URL
    private let listener: NWListener

    init(target: URL) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let answer = "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(target.absoluteString)\r\n"
            + "Content-Length: 0\r\nConnection: close\r\n\r\n"
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            Self.read(connection, received: Data(), answer: Data(answer.utf8))
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { ready in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    ready.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        self.listener = listener
        url = try #require(URL(string: "http://127.0.0.1:\(port)/"))
    }

    func stop() { listener.cancel() }

    private static func read(_ connection: NWConnection, received: Data, answer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isDone, error in
            let received = received + (data ?? Data())
            if isDone || error != nil || received.suffix(5) == Data("Hello".utf8) {
                connection.send(content: answer, completion: .contentProcessed { _ in connection.cancel() })
            } else {
                read(connection, received: received, answer: answer)
            }
        }
    }
}
