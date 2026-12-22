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

/// Failure and recovery paths that must never lose, duplicate or silently change mail.
@Suite("MicrosoftGraphDataSafety")
struct MicrosoftGraphDataSafetyTests {
    private struct Fixture {
        let store: SQLiteMicrosoftGraphAccountStore
        let client: MockGraphClient
        let backend: MicrosoftGraphBackend
        let source: MailSourceID
        var accountID: String { source.accountID }
    }

    private static let account = BrevAccount(
        id: BrevAccount.microsoftGraphAccountID(forEmailAddress: "henrik@contoso.com"),
        displayName: "Henrik",
        emailAddress: "henrik@contoso.com",
        backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
        backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
    )

    private static func makeFixture(
        prepare: (MockGraphClient) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        try await prepare(client)
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        await client.resetRecordedCalls()
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        return Fixture(store: store, client: client, backend: backend, source: source)
    }

    private static func message(_ id: String, in folder: String = "inbox", subject: String? = nil) -> MicrosoftGraphMessage {
        MicrosoftGraphMessage(
            id: id,
            conversationId: "conv-\(id)",
            parentFolderId: folder,
            subject: subject ?? "Subject \(id)",
            receivedDateTime: "2026-12-01T10:00:00Z",
            from: MicrosoftGraphRecipient(correspondent: Correspondent(name: "Alex", email: "alex@contoso.com"))
        )
    }

    private static func backendError(_ operation: () async throws -> Void) async -> MailBackendError? {
        do {
            try await operation()
            return nil
        } catch {
            return error as? MailBackendError
        }
    }

    // MARK: Unknown delivery

    @Test("a lost send confirmation asks the user to check Sent, is posted once, and keeps staged attachments")
    func lostSendConfirmation() async throws {
        let fixture = try await Self.makeFixture()
        let attachmentID = try await fixture.backend.uploadAttachment(
            draftID: "local", data: Data("offer".utf8), filename: "offer.pdf",
            mimeType: "application/pdf", sourceID: fixture.source
        )
        let draft = Draft(
            id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer", attachmentIDs: [attachmentID]
        )
        await fixture.client.failNext("sendMail", with: .deliveryOutcomeUnknown)
        let error = await Self.backendError {
            _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        }
        guard case .backendSpecific(let text) = error else {
            Issue.record("Expected an unknown-delivery error, got \(String(describing: error))")
            return
        }
        #expect(text.contains("may have been delivered"))
        #expect(text.contains("Check Sent before trying again"))
        #expect(await fixture.client.calls("sendMail").count == 1)
        #expect(try await fixture.store.stagedAttachment(
            id: attachmentID, accountID: fixture.accountID, mailboxKey: "me"
        ) != nil)
    }

    @Test("a send that never left the device stays a network error")
    func offlineSendStaysRetryable() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.failNext("sendMail", with: .networkFailure)
        let error = await Self.backendError {
            _ = try await fixture.backend.send(
                draft: Draft(id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer"),
                sourceID: fixture.source
            )
        }
        #expect(error?.isNetwork == true)
    }

    // MARK: Localized folder names

    struct LocalizedMailbox: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let names: [String: String]
    }

    static let localizedMailboxes = [
        LocalizedMailbox(testDescription: "Swedish", names: [
            "inbox": "Inkorgen", "sentitems": "Skickat", "drafts": "Utkast",
            "deleteditems": "Borttagna objekt", "junkemail": "Skräppost", "archive": "Arkiv"
        ]),
        LocalizedMailbox(testDescription: "German", names: [
            "inbox": "Posteingang", "sentitems": "Gesendete Elemente", "drafts": "Entwürfe",
            "deleteditems": "Gelöschte Elemente", "junkemail": "Junk-E-Mail", "archive": "Archiv"
        ])
    ]

    /// Graph v1.0 returns display names in the mailbox language and no well-known name.
    private static func seed(_ mailbox: LocalizedMailbox, on client: MockGraphClient) async {
        let ids = Dictionary(uniqueKeysWithValues: mailbox.names.keys.map { ($0, "AAMkAG-\($0)") })
        let folders = mailbox.names.map { MicrosoftGraphMailFolder(id: "AAMkAG-\($0.key)", displayName: $0.value) }
        // A folder the user happened to name Trash must never stand in for Deleted Items.
        await client.setFolders(folders + [MicrosoftGraphMailFolder(id: "AAMkAG-user", displayName: "Trash")], wellKnown: ids)
        await client.seedMessages([message("m1", in: "AAMkAG-inbox"), message("m2", in: "AAMkAG-user")], scopeKey: "me")
    }

    @Test("a localized mailbox resolves its roles and deletes to Trash", arguments: localizedMailboxes)
    func localizedMailboxDeletesToTrash(mailbox: LocalizedMailbox) async throws {
        let fixture = try await Self.makeFixture { await Self.seed(mailbox, on: $0) }
        let folders = try await fixture.backend.folders()
        for (id, role) in [
            ("AAMkAG-inbox", FolderRole.inbox), ("AAMkAG-sentitems", .sent), ("AAMkAG-drafts", .drafts),
            ("AAMkAG-deleteditems", .trash), ("AAMkAG-junkemail", .spam), ("AAMkAG-archive", .archive), ("AAMkAG-user", .custom)
        ] {
            #expect(folders.first(where: { $0.id == id })?.role == role)
        }
        try await fixture.backend.refreshMailbox(for: fixture.source)
        #expect(await Set(fixture.client.calls("deltaMessages")) == [
            "deltaMessages:me:AAMkAG-inbox", "deltaMessages:me:AAMkAG-sentitems"
        ])
        let userFolder = try #require(folders.first(where: { $0.id == "AAMkAG-user" }))
        _ = try await fixture.backend.messages(in: userFolder, pageToken: nil)

        try await fixture.backend.delete(messageIDs: ["m1", "m2"], sourceID: fixture.source)
        #expect(await fixture.client.calls("moveMessage") == [
            "moveMessage:me:m1->AAMkAG-deleteditems", "moveMessage:me:m2->AAMkAG-deleteditems"
        ])
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
    }

    @Test("reporting junk works in a localized mailbox", arguments: localizedMailboxes)
    func localizedMailboxReportsJunk(mailbox: LocalizedMailbox) async throws {
        let fixture = try await Self.makeFixture { await Self.seed(mailbox, on: $0) }
        try await fixture.backend.setJunk(true, for: ["m1"], sourceID: fixture.source)
        #expect(await fixture.client.calls("moveMessage") == ["moveMessage:me:m1->AAMkAG-junkemail"])
    }

    @Test("folders cached before the IDs were resolved are corrected and stay correct after restart")
    func cachedLocalizedFoldersAreCorrected() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let accountID = Self.account.id
        try await store.upsertFolders([
            Folder(id: "AAMkAG-inbox", name: "Inkorgen", role: .custom),
            Folder(id: "AAMkAG-deleteditems", name: "Borttagna objekt", role: .custom),
            Folder(id: "AAMkAG-user", name: "Trash", role: .trash)
        ], accountID: accountID, mailboxKey: "me")
        try await store.setFolderDeltaLink(
            "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=old", accountID: accountID, mailboxKey: "me"
        )
        let client = MockGraphClient()
        // The incremental folder delta reports no changes.
        await client.setFolders([], wellKnown: ["inbox": "AAMkAG-inbox", "deleteditems": "AAMkAG-deleteditems"])
        try await MicrosoftGraphBackend(account: Self.account, client: client, store: store).connect()
        let roles = try await Dictionary(
            uniqueKeysWithValues: store.folders(accountID: accountID, mailboxKey: "me").map { ($0.id, $0.role) }
        )
        #expect(roles == ["AAMkAG-inbox": .inbox, "AAMkAG-deleteditems": .trash, "AAMkAG-user": .custom])

        // A later change to the folder arrives with only its localized name.
        await client.setFolders(
            [MicrosoftGraphMailFolder(id: "AAMkAG-deleteditems", displayName: "Borttagna objekt", totalItemCount: 4)],
            wellKnown: [:]
        )
        await client.resetRecordedCalls()
        try await MicrosoftGraphBackend(account: Self.account, client: client, store: store).connect()
        let trash = try await store.folders(accountID: accountID, mailboxKey: "me").first(where: { $0.role == .trash })
        #expect(trash?.id == "AAMkAG-deleteditems")
        #expect(trash?.totalCount == 4)
        #expect(await client.calls("wellKnownFolder:me:deleteditems").isEmpty)
    }

    @Test("delete reports an error and touches nothing when no Trash can be resolved")
    func unresolvedTrashNeverDeletes() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.setFolders([MicrosoftGraphMailFolder(id: "AAMkAG-inbox", displayName: "Posteingang")], wellKnown: [:])
            await client.seedMessages([Self.message("m1", in: "AAMkAG-inbox")], scopeKey: "me")
        }
        let error = await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["m1"], sourceID: fixture.source)
        }
        guard case .backendSpecific = error else {
            Issue.record("Expected a missing-Trash error, got \(String(describing: error))")
            return
        }
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
        #expect(await fixture.client.calls("moveMessage").isEmpty)

        // Losing the network while looking Trash up is an ordinary network error, never a permanent delete.
        await fixture.client.failNext("wellKnownFolder:me:deleteditems", with: .networkFailure)
        let offline = await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["m1"], sourceID: fixture.source)
        }
        #expect(offline?.isNetwork == true)
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
    }

    @Test("deleting mail that is already in Trash still removes it permanently")
    func deleteFromTrashIsPermanent() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages([Self.message("m1", in: "trash")], scopeKey: "me")
        }
        let trash = try #require(try await fixture.backend.folders().first(where: { $0.role == .trash }))
        _ = try await fixture.backend.messages(in: trash, pageToken: nil)
        try await fixture.backend.delete(messageIDs: ["m1"], sourceID: fixture.source)
        #expect(await fixture.client.calls("deleteMessage") == ["deleteMessage:me:m1"])
    }

    // MARK: Draft saves

    private static func stageImages(_ names: [String], in fixture: Fixture) async throws -> [String] {
        var ids: [String] = []
        for name in names {
            try await ids.append(fixture.backend.stageInlineAttachment(
                draftID: "local", contentID: name, filename: "\(name).png",
                mimeType: "image/png", data: Data(name.utf8), sourceID: fixture.source
            ))
        }
        return ids
    }

    @Test("a failed upload on the first save is retried on the same draft without losing an earlier attachment")
    func failedUploadReusesDraft() async throws {
        let fixture = try await Self.makeFixture()
        let ids = try await Self.stageImages(["first", "second"], in: fixture)
        let draft = Draft(id: "local", subject: "Photos", htmlBody: "<p>Two</p>", attachmentIDs: ids)
        await fixture.client.failNextUpload(named: "second.png", with: .networkFailure)
        let error = await Self.backendError { _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }
        #expect(error?.isNetwork == true)

        // The composer never received a remote ID, so it saves the same local draft again.
        let saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        #expect(await fixture.client.calls("createDraft").count == 1)
        #expect(await fixture.client.calls("updateDraft") == ["updateDraft:me:\(remoteID)"])
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["first.png", "second.png"])
    }

    @Test("the remote draft is remembered after a failed upload even across a restart")
    func failedUploadReusesDraftAfterRestart() async throws {
        let fixture = try await Self.makeFixture()
        let ids = try await Self.stageImages(["only"], in: fixture)
        let draft = Draft(id: "local", subject: "Photo", attachmentIDs: ids)
        await fixture.client.failNext("addAttachment", with: .networkFailure)
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }

        let relaunched = MicrosoftGraphBackend(account: Self.account, client: fixture.client, store: fixture.store)
        try await relaunched.connect()
        let saved = try await relaunched.save(draft: draft, sourceID: fixture.source)
        #expect(await fixture.client.calls("createDraft").count == 1)
        #expect(try await fixture.client.attachments(for: #require(saved.remoteID)).map(\.name) == ["only.png"])
    }

    @Test("an attachment uploaded to an earlier orphan draft is uploaded again to a new one")
    func orphanUploadIsRepeated() async throws {
        let fixture = try await Self.makeFixture()
        // Left behind by a Brev version that did not remember the first server draft.
        try await fixture.store.upsertStagedAttachment(
            MicrosoftGraphStagedAttachment(
                id: "inline-1", draftID: "local", remoteAttachmentID: "att-on-orphan", filename: "photo.png",
                mimeType: "image/png", data: Data("photo".utf8), isInline: true, contentID: "photo"
            ),
            accountID: fixture.accountID, mailboxKey: "me"
        )
        let saved = try await fixture.backend.save(
            draft: Draft(id: "local", subject: "Photo", attachmentIDs: ["inline-1"]), sourceID: fixture.source
        )
        #expect(try await fixture.client.attachments(for: #require(saved.remoteID)).map(\.name) == ["photo.png"])
    }

    @Test("a save the server never accepted keeps the newest text locally, and a later send clears it")
    func failedSaveKeepsLocalCopy() async throws {
        let fixture = try await Self.makeFixture()
        let draft = Draft(id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Kept")
        await fixture.client.setNetworkOffline(true)
        let error = await Self.backendError { _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }
        #expect(error?.isNetwork == true)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == draft)

        await fixture.client.setNetworkOffline(false)
        var saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == saved)
        saved.subject = "Edited offline"
        await fixture.client.setNetworkOffline(true)
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: saved, sourceID: fixture.source) }
        #expect(try await fixture.backend.draft(for: #require(saved.remoteID), sourceID: fixture.source) == saved)

        // A draft that only exists locally can be sent directly and must not come back afterwards.
        let second = Draft(id: "local-2", to: draft.to, subject: "Direct")
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: second, sourceID: fixture.source) }
        await fixture.client.setNetworkOffline(false)
        _ = try await fixture.backend.send(draft: second, sourceID: fixture.source)
        #expect(try await fixture.backend.draft(for: "local-2", sourceID: fixture.source) == nil)
        #expect(await fixture.client.calls("sendMail").count == 1)
    }

    @Test("a disconnected save still keeps the local copy and discard removes it")
    func disconnectedSaveKeepsLocalCopy() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.backend.disconnect()
        let draft = Draft(id: "local", subject: "Kept")
        _ = await Self.backendError { _ = try await fixture.backend.save(draft: draft, sourceID: fixture.source) }
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == draft)
        try await fixture.backend.discard(draftID: "local", sourceID: fixture.source)
        #expect(try await fixture.backend.draft(for: "local", sourceID: fixture.source) == nil)
        #expect(await fixture.client.calls("deleteMessage").isEmpty)
    }

    // MARK: Large folder sync

    private static let deltaBase = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta"

    private static func cachedIDs(_ fixture: Fixture) async throws -> Set<String> {
        try await Set(fixture.store.boundedMessages(
            accountID: fixture.accountID, mailboxKey: "me", folderID: "inbox", since: nil, limit: Int.max
        ).map(\.id))
    }

    private static func cache(_ ids: [String], in fixture: Fixture) async throws {
        try await fixture.store.upsertMessages(
            ids.map { message($0).toMessageHeader(fallbackFolderID: "inbox") },
            accountID: fixture.accountID, mailboxKey: "me"
        )
    }

    @Test("an unfinished full sync removes nothing, resumes after a restart and prunes once complete")
    func unfinishedSnapshotResumes() async throws {
        let fixture = try await Self.makeFixture()
        let inbox = try #require(try await fixture.backend.folders().first(where: { $0.role == .inbox }))
        try await Self.cache(["listed-late", "deleted-remotely", "deleted-during-sync"], in: fixture)
        await fixture.client.queueDeltas([
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("new")], removedIDs: ["deleted-during-sync"],
                deltaLink: nil, nextLink: "\(Self.deltaBase)?$skiptoken=page-101"
            ),
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("listed-late")], removedIDs: [], deltaLink: "\(Self.deltaBase)?$deltatoken=d1"
            ),
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("arrival")], removedIDs: [], deltaLink: "\(Self.deltaBase)?$deltatoken=d2"
            )
        ])

        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        #expect(try await Self.cachedIDs(fixture) == ["listed-late", "deleted-remotely", "new"])

        let relaunched = MicrosoftGraphBackend(account: Self.account, client: fixture.client, store: fixture.store)
        try await relaunched.connect()
        // Mail cached by browsing while the sync is unfinished is not a leftover.
        try await Self.cache(["browsed"], in: fixture)
        try await relaunched.refresh(folder: inbox, in: fixture.source)
        #expect(try await Self.cachedIDs(fixture) == ["listed-late", "new", "browsed"])

        try await relaunched.refresh(folder: inbox, in: fixture.source)
        #expect(await relaunched.freshDeliveryMessageIDs(since: .distantPast) == ["arrival"])
        #expect(await fixture.client.requestedDeltaLinks == [
            nil, "\(Self.deltaBase)?$skiptoken=page-101", "\(Self.deltaBase)?$deltatoken=d1"
        ])
        #expect(try await fixture.store.messageDeltaLink(
            accountID: fixture.accountID, mailboxKey: "me", folderID: "inbox"
        ) == "\(Self.deltaBase)?$deltatoken=d2")
    }

    @Test("a long incremental run continues from its last page and never prunes")
    func unfinishedIncrementalRunResumes() async throws {
        let fixture = try await Self.makeFixture()
        let inbox = try #require(try await fixture.backend.folders().first(where: { $0.role == .inbox }))
        try await Self.cache(["old"], in: fixture)
        try await fixture.store.setMessageDeltaLink(
            "\(Self.deltaBase)?$deltatoken=d1", accountID: fixture.accountID, mailboxKey: "me", folderID: "inbox"
        )
        await fixture.client.queueDeltas([
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("a")], removedIDs: [], deltaLink: nil, nextLink: "\(Self.deltaBase)?$skiptoken=s1"
            ),
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("b")], removedIDs: [], deltaLink: "\(Self.deltaBase)?$deltatoken=d2"
            )
        ])
        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        #expect(await fixture.client.requestedDeltaLinks == [
            "\(Self.deltaBase)?$deltatoken=d1", "\(Self.deltaBase)?$skiptoken=s1"
        ])
        #expect(try await Self.cachedIDs(fixture) == ["old", "a", "b"])
        #expect(await fixture.backend.freshDeliveryMessageIDs(since: .distantPast) == ["a", "b"])
    }

    @Test("an expired page link restarts the full sync without losing cached mail")
    func expiredPageLinkRestartsSnapshot() async throws {
        let fixture = try await Self.makeFixture()
        let inbox = try #require(try await fixture.backend.folders().first(where: { $0.role == .inbox }))
        try await Self.cache(["keep", "gone"], in: fixture)
        await fixture.client.queueDeltas([
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("keep")], removedIDs: [], deltaLink: nil, nextLink: "\(Self.deltaBase)?$skiptoken=s1"
            ),
            MicrosoftGraphMessageDeltaResult(
                upserted: [Self.message("keep")], removedIDs: [], deltaLink: "\(Self.deltaBase)?$deltatoken=d1"
            )
        ])
        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        #expect(try await Self.cachedIDs(fixture) == ["keep", "gone"])
        await fixture.client.setExpireNextMessageDelta(for: "inbox")
        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        #expect(await fixture.client.requestedDeltaLinks == [nil, nil])
        #expect(try await Self.cachedIDs(fixture) == ["keep"])
    }
}
