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
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

/// What the cards say before something the AI proposed is saved or done.
@Suite("Ask Brev approval cards")
struct MailboxAgentCardTextTests {
    @Test("a long draft gets the button that shows all of it")
    func longDraftsCanBeShownWhole() {
        #expect(!MailboxAgentDraftReviewCard.needsShowAll("Thanks, see you on Friday."))
        #expect(!MailboxAgentDraftReviewCard.needsShowAll(Array(repeating: "Line", count: 8).joined(separator: "\n")))
        #expect(MailboxAgentDraftReviewCard.needsShowAll(Array(repeating: "Line", count: 9).joined(separator: "\n")))
        #expect(MailboxAgentDraftReviewCard.needsShowAll(String(repeating: "word ", count: 80)))
    }

    @Test("a clean-up names its folders, the largest first")
    func cleanUpNamesItsFolders() {
        #expect(MailboxAgentCleanupReviewCard.folderSummary(["Archive": 4, "Inbox": 8]) == "Inbox (8), Archive (4)")
        #expect(MailboxAgentCleanupReviewCard.folderSummary(["Inbox": 8]) == "Inbox")
        #expect(MailboxAgentCleanupReviewCard.folderSummary([:]) == nil)
    }

    @Test("a proposed rule shows the folder's name instead of its ID")
    func rulesNameTheirFolder() throws {
        let proposal = try MailboxAutomationProposalBuilder.buildRuleProposal(
            name: "Receipts",
            subjectContains: "receipt",
            actions: [.moveToFolder(id: "folder-17"), .markRead]
        )

        #expect(proposal.actionLabels { $0 == "folder-17" ? "Receipts" : nil }.first == "Move to Receipts")
        // An unknown folder is still shown rather than left out.
        #expect(proposal.actionLabels { _ in nil }.first == "Move to folder-17")
        #expect(proposal.actionLabels { _ in nil }.count == 2)
    }

    @Test("a proposed Smart View says everything it looks for")
    func smartViewsSayWhatTheyLookFor() {
        let query = SmartMailbox.SavedQuery(
            text: "invoice", from: "billing@example.com", hasAttachment: true, isUnread: false, isStarred: true
        )
        let proposal = MailboxSmartMailboxProposal(
            mailbox: SmartMailbox(id: "invoices", name: "Invoices", query: query, isEnabled: true),
            humanSummary: "",
            matchingCachedCount: 3
        )

        #expect(proposal.conditionLabels == [
            "Contains “invoice”", "Sender contains “billing@example.com”", "Has attachment", "Is read", "Is flagged"
        ])
    }
}
