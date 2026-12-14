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
import BrevSettings
import Foundation

struct InboxClassificationResult: Equatable, Sendable {
    let category: InboxCategory
    let reason: InboxClassificationReason
}

enum InboxClassificationReason: Equatable, Sendable {
    case manualOverride
    case providerCategory(String)
    case matchedKeyword(String)
    case directMessage
    case fallback
}

final class InboxCategoryOverrideStore: Equatable {
    static let empty = InboxCategoryOverrideStore(defaults: emptyDefaults)

    private static let key = "list.inboxCategoryOverrides"
    private static let emptyDefaults = UserDefaults(suiteName: "InboxCategoryOverrideStore.empty") ?? .standard
    private let defaults: UserDefaults
    /// Keep the decoded override map in memory for the lifetime of a store.
    /// Classification runs once per visible row, so consulting UserDefaults
    /// from `category(for:)` made a mailbox refresh perform one plist lookup
    /// per row.
    private var cachedOverrides: [String: String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cachedOverrides = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    static func == (
        lhs: InboxCategoryOverrideStore,
        rhs: InboxCategoryOverrideStore
    ) -> Bool {
        lhs.defaults === rhs.defaults
    }

    func category(for messageID: SourceMessageID) -> InboxCategory? {
        guard let rawCategory = cachedOverrides[Self.storageKey(for: messageID)] else { return nil }
        return InboxCategory(rawValue: rawCategory)
    }

    func set(_ category: InboxCategory, for messageID: SourceMessageID) {
        cachedOverrides[Self.storageKey(for: messageID)] = category.rawValue
        defaults.set(cachedOverrides, forKey: Self.key)
    }

    func clear(_ messageID: SourceMessageID) {
        cachedOverrides.removeValue(forKey: Self.storageKey(for: messageID))
        defaults.set(cachedOverrides, forKey: Self.key)
    }

    private static func storageKey(for messageID: SourceMessageID) -> String {
        "\(messageID.sourceID.accountID)|\(messageID.sourceID.mailboxID)|\(messageID.messageID)"
    }
}

enum InboxClassificationPolicy {
    static func classification(
        for header: MessageHeader,
        sourceID: MailSourceID?,
        overrideStore: InboxCategoryOverrideStore = InboxCategoryOverrideStore()
    ) -> InboxClassificationResult {
        if let sourceID,
           let override = overrideStore.category(
               for: SourceMessageID(sourceID: sourceID, messageID: header.id)
           ) {
            return InboxClassificationResult(category: override, reason: .manualOverride)
        }

        let provider = ProviderInboxCategory.category(in: header)
        if let provider, provider != .updates, provider != .personal {
            let category: InboxCategory = provider == .promotions ? .promotions : .updates
            return InboxClassificationResult(category: category, reason: .providerCategory(provider.rawValue))
        }

        let searchableText = [
            header.subject,
            header.snippet,
            header.from.name ?? "",
            header.from.email
        ]
        .joined(separator: " ")
        .lowercased()

        let isAutomatedSender = !isLikelyDirectMessage(header)
        let isHumanReply = !isAutomatedSender && Self.isHumanReplySubject(header.subject)

        if !isHumanReply, let keyword = firstMatch(in: searchableText, keywords: transactionKeywords) {
            return InboxClassificationResult(category: .transactions, reason: .matchedKeyword(keyword))
        }
        // Gmail files receipts under Updates because it has no Transactions tab,
        // so its Updates category decides only after the transaction check.
        if provider == .updates {
            return InboxClassificationResult(
                category: .updates,
                reason: .providerCategory(ProviderInboxCategory.updates.rawValue)
            )
        }
        if let keyword = firstMatch(in: searchableText, keywords: promotionKeywords) {
            return InboxClassificationResult(category: .promotions, reason: .matchedKeyword(keyword))
        }
        if !isHumanReply, let keyword = firstMatch(in: searchableText, keywords: updateKeywords) {
            return InboxClassificationResult(category: .updates, reason: .matchedKeyword(keyword))
        }
        if !isAutomatedSender {
            return InboxClassificationResult(category: .primary, reason: .directMessage)
        }
        return InboxClassificationResult(category: .updates, reason: .matchedKeyword("automated-sender"))
    }

    private static let transactionKeywords = [
        "invoice",
        "receipt",
        "order",
        "payment",
        "paid",
        "shipment",
        "delivery",
        "booking",
        "statement",
        "subscription",
        "faktura",
        "kvittering",
        "betaling",
        "ordrebekreftelse",
        "abonnement"
    ]

    private static let promotionKeywords = [
        "unsubscribe",
        "newsletter",
        "offer",
        "sale",
        "discount",
        "deal",
        "coupon",
        "promotion",
        "avmeld",
        "nyhetsbrev",
        "tilbud"
    ]

    private static let updateKeywords = [
        "security alert",
        "notification",
        "update",
        "digest",
        "comment",
        "mentioned",
        "noreply",
        "no-reply",
        "no_reply",
        "donotreply",
        "do-not-reply",
        "production deployment",
        "preview deployment",
        "deployment succeeded",
        "deployment failed",
        "build succeeded",
        "build failed",
        "deployments@",
        "nye annonser",
        "has completed processing",
        "is now available to test",
        "ready to test",
        "app store connect",
        "testflight",
        "verification code",
        "verify your",
        "confirm signing",
        "sign-in noticed",
        "bekreftelseskode",
        "engangskode",
        "battery status",
        "appbackup",
        "database backups"
    ]

    private static func firstMatch(
        in text: String,
        keywords: [String]
    ) -> String? {
        keywords.first { text.contains($0) }
    }

    private static func isHumanReplySubject(_ subject: String) -> Bool {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("re:") || trimmed.hasPrefix("sv:") || trimmed.hasPrefix("aw:")
    }

    private static func isLikelyDirectMessage(_ header: MessageHeader) -> Bool {
        let email = header.from.email.lowercased()
        let localPart = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        let baseLocalPart = localPart.split(separator: "+", maxSplits: 1).first.map(String.init) ?? localPart
        if automatedExactLocalParts.contains(baseLocalPart) {
            return false
        }
        return !email.contains("noreply")
            && !email.contains("no-reply")
            && !email.contains("no_reply")
            && !email.contains("donotreply")
            && !email.contains("do-not-reply")
            && !email.contains("mailer-daemon")
            && !email.contains("newsletter")
            && !email.contains("marketing")
    }

    private static let automatedExactLocalParts: Set<String> = [
        "alerts",
        "alert",
        "notifications",
        "notification",
        "billing",
        "receipts",
        "updates",
        "notices",
        "digest",
        "deployments",
        "builds",
        "bot",
        "automated",
        "monitoring"
    ]
}

enum InboxClassificationVisibilityPolicy {
    static func headers(
        _ headers: [MessageHeader],
        sourceID: MailSourceID?,
        selectedCategory: InboxCategory,
        settings: InboxClassificationSettings,
        overrideStore: InboxCategoryOverrideStore = InboxCategoryOverrideStore()
    ) -> [MessageHeader] {
        guard settings.mode == .categories, selectedCategory != .all else {
            return headers
        }
        return headers.filter { header in
            InboxClassificationPolicy.classification(
                for: header,
                sourceID: sourceID,
                overrideStore: overrideStore
            ).category == selectedCategory
        }
    }

    static func items(
        _ items: [UnifiedInboxItem],
        selectedCategory: InboxCategory,
        settings: InboxClassificationSettings,
        overrideStore: InboxCategoryOverrideStore = InboxCategoryOverrideStore()
    ) -> [UnifiedInboxItem] {
        guard settings.mode == .categories, selectedCategory != .all else {
            return items
        }
        return items.filter { item in
            InboxClassificationPolicy.classification(
                for: item.header,
                sourceID: item.sourceID,
                overrideStore: overrideStore
            ).category == selectedCategory
        }
    }
}
