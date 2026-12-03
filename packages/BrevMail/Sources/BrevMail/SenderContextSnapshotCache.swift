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

#if os(macOS)
struct SenderContextCacheKey: Hashable, Sendable {
    let sourceID: MailSourceID
    let senderEmail: String

    init(sourceID: MailSourceID, senderEmail: String) {
        self.sourceID = sourceID
        self.senderEmail = senderEmail
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

final class SenderContextSnapshotCache: @unchecked Sendable {
    static let shared = SenderContextSnapshotCache()

    private struct Entry: Sendable {
        let snapshot: SenderContextSnapshot
        let insertedAt: Date
    }

    private let lock = NSLock()
    private let capacity: Int
    private let timeToLive: TimeInterval
    private var entries: [SenderContextCacheKey: Entry] = [:]
    private var recency: [SenderContextCacheKey] = []

    init(capacity: Int = 128, timeToLive: TimeInterval = 300) {
        self.capacity = max(1, capacity)
        self.timeToLive = max(0, timeToLive)
    }

    /// Synchronous read used on frame 0 so `MailContextColumn` renders cached
    /// sender context immediately without flashing an idle or stale state.
    func cachedValueSynchronously(
        for key: SenderContextCacheKey,
        now: Date = Date()
    ) -> SenderContextSnapshot? {
        lock.withLock {
            guard let entry = entries[key] else { return nil }
            guard now.timeIntervalSince(entry.insertedAt) <= timeToLive else {
                removeLocked(key)
                return nil
            }
            touchLocked(key)
            return entry.snapshot
        }
    }

    func value(
        for key: SenderContextCacheKey,
        now: Date = Date()
    ) async -> SenderContextSnapshot? {
        cachedValueSynchronously(for: key, now: now)
    }

    func insert(
        _ snapshot: SenderContextSnapshot,
        for key: SenderContextCacheKey,
        now: Date = Date()
    ) async {
        lock.withLock {
            entries[key] = Entry(snapshot: snapshot, insertedAt: now)
            touchLocked(key)
            while entries.count > capacity, let oldest = recency.first {
                removeLocked(oldest)
            }
        }
    }

    private func touchLocked(_ key: SenderContextCacheKey) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func removeLocked(_ key: SenderContextCacheKey) {
        entries.removeValue(forKey: key)
        recency.removeAll { $0 == key }
    }
}

enum MailContextSenderLoadPolicy {
    /// Coalesces rapid key-repeat selection changes so the reading pane stays
    /// responsive during fast J/K triage without delaying a deliberate first click.
    static let debounceNanoseconds: UInt64 = 150_000_000
    /// Selection changes arriving within this window after the previous change
    /// are treated as rapid key-repeat and debounced; deliberate clicks run immediately.
    static let rapidSelectionWindow: TimeInterval = 0.15

    static func shouldDebounce(since previousSelectionAt: Date?, now: Date = Date()) -> Bool {
        guard let previousSelectionAt else { return false }
        let elapsed = now.timeIntervalSince(previousSelectionAt)
        return elapsed >= 0 && elapsed < rapidSelectionWindow
    }
}

extension SenderContextSnapshot {
    func replacingSelectedIdentity(_ header: MessageHeader) -> SenderContextSnapshot {
        var snapshot = self
        snapshot.identity.email = header.from.email
        snapshot.identity.displayName = header.from.displayName
        return snapshot
    }
}
#endif
