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
import Testing

/// Which attachments the single-message reader and expanded thread cards list.
@Suite("Thread message attachment list")
struct ThreadMessageAttachmentListPolicyTests {
    private static func file(
        _ id: String,
        name: String = "file.pdf",
        mimeType: String = "application/pdf",
        isInline: Bool = false,
        contentID: String? = nil,
        resource: String? = "res"
    ) -> BrevBackend.Attachment {
        BrevBackend.Attachment(
            id: id, name: name, mimeType: mimeType, sizeBytes: 1024,
            isInline: isInline, contentID: contentID, resource: resource
        )
    }

    @Test("ordinary attachments are listed in message order")
    func ordinaryListed() {
        let attachments = [Self.file("a", name: "Plan.pdf"), Self.file("b", name: "Photo.jpeg", mimeType: "image/jpeg")]
        #expect(ThreadMessageAttachmentListPolicy.listed(attachments).map(\.id) == ["a", "b"])
        #expect(MessageAttachmentListPolicy.listed(attachments).map(\.id) == ["a", "b"])
    }

    @Test("referenced inline CID images are left to the body while unreferenced ones stay listed")
    func inlineCIDExcludedOnlyWhenReferenced() {
        let attachments = [
            Self.file("logo", name: "logo.png", mimeType: "image/png", isInline: true, contentID: "logo@x"),
            Self.file(
                "octet-logo",
                name: "badge.png",
                mimeType: "application/octet-stream",
                isInline: true,
                contentID: "badge@x"
            ),
            Self.file(
                "unreferenced-inline",
                name: "photo.png",
                mimeType: "image/png",
                isInline: true,
                contentID: "unused@x"
            ),
            Self.file("a"),
        ]
        let html = #"<p><img src="cid:logo@x"><img src="cid:badge@x"></p>"#

        #expect(
            ThreadMessageAttachmentListPolicy.listed(attachments, inHTML: html).map(\.id)
                == ["unreferenced-inline", "a"]
        )
        #expect(
            MessageAttachmentListPolicy.listed(attachments, inHTML: html).map(\.id)
                == ["unreferenced-inline", "a"]
        )
        // Plain-text-only messages have no HTML cid: references, so all image attachments remain accessible.
        #expect(
            ThreadMessageAttachmentListPolicy.listed(attachments, inHTML: nil).map(\.id)
                == ["logo", "octet-logo", "unreferenced-inline", "a"]
        )
        #expect(
            MessageAttachmentListPolicy.listed(attachments, inHTML: nil).map(\.id)
                == ["logo", "octet-logo", "unreferenced-inline", "a"]
        )
    }

    @Test("non-inline CID images referenced in HTML are excluded while unreferenced ones stay listed")
    func referencedNonInlineCIDExcludedAndUnreferencedKept() {
        let html = #"<p><img src=" cid:aurora-logo.png "><img src=cid:banner@example.org/></p>"#
        let attachments = [
            Self.file(
                "aurora",
                name: "aurora-logo.png",
                mimeType: "image/png",
                isInline: false,
                contentID: "<aurora-logo.png>"
            ),
            Self.file(
                "banner",
                name: "banner.jpg",
                mimeType: "application/octet-stream",
                isInline: false,
                contentID: "banner@example.org"
            ),
            Self.file(
                "unreferenced",
                name: "photo.png",
                mimeType: "image/png",
                isInline: false,
                contentID: "not-in-html@example.org"
            ),
            Self.file(
                "svg-octet",
                name: "diagram.svg",
                mimeType: "application/octet-stream",
                isInline: false,
                contentID: "aurora-logo.png"
            ),
            Self.file(
                "pdf-same-cid",
                name: "report.pdf",
                mimeType: "application/pdf",
                isInline: false,
                contentID: "aurora-logo.png"
            ),
            Self.file("doc", name: "invoice.pdf"),
        ]

        #expect(
            MessageAttachmentListPolicy.listed(attachments, inHTML: html).map(\.id)
                == ["unreferenced", "svg-octet", "pdf-same-cid", "doc"]
        )
        #expect(
            ThreadMessageAttachmentListPolicy.listed(attachments, inHTML: html).map(\.id)
                == ["unreferenced", "svg-octet", "pdf-same-cid", "doc"]
        )
    }

    @Test("an inline part without a content ID is still listed")
    func inlineWithoutCIDListed() {
        let attachments = [
            Self.file("x", isInline: true, contentID: nil),
            Self.file("y", isInline: true, contentID: ""),
        ]
        #expect(ThreadMessageAttachmentListPolicy.listed(attachments).map(\.id) == ["x", "y"])
        #expect(MessageAttachmentListPolicy.listed(attachments).map(\.id) == ["x", "y"])
    }

    @Test("an inline non-image part with a content ID is listed, since the body does not draw it")
    func inlineNonImageListed() {
        let attachments = [
            Self.file("pdf", name: "terms.pdf", mimeType: "application/pdf", isInline: true, contentID: "terms@x"),
        ]
        #expect(ThreadMessageAttachmentListPolicy.listed(attachments).map(\.id) == ["pdf"])
        #expect(MessageAttachmentListPolicy.listed(attachments).map(\.id) == ["pdf"])
    }

    @Test("the calendar invite is left to the invite card in threads while single-message reader preserves it")
    func inviteExcludedInThreadPreservedInSingleMessage() {
        let attachments = [
            Self.file("ics", name: "invite.ics", mimeType: "text/calendar; method=REQUEST"),
            Self.file("a"),
            Self.file("ics2", name: "other.ics", mimeType: "text/calendar"),
        ]
        #expect(ThreadMessageAttachmentListPolicy.listed(attachments).map(\.id) == ["a", "ics2"])
        #expect(MessageAttachmentListPolicy.listed(attachments).map(\.id) == ["ics", "a", "ics2"])
    }

    @Test("a calendar part with no resource is not an invite card, so it is listed")
    func calendarWithoutResourceListed() {
        let attachments = [Self.file("ics", name: "invite.ics", mimeType: "text/calendar", resource: nil)]
        #expect(ThreadMessageAttachmentListPolicy.listed(attachments).map(\.id) == ["ics"])
    }

    @Test("RenderedBody retains pre-rewrite referenced CIDs after cid: sources are replaced with data URLs")
    func renderedBodyRetainsReferencedCIDsAfterHTMLRewrite() {
        let logo = Self.file(
            "aurora",
            name: "aurora-logo.png",
            mimeType: "image/png",
            isInline: false,
            contentID: "aurora-logo.png"
        )
        let pdf = Self.file("doc", name: "guide.pdf")
        let rendered = RenderedBody(
            html: #"<img src="cid:aurora-logo.png">"#,
            plainText: nil,
            attachments: [logo, pdf]
        )
        let rewritten = rendered.replacingHTML(#"<img src="data:image/png;base64,iVBORw==">"#)

        #expect(rewritten.referencedInlineContentIDs == ["aurora-logo.png"])
        #expect(
            MessageAttachmentListPolicy.listed(
                rewritten.attachments,
                referencedContentIDs: rewritten.referencedInlineContentIDs
            ).map(\.id) == ["doc"]
        )
        #expect(
            ThreadMessageAttachmentListPolicy.listed(
                rewritten.attachments,
                referencedContentIDs: rewritten.referencedInlineContentIDs
            ).map(\.id) == ["doc"]
        )
    }

    @Test("no attachments lists nothing")
    func empty() {
        #expect(ThreadMessageAttachmentListPolicy.listed([]).isEmpty)
        #expect(MessageAttachmentListPolicy.listed([]).isEmpty)
    }
}
