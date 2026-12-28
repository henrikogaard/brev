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
import Foundation
import Testing

@Suite("Message task payload")
struct MessageTaskPayloadTests {
    @Test("deep links round-trip through Brev message routing")
    func deepLinksRoundTripThroughBrevMessageRouting() throws {
        let header = makeHeader()
        let link = try #require(MessageTaskDeepLinkBuilder.url(
            for: header,
            accountID: "account-1"
        ))

        #expect(link.absoluteString.contains("brev://message?"))
        #expect(NotificationRoutingPolicy.route(from: link) == NotificationMailRoute(
            accountID: "account-1",
            folderID: "inbox",
            messageID: "message-1"
        ))
    }

    @Test("Copied links preserve mailbox scope without copying mail content")
    func copyMessageLink() throws {
        let source = MailSourceID(accountID: "a&b", mailboxID: "work / #1")
        let url = try #require(MessageTaskDeepLinkBuilder.url(for: makeHeader(), accountID: source.accountID, sourceID: source))
        let route = try #require(NotificationRoutingPolicy.route(from: url))
        #expect(route.sourceID == source)
        #expect(route.messageID == "message-1")
        #expect(!url.absoluteString.contains("Alex"))
        #expect(!url.absoluteString.contains("Review"))
        #expect(MessageTaskDeepLinkBuilder.url(for: makeHeader(), accountID: "other", sourceID: source) == nil)
    }

    @Test("a task keeps the subject, the sender, the link and an optional due date")
    func defaultTaskDraftIncludesMailContext() throws {
        let header = makeHeader()
        let dueDate = Date(timeIntervalSince1970: 1_780_222_400)
        let draft = try #require(MessageTaskDraftBuilder.draft(
            for: header,
            accountID: "account-1",
            dueDate: dueDate
        ))

        #expect(draft.title == "Review launch checklist")
        // The form shows the message as one row and leaves the notes to the person.
        #expect(draft.notes.isEmpty)
        #expect(draft.source.sender == "Alex <alex@example.com>")
        #expect(draft.source.subject == "Review launch checklist")
        #expect(draft.savedNotes.contains("From: Alex <alex@example.com>"))
        // People see a date they can read.
        #expect(draft.savedNotes.contains(header.date.formatted(date: .abbreviated, time: .shortened)))
        #expect(!draft.savedNotes.contains("2026-05-28T"))
        #expect(draft.savedNotes.contains("\n\nPlease review before Friday.\n\n"))
        #expect(draft.savedNotes.contains("brev://message?"))
        #expect(MessageTaskSharePayload.text(for: draft).contains("brev://message?"))
        #expect(draft.dueDate == dueDate)
        #expect(draft.target == .appleReminders)
        #expect(draft.isCreateEnabled)
    }

    @Test("blank subjects and edited drafts stay user editable before creation")
    func blankSubjectsAndEditedDraftsStayUserEditable() throws {
        let header = makeHeader(subject: "   ")
        var draft = try #require(MessageTaskDraftBuilder.draft(
            for: header,
            accountID: "account-1"
        ))

        #expect(draft.title == "Email from Alex")

        draft.title = "Follow up with Alex"
        draft.notes = "Edited notes"
        draft.dueDate = Date(timeIntervalSince1970: 1_780_308_800)

        #expect(draft.title == "Follow up with Alex")
        #expect(draft.notes == "Edited notes")
        #expect(draft.savedNotes.hasPrefix("Edited notes\n\nFrom: Alex"))
        #expect(draft.dueDate == Date(timeIntervalSince1970: 1_780_308_800))
        #expect(draft.isCreateEnabled)

        draft.title = " "
        #expect(!draft.isCreateEnabled)
    }

    @Test("creation targets are local, system share, or a writable PIM list")
    func creationTargetsAreLocalOrSystemOnly() {
        let targets = MessageTaskTarget.all(providerTargets: [])
        #expect(targets == [.appleReminders, .systemShare])
        // Third-party task services stay out — only PIM lists join.
        #expect(!targets.map(\.id).contains("todoist"))
        #expect(!targets.map(\.id).contains("asana"))
    }

    private func makeHeader(
        subject: String = "Review launch checklist"
    ) -> MessageHeader {
        MessageHeader(
            id: "message-1",
            threadID: "thread-1",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.com"),
            subject: subject,
            snippet: "Please review before Friday.",
            date: Date(timeIntervalSince1970: 1_779_960_600),
            isRead: true
        )
    }
}
