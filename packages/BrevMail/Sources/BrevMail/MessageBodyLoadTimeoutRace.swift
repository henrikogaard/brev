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

enum MessageBodyLoadTimeoutRace {
    static func load(
        messageID: String,
        sourceID: MailSourceID?,
        backend: any MailBackend,
        timeoutNanoseconds: UInt64,
        timeoutError: @escaping @Sendable () -> any Error
    ) async throws -> MessageBody {
        let interval = MailUIPerformanceDiagnostics.beginInterval("Message Body Backend Fetch")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        do {
            let body = try await race(
                timeoutNanoseconds: timeoutNanoseconds,
                timeoutError: timeoutError
            ) {
                if let sourceID {
                    return try await backend.body(for: messageID, sourceID: sourceID)
                }
                return try await backend.body(for: messageID)
            }
            MailUIPerformanceDiagnostics.logBodyFetchFinished(
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            return body
        } catch {
            MailUIPerformanceDiagnostics.logBodyFetchFailed(
                error: error,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            throw error
        }
    }

    /// Races `operation` against a timeout. Whichever finishes first wins;
    /// the loser task is cancelled. Used by the conversation reader to bound
    /// the whole permit-wait + backend-load span, so a stalled permit queue
    /// cannot pin a card at "Loading message…" forever (#51).
    static func race<T: Sendable>(
        timeoutNanoseconds: UInt64,
        timeoutError: @escaping @Sendable () -> any Error,
        operation fetchBody: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        // Cancellation can end a stream normally or make the provider throw its own error.
        // Check the worker's cancellation before either outcome can reach the reader.
        @Sendable func operation() async throws -> T {
            let result: Result<T, Error>
            do {
                result = try await .success(fetchBody())
            } catch {
                result = .failure(error)
            }
            try Task.checkCancellation()
            return try result.get()
        }

        try Task.checkCancellation()
        let (results, continuation) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let bodyTask = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                try await continuation.yield(.success(operation()))
            } catch {
                continuation.yield(.failure(error))
            }
        }
        let timeoutTask = Task {
            try await Task.sleep(nanoseconds: timeoutNanoseconds)
            continuation.yield(.failure(timeoutError()))
        }
        defer {
            bodyTask.cancel()
            timeoutTask.cancel()
            continuation.finish()
        }
        // Iteration ends on caller cancellation even if the provider ignores it.
        for await result in results {
            try Task.checkCancellation()
            return try result.get()
        }
        throw CancellationError()
    }
}
