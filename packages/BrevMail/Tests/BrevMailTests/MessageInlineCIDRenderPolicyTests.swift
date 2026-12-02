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

@Suite("MessageInlineCIDRenderPolicy")
struct MessageInlineCIDRenderPolicyTests {
    private static let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
    private static let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0])
    private static let gifBytes = Data([0x47, 0x49, 0x46, 0x38])
    private static let webpBytes = Data([0x52, 0x49, 0x46, 0x46])

    private static func attachment(
        id: String,
        name: String,
        mimeType: String,
        isInline: Bool = false,
        contentID: String? = nil,
        resource: String? = "res"
    ) -> BrevBackend.Attachment {
        BrevBackend.Attachment(
            id: id,
            name: name,
            mimeType: mimeType,
            sizeBytes: 128,
            isInline: isInline,
            contentID: contentID,
            resource: resource
        )
    }

    @Test("rewrites matching CID image sources to data URLs")
    func rewritesMatchingCIDImageSourcesToDataURLs() {
        let html = #"<p>Hello<img src="cid:hero-image@example.org"></p>"#
        let rewritten = MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: html,
            payloads: [
                MessageInlineCIDImagePayload(
                    contentID: "hero-image@example.org",
                    mimeType: "image/png",
                    data: Self.pngBytes
                ),
            ]
        )

        #expect(rewritten == #"<p>Hello<img src="data:image/png;base64,iVBORw=="></p>"#)
    }

    @Test("rewrites single-quoted, whitespace-padded, unquoted, and self-closing CID src attributes")
    func rewritesQuotedWhitespaceAndUnquotedCIDSources() {
        let html = """
        <img src="  cid:logo@example.org  ">
        <img src=' cid:Hero%40Example.org '>
        <img src=cid:aurora-logo.png alt="Aurora">
        <img src=CID:logo@example.org/>
        <img data-src="cid:logo@example.org">
        """
        let rewritten = MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: html,
            payloads: [
                MessageInlineCIDImagePayload(
                    contentID: "<logo@example.org>",
                    mimeType: "image/png",
                    data: Self.pngBytes
                ),
                MessageInlineCIDImagePayload(
                    contentID: "hero@example.org",
                    mimeType: "image/jpeg; name=\"hero.jpg\"",
                    data: Self.jpegBytes
                ),
                MessageInlineCIDImagePayload(
                    contentID: "aurora-logo.png",
                    mimeType: "image/png",
                    data: Self.pngBytes
                ),
            ]
        )

        let expectedPNG = "data:image/png;base64,\(Self.pngBytes.base64EncodedString())"
        let expectedJPEG = "data:image/jpeg;base64,\(Self.jpegBytes.base64EncodedString())"
        #expect(rewritten.contains(#"<img src="\#(expectedPNG)">"#))
        #expect(rewritten.contains(#"<img src='\#(expectedJPEG)'>"#))
        #expect(rewritten.contains(#"<img src="\#(expectedPNG)" alt="Aurora">"#))
        #expect(rewritten.contains(#"<img src="\#(expectedPNG)"/>"#))
        #expect(rewritten.contains(#"<img data-src="cid:logo@example.org">"#))
    }

    @Test("ignores non image CID payloads")
    func ignoresNonImageCIDPayloads() {
        let html = #"<img src="cid:notes@example.org">"#
        let rewritten = MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: html,
            payloads: [
                MessageInlineCIDImagePayload(
                    contentID: "notes@example.org",
                    mimeType: "text/plain",
                    data: Data("hello".utf8)
                ),
            ]
        )

        #expect(rewritten == html)
    }

    @Test("resolves referenced CID attachments even when marked non-inline and skips unreferenced parts")
    func resolvesNonInlineReferencedCIDAndSkipsUnreferencedDownloads() async {
        let html = #"<p><img src=cid:aurora-logo.png></p>"#
        let attachments = [
            Self.attachment(
                id: "aurora",
                name: "aurora-logo.png",
                mimeType: "image/png",
                isInline: false,
                contentID: "aurora-logo.png",
                resource: "imap-part:aurora"
            ),
            Self.attachment(
                id: "unused-inline",
                name: "spacer.png",
                mimeType: "image/png",
                isInline: true,
                contentID: "spacer@example.org",
                resource: "imap-part:spacer"
            ),
            Self.attachment(
                id: "pdf",
                name: "receipt.pdf",
                mimeType: "application/pdf",
                isInline: false,
                contentID: "receipt@example.org",
                resource: "imap-part:pdf"
            ),
        ]

        var downloadedIDs: [String] = []
        let rewritten = await MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: html,
            attachments: attachments
        ) { attachment in
            downloadedIDs.append(attachment.id)
            return Self.pngBytes
        }

        #expect(downloadedIDs == ["aurora"])
        #expect(rewritten == #"<p><img src="data:image/png;base64,iVBORw=="></p>"#)
    }

    @Test("infers safe raster MIME types from generic octet-stream or empty MIME types, never SVG")
    func infersSafeRasterMIMETypesOnly() async throws {
        let html = """
        <img src="cid:png-id">
        <img src="cid:jpg-id">
        <img src="cid:jpeg-id">
        <img src="cid:gif-id">
        <img src="cid:webp-id">
        <img src="cid:svg-id">
        """
        let attachments = [
            Self.attachment(id: "png", name: "logo.PNG", mimeType: "application/octet-stream", contentID: "png-id"),
            Self.attachment(id: "jpg", name: "photo.jpg", mimeType: "", contentID: "jpg-id"),
            Self.attachment(id: "jpeg", name: "banner.jpeg", mimeType: "application/octet-stream", contentID: "jpeg-id"),
            Self.attachment(id: "gif", name: "anim.gif", mimeType: "application/octet-stream", contentID: "gif-id"),
            Self.attachment(id: "webp", name: "hero.webp", mimeType: "", contentID: "webp-id"),
            Self.attachment(id: "svg", name: "vector.svg", mimeType: "application/octet-stream", contentID: "svg-id"),
        ]

        var downloadedIDs: [String] = []
        let rewritten = await MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: html,
            attachments: attachments
        ) { attachment in
            downloadedIDs.append(attachment.id)
            switch attachment.id {
            case "png": return Self.pngBytes
            case "jpg", "jpeg": return Self.jpegBytes
            case "gif": return Self.gifBytes
            case "webp": return Self.webpBytes
            default: return Data("<svg/>".utf8)
            }
        }

        #expect(downloadedIDs == ["png", "jpg", "jpeg", "gif", "webp"])
        let unwrapped = try #require(rewritten)
        #expect(unwrapped.contains("data:image/png;base64,"))
        #expect(unwrapped.contains("data:image/jpeg;base64,"))
        #expect(unwrapped.contains("data:image/gif;base64,"))
        #expect(unwrapped.contains("data:image/webp;base64,"))
        #expect(unwrapped.contains(#"<img src="cid:svg-id">"#))
        #expect(!unwrapped.contains("image/svg+xml"))
    }

    @Test("legacy payloads(from:download:) preserves inline-only image selection")
    func legacyPayloadsPreservesInlineOnlyBehavior() async {
        let attachments = [
            Self.attachment(id: "inline", name: "logo.png", mimeType: "image/png", isInline: true, contentID: "logo@x"),
            Self.attachment(id: "non-inline", name: "photo.png", mimeType: "image/png", isInline: false, contentID: "photo@x"),
        ]

        let payloads = await MessageInlineCIDRenderPolicy.payloads(from: attachments) { _ in
            Self.pngBytes
        }

        #expect(payloads.map(\.contentID) == ["logo@x"])
        #expect(payloads.map(\.mimeType) == ["image/png"])
    }
}
