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

@Suite("MessageEventDraftBuilder")
struct MessageEventDraftBuilderTests {
    private func header(
        subject: String = "Project sync",
        from: Correspondent = Correspondent(name: "Bob", email: "bob@example.org"),
        to: [Correspondent] = [Correspondent(name: nil, email: "team@example.org")],
        cc: [Correspondent] = []
    ) -> MessageHeader {
        MessageHeader(
            id: "INBOX:1",
            threadID: "t1",
            folderID: "INBOX",
            from: from,
            to: to,
            cc: cc,
            subject: subject,
            snippet: "let's sync",
            date: Date(timeIntervalSince1970: 1_000_000)
        )
    }

    @Test("title is the subject, with a fallback when empty")
    func titleFromSubject() {
        let ref = Date(timeIntervalSince1970: 2_000_000)
        let draft = MessageEventDraftBuilder.draft(for: header(), accountID: "a", referenceDate: ref)
        #expect(draft?.title == "Project sync")
        let blank = MessageEventDraftBuilder.draft(for: header(subject: "  "), accountID: "a", referenceDate: ref)
        #expect(blank?.title == "Meeting about email from Bob")
    }

    @Test("the people are the deduplicated sender + recipients")
    func peopleFromSenderAndRecipients() {
        let draft = MessageEventDraftBuilder.draft(
            for: header(
                from: Correspondent(name: "Bob", email: "bob@example.org"),
                to: [Correspondent(name: nil, email: "team@example.org")],
                cc: [Correspondent(name: nil, email: "BOB@example.org")] // dup of from, different case
            ),
            accountID: "a",
            referenceDate: Date(timeIntervalSince1970: 0)
        )
        #expect(draft?.people == ["bob@example.org", "team@example.org"])
    }

    @Test("defaults to a one-hour event starting at the reference date")
    func defaultsToOneHourEvent() {
        let ref = Date(timeIntervalSince1970: 5_000_000)
        let draft = MessageEventDraftBuilder.draft(for: header(), accountID: "a", referenceDate: ref)
        #expect(draft?.startDate == ref)
        #expect(draft?.endDate == ref.addingTimeInterval(3600))
        #expect(draft?.isCreateEnabled == true)
    }

    @Test("the form starts with empty notes and saves the people and the Brev link")
    func savedNotesCarryPeopleAndLink() throws {
        var draft = try #require(
            MessageEventDraftBuilder.draft(for: header(), accountID: "acct-1", referenceDate: Date(timeIntervalSince1970: 0))
        )
        #expect(draft.notes.isEmpty)
        #expect(draft.savedNotes.contains("Attendees: bob@example.org, team@example.org"))
        #expect(draft.savedNotes.contains("From: Bob <bob@example.org>"))
        #expect(draft.savedNotes.contains("brev://message?accountID=acct-1"))
        // Other people can read the meeting, so it does not quote the message.
        #expect(!draft.savedNotes.contains("let's sync"))
        // The title already says the subject, until it is changed.
        #expect(!draft.savedNotes.contains("Subject:"))
        draft.title = "Planning"
        draft.notes = "Bring the plan. "
        #expect(draft.savedNotes.hasPrefix("Bring the plan.\n\nFrom: Bob"))
        #expect(draft.savedNotes.contains("Subject: Project sync"))
    }

    @Test("the form says whose addresses are saved, and counts the rest")
    func peopleNote() {
        let us = Locale(identifier: "en_US")
        #expect(MessageEventSheetPresentation.peopleNote([], locale: us) == nil)
        #expect(MessageEventSheetPresentation.peopleNote(["bob@example.org", "team@example.org"], locale: us)
            == "These addresses are saved too, but nobody is invited: bob@example.org and team@example.org.")
        let many = (1 ... 6).map { "p\($0)@example.org" }
        #expect(MessageEventSheetPresentation.peopleNote(many, locale: us)?.hasSuffix(
            "p1@example.org, p2@example.org, p3@example.org, and 3 more."
        ) == true)
    }

    @Test("calendar draft pre-fills the shared editor fields (#10)")
    func calendarDraftPreFillsSharedEditor() throws {
        let ref = Date(timeIntervalSince1970: 2_000_000)
        let draft = try #require(
            MessageEventDraftBuilder.calendarDraft(
                for: header(),
                accountID: "acct-1",
                referenceDate: ref
            )
        )
        #expect(draft.summary == "Project sync")
        #expect(draft.start == ref)
        #expect(draft.end == ref.addingTimeInterval(3600))
        #expect(draft.attendeeEmails == ["bob@example.org", "team@example.org"])
        #expect(draft.notes.contains("brev://message?accountID=acct-1"))
        // They are attendees of the event, so the notes don't repeat them.
        #expect(!draft.notes.contains("team@example.org"))
        #expect(draft.isEditing == false)
        #expect(draft.isValid)
        #expect(draft.targetCollectionID == nil)
    }

    @Test("calendar draft honors a custom duration")
    func calendarDraftHonorsCustomDuration() throws {
        let ref = Date(timeIntervalSince1970: 2_000_000)
        let draft = try #require(
            MessageEventDraftBuilder.calendarDraft(
                for: header(),
                accountID: "a",
                referenceDate: ref,
                defaultDuration: 1800
            )
        )
        #expect(draft.end == ref.addingTimeInterval(1800))
    }
}
