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

/// UID lists from recent `UID SEARCH` commands, so that the pages after the
/// first do not download the list of the whole folder again.
///
/// Within one UIDVALIDITY a UID is never reused and new mail always gets a
/// higher one. A saved list can therefore only name messages that are gone
/// since, never miss an older one in the folder.
struct IMAPUIDSnapshotCache: Sendable {
    struct Key: Hashable, Sendable {
        let folderPath: String
        let uidValidity: Int
        let criteria: [IMAPSearchToken]
    }

    struct Page: Equatable, Sendable {
        /// The newest UIDs of the page's range, in ascending order.
        let uids: [Int]
        /// Whether there are matching UIDs below `uids`.
        let hasOlder: Bool
    }

    private struct Entry: Sendable {
        let key: Key
        /// Ascending. RFC 3501 UIDs are 32 bits, which halves the size of a large folder's list.
        let uids: [UInt32]
        /// The list has every match below this UID and says nothing about UIDs from here up.
        let upperBound: Int
    }

    private let maximumEntryCount: Int
    private let maximumUIDCount: Int
    /// Least recently used first.
    private var entries: [Entry] = []

    /// The defaults hold a search across several folders and at most 2 MB.
    init(maximumEntryCount: Int = 8, maximumUIDCount: Int = 500_000) {
        self.maximumEntryCount = maximumEntryCount
        self.maximumUIDCount = maximumUIDCount
    }

    /// Returns the `limit` newest UIDs below `boundary`, or `nil` when no saved list covers them.
    mutating func page(for key: Key, before boundary: Int, limit: Int) -> Page? {
        guard let index = entries.firstIndex(where: { $0.key == key }),
              boundary <= entries[index].upperBound
        else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)

        var end = 0
        var upper = entry.uids.count
        while end < upper {
            let middle = (end + upper) / 2
            if Int(entry.uids[middle]) < boundary {
                end = middle + 1
            } else {
                upper = middle
            }
        }
        let start = max(0, end - limit)
        return Page(uids: entry.uids[start ..< end].map(Int.init), hasOlder: start > 0)
    }

    /// Saves every match below `boundary`, or every match in the folder without
    /// one. `uids` must be ascending. A list over the size limit is not saved.
    mutating func store(_ uids: [Int], below boundary: Int?, for key: Key) {
        remove(key)
        guard uids.count <= maximumUIDCount, let newest = uids.last else { return }
        let compact = uids.compactMap { UInt32(exactly: $0) }
        guard compact.count == uids.count else { return }
        entries.append(Entry(key: key, uids: compact, upperBound: boundary ?? newest + 1))
        while entries.count > maximumEntryCount
            || entries.reduce(0, { $0 + $1.uids.count }) > maximumUIDCount {
            entries.removeFirst()
        }
    }

    mutating func remove(_ key: Key) {
        entries.removeAll { $0.key == key }
    }

    /// Drops the folder's lists from before its UIDs were reassigned.
    mutating func removeOtherGenerations(than key: Key) {
        entries.removeAll { $0.key.folderPath == key.folderPath && $0.key.uidValidity != key.uidValidity }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
