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

#if os(macOS)
import AppKit
import SwiftUI
#endif
import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("ThreadMessageBodyPresentation")
struct ThreadMessageBodyPresentationTests {
    #if os(macOS)
    private actor BodyRequests {
        private(set) var calls: [SourceMessageID] = []

        func load(_ messageID: String, sourceID: MailSourceID) throws -> MessageBody {
            calls.append(SourceMessageID(sourceID: sourceID, messageID: messageID))
            if calls.count == 1 { throw URLError(.timedOut) }
            return MessageBody(messageID: messageID, plainText: "Recovered thread body")
        }
    }

    @Test("An expanded card shows the message while a calendar attachment is still downloading")
    @MainActor
    func textBeforeInvite() async throws {
        let header = try #require(MockBackend.previewMessages["inbox"]?.first)
        let sourceID = MailSourceID(accountID: BrevAccount.preview.id, mailboxID: "second")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        actor Download {
            private(set) var started = false
            func start() { started = true }
        }
        let downloadStarted = Download()
        let backend = BoundedHeaderTrackingBackend(account: .preview, headersByFolderID: [:], scopedAttachment: { _ in
            await downloadStarted.start()
            for await _ in gate.stream {}
            return Data()
        }) { id, _ in
            MessageBody(messageID: id, plainText: "Meet in the library", attachments: [
                BrevBackend.Attachment(
                    id: "event",
                    name: "event.ics",
                    mimeType: "text/calendar",
                    sizeBytes: 128,
                    resource: "event"
                )
            ])
        }
        let card = ThreadMessageCard(
            header: header, isExpanded: true, backend: backend, sourceID: sourceID, showsAvatar: false, onToggle: {}
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: card.frame(width: 420, height: 480)))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(15)
        while await !downloadStarted.started, ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(await downloadStarted.started)
        _ = try await MailHostedControl.element(in: window, containing: "Meet in the library")
    }

    @Test("Retry in an expanded message reloads the same mailbox and message after timeout")
    @MainActor
    func retryAfterTimeout() async throws {
        let header = try #require(MockBackend.previewMessages["inbox"]?.first)
        let sourceID = MailSourceID(accountID: BrevAccount.preview.id, mailboxID: "second")
        let requests = BodyRequests()
        let backend = BoundedHeaderTrackingBackend(account: .preview, headersByFolderID: [:], scopedBody: {
            try await requests.load($0, sourceID: $1)
        })
        var loadedMessageID: MessageHeader.ID?
        let card = ThreadMessageCard(
            header: header, isExpanded: true, backend: backend, sourceID: sourceID, showsAvatar: false,
            onBodyLoaded: { id, _ in loadedMessageID = id },
            onToggle: { Issue.record("Retry must leave the message expanded") }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: card.frame(width: 360, height: 360)))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }

        // Mounting and pressing Retry both schedule a SwiftUI task. Give each
        // load its own time to run before starting the accessibility lookup.
        func waitForLoad(until ready: @MainActor () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                if await ready() { return }
                window.layoutIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        try await waitForLoad { await requests.calls.count > 0 }
        try #require(await requests.calls.count == 1)
        let title = try #require(MessageDetailPresentation.bodyLoadErrorStatus("").actionTitle)
        let retry = try await MailHostedControl.element(in: window, containing: title, role: .button)
        try #require(retry.press())
        try await waitForLoad { loadedMessageID != nil }
        try #require(loadedMessageID == header.id)
        _ = try await MailHostedControl.element(in: window, containing: "Recovered thread body")
        let expected = SourceMessageID(sourceID: sourceID, messageID: header.id)
        let calls = await requests.calls
        #expect(calls == [expected, expected])
    }
    #endif

    @Test("body presentation waits only until text is ready, including during attachment loading")
    func bodyDuringAttachmentLoad() {
        func presentation(_ body: RenderedBody?) -> ThreadMessageBodyPresentation {
            ThreadMessageBodyPresentation.resolve(.init(
                isLoading: true, errorMessage: nil, renderedBody: body, useRichRenderer: false,
                allowRemoteContent: false, showRemoteContent: false
            ))
        }
        #expect(presentation(nil) == .loading)
        #expect(presentation(RenderedBody(html: nil, plainText: "Hello", attachments: [])) == .plainText("Hello"))
        #expect(presentation(RenderedBody(html: "<p>Hello</p>", plainText: nil, attachments: []))
            == .attributedHTML("<p>Hello</p>"))
    }

    @Test("HTML import fallback preserves the provided plain-text paragraphs")
    func importFallbackPreservesPlainText() {
        let plain = "Hello team,\n\nThe launch is ready."
        #expect(ThreadMessageBodyPresentation.htmlFallback(
            "<p>Hello team,</p><p>The launch is ready.</p>", plainText: plain
        ) == plain)
        #expect(ThreadMessageBodyPresentation.htmlFallback("<p>Hello</p>", plainText: "") == "Hello")
    }

    @Test("plain text bodies keep the existing text presentation")
    func plainTextBodiesKeepTextPresentation() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: nil, plainText: "Plain body", attachments: []),
                useRichRenderer: false,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .plainText("Plain body"))
    }

    @Test("rich renderer owns HTML and blocks remote content by default")
    func richRendererOwnsHTMLAndBlocksRemoteContentByDefault() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(
                    html: #"<p>Hello</p><img src="https://example.com/pixel.png">"#,
                    plainText: nil,
                    attachments: []
                ),
                useRichRenderer: true,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .richHTML(
            html: #"<p>Hello</p><img src="https://example.com/pixel.png">"#,
            allowRemoteContent: false,
            showsRemoteContentBanner: true
        ))
    }

    @Test("local HTML uses attributed import when rich renderer is off")
    func localHTMLUsesAttributedImportWhenRichRendererIsOff() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(
                    html: "<p><strong>Hello</strong></p>",
                    plainText: nil,
                    attachments: []
                ),
                useRichRenderer: false,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .attributedHTML("<p><strong>Hello</strong></p>"))
    }

    @Test("safe HTML is preferred over plain alternative")
    func safeHTMLIsPreferredOverPlainAlternative() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(
                    html: "<p><strong>Hello</strong> <em>Henrik</em></p>",
                    plainText: "Hello Henrik",
                    attachments: []
                ),
                useRichRenderer: false,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .attributedHTML("<p><strong>Hello</strong> <em>Henrik</em></p>"))
    }

    @Test("remote HTML falls back safely when rich renderer is off and remote content is blocked")
    func remoteHTMLFallsBackSafelyWhenRichRendererIsOffAndRemoteContentIsBlocked() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(
                    html: #"<p>Hello</p><img src="https://example.com/pixel.png">"#,
                    plainText: nil,
                    attachments: []
                ),
                useRichRenderer: false,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .remoteBlocked(text: "Hello", isPlainText: false))
    }

    @Test("body load errors surface as safe error copy")
    func bodyLoadErrorsSurfaceAsSafeErrorCopy() {
        let presentation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: "Could not load message.",
                renderedBody: nil,
                useRichRenderer: false,
                allowRemoteContent: false,
                showRemoteContent: false
            )
        )

        #expect(presentation == .error("Could not load message."))
    }

    @Test("thread card honors trusted-sender remote image toggle and allowlist")
    func threadCardHonorsTrustedSenderRemoteImagesAndAllowlist() {
        let html = #"<p>Hello</p><img src="https://cdn.example.com/photo.jpg" width="600" height="400">"#
        let trusted = TrustedSenderEvaluator(
            contactEmails: ["alice@example.com"],
            repliedToEmails: ["bob@work.org"]
        )

        let blockedWhenOff = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: false,
                senderEmail: "alice@example.com",
                trustedSenders: trusted,
                showRemoteContent: false
            )
        )
        #expect(blockedWhenOff == .richHTML(
            html: html,
            allowRemoteContent: false,
            showsRemoteContentBanner: true
        ))

        let allowedWhenOn = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: true,
                senderEmail: "alice@example.com",
                trustedSenders: trusted,
                showRemoteContent: false
            )
        )
        #expect(allowedWhenOn == .richHTML(
            html: html,
            allowRemoteContent: true,
            showsRemoteContentBanner: false
        ))

        let unknownStillBlocked = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: true,
                senderEmail: "stranger@example.com",
                trustedSenders: trusted,
                showRemoteContent: false
            )
        )
        #expect(unknownStillBlocked == .richHTML(
            html: html,
            allowRemoteContent: false,
            showsRemoteContentBanner: true
        ))

        // Sender and domain allowlists work even when trusted-sender tier is OFF.
        var senderPolicy = RemoteContentPolicy.defaults
        senderPolicy.allow(senderEmail: "partner@vendor.example")
        let allowedBySenderPolicy = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: false,
                senderEmail: "PARTNER@VENDOR.EXAMPLE",
                remoteContentPolicy: senderPolicy,
                trustedSenders: .empty,
                showRemoteContent: false
            )
        )
        #expect(allowedBySenderPolicy == .richHTML(
            html: html,
            allowRemoteContent: true,
            showsRemoteContentBanner: false
        ))

        // Revoking the sender from RemoteContentPolicy immediately re-blocks presentation.
        senderPolicy.revoke(senderEmail: "partner@vendor.example")
        let blockedAfterRevocation = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: false,
                senderEmail: "partner@vendor.example",
                remoteContentPolicy: senderPolicy,
                trustedSenders: .empty,
                showRemoteContent: false
            )
        )
        #expect(blockedAfterRevocation == .richHTML(
            html: html,
            allowRemoteContent: false,
            showsRemoteContentBanner: true
        ))

        var domainPolicy = RemoteContentPolicy.defaults
        domainPolicy.allow(domain: "vendor.example")
        let allowedByDomainPolicy = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: nil, attachments: []),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: false,
                senderEmail: "updates@news.vendor.example",
                remoteContentPolicy: domainPolicy,
                trustedSenders: .empty,
                showRemoteContent: false
            )
        )
        #expect(allowedByDomainPolicy == .richHTML(
            html: html,
            allowRemoteContent: true,
            showsRemoteContentBanner: false
        ))

        // Failed sender authentication blocks trusted-sender auto-load on thread cards.
        let forgedTrustedBlocked = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(
                    html: html,
                    plainText: nil,
                    attachments: [],
                    authenticationResults: "mx.example; dmarc=fail"
                ),
                useRichRenderer: true,
                allowRemoteContent: false,
                allowRemoteContentForTrustedSenders: true,
                senderEmail: "alice@example.com",
                trustedSenders: trusted,
                senderAuthenticationFailed: true,
                showRemoteContent: false
            )
        )
        #expect(forgedTrustedBlocked == .richHTML(
            html: html,
            allowRemoteContent: false,
            showsRemoteContentBanner: true
        ))

        // When rich renderer is OFF, disabled trusted-sender / always-load toggles stay blocked
        // with a manual consent banner, and tapping "Download images" (showRemoteContent: true)
        // transitions to attributed HTML import.
        let nativeBlocked = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: "Plain fallback", attachments: []),
                useRichRenderer: false,
                allowRemoteContent: true,
                allowRemoteContentForTrustedSenders: true,
                senderEmail: "alice@example.com",
                trustedSenders: trusted,
                showRemoteContent: false
            )
        )
        #expect(nativeBlocked == .remoteBlocked(text: "Plain fallback", isPlainText: true))

        let nativeAfterManualConsent = ThreadMessageBodyPresentation.resolve(
            ThreadMessageBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                renderedBody: RenderedBody(html: html, plainText: "Plain fallback", attachments: []),
                useRichRenderer: false,
                allowRemoteContent: true,
                allowRemoteContentForTrustedSenders: true,
                senderEmail: "alice@example.com",
                trustedSenders: trusted,
                showRemoteContent: true
            )
        )
        #expect(nativeAfterManualConsent == .attributedHTML(html))
    }
}

@Suite("ThreadCalendarInvitePresentation")
struct ThreadCalendarInvitePresentationTests {
    @Test("non invite messages do not show calendar UI")
    func nonInviteMessagesDoNotShowCalendarUI() {
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(),
            renderedBody: RenderedBody(html: nil, plainText: "Hello", attachments: []),
            capabilities: .full,
            localResponse: nil
        )

        #expect(presentation == nil)
    }

    @Test("supported unanswered invites show RSVP actions")
    func supportedUnansweredInvitesShowRSVPActions() {
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(),
            renderedBody: Self.inviteBody,
            capabilities: [.serverSideCalendarReply],
            localResponse: nil
        )

        #expect(presentation?.showsActions == true)
        #expect(presentation?.unsupportedMessage == nil)
    }

    @Test("unsupported invites render read only with explanatory copy")
    func unsupportedInvitesRenderReadOnlyWithExplanatoryCopy() {
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(),
            renderedBody: Self.inviteBody,
            capabilities: [],
            localResponse: nil
        )

        #expect(presentation?.showsActions == false)
        #expect(presentation?.unsupportedMessage == "Calendar replies require server support or an SMTP-capable account.")
    }

    @Test("SMTP-capable invites show client-side RSVP actions")
    func smtpCapableInvitesShowClientSideRSVPActions() {
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(),
            renderedBody: Self.inviteBody,
            capabilities: [.smtpOAuth],
            localResponse: nil
        )

        #expect(presentation?.showsActions == true)
        #expect(presentation?.unsupportedMessage == nil)
    }

    @Test("IMAP SMTP backend invites show client-side RSVP actions")
    func imapSMTPBackendInvitesShowClientSideRSVPActions() {
        let backend = IMAPSMTPBackend(
            account: BrevAccount(
                id: "imap-smtp:person@example.org",
                displayName: "Person",
                emailAddress: "person@example.org"
            ),
            configuration: IMAPAccountConfiguration(
                accountID: "imap-smtp:person@example.org",
                emailAddress: "person@example.org",
                displayName: "Person",
                incoming: MailServerSettings(
                    kind: .imap,
                    host: "imap.example.org",
                    port: 993,
                    tlsMode: .implicit,
                    authentication: .password
                ),
                outgoing: MailServerSettings(
                    kind: .smtp,
                    host: "smtp.example.org",
                    port: 587,
                    tlsMode: .startTLS,
                    authentication: .password
                ),
                credentialID: "imap-smtp:person@example.org"
            ),
            credential: MailAccountCredential(
                incomingUsername: "person@example.org",
                outgoingUsername: "person@example.org",
                secret: "secret",
                authentication: .password
            ),
            listFolders: { _, _ in [] },
            sendMessage: { _, _, _ in SendResult(sentMessageID: "sent") }
        )
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(),
            renderedBody: Self.inviteBody,
            capabilities: backend.capabilities,
            localResponse: nil
        )

        #expect(presentation?.showsActions == true)
        #expect(presentation?.unsupportedMessage == nil)
    }

    @Test("answered invites show response status instead of actions")
    func answeredInvitesShowResponseStatusInsteadOfActions() {
        let presentation = ThreadCalendarInvitePresentation.resolve(
            header: Self.makeHeader(isAnswered: true),
            renderedBody: Self.inviteBody,
            capabilities: [.serverSideCalendarReply],
            localResponse: nil
        )

        #expect(presentation?.responseLabel == "Responded")
        #expect(presentation?.showsActions == false)
    }

    private static var inviteBody: RenderedBody {
        RenderedBody(
            html: nil,
            plainText: "Invite attached.",
            attachments: [
                Attachment(
                    id: "invite",
                    name: "invite.ics",
                    mimeType: "text/calendar",
                    sizeBytes: 128,
                    resource: "invite"
                )
            ]
        )
    }

    private static func makeHeader(isAnswered: Bool = false) -> MessageHeader {
        MessageHeader(
            id: "m1",
            threadID: "t1",
            folderID: "inbox",
            from: Correspondent(name: "Ada", email: "ada@example.org"),
            subject: "Planning",
            snippet: "Invite attached.",
            date: Date(timeIntervalSince1970: 1_735_689_600),
            isAnswered: isAnswered,
            hasAttachments: true
        )
    }
}
