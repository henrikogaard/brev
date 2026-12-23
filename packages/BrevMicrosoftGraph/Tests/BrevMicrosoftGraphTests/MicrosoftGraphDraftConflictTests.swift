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

/// A server draft that another app changes, or that Brev changes without getting the answer.
extension MicrosoftGraphLocalDraftTests {
    private static let outlookText = "<p>From Outlook</p>"

    private static func relaunch(_ fixture: Fixture, connects: Bool = true) async throws -> Fixture {
        let backend = MicrosoftGraphBackend(account: account, client: fixture.client, store: fixture.store)
        if connects { try await backend.connect() }
        return Fixture(store: fixture.store, client: fixture.client, backend: backend, source: fixture.source)
    }

    private static func open(_ id: String, in fixture: Fixture) async throws -> Draft? {
        try await fixture.backend.draft(for: id, sourceID: fixture.source)
    }

    /// The texts of the drafts the user can open from Drafts.
    private static func openableTexts(_ fixture: Fixture) async throws -> [String] {
        var texts: [String] = []
        for row in try await fixture.listedDrafts() {
            try await texts.append(open(row.id, in: fixture)?.htmlBody ?? "nothing")
        }
        return texts
    }

    private static func expectExplanation(_ operation: () async throws -> Void) async {
        guard case .backendSpecific(let text) = await backendError(operation) else {
            Issue.record("Expected an explanation")
            return
        }
        #expect(text.contains("changed in another app"))
    }

    // MARK: Opening

    @Test("a draft opens in the version another app saved last", arguments: [true, false])
    func openShowsNewerServerVersion(isSavedByBrev: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let remoteID: String
        if isSavedByBrev {
            remoteID = try await Self.saved(in: fixture).remoteID
        } else {
            remoteID = "remote"
            await fixture.client.seedMessages([MicrosoftGraphMessage(
                id: remoteID, conversationId: "conv", parentFolderId: "drafts", subject: "Offer", isDraft: true,
                toRecipients: Self.offer.to.map(MicrosoftGraphRecipient.init(correspondent:)),
                body: MicrosoftGraphItemBody(contentType: "html", content: Self.offer.htmlBody)
            )], scopeKey: "me")
            // The list and the reader have cached the first version.
            _ = try await fixture.listedDrafts()
            _ = try await fixture.backend.body(for: remoteID, sourceID: fixture.source)
        }
        await fixture.client.editElsewhere(remoteID)

        var opened = try #require(try await Self.open(remoteID, in: fixture))
        #expect(opened.subject == "Outlook subject")
        #expect(opened.htmlBody.contains("From Outlook"))
        #expect(opened.to == Self.offer.to)
        #expect(opened.remoteID == remoteID)
        // Compose asks again before it opens, and accepts only the same draft.
        #expect(try await Self.open(remoteID, in: fixture) == opened)
        #expect(try await fixture.backend.localDraftAttachments(for: opened, sourceID: fixture.source).isEmpty)

        opened.htmlBody = "<p>From Outlook, then Brev</p>"
        #expect(try await Self.saved(opened, in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>From Outlook, then Brev</p>"])
        #expect(try await fixture.backend.body(for: remoteID, sourceID: fixture.source).html?.contains("then Brev") == true)
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
        #expect(await fixture.backend.unsyncedChangeCount() == 0)
    }

    @Test("a draft whose files changed in another app opens with the files the server has, and a save keeps them")
    func openTakesFilesFromServer() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.htmlBody = "<p>Offer</p><img src=\"cid:pic\">"
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (_, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.attachElsewhere("terms.txt", data: Data("terms".utf8), to: remoteID)

        let restored = try await Self.relaunch(fixture)
        var opened = try #require(try await Self.open(remoteID, in: restored))
        let files = try await restored.backend.localDraftAttachments(for: opened, sourceID: fixture.source)
        #expect(files.map(\.filename) == ["pic.png", "terms.txt"])
        #expect(files.map(\.data) == [Data("pic".utf8), Data("terms".utf8)])
        #expect(files.map(\.contentID) == ["pic", nil])

        opened.subject = "Edited"
        #expect(try await Self.saved(opened, in: restored).remoteID == remoteID)
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["pic.png", "terms.txt"])
        #expect(await fixture.client.calls("deleteAttachment").isEmpty)
        #expect(await fixture.client.onServer().map(\.subject) == ["Edited"])
    }

    @Test("a draft whose text and files are still Brev's own stays the stored one, whatever gave it a new version",
          arguments: ["flag elsewhere", "last answer lost"])
    func openKeepsOwnDraft(cause: String) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        // The save asks for the version once more after it has uploaded a file.
        if cause == "last answer lost" { await fixture.client.failNext("fetchMessage", with: .networkFailure) }
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        if cause == "flag elsewhere" { await fixture.client.flagElsewhere(remoteID) }

        #expect(try await Self.open(remoteID, in: fixture) == saved)
        // The version is known from then on.
        await fixture.client.resetRecordedCalls()
        #expect(try await Self.open(remoteID, in: fixture) == saved)
        #expect(await fixture.client.recordedCalls == ["fetchMessage:me:\(remoteID)"])
        await fixture.client.setNetworkOffline(true)
        #expect(try await Self.open(remoteID, in: fixture) == saved)
    }

    @Test("a draft that lost a file in another app opens without it")
    func openShowsFileRemovedElsewhere() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (_, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.removeFilesElsewhere(from: remoteID)
        let opened = try #require(try await Self.open(remoteID, in: fixture))
        #expect(opened.attachmentIDs.isEmpty)
        _ = try await fixture.backend.send(draft: opened, sourceID: fixture.source)
        #expect(await fixture.client.calls("addAttachment").count == 1)
    }

    @Test("a file that another app removed is sent, also after an attempt to upload it again has failed")
    func sendUploadsFileRemovedElsewhere() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.removeFilesElsewhere(from: remoteID)
        await fixture.client.failNext("addAttachment", with: .networkFailure)
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: saved, sourceID: fixture.source)
        }?.isNetwork == true)

        let restored = try await Self.relaunch(fixture)
        let opened = try #require(try await Self.open(remoteID, in: restored))
        #expect(opened == saved)
        _ = try await restored.backend.send(draft: opened, sourceID: fixture.source)
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["pic.png"])
    }

    @Test("a draft that is too large for the composer stays in the other app, and Brev keeps its own copy")
    func openRefusesHugeDraft() async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID, html: "<p>\(String(repeating: "long text ", count: 60000))</p>")
        let error = await Self.backendError { _ = try await Self.open(remoteID, in: fixture) }
        #expect(error?.localizedDescription.contains("too large to edit in Brev") == true)
        #expect(try await Self.record("local", in: fixture) == saved)
        await fixture.client.setNetworkOffline(true)
        #expect(try await Self.open(remoteID, in: fixture) == saved)
    }

    @Test("a file that Graph does not count and the text does not show is still opened with the draft")
    func openTakesUncountedFile() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (_, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.editElsewhere(remoteID)
        let opened = try #require(try await Self.open(remoteID, in: fixture))
        let files = try await fixture.backend.localDraftAttachments(for: opened, sourceID: fixture.source)
        #expect(files.map(\.filename) == ["pic.png"])
    }

    @Test("a draft opens from this device when the server cannot be asked", arguments: [true, false])
    func openWorksWithoutServer(isOffline: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        if isOffline {
            await fixture.client.setNetworkOffline(true)
        } else {
            await fixture.client.failNext("fetchMessage", with: .serverError(statusCode: 503, code: nil))
        }
        #expect(try await Self.open(remoteID, in: fixture) == draft)
    }

    @Test("opening a draft with newer text here and a newer version on the server leads to both")
    func openKeepsUnsyncedTextBesideServerVersion() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.saveOffline(Self.edited(draft))
        #expect(try await Self.open(remoteID, in: fixture)?.htmlBody == "<p>Newer</p>")
        await fixture.client.editElsewhere(remoteID)

        let restored = try await Self.relaunch(fixture)
        #expect(try await Self.open(remoteID, in: restored)?.htmlBody.contains("From Outlook") == true)
        let rows = try await restored.listedDrafts()
        #expect(Set(rows.map(\.id)) == ["local", remoteID])
        #expect(try await Self.open("local", in: restored)?.htmlBody == "<p>Newer</p>")
        #expect(await restored.backend.unsyncedChangeCount() == 1)
    }

    // MARK: Saving

    enum ChangeElsewhere: String, CaseIterable, CustomTestStringConvertible {
        case text, subject, file
        var testDescription: String { rawValue }

        func perform(on id: String, in fixture: Fixture) async {
            switch self {
            case .text: await fixture.client.editElsewhere(id, subject: MicrosoftGraphLocalDraftTests.offer.subject)
            case .subject: await fixture.client.editElsewhere(id, html: MicrosoftGraphLocalDraftTests.offer.htmlBody)
            case .file: await fixture.client.attachElsewhere("terms.txt", data: Data("terms".utf8), to: id)
            }
        }
    }

    @Test("a save on top of an older version leaves the newer one alone and becomes a draft of its own",
          arguments: ChangeElsewhere.allCases, [false, true])
    func saveKeepsVersionChangedElsewhere(change: ChangeElsewhere, isOfflineFirst: Bool) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await change.perform(on: remoteID, in: fixture)
        let theirs = try #require(await fixture.client.onServer().first)
        let theirFiles = await fixture.client.attachments(for: remoteID)
        // Brev cannot ask the server yet, but the text must be safe.
        if isOfflineFirst {
            await fixture.saveOffline(Self.edited(saved))
            #expect(try await Self.record("local", in: fixture)?.htmlBody == "<p>Newer</p>")
        }

        let own = try await Self.saved(Self.edited(saved), in: fixture)
        #expect(own.draft.id == "local")
        #expect(own.remoteID != remoteID)
        // A window that has not learned the new ID stays on its own draft.
        #expect(try await Self.saved(Self.edited(saved, "<p>Newest</p>"), in: fixture).remoteID == own.remoteID)
        #expect(await fixture.client.onServer().first { $0.id == remoteID } == theirs)
        #expect(await fixture.client.attachments(for: remoteID) == theirFiles)
        #expect(await fixture.client.onServer().first { $0.id == own.remoteID }?.body?.content == "<p>Newest</p>")
        #expect(await fixture.client.attachments(for: own.remoteID).map(\.name) == ["pic.png"])
        #expect(try await Set(fixture.listedDrafts().map(\.id)) == [remoteID, own.remoteID])
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        // Discarding the user's draft must not touch the other one.
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: own.remoteID, sourceID: fixture.source)
        #expect(await fixture.client.onServer().map(\.id) == [remoteID])
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
    }

    @Test("a draft that became its own stays so in a new session while its window still names the other one",
          arguments: ["save", "send", "discard"])
    func separationSurvivesNewSession(action: String) async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID)
        await fixture.client.failNext("createDraft", with: .serverError(statusCode: 503, code: nil))
        let draft = Self.edited(saved)
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        } != nil)

        // Signing in again replaces the backend under an open window.
        let restored = try await Self.relaunch(fixture)
        switch action {
        case "save": #expect(try await Self.saved(draft, in: restored).remoteID != remoteID)
        case "send": _ = try await restored.backend.send(draft: draft, sourceID: fixture.source)
        default: try await restored.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        #expect(await fixture.client.onServer().first { $0.id == remoteID }?.body?.content == Self.outlookText)
        #expect(await fixture.client.sentMail.map(\.message.body.content) == (action == "send" ? ["<p>Newer</p>"] : []))
    }

    @Test("the user is told once that the text became a separate draft",
          arguments: ["save", "open", "older window"])
    func separationIsTold(place: String) async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        if place == "open" { await fixture.saveOffline(Self.edited(saved)) }
        await fixture.client.editElsewhere(remoteID)
        let events = fixture.backend.subscribeToChanges()
        if place != "save" { _ = try await Self.open(remoteID, in: fixture) }
        for text in ["<p>Newer</p>", "<p>Newest</p>"] {
            _ = try await Self.saved(Self.edited(saved, text), in: fixture)
        }
        await fixture.backend.disconnect()
        var count = 0
        for await event in events where event == .draftKeptSeparately {
            count += 1
        }
        #expect(count == 1)
    }

    @Test("a window whose draft was opened again in a newer version saves its text beside that version")
    func olderWindowKeepsBothVersions() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.editElsewhere(remoteID)
        let opened = try #require(try await Self.open(remoteID, in: fixture))
        #expect(opened.id != "local")

        let own = try await Self.saved(Self.edited(saved), in: fixture)
        #expect(own.remoteID != remoteID)
        #expect(await Self.serverTexts(fixture) == [Self.outlookText, "<p>Newer</p>"])
        #expect(await fixture.client.attachments(for: own.remoteID).map(\.name) == ["pic.png"])
        // The newer window still owns the server draft it opened.
        #expect(try await Self.saved(Self.edited(opened, "<p>Newest</p>"), in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>Newer</p>", "<p>Newest</p>"])
    }

    @Test("a window whose draft was opened again after only a flag was set elsewhere goes on with the same draft")
    func olderWindowGoesOnAfterFlag() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.flagElsewhere(remoteID)
        _ = try await Self.open(remoteID, in: fixture)

        #expect(try await Self.saved(Self.edited(saved), in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>Newer</p>"])
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["pic.png"])
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
        _ = try await fixture.backend.send(draft: Self.edited(saved), sourceID: fixture.source)
    }

    @Test("text typed on top of a cached version stays apart from a newer one, also when the first save fails")
    func saveOnTopOfCachedVersion() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([MicrosoftGraphMessage(
            id: "remote", parentFolderId: "drafts", subject: "Offer", isDraft: true,
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>First</p>")
        )], scopeKey: "me")
        _ = try await fixture.listedDrafts()
        _ = try await fixture.backend.body(for: "remote", sourceID: fixture.source)
        // Offline, compose opens the cached text under an ID of its own.
        await fixture.client.setNetworkOffline(true)
        #expect(try await Self.open("remote", in: fixture) == nil)
        let typed = Draft(id: "window", remoteID: "remote", subject: "Offer", htmlBody: "<p>First, then more</p>")
        await fixture.saveOffline(typed)
        await fixture.client.editElsewhere("remote")

        #expect(try await Self.saved(typed, in: fixture).remoteID != "remote")
        #expect(await Self.serverTexts(fixture) == ["<p>First, then more</p>", Self.outlookText])
    }

    @Test("a save with nothing newer leaves the version from another app as the only draft")
    func unchangedSaveMakesNoCopy() async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID)
        #expect(try await Self.saved(saved, in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        // The window still shows the older text, so sending it needs a question.
        await Self.expectExplanation { _ = try await fixture.backend.send(draft: saved, sourceID: fixture.source) }
        _ = try await fixture.backend.send(draft: saved, sourceID: fixture.source)
        #expect(await fixture.client.sentMail.map(\.message.body.content) == [Self.offer.htmlBody])
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
    }

    @Test("a new reply whose files could not be uploaded is protected from then on")
    func partlySavedReplyIsProtected() async throws {
        let fixture = try await Self.makeFixture()
        var reply = try await Self.reply(in: fixture)
        reply.attachmentIDs = try await [Self.stageImage(fixture)]
        await fixture.client.failNext("addAttachment", with: .serverError(statusCode: 503, code: nil))
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: reply, sourceID: fixture.source)
        } != nil)
        let remoteID = try #require(await fixture.client.onServer().first?.id)
        await fixture.client.editElsewhere(remoteID)

        #expect(try await Self.saved(reply, in: fixture).remoteID != remoteID)
        #expect(await fixture.client.onServer().first { $0.id == remoteID }?.body?.content == Self.outlookText)
    }

    @Test("a flag set in another app does not split a draft in two")
    func flagElsewhereIsNoConflict() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.htmlBody = "<p>Dear&nbsp;Bob,</p><p>5 &lt; 6 &amp; more</p>"
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.flagElsewhere(remoteID)
        #expect(try await Self.saved(Self.edited(saved), in: fixture).remoteID == remoteID)
        await fixture.client.flagElsewhere(remoteID)
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        #expect(await fixture.client.onServer().isEmpty)
    }

    @Test("a reply that was changed in another app is saved as a second reply")
    func replyChangedElsewhere() async throws {
        let fixture = try await Self.makeFixture()
        let (reply, remoteID) = try await Self.saved(Self.reply(in: fixture), in: fixture)
        await fixture.client.editElsewhere(remoteID)
        let own = try await Self.saved(Self.edited(reply), in: fixture)
        #expect(own.remoteID.hasPrefix("reply-"))
        #expect(await Self.serverTexts(fixture) == [Self.outlookText, "<p>Newer</p>"])
    }

    @Test("a save asks for the version once, and reads the file list only when files may differ")
    func saveRequests() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        var saved = try await Self.saved(draft, in: fixture).draft
        func calls(_ draft: Draft) async throws -> [String] {
            await fixture.client.resetRecordedCalls()
            saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
            return await fixture.client.recordedCalls.map { String($0.prefix { $0 != ":" }) }
        }
        #expect(try await calls(Self.edited(saved)) == ["fetchMessage", "updateDraft"])
        #expect(try await calls(saved) == ["fetchMessage"])
        saved.attachmentIDs = []
        #expect(try await calls(saved) == [
            "fetchMessage", "updateDraft", "listAttachments", "deleteAttachment", "fetchMessage"
        ])
    }

    /// A draft that Brev can only show in a simpler form.
    private static let richHTML = """
    <div style="color:#C00000">Dear Bob, 10<sup>6</sup> units <img src="https://example.org/logo.png"></div>\
    <table><tr><td rowspan="2">A</td><td>B</td></tr><tr><td>C</td></tr></table><ol start="4"><li>Sign</li></ol>
    """

    @Test("a draft from another app keeps its HTML when it is saved or sent without edits, also in a new version",
          arguments: ["nothing", "flag", "file removed"], [false, true])
    func uneditedDraftKeepsServerHTML(change: String, isSent: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID, html: Self.richHTML)
        await fixture.client.attachElsewhere("terms.txt", data: Data("terms".utf8), to: remoteID)
        let opened = try #require(try await Self.open(remoteID, in: fixture))
        switch change {
        case "flag": await fixture.client.flagElsewhere(remoteID)
        case "file removed": await fixture.client.removeFilesElsewhere(from: remoteID)
        default: break
        }

        if isSent {
            _ = try await fixture.backend.send(draft: opened, sourceID: fixture.source)
            let sent = try #require(await fixture.client.onServer(in: "sent").first)
            #expect(sent.body?.content == Self.richHTML)
            #expect(await fixture.client.attachments(for: sent.id).map(\.name) == ["terms.txt"])
            return
        }
        #expect(try await Self.saved(opened, in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == [Self.richHTML])
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["terms.txt"])
        #expect(await fixture.backend.unsyncedChangeCount() == 0)
        // The new version is known from then on.
        await fixture.client.resetRecordedCalls()
        _ = try await Self.saved(opened, in: fixture)
        #expect(await fixture.client.recordedCalls == ["fetchMessage:me:\(remoteID)"])
        #expect(try await Self.open(remoteID, in: fixture) == opened)

        // An edit is still written, and a change in another app still noticed.
        #expect(try await Self.saved(Self.edited(opened), in: fixture).remoteID == remoteID)
        #expect(await Self.serverTexts(fixture) == ["<p>Newer</p>"])
        await fixture.client.editElsewhere(remoteID)
        await Self.expectExplanation {
            _ = try await fixture.backend.send(draft: Self.edited(opened), sourceID: fixture.source)
        }
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
    }

    @Test("a change in another app is noticed after an unedited save has stored a new version")
    func changeAfterUneditedSaveIsNoticed() async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID, html: Self.richHTML)
        let opened = try #require(try await Self.open(remoteID, in: fixture))
        await fixture.client.flagElsewhere(remoteID)
        _ = try await Self.saved(opened, in: fixture)
        await fixture.client.editElsewhere(remoteID)
        await Self.expectExplanation { _ = try await fixture.backend.send(draft: opened, sourceID: fixture.source) }
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
    }

    @Test("a picture that Brev lists as an attachment is one for the recipient after an edit, and stays as it was without",
          arguments: ["unedited", "unedited after a flag", "edited", "edited, upload fails", "edited, removal fails"])
    func unshowablePictureIsSentAsAttachment(course: String) async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        let html = "<p>Dear Bob</p><img src=\"cid:pic\">"
        let picture = MicrosoftGraphAttachment(
            id: "P1", name: "IMG_1.HEIC", contentType: "image/heic", isInline: true, contentId: "pic", contentBytes: "cGlj"
        )
        await fixture.client.seedAttachment(picture, for: remoteID)
        await fixture.client.editElsewhere(remoteID, html: html)
        let restored = try await Self.relaunch(fixture)
        var draft = try #require(try await Self.open(remoteID, in: restored))
        let files = try await restored.backend.localDraftAttachments(for: draft, sourceID: fixture.source)
        #expect(files.map(\.isInline) == [false])
        #expect(files.map(\.contentID) == [nil])

        let isEdited = course.hasPrefix("edited")
        if course.hasSuffix("flag") { await fixture.client.flagElsewhere(remoteID) }
        if isEdited {
            draft.htmlBody += "<p>Newer</p>"
            let failingCall = course.contains("upload") ? "addAttachment" : course.contains("removal") ? "deleteAttachment" : nil
            if let failingCall {
                await fixture.client.failNext(failingCall, with: .networkFailure)
                #expect(await Self.backendError {
                    _ = try await restored.backend.save(draft: draft, sourceID: fixture.source)
                }?.isNetwork == true)
            }
            draft = try await Self.saved(draft, in: restored).draft
            // The files are in place now, so the next save does not read them.
            await fixture.client.resetRecordedCalls()
            draft.subject = "Edited"
            _ = try await Self.saved(draft, in: restored)
            #expect(await fixture.client.recordedCalls.count == 2)
        }
        _ = try await restored.backend.send(draft: draft, sourceID: fixture.source)
        let sent = try #require(await fixture.client.onServer(in: "sent").first)
        let sentFiles = await fixture.client.attachments(for: sent.id)
        if isEdited {
            #expect(sentFiles.map(\.name) == ["IMG_1.HEIC"])
            #expect(!sentFiles.contains { $0.isInline == true })
            #expect(sentFiles.map(\.contentBytes) == ["cGlj"])
            #expect(try await fixture.client.fetchMessage(id: sent.id, scope: .me, includeBody: false).hasAttachments == true)
        } else {
            #expect(sentFiles == [picture])
            #expect(sent.body?.content == html)
        }
    }

    @Test("a picture deleted in another app is still sent when the window shows it, and missing from a draft opened later",
          arguments: ["send", "save and send", "save, open and send", "open and send"], [false, true])
    func pictureDeletedElsewhere(course: String, fileIsGoneToo: Bool) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.htmlBody = "<p>See this:</p><p><img src=\"cid:pic\"></p>"
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let saved = try await Self.saved(draft, in: fixture)
        var window = saved.draft
        // The text without the picture reads the same, so it is not a conflict.
        await fixture.client.editElsewhere(saved.remoteID, subject: draft.subject, html: "<p>See this:</p>")
        if fileIsGoneToo { await fixture.client.removeFilesElsewhere(from: saved.remoteID) }
        if course.contains("save") {
            window = try await Self.saved(window, in: fixture).draft
            #expect(await Self.serverTexts(fixture) == [draft.htmlBody])
            #expect(await fixture.client.attachments(for: saved.remoteID).map(\.name) == ["pic.png"])
        }
        if course.contains("open") { window = try #require(try await Self.open(saved.remoteID, in: fixture)) }
        #expect(window.htmlBody.contains("cid:pic") == (course != "open and send"))

        _ = try await fixture.backend.send(draft: window, sourceID: fixture.source)
        let sent = try #require(await fixture.client.onServer(in: "sent").first)
        #expect(sent.body?.content == (course == "open and send" ? "<p>See this:</p>" : draft.htmlBody))
        #expect(await fixture.client.attachments(for: sent.id).count == window.attachmentIDs.count)
    }

    @Test("a hidden file that is too large for an ordinary upload does not block an edited draft",
          arguments: [3 * 1024 * 1024, 3])
    func largeHiddenFileIsLeftInPlace(size: Int) async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        let picture = MicrosoftGraphAttachment(
            id: "P1", name: "IMG_1.HEIC", contentType: "image/heic", isInline: true, contentId: "pic",
            contentBytes: Data(count: size).base64EncodedString()
        )
        await fixture.client.seedAttachment(picture, for: remoteID)
        await fixture.client.editElsewhere(remoteID, html: "<p>Dear Bob</p><img src=\"cid:pic\">")
        var draft = try #require(try await Self.open(remoteID, in: fixture))
        for text in ["<p>Newer</p>", "<p>Newest</p>"] {
            draft.htmlBody += text
            await fixture.client.failNextUpload(
                named: "IMG_1.HEIC", with: .httpError(statusCode: 413, code: "RequestBodyTooLarge", message: nil)
            )
            draft = try await Self.saved(draft, in: fixture).draft
            #expect(await fixture.backend.unsyncedChangeCount() == 0)
        }
        _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        let sent = try #require(await fixture.client.onServer(in: "sent").first)
        #expect(sent.body?.content == draft.htmlBody)
        #expect(await fixture.client.attachments(for: sent.id) == [picture])
    }

    // MARK: Lost answers

    enum LostAnswer: String, CaseIterable, CustomTestStringConvertible {
        case updateDraft, addAttachment, deleteAttachment, updateMessage
        var testDescription: String { rawValue }
    }

    /// Changes a saved draft so that the server applies the change but Brev never hears of it.
    private static func loseAnswer(
        _ call: LostAnswer, to draft: Draft, in fixture: Fixture
    ) async throws -> Draft {
        var draft = draft
        switch call {
        case .updateDraft, .updateMessage: break
        case .addAttachment:
            try await draft.attachmentIDs.append(fixture.backend.uploadAttachment(
                draftID: "local", data: Data("more".utf8), filename: "more.txt", mimeType: "text/plain",
                sourceID: fixture.source
            ))
        case .deleteAttachment: draft.attachmentIDs = []
        }
        await fixture.client.runDuringNext(call.rawValue) { throw MicrosoftGraphError.networkFailure }
        let changed = edited(draft)
        let error = await backendError {
            if call == .updateMessage {
                try await fixture.backend.setFlagged(true, for: [#require(draft.remoteID)], sourceID: fixture.source)
            } else {
                _ = try await fixture.backend.save(draft: changed, sourceID: fixture.source)
            }
        }
        #expect(error?.isNetwork == true)
        return call == .updateMessage ? draft : changed
    }

    @Test("Brev's own change with a lost answer blocks neither the discard nor the next save",
          arguments: LostAnswer.allCases, [false, true])
    func lostAnswerIsNotAChangeElsewhere(call: LostAnswer, isDiscarded: Bool) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        let changed = try await Self.loseAnswer(call, to: saved, in: fixture)
        if isDiscarded {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
            #expect(await fixture.client.onServer().isEmpty)
            #expect(try await fixture.listedDrafts().isEmpty)
        } else {
            let next = Self.edited(changed, "<p>Newest</p>")
            #expect(try await Self.saved(next, in: fixture).remoteID == remoteID)
            #expect(await Self.serverTexts(fixture) == ["<p>Newest</p>"])
            #expect(await fixture.client.attachments(for: remoteID).count == changed.attachmentIDs.count)
        }
    }

    @Test("a lost answer followed by a request that never arrives is not a change in another app",
          arguments: [LostAnswer.updateDraft, .updateMessage], [false, true])
    func lostAnswerThenLostRequest(call: LostAnswer, isDiscarded: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        var draft = try await Self.loseAnswer(call, to: saved, in: fixture)
        draft.htmlBody = "<p>Newest</p>"
        await fixture.client.failNext("updateDraft", with: .networkFailure)
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        }?.isNetwork == true)
        #expect(await Self.serverTexts(fixture) == [call == .updateDraft ? "<p>Newer</p>" : Self.offer.htmlBody])
        await fixture.client.flagElsewhere(remoteID)

        if isDiscarded {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
            #expect(await fixture.client.onServer().isEmpty)
        } else {
            _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
            #expect(await fixture.client.onServer(in: "sent").map(\.body?.content) == ["<p>Newest</p>"])
        }
    }

    @Test("a lost answer does not hide what another app changes afterwards",
          arguments: LostAnswer.allCases, ChangeElsewhere.allCases)
    func lostAnswerKeepsProtection(call: LostAnswer, change: ChangeElsewhere) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        let changed = try await Self.loseAnswer(call, to: saved, in: fixture)
        await change.perform(on: remoteID, in: fixture)
        let theirs = try #require(await fixture.client.onServer().first)

        await Self.expectExplanation {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        let own = try await Self.saved(Self.edited(changed, "<p>Newest</p>"), in: fixture)
        #expect(own.remoteID != remoteID)
        #expect(await fixture.client.onServer().first { $0.id == remoteID } == theirs)
        #expect(await fixture.client.onServer().count == 2)
    }

    enum NextStep: String, CaseIterable, CustomTestStringConvertible {
        case open, save, discard
        var testDescription: String { rawValue }
    }

    @Test("a file the user removed is still Brev's own after a restart, until the server has removed it",
          arguments: ["answer lost", "flag while offline", "upload answer lost"], NextStep.allCases)
    func removedFileIsNotAChangeElsewhere(cause: String, step: NextStep) async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        if cause == "upload answer lost" {
            await fixture.client.runDuringNext("addAttachment") { throw MicrosoftGraphError.networkFailure }
            #expect(await Self.backendError {
                _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
            }?.isNetwork == true)
        } else {
            draft = try await Self.saved(draft, in: fixture).draft
        }
        let remoteID = try #require(await fixture.client.onServer().first?.id)
        draft.attachmentIDs = []
        draft.htmlBody = "<p>Without the file</p>"
        if cause == "answer lost" {
            await fixture.client.runDuringNext("updateDraft") { throw MicrosoftGraphError.networkFailure }
            #expect(await Self.backendError {
                _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
            }?.isNetwork == true)
        } else {
            await fixture.saveOffline(draft)
            await fixture.client.flagElsewhere(remoteID)
        }

        let restored = try await Self.relaunch(fixture)
        draft.remoteID = remoteID
        switch step {
        case .open: #expect(try await Self.open(remoteID, in: restored) == draft)
        case .save: #expect(try await Self.saved(draft, in: restored).remoteID == remoteID)
        case .discard:
            try await restored.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        #expect(try await restored.listedDrafts().map(\.id) == (step == .discard ? [] : [remoteID]))
        if step == .save {
            #expect(await fixture.client.attachments(for: remoteID).isEmpty)
            // A file of the same content that another app adds now is not Brev's own any more.
            await fixture.client.attachElsewhere("pic.png", data: Data("pic".utf8), to: remoteID)
            #expect(try await Self.saved(Self.edited(draft), in: restored).remoteID != remoteID)
        }
    }

    @Test("a reply that was only partly saved is protected as soon as its text may be on the server",
          arguments: ["createReply", "updateDraft", "listAttachments", "deleteAttachment"], [false, true])
    func halfSavedReplyIsProtected(lastCall: String, isChangedElsewhere: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let reply = try await Self.reply(in: fixture)
        switch lastCall {
        case "createReply": await fixture.client.failNext("updateDraft", with: .networkFailure)
        case "updateDraft": await fixture.client.runDuringNext(lastCall) { throw MicrosoftGraphError.networkFailure }
        default: await fixture.client.failNext(lastCall, with: .networkFailure)
        }
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: reply, sourceID: fixture.source)
        }?.isNetwork == true)
        let remoteID = try #require(await fixture.client.onServer().first?.id)
        func discard() async throws {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: nil, sourceID: fixture.source)
        }
        if isChangedElsewhere {
            await fixture.client.editElsewhere(remoteID)
            await Self.expectExplanation { try await discard() }
            #expect(await Self.serverTexts(fixture) == [Self.outlookText])
        } else {
            // The images Graph copied from the parent did not come from another app.
            await fixture.client.flagElsewhere(remoteID)
            try await discard()
            #expect(await fixture.client.onServer().isEmpty)
        }
    }

    // MARK: Sending and discarding

    @Test("a send asks once when another app changed the draft, and then sends only the user's text",
          arguments: [false, true], [false, true])
    func sendAsksAfterChangeElsewhere(savesFirst: Bool, isReply: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(isReply ? Self.reply(in: fixture) : Self.offer, in: fixture)
        await fixture.client.editElsewhere(remoteID)
        var draft = Self.edited(saved)
        // Compose saves a draft that has a server copy before it sends it.
        func send() async throws {
            if savesFirst { draft = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }
            _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        }
        await Self.expectExplanation { try await send() }
        #expect(await fixture.client.onServer(in: "sent").isEmpty)
        #expect(await fixture.client.sentMail.isEmpty)
        #expect(try await Self.openableTexts(fixture).contains("<p>Newer</p>"))

        try await send()
        let sent = await fixture.client.onServer(in: "sent").compactMap { $0.body?.content }
            + fixture.client.sentMail.map(\.message.body.content)
        #expect(sent == ["<p>Newer</p>"])
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
    }

    @Test("a send does not ask about another version that the user has deleted since",
          arguments: ["in Brev", "elsewhere", "elsewhere, and Brev knows"])
    func sendKnowsOtherVersionIsGone(place: String) async throws {
        let fixture = try await Self.makeFixture()
        let (saved, remoteID) = try await Self.saved(in: fixture)
        try await fixture.backend.refresh(folder: fixture.folder(.drafts), in: fixture.source)
        await fixture.client.editElsewhere(remoteID)
        let own = try await Self.saved(Self.edited(saved), in: fixture)
        if place == "in Brev" {
            try await fixture.backend.delete(messageIDs: [remoteID], sourceID: fixture.source)
        } else {
            await fixture.client.removeElsewhere(remoteID)
            if place.hasSuffix("knows") {
                try await fixture.backend.refresh(folder: fixture.folder(.drafts), in: fixture.source)
            }
            // The other app may have sent it, so the user should look in Sent first.
            #expect(await Self.backendError {
                _ = try await fixture.backend.send(draft: own.draft, sourceID: fixture.source)
            }?.localizedDescription.contains("Check Sent") == true)
        }
        _ = try await fixture.backend.send(draft: own.draft, sourceID: fixture.source)
        #expect(await fixture.client.onServer(in: "sent").map(\.body?.content) == ["<p>Newer</p>"])
        #expect(try await fixture.listedDrafts().isEmpty)
    }

    @Test("a second discard removes the user's text and leaves the version from the other app",
          arguments: [false, true])
    func discardFinishesAfterChangeElsewhere(isOpenedAgain: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let (_, remoteID) = try await Self.saved(in: fixture)
        await fixture.client.editElsewhere(remoteID)
        if isOpenedAgain { _ = try await Self.open(remoteID, in: fixture) }
        func discard() async throws {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        await Self.expectExplanation { try await discard() }
        try await discard()
        #expect(await Self.serverTexts(fixture) == [Self.outlookText])
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
        #expect(try await Self.open(remoteID, in: fixture)?.htmlBody.contains("From Outlook") == true)
    }

    @Test("discarding a draft opened from the cache spares a version that another app saved since",
          arguments: [false, true])
    func discardOfCachedVersion(isOnlyFlagged: Bool) async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([MicrosoftGraphMessage(
            id: "remote", parentFolderId: "drafts", subject: "Offer", isDraft: true,
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>First</p>")
        )], scopeKey: "me")
        _ = try await fixture.listedDrafts()
        _ = try await fixture.backend.body(for: "remote", sourceID: fixture.source)
        func discard() async throws {
            try await fixture.backend.discard(draftID: "window", confirmedRemoteID: "remote", sourceID: fixture.source)
        }
        if isOnlyFlagged {
            await fixture.client.flagElsewhere("remote")
        } else {
            await fixture.client.editElsewhere("remote")
            await Self.expectExplanation { try await discard() }
        }
        try await discard()
        #expect(await Self.serverTexts(fixture) == (isOnlyFlagged ? [] : [Self.outlookText]))
    }

    // MARK: Closing offline

    @Test("offline, a window whose draft is on the server can close once its text is stored here")
    func offlineEditCanBeClosed() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [Self.stageImage(fixture)]
        let (saved, remoteID) = try await Self.saved(draft, in: fixture)
        await fixture.client.setNetworkOffline(true)

        // The server already has this text, so there is nothing left to save.
        #expect(try await fixture.backend.save(draft: saved, sourceID: fixture.source) == saved)

        let newer = Self.edited(saved)
        #expect(await !fixture.backend.keepsLocalCopy(of: newer))
        #expect(await Self.backendError {
            _ = try await fixture.backend.save(draft: newer, sourceID: fixture.source)
        }?.isNetwork == true)
        #expect(await fixture.backend.keepsLocalCopy(of: newer))
        // The row of the server copy leads to the text.
        #expect(try await fixture.listedDrafts().map(\.id) == [remoteID])
        #expect(try await Self.open(remoteID, in: fixture) == newer)

        // Without its file, the draft could not be opened again.
        var incomplete = newer
        incomplete.attachmentIDs.append("never-stored")
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: incomplete, sourceID: fixture.source) }
        #expect(await !fixture.backend.keepsLocalCopy(of: incomplete))
    }

    // MARK: Text under a server draft that is gone

    @Test("newer text whose server draft was sent or deleted elsewhere is listed as soon as Drafts is opened",
          arguments: [false, true], [false, true])
    func unsyncedTextIsListedAtOnce(hasSyncedDrafts: Bool, refreshes: Bool) async throws {
        let fixture = try await Self.makeFixture()
        // Graph reports only removals of mail that an earlier delta listed.
        if hasSyncedDrafts { try await fixture.backend.refresh(folder: fixture.folder(.drafts), in: fixture.source) }
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.saveOffline(Self.edited(draft))
        await fixture.client.removeElsewhere(remoteID)

        let restored = try await Self.relaunch(fixture)
        let drafts = try await restored.folder(.drafts)
        if refreshes {
            try await restored.backend.refresh(folder: drafts, in: fixture.source)
            let cached = try await restored.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source)
            #expect(cached.map(\.id) == ["local"])
        }
        let rows = try await restored.listedDrafts()
        #expect(rows.map(\.id) == ["local"])
        #expect(rows.map(\.isOnlyOnThisDevice) == [true])
        #expect(try await Self.open("local", in: restored)?.htmlBody == "<p>Newer</p>")
        // The other app may have sent it.
        #expect(await restored.client.calls("sendMail").isEmpty)
        let opened = try #require(try await Self.open("local", in: restored))
        #expect(await Self.backendError {
            _ = try await restored.backend.send(draft: opened, sourceID: fixture.source)
        }?.localizedDescription.contains("Check Sent") == true)
    }

    @Test("a server draft that is only missing from the first page, or cannot be read, keeps its newer text")
    func unlistedServerDraftIsKept() async throws {
        let fixture = try await Self.makeFixture()
        let (draft, remoteID) = try await Self.saved(in: fixture)
        await fixture.saveOffline(Self.edited(draft))
        let newer = (0 ..< 60).map {
            MicrosoftGraphMessage(id: "d\($0)", parentFolderId: "drafts", receivedDateTime: "2026-12-02T10:00:00Z", isDraft: true)
        }
        await fixture.client.seedMessages(newer + fixture.client.onServer(), scopeKey: "me")
        let drafts = try await fixture.folder(.drafts)
        func list() async throws { _ = try await fixture.backend.messages(in: drafts, sourceID: fixture.source, pageToken: nil) }

        try await list()
        await fixture.client.failNext("fetchMessage", with: .rateLimited(retryAfter: nil))
        try await list()
        #expect(try await Self.record("local", in: fixture)?.remoteID == remoteID)
        await fixture.client.resetRecordedCalls()
        _ = try await Self.saved(Self.edited(draft), in: fixture)
        // Nothing waits any more, so listing asks for nothing extra.
        await fixture.client.resetRecordedCalls()
        try await list()
        #expect(await fixture.client.recordedCalls == ["listMessages:me:drafts"])
    }

    // MARK: Listing while the server refuses

    @Test("an expired sign-in found while listing mail is reported as the account's state")
    func expiredSignInIsReported() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.saveOffline(Self.offer)
        let drafts = try await fixture.folder(.drafts)
        await fixture.client.failNext("listMessages", with: .reauthenticationRequired)
        #expect(await Self.backendError {
            _ = try await fixture.backend.messages(in: drafts, sourceID: fixture.source, pageToken: nil)
        } != nil)
        #expect(await fixture.backend.syncHealth(for: fixture.source).state == .authenticationRequired)
        // The list shows these beside the error.
        #expect(try await fixture.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source).map(\.id) == ["local"])
    }
}
