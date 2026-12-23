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

@testable import BrevBackend
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail messages with a message attached")
struct GmailAttachedMessageTests {
    private static let ownText = """
    Content-Type: multipart/alternative; boundary="own"

    --own
    Content-Type: text/plain

    My own words
    --own
    Content-Type: text/html

    <div>My own words</div>
    --own--
    """

    /// The offer has a PDF of its own.
    private static func offer(headers: String) -> String {
        """
        Content-Type: message/rfc822
        \(headers)
        From: boss@example.org
        Subject: Offer
        Content-Type: multipart/mixed; boundary="offer"

        --offer
        Content-Type: text/html

        <div>Text of the offer</div>
        --offer
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="price.pdf"
        Content-Transfer-Encoding: base64

        AQID
        --offer--
        """
    }

    private static let named = offer(headers: "Content-Disposition: attachment; filename=\"Offer.eml\"\n")

    private static func photo(headers: String = "") -> String {
        """
        Content-Type: image/png
        Content-Transfer-Encoding: base64
        \(headers)

        BAUG
        """
    }

    private static func message(_ kind: String, _ parts: [String]) -> String {
        let boundary = "b\(parts.joined().utf8.count)"
        return (["Content-Type: multipart/\(kind); boundary=\"\(boundary)\"\n"] + parts.map { "--\(boundary)\n" + $0 }
            + ["--\(boundary)--"]).joined(separator: "\n")
    }

    private static func raw(_ content: String) -> String {
        ("To: to@example.org\nSubject: Fwd: Offer\n" + content).replacingOccurrences(of: "\n", with: "\r\n")
    }

    @Test("a draft with a message attached keeps the user's own text and the attached message")
    func opensAndSaves() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let remoteID = await mailbox.server.createElsewhere(raw: Self.raw(Self.message("mixed", [Self.ownText, Self.named])))
        try await backend.refresh(folder: TestMailbox.drafts)
        for round in 1 ... 2 {
            let row = try #require(try await mailbox.rows(backend).first)
            let body = try await backend.body(for: row.id)
            #expect(body.html?.contains("My own words") == true)
            #expect(body.html?.contains("Text of the offer") == false)
            #expect(body.plainText?.contains("My own words") == true)
            #expect(body.attachments.map(\.name).contains("Offer.eml"))

            var draft = try #require(try await mailbox.open(row.id, backend: backend))
            #expect(draft.htmlBody.contains("My own words"))
            #expect(!draft.htmlBody.contains("Text of the offer"))
            let files = try await backend.localDraftAttachments(for: draft)
            #expect(files.map(\.filename) == ["Offer.eml"])
            #expect(files.map(\.mimeType) == ["message/rfc822"])
            let content = String(decoding: files.first?.data ?? Data(), as: UTF8.self)
            #expect(content.contains("Text of the offer"))
            #expect(content.contains("price.pdf"))

            draft.htmlBody += "<p>Round \(round)</p>"
            #expect(try await backend.save(draft: draft).remoteID == remoteID)
            try await backend.refresh(folder: TestMailbox.drafts)
            // The second round opens what Brev wrote.
            try await mailbox.store.removeDraft(accountID: TestMailbox.account.id, draftID: draft.id)
        }
        await backend.disconnect()
    }

    @Test("a message without its own text shows the text of the attached one")
    func readsAttachedText() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        _ = await mailbox.server.createElsewhere(raw: Self.raw(Self.message("mixed", [Self.named])))
        try await backend.refresh(folder: TestMailbox.drafts)
        let row = try #require(try await mailbox.rows(backend).first)
        let body = try await backend.body(for: row.id)
        #expect(body.html?.contains("Text of the offer") == true)
        #expect(body.attachments.map(\.name).sorted() == ["Offer.eml", "price.pdf"])
        let draft = try #require(try await mailbox.open(row.id, backend: backend))
        #expect(draft.htmlBody.isEmpty)
        #expect(try await backend.localDraftAttachments(for: draft).map(\.filename) == ["Offer.eml"])
        await backend.disconnect()
    }

    @Test(
        "a draft opens with its text and files, however they are nested",
        arguments: ["related", "mixed", "alternative", "text"]
    )
    func opensNestedParts(_ outer: String) async throws {
        let html = "Content-Type: text/html\n\n<p>My own words</p><img src=\"cid:logo\">"
        let plain = "Content-Type: text/plain\n\nMy own words"
        let inline = Self.photo(headers: "Content-ID: <logo>")
        let file = Self.photo(headers: "Content-Disposition: attachment; filename=\"photo.png\"")
        let notes = "Content-Type: text/plain\nContent-Disposition: attachment; filename=\"notes.txt\"\n\nNot the text"
        let content = switch outer {
        case "related": Self.message("related", [Self.message("alternative", [plain, html]), inline])
        case "mixed": Self.message("mixed", [
                Self.message("alternative", [plain, Self.message("related", [html, inline])]), file, notes
            ])
        case "alternative": Self.message("alternative", [plain, Self.message("mixed", [html, inline, file])])
        default: html
        }
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        _ = await mailbox.server.createElsewhere(raw: Self.raw(content))
        try await backend.refresh(folder: TestMailbox.drafts)
        let row = try #require(try await mailbox.rows(backend).first)
        #expect(try await backend.body(for: row.id).html == "<p>My own words</p><img src=\"cid:logo\">")
        let draft = try #require(try await mailbox.open(row.id, backend: backend))
        #expect(draft.htmlBody == "<p>My own words</p><img src=\"cid:logo\">")
        let files = try await backend.localDraftAttachments(for: draft)
        #expect(files.filter(\.isInline).count == (outer == "text" ? 0 : 1))
        #expect(files.filter { !$0.isInline }.map(\.filename) == [
            "mixed": ["photo.png", "notes.txt"], "alternative": ["photo.png"]
        ][outer, default: []])
        await backend.disconnect()
    }

    @Test("a draft that Brev cannot show in full is not opened and stays as it is", arguments: [
        "a message without a name", "text around a file"
    ])
    func refusesPartialDraft(_ kind: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let second = kind == "text around a file"
            ? [
                Self.photo(headers: "Content-Disposition: attachment; filename=\"photo.png\""),
                "Content-Type: text/html\n\n<p>The rest</p>"
            ]
            : [Self.offer(headers: "")]
        let remoteID = await mailbox.server.createElsewhere(raw: Self.raw(Self.message("mixed", [Self.ownText] + second)))
        try await backend.refresh(folder: TestMailbox.drafts)
        let before = await mailbox.server.drafts[remoteID]?.raw
        let row = try #require(try await mailbox.rows(backend).first)
        let error = await #expect(throws: MailBackendError.self) { _ = try await mailbox.open(row.id, backend: backend) }
        #expect(error?.localizedDescription.contains("can't show everything in this draft") == true)
        #expect(await mailbox.server.drafts[remoteID]?.raw == before)
        #expect(try await mailbox.store.stagedDrafts(accountID: TestMailbox.account.id).isEmpty)
        await backend.disconnect()
    }

    @Test("an attached message that can be downloaded has a name")
    func namesAttachedMessage() {
        let part = GmailMessagePart(partID: "1", mimeType: "message/rfc822", filename: "", body: .init(attachmentID: "att"))
        #expect(part.resolvedAttachmentFilename == "message.eml")
        #expect(GmailMessagePart(partID: "1", mimeType: "message/rfc822", filename: "").resolvedAttachmentFilename == nil)
    }
}
