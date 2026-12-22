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
import SQLite3
import Testing

/// Drafts that exist only on this device, and discards that must not remove another version.
@Suite("MicrosoftGraphLocalDrafts")
struct MicrosoftGraphLocalDraftTests {
    private struct Fixture {
        let store: SQLiteMicrosoftGraphAccountStore
        let client: MockGraphClient
        let backend: MicrosoftGraphBackend
        let source: MailSourceID

        func folder(_ role: FolderRole) async throws -> Folder {
            try #require(try await backend.folders(in: source).first(where: { $0.role == role }))
        }

        /// What the Drafts list shows, both from the live path and from the cache.
        func listedDrafts() async throws -> [MessageHeader] {
            let drafts = try await folder(.drafts)
            let live = try await backend.messages(in: drafts, sourceID: source, pageToken: nil).headers
            let cached = try await backend.cachedMessageHeaders(in: drafts, sourceID: source)
            #expect(Set(live.map(\.id)) == Set(cached.map(\.id)))
            return live
        }

        func saveOffline(_ draft: Draft) async {
            await client.setNetworkOffline(true)
            await #expect(throws: MailBackendError.self) { try await backend.save(draft: draft, sourceID: source) }
            await client.setNetworkOffline(false)
        }
    }

    private static let account = BrevAccount(
        id: BrevAccount.microsoftGraphAccountID(forEmailAddress: "henrik@contoso.com"),
        displayName: "Henrik",
        emailAddress: "henrik@contoso.com",
        backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
        backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
    )
    private static let source = MailSourceID(accountID: account.id, mailboxID: account.id)
    private static let offer = Draft(
        id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer", htmlBody: "<p>Dear <b>Bob</b></p>"
    )

    private static func makeFixture() async throws -> Fixture {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        await client.resetRecordedCalls()
        return Fixture(store: store, client: client, backend: backend, source: source)
    }

    private static func temporaryDatabase() -> (directory: URL, database: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-graph-local-drafts-\(UUID().uuidString)", isDirectory: true)
        return (directory, directory.appendingPathComponent("microsoft-graph-cache.sqlite"))
    }

    private static func execute(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
    }

    private static func backendError(_ operation: () async throws -> Void) async -> MailBackendError? {
        do {
            try await operation()
            return nil
        } catch {
            return error as? MailBackendError
        }
    }

    private static func isNotFound(_ error: MailBackendError?) -> Bool {
        if case .notFound = error { true } else { false }
    }

    /// Ends the change stream and returns what it carried for the Drafts folder.
    private static func draftEvents(
        _ events: AsyncStream<MailEvent>,
        _ fixture: Fixture
    ) async -> (removed: [String], refreshes: Int) {
        await fixture.backend.disconnect()
        var removed: [String] = []
        var refreshes = 0
        for await event in events {
            switch event {
            case .messagesRemoved(folderID: "drafts", let ids): removed += ids
            case .folderRefreshed(folderID: "drafts"): refreshes += 1
            default: break
            }
        }
        return (removed, refreshes)
    }

    // MARK: Listing

    @Test("a draft that never reached the server is listed, readable and editable after an offline relaunch")
    func offlineDraftSurvivesRelaunch() async throws {
        let (directory, url) = Self.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = LocalStoreCipher.ephemeral()
        let client = MockGraphClient()
        do {
            let backend = try MicrosoftGraphBackend(
                account: Self.account, client: client, store: SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: cipher)
            )
            try await backend.connect()
            await client.setNetworkOffline(true)
            #expect(await Self.backendError {
                _ = try await backend.save(draft: Self.offer, sourceID: Self.source)
            }?.isNetwork == true)
        }

        // The account has not connected yet, so every request fails before it reaches the network.
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: cipher)
        let backend = MicrosoftGraphBackend(account: Self.account, client: client, store: store)
        let fixture = Fixture(store: store, client: client, backend: backend, source: Self.source)
        let row = try #require(try await fixture.listedDrafts().first)
        #expect(row.id == "local")
        #expect(row.isOnlyOnThisDevice)
        #expect(row.folderID == "drafts")
        #expect(row.subject == "Offer")
        #expect(row.snippet == "Dear Bob")
        #expect(row.to == Self.offer.to)
        #expect(row.from.email == Self.account.emailAddress)
        #expect(abs(row.date.timeIntervalSinceNow) < 60)
        #expect(try await backend.body(for: "local", sourceID: Self.source).html == Self.offer.htmlBody)
        #expect(await backend.cachedBody(for: "local", sourceID: Self.source)?.html == Self.offer.htmlBody)
        #expect(await backend.cachedMessageHeader(messageID: "local", folderID: "drafts") == row)
        #expect(try await backend.draft(for: "local", sourceID: Self.source) == Self.offer)

        // Connected but offline takes a different path and must show the same row.
        try await backend.connect()
        #expect(try await fixture.listedDrafts() == [row])
        let inbox = try await fixture.folder(.inbox)
        #expect(try await backend.cachedMessageHeaders(in: inbox, sourceID: Self.source).isEmpty)
    }

    @Test("a full sync of Drafts keeps the local draft next to the server's drafts")
    func fullSyncKeepsLocalDraft() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([
            MicrosoftGraphMessage(id: "remote", parentFolderId: "drafts", subject: "Other",
                                  receivedDateTime: "2026-12-01T10:00:00Z")
        ], scopeKey: "me")
        await fixture.saveOffline(Self.offer)
        try await fixture.backend.refresh(folder: fixture.folder(.drafts), in: fixture.source)
        let rows = try await fixture.listedDrafts()
        #expect(rows.map(\.id) == ["local", "remote"])
        #expect(rows.map(\.isOnlyOnThisDevice) == [true, false])

        // Bounded reads honor the limit and the date, newest first.
        let drafts = try await fixture.folder(.drafts)
        func bounded(limit: Int, since: Date?) async throws -> [String] {
            try await fixture.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source, limit: limit, since: since)
                .map(\.id)
        }
        #expect(try await bounded(limit: 1, since: nil) == ["local"])
        #expect(try await bounded(limit: 9, since: Date().addingTimeInterval(3600)).isEmpty)
    }

    @Test("the local row appears when a save fails and is replaced when the draft reaches the server")
    func uploadReplacesLocalRow() async throws {
        let fixture = try await Self.makeFixture()
        let events = fixture.backend.subscribeToChanges()
        await fixture.saveOffline(Self.offer)
        let saved = try await fixture.backend.save(draft: Self.offer, sourceID: fixture.source)
        let rows = try await fixture.listedDrafts()
        #expect(rows.map(\.id) == [saved.remoteID])
        #expect(rows.allSatisfy { !$0.isOnlyOnThisDevice })
        let seen = await Self.draftEvents(events, fixture)
        #expect(seen.removed == ["local"])
        #expect(seen.refreshes == 2)
    }

    @Test("a reply whose server draft was created but never filled in is listed with the user's text")
    func halfSavedReplyIsListed() async throws {
        let fixture = try await Self.makeFixture()
        try await fixture.store.upsertMessages([
            MicrosoftGraphMessage(id: "m1", conversationId: "conv-m1", parentFolderId: "inbox", subject: "Quote",
                                  internetMessageId: "<quote-1@contoso.com>").toMessageHeader(fallbackFolderID: "inbox")
        ], accountID: Self.account.id, mailboxKey: "me")
        var reply = Self.offer
        reply.inReplyToMessageID = "quote-1@contoso.com"
        reply.threadID = "conv-m1"
        await fixture.client.failNext("updateDraft", with: .networkFailure)
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: reply, sourceID: fixture.source) }

        let drafts = try await fixture.folder(.drafts)
        let row = try #require(try await fixture.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source).first)
        #expect(row.id.hasPrefix("reply-"))
        #expect(row.snippet == "Dear Bob")
        #expect(!row.isOnlyOnThisDevice)
        #expect(try await fixture.backend.draft(for: row.id, sourceID: fixture.source)?.htmlBody == reply.htmlBody)

        // The composer never learned the server ID, but the draft is its own, so discarding removes both copies.
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: nil, sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage") == ["deleteMessage:me:\(row.id)"])
        #expect(try await fixture.listedDrafts().isEmpty)
    }

    @Test("sending a draft that exists only here removes its row")
    func sendRemovesLocalRow() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.saveOffline(Self.offer)
        #expect(try await fixture.listedDrafts().map(\.id) == ["local"])
        let events = fixture.backend.subscribeToChanges()
        _ = try await fixture.backend.send(draft: Self.offer, sourceID: fixture.source)
        #expect(try await fixture.listedDrafts().isEmpty)
        #expect(await Self.draftEvents(events, fixture).removed == ["local"])
    }

    // MARK: Deleting from the list

    @Test("deleting a local draft works offline and undo brings back its text and attachment")
    func deleteLocalDraftCanBeUndone() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.attachmentIDs = try await [fixture.backend.uploadAttachment(
            draftID: "local", data: Data("offer".utf8), filename: "offer.txt", mimeType: "text/plain", sourceID: fixture.source
        )]
        await fixture.saveOffline(draft)
        #expect(try await fixture.listedDrafts().map(\.hasAttachments) == [true])
        let (drafts, trash) = try await (fixture.folder(.drafts), fixture.folder(.trash))
        await fixture.client.resetRecordedCalls()

        await fixture.client.setNetworkOffline(true)
        let undo = try #require(try await fixture.backend.moveWithUndo(
            messageIDs: ["local"], from: drafts, to: trash, sourceID: fixture.source
        ))
        #expect(try await fixture.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source).isEmpty)
        #expect(try await undo.restore() == ["local": "local"])
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == draft)
        #expect(try await fixture.backend.localDraftAttachments(for: draft, sourceID: fixture.source).map(\.data)
            == [Data("offer".utf8)])

        try await fixture.backend.delete(messageIDs: ["local"], sourceID: fixture.source)
        #expect(try await fixture.backend.cachedMessageHeaders(in: drafts, sourceID: fixture.source).isEmpty)
        #expect(await fixture.client.recordedCalls.isEmpty)
    }

    @Test("undo brings a local draft back even when the server cannot return the other messages")
    func failedUndoRestoresLocalDraft() async throws {
        let fixture = try await Self.makeFixture()
        let saved = try await fixture.backend.save(draft: Draft(id: "other", subject: "Saved"), sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        await fixture.saveOffline(Self.offer)
        let (drafts, trash) = try await (fixture.folder(.drafts), fixture.folder(.trash))
        let undo = try #require(try await fixture.backend.moveWithUndo(
            messageIDs: ["local", remoteID], from: drafts, to: trash, sourceID: fixture.source
        ))
        #expect(try await fixture.listedDrafts().isEmpty)

        await fixture.client.failNext("moveMessage", with: .networkFailure)
        #expect(await Self.backendError { _ = try await undo.restore() }?.isNetwork == true)
        #expect(try await fixture.listedDrafts().map(\.id) == ["local"])
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == Self.offer)
    }

    @Test("a local draft is kept when it cannot be moved or when the rest of the selection fails")
    func failedMoveKeepsLocalDraft() async throws {
        let fixture = try await Self.makeFixture()
        let saved = try await fixture.backend.save(draft: Draft(id: "other", subject: "Saved"), sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        await fixture.saveOffline(Self.offer)
        let (drafts, archive, trash) = try await (
            fixture.folder(.drafts), fixture.folder(.archive), fixture.folder(.trash)
        )
        #expect(await Self.backendError {
            try await fixture.backend.move(messageIDs: [remoteID, "local"], to: archive, sourceID: fixture.source)
        } != nil)
        #expect(await fixture.client.calls("moveMessage").isEmpty)

        for _ in 0 ..< 2 {
            await fixture.client.failNext("moveMessage", with: .networkFailure)
        }
        #expect(await Self.backendError {
            _ = try await fixture.backend.moveWithUndo(
                messageIDs: ["local", remoteID], from: drafts, to: trash, sourceID: fixture.source
            )
        }?.isNetwork == true)
        #expect(await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["local", remoteID], sourceID: fixture.source)
        }?.isNetwork == true)
        #expect(try await Set(fixture.listedDrafts().map(\.id)) == ["local", remoteID])

        try await fixture.backend.delete(messageIDs: ["local", remoteID], sourceID: fixture.source)
        #expect(try await fixture.listedDrafts().isEmpty)
        #expect(await fixture.client.calls("moveMessage").last == "moveMessage:me:\(remoteID)->trash")
    }

    // MARK: What compose and account removal ask

    @Test("compose may close only when exactly this draft is stored and listed")
    func keepsOnlyExactLocalCopies() async throws {
        let fixture = try await Self.makeFixture()
        var draft = Self.offer
        draft.subject = "Caf\u{E9}"
        #expect(await !fixture.backend.keepsLocalCopy(of: draft))
        await fixture.saveOffline(draft)
        #expect(await fixture.backend.keepsLocalCopy(of: draft))

        var edited = draft
        edited.htmlBody = "<p>Newer</p>"
        #expect(await !fixture.backend.keepsLocalCopy(of: edited))
        // Swift compares the two spellings as equal, but they are different text.
        edited = draft
        edited.subject = "Cafe\u{301}"
        #expect(await !fixture.backend.keepsLocalCopy(of: edited))

        // Without its attachment, the stored draft could not be opened again.
        var incomplete = draft
        incomplete.attachmentIDs = ["never-stored"]
        await fixture.saveOffline(incomplete)
        #expect(await !fixture.backend.keepsLocalCopy(of: incomplete))

        // A server draft's row shows the server version, so a failed update of it is not kept.
        var saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        saved.subject = "Edited"
        await fixture.saveOffline(saved)
        #expect(await !fixture.backend.keepsLocalCopy(of: saved))
    }

    @Test("a shared mailbox without a Drafts folder keeps no listed copy, but its draft still counts")
    func sharedMailboxDraftsAreCounted() async throws {
        let fixture = try await Self.makeFixture()
        let shared = try await fixture.backend.addSharedMailbox(email: "support@contoso.com")
        let sharedSource = MailSourceID(accountID: Self.account.id, mailboxID: shared.id)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)
        _ = try await fixture.backend.save(draft: Draft(id: "on-server", subject: "Saved"), sourceID: fixture.source)
        #expect(await fixture.backend.unsyncedChangeCount() == 0)

        await fixture.saveOffline(Self.offer)
        let support = Draft(id: "support", subject: "Hello")
        await fixture.client.setNetworkOffline(true)
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: support, sourceID: sharedSource) }
        await fixture.client.setNetworkOffline(false)
        #expect(await fixture.backend.keepsLocalCopy(of: Self.offer))
        #expect(await !fixture.backend.keepsLocalCopy(of: support))
        #expect(await fixture.backend.unsyncedChangeCount() == 2)

        // Another account in the same database is not counted.
        let other = BrevAccount(
            id: "microsoft-graph:other@contoso.com", displayName: "Other", emailAddress: "other@contoso.com",
            backendIdentifier: Self.account.backendIdentifier, backendDisplayName: Self.account.backendDisplayName
        )
        let otherBackend = MicrosoftGraphBackend(account: other, client: fixture.client, store: fixture.store)
        #expect(await otherBackend.unsyncedChangeCount() == 0)
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: nil, sourceID: fixture.source)
        #expect(await fixture.backend.unsyncedChangeCount() == 1)
    }

    // MARK: Discard

    @Test("discard deletes only the confirmed server draft and reports the removal", arguments: [nil, "someone-elses"])
    func discardNeedsTheConfirmedDraft(confirmed: String?) async throws {
        let fixture = try await Self.makeFixture()
        let saved = try await fixture.backend.save(draft: Self.offer, sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        #expect(await Self.isNotFound(Self.backendError {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: confirmed, sourceID: fixture.source)
        }))
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == saved)

        let events = fixture.backend.subscribeToChanges()
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage") == ["deleteMessage:me:\(remoteID)"])
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == nil)
        #expect(await Self.draftEvents(events, fixture).removed == [remoteID])
    }

    @Test("discard keeps a server draft that another window has saved since")
    func discardKeepsAnotherWindowsVersion() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.seedMessages([
            MicrosoftGraphMessage(id: "remote", parentFolderId: "drafts", subject: "From Outlook", isDraft: true)
        ], scopeKey: "me")
        // Two windows opened the same server draft, each with its own local ID.
        _ = try await fixture.backend.save(
            draft: Draft(id: "first", remoteID: "remote", subject: "First"), sourceID: fixture.source
        )
        let newer = try await fixture.backend.save(
            draft: Draft(id: "second", remoteID: "remote", subject: "Second"), sourceID: fixture.source
        )
        #expect(await Self.isNotFound(Self.backendError {
            try await fixture.backend.discard(draftID: "first", confirmedRemoteID: "remote", sourceID: fixture.source)
        }))
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
        #expect(try await fixture.backend.draft(for: "remote", sourceID: fixture.source) == newer)
    }

    @Test("discard keeps a draft that was changed elsewhere after Brev last saved it", arguments: [false, true])
    func discardKeepsVersionChangedElsewhere(hasFailedLocalEdit: Bool) async throws {
        let fixture = try await Self.makeFixture()
        var saved = try await fixture.backend.save(draft: Self.offer, sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        await fixture.client.editElsewhere(remoteID)
        if hasFailedLocalEdit {
            saved.subject = "Edited offline"
            await fixture.saveOffline(saved)
        }
        let error = await Self.backendError {
            try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        }
        guard case .backendSpecific(let text) = error else {
            Issue.record("Expected an explanation, got \(String(describing: error))")
            return
        }
        #expect(text.contains("changed in another app"))
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == saved)

        // Saving again makes the server draft Brev's own version, which may then be discarded.
        _ = try await fixture.backend.save(draft: saved, sourceID: fixture.source)
        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage") == ["deleteMessage:me:\(remoteID)"])
    }

    @Test("Brev's own attachment changes do not count as a change made elsewhere", arguments: [false, true])
    func discardAfterAttachmentChanges(lastUploadFails: Bool) async throws {
        let fixture = try await Self.makeFixture()
        func stage(_ name: String) async throws -> String {
            try await fixture.backend.uploadAttachment(
                draftID: "local", data: Data(name.utf8), filename: name, mimeType: "text/plain", sourceID: fixture.source
            )
        }
        var draft = Self.offer
        draft.attachmentIDs = try await [stage("a.txt")]
        draft = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        draft.attachmentIDs = try await [stage("b.txt"), stage("c.txt")]
        if lastUploadFails { await fixture.client.failNextUpload(named: "c.txt", with: .networkFailure) }
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }

        try await fixture.backend.discard(draftID: "local", confirmedRemoteID: draft.remoteID, sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage").count == 1)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == nil)
    }

    @Test("text saved while a discard is running is kept as a draft on this device")
    func editDuringDiscardIsKept() async throws {
        let fixture = try await Self.makeFixture()
        let saved = try await fixture.backend.save(draft: Self.offer, sourceID: fixture.source)
        var newer = saved
        newer.htmlBody = "<p>Written in another window</p>"
        let (backend, source, edit) = (fixture.backend, fixture.source, newer)
        await fixture.client.runDuringNextDelete { _ = try? await backend.save(draft: edit, sourceID: source) }
        try await backend.discard(draftID: "local", confirmedRemoteID: saved.remoteID, sourceID: source)

        let row = try #require(try await fixture.listedDrafts().first)
        #expect(row.id == "local")
        #expect(row.isOnlyOnThisDevice)
        #expect(try await backend.draft(for: "local", sourceID: source)?.htmlBody == newer.htmlBody)
    }

    // MARK: Compatibility with earlier databases

    @Test("the saved version is stored beside the draft, so builds without it can still read the row")
    func stagedDraftFormatIsCompatible() async throws {
        let (directory, url) = Self.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: .ephemeral())
        var saved = Self.offer
        saved.remoteID = "remote"
        try await store.upsertStagedDraft(
            saved, remoteID: "remote", changeKey: "v1", accountID: Self.account.id, mailboxKey: "me"
        )
        let record = try #require(try await store.stagedDraftRecord(
            idOrRemoteID: "remote", accountID: Self.account.id, mailboxKey: "me"
        ))
        #expect(record.draft == saved)
        #expect(record.changeKey == "v1")
        #expect(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(record)) == saved)

        // Written by a build that knows nothing about versions.
        let json = try String(decoding: JSONEncoder().encode(saved), as: UTF8.self).replacingOccurrences(of: "'", with: "''")
        try Self.execute("UPDATE graph_staged_drafts SET draft_json = CAST('\(json)' AS BLOB);", at: url)
        let legacy = try #require(try await store.stagedDraftRecord(
            idOrRemoteID: "local", accountID: Self.account.id, mailboxKey: "me"
        ))
        #expect(legacy == MicrosoftGraphStagedDraft(draft: saved))

        // An unknown version cannot block the discard.
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: Self.account, client: client, store: store)
        try await backend.connect()
        try await backend.discard(draftID: "local", confirmedRemoteID: "remote", sourceID: Self.source)
        #expect(await client.calls("deleteMessage") == ["deleteMessage:me:remote"])
    }

    // MARK: Lost encryption key

    @Test("a replaced encryption key reports each lost draft once, per account")
    func replacedKeyReportsLostDrafts() async throws {
        let (directory, url) = Self.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        let client = MockGraphClient()
        do {
            let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: keyA)
            let backend = MicrosoftGraphBackend(account: Self.account, client: client, store: store)
            try await backend.connect()
            let gone = try await backend.save(draft: Draft(id: "deleted-later", subject: "Gone"), sourceID: Self.source)
            try await backend.delete(messageIDs: [#require(gone.remoteID)], sourceID: Self.source)
            _ = try await backend.save(draft: Draft(id: "on-server", subject: "Saved"), sourceID: Self.source)
            var withFile = Draft(id: "with-file", subject: "With file")
            withFile.attachmentIDs = try await [backend.uploadAttachment(
                draftID: "with-file", data: Data("x".utf8), filename: "x.txt", mimeType: "text/plain", sourceID: Self.source
            )]
            await client.setNetworkOffline(true)
            for draft in [Self.offer, withFile] {
                _ = await Self.backendError { _ = try await backend.save(draft: draft, sourceID: Self.source) }
            }
            // An account whose only loss is a draft without attachments.
            try await store.upsertStagedDraft(
                Self.offer, remoteID: "local", accountID: "microsoft-graph:other@contoso.com", mailboxKey: "me"
            )
            await backend.disconnect()
        }

        var losses: [LocalStoreRecoveryLoss]?
        _ = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: keyB) { losses = $0 }
        #expect(losses == [
            .init(accountName: "henrik@contoso.com", localDrafts: 2, savedDrafts: 1),
            .init(accountName: "other@contoso.com", localDrafts: 1)
        ])
    }

    // MARK: Interrupted full sync

    @Test("an interruption at the end of a full sync never drops mail the server still has",
          arguments: ["unlisted:inbox", "folder:inbox"])
    func interruptedFinalPageKeepsListedMail(failingWrite: String) async throws {
        let (directory, url) = Self.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: .ephemeral())
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: Self.account, client: client, store: store)
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        func message(_ id: String) -> MicrosoftGraphMessage {
            MicrosoftGraphMessage(id: id, conversationId: id, parentFolderId: "inbox", subject: id,
                                  receivedDateTime: "2026-12-01T10:00:00Z")
        }
        try await store.upsertMessages(["m1", "m2", "gone"].map {
            message($0).toMessageHeader(fallbackFolderID: "inbox")
        }, accountID: Self.account.id, mailboxKey: "me")
        let base = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta"
        let lastPage = MicrosoftGraphMessageDeltaResult(
            upserted: [message("m2")], removedIDs: [], deltaLink: "\(base)?$deltatoken=d1"
        )
        await client.queueDeltas([
            MicrosoftGraphMessageDeltaResult(
                upserted: [message("m1")], removedIDs: [], deltaLink: nil, nextLink: "\(base)?$skiptoken=s1"
            ),
            lastPage
        ])
        try await backend.refresh(folder: inbox)

        try Self.execute("""
        CREATE TRIGGER stop_delete BEFORE DELETE ON graph_delta_links WHEN OLD.scope_key = '\(failingWrite)'
        BEGIN SELECT RAISE(ABORT, 'stopped'); END;
        CREATE TRIGGER stop_update BEFORE UPDATE ON graph_delta_links WHEN OLD.scope_key = '\(failingWrite)'
        BEGIN SELECT RAISE(ABORT, 'stopped'); END;
        """, at: url)
        await #expect(throws: (any Error).self) { try await backend.refresh(folder: inbox) }
        try Self.execute("DROP TRIGGER stop_delete; DROP TRIGGER stop_update;", at: url)

        // Graph repeats the last page until its delta link is stored. After that it reports only changes.
        let link = try await store.messageDeltaLink(accountID: Self.account.id, mailboxKey: "me", folderID: "inbox")
        await client.queueDeltas([
            link?.contains("skiptoken") == true ? lastPage : MicrosoftGraphMessageDeltaResult(
                upserted: [], removedIDs: [], deltaLink: "\(base)?$deltatoken=d2"
            )
        ])
        try await backend.refresh(folder: inbox)
        let cached = try await store.boundedMessages(
            accountID: Self.account.id, mailboxKey: "me", folderID: "inbox", since: nil, limit: 10
        )
        #expect(Set(cached.map(\.id)) == ["m1", "m2"])
        #expect(try await store.unlistedMessageIDs(
            accountID: Self.account.id, mailboxKey: "me", folderID: "inbox"
        ) == nil)
    }
}
