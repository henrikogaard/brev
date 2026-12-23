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

public extension URLSession {
    /// Runs a request like `data(for:)`, and reports a lost connection when it fails after its whole body has left.
    ///
    /// Errors such as "offline" and "cannot connect" usually mean that nothing was sent. They can also come later, for
    /// example when the network goes away during the wait for the answer. The server may then have acted on the
    /// request, so a caller that sends mail must not take it for unsent.
    func dataReportingLostAnswer(for request: URLRequest) async throws -> (Data, URLResponse) {
        let body = SentBodyObserver()
        do {
            return try await data(for: request, delegate: body)
        } catch let error as URLError where body.hasLeft && error.code != .cancelled {
            throw URLError(.networkConnectionLost, userInfo: error.userInfo)
        }
    }
}

/// Notes when the whole body of a request has left this device.
private final class SentBodyObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var isSent = false

    var hasLeft: Bool { lock.withLock { isSent } }

    func urlSession(
        _: URLSession, task _: URLSessionTask, didSendBodyData _: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesSent >= totalBytesExpectedToSend else { return }
        lock.withLock { isSent = true }
    }
}
