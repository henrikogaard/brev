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
@testable import BrevMail
import Foundation
import Testing

@Suite("MessageListRefreshMerge")
struct MessageListRefreshMergeTests {
    @Test("only a burst of newer messages can displace the whole first page without dropping a reading window")
    func fullPageBurst() {
        let loaded = [4, 3, 2, 1]
            .map { Self.makeHeader(id: String($0), subject: "", date: Date(timeIntervalSince1970: Double($0))) }
        func displaced(_ dates: [Int], sameFolder: Bool = true, next: String? = "2") -> Bool {
            let arrivals = dates
                .map { Self.makeHeader(id: String($0), subject: "", date: Date(timeIntervalSince1970: Double($0))) }
            return MessageListRefreshMerge.displacedWindow(
                sameFolder: sameFolder, previousIDs: ["4", "3"], refreshedIDs: Set(arrivals.map(\.id)),
                previous: loaded, refreshed: arrivals, next: next
            )
        }
        #expect(displaced([6, 5]))
        #expect(!displaced([6, 5], sameFolder: false))
        #expect(!displaced([6, 5], next: nil))
        #expect(!displaced([5, 4]))
        #expect(!displaced([2, 1]))
    }

    @MainActor
    @Test("page membership skips prior messages and duplicate IDs from the same response")
    func indexedPage() async throws {
        let rows = ["a", "b", "b", "c"].map { Self.makeHeader(id: $0, subject: "", date: .now) }
        let page = try await MessageListRefreshMerge.olderPage(start: "2", containsLoadedID: { $0 == "a" }, visited: []) { _ in
            (rows, nil)
        }
        #expect(page.headers.map(\.id) == ["b", "c"])
        #expect(page.next == nil)
    }

    @Test("An identical first page retains the loaded buffer, but a preview change is visible")
    func unchangedPrefix() {
        let rows = ["a", "b"].map { Self.makeHeader(id: $0, subject: $0, date: .now) }
        func refreshed(_ first: MessageHeader) -> [MessageHeader] {
            MessageListRefreshMerge.headers(refreshedFirstPage: [first], previousLoadedHeaders: rows,
                                            previousFirstPageHeaderIDs: ["a"], isSameFolder: true)
        }
        #expect(refreshed(rows[0]).sharesRetainedBuffer(with: rows))
        var changed = rows[0]
        changed.snippet = "Updated"
        #expect(refreshed(changed) == [changed, rows[1]])
    }

    @Test("a response for an old folder load cannot satisfy the same cursor after a refresh")
    func ignoresReusedCursorFromOldLoad() {
        let first = MessageListPageRequest(folderID: "inbox", pageToken: "p2", folderLoadGeneration: 1)
        let current = MessageListPageRequest(folderID: "inbox", pageToken: "p2", folderLoadGeneration: 2)
        #expect(!MessageListPageResponsePolicy.canApplyPageResponse(request: first, activeRequest: current,
                                                                    currentFolderID: "inbox", currentSearchText: ""))
    }

    @MainActor
    @Test("a deep folder resumes at its tail after a first-page insertion or deletion", arguments: [true, false])
    func resumesAfterChangedFirstPage(insertion: Bool) async throws {
        func row(_ n: Int) -> MessageHeader { Self.makeHeader(
            id: String(n),
            subject: "",
            date: Date(timeIntervalSince1970: Double(-n))
        ) }
        let previous = (1 ... 10).map(row)
        let current = (insertion ? [0] + Array(1 ... 14) : Array(2 ... 14)).map(row)
        let oldIDs = Set(previous.prefix(2).map(\.id))
        let first = Array(current.prefix(2))
        #expect(MessageListRefreshMerge.refreshBoundary(sameFolder: true, paged: true, previousIDs: oldIDs,
                                                        refreshedIDs: Set(first.map(\.id)), previousToken: "2",
                                                        refreshedToken: "2"))
        let displaced = oldIDs.intersection(current[2 ..< 4].map(\.id))
        let merged = MessageListRefreshMerge.headers(refreshedFirstPage: first, previousLoadedHeaders: previous,
                                                     previousFirstPageHeaderIDs: oldIDs.subtracting(displaced),
                                                     isSameFolder: true)
        var requests: [Int] = []
        let page = try await MessageListRefreshMerge
            .olderPage(start: "8", knownIDs: Set(merged.map(\.id)), visited: []) { token in
                let offset = try #require(Int(token))
                requests.append(offset)
                return (Array(current.dropFirst(offset).prefix(2)), String(offset + 2))
            }
        #expect(requests.count <= 2)
        #expect(requests.first == 8)
        #expect((merged + page.headers).map(\.id) == current.prefix(merged.count + page.headers.count).map(\.id))
        #expect(page.headers.contains { $0.id == "11" })
    }

    @MainActor
    @Test("a deep cursor detached by repeated deletions replays from the refreshed boundary", arguments: [false, true])
    func cumulativeDeletions(rejectsOldCursor: Bool) async throws {
        let mailbox = (61 ... 300).map { Self.makeHeader(id: String($0), subject: "", date: .distantPast) }
        let visible = Array(mailbox.prefix(90))
        var calls: [Int] = []
        func fetch(_ token: String) throws -> (headers: [MessageHeader], nextPageToken: String?) {
            let offset = try #require(Int(token))
            calls.append(offset)
            if rejectsOldCursor, calls == [100] { throw PageError.invalidCursor }
            return (Array(mailbox.dropFirst(offset).prefix(50)), String(offset + 50))
        }
        let page = try await MessageListRefreshMerge.olderPage(start: "100", knownIDs: Set(visible.map(\.id)), visited: [],
                                                               fallbackStart: "50", fetch: fetch)
        #expect(calls == [100, 50])
        #expect((visible + page.headers).map(\.id) == mailbox.prefix(100).map(\.id))
        #expect(page.next == "100")
        let next = try await MessageListRefreshMerge.olderPage(
            start: #require(page.next),
            knownIDs: Set((visible + page.headers).map(\.id)),
            visited: page.visited,
            fetch: fetch
        )
        #expect(next.headers.map(\.id) == mailbox[100 ..< 150].map(\.id))
    }

    private enum PageError: Error { case invalidCursor }

    @MainActor
    @Test("overlap skipping has a request budget and detects cycles across continuations")
    func boundedOverlap() async throws {
        var calls: [String] = []
        let next = ["a": "b", "b": "c", "c": "a"]
        func fetch(_ token: String) -> (headers: [MessageHeader], nextPageToken: String?) {
            calls.append(token)
            return ([], next[token])
        }
        let first = try await MessageListRefreshMerge.olderPage(start: "a", knownIDs: [], visited: [], fetch: fetch)
        #expect(calls == ["a", "b"])
        let last = try await MessageListRefreshMerge.olderPage(
            start: #require(first.next),
            knownIDs: [],
            visited: first.visited,
            fetch: fetch
        )
        #expect(last.next == nil)
        #expect(calls == ["a", "b", "c"])
    }

    @Test("refreshed first page replaces matching headers and preserves loaded older headers")
    func refreshedFirstPagePreservesLoadedOlderHeaders() {
        let updatedNewest = Self.makeHeader(
            id: "newest",
            subject: "Updated newest",
            date: Date(timeIntervalSince1970: 300)
        )
        let newArrival = Self.makeHeader(
            id: "new-arrival",
            subject: "New arrival",
            date: Date(timeIntervalSince1970: 400)
        )
        let previous = [
            Self.makeHeader(
                id: "newest",
                subject: "Old newest",
                date: Date(timeIntervalSince1970: 300)
            ),
            Self.makeHeader(
                id: "middle",
                subject: "Middle",
                date: Date(timeIntervalSince1970: 200)
            ),
            Self.makeHeader(
                id: "oldest",
                subject: "Oldest",
                date: Date(timeIntervalSince1970: 100)
            ),
        ]

        let merged = MessageListRefreshMerge.headers(
            refreshedFirstPage: [newArrival, updatedNewest],
            previousLoadedHeaders: previous,
            previousFirstPageHeaderIDs: ["newest"],
            isSameFolder: true
        )

        #expect(merged.map(\.id) == ["new-arrival", "newest", "middle", "oldest"])
        #expect(merged.first { $0.id == "newest" }?.subject == "Updated newest")
    }

    @Test("wake rows appended during cache loading survive nonempty and empty first pages")
    func firstPagePublicationPreservesWakeRowsAppendedDuringCacheLoad() {
        let newest = Self.makeHeader(id: "newest", subject: "Newest", date: Date(timeIntervalSince1970: 300))
        let older = Self.makeHeader(id: "older", subject: "Older", date: Date(timeIntervalSince1970: 200))
        let woken = Self.makeHeader(id: "woken", subject: "Woken", date: Date(timeIntervalSince1970: 100))
        let previousFirstPageIDs: Set<MessageHeader.ID> = ["newest"]
        let refreshed = MessageListRefreshMerge.headers(
            refreshedFirstPage: [newest],
            previousLoadedHeaders: [newest, older],
            previousFirstPageHeaderIDs: previousFirstPageIDs,
            isSameFolder: true
        )
        let published = MessageListRefreshMerge.preservingConcurrentAppends(
            refreshedHeaders: refreshed,
            currentLoadedHeaders: [newest, older, woken],
            baselineHeaderIDs: Set(["newest", "older"])
        )
        let publishedEmptyPage = MessageListRefreshMerge.preservingConcurrentAppends(
            refreshedHeaders: [],
            currentLoadedHeaders: [older, woken],
            baselineHeaderIDs: ["older"]
        )

        #expect(published.map(\.id) == ["newest", "older", "woken"])
        #expect(publishedEmptyPage.map(\.id) == ["woken"])
    }

    @Test("refreshed first page drops stale headers from the previous first page")
    func refreshedFirstPageDropsStalePreviousFirstPageHeaders() {
        let previous = [
            Self.makeHeader(
                id: "kept-newest",
                subject: "Kept",
                date: Date(timeIntervalSince1970: 400)
            ),
            Self.makeHeader(
                id: "deleted-from-first-page",
                subject: "Deleted",
                date: Date(timeIntervalSince1970: 300)
            ),
            Self.makeHeader(
                id: "older-loaded-page",
                subject: "Older",
                date: Date(timeIntervalSince1970: 200)
            ),
        ]

        let merged = MessageListRefreshMerge.headers(
            refreshedFirstPage: [previous[0]],
            previousLoadedHeaders: previous,
            previousFirstPageHeaderIDs: [
                "kept-newest",
                "deleted-from-first-page",
            ],
            isSameFolder: true
        )

        #expect(merged.map(\.id) == ["kept-newest", "older-loaded-page"])
    }

    @Test("empty refresh result clears stale loaded headers")
    func emptyRefreshResultClearsStaleLoadedHeaders() {
        let previous = [
            Self.makeHeader(id: "old", subject: "Old", date: Date(timeIntervalSince1970: 100)),
        ]

        let merged = MessageListRefreshMerge.headers(
            refreshedFirstPage: [],
            previousLoadedHeaders: previous,
            previousFirstPageHeaderIDs: ["old"],
            isSameFolder: true
        )

        #expect(merged.isEmpty)
    }

    @Test("switching folders discards the previous folder's loaded headers")
    func switchingFoldersDiscardsPreviousFolderHeaders() {
        // Simulates switching from a heavily paged-in mailbox (e.g. ogard
        // Inbox) to a sparse one (e.g. a fresh Fastmail Inbox). The previous
        // mailbox's older, paged-in headers must NOT bleed into the new list.
        let previousMailbox = [
            Self.makeHeader(id: "ogard-1", subject: "GitHub", date: Date(timeIntervalSince1970: 500)),
            Self.makeHeader(id: "ogard-2", subject: "FINN", date: Date(timeIntervalSince1970: 400)),
            Self.makeHeader(id: "ogard-older-page", subject: "Domeneshop", date: Date(timeIntervalSince1970: 100)),
        ]
        let newMailbox = [
            Self.makeHeader(id: "fastmail-1", subject: "Welcome to Fastmail", date: Date(timeIntervalSince1970: 900)),
        ]

        let merged = MessageListRefreshMerge.headers(
            refreshedFirstPage: newMailbox,
            previousLoadedHeaders: previousMailbox,
            // Older-loaded-page id is intentionally absent here — under the old
            // behaviour it would have survived the merge and contaminated the
            // new mailbox.
            previousFirstPageHeaderIDs: ["ogard-1", "ogard-2"],
            isSameFolder: false
        )

        #expect(merged.map(\.id) == ["fastmail-1"])
    }

    private static func makeHeader(
        id: MessageHeader.ID,
        subject: String,
        date: Date
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: "inbox",
            from: Correspondent(name: "Ada Lovelace", email: "ada@example.com"),
            to: [Correspondent(name: "Brev", email: "hello@brev.test")],
            subject: subject,
            snippet: "Snippet",
            date: date,
            isRead: false,
            isFlagged: false
        )
    }
}
