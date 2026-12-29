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
import Foundation

struct UnifiedInboxPageCursor: Equatable, Sendable {
    let sourceID: MailSourceID
    let inbox: Folder
    let sourceTitle: String
    let sourceSubtitle: String
    let archiveFolder: Folder?
    let backendIdentity: ObjectIdentifier?
    private let firstIDs: Set<MessageHeader.ID>
    private let firstToken: String?
    private(set) var nextPageToken: String?
    private var lastStart: String?
    private(set) var fallback: String?
    private(set) var visited = Set<String>()

    init(
        section: MailSourceSection,
        inbox: Folder,
        nextPageToken: String?,
        supportsAllMailArchive: Bool = false,
        backendIdentity: ObjectIdentifier? = nil,
        firstHeaders: [MessageHeader] = []
    ) {
        self.backendIdentity = backendIdentity
        firstIDs = Set(firstHeaders.map(\.id))
        firstToken = nextPageToken
        sourceID = section.id
        self.inbox = inbox
        sourceTitle = section.title
        sourceSubtitle = section.subtitle
        archiveFolder = MailArchiveFolderPolicy.resolve(
            in: section.folders,
            supportsAllMailArchive: supportsAllMailArchive
        )
        self.nextPageToken = nextPageToken
    }

    func belongs(to section: MailSourceSection, backend: any MailBackend) -> Bool {
        guard section.id == sourceID, ObjectIdentifier(backend) == backendIdentity else { return false }
        guard let current = section.folders.first(where: { $0.role == .inbox }) else {
            return section.loadError != nil
        }
        return current.id == inbox.id
    }

    func advanced(to next: String?, lastStart: String, visited: Set<String>) -> Self {
        var cursor = self
        cursor.nextPageToken = next
        cursor.lastStart = lastStart
        cursor.visited = visited
        cursor.fallback = nil
        return cursor
    }

    /// Keep the cursor even after exhaustion. An arrival can move the last
    /// visible header onto a second page, including in a previously short inbox.
    func merging(
        _ first: [MessageHeader], with previous: Self?, loaded: [MessageHeader],
        fetch: (String) async throws -> (headers: [MessageHeader], nextPageToken: String?)
    ) async throws -> (cursor: Self, headers: [MessageHeader]) {
        var seen = Set<MessageHeader.ID>()
        var headers = first.filter { seen.insert($0.id).inserted }
        guard let previous, previous.sourceID == sourceID, previous.inbox.id == inbox.id,
              previous.backendIdentity == backendIdentity, !loaded.isEmpty else {
            return (self, headers)
        }
        guard let firstToken else { return (self, headers == loaded ? loaded : headers) }
        var cursor = self
        if firstIDs == previous.firstIDs, firstToken == previous.firstToken {
            cursor.nextPageToken = previous.nextPageToken
            cursor.lastStart = previous.lastStart
            cursor.visited = previous.visited
            cursor.fallback = previous.fallback
            if previous.nextPageToken == nil, let start = previous.lastStart {
                cursor.nextPageToken = start
                cursor.fallback = firstToken
                cursor.visited = []
            }
            // The retained buffer lets the UI skip replacing and sorting an
            // entire source when the refreshed prefix is unchanged.
            if loaded.starts(with: headers) { return (cursor, loaded) }
        } else {
            let overlaps = !firstIDs.isDisjoint(with: previous.firstIDs)
            if !previous.firstIDs.isSubset(of: firstIDs) {
                // Confirm displaced rows before discarding the old prefix. A
                // failed boundary leaves this source's entire window untouched.
                let boundary = try await fetch(firstToken)
                try Task.checkCancellation()
                headers.append(contentsOf: boundary.headers.filter { seen.insert($0.id).inserted })
                cursor = advanced(to: boundary.nextPageToken == firstToken ? nil : boundary.nextPageToken,
                                  lastStart: firstToken, visited: [firstToken])
                if boundary.nextPageToken == nil { return (cursor, headers) }
            }
            if overlaps, let start = previous.lastStart {
                // Replay the tail once to handle shifting offset-based pages.
                // A stale token can fall back to the fresh first-page boundary.
                cursor.nextPageToken = start
                cursor.lastStart = start
                cursor.fallback = firstToken
                cursor.visited = []
            }
            // Disjoint pages can mean a burst larger than a page. Keep the
            // older window reachable while filling the gap from the new token.
            if overlaps { seen.formUnion(previous.firstIDs) }
        }
        headers.append(contentsOf: loaded.filter { seen.insert($0.id).inserted })
        return (cursor, headers)
    }

    func items(from headers: [MessageHeader]) -> [UnifiedInboxItem] {
        headers.map {
            UnifiedInboxItem(
                sourceID: sourceID,
                folder: inbox,
                header: $0,
                sourceTitle: sourceTitle,
                sourceSubtitle: sourceSubtitle,
                archiveFolder: archiveFolder
            )
        }
    }
}

enum UnifiedInboxPagination {
    static func sortedItems(_ items: [UnifiedInboxItem]) -> [UnifiedInboxItem] {
        items.sorted { $0.header.date > $1.header.date }
    }

    /// The network path has already excluded known IDs per source. Sort
    /// only the incoming page and merge it into the existing chronological
    /// window. A quiet account can have older rows than a busy account's
    /// next page, so blindly appending every result is incorrect.
    static func mergePage(_ additions: [UnifiedInboxItem], into existing: [UnifiedInboxItem])
        -> (items: [UnifiedInboxItem], tailOnly: Bool) {
        guard !additions.isEmpty else { return (existing, true) }
        let page = sortedItems(additions)
        guard let oldest = existing.last, let newest = page.first else { return (page, true) }
        if existing.indices.dropFirst().contains(where: { existing[$0].header.date > existing[$0 - 1].header.date }) {
            return (sortedItems(existing + page), false)
        }
        if oldest.header.date >= newest.header.date {
            return (existing + page, oldest.header.date > newest.header.date)
        }
        var merged = [UnifiedInboxItem]()
        merged.reserveCapacity(existing.count + page.count)
        var cursor = 0
        for item in page {
            let start = cursor
            while cursor < existing.count, existing[cursor].header.date >= item.header.date {
                cursor += 1
            }
            merged.append(contentsOf: existing[start ..< cursor])
            merged.append(item)
        }
        merged.append(contentsOf: existing[cursor...])
        return (merged, false)
    }

    static func appendUniquePage(
        _ pageItems: [UnifiedInboxItem],
        to existingItems: [UnifiedInboxItem]
    ) -> [UnifiedInboxItem] {
        var seenIDs = Set(existingItems.map(\.id))
        let additions = pageItems.filter { seenIDs.insert($0.id).inserted }
        if additions.isEmpty { return sortedItems(existingItems) }
        return mergePage(additions, into: existingItems).items
    }

    static func preservingConcurrentItems(
        _ currentItems: [UnifiedInboxItem],
        in loadedItems: [UnifiedInboxItem],
        from sourceIDs: Set<MailSourceID>,
        baselineItemIDs: Set<String> = []
    ) -> [UnifiedInboxItem] {
        let concurrentItems = currentItems.filter {
            sourceIDs.contains($0.sourceID) && !baselineItemIDs.contains($0.id)
        }
        if concurrentItems.isEmpty { return sortedItems(loadedItems) }
        return appendUniquePage(concurrentItems, to: loadedItems)
    }

    static func shouldLoadMore(
        visibleIndex: Int,
        visibleCount: Int,
        hasMore: Bool,
        isLoadingMore: Bool,
        searchText: String
    ) -> Bool {
        guard hasMore,
              !isLoadingMore,
              searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              visibleIndex >= 0,
              visibleIndex < visibleCount
        else {
            return false
        }
        return visibleIndex >= visibleCount - 8
    }
}
