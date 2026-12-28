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

// MARK: - Application seam

/// Applies a single `PendingMutation` against a concrete backend.
///
/// This narrow seam lets the processor stay independent of `MailBackend`'s
/// full object graph (it deals in IDs, not `Folder`/`Draft` instances) and
/// makes retry/conflict policy unit-testable with a fake applier.
public protocol MutationApplying: Sendable {
    /// Performs the mutation. Throws `MailBackendError` to signal failure;
    /// the processor classifies the error into retry vs. conflict.
    func apply(_ mutation: PendingMutation) async throws
}

enum MutationReplayError: Error {
    /// The provider cannot establish whether a message was delivered or copied.
    case deliveryUncertain
    /// The other messages are done. Repeating them would create duplicates.
    case partiallyApplied(remainingMessageIDs: [String], underlying: any Error)
}

// MARK: - Result

/// Summary of one `process()` pass over the queue.
public struct MutationProcessingResult: Sendable, Equatable {
    /// Mutations applied successfully and removed from the queue.
    public var succeeded: [PendingMutation]
    /// Mutations that hit a surfaced, recoverable conflict and were
    /// removed from the queue.
    public var conflicts: [MutationConflict]
    /// Mutations that failed transiently and remain queued for a later
    /// pass (their `attempt` count was incremented).
    public var retrying: [PendingMutation]

    public init(
        succeeded: [PendingMutation] = [],
        conflicts: [MutationConflict] = [],
        retrying: [PendingMutation] = []
    ) {
        self.succeeded = succeeded
        self.conflicts = conflicts
        self.retrying = retrying
    }
}

// MARK: - Processor

/// Drains an `OfflineMutationQueue`, applying retry-with-backoff,
/// conflict detection, and permanent-failure handling (ADR-0022).
///
/// Each `process()` call attempts every pending mutation once. Transient
/// failures bump `attempt` and stay queued until `maxAttempts`, after
/// which they convert to a `retriesExhausted` conflict. Callers re-invoke
/// `process()` when connectivity returns; the optional `backoff` closure
/// supplies an inter-attempt delay (defaults to none, which keeps tests
/// deterministic).
public actor OfflineMutationProcessor {
    private let queue: OfflineMutationQueue
    private let conflictStore: (any OfflineMutationConflictStore)?
    private let applier: MutationApplying
    private let maxAttempts: Int
    private let backoff: @Sendable (Int) -> Duration
    private let sleeper: @Sendable (Duration) async -> Void

    public init(
        queue: OfflineMutationQueue,
        applier: MutationApplying,
        conflictStore: (any OfflineMutationConflictStore)? = nil,
        maxAttempts: Int = 5,
        backoff: @escaping @Sendable (Int) -> Duration = { _ in .zero },
        sleeper: @escaping @Sendable (Duration) async -> Void = { _ in }
    ) {
        self.queue = queue
        self.conflictStore = conflictStore
        self.applier = applier
        self.maxAttempts = max(1, maxAttempts)
        self.backoff = backoff
        self.sleeper = sleeper
    }

    /// Cancels (removes) the queued mutation with `id` without applying
    /// it. Returns `true` if a mutation was removed.
    @discardableResult
    public func cancel(id: UUID) async throws -> Bool {
        let before = try await queue.pending()
        guard before.contains(where: { $0.id == id }) else { return false }
        try await queue.remove(id: id)
        return true
    }

    /// Attempts every pending mutation once, in insertion order.
    ///
    /// - Parameter processSends: When `false`, `.send(draft:)` mutations are
    ///   skipped and remain in the queue (e.g. for manual retry from the
    ///   Outbox UI). Defaults to `true`.
    public func process(processSends: Bool = true) async throws -> MutationProcessingResult {
        var result = MutationProcessingResult()
        let items = try await queue.pending()

        for var mutation in items {
            if !processSends {
                switch mutation.kind {
                case .send(draft:), .sendStagedDraft: continue
                default: break
                }
            }
            let delay = backoff(mutation.attempt)
            if delay != .zero { await sleeper(delay) }

            do {
                if mutation.deliveryHeldForReview == true { throw MutationReplayError.deliveryUncertain }
                if case .copy = mutation.kind {
                    // Quitting during a copy leaves its outcome unknown too.
                    var held = mutation
                    held.deliveryHeldForReview = true
                    try await queue.update(held)
                }
                do {
                    try await applier.apply(mutation)
                } catch MutationReplayError.partiallyApplied(let remaining, let underlying) {
                    mutation.messageIDs = remaining
                    throw underlying
                }
                try await queue.remove(id: mutation.id)
                result.succeeded.append(mutation)
            } catch MutationReplayError.deliveryUncertain {
                // Persist the hold before moving the intent to a different store. A failed
                // handoff can retry the write, never the SMTP submission.
                mutation.deliveryHeldForReview = true
                try await queue.update(mutation)
                let conflict = MutationConflict(
                    mutation: mutation,
                    reason: .deliveryUncertain,
                    message: uncertainOutcomeMessage(for: mutation)
                )
                try await record(conflict)
                result.conflicts.append(conflict)
            } catch let error as MailBackendError {
                if let conflict = permanentConflict(for: mutation, error: error) {
                    try await record(conflict)
                    result.conflicts.append(conflict)
                    continue
                }
                // Transient: bump attempt; exhaust into a conflict if needed.
                mutation.attempt += 1
                if mutation.attempt >= maxAttempts {
                    let conflict = MutationConflict(
                        mutation: mutation,
                        reason: .retriesExhausted,
                        message: String(
                            localized: "Gave up after \(mutation.attempt) attempts: \(error.localizedDescription)",
                            bundle: .module
                        )
                    )
                    try await record(conflict)
                    result.conflicts.append(conflict)
                } else {
                    try await queue.update(mutation)
                    result.retrying.append(mutation)
                }
            } catch {
                // Non-backend error: treat as transient.
                mutation.attempt += 1
                if mutation.attempt >= maxAttempts {
                    let conflict = MutationConflict(
                        mutation: mutation,
                        reason: .retriesExhausted,
                        message: String(
                            localized: "Gave up after \(mutation.attempt) attempts.",
                            bundle: .module
                        )
                    )
                    try await record(conflict)
                    result.conflicts.append(conflict)
                } else {
                    try await queue.update(mutation)
                    result.retrying.append(mutation)
                }
            }
        }
        return result
    }

    private func uncertainOutcomeMessage(for mutation: PendingMutation) -> String {
        if case .copy = mutation.kind { return IMAPCopyOutcomeUnknownError().localizedDescription }
        return String(localized: "This message may already be sent. Look in Sent before you send it again.", bundle: .module)
    }

    private func record(_ conflict: MutationConflict) async throws {
        try await conflictStore?.append([conflict])
        try await queue.remove(id: conflict.mutation.id)
    }

    /// Classifies a backend error as an immediately-permanent conflict,
    /// or `nil` if it should be retried.
    private func permanentConflict(
        for mutation: PendingMutation,
        error: MailBackendError
    ) -> MutationConflict? {
        switch error {
        case .notFound:
            if case .sendStagedDraft = mutation.kind {
                return MutationConflict(
                    mutation: mutation,
                    reason: .targetMissing,
                    message: String(
                        localized: "Brev can't find this message any more, so it wasn't sent. Look for it in Drafts.",
                        bundle: .module
                    )
                )
            }
            return MutationConflict(
                mutation: mutation,
                reason: .targetMissing,
                message: String(localized: "The message or folder no longer exists on the server.", bundle: .module)
            )
        case .permissionDenied:
            return MutationConflict(
                mutation: mutation,
                reason: .rejectedByServer,
                message: error.localizedDescription
            )
        case .quotaExceeded:
            return MutationConflict(
                mutation: mutation,
                reason: .rejectedByServer,
                message: String(localized: "The mailbox is full, so the server refused the change.", bundle: .module)
            )
        case .notSupported:
            return MutationConflict(
                mutation: mutation,
                reason: .rejectedByServer,
                message: String(localized: "This account doesn't support that change.", bundle: .module)
            )
        case .notConnected, .authenticationRequired, .rateLimited, .network,
             .credentialStoreUnavailable, .backendSpecific:
            // Transient — worth retrying when connectivity/auth/Keychain recovers.
            return nil
        }
    }
}
