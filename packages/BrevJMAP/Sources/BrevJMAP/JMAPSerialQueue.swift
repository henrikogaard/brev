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

/// Runs async operations one at a time, in the order they were asked for.
final class JMAPSerialQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var isBusy = false
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    /// Waits for earlier operations and runs `operation` in the calling task. Throws `CancellationError`
    /// without running it when the task is cancelled first.
    func run<Result>(_ operation: () async throws -> Result) async throws -> Result {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome: Swift.Result<Void, any Error>? = lock.withLock {
                    // Checked under the lock, since `cancel` finds only what is already in `waiting`.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if isBusy {
                        waiting.append((id, continuation))
                        return nil
                    }
                    isBusy = true
                    return .success(())
                }
                if let outcome { continuation.resume(with: outcome) }
            }
        } onCancel: {
            cancel(id)
        }
        defer { startNext() }
        return try await operation()
    }

    private func startNext() {
        let next = lock.withLock {
            isBusy = !waiting.isEmpty
            return waiting.isEmpty ? nil : waiting.removeFirst()
        }
        next?.continuation.resume()
    }

    private func cancel(_ id: UUID) {
        let cancelled = lock.withLock {
            waiting.firstIndex { $0.id == id }.map { waiting.remove(at: $0) }
        }
        cancelled?.continuation.resume(throwing: CancellationError())
    }
}
