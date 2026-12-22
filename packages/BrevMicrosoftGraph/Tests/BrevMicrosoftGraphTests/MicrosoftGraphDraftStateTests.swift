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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// What each operation does with a draft that is newer here, gone on the server or open in another window.
extension MicrosoftGraphLocalDraftTests {
    static func saved(_ draft: Draft = offer, in fixture: Fixture) async throws -> (draft: Draft, remoteID: String) {
        let saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        return try (saved, #require(saved.remoteID))
    }

    static func edited(_ draft: Draft, _ text: String = "<p>Newer</p>") -> Draft {
        var draft = draft
        draft.htmlBody = text
        return draft
    }

    static func stageImage(_ fixture: Fixture) async throws -> String {
        try await fixture.backend.stageInlineAttachment(
            draftID: "local", contentID: "pic", filename: "pic.png", mimeType: "image/png", data: Data("pic".utf8),
            sourceID: fixture.source
        )
    }

    /// The staged record a relaunched Brev would find.
    static func record(_ id: String, in fixture: Fixture) async throws -> Draft? {
        try await fixture.store.stagedDraft(idOrRemoteID: id, accountID: account.id, mailboxKey: "me")
    }

    /// The bodies of the drafts that are on the server.
    static func serverTexts(_ fixture: Fixture) async -> [String] {
        await fixture.client.onServer().map { $0.body?.content ?? "" }.sorted()
    }

    static func reply(in fixture: Fixture) async throws -> Draft {
        try await fixture.store.upsertMessages([
            MicrosoftGraphMessage(id: "m1", conversationId: "conv-m1", parentFolderId: "inbox", subject: "Quote",
                                  internetMessageId: "<quote-1@contoso.com>").toMessageHeader(fallbackFolderID: "inbox")
        ], accountID: account.id, mailboxKey: "me")
        var reply = offer
        reply.inReplyToMessageID = "quote-1@contoso.com"
        reply.threadID = "conv-m1"
        return reply
    }

    enum ListRemoval: String, CaseIterable, CustomTestStringConvertible {
        case delete, moveWithUndo, archive
        var testDescription: String { rawValue }

        func perform(_ id: String, in fixture: Fixture) async throws {
            switch self {
            case .delete: try await fixture.backend.delete(messageIDs: [id], sourceID: fixture.source)
            case .moveWithUndo:
                _ = try await fixture.backend.moveWithUndo(
                    messageIDs: [id], from: fixture.folder(.drafts), to: fixture.folder(.trash), sourceID: fixture.source
                )
            case .archive:
                try await fixture.backend.move(messageIDs: [id], to: fixture.folder(.archive), sourceID: fixture.source)
            }
        }
    }

    // MARK: Newer here than on the server

    @Test("text the server has not confirmed is counted before sign-out, also after a relaunch")
    func failedEditIsCounted() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, _) = try await Self.saved(in: fixture)
        await fixture.client.setNetworkOffline(true)
        _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        #expect(await fixture.backend.unsyncedChangeCount() == 0, "The server already has this text")
        await fixture.saveOffline(Self.edited(draft))
        #expect(await fixture.backend.unsyncedChangeCount() == 1)
        let relaunched = MicrosoftGraphBackend(account: Self.account, client: fixture.client, store: fixture.store)
        #expect(await relaunched.unsyncedChangeCount() == 1)
        _ = try await fixture.backend.save(draft: Self.edited(draft), sourceID: fixture.source)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)
    }

    @Test("a reply is counted until its text and its files are on the server", arguments: ["updateDraft", "addAttachment"])
    func halfSavedReplyIsCounted(failingCall: String) async throws {
        let fixture = try await Self.makeFixture()
        var reply = try await Self.reply(in: fixture)
        reply.attachmentIDs = try await [Self.stageImage(fixture)]
        await fixture.client.failNext(failingCall, with: .networkFailure)
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: reply, sourceID: fixture.source)
        }?.isNetwork == true)
        #expect(await fixture.backend.unsyncedChangeCount() == 1)
        _ = try await fixture.backend.save(draft: reply, sourceID: fixture.source)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)
    }

    @Test("removing a draft from the list keeps newer text that is only on this device", arguments: ListRemoval.allCases)
    func listRemovalKeepsNewerText(removal: ListRemoval) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.saveOffline(Self.edited(draft))
        try await removal.perform(remoteID, in: fixture)

        let rows = try await fixture.listedDrafts()
        #expect(rows.map(\.id) == ["local"])
        #expect(rows.map(\.isOnlyOnThisDevice) == [true])
        #expect(try await Self.record("local", in: fixture)?.htmlBody == "<p>Newer</p>")
        #expect(await fixture.backend.unsyncedChangeCount() == 1)
    }

    @Test("emptying the Drafts folder and a full sync list newer text whose server draft is gone", arguments: [true, false])
    func removedServerDraftLeavesNewerTextListed(emptiesFolder: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.saveOffline(Self.edited(draft))
        if emptiesFolder {
            try await fixture.backend.flushFolder(id: "drafts", sourceID: fixture.source)
        } else {
            await fixture.client.removeElsewhere(remoteID)
            try await fixture.backend.refresh(folder: fixture.folder(.drafts), in: fixture.source)
        }
        #expect(try await fixture.listedDrafts().map(\.id) == ["local"])
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source)?.htmlBody == "<p>Newer</p>")
    }

    // MARK: Gone on the server

    @Test("a draft removed from the list is forgotten, and the open window saves its text as a new draft",
          arguments: ListRemoval.allCases)
    func removedDraftIsSavedAsNew(removal: ListRemoval) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        try await removal.perform(remoteID, in: fixture)
        for id in ["local", remoteID] {
            #expect(try await fixture.backend.draft(for: id, sourceID: fixture.source) == nil)
            #expect(try await Self.record(id, in: fixture) == nil)
        }
        #expect(try await fixture.listedDrafts().isEmpty)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        // The window still carries the old server ID. Offline, its text is kept as a draft on this device.
        await fixture.saveOffline(Self.edited(saved))
        #expect(try await fixture.listedDrafts().map(\.isOnlyOnThisDevice) == [true])
        #expect(await fixture.backend.keepsLocalCopy(of: Self.edited(saved)))
        let again = try await Self.saved(Self.edited(saved), in: fixture)
        #expect(again.draft.id == "local")
        #expect(again.remoteID != remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>Newer</p>"])
        #expect(await fixture.client.attachments(for: again.remoteID).map(\.name) == ["pic.png"])
        #expect(try await fixture.listedDrafts().map(\.id) == [again.remoteID])

        // Brev removed the old draft itself, so it knows that it was never sent.
        _ = try await fixture.backend.send(draft: again.draft, sourceID: fixture.source)
        #expect(await fixture.client.sentDraftScopes.map(\.id) == [again.remoteID])
    }

    @Test("a save finds its server draft gone, creates one new draft, and the next send asks first")
    func saveReplacesDraftRemovedElsewhere() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.removeElsewhere(remoteID)
        let first = try await Self.saved(Self.edited(draft), in: fixture)
        // A second window that still carries the old ID ends up on the same new draft.
        let second = try await Self.saved(Self.edited(draft, "<p>Newest</p>"), in: fixture)
        #expect(first.remoteID != remoteID)
        #expect(second.remoteID == first.remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>Newest</p>"])
        #expect(try await fixture.listedDrafts().map(\.id) == [first.remoteID])
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        // The old draft may have been sent from another app.
        let relaunched = MicrosoftGraphBackend(account: Self.account, client: fixture.client, store: fixture.store)
        try await relaunched.connect()
        await Self.expectMissingDraftWarning { _ = try await relaunched.send(draft: second.draft, sourceID: fixture.source) }
        #expect(await fixture.client.onServer(in: "sent").isEmpty)
        _ = try await relaunched.send(draft: second.draft, sourceID: fixture.source)
        #expect(await fixture.client.onServer(in: "sent").count == 1)
        #expect(try await fixture.listedDrafts().isEmpty)
    }

    @Test("a send whose server draft is gone asks first, keeps the text, and then sends once",
          arguments: ["updateDraft", "sendDraft"])
    func sendReportsMissingDraft(missingAt call: String) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.removeElsewhere(remoteID, before: call)
        await Self.expectMissingDraftWarning {
            _ = try await fixture.backend.send(draft: Self.edited(draft), sourceID: fixture.source)
        }
        #expect(await fixture.client.calls("sendMail").isEmpty)
        #expect(try await fixture.listedDrafts().map(\.isOnlyOnThisDevice) == [true])
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source)?.htmlBody == "<p>Newer</p>")

        _ = try await fixture.backend.send(draft: Self.edited(draft), sourceID: fixture.source)
        #expect(await fixture.client.sentMail.map(\.message.body.content) == ["<p>Newer</p>"])
        #expect(try await fixture.listedDrafts().isEmpty)
    }

    @Test("a sync that finds a saved draft gone lists nothing, and the open window asks before it sends",
          arguments: [false, true])
    func sendAfterSyncNoticedMissingDraft(isDeletedInBrev: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        let drafts = try await fixture.folder(.drafts)
        try await fixture.backend.refresh(folder: drafts, in: fixture.source)
        if isDeletedInBrev {
            try await fixture.backend.delete(messageIDs: [remoteID], sourceID: fixture.source)
        } else {
            await fixture.client.removeElsewhere(remoteID)
        }
        try await fixture.backend.refresh(folder: drafts, in: fixture.source)
        #expect(try await fixture.listedDrafts().isEmpty)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        // Only a draft that Brev did not delete itself may have been sent.
        if !isDeletedInBrev {
            await Self.expectMissingDraftWarning { _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source) }
            #expect(await fixture.client.sentMail.isEmpty)
        }
        _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        #expect(await fixture.client.sentMail.count == 1)
    }

    @Test("a second window does not send a draft again without asking")
    func secondWindowAsksBeforeSendingAgain() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, _) = try await Self.saved(in: fixture)
        _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        await Self.expectMissingDraftWarning { _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source) }
        #expect(await fixture.client.onServer(in: "sent").count == 1)
        #expect(await fixture.client.sentMail.isEmpty)
    }

    @Test("a draft saved while the first full sync runs keeps its server copy")
    func saveDuringFullSync() async throws {
        let fixture = try await Self.makeFixture()
        let (backend, source) = (fixture.backend, fixture.source)
        await fixture.client.runDuringNext("deltaMessages") {
            _ = try await backend.save(draft: Self.offer, sourceID: source)
        }
        try await backend.refresh(folder: fixture.folder(.drafts), in: source)
        let remoteID = try #require(await fixture.client.onServer().first?.id)
        #expect(try await Self.record("local", in: fixture)?.remoteID == remoteID)
        let cached = try await backend.cachedMessageHeaders(in: fixture.folder(.drafts), sourceID: source)
        #expect(cached.map(\.id) == [remoteID])
    }

    private static func expectMissingDraftWarning(_ operation: () async throws -> Void) async {
        guard case .backendSpecific(let text) = await backendError(operation) else {
            Issue.record("Expected a warning about the missing draft")
            return
        }
        #expect(text.contains("no longer on the server"))
        #expect(text.contains("Check Sent"))
    }

    @Test("a save never says that a draft it keeps does not exist")
    func failedReplacementIsNotReportedAsMissing() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.removeElsewhere(remoteID)
        await fixture.client.failNext("createDraft", with: .notFound("mailbox"))
        let error = await Self.backendError {
            _ = try await fixture.backend.save(draft: Self.edited(draft), sourceID: fixture.source)
        }
        // Compose answers "not found" with a new draft ID, which would leave this copy behind as a duplicate.
        #expect(error != nil)
        #expect(!Self.isNotFound(error))
        #expect(await fixture.backend.keepsLocalCopy(of: Self.edited(draft)))
        #expect(try await fixture.listedDrafts().map(\.id) == ["local"])
    }

    @Test("discarding a draft whose server copy is known to be gone removes only what is on this device")
    func discardAfterServerDraftIsGone() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        try await fixture.backend.delete(messageIDs: [remoteID], sourceID: fixture.source)
        await fixture.saveOffline(Self.edited(draft))
        #expect(try await fixture.listedDrafts().map(\.id) == ["local"])
        await fixture.client.setNetworkOffline(true)
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        #expect(try await Self.record("local", in: fixture) == nil)
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
    }

    // MARK: Send that fails

    @Test("discard after a failed reply send deletes the draft the send created")
    func failedReplySendCanBeDiscarded() async throws {
        let fixture = try await Self.makeFixture()
        let reply = try await Self.reply(in: fixture)
        await fixture.client.failNext("sendDraft", with: .forbidden(code: "ErrorSendAsDenied", message: nil))
        #expect(await Self.backendError { _ = try await fixture.backend.send(draft: reply, sourceID: fixture.source) } != nil)
        let created = try #require(await fixture.client.onServer().first)

        // The composer never learned the server ID, because the send threw.
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: nil, sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage") == ["deleteMessage:me:\(created.id)"])
        #expect(await fixture.client.onServer().isEmpty)
        #expect(try await fixture.listedDrafts().isEmpty)
    }

    // MARK: Files

    @Test("a draft deleted from the list while its window is open is still sent with its image")
    func deletedRowKeepsFilesOfOpenWindow() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        await fixture.saveOffline(draft)
        try await fixture.backend.delete(messageIDs: ["local"], sourceID: fixture.source)
        #expect(try await fixture.listedDrafts().isEmpty)

        // A later save stores the file again, so the draft can be opened after a relaunch.
        await fixture.saveOffline(draft)
        #expect(await fixture.backend.keepsLocalCopy(of: draft))
        try await fixture.backend.delete(messageIDs: ["local"], sourceID: fixture.source)
        _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        #expect(await fixture.client.sentMail.map { $0.message.attachments?.map(\.name) } == [["pic.png"]])
    }

    @Test("a missing file stops the save and the send instead of being left out", arguments: [false, true])
    func missingFileIsReported(hasServerDraft: Bool) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        if hasServerDraft { draft = try await Self.saved(draft, in: fixture).draft }
        try await fixture.store.removeStagedAttachments(
            forDraftIDs: ["local"], accountID: Self.account.id, mailboxKey: "me"
        )
        let relaunched = MicrosoftGraphBackend(account: Self.account, client: fixture.client, store: fixture.store)
        try await relaunched.connect()
        for operation in ["save", "send"] {
            let error = await Self.backendError {
                if operation == "save" {
                    _ = try await relaunched.save(draft: Self.edited(draft), sourceID: fixture.source)
                } else {
                    _ = try await relaunched.send(draft: Self.edited(draft), sourceID: fixture.source)
                }
            }
            guard case .backendSpecific(let text) = error else {
                Issue.record("Expected \(operation) to report the missing file, got \(String(describing: error))")
                continue
            }
            #expect(text.contains("no longer on this device"))
        }
        #expect(await fixture.client.calls("sendMail").isEmpty)
        #expect(await fixture.client.calls("sendDraft").isEmpty)
        #expect(await fixture.client.calls("deleteAttachment").isEmpty)
        #expect(try await Self.record("local", in: fixture)?.htmlBody == "<p>Newer</p>")
    }

    @Test("a file added while an older version of the draft is being saved is kept")
    func fileAddedDuringSaveIsKept() async throws {
        let fixture = try await Self.makeFixture()
        var newer = Self.offer
        newer.attachmentIDs = try await [Self.stageImage(fixture)]
        let (_, remoteID) = try await Self.saved(in: fixture)
        _ = try await Self.saved(newer, in: fixture)
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["pic.png"])
        let image = try await fixture.store.stagedAttachments(
            forDraftIDs: ["local"], accountID: Self.account.id, mailboxKey: "me"
        )
        #expect(image.map(\.filename) == ["pic.png"])
    }

    @Test("a file that another app removed from the server draft is uploaded again")
    func fileRemovedElsewhereIsUploadedAgain() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        let uploaded = try #require(await fixture.client.attachments(for: remoteID).first)
        try await fixture.client.deleteAttachment(messageID: remoteID, attachmentID: uploaded.id, scope: .me)
        _ = try await fixture.backend.save(draft: Self.edited(saved), sourceID: fixture.source)
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["pic.png"])
    }

    // MARK: Changed by Brev, not by another app

    enum OwnChange: String, CaseIterable, CustomTestStringConvertible {
        case flag, read, label
        var testDescription: String { rawValue }

        func perform(_ id: String, in fixture: Fixture) async throws {
            switch self {
            case .flag: try await fixture.backend.setFlagged(true, for: [id], sourceID: fixture.source)
            case .read: try await fixture.backend.setRead(false, for: [id], sourceID: fixture.source)
            case .label:
                try await fixture.backend.setLabels(["Projects"], isEnabled: true, for: [id], sourceID: fixture.source)
            }
        }
    }

    @Test("flagging, reading or labelling a draft in Brev does not count as a change made elsewhere",
          arguments: OwnChange.allCases, [false, true])
    func ownChangeAllowsDiscard(change: OwnChange, isChangedElsewhere: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        if isChangedElsewhere { await fixture.client.editElsewhere(remoteID) }
        try await change.perform(remoteID, in: fixture)
        let error = await Self.backendError {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        // Brev's own change must not hide one that another app made before it.
        #expect((error != nil) == isChangedElsewhere)
        #expect(await fixture.client.onServer().isEmpty != isChangedElsewhere)
    }

    // MARK: Open in another window

    @Test("a window that never saved may discard only a server draft that no other window has saved", arguments: [false, true])
    func unsavedWindowDiscardsItsServerDraft(isSavedByOtherWindow: Bool) async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([
            MicrosoftGraphMessage(id: "remote", parentFolderId: "drafts", subject: "From Outlook", isDraft: true)
        ], scopeKey: "me")
        if isSavedByOtherWindow {
            _ = try await Self.saved(Draft(id: "other", remoteID: "remote", subject: "Newer"), in: fixture)
        }
        // Compose passes its own draft ID, which was never stored.
        let error = await Self.backendError {
            try await fixture.backend.discard(draftID: "never-saved", confirmedRemoteID: "remote", sourceID: fixture.source)
        }
        #expect(Self.isNotFound(error) == isSavedByOtherWindow)
        #expect(await fixture.client.onServer().map(\.subject) == (isSavedByOtherWindow ? ["Newer"] : []))
        #expect(try await Self.record("other", in: fixture)?.subject == (isSavedByOtherWindow ? "Newer" : nil))
    }

    @Test("two windows that edit one server draft offline both keep their text")
    func secondWindowKeepsFirstWindowsText() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([
            MicrosoftGraphMessage(id: "remote", parentFolderId: "drafts", subject: "From Outlook", isDraft: true)
        ], scopeKey: "me")
        await fixture.saveOffline(Draft(id: "first", remoteID: "remote", subject: "First"))
        await fixture.saveOffline(Draft(id: "second", remoteID: "remote", subject: "Second"))
        #expect(try await Self.record("first", in: fixture)?.subject == "First")
        #expect(try await Self.record("second", in: fixture)?.subject == "Second")
        #expect(await fixture.backend.unsyncedChangeCount() == 2)
        #expect(try await Set(fixture.listedDrafts().map(\.id)) == ["first", "remote"])
    }

    @Test("a window that saves during and after another window's discard keeps one draft with its text", arguments: [false, true])
    func saveAroundDiscardKeepsText(isOffline: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        let (backend, client, source, during) = (fixture.backend, fixture.client, fixture.source, Self.edited(draft))
        await client.runDuringNext("deleteMessage") {
            if isOffline { await client.setNetworkOffline(true) }
            _ = try? await backend.save(draft: during, sourceID: source)
            await client.setNetworkOffline(false)
        }
        try await backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: source)
        #expect(try await fixture.listedDrafts().map(\.isOnlyOnThisDevice) == [isOffline])

        // The window may still carry the deleted ID.
        _ = try await Self.saved(Self.edited(draft, "<p>Newest</p>"), in: fixture)
        #expect(await Self.serverTexts(fixture) == ["<p>Newest</p>"])
        #expect(try await fixture.listedDrafts().map(\.isOnlyOnThisDevice) == [false])
    }

    @Test("text that another window stores while a draft is being sent is kept")
    func editDuringSendIsKept() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, _) = try await Self.saved(in: fixture)
        let (backend, client, source, newer) = (fixture.backend, fixture.client, fixture.source, Self.edited(draft))
        await client.runDuringNext("sendDraft") {
            await client.setNetworkOffline(true)
            _ = try? await backend.save(draft: newer, sourceID: source)
            await client.setNetworkOffline(false)
        }
        _ = try await backend.send(draft: draft, sourceID: source)
        #expect(await client.onServer(in: "sent").map { $0.body?.content } == [Self.offer.htmlBody])
        #expect(try await fixture.listedDrafts().map(\.isOnlyOnThisDevice) == [true])
        #expect(try await Self.record("local", in: fixture)?.htmlBody == "<p>Newer</p>")
    }

    // MARK: Listing while the server does not answer

    @Test("a local draft does not hide why the server refused to list Drafts", arguments: [
        MicrosoftGraphError.reauthenticationRequired, .forbidden(code: nil, message: nil), .rateLimited(retryAfter: nil),
        .serverError(statusCode: 503, code: nil)
    ])
    func localDraftDoesNotHideServerErrors(error: MicrosoftGraphError) async throws {
        let fixture = try await Self.makeFixture()
        await fixture.saveOffline(Self.offer)
        let drafts = try await fixture.folder(.drafts)
        await fixture.client.failNext("listMessages", with: error)
        let shown = await Self.backendError {
            _ = try await fixture.backend.messages(in: drafts, sourceID: fixture.source, pageToken: nil)
        }
        let expected = MicrosoftGraphBackend.mapError(error)
        #expect(shown?.localizedDescription == expected.localizedDescription)
    }

    @Test("without a connection, Drafts lists the local draft and every cached one", arguments: [false, true])
    func disconnectedDraftsListIsComplete(isDisconnected: Bool) async throws {
        let fixture = try await Self.makeFixture()
        await fixture.saveOffline(Self.offer)
        try await fixture.store.upsertMessages((0 ..< 60).map {
            MicrosoftGraphMessage(id: "d\($0)", parentFolderId: "drafts", receivedDateTime: "2026-12-01T10:00:00Z")
                .toMessageHeader(fallbackFolderID: "drafts")
        }, accountID: Self.account.id, mailboxKey: "me")
        let drafts = try await fixture.folder(.drafts)
        if isDisconnected { await fixture.backend.disconnect() } else { await fixture.client.setNetworkOffline(true) }
        let page = try await fixture.backend.messages(in: drafts, sourceID: fixture.source, pageToken: nil)
        // No next page follows, so the list would drop everything that is missing here.
        #expect(page.nextPageToken == nil)
        #expect(page.headers.count == 61)
        #expect(page.headers.first?.id == "local")
    }
}
