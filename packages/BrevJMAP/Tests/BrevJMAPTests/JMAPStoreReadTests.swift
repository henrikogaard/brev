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
@testable import BrevJMAP
import Foundation
import Testing

@Suite("JMAP store reads")
struct JMAPStoreReadTests {
    private static let accountID = "jmap:kari@example.org"

    private static func header(
        _ id: String,
        folder: String = "mb-inbox",
        subject: String = "Status",
        snippet: String = "",
        from: String = "post@example.net",
        name: String? = nil,
        minutesAgo: Int = 0,
        isRead: Bool = true
    ) -> MessageHeader {
        MessageHeader(
            id: id, threadID: "t-\(id)", folderID: folder,
            from: Correspondent(name: name, email: from),
            to: [Correspondent(name: "Kari Nordmann", email: "kari@example.org")],
            cc: [Correspondent(name: nil, email: "\(id)@copy.example")],
            subject: subject, snippet: snippet,
            date: Date(timeIntervalSince1970: 1_790_000_000 - Double(minutesAgo) * 60),
            isRead: isRead
        )
    }

    private static func withDiskStore(_ body: (SQLiteJMAPAccountStore, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jmap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteJMAPAccountStore(
            databaseURL: directory.appendingPathComponent("cache.sqlite"), cipher: .ephemeral()
        )
        try await body(store, directory)
    }

    private static func expected(_ rows: [MessageHeader], _ query: SearchQuery) -> [String] {
        let prepared = query.prepared()
        var seen: Set<String> = []
        return rows.sorted { ($1.date, $0.id, $0.folderID) < ($0.date, $1.id, $1.folderID) }
            .filter { prepared.matches($0) && seen.insert($0.id).inserted }.map(\.id)
    }

    @Test("a search finds exactly what the query matches, first, again and after changes")
    func searchEqualsPreparedQuery() async throws {
        let subjects = ["Zephyr kontrakt", "Møte på Ås", "Cafe\u{301} regning", "Äpfel & Öl", "東京オフィス", "200 \u{212A}elvin; ok"]
        var rows = (0 ..< 1300).map { index in
            Self.header(
                "m\(index)", subject: "\(subjects[index % subjects.count]) \(index)", snippet: "Hei, nr \(index)",
                from: "s\(index % 7)@example.org", name: index % 3 == 0 ? "Åse Bjørk" : nil,
                minutesAgo: index / 2, isRead: index % 4 != 0
            )
        }
        rows += rows.prefix(40).map { Self.header($0.id, folder: "mb-archive", subject: $0.subject, minutesAgo: 5) }
        let queries = [
            SearchQuery(text: "zephyr"), SearchQuery(text: "ze"), SearchQuery(text: "møte på"), SearchQuery(text: "café"),
            SearchQuery(text: "cafe\u{301}"), SearchQuery(text: "東京"), SearchQuery(text: "kelvin; ok"),
            SearchQuery(text: "nothing"),
            SearchQuery(text: "åse"), SearchQuery(text: "m12@copy"), SearchQuery(text: "", from: "s3@"),
            SearchQuery(text: "hei", from: "bjørk", subject: "öl"), SearchQuery(text: "nordmann", isUnread: true),
            SearchQuery(text: ""), SearchQuery(text: "zephyr", folderID: "mb-archive")
        ]
        try await Self.withDiskStore { store, directory in
            try await store.upsertHeaders(rows, blobIDsByMessageID: [:], accountID: Self.accountID)
            for _ in 0 ..< 2 {
                for query in queries {
                    let found = try await store.searchCachedHeaders(accountID: Self.accountID, query: query)
                    #expect(found.map(\.id) == Self.expected(rows, query), "\(query)")
                }
            }

            rows[1] = Self.header("m1", subject: "Now zephyr")
            rows[6] = Self.header("m6", subject: "Something else")
            try await store.upsertHeaders([rows[1], rows[6]], blobIDsByMessageID: [:], accountID: Self.accountID)
            try await store.removeMessages(accountID: Self.accountID, messageIDs: ["m12"])
            rows.removeAll { $0.id == "m12" }
            for query in queries {
                let found = try await store.searchCachedHeaders(accountID: Self.accountID, query: query)
                #expect(found.map(\.id) == Self.expected(rows, query), "\(query)")
            }

            // The text that makes later searches fast stays in memory.
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let data = try Data(contentsOf: file)
                #expect(data.range(of: Data("ephyr".utf8)) == nil, "\(file.lastPathComponent)")
            }
        }
    }

    @Test("search text is forgotten with its row and never kept from a read that a write overtook")
    func headerTextCacheFollowsWrites() {
        let cache = JMAPHeaderTextCache(maxBytes: 20)
        let row = Self.header("m1")
        cache.add([(row, "old text")], accountID: "a", readAt: cache.currentRevision)
        #expect(cache.texts(accountID: "a") == ["mb-inbox": ["m1": "old text"]])
        #expect(cache.texts(accountID: "b").isEmpty)

        let readAt = cache.currentRevision
        cache.forget(accountID: "a", messageIDs: ["m1"])
        cache.add([(row, "old text")], accountID: "a", readAt: readAt)
        #expect(cache.texts(accountID: "a")["mb-inbox"]?["m1"] == nil)

        cache.add(
            [(row, "twelve bytes"), (Self.header("m2"), "does not fit"), (Self.header("m3"), "fits")],
            accountID: "a", readAt: cache.currentRevision
        )
        #expect(cache.texts(accountID: "a") == ["mb-inbox": ["m1": "twelve bytes", "m3": "fits"]])
        cache.forget(accountID: "a", folderID: "mb-inbox")
        #expect(cache.texts(accountID: "a").isEmpty)
    }

    @Test("a cancelled search stops instead of returning part of the result")
    func cancelledSearchThrows() async throws {
        let store = try SQLiteJMAPAccountStore.inMemory()
        try await store.upsertHeaders([Self.header("m1")], blobIDsByMessageID: [:], accountID: Self.accountID)
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.searchCachedHeaders(accountID: Self.accountID, query: SearchQuery(text: "status"))
        }
        await #expect(throws: CancellationError.self) { try await search.value }
    }

    @Test("mail opens while a sync is still writing, and shows only what is committed", .timeLimit(.minutes(1)))
    func readsDoNotWaitForWrites() async throws {
        try await Self.withDiskStore { store, _ in
            let account = Self.accountID
            try await store.saveAccountState(JMAPAccountSyncState(accountID: account, emailState: "e1"))
            try await store.replaceMailboxes([JMAPMailbox(id: "mb-inbox", name: "Inbox")], accountID: account)
            try await store.upsertHeaders(
                [Self.header("m1", isRead: false)], blobIDsByMessageID: ["m1": "blob-1"], accountID: account
            )
            try await store.saveBody(MessageBody(messageID: "m1", html: "<p>Hei</p>"), accountID: account)
            try await store.saveRawSource(Data("raw".utf8), accountID: account, messageID: "m1")

            let isWriting = DispatchSemaphore(value: 0)
            let mayFinish = DispatchSemaphore(value: 0)
            let writer = Task.detached {
                try await store.updateHeaders(accountID: account, messageIDs: ["m1"]) { header in
                    isWriting.signal()
                    mayFinish.wait()
                    header.isRead = true
                }
            }
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    isWriting.wait()
                    continuation.resume()
                }
            }

            #expect(try await store.accountState(accountID: account)?.emailState == "e1")
            #expect(try await store.mailboxes(accountID: account).map(\.id) == ["mb-inbox"])
            #expect(try await store.header(accountID: account, folderID: "mb-inbox", messageID: "m1")?.isRead == false)
            #expect(try await store.headers(accountID: account, folderID: "mb-inbox", ids: ["m1", "", "no"]).map(\.id) == ["m1"])
            #expect(try await store.blobID(accountID: account, messageID: "m1") == "blob-1")
            #expect(try await store.body(accountID: account, messageID: "m1")?.html == "<p>Hei</p>")
            #expect(try await store.rawSource(accountID: account, messageID: "m1") == Data("raw".utf8))
            #expect(try await store.cachedMessageCount(accountID: account) == 1)
            #expect(try await store.cacheSizeBytes(accountID: account) > 0)
            #expect(store.synchronousBootstrapSnapshot(accountID: account).state?.emailState == "e1")

            mayFinish.signal()
            _ = try await writer.value
            #expect(try await store.header(accountID: account, folderID: "mb-inbox", messageID: "m1")?.isRead == true)
        }
    }
}
