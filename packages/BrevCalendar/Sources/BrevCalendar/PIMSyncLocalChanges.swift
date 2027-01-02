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

/// What was created, edited or deleted on this device while a provider answered a sync. The answer can be older
/// than these changes, so the sync leaves their items alone.
struct PIMSyncLocalChanges<Item: Equatable> {
    /// Keys of the items that differ between the start and the end of the request.
    let changedKeys: Set<String>
    private let key: (Item) -> String

    init(before: [Item], now: [Item], key: @escaping (Item) -> String) {
        self.key = key
        let before = Dictionary(grouping: before, by: key)
        let now = Dictionary(grouping: now, by: key)
        changedKeys = Set(before.keys).union(now.keys).filter { before[$0] != now[$0] }
    }

    /// Whether the provider also answered with one of these items.
    func overlap(_ keys: [String]) -> Bool {
        keys.contains(where: changedKeys.contains)
    }

    /// The cached items that stay next to the ones the provider sent.
    func kept(
        from current: [Item],
        result: (isFullSnapshot: Bool, keptKeys: [String], upsertedKeys: [String], removedKeys: [String])
    ) -> [Item] {
        let listed = Set(result.keptKeys)
        let replaced = Set(result.upsertedKeys + result.removedKeys)
        return current.filter { item in
            let key = key(item)
            // An item that waits to be sent is in no answer from the provider.
            if changedKeys.contains(key) || PIMOfflineWriteOperation.isOfflinePendingKey(key) { return true }
            return result.isFullSnapshot ? listed.contains(key) : !replaced.contains(key)
        }
    }
}
