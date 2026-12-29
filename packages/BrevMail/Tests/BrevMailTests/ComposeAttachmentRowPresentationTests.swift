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

@testable import BrevMail
import Foundation
import ImageIO
import Testing

@Suite("ComposeAttachmentRowPresentation")
struct ComposeAttachmentRowPresentationTests {
    @Test("Previews of same-named files use the exact staged draft bytes and clean up independently")
    func previewIdentity() async throws {
        let a = PendingAttachment(filename: "../brief.pdf", mimeType: "application/pdf", data: Data("first".utf8))
        let b = PendingAttachment(
            filename: "../brief.pdf", mimeType: "application/pdf", data: Data("second".utf8),
            uploadedAttachmentID: "restored"
        )
        let first = try await a.stagePreview()
        defer { AttachmentShareStaging.cleanupStagedFile(at: first) }
        let second = try await b.stagePreview()
        defer { AttachmentShareStaging.cleanupStagedFile(at: second) }
        #expect(first != second)
        #expect(first.lastPathComponent == second.lastPathComponent)
        #expect(first.pathExtension == "pdf")
        #expect(try Data(contentsOf: first) == a.data)
        AttachmentShareStaging.cleanupStagedFile(at: first)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(try Data(contentsOf: second) == b.data)
    }

    @Test("failed attachment rows expose retry and remove affordances")
    func failedRowsExposeRetryAndRemove() {
        let attachment = ComposeAttachmentUploadState.markFailed(
            PendingAttachment(
                filename: "brief.pdf",
                mimeType: "application/pdf",
                data: Data("pdf".utf8)
            ),
            message: "The internet is off."
        )

        let presentation = ComposeAttachmentRowPresentation.presentation(for: attachment)

        #expect(presentation.filename == "brief.pdf")
        #expect(presentation.statusText == "Couldn't upload the file. The internet is off.")
        #expect(presentation.retryButtonTitle == "Try Again")
        #expect(presentation.removeAccessibilityLabel == "Remove brief.pdf")
    }

    @Test("uploaded attachment rows say nothing and offer no retry")
    func uploadedRowsSayNothing() {
        let attachment = ComposeAttachmentUploadState.markUploaded(
            PendingAttachment(
                filename: "sent.pdf",
                mimeType: "application/pdf",
                data: Data("pdf".utf8)
            ),
            remoteID: "remote-1"
        )

        let presentation = ComposeAttachmentRowPresentation.presentation(for: attachment)

        #expect(presentation.statusText == nil)
        #expect(presentation.retryButtonTitle == nil)
        #expect(presentation.removeAccessibilityLabel == "Remove sent.pdf")
    }

    @Test("a picture has a small preview, another file has none")
    func thumbnail() async throws {
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))

        let picture = PendingAttachment(filename: "Cabin.png", mimeType: "image/png", data: data as Data)
        let small = try #require(await picture.thumbnail(pixels: 80))
        #expect(small.width == 80)
        #expect(small.height == 40)

        let file = PendingAttachment(filename: "Brief.pdf", mimeType: "application/pdf", data: Data("pdf".utf8))
        #expect(!file.isImage)
        #expect(await file.thumbnail(pixels: 80) == nil)
    }
}
