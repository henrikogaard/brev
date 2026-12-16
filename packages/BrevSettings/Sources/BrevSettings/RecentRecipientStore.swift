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

/// One locally stored correspondence observation for the recent-recipient list.
public struct RecentRecipientObservation: Sendable, Hashable {
    /// The owning mail account identifier.
    public let accountID: String
    /// The best local display name known for the address.
    public let displayName: String?
    /// The recipient email address.
    public let email: String
    /// When this correspondence was last seen.
    public let date: Date
    /// True only for recipients of an accepted, immediate outgoing send.
    public let wasSentTo: Bool

    /// Creates a local correspondence observation.
    public init(accountID: String, displayName: String?, email: String, date: Date, wasSentTo: Bool = false) {
        self.accountID = accountID
        self.displayName = displayName
        self.email = email
        self.date = date
        self.wasSentTo = wasSentTo
    }
}

/// A local recipient learned from already-cached correspondence or successful sends.
public struct RecentRecipient: Identifiable, Codable, Hashable, Sendable {
    /// The mail account whose local correspondence produced this record.
    public let accountID: String
    /// The best local display name known for this address.
    public let displayName: String?
    /// The normalized recipient email address.
    public let email: String
    /// The newest message or successful send associated with this recipient.
    public let lastCorrespondenceAt: Date
    /// Absent for legacy or incoming-only observations.
    public let lastSentAt: Date?

    /// Stable per-account identity for SwiftUI lists and persistence updates.
    public var id: String { "\(accountID)|\(email.lowercased())" }

    /// Creates a locally persisted recipient record.
    public init(accountID: String, displayName: String?, email: String, lastCorrespondenceAt: Date, lastSentAt: Date? = nil) {
        self.accountID = accountID
        self.displayName = displayName
        self.email = email
        self.lastCorrespondenceAt = lastCorrespondenceAt
        self.lastSentAt = lastSentAt
    }
}

/// Preference controlling whether composer suggestions read local Apple Contacts.
public struct RecipientSuggestionSettings: Equatable, Sendable {
    /// Stable UserDefaults keys shared by settings and compose surfaces.
    public enum Key {
        /// Whether Apple Contacts may appear in recipient suggestions.
        public static let useAppleContacts = "compose.recipientSuggestions.useAppleContacts"
    }

    /// Whether the composer reads the user's local Apple Contacts database.
    public var useAppleContacts: Bool

    /// The privacy-preserving default: Contacts stay off until the user opts in
    /// from Settings, so autocomplete never triggers a system permission prompt.
    public static let defaults = RecipientSuggestionSettings(useAppleContacts: false)

    /// Creates recipient suggestion settings.
    public init(useAppleContacts: Bool) {
        self.useAppleContacts = useAppleContacts
    }

    /// Loads the setting from local preferences.
    public static func load(from defaults: UserDefaults = .standard) -> RecipientSuggestionSettings {
        guard defaults.object(forKey: Key.useAppleContacts) != nil else { return .defaults }
        return RecipientSuggestionSettings(useAppleContacts: defaults.bool(forKey: Key.useAppleContacts))
    }

    /// Persists the setting in local preferences.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(useAppleContacts, forKey: Key.useAppleContacts)
    }
}

/// Stores a private, removable list of recipients learned from local mail data.
public struct RecentRecipientStore {
    /// Tells open readers to reload the local outgoing-address evidence.
    public static let writtenAddressesDidChange = Notification.Name("mail.writtenAddressesDidChange")

    /// Maximum records retained for any one account to keep local lookup bounded.
    public static let maximumRecipientsPerAccount = 500

    // Compose indexes cached headers off the main actor while Settings can clear history.
    // Serialize the entire read/modify/write across store instances, then notify outside the lock.
    private static let writeLock = NSLock()

    private enum Key {
        static let recipients = "compose.recentRecipients.v1"
        static let dismissedAtByRecipientID = "compose.recentRecipients.dismissedAtByRecipientID.v1"
        static let clearedAt = "compose.recentRecipients.clearedAt.v1"
    }

    private let defaults: UserDefaults

    /// Creates a store backed by local preferences.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Records local correspondence without creating or modifying Apple Contacts.
    public func record(_ observations: [RecentRecipientObservation]) {
        guard !observations.isEmpty else { return }
        if Self.writeLock.withLock({ merge(observations) }) { notifyReaders() }
    }

    private func merge(_ observations: [RecentRecipientObservation]) -> Bool {
        var byID = Dictionary(
            uniqueKeysWithValues: storedRecipients().map { ($0.id, $0) }
        )
        let dismissedAtByRecipientID = storedDismissedAtByRecipientID()
        // Remove applies to all accounts, including those whose history has not been indexed yet.
        let dismissedByEmail = Dictionary(
            dismissedAtByRecipientID.compactMap { id, date -> (String, Date)? in
                guard let separator = id.firstIndex(of: "|") else { return nil }
                return (String(id[id.index(after: separator)...]), date)
            }, uniquingKeysWith: max
        )
        let clearedAt = defaults.object(forKey: Key.clearedAt) as? Date
        var didChange = false
        for observation in observations {
            let accountID = observation.accountID.trimmingCharacters(in: .whitespacesAndNewlines)
            let email = normalizedEmail(observation.email)
            guard !accountID.isEmpty, isLikelyEmail(email) else { continue }

            let id = "\(accountID)|\(email)"
            if let clearedAt, observation.date <= clearedAt {
                continue
            }
            if let dismissedAt = dismissedByEmail[email], observation.date <= dismissedAt {
                continue
            }
            let displayName = normalizedDisplayName(observation.displayName)
            if let existing = byID[id] {
                let resolvedDisplayName: String?
                if existing.displayName == nil, let displayName {
                    resolvedDisplayName = displayName
                } else if observation.date >= existing.lastCorrespondenceAt, let displayName {
                    resolvedDisplayName = displayName
                } else {
                    resolvedDisplayName = existing.displayName
                }
                let next = RecentRecipient(
                    accountID: accountID,
                    displayName: resolvedDisplayName,
                    email: email,
                    lastCorrespondenceAt: max(existing.lastCorrespondenceAt, observation.date),
                    lastSentAt: observation.wasSentTo ? max(existing.lastSentAt ?? .distantPast, observation.date) : existing
                        .lastSentAt
                )
                if next != existing {
                    byID[id] = next
                    didChange = true
                }
            } else {
                byID[id] = RecentRecipient(
                    accountID: accountID,
                    displayName: displayName,
                    email: email,
                    lastCorrespondenceAt: observation.date,
                    lastSentAt: observation.wasSentTo ? observation.date : nil
                )
                didChange = true
            }
        }

        guard didChange else { return false }

        let retained = Dictionary(grouping: byID.values, by: \.accountID)
            .values
            .flatMap { records in
                records
                    .sorted(by: newestFirst)
                    .prefix(Self.maximumRecipientsPerAccount)
            }
            .sorted(by: newestFirst)
        save(retained)
        return observations.contains(where: \.wasSentTo)
    }

    /// Addresses this account has actually sent to; incoming mail alone never adds an address.
    public func writtenAddresses(accountID: String) -> Set<String> {
        Set(storedRecipients().filter { $0.accountID == accountID && $0.lastSentAt != nil }.map(\.email))
    }

    /// Returns recent recipients matching a local query for one account.
    public func recipients(matching query: String, accountID: String) -> [RecentRecipient] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return storedRecipients()
            .filter { recipient in
                recipient.accountID == accountID
                    && isLikelyEmail(recipient.email)
                    && (recipient.email.localizedCaseInsensitiveContains(needle)
                        || (recipient.displayName?.localizedCaseInsensitiveContains(needle) ?? false))
            }
            .sorted(by: newestFirst)
    }

    /// Returns each saved email once, newest correspondence first, for management UI.
    public func allRecipients() -> [RecentRecipient] {
        var seen = Set<String>()
        return storedRecipients()
            .sorted(by: newestFirst)
            .filter { isLikelyEmail($0.email) && seen.insert(normalizedEmail($0.email)).inserted }
    }

    /// Removes a local recipient from every account without touching Apple Contacts.
    public func remove(email: String) {
        let normalized = normalizedEmail(email)
        guard !normalized.isEmpty else { return }
        if Self.writeLock.withLock({ dismiss(normalized) }) { notifyReaders() }
    }

    private func dismiss(_ normalized: String) -> Bool {
        let existing = storedRecipients()
        let removed = existing.filter { normalizedEmail($0.email) == normalized }
        guard !removed.isEmpty else { return false }

        var dismissedAtByRecipientID = storedDismissedAtByRecipientID()
        let dismissedAt = Date()
        for recipient in removed {
            dismissedAtByRecipientID[recipient.id] = dismissedAt
        }
        saveDismissedAtByRecipientID(dismissedAtByRecipientID)
        save(existing.filter { normalizedEmail($0.email) != normalized })
        return true
    }

    /// Clears all Brev-only recent-recipient records without touching Apple Contacts.
    public func removeAll() {
        Self.writeLock.withLock {
            defaults.removeObject(forKey: Key.recipients)
            defaults.removeObject(forKey: Key.dismissedAtByRecipientID)
            defaults.set(Date(), forKey: Key.clearedAt)
        }
        notifyReaders()
    }

    /// Removes all recent-recipient data scoped to an account being removed.
    public func removeAccount(_ accountID: String) {
        let normalizedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedAccountID.isEmpty else { return }

        Self.writeLock.withLock {
            save(storedRecipients().filter { $0.accountID != normalizedAccountID })
            let prefix = "\(normalizedAccountID)|"
            saveDismissedAtByRecipientID(
                storedDismissedAtByRecipientID().filter { !$0.key.hasPrefix(prefix) }
            )
        }
        notifyReaders()
    }

    private func notifyReaders() {
        NotificationCenter.default.post(name: Self.writtenAddressesDidChange, object: nil)
    }

    private func storedRecipients() -> [RecentRecipient] {
        guard let data = defaults.data(forKey: Key.recipients),
              let records = try? JSONDecoder().decode([RecentRecipient].self, from: data) else {
            return []
        }
        return records
    }

    private func save(_ records: [RecentRecipient]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Key.recipients)
    }

    private func storedDismissedAtByRecipientID() -> [String: Date] {
        guard let data = defaults.data(forKey: Key.dismissedAtByRecipientID),
              let dismissals = try? JSONDecoder().decode([String: Date].self, from: data) else {
            return [:]
        }
        return dismissals
    }

    private func saveDismissedAtByRecipientID(_ dismissals: [String: Date]) {
        guard !dismissals.isEmpty else {
            defaults.removeObject(forKey: Key.dismissedAtByRecipientID)
            return
        }
        guard let data = try? JSONEncoder().encode(dismissals) else { return }
        defaults.set(data, forKey: Key.dismissedAtByRecipientID)
    }

    private func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func normalizedDisplayName(_ displayName: String?) -> String? {
        guard let displayName else { return nil }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isLikelyEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        guard !parts[0].contains(where: \.isWhitespace) else { return false }
        return isPlausibleRecipientDomain(String(parts[1]))
    }

    /// Domain check for suggestion-quality recipients: dotted labels with
    /// alphanumeric edges and hyphen interiors, ending in a letters-only or
    /// punycode (`xn--`) final label — enough to keep merge-corrupted
    /// strings (e.g. `acme.examplepost-merge`) out of the suggestion store
    /// without needing a live DNS answer.
    private func isPlausibleRecipientDomain(_ domain: String) -> Bool {
        var trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return false }
        let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  let first = label.first, let last = label.last,
                  first.isASCII, first.isLetter || first.isNumber,
                  last.isASCII, last.isLetter || last.isNumber,
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else {
                return false
            }
        }
        let tld = labels[labels.count - 1]
        return tld.allSatisfy(\.isLetter) || tld.lowercased().hasPrefix("xn--")
    }

    private func newestFirst(_ lhs: RecentRecipient, _ rhs: RecentRecipient) -> Bool {
        if lhs.lastCorrespondenceAt != rhs.lastCorrespondenceAt {
            return lhs.lastCorrespondenceAt > rhs.lastCorrespondenceAt
        }
        return lhs.email.localizedCaseInsensitiveCompare(rhs.email) == .orderedAscending
    }
}

/// Serializes deferred local recent-recipient writes from mail-list updates.
public actor RecentRecipientRecorder {
    /// Shared recorder for the app's standard local recipient store.
    public static let shared = RecentRecipientRecorder()

    private let store: RecentRecipientStore

    /// Creates a recorder for one local recipient store.
    public init(store: RecentRecipientStore = RecentRecipientStore()) {
        self.store = store
    }

    /// Merges correspondence observations without blocking the caller's UI work.
    public func record(_ observations: [RecentRecipientObservation]) {
        store.record(observations)
    }
}

/// Performs local recent-recipient reads away from the compose main actor.
///
/// UserDefaults JSON decoding is intentionally deferred until after the
/// compose autocomplete debounce and runs on this actor's executor, so typing
/// remains responsive while the visible editor state stays synchronous.
public actor RecentRecipientLookup {
    /// Shared lookup actor for the app's standard local recipient store.
    public static let shared = RecentRecipientLookup()

    private let store: RecentRecipientStore

    /// Creates a lookup actor for one local recipient store.
    public init(store: RecentRecipientStore = RecentRecipientStore()) {
        self.store = store
    }

    /// Decodes and filters local recipients without running on the caller's actor.
    public func recipients(matching query: String, accountID: String) -> [RecentRecipient] {
        store.recipients(matching: query, accountID: accountID)
    }
}
