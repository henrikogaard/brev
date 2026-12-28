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
import SQLite3

/// Account-level sync state owned by the Gmail API store.
public struct GmailAccountState: Sendable, Equatable {
    /// Stable Brev account identifier, normally `gmail-api:<Google subject>`.
    public let accountID: String
    /// Current verified mailbox address.
    public let emailAddress: String
    /// Most recent committed Gmail history cursor.
    public let historyID: String?
    /// Time of the most recent successful full reconciliation.
    public let lastFullSyncAt: Date?
    /// Time of the most recent successful history delta.
    public let lastDeltaSyncAt: Date?
    /// Version of `GmailAPIClient.requiredMetadataHeaders` last reconciled for
    /// this account's cached messages (`0` on pre-upgrade SQLite rows).
    public let metadataHeadersVersion: Int

    /// Creates account sync state.
    public init(
        accountID: String,
        emailAddress: String,
        historyID: String? = nil,
        lastFullSyncAt: Date? = nil,
        lastDeltaSyncAt: Date? = nil,
        metadataHeadersVersion: Int = GmailAPIClient.metadataHeadersVersion
    ) {
        self.accountID = accountID
        self.emailAddress = emailAddress
        self.historyID = historyID
        self.lastFullSyncAt = lastFullSyncAt
        self.lastDeltaSyncAt = lastDeltaSyncAt
        self.metadataHeadersVersion = metadataHeadersVersion
    }
}

/// An atomic full Gmail account snapshot.
public struct GmailAccountSnapshot: Sendable, Equatable {
    /// Stable account identifier.
    public let accountID: String
    /// Account cursor and sync timestamps.
    public let state: GmailAccountState
    /// Current Gmail label catalog.
    public let labels: [GmailLabel]
    /// Current account-wide messages. Label membership is represented by each
    /// message's `labelIDs` and persisted as a many-to-many join.
    public let messages: [GmailMessage]

    /// Creates a full account snapshot.
    public init(accountID: String, state: GmailAccountState, labels: [GmailLabel], messages: [GmailMessage]) {
        self.accountID = accountID
        self.state = state
        self.labels = labels
        self.messages = messages
    }
}

/// An atomic history delta applied after a committed full or previous delta.
public struct GmailStoreDelta: Sendable, Equatable {
    /// Stable account identifier receiving this delta.
    public let accountID: String
    /// Label records to insert or replace by Gmail label ID.
    public let upsertedLabels: [GmailLabel]
    /// Label IDs to remove from the catalog.
    public let removedLabelIDs: [String]
    /// Message records to insert or replace by Gmail message ID.
    public let upsertedMessages: [GmailMessage]
    /// Message IDs to remove account-wide.
    public let removedMessageIDs: [String]
    /// New committed Gmail history cursor, if supplied.
    public let historyID: String?
    /// Delta completion timestamp.
    public let lastDeltaSyncAt: Date?
    /// Updated metadata headers version when this delta completes a backfill.
    public let metadataHeadersVersion: Int?

    /// Creates a history delta.
    public init(
        accountID: String,
        upsertedLabels: [GmailLabel] = [],
        removedLabelIDs: [String] = [],
        upsertedMessages: [GmailMessage] = [],
        removedMessageIDs: [String] = [],
        historyID: String? = nil,
        lastDeltaSyncAt: Date? = nil,
        metadataHeadersVersion: Int? = nil
    ) {
        self.accountID = accountID
        self.upsertedLabels = upsertedLabels
        self.removedLabelIDs = removedLabelIDs
        self.upsertedMessages = upsertedMessages
        self.removedMessageIDs = removedMessageIDs
        self.historyID = historyID
        self.lastDeltaSyncAt = lastDeltaSyncAt
        self.metadataHeadersVersion = metadataHeadersVersion
    }
}

/// Errors that preserve the store's all-or-nothing update contract.
public enum GmailAccountStoreError: Error, Sendable, Equatable, LocalizedError {
    /// A required account identifier was empty.
    case invalidAccountID
    /// A required Gmail message identifier was empty.
    case invalidMessageID
    /// A required Gmail label identifier was empty.
    case invalidLabelID
    /// A snapshot or delta contained records for a different account.
    case accountMismatch
    /// The SQLite database could not be opened.
    case openFailed
    /// SQLite schema setup or migration failed.
    case migrationFailed
    /// SQLite statement preparation or execution failed.
    case databaseFailure
    /// A stored message could not be decoded.
    case malformedStoredMessage

    /// A safe user-facing description without database details or message data.
    public var errorDescription: String? {
        switch self {
        case .invalidAccountID: return String(
                localized: "The settings for this Gmail account are damaged. Remove the account and add it again.",
                bundle: .module
            )
        case .invalidMessageID: return String(localized: "Brev can't find this message in Gmail.", bundle: .module)
        case .invalidLabelID: return String(localized: "Brev can't find this label in Gmail.", bundle: .module)
        case .accountMismatch: return String(localized: "This change belongs to another Gmail account.", bundle: .module)
        case .openFailed: return String(
                localized: "Brev couldn't open the mail saved on this device. Restart Brev and try again.",
                bundle: .module
            )
        case .migrationFailed: return String(
                localized: "Brev couldn't open the mail saved on this device. Restart Brev and try again.",
                bundle: .module
            )
        case .databaseFailure: return String(
                localized: "Brev couldn't save mail on this device. Check that there is free space, and try again.",
                bundle: .module
            )
        case .malformedStoredMessage: return String(
                localized: "Some of the mail saved on this device can't be read.",
                bundle: .module
            )
        }
    }
}

/// Cached local unread and total message counts for a Gmail label.
public struct GmailLabelCount: Equatable, Sendable {
    public let unread: Int
    public let total: Int

    /// Creates a local count summary for one Gmail label.
    public init(unread: Int, total: Int) {
        self.unread = unread
        self.total = total
    }
}

/// Canonical account-wide storage seam used by future Gmail sync and backend
/// slices.
public protocol GmailAccountStore: Sendable {
    /// Removes all canonical records and cached content for `accountID`.
    func removeAccount(accountID: String) async throws
    /// Returns the current state for `accountID`, if the account exists.
    func accountState(accountID: String) async throws -> GmailAccountState?
    /// Atomically replaces all account records and commits the supplied cursor.
    func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws
    /// Atomically applies a history delta and commits its cursor only on success.
    func apply(_ delta: GmailStoreDelta) async throws
    /// Lists account-wide messages without duplicating label projections.
    func messages(accountID: String) async throws -> [GmailMessage]
    /// Reads a stable Gmail-ID cache page after an exclusive cursor for cancellable search scans.
    func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage]
    /// Reads an ID-ordered page of one cached native thread, scoped to its account.
    func cachedConversationMessages(accountID: String, threadID: String, afterMessageID: String?, limit: Int) async throws
        -> [GmailMessage]
    /// Reads a bounded label page, newest first by internal receive date, without decoding the whole account.
    func messages(accountID: String, labelID: String, offset: Int, limit: Int) async throws -> [GmailMessage]
    /// Reads bounded label messages ordered by projected header date (RFC 2822 `Date` falling back to `internalDate`), optionally
    /// on or after `since`.
    func boundedMessages(accountID: String, labelID: String, since: Date?, limit: Int) async throws -> [GmailMessage]
    /// Reads bounded All Mail messages (excluding `TRASH` and `SPAM`) ordered by projected header date, optionally on or after
    /// `since`.
    func allMailMessages(accountID: String, since: Date?, limit: Int) async throws -> [GmailMessage]
    /// Looks up one account-wide Gmail message.
    func message(accountID: String, messageID: String) async throws -> GmailMessage?
    /// Lists the current label catalog.
    func labels(accountID: String) async throws -> [GmailLabel]
    /// Returns the many-to-many label IDs attached to one message.
    func messageLabelIDs(accountID: String, messageID: String) async throws -> [String]
    /// Returns cached per-label unread and total message counts from the local store.
    func labelCounts(accountID: String) async throws -> [String: GmailLabelCount]
}

public extension GmailAccountStore {
    func labelCounts(accountID: String) async throws -> [String: GmailLabelCount] {
        [:]
    }
}

/// Optional content-cache surface used by read backends.
///
/// The canonical account store remains useful for sync-only implementations;
/// read backends use this narrower refinement when body/source/attachment bytes
/// should survive a transport round trip.
public protocol GmailReadCacheStore: GmailAccountStore {
    /// Returns a cached parsed body, when available.
    func cachedBody(accountID: String, messageID: String) async throws -> MessageBody?
    /// Persists a parsed body for cache-first reads.
    func storeBody(_ body: MessageBody, accountID: String) async throws
    /// Returns cached raw RFC 5322 source, when available.
    func cachedRawSource(accountID: String, messageID: String) async throws -> String?
    /// Persists raw RFC 5322 source for cache-first reads.
    func storeRawSource(_ source: String, accountID: String, messageID: String) async throws
    /// Returns original cached MIME bytes; legacy decoded text is excluded.
    func cachedRawMessageData(accountID: String, messageID: String) async throws -> Data?
    /// Persists original MIME bytes without decoding their content encodings.
    func storeRawMessageData(_ data: Data, accountID: String, messageID: String) async throws
    /// Returns cached attachment bytes, when available.
    func cachedAttachment(accountID: String, attachmentID: String) async throws -> Data?
    /// Persists attachment bytes for cache-first download.
    func storeAttachment(_ data: Data, accountID: String, attachmentID: String) async throws
    /// Removes cached body, raw-source, and attachment content for messages.
    func removeCachedContent(accountID: String, messageIDs: Set<String>) async throws
    /// Removes every cached body, raw source, and attachment for an account.
    func removeAllCachedContent(accountID: String) async throws
}

/// Atomic before/after mutation version transition captured while applying one store delta.
public struct GmailStoreVersionTransition: Sendable, Equatable {
    /// Store mutation version immediately before the delta committed.
    public let before: UInt64
    /// Store mutation version immediately after the delta committed.
    public let after: UInt64

    /// Creates a version transition snapshot.
    public init(before: UInt64, after: UInt64) {
        self.before = before
        self.after = after
    }
}

/// Optional fast-path read seam for stores that support mutation-version
/// tracking, batched ID lookup, and newest-first search scans.
public protocol GmailStoreAcceleratedRead: GmailAccountStore {
    /// Monotonic counter incremented on every write to the store.
    func currentMutationVersion() async -> UInt64
    /// Atomically applies `delta` and returns its exact before/after mutation version transition.
    func applyReturningVersionTransition(_ delta: GmailStoreDelta) async throws -> GmailStoreVersionTransition?
    /// Fetches a batch of cached messages by ID in a single query.
    func messages(accountID: String, messageIDs: [String]) async throws -> [String: GmailMessage]
    /// Fetches the newest `limit` cached messages ordered by header date descending.
    func newestCachedMessages(accountID: String, limit: Int) async throws -> [GmailMessage]
    /// Returns message IDs that currently have a cached parsed body on disk.
    func cachedBodyMessageIDs(accountID: String) async throws -> Set<String>
    /// Fetches cached parsed bodies for `messageIDs` in batched queries, decrypting outside the lock.
    func cachedBodies(accountID: String, messageIDs: [String]) async throws -> [String: MessageBody]
    /// Reads cached messages strictly older than `(headerDate, messageID)` in newest-first order.
    func cachedMessagesOlderThan(
        accountID: String,
        headerDate: Date,
        messageID: String,
        limit: Int
    ) async throws -> [GmailMessage]
}

public extension GmailStoreAcceleratedRead {
    /// Default fallback applies `delta` without reporting an atomic version transition.
    func applyReturningVersionTransition(_ delta: GmailStoreDelta) async throws -> GmailStoreVersionTransition? {
        try await apply(delta)
        return nil
    }

    /// Default fallback returns an empty set when the store does not index body IDs.
    func cachedBodyMessageIDs(accountID _: String) async throws -> Set<String> {
        []
    }

    /// Default fallback reads cached bodies sequentially via `GmailReadCacheStore` when available.
    func cachedBodies(accountID: String, messageIDs: [String]) async throws -> [String: MessageBody] {
        guard let readCache = self as? any GmailReadCacheStore else { return [:] }
        var result: [String: MessageBody] = [:]
        result.reserveCapacity(messageIDs.count)
        for messageID in Set(messageIDs) {
            if let body = try await readCache.cachedBody(accountID: accountID, messageID: messageID) {
                result[messageID] = body
            }
        }
        return result
    }

    /// Default fallback scans messages older than the cursor in memory.
    func cachedMessagesOlderThan(
        accountID: String,
        headerDate: Date,
        messageID: String,
        limit: Int
    ) async throws -> [GmailMessage] {
        guard limit > 0 else { return [] }
        let all = try await messages(accountID: accountID)
        let older = all.filter { candidate in
            let date = GmailMessageDateOrdering.projectedDate(of: candidate)
            return date < headerDate || (date == headerDate && candidate.id < messageID)
        }
        return Array(
            older.sorted { lhs, rhs in
                let left = GmailMessageDateOrdering.projectedDate(of: lhs)
                let right = GmailMessageDateOrdering.projectedDate(of: rhs)
                return left == right ? lhs.id > rhs.id : left > right
            }
            .prefix(limit)
        )
    }
}

/// In-memory implementation for tests and deterministic previews.
public actor InMemoryGmailAccountStore: GmailAccountStore, GmailStoreAcceleratedRead {
    private var snapshots: [String: GmailAccountSnapshot] = [:]
    private var bodies: [String: MessageBody] = [:]
    private var mutationVersion: UInt64 = 0
    private enum CachedSource: Sendable {
        case legacyText(String)
        case bytes(Data)
    }

    private var rawSources: [String: CachedSource] = [:]
    private var attachments: [String: Data] = [:]

    /// Creates an empty in-memory store.
    public init() {}

    /// Current monotonic mutation version for cache coherence.
    public func currentMutationVersion() async -> UInt64 {
        mutationVersion
    }

    /// Fetches a batch of cached messages by ID.
    public func messages(accountID: String, messageIDs: [String]) async throws -> [String: GmailMessage] {
        try validate(accountID: accountID)
        guard !messageIDs.isEmpty, let all = snapshots[accountID]?.messages else { return [:] }
        let wanted = Set(messageIDs)
        var result: [String: GmailMessage] = [:]
        result.reserveCapacity(min(wanted.count, all.count))
        for message in all where wanted.contains(message.id) {
            result[message.id] = message
        }
        return result
    }

    /// Fetches the newest `limit` cached messages ordered by header date descending.
    public func newestCachedMessages(accountID: String, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0, let all = snapshots[accountID]?.messages else { return [] }
        return Array(
            all.sorted { lhs, rhs in
                let left = GmailMessageDateOrdering.projectedDate(of: lhs)
                let right = GmailMessageDateOrdering.projectedDate(of: rhs)
                return left == right ? lhs.id > rhs.id : left > right
            }
            .prefix(limit)
        )
    }

    /// Returns message IDs that currently have a cached parsed body for `accountID`.
    public func cachedBodyMessageIDs(accountID: String) async throws -> Set<String> {
        try validate(accountID: accountID)
        let prefix = "\(accountID)|"
        var ids = Set<String>()
        for key in bodies.keys where key.hasPrefix(prefix) {
            ids.insert(String(key.dropFirst(prefix.count)))
        }
        return ids
    }

    /// Fetches cached parsed bodies for `messageIDs`.
    public func cachedBodies(accountID: String, messageIDs: [String]) async throws -> [String: MessageBody] {
        try validate(accountID: accountID)
        guard !messageIDs.isEmpty else { return [:] }
        var result: [String: MessageBody] = [:]
        result.reserveCapacity(messageIDs.count)
        for messageID in Set(messageIDs) {
            if let body = bodies["\(accountID)|\(messageID)"] {
                result[messageID] = body
            }
        }
        return result
    }

    /// Reads cached messages strictly older than `(headerDate, messageID)` in newest-first order.
    public func cachedMessagesOlderThan(
        accountID: String,
        headerDate: Date,
        messageID: String,
        limit: Int
    ) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0, let all = snapshots[accountID]?.messages else { return [] }
        let older = all.filter { candidate in
            let date = GmailMessageDateOrdering.projectedDate(of: candidate)
            return date < headerDate || (date == headerDate && candidate.id < messageID)
        }
        return Array(
            older.sorted { lhs, rhs in
                let left = GmailMessageDateOrdering.projectedDate(of: lhs)
                let right = GmailMessageDateOrdering.projectedDate(of: rhs)
                return left == right ? lhs.id > rhs.id : left > right
            }
            .prefix(limit)
        )
    }

    /// Removes the account snapshot and every account-scoped cache entry.
    public func removeAccount(accountID: String) async throws {
        try validate(accountID: accountID)
        mutationVersion &+= 1
        snapshots[accountID] = nil
        let prefix = "\(accountID)|"
        bodies = bodies.filter { !$0.key.hasPrefix(prefix) }
        rawSources = rawSources.filter { !$0.key.hasPrefix(prefix) }
        attachments = attachments.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Returns current account state.
    public func accountState(accountID: String) async throws -> GmailAccountState? {
        try validate(accountID: accountID)
        return snapshots[accountID]?.state
    }

    /// Atomically replaces one account snapshot.
    public func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws {
        try validate(snapshot: snapshot)
        mutationVersion &+= 1
        snapshots[snapshot.accountID] = snapshot
        let prefix = "\(snapshot.accountID)|"
        let messageIDs = Set(snapshot.messages.map(\.id))
        let attachmentIDs = Set(snapshot.messages.flatMap(Self.attachmentIDs))
        bodies = bodies.filter { key, _ in
            !key.hasPrefix(prefix) || messageIDs.contains(String(key.dropFirst(prefix.count)))
        }
        rawSources = rawSources.filter { key, _ in
            !key.hasPrefix(prefix) || messageIDs.contains(String(key.dropFirst(prefix.count)))
        }
        attachments = attachments.filter { key, _ in
            !key.hasPrefix(prefix) || attachmentIDs.contains(String(key.dropFirst(prefix.count)))
                || messageIDs.contains { messageID in
                    String(key.dropFirst(prefix.count)).hasPrefix("gmail-attachment:\(messageID):")
                }
        }
    }

    /// Applies a delta to a copied snapshot, committing only if validation and
    /// every record update succeeds.
    public func apply(_ delta: GmailStoreDelta) async throws {
        _ = try await applyReturningVersionTransition(delta)
    }

    /// Atomically applies `delta` inside actor isolation and returns the exact
    /// before/after mutation version transition.
    public func applyReturningVersionTransition(
        _ delta: GmailStoreDelta
    ) async throws -> GmailStoreVersionTransition? {
        try validate(accountID: delta.accountID)
        guard var current = snapshots[delta.accountID] else {
            throw GmailAccountStoreError.accountMismatch
        }
        let versionBefore = mutationVersion
        var labels = Dictionary(uniqueKeysWithValues: current.labels.map { ($0.id, $0) })
        var messages = Dictionary(uniqueKeysWithValues: current.messages.map { ($0.id, $0) })
        for label in delta.upsertedLabels {
            try validate(label: label)
            labels[label.id] = label
        }
        for id in delta.removedLabelIDs {
            try validate(labelID: id)
            labels.removeValue(forKey: id)
            for (messageID, message) in messages where message.labelIDs.contains(id) {
                messages[messageID] = message.withLabelIDs(message.labelIDs.filter { $0 != id })
            }
        }
        for message in delta.upsertedMessages {
            try validate(message: message)
            messages[message.id] = message.preservingCachedContent(from: messages[message.id])
        }
        for id in delta.removedMessageIDs {
            try validate(messageID: id)
            messages.removeValue(forKey: id)
        }
        current = GmailAccountSnapshot(
            accountID: current.accountID,
            state: GmailAccountState(
                accountID: current.state.accountID,
                emailAddress: current.state.emailAddress,
                historyID: delta.historyID ?? current.state.historyID,
                lastFullSyncAt: current.state.lastFullSyncAt,
                lastDeltaSyncAt: delta.lastDeltaSyncAt ?? current.state.lastDeltaSyncAt,
                metadataHeadersVersion: delta.metadataHeadersVersion ?? current.state.metadataHeadersVersion
            ),
            labels: labels.values.sorted { $0.id < $1.id },
            messages: messages.values.sorted { $0.id < $1.id }
        )
        removeStoredParts(accountID: delta.accountID, messageIDs: Set(delta.removedMessageIDs))
        snapshots[delta.accountID] = current
        if !delta.upsertedLabels.isEmpty
            || !delta.removedLabelIDs.isEmpty
            || !delta.upsertedMessages.isEmpty
            || !delta.removedMessageIDs.isEmpty {
            mutationVersion &+= 1
        }
        return GmailStoreVersionTransition(before: versionBefore, after: mutationVersion)
    }

    /// Lists account messages.
    public func messages(accountID: String) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        return snapshots[accountID]?.messages ?? []
    }

    /// Reads an ID-ordered search page from the in-memory snapshot.
    public func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        return Array((snapshots[accountID]?.messages ?? []).filter { message in afterMessageID.map { message.id > $0 } ?? true }
            .sorted { $0.id < $1.id }.prefix(max(
                0,
                limit
            )))
    }

    /// Looks up one message.
    public func message(accountID: String, messageID: String) async throws -> GmailMessage? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return snapshots[accountID]?.messages.first { $0.id == messageID }
    }

    /// Lists labels.
    public func labels(accountID: String) async throws -> [GmailLabel] {
        try validate(accountID: accountID)
        return snapshots[accountID]?.labels ?? []
    }

    /// Returns label joins for one message.
    public func messageLabelIDs(accountID: String, messageID: String) async throws -> [String] {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return snapshots[accountID]?.messages.first { $0.id == messageID }?.labelIDs ?? []
    }

    /// Computes per-label unread and total counts from the in-memory message snapshot.
    public func labelCounts(accountID: String) async throws -> [String: GmailLabelCount] {
        try validate(accountID: accountID)
        let messages = snapshots[accountID]?.messages ?? []
        var totals: [String: Int] = [:]
        var unreads: [String: Int] = [:]
        var allMailTotal = 0
        for message in messages {
            let labelSet = Set(message.labelIDs)
            let isUnread = labelSet.contains("UNREAD")
            if !labelSet.contains("TRASH"), !labelSet.contains("SPAM") {
                allMailTotal += 1
            }
            for labelID in labelSet {
                totals[labelID, default: 0] += 1
                if isUnread {
                    unreads[labelID, default: 0] += 1
                }
            }
        }
        var result: [String: GmailLabelCount] = [:]
        result.reserveCapacity(totals.count + 1)
        for (labelID, total) in totals {
            result[labelID] = GmailLabelCount(unread: unreads[labelID] ?? 0, total: total)
        }
        if allMailTotal > 0 {
            result["ALL_MAIL"] = GmailLabelCount(unread: 0, total: allMailTotal)
        }
        return result
    }

    public func cachedBody(accountID: String, messageID: String) async throws -> MessageBody? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return bodies[cacheKey(accountID: accountID, value: messageID)]
    }

    public func storeBody(_ body: MessageBody, accountID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: body.messageID)
        bodies[cacheKey(accountID: accountID, value: body.messageID)] = body
    }

    public func cachedRawSource(accountID: String, messageID: String) async throws -> String? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        guard let source = rawSources[cacheKey(accountID: accountID, value: messageID)] else { return nil }
        switch source {
        case .legacyText(let text): return text
        case .bytes(let data): return IMAPMessageBodyParser().rawMessageString(from: data)
        }
    }

    public func storeRawSource(_ source: String, accountID: String, messageID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        rawSources[cacheKey(accountID: accountID, value: messageID)] = .legacyText(source)
    }

    /// Reads source octets without accepting legacy text as byte-identical MIME.
    public func cachedRawMessageData(accountID: String, messageID: String) async throws -> Data? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        guard case .bytes(let data) = rawSources[cacheKey(accountID: accountID, value: messageID)] else { return nil }
        return data
    }

    /// Stores original source bytes in the existing account-scoped content cache.
    public func storeRawMessageData(_ data: Data, accountID: String, messageID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        rawSources[cacheKey(accountID: accountID, value: messageID)] = .bytes(data)
    }

    public func cachedAttachment(accountID: String, attachmentID: String) async throws -> Data? {
        try validate(accountID: accountID)
        try validate(messageID: attachmentID)
        return attachments[cacheKey(accountID: accountID, value: attachmentID)]
    }

    public func storeAttachment(_ data: Data, accountID: String, attachmentID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: attachmentID)
        attachments[cacheKey(accountID: accountID, value: attachmentID)] = data
    }

    private func removeStoredParts(accountID: String, messageIDs: Set<String>) {
        guard !messageIDs.isEmpty else { return }
        let prefix = "\(accountID)|"
        bodies = bodies.filter { key, _ in
            !key.hasPrefix(prefix) || !messageIDs.contains(String(key.dropFirst(prefix.count)))
        }
        rawSources = rawSources.filter { key, _ in
            !key.hasPrefix(prefix) || !messageIDs.contains(String(key.dropFirst(prefix.count)))
        }
        attachments = attachments.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let attachmentID = String(key.dropFirst(prefix.count))
            return !messageIDs.contains { messageID in
                attachmentID == messageID || attachmentID.hasPrefix("gmail-attachment:\(messageID):")
            }
        }
    }

    public func removeCachedContent(accountID: String, messageIDs: Set<String>) async throws {
        try validate(accountID: accountID)
        removeStoredParts(accountID: accountID, messageIDs: messageIDs)
        if var current = snapshots[accountID] {
            current = GmailAccountSnapshot(
                accountID: current.accountID,
                state: current.state,
                labels: current.labels,
                messages: current.messages.map { message in
                    messageIDs.contains(message.id) ? message.withoutContent() : message
                }
            )
            snapshots[accountID] = current
        }
    }

    public func removeAllCachedContent(accountID: String) async throws {
        try validate(accountID: accountID)
        let prefix = "\(accountID)|"
        bodies = bodies.filter { !$0.key.hasPrefix(prefix) }
        rawSources = rawSources.filter { !$0.key.hasPrefix(prefix) }
        attachments = attachments.filter { !$0.key.hasPrefix(prefix) }
        if var current = snapshots[accountID] {
            current = GmailAccountSnapshot(
                accountID: current.accountID,
                state: current.state,
                labels: current.labels,
                messages: current.messages.map { $0.withoutContent() }
            )
            snapshots[accountID] = current
        }
    }

    private static func attachmentIDs(_ message: GmailMessage) -> [String] {
        message.payload?.cachedAttachmentIDs(messageID: message.id) ?? []
    }

    private func cacheKey(accountID: String, value: String) -> String {
        "\(accountID)|\(value)"
    }
}

extension InMemoryGmailAccountStore: GmailReadCacheStore {}

extension GmailMessage {
    /// The same message with other labels.
    func withLabelIDs(_ labels: [String]) -> GmailMessage {
        GmailMessage(
            id: id,
            threadID: threadID,
            labelIDs: labels,
            snippet: snippet,
            historyID: historyID,
            internalDate: internalDate,
            sizeEstimate: sizeEstimate,
            payload: payload,
            raw: raw
        )
    }
}

public extension GmailAccountStore {
    /// Legacy stores may scan their snapshot; durable stores should index native thread identity.
    func cachedConversationMessages(accountID: String, threadID: String, afterMessageID: String?,
                                    limit: Int) async throws -> [GmailMessage] {
        let all = try await messages(accountID: accountID)
        return Array(all.filter { message in
            let nativeID = message.threadID.flatMap { $0.isEmpty ? nil : $0 } ?? message.id
            return nativeID == threadID && (afterMessageID.map { message.id > $0 } ?? true)
        }.sorted { $0.id < $1.id }.prefix(max(0, limit)))
    }

    /// Legacy adapters may materialize their snapshot; durable stores should implement bounded reads.
    func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage] {
        try await Array(messages(accountID: accountID).filter { message in afterMessageID.map { message.id > $0 } ?? true }
            .sorted { $0.id < $1.id }.prefix(max(
                0,
                limit
            )))
    }

    /// Default no-op cache for stores that only implement canonical metadata.
    func cachedBody(accountID: String, messageID: String) async throws -> MessageBody? { nil }
    /// Default no-op cache write for metadata-only stores.
    func storeBody(_ body: MessageBody, accountID: String) async throws {}
    /// Default no-op raw-source cache.
    func cachedRawSource(accountID: String, messageID: String) async throws -> String? { nil }
    /// Default no-op raw-source write.
    func storeRawSource(_ source: String, accountID: String, messageID: String) async throws {}
    /// Metadata-only stores have no original MIME cache.
    func cachedRawMessageData(accountID: String, messageID: String) async throws -> Data? { nil }
    /// Metadata-only stores leave original MIME caching to their read adapter.
    func storeRawMessageData(_ data: Data, accountID: String, messageID: String) async throws {}
    /// Default no-op attachment cache.
    func cachedAttachment(accountID: String, attachmentID: String) async throws -> Data? { nil }
    /// Default no-op attachment write.
    func storeAttachment(_ data: Data, accountID: String, attachmentID: String) async throws {}
    func removeCachedContent(accountID: String, messageIDs: Set<String>) async throws {}
    func removeAllCachedContent(accountID: String) async throws {}
}

func validate(accountID: String) throws {
    guard !accountID.isEmpty else { throw GmailAccountStoreError.invalidAccountID }
}

func validate(messageID: String) throws {
    guard !messageID.isEmpty else { throw GmailAccountStoreError.invalidMessageID }
}

func validate(labelID: String) throws {
    guard !labelID.isEmpty else { throw GmailAccountStoreError.invalidLabelID }
}

func validate(message: GmailMessage) throws {
    try validate(messageID: message.id)
    for labelID in message.labelIDs {
        try validate(labelID: labelID)
    }
}

func validate(label: GmailLabel) throws {
    try validate(labelID: label.id)
}

func validate(snapshot: GmailAccountSnapshot) throws {
    try validate(accountID: snapshot.accountID)
    guard snapshot.state.accountID == snapshot.accountID else {
        throw GmailAccountStoreError.accountMismatch
    }
    for label in snapshot.labels {
        try validate(label: label)
    }
    for message in snapshot.messages {
        try validate(message: message)
    }
}

enum GmailMessageDateOrdering {
    private static let formatterLock = NSLock()
    private static let rfc2822DateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()

    /// Parses stored millisecond `internalDate` matching SQLite `CAST(json_extract(..., '$.internalDate') AS INTEGER)`.
    static func internalDateMilliseconds(of message: GmailMessage) -> Int64? {
        message.internalDate.map { Int64($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
    }

    /// Computes the canonical `MessageHeader.date` for a Gmail message: RFC 2822 `Date` header first, then `internalDate`, then
    /// `.distantPast`.
    static func parseDate(_ headerDateValue: String?, internalDate: String?) -> Date {
        if let headerDateValue {
            if let fast = parseRFC2822Fast(headerDateValue) {
                return fast
            }
            let parsed = formatterLock.withLock {
                rfc2822DateFormatter.date(from: headerDateValue)
            }
            if let parsed { return parsed }
        }
        if let internalDate, let milliseconds = Double(internalDate) {
            return Date(timeIntervalSince1970: milliseconds / 1000)
        }
        return .distantPast
    }

    /// Lock-free parser for standard RFC 2822 timestamps (`"Tue, 02 Dec 2026 09:28:14 +0000"`).
    /// Returns `nil` for non-standard formats so callers fall back to `DateFormatter`.
    private static func parseRFC2822Fast(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count >= 25 else { return nil }
        var index = 0
        // Optional weekday prefix ("Mon, ")
        if let comma = bytes.firstIndex(of: 44) {
            guard comma == 3 else { return nil }
            index = comma + 1
            while index < bytes.count, bytes[index] == 32 {
                index += 1
            }
        }
        func parseInt(_ maxDigits: Int) -> Int? {
            var value = 0
            var count = 0
            while index < bytes.count, count < maxDigits {
                let b = bytes[index]
                guard b >= 48, b <= 57 else { break }
                value = value * 10 + Int(b - 48)
                index += 1
                count += 1
            }
            return count > 0 ? value : nil
        }
        func skipSpaces() {
            while index < bytes.count, bytes[index] == 32 {
                index += 1
            }
        }
        guard let day = parseInt(2), (1 ... 31).contains(day) else { return nil }
        skipSpaces()
        guard index + 3 <= bytes.count else { return nil }
        let m0 = bytes[index] | 32
        let m1 = bytes[index + 1] | 32
        let m2 = bytes[index + 2] | 32
        let monthKey = (UInt32(m0) << 16) | (UInt32(m1) << 8) | UInt32(m2)
        let month: Int
        switch monthKey {
        case 0x6A616E: month = 1 // jan
        case 0x666562: month = 2 // feb
        case 0x6D6172: month = 3 // mar
        case 0x617072: month = 4 // apr
        case 0x6D6179: month = 5 // may
        case 0x6A756E: month = 6 // jun
        case 0x6A756C: month = 7 // jul
        case 0x617567: month = 8 // aug
        case 0x736570: month = 9 // sep
        case 0x6F6374: month = 10 // oct
        case 0x6E6F76: month = 11 // nov
        case 0x646563: month = 12 // dec
        default: return nil
        }
        index += 3
        skipSpaces()
        guard let year = parseInt(4), year >= 1970, year <= 2999 else { return nil }
        skipSpaces()
        guard let hour = parseInt(2), (0 ... 23).contains(hour),
              index < bytes.count, bytes[index] == 58 else { return nil }
        index += 1
        guard let minute = parseInt(2), (0 ... 59).contains(minute),
              index < bytes.count, bytes[index] == 58 else { return nil }
        index += 1
        guard let second = parseInt(2), (0 ... 60).contains(second) else { return nil }
        skipSpaces()
        guard index < bytes.count else { return nil }
        let tzSign: Int
        if bytes[index] == 43 { tzSign = 1 }
        else if bytes[index] == 45 { tzSign = -1 }
        else { return nil }
        index += 1
        guard index + 4 <= bytes.count,
              let tzHours = parseInt(2), (0 ... 23).contains(tzHours),
              let tzMinutes = parseInt(2), (0 ... 59).contains(tzMinutes) else { return nil }
        // Reject unexpected trailing non-whitespace tokens (e.g. parenthesized comments fall back cleanly).
        skipSpaces()
        if index < bytes.count { return nil }
        // Howard Hinnant civil-from-days algorithm (pure integer, UTC, zero allocations).
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSinceEpoch = era * 146_097 + doe - 719_468
        let tzOffsetSeconds = tzSign * (tzHours * 3600 + tzMinutes * 60)
        let epochSeconds = Int64(daysSinceEpoch) * 86400 + Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
        return Date(timeIntervalSince1970: TimeInterval(epochSeconds))
    }

    /// Returns the projected `MessageHeader.date` for `message` using the exact same rules as
    /// `GmailAPIBackend.header(from:folderID:labels:)`.
    static func projectedDate(of message: GmailMessage) -> Date {
        let dateHeader = message.payload?.headers.first { $0.name.lowercased() == "date" }?.value
        return parseDate(dateHeader, internalDate: message.internalDate)
    }

    /// Matches SQLite `ORDER BY internal_date DESC, message_id ASC` (NULLs last).
    static func isOrderedBefore(_ lhs: GmailMessage, _ rhs: GmailMessage) -> Bool {
        switch (internalDateMilliseconds(of: lhs), internalDateMilliseconds(of: rhs)) {
        case (let left?, let right?):
            return left == right ? lhs.id < rhs.id : left > right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs.id < rhs.id
        }
    }

    /// Matches SQLite `ORDER BY header_date DESC, message_id ASC`.
    static func isOrderedBeforeByProjectedDate(_ lhs: GmailMessage, _ rhs: GmailMessage) -> Bool {
        let left = projectedDate(of: lhs).timeIntervalSince1970
        let right = projectedDate(of: rhs).timeIntervalSince1970
        return left == right ? lhs.id < rhs.id : left > right
    }
}

public extension GmailAccountStore {
    /// Default projection for in-memory/custom stores; SQLite overrides with an indexed query.
    func messages(accountID: String, labelID: String, offset: Int, limit: Int) async throws -> [GmailMessage] {
        guard limit > 0 else { return [] }
        let isAllMail = labelID.uppercased() == "ALL_MAIL"
        return try await Array(messages(accountID: accountID)
            .filter { message in
                if isAllMail {
                    return !message.labelIDs.contains("TRASH") && !message.labelIDs.contains("SPAM")
                }
                return message.labelIDs.contains(labelID)
            }
            .sorted(by: GmailMessageDateOrdering.isOrderedBefore)
            .dropFirst(max(0, offset))
            .prefix(limit))
    }

    /// Default bounded label projection ordered and filtered by projected header date; SQLite overrides with an indexed query.
    func boundedMessages(
        accountID: String,
        labelID: String,
        since: Date?,
        limit: Int
    ) async throws -> [GmailMessage] {
        guard limit > 0 else { return [] }
        let cutoff = since?.timeIntervalSince1970
        return try await Array(messages(accountID: accountID)
            .filter { message in
                guard message.labelIDs.contains(labelID) else { return false }
                guard let cutoff else { return true }
                return GmailMessageDateOrdering.projectedDate(of: message).timeIntervalSince1970 >= cutoff
            }
            .sorted(by: GmailMessageDateOrdering.isOrderedBeforeByProjectedDate)
            .prefix(limit))
    }

    /// Default bounded All Mail projection excluding `TRASH` and `SPAM`, ordered and filtered by projected header date; SQLite
    /// overrides with an indexed query.
    func allMailMessages(accountID: String, since: Date?, limit: Int) async throws -> [GmailMessage] {
        guard limit > 0 else { return [] }
        let cutoff = since?.timeIntervalSince1970
        return try await Array(messages(accountID: accountID)
            .filter { message in
                guard !message.labelIDs.contains("TRASH"), !message.labelIDs.contains("SPAM") else {
                    return false
                }
                guard let cutoff else { return true }
                return GmailMessageDateOrdering.projectedDate(of: message).timeIntervalSince1970 >= cutoff
            }
            .sorted(by: GmailMessageDateOrdering.isOrderedBeforeByProjectedDate)
            .prefix(limit))
    }
}
