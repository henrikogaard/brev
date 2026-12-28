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

/// Grouping of the messages under an answer (#294).
enum AssistantCardSectionKind: String, CaseIterable, Identifiable, Sendable {
    case needsYou
    case worthALook
    case updatesAndNewsletters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .needsYou: String(localized: "Needs you", bundle: .module)
        case .worthALook: String(localized: "Worth a look", bundle: .module)
        case .updatesAndNewsletters: String(localized: "Updates & newsletters", bundle: .module)
        }
    }
}

/// A message an answer comes from (#294, ADR-0047).
/// Every one traces back to a `MailboxChatCitation` from the local search.
struct AssistantConversationCard: Identifiable, Equatable, Sendable {
    let messageID: MessageHeader.ID
    let folderID: Folder.ID
    let sourceID: MailSourceID?
    let senderName: String
    let senderEmail: String
    let subject: String
    let snippet: String
    let date: Date
    let section: AssistantCardSectionKind
    let citation: MailboxChatCitation

    var id: String {
        "\(sourceID?.accountID ?? "_")|\(sourceID?.mailboxID ?? "_")|\(folderID)|\(messageID)"
    }
}

/// A group of conversation cards sharing a section heading.
struct AssistantAnswerSection: Identifiable, Equatable, Sendable {
    let kind: AssistantCardSectionKind
    let cards: [AssistantConversationCard]

    var id: String { kind.id }
}

/// What the buttons under an answer do with its messages (#294).
enum AssistantAnswerActionChip: Identifiable, Equatable, Sendable {
    case reply(senderName: String, card: AssistantConversationCard)
    case archiveUpdates(count: Int, cards: [AssistantConversationCard])

    var id: String {
        switch self {
        case .reply(_, let card): "reply:\(card.id)"
        case .archiveUpdates(let count, _): "archive-updates:\(count)"
        }
    }

    var title: String {
        switch self {
        case .reply(let senderName, _):
            String(format: String(localized: "Reply to %@…", bundle: .module), senderName)
        case .archiveUpdates(let count, _):
            MessageCommandPresentation.archiveTitle(count: count)
        }
    }
}

/// The messages under an answer, grouped, and what can be done with them (#294).
struct AssistantAnswerPresentation: Equatable, Sendable {
    let sections: [AssistantAnswerSection]
    let actionChips: [AssistantAnswerActionChip]

    /// One group says nothing a heading could add to.
    var showsHeadings: Bool { sections.count > 1 }
}

/// Pure local builder that turns grounded `MailboxChatCitation`s into structured
/// answer cards without inventing any messages (#294, ADR-0047).
enum AssistantAnswerCardsBuilder {
    static func build(citations: [MailboxChatCitation]) -> AssistantAnswerPresentation {
        var needsYou: [AssistantConversationCard] = []
        var worthALook: [AssistantConversationCard] = []
        var updates: [AssistantConversationCard] = []

        for citation in citations {
            let senderEmail = citation.senderEmail ?? ""
            let senderName = (citation.senderName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? (citation.senderName ?? senderEmail)
                : (senderEmail.isEmpty ? citation.subject : senderEmail)

            let syntheticHeader = MessageHeader(
                id: citation.id,
                threadID: citation.id,
                folderID: citation.folderID,
                from: Correspondent(name: citation.senderName, email: senderEmail),
                subject: citation.subject,
                snippet: citation.snippet ?? "",
                date: citation.date,
                isRead: citation.isRead,
                isFlagged: citation.isFlagged,
                isAnswered: citation.isAnswered
            )
            let category = InboxClassificationPolicy.classification(
                for: syntheticHeader,
                sourceID: citation.sourceID,
                overrideStore: .empty
            ).category

            let section: AssistantCardSectionKind = if category != .primary {
                .updatesAndNewsletters
            } else if citation.isFlagged || (!citation.isRead && !citation.isAnswered) {
                .needsYou
            } else {
                .worthALook
            }

            let card = AssistantConversationCard(
                messageID: citation.id,
                folderID: citation.folderID,
                sourceID: citation.sourceID,
                senderName: senderName,
                senderEmail: senderEmail,
                subject: citation.subject,
                snippet: citation.snippet ?? "",
                date: citation.date,
                section: section,
                citation: citation
            )

            switch section {
            case .needsYou: needsYou.append(card)
            case .worthALook: worthALook.append(card)
            case .updatesAndNewsletters: updates.append(card)
            }
        }

        var sections: [AssistantAnswerSection] = []
        if !needsYou.isEmpty {
            sections.append(AssistantAnswerSection(kind: .needsYou, cards: needsYou))
        }
        if !worthALook.isEmpty {
            sections.append(AssistantAnswerSection(kind: .worthALook, cards: worthALook))
        }
        if !updates.isEmpty {
            sections.append(AssistantAnswerSection(kind: .updatesAndNewsletters, cards: updates))
        }

        var actionChips: [AssistantAnswerActionChip] = []
        if let topNeed = needsYou.first {
            actionChips.append(.reply(senderName: topNeed.senderName, card: topNeed))
        }
        if !updates.isEmpty {
            actionChips.append(.archiveUpdates(count: updates.count, cards: updates))
        }

        return AssistantAnswerPresentation(sections: sections, actionChips: actionChips)
    }
}
