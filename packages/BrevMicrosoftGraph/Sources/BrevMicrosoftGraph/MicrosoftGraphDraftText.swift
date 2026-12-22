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
import CryptoKit
import Foundation

/// Compares what a server draft says with what Brev knows, when the version alone does not tell who changed it.
///
/// Exchange rewrites the HTML of a draft it stores, so the digest covers the subject, the recipients and the
/// visible text, and not the formatting.
enum MicrosoftGraphDraftText {
    static func digest(of draft: Draft) -> String {
        digest(
            subject: draft.subject, recipients: [draft.to, draft.cc, draft.bcc],
            text: HTMLTextStripper.plainText(from: draft.htmlBody)
        )
    }

    static func digest(of message: MicrosoftGraphMessage) -> String {
        digest(
            subject: message.subject ?? "",
            recipients: [message.toRecipients, message.ccRecipients, message.bccRecipients].map { list in
                (list ?? []).map { $0.emailAddress.toCorrespondent() }
            },
            text: message.body.map { HTMLTextStripper.plainText(from: html(of: $0)) } ?? ""
        )
    }

    private static func digest(subject: String, recipients: [[Correspondent]], text: String) -> String {
        let addresses = recipients.map { list in list.map { $0.email.lowercased() }.sorted().joined(separator: ",") }
        let parts = ([subject] + addresses + [text]).map { part in
            part.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// The body as HTML, which is what a `Draft` holds.
    static func html(of body: MicrosoftGraphItemBody) -> String {
        body.contentType.lowercased() == "html" ? body.content : html(fromPlainText: body.content)
    }

    static func html(fromPlainText text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}

extension Draft {
    /// The server's version of a draft, under a new local ID. What a server draft does not hold comes from
    /// `previous`, the copy it replaces.
    init(server header: MessageHeader, html: String, attachmentIDs: [String], replacing previous: Draft? = nil) {
        self.init(
            id: UUID().uuidString,
            remoteID: header.id,
            identityID: previous?.identityID,
            threadID: previous?.threadID ?? header.threadID,
            inReplyToMessageID: previous?.inReplyToMessageID ?? header.inReplyTo,
            forwardedMessageID: previous?.forwardedMessageID,
            to: header.to,
            cc: header.cc,
            bcc: header.bcc,
            subject: header.subject,
            htmlBody: html,
            attachmentIDs: attachmentIDs,
            scheduledFor: previous?.scheduledFor,
            followUpRequest: previous?.followUpRequest,
            readReceiptRequest: previous?.readReceiptRequest,
            readReceiptResponse: previous?.readReceiptResponse,
            securityMode: previous?.securityMode ?? .none
        )
    }
}
