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

    /// Serves one delta page so the backend sees items exactly as the real client decodes them.
    private struct DeltaPageTransport: MicrosoftGraphHTTPTransport, MicrosoftGraphAccessTokenProvider {
        let page: String

        func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse {
            MicrosoftGraphHTTPResponse(statusCode: 200, headers: [:], body: Data(page.utf8), finalURL: request.url)
        }

        func accessToken(forceRefresh _: Bool) async throws -> String { "tok" }
    }

    private static func decodedDelta(_ items: String, token: String) async throws -> MicrosoftGraphMessageDeltaResult {
        let transport = DeltaPageTransport(
            page: #"{"value":[\#(items)],"@odata.deltaLink":"\#(deltaBase)?$deltatoken=\#(token)"}"#
        )
        return try await MicrosoftGraphClient(transport: transport, tokenProvider: transport)
            .deltaMessages(folderID: "inbox", scope: .me)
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
            return PartialMutationError.reason(for: error) as? MailBackendError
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
        #expect(text.contains("may already be sent"))
        #expect(text.contains("Look in Sent before you try again"))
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
            // A folder the user named Trash is not Deleted Items, so mail in it must not be removed for good.
            await client.setFolders([
                MicrosoftGraphMailFolder(id: "AAMkAG-inbox", displayName: "Posteingang"),
                MicrosoftGraphMailFolder(id: "AAMkAG-user", displayName: "Trash")
            ], wellKnown: [:])
            await client.seedMessages([
                Self.message("m1", in: "AAMkAG-inbox"), Self.message("m2", in: "AAMkAG-user")
            ], scopeKey: "me")
        }
        for folder in try await fixture.backend.folders() {
            _ = try await fixture.backend.messages(in: folder, pageToken: nil)
        }
        for id in ["m1", "m2"] {
            let error = await Self.backendError {
                try await fixture.backend.delete(messageIDs: [id], sourceID: fixture.source)
            }
            guard case .backendSpecific = error else {
                Issue.record("Expected a missing-Trash error, got \(String(describing: error))")
                continue
            }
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

    // MARK: Partial delta items

    @Test("a delta item with only the changed fields keeps the rest of the cached header")
    func partialDeltaKeepsCachedHeader() async throws {
        let fixture = try await Self.makeFixture()
        let inbox = try #require(try await fixture.backend.folders().first(where: { $0.role == .inbox }))
        let cached = MicrosoftGraphMessage(
            id: "m1", conversationId: "conv-1", parentFolderId: "inbox", subject: "Quote", bodyPreview: "Attached is",
            receivedDateTime: "2026-12-01T10:00:00Z", isRead: false, hasAttachments: true,
            flag: MicrosoftGraphFollowupFlag(flagStatus: "flagged"),
            from: MicrosoftGraphRecipient(correspondent: Correspondent(name: "Alex", email: "alex@contoso.com")),
            toRecipients: [MicrosoftGraphRecipient(correspondent: Correspondent(email: "henrik@contoso.com"))],
            ccRecipients: [MicrosoftGraphRecipient(correspondent: Correspondent(email: "bob@contoso.com"))],
            internetMessageId: "<m1@contoso.com>", categories: ["Projects"]
        ).toMessageHeader(fallbackFolderID: "inbox")
        try await fixture.store.upsertMessages([cached], accountID: fixture.accountID, mailboxKey: "me")
        try await fixture.store.setMessageDeltaLink(
            "\(Self.deltaBase)?$deltatoken=d0", accountID: fixture.accountID, mailboxKey: "me", folderID: "inbox"
        )
        try await fixture.client.queueDeltas([
            Self.decodedDelta(#"{"id":"m1","isRead":true,"lastModifiedDateTime":"2026-12-20T10:00:00Z"}"#, token: "d1"),
            Self.decodedDelta(#"{"id":"m1","categories":[]}"#, token: "d2"),
            Self.decodedDelta(#"{"id":"m1","subject":null}"#, token: "d3")
        ])
        func refreshed() async throws -> MessageHeader? {
            try await fixture.backend.refresh(folder: inbox, in: fixture.source)
            return try await fixture.store.message(accountID: fixture.accountID, mailboxKey: "me", messageID: "m1")
        }

        var expected = cached
        expected.isRead = true
        #expect(try await refreshed() == expected)
        // An explicit empty list or null is a change, not a missing field.
        expected.labels = []
        #expect(try await refreshed() == expected)
        let cleared = try #require(try await refreshed())
        #expect(cleared.subject.isEmpty)
        #expect(cleared.from == cached.from)
        #expect(await fixture.client.calls("fetchMessage").isEmpty)
    }

    @Test("a partial item that is not cached is fetched, and one that is gone is skipped")
    func partialDeltaFetchesUnknownMessage() async throws {
        let fixture = try await Self.makeFixture()
        let inbox = try #require(try await fixture.backend.folders().first(where: { $0.role == .inbox }))
        await fixture.client.seedMessages([Self.message("m2")], scopeKey: "me")
        let delta = try await Self.decodedDelta(#"{"id":"m2","isRead":true},{"id":"gone","isRead":true}"#, token: "d1")
        await fixture.client.queueDeltas([delta, delta])

        await fixture.client.failNext("fetchMessage", with: .networkFailure)
        let error = await Self.backendError { try await fixture.backend.refresh(folder: inbox, in: fixture.source) }
        #expect(error?.isNetwork == true)
        #expect(try await fixture.store.messageDeltaLink(
            accountID: fixture.accountID, mailboxKey: "me", folderID: "inbox"
        ) == nil)

        try await fixture.backend.refresh(folder: inbox, in: fixture.source)
        #expect(try await Self.cachedIDs(fixture) == ["m2"])
        let header = try await fixture.store.message(accountID: fixture.accountID, mailboxKey: "me", messageID: "m2")
        #expect(header?.subject == "Subject m2")
        #expect(header?.from.email == "alex@contoso.com")
    }

    // MARK: Replies

    private static func cachedParent(in fixture: Fixture) async throws -> MessageHeader {
        let parent = MicrosoftGraphMessage(
            id: "m1", conversationId: "conv-m1", parentFolderId: "inbox", subject: "Quote",
            receivedDateTime: "2026-12-01T10:00:00Z", internetMessageId: "<quote-1@contoso.com>"
        ).toMessageHeader(fallbackFolderID: "inbox")
        try await fixture.store.upsertMessages([parent], accountID: fixture.accountID, mailboxKey: "me")
        return parent
    }

    private static func reply(to parent: MessageHeader, attachmentIDs: [String] = []) -> Draft {
        Draft(
            id: "local", threadID: parent.threadID, inReplyToMessageID: parent.rfcMessageID,
            to: [Correspondent(email: "alex@contoso.com")], subject: "Re: Quote", htmlBody: "<p>Yes</p>",
            attachmentIDs: attachmentIDs
        )
    }

    @Test("a reply is created from its parent, so Graph threads it, and carries only the user's content")
    func replyIsCreatedFromParent() async throws {
        let fixture = try await Self.makeFixture()
        let parent = try await Self.cachedParent(in: fixture)
        let ids = try await Self.stageImages(["chart"], in: fixture)
        let draft = Self.reply(to: parent, attachmentIDs: ids)
        let saved = try await fixture.backend.save(draft: draft, sourceID: fixture.source)
        let remoteID = try #require(saved.remoteID)
        #expect(await fixture.client.calls("createReply") == ["createReply:me:m1"])
        #expect(await fixture.client.calls("createDraft").isEmpty)
        #expect(await fixture.client.calls("updateDraft") == ["updateDraft:me:\(remoteID)"])
        let content = try #require(await fixture.client.updatedDraftPayloads.first)
        #expect(content.subject == "Re: Quote")
        #expect(content.body.content == "<p>Yes</p>")
        #expect(content.toRecipients.map(\.emailAddress.address) == ["alex@contoso.com"])
        #expect(await fixture.client.attachments(for: remoteID).map(\.name) == ["chart.png"])

        // The saved draft keeps what a later save or send needs to stay in the conversation.
        #expect(saved.threadID == parent.threadID)
        #expect(saved.inReplyToMessageID == parent.rfcMessageID)
        _ = try await fixture.backend.send(draft: saved, sourceID: fixture.source)
        #expect(await fixture.client.calls("createReply").count == 1)
        #expect(await fixture.client.calls("sendDraft") == ["sendDraft:me:\(remoteID)"])
    }

    @Test("a reply sent without an autosave still goes through the parent, and a failed update reuses it")
    func directReplySendRetriesOnSameDraft() async throws {
        let fixture = try await Self.makeFixture()
        let draft = try await Self.reply(to: Self.cachedParent(in: fixture))
        await fixture.client.failNext("updateDraft", with: .networkFailure)
        let error = await Self.backendError {
            _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        }
        #expect(error?.isNetwork == true)
        _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        #expect(await fixture.client.calls("createReply").count == 1)
        #expect(await fixture.client.calls("sendDraft").count == 1)
        #expect(await fixture.client.calls("sendMail").isEmpty)
    }

    @Test("a reply without a usable parent keeps its threading data and no forbidden header name", arguments: [true, false])
    func replyWithoutParentUsesExtendedProperties(parentIsCached: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let parent = try await Self.cachedParent(in: fixture)
        if parentIsCached {
            await fixture.client.failNext("createReply", with: .notFound("m1"))
        } else {
            try await fixture.store.removeMessages(ids: ["m1"], accountID: fixture.accountID, mailboxKey: "me")
        }
        _ = try await fixture.backend.save(draft: Self.reply(to: parent), sourceID: fixture.source)
        let payload = try #require(await fixture.client.createdDraftPayloads.first)
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        let headerNames = (json["internetMessageHeaders"] as? [[String: String]] ?? []).compactMap { $0["name"] }
        #expect(headerNames.allSatisfy { $0.lowercased().hasPrefix("x-") })
        let properties = json["singleValueExtendedProperties"] as? [[String: String]]
        #expect(properties == [
            ["id": "String 0x1042", "value": "<quote-1@contoso.com>"],
            ["id": "String 0x1039", "value": "<quote-1@contoso.com>"]
        ])
    }

    // MARK: Batches that stop halfway

    private static func makeFixture(cachedIn folder: String, ids: [String]) async throws -> Fixture {
        let messages = ids.map { message($0, in: folder) }
        let fixture = try await makeFixture { await $0.seedMessages(messages, scopeKey: "me") }
        try await fixture.store.upsertMessages(
            messages.map { $0.toMessageHeader(fallbackFolderID: folder) }, accountID: fixture.accountID, mailboxKey: "me"
        )
        return fixture
    }

    private static func subjects(in folder: String, _ fixture: Fixture) async throws -> [String] {
        try await fixture.store.boundedMessages(
            accountID: fixture.accountID, mailboxKey: "me", folderID: folder, since: nil, limit: Int.max
        ).map(\.subject).sorted()
    }

    @Test("a delete that stops halfway reports what moved, and a retry finishes the rest")
    func partialDeleteCanBeRetried() async throws {
        let fixture = try await Self.makeFixture(cachedIn: "inbox", ids: ["a", "b", "c"])
        let events = fixture.backend.subscribeToChanges()
        await fixture.client.failNext("moveMessage:me:b", with: .networkFailure)
        let error = await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["a", "b", "c"], sourceID: fixture.source)
        }
        #expect(error?.isNetwork == true)
        // The three share a batch, so only the one that failed is left.
        #expect(try await Self.subjects(in: "inbox", fixture) == ["Subject b"])
        #expect(try await Self.subjects(in: "trash", fixture) == ["Subject a", "Subject c"])

        try await fixture.backend.delete(messageIDs: ["a", "b", "c"], sourceID: fixture.source)
        #expect(try await Self.subjects(in: "inbox", fixture).isEmpty)
        #expect(try await Self.subjects(in: "trash", fixture) == ["Subject a", "Subject b", "Subject c"])

        await fixture.backend.disconnect()
        var removals: [[String]] = []
        for await event in events {
            if case .messagesRemoved(folderID: "inbox", let ids) = event { removals.append(ids) }
        }
        #expect(removals == [["a", "c"], ["b"]])
    }

    @Test("a permanent delete from Trash that stops halfway can be retried")
    func partialPermanentDeleteCanBeRetried() async throws {
        let fixture = try await Self.makeFixture(cachedIn: "trash", ids: ["a", "b"])
        await fixture.client.failNext("deleteMessage:me:b", with: .networkFailure)
        _ = await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["a", "b"], sourceID: fixture.source)
        }
        try await fixture.backend.delete(messageIDs: ["a", "b"], sourceID: fixture.source)
        #expect(try await Self.subjects(in: "trash", fixture).isEmpty)
        #expect(await fixture.client.calls("deleteMessage").count == 3)
    }

    @Test("undo restores every message after both the move and the undo stop halfway")
    func partialMoveAndUndoCanBeRetried() async throws {
        let fixture = try await Self.makeFixture(cachedIn: "inbox", ids: ["a", "b", "c"])
        let folders = try await fixture.backend.folders()
        let inbox = try #require(folders.first(where: { $0.role == .inbox }))
        let archive = try #require(folders.first(where: { $0.role == .archive }))
        func move() async throws -> MailMoveUndo? {
            try await fixture.backend.moveWithUndo(
                messageIDs: ["a", "b", "c"], from: inbox, to: archive, sourceID: fixture.source
            )
        }
        await fixture.client.failNext("moveMessage:me:b", with: .networkFailure)
        #expect(await Self.backendError { _ = try await move() }?.isNetwork == true)
        let undo = try #require(try await move())
        #expect(try await Self.subjects(in: "archive", fixture) == ["Subject a", "Subject b", "Subject c"])

        await fixture.client.failNextMove(number: 2, with: .networkFailure)
        #expect(await Self.backendError { _ = try await undo.restore() }?.isNetwork == true)
        #expect(try await Self.subjects(in: "inbox", fixture).count == 2)
        let restored = try await undo.restore()
        #expect(Set(restored.keys) == ["a", "b", "c"])
        #expect(try await Self.subjects(in: "inbox", fixture) == ["Subject a", "Subject b", "Subject c"])
        #expect(try await Self.subjects(in: "archive", fixture).isEmpty)
        #expect(try await Self.cachedIDs(fixture) == Set(restored.values))
    }

    @Test("a selection that lists a message twice moves and deletes it once")
    func duplicateSelectionIsHandledOnce() async throws {
        let fixture = try await Self.makeFixture(cachedIn: "inbox", ids: ["a", "b"])
        let archive = try #require(try await fixture.backend.folders().first(where: { $0.role == .archive }))
        try await fixture.backend.move(messageIDs: ["a", "a"], to: archive, sourceID: fixture.source)
        try await fixture.backend.delete(messageIDs: ["b", "b"], sourceID: fixture.source)
        #expect(await fixture.client.calls("moveMessage") == ["moveMessage:me:a->archive", "moveMessage:me:b->trash"])
    }

    @Test("a message that is gone without an earlier attempt is still an error")
    func unknownMissingMessageStaysAnError() async throws {
        let fixture = try await Self.makeFixture(cachedIn: "inbox", ids: ["a"])
        await fixture.client.failNext("moveMessage", with: .notFound("a"))
        let error = await Self.backendError {
            try await fixture.backend.delete(messageIDs: ["a"], sourceID: fixture.source)
        }
        guard case .notFound = error else {
            Issue.record("Expected not found, got \(String(describing: error))")
            return
        }
        #expect(try await Self.subjects(in: "inbox", fixture) == ["Subject a"])
    }

    // MARK: Categories

    @Test("a label change starts from the categories on the server, not the cached ones")
    func labelChangeKeepsServerCategories() async throws {
        func onServer(_ id: String) -> MicrosoftGraphMessage {
            MicrosoftGraphMessage(
                id: id, conversationId: "conv-\(id)", parentFolderId: "inbox", subject: id,
                receivedDateTime: "2026-12-01T10:00:00Z", categories: ["A", "B"]
            )
        }
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages([onServer("adding"), onServer("removing")], scopeKey: "me")
        }
        // B was added in Outlook after the last sync of this folder.
        try await fixture.store.upsertMessages(["adding", "removing"].map { id in
            var header = onServer(id).toMessageHeader(fallbackFolderID: "inbox")
            header.labels = ["A"]
            return header
        }, accountID: fixture.accountID, mailboxKey: "me")

        try await fixture.backend.setLabels(["C"], isEnabled: true, for: ["adding"], sourceID: fixture.source)
        try await fixture.backend.setLabels(["A"], isEnabled: false, for: ["removing"], sourceID: fixture.source)
        for (id, expected) in [("adding", ["A", "B", "C"]), ("removing", ["B"])] {
            #expect(try await fixture.client.fetchMessage(id: id, scope: .me, includeBody: false).categories == expected)
            let cached = try await fixture.store.message(accountID: fixture.accountID, mailboxKey: "me", messageID: id)
            #expect(cached?.labels == expected)
        }
    }

    // MARK: Files, emptying and search

    @Test("a message whose files cannot be listed fails to load instead of losing them")
    func failedAttachmentListIsNotStored() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages([Self.message("m1")], scopeKey: "me")
            await client.seedAttachment(
                MicrosoftGraphAttachment(id: "a1", name: "Brief.pdf", contentBytes: "UERG"), for: "m1"
            )
        }
        await fixture.client.failNext("listAttachments", with: .networkFailure)
        await #expect(throws: MailBackendError.self) {
            _ = try await fixture.backend.body(for: "m1", sourceID: fixture.source)
        }
        let body = try await fixture.backend.body(for: "m1", sourceID: fixture.source)
        #expect(body.attachments.map(\.name) == ["Brief.pdf"])
    }

    @Test("emptying a folder deletes the messages on every page")
    func emptyingDeletesEveryPage() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages((0 ..< 250).map { Self.message("t\($0)", in: "trash") }, scopeKey: "me")
        }
        try await fixture.backend.flushFolder(id: "trash", sourceID: fixture.source)
        #expect(await fixture.client.onServer(in: "trash").isEmpty)
    }

    @Test("emptying a folder keeps the messages that a failure left on the server")
    func partialEmptyKeepsTheRest() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages((0 ..< 30).map { Self.message("t\($0)", in: "trash") }, scopeKey: "me")
        }
        let trash = try #require(try await fixture.backend.folders().first { $0.id == "trash" })
        _ = try await fixture.backend.messages(in: trash, sourceID: fixture.source, pageToken: nil)
        await fixture.client.failNext("deleteMessage:me:t25", with: .networkFailure)
        do {
            try await fixture.backend.flushFolder(id: "trash", sourceID: fixture.source)
            Issue.record("The failure was not reported")
        } catch {
            #expect((error as? PartialMutationError)?.completedMessageIDs.count == 29)
        }
        let cached = try await fixture.backend.cachedMessageHeaders(in: trash, sourceID: fixture.source)
        #expect(cached.map(\.id) == ["t25"])
        #expect(await fixture.client.onServer(in: "trash").map(\.id) == ["t25"])
    }

    @Test("a folder list that stopped early removes no folders and continues on the next sync")
    func unfinishedFolderListKeepsFolders() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.backend.disconnect()
        try await fixture.store.setFolderDeltaLink(nil, accountID: fixture.accountID, mailboxKey: "me")
        let next = "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$skiptoken=p101"
        await fixture.client.queueFolderDelta(MicrosoftGraphFolderDeltaResult(
            upserted: [MicrosoftGraphMailFolder(id: "extra", displayName: "Extra")],
            removedIDs: [], deltaLink: nil, nextLink: next
        ))
        try await fixture.backend.connect()
        let ids = try await Set(fixture.backend.folders(in: fixture.source).map(\.id))
        #expect(ids.isSuperset(of: ["inbox", "sent", "archive", "extra"]))
        await fixture.backend.disconnect()
        try await fixture.backend.connect()
        #expect(await fixture.client.requestedFolderDeltaLinks.last == next)
    }

    @Test("a server search for unread mail alone asks the server")
    func unreadSearchAsksTheServer() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages([Self.message("m1")], scopeKey: "me")
        }
        let hits = try await fixture.backend.search(
            SearchQuery(isUnread: true, execution: .serverOnly), sourceID: fixture.source
        )
        #expect(await fixture.client.calls("filter:") == ["filter:me:isRead eq false"])
        #expect(hits.map(\.id) == ["m1"])
    }

    @Test("a server search continues past the first page")
    func searchReadsMorePages() async throws {
        let fixture = try await Self.makeFixture { client in
            await client.seedMessages((0 ..< 150).map { Self.message("m\($0)", subject: "Budget") }, scopeKey: "me")
        }
        let hits = try await fixture.backend.search(
            SearchQuery(text: "budget", execution: .serverOnly), sourceID: fixture.source
        )
        #expect(hits.count == 150)
    }
}
