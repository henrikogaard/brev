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

/// Active server-side mailbox push watch registration returned by a provider
/// that supports webhook/topic push notifications (for example Gmail `users.watch`).
public struct PushWatchRegistration: Codable, Equatable, Hashable, Sendable {
    /// Provider mailbox state cursor returned at watch activation time (e.g. Gmail `historyId`).
    public let historyID: String
    /// Timestamp when the provider will automatically expire the watch unless renewed.
    public let expiresAt: Date

    /// Creates a push watch registration snapshot.
    public init(historyID: String, expiresAt: Date) {
        self.historyID = historyID
        self.expiresAt = expiresAt
    }
}

/// Optional backend extension service for providers that register server-side
/// push watches (such as Gmail `POST /users/me/watch` + `POST /users/me/stop`).
///
/// Only invoked when the user explicitly opts in to a self-hosted push relay
/// and supplies a validated provider push topic.
public protocol PushWatchManaging: BackendExtensionService {
    /// Activates or renews a mailbox push watch on the provider's API.
    /// - Parameters:
    ///   - topicName: Validated provider push topic resource name (e.g. `projects/<id>/topics/<name>`).
    ///   - labelIDs: Label or folder IDs included in the watch filter (typically `["INBOX"]`).
    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> PushWatchRegistration

    /// Cancels any active mailbox push watch on the provider's API.
    func stopWatch() async throws
}

/// Pure renewal policy for expiring provider push watches (e.g. Gmail's 7-day watch TTL).
public enum PushWatchRenewalPolicy {
    /// Default renewal lead time before expiration (24 hours before Gmail's 7-day expiry → ~6 days).
    public static let defaultRenewalLeadTime: TimeInterval = 24 * 60 * 60

    /// Returns `true` when no watch expiration is recorded or when the watch expires within `leadTime`.
    public static func shouldRenew(
        expiresAt: Date?,
        now: Date = Date(),
        leadTime: TimeInterval = defaultRenewalLeadTime
    ) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) <= max(0, leadTime)
    }
}

/// Validation errors for user-configured Google Cloud Pub/Sub topic resource names.
public enum GmailPubSubTopicValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidFormat

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            String(
                localized: "Enter a Google Cloud Pub/Sub topic in the form projects/<project-id>/topics/<topic-name>.",
                bundle: .module
            )
        }
    }
}

/// Validates Google Cloud Pub/Sub full topic resource names (`projects/<id>/topics/<name>`).
public enum GmailPubSubTopicValidator {
    /// Validates and trims a Google Cloud Pub/Sub topic resource name.
    ///
    /// Rejects blank strings, whitespace, URLs, query parameters, path traversal, and malformed IDs.
    public static func validate(_ rawValue: String) throws -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 4,
              components[0] == "projects",
              components[2] == "topics"
        else {
            throw GmailPubSubTopicValidationError.invalidFormat
        }
        let projectID = String(components[1])
        let topicName = String(components[3])
        guard isValidProjectID(projectID), isValidTopicName(topicName) else {
            throw GmailPubSubTopicValidationError.invalidFormat
        }
        return trimmed
    }

    private static func isValidProjectID(_ value: String) -> Bool {
        guard value.count >= 4, value.count <= 63 else { return false }
        let scalars = value.unicodeScalars
        guard let first = scalars.first,
              CharacterSet.lowercaseLetters.contains(first) || CharacterSet.decimalDigits.contains(first)
        else {
            return false
        }
        let allowed = CharacterSet.lowercaseLetters
            .union(.decimalDigits)
            .union(CharacterSet(charactersIn: "-:"))
        return scalars.allSatisfy { allowed.contains($0) }
    }

    private static func isValidTopicName(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255 else { return false }
        let scalars = value.unicodeScalars
        guard let first = scalars.first,
              CharacterSet.letters.contains(first)
        else {
            return false
        }
        let allowed = CharacterSet.letters
            .union(.decimalDigits)
            .union(CharacterSet(charactersIn: "-_.~+%"))
        return scalars.allSatisfy { allowed.contains($0) }
    }
}

/// Memory-only store for the platform-issued remote push device identifier
/// obtained on iOS strictly after explicit user opt-in to Closed-App Push.
///
/// Never persisted to `UserDefaults`, Keychain, portable backups, or iCloud sync.
public final class PushDeviceTokenStore: @unchecked Sendable {
    /// Process-wide shared store updated by the iOS app delegate when opt-in push is active.
    public static let shared = PushDeviceTokenStore()

    /// Posted on the main queue whenever the in-memory device push identifier or error changes.
    public static let didChangeNotification = Notification.Name("Brev.PushDeviceTokenStore.didChange")

    private let lock = NSLock()
    private var storedTokenHex: String?
    private var storedError: String?

    /// Creates a fresh memory-only push device store (tests may construct isolated instances).
    public init() {}

    /// Current lowercased hexadecimal APNs device identifier, or `nil` when unregistered or unavailable.
    public var currentTokenHex: String? {
        lock.withLock { storedTokenHex }
    }

    /// Most recent platform push registration failure message, if any.
    public var lastRegistrationError: String? {
        lock.withLock { storedError }
    }

    /// Encodes raw platform device push bytes as lowercase hex and notifies observers.
    public func update(deviceTokenData: Data) {
        let hex = deviceTokenData.map { String(format: "%02x", $0) }.joined()
        update(tokenHex: hex)
    }

    /// Updates the in-memory hexadecimal push identifier directly and notifies observers.
    public func update(tokenHex: String?) {
        let normalized = tokenHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effective = normalized?.isEmpty == false ? normalized : nil
        let changed = lock.withLock { () -> Bool in
            let didChange = storedTokenHex != effective || (effective != nil && storedError != nil)
            storedTokenHex = effective
            if effective != nil {
                storedError = nil
            }
            return didChange
        }
        if changed {
            postDidChange()
        }
    }

    /// Records a platform push registration error without retaining any stale device identifier.
    public func recordRegistrationFailure(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? nil : trimmed
        let changed = lock.withLock { () -> Bool in
            let didChange = storedError != effective
            storedError = effective
            return didChange
        }
        if changed {
            postDidChange()
        }
    }

    /// Clears the in-memory device identifier and error (called on opt-out).
    public func clear() {
        let changed = lock.withLock { () -> Bool in
            let didChange = storedTokenHex != nil || storedError != nil
            storedTokenHex = nil
            storedError = nil
            return didChange
        }
        if changed {
            postDidChange()
        }
    }

    private func postDidChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }
}
