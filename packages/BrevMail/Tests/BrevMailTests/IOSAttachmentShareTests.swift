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
    enum SaveEnding: CaseIterable, Sendable { case saved, cancelled, messageChanged }

    @Test("Save asks where to put the file, also above another sheet, and says it is saved only when it is",
          arguments: SaveEnding.allCases, [false, true])
    @MainActor
    func save(ending: SaveEnding, isBelowSheet: Bool) async throws {
        let controller = MessageAttachmentController()
        let bytes = Data("%PDF-1.4".utf8)
        let attachment = Attachment(id: "att-3", name: "receipt.pdf", mimeType: "application/pdf",
                                    sizeBytes: bytes.count, resource: "res-3")
        let context = MessageAttachmentController.Context(
            messageID: "msg-1", sourceID: nil, isWorkBlocked: false,
            download: { _ in bytes }, currentSelection: { (nil, "msg-1") }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIHostingController(rootView: MessageAttachmentsSection(
            attachments: [attachment], controller: controller, context: context, driveAvailable: false
        ))
        window.rootViewController = root
        // The test process has no app that runs the animations of sheets.
        UIView.setAnimationsEnabled(false)
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
            UIView.setAnimationsEnabled(true)
        }
        // The user taps Save in a reader that is on screen, and the sheet comes up after that.
        try await waitUntil { !root.children.isEmpty }
        if isBelowSheet {
            let sheet = UIViewController()
            root.present(sheet, animated: false)
            try await waitUntil { sheet.viewIfLoaded?.window != nil && !sheet.isBeingPresented }
        }

        await controller.run(.save, attachment: attachment, context: context)
        let staged = try #require(controller.pendingSave).fileURL
        #expect(staged.lastPathComponent == "receipt.pdf")
        #expect(try Data(contentsOf: staged) == bytes)
        #expect(controller.saveToast == nil)

        func onScreen() -> [UIViewController] {
            Array(sequence(first: root as UIViewController) { $0.presentedViewController })
        }
        func openPicker() -> UIDocumentPickerViewController? { onScreen().last as? UIDocumentPickerViewController }
        try await waitUntil { openPicker() != nil }
        let picker = try #require(openPicker(), """
        The system does not ask where to save the file. Reader parts: \(root.children.count). On screen: \(onScreen().map {
            "\(type(of: $0)), in window: \($0.viewIfLoaded?.window != nil), opening: \($0.isBeingPresented)"
        })
        """)
        #expect(onScreen().count == (isBelowSheet ? 3 : 2))

        switch ending {
        case .saved:
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/chosen/My receipt.pdf")])
        case .cancelled:
            picker.delegate?.documentPickerWasCancelled?(picker)
        case .messageChanged:
            controller.cancelActiveDownload()
            try await waitUntil { openPicker() == nil }
            #expect(openPicker() == nil, "In window: \(picker.view.window != nil), closing: \(picker.isBeingDismissed)")
            #expect(onScreen().count == (isBelowSheet ? 2 : 1), "Only the picker closes")
        }
        #expect(controller.saveToast?.contains("My receipt.pdf") == (ending == .saved ? true : nil))
        #expect(controller.error == nil)
        #expect(controller.pendingSave == nil)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @MainActor
    private func waitUntil(_ isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() {
            try await Task.sleep(for: .milliseconds(50))
        }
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
