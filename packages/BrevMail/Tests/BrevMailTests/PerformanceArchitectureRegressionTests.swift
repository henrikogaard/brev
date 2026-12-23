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

import BrevAI
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevSettings
@preconcurrency import CoreSpotlight
import Foundation
import Observation
import Testing

@Suite("Performance architecture regressions")
struct PerformanceArchitectureRegressionTests {
    private actor RecordingSpotlightClient: SpotlightIndexClient {
        private(set) var indexedBatches: [[String]] = []
        private(set) var deletedIdentifiers: [[String]] = []

        func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
            indexedBatches.append(items.map(\.uniqueIdentifier))
        }

        func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
            deletedIdentifiers.append(identifiers)
        }

        func deleteSearchableItems(withDomainIdentifiers _: [String]) async throws {}

        func deleteAllSearchableItems() async throws {}
    }

    @Test("OnDeviceThreadTriageStore isolates observation per thread key")
    @MainActor
    func triageStoreIsolatesObservationPerThreadKey() {
        let store = OnDeviceThreadTriageStore(defaults: nil)
        let headerA = Self.makeHeader(id: "m-a", threadID: "thread-a", secondsAgo: 60)
        let headerB = Self.makeHeader(id: "m-b", threadID: "thread-b", secondsAgo: 120)
        let keyA = OnDeviceThreadTriageStore.cacheKey(accountID: "acct", header: headerA)
        let keyB = OnDeviceThreadTriageStore.cacheKey(accountID: "acct", header: headerB)
        let fpA = OnDeviceThreadTriageStore.headerFingerprint(for: [headerA])
        let fpB = OnDeviceThreadTriageStore.headerFingerprint(for: [headerB])

        final class Flag: @unchecked Sendable { var fired = false }
        let siblingInvalidated = Flag()
        let targetInvalidated = Flag()

        _ = withObservationTracking {
            store.insightForDisplay(for: keyB, matchingHeaderFingerprint: fpB)
        } onChange: {
            siblingInvalidated.fired = true
        }

        _ = withObservationTracking {
            store.insightForDisplay(for: keyA, matchingHeaderFingerprint: fpA)
        } onChange: {
            targetInvalidated.fired = true
        }

        let insightA = ThreadTriageInsight(
            summary: "Needs reply",
            priority: .needsReply,
            attribution: "On this Mac",
            sourceFingerprint: fpA,
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        store.seed(insightA, for: keyA, headerFingerprint: fpA)

        #expect(targetInvalidated.fired)
        #expect(!siblingInvalidated.fired)
        #expect(store.insightForDisplay(for: keyA, matchingHeaderFingerprint: fpA) == insightA)
        #expect(store.insightForDisplay(for: keyB, matchingHeaderFingerprint: fpB) == nil)
    }

    @Test("ComposeBodyCursorBox ignores caret movement without selection changes")
    @MainActor
    func composeCursorBoxDoesNotInvalidateOnCaretMovement() {
        let cursorBox = ComposeBodyCursorBox()
        cursorBox.insertionPoint = ComposeBodyInsertionPoint(
            characterCount: 20,
            nsRange: NSRange(location: 0, length: 0)
        )

        final class Flag: @unchecked Sendable { var fired = false }
        let cursorInvalidated = Flag()
        withObservationTracking {
            _ = cursorBox.selection
            _ = cursorBox.insertionPoint
        } onChange: {
            cursorInvalidated.fired = true
        }

        // Moving the caret across characters keeps `hasInsertionPoint == true`
        // and `selection == nil`, firing zero SwiftUI invalidations.
        cursorBox.insertionPoint = ComposeBodyInsertionPoint(
            characterCount: 21,
            nsRange: NSRange(location: 10, length: 0)
        )
        #expect(!cursorInvalidated.fired)
        #expect(cursorBox.insertionPoint?.nsRange.location == 10)
    }

    @Test("CoreSpotlightIndexer skips unchanged headers across read toggles and pagination")
    func coreSpotlightIndexerDeduplicatesUnchangedHeaders() async {
        let client = RecordingSpotlightClient()
        let indexer = CoreSpotlightIndexer(
            client: client,
            isEnabled: { true },
            isMockMode: { false },
            batchSize: 50
        )
        let folders = [Folder(id: "INBOX", name: "Inbox", role: .inbox)]
        var page1 = [
            Self.makeHeader(id: "1", threadID: "t1", secondsAgo: 10, isRead: false),
            Self.makeHeader(id: "2", threadID: "t2", secondsAgo: 20, isRead: false)
        ]

        await indexer.indexCachedHeaders(page1, accountID: "acct-1", folders: folders)
        #expect(await client.indexedBatches.count == 1)
        #expect(await client.indexedBatches.first?.count == 2)

        // Marking message 1 as read does not change Spotlight attributes; zero XPC calls should run.
        page1[0].isRead = true
        await indexer.indexCachedHeaders(page1, accountID: "acct-1", folders: folders)
        #expect(await client.indexedBatches.count == 1)

        // Appending an older page indexes only the newly arrived header.
        let combined = page1 + [Self.makeHeader(id: "3", threadID: "t3", secondsAgo: 30, isRead: true)]
        await indexer.indexCachedHeaders(combined, accountID: "acct-1", folders: folders)
        #expect(await client.indexedBatches.count == 2)
        #expect(await client.indexedBatches.last?.count == 1)
    }

    @Test("MessageListPresentationSnapshotCache incremental tail append matches full projection")
    func incrementalTailAppendMatchesFullSnapshot() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let page1 = [
            Self.makeHeader(id: "m1", threadID: "t1", date: now.addingTimeInterval(-60)),
            Self.makeHeader(id: "m2", threadID: "t2", date: now.addingTimeInterval(-3600))
        ]
        let page2 = [
            // Older message belonging to existing thread t1, plus brand-new older thread t3.
            Self.makeHeader(id: "m1-older", threadID: "t1", date: now.addingTimeInterval(-7200)),
            Self.makeHeader(id: "m3", threadID: "t3", date: now.addingTimeInterval(-100_000))
        ]
        let combined = page1 + page2

        let key = MessageListPresentationSnapshotCache.Key(
            groupByThread: true,
            pinnedMessageIDs: [],
            mailboxFilter: .none,
            workflowSourceID: MailSourceID(accountID: "acct", mailboxID: "primary"),
            workflowVisibilityMode: .active,
            workflowState: .defaults,
            sourceID: MailSourceID(accountID: "acct", mailboxID: "primary"),
            activeInboxCategory: .all,
            inboxClassificationModeRaw: "heuristic",
            inboxCategoryOverrideRevision: 0,
            mailboxSortOrder: .newestFirst,
            groupByDate: true,
            collapsedDateSectionIDs: [],
            temporalInvalidationKey: MailboxListTemporalInvalidationKey(
                expiredSnoozeCount: 0,
                lastWeekIncludedCount: 0
            ),
            calendarDay: calendar.startOfDay(for: now),
            calendarIdentifier: calendar.identifier,
            calendarTimeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: "en_US_POSIX",
            supportsThreadGrouping: true
        )

        func fullBuild(_ source: [MessageHeader]) -> MessageListPresentationSnapshot {
            let sorted = MessageListVisibleHeaders.sortedRows(
                from: source,
                by: .newestFirst,
                groupByThread: true,
                pinnedIDs: [],
                effectiveDateOverrides: [:]
            )
            return MessageListPresentationSnapshot(
                headers: sorted.headers,
                pinnedMessageIDs: [],
                groupByDate: true,
                collapsedDateSectionIDs: [],
                referenceDate: now,
                calendar: calendar,
                sourceHeaders: source,
                filteredUngroupedHeaders: source,
                navigationHeaders: source,
                sourceID: key.sourceID,
                groupsThreads: true
            )
        }

        let cache = MessageListPresentationSnapshotCache()
        _ = cache.snapshot(for: key, headers: page1) { fullBuild(page1) }
        cache.appendTailInPlace(
            previousHeaders: page1,
            appended: page2,
            newHeaders: combined,
            calendar: calendar,
            now: now
        )

        var fallbackTriggered = false
        let incremental = cache.snapshot(for: key, headers: combined) {
            fallbackTriggered = true
            return fullBuild(combined)
        }
        let expected = fullBuild(combined)

        #expect(!fallbackTriggered)
        #expect(incremental.headers.map(\.id) == expected.headers.map(\.id))
        #expect(incremental.dateSections == expected.dateSections)
        #expect(incremental.headersByThreadID["t1"]?.map(\.id) == ["m1-older", "m1"])
        #expect(incremental.selectedRowID(
            selectedMessageID: "m1-older",
            selectedSourceID: key.sourceID,
            expandedThreadIDs: []
        ) == "m1")
    }

    @Test("ThreadConversationWindowPolicy folds mega-threads while keeping anchors, active window, and expanded middle cards")
    func megaThreadWindowPolicyFoldsIntermediateRunsAndPreservesExpandedCards() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let smallThread = (0 ..< 12).map { idx in
            Self.makeHeader(id: "s-\(idx)", threadID: "small", date: now.addingTimeInterval(Double(idx)))
        }
        let smallItems = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: smallThread,
            order: .oldestFirst,
            expandedMessageIDs: ["s-11"],
            selectedMessageID: "s-11",
            revealedExtraCount: 0,
            unfoldAll: false
        )
        #expect(smallItems.count == 12)

        let megaThread = (0 ..< 120).map { idx in
            Self.makeHeader(id: "m-\(idx)", threadID: "mega", date: now.addingTimeInterval(Double(idx)))
        }
        let initialItems = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: megaThread,
            order: .oldestFirst,
            expandedMessageIDs: ["m-119"],
            selectedMessageID: "m-119",
            revealedExtraCount: 0,
            unfoldAll: false
        )
        // 2 anchor cards + 1 folded slice (98 hidden cards) + 20 newest cards = 23 mounted items instead of 120.
        #expect(initialItems.count == 23)
        #expect(initialItems[2] == .foldedRange(id: "folded:m-2:m-99", count: 98))

        // Expanding or selecting an intermediate message keeps it mounted outside the folded banners.
        let withMiddleExpanded = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: megaThread,
            order: .oldestFirst,
            expandedMessageIDs: ["m-50", "m-119"],
            selectedMessageID: "m-60",
            revealedExtraCount: 0,
            unfoldAll: false
        )
        let mountedIDs = Set(withMiddleExpanded.compactMap { item -> String? in
            if case .card(let header) = item { return header.id }
            return nil
        })
        #expect(mountedIDs.contains("m-0"))
        #expect(mountedIDs.contains("m-50"))
        #expect(mountedIDs.contains("m-60"))
        #expect(mountedIDs.contains("m-119"))

        // Revealing +40 reduces the folded slice by 40, and unfoldAll mounts every card.
        let revealedStep = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: megaThread,
            order: .oldestFirst,
            expandedMessageIDs: ["m-119"],
            selectedMessageID: "m-119",
            revealedExtraCount: 40,
            unfoldAll: false
        )
        #expect(revealedStep[2] == .foldedRange(id: "folded:m-2:m-59", count: 58))

        let unfolded = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: megaThread,
            order: .newestFirst,
            expandedMessageIDs: ["m-119"],
            selectedMessageID: "m-119",
            revealedExtraCount: 0,
            unfoldAll: true
        )
        #expect(unfolded.count == 120)
    }

    @Test("ThreadConversationRenderPool bounds active live WebViews and retains measured heights and bodies")
    @MainActor
    func renderPoolBoundsLiveWebViewsAndRetainsHeights() {
        let pool = ThreadConversationRenderPool(
            webViewStoreCapacity: 2,
            bodyLoadPermits: 2,
            activeWebViewLimit: 3,
            cachedBodyCapacity: 4
        )
        var demotedIDs: [String] = []
        for idx in 0 ..< 5 {
            let id = "card-\(idx)"
            pool.recordMeasuredHeight(CGFloat(300 + idx * 25), for: id)
            pool.cacheRenderedBody(
                RenderedBody(html: "<p>\(id)</p>", plainText: id, attachments: []),
                for: id
            )
            pool.registerActiveWebView(for: id) {
                demotedIDs.append(id)
            }
        }

        #expect(pool.activeWebViewCount == 3)
        #expect(demotedIDs == ["card-0", "card-1"])
        // Measured heights survive WebKit demotion so offscreen mega-thread cards do not jump to 200pt.
        #expect(pool.measuredHeight(for: "card-0") == 300)
        #expect(pool.measuredHeight(for: "card-4") == 400)
        // Bounded LRU body cache retains the 4 most recent rendered bodies.
        #expect(pool.cachedRenderedBody(for: "card-0") == nil)
        #expect(pool.cachedRenderedBody(for: "card-4")?.plainText == "card-4")
    }

    @Test("MailNavigationState rebuilds headerIndexByIDCache when interior rows change while growing")
    @MainActor
    func navigationHeaderIndexInvalidatesOnInteriorMutationDuringGrowth() {
        let a = Self.makeHeader(id: "A", threadID: "tA", secondsAgo: 10)
        let b = Self.makeHeader(id: "B", threadID: "tB", secondsAgo: 20)
        let c = Self.makeHeader(id: "C", threadID: "tC", secondsAgo: 30)
        let x = Self.makeHeader(id: "X", threadID: "tX", secondsAgo: 25)
        let d = Self.makeHeader(id: "D", threadID: "tD", secondsAgo: 40)
        let e = Self.makeHeader(id: "E", threadID: "tE", secondsAgo: 50)

        let navigation = MailNavigationState(
            selectedFolderID: "INBOX",
            selectedMessageID: "B",
            currentFolderHeaders: [a, b, c]
        )
        #expect(navigation.selectedHeader?.id == "B")

        // Growing from [A, B, C] to [A, X, C, D] keeps endpoints A and C at 0 and 2,
        // but mutates interior index 1; B must be invalidated and X + D indexed accurately.
        navigation.currentFolderHeaders = [a, x, c, d]
        #expect(navigation.selectedHeader == nil)

        navigation.selectedMessageID = "X"
        #expect(navigation.selectedHeader?.id == "X")

        navigation.selectedMessageID = "D"
        #expect(navigation.selectedHeader?.id == "D")

        // True prefix-preserving growth and explicit appendCurrentFolderHeaders extend accurately.
        navigation.appendCurrentFolderHeaders([e])
        navigation.selectedMessageID = "E"
        #expect(navigation.selectedHeader?.id == "E")
    }

    @Test("MailNavigationState invalidates threadIndicesByThreadIDCache when a growing replacement revises prefix threadIDs")
    @MainActor
    func navigationThreadIndexInvalidatesWhenPrefixRevisesThreadMembership() {
        let a = Self.makeHeader(id: "A", threadID: "T1", secondsAgo: 30)
        let bOld = Self.makeHeader(id: "B", threadID: "T2", secondsAgo: 20)
        let bMerged = Self.makeHeader(id: "B", threadID: "T1", secondsAgo: 20)
        let c = Self.makeHeader(id: "C", threadID: "T1", secondsAgo: 10)

        let navigation = MailNavigationState(
            selectedFolderID: "INBOX",
            selectedMessageID: "A",
            currentFolderHeaders: [a, bOld]
        )
        #expect(navigation.selectedThreadHeaders.map(\.id) == ["A"])

        // Same ID prefix [A, B] while growing to [A, B, C], but B's threadID revised from T2 -> T1.
        navigation.currentFolderHeaders = [a, bMerged, c]
        #expect(navigation.selectedThreadHeaders.map(\.id) == ["A", "B", "C"])

        navigation.selectedMessageID = "B"
        #expect(navigation.selectedThreadHeaders.map(\.id) == ["A", "B", "C"])
    }

    private static func makeHeader(
        id: String,
        threadID: String,
        secondsAgo: TimeInterval = 0,
        date: Date? = nil,
        isRead: Bool = false
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID,
            folderID: "INBOX",
            from: Correspondent(name: "Ada", email: "ada@example.com"),
            to: [Correspondent(name: "Owner", email: "owner@example.com")],
            subject: "Subject \(id)",
            snippet: "Snippet \(id)",
            date: date ?? Date().addingTimeInterval(-secondsAgo),
            isRead: isRead
        )
    }
}
