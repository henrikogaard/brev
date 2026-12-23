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
import Testing

@Suite("JMAP draft safety")
struct JMAPDraftSafetyTests {
    private static let sourceID = FakeJMAPServer.sourceID

    private static func newDraft(on backend: JMAPBackend) async throws -> Draft {
        let attachmentID = try await backend.uploadAttachment(
            draftID: "draft-1", data: Data("minutes".utf8), filename: "minutes.txt", mimeType: "text/plain"
        )
        return Draft(
            id: "draft-1",
            to: [Correspondent(email: "ola@example.net")],
            subject: "Minutes",
            htmlBody: "<p>First</p>",
            attachmentIDs: [attachmentID]
        )
    }

    @Test("a first save that fails keeps the draft and its attachment on this device", arguments: [false, true])
    func failedFirstSaveKeepsLocalCopy(connected: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        if connected { try await backend.connect() }
        let draft = try await Self.newDraft(on: backend)
        await server.failRequests { _ in throw JMAPError.networkFailure }

        await #expect(throws: MailBackendError.self) { try await backend.save(draft: draft) }

        #expect(try await backend.draft(for: "draft-1", sourceID: Self.sourceID) == draft)
        let attachments = try await backend.localDraftAttachments(for: draft, sourceID: Self.sourceID)
        #expect(attachments.map(\.data) == [Data("minutes".utf8)])

        try await backend.discard(draftID: "draft-1", confirmedRemoteID: nil, sourceID: Self.sourceID)
        await server.failRequests(nil)
        #expect(try await backend.draft(for: "draft-1", sourceID: Self.sourceID) == nil)
    }

    @Test("an edit that fails to save is kept over the older server draft until a retry succeeds")
    func failedEditKeepsLocalCopy() async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        let saved = try await backend.save(draft: Self.newDraft(on: backend))
        let firstID = try #require(saved.remoteID)
        var edited = saved
        edited.htmlBody = "<p>Second</p>"
        await server.failRequests { _ in throw JMAPError.networkFailure }

        await #expect(throws: MailBackendError.self) { try await backend.save(draft: edited) }

        #expect(try await backend.draft(for: firstID, sourceID: Self.sourceID) == edited)
        #expect(try await backend.localDraftAttachments(for: edited, sourceID: Self.sourceID).count == 1)
        #expect(await server.mailboxes(of: firstID) == ["mb-drafts"])

        await server.failRequests(nil)
        let retried = try await backend.save(draft: edited)
        #expect(await server.mailboxes(of: firstID) == nil)
        #expect(try await server.mailboxes(of: #require(retried.remoteID)) == ["mb-drafts"])
    }

    @Test("discarding an older confirmed version leaves the newer draft and its attachment alone")
    func staleDiscardKeepsNewerDraft() async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        let first = try await backend.save(draft: Self.newDraft(on: backend))
        let firstID = try #require(first.remoteID)
        var edited = first
        edited.htmlBody = "<p>Second</p>"
        let second = try await backend.save(draft: edited)
        let secondID = try #require(second.remoteID)

        // An unconfirmed discard is stale too: the draft has since been saved.
        for confirmed in [firstID, nil] {
            await #expect(throws: MailBackendError.self) {
                try await backend.discard(draftID: "draft-1", confirmedRemoteID: confirmed, sourceID: Self.sourceID)
            }
        }
        #expect(await server.mailboxes(of: secondID) == ["mb-drafts"])
        #expect(try await backend.draft(for: secondID, sourceID: Self.sourceID) == second)
        #expect(try await backend.localDraftAttachments(for: second, sourceID: Self.sourceID).count == 1)

        try await backend.discard(draftID: "draft-1", confirmedRemoteID: secondID, sourceID: Self.sourceID)
        #expect(await server.mailboxes(of: secondID) == nil)
        #expect(try await backend.draft(for: "draft-1", sourceID: Self.sourceID) == nil)
    }

    @Test("a version saved while a discard is on its way to the server is kept")
    func draftSavedDuringDiscardIsKept() async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        let first = try await backend.save(draft: Self.newDraft(on: backend))
        let firstID = try #require(first.remoteID)
        var edit = first
        edit.htmlBody = "<p>Second</p>"
        let edited = edit
        await server.interruptDestroys { _ = try await backend.save(draft: edited) }

        try await backend.discard(draftID: "draft-1", confirmedRemoteID: firstID, sourceID: Self.sourceID)

        let second = try #require(await backend.draft(for: "draft-1", sourceID: Self.sourceID))
        #expect(second.htmlBody == "<p>Second</p>")
        #expect(try await server.mailboxes(of: #require(second.remoteID)) == ["mb-drafts"])
        #expect(try await backend.localDraftAttachments(for: second, sourceID: Self.sourceID).count == 1)
    }

    @Test("discarding the confirmed server draft works after a restart, when nothing is staged")
    func discardAfterRestartDestroysConfirmedDraft() async throws {
        let server = FakeJMAPServer()
        let earlier = server.makeBackend()
        try await earlier.connect()
        let remoteID = try #require(await earlier.save(draft: Self.newDraft(on: earlier)).remoteID)
        let backend = server.makeBackend()
        try await backend.connect()

        try await backend.discard(draftID: "draft-1", confirmedRemoteID: remoteID, sourceID: Self.sourceID)

        #expect(await server.mailboxes(of: remoteID) == nil)
    }

    /// The three ways Brev removes an earlier server version of a draft.
    enum Cleanup: CaseIterable, Sendable {
        case discard, save, send

        func run(on backend: JMAPBackend, draft: Draft) async throws {
            switch self {
            case .discard:
                try await backend.discard(
                    draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: FakeJMAPServer.sourceID
                )
            case .save:
                var edited = draft
                edited.htmlBody = "<p>Second</p>"
                #expect(try await backend.save(draft: edited).remoteID != draft.remoteID)
            case .send:
                #expect(try await backend.send(draft: draft).warnings.isEmpty)
            }
        }
    }

    @Test("a draft already sent from another client stays in Sent", arguments: Cleanup.allCases)
    func draftSentElsewhereIsKept(_ cleanup: Cleanup) async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        let draft = try await backend.save(draft: Self.newDraft(on: backend))
        let remoteID = try #require(draft.remoteID)
        _ = try await backend.messages(in: FakeJMAPServer.drafts, pageToken: nil)
        #expect(backend.loadedMessageIDs(in: FakeJMAPServer.drafts.id) == [remoteID])
        await server.sendElsewhere(id: remoteID)
        _ = try await backend.messages(in: FakeJMAPServer.sent, pageToken: nil)

        if cleanup == .send {
            // Sending it twice takes a second choice.
            await #expect(throws: MailBackendError.self) { try await backend.send(draft: draft) }
            #expect(await server.submissions.isEmpty)
        }
        try await cleanup.run(on: backend, draft: draft)

        #expect(await server.mailboxes(of: remoteID) == ["mb-sent"])
        #expect(await !server.destroyedIDs.contains(remoteID))
        for (folder, isListed) in [(FakeJMAPServer.sent, true), (FakeJMAPServer.drafts, false)] {
            let memory = backend.loadedMessageIDs(in: folder.id)
            let disk = try await store.headers(accountID: backend.account.id, folderID: folder.id, limit: nil, since: nil)
            #expect(memory.contains(remoteID) == isListed)
            #expect(disk.contains { $0.id == remoteID } == isListed)
        }
        if cleanup != .save {
            #expect(try await backend.draft(for: draft.id, sourceID: Self.sourceID) == nil)
        }
    }

    @Test("a draft sent from another client while Brev removes it stays in Sent", arguments: Cleanup.allCases)
    func draftSentDuringCleanupIsKept(_ cleanup: Cleanup) async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        let draft = try await backend.save(draft: Self.newDraft(on: backend))
        let remoteID = try #require(draft.remoteID)
        await server.interruptDestroys { await server.sendElsewhere(id: remoteID) }

        try await cleanup.run(on: backend, draft: draft)

        #expect(await server.mailboxes(of: remoteID) == ["mb-sent"])
    }

    @Test("a draft that is also filed elsewhere is still replaced, discarded and cleaned up", arguments: Cleanup.allCases)
    func labelledDraftIsRemoved(_ cleanup: Cleanup) async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        let draft = try await backend.save(draft: Self.newDraft(on: backend))
        let remoteID = try #require(draft.remoteID)
        await server.refile(id: remoteID, in: ["mb-drafts", "mb-archive"])
        // Mail arriving meanwhile must not make the cleanup fail.
        await server.interruptDestroys { await server.seed(id: "newsletter", in: ["mb-inbox"]) }

        try await cleanup.run(on: backend, draft: draft)

        #expect(await server.mailboxes(of: remoteID) == nil)
        #expect(await server.mailboxes(of: "newsletter") == ["mb-inbox"])
    }

    @Test("sending says so when the older version stays in Drafts because it is not marked as a draft")
    func unmarkedDraftIsKeptAndReported() async throws {
        let server = FakeJMAPServer()
        let backend = server.makeBackend()
        try await backend.connect()
        await server.seed(id: "unmarked", in: ["mb-drafts"])
        var draft = try #require(await backend.draft(for: "unmarked", sourceID: Self.sourceID))
        draft.to = [Correspondent(email: "ola@example.net")]

        let result = try await backend.send(draft: draft)

        #expect(result.warnings == [.remoteDraftCleanupFailed])
        #expect(await server.mailboxes(of: "unmarked") == ["mb-drafts"])
    }

    @Test("a failed cleanup keeps the older draft listed, since the server still has it")
    func failedCleanupKeepsOlderDraftListed() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        _ = try await backend.messages(in: FakeJMAPServer.drafts, pageToken: nil)
        let draft = try await backend.save(draft: Self.newDraft(on: backend))
        let remoteID = try #require(draft.remoteID)
        await server.failRequests { request in
            if request.methodCalls.first?.name == "Email/get" { throw JMAPError.networkFailure }
        }

        let saved = try await backend.save(draft: draft)

        let expected = try [remoteID, #require(saved.remoteID)].sorted()
        #expect(await server.emails.keys.sorted() == expected)
        #expect(backend.loadedMessageIDs(in: FakeJMAPServer.drafts.id).sorted() == expected)
        let disk = try await store.headers(
            accountID: backend.account.id, folderID: FakeJMAPServer.drafts.id, limit: nil, since: nil
        )
        #expect(disk.map(\.id).sorted() == expected)
    }

    // MARK: - Signing in again

    /// Signing in again puts a new backend in place of the old one. Staged files live in memory only.
    private static func signInAgain(to server: FakeJMAPServer) async throws -> JMAPBackend {
        let backend = server.makeBackend()
        try await backend.connect()
        return backend
    }

    @Test("a save or send stops when the account no longer has an attachment", arguments: [false, true])
    func missingAttachmentStopsSaveAndSend(sends: Bool) async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.signInAgain(to: server)
        let saved = try await earlier.save(draft: Self.newDraft(on: earlier))
        let missingID = try #require(saved.attachmentIDs.first)
        let backend = try await Self.signInAgain(to: server)
        let kept = try await backend.uploadAttachment(
            draftID: saved.id, data: Data("agenda".utf8), filename: "agenda.txt", mimeType: "text/plain"
        )
        var edited = saved
        edited.attachmentIDs = [kept, missingID]
        let draft = edited
        let before = await server.emails

        do {
            if sends { _ = try await backend.send(draft: draft) } else { _ = try await backend.save(draft: draft) }
            Issue.record("The missing attachment was left out without an error")
        } catch MailBackendError.notFound(let id) {
            #expect(id == missingID)
        }

        #expect(await server.emails == before)
        #expect(await server.submissions.isEmpty)
    }

    @Test("only text the server does not have counts as unsynced")
    func unsyncedChangeCount() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.signInAgain(to: server)
        let draft = try await Self.newDraft(on: backend)
        #expect(await backend.unsyncedChangeCount() == 0)

        await server.failRequests { _ in throw JMAPError.networkFailure }
        for _ in 1 ... 2 {
            await #expect(throws: MailBackendError.self) { try await backend.save(draft: draft) }
            #expect(await backend.unsyncedChangeCount() == 1)
        }
        await server.failRequests(nil)
        let saved = try await backend.save(draft: draft)
        #expect(await backend.unsyncedChangeCount() == 0)

        // Saving the same text again loses nothing when it fails.
        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) { try await backend.save(draft: saved) }
        #expect(await backend.unsyncedChangeCount() == 0)
        var changed = saved
        changed.htmlBody = "<p>Second</p>"
        let edited = changed
        await #expect(throws: MailBackendError.self) { try await backend.save(draft: edited) }
        #expect(await backend.unsyncedChangeCount() == 1)

        await server.failRequests(nil)
        _ = try await backend.send(draft: edited)
        #expect(await backend.unsyncedChangeCount() == 0)
    }

    @Test("discarding a draft the server never got leaves nothing unsynced")
    func discardClearsUnsyncedChange() async throws {
        let backend = FakeJMAPServer().makeBackend()
        let draft = try await Self.newDraft(on: backend)
        await #expect(throws: MailBackendError.self) { try await backend.save(draft: draft) }
        #expect(await backend.unsyncedChangeCount() == 1)

        try await backend.discard(draftID: draft.id, confirmedRemoteID: nil, sourceID: Self.sourceID)

        #expect(await backend.unsyncedChangeCount() == 0)
    }

    @Test("a slower save does not hide newer text that could not be saved", arguments: [false, true])
    func slowerSaveKeepsNewerUnsavedText(discards: Bool) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.signInAgain(to: server)
        let first = try await backend.save(draft: Self.newDraft(on: backend))
        var second = first
        second.htmlBody = "<p>Second</p>"
        var third = first
        third.htmlBody = "<p>Third</p>"
        let (slower, newer) = (second, third)
        await server.interruptNextCreate {
            await server.failRequests { _ in throw JMAPError.networkFailure }
            await #expect(throws: MailBackendError.self) { try await backend.save(draft: newer) }
            await server.failRequests(nil)
        }

        let saved = try await backend.save(draft: slower)

        #expect(saved.htmlBody == "<p>Second</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        // The newer text now belongs to the version that is on the server.
        var expected = newer
        expected.remoteID = saved.remoteID
        expected.threadID = saved.threadID
        #expect(try await backend.draft(for: first.id, sourceID: Self.sourceID) == expected)
        let savedID = try #require(saved.remoteID)
        let opened = try #require(await backend.draft(for: savedID, sourceID: Self.sourceID))
        #expect(opened == expected)
        #expect(try await backend.localDraftAttachments(for: opened, sourceID: Self.sourceID).count == 1)

        if discards {
            try await backend.discard(draftID: opened.id, confirmedRemoteID: opened.remoteID, sourceID: Self.sourceID)
        } else {
            _ = try await backend.save(draft: opened)
        }
        #expect(await server.htmlBodies(in: "mb-drafts") == (discards ? [] : ["<p>Third</p>"]))
        #expect(await backend.unsyncedChangeCount() == 0)
    }

    @Test("signing in again keeps staged drafts, unsaved text and attachments")
    func adoptsStagedDrafts() async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.signInAgain(to: server)
        let first = try await earlier.save(draft: Self.newDraft(on: earlier))
        let firstID = try #require(first.remoteID)
        let synced = try await earlier.save(draft: Draft(id: "draft-2", subject: "Synced", htmlBody: "<p>Synced</p>"))
        var changed = first
        changed.htmlBody = "<p>Second</p>"
        let edited = changed
        await server.failRequests { _ in throw MailBackendError.authenticationRequired }
        await #expect(throws: MailBackendError.self) { try await earlier.save(draft: edited) }
        await server.failRequests(nil)
        await earlier.disconnect()

        let backend = try await Self.signInAgain(to: server)
        let adopter = try #require(backend.extensionService(StagedDraftAdopting.self))
        adopter.adoptStagedDrafts(from: earlier)

        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(try await backend.draft(for: firstID, sourceID: Self.sourceID) == edited)
        let files = try await backend.localDraftAttachments(for: edited, sourceID: Self.sourceID)
        #expect(files.map(\.data) == [Data("minutes".utf8)])
        // An open quick reply or composer knows this one by its local ID.
        #expect(try await backend.draft(for: synced.id, sourceID: Self.sourceID) == synced)

        let saved = try await backend.save(draft: edited)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(await server.mailboxes(of: firstID) == nil)
        let savedID = try #require(saved.remoteID)
        guard case .array(let attachments)? = await server.emails[savedID]?["attachments"] else {
            Issue.record("The adopted attachment was not saved")
            return
        }
        #expect(attachments.count == 1)
    }

    @Test("unsaved text becomes a new draft when the address signs in to another server")
    func adoptsUnsavedTextAcrossServers() async throws {
        let server = FakeJMAPServer()
        let earlier = try await Self.signInAgain(to: server)
        var changed = try await earlier.save(draft: Self.newDraft(on: earlier))
        let foreignID = try #require(changed.remoteID)
        let synced = try await earlier.save(draft: Draft(id: "draft-2", subject: "Synced", htmlBody: "<p>Synced</p>"))
        changed.htmlBody = "<p>Second</p>"
        let edited = changed
        await server.failRequests { _ in throw JMAPError.networkFailure }
        await #expect(throws: MailBackendError.self) { try await earlier.save(draft: edited) }

        let backend = try JMAPBackend(
            account: FakeJMAPServer.account,
            sessionURL: #require(URL(string: "https://other.example.org/jmap/session")),
            tokenProvider: StaticJMAPAccessTokenProvider(token: "test-token"),
            transport: MockJMAPHTTPTransport { _ in throw JMAPError.networkFailure }
        )
        backend.adoptStagedDrafts(from: earlier)

        let adopted = try #require(await backend.draft(for: edited.id, sourceID: Self.sourceID))
        #expect(adopted.htmlBody == "<p>Second</p>")
        #expect(adopted.remoteID == nil)
        #expect(try await backend.draft(for: foreignID, sourceID: Self.sourceID) == nil)
        #expect(try await backend.draft(for: synced.id, sourceID: Self.sourceID) == nil)
        #expect(try await backend.localDraftAttachments(for: adopted, sourceID: Self.sourceID).count == 1)
        #expect(await backend.unsyncedChangeCount() == 1)
    }
}
