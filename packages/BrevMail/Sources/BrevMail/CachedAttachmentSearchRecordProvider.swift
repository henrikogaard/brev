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

/// Cache metadata without the message body or attachment bytes.
struct CachedAttachmentSource: Sendable {
    let sourceID: MailSourceID
    let sourceName: String
    let folderName: String
    let header: MessageHeader
    let attachments: [Attachment]
}

/// Read-only enumeration of cached messages that have a cached body.
/// Implementations MUST NOT trigger downloads or network (ADR-0041).
protocol CachedAttachmentEnumerating: Sendable {
    func visitBatches(_ receive: ([CachedAttachmentSource]) async -> Void) async
}

/// Derives `[AttachmentSearchRecord]` from cached message bodies, excluding inline parts.
struct CachedAttachmentSearchRecordProvider: AttachmentSearchRecordProviding {
    let enumerator: any CachedAttachmentEnumerating
    /// Optional local-index lookup for attachment *content* matches (ADR-0078).
    /// Must be cache-only; nil leaves the filter metadata-only.
    typealias ContentMatcher = @Sendable (String, MailSourceID, [MessageHeader.ID]) async -> Set<MessageHeader.ID>
    let contentMatcher: ContentMatcher?

    init(
        enumerator: any CachedAttachmentEnumerating,
        contentMatcher: ContentMatcher? = nil
    ) {
        self.enumerator = enumerator
        self.contentMatcher = contentMatcher
    }

    /// Keep metadata and local content lookup on the same set of account backends.
    init(backends: [any MailBackend], sourceSections: [MailSourceSection]) {
        enumerator = BackendCachedAttachmentEnumerator(backends: backends, sourceSections: sourceSections)
        let indexingBackends = backends.filter { $0.extendedCapabilities.contains(.localAttachmentIndex) }
        guard !indexingBackends.isEmpty else {
            contentMatcher = nil
            return
        }
        contentMatcher = { @Sendable query, source, messageIDs in
            guard let backend = indexingBackends.first(where: { $0.account.id == source.accountID }) else { return [] }
            let names = await backend.matchedAttachmentNames(
                matching: SearchQuery(text: query, execution: .cacheOnly),
                account: backend.account,
                messageIDs: messageIDs
            )
            return Set(names.keys)
        }
    }

    func attachmentContentMatchedMessageIDs(
        query: String,
        candidates: [AttachmentSearchRecord]
    ) async -> Set<SourceMessageID> {
        await matchedIDs(query: query, candidateMessageIDs: candidates.lazy.map(\.sourceMessageID))
    }

    func matchedIDs(query: String, candidateMessageIDs: some Sequence<SourceMessageID>) async -> Set<SourceMessageID> {
        guard let contentMatcher, !query.isEmpty else { return [] }
        var matches = Set<SourceMessageID>()
        for (source, candidates) in Dictionary(grouping: Set(candidateMessageIDs), by: \.sourceID) {
            guard !Task.isCancelled else { return [] }
            let hits = await contentMatcher(query, source, candidates.map(\.messageID))
            matches.formUnion(candidates.filter { hits.contains($0.messageID) })
        }
        return matches
    }

    func visitRecords(_ receive: ([AttachmentSearchRecord]) async -> Void) async {
        await enumerator.visitBatches { batch in
            guard !Task.isCancelled else { return }
            let records = batch.flatMap { item in
                item.attachments
                    .filter { !$0.isInline }
                    .map { attachment in
                        AttachmentSearchRecord(
                            sourceID: item.sourceID,
                            sourceName: item.sourceName,
                            header: item.header,
                            folderName: item.folderName,
                            attachment: attachment,
                            bodyCacheState: .cached,
                            contentIndexState: .notIndexed
                        )
                    }
            }
            if !records.isEmpty { await receive(records) }
        }
    }
}
