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

@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail sync reconciler")
struct GmailSyncReconcilerTests {
    @Test("default initial sync stays below Gmail's per-user minute quota")
    func defaultInitialSyncFitsQuota() {
        let configuration = GmailSyncConfiguration()
        let detailUnits = configuration.maxInitialMessages * 20
        let listPages = Int(ceil(Double(configuration.maxInitialMessages) / Double(configuration.pageSize)))
        let listUnits = listPages * 5
        let profileAndLabelsUnits = 2
        let relistUnits = GmailSyncReconciler.relistedLabelIDs.count * GmailSyncReconciler.maxLabelPages * 5

        #expect(configuration.maxConcurrentDetailFetches == 10)
        #expect(configuration.maxInitialMessages == 250)
        #expect(detailUnits + listUnits + profileAndLabelsUnits + relistUnits <= 6000)
    }

    @Test("full sync paginates references, deduplicates IDs, and commits cursor atomically")
    func fullSync() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            messagePages: [
                GmailMessagePage(
                    messages: [GmailMessageReference(id: "m1"), GmailMessageReference(id: "m2")],
                    nextPageToken: "next"
                ),
                GmailMessagePage(messages: [GmailMessageReference(id: "m2"), GmailMessageReference(id: "m3")])
            ],
            messages: [
                "m1": GmailMessage(id: "m1", threadID: "t1"),
                "m2": GmailMessage(id: "m2", threadID: "t2"),
                "m3": GmailMessage(id: "m3", threadID: "t3")
            ]
        )
        let store = InMemoryGmailAccountStore()
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")

        _ = try await reconciler.fullSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["m1", "m2", "m3"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "20")
        #expect(await client.maxConcurrentDetails() <= 50)
        #expect(await client.requestedMessageIDs().sorted() == ["m1", "m2", "m3"])
    }

    @Test("full sync hands every detail ID to the batch fetch and keeps 404 handling")
    func fullSyncUsesBatchFetch() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            messagePages: [GmailMessagePage(messages: [.init(id: "m1"), .init(id: "gone"), .init(id: "m3")])],
            messages: ["m1": GmailMessage(id: "m1"), "m3": GmailMessage(id: "m3")],
            detailErrors: ["gone": .httpFailure(statusCode: 404)]
        )
        let store = InMemoryGmailAccountStore()
        _ = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").fullSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["m1", "m3"])
        #expect(await client.batchCallIDs().count == 1)
        #expect(await client.batchCallIDs().first?.sorted() == ["gone", "m1", "m3"])
    }

    @Test("full sync stops enumerating when the initial cache limit is reached")
    func fullSyncInitialCacheLimit() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            messagePages: [
                GmailMessagePage(
                    messages: [
                        GmailMessageReference(id: "m1"),
                        GmailMessageReference(id: "m2"),
                        GmailMessageReference(id: "m3")
                    ],
                    nextPageToken: "next"
                ),
                GmailMessagePage(messages: [GmailMessageReference(id: "m4")])
            ]
        )
        let store = InMemoryGmailAccountStore()
        let reconciler = GmailSyncReconciler(
            client: client,
            store: store,
            accountID: "acct",
            configuration: GmailSyncConfiguration(
                maxConcurrentDetailFetches: 2,
                pageSize: 100,
                maxInitialMessages: 2
            )
        )

        _ = try await reconciler.fullSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["m1", "m2"])
        #expect(await client.listMessageRequestCount() == 1)
        #expect(await client.requestedMessageIDs().sorted() == ["m1", "m2"])
    }

    @Test("a bounded resync preserves older mail until Gmail confirms removal", arguments: [false, true])
    func boundedResync(sqlite: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store: any GmailReadCacheStore
        if sqlite {
            store = try SQLiteGmailAccountStore(databaseURL: url)
        } else {
            store = InMemoryGmailAccountStore()
        }
        let profile = GmailProfile(emailAddress: "user@example.com", historyID: "30")
        let fresh = GmailMessage(id: "new", labelIDs: ["INBOX"])
        let labels = [GmailLabel(id: "INBOX", name: "Inbox", type: "system")]
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct", state: GmailAccountState(accountID: "acct", emailAddress: profile.emailAddress, historyID: "1"),
            labels: labels + [GmailLabel(id: "gone", name: "Gone", type: "user")],
            messages: [GmailMessage(id: "old", labelIDs: ["INBOX", "gone"]), GmailMessage(id: "missing")]
        ))
        try await store.storeRawSource("Saved source", accountID: "acct", messageID: "old")
        try await store.storeRawSource("Removed source", accountID: "acct", messageID: "missing")
        let part = "gmail-attachment:missing:part-1"
        try await store.storeAttachment(Data([1, 2]), accountID: "acct", attachmentID: part)
        let client = FakeGmailClient(
            profile: profile, labels: labels,
            messagePages: [GmailMessagePage(messages: [.init(id: "new"), .init(id: "missing")], nextPageToken: "more")],
            messages: ["new": fresh], detailErrors: ["missing": .httpFailure(statusCode: 404)],
            labelMembers: ["INBOX": ["new", "old"]]
        )
        let reconciler = GmailSyncReconciler(
            client: client, store: store, accountID: "acct", configuration: GmailSyncConfiguration(maxInitialMessages: 2)
        )
        let outcome = try await reconciler.fullSyncWithCoverage()
        #expect(!outcome.complete)
        #expect(try await store.accountState(accountID: "acct") == outcome.state)
        #expect(outcome.state.historyID == "30")
        #expect(try await store.messages(accountID: "acct").map(\.id).sorted() == ["new", "old"])
        #expect(try await store.message(accountID: "acct", messageID: "old")?.labelIDs == ["INBOX"])
        #expect(try await store.cachedRawSource(accountID: "acct", messageID: "old") == "Saved source")
        #expect(try await store.cachedRawSource(accountID: "acct", messageID: "missing") == nil)
        #expect(try await store.cachedAttachment(accountID: "acct", attachmentID: part) == nil)
        #expect(await client.listMessageRequestCount() == 1)
        #expect(await client.relistedLabelIDs() == ["INBOX"])

        let complete = FakeGmailClient(profile: profile, labels: labels, messagePages: [
            GmailMessagePage(messages: [.init(id: "new")])
        ], messages: ["new": fresh])
        _ = try await GmailSyncReconciler(client: complete, store: store, accountID: "acct").fullSync()
        #expect(try await store.messages(accountID: "acct").map(\.id) == ["new"])
        #expect(try await store.cachedRawSource(accountID: "acct", messageID: "old") == nil)
    }

    @Test("full sync requests the metadata headers needed by cached headers")
    func fullSyncRequestsRequiredMetadataHeaders() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            messagePages: [GmailMessagePage(messages: [.init(id: "m1")])]
        )
        let store = InMemoryGmailAccountStore()
        _ = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").fullSync()

        #expect(await client.metadataHeaders() == GmailAPIClient.requiredMetadataHeaders)
    }

    @Test("full sync hydrates system label counts and no-op delta polls preserve cached counts")
    func syncHydratesAndPreservesSystemLabelCounts() async throws {
        let initialClient = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                GmailLabel(id: "DRAFT", name: "Draft", type: "system"),
                GmailLabel(id: "SENT", name: "Sent", type: "system"),
                GmailLabel(id: "label-work", name: "Work", type: "user")
            ],
            labelDetails: [
                "INBOX": GmailLabel(
                    id: "INBOX",
                    name: "Inbox",
                    type: "system",
                    messagesTotal: 140,
                    messagesUnread: 19
                ),
                "DRAFT": GmailLabel(
                    id: "DRAFT",
                    name: "Draft",
                    type: "system",
                    messagesTotal: 3,
                    messagesUnread: 0
                )
            ],
            messagePages: [GmailMessagePage(messages: [.init(id: "m1")])]
        )
        let store = InMemoryGmailAccountStore()
        _ = try await GmailSyncReconciler(client: initialClient, store: store, accountID: "acct").fullSync()

        let storedAfterFull = try await store.labels(accountID: "acct")
        let inboxAfterFull = try #require(storedAfterFull.first { $0.id == "INBOX" })
        #expect(inboxAfterFull.messagesUnread == 19)
        #expect(inboxAfterFull.messagesTotal == 140)
        #expect(storedAfterFull.first { $0.id == "DRAFT" }?.messagesTotal == 3)
        #expect(await Set(initialClient.requestedLabelIDs()) == ["INBOX", "DRAFT"])

        // A no-op delta poll must preserve hydrated counts without issuing extra labels.get calls.
        let noOpClient = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                GmailLabel(id: "DRAFT", name: "Draft", type: "system"),
                GmailLabel(id: "SENT", name: "Sent", type: "system"),
                GmailLabel(id: "label-work", name: "Work", type: "user")
            ],
            historyPages: [GmailHistoryPage(history: [], historyID: "20")]
        )
        _ = try await GmailSyncReconciler(client: noOpClient, store: store, accountID: "acct").deltaSync()

        let storedAfterNoOp = try await store.labels(accountID: "acct")
        #expect(storedAfterNoOp.first { $0.id == "INBOX" }?.messagesUnread == 19)
        #expect(storedAfterNoOp.first { $0.id == "INBOX" }?.messagesTotal == 140)
        #expect(await noOpClient.requestedLabelIDs().isEmpty)
    }

    @Test("delta sync applies chronological add/delete/label changes and is idempotent")
    func deltaSync() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            historyPages: [GmailHistoryPage(history: [
                GmailHistory(id: "21", messagesAdded: [.init(message: .init(id: "new"))]),
                GmailHistory(id: "22", labelsAdded: [.init(message: .init(id: "old"), labelIDs: ["STARRED"])]),
                GmailHistory(id: "23", messagesDeleted: [.init(message: .init(id: "gone"))])
            ], historyID: "23")],
            messages: [
                "new": GmailMessage(id: "new", labelIDs: ["INBOX"]),
                "old": GmailMessage(id: "old", labelIDs: ["STARRED"])
            ]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox"), GmailLabel(id: "STARRED", name: "Starred")],
            messages: [GmailMessage(id: "old"), GmailMessage(id: "gone")]
        ))
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")

        _ = try await reconciler.deltaSync()
        _ = try await reconciler.deltaSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["new", "old"])
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "old") == ["STARRED"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "23")
    }

    @Test("delta sync drops a changed message that no longer exists instead of failing")
    func deltaSyncToleratesMissingDetail() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            historyPages: [GmailHistoryPage(history: [
                GmailHistory(id: "21", messagesAdded: [.init(message: .init(id: "kept"))]),
                GmailHistory(id: "22", labelsAdded: [.init(message: .init(id: "gone"), labelIDs: ["STARRED"])])
            ], historyID: "22")],
            messages: ["kept": GmailMessage(id: "kept", labelIDs: ["INBOX"])],
            detailErrors: ["gone": .httpFailure(statusCode: 404)]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            messages: [GmailMessage(id: "gone", labelIDs: ["INBOX"])]
        ))
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")

        _ = try await reconciler.deltaSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["kept"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "22")
    }

    @Test("full sync skips a message reference that no longer exists instead of failing")
    func fullSyncToleratesMissingDetail() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            messagePages: [GmailMessagePage(messages: [.init(id: "m1"), .init(id: "m2")])],
            messages: ["m1": GmailMessage(id: "m1")],
            detailErrors: ["m2": .httpFailure(statusCode: 404)]
        )
        let store = InMemoryGmailAccountStore()

        _ = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").fullSync()

        #expect(try await store.messages(accountID: "acct").map(\.id) == ["m1"])
        #expect(try await store.accountState(accountID: "acct")?.historyID == "30")
    }

    @Test("delta sync refreshes the label catalog and removes stale label joins")
    func deltaSyncRefreshesLabels() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            historyPages: [GmailHistoryPage(historyID: "21")]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox"), GmailLabel(id: "old", name: "Old")],
            messages: [GmailMessage(id: "m1", labelIDs: ["old"])]
        ))

        _ = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").deltaSync()

        #expect(try await store.labels(accountID: "acct").map(\.id) == ["INBOX"])
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "m1").isEmpty)
    }

    @Test("history 404 preserves cursor and requests a full sync")
    func expiredHistory() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            historyError: .httpFailure(statusCode: 404)
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [],
            messages: []
        ))
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")

        do {
            _ = try await reconciler.deltaSync()
            Issue.record("Expected a full-sync-required error")
        } catch let error as GmailSyncError {
            #expect(error == .fullSyncRequired(historyID: "20"))
        }
        #expect(try await store.accountState(accountID: "acct")?.historyID == "20")
    }

    @Test("history pagination rejects repeated cursors without committing")
    func repeatedHistoryCursor() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            historyPages: [GmailHistoryPage(nextPageToken: "same")]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [],
            messages: []
        ))

        do {
            _ = try await GmailSyncReconciler(
                client: client,
                store: store,
                accountID: "acct",
                configuration: GmailSyncConfiguration(maxHistoryPages: 3)
            ).deltaSync()
            Issue.record("Expected repeated cursor rejection")
        } catch let error as GmailSyncError {
            guard case .repeatedHistoryPageToken("same") = error else {
                Issue.record("Unexpected sync error: \(error)")
                return
            }
        }
        #expect(try await store.accountState(accountID: "acct")?.historyID == "20")
    }

    @Test("history pagination is bounded before commit")
    func historyPageLimit() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            historyPages: [GmailHistoryPage(nextPageToken: "next")]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "20"),
            labels: [],
            messages: []
        ))

        do {
            _ = try await GmailSyncReconciler(
                client: client,
                store: store,
                accountID: "acct",
                configuration: GmailSyncConfiguration(maxHistoryPages: 1)
            ).deltaSync()
            Issue.record("Expected history page limit")
        } catch let error as GmailSyncError {
            guard case .historyPaginationLimitExceeded(limit: 1) = error else {
                Issue.record("Unexpected sync error: \(error)")
                return
            }
        }
        #expect(try await store.accountState(accountID: "acct")?.historyID == "20")
    }

    @Test("starting over corrects the labels of older cached mail", arguments: [false, true])
    func boundedResyncCorrectsOlderLabels(sqlite: Bool) async throws {
        let store = try Self.store(sqlite: sqlite)
        try await store.replaceSnapshot(Self.snapshot(messages: [
            GmailMessage(id: "archived", labelIDs: ["INBOX", "work"], snippet: "Kept text"),
            GmailMessage(id: "read", labelIDs: ["INBOX", "UNREAD"]),
            GmailMessage(id: "restored", labelIDs: ["work"]),
            GmailMessage(id: "trashed", labelIDs: ["INBOX", "STARRED"]),
            GmailMessage(id: "same", labelIDs: ["INBOX", "UNREAD", "work"])
        ]))
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"), labels: Self.systemLabels,
            messagePages: [GmailMessagePage(messages: [.init(id: "new")], nextPageToken: "more")],
            messages: ["new": GmailMessage(id: "new", labelIDs: ["INBOX", "UNREAD"])],
            labelMembers: ["INBOX": ["new", "read", "restored", "same"], "UNREAD": ["new", "same"], "TRASH": ["trashed"]]
        )
        _ = try await GmailSyncReconciler(
            client: client, store: store, accountID: "acct", configuration: GmailSyncConfiguration(maxInitialMessages: 1)
        ).fullSync()

        let messages = try await store.messages(accountID: "acct")
        let labels = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, Set($0.labelIDs)) })
        #expect(labels == [
            "new": ["INBOX", "UNREAD"], "archived": ["work"], "read": ["INBOX"], "restored": ["INBOX", "work"],
            "trashed": ["TRASH"], "same": ["INBOX", "UNREAD", "work"]
        ])
        #expect(try await store.message(accountID: "acct", messageID: "archived")?.snippet == "Kept text")
        // Lists of IDs are enough. Only the newest mail is fetched.
        #expect(await client.requestedMessageIDs() == ["new"])
    }

    @Test("older mail loses a label that was deleted in Gmail", arguments: [false, true], [false, true])
    func correctedMailDropsDeletedLabel(sqlite: Bool, startOver: Bool) async throws {
        let store = try Self.store(sqlite: sqlite)
        try await store.replaceSnapshot(Self.snapshot(
            messages: [GmailMessage(id: "archived", labelIDs: ["INBOX", "gone", "work"])],
            extraLabels: [GmailLabel(id: "gone", name: "Gone", type: "user")]
        ))
        let inbox = GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 0, messagesUnread: 0)
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"),
            labels: Self.systemLabels, labelDetails: ["INBOX": inbox],
            messagePages: [GmailMessagePage(messages: [.init(id: "new")], nextPageToken: "more")],
            historyPages: [GmailHistoryPage(historyID: "30")]
        )
        let reconciler = GmailSyncReconciler(
            client: client, store: store, accountID: "acct", configuration: GmailSyncConfiguration(maxInitialMessages: 1)
        )
        let state = startOver ? try await reconciler.fullSync() : try await reconciler.deltaSync()
        #expect(state.historyID == "30")
        #expect(try await store.message(accountID: "acct", messageID: "archived")?.labelIDs == ["work"])
        #expect(try await store.messageLabelIDs(accountID: "acct", messageID: "archived") == ["work"])
    }

    @Test("a label with more mail than Brev lists only gains members")
    func boundedResyncKeepsLabelsOfAnUnfinishedList() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            GmailMessage(id: "listed", labelIDs: []), GmailMessage(id: "beyond", labelIDs: ["INBOX"])
        ]))
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"), labels: Self.systemLabels,
            messagePages: [GmailMessagePage(messages: [.init(id: "new")], nextPageToken: "more")],
            labelMembers: ["INBOX": ["listed"]], endlessLabels: ["INBOX"]
        )
        _ = try await GmailSyncReconciler(
            client: client, store: store, accountID: "acct", configuration: GmailSyncConfiguration(maxInitialMessages: 1)
        ).fullSync()
        #expect(try await store.message(accountID: "acct", messageID: "listed")?.labelIDs == ["INBOX"])
        #expect(try await store.message(accountID: "acct", messageID: "beyond")?.labelIDs == ["INBOX"])
        #expect(await client.relistedLabelIDs().filter { $0 == "INBOX" }.count == GmailSyncReconciler.maxLabelPages)
    }

    @Test("a failed list keeps the old position, so the next sync starts over again")
    func boundedResyncIsAtomic() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [GmailMessage(id: "old", labelIDs: ["INBOX"])]))
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "30"), labels: Self.systemLabels,
            messagePages: [GmailMessagePage(messages: [.init(id: "new")], nextPageToken: "more")],
            labelListError: .httpFailure(statusCode: 503)
        )
        await #expect(throws: GmailSyncError.self) {
            _ = try await GmailSyncReconciler(
                client: client, store: store, accountID: "acct", configuration: GmailSyncConfiguration(maxInitialMessages: 1)
            ).fullSync()
        }
        #expect(try await store.accountState(accountID: "acct")?.historyID == "20")
        #expect(try await store.messages(accountID: "acct").map(\.id) == ["old"])
    }

    @Test("a quiet sync repairs an inbox that holds more mail than Gmail has there, once", arguments: [false, true])
    func quietSyncRepairsInbox(sqlite: Bool) async throws {
        let store = try Self.store(sqlite: sqlite)
        try await store.replaceSnapshot(Self.snapshot(messages: [
            GmailMessage(id: "archived", labelIDs: ["INBOX"]), GmailMessage(id: "kept", labelIDs: ["INBOX"])
        ]))
        // A count that stays too low must not repeat the repair.
        let inbox = GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 0, messagesUnread: 0)
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: Self.systemLabels, labelDetails: ["INBOX": inbox], historyPages: [GmailHistoryPage(historyID: "20")],
            labelMembers: ["INBOX": ["kept"]]
        )
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")
        var committed: [String]?
        _ = try await reconciler.deltaSyncWithProvenance { committed = $0 }
        #expect(committed == ["archived"])
        #expect(try await store.message(accountID: "acct", messageID: "archived")?.labelIDs == [])
        #expect(try await store.message(accountID: "acct", messageID: "kept")?.labelIDs == ["INBOX"])

        let lists = await client.relistedLabelIDs().count
        _ = try await reconciler.deltaSync()
        #expect(await client.relistedLabelIDs().count == lists)
    }

    @Test("a quiet sync succeeds when the inbox can't be repaired")
    func quietSyncSurvivesFailedRepair() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [GmailMessage(id: "old", labelIDs: ["INBOX"])]))
        let inbox = GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 0, messagesUnread: 0)
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: Self.systemLabels, labelDetails: ["INBOX": inbox], historyPages: [GmailHistoryPage(historyID: "21")],
            labelListError: .httpFailure(statusCode: 503)
        )
        let state = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").deltaSync()
        #expect(state.historyID == "21")
        #expect(try await store.message(accountID: "acct", messageID: "old")?.labelIDs == ["INBOX"])
    }

    @Test("a quiet sync lists nothing when the inbox can be right")
    func quietSyncLeavesInboxAlone() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [GmailMessage(id: "one", labelIDs: ["INBOX"])]))
        let inbox = GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 1, messagesUnread: 0)
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            labels: Self.systemLabels, labelDetails: ["INBOX": inbox], historyPages: [GmailHistoryPage(historyID: "20")]
        )
        _ = try await GmailSyncReconciler(client: client, store: store, accountID: "acct").deltaSync()
        #expect(await client.relistedLabelIDs().isEmpty)
    }

    private static let systemLabels = ["INBOX", "UNREAD", "STARRED", "SPAM", "TRASH"].map {
        GmailLabel(id: $0, name: $0, type: "system")
    } + [GmailLabel(id: "work", name: "Work", type: "user")]

    private static func snapshot(messages: [GmailMessage], extraLabels: [GmailLabel] = []) -> GmailAccountSnapshot {
        GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(
                accountID: "acct", emailAddress: "user@example.com", historyID: "20",
                metadataHeadersVersion: GmailAPIClient.metadataHeadersVersion
            ),
            labels: systemLabels + extraLabels,
            messages: messages
        )
    }

    private static func store(sqlite: Bool) throws -> any GmailReadCacheStore {
        guard sqlite else { return InMemoryGmailAccountStore() }
        return try SQLiteGmailAccountStore(
            databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
    }

    @Test("cancellation stops a full sync before replacing the snapshot")
    func cancellation() async throws {
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "20"),
            messagePages: [GmailMessagePage(messages: [.init(id: "m1")])],
            messages: ["m1": GmailMessage(id: "m1")]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(accountID: "acct", emailAddress: "user@example.com", historyID: "10"),
            labels: [],
            messages: [GmailMessage(id: "old")]
        ))
        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")
        let task = Task { try await reconciler.fullSync() }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
        #expect(try await store.accountState(accountID: "acct")?.historyID == "10")
        #expect(try await store.messages(accountID: "acct").map(\.id) == ["old"])
    }

    @Test("delta sync backfills older cached messages once when metadataHeadersVersion upgrades")
    func metadataHeadersVersionBackfillsOlderCachedRowsOnce() async throws {
        let oldMessage = GmailMessage(
            id: "m-old",
            threadID: "t1",
            labelIDs: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "multipart/mixed",
                headers: [GmailMessageHeader(name: "From", value: "news@example.org")],
                parts: [
                    GmailMessagePart(
                        partID: "1",
                        mimeType: "application/pdf",
                        filename: "invoice.pdf",
                        body: GmailMessageBody(size: 1024, attachmentID: "att-1")
                    ),
                ]
            )
        )
        let refreshedMessage = GmailMessage(
            id: "m-old",
            threadID: "t1",
            labelIDs: ["INBOX"],
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "news@example.org"),
                GmailMessageHeader(name: "List-Unsubscribe", value: "<https://example.org/unsub>"),
            ])
        )
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "25"),
            historyPages: [GmailHistoryPage(history: [], historyID: "25")],
            messages: ["m-old": refreshedMessage]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(
                accountID: "acct",
                emailAddress: "user@example.com",
                historyID: "20",
                metadataHeadersVersion: 0
            ),
            labels: [],
            messages: [oldMessage]
        ))

        let reconciler = GmailSyncReconciler(client: client, store: store, accountID: "acct")
        let updated = try await reconciler.deltaSync()
        #expect(updated.metadataHeadersVersion == GmailAPIClient.metadataHeadersVersion)
        #expect(await client.requestedMessageIDs() == ["m-old"])
        let stored = try await store.message(accountID: "acct", messageID: "m-old")
        #expect(stored?.payload?.headers.contains { $0.name == "List-Unsubscribe" } == true)
        #expect(stored?.payload?.parts.first?.filename == "invoice.pdf")

        // A second delta sync does not re-fetch already-backfilled rows.
        let secondClient = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "26"),
            historyPages: [GmailHistoryPage(history: [], historyID: "26")],
            messages: ["m-old": refreshedMessage]
        )
        let secondReconciler = GmailSyncReconciler(client: secondClient, store: store, accountID: "acct")
        _ = try await secondReconciler.deltaSync()
        #expect(await secondClient.requestedMessageIDs().isEmpty)
    }

    @Test("messages that lost their sender and subject get them back over several passes")
    func repairsMessagesWithoutHeaders() async throws {
        func message(_ id: String, subject: String?) -> GmailMessage {
            GmailMessage(id: id, threadID: id, labelIDs: ["INBOX"], payload: subject.map {
                GmailMessagePart(headers: [GmailMessageHeader(name: "Subject", value: $0)])
            })
        }
        let ids = ["m1", "m2", "m3"]
        let client = FakeGmailClient(
            profile: GmailProfile(emailAddress: "user@example.com", historyID: "25"),
            historyPages: [GmailHistoryPage(history: [], historyID: "25")],
            messages: Dictionary(uniqueKeysWithValues: ids.map { ($0, message($0, subject: "Subject \($0)")) })
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: "acct",
            state: GmailAccountState(
                accountID: "acct", emailAddress: "user@example.com", historyID: "20", metadataHeadersVersion: 1
            ),
            labels: [],
            messages: [message("whole", subject: "Untouched")] + ids.map { message($0, subject: nil) }
        ))
        let reconciler = GmailSyncReconciler(
            client: client, store: store, accountID: "acct", configuration: .init(maxInitialMessages: 2)
        )

        #expect(try await reconciler.deltaSync().metadataHeadersVersion == 1)
        #expect(try await reconciler.deltaSync().metadataHeadersVersion == GmailAPIClient.metadataHeadersVersion)
        #expect(await client.requestedMessageIDs().sorted() == ids)
        for id in ids {
            let headers = try await store.message(accountID: "acct", messageID: id)?.payload?.headers
            #expect(headers?.first?.value == "Subject \(id)")
        }
    }
}

private final class FakeGmailClient: GmailAPIClientProtocol, @unchecked Sendable {
    let profileValue: GmailProfile
    let labelsValue: [GmailLabel]
    let labelDetailsValue: [String: GmailLabel]
    let messagePagesValue: [GmailMessagePage]
    let historyPagesValue: [GmailHistoryPage]
    let messagesValue: [String: GmailMessage]
    let historyError: GmailAPIError?
    let detailErrors: [String: GmailAPIError]
    let labelMembers: [String: [String]]
    let endlessLabels: Set<String>
    let labelListError: GmailAPIError?
    private var relistedLabels: [String] = []
    private let lock = NSLock()
    private var ids: [String] = []
    private var requestedLabels: [String] = []
    private var active = 0
    private var maximum = 0
    private var listMessageRequests = 0
    private var metadataHeaderValues: [[String]] = []
    private var batchCalls: [[String]] = []

    init(
        profile: GmailProfile,
        labels: [GmailLabel] = [],
        labelDetails: [String: GmailLabel] = [:],
        messagePages: [GmailMessagePage] = [GmailMessagePage()],
        historyPages: [GmailHistoryPage] = [GmailHistoryPage()],
        messages: [String: GmailMessage] = [:],
        historyError: GmailAPIError? = nil,
        detailErrors: [String: GmailAPIError] = [:],
        labelMembers: [String: [String]] = [:],
        endlessLabels: Set<String> = [],
        labelListError: GmailAPIError? = nil
    ) {
        profileValue = profile
        labelsValue = labels
        labelDetailsValue = labelDetails
        messagePagesValue = messagePages
        historyPagesValue = historyPages
        messagesValue = messages
        self.historyError = historyError
        self.detailErrors = detailErrors
        self.labelMembers = labelMembers
        self.endlessLabels = endlessLabels
        self.labelListError = labelListError
    }

    func getProfile() async throws -> GmailProfile { profileValue }
    func listLabels() async throws -> [GmailLabel] { labelsValue }
    func getLabel(id: String) async throws -> GmailLabel {
        lock.withLock { requestedLabels.append(id) }
        if let detail = labelDetailsValue[id] { return detail }
        return labelsValue.first { $0.id == id }!
    }

    func listMessages(maxResults: Int, pageToken: String?, labelIDs: [String], query: String?,
                      includeSpamTrash: Bool) async throws -> GmailMessagePage {
        if let label = labelIDs.first {
            let calls = lock.withLock {
                relistedLabels.append(label)
                return relistedLabels.count
            }
            if let labelListError { throw labelListError }
            return GmailMessagePage(
                messages: (labelMembers[label] ?? []).map { GmailMessageReference(id: $0) },
                nextPageToken: endlessLabels.contains(label) ? "page-\(calls)" : nil
            )
        }
        lock.withLock { listMessageRequests += 1 }
        let index = pageToken == nil ? 0 : 1
        return messagePagesValue[min(index, messagePagesValue.count - 1)]
    }

    func getMessage(id: String, format: GmailMessageFormat, metadataHeaders: [String]) async throws -> GmailMessage {
        if let error = detailErrors[id] { throw error }
        lock.withLock { metadataHeaderValues.append(metadataHeaders) }
        recordStart(id)
        defer { recordEnd() }
        return messagesValue[id] ?? GmailMessage(id: id)
    }

    func getMessages(
        ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        lock.withLock { batchCalls.append(ids) }
        return try await gmailFetchIndividually(ids: ids, maxConcurrent: maxConcurrentRequests) { id in
            try await self.getMessage(id: id, format: format, metadataHeaders: metadataHeaders)
        }
    }

    func batchCallIDs() async -> [[String]] { lock.withLock { batchCalls } }

    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment { .init(
        id: attachmentID,
        messageID: messageID
    ) }
    func listHistory(
        startHistoryID: String,
        maxResults: Int,
        pageToken: String?,
        labelID: String?,
        historyTypes: [GmailHistoryType]
    ) async throws -> GmailHistoryPage {
        if let historyError { throw historyError }
        return historyPagesValue[0]
    }

    func requestedMessageIDs() async -> [String] { lock.withLock { ids } }
    func requestedLabelIDs() async -> [String] { lock.withLock { requestedLabels } }
    func maxConcurrentDetails() async -> Int { lock.withLock { maximum } }
    func listMessageRequestCount() async -> Int { lock.withLock { listMessageRequests } }
    func relistedLabelIDs() async -> [String] { lock.withLock { relistedLabels } }
    func metadataHeaders() async -> [String] { lock.withLock { metadataHeaderValues.last ?? [] } }

    private func recordStart(_ id: String) {
        lock.withLock {
            active += 1
            maximum = max(maximum, active)
            ids.append(id)
        }
    }

    private func recordEnd() {
        lock.withLock { active -= 1 }
    }
}
