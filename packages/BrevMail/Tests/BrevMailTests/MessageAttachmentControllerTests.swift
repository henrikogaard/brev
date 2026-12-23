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

/// The attachment actions of a message through the controller that the reader uses (#284, #3).
/// No test opens a panel, a window or another app.
@Suite("MessageAttachmentController")
@MainActor
struct MessageAttachmentControllerTests {
    private static let source = MailSourceID(accountID: "acct", mailboxID: "inbox")
    private static let other = MailSourceID(accountID: "acct", mailboxID: "shared")

    /// The message the reader shows, and a server that can be made to wait.
    @MainActor
    private final class Reader {
        var messageID: String? = "m1"
        var sourceID = source
        var files: [String: Result<Data, any Error>] = [:]
        private(set) var downloads: [String] = []
        private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
        private var held: Set<String> = []

        func hold(_ id: String) { held.insert(id) }

        func release(_ id: String) {
            held.remove(id)
            waiting.removeValue(forKey: id)?.resume()
        }

        func untilWaiting(_ id: String) async throws {
            for _ in 0 ..< 500 where waiting[id] == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(waiting[id] != nil, "\(id) was never asked for")
        }

        private func bytes(_ id: String) async throws -> Data {
            downloads.append(id)
            if held.contains(id) { await withCheckedContinuation { waiting[id] = $0 } }
            let file = try #require(files[id])
            return try file.get()
        }

        func context(blocked: Bool = false) -> MessageAttachmentController.Context {
            MessageAttachmentController.Context(
                messageID: messageID ?? "", sourceID: sourceID, isWorkBlocked: blocked,
                download: { [weak self] file in
                    guard let self else { throw CancellationError() }
                    return try await bytes(file.id)
                },
                currentSelection: { [weak self] in (self?.sourceID, self?.messageID) }
            )
        }
    }

    private static func attachment(
        _ id: String, name: String = "Report \(UUID().uuidString).pdf", type: String = "application/pdf",
        resource: String? = "part"
    ) -> BrevBackend.Attachment {
        Attachment(id: id, name: name, mimeType: type, sizeBytes: 3, resource: resource)
    }

    private static func delete(_ url: URL?) {
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AttachmentController-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Preview shows the bytes of the chosen attachment, also when two share a name")
    func previewBytes() async throws {
        let reader = Reader()
        reader.files = ["a": .success(Data("first".utf8)), "b": .success(Data("second".utf8))]
        let controller = MessageAttachmentController()
        let name = "Scan \(UUID().uuidString).pdf"

        await controller.run(.preview, attachment: Self.attachment("a", name: name), context: reader.context())
        let first = try #require(controller.quickLookURL)
        defer { Self.delete(first) }
        await controller.run(.preview, attachment: Self.attachment("b", name: name), context: reader.context())
        let second = try #require(controller.quickLookURL)
        defer { Self.delete(second) }

        #expect(first.lastPathComponent == name)
        #expect(second.pathExtension == "pdf")
        #expect(try Data(contentsOf: first) == Data("first".utf8))
        #expect(try Data(contentsOf: second) == Data("second".utf8))
        #expect(!controller.isBusy)
        #expect(controller.error == nil)

        // The file is already here, so a new preview does not download it again.
        await controller.run(.preview, attachment: Self.attachment("a", name: name), context: reader.context())
        #expect(controller.quickLookURL == first)
        #expect(reader.downloads == ["a", "b"])
    }

    @Test("A download for a message the reader has left is dropped, and the next message gets its own file")
    func messageChangesDuringDownload() async throws {
        let reader = Reader()
        reader.files = ["old": .success(Data("old".utf8)), "new": .success(Data("new".utf8))]
        reader.hold("old")
        reader.hold("new")
        let controller = MessageAttachmentController()
        let old = Self.attachment("old")
        let oldContext = reader.context()
        let first = Task { await controller.run(.preview, attachment: old, context: oldContext) }
        try await reader.untilWaiting("old")
        #expect(controller.downloadingAttachmentID == "old")

        // The reader does this when another message is selected.
        reader.messageID = "m2"
        controller.cancelActiveDownload()
        #expect(!controller.isBusy)
        let newContext = reader.context()
        let second = Task { await controller.run(.preview, attachment: Self.attachment("new"), context: newContext) }
        try await reader.untilWaiting("new")

        reader.release("old")
        await first.value
        #expect(controller.quickLookURL == nil)
        #expect(controller.downloadingAttachmentID == "new")

        reader.release("new")
        await second.value
        let shown = try #require(controller.quickLookURL)
        defer { Self.delete(shown) }
        #expect(try Data(contentsOf: shown) == Data("new".utf8))
        #expect(!controller.isBusy)
        #expect(controller.error == nil)
    }

    @Test("A failed download for a message the reader has left shows no error on the next one")
    func lateFailure() async throws {
        let reader = Reader()
        reader.files = ["old": .failure(MailBackendError.network(underlying: "offline"))]
        reader.hold("old")
        let controller = MessageAttachmentController()
        let context = reader.context()
        let run = Task { await controller.run(.preview, attachment: Self.attachment("old"), context: context) }
        try await reader.untilWaiting("old")
        reader.messageID = "m2"
        controller.cancelActiveDownload()
        reader.release("old")
        await run.value
        #expect(controller.error == nil)
        #expect(!controller.isBusy)
    }

    @Test("A card in a conversation drops a late attachment only when the reader shows another conversation")
    func lateAttachmentInConversation() throws {
        let headers = try #require(MockBackend.previewMessages["inbox"]).prefix(3)
        let source = MailSourceID(accountID: BrevAccount.preview.id, mailboxID: "second")
        let navigation = MailNavigationState(selectedSourceID: source, selectedMessageID: headers[1].id)
        let backend = MockBackend(account: .preview)
        let conversation = ThreadConversationView(
            threadHeaders: Array(headers.prefix(2)), backend: backend, sourceID: source, navigation: navigation
        )
        let card = ThreadMessageCard(
            header: headers[0], isExpanded: true, backend: backend, sourceID: source,
            isInReader: conversation.isInReader, onToggle: {}
        )
        let shown = card.attachmentContext.currentSelection
        #expect(shown().messageID == headers[0].id, "Another message of the conversation is selected")
        navigation.selectedMessageID = nil
        #expect(shown().messageID == headers[0].id, "The list is on screen, and no other message")
        // A reply arrives during the download and is selected. The card was drawn before that.
        let reply = MessageHeader(
            id: "reply", threadID: headers[0].threadID, folderID: headers[0].folderID, from: headers[0].from,
            subject: headers[0].subject, snippet: "", date: .now
        )
        navigation.currentFolderHeaders = headers + [reply]
        navigation.selectedMessageID = reply.id
        #expect(shown().messageID == headers[0].id, "The conversation has a message that the card doesn't know")
        navigation.selectedMessageID = headers[2].id
        #expect(shown().messageID == nil)
        navigation.selectedMessageID = headers[0].id
        navigation.selectedSourceID = MailSourceID(accountID: "other", mailboxID: "second")
        #expect(shown().messageID == nil)
    }

    @Test("An unavailable or too large attachment says why, gives no file and can be tried again", arguments: [
        MailBackendError.notFound(id: "a"),
        // What the Gmail transport says when a file is over its size limit.
        MailBackendError.backendSpecific(message: "Gmail returned more data than allowed (limit 37748736 bytes).")
    ])
    func failedDownload(error: MailBackendError) async throws {
        let reader = Reader()
        reader.files = ["a": .failure(error)]
        let controller = MessageAttachmentController()
        let file = Self.attachment("a", name: "Film.mov", type: "video/quicktime")

        var actions: [MessageAttachmentActionKind] = [.preview, .save, .open, .saveToDrive]
        #if os(iOS)
        actions.append(.share)
        #endif
        for action in actions {
            #if os(macOS)
            controller.chooseSaveDestination = { _ in
                Issue.record("Asked where to save a file that was never downloaded")
                return nil
            }
            controller.fileOpener = { _ in
                Issue.record("Opened a file that was never downloaded")
                return false
            }
            #endif
            controller.error = nil
            await controller.run(action, attachment: file, context: reader.context())
            #expect(controller.error == MessageDetailPresentation.attachmentDownloadErrorStatus(
                filename: "Film.mov", error: error
            ))
            #expect(controller.error?.isDismissible == true)
            #expect(!controller.isBusy)
        }
        #expect(controller.quickLookURL == nil)
        #expect(controller.pendingDriveSave == nil)
        #expect(controller.saveToast == nil)

        reader.files = ["a": .success(Data("ok".utf8))]
        await controller.run(.preview, attachment: file, context: reader.context())
        defer { Self.delete(controller.quickLookURL) }
        let shown = try #require(controller.quickLookURL)
        #expect(try Data(contentsOf: shown) == Data("ok".utf8))
        #expect(controller.error == nil)
    }

    @Test("An attachment without a server part, or a blocked reader, starts no download")
    func nothingToDownload() async {
        let reader = Reader()
        reader.files = ["a": .success(Data("a".utf8))]
        let controller = MessageAttachmentController()
        await controller.run(.preview, attachment: Self.attachment("a", resource: nil), context: reader.context())
        await controller.run(.preview, attachment: Self.attachment("a"), context: reader.context(blocked: true))
        #expect(reader.downloads.isEmpty)
        #expect(controller.quickLookURL == nil)
        #expect(!controller.isBusy)
    }

    #if os(macOS)
    @Test("Save writes the bytes to the chosen place, over an older file, and says so")
    func save() async throws {
        let folder = try Self.folder()
        defer { Self.delete(folder) }
        let destination = folder.appendingPathComponent("My report.pdf")
        try Data("older and longer".utf8).write(to: destination)
        let reader = Reader()
        reader.files = ["a": .success(Data("new".utf8))]
        let controller = MessageAttachmentController()
        var suggested: [String] = []
        controller.chooseSaveDestination = {
            suggested.append($0)
            return destination
        }

        await controller.run(.save, attachment: Self.attachment("a", name: "Q3/report.pdf"), context: reader.context())
        #expect(suggested == ["Q3_report.pdf"])
        #expect(try Data(contentsOf: destination) == Data("new".utf8))
        #expect(controller.saveToast?.contains("Q3_report.pdf") == true)
        #expect(controller.error == nil)
        #expect(!controller.isBusy)
    }

    @Test("A cancelled save writes nothing and reports neither a save nor an error")
    func cancelledSave() async throws {
        let reader = Reader()
        reader.files = ["a": .success(Data("new".utf8))]
        let controller = MessageAttachmentController()
        var questions = 0
        controller.chooseSaveDestination = { _ in
            questions += 1
            return nil
        }
        await controller.run(.save, attachment: Self.attachment("a"), context: reader.context())
        #expect(questions == 1)
        #expect(controller.saveToast == nil)
        #expect(controller.error == nil)
        #expect(!controller.isBusy)
    }

    @Test("A save that cannot be written tells the reader")
    func failedSave() async throws {
        let folder = try Self.folder()
        defer { Self.delete(folder) }
        let reader = Reader()
        reader.files = ["a": .success(Data("new".utf8))]
        let controller = MessageAttachmentController()
        controller.chooseSaveDestination = { _ in folder.appendingPathComponent("gone/report.pdf") }
        await controller.run(.save, attachment: Self.attachment("a", name: "report.pdf"), context: reader.context())
        #expect(controller.saveToast == nil)
        #expect(controller.error?.message.contains("report.pdf") == true)
        #expect(controller.error?.isDismissible == true)
        #expect(!controller.isBusy)
    }

    @Test("Open hands the downloaded file to its app")
    func open() async throws {
        let reader = Reader()
        reader.files = ["a": .success(Data("bytes".utf8))]
        let controller = MessageAttachmentController()
        var opened: [URL] = []
        controller.fileOpener = {
            opened.append($0)
            return true
        }
        await controller.run(.open, attachment: Self.attachment("a", name: "Notes.txt"), context: reader.context())
        let file = try #require(opened.first)
        defer { Self.delete(file) }
        #expect(opened.count == 1)
        #expect(file.pathExtension == "txt")
        #expect(try Data(contentsOf: file) == Data("bytes".utf8))
        #expect(controller.quickLookURL == nil)
    }
    #endif

    @Test("Save to Drive stages the name, the type and the bytes of the attachment", arguments: [
        ("text/csv", "text/csv"), ("", "application/octet-stream")
    ])
    func stagesForDrive(type: String, staged: String) async throws {
        let reader = Reader()
        reader.files = ["a": .success(Data("a,b".utf8)), "b": .success(Data("c,d".utf8))]
        let controller = MessageAttachmentController()
        let file = Self.attachment("a", name: "Q3/numbers.csv", type: type)
        await controller.run(.saveToDrive, attachment: file, context: reader.context())
        let pending = try #require(controller.pendingDriveSave)
        defer { Self.delete(pending.payload.fileURL) }
        #expect(pending.isValid())
        #expect(pending.payload.isStaged)
        #expect(pending.payload.filename == "Q3/numbers.csv")
        #expect(pending.payload.mimeType == staged)
        #expect(try await pending.payload.uploadBytes() == Data("a,b".utf8))
        #expect(controller.error == nil)
        #expect(!controller.isBusy)

        // Another message or mailbox closes the sheet and lets go of the file.
        reader.sourceID = Self.other
        #expect(!pending.isValid())
        controller.cancelActiveDownload()
        #expect(controller.pendingDriveSave == nil)
        #expect(!pending.payload.isStaged)
    }

    @Test("Save to Drive stages nothing when another message or mailbox is selected meanwhile", arguments: [true, false])
    func driveSelectionChanges(sameMessageID: Bool) async throws {
        let reader = Reader()
        reader.files = ["a": .success(Data("a,b".utf8))]
        reader.hold("a")
        let controller = MessageAttachmentController()
        let context = reader.context()
        let run = Task { await controller.run(.saveToDrive, attachment: Self.attachment("a"), context: context) }
        try await reader.untilWaiting("a")
        // Two mailboxes can use the same message ID.
        if sameMessageID { reader.sourceID = Self.other } else { reader.messageID = "m2" }
        reader.release("a")
        await run.value
        #expect(controller.pendingDriveSave == nil)
        #expect(controller.error == nil)
    }
}
