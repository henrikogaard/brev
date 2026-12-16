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

/// Draft saves started by closing a compose, and sends past their undo
/// countdown. Quitting Brev waits for them, up to a time limit, so text typed
/// since the last autosave reaches Drafts and a send under way can finish.
@MainActor
final class ComposeDismissalSaveTracker {
    /// The tracker `ComposeView` reports its dismissal saves and sends to.
    static let shared = ComposeDismissalSaveTracker()

    private var pending: [UUID: Task<Void, Never>] = [:]

    /// Whether a tracked save is still running.
    var hasPendingSaves: Bool {
        !pending.isEmpty
    }

    /// Runs `save` in a task that stays tracked until it returns.
    @discardableResult
    func track(_ save: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await save()
            self?.pending[id] = nil
        }
        pending[id] = task
        return task
    }

    /// Runs `work` in place, tracked until it returns. Unlike `track`, no new
    /// task stands between the caller and `work`, so state `work` sets before
    /// its first suspension is visible to the caller's very next turn.
    func perform(_ work: @MainActor () async -> Void) async {
        let id = UUID()
        let finished = AsyncStream<Void>.makeStream()
        // Stands in for `work` while it runs, so `waitForPendingSaves` waits.
        pending[id] = Task { @MainActor in
            for await _ in finished.stream {}
        }
        await work()
        finished.continuation.finish()
        pending[id] = nil
    }

    /// Waits until every save tracked so far has finished, or `timeout` has
    /// passed. A save that hangs is left running; the wait just stops.
    /// - Returns: `true` when all saves finished in time.
    func waitForPendingSaves(timeout: Duration) async -> Bool {
        let tasks = Array(pending.values)
        guard !tasks.isEmpty else { return true }
        let outcome = WaitOutcome()
        return await withCheckedContinuation { continuation in
            outcome.continuation = continuation
            Task { @MainActor in
                for task in tasks {
                    await task.value
                }
                outcome.finish(true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                outcome.finish(false)
            }
        }
    }

    /// Resumes the wait once, with whichever of "all saved" and "timed out"
    /// comes first.
    @MainActor
    private final class WaitOutcome {
        var continuation: CheckedContinuation<Bool, Never>?

        func finish(_ value: Bool) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }
}
