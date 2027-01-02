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
#if os(macOS)
import AppKit
import SwiftUI
#endif

@Suite("GoogleDriveSave")
@MainActor
struct GoogleDriveSaveTests {
    #if os(macOS)
    @Test("short Drive sheet content keeps its title at the top")
    func shortContentKeepsTitleAtTop() async throws {
        let view = GoogleDriveSheetChrome(title: "Save to Google Drive") {
            Button("Close", action: {})
        }
        let rect = CGRect(x: 100, y: 100, width: 560, height: 420)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let title = try await MailHostedControl.element(in: window, containing: "Save to Google Drive")
        let topInset = window.frame.maxY - title.frame.maxY
        #expect(title.frame.height > 0)
        #expect((0 ..< 48).contains(topInset))
    }

    @Test("Drive conflict alert offers Keep Both and protects the original event file")
    func conflictAlertActions() async throws {
        for isOriginal in [true, false] {
            let payload = GoogleDriveStagedPayload(
                filename: "Agenda.pdf", mimeType: "application/pdf", bytes: Data([1]), sourceFileID: "original"
            )
            let model = GoogleDriveSaveModel(accountID: "acct1", payload: payload, feature: .testing())
            let view = ProgressView()
                .frame(width: 560, height: 420)
                .modifier(GoogleDriveConflictAlert(model: model))
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.isReleasedWhenClosed = false
            window.orderBack(nil)
            defer { window.close() }

            model.conflict = GoogleDriveClient.File(
                id: isOriginal ? "original" : "copy", name: "Agenda.pdf", mimeType: "application/pdf"
            )
            let deadline = ContinuousClock.now + .seconds(5)
            while window.attachedSheet == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let sheet = try #require(window.attachedSheet)
            _ = try await MailHostedControl.element(
                in: sheet, containing: "with a new name", role: .staticText
            )
            _ = try await MailHostedControl.element(in: sheet, containing: "Keep Both", role: .button)
            _ = try await MailHostedControl.element(in: sheet, containing: "Cancel", role: .button)
            let replace = MailHostedControl.find(in: sheet.contentView, containing: "Replace", role: .button)
            #expect((replace != nil) == !isOriginal)
        }
    }
    #endif

    @Test("a file-backed save opens the picker without reading bytes and releases its URL on clear")
    func deferredAttachmentRead() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let payload = GoogleDriveStagedPayload(filename: "note.txt", mimeType: "text/plain", fileURL: url)
        #expect(payload.isStaged)
        #expect(payload.bytes == nil)
        await #expect(throws: GoogleDriveSaveError.payloadUnavailable) { try await payload.uploadBytes() }
        let bytes = Data("note".utf8)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await payload.uploadBytes() == bytes)
        payload.clear()
        #expect(!payload.isStaged)
        #expect(payload.fileURL == nil)
    }

    @Test("a missing staged file closes the picker and asks for a fresh save")
    func missingStagedFileEndsPicker() async {
        let payload = GoogleDriveStagedPayload(filename: "note.txt", mimeType: "text/plain",
                                               fileURL: FileManager.default.temporaryDirectory
                                                   .appendingPathComponent(UUID().uuidString))
        let files = RecordingDriveFiles(metadata: .init(id: "new", name: "note.txt", mimeType: "text/plain"))
        let model = GoogleDriveSaveModel(accountID: "acct1", payload: payload, files: files, feature: .testing())
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(.init(id: "folder", name: "Folder", mimeType: "application/vnd.google-apps.folder", isFolder: true),
                           pickerToken: model.pickerOperationToken)
        await waitUntil { model.errorMessage != nil }
        #expect(model.phase == .payloadUnavailable)
        #expect(model.errorMessage == GoogleDriveSaveError.payloadUnavailable.errorDescription)
        #expect(model.pickerOperationToken == nil)
        #expect(await files.counts().create == 0)
    }

    @Test("folder picks must be non-empty folders")
    func folderValidation() {
        #expect(
            GoogleDriveSaveModel.isValidFolder(
                GoogleDrivePick(
                    id: "folder",
                    name: "Folder",
                    mimeType: "application/vnd.google-apps.folder",
                    isFolder: true
                )
            )
        )
        #expect(
            !GoogleDriveSaveModel.isValidFolder(
                GoogleDrivePick(
                    id: "",
                    name: "Folder",
                    mimeType: "application/vnd.google-apps.folder",
                    isFolder: true
                )
            )
        )
        #expect(
            !GoogleDriveSaveModel.isValidFolder(
                GoogleDrivePick(
                    id: "../root",
                    name: "Folder",
                    mimeType: "application/vnd.google-apps.folder",
                    isFolder: true
                )
            )
        )
        #expect(
            !GoogleDriveSaveModel.isValidFolder(
                GoogleDrivePick(
                    id: "file",
                    name: "File",
                    mimeType: "application/pdf"
                )
            )
        )
    }

    @Test("the original event file can never be replaced")
    func originalFileCannotBeReplaced() {
        #expect(
            !GoogleDriveSaveModel.canReplace(
                conflictID: "source",
                originalFileID: "source"
            )
        )
        #expect(
            GoogleDriveSaveModel.canReplace(
                conflictID: "other",
                originalFileID: "source"
            )
        )
    }

    @Test("a validated folder gets a new copy under that folder ID")
    func createInSelectedFolder() async throws {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "new",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            )
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1])
            ),
            files: files,
            feature: .testing()
        )
        let folder = GoogleDrivePick(
            id: "folder-1",
            name: "Events",
            mimeType: "application/vnd.google-apps.folder",
            isFolder: true
        )
        #expect(try await model.inspectFolder(folder) == nil)
        _ = try await model.upload(folderID: folder.id, replacing: nil)
        let counts = await files.counts()
        #expect(counts.create == 1)
        #expect(counts.update == 0)
        #expect(counts.lastAccountID == "acct1")
        #expect(counts.lastFolderID == "folder-1")
    }

    @Test("replacing the source file is rejected by the model")
    func sourceFileCannotBeOverwritten() async {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "source",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            )
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1]),
                sourceFileID: "source"
            ),
            files: files,
            feature: .testing()
        )
        await #expect(throws: GoogleDriveSaveError.cannotReplaceSource) {
            try await model.upload(folderID: "folder-1", replacing: "source")
        }
        let counts = await files.counts()
        #expect(counts.update == 0)
        #expect(counts.lastReplacedID == nil)
    }

    @Test("ordinary conflicts can be replaced explicitly")
    func replacesBrevCopy() async throws {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "replacement",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            conflict: GoogleDriveClient.File(
                id: "brev-copy",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            )
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1])
            ),
            files: files,
            feature: .testing()
        )
        let folder = GoogleDrivePick(
            id: "folder-1",
            name: "Events",
            mimeType: "application/vnd.google-apps.folder",
            isFolder: true
        )
        let found = try await model.inspectFolder(folder)
        let conflict = try #require(found)
        _ = try await model.upload(folderID: folder.id, replacing: conflict.id)
        let counts = await files.counts()
        #expect(counts.update == 1)
        #expect(counts.lastReplacedID == "brev-copy")
        #expect(model.progress == 1)
    }

    @Test("a picked conflict replacement survives alert dismissal")
    func pickedConflictReplacementCannotBeCancelledByDismissal() async throws {
        let conflict = GoogleDriveClient.File(
            id: "brev-copy",
            name: "Agenda.pdf",
            mimeType: "application/pdf"
        )
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "replacement",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            conflict: conflict
        )
        var savedFileID: String?
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1])
            ),
            files: files,
            feature: .testing(),
            onSaved: { savedFileID = $0.id }
        )
        let folder = GoogleDrivePick(
            id: "folder-1",
            name: "Events",
            mimeType: "application/vnd.google-apps.folder",
            isFolder: true
        )

        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(folder, pickerToken: model.pickerOperationToken)
        await waitUntil { model.phase == .conflict(conflict) }
        model.replaceConflict()
        model.cancelConflict()
        await waitUntil { model.phase == .finished }

        #expect(await files.counts().update == 1)
        #expect(savedFileID == "replacement")
        #expect(model.payload.bytes == nil)
    }

    @Test("Keep Both creates rather than replacing a conflict")
    func keepsBothFiles() async {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "new",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            conflict: GoogleDriveClient.File(
                id: "brev-copy",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            )
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1])
            ),
            files: files,
            feature: .testing()
        )
        let folder = GoogleDrivePick(
            id: "folder-1",
            name: "Events",
            mimeType: "application/vnd.google-apps.folder",
            isFolder: true
        )
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(folder, pickerToken: model.pickerOperationToken)
        await waitUntil {
            if case .conflict = model.phase { return true }
            return false
        }
        model.keepBoth()
        model.cancelConflict()
        await waitUntil { model.phase == .finished }

        let counts = await files.counts()
        #expect(counts.create == 1)
        #expect(counts.update == 0)
        #expect(model.payload.bytes == nil)
    }

    @Test("cancelling a conflict waits for the user instead of opening Google again")
    func cancelledConflict() async {
        let conflict = GoogleDriveClient.File(id: "brev-copy", name: "Agenda.pdf", mimeType: "application/pdf")
        let files = RecordingDriveFiles(metadata: conflict, conflict: conflict)
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(filename: "Agenda.pdf", mimeType: "application/pdf", bytes: Data([1])),
            files: files, feature: .testing()
        )
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(.init(id: "folder", name: "Events", mimeType: "application/vnd.google-apps.folder", isFolder: true))
        await waitUntil { model.phase == .conflict(conflict) }

        model.cancelConflict()

        #expect(model.phase == .retry)
        #expect(model.conflict == nil && model.errorMessage == nil && model.pickerOperationToken == nil)
        #expect(model.payload.isStaged)
        #expect(await files.counts().create == 0)
    }

    @Test("Losing Drive access before or during a folder lookup returns to opt-in", arguments: [false, true])
    func revokedFolderGrant(duringLookup: Bool) async throws {
        let gate = duringLookup ? GoogleDriveSaveTestGate() : nil
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(id: "file", name: "Agenda.pdf", mimeType: "application/pdf"),
            lookupGate: gate
        )
        let payload = GoogleDriveStagedPayload(filename: "Agenda.pdf", mimeType: "application/pdf", bytes: Data([1]))
        let feature = GoogleDriveFeature.testing()
        let model = GoogleDriveSaveModel(accountID: "acct1", payload: payload, files: files, feature: feature)
        let folder = GoogleDrivePick(id: "folder", name: "Events", mimeType: "application/vnd.google-apps.folder", isFolder: true)
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        let firstToken = try #require(model.pickerOperationToken)
        if let gate {
            model.pickedFolder(folder, pickerToken: firstToken)
            await gate.waitUntilEntered()
            feature.disable(accountID: "acct1")
            await gate.release()
        } else {
            feature.disable(accountID: "acct1")
            model.pickedFolder(folder, pickerToken: firstToken)
        }
        await waitUntil { model.phase != .working }
        try #require(model.phase == .optIn)
        #expect(model.errorMessage == GoogleDriveClient.DriveError.authenticationRequired.errorDescription)
        #expect(model.conflict == nil && model.progress == nil && model.pickerOperationToken == nil)
        #expect(payload.bytes == Data([1]))
        let counts = await files.counts()
        #expect(counts.existingFile == (duringLookup ? 1 : 0))
        #expect(counts.create == 0 && counts.update == 0)

        model.enable()
        await waitUntil { model.pickerOperationToken != nil }
        let secondToken = try #require(model.pickerOperationToken)
        #expect(secondToken != firstToken)
        #expect(model.errorMessage == nil)
        model.pickedFolder(folder, pickerToken: firstToken)
        #expect(model.pickerOperationToken == secondToken)
        model.pickedFolder(folder, pickerToken: secondToken)
        await waitUntil { model.phase == .finished }
        #expect(await files.counts().create == 1)
        #expect(payload.bytes == nil)
    }

    @Test("Only grant failures require a new picker authorization", arguments: [true, false])
    func rejectedDriveUpload(grantRejected: Bool) async {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(id: "file", name: "Agenda.pdf", mimeType: "application/pdf"),
            uploadError: grantRejected ? .authenticationRequired : .invalidResponse
        )
        let payload = GoogleDriveStagedPayload(filename: "Agenda.pdf", mimeType: "application/pdf", bytes: Data([1]))
        let model = GoogleDriveSaveModel(accountID: "acct1", payload: payload, files: files, feature: .testing())
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(GoogleDrivePick(
            id: "folder", name: "Events", mimeType: "application/vnd.google-apps.folder", isFolder: true
        ))
        await waitUntil { model.errorMessage != nil }
        if grantRejected {
            #expect(model.phase == .optIn)
            #expect(model.pickerOperationToken == nil)
            #expect(model.errorMessage == GoogleDriveClient.DriveError.authenticationRequired.errorDescription)
        } else {
            #expect(model.phase == .retry)
            #expect(model.pickerOperationToken == nil)
        }
        #expect(model.progress == nil && payload.isStaged)
        #expect(await files.counts().create == 1)
    }

    @Test("provider errors remain retryable")
    func retriesAfterUploadError() async throws {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "new",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            createFailures: 1
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([1])
            ),
            files: files,
            feature: .testing()
        )
        await #expect(throws: GoogleDriveSaveTestFailure.failed) {
            try await model.upload(folderID: "folder-1", replacing: nil)
        }
        _ = try await model.upload(folderID: "folder-1", replacing: nil)
        #expect(await files.counts().create == 2)
    }

    @Test("an upload error keeps the file and waits for Try Again")
    func orchestratedUploadErrorIsRetryable() async {
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "new",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            createFailures: 1
        )
        let payload = GoogleDriveStagedPayload(
            filename: "Agenda.pdf",
            mimeType: "application/pdf",
            bytes: Data([1])
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: payload,
            files: files,
            feature: .testing()
        )
        let folder = GoogleDrivePick(
            id: "folder-1",
            name: "Events",
            mimeType: "application/vnd.google-apps.folder",
            isFolder: true
        )

        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(folder, pickerToken: model.pickerOperationToken)
        await waitUntil { model.errorMessage != nil }

        #expect(model.phase == .retry)
        #expect(model.errorMessage == "Google Drive couldn't save this file. Try again.")
        #expect(model.pickerOperationToken == nil)
        #expect(payload.bytes == Data([1]))
        model.start()
        await waitUntil { model.pickerOperationToken != nil }
        model.pickedFolder(folder, pickerToken: model.pickerOperationToken)
        await waitUntil { model.phase == .finished }

        #expect(payload.bytes == nil)
        #expect(payload.filename == nil)
        #expect(payload.mimeType == nil)
        #expect(model.errorMessage == nil)
        #expect(await files.counts().create == 2)
    }

    @Test("late upload completion after cancellation cannot be accepted")
    func cancelledLateCompletionAndRetry() async throws {
        let gate = GoogleDriveSaveTestGate()
        let files = RecordingDriveFiles(
            metadata: GoogleDriveClient.File(
                id: "new",
                name: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
            createGate: gate
        )
        let payload = GoogleDriveStagedPayload(
            filename: "Agenda.pdf",
            mimeType: "application/pdf",
            bytes: Data([1])
        )
        let model = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: payload,
            files: files,
            feature: .testing()
        )
        let progressCallbacks = GoogleDriveProgressCounter()
        let pending = Task {
            try await model.upload(
                folderID: "folder-1",
                replacing: nil,
                onProgress: { _, _ in progressCallbacks.increment() }
            )
        }
        await gate.waitUntilEntered()
        model.cancel()
        #expect(model.phase == .finished)
        #expect(model.progress == nil)
        #expect(payload.bytes == nil)
        #expect(payload.filename == nil)
        #expect(payload.mimeType == nil)
        await gate.release()
        await #expect(throws: CancellationError.self) {
            try await pending.value
        }
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(model.progress == nil)
        #expect(progressCallbacks.value == 0)
        await #expect(throws: GoogleDriveSaveError.sourceUnavailable) {
            try await model.upload(folderID: "folder-1", replacing: nil)
        }
        let freshModel = GoogleDriveSaveModel(
            accountID: "acct1",
            payload: GoogleDriveStagedPayload(
                filename: "Agenda.pdf",
                mimeType: "application/pdf",
                bytes: Data([2])
            ),
            files: files,
            feature: .testing()
        )
        let retried = try await freshModel.upload(
            folderID: "folder-1",
            replacing: nil
        )
        #expect(retried.id == "new")
        #expect(await files.counts().create == 2)
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool
    ) async {
        for _ in 0 ..< 1000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for Drive save state")
    }
}

final class GoogleDriveProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }
}
