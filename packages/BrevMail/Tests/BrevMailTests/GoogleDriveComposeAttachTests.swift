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
import SwiftUI
import Testing

/// Attach from Drive in Compose (#3): what each pick offers, and what the
/// user sees when consent, the token or the transfer fails. The Drive
/// client and file service are real; only their transport is replaced.
@Suite("GoogleDriveComposeAttach")
@MainActor
struct GoogleDriveComposeAttachTests {
    /// Answers Drive requests the way Google does and records them.
    private actor Drive {
        enum State { case online, offline, revoked }

        private(set) var requests: [URLRequest] = []
        private var state: State

        init(_ state: State = .online) { self.state = state }

        func set(_ state: State) { self.state = state }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let status: Int
            let body: String
            switch state {
            case .offline:
                throw URLError(.notConnectedToInternet)
            case .revoked:
                status = 401
                body = #"{"error":{"code":401,"message":"Invalid Credentials","status":"UNAUTHENTICATED"}}"#
            case .online:
                status = 200
                body = request.url?.path.hasSuffix("/export") == true ? "exported" : "original"
            }
            let response = HTTPURLResponse(
                url: request.url ?? URL(fileURLWithPath: "/"), statusCode: status, httpVersion: nil, headerFields: nil
            )
            return try (Data(body.utf8), #require(response))
        }
    }

    private func files(_ drive: Drive) -> GoogleDriveFileService {
        GoogleDriveFileService(
            client: GoogleDriveClient(transport: { try await drive.answer($0) }),
            accessToken: { _ in "token" }
        )
    }

    private func pick(_ name: String, _ mimeType: String, isFolder: Bool = false) -> GoogleDrivePick {
        GoogleDrivePick(
            id: "f1", name: name, mimeType: mimeType, url: "https://drive.google.com/open?id=f1", isFolder: isFolder
        )
    }

    // MARK: - Choices

    @Test("an ordinary file can be downloaded or linked")
    func ordinaryFile() {
        let pick = pick("Budget.pdf", "application/pdf")

        #expect(GoogleDriveAttachModel.choices(for: pick) == [.attachFile(pick, export: nil), .attachLink(pick)])
    }

    @Test("a Google document needs an explicit export format", arguments: [
        ("application/vnd.google-apps.document", ["PDF", "Word (.docx)"]),
        ("application/vnd.google-apps.spreadsheet", ["PDF", "Excel (.xlsx)", "CSV"]),
        ("application/vnd.google-apps.presentation", ["PDF", "PowerPoint (.pptx)"]),
    ])
    func workspaceDocument(mimeType: String, formats: [String]) {
        let pick = pick("Plan", mimeType)
        let choices = GoogleDriveAttachModel.choices(for: pick)

        let exportLabels = choices.compactMap { choice -> String? in
            guard case .attachFile(_, let export) = choice else { return nil }
            return export?.label
        }
        #expect(exportLabels == formats)
        #expect(choices.count == formats.count + 1)
        #expect(choices.last == .attachLink(pick))
    }

    @Test("a Google file without an export can only be linked", arguments: [
        "application/vnd.google-apps.form",
        "application/vnd.google-apps.site",
        "application/vnd.google-apps.drawing",
        "application/vnd.google-apps.shortcut",
    ])
    func unsupportedType(mimeType: String) {
        let pick = pick("Survey", mimeType)

        #expect(GoogleDriveAttachModel.choices(for: pick) == [.attachLink(pick)])
    }

    @Test("a folder is never downloaded")
    func folder() {
        let pick = pick("Projects", "application/vnd.google-apps.folder", isFolder: true)

        #expect(GoogleDriveAttachModel.choices(for: pick) == [.attachLink(pick)])
    }

    // MARK: - Carrying out a choice

    @Test("a link goes on its own line in the message", arguments: [
        ("", "Budget.pdf — https://drive.google.com/open?id=f1\n"),
        ("Hi", "Hi\nBudget.pdf — https://drive.google.com/open?id=f1\n"),
        ("Hi\n", "Hi\nBudget.pdf — https://drive.google.com/open?id=f1\n"),
    ])
    func link(body: String, expected: String) {
        let pick = pick("Budget.pdf", "application/pdf")

        #expect(GoogleDriveAttachModel.body(body, addingLinkTo: pick) == expected)
    }

    @Test("a download becomes an attachment with the file's own name and type")
    func download() async throws {
        let drive = Drive()

        let attachment = try await GoogleDriveAttachModel.attachment(
            for: pick("Budget.pdf", "application/pdf"), export: nil, files: files(drive), accountID: "acct1"
        )

        #expect(attachment.filename == "Budget.pdf")
        #expect(attachment.mimeType == "application/pdf")
        #expect(attachment.data == Data("original".utf8))
        let url = try #require(await drive.requests.first?.url)
        #expect(url.path.hasSuffix("/files/f1"))
        #expect(url.query == "alt=media")
    }

    @Test("an export becomes an attachment in the chosen format")
    func export() async throws {
        let drive = Drive()
        let document = pick("Plan", "application/vnd.google-apps.document")
        let word = try #require(GoogleDriveExportFormats.options(for: document.mimeType).last)

        let attachment = try await GoogleDriveAttachModel.attachment(
            for: document, export: word, files: files(drive), accountID: "acct1"
        )

        #expect(attachment.filename == "Plan.docx")
        #expect(attachment.mimeType == word.mimeType)
        #expect(attachment.data == Data("exported".utf8))
        #expect(await drive.requests.map(\.url?.path) == ["/drive/v3/files/f1/export"])
    }

    @Test("a failed transfer says why", arguments: [
        (true, GoogleDriveClient.DriveError.transportFailed),
        (false, GoogleDriveClient.DriveError.authenticationRequired),
    ])
    func failedTransfer(isOffline: Bool, expected: GoogleDriveClient.DriveError) async {
        let drive = Drive(isOffline ? .offline : .revoked)

        await #expect(throws: expected) {
            _ = try await GoogleDriveAttachModel.attachment(
                for: pick("Budget.pdf", "application/pdf"), export: nil, files: files(drive), accountID: "acct1"
            )
        }
    }

    /// The parts of a message that a Drive choice can change.
    @MainActor
    private final class Message {
        var body = "Hi"
        var attachments: [PendingAttachment]
        var errorMessage: String?

        init(_ attachments: [PendingAttachment] = []) { self.attachments = attachments }

        func add(_ result: GoogleDriveAttachResult, countsOtherFiles: Bool = false, files: (any DriveFileServing)?) async {
            await GoogleDriveAttachModel.add(
                result,
                toBody: Binding { self.body } set: { self.body = $0 },
                attachments: Binding { self.attachments } set: { self.attachments = $0 },
                errorMessage: Binding { self.errorMessage } set: { self.errorMessage = $0 },
                countsOtherFiles: countsOtherFiles, files: files, accountID: "acct1"
            )
        }
    }

    private func file(_ name: String, byteCount: Int) -> PendingAttachment {
        PendingAttachment(filename: name, mimeType: "application/pdf", data: Data(count: byteCount))
    }

    @Test("choosing the link changes only the message text")
    func addLink() async {
        let drive = Drive()
        let message = Message([file("own.pdf", byteCount: 1)])

        await message.add(.attachLink(pick("Budget.pdf", "application/pdf")), files: files(drive))

        #expect(message.body == "Hi\nBudget.pdf — https://drive.google.com/open?id=f1\n")
        #expect(message.attachments.map(\.filename) == ["own.pdf"])
        #expect(message.errorMessage == nil)
        #expect(await drive.requests.isEmpty)
    }

    @Test("choosing the file adds it after the message's own files and leaves the text alone")
    func addFile() async {
        let message = Message([file("own.pdf", byteCount: 1)])

        await message.add(.attachFile(pick("Budget.pdf", "application/pdf"), export: nil), files: files(Drive()))

        #expect(message.body == "Hi")
        #expect(message.attachments.map(\.filename) == ["own.pdf", "Budget.pdf"])
        #expect(message.attachments.last?.data == Data("original".utf8))
        #expect(message.errorMessage == nil)
    }

    /// Drive answers with 8 bytes.
    @Test("a file that makes the message too large is refused by name", arguments: [
        (true, 8, true), (true, 7, false), (false, 0, true),
    ])
    func addFileOverLimit(countsOtherFiles: Bool, free: Int, isAdded: Bool) async {
        let own = file("own.pdf", byteCount: ComposeAttachmentImport.maxAttachmentByteCount - free)
        let message = Message([own])

        await message.add(
            .attachFile(pick("Budget.pdf", "application/pdf"), export: nil),
            countsOtherFiles: countsOtherFiles, files: files(Drive())
        )

        #expect(message.attachments.count == (isAdded ? 2 : 1))
        #expect(message.errorMessage
            == (isAdded ? nil : ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: "Budget.pdf")))
    }

    @Test("a file that could not be added says why, and nothing happens while Drive is off")
    func addFileFails() async {
        let message = Message()
        let choice = GoogleDriveAttachResult.attachFile(pick("Budget.pdf", "application/pdf"), export: nil)

        await message.add(choice, files: nil)
        #expect(message.errorMessage == nil)
        await message.add(choice, files: files(Drive(.offline)))

        let reason = GoogleDriveClient.DriveError.transportFailed.localizedDescription
        #expect(message.errorMessage == "Couldn't attach “Budget.pdf”. \(reason)")
        #expect(message.attachments.isEmpty)
        #expect(message.body == "Hi")
    }

    // MARK: - Opt-in and picker

    @Test("Google's page opens only after the user agrees, and directly the next time")
    func optIn() {
        let feature = GoogleDriveFeature.testing(enabled: false)
        let model = GoogleDriveAttachModel(accountID: "acct1", feature: feature)
        #expect(model.step == .optIn)

        model.enable()

        #expect(model.step == .picking)
        #expect(GoogleDriveAttachModel(accountID: "acct1", feature: feature).step == .picking)
        #expect(GoogleDriveAttachModel(accountID: "other", feature: feature).step == .optIn)
    }

    @Test("a failure is shown where the user can try again")
    func pickerError() {
        let model = GoogleDriveAttachModel(accountID: "acct1", feature: .testing())
        let file = pick("Budget.pdf", "application/pdf")

        model.pickerFailed("Google didn't answer.")
        #expect(model.step == .optIn)
        #expect(model.errorMessage == "Google didn't answer.")

        model.enable()
        #expect(model.step == .picking)
        #expect(model.errorMessage == nil)

        model.picked(file)
        #expect(model.step == .chosen(file))

        model.pickAgain()
        #expect(model.step == .picking)
    }
}
