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
@testable import BrevJMAP
import Foundation
import SQLite3
import Testing

/// A draft whose server version is changed, deleted, trashed or sent, by Brev or by another app.
@Suite("JMAP draft versions")
struct JMAPDraftVersionTests {
    private static let sourceID = FakeJMAPServer.sourceID
    private static let drafts = FakeJMAPServer.drafts

    /// What another app can do to a draft.
    enum Elsewhere: CaseIterable, Sendable {
        case changed, deleted, trashed, sent

        func run(on server: FakeJMAPServer, id: String) async {
            switch self {
            case .changed: await server.editElsewhere(id: id, html: "<p>Webmail</p>")
            case .deleted: await server.remove(id: id)
            case .trashed: await server.refile(id: id, in: ["mb-trash"])
            case .sent: await server.sendElsewhere(id: id)
            }
        }
    }

    private static func connected(
        to server: FakeJMAPServer,
        store: SQLiteJMAPAccountStore? = nil,
        sessionURL: URL = FakeJMAPServer.sessionURL
    ) async throws -> JMAPBackend {
        let backend = server.makeBackend(store: store, sessionURL: sessionURL)
        try await backend.connect()
        _ = try await backend.messages(in: drafts, pageToken: nil)
        return backend
    }

    private static func savedDraft(
        on backend: JMAPBackend,
        id: String = "draft-1"
    ) async throws -> (draft: Draft, remoteID: String) {
        let fileID = try await backend.uploadAttachment(
            draftID: id, data: Data("minutes".utf8), filename: "minutes.txt", mimeType: "text/plain"
        )
        let saved = try await backend.save(draft: Draft(
            id: id,
            to: [Correspondent(email: "ola@example.net")],
            subject: "Minutes",
            htmlBody: "<p>First</p>",
            attachmentIDs: [fileID]
        ))
        return try (saved, #require(saved.remoteID))
    }

    /// Saves an edit while the server cannot be reached.
    private static func failingEdit(
        of draft: Draft,
        to html: String = "<p>Second</p>",
        on backend: JMAPBackend,
        server: FakeJMAPServer
    ) async -> Draft {
        var changed = draft
        changed.htmlBody = html
        let edited = changed
        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) { try await backend.save(draft: edited) }
        await server.failRequests(nil)
        return edited
    }

    private static func rows(_ backend: JMAPBackend) async throws -> [MessageHeader] {
        try await backend.messages(in: drafts, pageToken: nil).headers
    }

    // MARK: - Unsaved text

    @Test("saving the same text again is not unsynced, also when the composer does not know the thread ID")
    func unchangedTextIsNotUnsynced() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        var (draft, _) = try await Self.savedDraft(on: backend)
        #expect(draft.threadID != nil)
        draft.threadID = nil

        _ = await Self.failingEdit(of: draft, to: draft.htmlBody, on: backend, server: server)

        #expect(await backend.unsyncedChangeCount() == 0)
    }

    @Test("a draft moved to Trash has nothing unsynced, and moving it back brings the newer text back")
    func trashedDraftIsNotUnsynced() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        let edited = await Self.failingEdit(of: saved, on: backend, server: server)

        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) {
            try await backend.move(messageIDs: [remoteID], to: FakeJMAPServer.trash)
        }
        await server.failRequests(nil)
        #expect(await backend.unsyncedChangeCount() == 1)

        try await backend.move(messageIDs: [remoteID], to: FakeJMAPServer.trash)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await Self.rows(backend).isEmpty)

        try await backend.move(messageIDs: [remoteID], to: Self.drafts)
        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(try await Self.rows(backend).map(\.id) == [remoteID])
        #expect(try await backend.draft(for: remoteID, sourceID: Self.sourceID) == edited)
    }

    @Test("deleting a draft permanently also deletes its newer text", arguments: [true, false])
    func permanentlyDeletedDraftIsForgotten(hasTrash: Bool) async throws {
        let server = FakeJMAPServer(mailboxRoles: hasTrash ? ["inbox", "drafts", "sent", "trash"] : ["inbox", "drafts", "sent"])
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        _ = await Self.failingEdit(of: saved, on: backend, server: server)

        for _ in 1 ... (hasTrash ? 2 : 1) {
            try await backend.delete(messageIDs: [remoteID], sourceID: Self.sourceID)
            #expect(await backend.unsyncedChangeCount() == 0)
        }

        #expect(await server.emails.isEmpty)
        #expect(try await Self.rows(backend).isEmpty)
        #expect(try await backend.draft(for: saved.id, sourceID: Self.sourceID) == nil)
    }

    @Test("text typed after its draft was moved to Trash is listed again, also once Trash is emptied", arguments: [false, true])
    func editAfterTrashingIsListed(empties: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        try await backend.move(messageIDs: [remoteID], to: FakeJMAPServer.trash)

        let edited = await Self.failingEdit(of: saved, on: backend, server: server)
        if empties {
            _ = try await backend.messages(in: FakeJMAPServer.trash, pageToken: nil)
            try await backend.delete(messageIDs: [remoteID], sourceID: Self.sourceID)
        }

        #expect(try await Self.rows(backend).map(\.id) == [edited.id])
        #expect(await backend.unsyncedChangeCount() == 1)
        let reopened = try #require(await backend.draft(for: edited.id, sourceID: Self.sourceID))
        #expect(reopened.htmlBody == edited.htmlBody)
        let retried = try await backend.save(draft: reopened)
        #expect(try await Self.rows(backend).map(\.id) == [retried.remoteID])
        #expect(await server.mailboxes(of: remoteID) == (empties ? nil : ["mb-trash"]))
    }

    @Test("a save or send names a missing file before it stores the text", arguments: [false, true])
    func missingFileIsNamedFirst(sends: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        // Another window of the same draft discards it.
        try await backend.discard(draftID: saved.id, confirmedRemoteID: remoteID, sourceID: Self.sourceID)
        let missing = try #require(saved.attachmentIDs.first)

        await server.failRequests { _ in throw JMAPError.networkFailure }
        let error = await #expect(throws: MailBackendError.self) {
            if sends { _ = try await backend.send(draft: saved) } else { _ = try await backend.save(draft: saved) }
        }
        await server.failRequests(nil)

        guard case .notFound(id: missing) = error else {
            Issue.record("Expected the file to be named, got \(String(describing: error))")
            return
        }
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await Self.rows(backend).isEmpty)
    }

    @Test("a save that reached the server does not fail, and is not repeated, because the local cache cannot be written")
    func failedCacheWriteDoesNotFailSave() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("cache.sqlite")
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore(databaseURL: url, cipher: .ephemeral())
        let backend = try await Self.connected(to: server, store: store)
        let (saved, _) = try await Self.savedDraft(on: backend)
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let trigger = "CREATE TRIGGER full BEFORE INSERT ON jmap_headers BEGIN SELECT RAISE(ABORT, 'full'); END"
        try #require(sqlite3_exec(database, trigger, nil, nil, nil) == SQLITE_OK)

        var edited = saved
        edited.htmlBody = "<p>Second</p>"
        let second = try await backend.save(draft: edited)

        #expect(second.remoteID != saved.remoteID)
        #expect(await server.htmlBodies(in: "mb-drafts") == ["<p>Second</p>"])
    }

    // MARK: - Drafts that exist only on this device

    @Test("text the server never got is listed in Drafts, opens and can be saved", arguments: [false, true])
    func unsentTextIsListed(connected: Bool) async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = try await Self.connected(to: server, store: store)
        await server.seed(id: "older", in: ["mb-drafts"])
        _ = try await Self.rows(backend)
        let draft = await Self.failingEdit(of: Draft(id: "draft-1", subject: "Minutes"), on: backend, server: server)
        if !connected { await backend.disconnect() }

        // Also when the list itself cannot be read.
        await server.failRequests { _ in throw JMAPError.networkFailure }
        for listed in try await [Self.rows(backend), backend.cachedMessageHeaders(in: Self.drafts, sourceID: Self.sourceID)] {
            #expect(Set(listed.map(\.id)) == [draft.id, "older"])
            #expect(listed.filter(\.isOnlyOnThisDevice).map(\.id) == [draft.id])
        }
        #expect(await backend.cachedMessageHeader(messageID: draft.id, folderID: Self.drafts.id)?.subject == "Minutes")
        #expect(try await backend.body(for: draft.id).html == draft.htmlBody)
        #expect(try await backend.draft(for: draft.id, sourceID: Self.sourceID) == draft)
        await server.failRequests(nil)

        guard connected else { return }
        let saved = try await backend.save(draft: draft)
        let rows = try await Self.rows(backend)
        #expect(try Set(rows.map(\.id)) == [#require(saved.remoteID), "older"])
        #expect(rows.allSatisfy { !$0.isOnlyOnThisDevice })
    }

    @Test("a draft that exists only here cannot be moved or marked, but it can be deleted while offline")
    func deviceOnlyDraftCanOnlyBeDeleted() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        await server.seed(id: "other", in: ["mb-drafts"])
        let draft = await Self.failingEdit(of: Draft(id: "draft-1", subject: "Minutes"), on: backend, server: server)
        let selection = ["other", draft.id]
        let changes: [@Sendable () async throws -> Void] = [
            { try await backend.move(messageIDs: selection, to: FakeJMAPServer.archive) },
            { try await backend.copy(messageIDs: selection, to: FakeJMAPServer.archive) },
            { try await backend.setRead(true, for: selection) },
            { try await backend.setFlagged(true, for: selection) },
            { try await backend.setFlagColor(.red, for: selection) }
        ]
        for change in changes {
            let error = await #expect(throws: MailBackendError.self) { try await change() }
            #expect(error?.localizedDescription.contains("only on this device") == true)
        }
        #expect(await server.mailboxes(of: "other") == ["mb-drafts"])

        // The server's messages go first, so a failure there leaves the only copy alone.
        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) {
            try await backend.move(messageIDs: selection, to: FakeJMAPServer.trash)
        }
        #expect(await backend.unsyncedChangeCount() == 1)
        try await backend.move(messageIDs: [draft.id], to: FakeJMAPServer.trash)
        await server.failRequests(nil)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await backend.draft(for: draft.id, sourceID: Self.sourceID) == nil)
    }

    @Test("deleting a draft that exists only here keeps its file for a composer that has it open")
    func deletedRowKeepsFileOfOpenComposer() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        await server.remove(id: remoteID)
        let edited = await Self.failingEdit(of: saved, on: backend, server: server)
        #expect(try await Self.rows(backend).map(\.id) == [edited.id])

        try await backend.move(messageIDs: [edited.id], to: FakeJMAPServer.trash)
        #expect(try await Self.rows(backend).isEmpty)

        let savedAgain = try await backend.save(draft: edited)
        #expect(try await server.attachmentData(of: #require(savedAgain.remoteID)) == [Data("minutes".utf8)])
    }

    // MARK: - Changes in another app

    @Test("a row in Drafts does not move or delete the message that its draft has become",
          arguments: Elsewhere.allCases, [FakeJMAPServer.trash, FakeJMAPServer.archive])
    func staleRowDoesNotMoveSentMessage(_ elsewhere: Elsewhere, _ folder: Folder) async throws {
        let server = FakeJMAPServer(mailboxRoles: ["inbox", "drafts", "sent", "trash", "archive"])
        let backend = try await Self.connected(to: server)
        let (_, remoteID) = try await Self.savedDraft(on: backend)
        await elsewhere.run(on: server, id: remoteID)
        let before = await server.emails

        if elsewhere == .trashed {
            try await backend.move(messageIDs: [remoteID], to: folder)
            #expect(await server.mailboxes(of: remoteID) == [folder.id])
            return
        }
        let error = await #expect(throws: MailBackendError.self) {
            try await backend.move(messageIDs: [remoteID], to: folder)
        }
        #expect(error?.localizedDescription.contains("somewhere else") == true)
        #expect(await server.emails == before)
        let cached = try await backend.cachedMessageHeaders(in: Self.drafts, sourceID: Self.sourceID)
        #expect(!cached.contains { $0.id == remoteID })
    }

    @Test("a stale row does not delete a sent message on a server without Trash")
    func staleRowDoesNotDestroySentMessage() async throws {
        let server = FakeJMAPServer(mailboxRoles: ["inbox", "drafts", "sent"])
        let backend = try await Self.connected(to: server)
        let (_, remoteID) = try await Self.savedDraft(on: backend)
        await server.sendElsewhere(id: remoteID)

        await #expect(throws: MailBackendError.self) {
            try await backend.delete(messageIDs: [remoteID], sourceID: Self.sourceID)
        }

        #expect(await server.mailboxes(of: remoteID) == ["mb-sent"])
    }

    @Test("an older copy is not opened once another app has changed, deleted or sent the draft",
          arguments: Elsewhere.allCases, [false, true])
    func olderCopyIsNotOpened(_ elsewhere: Elsewhere, relaunches: Bool) async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        var backend = try await Self.connected(to: server, store: store)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        _ = try await backend.body(for: remoteID)
        if relaunches {
            backend = server.makeBackend(store: store)
            try await backend.connect()
        }
        await elsewhere.run(on: server, id: remoteID)

        if elsewhere == .trashed {
            // The server still has exactly this text.
            #expect(try await backend.draft(for: remoteID, sourceID: Self.sourceID)?.htmlBody == saved.htmlBody)
            return
        }
        let opening = backend
        let error = await #expect(throws: MailBackendError.self) {
            try await opening.draft(for: remoteID, sourceID: Self.sourceID)
        }
        #expect(error?.localizedDescription.contains("somewhere else") == true)
        let cached = try await backend.cachedMessageHeaders(in: Self.drafts, sourceID: Self.sourceID)
        #expect(!cached.contains { $0.id == remoteID })
        #expect(try await backend.draft(for: saved.id, sourceID: Self.sourceID) == nil)
        for row in try await Self.rows(backend) {
            #expect(try await backend.draft(for: row.id, sourceID: Self.sourceID)?.htmlBody == "<p>Webmail</p>")
        }
    }

    @Test("a staged copy still opens while the server cannot be reached")
    func stagedCopyOpensOffline() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)

        await server.failRequests { _ in throw JMAPError.networkFailure }
        #expect(try await backend.draft(for: remoteID, sourceID: Self.sourceID) == saved)
        await backend.disconnect()
        #expect(try await backend.draft(for: remoteID, sourceID: Self.sourceID) == saved)
    }

    @Test("a save keeps what another app did to the draft and stores the text beside it",
          arguments: Elsewhere.allCases, [false, true])
    func saveKeepsOtherVersion(_ elsewhere: Elsewhere, syncs: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        await elsewhere.run(on: server, id: remoteID)
        let before = await server.emails
        if syncs { try await backend.refresh(folder: Self.drafts) }

        var edited = saved
        edited.htmlBody = "<p>Second</p>"
        let second = try await backend.save(draft: edited)

        let secondID = try #require(second.remoteID)
        #expect(await server.emails.filter { $0.key != secondID } == before)
        #expect(await server.htmlBodies(in: "mb-drafts").contains("<p>Second</p>"))
        #expect(await server.attachmentData(of: secondID) == [Data("minutes".utf8)])
        #expect(await backend.unsyncedChangeCount() == 0)
    }

    /// How Brev learns that the draft is gone.
    enum Discovery: CaseIterable, Sendable { case sending, syncing, saving }

    @Test("a send stops once when the draft may already have been sent from another app",
          arguments: Elsewhere.allCases, Discovery.allCases)
    func sendStopsOnce(_ elsewhere: Elsewhere, _ discovery: Discovery) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        var (draft, remoteID) = try await Self.savedDraft(on: backend)
        await elsewhere.run(on: server, id: remoteID)
        if discovery == .syncing { try await backend.refresh(folder: Self.drafts) }
        if discovery == .saving {
            draft.htmlBody = "<p>Second</p>"
            draft = try await backend.save(draft: draft)
        }
        let sending = draft

        // A draft in Trash is known not to have been sent.
        if elsewhere != .trashed {
            let error = await #expect(throws: MailBackendError.self) { try await backend.send(draft: sending) }
            #expect(error?.localizedDescription.contains("not sent") == true)
            #expect(await server.submissions.isEmpty)
        }
        #expect(try await backend.send(draft: sending).warnings.isEmpty)
        #expect(await server.submissions.count == 1)
        #expect(await backend.unsyncedChangeCount() == 0)
        let others = await server.htmlBodies(in: "mb-drafts")
        #expect(others == (elsewhere == .changed ? ["<p>Webmail</p>"] : []))
    }

    @Test("a read receipt that could not be sent does not become a draft")
    func failedReadReceiptIsNotADraft() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        // Every attempt gets a new ID.
        func receipt(_ id: Draft.ID) -> Draft {
            Draft(id: id, to: [Correspondent(email: "ada@example.org")], subject: "Read: Offer", htmlBody: "",
                  readReceiptResponse: ReadReceiptResponse(finalRecipient: "me@example.org"))
        }

        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) { try await backend.send(draft: receipt("mdn-1")) }
        await server.failRequests(nil)

        #expect(try await Self.rows(backend).isEmpty)
        #expect(await backend.unsyncedChangeCount() == 0)
        _ = try await backend.send(draft: receipt("mdn-2"))
        #expect(await server.submissions.count == 1)
        #expect(try await Self.rows(backend).isEmpty)
    }

    @Test("a draft that Brev moved to Trash and another app then restored and sent is not sent again without a warning")
    func sendAfterTrashingStopsOnce() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (draft, remoteID) = try await Self.savedDraft(on: backend)
        try await backend.move(messageIDs: [remoteID], to: FakeJMAPServer.trash)
        await server.sendElsewhere(id: remoteID)
        try await backend.refresh(folder: Self.drafts)

        await #expect(throws: MailBackendError.self) { try await backend.send(draft: draft) }
        #expect(await server.submissions.isEmpty)
        _ = try await backend.send(draft: draft)
        #expect(await server.submissions.count == 1)
    }

    @Test("text typed in another window during a send is kept, and sending it takes a second choice")
    func newerTextAfterSendStopsOnce() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (draft, _) = try await Self.savedDraft(on: backend)
        var changed = draft
        changed.htmlBody = "<p>Second</p>"
        let newer = changed
        await server.interruptNextCreate {
            await server.failRequests { _ in throw JMAPError.networkFailure }
            _ = try? await backend.save(draft: newer)
            await server.failRequests(nil)
        }

        _ = try await backend.send(draft: draft)
        #expect(await server.htmlBodies(in: "mb-sent") == ["<p>First</p>"])
        #expect(try await Self.rows(backend).map(\.id) == [draft.id])
        let reopened = try #require(await backend.draft(for: draft.id, sourceID: Self.sourceID))
        #expect(reopened.htmlBody == newer.htmlBody)

        await #expect(throws: MailBackendError.self) { try await backend.send(draft: reopened) }
        #expect(await server.submissions.count == 1)
        _ = try await backend.send(draft: reopened)
        #expect(await server.htmlBodies(in: "mb-sent") == ["<p>First</p>", "<p>Second</p>"])
    }

    @Test("a version that was sent from one window is not sent from another without a warning")
    func sameVersionInTwoWindowsStopsOnce() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (older, remoteID) = try await Self.savedDraft(on: backend)
        await server.refile(id: remoteID, in: ["mb-trash"])
        var edited = older
        edited.htmlBody = "<p>Second</p>"
        _ = try await backend.save(draft: edited)
        // The version in Trash is a draft of its own now.
        let opened = try #require(await backend.draft(for: remoteID, sourceID: Self.sourceID))
        #expect(opened.id != older.id)

        _ = try await backend.send(draft: opened)
        await #expect(throws: MailBackendError.self) { try await backend.send(draft: older) }
        #expect(await server.submissions.count == 1)
        _ = try await backend.send(draft: older)
        #expect(await server.submissions.count == 2)
    }

    @Test("an older window does not send the draft without a warning once another window has saved it")
    func olderWindowStopsOnce() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (older, _) = try await Self.savedDraft(on: backend)
        var edited = older
        edited.htmlBody = "<p>Second</p>"
        let newer = try await backend.save(draft: edited)

        // Saving the older window keeps both texts.
        let resaved = try await backend.save(draft: older)
        #expect(await server.htmlBodies(in: "mb-drafts") == ["<p>Second</p>", "<p>First</p>"])
        try await server.sendElsewhere(id: #require(newer.remoteID))

        await #expect(throws: MailBackendError.self) { try await backend.send(draft: resaved) }
        #expect(await server.submissions.isEmpty)
        _ = try await backend.send(draft: resaved)
        #expect(await server.submissions.count == 1)
    }

    @Test("unsaved text gets its own row when another app takes its draft out of Drafts",
          arguments: Elsewhere.allCases, [false, true])
    func unsavedTextOutlivesItsVersion(_ elsewhere: Elsewhere, syncs: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: backend)
        let edited = await Self.failingEdit(of: saved, on: backend, server: server)
        await elsewhere.run(on: server, id: remoteID)
        if syncs { try await backend.refresh(folder: Self.drafts) }

        let rows = try await Self.rows(backend)
        #expect(rows.count == (elsewhere == .changed ? 2 : 1))
        #expect(rows.filter(\.isOnlyOnThisDevice).map(\.id) == [edited.id])
        #expect(await backend.unsyncedChangeCount() == 1)

        let opened = try #require(await backend.draft(for: edited.id, sourceID: Self.sourceID))
        #expect(opened.htmlBody == edited.htmlBody)
        #expect(opened.remoteID == nil)
        #expect(try await backend.localDraftAttachments(for: opened, sourceID: Self.sourceID).count == 1)

        try await backend.discard(draftID: opened.id, confirmedRemoteID: opened.remoteID, sourceID: Self.sourceID)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await Self.rows(backend).allSatisfy { !$0.isOnlyOnThisDevice })
        #expect(await server.destroyedIDs.isEmpty)
    }

    @Test("a file is uploaded again when the server no longer has the earlier upload", arguments: [false, true])
    func lostUploadIsRepeated(sends: Bool) async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.connected(to: server)
        let (_, remoteID) = try await Self.savedDraft(on: earlier)
        let backend = try await Self.connected(to: server)
        // Reopened from the server, so its file is known by its place in that email.
        var draft = try #require(await backend.draft(for: remoteID, sourceID: Self.sourceID))
        for text in ["<p>Second</p>", "<p>Third</p>"] {
            draft.htmlBody = text
            draft = try await backend.save(draft: draft)
        }
        await server.expireUploads()
        await server.editElsewhere(id: remoteID, html: "<p>Webmail</p>")

        let id: String
        if sends {
            id = try #require(await backend.send(draft: draft).sentMessageID)
        } else {
            id = try #require(await backend.save(draft: draft).remoteID)
        }

        #expect(await server.attachmentData(of: id) == [Data("minutes".utf8)])
        #expect(await server.htmlBodies(in: "mb-sent") == (sends ? ["<p>Third</p>"] : []))
    }

    // MARK: - Signing in again

    @Test("signing in to the same server through another address keeps an edit with its draft")
    func otherAddressOfSameServer() async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: earlier)
        let edited = await Self.failingEdit(of: saved, on: earlier, server: server)

        let backend = try await Self.connected(to: server, sessionURL: FakeJMAPServer.wellKnownURL)
        backend.adoptStagedDrafts(from: earlier)

        #expect(try await backend.draft(for: remoteID, sourceID: Self.sourceID) == edited)
        #expect(try await Self.rows(backend).map(\.id) == [remoteID])
        _ = try await backend.save(draft: edited)
        #expect(await server.htmlBodies(in: "mb-drafts") == ["<p>Second</p>"])
    }

    @Test("a save that is still running when the account is signed in again is not lost")
    func signInDuringSave() async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.connected(to: server)
        let (saved, remoteID) = try await Self.savedDraft(on: earlier)
        let backend = try await Self.connected(to: server)
        await server.interruptNextCreate {
            await earlier.disconnect()
            backend.adoptStagedDrafts(from: earlier)
        }

        var edited = saved
        edited.htmlBody = "<p>Second</p>"
        let second = try await earlier.save(draft: edited)

        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(await server.mailboxes(of: remoteID) == nil)
        try await backend.discard(draftID: second.id, confirmedRemoteID: second.remoteID, sourceID: Self.sourceID)
        #expect(await server.emails.isEmpty)
    }

    @Test("a composer from another server never touches an email that has the same ID here", arguments: [false, true])
    func foreignVersionIsNeverRemoved(discards: Bool) async throws {
        let earlier = try await Self.connected(to: FakeJMAPServer())
        let (foreign, foreignID) = try await Self.savedDraft(on: earlier)
        let server = FakeJMAPServer(accountID: "u2")
        let backend = try await Self.connected(to: server)
        backend.adoptStagedDrafts(from: earlier)
        let (_, remoteID) = try await Self.savedDraft(on: backend, id: "draft-2")
        try #require(remoteID == foreignID)

        if discards {
            try await backend.discard(draftID: foreign.id, confirmedRemoteID: foreignID, sourceID: Self.sourceID)
        } else {
            _ = try await backend.save(draft: foreign)
        }

        #expect(await server.mailboxes(of: remoteID) == ["mb-drafts"])
        #expect(await server.emails.count == (discards ? 1 : 2))
    }
}
