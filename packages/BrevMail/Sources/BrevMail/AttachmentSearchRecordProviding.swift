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

/// Supplies cached attachment metadata for the All Attachments surface.
/// Implementations MUST be read-only and MUST NOT trigger downloads or
/// network calls (ADR-0041).
protocol AttachmentSearchRecordProviding: Sendable {
    func visitRecords(_ receive: ([AttachmentSearchRecord]) async -> Void) async

    /// Message IDs whose indexed attachment *content* matches `query`
    /// (ADR-0078 §5). Read-only and cache-only; default returns empty for
    /// providers without an attachment index.
    func attachmentContentMatchedMessageIDs(
        query: String,
        candidates: [AttachmentSearchRecord]
    ) async -> Set<SourceMessageID>
}

extension AttachmentSearchRecordProviding {
    func attachmentRecords() async -> [AttachmentSearchRecord] {
        var records: [AttachmentSearchRecord] = []
        await visitRecords { records.append(contentsOf: $0) }
        return records
    }

    func attachmentContentMatchedMessageIDs(
        query: String,
        candidates: [AttachmentSearchRecord]
    ) async -> Set<SourceMessageID> {
        _ = query
        _ = candidates
        return []
    }
}

/// Fixed records, for previews and snapshot tests.
struct StubAttachmentSearchRecordProvider: AttachmentSearchRecordProviding {
    let records: [AttachmentSearchRecord]
    func visitRecords(_ receive: ([AttachmentSearchRecord]) async -> Void) async { await receive(records) }
}
