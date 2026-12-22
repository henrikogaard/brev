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

@Suite("Notification inline reply")
struct NotificationInlineReplyTests {
    @Test("builds a threaded reply draft through the compose policy")
    func buildsThreadedReplyDraft() throws {
        let draft = try #require(NotificationInlineReplyComposer.draft(
            id: "draft-1",
            userText: "  Thanks <Henrik> & see you soon.  ",
            header: Self.header,
            accountEmail: "henrik@example.org",
            signatureBody: "Regards,\nHenrik",
            securityMode: .signAndEncrypt
        ))

        #expect(draft.id == "draft-1")
        #expect(draft.to.map(\.email) == ["maja@example.org"])
        #expect(draft.subject == "Re: Standup notes")
        #expect(draft.htmlBody.contains("Thanks &lt;Henrik&gt; &amp; see you soon."))
        #expect(draft.htmlBody.contains("<div class=\"signature\">Regards,<br>Henrik</div>"))
        #expect(draft.inReplyToMessageID == "message-1@example.org")
        #expect(draft.securityMode == .signAndEncrypt)
    }

    @Test("rejects blank replies and replies without a recipient")
    func rejectsUnsuitableReplies() {
        #expect(NotificationInlineReplyComposer.draft(
            id: "draft-1",
            userText: "  \n ",
            header: Self.header,
            accountEmail: "henrik@example.org",
            signatureBody: nil,
            securityMode: .none
        ) == nil)

        let messageFromSelf = MessageHeader(
            id: "msg-self",
            threadID: "thread-self",
            folderID: "inbox",
            from: .init(name: "Henrik", email: "henrik@example.org"),
            subject: "Note to self",
            snippet: "",
            date: Date(timeIntervalSince1970: 0)
        )
        #expect(NotificationInlineReplyComposer.draft(
            id: "draft-2",
            userText: "Reply",
            header: messageFromSelf,
            accountEmail: "henrik@example.org",
            signatureBody: nil,
            securityMode: .none
        ) == nil)
    }

    @Test("saves before sending and sends the persisted draft")
    func savesBeforeSending() async {
        let recorder = PipelineRecorder()
        let draft = Draft(id: "draft-1", subject: "Subject", htmlBody: "Reply")
        let boundBackendID = "account-original"

        let outcome = await NotificationInlineReplyPipeline.deliver(
            draft: draft, accountID: boundBackendID,
            save: { draft in
                await recorder.record("save:\(boundBackendID):\(draft.id)")
                await recorder.record("navigation:account-after-navigation")
                var saved = draft
                saved.remoteID = "remote-1"
                return saved
            },
            send: { draft in
                await recorder.record("send:\(boundBackendID):\(draft.remoteID ?? "nil")")
                return SendResult()
            }
        )

        #expect(outcome == .sent)
        #expect(await recorder.events == [
            "save:account-original:draft-1",
            "navigation:account-after-navigation",
            "send:account-original:remote-1",
        ])
    }

    @Test("only an immediate inline reply marks its recipients as written to in the sending account")
    @MainActor
    func inlineReplyHistory() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentRecipientStore(defaults: defaults)
        let draft = Draft(id: "d", to: [.init(email: "friend@example.org")])
        for result in [SendResult(warnings: [.queuedForRetry]), SendResult(scheduledFor: .now), SendResult()] {
            _ = await NotificationInlineReplyPipeline.deliver(draft: draft, accountID: "sending", store: store,
                                                              save: { $0 }, send: { _ in result })
            #expect(store.writtenAddresses(accountID: "sending").isEmpty == (result != SendResult()))
            #expect(store.writtenAddresses(accountID: "other").isEmpty)
        }
        #expect(store.writtenAddresses(accountID: "sending") == ["friend@example.org"])
    }

    @Test("reports whether a failed reply was preserved as a draft")
    func distinguishesSaveAndSendFailures() async {
        let draft = Draft(id: "draft-1")

        let saveFailure = await NotificationInlineReplyPipeline.deliver(
            draft: draft, accountID: "account",
            save: { _ in throw TestFailure() },
            send: { _ in Issue.record("send must not run after save fails"); throw TestFailure() }
        )
        #expect(saveFailure == .failed(draftWasSaved: false))

        let sendFailure = await NotificationInlineReplyPipeline.deliver(
            draft: draft, accountID: "account",
            save: { $0 },
            send: { _ in throw TestFailure() }
        )
        #expect(sendFailure == .failed(draftWasSaved: true))
    }

    @Test("a failed reply passes on the account's own explanation")
    func passesOnTheAccountsExplanation() async {
        let checkSent = "The message was not sent. Check Sent, then send it again if it is not there."
        let explained: [(any Error, String)] = [
            (MailBackendError.backendSpecific(message: checkSent), checkSent),
            (MailBackendError.authenticationRequired, "Sign in again to continue."),
            (MailBackendError.quotaExceeded, "Mailbox quota exceeded."),
            (
                ExplainedFailure(errorDescription: "It may have been delivered. Check Sent."),
                "It may have been delivered. Check Sent."
            ),
        ]
        for (error, reason) in explained {
            let sendFailure = await outcome(failingSaveWith: nil, sendWith: error)
            #expect(sendFailure == .failed(draftWasSaved: true, reason: reason))
            #expect(sendFailure.quickReplyFailureMessage == reason + "\nYour reply was saved as a draft.")
            let saveFailure = await outcome(failingSaveWith: error, sendWith: TestFailure())
            #expect(saveFailure == .failed(draftWasSaved: false, reason: reason))
            #expect(saveFailure.quickReplyFailureMessage == reason)
        }
    }

    @Test("a failure without a useful explanation keeps the general text")
    func keepsTheGeneralText() async {
        let unexplained: [any Error] = [
            TestFailure(), URLError(.notConnectedToInternet), MailBackendError.network(underlying: "-1009"),
            MailBackendError.notConnected, MailBackendError.notFound(id: "AAMkAD"),
        ]
        for error in unexplained {
            let sendFailure = await outcome(failingSaveWith: nil, sendWith: error)
            #expect(sendFailure == .failed(draftWasSaved: true))
            #expect(sendFailure.quickReplyFailureMessage == "Couldn't send. Your reply was saved as a draft.")
            let saveFailure = await outcome(failingSaveWith: error, sendWith: error)
            #expect(saveFailure == .failed(draftWasSaved: false))
            #expect(saveFailure.quickReplyFailureMessage == nil)
        }
        #expect(NotificationInlineReplyOutcome.sent.quickReplyFailureMessage == nil)
    }

    private func outcome(
        failingSaveWith saveError: (any Error)?, sendWith sendError: any Error
    ) async -> NotificationInlineReplyOutcome {
        await NotificationInlineReplyPipeline.deliver(
            draft: Draft(id: "draft-1"), accountID: "account",
            save: { draft in
                if let saveError { throw saveError }
                return draft
            },
            send: { _ in throw sendError }
        )
    }

    @Test("a failure notification shows the account's explanation and does not claim that nothing was sent")
    func failurePayloadShowsTheReason() {
        let route = NotificationMailRoute(
            accountID: "acct-1", folderID: "inbox", messageID: "msg-1",
            sourceID: MailSourceID(accountID: "acct-1", mailboxID: "mailbox-1")
        )
        let reason = "The message may have been delivered. Check Sent before trying again."
        let saved = NotificationReplyFailurePolicy.payload(route: route, draftWasSaved: true, reason: reason)
        #expect(saved.title == "Check your reply")
        #expect(saved.body == reason + "\nYour reply was saved as a draft.")
        #expect(NotificationRoutingPolicy.route(from: saved.userInfo) == route)
        let unsaved = NotificationReplyFailurePolicy.payload(route: route, draftWasSaved: false, reason: reason)
        #expect(unsaved.body == reason)
    }

    @Test("failure payload reopens the exact message without exposing reply content")
    func failurePayloadIsRoutableAndPrivate() {
        let route = NotificationMailRoute(
            accountID: "acct-1",
            folderID: "inbox",
            messageID: "msg-1",
            sourceID: MailSourceID(accountID: "acct-1", mailboxID: "mailbox-1")
        )

        let saved = NotificationReplyFailurePolicy.payload(
            route: route,
            draftWasSaved: true
        )
        #expect(saved.title == "Reply not sent")
        #expect(saved.body == "Your reply is saved in Drafts. Open Brev to try again.")
        #expect(NotificationRoutingPolicy.route(from: saved.userInfo) == route)
        #expect(saved.userInfo.keys.sorted() == [
            "accountID",
            "folderID",
            "messageID",
            "sourceAccountID",
            "sourceMailboxID",
        ])

        let unsaved = NotificationReplyFailurePolicy.payload(
            route: route,
            draftWasSaved: false
        )
        #expect(unsaved.body == "Open Brev to review the message and try again.")
    }

    private static let header = MessageHeader(
        id: "msg-1",
        threadID: "thread-1",
        folderID: "inbox",
        from: .init(name: "Maja Holm", email: "maja@example.org"),
        subject: "Standup notes",
        snippet: "Can we pull the UI polish task?",
        date: Date(timeIntervalSince1970: 0),
        messageID: "message-1@example.org"
    )
}

private actor PipelineRecorder {
    private(set) var events: [String] = []

    func record(_ event: String) {
        events.append(event)
    }
}

private struct TestFailure: Error {}

private struct ExplainedFailure: LocalizedError {
    let errorDescription: String?
}
