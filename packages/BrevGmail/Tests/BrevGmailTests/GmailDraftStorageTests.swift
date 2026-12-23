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

/// Two files of eight bytes do not fit in the twelve that these mailboxes store.
@Suite("Stored files of Gmail drafts")
struct GmailDraftStorageTests {
    private static let limit = 12
    private static let photo = Data("photo123".utf8)
    private static let account = TestMailbox.account.id

    private static func phoneDraft(_ text: String) -> String {
        """
        To: to@example.org
        Subject: Photos
        Content-Type: multipart/mixed; boundary="outer"

        --outer
        Content-Type: text/html

        <p>\(text)</p>
        --outer
        Content-Type: image/jpeg; name="photo.jpg"
        Content-Disposition: attachment; filename="photo.jpg"
        Content-Transfer-Encoding: base64

        \(photo.base64EncodedString())
        --outer--

        """.replacingOccurrences(of: "\n", with: "\r\n")
    }

    private static func attach(to draftID: String, _ backend: GmailAPIBackend) async throws -> String {
        try await backend.uploadAttachment(draftID: draftID, data: photo, filename: "photo.jpg", mimeType: "image/jpeg")
    }

    /// A draft with a file that Gmail and this device both have.
    private static func syncedDraft(
        _ mailbox: TestMailbox, _ backend: GmailAPIBackend, isFromPhone: Bool = false
    ) async throws -> Draft {
        if isFromPhone {
            _ = await mailbox.server.createElsewhere(raw: phoneDraft("Phone"))
            try await backend.refresh(folder: TestMailbox.drafts)
            let row = try #require(try await mailbox.rows(backend).first)
            return try #require(try await mailbox.open(row.id, backend: backend))
        }
        let draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Photos", htmlBody: "<p>First</p>",
            attachmentIDs: [attach(to: "local", backend)], securityMode: .sign
        ))
        try await backend.refresh(folder: TestMailbox.drafts)
        return draft
    }

    private static func expectNothingStored(_ mailbox: TestMailbox, of draft: Draft) async throws {
        #expect(try await mailbox.store.stagedDrafts(accountID: account).isEmpty)
        for id in draft.attachmentIDs {
            #expect(try await mailbox.store.attachment(accountID: account, attachmentID: id) == nil)
        }
    }

    // MARK: The limit

    @Test("a draft that Gmail has too leaves room for the file of a new message", arguments: [false, true])
    func syncedDraftLeavesRoom(isFromPhone: Bool) async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let first = try await Self.syncedDraft(mailbox, backend, isFromPhone: isFromPhone)

        let file = try await Self.attach(to: "new", backend)
        _ = try await backend.send(draft: Draft(
            id: "new", to: [.init(email: "to@example.org")], subject: "Report", attachmentIDs: [file]
        ))
        #expect(await mailbox.server.sent.map { $0.contains("photo.jpg") } == [true])
        // The first draft can still be open in a window.
        #expect(try await backend.localDraftAttachments(for: first).map(\.data) == [Self.photo])
        await backend.disconnect()
    }

    @Test("files that Gmail lacks count toward the limit")
    func unsyncedFilesCount() async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let file = try await Self.attach(to: "local", backend)
        let draft = Draft(id: "local", subject: "Only here", attachmentIDs: [file])
        await #expect(throws: (any Error).self) { _ = try await Self.attach(to: "new", backend) }
        await mailbox.server.setOffline(true)
        _ = try? await backend.save(draft: draft)
        await #expect(throws: (any Error).self) { _ = try await Self.attach(to: "new", backend) }
        #expect(try await backend.localDraftAttachments(for: draft).map(\.data) == [Self.photo])

        await mailbox.server.setOffline(false)
        _ = try await backend.save(draft: draft)
        _ = try await Self.attach(to: "new", backend)
        await backend.disconnect()
    }

    @Test("both versions of a draft with a large file open")
    func bothVersionsOpen() async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.syncedDraft(mailbox, backend)
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Typed offline</p>"
        _ = try? await backend.save(draft: draft)
        await mailbox.server.setOffline(false)
        try await mailbox.server.editElsewhere(draftID: #require(draft.remoteID), raw: Self.phoneDraft("Phone"))
        try await backend.refresh(folder: TestMailbox.drafts)

        var texts: [String] = []
        for row in try await mailbox.rows(backend) {
            let opened = try #require(try await mailbox.open(row.id, backend: backend))
            texts.append(opened.htmlBody)
            #expect(try await backend.localDraftAttachments(for: opened).map(\.data) == [Self.photo])
        }
        #expect(texts.sorted() == ["<p>Phone</p>", "<p>Typed offline</p>"])
        await backend.disconnect()
    }

    @Test("a draft whose last file was removed offline has no files here, although its row still has one")
    func removedLastFile() async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.syncedDraft(mailbox, backend)
        draft.securityMode = .none
        // The row shows the file once the reader has shown the draft.
        _ = try await backend.body(for: #require(mailbox.rows(backend).first).id)
        await mailbox.server.setOffline(true)
        draft.attachmentIDs = []
        draft.htmlBody = "<p>Without the photo</p>"
        _ = try? await backend.save(draft: draft)
        for isOffline in [true, false] {
            await mailbox.server.setOffline(isOffline)
            if !isOffline { try await backend.refresh(folder: TestMailbox.drafts) }
            let row = try #require(try await mailbox.rows(backend).first)
            #expect(row.hasAttachments)
            let opened = try #require(try await mailbox.open(row.id, backend: backend))
            #expect(opened.htmlBody == "<p>Without the photo</p>")
            // ComposeDraftRestoration opens the draft on this answer.
            #expect(try await backend.localDraftAttachments(for: opened, sourceID: mailbox.source).isEmpty)
        }
        await backend.disconnect()
    }

    // MARK: Drafts that are gone

    @Test("a deleted or sent draft takes its files along", arguments: Removal.allCases, [false, true])
    func removedDraftFreesFiles(_ removal: Removal, isRestarted: Bool) async throws {
        for isFromPhone in [false, true] {
            try await removesDraft(removal, isFromPhone: isFromPhone, isRestarted: isRestarted)
        }
    }

    private func removesDraft(_ removal: Removal, isFromPhone: Bool, isRestarted: Bool) async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let draft = try await Self.syncedDraft(mailbox, backend, isFromPhone: isFromPhone)
        if isRestarted, removal != .fromBrevsList { await backend.disconnect() }
        try await removal.apply(to: draft, backend: backend, mailbox: mailbox)
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        } else {
            try await backend.refresh(folder: TestMailbox.drafts)
        }
        #expect(try await mailbox.rows(backend).isEmpty)
        try await Self.expectNothingStored(mailbox, of: draft)
        await backend.disconnect()
    }

    @Test("undo of a delete brings back the draft with its files and settings", arguments: [false, true], [false, true])
    func undoesDelete(isOffline: Bool, keepsDraft: Bool) async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        await mailbox.server.setTrashKeepsDraft(keepsDraft)
        let backend = try await mailbox.connect()
        let draft = try await Self.syncedDraft(mailbox, backend)
        var ids = try await mailbox.rows(backend).map(\.id)
        await mailbox.server.setOffline(isOffline)
        if isOffline {
            // Together with a draft that is only here, a delete that waits for a network can be undone too.
            _ = try? await backend.save(draft: Draft(id: "here", subject: "Only here"))
            ids.append("here")
        }
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ids, from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
        ))
        await mailbox.server.setOffline(false)
        await backend.replayOfflineMutations()
        try await Self.expectNothingStored(mailbox, of: draft)

        _ = try await undo.restore()
        #expect(try await backend.draft(for: "local") == draft)
        #expect(try await backend.localDraftAttachments(for: draft).map(\.data) == [Self.photo])
        if keepsDraft {
            try await backend.refresh(folder: TestMailbox.drafts)
            let row = try #require(try await mailbox.rows(backend).first { !$0.isOnlyOnThisDevice })
            #expect(try await mailbox.open(row.id, backend: backend) == draft)
        }
        await backend.disconnect()
    }

    @Test("the question about a draft that may have been sent stays after its row was deleted")
    func keepsQuestionAfterDelete() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft"))
        await mailbox.server.removeElsewhere(draftID: draft.remoteID ?? "", sends: true)
        draft.htmlBody = "<p>Still writing</p>"
        draft = try await backend.save(draft: draft)
        try await backend.refresh(folder: TestMailbox.drafts)
        try await Removal.fromBrevsList.apply(to: draft, backend: backend, mailbox: mailbox)
        // The window is still open.
        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("no longer on the server") == true)
        #expect(await mailbox.server.sent.count == 1)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 2)
        await backend.disconnect()
    }

    @Test("a draft that is open keeps working after its Gmail draft and stored files are gone", arguments: Removal.allCases)
    func openWindowKeepsWorking(_ removal: Removal) async throws {
        let mailbox = try TestMailbox(fileLimit: Self.limit)
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.syncedDraft(mailbox, backend)
        draft.securityMode = .none
        try await removal.apply(to: draft, backend: backend, mailbox: mailbox)
        try await backend.refresh(folder: TestMailbox.drafts)
        try await Self.expectNothingStored(mailbox, of: draft)

        draft.htmlBody = "<p>Still writing</p>"
        // ComposeView stages the file again when the error names it.
        let missing = try #require(draft.attachmentIDs.first)
        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.save(draft: draft) }
        guard case .notFound(id: missing) = error else {
            Issue.record("The error does not name the file: \(String(describing: error))")
            return await backend.disconnect()
        }
        draft.attachmentIDs = try await [Self.attach(to: "local", backend)]
        if removal == .sentElsewhere {
            // It went out already, so the user is asked to look in Sent first.
            await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        }
        let saved = try await backend.save(draft: draft)
        let raw = await mailbox.server.drafts[saved.remoteID ?? ""]?.raw
        #expect(raw?.contains("Still writing") == true)
        #expect(raw?.contains("photo.jpg") == true)
        #expect(await mailbox.server.drafts.count == 1)
        await backend.disconnect()
    }
}
