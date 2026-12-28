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

@Suite("Gmail sync network volume reduction", .serialized)
struct GmailSyncNetworkVolumeTests {
    private actor CountingSyncClient: GmailAPIClientProtocol {
        var profile = GmailProfile(emailAddress: "user@example.org", historyID: "100")
        var labels: [GmailLabel] = [
            GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
            GmailLabel(id: "UNREAD", name: "Unread", type: "system"),
            GmailLabel(id: "DRAFT", name: "Draft", type: "system"),
            GmailLabel(id: "SPAM", name: "Spam", type: "system"),
            GmailLabel(id: "STARRED", name: "Starred", type: "system"),
            GmailLabel(id: "SENT", name: "Sent", type: "system"),
            GmailLabel(id: "Label_Work", name: "Work", type: "user")
        ]
        var labelDetails: [String: GmailLabel] = [
            "INBOX": GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesTotal: 50, messagesUnread: 3),
            "DRAFT": GmailLabel(id: "DRAFT", name: "Draft", type: "system", messagesTotal: 1, messagesUnread: 0),
            "SPAM": GmailLabel(id: "SPAM", name: "Spam", type: "system", messagesTotal: 0, messagesUnread: 0),
            "STARRED": GmailLabel(id: "STARRED", name: "Starred", type: "system", messagesTotal: 4, messagesUnread: 0)
        ]
        var messagePages: [GmailMessagePage] = [GmailMessagePage(messages: [.init(id: "m-init")])]
        var messages: [String: GmailMessage] = [
            "m-init": GmailMessage(id: "m-init", threadID: "t-init", labelIDs: ["INBOX", "UNREAD"])
        ]
        var nextHistoryPage = GmailHistoryPage(history: [], historyID: "100")

        private(set) var listLabelsCount = 0
        private(set) var getLabelIDs: [String] = []
        private(set) var listHistoryCount = 0
        private(set) var batchFetchCount = 0

        func setNextHistory(_ page: GmailHistoryPage) {
            nextHistoryPage = page
        }

        func setMessage(_ message: GmailMessage) {
            messages[message.id] = message
        }

        func setLabelDetail(_ label: GmailLabel) {
            labelDetails[label.id] = label
        }

        func addLabel(_ label: GmailLabel) {
            labels.append(label)
        }

        func resetCounts() {
            listLabelsCount = 0
            getLabelIDs.removeAll()
            listHistoryCount = 0
            batchFetchCount = 0
        }

        func totalRequests() -> Int {
            listLabelsCount + getLabelIDs.count + listHistoryCount + batchFetchCount
        }

        func getProfile() async throws -> GmailProfile { profile }

        func listLabels() async throws -> [GmailLabel] {
            listLabelsCount += 1
            return labels
        }

        func getLabel(id: String) async throws -> GmailLabel {
            getLabelIDs.append(id)
            return labelDetails[id] ?? GmailLabel(id: id, name: id, type: "system", messagesTotal: 0, messagesUnread: 0)
        }

        func listMessages(
            maxResults _: Int,
            pageToken _: String?,
            labelIDs _: [String],
            query _: String?,
            includeSpamTrash _: Bool
        ) async throws -> GmailMessagePage {
            messagePages[0]
        }

        func getMessage(id: String, format _: GmailMessageFormat, metadataHeaders _: [String]) async throws -> GmailMessage {
            messages[id] ?? GmailMessage(id: id)
        }

        func getMessages(
            ids: [String],
            format _: GmailMessageFormat,
            metadataHeaders _: [String],
            maxConcurrentRequests _: Int
        ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
            batchFetchCount += 1
            var result: [String: Result<GmailMessage, GmailAPIError>] = [:]
            for id in ids {
                result[id] = .success(messages[id] ?? GmailMessage(id: id))
            }
            return result
        }

        func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
            GmailAttachment(id: attachmentID, messageID: messageID)
        }

        func listHistory(
            startHistoryID _: String,
            maxResults _: Int,
            pageToken _: String?,
            labelID _: String?,
            historyTypes _: [GmailHistoryType]
        ) async throws -> GmailHistoryPage {
            listHistoryCount += 1
            return nextHistoryPage
        }
    }

    private final class MutableClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date

        init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
            current = start
        }

        func now() -> Date { lock.withLock { current } }

        func advance(by seconds: TimeInterval) {
            lock.withLock { current = current.addingTimeInterval(seconds) }
        }
    }

    @Test("quiet polls skip labels.list within cooldown and refresh once cooldown expires or an unknown label arrives")
    func quietPollCooldownAndUnknownLabelRefresh() async throws {
        let client = CountingSyncClient()
        let store = InMemoryGmailAccountStore()
        let clock = MutableClock()
        let reconciler = GmailSyncReconciler(
            client: client,
            store: store,
            accountID: "acct",
            configuration: GmailSyncConfiguration(labelListRefreshInterval: 300),
            now: { clock.now() }
        )

        _ = try await reconciler.fullSync()
        await client.resetCounts()

        // 5 quiet polls 20s apart: 0 labels.list calls, 0 labels.get calls.
        for _ in 0 ..< 5 {
            clock.advance(by: 20)
            _ = try await reconciler.deltaSync()
        }
        #expect(await client.listLabelsCount == 0)
        #expect(await client.getLabelIDs.isEmpty)

        // Advancing past 300s triggers exactly 1 labels.list refresh.
        clock.advance(by: 220)
        _ = try await reconciler.deltaSync()
        #expect(await client.listLabelsCount == 1)
        #expect(await client.getLabelIDs.isEmpty)

        // An event referencing a newly created user label triggers labels.list immediately even inside cooldown.
        clock.advance(by: 20)
        await client.addLabel(GmailLabel(id: "Label_New", name: "New", type: "user"))
        await client.setMessage(GmailMessage(id: "m-new", threadID: "t-new", labelIDs: ["INBOX", "Label_New"]))
        await client.setNextHistory(GmailHistoryPage(
            history: [GmailHistory(id: "101", messagesAdded: [.init(message: .init(id: "m-new"))])],
            historyID: "101"
        ))
        _ = try await reconciler.deltaSync()
        #expect(await client.listLabelsCount == 2)
        #expect(try await store.labels(accountID: "acct").contains { $0.id == "Label_New" })
    }

    @Test(
        "delta hydration fetches labels.get only for affected system labels (4->1 on INBOX, 4->0 on SENT, fallback on unknown delete)"
    )
    func scopedSystemLabelHydration() async throws {
        let client = CountingSyncClient()
        let store = InMemoryGmailAccountStore()
        let clock = MutableClock()
        let reconciler = GmailSyncReconciler(
            client: client,
            store: store,
            accountID: "acct",
            configuration: GmailSyncConfiguration(labelListRefreshInterval: 300),
            now: { clock.now() }
        )

        _ = try await reconciler.fullSync()
        await client.resetCounts()

        // 1. INBOX arrival -> hydrates ONLY INBOX (1 instead of 4) and updates unread count immediately.
        clock.advance(by: 20)
        await client.setMessage(GmailMessage(id: "m-inbox", threadID: "t-2", labelIDs: ["INBOX", "UNREAD"]))
        await client.setLabelDetail(GmailLabel(
            id: "INBOX", name: "Inbox", type: "system", messagesTotal: 51, messagesUnread: 4
        ))
        await client.setNextHistory(GmailHistoryPage(
            history: [GmailHistory(id: "101", messagesAdded: [.init(message: .init(id: "m-inbox"))])],
            historyID: "101"
        ))
        _ = try await reconciler.deltaSync()
        #expect(await client.getLabelIDs == ["INBOX"])
        #expect(try await store.labels(accountID: "acct").first { $0.id == "INBOX" }?.messagesUnread == 4)

        // 2. SENT/custom-label message -> hydrates 0 system labels (4 -> 0).
        await client.resetCounts()
        clock.advance(by: 20)
        await client.setMessage(GmailMessage(id: "m-sent", threadID: "t-3", labelIDs: ["SENT", "Label_Work"]))
        await client.setNextHistory(GmailHistoryPage(
            history: [GmailHistory(id: "102", messagesAdded: [.init(message: .init(id: "m-sent"))])],
            historyID: "102"
        ))
        _ = try await reconciler.deltaSync()
        #expect(await client.getLabelIDs.isEmpty)

        // 3. Marking cached INBOX message read (labelsRemoved: ["UNREAD"]) -> hydrates ONLY INBOX.
        await client.resetCounts()
        clock.advance(by: 20)
        await client.setMessage(GmailMessage(id: "m-inbox", threadID: "t-2", labelIDs: ["INBOX"]))
        await client.setLabelDetail(GmailLabel(
            id: "INBOX", name: "Inbox", type: "system", messagesTotal: 51, messagesUnread: 3
        ))
        await client.setNextHistory(GmailHistoryPage(
            history: [GmailHistory(
                id: "103",
                labelsRemoved: [.init(message: .init(id: "m-inbox"), labelIDs: ["UNREAD"])]
            )],
            historyID: "103"
        ))
        _ = try await reconciler.deltaSync()
        #expect(await client.getLabelIDs == ["INBOX"])
        #expect(try await store.labels(accountID: "acct").first { $0.id == "INBOX" }?.messagesUnread == 3)

        // 4. Deleting an uncached message conservatively falls back to hydrating all 4 system labels.
        await client.resetCounts()
        clock.advance(by: 20)
        await client.setNextHistory(GmailHistoryPage(
            history: [GmailHistory(id: "104", messagesDeleted: [.init(message: .init(id: "m-never-cached"))])],
            historyID: "104"
        ))
        _ = try await reconciler.deltaSync()
        #expect(await Set(client.getLabelIDs) == ["INBOX", "DRAFT", "SPAM", "STARRED"])
    }

    @Test("7-minute session simulation measures deterministic HTTP request reduction vs per-poll baseline")
    func sevenMinuteSessionRequestVolumeBenchmark() async throws {
        // Simulates 21 20-second polls over 7 minutes: 16 quiet polls + 5 active INBOX polls.
        let totalPolls = 21
        let activePollIndices: Set<Int> = [2, 6, 10, 14, 18]

        // Baseline (pre-change): every poll calls listLabels (21) and every active poll hydrates all 4 labels (20).
        let baselineHistory = totalPolls
        let baselineListLabels = totalPolls
        let baselineGetLabels = activePollIndices.count * 4
        let baselineBatchGets = activePollIndices.count
        let baselineTotal = baselineHistory + baselineListLabels + baselineGetLabels + baselineBatchGets

        let client = CountingSyncClient()
        let store = InMemoryGmailAccountStore()
        let clock = MutableClock()
        let reconciler = GmailSyncReconciler(
            client: client,
            store: store,
            accountID: "acct",
            configuration: GmailSyncConfiguration(labelListRefreshInterval: 300),
            now: { clock.now() }
        )
        _ = try await reconciler.fullSync()
        await client.resetCounts()

        var historyCursor = 100
        for poll in 1 ... totalPolls {
            clock.advance(by: 20)
            if activePollIndices.contains(poll) {
                historyCursor += 1
                let msgID = "m-poll-\(poll)"
                await client.setMessage(GmailMessage(id: msgID, threadID: "t-\(poll)", labelIDs: ["INBOX", "UNREAD"]))
                await client.setNextHistory(GmailHistoryPage(
                    history: [GmailHistory(id: "\(historyCursor)", messagesAdded: [.init(message: .init(id: msgID))])],
                    historyID: "\(historyCursor)"
                ))
            } else {
                await client.setNextHistory(GmailHistoryPage(history: [], historyID: "\(historyCursor)"))
            }
            _ = try await reconciler.deltaSync()
        }

        let afterListLabels = await client.listLabelsCount
        let afterGetLabels = await client.getLabelIDs.count
        let afterHistory = await client.listHistoryCount
        let afterBatchGets = await client.batchFetchCount
        let afterTotal = await client.totalRequests()

        #expect(afterListLabels == 1)
        #expect(afterGetLabels == activePollIndices.count)
        #expect(afterTotal < baselineTotal)
        print(
            String(
                format: "PERF gmail.sync.7min-requests total=%d->%d (-%.1f%%) listLabels=%d->%d getLabel=%d->%d history=%d batchGet=%d",
                baselineTotal,
                afterTotal,
                (Double(baselineTotal - afterTotal) / Double(baselineTotal)) * 100.0,
                baselineListLabels,
                afterListLabels,
                baselineGetLabels,
                afterGetLabels,
                afterHistory,
                afterBatchGets
            )
        )
    }
}
