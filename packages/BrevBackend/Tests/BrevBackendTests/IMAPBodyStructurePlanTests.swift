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
import Testing

@Suite("IMAP BODYSTRUCTURE plan")
struct IMAPBodyStructurePlanTests {
    @Test("common multipart mail fetches text first and defers attachment bytes")
    func parsesMultipartAlternativeAndAttachment() throws {
        let response = #"* 9 FETCH (UID 43 BODYSTRUCTURE ((("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "QUOTED-PRINTABLE" 20 2)("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "BASE64" 32 1) "ALTERNATIVE" ("BOUNDARY" "alt"))("APPLICATION" "PDF" ("NAME" "report.pdf") NIL NIL "BASE64" 2048 NIL ("ATTACHMENT" ("FILENAME" "report.pdf"))) "MIXED" ("BOUNDARY" "mixed")))"#

        let plan = try #require(IMAPBodyStructurePlan.parse(fetchResponses: [response], uid: 43))

        #expect(plan.plainTextPart?.section == "1.1")
        #expect(plan.htmlPart?.section == "1.2")
        #expect(plan.attachments == [
            IMAPBodyStructurePart(
                section: "2",
                mimeType: "application/pdf",
                transferEncoding: "base64",
                sizeBytes: 2048,
                charset: nil,
                name: "report.pdf",
                isInline: false,
                contentID: nil
            ),
        ])
    }

    @Test("signed and encrypted containers use the full-source compatibility path")
    func rejectsSecurityContainers() {
        let response = #"* 9 FETCH (UID 43 BODYSTRUCTURE (("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 20 2)("APPLICATION" "PKCS7-SIGNATURE" ("NAME" "smime.p7s") NIL NIL "BASE64" 1000 NIL ("ATTACHMENT" ("FILENAME" "smime.p7s"))) "SIGNED" ("PROTOCOL" "application/pkcs7-signature")))"#

        #expect(IMAPBodyStructurePlan.parse(fetchResponses: [response], uid: 43) == nil)
    }

    @Test("BODYSTRUCTURE marks omitted-disposition Content-ID parts inline while respecting explicit attachment disposition")
    func marksContentIDPartsInlineWhenDispositionOmittedAndPreservesAttachmentDisposition() throws {
        let response = #"* 12 FETCH (UID 88 BODYSTRUCTURE ((("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "BASE64" 128 2)("IMAGE" "PNG" ("NAME" "aurora-logo.png") " <aurora-logo@example.com> " NIL "BASE64" 7168 NIL NIL)("IMAGE" "PNG" ("NAME" "badge.png") "<badge@example.com>" NIL "BASE64" 1024 NIL ("ATTACHMENT" ("FILENAME" "badge.png"))) "RELATED" ("BOUNDARY" "rel"))("APPLICATION" "PDF" ("NAME" "invoice.pdf") "" NIL "BASE64" 4096 NIL ("ATTACHMENT" ("FILENAME" "invoice.pdf")))("APPLICATION" "PDF" ("NAME" "empty-cid.pdf") "<>" NIL "BASE64" 512 NIL ("ATTACHMENT" ("FILENAME" "empty-cid.pdf"))) "MIXED" ("BOUNDARY" "mix")))"#

        let plan = try #require(IMAPBodyStructurePlan.parse(fetchResponses: [response], uid: 88))

        #expect(plan.htmlPart?.section == "1.1")
        #expect(plan.attachments == [
            IMAPBodyStructurePart(
                section: "1.2",
                mimeType: "image/png",
                transferEncoding: "base64",
                sizeBytes: 7168,
                charset: nil,
                name: "aurora-logo.png",
                isInline: true,
                contentID: "aurora-logo@example.com"
            ),
            IMAPBodyStructurePart(
                section: "1.3",
                mimeType: "image/png",
                transferEncoding: "base64",
                sizeBytes: 1024,
                charset: nil,
                name: "badge.png",
                isInline: false,
                contentID: "badge@example.com"
            ),
            IMAPBodyStructurePart(
                section: "2",
                mimeType: "application/pdf",
                transferEncoding: "base64",
                sizeBytes: 4096,
                charset: nil,
                name: "invoice.pdf",
                isInline: false,
                contentID: nil
            ),
            IMAPBodyStructurePart(
                section: "3",
                mimeType: "application/pdf",
                transferEncoding: "base64",
                sizeBytes: 512,
                charset: nil,
                name: "empty-cid.pdf",
                isInline: false,
                contentID: nil
            ),
        ])
    }

    @Test("BODYSTRUCTURE treats whitespace-only and literal NIL Content-ID strings as nil")
    func ignoresBlankAndNilContentIDStrings() throws {
        let response = #"* 14 FETCH (UID 91 BODYSTRUCTURE (("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "7BIT" 42 1)("IMAGE" "JPEG" ("NAME" "photo.jpg") "   " NIL "BASE64" 2048 NIL ("ATTACHMENT" ("FILENAME" "photo.jpg")))("IMAGE" "PNG" ("NAME" "nil-cid.png") "NIL" NIL "BASE64" 1024 NIL ("ATTACHMENT" ("FILENAME" "nil-cid.png"))) "MIXED" ("BOUNDARY" "mix")))"#

        let plan = try #require(IMAPBodyStructurePlan.parse(fetchResponses: [response], uid: 91))

        #expect(plan.attachments.count == 2)
        #expect(plan.attachments[0].contentID == nil)
        #expect(plan.attachments[0].isInline == false)
        #expect(plan.attachments[1].contentID == nil)
        #expect(plan.attachments[1].isInline == false)
    }

    @Test("part resources round trip message ids without delimiter ambiguity")
    func partReferenceRoundTrips() throws {
        let reference = IMAPMessagePartReference(
            messageID: "Archive/2026:43",
            section: "2.1",
            transferEncoding: "base64"
        )

        #expect(try IMAPMessagePartReference(resource: reference.resource) == reference)
    }
}
