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
import Observation
import UserNotifications

/// Lock-screen-safe local notification policy for iOS sign-in codes and links
/// (#239, ADR-0088 iOS amendment).
///
/// Raw codes and magic-link URLs are strictly excluded from every notification
/// field (`title`, `subtitle`, `body`, `threadIdentifier`, and `userInfo`).
public enum SignInCodeNotificationPolicy {
    /// Stable prefix for all sign-in notification request identifiers.
    public static let identifierPrefix = "brev.signIn."

    /// Category for one-time code notifications (biometric-gated background copy).
    public static let codeCategoryIdentifier = "brev.signIn.code"

    /// Category for sign-in link notifications (biometric-gated foreground host confirmation).
    public static let linkCategoryIdentifier = "brev.signIn.link"

    /// Biometric-gated background action that copies the code to a local-only expiring pasteboard.
    public static let copyCodeActionIdentifier = "brev.signIn.copyCode"

    /// Biometric-gated foreground action that opens Brev to confirm the real destination host.
    public static let openLinkActionIdentifier = "brev.signIn.openLink"

    /// Maximum freshness age (10 minutes) matching ADR-0088 Decision 3 and the iOS amendment.
    public static let freshnessWindow: TimeInterval = 600

    /// Lock-screen-safe notification payload carrying only generic copy and an opaque mail route.
    public struct Payload: Equatable, Sendable {
        /// Whether this notification announces a code or a sign-in link.
        public enum Kind: String, Equatable, Sendable {
            case code
            case link
        }

        public let title: String
        public let body: String
        public let categoryIdentifier: String
        public let threadIdentifier: String
        public let userInfo: [String: String]
        public let kind: Kind

        public init(
            title: String,
            body: String,
            categoryIdentifier: String,
            threadIdentifier: String,
            userInfo: [String: String],
            kind: Kind
        ) {
            self.title = title
            self.body = body
            self.categoryIdentifier = categoryIdentifier
            self.threadIdentifier = threadIdentifier
            self.userInfo = userInfo
            self.kind = kind
        }
    }

    /// Stable per-message notification identifier used for delivery replacement and cleanup.
    public static func notificationIdentifier(accountID: String, messageID: String) -> String {
        identifierPrefix + encodedPart(accountID) + "." + encodedPart(messageID)
    }

    /// Prefix shared by every sign-in notification belonging to `accountID`.
    public static func accountIdentifierPrefix(accountID: String) -> String {
        identifierPrefix + encodedPart(accountID) + "."
    }

    /// Biometric-gated background `Copy code` action (no `.foreground`).
    public static func makeCopyCodeAction() -> UNNotificationAction {
        UNNotificationAction(
            identifier: copyCodeActionIdentifier,
            title: String(localized: "Copy code", bundle: .module),
            options: [.authenticationRequired]
        )
    }

    /// Biometric-gated foreground `Open link` action (shows real host before browser handoff).
    public static func makeOpenLinkAction() -> UNNotificationAction {
        UNNotificationAction(
            identifier: openLinkActionIdentifier,
            title: String(localized: "Open link", bundle: .module),
            options: [.authenticationRequired, .foreground]
        )
    }

    /// Notification category for one-time sign-in codes.
    public static func makeCodeCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: codeCategoryIdentifier,
            actions: [makeCopyCodeAction()],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: String(localized: "Sign-in code", bundle: .module),
            options: [.customDismissAction]
        )
    }

    /// Notification category for sign-in links.
    public static func makeLinkCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: linkCategoryIdentifier,
            actions: [makeOpenLinkAction()],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: String(localized: "Sign-in link", bundle: .module),
            options: [.customDismissAction]
        )
    }

    /// Builds a lock-screen-safe notification payload for `presentation`.
    /// Never writes the extracted code, magic-link URL, or extra metadata outside the ADR-0088 allowlist.
    public static func contentPayload(
        for presentation: SignInCodePresentation
    ) -> Payload {
        let trimmedSender = presentation.sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedSender.isEmpty ? "Brev" : trimmedSender
        let kind: Payload.Kind
        let body: String
        let categoryIdentifier: String
        switch presentation.content {
        case .code:
            kind = .code
            body = String(localized: "Sign-in code arrived", bundle: .module)
            categoryIdentifier = codeCategoryIdentifier
        case .link:
            kind = .link
            body = String(localized: "Sign-in link arrived", bundle: .module)
            categoryIdentifier = linkCategoryIdentifier
        }

        var userInfo: [String: String] = [
            "accountID": presentation.accountID,
            "messageID": presentation.messageID,
            "signInKind": kind.rawValue
        ]
        if let folderID = presentation.folderID {
            userInfo["folderID"] = folderID
        }

        return Payload(
            title: title,
            body: body,
            categoryIdentifier: categoryIdentifier,
            threadIdentifier: "brev.signIn.\(presentation.accountID)",
            userInfo: userInfo,
            kind: kind
        )
    }

    private static func encodedPart(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Scheduler seam for lock-screen-safe sign-in notifications (ADR-0088 iOS amendment).
@MainActor
public protocol SignInCodeNotificationScheduling: AnyObject {
    /// Posts a time-sensitive lock-screen-safe sign-in notification.
    func postSignInNotification(
        identifier: String,
        payload: SignInCodeNotificationPolicy.Payload
    ) async

    /// Removes delivered and pending sign-in notifications by identifier.
    func removeSignInNotifications(withIdentifiers identifiers: [String])

    /// Removes all delivered and pending sign-in notifications for `accountID`.
    func removeAllSignInNotifications(forAccountID accountID: String) async

    /// Removes delivered sign-in notifications posted on or before `cutoff`
    /// so stale notifications from a previous process are cleaned up on relaunch.
    func removeExpiredSignInNotifications(olderThan cutoff: Date) async
}

/// Foreground host-confirmation request shown before opening a sign-in link on iOS
/// (ADR-0088 Decision 6 & iOS amendment).
///
/// Redacted from default logging/mirrors so magic-link destinations stay memory-only.
public struct SignInCodeLinkConfirmation: Identifiable, Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Distinct even when the same message is presented again.
    public let id = UUID()
    public let accountID: String
    public let messageID: String
    /// The folder the message arrived in, used only for the after-use action.
    public let folderID: String?
    /// The mail source the message belongs to, used only for the after-use action.
    public let sourceID: MailSourceID?
    public let sender: String
    public let destination: String
    public let host: String

    public init(
        accountID: String,
        messageID: String,
        folderID: String? = nil,
        sourceID: MailSourceID? = nil,
        sender: String,
        destination: String,
        host: String
    ) {
        self.accountID = accountID
        self.messageID = messageID
        self.folderID = folderID
        self.sourceID = sourceID
        self.sender = sender
        self.destination = destination
        self.host = host
    }

    /// Validated HTTPS URL ready for browser handoff once the user confirms `host`.
    public var destinationURL: URL? {
        guard let url = URL(string: destination),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false
        else { return nil }
        return url
    }

    /// Localized title for the foreground link confirmation alert.
    public var alertTitle: String {
        String(localized: "Open sign-in link?", bundle: .module)
    }

    /// Localized message showing the real destination host before opening the browser.
    public var alertMessage: String {
        let trimmedSender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSender.isEmpty {
            return String(
                format: String(localized: "This sign-in link opens %@ in your browser.", bundle: .module),
                host
            )
        }
        return String(
            format: String(localized: "Sign-in link from %@ opens %@ in your browser.", bundle: .module),
            trimmedSender,
            host
        )
    }

    /// Localized confirm button label.
    public var openButtonTitle: String {
        String(localized: "Open link", bundle: .module)
    }

    /// Localized cancel button label.
    public var cancelButtonTitle: String {
        String(localized: "Cancel", bundle: .module)
    }

    public var description: String { "SignInCodeLinkConfirmation(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// Memory-only sign-in notification presenter and action coordinator for iOS
/// (#239, ADR-0088 iOS amendment).
///
/// Extracted codes and links live only in memory; Notification Center receives only
/// generic lock-screen-safe copy and an opaque mail route.
@MainActor
@Observable
public final class SignInCodeNotificationPresenter: SignInCodePresenting,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private struct EntryKey: Hashable {
        let accountID: String
        let messageID: String
    }

    private struct StoredEntry {
        let id = UUID()
        let presentation: SignInCodePresentation
        let recordedAt: Date
        let identifier: String
    }

    /// Non-secret device-local record of sign-in notifications posted by this process so cold-launch
    /// biometric actions can verify prior fresh delivery without persisting codes, links, or senders.
    private struct ProvenanceRecord: Codable, Equatable {
        let accountID: String
        let messageID: String
        let recordedAt: Date
    }

    private static let provenanceStorageKey = "brev.signInNotificationProvenance.v1"
    private static let maxProvenanceRecords = 16

    /// Async callback used when a biometric-gated notification action wakes the app
    /// without an in-memory entry; must re-verify trust, consent, and freshness.
    public typealias BackgroundReextractor = @MainActor (NotificationMailRoute) async -> SignInCodePresentation?

    /// Foreground link confirmation waiting for the user to verify the real host.
    public var pendingLinkConfirmation: SignInCodeLinkConfirmation? { pendingLink?.confirmation }

    private struct PendingLink {
        let confirmation: SignInCodeLinkConfirmation
        let sender: SignInCodePresentation.ReplacementSender?
        let recordedAt: Date
    }

    private var pendingLink: PendingLink?
    @ObservationIgnored private var linkExpiry: Task<Void, Never>?

    private var entries: [EntryKey: StoredEntry] = [:]
    @ObservationIgnored private var pendingPosts: [UUID: Task<Void, Never>] = [:]
    private let scheduler: any SignInCodeNotificationScheduling
    private let pasteboard: any SignInCodePasteboardWriting
    private let settings: () -> SignInCodeSettings
    private let now: () -> Date
    private let provenanceDefaults: UserDefaults
    /// Optional re-extractor for cold background notification wakes.
    public var backgroundReextractor: BackgroundReextractor?
    /// Called with the message's identifiers after the person copies a code or
    /// confirms opening a link; never on dismiss or expiry.
    ///
    /// Awaited by the notification action handler so the after-use action finishes
    /// before iOS is told the action is complete.
    public var onUsed: (@MainActor (SignInCodeUsedMessage) async -> Void)?

    var storedEntryCount: Int { entries.count }

    /// - Parameters:
    ///   - scheduler: Local notification center bridge (defaults to `BrevLocalNotificationCenter`).
    ///   - pasteboard: Concealed/expiring pasteboard writer (defaults to `SystemSignInCodePasteboard`).
    ///   - settings: Reads current device-local consent before performing any action.
    ///   - now: Clock provider for deterministic freshness tests.
    ///   - provenanceDefaults: Device-local store for non-secret delivered notification provenance.
    public init(
        scheduler: (any SignInCodeNotificationScheduling)? = nil,
        pasteboard: any SignInCodePasteboardWriting = SystemSignInCodePasteboard(),
        settings: @escaping () -> SignInCodeSettings = { SignInCodeSettings.load(from: .standard) },
        now: @escaping () -> Date = Date.init,
        provenanceDefaults: UserDefaults = .standard
    ) {
        self.scheduler = scheduler ?? BrevLocalNotificationCenter()
        self.pasteboard = pasteboard
        self.settings = settings
        self.now = now
        self.provenanceDefaults = provenanceDefaults
    }

    /// Returns `true` when Brev previously posted a sign-in notification for `(accountID, messageID)`
    /// whose freshness window has not yet elapsed. Stores no codes, links, or sender text.
    public func hasValidDeliveredProvenance(accountID: String, messageID: String) -> Bool {
        let current = now()
        let active = loadActiveProvenance(at: current)
        return active.contains { $0.accountID == accountID && $0.messageID == messageID }
    }

    /// Stores `presentation` in memory only and posts a lock-screen-safe local notification.
    /// A newer sign-in message from the same account and sender replaces and removes the older one.
    public func present(_ presentation: SignInCodePresentation) {
        let key = EntryKey(accountID: presentation.accountID, messageID: presentation.messageID)
        let identifier = SignInCodeNotificationPolicy.notificationIdentifier(
            accountID: presentation.accountID,
            messageID: presentation.messageID
        )

        if let pendingLink, pendingLink.confirmation.accountID == presentation.accountID,
           pendingLink.confirmation.messageID == presentation.messageID
           || (pendingLink.sender != nil && pendingLink.sender == presentation.replacementSender) {
            clearPendingLinkConfirmation(id: pendingLink.confirmation.id)
        }

        var replacedIdentifiers: [String] = []
        if let normalizedSender = presentation.replacementSender {
            let duplicateKeys = entries.compactMap { existingKey, entry -> EntryKey? in
                guard existingKey != key,
                      existingKey.accountID == presentation.accountID,
                      entry.presentation.replacementSender == normalizedSender
                else { return nil }
                return existingKey
            }
            for duplicateKey in duplicateKeys {
                if let removed = entries.removeValue(forKey: duplicateKey) {
                    replacedIdentifiers.append(removed.identifier)
                    removeProvenance(accountID: duplicateKey.accountID, messageID: duplicateKey.messageID)
                }
            }
        }
        if !replacedIdentifiers.isEmpty {
            scheduler.removeSignInNotifications(withIdentifiers: replacedIdentifiers)
        }

        let anchorDate = presentation.receivedAt ?? now()
        let entry = StoredEntry(
            presentation: presentation,
            recordedAt: anchorDate,
            identifier: identifier
        )
        entries[key] = entry
        recordProvenance(accountID: presentation.accountID, messageID: presentation.messageID, recordedAt: anchorDate)
        let payload = SignInCodeNotificationPolicy.contentPayload(for: presentation)
        let postID = entry.id
        pendingPosts[postID] = Task { [weak self, scheduler] in
            defer { self?.pendingPosts[postID] = nil }
            guard self?.entries[key]?.id == postID else { return }
            await scheduler.postSignInNotification(identifier: identifier, payload: payload)
            // Authorization or delivery can suspend while the entry is replaced, used or dismissed.
            // A newer entry with the same key owns the same system notification identifier.
            if let self, entries[key] == nil {
                scheduler.removeSignInNotifications(withIdentifiers: [identifier])
            }
        }
    }

    /// Wait for scheduled posts without relying on task scheduling order in tests.
    func settlePosts() async {
        for post in Array(pendingPosts.values) {
            await post.value
        }
    }

    /// Drops all in-memory candidates for `accountID`, clears any pending confirmation
    /// for that account, and removes its delivered/pending sign-in notifications.
    public func dismiss(accountID: String) {
        var identifiersToRemove: [String] = []
        for (key, entry) in entries where key.accountID == accountID {
            identifiersToRemove.append(entry.identifier)
        }
        entries = entries.filter { $0.key.accountID != accountID }
        removeProvenance(forAccountID: accountID)
        if let pendingLinkConfirmation, pendingLinkConfirmation.accountID == accountID {
            clearPendingLinkConfirmation(id: pendingLinkConfirmation.id)
        }
        if !identifiersToRemove.isEmpty {
            scheduler.removeSignInNotifications(withIdentifiers: identifiersToRemove)
        }
        Task { [scheduler] in
            await scheduler.removeAllSignInNotifications(forAccountID: accountID)
        }
    }

    /// Removes expired (> 10 minutes) in-memory candidates and their delivered notifications,
    /// and reconciles delivered sign-in notifications left over from a previous process.
    public func pruneExpired(at referenceDate: Date? = nil) {
        let current = referenceDate ?? now()
        if let pendingLink,
           current.timeIntervalSince(pendingLink.recordedAt) >= SignInCodeNotificationPolicy.freshnessWindow {
            clearPendingLinkConfirmation(id: pendingLink.confirmation.id)
        }
        var expiredKeys: [EntryKey] = []
        var expiredIdentifiers: [String] = []
        for (key, entry) in entries
            where current.timeIntervalSince(entry.recordedAt) >= SignInCodeNotificationPolicy.freshnessWindow {
            expiredKeys.append(key)
            expiredIdentifiers.append(entry.identifier)
        }
        for key in expiredKeys {
            entries.removeValue(forKey: key)
        }
        let allProvenance = loadAllProvenance()
        var activeProvenance: [ProvenanceRecord] = []
        for record in allProvenance {
            if current.timeIntervalSince(record.recordedAt) >= SignInCodeNotificationPolicy.freshnessWindow {
                let expiredID = SignInCodeNotificationPolicy.notificationIdentifier(
                    accountID: record.accountID,
                    messageID: record.messageID
                )
                if !expiredIdentifiers.contains(expiredID) {
                    expiredIdentifiers.append(expiredID)
                }
            } else {
                activeProvenance.append(record)
            }
        }
        saveProvenance(activeProvenance)
        if !expiredIdentifiers.isEmpty {
            scheduler.removeSignInNotifications(withIdentifiers: expiredIdentifiers)
        }
        let cutoff = current.addingTimeInterval(-SignInCodeNotificationPolicy.freshnessWindow)
        Task { [scheduler] in
            await scheduler.removeExpiredSignInNotifications(olderThan: cutoff)
        }
    }

    /// Consume only the notification that started this action. A cold wake must still have
    /// a fresh delivery record when the provider finishes rechecking the message.
    private func takePresentation(
        for route: NotificationMailRoute,
        enabled: KeyPath<SignInCodeSettings.AccountOverride, Bool>
    ) async -> (presentation: SignInCodePresentation, recordedAt: Date)? {
        let key = EntryKey(accountID: route.accountID, messageID: route.messageID)
        let entryID = entries[key]?.id
        defer {
            if entries[key]?.id == entryID {
                entries.removeValue(forKey: key)
                removeProvenance(accountID: route.accountID, messageID: route.messageID)
                let identifier = SignInCodeNotificationPolicy.notificationIdentifier(
                    accountID: route.accountID, messageID: route.messageID
                )
                scheduler.removeSignInNotifications(withIdentifiers: [identifier])
            }
        }
        guard settings().accountOverride(for: route.accountID)[keyPath: enabled] else { return nil }
        pruneExpired()
        if let entry = entries[key] { return (entry.presentation, entry.recordedAt) }
        guard let provenance = loadActiveProvenance(at: now()).first(where: {
            $0.accountID == key.accountID && $0.messageID == key.messageID
        }),
              let presentation = await backgroundReextractor?(route),
              presentation.accountID == key.accountID, presentation.messageID == key.messageID,
              entries[key] == nil,
              loadActiveProvenance(at: now()).contains(provenance),
              settings().accountOverride(for: route.accountID)[keyPath: enabled] else { return nil }
        let receipt = min(provenance.recordedAt, presentation.receivedAt ?? provenance.recordedAt)
        guard now().timeIntervalSince(receipt) < SignInCodeNotificationPolicy.freshnessWindow else { return nil }
        // On a cold launch the old sender is unknown until re-extraction finishes.
        if let sender = presentation.replacementSender {
            if entries.values.contains(where: {
                $0.presentation.accountID == key.accountID && $0.presentation.replacementSender == sender
                    && $0.recordedAt >= receipt
            }) { return nil }
            if let pendingLink, pendingLink.confirmation.accountID == key.accountID,
               pendingLink.sender == sender, pendingLink.recordedAt >= receipt { return nil }
        }
        return (presentation, receipt)
    }

    /// Handles the biometric-gated `Copy code` notification action without foregrounding.
    /// Rechecks per-account consent and the 10-minute freshness window before writing
    /// to the concealed, 60-second-expiring local pasteboard. Always removes the delivered
    /// notification immediately.
    @discardableResult
    public func handleCopyCodeAction(route: NotificationMailRoute) async -> Bool {
        guard let (presentation, _) = await takePresentation(for: route, enabled: \.codesEnabled),
              case .code(let code) = presentation.content
        else { return false }

        _ = pasteboard.writeConcealed(code)
        await onUsed?(SignInCodeUsedMessage(
            accountID: presentation.accountID,
            messageID: presentation.messageID,
            folderID: presentation.folderID ?? route.folderID,
            sourceID: presentation.sourceID ?? route.sourceID
        ))
        return true
    }

    /// Handles the biometric-gated foreground `Open link` notification action.
    /// Never opens a browser directly; instead populates `pendingLinkConfirmation`
    /// so Brev displays the real destination host first (ADR-0088 Decision 6).
    @discardableResult
    public func handleOpenLinkAction(route: NotificationMailRoute) async -> SignInCodeLinkConfirmation? {
        guard let (presentation, receipt) = await takePresentation(for: route, enabled: \.linksEnabled),
              case .link(let destination, let host) = presentation.content
        else { return nil }

        let confirmation = SignInCodeLinkConfirmation(
            accountID: presentation.accountID,
            messageID: presentation.messageID,
            folderID: presentation.folderID ?? route.folderID,
            sourceID: presentation.sourceID ?? route.sourceID,
            sender: presentation.sender,
            destination: destination,
            host: host
        )
        guard confirmation.destinationURL != nil else { return nil }
        let remaining = SignInCodeNotificationPolicy.freshnessWindow - now().timeIntervalSince(receipt)
        guard remaining > 0 else { return nil }
        linkExpiry?.cancel()
        pendingLink = PendingLink(confirmation: confirmation, sender: presentation.replacementSender, recordedAt: receipt)
        let id = confirmation.id
        linkExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.clearPendingLinkConfirmation(id: id)
        }
        return confirmation
    }

    /// Consumes the currently displayed confirmation once, before handing its URL to the browser.
    /// On iPhone the after-use action follows an explicit Open tap.
    @discardableResult
    public func openConfirmedLink(_ confirmation: SignInCodeLinkConfirmation, open: (URL) -> Void) -> Bool {
        guard let pendingLink, pendingLink.confirmation.id == confirmation.id else { return false }
        clearPendingLinkConfirmation(id: confirmation.id)
        guard settings().accountOverride(for: confirmation.accountID).linksEnabled,
              now().timeIntervalSince(pendingLink.recordedAt) < SignInCodeNotificationPolicy.freshnessWindow,
              let url = pendingLink.confirmation.destinationURL else { return false }
        let used = SignInCodeUsedMessage(
            accountID: confirmation.accountID,
            messageID: confirmation.messageID,
            folderID: confirmation.folderID,
            sourceID: confirmation.sourceID
        )
        open(url)
        if let onUsed { Task { await onUsed(used) } }
        return true
    }

    /// Dismisses only the alert that initiated the action.
    public func clearPendingLinkConfirmation(id: UUID) {
        guard pendingLink?.confirmation.id == id else { return }
        linkExpiry?.cancel()
        linkExpiry = nil
        pendingLink = nil
    }

    private func loadAllProvenance() -> [ProvenanceRecord] {
        guard let data = provenanceDefaults.data(forKey: Self.provenanceStorageKey),
              let records = try? JSONDecoder().decode([ProvenanceRecord].self, from: data)
        else { return [] }
        return records
    }

    private func loadActiveProvenance(at referenceDate: Date) -> [ProvenanceRecord] {
        loadAllProvenance().filter {
            referenceDate.timeIntervalSince($0.recordedAt) < SignInCodeNotificationPolicy.freshnessWindow
        }
    }

    private func saveProvenance(_ records: [ProvenanceRecord]) {
        if records.isEmpty {
            provenanceDefaults.removeObject(forKey: Self.provenanceStorageKey)
            return
        }
        let bounded = Array(records.suffix(Self.maxProvenanceRecords))
        if let data = try? JSONEncoder().encode(bounded) {
            provenanceDefaults.set(data, forKey: Self.provenanceStorageKey)
        }
    }

    private func recordProvenance(accountID: String, messageID: String, recordedAt: Date) {
        var active = loadActiveProvenance(at: now())
        active.removeAll { $0.accountID == accountID && $0.messageID == messageID }
        active.append(ProvenanceRecord(accountID: accountID, messageID: messageID, recordedAt: recordedAt))
        saveProvenance(active)
    }

    private func removeProvenance(accountID: String, messageID: String) {
        var active = loadActiveProvenance(at: now())
        active.removeAll { $0.accountID == accountID && $0.messageID == messageID }
        saveProvenance(active)
    }

    private func removeProvenance(forAccountID accountID: String) {
        var active = loadActiveProvenance(at: now())
        active.removeAll { $0.accountID == accountID }
        saveProvenance(active)
    }

    public nonisolated var description: String { "SignInCodeNotificationPresenter(redacted)" }
    public nonisolated var debugDescription: String { description }
    public nonisolated var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
