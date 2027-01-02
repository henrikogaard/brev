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
import BrevDesign
import Foundation
import SwiftUI

/// Groups People/Updates observers into a dedicated modifier so `MessageListView`
/// stays well within SwiftUI's expression type-check budget (#295).
struct PeopleUpdatesObserverModifier: ViewModifier {
    var isActive = true
    let activeTab: InboxSplitTab
    let signalRefreshKey: String
    /// Read in a child observer only while People/Updates split is active, so
    /// selection steps in standard folders never wake this modifier (#269).
    let navigation: MailNavigationState
    let onOverridesChanged: () -> Void
    let onTabChanged: () -> Void
    let onMessageOpened: (MessageHeader.ID) -> Void
    let onRefreshSignals: () async -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .brevPeopleUpdatesOverridesDidChange)) { _ in
                onOverridesChanged()
            }
            .onChange(of: activeTab) { _, _ in
                onTabChanged()
            }
            .background {
                if isActive {
                    PeopleUpdatesSelectionObserver(
                        navigation: navigation,
                        onMessageOpened: onMessageOpened
                    )
                }
            }
            .task(id: signalRefreshKey) {
                await onRefreshSignals()
            }
    }
}

private struct PeopleUpdatesSelectionObserver: View {
    let navigation: MailNavigationState
    let onMessageOpened: (MessageHeader.ID) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: navigation.selectedMessageID) { _, openedID in
                if let openedID {
                    onMessageOpened(openedID)
                }
            }
    }
}

/// The two-way inbox destination for local classification (#295, ADR-0035).
enum PeopleUpdatesBucket: String, Codable, Sendable, Hashable {
    case people
    case updates
}

/// Optional header/body metadata signals available locally without network calls.
struct PeopleUpdatesHeaderSignals: Equatable, Sendable {
    let hasListUnsubscribe: Bool
    let isBulkPrecedence: Bool

    init(hasListUnsubscribe: Bool = false, isBulkPrecedence: Bool = false) {
        self.hasListUnsubscribe = hasListUnsubscribe
        self.isBulkPrecedence = isBulkPrecedence
    }
}

/// Explainable reason why a message was placed in People or Updates.
enum PeopleUpdatesSignal: Equatable, Sendable {
    case senderOverride(PeopleUpdatesBucket)
    case providerCategory(String)
    case listUnsubscribeHeader
    case bulkPrecedence
    case automatedSenderAddress
    case repliedToSender
    case transactionalOrNewsletterPattern(String)
    case directPerson
}

/// Result of deterministic local People/Updates classification.
struct PeopleUpdatesClassificationResult: Equatable, Sendable {
    let bucket: PeopleUpdatesBucket
    let signal: PeopleUpdatesSignal
}

extension Notification.Name {
    /// Posted whenever a People/Updates sender override changes so every open
    /// window refreshes its classification without overwriting sibling edits.
    static let brevPeopleUpdatesOverridesDidChange = Notification.Name(
        "brev.peopleUpdatesOverridesDidChange"
    )
}

/// Persists per-sender People/Updates overrides locally by normalized sender email (#295).
final class InboxSenderCategoryOverrideStore: Equatable, @unchecked Sendable {
    static let shared = InboxSenderCategoryOverrideStore()
    static let empty = InboxSenderCategoryOverrideStore(defaults: emptyDefaults)

    private static let key = "list.inboxSenderPeopleUpdatesOverrides.v1"
    private static let emptyDefaults = UserDefaults(suiteName: "InboxSenderCategoryOverrideStore.empty") ?? .standard
    private static let defaultsLock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func == (
        lhs: InboxSenderCategoryOverrideStore,
        rhs: InboxSenderCategoryOverrideStore
    ) -> Bool {
        lhs.defaults === rhs.defaults
    }

    /// Returns the remembered People/Updates override for `email`, or nil if unset.
    func bucket(forSenderEmail email: String) -> PeopleUpdatesBucket? {
        let normalized = Self.normalize(email)
        guard !normalized.isEmpty else { return nil }
        return Self.defaultsLock.withLock {
            let current = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
            guard let raw = current[normalized] else { return nil }
            return PeopleUpdatesBucket(rawValue: raw)
        }
    }

    /// Reads all remembered People/Updates overrides once so batch classification
    /// avoids taking `defaultsLock` and querying `UserDefaults` per message.
    func overridesSnapshot() -> [String: PeopleUpdatesBucket] {
        Self.defaultsLock.withLock {
            guard let current = defaults.dictionary(forKey: Self.key) as? [String: String],
                  !current.isEmpty else { return [:] }
            var result: [String: PeopleUpdatesBucket] = [:]
            result.reserveCapacity(current.count)
            for (email, raw) in current {
                if let bucket = PeopleUpdatesBucket(rawValue: raw) {
                    result[email] = bucket
                }
            }
            return result
        }
    }

    /// Remembers `bucket` for every message from `email`, merging with any
    /// concurrent writes from other windows.
    func set(_ bucket: PeopleUpdatesBucket, forSenderEmail email: String) {
        let normalized = Self.normalize(email)
        guard !normalized.isEmpty else { return }
        Self.defaultsLock.withLock {
            var current = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
            current[normalized] = bucket.rawValue
            defaults.set(current, forKey: Self.key)
        }
        NotificationCenter.default.post(name: .brevPeopleUpdatesOverridesDidChange, object: nil)
    }

    /// Clears a saved sender override so heuristics apply again.
    func clear(senderEmail email: String) {
        let normalized = Self.normalize(email)
        guard !normalized.isEmpty else { return }
        Self.defaultsLock.withLock {
            var current = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
            current.removeValue(forKey: normalized)
            defaults.set(current, forKey: Self.key)
        }
        NotificationCenter.default.post(name: .brevPeopleUpdatesOverridesDidChange, object: nil)
    }

    private static func normalize(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Determines whether the message list renders date section headers and which
/// rows are currently visible and selectable under the active People / Updates / All
/// inbox split (#295, #370).
enum PeopleUpdatesListLayoutPolicy {
    static func usesDateSectionHeaders(
        showsPeopleUpdatesBar: Bool,
        activeTab: InboxSplitTab,
        groupByDate: Bool
    ) -> Bool {
        guard groupByDate else { return false }
        if showsPeopleUpdatesBar && activeTab == .updates {
            return false
        }
        return true
    }

    /// Returns the exact visible, selectable headers matching what is currently
    /// rendered in the list — excluding rows hidden inside collapsed date
    /// sections (People, All, or standard list) and preserving the sender-bundle
    /// projection for Updates (#295, #370).
    static func selectableHeaders(
        in presentation: MessageListPresentationSnapshot,
        showsPeopleUpdatesBar: Bool,
        activeTab: InboxSplitTab,
        groupByDate: Bool,
        sourceID: MailSourceID?,
        expandedUpdateBundleIDs: Set<String>
    ) -> [MessageHeader] {
        if showsPeopleUpdatesBar && activeTab == .updates {
            return UpdatesSenderBundler.selectableHeaders(
                from: presentation.filteredUngroupedHeaders,
                sourceID: sourceID,
                expandedBundleIDs: expandedUpdateBundleIDs,
                effectiveDateOverrides: presentation.ungroupedDateOverrides
            )
        }
        if usesDateSectionHeaders(
            showsPeopleUpdatesBar: showsPeopleUpdatesBar,
            activeTab: activeTab,
            groupByDate: groupByDate
        ) {
            return presentation.dateSections.flatMap(\.visibleHeaders)
        }
        return presentation.headers
    }

    /// Returns the full set of currently rendered message IDs that may stay in
    /// `bulkSelection` — including both visible top-level rows AND visible
    /// inline thread children inside expanded threads in open date sections,
    /// while excluding rows and children hidden by collapsed sections or
    /// collapsed Updates bundles (#370).
    static func visibleBulkRowIDs(
        in presentation: MessageListPresentationSnapshot,
        showsPeopleUpdatesBar: Bool,
        activeTab: InboxSplitTab,
        groupByDate: Bool,
        sourceID: MailSourceID?,
        expandedUpdateBundleIDs: Set<String>,
        allowsInlineThreading: Bool,
        groupsThreads: Bool,
        expandedThreadIDs: Set<String>
    ) -> Set<MessageHeader.ID> {
        let topLevel = selectableHeaders(
            in: presentation,
            showsPeopleUpdatesBar: showsPeopleUpdatesBar,
            activeTab: activeTab,
            groupByDate: groupByDate,
            sourceID: sourceID,
            expandedUpdateBundleIDs: expandedUpdateBundleIDs
        )
        var visibleIDs = Set(topLevel.map(\.id))
        guard allowsInlineThreading, groupsThreads else { return visibleIDs }
        for header in topLevel where expandedThreadIDs.contains(header.threadID) {
            if let members = presentation.headersByThreadID[header.threadID] {
                for member in members {
                    visibleIDs.insert(member.id)
                }
            }
        }
        return visibleIDs
    }

    /// Returns the messages a bulk action works on. A checked row that stands for a whole
    /// conversation brings the older messages in the same folder along. In an open conversation
    /// each message has its own check mark, so only the checked ones count.
    static func bulkTargetIDs(
        for selection: Set<MessageHeader.ID>,
        in presentation: MessageListPresentationSnapshot,
        groupsThreads: Bool,
        expandedThreadIDs: Set<String>
    ) -> Set<MessageHeader.ID> {
        guard groupsThreads else { return selection }
        var ids = selection
        for row in presentation.headers where selection.contains(row.id) && !expandedThreadIDs.contains(row.threadID) {
            for member in presentation.headersByThreadID[row.threadID] ?? [] where member.folderID == row.folderID {
                ids.insert(member.id)
            }
        }
        return ids
    }
}

/// Deterministic, local-only classifier for the People / Updates inbox split (ADR-0035 amendment).
enum PeopleUpdatesClassifier {
    private static let automatedLocalPartSubstrings = [
        "noreply",
        "no-reply",
        "no_reply",
        "donotreply",
        "do-not-reply",
        "mailer-daemon",
    ]

    private static let automatedExactLocalParts: Set<String> = [
        "notifications",
        "notification",
        "newsletter",
        "newsletters",
        "updates",
        "notices",
        "receipts",
        "billing",
        "marketing",
        "digest",
        "deployments",
        "deploy",
        "builds",
        "build",
        "ci",
        "alerts",
        "alert",
        "status",
        "releases",
        "release",
        "bot",
        "automated",
        "devops",
        "monitoring",
    ]

    private static let updateKeywords = [
        "unsubscribe",
        "newsletter",
        "weekly digest",
        "delivery digest",
        "receipt",
        "invoice",
        "order #",
        "order confirmation",
        "shipment",
        "security alert",
        "new sign-in",
        "verification code",
        "notification",
        "promotion",
        "discount",
        "coupon",
        "statement",
        "production deployment",
        "preview deployment",
        "deployment succeeded",
        "deployment failed",
        "deployment ready",
        "deploy succeeded",
        "deploy failed",
        "build succeeded",
        "build failed",
        "pipeline succeeded",
        "pipeline failed",
        "workflow run",
        "faktura",
        "kvittering",
        "nye annonser",
        "has completed processing",
        "is now available to test",
        "app store connect",
        "testflight",
        "confirm signing",
        "sign-in noticed",
        "bekreftelseskode",
        "engangskode",
    ]

    private static func isAutomatedSenderEmail(_ senderEmail: String) -> Bool {
        let localPart = senderEmail.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        guard !localPart.isEmpty else { return false }
        if automatedLocalPartSubstrings.contains(where: { localPart.contains($0) }) {
            return true
        }
        let baseLocalPart = localPart.split(separator: "+", maxSplits: 1).first.map(String.init) ?? localPart
        return automatedExactLocalParts.contains(baseLocalPart)
    }

    static func classify(
        header: MessageHeader,
        signals: PeopleUpdatesHeaderSignals = PeopleUpdatesHeaderSignals(),
        repliedSenderEmails: Set<String> = [],
        senderOverrideStore: InboxSenderCategoryOverrideStore = InboxSenderCategoryOverrideStore()
    ) -> PeopleUpdatesClassificationResult {
        let senderEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let override = senderEmail.isEmpty ? nil : senderOverrideStore.bucket(forSenderEmail: senderEmail)
        return classifyNormalized(
            header: header,
            senderEmail: senderEmail,
            override: override,
            signals: signals,
            repliedSenderEmails: repliedSenderEmails
        )
    }

    /// Batch classification using a pre-snapshotted override dictionary so callers
    /// avoid taking `UserDefaults` locks once per message.
    static func classify(
        header: MessageHeader,
        signals: PeopleUpdatesHeaderSignals = PeopleUpdatesHeaderSignals(),
        repliedSenderEmails: Set<String> = [],
        overridesSnapshot: [String: PeopleUpdatesBucket]
    ) -> PeopleUpdatesClassificationResult {
        let senderEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let override = senderEmail.isEmpty ? nil : overridesSnapshot[senderEmail]
        return classifyNormalized(
            header: header,
            senderEmail: senderEmail,
            override: override,
            signals: signals,
            repliedSenderEmails: repliedSenderEmails
        )
    }

    private static func classifyNormalized(
        header: MessageHeader,
        senderEmail: String,
        override: PeopleUpdatesBucket?,
        signals: PeopleUpdatesHeaderSignals,
        repliedSenderEmails: Set<String>
    ) -> PeopleUpdatesClassificationResult {
        if let override {
            return PeopleUpdatesClassificationResult(
                bucket: override,
                signal: .senderOverride(override)
            )
        }

        // Gmail's own tab wins over heuristics; Primary adds no signal so
        // no-reply and keyword rules still apply to Primary mail.
        if let category = ProviderInboxCategory.category(in: header), category != .personal {
            return PeopleUpdatesClassificationResult(
                bucket: .updates,
                signal: .providerCategory(category.rawValue)
            )
        }

        if signals.hasListUnsubscribe {
            return PeopleUpdatesClassificationResult(
                bucket: .updates,
                signal: .listUnsubscribeHeader
            )
        }

        if signals.isBulkPrecedence {
            return PeopleUpdatesClassificationResult(
                bucket: .updates,
                signal: .bulkPrecedence
            )
        }

        if isAutomatedSenderEmail(senderEmail) {
            return PeopleUpdatesClassificationResult(
                bucket: .updates,
                signal: .automatedSenderAddress
            )
        }

        if !senderEmail.isEmpty, repliedSenderEmails.contains(senderEmail) {
            return PeopleUpdatesClassificationResult(
                bucket: .people,
                signal: .repliedToSender
            )
        }

        let searchableText = [
            header.subject,
            header.snippet,
            header.from.name ?? "",
            senderEmail,
        ]
        .joined(separator: " ")
        .lowercased()

        if let keyword = updateKeywords.first(where: { searchableText.contains($0) }) {
            return PeopleUpdatesClassificationResult(
                bucket: .updates,
                signal: .transactionalOrNewsletterPattern(keyword)
            )
        }

        return PeopleUpdatesClassificationResult(
            bucket: .people,
            signal: .directPerson
        )
    }
}

/// Live tab counts for the People / Updates / All pill bar (#295).
struct PeopleUpdatesCounts: Equatable, Sendable {
    let peopleCount: Int
    let updatesCount: Int
    let allCount: Int

    static func compute(
        headers: [MessageHeader],
        signalsByMessageID: [MessageHeader.ID: PeopleUpdatesHeaderSignals] = [:],
        repliedSenderEmails: Set<String> = [],
        senderOverrideStore: InboxSenderCategoryOverrideStore = InboxSenderCategoryOverrideStore()
    ) -> PeopleUpdatesCounts {
        let overrides = senderOverrideStore.overridesSnapshot()
        var people = 0
        var updates = 0
        for header in headers {
            let bucket = PeopleUpdatesClassifier.classify(
                header: header,
                signals: signalsByMessageID[header.id] ?? PeopleUpdatesHeaderSignals(),
                repliedSenderEmails: repliedSenderEmails,
                overridesSnapshot: overrides
            ).bucket
            switch bucket {
            case .people: people += 1
            case .updates: updates += 1
            }
        }
        return PeopleUpdatesCounts(
            peopleCount: people,
            updatesCount: updates,
            allCount: headers.count
        )
    }
}

/// One collapsed sender bundle in the Updates tab (#295).
struct UpdatesSenderBundle: Identifiable, Equatable, Sendable {
    let id: String
    let senderName: String
    let senderEmail: String
    let sourceID: MailSourceID?
    let headers: [MessageHeader]

    var latestHeader: MessageHeader { headers[0] }
    var unreadCount: Int { headers.filter { !$0.isRead }.count }

    /// "2 new", or nothing when every message is read.
    func newText(locale: Locale = .current) -> String? {
        guard unreadCount > 0 else { return nil }
        return String(
            format: String(localized: "%lld new", bundle: .module, locale: locale),
            locale: locale,
            Int64(unreadCount)
        )
    }

    /// The whole row for VoiceOver: "Linear, 2 messages, 2 new, BREV-42 assigned to you".
    func spokenSummary(locale: Locale = .current) -> String {
        let count = String(
            format: String(localized: "%lld messages", bundle: .module, locale: locale),
            locale: locale,
            Int64(headers.count)
        )
        return [senderName, count, newText(locale: locale), latestHeader.subject]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// Groups Updates messages by normalized sender email, newest bundle first.
enum UpdatesSenderBundler {
    static func bundle(
        _ headers: [MessageHeader],
        sourceID: MailSourceID?,
        effectiveDateOverrides: [MessageHeader.ID: Date] = [:]
    ) -> [UpdatesSenderBundle] {
        var grouped: [String: [MessageHeader]] = [:]
        var orderedKeys: [String] = []

        let sorted = headers.sorted { lhs, rhs in
            let lhsDate = effectiveDateOverrides[lhs.id] ?? lhs.date
            let rhsDate = effectiveDateOverrides[rhs.id] ?? rhs.date
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.id < rhs.id
        }

        for header in sorted {
            let key = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bucketKey = key.isEmpty ? header.id : key
            if grouped[bucketKey] == nil {
                orderedKeys.append(bucketKey)
                grouped[bucketKey] = [header]
            } else {
                grouped[bucketKey, default: []].append(header)
            }
        }

        return orderedKeys.compactMap { key in
            guard let members = grouped[key], let latest = members.first else { return nil }
            let displayName = latest.from.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (displayName?.isEmpty == false ? displayName : nil) ?? latest.from.email
            return UpdatesSenderBundle(
                id: key,
                senderName: resolvedName,
                senderEmail: latest.from.email,
                sourceID: sourceID,
                headers: members
            )
        }
    }

    /// Returns strictly the individual message headers currently rendered as
    /// selectable rows in the Updates tab: single-message bundles and the
    /// children of expanded multi-message bundles (each message appears once,
    /// in exact rendered order, with no nested thread-child duplication) (#295).
    static func selectableHeaders(
        from headers: [MessageHeader],
        sourceID: MailSourceID?,
        expandedBundleIDs: Set<String>,
        effectiveDateOverrides: [MessageHeader.ID: Date] = [:]
    ) -> [MessageHeader] {
        let bundles = bundle(
            headers,
            sourceID: sourceID,
            effectiveDateOverrides: effectiveDateOverrides
        )
        return selectableHeaders(fromBundles: bundles, expandedBundleIDs: expandedBundleIDs)
    }

    static func selectableHeaders(
        fromBundles bundles: [UpdatesSenderBundle],
        expandedBundleIDs: Set<String>
    ) -> [MessageHeader] {
        var result: [MessageHeader] = []
        for entry in bundles where entry.headers.count == 1 || expandedBundleIDs.contains(entry.id) {
            result.append(contentsOf: entry.headers)
        }
        return result
    }

    /// Moves keyboard selection by a relative row delta across flat Updates rows,
    /// clearing any stale inline-child reader expansion preference while leaving
    /// bulk selection intact (#295).
    @MainActor
    static func applyKeyboardSelection(
        delta: Int,
        rows: [MessageHeader],
        navigation: MailNavigationState
    ) {
        guard !rows.isEmpty else { return }
        let target: MessageHeader
        if let currentID = navigation.selectedMessageID,
           let index = rows.firstIndex(where: { $0.id == currentID }) {
            let nextIndex = min(max(0, index + delta), rows.count - 1)
            target = rows[nextIndex]
        } else {
            target = rows[0]
        }
        navigation.readerExpansionSelectionID = nil
        navigation.selectedMessageID = target.id
    }

    /// Moves keyboard selection for paging/home/end commands across flat Updates
    /// rows, clearing any stale inline-child reader expansion preference while
    /// leaving bulk selection intact (#295).
    @MainActor
    static func applyKeyboardSelection(
        command: MessageListKeyCommand,
        rows: [MessageHeader],
        navigation: MailNavigationState
    ) {
        let currentIndex = navigation.selectedMessageID.flatMap { id in
            rows.firstIndex(where: { $0.id == id })
        }
        guard let targetIndex = MessageListKeyboardNavigation.targetIndex(
            for: command,
            current: currentIndex,
            count: rows.count
        ) else { return }
        navigation.readerExpansionSelectionID = nil
        navigation.selectedMessageID = rows[targetIndex].id
    }
}
