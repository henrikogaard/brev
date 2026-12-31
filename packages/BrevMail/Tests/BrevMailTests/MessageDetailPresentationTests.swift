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

@Suite("MessageDetailPresentation")
struct MessageDetailPresentationTests {
    @Test("rich HTML completes message-open timing only after WebKit finishes")
    func richHTMLWaitsForWebKitVisibility() {
        #expect(
            MessageOpenRenderCompletionPolicy.stage(hasHTML: true, usesRichRenderer: true)
                == .webView
        )
        #expect(
            MessageOpenRenderCompletionPolicy.stage(hasHTML: true, usesRichRenderer: false)
                == .bodyState
        )
        #expect(
            MessageOpenRenderCompletionPolicy.stage(hasHTML: false, usesRichRenderer: true)
                == .bodyState
        )
    }

    @Test("Read receipt responses follow their source and message across selection changes")
    func readReceiptResponseIsolation() {
        let source = MailSourceID(accountID: "a", mailboxID: "inbox")
        let first = SourceMessageID(sourceID: source, messageID: "1")
        let second = SourceMessageID(sourceID: source, messageID: "2")
        let other = SourceMessageID(sourceID: MailSourceID(accountID: "b", mailboxID: "inbox"), messageID: "1")
        var responses = MessageReadReceiptResponses()
        let started = responses.beginSending(for: first)
        let duplicate = responses.beginSending(for: first)
        #expect(started && !duplicate)
        responses.decline(for: first)
        #expect(responses[first] == .sending)
        responses.decline(for: second)
        responses.finishSending(for: first, succeeded: false)
        #expect(responses[first] == .failed)
        #expect(responses[second] == .declined)
        #expect(!responses[second].canRespond)
        #expect(responses[other] == .pending)
        let retry = responses.beginSending(for: first)
        #expect(retry)
        responses.finishSending(for: first, succeeded: true)
        #expect(responses[first] == .sent)
        #expect(!responses[first].canRespond)
        #expect(responses[other] == .pending)
    }

    @Test("a received read receipt says in one sentence what happened", arguments: [
        ("manual-action/MDN-sent-manually; displayed", "reader@example.com opened your message."),
        ("automatic-action/MDN-sent-automatically; deleted", "reader@example.com deleted your message without opening it."),
        ("manual-action/MDN-sent-manually; dispatched", "reader@example.com passed your message on."),
        ("automatic-action/MDN-sent-automatically; processed", "Your message to reader@example.com was handled automatically."),
        ("manual-action/MDN-sent-manually; denied", "reader@example.com chose not to say whether your message was opened."),
        ("something else", "reader@example.com sent a read receipt for your message."),
    ])
    func readReceiptSentence(disposition: String, sentence: String) {
        #expect(MessageDetailPresentation
            .readReceiptSentence(recipient: "reader@example.com", disposition: disposition) == sentence)
    }

    @Test("a receipt without an address still reads as a sentence")
    func readReceiptWithoutRecipient() {
        #expect(MessageDetailPresentation.readReceiptSentence(recipient: " ", disposition: "manual-action; displayed")
            == "The recipient opened your message.")
    }

    @Test("a sent message says who opened it, or how many sent a receipt")
    func receiptsForSentMessage() {
        func record(_ recipient: String) -> MessageReadReceiptNotificationRecord {
            MessageReadReceiptNotificationRecord(
                originalMessageID: "<original@example.org>",
                finalRecipient: recipient,
                disposition: "manual-action/MDN-sent-manually; displayed",
                receiptMessageID: "INBOX:42",
                receivedAt: Date(timeIntervalSince1970: 1800)
            )
        }
        #expect(MessageDetailPresentation.readReceiptsSentence([record("reader@example.com")])
            == "reader@example.com opened your message.")
        #expect(MessageDetailPresentation.readReceiptsSentence([record("a@example.com"), record("b@example.com")])
            == "2 recipients sent read receipts for this message.")
    }

    @Test("display body preserves read receipt metadata from loaded message")
    func displayBodyPreservesReadReceiptMetadata() {
        let loaded = MessageBody(
            messageID: "receipt-message",
            html: "<p>Raw</p>",
            plainText: "Raw",
            readReceiptRequest: ReadReceiptRequest(notificationTo: "sender@example.org"),
            readReceiptNotification: ReadReceiptNotification(
                finalRecipient: "reader@example.com",
                originalMessageID: "<original@example.org>",
                disposition: "manual-action/MDN-sent-manually; displayed"
            ),
            authenticationResults: "mx.example.org; dmarc=pass"
        )
        let rendered = RenderedBody(
            html: "<p>Rendered</p>",
            plainText: "Rendered",
            attachments: []
        )

        let displayBody = MessageDetailPresentation.displayBody(
            loaded: loaded,
            rendered: rendered,
            fallbackSnippet: "Preview"
        )

        #expect(displayBody.html == "<p>Rendered</p>")
        #expect(displayBody.plainText == "Rendered")
        #expect(displayBody.readReceiptRequest == loaded.readReceiptRequest)
        #expect(displayBody.readReceiptNotification == loaded.readReceiptNotification)
        #expect(displayBody.authenticationResults == loaded.authenticationResults)
    }

    @Test("body load errors include a retry action")
    func bodyLoadErrorsIncludeRetryAction() {
        #expect(MessageDetailPresentation.bodyLoadErrorStatus(
            "The server timed out."
        ) == MessageDetailStatus(
            title: "Couldn't load message",
            icon: "exclamationmark.triangle",
            subtitle: "The server timed out.",
            actionTitle: "Try Again"
        ))
    }

    @Test("body load errors keep localized backend messages")
    func bodyLoadErrorsKeepLocalizedBackendMessages() {
        #expect(MessageDetailPresentation.bodyLoadErrorMessage(
            for: MailBackendError.network(underlying: "offline")
        ) == "offline")
    }

    @Test("body load failure without a displayed body surfaces the error state")
    func bodyLoadFailureWithoutDisplayedBodySurfacesErrorState() {
        #expect(MessageDetailPresentation.bodyLoadFailureOutcome(
            error: MailBackendError.network(underlying: "The connection was lost."),
            hasDisplayedFallbackBody: false
        ) == .surfaceError("The connection was lost."))
    }

    @Test("body load failure over a shown snippet surfaces a visible fallback notice")
    func bodyLoadFailureOverShownSnippetSurfacesVisibleFallbackNotice() {
        #expect(MessageDetailPresentation.bodyLoadFailureOutcome(
            error: MailBackendError.network(underlying: "The connection was lost."),
            hasDisplayedFallbackBody: true
        ) == .surfaceFallbackNotice("The connection was lost."))
    }

    @Test("a message the provider holds back says why and when Brev asks again", arguments: [true, false])
    func bodyLoadFailureDuringAPause(showsSnippet: Bool) {
        let retryAt = Date(timeIntervalSince1970: 1_780_100_000)
        let outcome = MessageDetailPresentation.bodyLoadFailureOutcome(
            error: MailBackendError.network(underlying: "The server is busy."),
            hasDisplayedFallbackBody: showsSnippet,
            retryAt: retryAt
        )
        let reason = MessageBodyRetry.explanation("The server is busy.", retryAt: retryAt)
        #expect(outcome == (showsSnippet ? .surfaceFallbackNotice(reason) : .surfaceError(reason)))
        #expect(reason.hasPrefix("The server is busy."))
        #expect(reason.contains(retryAt.formatted(date: .omitted, time: .shortened)))
        #expect(MessageBodyRetry.explanation("The server is busy.", retryAt: nil) == "The server is busy.")
    }

    @Test("collapsed recipient line matches reader and thread-card summary")
    func collapsedRecipientLineMatchesReaderAndCards() {
        #expect(MessageDetailPresentation.collapsedRecipientLine([]) == "")
        #expect(MessageDetailPresentation.collapsedRecipientLine([
            Correspondent(name: "Ana", email: "a@example.org")
        ]) == "to Ana")
        #expect(MessageDetailPresentation.collapsedRecipientLine([
            Correspondent(name: "Ana", email: "a@example.org"),
            Correspondent(name: "Bo", email: "b@example.org"),
            Correspondent(name: "Cy", email: "c@example.org")
        ]) == "to Ana, Bo, Cy")
        #expect(MessageDetailPresentation.collapsedRecipientLine([
            Correspondent(name: "Ana", email: "a@example.org"),
            Correspondent(name: "Bo", email: "b@example.org"),
            Correspondent(name: "Cy", email: "c@example.org"),
            Correspondent(name: "Di", email: "d@example.org"),
            Correspondent(name: "El", email: "e@example.org")
        ]) == "to Ana, Bo, Cy + 2 more")
    }

    @Test("empty body falls back to selected header snippet")
    func emptyBodyFallsBackToSelectedHeaderSnippet() {
        #expect(MessageDetailPresentation.displayPlainText(
            bodyPlainText: nil,
            fallbackSnippet: "ai\nhttps://t3.codes"
        ) == "ai\nhttps://t3.codes")
        #expect(MessageDetailPresentation.displayPlainText(
            bodyPlainText: "Full body",
            fallbackSnippet: "Preview"
        ) == "Full body")
        #expect(MessageDetailPresentation.displayPlainText(
            bodyPlainText: "  ",
            fallbackSnippet: "  "
        ) == nil)
    }

    @Test("preview fallback ignores blank snippets")
    func previewFallbackIgnoresBlankSnippets() {
        #expect(MessageDetailPresentation.previewFallbackPlainText("Preview copy") == "Preview copy")
        #expect(MessageDetailPresentation.previewFallbackPlainText("  \n ") == nil)
    }

    @Test("available preview text is shown while the full body loads")
    func availablePreviewTextIsShownWhileFullBodyLoads() {
        let presentation = MessageDetailBodyPresentation.resolve(
            MessageDetailBodyPresentation.Context(
                isLoading: true,
                errorMessage: nil,
                html: nil,
                plainText: "Cached preview",
                renderedHTML: nil,
                useRichRenderer: true,
                isRemoteContentBlocked: false
            )
        )

        #expect(presentation == .plainText("Cached preview"))
    }

    @Test("safe HTML body is preferred over plain alternative")
    func safeHTMLBodyIsPreferredOverPlainAlternative() {
        let presentation = MessageDetailBodyPresentation.resolve(
            MessageDetailBodyPresentation.Context(
                isLoading: false,
                errorMessage: nil,
                html: "<p><strong>Hello</strong> <em>Henrik</em></p>",
                plainText: "Hello Henrik",
                renderedHTML: AttributedString("Hello Henrik"),
                useRichRenderer: false,
                isRemoteContentBlocked: false
            )
        )

        #expect(presentation == .attributedHTML("<p><strong>Hello</strong> <em>Henrik</em></p>"))
    }

    @Test("attachment download errors include filename and localized backend message")
    func attachmentDownloadErrorsIncludeFilenameAndLocalizedBackendMessage() {
        #expect(MessageDetailPresentation.attachmentDownloadErrorMessage(
            filename: "invoice.pdf",
            error: MailBackendError.rateLimited(retryAfter: 4)
        ) == "Couldn't download “invoice.pdf”. The mail server asked Brev to wait. Try again in 4 seconds.")
    }

    @Test("attachment download errors use safe display filenames")
    func attachmentDownloadErrorsUseSafeDisplayFilenames() {
        #expect(MessageDetailPresentation.attachmentDownloadErrorMessage(
            filename: "reports/May:final\ncopy.pdf",
            error: MailBackendError.network(underlying: "The connection was lost.")
        ) == "Couldn't download “reports_May_final_copy.pdf”. The connection was lost.")
    }

    @Test("attachment download errors fall back for blank display filenames")
    func attachmentDownloadErrorsFallbackForBlankDisplayFilenames() {
        #expect(MessageDetailPresentation.attachmentDownloadErrorMessage(
            filename: "   ",
            error: MailBackendError.network(underlying: "The connection was lost.")
        ) == "Couldn't download “attachment”. The connection was lost.")
    }

    @Test("attachment rows use safe display filenames")
    func attachmentRowsUseSafeDisplayFilenames() {
        #expect(MessageDetailPresentation.attachmentDisplayName(
            "reports/May:final\ncopy.pdf"
        ) == "reports_May_final_copy.pdf")
        #expect(MessageDetailPresentation.attachmentDisplayName("   ") == "attachment")
    }

    @Test("attachment download errors render as dismissible danger inline status")
    func attachmentDownloadErrorsRenderAsDismissibleDangerInlineStatus() {
        let status = MessageDetailPresentation.attachmentDownloadErrorStatus(
            filename: "invoice.pdf",
            error: MailBackendError.network(underlying: "The connection was lost.")
        )

        #expect(status == MessageDetailInlineStatus(
            message: "Couldn't download “invoice.pdf”. The connection was lost.",
            tone: .danger,
            isDismissible: true,
            lineLimit: nil
        ))
    }

    @Test("mark-read errors include a retry action and localized backend message")
    func markReadErrorsIncludeRetryActionAndLocalizedBackendMessage() {
        #expect(MessageDetailPresentation.markReadErrorStatus(
            for: MailBackendError.network(underlying: "offline")
        ) == MessageDetailStatus(
            title: "Couldn't mark as read",
            icon: "exclamationmark.triangle",
            subtitle: "offline",
            actionTitle: "Try Again"
        ))
    }

    @Test("mark-read errors say no more than the title when there is no reason")
    func markReadErrorsWithoutReason() {
        #expect(MessageDetailPresentation.markReadErrorStatus(
            for: NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])
        ).subtitle.isEmpty)
    }

    @Test("invite response errors include a retry action and localized backend message")
    func inviteResponseErrorsIncludeRetryActionAndLocalizedBackendMessage() {
        #expect(MessageDetailPresentation.inviteResponseErrorStatus(
            for: MailBackendError.network(underlying: "offline")
        ) == MessageDetailStatus(
            title: "Couldn't send your answer",
            icon: "exclamationmark.triangle",
            subtitle: "offline",
            actionTitle: "Try Again"
        ))
    }

    @Test("invite response errors say no more than the title when there is no reason")
    func inviteResponseErrorsWithoutReason() {
        #expect(MessageDetailPresentation.inviteResponseErrorStatus(
            for: NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])
        ).subtitle.isEmpty)
    }

    @Test("invite load errors include retry action and localized backend message")
    func inviteLoadErrorsIncludeRetryActionAndLocalizedBackendMessage() {
        #expect(MessageDetailPresentation.inviteLoadErrorStatus(
            for: MailBackendError.network(underlying: "offline")
        ) == MessageDetailStatus(
            title: "Couldn't load the invitation",
            icon: "exclamationmark.triangle",
            subtitle: "offline",
            actionTitle: "Try Again"
        ))
    }

    @Test("invite parse errors mention the attachment filename")
    func inviteParseErrorsMentionTheAttachmentFilename() {
        #expect(MessageDetailPresentation.inviteParseErrorStatus(
            filename: "meeting.ics"
        ) == MessageDetailStatus(
            title: "Couldn't read the invitation",
            icon: "exclamationmark.triangle",
            subtitle: "Brev doesn't understand “meeting.ics”.",
            actionTitle: "Try Again"
        ))
    }

    @Test("invite parse errors use safe display filenames")
    func inviteParseErrorsUseSafeDisplayFilenames() {
        #expect(MessageDetailPresentation.inviteParseErrorStatus(
            filename: "calendar:reply\nmaybe.ics"
        ) == MessageDetailStatus(
            title: "Couldn't read the invitation",
            icon: "exclamationmark.triangle",
            subtitle: "Brev doesn't understand “calendar_reply_maybe.ics”.",
            actionTitle: "Try Again"
        ))
    }
}
