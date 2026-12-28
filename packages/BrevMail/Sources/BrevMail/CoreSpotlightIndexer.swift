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
import BrevSettings
@preconcurrency import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Seam wrapping `CSSearchableIndex` so unit tests stay deterministic and never touch the host Spotlight index.
public protocol SpotlightIndexClient: Sendable {
    /// Indexes or updates searchable items in the local Spotlight store.
    func indexSearchableItems(_ items: [CSSearchableItem]) async throws
    /// Removes searchable items matching the given unique identifiers.
    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws
    /// Removes all searchable items belonging to the given domain identifiers.
    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws
    /// Removes every searchable item previously indexed by Brev.
    func deleteAllSearchableItems() async throws
}

/// Production `SpotlightIndexClient` backed by `CSSearchableIndex.default()`.
public struct SystemSpotlightIndexClient: SpotlightIndexClient {
    /// Creates the default system CoreSpotlight index client.
    public init() {}

    /// Indexes searchable items when CoreSpotlight indexing is available on the device.
    public func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        guard CSSearchableIndex.isIndexingAvailable(), !items.isEmpty else { return }
        try await CSSearchableIndex.default().indexSearchableItems(items)
    }

    /// Removes searchable items matching the given identifiers when CoreSpotlight is available.
    public func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        guard CSSearchableIndex.isIndexingAvailable(), !identifiers.isEmpty else { return }
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers)
    }

    /// Removes searchable items matching the given domain identifiers when CoreSpotlight is available.
    public func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
        guard CSSearchableIndex.isIndexingAvailable(), !domainIdentifiers.isEmpty else { return }
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: domainIdentifiers)
    }

    /// Removes every searchable item indexed by Brev when CoreSpotlight is available.
    public func deleteAllSearchableItems() async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await CSSearchableIndex.default().deleteAllSearchableItems()
    }
}

/// Stable, round-trippable CoreSpotlight unique identifier encoding `(accountID, folderID, messageID)`.
public struct CoreSpotlightItemIdentifier: Equatable, Hashable, Sendable {
    private static let prefix = "eu.brevmail.brev.message.v1."

    /// Owning Brev account identifier.
    public let accountID: BrevAccount.ID
    /// Folder containing the message.
    public let folderID: Folder.ID
    /// Message identifier within that folder.
    public let messageID: MessageHeader.ID

    /// Creates an identifier tuple for a cached message.
    public init(accountID: BrevAccount.ID, folderID: Folder.ID, messageID: MessageHeader.ID) {
        self.accountID = accountID
        self.folderID = folderID
        self.messageID = messageID
    }

    /// Encodes the `(accountID, folderID, messageID)` tuple using URL-safe Base64 over a JSON array.
    public var uniqueIdentifier: String {
        let payload = [accountID, folderID, messageID]
        guard let data = try? JSONEncoder().encode(payload) else {
            return ""
        }
        let base64URL = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return Self.prefix + base64URL
    }

    /// Decodes a Spotlight unique identifier back into `(accountID, folderID, messageID)`.
    public init?(uniqueIdentifier: String) {
        guard uniqueIdentifier.hasPrefix(Self.prefix) else { return nil }
        let encoded = String(uniqueIdentifier.dropFirst(Self.prefix.count))
        guard !encoded.isEmpty else { return nil }

        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }

        guard let data = Data(base64Encoded: base64),
              let components = try? JSONDecoder().decode([String].self, from: data),
              components.count == 3,
              !components[0].isEmpty,
              !components[1].isEmpty,
              !components[2].isEmpty
        else {
            return nil
        }
        accountID = components[0]
        folderID = components[1]
        messageID = components[2]
    }
}

/// Opt-in, strictly on-device CoreSpotlight indexer for already-cached mail headers.
///
/// Performs zero network requests, skips Trash/Spam folders, redacts detected
/// sign-in codes and links, stays completely inert in mock/demo mode, and
/// purges indexed records immediately on opt-out, account removal, or deletion.
public actor CoreSpotlightIndexer {
    private static let domainPrefix = "eu.brevmail.brev.account."
    private static let maxContentDescriptionLength = 500
    private static let redactedCodePlaceholder = "••••••"

    private struct PendingDonation {
        var headersByKey: [String: MessageHeader] = [:]
        var headerOrder: [String] = []
        var foldersByID: [Folder.ID: Folder] = [:]
    }

    private let client: any SpotlightIndexClient
    private let isEnabled: @Sendable () -> Bool
    private let isMockMode: @Sendable () -> Bool
    private let batchSize: Int
    private let launchDeferral: Duration
    private let debounceDuration: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let createdAt: ContinuousClock.Instant
    private var accountGenerations: [BrevAccount.ID: UInt64] = [:]
    private var globalPurgeGeneration: UInt64 = 0
    private static let maxFingerprintsPerAccount = 50000
    private var indexedFingerprintsByAccount: [BrevAccount.ID: [String: Int]] = [:]
    private var pendingDonationsByAccount: [BrevAccount.ID: PendingDonation] = [:]
    private var scheduledDonationTasks: [BrevAccount.ID: (token: UInt64, task: Task<Void, Never>)] = [:]
    private var nextScheduleToken: UInt64 = 0

    private static func itemCacheKey(folderID: Folder.ID, messageID: MessageHeader.ID) -> String {
        "\(folderID)\u{1F}\(messageID)"
    }

    private static func searchableContentFingerprint(header: MessageHeader, folder: Folder) -> Int {
        var hasher = Hasher()
        hasher.combine(folder.id)
        hasher.combine(folder.name)
        hasher.combine(folder.role)
        hasher.combine(header.id)
        hasher.combine(header.subject)
        hasher.combine(header.snippet)
        hasher.combine(header.from)
        hasher.combine(header.to)
        hasher.combine(header.cc)
        hasher.combine(header.date)
        return hasher.finalize()
    }

    /// Creates an on-device CoreSpotlight indexer.
    /// - Parameters:
    ///   - client: Backing CoreSpotlight index client (injectable spy in tests).
    ///   - isEnabled: Closure reporting whether the user opted in to Spotlight indexing.
    ///   - isMockMode: Closure reporting whether Brev is running in mock/demo mode.
    ///   - batchSize: Maximum number of items written per Spotlight batch.
    ///   - launchDeferral: Minimum grace period after creation before scheduled donations flush.
    ///   - debounceDuration: Coalescing delay for rapid scheduled header updates.
    ///   - sleep: Waits that long. Tests decide themselves when the time has passed.
    public init(
        client: any SpotlightIndexClient = SystemSpotlightIndexClient(),
        isEnabled: @escaping @Sendable () -> Bool = { SpotlightIndexingSettings.load().isEnabled },
        isMockMode: @escaping @Sendable () -> Bool = { CoreSpotlightIndexer.isRunningInMockMode() },
        batchSize: Int = 50,
        launchDeferral: Duration = .seconds(5),
        debounceDuration: Duration = .milliseconds(750),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.client = client
        self.isEnabled = isEnabled
        self.isMockMode = isMockMode
        self.batchSize = max(1, batchSize)
        self.launchDeferral = launchDeferral
        self.debounceDuration = debounceDuration
        self.sleep = sleep
        createdAt = ContinuousClock.now
    }

    /// Returns the stable Spotlight domain identifier for an account.
    public static func domainIdentifier(for accountID: BrevAccount.ID) -> String {
        domainPrefix + accountID
    }

    /// Returns `false` for Trash and Spam folders so sensitive or unwanted mail is never indexed.
    public static func isFolderIndexable(_ folder: Folder) -> Bool {
        folder.role != .trash && folder.role != .spam
    }

    /// Returns `true` when Brev is running in mock/demo mode (`BREV_USE_MOCK=1` or Debug demo mode).
    public static func isRunningInMockMode(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> Bool {
        if let raw = environment["BREV_USE_MOCK"] {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes", "on":
                return true
            default:
                break
            }
        }
        #if DEBUG
        return DeveloperSettings.isDemoModeRequested(
            environment: environment,
            defaults: defaults,
            isDeveloperBuild: true
        )
        #else
        return false
        #endif
    }

    /// Builds a `CSSearchableItem` for a cached message header, or `nil` when ineligible.
    public static func makeSearchableItem(
        for header: MessageHeader,
        accountID: BrevAccount.ID,
        folder: Folder
    ) -> CSSearchableItem? {
        guard !accountID.isEmpty,
              accountID != BrevAccount.demoBackendIdentifier,
              !folder.id.isEmpty,
              !header.id.isEmpty,
              isFolderIndexable(folder)
        else {
            return nil
        }

        let itemIdentifier = CoreSpotlightItemIdentifier(
            accountID: accountID,
            folderID: folder.id,
            messageID: header.id
        )
        let uniqueIdentifier = itemIdentifier.uniqueIdentifier
        guard !uniqueIdentifier.isEmpty else { return nil }

        let (redactedSubject, redactedSnippet) = redactedSubjectAndSnippet(
            subject: header.subject,
            snippet: header.snippet
        )

        let attributes = CSSearchableItemAttributeSet(contentType: .emailMessage)
        attributes.title = redactedSubject.isEmpty ? nil : redactedSubject
        attributes.subject = redactedSubject.isEmpty ? nil : redactedSubject
        attributes.authors = [
            CSPerson(
                displayName: header.from.displayName,
                handles: [header.from.email],
                handleIdentifier: "emailAddresses"
            )
        ]
        attributes.authorNames = [header.from.displayName]
        attributes.authorEmailAddresses = [header.from.email]

        let recipients = header.to + header.cc
        if !recipients.isEmpty {
            attributes.recipientNames = recipients.map(\.displayName)
            attributes.recipientEmailAddresses = recipients.map(\.email)
        }

        attributes.contentCreationDate = header.date
        attributes.contentDescription = redactedSnippet

        return CSSearchableItem(
            uniqueIdentifier: uniqueIdentifier,
            domainIdentifier: domainIdentifier(for: accountID),
            attributeSet: attributes
        )
    }

    /// Redacts any sign-in code or sign-in link detected in subject/snippet text before Spotlight indexing.
    public static func redactedSubjectAndSnippet(
        subject: String,
        snippet: String
    ) -> (subject: String, snippet: String?) {
        var safeSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        var safeSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)

        let subjectMayMatch = SignInCodeDetector.mayContainCandidate(safeSubject)
        let snippetMayMatch = SignInCodeDetector.mayContainCandidate(safeSnippet)
        if subjectMayMatch || snippetMayMatch {
            var candidates: [SignInCandidate] = []
            candidates.reserveCapacity(3)
            if subjectMayMatch, let match = SignInCodeDetector.detect(in: safeSubject) {
                candidates.append(match)
            }
            if snippetMayMatch, let match = SignInCodeDetector.detect(in: safeSnippet) {
                candidates.append(match)
            }
            if let combinedMatch = SignInCodeDetector.detect(in: "\(safeSubject)\n\(safeSnippet)") {
                candidates.append(combinedMatch)
            }

            if !candidates.isEmpty {
                for candidate in candidates {
                    switch candidate {
                    case .code(let code):
                        safeSubject = safeSubject.replacingOccurrences(of: code, with: redactedCodePlaceholder)
                        safeSnippet = safeSnippet.replacingOccurrences(of: code, with: redactedCodePlaceholder)
                    case .link(let destination, _):
                        safeSubject = safeSubject.replacingOccurrences(of: destination, with: "")
                        safeSnippet = safeSnippet.replacingOccurrences(of: destination, with: "")
                    }
                }
                safeSubject = safeSubject.trimmingCharacters(in: .whitespacesAndNewlines)
                safeSnippet = safeSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if safeSnippet.count > maxContentDescriptionLength {
            safeSnippet = String(safeSnippet.prefix(maxContentDescriptionLength))
        }
        return (safeSubject, safeSnippet.isEmpty ? nil : safeSnippet)
    }

    /// Coalesces and defers Spotlight header donations off the launch and pagination hot path.
    ///
    /// Rapid updates for the same account merge into one pending batch and flush at
    /// `.background` priority once both the initial launch deferral window and debounce
    /// interval have elapsed. Account purge, global opt-out, or message deletion cancel
    /// or remove queued entries before they are ever written to CoreSpotlight.
    public func scheduleIndexCachedHeaders(
        _ headers: [MessageHeader],
        accountID: BrevAccount.ID,
        folders: [Folder]
    ) {
        guard !isMockMode(),
              isEnabled(),
              !accountID.isEmpty,
              accountID != BrevAccount.demoBackendIdentifier,
              !headers.isEmpty
        else {
            return
        }

        var pending = pendingDonationsByAccount[accountID] ?? PendingDonation()
        for folder in folders {
            pending.foldersByID[folder.id] = folder
        }
        for header in headers {
            let key = Self.itemCacheKey(folderID: header.folderID, messageID: header.id)
            if pending.headersByKey[key] == nil {
                pending.headerOrder.append(key)
            }
            pending.headersByKey[key] = header
        }
        pendingDonationsByAccount[accountID] = pending

        let now = ContinuousClock.now
        let launchDeadline = createdAt.advanced(by: launchDeferral)
        let debounceDeadline = now.advanced(by: debounceDuration)
        let targetDeadline = launchDeadline > debounceDeadline ? launchDeadline : debounceDeadline
        let delay = now.duration(to: targetDeadline)

        nextScheduleToken &+= 1
        let token = nextScheduleToken
        let capturedGlobalGeneration = globalPurgeGeneration
        let capturedAccountGeneration = accountGenerations[accountID, default: 0]

        scheduledDonationTasks[accountID]?.task.cancel()
        let task = Task(priority: .background) { [weak self, sleep] in
            if delay > .zero {
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            await flushScheduledHeaders(
                accountID: accountID,
                token: token,
                expectedGlobalGeneration: capturedGlobalGeneration,
                expectedAccountGeneration: capturedAccountGeneration
            )
        }
        scheduledDonationTasks[accountID] = (token: token, task: task)
    }

    private func flushScheduledHeaders(
        accountID: BrevAccount.ID,
        token: UInt64,
        expectedGlobalGeneration: UInt64,
        expectedAccountGeneration: UInt64
    ) async {
        guard scheduledDonationTasks[accountID]?.token == token else { return }
        scheduledDonationTasks.removeValue(forKey: accountID)
        guard globalPurgeGeneration == expectedGlobalGeneration,
              accountGenerations[accountID, default: 0] == expectedAccountGeneration,
              let pending = pendingDonationsByAccount.removeValue(forKey: accountID)
        else {
            return
        }
        let orderedHeaders = pending.headerOrder.compactMap { pending.headersByKey[$0] }
        guard !orderedHeaders.isEmpty else { return }
        await indexCachedHeaders(
            orderedHeaders,
            accountID: accountID,
            folders: Array(pending.foldersByID.values)
        )
    }

    /// Indexes already-cached headers in bounded batches when Spotlight opt-in is enabled outside mock mode.
    public func indexCachedHeaders(
        _ headers: [MessageHeader],
        accountID: BrevAccount.ID,
        folders: [Folder]
    ) async {
        guard !isMockMode(),
              isEnabled(),
              !accountID.isEmpty,
              accountID != BrevAccount.demoBackendIdentifier,
              !headers.isEmpty
        else {
            return
        }

        let foldersByID = Dictionary(folders.map { ($0.id, $0) }) { _, latest in latest }
        let knownFingerprints = indexedFingerprintsByAccount[accountID] ?? [:]
        var stagedEntries: [(cacheKey: String, fingerprint: Int, item: CSSearchableItem)] = []
        stagedEntries.reserveCapacity(headers.count)
        for header in headers {
            guard let folder = foldersByID[header.folderID] else { continue }
            let cacheKey = Self.itemCacheKey(folderID: folder.id, messageID: header.id)
            let fingerprint = Self.searchableContentFingerprint(header: header, folder: folder)
            if knownFingerprints[cacheKey] == fingerprint {
                continue
            }
            guard let item = Self.makeSearchableItem(for: header, accountID: accountID, folder: folder) else {
                continue
            }
            stagedEntries.append((cacheKey, fingerprint, item))
        }
        guard !stagedEntries.isEmpty else { return }

        let capturedGlobalGeneration = globalPurgeGeneration
        let capturedAccountGeneration = accountGenerations[accountID, default: 0]

        var index = 0
        while index < stagedEntries.count {
            guard !Task.isCancelled,
                  !isMockMode(),
                  isEnabled(),
                  globalPurgeGeneration == capturedGlobalGeneration,
                  accountGenerations[accountID, default: 0] == capturedAccountGeneration
            else {
                return
            }
            let end = min(index + batchSize, stagedEntries.count)
            let slice = stagedEntries[index ..< end]
            let batch = slice.map(\.item)
            do {
                try await client.indexSearchableItems(batch)
                if globalPurgeGeneration == capturedGlobalGeneration,
                   accountGenerations[accountID, default: 0] == capturedAccountGeneration {
                    var accountMap = indexedFingerprintsByAccount[accountID] ?? [:]
                    if accountMap.count + slice.count > Self.maxFingerprintsPerAccount {
                        accountMap.removeAll(keepingCapacity: true)
                    }
                    for entry in slice {
                        accountMap[entry.cacheKey] = entry.fingerprint
                    }
                    indexedFingerprintsByAccount[accountID] = accountMap
                }
            } catch {
                // Leave fingerprints unrecorded so a subsequent pass retries cleanly.
            }
            if globalPurgeGeneration != capturedGlobalGeneration {
                indexedFingerprintsByAccount.removeAll()
                try? await client.deleteAllSearchableItems()
                return
            }
            if accountGenerations[accountID, default: 0] != capturedAccountGeneration {
                indexedFingerprintsByAccount.removeValue(forKey: accountID)
                try? await client.deleteSearchableItems(
                    withDomainIdentifiers: [Self.domainIdentifier(for: accountID)]
                )
                return
            }
            index = end
        }
    }

    /// Removes indexed messages after deletion or moves into Trash/Spam.
    public func removeMessages(
        accountID: BrevAccount.ID,
        folderID: Folder.ID,
        messageIDs: [MessageHeader.ID]
    ) async {
        guard !isMockMode(),
              isEnabled(),
              !accountID.isEmpty,
              !folderID.isEmpty,
              !messageIDs.isEmpty
        else {
            return
        }

        for messageID in messageIDs where !messageID.isEmpty {
            let key = Self.itemCacheKey(folderID: folderID, messageID: messageID)
            indexedFingerprintsByAccount[accountID]?.removeValue(forKey: key)
            pendingDonationsByAccount[accountID]?.headersByKey.removeValue(forKey: key)
        }
        let identifiers = messageIDs.compactMap { messageID -> String? in
            guard !messageID.isEmpty else { return nil }
            let encoded = CoreSpotlightItemIdentifier(
                accountID: accountID,
                folderID: folderID,
                messageID: messageID
            ).uniqueIdentifier
            return encoded.isEmpty ? nil : encoded
        }
        guard !identifiers.isEmpty else { return }

        var index = 0
        while index < identifiers.count {
            let end = min(index + batchSize, identifiers.count)
            try? await client.deleteSearchableItems(withIdentifiers: Array(identifiers[index ..< end]))
            index = end
        }
    }

    /// Removes every Spotlight item belonging to a removed account.
    public func purgeAccount(accountID: BrevAccount.ID) async {
        guard !isMockMode(), !accountID.isEmpty else { return }
        accountGenerations[accountID, default: 0] &+= 1
        scheduledDonationTasks.removeValue(forKey: accountID)?.task.cancel()
        pendingDonationsByAccount.removeValue(forKey: accountID)
        indexedFingerprintsByAccount.removeValue(forKey: accountID)
        try? await client.deleteSearchableItems(
            withDomainIdentifiers: [Self.domainIdentifier(for: accountID)]
        )
    }

    /// Removes every Spotlight item previously indexed by Brev (called immediately on opt-out).
    public func purgeAll() async {
        guard !isMockMode() else { return }
        globalPurgeGeneration &+= 1
        for scheduled in scheduledDonationTasks.values {
            scheduled.task.cancel()
        }
        scheduledDonationTasks.removeAll()
        pendingDonationsByAccount.removeAll()
        indexedFingerprintsByAccount.removeAll()
        try? await client.deleteAllSearchableItems()
    }

    /// Reconciles Spotlight state after the user toggles the Settings preference, purging immediately on opt-out.
    public func handleSettingsChanged() async {
        guard !isMockMode() else { return }
        if !isEnabled() {
            await purgeAll()
        }
    }
}
