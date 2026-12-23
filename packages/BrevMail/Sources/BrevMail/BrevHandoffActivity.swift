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
import Foundation
import SwiftUI

/// Pure value payload for handing off the currently viewed message between macOS and iOS.
public struct HandoffViewMessagePayload: Equatable, Hashable, Sendable {
    /// Owning Brev account identifier.
    public let accountID: String
    /// Folder containing the viewed message.
    public let folderID: String
    /// Viewed message identifier.
    public let messageID: String
    /// Optional conversation thread identifier.
    public let threadID: String?
    /// Optional subject used for the activity title.
    public let subject: String?

    /// Creates a view-message Handoff payload.
    public init(
        accountID: String,
        folderID: String,
        messageID: String,
        threadID: String? = nil,
        subject: String? = nil
    ) {
        self.accountID = accountID
        self.folderID = folderID
        self.messageID = messageID
        self.threadID = threadID
        self.subject = subject
    }
}

/// Pure value payload for handing off an in-progress draft between macOS and iOS.
public struct HandoffComposePayload: Equatable, Hashable, Sendable {
    /// Owning Brev account identifier.
    public let accountID: String
    /// Primary recipients (`To`).
    public let to: [String]
    /// Carbon-copy recipients (`Cc`).
    public let cc: [String]
    /// Blind carbon-copy recipients (`Bcc`).
    public let bcc: [String]
    /// Draft subject line.
    public let subject: String
    /// Plain-text draft body snapshot (bounded for Handoff transfer limits).
    public let body: String
    /// Optional RFC `Message-ID` being replied to.
    public let replyToMessageID: String?
    /// Optional provider/conversation thread identifier for reply threading.
    public let threadID: String?

    /// Creates a compose Handoff payload.
    public init(
        accountID: String,
        to: [String] = [],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String = "",
        body: String = "",
        replyToMessageID: String? = nil,
        threadID: String? = nil
    ) {
        self.accountID = accountID
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.replyToMessageID = replyToMessageID
        self.threadID = threadID
    }
}

/// Apple Handoff (`NSUserActivity`) types, size bounds, encoding, and decoding for Brev.
///
/// Advertises only bounded, credential-free mail navigation or draft fields over
/// Apple Continuity and stays completely disabled in mock/demo mode.
public enum BrevHandoffActivity {
    /// Activity type for viewing a message across devices.
    public static let viewMessageType = "eu.brevmail.brev.view-message"
    /// Activity type for continuing an in-progress draft across devices.
    public static let composeType = "eu.brevmail.brev.compose"

    /// Maximum UTF-8 byte length accepted for any identifier field.
    public static let maxIdentifierUTF8Bytes = 512
    /// Maximum UTF-8 byte length accepted for a subject field.
    public static let maxSubjectUTF8Bytes = 512
    /// Maximum number of recipients encoded per recipient list (`to`, `cc`, `bcc`).
    public static let maxRecipientCount = 50
    /// Maximum UTF-8 byte length accepted for a single recipient address entry.
    public static let maxRecipientUTF8Bytes = 320
    /// Maximum UTF-8 byte length accepted for a handed-off draft body.
    public static let maxBodyUTF8Bytes = 16384

    private static let schemaVersion = 1

    private enum Key {
        static let version = "version"
        static let accountID = "accountID"
        static let folderID = "folderID"
        static let messageID = "messageID"
        static let threadID = "threadID"
        static let subject = "subject"
        static let to = "to"
        static let cc = "cc"
        static let bcc = "bcc"
        static let body = "body"
        static let replyToMessageID = "replyToMessageID"
    }

    private static let forbiddenCredentialKeys: Set<String> = [
        "password",
        "token",
        "accesstoken",
        "refreshtoken",
        "apikey",
        "authorization",
        "secret",
        "cookie",
        "credentials"
    ]

    /// Returns `true` when advertising Handoff activities is allowed (always `false` in mock/demo mode).
    public static func isAdvertisingAllowed(
        accountBackendIdentifier: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> Bool {
        if accountBackendIdentifier == BrevAccount.demoBackendIdentifier {
            return false
        }
        return !CoreSpotlightIndexer.isRunningInMockMode(
            environment: environment,
            defaults: defaults
        )
    }

    /// Creates and populates a new `NSUserActivity` for viewing a message.
    public static func makeUserActivity(for payload: HandoffViewMessagePayload) -> NSUserActivity {
        let activity = NSUserActivity(activityType: viewMessageType)
        populate(activity, with: payload)
        return activity
    }

    /// Creates and populates a new `NSUserActivity` for composing a draft.
    public static func makeUserActivity(for payload: HandoffComposePayload) -> NSUserActivity {
        let activity = NSUserActivity(activityType: composeType)
        populate(activity, with: payload)
        return activity
    }

    /// Populates an existing `NSUserActivity` with bounded, credential-free view-message metadata.
    public static func populate(_ activity: NSUserActivity, with payload: HandoffViewMessagePayload) {
        let accountID = trimmedBounded(payload.accountID, maxUTF8Bytes: maxIdentifierUTF8Bytes)
        let folderID = trimmedBounded(payload.folderID, maxUTF8Bytes: maxIdentifierUTF8Bytes)
        let messageID = trimmedBounded(payload.messageID, maxUTF8Bytes: maxIdentifierUTF8Bytes)

        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false

        guard !accountID.isEmpty, !folderID.isEmpty, !messageID.isEmpty else {
            activity.isEligibleForHandoff = false
            activity.userInfo = nil
            activity.requiredUserInfoKeys = nil
            return
        }

        var userInfo: [String: Any] = [
            Key.version: schemaVersion,
            Key.accountID: accountID,
            Key.folderID: folderID,
            Key.messageID: messageID
        ]

        if let threadID = payload.threadID.map({ trimmedBounded($0, maxUTF8Bytes: maxIdentifierUTF8Bytes) }),
           !threadID.isEmpty {
            userInfo[Key.threadID] = threadID
        }

        let boundedSubject = payload.subject.map { trimmedBounded($0, maxUTF8Bytes: maxSubjectUTF8Bytes) } ?? ""
        if !boundedSubject.isEmpty {
            userInfo[Key.subject] = boundedSubject
        }

        activity.isEligibleForHandoff = true
        activity.title = boundedSubject.isEmpty
            ? String(localized: "View Message", bundle: .module)
            : boundedSubject
        activity.userInfo = userInfo
        activity.requiredUserInfoKeys = Set(userInfo.keys)
    }

    /// Populates an existing `NSUserActivity` with bounded, credential-free compose draft fields.
    public static func populate(_ activity: NSUserActivity, with payload: HandoffComposePayload) {
        let accountID = trimmedBounded(payload.accountID, maxUTF8Bytes: maxIdentifierUTF8Bytes)

        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false

        guard !accountID.isEmpty else {
            activity.isEligibleForHandoff = false
            activity.userInfo = nil
            activity.requiredUserInfoKeys = nil
            return
        }

        let boundedTo = sanitizeRecipients(payload.to)
        let boundedCc = sanitizeRecipients(payload.cc)
        let boundedBcc = sanitizeRecipients(payload.bcc)
        let boundedSubject = trimmedBounded(payload.subject, maxUTF8Bytes: maxSubjectUTF8Bytes)
        let boundedBody = truncateUTF8(payload.body, maxUTF8Bytes: maxBodyUTF8Bytes)

        var userInfo: [String: Any] = [
            Key.version: schemaVersion,
            Key.accountID: accountID,
            Key.to: boundedTo,
            Key.cc: boundedCc,
            Key.bcc: boundedBcc,
            Key.subject: boundedSubject,
            Key.body: boundedBody
        ]

        if let replyTo = payload.replyToMessageID.map({ trimmedBounded($0, maxUTF8Bytes: maxIdentifierUTF8Bytes) }),
           !replyTo.isEmpty {
            userInfo[Key.replyToMessageID] = replyTo
        }
        if let threadID = payload.threadID.map({ trimmedBounded($0, maxUTF8Bytes: maxIdentifierUTF8Bytes) }),
           !threadID.isEmpty {
            userInfo[Key.threadID] = threadID
        }

        activity.isEligibleForHandoff = true
        activity.title = boundedSubject.isEmpty
            ? String(localized: "New Message", bundle: .module)
            : boundedSubject
        activity.userInfo = userInfo
        activity.requiredUserInfoKeys = Set(userInfo.keys)
    }

    /// Safely decodes a view-message payload from an incoming `NSUserActivity`, returning `nil` if invalid.
    public static func viewMessagePayload(from activity: NSUserActivity) -> HandoffViewMessagePayload? {
        guard activity.activityType == viewMessageType,
              let userInfo = activity.userInfo,
              hasValidEnvelope(userInfo),
              let accountID = requiredString(forKey: Key.accountID, in: userInfo, maxUTF8Bytes: maxIdentifierUTF8Bytes),
              let folderID = requiredString(forKey: Key.folderID, in: userInfo, maxUTF8Bytes: maxIdentifierUTF8Bytes),
              let messageID = requiredString(forKey: Key.messageID, in: userInfo, maxUTF8Bytes: maxIdentifierUTF8Bytes),
              let threadID = optionalString(forKey: Key.threadID, in: userInfo, maxUTF8Bytes: maxIdentifierUTF8Bytes),
              let subject = optionalString(forKey: Key.subject, in: userInfo, maxUTF8Bytes: maxSubjectUTF8Bytes)
        else {
            return nil
        }

        return HandoffViewMessagePayload(
            accountID: accountID,
            folderID: folderID,
            messageID: messageID,
            threadID: threadID,
            subject: subject
        )
    }

    /// Safely decodes a compose payload from an incoming `NSUserActivity`, returning `nil` if invalid.
    public static func composePayload(from activity: NSUserActivity) -> HandoffComposePayload? {
        guard activity.activityType == composeType,
              let userInfo = activity.userInfo,
              hasValidEnvelope(userInfo),
              let accountID = requiredString(forKey: Key.accountID, in: userInfo, maxUTF8Bytes: maxIdentifierUTF8Bytes),
              let to = recipientList(forKey: Key.to, in: userInfo),
              let cc = recipientList(forKey: Key.cc, in: userInfo),
              let bcc = recipientList(forKey: Key.bcc, in: userInfo),
              let subject = optionalString(forKey: Key.subject, in: userInfo, maxUTF8Bytes: maxSubjectUTF8Bytes),
              let body = optionalRawString(forKey: Key.body, in: userInfo, maxUTF8Bytes: maxBodyUTF8Bytes),
              let replyToMessageID = optionalString(
                  forKey: Key.replyToMessageID,
                  in: userInfo,
                  maxUTF8Bytes: maxIdentifierUTF8Bytes
              ),
              let threadID = optionalString(
                  forKey: Key.threadID,
                  in: userInfo,
                  maxUTF8Bytes: maxIdentifierUTF8Bytes
              )
        else {
            return nil
        }

        return HandoffComposePayload(
            accountID: accountID,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject ?? "",
            body: body ?? "",
            replyToMessageID: replyToMessageID,
            threadID: threadID
        )
    }

    private static func hasValidEnvelope(_ userInfo: [AnyHashable: Any]) -> Bool {
        for rawKey in userInfo.keys {
            guard let key = rawKey as? String else { return false }
            if forbiddenCredentialKeys.contains(key.lowercased()) {
                return false
            }
        }
        if let rawVersion = userInfo[Key.version] {
            guard let version = rawVersion as? Int, version == schemaVersion else {
                return false
            }
        }
        return true
    }

    private static func requiredString(
        forKey key: String,
        in userInfo: [AnyHashable: Any],
        maxUTF8Bytes: Int
    ) -> String? {
        guard let raw = userInfo[key] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxUTF8Bytes else { return nil }
        return trimmed
    }

    /// Returns `.some(nil)` when the key is absent or empty, `.some(value)` when valid, or `nil` on wrong type/oversize.
    private static func optionalString(
        forKey key: String,
        in userInfo: [AnyHashable: Any],
        maxUTF8Bytes: Int
    ) -> String?? {
        guard let rawValue = userInfo[key] else { return .some(nil) }
        guard let raw = rawValue as? String else { return nil }
        guard raw.utf8.count <= maxUTF8Bytes else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return .some(trimmed.isEmpty ? nil : trimmed)
    }

    /// Preserves leading/trailing whitespace and newlines for body text while enforcing type and size bounds.
    private static func optionalRawString(
        forKey key: String,
        in userInfo: [AnyHashable: Any],
        maxUTF8Bytes: Int
    ) -> String?? {
        guard let rawValue = userInfo[key] else { return .some(nil) }
        guard let raw = rawValue as? String else { return nil }
        guard raw.utf8.count <= maxUTF8Bytes else { return nil }
        return .some(raw)
    }

    private static func recipientList(
        forKey key: String,
        in userInfo: [AnyHashable: Any]
    ) -> [String]? {
        guard let rawValue = userInfo[key] else { return [] }
        guard let list = rawValue as? [String], list.count <= maxRecipientCount else { return nil }
        var normalized: [String] = []
        normalized.reserveCapacity(list.count)
        for entry in list {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf8.count <= maxRecipientUTF8Bytes else { return nil }
            normalized.append(trimmed)
        }
        return normalized
    }

    private static func sanitizeRecipients(_ recipients: [String]) -> [String] {
        var result: [String] = []
        for entry in recipients {
            guard result.count < maxRecipientCount else { break }
            let trimmed = trimmedBounded(entry, maxUTF8Bytes: maxRecipientUTF8Bytes)
            if !trimmed.isEmpty {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func trimmedBounded(_ value: String, maxUTF8Bytes: Int) -> String {
        truncateUTF8(
            value.trimmingCharacters(in: .whitespacesAndNewlines),
            maxUTF8Bytes: maxUTF8Bytes
        )
    }

    private static func truncateUTF8(_ value: String, maxUTF8Bytes: Int) -> String {
        guard value.utf8.count > maxUTF8Bytes else { return value }
        var result = ""
        var byteCount = 0
        for character in value {
            let charBytes = character.utf8.count
            guard byteCount + charBytes <= maxUTF8Bytes else { break }
            result.append(character)
            byteCount += charBytes
        }
        return result
    }
}

extension View {
    /// Advertises Apple Handoff for the currently viewed message when outside mock/demo mode.
    func brevViewMessageHandoff(
        header: MessageHeader?,
        backend: any MailBackend
    ) -> some View {
        let payload: HandoffViewMessagePayload? = header.map {
            HandoffViewMessagePayload(
                accountID: backend.account.id,
                folderID: $0.folderID,
                messageID: $0.id,
                threadID: $0.threadID,
                subject: $0.subject
            )
        }
        let isActive = payload != nil
            && BrevHandoffActivity.isAdvertisingAllowed(
                accountBackendIdentifier: backend.account.backendIdentifier
            )
        return userActivity(BrevHandoffActivity.viewMessageType, isActive: isActive) { activity in
            guard let payload else { return }
            BrevHandoffActivity.populate(activity, with: payload)
        }
    }

    /// Advertises Apple Handoff for an active compose draft when outside mock/demo mode.
    func brevComposeHandoff(
        payload: HandoffComposePayload?,
        backend: any MailBackend
    ) -> some View {
        let isActive = payload != nil
            && BrevHandoffActivity.isAdvertisingAllowed(
                accountBackendIdentifier: backend.account.backendIdentifier
            )
        return userActivity(BrevHandoffActivity.composeType, isActive: isActive) { activity in
            guard let payload else { return }
            BrevHandoffActivity.populate(activity, with: payload)
        }
    }

    /// Coalesces Continuity Handoff `NSUserActivity` serialization during active compose typing
    /// so individual keystrokes do not scan/truncate 16 KB draft bodies or dirty `useractivityd`.
    func brevComposeHandoff<Revision: Equatable>(
        revision: Revision,
        backend: any MailBackend,
        makePayload: @escaping () -> HandoffComposePayload?
    ) -> some View {
        modifier(
            DebouncedComposeHandoffModifier(
                revision: revision,
                backend: backend,
                makePayload: makePayload
            )
        )
    }
}

private struct DebouncedComposeHandoffModifier<Revision: Equatable>: ViewModifier {
    private final class PopulatedCache {
        weak var activity: NSUserActivity?
        var payload: HandoffComposePayload?
    }

    let revision: Revision
    let backend: any MailBackend
    let makePayload: () -> HandoffComposePayload?

    @State private var activePayload: HandoffComposePayload?
    @State private var debounceTask: Task<Void, Never>?
    @State private var populatedCache = PopulatedCache()

    func body(content: Content) -> some View {
        let isAllowed = BrevHandoffActivity.isAdvertisingAllowed(
            accountBackendIdentifier: backend.account.backendIdentifier
        )
        let isActive = activePayload != nil && isAllowed
        content
            .onAppear {
                guard isAllowed else {
                    activePayload = nil
                    return
                }
                activePayload = makePayload()
            }
            .onChange(of: revision) { _, _ in
                debounceTask?.cancel()
                guard isAllowed else {
                    if activePayload != nil { activePayload = nil }
                    return
                }
                debounceTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    let next = makePayload()
                    if next != activePayload {
                        activePayload = next
                    }
                }
            }
            .onDisappear {
                debounceTask?.cancel()
                debounceTask = nil
            }
            .userActivity(BrevHandoffActivity.composeType, isActive: isActive) { activity in
                guard let payload = activePayload else { return }
                if populatedCache.activity === activity, populatedCache.payload == payload {
                    return
                }
                BrevHandoffActivity.populate(activity, with: payload)
                populatedCache.activity = activity
                populatedCache.payload = payload
            }
    }
}
