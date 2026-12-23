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

@Suite("Gmail in-memory FTS5 search latency budgets")
struct GmailFTSLatencyBudgetTests {
    @Test("50k header and 2k body trigram search completes within CI latency budget")
    func fiftyThousandHeaderTrigramSearchBudget() throws {
        let headerIndex = try #require(GmailInMemoryFTSIndex())
        let docs: [GmailInMemoryFTSIndex.HeaderDocument] = (1 ... 50000).map { docID in
            let isMatch = docID == 19 || docID == 25004 || docID == 49993
            return GmailInMemoryFTSIndex.HeaderDocument(
                docID: Int64(docID),
                subject: isMatch ? "zephyr migration signoff \(docID)" : "daily build digest \(docID)",
                snippet: isMatch ? "verified zero-disk fts5 trigram throughput" : "routine status check",
                sender: isMatch ? "ingrid solberg ingrid@nordic.example" : "bot\(docID % 89)@example.org",
                recipients: "team@example.org"
            )
        }
        headerIndex.replaceAllHeaders(docs)

        let bodyIndex = GmailInMemoryBodyFTSIndex(maxEntries: 10000, maxTotalUTF8Bytes: 32 * 1024 * 1024)
        let candidateBodyIDs = (1 ... 2000).map { "msg-\($0)" }
        let bodyBatch: [(messageID: String, normalizedText: String)] = (1 ... 2000).map { idx in
            let text = idx == 1444
                ? "appendix zephyr postmortem metrics and latency histogram"
                : "ordinary release notes paragraph \(idx) with build metadata"
            return (messageID: "msg-\(idx)", normalizedText: text)
        }
        bodyIndex.upsertBatch(bodyBatch)

        let prepared = SearchQuery(text: "zephyr").prepared()
        let clock = ContinuousClock()

        // Warm once, then sample 5 runs and check median latency.
        _ = headerIndex.queryHeaderDocIDs(for: prepared, includeSenderClause: true)
        var samples: [Duration] = []
        for _ in 0 ..< 5 {
            let start = clock.now
            let matchedHeaders = headerIndex.queryHeaderDocIDs(for: prepared, includeSenderClause: true)
            let matchedBodies = bodyIndex.searchIndexed(
                needle: prepared.normalizedText,
                candidateMessageIDs: candidateBodyIDs
            ).matchedIDs
            samples.append(clock.now - start)
            #expect(Set(matchedHeaders ?? []) == [19, 25004, 49993])
            #expect(matchedBodies == ["msg-1444"])
        }

        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        #expect(median < .milliseconds(150))
    }
}
