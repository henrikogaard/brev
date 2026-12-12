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
@testable import BrevSyncEngine
import Foundation
import Testing

/// Baseline for the all-folders local search path (issue #28 §5). Compares
/// one folder-scoped query (`SearchQuery.folderIDs`) with the pre-2026-09
/// shape of one query per folder over the same SQLite index. Both shapes must
/// return the exact fixture matches, and the scoped median must be no slower.
@Suite("Search performance baseline", .serialized)
struct SearchPerformanceBaselineTests {
    private static let folderCount = 20
    private static let headersPerFolder = 500
    private static let sampleCount = 6

    @Test("all-folders local search: one scoped query vs one query per folder")
    func scopedQueryVersusPerFolder() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-search-perf-\(UUID()).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
        }
        let account = BrevAccount(id: "perf", displayName: "Perf", emailAddress: "perf@example.org")
        let engine = try BrevSyncEngine(databaseURL: url)
        let folderIDs = (0 ..< Self.folderCount).map { "Folder-\($0)" }
        var expectedIDs = Set<MessageHeader.ID>()
        for folderID in folderIDs {
            let headers = Self.headers(in: folderID)
            expectedIDs.formUnion(headers.filter { $0.subject.hasPrefix("Invoice ") }.map(\.id))
            await engine.storeHeaders(headers, account: account)
        }
        try #require(expectedIDs.count == 1000)

        let scoped = [SearchQuery(text: "invoice", folderIDs: Set(folderIDs), execution: .cacheOnly)]
        let perFolder = folderIDs.map { SearchQuery(text: "invoice", folderID: $0, execution: .cacheOnly) }
        func measure(_ queries: [SearchQuery]) async -> Duration {
            var matches: [MessageHeader] = []
            let start = ContinuousClock.now
            for query in queries {
                matches += await engine.search(query, account: account, limit: 10000)
            }
            let duration = ContinuousClock.now - start
            #expect(matches.count == expectedIDs.count)
            #expect(Set(matches.map(\.id)) == expectedIDs)
            return duration
        }

        // Warm both paths, then give each the first slot equally often. A
        // single scheduling delay on a busy runner should not decide the gate.
        _ = await measure(scoped)
        _ = await measure(perFolder)
        var scopedSamples: [Duration] = []
        var perFolderSamples: [Duration] = []
        for sample in 0 ..< Self.sampleCount {
            if sample.isMultiple(of: 2) {
                await scopedSamples.append(measure(scoped))
                await perFolderSamples.append(measure(perFolder))
            } else {
                await perFolderSamples.append(measure(perFolder))
                await scopedSamples.append(measure(scoped))
            }
        }
        let scopedDuration = Self.median(scopedSamples)
        let perFolderDuration = Self.median(perFolderSamples)
        print(
            "PERF search.all-folders folders=\(Self.folderCount) rows=\(Self.folderCount * Self.headersPerFolder) matches=\(expectedIDs.count) scoped_ms=\(Self.ms(scopedDuration)) per_folder_ms=\(Self.ms(perFolderDuration))"
        )
        #expect(scopedDuration <= perFolderDuration)
    }

    private static func median(_ samples: [Duration]) -> Duration {
        let sorted = samples.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    private static func headers(in folderID: String) -> [MessageHeader] {
        (0 ..< headersPerFolder).map { index in
            let uid = index + 1
            return MessageHeader(
                id: "\(folderID):\(uid)",
                threadID: "<\(folderID)-\(uid)@example.org>",
                folderID: folderID,
                from: Correspondent(email: "sender\(uid % 41)@example.org"),
                to: [Correspondent(email: "perf@example.org")],
                subject: uid % 10 == 0 ? "Invoice \(uid)" : "Update \(uid)",
                snippet: "Body text \(uid)",
                date: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + uid * 60)),
                messageID: "<\(folderID)-\(uid)@example.org>"
            )
        }
    }

    private static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.2f", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
    }
}
