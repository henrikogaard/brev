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

/// Pure utilities for deriving thread message lists from in-memory headers.
///
/// Thread membership is resolved client-side — no backend fetch required.
/// Headers are already loaded into `MailNavigationState.currentFolderHeaders`.
enum ThreadMessageDerivation {
    /// Returns all headers sharing `threadID`, sorted oldest → newest.
    ///
    /// - Parameters:
    ///   - allHeaders: The full set of headers for the current folder.
    ///   - threadID: The thread to filter to.
    /// - Returns: Filtered and sorted headers, empty if none match.
    static func threadHeaders(
        from allHeaders: [MessageHeader],
        threadID: String
    ) -> [MessageHeader] {
        allHeaders
            .filter { $0.threadID == threadID }
            .sorted { $0.date < $1.date }
    }
}

/// Memoizes the reader's thread derivation: filtering the whole folder and
/// sorting the result on every body evaluation cost O(n) even when neither
/// the headers nor the selected thread changed.
final class ReaderThreadHeadersMemo {
    private var source: [MessageHeader]?
    private var threadID: String?
    private var result: [MessageHeader] = []

    /// Returns the thread's headers, recomputing only when the source array's
    /// backing buffer or the thread changes.
    func headers(in allHeaders: [MessageHeader], threadID: String) -> [MessageHeader] {
        if let source, self.threadID == threadID,
           allHeaders.sharesRetainedBuffer(with: source) {
            return result
        }
        let resolved = ThreadMessageDerivation.threadHeaders(
            from: allHeaders,
            threadID: threadID
        )
        source = allHeaders
        self.threadID = threadID
        result = resolved
        return resolved
    }
}

/// Policy for which card starts expanded in ThreadConversationView.
enum ThreadConversationExpansionPolicy {
    /// Returns the ID of the newest (last) header — the default-expanded card.
    /// Assumes headers are sorted oldest → newest (as returned by ThreadMessageDerivation).
    static func defaultExpandedID(in headers: [MessageHeader]) -> MessageHeader.ID? {
        headers.last?.id
    }

    /// Returns the selected message when it belongs to this thread,
    /// otherwise falls back to the newest message.
    static func expandedID(
        selectedID: MessageHeader.ID?,
        in headers: [MessageHeader]
    ) -> MessageHeader.ID? {
        if let selectedID, headers.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return defaultExpandedID(in: headers)
    }
}

enum ThreadConversationAccessibilityPolicy {
    static func shouldAutoScrollToExpandedMessage(
        autoScrollsToExpandedMessage: Bool,
        isAccessibilitySize: Bool
    ) -> Bool {
        autoScrollsToExpandedMessage && !isAccessibilitySize
    }
}

/// Cached row representation; selection and expansion need only indexed lookups.
struct MessageListSelectionProjection<ID: Hashable> {
    private struct Entry {
        let representativeID: ID
        let expandableThreadKey: String?
    }

    private var entries: [ID: Entry]
    private var representativesByThreadKey: [String: ID]

    init<Row>(
        sourceRows: [Row], visibleRows: [Row],
        id: (Row) -> ID, threadKey: (Row) -> String?,
        canExpand: (String) -> Bool = { _ in true }
    ) {
        let visibleIDs = Set(visibleRows.map(id))
        var representatives: [String: ID] = [:]
        for row in visibleRows {
            if let key = threadKey(row), representatives[key] == nil {
                representatives[key] = id(row)
            }
        }
        var entries: [ID: Entry] = [:]
        entries.reserveCapacity(sourceRows.count)
        for row in sourceRows {
            let rowID = id(row)
            if visibleIDs.contains(rowID) {
                entries[rowID] = Entry(representativeID: rowID, expandableThreadKey: nil)
            } else if let key = threadKey(row), let representative = representatives[key] {
                entries[rowID] = Entry(representativeID: representative,
                                       expandableThreadKey: canExpand(key) ? key : nil)
            }
        }
        self.entries = entries
        representativesByThreadKey = representatives
    }

    /// Incrementally registers newly appended tail rows in O(sourceRows.count).
    mutating func appendTail<Row>(
        sourceRows: [Row],
        visibleRows: [Row],
        id: (Row) -> ID,
        threadKey: (Row) -> String?,
        canExpand: (String) -> Bool = { _ in true }
    ) {
        let visibleIDs = Set(visibleRows.map(id))
        for row in visibleRows {
            if let key = threadKey(row), representativesByThreadKey[key] == nil {
                representativesByThreadKey[key] = id(row)
            }
        }
        for row in sourceRows {
            let rowID = id(row)
            if visibleIDs.contains(rowID) {
                entries[rowID] = Entry(representativeID: rowID, expandableThreadKey: nil)
            } else if let key = threadKey(row), let representative = representativesByThreadKey[key] {
                entries[rowID] = Entry(
                    representativeID: representative,
                    expandableThreadKey: canExpand(key) ? key : nil
                )
            }
        }
    }

    func visibleID(for selectedID: ID?, expandedThreadIDs: Set<String>) -> ID? {
        guard let selectedID, let entry = entries[selectedID] else { return nil }
        if let key = entry.expandableThreadKey, expandedThreadIDs.contains(key) {
            return selectedID
        }
        return entry.representativeID
    }
}

/// Helpers for inline thread expansion in MessageListView.
enum MessageListInlineExpansion {
    /// Toggles the presence of `threadID` in the expansion set.
    static func toggle(threadID: String, in set: inout Set<String>) {
        if set.contains(threadID) {
            set.remove(threadID)
        } else {
            set.insert(threadID)
        }
    }

    /// A separate unfolded reader shows the whole conversation, so only
    /// explicit disclosure taps change the list's expansion state there.
    static func expandIfNeeded(
        threadID: String,
        threadCount: Int,
        isThreadingEnabled: Bool,
        hasUnfoldedReader: Bool = false,
        in set: inout Set<String>
    ) {
        guard !hasUnfoldedReader, isThreadingEnabled, threadCount > 1 else { return }
        set.insert(threadID)
    }

    /// Returns all headers belonging to `threadID`, sorted oldest → newest.
    static func childHeaders(
        for threadID: String,
        excludingParentID parentID: MessageHeader.ID,
        from allHeaders: [MessageHeader]
    ) -> [MessageHeader] {
        ThreadMessageDerivation.threadHeaders(from: allHeaders, threadID: threadID)
            .filter { $0.id != parentID }
    }
}
