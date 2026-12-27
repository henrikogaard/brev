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

/// Production `CachedAttachmentEnumerating` for the All Attachments surface.
///
/// For each visible source it asks the owning `MailBackend` for the messages
/// it has already cached with attachments (`visitCachedAttachmentMessages`, a
/// read-only, cache-only seam — ADR-0044) and maps them to
/// `CachedAttachmentSource` values, tagging each with its source identity and
/// folder name. It never triggers a download or network call.
struct BackendCachedAttachmentEnumerator: CachedAttachmentEnumerating {
    let backends: [any MailBackend]
    let sourceSections: [MailSourceSection]

    func visitBatches(_ receive: ([CachedAttachmentSource]) async -> Void) async {
        let aliases = FolderAliasPreferencesStorage.load()
        for section in sourceSections {
            guard !Task.isCancelled else { return }
            guard let backend = backends.first(where: { $0.account.id == section.account.id }) else { continue }
            var batch: [CachedAttachmentSource] = []
            await backend.visitCachedAttachmentMessages(in: section.folders, sourceID: section.id) { message in
                batch.append(CachedAttachmentSource(
                    sourceID: section.id, sourceName: section.mailbox.displayName,
                    folderName: FolderAliasPreferencesPolicy.displayName(
                        for: message.folder, sourceID: section.id, preferences: aliases
                    ),
                    header: message.header, attachments: message.body.attachments
                ))
                if batch.count == 32 {
                    await receive(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !Task.isCancelled, !batch.isEmpty { await receive(batch) }
        }
    }
}
