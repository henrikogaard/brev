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

@testable import BrevAI
import Foundation
import Testing

@Suite("Offline local semantic search & hybrid RRF ranker (Slice 8)")
struct LocalSemanticSearchIndexTests {
    @Test("Conceptual English & Norwegian queries match semantically related cached mail offline")
    func conceptualRecallEnglishAndNorwegian() async {
        let index = LocalSemanticSearchIndex(enableNativeEmbeddings: true)
        await index.upsert([
            LocalSemanticSearchDocument(
                id: "m-flight",
                accountID: "acc-1",
                folderID: "inbox",
                text: "SAS Boarding Pass SK402 Oslo to London Seat 12A PNR X9K2L"
            ),
            LocalSemanticSearchDocument(
                id: "m-tax",
                accountID: "acc-1",
                folderID: "inbox",
                text: "Skatteetaten faktura og betaling 2026 MVA regnskap"
            ),
            LocalSemanticSearchDocument(
                id: "m-unrelated",
                accountID: "acc-1",
                folderID: "inbox",
                text: "Weekly gardening newsletter: pruning apple trees in spring"
            ),
            LocalSemanticSearchDocument(
                id: "m-trash-flight",
                accountID: "acc-1",
                folderID: "trash",
                text: "SAS Flight confirmation deleted booking"
            ),
        ])

        let flightHits = await index.search(
            query: "flight confirmation",
            accountID: "acc-1",
            excludedFolderIDs: ["trash", "spam"],
            limit: 5
        )
        #expect(flightHits.first?.id == "m-flight")
        #expect(!flightHits.contains(where: { $0.id == "m-trash-flight" }))

        let taxHits = await index.search(
            query: "skatt kvittering",
            accountID: "acc-1",
            excludedFolderIDs: ["trash", "spam"],
            limit: 5
        )
        #expect(taxHits.first?.id == "m-tax")
    }

    @Test("Snapshot export/import preserves indexed vectors across restarts")
    func snapshotRoundTrip() async throws {
        let index = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        await index.upsert([
            LocalSemanticSearchDocument(
                id: "doc-1",
                accountID: "acc-1",
                folderID: "inbox",
                text: "NDA contract renewal terms awaiting signature"
            ),
        ])
        let data = try await index.exportSnapshotData()

        let restored = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        try await restored.importSnapshotData(data)
        #expect(await restored.documentCount(accountID: "acc-1") == 1)

        let hits = await restored.search(query: "legal agreement", accountID: "acc-1", limit: 5)
        #expect(hits.first?.id == "doc-1")
    }

    @Test("LocalHybridSearchRanker reciprocalRankFusion boosts documents present in both lexical and semantic lists")
    func reciprocalRankFusionOrdering() {
        let lexical = ["lex-only-1", "shared-both", "lex-only-3"]
        let semantic = [
            LocalSemanticSearchHit(id: "sem-only-1", score: 0.92),
            LocalSemanticSearchHit(id: "shared-both", score: 0.85),
            LocalSemanticSearchHit(id: "sem-only-3", score: 0.60),
        ]

        let fused = LocalHybridSearchRanker.reciprocalRankFusion(
            lexicalIDs: lexical,
            semanticHits: semantic,
            limit: 4
        )
        #expect(fused.first == "shared-both")
        #expect(fused.count == 4)
        #expect(Set(fused).contains("lex-only-1"))
        #expect(Set(fused).contains("sem-only-1"))
    }

    @Test("allowedIDs filters candidate pool before ranking and limit so stale/other-folder docs cannot crowd out matches")
    func allowedIDsFiltersBeforeLimit() async {
        let index = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        var docs: [LocalSemanticSearchDocument] = (0 ..< 10).map { i in
            LocalSemanticSearchDocument(
                id: "other-\(i)",
                accountID: "acc-1",
                folderID: "archive",
                text: "Flight confirmation boarding pass SK402 airline itinerary"
            )
        }
        docs.append(LocalSemanticSearchDocument(
            id: "inbox-target",
            accountID: "acc-1",
            folderID: "inbox",
            text: "SAS Boarding Pass SK402"
        ))
        await index.upsert(docs)

        let hits = await index.search(
            query: "flight confirmation",
            accountID: "acc-1",
            excludedFolderIDs: ["trash", "spam"],
            allowedIDs: ["inbox-target"],
            limit: 2
        )
        #expect(hits.map(\.id) == ["inbox-target"])
    }

    @Test("M-11: supportsSemanticQuery accepts plain positive queries and rejects negations, boolean operators, and key: syntax")
    func supportsSemanticQueryGuardsNegationsAndOperators() {
        #expect(LocalSemanticSearchIndex.supportsSemanticQuery("flight confirmation"))
        #expect(LocalSemanticSearchIndex.supportsSemanticQuery("kvittering apple"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("a"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("flight -boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("-boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("!boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("flight NOT boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("flight OR train"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("flight AND hotel"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("(flight boarding)"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("foo(bar)"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("{flight train}"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("+boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("flight +boarding"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("\"boarding pass\""))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("from:sas.no flight"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("from: alice"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("topic:"))
        #expect(!LocalSemanticSearchIndex.supportsSemanticQuery("has:attachment"))
    }

    @Test("M-12: LocalSemanticSearchIndex bounds retained vectors per account via LRU eviction and supports clearAll")
    func perAccountRetentionCapAndInvalidation() async {
        let index = LocalSemanticSearchIndex(enableNativeEmbeddings: false, maxDocumentsPerAccount: 3)
        await index.upsert([
            LocalSemanticSearchDocument(id: "d1", accountID: "acc-1", folderID: "inbox", text: "alpha invoice"),
            LocalSemanticSearchDocument(id: "d2", accountID: "acc-1", folderID: "inbox", text: "beta invoice"),
            LocalSemanticSearchDocument(id: "d3", accountID: "acc-1", folderID: "inbox", text: "gamma invoice"),
        ])
        #expect(await index.documentCount(accountID: "acc-1") == 3)

        // Touch d1 so d2 becomes the least-recently-used document, then insert d4.
        await index.upsert([
            LocalSemanticSearchDocument(id: "d1", accountID: "acc-1", folderID: "inbox", text: "alpha invoice"),
            LocalSemanticSearchDocument(id: "d4", accountID: "acc-1", folderID: "inbox", text: "delta invoice"),
        ])
        #expect(await index.documentCount(accountID: "acc-1") == 3)

        let hits = await index.search(query: "invoice", accountID: "acc-1", limit: 10, minimumScore: 0.05)
        let retainedIDs = Set(hits.map(\.id))
        #expect(retainedIDs.contains("d1"))
        #expect(retainedIDs.contains("d3"))
        #expect(retainedIDs.contains("d4"))
        #expect(!retainedIDs.contains("d2"))

        await index.clearAll()
        #expect(await index.documentCount(accountID: "acc-1") == 0)
    }

    @Test("R4-L2: importSnapshotData advances touchSequence so new upserts evict oldest restored records")
    func importSnapshotAdvancesTouchSequenceForLRU() async throws {
        let original = LocalSemanticSearchIndex(enableNativeEmbeddings: false, maxDocumentsPerAccount: 3)
        await original.upsert([
            LocalSemanticSearchDocument(id: "d1", accountID: "acc-1", folderID: "inbox", text: "alpha invoice"),
            LocalSemanticSearchDocument(id: "d2", accountID: "acc-1", folderID: "inbox", text: "beta invoice"),
            LocalSemanticSearchDocument(id: "d3", accountID: "acc-1", folderID: "inbox", text: "gamma invoice"),
        ])
        let snapshot = try await original.exportSnapshotData()

        // Import into a brand-new index whose touchSequence starts at 0, then insert d4.
        let restored = LocalSemanticSearchIndex(enableNativeEmbeddings: false, maxDocumentsPerAccount: 3)
        try await restored.importSnapshotData(snapshot)
        await restored.upsert([
            LocalSemanticSearchDocument(id: "d4", accountID: "acc-1", folderID: "inbox", text: "delta invoice"),
        ])

        let hits = await restored.search(query: "invoice", accountID: "acc-1", limit: 10, minimumScore: 0.05)
        let retainedIDs = Set(hits.map(\.id))
        #expect(retainedIDs.contains("d4"))
        #expect(retainedIDs.contains("d3"))
        #expect(retainedIDs.contains("d2"))
        #expect(!retainedIDs.contains("d1"))
    }

    @Test("R4-M9: generation-gated upsert rejects stale writes after clear(accountID:) or clearAll()")
    func generationGatedUpsertRejectsObsoleteWritesAfterClear() async {
        let index = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        let genBeforeClear = await index.accountGeneration(for: "acc-1")

        await index.clear(accountID: "acc-1")
        let staleAccepted = await index.upsert(
            [LocalSemanticSearchDocument(id: "d-stale", accountID: "acc-1", folderID: "inbox", text: "boarding pass")],
            forAccountID: "acc-1",
            expectedGeneration: genBeforeClear
        )
        #expect(!staleAccepted)
        #expect(await index.documentCount(accountID: "acc-1") == 0)

        let genAfterAccountClear = await index.accountGeneration(for: "acc-1")
        let freshAccepted = await index.upsert(
            [LocalSemanticSearchDocument(id: "d-fresh", accountID: "acc-1", folderID: "inbox", text: "boarding pass")],
            forAccountID: "acc-1",
            expectedGeneration: genAfterAccountClear
        )
        #expect(freshAccepted)
        #expect(await index.documentCount(accountID: "acc-1") == 1)

        await index.clearAll()
        let staleAfterClearAll = await index.upsert(
            [LocalSemanticSearchDocument(id: "d-stale-2", accountID: "acc-1", folderID: "inbox", text: "boarding pass")],
            forAccountID: "acc-1",
            expectedGeneration: genAfterAccountClear
        )
        #expect(!staleAfterClearAll)
        #expect(await index.documentCount(accountID: "acc-1") == 0)
    }
}
