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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail API native mutations")
struct GmailAPIMutationTests {
    @Test("subscription pages use bounded reads and can recover through scalar lookups", arguments: [false, true])
    func cachedSubscriptionBatch(failBulk: Bool) async throws {
        let opt = ListUnsubscribeOptions.parse(listUnsubscribe: "<mailto:leave@example.org>", listUnsubscribePost: nil)
        let message = GmailMessage(id: "raw", threadID: "raw", labelIDs: ["INBOX"],
                                   payload: GmailMessagePart(headers: [
                                       GmailMessageHeader(name: "List-Unsubscribe", value: "<mailto:leave@example.org>"),
                                       GmailMessageHeader(name: "Precedence", value: "bulk")
                                   ]))
        let client = MutationClient(messages: [message])
        let store = CountingAcceleratedGmailStore(base: InMemoryGmailAccountStore())
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog, messages: [message]
        ))
        try await store.storeBody(MessageBody(messageID: "parsed", listUnsubscribe: opt), accountID: Self.account.id)
        let backend = GmailAPIBackend(account: Self.account, transport: client, store: store, client: client)
        await store.setFailCachedBodies(failBulk)
        let ids = Set(["raw", "parsed"] + (0 ..< 128).map { "absent-\($0)" })
        let options = await backend.cachedListUnsubscribe(for: ids,
                                                          sourceID: .init(accountID: Self.account.id, mailboxID: Self.account.id))
        #expect(options == ["raw": opt, "parsed": opt])
        let owner = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        #expect(await backend.cachedIsBulkPrecedence(for: "raw", sourceID: owner))
        for source in [MailSourceID(accountID: "other", mailboxID: owner.mailboxID),
                       MailSourceID(accountID: owner.accountID, mailboxID: "other")] {
            #expect(await backend.cachedListUnsubscribe(for: ids, sourceID: source).isEmpty)
            #expect(await backend.cachedListUnsubscribe(for: "parsed", sourceID: source) == nil)
            #expect(await backend.cachedIsBulkPrecedence(for: "raw", sourceID: source) == false)
        }
        #expect(await store.cachedBodiesCallCount == 3)
    }

    @Test("sets read/starred and preserves unrelated labels")
    func setsFlags() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX", "IMPORTANT"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let mailBackend: any MailBackend = backend

        try await mailBackend.setRead(false, for: ["m1"])
        try await mailBackend.setFlagged(true, for: ["m1"])

        let labels = try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")
        #expect(Set(labels) == ["INBOX", "IMPORTANT", "UNREAD", "STARRED"])
    }

    @Test("cached header index updates incrementally on mark-as-read without rebuilding and batches body search")
    func cachedHeaderIndexUpdatesIncrementallyAndBatchesBodySearch() async throws {
        let messages: [GmailMessage] = [
            GmailMessage(
                id: "m1",
                threadID: "t1",
                labelIDs: ["INBOX", "UNREAD"],
                snippet: "Quarterly review",
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "Alice <alice@example.com>"),
                    GmailMessageHeader(name: "Subject", value: "Quarterly review")
                ])
            ),
            GmailMessage(
                id: "m2",
                threadID: "t2",
                labelIDs: ["INBOX"],
                snippet: "Unrelated",
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.com>"),
                    GmailMessageHeader(name: "Subject", value: "Unrelated subject")
                ])
            )
        ]
        let client = MutationClient(messages: messages)
        let baseStore = InMemoryGmailAccountStore()
        let countingStore = CountingAcceleratedGmailStore(base: baseStore)
        try await countingStore.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog + [GmailLabel(id: "UNREAD", name: "Unread", type: "system")],
            messages: messages
        ))
        try await countingStore.storeBody(
            MessageBody(messageID: "m2", plainText: "Contains secret fakturagrunnlag keyword"),
            accountID: Self.account.id
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: countingStore,
            client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await backend.connect()

        // First search warms the index once.
        let initialUnread = try await backend.search(SearchQuery(
            from: "alice@example.com",
            isUnread: true,
            execution: .cacheOnly
        ))
        #expect(initialUnread.map(\.id) == ["m1"])
        #expect(await countingStore.newestCachedMessagesCallCount == 1)

        // Marking m1 read updates the index in-place with zero full rebuilds.
        let mailBackend: any MailBackend = backend
        try await mailBackend.setRead(true, for: ["m1"])
        let afterRead = try await backend.search(SearchQuery(from: "alice@example.com", isUnread: true, execution: .cacheOnly))
        #expect(afterRead.isEmpty)
        let afterReadAll = try await backend.search(SearchQuery(from: "alice@example.com", execution: .cacheOnly))
        #expect(afterReadAll.map(\.id) == ["m1"])
        #expect(afterReadAll.first?.isRead == true)
        #expect(await countingStore.newestCachedMessagesCallCount == 1)

        // Body search uses batched body lookup once and serves repeat queries from in-memory normalized cache.
        let bodyHits = try await backend.search(SearchQuery(text: "fakturagrunnlag", execution: .cacheOnly))
        #expect(bodyHits.map(\.id) == ["m2"])
        #expect(await countingStore.cachedBodiesCallCount == 1)
        let repeatBodyHits = try await backend.search(SearchQuery(text: "fakturagrunnlag", execution: .cacheOnly))
        #expect(repeatBodyHits.map(\.id) == ["m2"])
        #expect(await countingStore.cachedBodiesCallCount == 1)

        // An interleaved background write landing before a foreground delta commits
        // changes the atomic version transition's `before`, so `applyStoreDelta`
        // invalidates instead of masking the newly synchronized message.
        let backgroundSyncedMessage = GmailMessage(
            id: "m3",
            threadID: "t3",
            labelIDs: ["INBOX", "UNREAD"],
            snippet: "Arrived via background reconcile",
            internalDate: "1735689800000",
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "Alice <alice@example.com>"),
                GmailMessageHeader(name: "Subject", value: "Background arrival")
            ])
        )
        await countingStore.setBeforeNextDeltaHook { [baseStore] in
            try await baseStore.apply(GmailStoreDelta(
                accountID: Self.account.id,
                upsertedMessages: [backgroundSyncedMessage]
            ))
        }
        try await mailBackend.setRead(false, for: ["m1"])
        let afterInterleaved = try await backend.search(SearchQuery(
            from: "alice@example.com",
            isUnread: true,
            execution: .cacheOnly
        ))
        #expect(Set(afterInterleaved.map(\.id)) == ["m1", "m3"])
        #expect(await countingStore.newestCachedMessagesCallCount == 2)
    }

    @Test("archive and move use canonical labels without dropping unrelated labels")
    func archivesAndMoves() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX", "ALL_MAIL", "IMPORTANT", "label-work"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let mailBackend: any MailBackend = backend
        let archive = Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)
        let project = Folder(id: "label-projects", name: "Projects", role: .custom)

        try await mailBackend.move(messageIDs: ["m1"], to: archive)
        try await mailBackend.move(messageIDs: ["m1"], to: project)

        let labels = try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")
        #expect(Set(labels) == ["ALL_MAIL", "IMPORTANT", "label-work", "label-projects"])
    }

    @Test("folders synthesize ALL_MAIL, expose unread counts from cache, and update hydrated counts on read toggle")
    func foldersSynthesizeAllMailAndTrackUnreadCounts() async throws {
        let m1 = GmailMessage(id: "m1", threadID: "t1", labelIDs: ["INBOX", "UNREAD", "label-work"], snippet: "")
        let m2 = GmailMessage(id: "m2", threadID: "t2", labelIDs: ["INBOX", "label-work"], snippet: "")
        let client = MutationClient(messages: [m1, m2])
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog,
            messages: [m1, m2]
        ))
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await backend.connect()

        // listLabels() omits ALL_MAIL and messagesUnread, so folders() synthesizes ALL_MAIL
        // and falls back to local store counts.
        let folders = try await backend.folders()
        let allMail = try #require(folders.first { $0.role == FolderRole.allMail })
        #expect(allMail.id == "ALL_MAIL")
        #expect(allMail.totalCount == 2)
        // m1 has two labels, but it is one unread message.
        #expect(allMail.unreadCount == 1)
        #expect(folders.first { $0.id == "INBOX" }?.unreadCount == 1)
        #expect(folders.first { $0.id == "INBOX" }?.totalCount == 2)
        #expect(folders.first { $0.id == "label-work" }?.unreadCount == 1)

        // Remote fetch for ALL_MAIL omits labelID so Gmail API returns all mail instead of failing.
        _ = try await backend.messages(in: allMail, pageToken: "remote-1")
        #expect(await client.recordedListLabelIDs().contains(where: { $0 == nil }))

        // Archiving to a folder with .archive role removes INBOX without adding an invalid label.
        try await backend.move(
            messageIDs: ["m1"],
            to: Folder(id: "ALL_MAIL", name: "All Mail", role: .archive)
        )
        let afterArchiveLabels = try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")
        #expect(Set(afterArchiveLabels) == ["UNREAD", "label-work"])

        // When hydrated server counts are present in the label catalog, marking read decrements unread immediately,
        // while hydrating an uncached older message into the local cache must NOT inflate hydrated counts.
        let uncachedOlder = GmailMessage(
            id: "m-older",
            threadID: "t-older",
            labelIDs: ["INBOX", "UNREAD", "label-work"],
            snippet: "Older server message"
        )
        let hydratedStore = InMemoryGmailAccountStore()
        try await hydratedStore.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(
                accountID: Self.account.id,
                emailAddress: Self.account.emailAddress,
                lastFullSyncAt: Date()
            ),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 50, messagesUnread: 12),
                GmailLabel(id: "label-work", name: "Work", type: "user", messagesTotal: 10, messagesUnread: 4)
            ],
            messages: [m1]
        ))
        let hydratedClient = MutationClient(messages: [m1, uncachedOlder])
        let hydratedBackend = GmailAPIBackend(
            account: Self.account,
            transport: hydratedClient,
            store: hydratedStore,
            client: hydratedClient,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await hydratedBackend.connect()

        // Completed full sync serves synthetic ALL_MAIL from cache without requiring a literal ALL_MAIL label.
        let cachedAllMailPage = try await hydratedBackend.messages(
            in: Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail),
            pageToken: nil
        )
        #expect(cachedAllMailPage.headers.map(\.id) == ["m1"])

        // Hydrating an uncached older message via body / remote read must not inflate hydrated counts.
        _ = try await hydratedBackend.body(for: uncachedOlder.id)
        let afterCacheFillFolders = try await hydratedBackend.folders()
        #expect(afterCacheFillFolders.first { $0.id == "INBOX" }?.unreadCount == 12)
        #expect(afterCacheFillFolders.first { $0.id == "INBOX" }?.totalCount == 50)
        #expect(afterCacheFillFolders.first { $0.id == "label-work" }?.unreadCount == 4)

        try await hydratedBackend.setRead(true, for: ["m1"])
        let hydratedFolders = try await hydratedBackend.folders()
        #expect(hydratedFolders.first { $0.id == "INBOX" }?.unreadCount == 11)
        #expect(hydratedFolders.first { $0.id == "label-work" }?.unreadCount == 3)
    }

    @Test("moving into Spam or Inbox never adds and removes the same label", arguments: ["SPAM", "INBOX"])
    func moveIntoSystemFolderKeepsLabelListsDisjoint(destinationID: String) async throws {
        let start = destinationID == "SPAM" ? ["INBOX", "SENT"] : ["SPAM", "SENT"]
        let client = MutationClient(messages: [Self.message(labels: start)])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let destination = destinationID == "SPAM"
            ? Folder(id: "SPAM", name: "Spam", role: .spam)
            : Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let origin = destinationID == "SPAM"
            ? Folder(id: "INBOX", name: "Inbox", role: .inbox)
            : Folder(id: "SPAM", name: "Spam", role: .spam)

        _ = try await backend.moveWithUndo(
            messageIDs: ["m1"], from: origin, to: destination,
            sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        )

        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1"))
            == [destinationID, "SENT"])
    }

    @Test("move Undo restores label changes without dropping pre-existing labels")
    func moveUndoRestoresLabels() async throws {
        let original = ["INBOX", "ALL_MAIL", "IMPORTANT", "label-work"]
        let client = MutationClient(messages: [Self.message(labels: original)])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let receipt = try #require(try await backend.moveWithUndo(
            messageIDs: ["m1"], from: Folder(id: "INBOX", name: "Inbox", role: .inbox),
            to: Folder(id: "label-projects", name: "Projects", role: .custom),
            sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        ))
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1"))
            == ["ALL_MAIL", "IMPORTANT", "label-work", "label-projects"])
        let restored = try await receipt.restore()
        #expect(restored == ["m1": "m1"])
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == Set(original))
    }

    @Test("retrying a partially restored Gmail move skips completed messages")
    func moveUndoRetrySkipsRestoredMessages() async throws {
        let messages = ["m1", "m2"].map { GmailMessage(id: $0, threadID: $0, labelIDs: ["INBOX"], snippet: "") }
        let client = MutationClient(messages: messages)
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: messages))
        let receipt = try #require(try await backend.moveWithUndo(
            messageIDs: ["m1", "m2"], from: Folder(id: "INBOX", name: "Inbox", role: .inbox),
            to: Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail),
            sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        ))
        await client.failNextModify(id: "m2")
        await #expect(throws: GmailAPIError.self) { _ = try await receipt.restore() }
        _ = try await receipt.restore()
        #expect(await client.modifiedMessageIDs() == ["m1", "m2", "m2"])
    }

    @Test("live smoke operations leave older Trash, unrelated Spam and nested labels alone")
    func smokeMutationsPreserveUnrelatedMail() async throws {
        let sent = Self.message(labels: ["INBOX", "SENT", "label-keep"])
        let olderTrash = (1 ... 5).map { GmailMessage(id: "old-\($0)", threadID: sent.threadID, labelIDs: ["TRASH"]) }
        let unrelated = olderTrash + [GmailMessage(id: "spam", threadID: "other", labelIDs: ["SPAM", "UNREAD"])]
        let client = MutationClient(
            messages: [sent] + unrelated,
            extraLabels: [GmailLabel(id: "label-keep", name: "Parent/Work/Other", type: "user")]
        )
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)

        _ = try await backend.renameLabel(id: "label-work", name: "Renamed", sourceID: source)
        try await backend.deleteLabel(id: "label-work", sourceID: source)
        try await backend.deleteLabel(id: "label-parent", sourceID: source)
        #expect(await client.recordedPatches() == ["label-work": "Parent/Renamed"])
        #expect(await client.recordedDeletedLabels() == ["label-work", "label-parent"])

        try await backend.setJunk(true, for: [sent.id])
        try await backend.setJunk(false, for: [sent.id])
        try await backend.move(messageIDs: [sent.id], to: Folder(id: "TRASH", name: "Trash", role: .trash))
        #expect(await client.messageMutationTargets() == [sent.id, sent.id, sent.id])
        #expect(try await Set(client.message(id: sent.id).labelIDs) == ["SENT", "TRASH", "label-keep"])
        for message in unrelated {
            #expect(try await client.message(id: message.id) == message)
        }
        #expect(await client.recordedBatchDeleteChunks().isEmpty)
        #expect(await client.deleteCount() == 0)
    }

    @Test("repeated Inbox IDs are trashed once and never permanently deleted")
    func duplicateTrashTargets() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        try await backend.delete(messageIDs: ["m1", "m1"])
        #expect(await client.trashCount() == 1)
        #expect(await client.deleteCount() == 0)
        #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1") == ["TRASH"])
    }

    @Test("a complete trash acknowledgement needs no second network request")
    func acknowledgedTrash() async throws {
        let second = GmailMessage(id: "m2", labelIDs: ["INBOX"])
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"]), second])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: [second]))
        await client.rejectReads()
        try await backend.delete(messageIDs: ["m1", "m2"])
        #expect(await client.trashCount() == 2)
        for id in ["m1", "m2"] {
            #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: id) == ["TRASH"])
        }
    }

    @Test("a labels-only Trash acknowledgement keeps warm cache searches accurate")
    func trashPreservesIndexedHeaders() async throws {
        let client = MutationClient(messages: [GmailMessage(id: "m1", labelIDs: ["INBOX"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        // The local cache knows more than the mutation response.
        let cached = GmailMessage(
            id: "m1", threadID: "t1", labelIDs: ["INBOX"], internalDate: "1700000000000",
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "Alice <alice@example.com>"),
                GmailMessageHeader(name: "To", value: "Bob <bob@example.com>"),
                GmailMessageHeader(name: "Subject", value: "Quarterly review")
            ])
        )
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: [cached]))
        await client.rejectReads()
        var query = SearchQuery(
            folderID: "INBOX", from: "alice@example.com", to: "bob@example.com",
            subject: "Quarterly review", execution: .cacheOnly
        )
        let original = try #require(await backend.search(query).first)

        try await backend.delete(messageIDs: [cached.id])

        #expect(try await backend.search(query).isEmpty)
        query.folderID = "TRASH"
        let moved = try #require(await backend.search(query).first)
        #expect(moved.id == original.id)
        #expect(moved.threadID == original.threadID)
        #expect(moved.date == original.date)
    }

    @Test("retrying a mixed selection only trashes the outstanding messages")
    func partialTrashRetry() async throws {
        let prior = Self.message(labels: ["TRASH"])
        let inbox = GmailMessage(id: "m2", labelIDs: ["INBOX"])
        let client = MutationClient(messages: [prior, inbox])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: [inbox]))
        try await backend.delete(messageIDs: ["m1", "m2", "m1"])
        #expect(await client.deleteCount() == 0)
        #expect(await client.trashCount() == 1)
        for id in ["m1", "m2"] {
            #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: id) == ["TRASH"])
        }
    }

    @Test("a message restored on another device cannot be deleted from a stale Trash view")
    func restoredBeforeDelete() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["TRASH"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        _ = try await client.untrashMessage(id: "m1")
        await #expect(throws: MailBackendError.self) { try await backend.delete(messageIDs: ["m1"]) }
        #expect(await client.deleteCount() == 0)
        #expect(await client.trashCount() == 0)
        #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1") == ["INBOX"])
    }

    @Test("junk, trash, restore, and scope-gated permanent delete are native")
    func junkTrashRestoreAndPermanentDelete() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let mailBackend: any MailBackend = backend

        try await mailBackend.setJunk(true, for: ["m1"])
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == ["SPAM"])
        try await mailBackend.setJunk(false, for: ["m1"])
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == ["INBOX"])
        try await mailBackend.delete(messageIDs: ["m1"])
        #expect(await client.trashCount() == 1)

        try await mailBackend.move(
            messageIDs: ["m1"],
            to: Folder(id: "INBOX", name: "Inbox", role: .inbox)
        )
        try await mailBackend.delete(messageIDs: ["m1"])

        let noDeleteScope = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: []
        )
        try await noDeleteScope.connect()
        do {
            try await noDeleteScope.delete(messageIDs: ["m1"])
            Issue.record("Expected permanent deletion to require mail.google.com")
        } catch let error as MailBackendError {
            guard case .notSupported = error else { Issue.record("Unexpected error"); return }
        }

        let permanentDeleteBackend = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await permanentDeleteBackend.connect()
        try await permanentDeleteBackend
            .delete(messageIDs: ["m1"])
        #expect(await client.deleteCount() == 1)
    }

    @Test("message labels and catalog are exposed through provider-neutral extensions")
    func exposesLabelExtensions() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let mailBackend: any MailBackend = backend
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let labels = try #require(mailBackend.extensionService(ProviderLabelCatalogManaging.self))
        let messageLabels = try #require(mailBackend.extensionService(MessageLabelManaging.self))

        let catalog = try await labels.labelCatalog(for: source)
        let work = try #require(catalog.first { $0.id == "label-work" })
        let inbox = try #require(catalog.first { $0.id == "INBOX" })
        #expect(work.parentID == "label-parent")
        #expect(work.color?.backgroundHex == "#123456")
        #expect(work.canRename)
        #expect(inbox.isSystem)
        #expect(inbox.canRename == false)
        #expect(inbox.canDelete == false)

        try await messageLabels.setLabels(["Work"], isEnabled: true, for: ["m1"], sourceID: source)
        #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")) == ["INBOX", "label-work"])
        _ = try await labels.createLabel(name: "Child", parentID: "label-parent", sourceID: source)
        _ = try await labels.updateLabel(
            id: "label-work",
            visibility: ProviderLabelVisibility(sidebar: .hidden, messageList: .shown),
            color: ProviderLabelColor(backgroundHex: "#abcdef"),
            sourceID: source
        )
        try await labels.deleteLabel(id: "label-work", sourceID: source)
        #expect(await client.createdLabelNames() == ["Parent/Child"])
    }

    @Test("Gmail menu labels prefer full names to IDs and reject ambiguous short names")
    func exactLabelSelection() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])], extraLabels: [
            GmailLabel(id: "label-top", name: "Work", type: "user"),
            GmailLabel(id: "WorkID", name: "Left/Project", type: "user"),
            GmailLabel(id: "label-right", name: "Right/Project", type: "user"),
            GmailLabel(id: "Label_101", name: "Label_102", type: "user"),
            GmailLabel(id: "Label_102", name: "Different", type: "user")
        ])
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        try await backend.setLabels(
            ["Work", "Label_102", "Right/Project", "label-parent"], isEnabled: true, for: ["m1"], sourceID: source
        )
        await #expect(throws: MailBackendError.self) {
            try await backend.setLabels(["Project"], isEnabled: true, for: ["m1"], sourceID: source)
        }
        let foreign = MailSourceID(accountID: Self.account.id, mailboxID: "other")
        await #expect(throws: MailBackendError.self) {
            try await backend.setLabels(["Work"], isEnabled: false, for: ["m1"], sourceID: foreign)
        }
        let actual = try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1")
        #expect(Set(actual) == ["INBOX", "label-top", "Label_101", "label-right", "label-parent"])
    }

    @Test("bulk label mutation commits every message in one store delta")
    func bulkMutationAppliesAllChanges() async throws {
        let messages = ["m1", "m2", "m3"].map {
            GmailMessage(id: $0, threadID: "t\($0)", labelIDs: ["INBOX", "UNREAD"], snippet: "")
        }
        let client = MutationClient(messages: messages)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog,
            messages: messages
        ))
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await backend.connect()

        try await backend.setRead(true, for: ["m1", "m2", "m3"])
        try await backend.setFlagged(true, for: ["m1", "m2", "m3"])

        for id in ["m1", "m2", "m3"] {
            #expect(try await Set(store.messageLabelIDs(accountID: Self.account.id, messageID: id))
                == ["INBOX", "STARRED"])
        }
    }

    @Test("provider failure leaves local labels unchanged")
    func rollsBackOnProviderFailure() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])], shouldFailWrites: true)
        let store = InMemoryGmailAccountStore()
        let backend = try await Self.backend(client: client, store: store)
        let mailBackend: any MailBackend = backend
        do {
            try await mailBackend.setFlagged(true, for: ["m1"])
            Issue.record("Expected provider failure")
        } catch is GmailAPIError {
            // Expected; the local canonical message must remain unchanged.
        }
        #expect(try await store.messageLabelIDs(accountID: Self.account.id, messageID: "m1") == ["INBOX"])
    }

    private static let account = BrevAccount(
        id: "gmail-api:subject",
        displayName: "Workspace User",
        emailAddress: "user@example.work",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static func message(labels: [String]) -> GmailMessage {
        GmailMessage(id: "m1", threadID: "t1", labelIDs: labels, snippet: "Test")
    }

    private static func backend(
        client: MutationClient,
        store: InMemoryGmailAccountStore,
        grantedScopes: Set<String> = ["https://mail.google.com/"]
    ) async throws -> GmailAPIBackend {
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: account.id,
            state: GmailAccountState(accountID: account.id, emailAddress: account.emailAddress),
            labels: client.labelCatalog,
            messages: [message(labels: ["INBOX"])].map { original in
                client.messageSnapshot ?? original
            }
        ))
        let backend = GmailAPIBackend(
            account: account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: grantedScopes
        )
        try await backend.connect()
        await backend.initialSyncSettled()
        return backend
    }

    @Test("Gmail advertises label management, flush and junk capabilities when connected")
    func advertisesFolderCapabilities() async throws {
        let backend = try await Self.backend(client: MutationClient(messages: []), store: InMemoryGmailAccountStore())
        #expect(backend.capabilities.isSuperset(of: [.folderCreate, .folderRename, .folderDelete, .folderFlush, .junkAPI]))
    }

    @Test("createFolder creates top-level and nested labels and returns the sidebar folder")
    func createsFolders() async throws {
        let client = MutationClient(messages: [])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        let top = try await backend.createFolder(name: "Receipts", parentID: nil)
        #expect(top.name == "Receipts")
        #expect(top.role == .custom)
        let nested = try await backend.createFolder(name: "Child", parentID: "label-parent")
        #expect(nested.name == "Child")
        #expect(nested.parentID == "label-parent")
        #expect(await client.createdLabelNames() == ["Receipts", "Parent/Child"])
    }

    @Test("renameFolder renames the label and re-prefixes nested labels")
    func renamesFolderWithChildren() async throws {
        let client = MutationClient(messages: [])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        let renamed = try await backend.renameFolder(id: "label-parent", name: "Archive")
        #expect(renamed.name == "Archive")
        let patches = await client.recordedPatches()
        #expect(patches["label-parent"] == "Archive")
        #expect(patches["label-work"] == "Archive/Work")
        let folders = try await backend.folders()
        let work = try #require(folders.first { $0.id == "label-work" })
        #expect(work.name == "Work")
        #expect(work.parentID == "label-parent")
    }

    @Test("renameFolder keeps the nearest existing parent when an intermediate label is missing")
    func renamesFolderUnderNearestParent() async throws {
        let client = MutationClient(
            messages: [],
            extraLabels: [GmailLabel(id: "label-leaf", name: "Parent/Mid/Leaf", type: "user")]
        )
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        let before = try #require(try await backend.folders().first { $0.id == "label-leaf" })
        #expect(before.name == "Mid/Leaf")
        #expect(before.parentID == "label-parent")
        _ = try await backend.renameFolder(id: "label-leaf", name: "Renamed")
        #expect(await client.recordedPatches()["label-leaf"] == "Parent/Renamed")
    }

    @Test("renameFolder still re-prefixes the other nested labels when one child fails")
    func renameFolderContinuesPastChildFailure() async throws {
        let client = MutationClient(
            messages: [],
            extraLabels: [GmailLabel(id: "label-other", name: "Parent/Other", type: "user")]
        )
        await client.failPatches(ids: ["label-work"])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        await #expect(throws: GmailAPIError.self) { _ = try await backend.renameFolder(id: "label-parent", name: "Archive") }
        let patches = await client.recordedPatches()
        #expect(patches["label-parent"] == "Archive")
        #expect(patches["label-other"] == "Archive/Other")
    }

    @Test("createFolder nests only under user labels")
    func createFolderRejectsSystemParents() async throws {
        let client = MutationClient(messages: [])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        for parent in ["INBOX", "IMPORTANT", "ALL_MAIL", "missing-label"] {
            await #expect(throws: MailBackendError.self) { _ = try await backend.createFolder(name: "Child", parentID: parent) }
        }
        #expect(await client.createdLabelNames().isEmpty)
    }

    /// Gmail's own web client deletes nested labels with their parent, and Brev's
    /// confirmation promises "and all subfolders". Seen live on 2026-12-15: before
    /// this, the child survived as a stray "Parent/Child" label.
    @Test("deleteFolder deletes nested labels first, deepest first, then the label")
    func deletesFolderWithNestedLabels() async throws {
        let client = MutationClient(
            messages: [],
            extraLabels: [
                GmailLabel(id: "label-deep", name: "Parent/Work/Deep", type: "user"),
                GmailLabel(id: "label-sibling", name: "Parenthood", type: "user")
            ]
        )
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        try await backend.deleteFolder(id: "label-parent")
        #expect(await client.recordedDeletedLabels() == ["label-deep", "label-work", "label-parent"])
        let remaining = try await backend.folders().map(\.id)
        #expect(remaining.contains("label-sibling"))
        #expect(remaining.contains { ["label-parent", "label-work", "label-deep"].contains($0) } == false)
    }

    @Test("deleteFolder keeps the label when a nested label cannot be deleted")
    func deleteFolderStopsAtNestedFailure() async throws {
        let client = MutationClient(messages: [])
        await client.failDeletes(ids: ["label-work"])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        await #expect(throws: GmailAPIError.self) { try await backend.deleteFolder(id: "label-parent") }
        #expect(await client.recordedDeletedLabels().isEmpty)
        #expect(try await backend.folders().contains { $0.id == "label-parent" })
    }

    @Test("deleteFolder removes only that label and rejects system labels")
    func deletesFolderAndRejectsSystemLabels() async throws {
        let client = MutationClient(messages: [])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        try await backend.deleteFolder(id: "label-work")
        #expect(await client.recordedDeletedLabels() == ["label-work"])
        #expect(try await backend.folders().contains { $0.id == "label-work" } == false)
        await #expect(throws: MailBackendError.self) { try await backend.deleteFolder(id: "INBOX") }
        await #expect(throws: MailBackendError.self) { _ = try await backend.renameFolder(id: "INBOX", name: "X") }
        #expect(await client.recordedDeletedLabels() == ["label-work"])
    }

    @Test("flushFolder pages through Trash, batch-deletes in 1000-ID chunks and clears the store")
    func flushesTrash() async throws {
        let ids = (0 ..< 2300).map { String(format: "t%05d", $0) }
        let trashed = ids.map { GmailMessage(id: $0, threadID: $0, labelIDs: ["TRASH"], snippet: "") }
        let keeper = GmailMessage(id: "keep", threadID: "keep", labelIDs: ["INBOX"], snippet: "")
        let client = MutationClient(messages: trashed + [keeper])
        await client.setPageSize(1000)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog, messages: trashed + [keeper]
        ))
        let backend = GmailAPIBackend(
            account: Self.account, transport: client, store: store, client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await backend.connect()
        await backend.initialSyncSettled()
        let stream = backend.subscribeToChanges()
        let collector = Task { () -> [String] in
            var removed: [String] = []
            for await event in stream {
                if case .messagesRemoved(let folderID, let ids) = event, folderID == "TRASH" {
                    removed += ids
                    if removed.count == 2300 { break }
                }
            }
            return removed
        }
        try await backend.flushFolder(id: "TRASH")
        #expect(await collector.value.count == 2300)
        let requests = await client.recordedListRequests()
        #expect(requests.map(\.pageToken) == [nil, "1000", "2000"])
        #expect(requests.allSatisfy { $0.labelIDs == ["TRASH"] && $0.includeSpamTrash })
        #expect(await client.recordedBatchDeleteChunks().map(\.count) == [1000, 1000, 300])
        #expect(try await store.message(accountID: Self.account.id, messageID: "t00000") == nil)
        #expect(try await store.message(accountID: Self.account.id, messageID: "keep") != nil)
    }

    @Test("Empty Spam clears the sidebar count, including messages that were never cached")
    func flushRefreshesServerCounts() async throws {
        let cached = (0 ..< 3).map { GmailMessage(id: "s\($0)", threadID: "s\($0)", labelIDs: ["SPAM", "UNREAD"], snippet: "") }
        let uncached = (3 ..< 5).map { GmailMessage(id: "s\($0)", threadID: "s\($0)", labelIDs: ["SPAM"], snippet: "") }
        let client = MutationClient(messages: cached + uncached)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(
                accountID: Self.account.id, emailAddress: Self.account.emailAddress, lastFullSyncAt: Date()
            ),
            labels: client.labelCatalog.map {
                $0.id == "SPAM" ? GmailLabel(id: "SPAM", name: "Spam", type: "system", messagesTotal: 5, messagesUnread: 3) : $0
            },
            messages: cached
        ))
        let backend = GmailAPIBackend(
            account: Self.account, transport: client, store: store, client: client,
            grantedScopes: ["https://mail.google.com/"]
        )
        try await backend.connect()
        await backend.initialSyncSettled()
        try await backend.flushFolder(id: "SPAM")
        let spam = try #require(try await backend.folders().first { $0.id == "SPAM" })
        #expect(spam.totalCount == 0)
        #expect(spam.unreadCount == 0)
    }

    @Test("flushFolder rejects folders other than Trash and Spam")
    func flushRejectsOtherFolders() async throws {
        let client = MutationClient(messages: [Self.message(labels: ["INBOX"])])
        let backend = try await Self.backend(client: client, store: InMemoryGmailAccountStore())
        await #expect(throws: MailBackendError.self) { try await backend.flushFolder(id: "INBOX") }
        #expect(await client.recordedBatchDeleteChunks().isEmpty)
    }

    @Test("Gmail permanent delete purges indexed attachment text rows for the removed message")
    func permanentDeletePurgesIndexedAttachmentTextRows() async throws {
        let trashed = Self.message(labels: ["TRASH"])
        let client = MutationClient(messages: [trashed])
        let store = InMemoryGmailAccountStore()
        let index = StubLocalSearchIndex()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: client.labelCatalog,
            messages: [trashed]
        ))
        try await index.indexAttachmentText(
            accountID: Self.account.id,
            messageID: trashed.id,
            folderID: "INBOX",
            attachmentID: "att-nda",
            name: "NDA.pdf",
            text: "Confidential NDA terms"
        )
        let suite = "GmailDeletePurge-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = AttachmentIndexConsentStore(defaults: defaults, notificationCenter: NotificationCenter())
        consent.setEnabled(true, accountID: Self.account.id)

        let backend = GmailAPIBackend(
            account: Self.account,
            transport: client,
            store: store,
            client: client,
            grantedScopes: ["https://mail.google.com/"],
            localSearchIndex: index,
            attachmentIndexConsent: consent
        )
        try await backend.connect()
        #expect(await backend.indexedAttachmentTexts(for: trashed.id).count == 1)

        try await backend.delete(messageIDs: [trashed.id])

        #expect(await backend.indexedAttachmentTexts(for: trashed.id).isEmpty)
        #expect(await backend.indexedAttachmentMessageIDs().isEmpty)
    }
}

private actor MutationClient: GmailAPIClientProtocol, GmailAPITransporting {
    private var messages: [String: GmailMessage]
    let labelCatalog: [GmailLabel]
    let messageSnapshot: GmailMessage?
    private let shouldFailWrites: Bool
    private var readsRejected = false
    private var trashOperations = 0
    private var permanentDeletes = 0
    private var createdNames: [String] = []
    private var failedModifyID: String?
    private var modifiedIDs: [String] = []
    private var mutatedIDs: [String] = []
    private var listLabelIDs: [String?] = []
    private var listRequests: [ListRequest] = []
    private var batchDeleteChunks: [[String]] = []
    private var patchedNames: [String: String] = [:]
    private var deletedLabelIDs: [String] = []
    private var pageSize = 500

    func failNextModify(id: String) { failedModifyID = id; modifiedIDs = [] }
    func modifiedMessageIDs() -> [String] { modifiedIDs }
    func messageMutationTargets() -> [String] { mutatedIDs }
    func recordedListLabelIDs() -> [String?] { listLabelIDs }

    private var failingPatchIDs: Set<String> = []

    func failPatches(ids: Set<String>) { failingPatchIDs = ids }

    private var failingDeleteIDs: Set<String> = []

    func failDeletes(ids: Set<String>) { failingDeleteIDs = ids }

    init(messages: [GmailMessage], shouldFailWrites: Bool = false, extraLabels: [GmailLabel] = []) {
        labelCatalog = [
            GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
            GmailLabel(id: "SPAM", name: "Spam", type: "system"),
            GmailLabel(id: "TRASH", name: "Trash", type: "system"),
            GmailLabel(id: "IMPORTANT", name: "Important", type: "system"),
            GmailLabel(id: "label-parent", name: "Parent", type: "user"),
            GmailLabel(id: "label-work", name: "Parent/Work", type: "user", color: GmailLabelColor(backgroundColor: "#123456"))
        ] + extraLabels
        self.messages = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        messageSnapshot = messages.first
        self.shouldFailWrites = shouldFailWrites
    }

    func profile() async throws -> GmailProfile { GmailProfile(emailAddress: "user@example.work", historyID: "h1") }
    func getProfile() async throws -> GmailProfile { try await profile() }
    func listLabels() async throws -> [GmailLabel] { labelCatalog }
    func getLabel(id: String) async throws -> GmailLabel {
        let label = try #require(labelCatalog.first { $0.id == id })
        let matching = messages.values.filter { $0.labelIDs.contains(id) }
        return GmailLabel(
            id: label.id, name: label.name, type: label.type,
            messagesTotal: matching.count, messagesUnread: matching.filter { $0.labelIDs.contains("UNREAD") }.count
        )
    }

    func listMessages(maxResults: Int, pageToken: String?, labelIDs: [String], query: String?,
                      includeSpamTrash: Bool) async throws -> GmailMessagePage {
        listRequests.append(ListRequest(labelIDs: labelIDs, pageToken: pageToken, includeSpamTrash: includeSpamTrash))
        let ids = messages.values.filter { Set($0.labelIDs).isSuperset(of: labelIDs) }.map(\.id).sorted()
        // Two references per page so paging is exercised.
        let start = pageToken.flatMap(Int.init) ?? 0
        let slice = Array(ids.dropFirst(start).prefix(pageSize))
        let next = start + pageSize < ids.count ? String(start + pageSize) : nil
        return GmailMessagePage(messages: slice.map { GmailMessageReference(id: $0, threadID: $0) }, nextPageToken: next)
    }

    func batchDeleteMessages(messageIDs: [String]) async throws {
        if shouldFailWrites { throw GmailAPIError.httpFailure(statusCode: 500) }
        batchDeleteChunks.append(messageIDs)
        for id in messageIDs {
            messages.removeValue(forKey: id)
        }
    }

    struct ListRequest: Equatable {
        let labelIDs: [String]
        let pageToken: String?
        let includeSpamTrash: Bool
    }

    func setPageSize(_ size: Int) { pageSize = size }
    func recordedListRequests() -> [ListRequest] { listRequests }
    func recordedBatchDeleteChunks() -> [[String]] { batchDeleteChunks }
    func recordedPatches() -> [String: String] { patchedNames }
    func recordedDeletedLabels() -> [String] { deletedLabelIDs }
    func listMessages(labelID: String?, query: String?, pageToken: String?,
                      maxResults: Int) async throws -> GmailMessagePage {
        listLabelIDs.append(labelID)
        return GmailMessagePage()
    }

    func rejectReads() { readsRejected = true }

    func getMessage(id: String, format: GmailMessageFormat,
                    metadataHeaders: [String]) async throws -> GmailMessage {
        if readsRejected { throw URLError(.timedOut) }
        return try message(id: id)
    }

    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage { try message(id: messageID) }
    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment { GmailAttachment(
        id: attachmentID,
        data: ""
    ) }
    func listHistory(
        startHistoryID: String,
        maxResults: Int,
        pageToken: String?,
        labelID: String?,
        historyTypes: [GmailHistoryType]
    ) async throws -> GmailHistoryPage { GmailHistoryPage() }

    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }

    func modifyMessageLabels(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws -> GmailMessage {
        modifiedIDs.append(id)
        if failedModifyID == id {
            failedModifyID = nil
            throw GmailAPIError.invalidRequest
        }
        return try mutate(id: id, add: addLabelIDs, remove: removeLabelIDs)
    }

    func batchModifyMessageLabels(messageIDs: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        for id in messageIDs {
            _ = try mutate(id: id, add: addLabelIDs, remove: removeLabelIDs)
        }
    }

    func trashMessage(id: String) async throws -> GmailMessage { trashOperations += 1; return try mutate(
        id: id,
        add: ["TRASH"],
        remove: ["INBOX"]
    ) }
    func untrashMessage(id: String) async throws -> GmailMessage { try mutate(id: id, add: ["INBOX"], remove: ["TRASH"]) }
    func deleteMessage(id: String) async throws {
        if shouldFailWrites { throw GmailAPIError.httpFailure(statusCode: 500) }; permanentDeletes += 1; messages
            .removeValue(forKey: id)
    }

    func createLabel(_ label: GmailLabelWrite) async throws -> GmailLabel {
        if shouldFailWrites { throw GmailAPIError.httpFailure(statusCode: 500) }
        let created = GmailLabel(id: "label-created", name: label.name ?? "")
        createdNames.append(created.name)
        return created
    }

    func patchLabel(id: String, with label: GmailLabelWrite) async throws -> GmailLabel {
        if shouldFailWrites || failingPatchIDs.contains(id) { throw GmailAPIError.httpFailure(statusCode: 500) }
        let current = try #require(labelCatalog.first { $0.id == id })
        if let name = label.name { patchedNames[id] = name }
        return GmailLabel(
            id: id,
            name: label.name ?? current.name,
            type: current.type,
            labelListVisibility: label.labelListVisibility ?? current.labelListVisibility,
            messageListVisibility: label.messageListVisibility ?? current.messageListVisibility,
            color: label.color ?? current.color
        )
    }

    func deleteLabel(id: String) async throws {
        if shouldFailWrites || failingDeleteIDs.contains(id) { throw GmailAPIError.httpFailure(statusCode: 500) }
        deletedLabelIDs.append(id)
    }

    func message(id: String) throws -> GmailMessage { try #require(messages[id]) }
    func mutate(id: String, add: [String], remove: [String]) throws -> GmailMessage {
        mutatedIDs.append(id)
        if shouldFailWrites { throw GmailAPIError.httpFailure(statusCode: 500) }
        // Gmail answers 400 "Cannot both add and remove the same label".
        guard Set(add).isDisjoint(with: remove) else { throw GmailAPIError.httpFailure(statusCode: 400) }
        let current = try message(id: id)
        let labels = (Set(current.labelIDs).subtracting(remove).union(add)).sorted()
        let updated = GmailMessage(
            id: current.id,
            threadID: current.threadID,
            labelIDs: labels,
            snippet: current.snippet,
            historyID: current.historyID,
            internalDate: current.internalDate,
            sizeEstimate: current.sizeEstimate,
            payload: current.payload,
            raw: current.raw
        )
        messages[id] = updated
        return updated
    }

    func trashCount() -> Int { trashOperations }
    func deleteCount() -> Int { permanentDeletes }
    func createdLabelNames() -> [String] { createdNames }
}

actor CountingAcceleratedGmailStore: GmailReadCacheStore, GmailStoreAcceleratedRead {
    private let base: InMemoryGmailAccountStore
    private(set) var accountScanCount = 0
    private(set) var newestCachedMessagesCallCount = 0
    private(set) var cachedBodiesCallCount = 0
    private(set) var labelReadCount = 0
    private(set) var batchReadCount = 0
    private var failCachedBodies = false
    func setFailCachedBodies(_ fail: Bool) { failCachedBodies = fail }
    private var beforeNextDeltaHook: (@Sendable () async throws -> Void)?

    init(base: InMemoryGmailAccountStore) {
        self.base = base
    }

    func setBeforeNextDeltaHook(_ hook: (@Sendable () async throws -> Void)?) {
        beforeNextDeltaHook = hook
    }

    func removeAccount(accountID: String) async throws { try await base.removeAccount(accountID: accountID) }
    func accountState(accountID: String) async throws -> GmailAccountState? { try await base.accountState(accountID: accountID) }
    func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws { try await base.replaceSnapshot(snapshot) }
    func apply(_ delta: GmailStoreDelta) async throws { try await base.apply(delta) }
    func applyReturningVersionTransition(_ delta: GmailStoreDelta) async throws -> GmailStoreVersionTransition? {
        if let hook = beforeNextDeltaHook {
            beforeNextDeltaHook = nil
            try await hook()
        }
        return try await base.applyReturningVersionTransition(delta)
    }

    func messages(accountID: String) async throws -> [GmailMessage] {
        accountScanCount += 1
        return try await base.messages(accountID: accountID)
    }

    func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage] {
        try await base.cachedSearchPage(accountID: accountID, afterMessageID: afterMessageID, limit: limit)
    }

    func cachedConversationMessages(accountID: String, threadID: String, afterMessageID: String?,
                                    limit: Int) async throws -> [GmailMessage] {
        try await base.cachedConversationMessages(
            accountID: accountID,
            threadID: threadID,
            afterMessageID: afterMessageID,
            limit: limit
        )
    }

    func messages(accountID: String, labelID: String, offset: Int, limit: Int) async throws -> [GmailMessage] {
        try await base.messages(accountID: accountID, labelID: labelID, offset: offset, limit: limit)
    }

    func boundedMessages(accountID: String, labelID: String, since: Date?, limit: Int) async throws -> [GmailMessage] {
        try await base.boundedMessages(accountID: accountID, labelID: labelID, since: since, limit: limit)
    }

    func allMailMessages(accountID: String, since: Date?, limit: Int) async throws -> [GmailMessage] {
        try await base.allMailMessages(accountID: accountID, since: since, limit: limit)
    }

    func message(accountID: String, messageID: String) async throws -> GmailMessage? {
        try await base.message(accountID: accountID, messageID: messageID)
    }

    func labels(accountID: String) async throws -> [GmailLabel] {
        labelReadCount += 1
        return try await base.labels(accountID: accountID)
    }

    func labelCounts(accountID: String) async throws -> [String: GmailLabelCount] {
        try await base.labelCounts(accountID: accountID)
    }

    func messageLabelIDs(accountID: String, messageID: String) async throws -> [String] {
        try await base.messageLabelIDs(accountID: accountID, messageID: messageID)
    }

    func cachedBody(accountID: String, messageID: String) async throws -> MessageBody? {
        try await base.cachedBody(accountID: accountID, messageID: messageID)
    }

    func storeBody(_ body: MessageBody, accountID: String) async throws {
        try await base.storeBody(body, accountID: accountID)
    }

    func cachedRawSource(accountID: String, messageID: String) async throws -> String? {
        try await base.cachedRawSource(accountID: accountID, messageID: messageID)
    }

    func storeRawSource(_ source: String, accountID: String, messageID: String) async throws {
        try await base.storeRawSource(source, accountID: accountID, messageID: messageID)
    }

    func cachedRawMessageData(accountID: String, messageID: String) async throws -> Data? {
        try await base.cachedRawMessageData(accountID: accountID, messageID: messageID)
    }

    func storeRawMessageData(_ data: Data, accountID: String, messageID: String) async throws {
        try await base.storeRawMessageData(data, accountID: accountID, messageID: messageID)
    }

    func cachedAttachment(accountID: String, attachmentID: String) async throws -> Data? {
        try await base.cachedAttachment(accountID: accountID, attachmentID: attachmentID)
    }

    func storeAttachment(_ data: Data, accountID: String, attachmentID: String) async throws {
        try await base.storeAttachment(data, accountID: accountID, attachmentID: attachmentID)
    }

    func removeCachedContent(accountID: String, messageIDs: Set<String>) async throws {
        try await base.removeCachedContent(accountID: accountID, messageIDs: messageIDs)
    }

    func removeAllCachedContent(accountID: String) async throws {
        try await base.removeAllCachedContent(accountID: accountID)
    }

    func currentMutationVersion() async -> UInt64 {
        await base.currentMutationVersion()
    }

    func messages(accountID: String, messageIDs: [String]) async throws -> [String: GmailMessage] {
        batchReadCount += 1
        return try await base.messages(accountID: accountID, messageIDs: messageIDs)
    }

    func newestCachedMessages(accountID: String, limit: Int) async throws -> [GmailMessage] {
        newestCachedMessagesCallCount += 1
        return try await base.newestCachedMessages(accountID: accountID, limit: limit)
    }

    func cachedBodyMessageIDs(accountID: String) async throws -> Set<String> {
        try await base.cachedBodyMessageIDs(accountID: accountID)
    }

    func cachedBodies(accountID: String, messageIDs: [String]) async throws -> [String: MessageBody] {
        cachedBodiesCallCount += 1
        if failCachedBodies { throw CocoaError(.fileReadUnknown) }
        return try await base.cachedBodies(accountID: accountID, messageIDs: messageIDs)
    }

    func cachedMessagesOlderThan(
        accountID: String,
        headerDate: Date,
        messageID: String,
        limit: Int
    ) async throws -> [GmailMessage] {
        try await base.cachedMessagesOlderThan(
            accountID: accountID,
            headerDate: headerDate,
            messageID: messageID,
            limit: limit
        )
    }
}
