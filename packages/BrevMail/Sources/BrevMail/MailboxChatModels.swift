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

enum MailboxChatScope: Equatable, Sendable {
    case thread(id: String)
    case sender(email: String)
    case folder
    case account
}

/// A question keeps its scroll anchor across windows, even if another question
/// has identical text. Archives and content comparisons use only the text.
struct MailboxChatQuestion: Codable, Equatable, Sendable {
    let text: String
    let id: UUID

    init(_ text: String, id: UUID = UUID()) {
        self.text = text
        self.id = id
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }
}

enum MailboxChatTurnKind: Equatable, Sendable {
    case question(MailboxChatQuestion)
    case streaming(text: String, status: String?, providerLabel: String)
    case answer(text: String, citations: [MailboxChatCitation], providerLabel: String)
    case actionReview(MailboxActionAgentPlan, providerLabel: String)
    case cleanupReview(MailboxToolCleanupPlan, providerLabel: String)
    case memoryReview(MailboxAgentMemoryProposal, providerLabel: String)
    case memorySaved(AgentMemoryEntry, receiptID: UUID?, providerLabel: String)
    case draftReview(MailboxAgentDraftProposal, providerLabel: String)
    case ruleReview(MailboxRuleProposal, providerLabel: String)
    case smartMailboxReview(MailboxSmartMailboxProposal, providerLabel: String)
    case commitmentReminders([ExtractedCommitment], providerLabel: String)
    case receiptFilingReview(ReceiptFilingProposal, accountID: String, providerLabel: String)
    case clarification(text: String, providerLabel: String)
    case error(text: String, providerLabel: String)

    static func user(_ text: String) -> Self {
        .question(MailboxChatQuestion(text))
    }
}

struct MailboxChatCitation: Equatable, Identifiable, Sendable {
    var id: String
    var folderID: String
    var sourceID: MailSourceID?
    var subject: String
    var date: Date
    var senderName: String?
    var senderEmail: String?
    var snippet: String?
    var isRead: Bool
    var isFlagged: Bool
    var isAnswered: Bool

    /// Source-qualified identity for SwiftUI lists so distinct accounts sharing a message ID never collide.
    var presentationID: String {
        "\(sourceID?.accountID ?? "")|\(sourceID?.mailboxID ?? "")|\(id)"
    }

    init(
        id: String,
        folderID: String,
        sourceID: MailSourceID?,
        subject: String,
        date: Date,
        senderName: String? = nil,
        senderEmail: String? = nil,
        snippet: String? = nil,
        isRead: Bool = false,
        isFlagged: Bool = false,
        isAnswered: Bool = false
    ) {
        self.id = id
        self.folderID = folderID
        self.sourceID = sourceID
        self.subject = subject
        self.date = date
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.snippet = snippet
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.isAnswered = isAnswered
    }

    var recentItem: SenderContextRecentItem {
        SenderContextRecentItem(
            id: id,
            folderID: folderID,
            subject: subject,
            date: date,
            folderName: nil,
            sourceID: sourceID
        )
    }
}

enum MailboxChatRoute: Equatable, Sendable {
    case answer
    case action
}

enum MailboxChatIntentRouter {
    static func classify(_ userText: String) -> MailboxChatRoute {
        let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .answer
        }

        let planner = MailboxActionAgentPlanner()
        let planningResult = planner.plan(
            request: trimmed,
            headers: [],
            folders: [],
            focusedFolder: nil
        )

        switch planningResult {
        case .clarificationRequired(.unsupportedRequest):
            return matchesActionVerb(in: trimmed) ? .action : .answer
        case .planned, .clarificationRequired:
            return .action
        }
    }

    private static func matchesActionVerb(in request: String) -> Bool {
        let lowercased = request.lowercased()
        if lowercased.contains("delete")
            || lowercased.contains("remove")
            || lowercased.contains("trash") {
            return true
        }
        if lowercased.contains("move") {
            return true
        }
        if lowercased.contains("archive") {
            return true
        }
        if lowercased.contains("mark"), lowercased.contains("unread") {
            return true
        }
        if lowercased.contains("mark"), lowercased.contains("read") {
            return true
        }
        if lowercased.contains("unflag") {
            return true
        }
        if lowercased.contains("flag") {
            return true
        }
        return false
    }
}
