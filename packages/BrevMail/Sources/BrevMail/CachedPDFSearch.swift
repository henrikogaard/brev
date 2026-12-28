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

enum CachedPDFClause {
    static let pattern = #"(?<!\S)(?:(?:with|has|med|har)\s+(?:(?:a|en)\s+)?)?pdf(?:s|-vedlegg)?(?=\s|$)"#
    static var title: String { String(localized: "Has PDF, on this device", bundle: .module) }
}

/// File type is proven by cached attachment metadata, independently of the header's attachment hint.
enum CachedPDFSearch {
    enum SearchError: LocalizedError {
        case requiresLocalSearch

        var errorDescription: String? {
            String(localized: "Brev finds PDFs only in downloaded mail. Search on this device instead.", bundle: .module)
        }
    }

    static func headers(backend: any MailBackend, query: SearchQuery, folders: [Folder],
                        sourceID: MailSourceID?) async throws -> [MessageHeader] {
        guard query.execution != .serverOnly else { throw SearchError.requiresLocalSearch }
        try Task.checkCancellation()
        let selected = folders.filter { query.folderScope?.contains($0.id) ?? true }
        let messages: [CachedAttachmentMessage]
        if let sourceID {
            messages = await backend.cachedAttachmentMessages(in: selected, sourceID: sourceID)
        } else {
            messages = await backend.cachedAttachmentMessages(in: selected)
        }
        try Task.checkCancellation()
        guard !messages.isEmpty, !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return matches(messages, query: query)
        }
        // Only the backend's existing cache search knows which body, filename, or indexed content matched.
        var lookup = query
        lookup.execution = .cacheOnly
        if lookup.hasAttachments == true { lookup.hasAttachments = nil }
        let indexed: [MessageHeader]
        if let sourceID {
            indexed = try await backend.search(lookup, sourceID: sourceID)
        } else {
            indexed = try await backend.search(lookup)
        }
        try Task.checkCancellation()
        let ids = Set(indexed.map(\.id))
        var structuredOnly = lookup
        structuredOnly.text = ""
        let matched = messages.filter { ids.contains($0.header.id) || lookup.matches($0.header) }
        return matches(matched, query: structuredOnly)
    }

    /// Intersects candidate list items with source-scoped cached PDF matches,
    /// resolving any explicit folder phrase against every matching folder in `folders`.
    static func filterItems(
        _ items: [UnifiedInboxItem],
        plan: NaturalLanguageSearchPlan,
        backend: any MailBackend,
        folders: [Folder],
        sourceID: MailSourceID
    ) async throws -> [UnifiedInboxItem] {
        guard plan.searchesCachedPDFs else { return items }
        guard !items.isEmpty else { return [] }
        let matchedIDs: Set<MessageHeader.ID>
        if let folderPhrase = plan.folderPhrase {
            let matchingFolders = folders.filter { $0.role == folderPhrase.role }
            guard !matchingFolders.isEmpty else { return [] }
            var unionIDs: Set<MessageHeader.ID> = []
            for folder in matchingFolders {
                var folderQuery = plan.query
                folderQuery.folderID = folder.id
                let pdfs = try await headers(
                    backend: backend,
                    query: folderQuery,
                    folders: [folder],
                    sourceID: sourceID
                )
                unionIDs.formUnion(pdfs.map(\.id))
            }
            matchedIDs = unionIDs
        } else {
            let pdfs = try await headers(
                backend: backend,
                query: plan.query,
                folders: folders,
                sourceID: sourceID
            )
            matchedIDs = Set(pdfs.map(\.id))
        }
        return items.filter { matchedIDs.contains($0.header.id) }
    }

    static func matches(_ messages: [CachedAttachmentMessage], query: SearchQuery) -> [MessageHeader] {
        var remaining = query
        if remaining.hasAttachments == true { remaining.hasAttachments = nil }
        var seen: Set<MessageHeader.ID> = []
        return messages.compactMap { message in
            guard remaining.matches(message.header),
                  message.body.attachments.contains(where: { !$0.isInline && AttachmentSearchFileType.pdf.matches($0) }),
                  seen.insert(message.header.id).inserted else { return nil }
            return message.header
        }.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }
}
