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

/// Text typed in the reader's quick-reply bar is saved as a draft when the
/// main window closes or Brev quits.
@MainActor
@Suite("ReaderReplyDraft teardown")
struct ReaderReplyDraftTeardownTests {
    private let policy = MailRootQuickReplyPolicy(
        sections: [], owner: nil, defaultSourceID: nil, accountEmail: "henrik@example.org"
    )

    @Test("typed replies are handed out once, blank ones never")
    func typedRepliesAreHandedOutOnce() throws {
        let draft = ReaderReplyDraft()
        let first = try #require(policy.reply(to: Self.header(id: "a")))
        let second = try #require(policy.reply(to: Self.header(id: "b")))
        draft.binding(to: first, isConversation: false, accountID: "acct").wrappedValue = "Hello there"
        draft.binding(to: second, isConversation: false, accountID: "acct").wrappedValue = "   \n"

        var ids = ["draft-1"]
        let saved = draft.takeRepliesForTeardown { ids.removeFirst() }
        #expect(saved.count == 1)
        #expect(saved.first?.text == "Hello there")
        #expect(saved.first?.target.header.id == "a")
        #expect(saved.first?.accountID == "acct")
        #expect(saved.first?.draftID == "draft-1")
        #expect(saved.first?.remoteID == nil)
        #expect(draft.takeRepliesForTeardown { "unused" }.isEmpty)
    }

    @Test("a reply being sent is left to its send")
    func deliveringReplyIsSkipped() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        draft.binding(to: reply, isConversation: false, accountID: "acct").wrappedValue = "Sending now"
        #expect(draft.beginDelivery(of: reply.draftID))
        #expect(draft.isDelivering)
        #expect(draft.takeRepliesForTeardown { "new" }.isEmpty)
    }

    @Test("a reply already saved by a failed send updates that draft only when changed")
    func failedSendDraftIsReused() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        let text = draft.binding(to: reply, isConversation: false, accountID: "acct")
        text.wrappedValue = "First"
        draft.recordSavedDraft(id: "saved-1", remoteID: "Drafts:1", text: "First", for: reply.draftID)
        #expect(draft.takeRepliesForTeardown { "new" }.isEmpty)

        let other = ReaderReplyDraft()
        let changed = other.binding(to: reply, isConversation: false, accountID: "acct")
        changed.wrappedValue = "First"
        other.recordSavedDraft(id: "saved-1", remoteID: "Drafts:1", text: "First", for: reply.draftID)
        changed.wrappedValue = "First, then more"
        let saved = other.takeRepliesForTeardown { "new" }
        #expect(saved.map(\.draftID) == ["saved-1"])
        // The server copy must be replaced, not joined by a second draft.
        #expect(saved.map(\.remoteID) == ["Drafts:1"])
        #expect(saved.map(\.text) == ["First, then more"])
    }

    @Test("a resend after a failed send replaces the draft that send saved")
    func resendReusesFailedSendDraft() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))

        let fresh = draft.draftIdentityForSend(of: reply.draftID) { "new-1" }
        #expect(fresh.id == "new-1")
        #expect(fresh.remoteID == nil)

        draft.recordSavedDraft(id: "saved-1", remoteID: "Drafts:1", text: "First", for: reply.draftID)
        let retry = draft.draftIdentityForSend(of: reply.draftID) { "new-2" }
        // The retry's save replaces the failed send's draft, and the
        // successful send then removes it, so nothing is left in Drafts.
        #expect(retry.id == "saved-1")
        #expect(retry.remoteID == "Drafts:1")

        draft.forgetSavedDraft(for: reply.draftID)
        #expect(draft.draftIdentityForSend(of: reply.draftID) { "new-3" }.id == "new-3")
    }

    @Test("an undo-send countdown cannot send once the window is torn down")
    func teardownBlocksLaterDelivery() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        draft.binding(to: reply, isConversation: false, accountID: "acct").wrappedValue = "Counting down"
        let saved = draft.takeRepliesForTeardown { "draft-1" }
        #expect(saved.map(\.text) == ["Counting down"])
        #expect(!draft.beginDelivery(of: reply.draftID))
        #expect(!draft.isDelivering)
    }

    private static func header(id: String) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            to: [Correspondent(email: "henrik@example.org")],
            subject: "Subject",
            snippet: "Snippet",
            date: Date(timeIntervalSince1970: 1),
            messageID: "\(id)@example.org"
        )
    }
}
