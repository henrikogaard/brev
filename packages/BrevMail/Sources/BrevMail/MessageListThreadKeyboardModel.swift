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

/// One row the message-list arrow keys can land on, in displayed order.
struct MessageListKeyboardRow<ID: Hashable>: Equatable {
    let id: ID
    /// The thread a top-level row's disclosure toggles. Nil for single
    /// messages and for inline child rows.
    let threadKey: String?
    /// The parent row of an inline child row; nil for top-level rows.
    let parentID: ID?
}

/// What a bare ← or → press does in the message list.
enum MessageListThreadKeyAction<ID: Hashable>: Equatable {
    case select(ID)
    case expand(threadKey: String)
    case collapse(threadKey: String)
}

/// Arrow-key stepping and inline-thread disclosure for the macOS message
/// lists, over the rows as displayed: parents in list order, each expanded
/// thread's other messages (oldest first) right after its parent. Pure, so
/// the folder list and All Inboxes share one tested rule set.
struct MessageListThreadKeyboardModel<ID: Hashable> {
    let rows: [MessageListKeyboardRow<ID>]
    let expandedThreadKeys: Set<String>
    private let positions: [ID: Int]

    init(rows: [MessageListKeyboardRow<ID>], expandedThreadKeys: Set<String>) {
        self.rows = rows
        self.expandedThreadKeys = expandedThreadKeys
        positions = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
    }

    /// Builds the displayed order the way `InlineThreadListRows` renders it.
    /// - Parameters:
    ///   - threadKey: The row's thread key when it can expand (threading on and
    ///     more than one message), otherwise nil.
    ///   - members: Every message of a thread, oldest first; the parent is skipped.
    static func flattened<Item>(
        parents: [Item],
        expandedThreadKeys: Set<String>,
        id: (Item) -> ID,
        threadKey: (Item) -> String?,
        members: (String) -> [Item]
    ) -> Self {
        var rows: [MessageListKeyboardRow<ID>] = []
        rows.reserveCapacity(parents.count)
        var expanded = Set<String>()
        for parent in parents {
            let parentID = id(parent)
            let key = threadKey(parent)
            rows.append(MessageListKeyboardRow(id: parentID, threadKey: key, parentID: nil))
            guard let key, expandedThreadKeys.contains(key) else { continue }
            expanded.insert(key)
            for member in members(key) where id(member) != parentID {
                rows.append(MessageListKeyboardRow(id: id(member), threadKey: nil, parentID: parentID))
            }
        }
        return Self(rows: rows, expandedThreadKeys: expanded)
    }

    /// The row after or before `id`. With no row selected, or one that is not
    /// displayed, ↓ starts at the top and ↑ at the bottom. Nil past either end.
    func adjacent(to id: ID?, forward: Bool) -> ID? {
        guard let id, let index = positions[id] else { return forward ? rows.first?.id : rows.last?.id }
        let next = index + (forward ? 1 : -1)
        return rows.indices.contains(next) ? rows[next].id : nil
    }

    /// The row Home, End, Page Up or Page Down lands on.
    func target(for command: MessageListKeyCommand, from id: ID?) -> ID? {
        let current = id.flatMap { positions[$0] }
        return MessageListKeyboardNavigation.targetIndex(for: command, current: current, count: rows.count)
            .map { rows[$0].id }
    }

    /// → expands a collapsed multi-message thread; anywhere else it does nothing.
    func rightArrowAction(from id: ID?) -> MessageListThreadKeyAction<ID>? {
        guard let row = row(for: id), let key = row.threadKey, !expandedThreadKeys.contains(key) else { return nil }
        return .expand(threadKey: key)
    }

    /// ← on a child row moves to its parent; on an expanded parent it collapses the thread.
    func leftArrowAction(from id: ID?) -> MessageListThreadKeyAction<ID>? {
        guard let row = row(for: id) else { return nil }
        if let parentID = row.parentID { return .select(parentID) }
        guard let key = row.threadKey, expandedThreadKeys.contains(key) else { return nil }
        return .collapse(threadKey: key)
    }

    private func row(for id: ID?) -> MessageListKeyboardRow<ID>? {
        guard let id, let index = positions[id] else { return nil }
        return rows[index]
    }
}
