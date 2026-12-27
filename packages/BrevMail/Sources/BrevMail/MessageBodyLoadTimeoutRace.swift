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
    private final class RaceOutcomeGate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        private var settledResult: Result<T, any Error>?
        private var cleanupHandlers: [@Sendable () -> Void] = []

        func install(
            continuation: CheckedContinuation<T, any Error>,
            cleanup: @escaping @Sendable () -> Void
        ) {
            var immediate: Result<T, any Error>?
            var runCleanup = false
            lock.lock()
            if let settledResult {
                immediate = settledResult
                runCleanup = true
            } else {
                self.continuation = continuation
                cleanupHandlers.append(cleanup)
            }
            lock.unlock()
            if runCleanup {
                cleanup()
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }

        func finish(with result: Result<T, any Error>) {
            var target: CheckedContinuation<T, any Error>?
            var cleanups: [@Sendable () -> Void] = []
            lock.lock()
            if settledResult == nil, continuation != nil {
                settledResult = result
                target = continuation
                continuation = nil
                cleanups = cleanupHandlers
                cleanupHandlers.removeAll()
            } else if settledResult == nil {
                settledResult = result
            }
            lock.unlock()
            for cleanup in cleanups {
                cleanup()
            }
            if let target {
                target.resume(with: result)
            }
        }
    }

    static func load(
        isolation: isolated (any Actor)? = #isolation,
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
                isolation: isolation,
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

    /// Races `operation` against a main-queue deadline while preserving the
    /// caller's actor isolation (so `@MainActor` readers resume directly on the
    /// main executor even when Swift's cooperative worker pool is saturated).
    static func race<T: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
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
        let gate = RaceOutcomeGate<T>()
        let bodyTask = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let value = try await operation()
                gate.finish(with: .success(value))
            } catch {
                gate.finish(with: .failure(error))
            }
        }
        let timeoutWorkItem = DispatchWorkItem {
            gate.finish(with: .failure(timeoutError()))
        }
        let timeoutSeconds = max(0, Double(timeoutNanoseconds) / 1_000_000_000)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + timeoutSeconds,
            execute: timeoutWorkItem
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation(isolation: isolation) { continuation in
                gate.install(continuation: continuation) {
                    bodyTask.cancel()
                    timeoutWorkItem.cancel()
                }
            }
        } onCancel: {
            bodyTask.cancel()
            timeoutWorkItem.cancel()
            gate.finish(with: .failure(CancellationError()))
        }
    }
}
