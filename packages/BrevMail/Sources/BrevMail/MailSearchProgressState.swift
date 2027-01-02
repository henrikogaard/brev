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
import Foundation

/// Keeps query ownership, source identity and partial coverage together.
struct MailSearchProgressState {
    struct Changes {
        let replacesResults: Bool
        let added: [MessageHeader]
    }

    private struct Source {
        var headers: [MessageHeader] = []
        var seen = Set<MessageHeader.ID>()
        /// Attachment-content match names keyed by message ID (ADR-0078 §5).
        var attachmentMatchNames: [MessageHeader.ID: String] = [:]
        var coverage: MailSearchCoverage?
        var complete = false
        var failed = false

        mutating func apply(_ update: MailSearchUpdate) -> Changes {
            let replaces = update.replacesResults || coverage != update.coverage
            if replaces {
                headers = []
                seen = []
                attachmentMatchNames = [:]
            }
            attachmentMatchNames.merge(update.attachmentMatchNames) { _, new in new }
            coverage = update.coverage
            complete = update.isComplete
            let added = update.headers.filter { seen.insert($0.id).inserted }.sorted(by: Self.precedes)
            let changes = Changes(replacesResults: replaces, added: added)
            guard !added.isEmpty else { return changes }
            // Merge already-sorted results instead of sorting the entire mailbox per page.
            var merged: [MessageHeader] = []
            merged.reserveCapacity(headers.count + added.count)
            var old = 0, new = 0
            while old < headers.count, new < added.count {
                if Self.precedes(headers[old], added[new]) {
                    merged.append(headers[old])
                    old += 1
                } else {
                    merged.append(added[new])
                    new += 1
                }
            }
            merged.append(contentsOf: headers.dropFirst(old))
            merged.append(contentsOf: added.dropFirst(new))
            headers = merged
            return changes
        }

        static func precedes(_ lhs: MessageHeader, _ rhs: MessageHeader) -> Bool {
            lhs.date == rhs.date ? lhs.id > rhs.id : lhs.date > rhs.date
        }
    }

    private(set) var request: UUID?
    private var sources: [MailSourceID: Source] = [:]
    var sourceCount: Int { sources.count }
    var isSearching: Bool { sources.values.contains { !$0.complete } }
    var hasFailure: Bool { sources.values.contains(where: \.failed) }
    var hasPartialResults: Bool { !isSearching && hasFailure }
    var canRetry: Bool { (hasFailure || unverifiedSourceCount > 0) && !isSearching }
    var cachedSourceCount: Int { sources.values.filter { $0.coverage == .cached }.count }
    var unverifiedSourceCount: Int { sources.values.filter { $0.coverage == .unverified }.count }

    mutating func begin(sources ids: [MailSourceID]) -> UUID {
        let id = UUID()
        request = id
        sources = Dictionary(ids.map { ($0, Source()) }, uniquingKeysWith: { first, _ in first })
        return id
    }

    @discardableResult
    mutating func apply(_ update: MailSearchUpdate, source: MailSourceID, request id: UUID) -> Bool {
        applyChanges(update, source: source, request: id) != nil
    }

    mutating func applyChanges(_ update: MailSearchUpdate, source: MailSourceID, request id: UUID) -> Changes? {
        guard request == id, sources[source]?.failed == false, sources[source]?.complete == false else { return nil }
        return sources[source]?.apply(update)
    }

    mutating func fail(source: MailSourceID, request id: UUID) {
        guard request == id, var state = sources[source] else { return }
        state.complete = true
        state.failed = true
        sources[source] = state
    }

    /// Ends abandoned work without allowing an old task to settle a newer query.
    mutating func finish(request id: UUID) {
        guard request == id else { return }
        for source in sources.keys {
            guard var state = sources[source], !state.complete else { continue }
            state.complete = true
            state.failed = true
            sources[source] = state
        }
    }

    func headers(for source: MailSourceID) -> [MessageHeader] { sources[source]?.headers ?? [] }

    /// The matched attachment name for a search-result message, or nil when
    /// the hit came from the message itself rather than attachment content.
    func matchedAttachmentName(for messageID: MessageHeader.ID, source: MailSourceID) -> String? {
        sources[source]?.attachmentMatchNames[messageID]
    }
}

/// Adapts optional provider progress without claiming coverage for older array-only adapters.
enum MailSearchExecution {
    static let sharedSemanticSearchIndex = LocalSemanticSearchIndex()

    static func run(
        backend: any MailBackend,
        query: SearchQuery,
        sourceID: MailSourceID?,
        cachedPDFFolders: [Folder]? = nil,
        semanticIndex: LocalSemanticSearchIndex = MailSearchExecution.sharedSemanticSearchIndex,
        onUpdate: @escaping MailSearchProgressHandler
    ) async throws -> [MessageHeader] {
        if let cachedPDFFolders {
            let headers = try await CachedPDFSearch.headers(
                backend: backend,
                query: query,
                folders: cachedPDFFolders,
                sourceID: sourceID
            )
            await onUpdate(MailSearchUpdate(headers: headers, coverage: .cached, replacesResults: true, isComplete: true))
            try Task.checkCancellation()
            return headers
        }
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldApplyOfflineHybrid = LocalSemanticSearchIndex.supportsSemanticQuery(trimmedText)
            && query.execution != .serverOnly
        let previewQuery = shouldApplyOfflineHybrid && query.execution == .cacheThenServer ? query.prepared() : nil
        let semanticStartGeneration = await semanticIndex.accountGeneration(for: backend.account.id)
        let progressiveTracker = ProgressiveHybridSearchTracker()
        // Decorate cached updates with offline hybrid semantic recall (M14) and
        // attachment-content match names so the "Found in <name>" badge reaches the list (ADR-0078 §5).
        let decorated: MailSearchProgressHandler = { update in
            switch update.coverage {
            case .server:
                let preview = await progressiveTracker.recordServerPage(update)
                if let preview {
                    // Until the final scope check, keep direct prefix hits alongside server pages.
                    await onUpdate(preview)
                    return
                }
                // An empty page can precede completion. Keep the cache visible until we know the final hits.
                if shouldApplyOfflineHybrid, update.headers.isEmpty, !update.replacesResults { return }
                if !shouldApplyOfflineHybrid || !update.isComplete {
                    await onUpdate(update)
                    return
                }
                // Defer `isComplete: true` until post-search hybrid fusion runs against `rawFinal`
                // so `MailSearchProgressState` does not freeze before final coverage is known.
                if !update.headers.isEmpty || update.replacesResults {
                    await onUpdate(MailSearchUpdate(
                        headers: update.headers,
                        coverage: .server,
                        replacesResults: update.replacesResults,
                        isComplete: false,
                        attachmentMatchNames: update.attachmentMatchNames
                    ))
                }
                return

            case .unverified:
                await progressiveTracker.markSawUnverifiedUpdate()
                if !shouldApplyOfflineHybrid || !update.isComplete {
                    await onUpdate(update)
                    return
                }
                if !update.headers.isEmpty || update.replacesResults {
                    await onUpdate(MailSearchUpdate(
                        headers: update.headers,
                        coverage: .unverified,
                        replacesResults: update.replacesResults,
                        isComplete: false,
                        attachmentMatchNames: update.attachmentMatchNames
                    ))
                }
                return

            case .cached:
                if let previewQuery {
                    await progressiveTracker.recordCachedMatches(update, matching: previewQuery)
                }
                if !shouldApplyOfflineHybrid {
                    guard !update.headers.isEmpty else {
                        await onUpdate(update)
                        return
                    }
                    let names = await backend.matchedAttachmentNames(
                        matching: query,
                        account: backend.account,
                        messageIDs: update.headers.map(\.id)
                    )
                    await onUpdate(MailSearchUpdate(
                        headers: update.headers,
                        coverage: .cached,
                        replacesResults: update.replacesResults,
                        isComplete: update.isComplete,
                        attachmentMatchNames: names
                    ))
                    return
                }
                // Hold back `isComplete: true` so offline semantic recall & fusion run ONCE
                // against the authoritative `rawFinal` result at completion rather than repeating
                // folder enumeration and fusion on every intermediate cached page.
                guard !update.isComplete else { return }
                guard !update.headers.isEmpty else {
                    if update.replacesResults {
                        await onUpdate(MailSearchUpdate(
                            headers: [],
                            coverage: .cached,
                            replacesResults: true,
                            isComplete: false
                        ))
                    }
                    return
                }
                let names = await backend.matchedAttachmentNames(
                    matching: query,
                    account: backend.account,
                    messageIDs: update.headers.map(\.id)
                )
                await onUpdate(MailSearchUpdate(
                    headers: update.headers,
                    coverage: .cached,
                    replacesResults: update.replacesResults,
                    isComplete: false,
                    attachmentMatchNames: names
                ))
            }
        }
        if let progressive = backend.extensionService(ProgressiveMailSearching.self) {
            let rawFinal = try await progressive.searchWithProgress(query, sourceID: sourceID, onUpdate: decorated)
            try Task.checkCancellation()
            guard shouldApplyOfflineHybrid else {
                return rawFinal
            }
            let sawServer = await progressiveTracker.sawServerUpdate
            let sawUnverified = await progressiveTracker.sawUnverifiedUpdate
            let cachedMatches = await progressiveTracker.cachedMatches
            let fused = await augmentCachedResultsWithSemanticSearch(
                query: query,
                trimmedText: trimmedText,
                lexicalHeaders: rawFinal,
                cachedMatches: sawServer ? cachedMatches : [],
                backend: backend,
                sourceID: sourceID,
                semanticIndex: semanticIndex,
                expectedGeneration: semanticStartGeneration
            )
            if !sawServer {
                let finalCoverage: MailSearchCoverage = sawUnverified ? .unverified : .cached
                let names: [MessageHeader.ID: String] = if finalCoverage == .cached, !fused.isEmpty {
                    await backend.matchedAttachmentNames(
                        matching: query,
                        account: backend.account,
                        messageIDs: fused.map(\.id)
                    )
                } else {
                    [:]
                }
                await onUpdate(MailSearchUpdate(
                    headers: fused,
                    coverage: finalCoverage,
                    replacesResults: true,
                    isComplete: true,
                    attachmentMatchNames: names
                ))
                return fused
            }
            let serverIDs = Set(rawFinal.map(\.id))
            let addedCachedHits = fused.contains { !serverIDs.contains($0.id) }
            if !addedCachedHits {
                // Switching back from mixed coverage resets the list, so include the full server set.
                let missingFromProgress = await progressiveTracker.serverHeadersMissingFromProgress(in: rawFinal)
                await onUpdate(MailSearchUpdate(
                    headers: missingFromProgress,
                    coverage: .server,
                    replacesResults: false,
                    isComplete: true
                ))
                return fused
            }
            // Cached matches added local-only hits not returned by the server:
            // never mislabel the combined set as pure `.server` coverage.
            let finalCoverage: MailSearchCoverage = rawFinal.isEmpty ? .cached : .unverified
            let names: [MessageHeader.ID: String] = if !fused.isEmpty {
                await backend.matchedAttachmentNames(
                    matching: query,
                    account: backend.account,
                    messageIDs: fused.map(\.id)
                )
            } else {
                [:]
            }
            await onUpdate(MailSearchUpdate(
                headers: fused,
                coverage: finalCoverage,
                replacesResults: true,
                isComplete: true,
                attachmentMatchNames: names
            ))
            return fused
        }
        let rawResults: [MessageHeader]
        if let sourceID {
            rawResults = try await backend.search(query, sourceID: sourceID)
        } else {
            rawResults = try await backend.search(query)
        }
        try Task.checkCancellation()
        let finalResults: [MessageHeader]
        let coverage: MailSearchCoverage = query.execution == .cacheOnly ? .cached : .unverified
        if shouldApplyOfflineHybrid {
            finalResults = await augmentCachedResultsWithSemanticSearch(
                query: query,
                trimmedText: trimmedText,
                lexicalHeaders: rawResults,
                backend: backend,
                sourceID: sourceID,
                semanticIndex: semanticIndex,
                expectedGeneration: semanticStartGeneration
            )
        } else {
            finalResults = rawResults
        }
        let attachmentNames: [MessageHeader.ID: String] = if coverage == .cached, !finalResults.isEmpty {
            await backend.matchedAttachmentNames(
                matching: query,
                account: backend.account,
                messageIDs: finalResults.map(\.id)
            )
        } else {
            [:]
        }
        await onUpdate(MailSearchUpdate(
            headers: finalResults,
            coverage: coverage,
            replacesResults: true,
            isComplete: true,
            attachmentMatchNames: attachmentNames
        ))
        try Task.checkCancellation()
        return finalResults
    }

    /// Runs strictly offline, cache-only semantic retrieval + Reciprocal Rank Fusion over eligible cached headers
    /// while preserving every structured predicate on `query` and excluding Trash/Spam unless explicitly targeted.
    private static func augmentCachedResultsWithSemanticSearch(
        query: SearchQuery,
        trimmedText: String,
        lexicalHeaders: [MessageHeader],
        cachedMatches: [MessageHeader] = [],
        backend: any MailBackend,
        sourceID: MailSourceID?,
        semanticIndex: LocalSemanticSearchIndex,
        expectedGeneration: LocalSemanticSearchIndex.AccountGeneration
    ) async -> [MessageHeader] {
        let folders: [Folder]
        do {
            if let sourceID {
                folders = try await backend.cachedFolders(in: sourceID)
            } else {
                folders = try await backend.cachedFolders()
            }
        } catch {
            // Fail closed: without authoritative folder roles, do not pull extra cached candidates.
            return lexicalHeaders
        }
        let trashSpamFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let explicitTargetScope = query.folderScope
        let explicitlyTargetsTrashOrSpam = explicitTargetScope.map { !$0.isDisjoint(with: trashSpamFolderIDs) } ?? false
        let excludedFolderIDs = explicitlyTargetsTrashOrSpam ? Set<Folder.ID>() : trashSpamFolderIDs

        var excludedMessageIDs: Set<MessageHeader.ID> = []
        if !excludedFolderIDs.isEmpty {
            do {
                excludedMessageIDs = try await withThrowingTaskGroup(of: [MessageHeader.ID].self) { group in
                    for folderID in excludedFolderIDs {
                        group.addTask {
                            let trashQuery = SearchQuery(text: "", folderID: folderID, execution: .cacheOnly)
                            guard let sourceID else { return try await backend.search(trashQuery).map(\.id) }
                            return try await backend.search(trashQuery, sourceID: sourceID).map(\.id)
                        }
                    }
                    return try await group.reduce(into: []) { $0.formUnion($1) }
                }
            } catch {
                // Fail closed: if Trash/Spam membership cannot be enumerated, do not pull extra cached candidates.
                return lexicalHeaders
            }
        }

        // The next typed letter replaces this search. Don't read more mail for the old one.
        guard !Task.isCancelled else { return lexicalHeaders }
        var metadataQuery = query
        metadataQuery.text = ""
        metadataQuery.execution = .cacheOnly

        var candidatePool: [MessageHeader] = []
        if metadataQuery.hasSearchCriteria {
            if let sourceID {
                candidatePool = await (try? backend.search(metadataQuery, sourceID: sourceID)) ?? []
            } else {
                candidatePool = await (try? backend.search(metadataQuery)) ?? []
            }
        } else {
            // Plain free-text queries have no structured metadata predicates once `text` is cleared,
            // so `backend.search(metadataQuery)` returns empty by contract (`query.hasSearchCriteria`).
            // Enumerate eligible cached folders directly under `execution = .cacheOnly` (zero network).
            let eligibleFolders = folders.filter { !excludedFolderIDs.contains($0.id) }
            // The newest 250 are enough, so don't load a whole folder to pick them.
            let bounded = sourceID == nil ? nil : backend.extensionService(BoundedCachedHeaderProviding.self)
            for folder in eligibleFolders {
                guard candidatePool.count < 250 else { break }
                guard !Task.isCancelled else { return lexicalHeaders }
                if let bounded, let sourceID {
                    let newest = try? await bounded.cachedMessageHeaders(
                        in: folder, sourceID: sourceID, limit: 250 - candidatePool.count
                    )
                    candidatePool.append(contentsOf: newest ?? [])
                    continue
                }
                var folderQuery = metadataQuery
                folderQuery.folderID = folder.id
                let page: [MessageHeader]
                if let sourceID {
                    page = await (try? backend.search(folderQuery, sourceID: sourceID)) ?? []
                } else {
                    page = await (try? backend.search(folderQuery)) ?? []
                }
                candidatePool.append(contentsOf: page.prefix(max(0, 250 - candidatePool.count)))
            }
        }

        var headersByID: [MessageHeader.ID: MessageHeader] = [:]
        for header in lexicalHeaders {
            headersByID[header.id] = header
        }
        // Whole-word server searches can miss a sender while typing ("Sun" in "Suno").
        // Keep direct matches from this request, respecting the same exclusions as local recall.
        var matches = lexicalHeaders
        for header in cachedMatches where headersByID[header.id] == nil
            && !excludedFolderIDs.contains(header.folderID) && !excludedMessageIDs.contains(header.id) {
            headersByID[header.id] = header
            matches.append(header)
        }
        var addedCandidates = 0
        for header in candidatePool {
            guard !excludedFolderIDs.contains(header.folderID),
                  !excludedMessageIDs.contains(header.id),
                  metadataQuery.matches(header),
                  headersByID[header.id] == nil
            else { continue }
            headersByID[header.id] = header
            addedCandidates += 1
            if addedCandidates >= 250 { break }
        }
        guard !headersByID.isEmpty else { return lexicalHeaders }

        guard !Task.isCancelled else { return lexicalHeaders }
        let documents: [LocalSemanticSearchDocument] = headersByID.values.map { header in
            let safeSubject = MailboxToolRuntime.redactSignInCodes(header.subject)
            let safeSnippet = MailboxToolRuntime.redactSignInCodes(header.snippet)
            let sender = [header.from.name, header.from.email].compactMap { $0 }.joined(separator: " ")
            return LocalSemanticSearchDocument(
                id: header.id,
                accountID: backend.account.id,
                folderID: header.folderID,
                text: "\(safeSubject) \(sender) \(safeSnippet)"
            )
        }
        let indexed = await semanticIndex.upsert(
            documents,
            forAccountID: backend.account.id,
            expectedGeneration: expectedGeneration
        )
        guard indexed else { return lexicalHeaders }

        let semanticMinimumScore = lexicalHeaders.isEmpty ? 0.22 : 0.32
        let semanticHits = await semanticIndex.search(
            query: trimmedText,
            accountID: backend.account.id,
            excludedFolderIDs: excludedFolderIDs,
            allowedIDs: Set(headersByID.keys),
            limit: max(lexicalHeaders.count + 20, 25),
            minimumScore: semanticMinimumScore
        )
        guard !semanticHits.isEmpty else { return matches }

        let fusedIDs = LocalHybridSearchRanker.reciprocalRankFusion(
            lexicalIDs: matches.map(\.id),
            semanticHits: semanticHits,
            limit: max(matches.count + semanticHits.count, 25)
        )
        return fusedIDs.compactMap { headersByID[$0] }
    }
}

private actor ProgressiveHybridSearchTracker {
    private(set) var sawServerUpdate = false
    private(set) var sawUnverifiedUpdate = false
    private(set) var cachedMatches: [MessageHeader] = []
    private var seenServerIDs = Set<MessageHeader.ID>()

    func recordCachedMatches(_ update: MailSearchUpdate, matching query: PreparedSearchQuery) {
        if update.replacesResults { cachedMatches.removeAll() }
        cachedMatches.append(contentsOf: update.headers.filter { query.matches($0) })
    }

    func markSawUnverifiedUpdate() {
        sawUnverifiedUpdate = true
    }

    func recordServerPage(_ update: MailSearchUpdate) -> MailSearchUpdate? {
        let first = !sawServerUpdate || update.replacesResults
        sawServerUpdate = true
        if update.replacesResults {
            seenServerIDs = []
        }
        for header in update.headers {
            seenServerIDs.insert(header.id)
        }
        guard !cachedMatches.isEmpty else { return nil }
        return MailSearchUpdate(
            headers: first ? update.headers + cachedMatches.filter { !seenServerIDs.contains($0.id) } : update.headers,
            coverage: .unverified,
            replacesResults: first,
            isComplete: false,
            attachmentMatchNames: update.attachmentMatchNames
        )
    }

    func serverHeadersMissingFromProgress(in finalHeaders: [MessageHeader]) -> [MessageHeader] {
        if !cachedMatches.isEmpty { return finalHeaders }
        return finalHeaders.filter { !seenServerIDs.contains($0.id) }
    }
}

extension MailNavigationState {
    /// Keeps the open reader stable until the search has definitive final coverage.
    func installPartialSearchHeaders(_ headers: [MessageHeader]) {
        guard !currentFolderHeaders.sharesRetainedBuffer(with: headers) else { return }
        var merged = headers
        if let selectedHeader {
            let included = Set(headers.map(\.id))
            merged.append(contentsOf: currentFolderHeaders.lazy.filter {
                $0.threadID == selectedHeader.threadID && !included.contains($0.id)
            })
        }
        // Publish once so observers never see the retained thread disappear between pages.
        currentFolderHeaders = merged
    }
}
