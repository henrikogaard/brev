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

enum MessageListRefreshMerge {
    /// A changed first page with a shared row still belongs to the loaded window.
    /// Re-read its lower boundary to distinguish displaced rows from actual removals.
    static func refreshBoundary(
        sameFolder: Bool, paged: Bool, previousIDs: Set<MessageHeader.ID>, refreshedIDs: Set<MessageHeader.ID>,
        previousToken: String?, refreshedToken: String?
    ) -> Bool {
        sameFolder && paged && refreshedToken != nil && !previousIDs.isDisjoint(with: refreshedIDs)
            && (previousIDs != refreshedIDs || previousToken != refreshedToken)
    }

    /// A burst can replace the entire first page before the next refresh.
    /// Keep the reading window and walk forward from the new cursor to fill
    /// the gap. A shift to older mail can instead mean bulk deletion.
    static func displacedWindow(
        sameFolder: Bool, previousIDs: Set<MessageHeader.ID>, refreshedIDs: Set<MessageHeader.ID>,
        previous: [MessageHeader], refreshed: [MessageHeader], next: String?
    ) -> Bool {
        guard sameFolder, next != nil, !previousIDs.isEmpty, previousIDs.isDisjoint(with: refreshedIDs),
              let newest = previous.prefix(previousIDs.count).map(\.date).max(),
              let oldestArrival = refreshed.map(\.date).min() else { return false }
        return oldestArrival >= newest
    }

    /// Follow at most two overlapping pages per action. Keep visited tokens for subsequent manual continuations.
    @MainActor
    static func olderPage(start: String, knownIDs: Set<MessageHeader.ID>, visited: Set<String>, fallbackStart: String? = nil,
                          fetch: (String) async throws -> (headers: [MessageHeader], nextPageToken: String?))
        async throws -> (headers: [MessageHeader], next: String?, lastStart: String, visited: Set<String>) {
        try await olderPage(start: start, containsLoadedID: knownIDs.contains, visited: visited,
                            fallbackStart: fallbackStart, fetch: fetch)
    }

    /// Look up membership in the immutable pre-fetch index. Deduplication
    /// within a page only needs a small set for the returned batch.
    @MainActor
    static func olderPage(start: String, containsLoadedID: (MessageHeader.ID) -> Bool, visited: Set<String>,
                          fallbackStart: String? = nil,
                          fetch: (String) async throws -> (headers: [MessageHeader], nextPageToken: String?))
        async throws -> (headers: [MessageHeader], next: String?, lastStart: String, visited: Set<String>) {
        var tokens = visited
        var token: String? = start
        var lastStart = start
        for step in 0 ..< 2 {
            guard let current = token, tokens.insert(current).inserted else { token = nil; break }
            lastStart = current
            // A stale offset can jump beyond the loaded rows after cumulative deletions.
            // Resume from the refreshed first page if the old tail cannot prove overlap.
            let fallback = step == 0 && current != fallbackStart ? fallbackStart : nil
            let page: (headers: [MessageHeader], nextPageToken: String?)
            do {
                page = try await fetch(current)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                guard let fallback else { throw error }
                tokens.removeAll()
                token = fallback
                continue
            }
            try Task.checkCancellation()
            if let fallback, !page.headers.contains(where: { containsLoadedID($0.id) }) {
                tokens.removeAll()
                token = fallback
                continue
            }
            var seen = Set<MessageHeader.ID>()
            let new = page.headers.filter { !containsLoadedID($0.id) && seen.insert($0.id).inserted }
            token = page.nextPageToken.flatMap { tokens.contains($0) ? nil : $0 }
            if !new.isEmpty { return (new, token, current, tokens) }
        }
        return ([], token, lastStart, tokens)
    }

    /// Merge a freshly fetched first page with the headers already loaded for a
    /// folder.
    ///
    /// - Parameters:
    ///   - refreshedFirstPage: the newly fetched first page of headers.
    ///   - previousLoadedHeaders: headers currently held in memory.
    ///   - previousFirstPageHeaderIDs: ids that made up the prior first page.
    ///   - isSameFolder: whether `previousLoadedHeaders` belong to the same
    ///     folder/account being refreshed. When `false` (a folder or account
    ///     switch) the previous headers are discarded entirely so one mailbox's
    ///     paged-in messages can never bleed into another.
    static func headers(
        refreshedFirstPage: [MessageHeader],
        previousLoadedHeaders: [MessageHeader],
        previousFirstPageHeaderIDs: Set<MessageHeader.ID>,
        isSameFolder: Bool
    ) -> [MessageHeader] {
        guard !refreshedFirstPage.isEmpty else { return [] }
        guard isSameFolder else { return refreshedFirstPage }
        // An unchanged prefix already has the right tail, including any paged-in rows.
        if previousFirstPageHeaderIDs.count == refreshedFirstPage.count,
           previousLoadedHeaders.starts(with: refreshedFirstPage),
           previousFirstPageHeaderIDs == Set(refreshedFirstPage.map(\.id)) {
            return previousLoadedHeaders
        }
        var seenIDs = Set(refreshedFirstPage.map(\.id))
        var merged = refreshedFirstPage
        for header in previousLoadedHeaders
            where !previousFirstPageHeaderIDs.contains(header.id)
            && seenIDs.insert(header.id).inserted {
            merged.append(header)
        }
        return merged
    }

    static func preservingConcurrentAppends(
        refreshedHeaders: [MessageHeader],
        currentLoadedHeaders: [MessageHeader],
        baselineHeaderIDs: Set<MessageHeader.ID>
    ) -> [MessageHeader] {
        var seenIDs = Set(refreshedHeaders.map(\.id))
        var merged = refreshedHeaders
        for header in currentLoadedHeaders
            where !baselineHeaderIDs.contains(header.id)
            && seenIDs.insert(header.id).inserted {
            merged.append(header)
        }
        return merged
    }
}
