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

import Foundation

/// Cache-key lookup shared by parsed IMAP bodies and raw sources.
public protocol IMAPCachedMessageIDProviding: Sendable {
    /// Lists cached keys in one account and folder.
    func cachedMessageIDs(accountID: BrevAccount.ID, folderID: Folder.ID) async -> Set<MessageHeader.ID>
    /// Finds requested keys across folders without reading message payloads.
    func cachedMessageIDs(accountID: BrevAccount.ID, matching candidates: Set<MessageHeader.ID>) async -> Set<MessageHeader.ID>
}

public extension IMAPCachedMessageIDProviding {
    /// Compatibility path for caches with only folder-scoped indexes.
    func cachedMessageIDs(accountID: BrevAccount.ID, matching candidates: Set<MessageHeader.ID>) async -> Set<MessageHeader.ID> {
        let folders = Set(candidates.compactMap { id in id.lastIndex(of: ":").map { String(id[..<$0]) } })
        var found = Set<MessageHeader.ID>()
        for folder in folders {
            guard !Task.isCancelled else { return [] }
            let keys = await cachedMessageIDs(accountID: accountID, folderID: folder)
            found.formUnion(keys.intersection(candidates))
        }
        return found
    }
}
