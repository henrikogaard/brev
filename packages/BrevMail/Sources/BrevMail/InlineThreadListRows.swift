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

/// Keeps each message ForEach at one row per element so List can discover IDs
/// without constructing every offscreen parent to look for inline replies.
struct InlineThreadListRows<Item: Identifiable, ParentRow: View, ChildRow: View>: View {
    let items: [Item]
    let hasExpandedThreads: Bool
    let expandedMembers: (Item) -> [Item]
    @ViewBuilder let parentRow: (Item) -> ParentRow
    @ViewBuilder let childRow: (Item) -> ChildRow

    var body: some View {
        ForEach(runs) { run in
            ForEach(run.parents, content: parentRow)
            ForEach(run.children, content: childRow)
        }
    }

    struct Run: Identifiable {
        // A run must never be mistaken for a message by ScrollViewReader.
        enum ID: Hashable {
            case first
            case after(Item.ID)
        }

        let id: ID
        let parents: ArraySlice<Item>
        let children: [Item]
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
            result.append(Run(id: runID, parents: items[start ... index], children: children))
            runID = .after(item.id)
            start = index + 1
        }
        if start < items.endIndex {
            result.append(Run(id: runID, parents: items[start...], children: []))
        }
        return result
    }
}
