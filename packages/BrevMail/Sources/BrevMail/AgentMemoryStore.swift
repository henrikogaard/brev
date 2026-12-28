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

import BrevAI
import BrevBackend
import BrevSettings
import Foundation
#if os(macOS)
import Darwin
#endif

/// Semantic bucket for a persistent user fact stored inside Brev's sandboxed `AgentMemoryStore`.
public enum AgentMemoryCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case identityAndStyle
    case keyPeople
    case schedulingPreferences
    case triageAndRules
    case activeProjects

    /// Localized heading shown in Settings and prompt summaries.
    public var displayTitle: String {
        switch self {
        case .identityAndStyle:
            String(localized: "Identity & style", bundle: .module)
        case .keyPeople:
            String(localized: "Key people", bundle: .module)
        case .schedulingPreferences:
            String(localized: "Scheduling", bundle: .module)
        case .triageAndRules:
            String(localized: "Triage & alerts", bundle: .module)
        case .activeProjects:
            String(localized: "Active projects", bundle: .module)
        }
    }

    /// Stable English prompt heading kept language-neutral for model context.
    var promptHeading: String {
        switch self {
        case .identityAndStyle: "Identity & communication style"
        case .keyPeople: "Key people & relationships"
        case .schedulingPreferences: "Scheduling preferences"
        case .triageAndRules: "Triage & alert preferences"
        case .activeProjects: "Active projects"
        }
    }
}

/// Origin of a memory entry so the user can inspect why Brev remembers each fact.
public enum AgentMemoryProvenance: String, Codable, Hashable, Sendable {
    /// Explicitly stated by the user in chat or Settings.
    case userExplicit
    /// Derived deterministically from trusted local Brev state (accounts, VIPs, Contacts, Settings).
    case derivedLocalState
    /// Proposed by the assistant and explicitly approved by the user.
    case approvedSuggestion

    /// Localized provenance label shown in Settings.
    public var displayTitle: String {
        switch self {
        case .userExplicit:
            String(localized: "You told Brev", bundle: .module)
        case .derivedLocalState:
            String(localized: "From your accounts and settings", bundle: .module)
        case .approvedSuggestion:
            String(localized: "Approved suggestion", bundle: .module)
        }
    }
}

/// One persistent fact remembered about the user inside Brev's encrypted sandboxed store.
public struct AgentMemoryEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var category: AgentMemoryCategory
    public var fact: String
    public var provenance: AgentMemoryProvenance
    public var createdAt: Date
    public var updatedAt: Date
    public var expiresAt: Date?
    public var isPinned: Bool

    /// Creates a persistent agent memory entry.
    public init(
        id: UUID = UUID(),
        category: AgentMemoryCategory,
        fact: String,
        provenance: AgentMemoryProvenance = .userExplicit,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        expiresAt: Date? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.category = category
        self.fact = fact
        self.provenance = provenance
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
        self.isPinned = isPinned
    }

    /// Returns whether the entry has passed its optional expiry timestamp.
    public func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

/// Errors thrown when persisting or validating agent memory writes.
public enum AgentMemoryWriteError: Error, LocalizedError, Equatable, Sendable {
    case emptyFact
    case factTooLong(maxCharacters: Int)
    case containsSensitiveSecret
    case untrustedTurnRequiresApproval
    case paused
    case entryNotFound
    case staleUndo
    case capacityFull(maxEntries: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyFact:
            String(localized: "Enter a memory fact before saving.", bundle: .module)
        case .factTooLong(let maxCharacters):
            String(
                format: String(localized: "Memory facts must be %d characters or fewer.", bundle: .module),
                maxCharacters
            )
        case .containsSensitiveSecret:
            String(
                localized: "Brev blocked saving this memory because it looks like a code, password, key, or financial identifier.",
                bundle: .module
            )
        case .untrustedTurnRequiresApproval:
            String(
                localized: "Memory updates after reading email require your explicit approval.",
                bundle: .module
            )
        case .paused:
            String(localized: "Agent memory is currently paused in Settings.", bundle: .module)
        case .entryNotFound:
            String(localized: "That memory item could not be found.", bundle: .module)
        case .staleUndo:
            String(
                localized: "This memory item changed after it was saved, so Undo was skipped to avoid overwriting newer edits.",
                bundle: .module
            )
        case .capacityFull(let maxEntries):
            String(
                format: String(
                    localized: "Agent memory is full (%d pinned items). Unpin or delete an older item before saving another.",
                    bundle: .module
                ),
                maxEntries
            )
        }
    }
}

/// Fail-closed detector rejecting OTPs, keys, passwords, IBANs, and card numbers from memory storage.
public enum AgentMemorySecretFilter {
    private static let patterns: [String] = [
        // API keys, tokens, and private keys.
        #"\b(?:sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{16,}|oc_sk_[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{20,}|AKIA[0-9A-Z]{16})\b"#,
        #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{16,}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        // Explicit credential assignments.
        #"(?i)\b(?:password|passphrase|passwd|secret\s*key|api\s*key|recovery\s*phrase|seed\s*phrase|pin\s*code|pin)\s*[:=]\s*\S{3,}"#,
        // IBAN (2-letter country + 2 check digits + 11–30 alphanumeric BBAN, allowing spaces).
        #"\b[A-Z]{2}\d{2}(?:[ -]?[A-Z0-9]){11,30}\b"#,
        // Payment card numbers (13–19 digits with optional spaces or hyphens).
        #"(?<!\d)(?:\d[ -]?){13,19}(?!\d)"#
    ]

    /// Returns `true` when `text` contains a sign-in code, auth link, API key, password, IBAN, or card number.
    public static func containsSensitiveSecret(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if ProactiveTriageRedactor.redactSignInCodes(trimmed) != trimmed {
            return true
        }
        if SignInCodeDetector.detect(in: trimmed) != nil {
            return true
        }
        return patterns.contains { pattern in
            trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }
}

/// Receipt returned when saving a memory fact so Undo can restore updates or delete inserts losslessly.
public struct AgentMemoryMutationReceipt: Identifiable, Equatable, Sendable {
    /// Unique identifier for this specific mutation so multiple updates to one entry never collide.
    public let id: UUID
    /// Resulting persisted entry.
    public let entry: AgentMemoryEntry
    /// Prior entry overwritten by a deduplicated update, or `nil` when newly inserted.
    public let previousEntry: AgentMemoryEntry?
    /// Pre-existing active entries evicted by capacity enforcement during this insert, restored on Undo.
    public let evictedEntries: [AgentMemoryEntry]

    /// Creates a memory mutation receipt.
    public init(
        id: UUID = UUID(),
        entry: AgentMemoryEntry,
        previousEntry: AgentMemoryEntry?,
        evictedEntries: [AgentMemoryEntry] = []
    ) {
        self.id = id
        self.entry = entry
        self.previousEntry = previousEntry
        self.evictedEntries = evictedEntries
    }
}

/// Encrypted, sandbox-scoped persistent memory store shared across Brev's built-in assistant
/// and (when explicitly opted in) local ACP/MCP agents.
///
/// Data is encrypted at rest using `LocalStoreCipher` (`BRV1` AES-256-GCM + device-only Keychain key),
/// excluded from backups, and guarded against both silent email-driven writes and secret persistence.
public actor AgentMemoryStore {
    /// Maximum UTF-8 characters accepted in a single memory entry.
    public static let maxFactLength = 400
    /// Hard ceiling on stored memory entries to keep prompts fast and bounded.
    public static let maxEntryCount = 200
    /// Default UTF-8 byte budget injected into a single assistant turn.
    public static let defaultPromptMaxBytes = 2048

    /// Process-wide encrypted store under Brev's sandboxed Application Support directory.
    public static let shared = AgentMemoryStore(
        fileURL: defaultFileURL(),
        cipher: .defaultForDiskStore()
    )

    private struct StorageEnvelope: Codable {
        var version: Int
        var isPaused: Bool
        var entries: [AgentMemoryEntry]
    }

    private let fileURL: URL?
    private let cipher: LocalStoreCipher
    private var loadedState: StorageEnvelope?

    /// Default sandbox-contained file URL (`Application Support/Brev/agent-memory.brv1`).
    public static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Brev", isDirectory: true)
            .appendingPathComponent("agent-memory.brv1", isDirectory: false)
    }

    /// Creates a store backed by `fileURL` (`nil` keeps state purely in memory for tests).
    public init(
        fileURL: URL? = AgentMemoryStore.defaultFileURL(),
        cipher: LocalStoreCipher = .defaultForDiskStore()
    ) {
        self.fileURL = fileURL
        self.cipher = cipher
    }

    /// Returns whether memory learning/writes are currently paused.
    public func isPaused() throws -> Bool {
        try loadState().isPaused
    }

    /// Pauses or resumes saving new memory entries without deleting existing entries.
    public func setPaused(_ paused: Bool) throws {
        var state = try loadState()
        state.isPaused = paused
        try persist(state)
    }

    /// Lists stored memory entries, optionally filtered by `category` and expiry.
    /// Returns an empty list while memory is paused unless `includeWhenPaused` is `true`
    /// (reserved for Settings inspection so paused memory is never injected into prompts or tools).
    public func entries(
        category: AgentMemoryCategory? = nil,
        includeExpired: Bool = false,
        includeWhenPaused: Bool = false,
        now: Date = Date()
    ) throws -> [AgentMemoryEntry] {
        let state = try loadState()
        if state.isPaused, !includeWhenPaused {
            return []
        }
        return state.entries
            .filter { entry in
                if let category, entry.category != category { return false }
                if !includeExpired, entry.isExpired(at: now) { return false }
                return true
            }
            .sorted(by: Self.sortEntries)
    }

    /// Lists stored memory entries for Settings inspection even while Agent Memory is paused.
    public func inspectableEntries(
        category: AgentMemoryCategory? = nil,
        includeExpired: Bool = false,
        now: Date = Date()
    ) throws -> [AgentMemoryEntry] {
        try entries(category: category, includeExpired: includeExpired, includeWhenPaused: true, now: now)
    }

    /// Stores or updates a persistent memory fact and returns a mutation receipt supporting lossless Undo.
    @discardableResult
    public func rememberWithReceipt(
        _ rawFact: String,
        category: AgentMemoryCategory,
        provenance: AgentMemoryProvenance = .userExplicit,
        readUntrustedContentInTurn: Bool = false,
        userExplicitlyApproved: Bool = false,
        expiresAt: Date? = nil,
        isPinned: Bool = false,
        now: Date = Date()
    ) throws -> AgentMemoryMutationReceipt {
        var state = try loadState()
        guard !state.isPaused else {
            throw AgentMemoryWriteError.paused
        }
        if readUntrustedContentInTurn, !userExplicitlyApproved {
            throw AgentMemoryWriteError.untrustedTurnRequiresApproval
        }

        let cleaned = Self.cleanedFact(rawFact)
        guard !cleaned.isEmpty else {
            throw AgentMemoryWriteError.emptyFact
        }
        guard cleaned.count <= Self.maxFactLength else {
            throw AgentMemoryWriteError.factTooLong(maxCharacters: Self.maxFactLength)
        }
        guard !AgentMemorySecretFilter.containsSensitiveSecret(cleaned) else {
            throw AgentMemoryWriteError.containsSensitiveSecret
        }

        let normalizedNew = Self.normalizedComparisonKey(cleaned)
        if let existingIndex = state.entries.firstIndex(where: {
            Self.normalizedComparisonKey($0.fact) == normalizedNew
        }) {
            let previous = state.entries[existingIndex]
            let wasExpired = previous.isExpired(at: now)
            var updated = previous
            updated.category = category
            updated.updatedAt = now
            if wasExpired {
                // Treat an expired match as a freshly remembered fact rather than preserving its past expiry.
                updated.fact = cleaned
                updated.createdAt = now
                updated.expiresAt = expiresAt
                updated.isPinned = isPinned
                updated.provenance = provenance
            } else {
                updated.expiresAt = expiresAt ?? updated.expiresAt
                updated.isPinned = updated.isPinned || isPinned
                if provenance == .userExplicit {
                    updated.provenance = .userExplicit
                }
            }
            state.entries[existingIndex] = updated
            let evicted = Self.enforceCapacity(&state.entries, now: now)
            guard !evicted.contains(where: { $0.id == updated.id }) else {
                throw AgentMemoryWriteError.capacityFull(maxEntries: Self.maxEntryCount)
            }
            try persist(state)
            return AgentMemoryMutationReceipt(
                entry: updated,
                previousEntry: previous,
                evictedEntries: evicted
            )
        }

        let entry = AgentMemoryEntry(
            category: category,
            fact: cleaned,
            provenance: provenance,
            createdAt: now,
            updatedAt: now,
            expiresAt: expiresAt,
            isPinned: isPinned
        )
        state.entries.append(entry)
        let evicted = Self.enforceCapacity(&state.entries, now: now)
        guard !evicted.contains(where: { $0.id == entry.id }) else {
            throw AgentMemoryWriteError.capacityFull(maxEntries: Self.maxEntryCount)
        }
        try persist(state)
        return AgentMemoryMutationReceipt(
            entry: entry,
            previousEntry: nil,
            evictedEntries: evicted
        )
    }

    /// Reverts a previous `rememberWithReceipt` mutation: restores `previousEntry` for updates or removes an insert
    /// and restores any capacity-evicted entries, rejecting stale Undo attempts when the stored entry changed.
    public func undoRemember(_ receipt: AgentMemoryMutationReceipt) throws {
        var state = try loadState()
        guard let index = state.entries.firstIndex(where: { $0.id == receipt.entry.id }),
              state.entries[index] == receipt.entry
        else {
            throw AgentMemoryWriteError.staleUndo
        }
        if let previous = receipt.previousEntry {
            state.entries[index] = previous
        } else {
            state.entries.remove(at: index)
        }
        if !receipt.evictedEntries.isEmpty {
            var existingIDs = Set(state.entries.map(\.id))
            var existingKeys = Set(state.entries.map { Self.normalizedComparisonKey($0.fact) })
            for evicted in receipt.evictedEntries {
                guard state.entries.count < Self.maxEntryCount else { break }
                let key = Self.normalizedComparisonKey(evicted.fact)
                guard existingIDs.insert(evicted.id).inserted,
                      existingKeys.insert(key).inserted
                else { continue }
                state.entries.append(evicted)
            }
        }
        try persist(state)
    }

    /// Stores or updates a persistent memory fact after enforcing pause, prompt-injection, and secret checks.
    @discardableResult
    public func remember(
        _ rawFact: String,
        category: AgentMemoryCategory,
        provenance: AgentMemoryProvenance = .userExplicit,
        readUntrustedContentInTurn: Bool = false,
        userExplicitlyApproved: Bool = false,
        expiresAt: Date? = nil,
        isPinned: Bool = false,
        now: Date = Date()
    ) throws -> AgentMemoryEntry {
        try rememberWithReceipt(
            rawFact,
            category: category,
            provenance: provenance,
            readUntrustedContentInTurn: readUntrustedContentInTurn,
            userExplicitlyApproved: userExplicitlyApproved,
            expiresAt: expiresAt,
            isPinned: isPinned,
            now: now
        ).entry
    }

    /// Updates an existing memory entry by `id`, preserving its existing `expiresAt` timestamp.
    @discardableResult
    public func updatePreservingExpiry(
        id: UUID,
        fact rawFact: String,
        category: AgentMemoryCategory,
        isPinned: Bool,
        now: Date = Date()
    ) throws -> AgentMemoryEntry {
        let state = try loadState()
        guard let existing = state.entries.first(where: { $0.id == id }) else {
            throw AgentMemoryWriteError.entryNotFound
        }
        return try update(
            id: id,
            fact: rawFact,
            category: category,
            isPinned: isPinned,
            expiresAt: existing.expiresAt,
            now: now
        )
    }

    /// Updates an existing memory entry by `id`.
    @discardableResult
    public func update(
        id: UUID,
        fact rawFact: String,
        category: AgentMemoryCategory,
        isPinned: Bool,
        expiresAt: Date?,
        now: Date = Date()
    ) throws -> AgentMemoryEntry {
        var state = try loadState()
        guard let index = state.entries.firstIndex(where: { $0.id == id }) else {
            throw AgentMemoryWriteError.entryNotFound
        }
        let cleaned = Self.cleanedFact(rawFact)
        guard !cleaned.isEmpty else {
            throw AgentMemoryWriteError.emptyFact
        }
        guard cleaned.count <= Self.maxFactLength else {
            throw AgentMemoryWriteError.factTooLong(maxCharacters: Self.maxFactLength)
        }
        guard !AgentMemorySecretFilter.containsSensitiveSecret(cleaned) else {
            throw AgentMemoryWriteError.containsSensitiveSecret
        }

        var updated = state.entries[index]
        updated.fact = cleaned
        updated.category = category
        updated.isPinned = isPinned
        updated.expiresAt = expiresAt
        updated.updatedAt = now
        state.entries[index] = updated
        try persist(state)
        return updated
    }

    /// Deletes a single memory entry by `id`. Returns `true` if an entry was removed.
    @discardableResult
    public func forget(id: UUID) throws -> Bool {
        var state = try loadState()
        let before = state.entries.count
        state.entries.removeAll { $0.id == id }
        guard state.entries.count != before else { return false }
        try persist(state)
        return true
    }

    /// Deletes all entries whose text contains `query` (case-insensitive) and returns the removed count.
    @discardableResult
    public func forget(matchingQuery query: String) throws -> Int {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 0 }
        var state = try loadState()
        let before = state.entries.count
        state.entries.removeAll { $0.fact.lowercased().contains(needle) }
        let removed = before - state.entries.count
        if removed > 0 {
            try persist(state)
        }
        return removed
    }

    /// Removes every stored memory entry while preserving the pause setting.
    public func clearAll() throws {
        var state = try loadState()
        state.entries.removeAll()
        try persist(state)
    }

    /// Idempotently refreshes `.derivedLocalState` baseline facts from trusted user-owned Brev state
    /// without altering `.userExplicit` or `.approvedSuggestion` memories.
    public func seedTrustedLocalState(
        displayName: String?,
        accountSummaries: [String],
        vipContacts: [String],
        now: Date = Date()
    ) throws {
        var state = try loadState()
        guard !state.isPaused else { return }

        state.entries.removeAll { $0.provenance == .derivedLocalState }

        var candidates: [(AgentMemoryCategory, String)] = []
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            candidates.append((.identityAndStyle, "User name: \(name)"))
        }
        let cleanedAccounts = accountSummaries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedAccounts.isEmpty {
            candidates.append((
                .identityAndStyle,
                "Configured mail accounts: \(cleanedAccounts.prefix(5).joined(separator: ", "))"
            ))
        }
        let cleanedVIPs = vipContacts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedVIPs.isEmpty {
            candidates.append((.keyPeople, "VIP contacts: \(cleanedVIPs.prefix(10).joined(separator: ", "))"))
        }

        for (category, rawFact) in candidates {
            let cleaned = Self.cleanedFact(rawFact)
            guard !cleaned.isEmpty,
                  cleaned.count <= Self.maxFactLength,
                  !AgentMemorySecretFilter.containsSensitiveSecret(cleaned)
            else { continue }
            let key = Self.normalizedComparisonKey(cleaned)
            guard !state.entries.contains(where: { Self.normalizedComparisonKey($0.fact) == key }) else {
                continue
            }
            state.entries.append(
                AgentMemoryEntry(
                    category: category,
                    fact: cleaned,
                    provenance: .derivedLocalState,
                    createdAt: now,
                    updatedAt: now
                )
            )
        }

        Self.enforceCapacity(&state.entries, now: now)
        try persist(state)
    }

    /// Formats a bounded, UTF-8 byte-capped prompt block of active memory entries ordered by pinned and recency.
    public func promptSummary(
        category: AgentMemoryCategory? = nil,
        maxBytes: Int = AgentMemoryStore.defaultPromptMaxBytes,
        now: Date = Date()
    ) throws -> String {
        guard maxBytes > 0 else { return "" }
        let active = try entries(category: category, includeExpired: false, includeWhenPaused: false, now: now)
        guard !active.isEmpty else { return "" }

        var lines: [String] = []
        var usedBytes = 0

        for entry in active {
            let line = "- [\(entry.category.promptHeading)] \(entry.fact)"
            let lineBytes = line.utf8.count + (lines.isEmpty ? 0 : 1)
            if usedBytes + lineBytes > maxBytes {
                continue
            }
            lines.append(line)
            usedBytes += lineBytes
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Persistence (BRV1 AES-256-GCM)

    private func loadState() throws -> StorageEnvelope {
        if let loadedState {
            return loadedState
        }
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            let empty = StorageEnvelope(version: 1, isPaused: false, entries: [])
            loadedState = empty
            return empty
        }
        let storedData = try Data(contentsOf: fileURL)
        // Always require BRV1 encrypted envelopes for persisted memory files so unencrypted tampering fails closed.
        guard LocalStoreCipher.isEncrypted(storedData) else {
            throw LocalStoreCipherError.malformedEnvelope
        }
        let plaintext = try cipher.open(storedData)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(StorageEnvelope.self, from: plaintext)
        loadedState = envelope
        return envelope
    }

    private func persist(_ state: StorageEnvelope) throws {
        guard let fileURL else {
            loadedState = state
            return
        }

        let parentDir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        #if os(macOS)
        _ = chmod(parentDir.path, mode_t(0o700))
        #endif

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(state)
        let sealed = try cipher.seal(plaintext)

        #if os(iOS)
        try sealed.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try sealed.write(to: fileURL, options: .atomic)
        _ = chmod(fileURL.path, mode_t(0o600))
        #endif

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = fileURL
        try? mutableURL.setResourceValues(resourceValues)
        // Publish in-memory state only after encryption and atomic disk write succeed.
        loadedState = state
    }

    private static func cleanedFact(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedComparisonKey(_ fact: String) -> String {
        cleanedFact(fact).lowercased()
    }

    private static func sortEntries(_ lhs: AgentMemoryEntry, _ rhs: AgentMemoryEntry) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    @discardableResult
    private static func enforceCapacity(_ entries: inout [AgentMemoryEntry], now: Date) -> [AgentMemoryEntry] {
        guard entries.count > maxEntryCount else { return [] }
        entries.removeAll { $0.isExpired(at: now) }
        guard entries.count > maxEntryCount else { return [] }
        let sorted = entries.sorted(by: sortEntries)
        entries = Array(sorted.prefix(maxEntryCount))
        return Array(sorted.dropFirst(maxEntryCount))
    }

    /// Creates a decoupled `AgentMemorySettingsController` bridging this encrypted store into Settings UI.
    public nonisolated func settingsController() -> AgentMemorySettingsController {
        AgentMemorySettingsController(
            load: { [self] in
                await settingsSnapshot()
            },
            addFact: { [self] fact, category in
                _ = try await remember(
                    fact,
                    category: Self.memoryCategory(from: category),
                    provenance: .userExplicit,
                    readUntrustedContentInTurn: false,
                    userExplicitlyApproved: true
                )
                return await settingsSnapshot()
            },
            updateFact: { [self] id, fact, category, pinned in
                _ = try await updatePreservingExpiry(
                    id: id,
                    fact: fact,
                    category: Self.memoryCategory(from: category),
                    isPinned: pinned
                )
                return await settingsSnapshot()
            },
            deleteFact: { [self] id in
                _ = try await forget(id: id)
                return await settingsSnapshot()
            },
            setPaused: { [self] paused in
                try await setPaused(paused)
                return await settingsSnapshot()
            },
            clearAll: { [self] in
                try await clearAll()
                return await settingsSnapshot()
            }
        )
    }

    private func settingsSnapshot() -> AgentMemorySettingsSnapshot {
        let paused = (try? isPaused()) ?? false
        let items = (try? inspectableEntries(includeExpired: false)) ?? []
        return AgentMemorySettingsSnapshot(
            isPaused: paused,
            entries: items.map { entry in
                AgentMemorySettingsEntry(
                    id: entry.id,
                    fact: entry.fact,
                    category: Self.settingsCategory(from: entry.category),
                    pinned: entry.isPinned,
                    updatedAt: entry.updatedAt
                )
            }
        )
    }

    private static func settingsCategory(from category: AgentMemoryCategory) -> AgentMemorySettingsCategory {
        switch category {
        case .identityAndStyle: return .identityAndStyle
        case .keyPeople: return .keyPeople
        case .schedulingPreferences: return .schedulingPreferences
        case .triageAndRules: return .triageAndRules
        case .activeProjects: return .activeProjects
        }
    }

    private static func memoryCategory(from category: AgentMemorySettingsCategory) -> AgentMemoryCategory {
        switch category {
        case .identityAndStyle: return .identityAndStyle
        case .keyPeople: return .keyPeople
        case .schedulingPreferences: return .schedulingPreferences
        case .triageAndRules: return .triageAndRules
        case .activeProjects: return .activeProjects
        }
    }
}
