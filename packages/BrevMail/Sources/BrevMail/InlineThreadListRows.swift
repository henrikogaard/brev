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

import SwiftUI

/// Position of an inline reply row within its expanded parent thread.
struct InlineThreadChildPosition: Equatable, Sendable {
    let isFirst: Bool
    let isLast: Bool

    static let only = InlineThreadChildPosition(isFirst: true, isLast: true)
}

/// Keeps each message ForEach at one row per element so List can discover IDs
/// without constructing every offscreen parent to look for inline replies.
struct InlineThreadListRows<Item: Identifiable, ParentRow: View, ChildRow: View>: View {
    let items: [Item]
    let hasExpandedThreads: Bool
    let expandedMembers: (Item) -> [Item]
    @ViewBuilder let parentRow: (Item) -> ParentRow
    @ViewBuilder let childRow: (Item, InlineThreadChildPosition) -> ChildRow

    init(
        items: [Item],
        hasExpandedThreads: Bool,
        expandedMembers: @escaping (Item) -> [Item],
        @ViewBuilder parentRow: @escaping (Item) -> ParentRow,
        @ViewBuilder childRow: @escaping (Item, InlineThreadChildPosition) -> ChildRow
    ) {
        self.items = items
        self.hasExpandedThreads = hasExpandedThreads
        self.expandedMembers = expandedMembers
        self.parentRow = parentRow
        self.childRow = childRow
    }

    init(
        items: [Item],
        hasExpandedThreads: Bool,
        expandedMembers: @escaping (Item) -> [Item],
        @ViewBuilder parentRow: @escaping (Item) -> ParentRow,
        @ViewBuilder childRow: @escaping (Item) -> ChildRow
    ) {
        self.init(
            items: items,
            hasExpandedThreads: hasExpandedThreads,
            expandedMembers: expandedMembers,
            parentRow: parentRow,
            childRow: { item, _ in childRow(item) }
        )
    }

    var body: some View {
        ForEach(runs) { run in
            ForEach(run.parents, content: parentRow)
            ForEach(run.children) { entry in
                childRow(entry.item, entry.position)
            }
        }
    }

    struct ChildEntry: Identifiable {
        let item: Item
        let position: InlineThreadChildPosition

        var id: Item.ID { item.id }
    }

    struct Run: Identifiable {
        // A run must never be mistaken for a message by ScrollViewReader.
        enum ID: Hashable {
            case first
            case after(Item.ID)
        }

        let id: ID
        let parents: ArraySlice<Item>
        let children: [ChildEntry]
    }

    var runs: [Run] {
        guard hasExpandedThreads else {
            return [Run(id: .first, parents: items[...], children: [])]
        }
        var result: [Run] = []
        var start = items.startIndex
        var runID = Run.ID.first
        for (index, item) in items.enumerated() {
            let children = expandedMembers(item).filter { $0.id != item.id }
            guard !children.isEmpty else { continue }
            let lastChildIndex = children.count - 1
            let entries = children.enumerated().map { offset, child in
                ChildEntry(
                    item: child,
                    position: InlineThreadChildPosition(
                        isFirst: offset == 0,
                        isLast: offset == lastChildIndex
                    )
                )
            }
            result.append(Run(id: runID, parents: items[start ... index], children: entries))
            runID = .after(item.id)
            start = index + 1
        }
        if start < items.endIndex {
            result.append(Run(id: runID, parents: items[start...], children: []))
        }
        return result
    }
}
