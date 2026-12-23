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
import CoreGraphics
import Foundation
import Testing
#if os(iOS)
import QuickLook
import SwiftUI
import UIKit
#endif

@Suite("IOSAttachmentShare")
struct IOSAttachmentShareTests {
    @Test("Sanitized share filenames neutralize traversal and preserve or infer extensions")
    func sanitizedShareFilenames() {
        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: "Quarterly Report.pdf",
                mimeType: "application/pdf"
            ) == "Quarterly Report.pdf"
        )
        let traversal = AttachmentShareStaging.sanitizedShareFilename(
            suggestedName: "../../etc/passwd",
            mimeType: "text/plain"
        )
        #expect(!traversal.contains("/"))
        #expect(!traversal.contains("\\"))
        #expect(!traversal.hasPrefix("."))
        #expect(traversal.hasSuffix(".txt"))

        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: "invoice",
                mimeType: "application/pdf"
            ) == "invoice.pdf"
        )
        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: "photo",
                mimeType: "image/png; charset=binary"
            ) == "photo.png"
        )
        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: "   ",
                mimeType: "application/octet-stream"
            ) == "attachment"
        )
        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: "..",
                mimeType: "application/pdf"
            ) == "attachment.pdf"
        )
        #expect(
            AttachmentShareStaging.sanitizedShareFilename(
                suggestedName: ".hidden.pdf",
                mimeType: "application/pdf"
            ) == "hidden.pdf"
        )
    }

    @Test("Staging writes bytes into an isolated temp directory and cleanup removes only staged files")
    func stageAndCleanupLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IOSAttachmentShareTests-\(UUID().uuidString)", isDirectory: true)
        let outsideFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("IOSAttachmentShareOutside-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outsideFile)
        }

        let payload = Data("hello attachment".utf8)
        let stagedURL = try AttachmentShareStaging.stageForShare(
            data: payload,
            filename: "notes",
            mimeType: "text/plain",
            stagingRoot: root
        )
        #expect(stagedURL.lastPathComponent == "notes.txt")
        #expect(try Data(contentsOf: stagedURL) == payload)
        let shareDir = stagedURL.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: shareDir.path))

        // Cleanup refuses to touch files outside the staging root.
        try Data("keep".utf8).write(to: outsideFile)
        AttachmentShareStaging.cleanupStagedFile(at: outsideFile, stagingRoot: root)
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))

        // Cleanup removes the staged file and its per-share folder.
        AttachmentShareStaging.cleanupStagedFile(at: stagedURL, stagingRoot: root)
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
        #expect(!FileManager.default.fileExists(atPath: shareDir.path))
    }

    @Test("Prune removes stale share staging folders while preserving recent ones")
    func pruneStaleStaging() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IOSAttachmentSharePrune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let oldURL = try AttachmentShareStaging.stageForShare(
            data: Data("old".utf8),
            filename: "old.txt",
            stagingRoot: root
        )
        let freshURL = try AttachmentShareStaging.stageForShare(
            data: Data("fresh".utf8),
            filename: "fresh.txt",
            stagingRoot: root
        )
        let oldDir = oldURL.deletingLastPathComponent()
        let freshDir = freshURL.deletingLastPathComponent()
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7200)],
            ofItemAtPath: oldDir.path
        )

        AttachmentShareStaging.pruneStaleStaging(stagingRoot: root, olderThan: 3600, now: now)
        #expect(!FileManager.default.fileExists(atPath: oldDir.path))
        #expect(FileManager.default.fileExists(atPath: freshDir.path))
    }

    @Test("Popover anchor policy returns valid non-degenerate rects for regular and empty bounds")
    func popoverAnchorPolicy() {
        let regular = IOSPopoverAnchorPolicy.sourceRect(for: CGRect(x: 0, y: 0, width: 320, height: 48))
        #expect(regular == CGRect(x: 160, y: 24, width: 1, height: 1))

        #expect(IOSPopoverAnchorPolicy.sourceRect(for: .zero) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(IOSPopoverAnchorPolicy.sourceRect(for: .null) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(IOSPopoverAnchorPolicy.sourceRect(for: .infinite) == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    #if os(iOS)
    @Test("The selected image reaches Quick Look and Share intact")
    @MainActor
    func previewAndShareImage() async throws {
        let controller = MessageAttachmentController()
        let source = MailSourceID(accountID: "a", mailboxID: "private")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).pngData { renderer in
            renderer.fill(CGRect(x: 2, y: 2, width: 8, height: 4))
        }
        let attachment = Attachment(id: "att-2", name: "PastedGraphic-2.png", mimeType: "image/png",
                                    sizeBytes: image.count, resource: "msg-1|provider-2")
        let context = MessageAttachmentController.Context(
            messageID: "msg-1", sourceID: source, isWorkBlocked: false,
            download: { file in
                #expect(file.resource == "msg-1|provider-2")
                return image
            },
            currentSelection: { (source, "msg-1") }
        )

        await controller.run(.preview, attachment: attachment, context: context)
        let url = try #require(controller.quickLookURL)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == image)
        #expect(QLPreviewController.canPreview(url as NSURL))
        controller.quickLookURL = nil
        await controller.run(.open, attachment: attachment, context: context)
        #expect(controller.quickLookURL == url)
        await controller.run(.share, attachment: attachment, context: context)
        let pending = try #require(controller.pendingShare)
        defer { controller.finishShare(pending) }
        #expect(try Data(contentsOf: pending.fileURL) == image)
        #expect(controller.error == nil)
    }

    /// How the question where to save a file ends.
    enum SaveEnding: CaseIterable, Sendable { case saved, savedAfterReaderChange, cancelled, swipedAway }

    @Test("Save asks where to put the file, and says it is saved only when it is", arguments: SaveEnding.allCases)
    @MainActor
    func save(ending: SaveEnding) async throws {
        let card = SavedCard(filename: "Receipt \(ending).pdf")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIHostingController(rootView: AnyView(MessageAttachmentsSection(
            attachments: [card.attachment], controller: card.controller, context: card.context, driveAvailable: false
        )))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await waitUntil { card.controller.window === window }

        let save = card.save()
        // The system opens the picker after a moment.
        try await waitUntil { root.presentedViewController is UIDocumentPickerViewController }
        let picker = try #require(
            root.presentedViewController as? UIDocumentPickerViewController,
            "The system does not ask where to save the file"
        )
        #expect(try card.stagedFiles().map { try Data(contentsOf: $0) } == [card.bytes])
        #expect(card.controller.saveToast == nil)

        let place = URL(fileURLWithPath: "/chosen/My receipt.pdf")
        switch ending {
        case .saved:
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [place])
        case .savedAfterReaderChange:
            card.selection.messageID = "msg-2"
            card.controller.cancelActiveDownload()
            root.rootView = AnyView(EmptyView())
            try await Task.sleep(for: .milliseconds(500))
            #expect(try card.stagedFiles().count == 1, "The open picker still needs the file")
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [place])
        case .cancelled:
            picker.delegate?.documentPickerWasCancelled?(picker)
        case .swipedAway:
            let presentation = try #require(picker.presentationController)
            try await waitUntil { presentation.delegate === picker.delegate }
            presentation.delegate?.presentationControllerDidDismiss?(presentation)
        }
        await save.value
        let isSaved = ending == .saved || ending == .savedAfterReaderChange
        #expect(card.controller.saveToast?.contains("My receipt.pdf") == (isSaved ? true : nil))
        #expect(card.controller.error == nil)
        #expect(try card.stagedFiles().isEmpty)
    }

    @Test("Save waits for a moving sheet, tries again when iOS ignores it, and asks about one file at a time")
    @MainActor
    func saveTakesTurns() async throws {
        let (first, second) = (SavedCard(filename: "First.pdf"), SavedCard(filename: "Second.pdf"))
        let (reader, sheet) = (Screen(), Screen())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = reader
        defer { window.isHidden = true }
        for card in [first, second] {
            card.controller.window = window
        }
        reader.above = sheet
        sheet.isMoving = true
        sheet.requestsToIgnore = 1

        let firstSave = first.save()
        try await waitUntil { try first.stagedFiles().count == 1 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(sheet.requests == 0, "The sheet still moves")

        sheet.isMoving = false
        try await waitUntil { sheet.above != nil }
        #expect(sheet.requests == 2)
        let firstPicker = try #require(sheet.above as? UIDocumentPickerViewController)

        let secondSave = second.save()
        try await waitUntil { try second.stagedFiles().count == 1 }
        firstPicker.delegate?.documentPicker?(firstPicker, didPickDocumentsAt: [URL(fileURLWithPath: "/chosen/First.pdf")])
        await firstSave.value
        #expect(first.controller.saveToast?.contains("First.pdf") == true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(sheet.requests == 2, "The first picker is still on screen")

        sheet.above = nil
        try await waitUntil { sheet.above != nil }
        let secondPicker = try #require(sheet.above as? UIDocumentPickerViewController)
        secondPicker.delegate?.documentPickerWasCancelled?(secondPicker)
        await secondSave.value
        #expect(second.controller.saveToast == nil)
        #expect(try (first.stagedFiles() + second.stagedFiles()).isEmpty)
        #expect(reader.requests == 0)
    }

    @Test("A save that still waits to ask ends when the reader moves to another message")
    @MainActor
    func waitingSaveEndsWithMessage() async throws {
        let card = SavedCard(filename: "Waiting.pdf")
        let (reader, sheet) = (Screen(), Screen())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = reader
        defer { window.isHidden = true }
        card.controller.window = window
        reader.above = sheet
        sheet.isMoving = true

        let save = card.save()
        try await waitUntil { try card.stagedFiles().count == 1 }
        card.selection.messageID = "msg-2"
        await save.value

        #expect(card.controller.saveToast == nil)
        #expect(try card.stagedFiles().isEmpty)
        #expect(sheet.requests == 0)
    }

    /// One attachment and the reader that shows it.
    @MainActor
    private final class SavedCard {
        @MainActor
        final class Selection { var messageID: MessageHeader.ID = "msg-1" }

        let controller = MessageAttachmentController()
        let selection = Selection()
        let bytes = Data("%PDF-1.4".utf8)
        let attachment: BrevBackend.Attachment
        let context: MessageAttachmentController.Context

        init(filename: String) {
            attachment = .init(id: "att-3", name: filename, mimeType: "application/pdf",
                               sizeBytes: bytes.count, resource: "res-3")
            context = .init(messageID: "msg-1", sourceID: nil, isWorkBlocked: false,
                            download: { [bytes] _ in bytes },
                            currentSelection: { [selection] in (nil, selection.messageID) })
        }

        func save() -> Task<Void, Never> {
            Task { await controller.run(.save, attachment: attachment, context: context) }
        }

        /// The temporary copies of this attachment.
        func stagedFiles() throws -> [URL] {
            let root = AttachmentShareStaging.defaultShareStagingRoot
            return try FileManager.default.subpathsOfDirectory(atPath: root.path)
                .filter { ($0 as NSString).lastPathComponent == attachment.name }
                .map { root.appendingPathComponent($0) }
        }
    }

    /// Stands in for what is on screen, because UIKit doesn't open sheets all the way in a test without an app.
    private final class Screen: UIViewController {
        var above: UIViewController?
        var isMoving = false
        var requestsToIgnore = 0
        private(set) var requests = 0

        override var presentedViewController: UIViewController? { above }
        override var isBeingPresented: Bool { isMoving }

        override func present(_ controller: UIViewController, animated _: Bool, completion _: (() -> Void)? = nil) {
            requests += 1
            if requests > requestsToIgnore { above = controller }
        }
    }

    @MainActor
    private func waitUntil(_ isDone: () throws -> Bool) async throws {
        for _ in 0 ..< 1800 {
            if (try? isDone()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("Nothing happened for 90 seconds")
    }
    #endif

    @Test("MessageAttachmentController stages attachment for Share and cleans up on finishShare")
    @MainActor
    func controllerShareLifecycle() async throws {
        let controller = MessageAttachmentController()
        let attachment = Attachment(
            id: "att-1",
            name: "receipt",
            mimeType: "application/pdf",
            sizeBytes: 12,
            resource: "res-1"
        )
        let expectedData = Data("%PDF-1.4".utf8)
        let context = MessageAttachmentController.Context(
            messageID: "msg-1",
            sourceID: nil,
            isWorkBlocked: false,
            download: { _ in expectedData },
            currentSelection: { (nil, "msg-1") }
        )

        await controller.run(.share, attachment: attachment, context: context)

        let pending = try #require(controller.pendingShare)
        #expect(pending.fileURL.lastPathComponent == "receipt.pdf")
        #expect(try Data(contentsOf: pending.fileURL) == expectedData)
        #expect(!controller.isBusy)
        #expect(controller.error == nil)

        controller.finishShare(pending)
        #expect(controller.pendingShare == nil)
        #expect(!FileManager.default.fileExists(atPath: pending.fileURL.path))
    }
}
