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
        await server.interruptNextDestroy { _ = try await backend.save(draft: edited) }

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
}
