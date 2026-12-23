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

@testable import BrevBackend
import Foundation
import Testing

@Suite("In-memory header FTS5 trigram search and latency budgets")
struct InMemoryHeaderFTSIndexTests {
    @Test("narrows 25k headers via in-memory FTS5 trigram within budget and falls back cleanly on <3-scalar queries")
    func trigramSearchAndShortQueryFallback() throws {
        let index = try #require(InMemoryHeaderFTSIndex(maxHeaders: 100_000))
        let count = 25000
        let headers: [MessageHeader] = (0 ..< count).map { idx in
            let isMatch = idx == 42 || idx == 12480 || idx == 24991
            return MessageHeader(
                id: "INBOX:\(idx + 1)",
                threadID: "t-\(idx + 1)",
                folderID: "INBOX",
                from: Correspondent(
                    name: isMatch ? "Sigrid Østberg" : "Sender \(idx % 97)",
                    email: isMatch ? "sigrid.ostberg@nordic-example.no" : "user\(idx % 97)@example.org"
                ),
                to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
                subject: isMatch ? "Q4 Helios Architecture Milestone #\(idx)" : "Routine status digest \(idx)",
                snippet: isMatch ? "Confirmed zero-disk FTS5 trigram search throughput." : "Daily automated build report.",
                date: Date(timeIntervalSince1970: 1_780_000_000 + Double(idx))
            )
        }

        index.syncFolder("INBOX", headers: headers)
        #expect(index.hasIndexedFolder("INBOX"))
        #expect(index.indexedHeaderCount == count)

        let prepared = SearchQuery(text: "helios", from: "østberg").prepared()
        let clock = ContinuousClock()
        let start = clock.now
        let candidates = try #require(index.candidateIDs(for: prepared, inFolder: "INBOX"))
        let elapsed = clock.now - start

        #expect(candidates == ["INBOX:43", "INBOX:12481", "INBOX:24992"])
        // Even on unoptimized Debug CI runners, a 25k in-memory trigram query completes in single-digit ms.
        #expect(elapsed < .milliseconds(250))

        // Short (< 3 Unicode scalars) queries return nil so callers scan with 100% recall.
        let shortQuery = SearchQuery(text: "q4").prepared()
        #expect(index.candidateIDs(for: shortQuery, inFolder: "INBOX") == nil)

        // Flag-only syncFolder updates preserve exact candidate hits without dropping coverage.
        var flaggedHeaders = headers
        flaggedHeaders[42] = MessageHeader(
            id: headers[42].id,
            threadID: headers[42].threadID,
            folderID: headers[42].folderID,
            from: headers[42].from,
            to: headers[42].to,
            subject: headers[42].subject,
            snippet: headers[42].snippet,
            date: headers[42].date,
            isRead: true,
            isFlagged: true
        )
        index.syncFolder("INBOX", headers: flaggedHeaders)
        #expect(index.candidateIDs(for: prepared, inFolder: "INBOX") == ["INBOX:43", "INBOX:12481", "INBOX:24992"])
    }

    @Test("evicting older folders under maxHeaders marks them unindexed so callers never lose recall")
    func capacityEvictionFallsBackSafely() throws {
        let index = try #require(InMemoryHeaderFTSIndex(maxHeaders: 6))
        let archiveHeaders = (1 ... 4).map { uid in
            MessageHeader(
                id: "Archive:\(uid)",
                threadID: "a-\(uid)",
                folderID: "Archive",
                from: Correspondent(email: "archive@example.org"),
                subject: "Quarterly Receipt \(uid)",
                snippet: "Archived copy",
                date: Date(timeIntervalSince1970: Double(1_780_000_000 + uid))
            )
        }
        let inboxHeaders = (1 ... 4).map { uid in
            MessageHeader(
                id: "INBOX:\(uid)",
                threadID: "i-\(uid)",
                folderID: "INBOX",
                from: Correspondent(email: "inbox@example.org"),
                subject: "Deployment Readiness \(uid)",
                snippet: "Active inbox item",
                date: Date(timeIntervalSince1970: Double(1_780_010_000 + uid))
            )
        }

        index.syncFolder("Archive", headers: archiveHeaders)
        #expect(index.hasIndexedFolder("Archive"))

        index.syncFolder("INBOX", headers: inboxHeaders)
        #expect(index.indexedHeaderCount <= 6)
        #expect(index.hasIndexedFolder("INBOX"))
        #expect(!index.hasIndexedFolder("Archive"))
        // Partially evicted folder returns nil so the caller performs an exact scan instead of returning partial hits.
        #expect(index.candidateIDs(for: SearchQuery(text: "receipt").prepared(), inFolder: "Archive") == nil)
        #expect(
            index.candidateIDs(for: SearchQuery(text: "deployment").prepared(), inFolder: "INBOX")
                == ["INBOX:1", "INBOX:2", "INBOX:3", "INBOX:4"]
        )
    }
}
