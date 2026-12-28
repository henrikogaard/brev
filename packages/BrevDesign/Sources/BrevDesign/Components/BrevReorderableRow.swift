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

#if os(macOS)
import SwiftUI

public extension View {
    /// Lets a row be dragged onto another row of the same list to take its place.
    ///
    /// Give the row a menu with Move Up and Move Down too, for the keyboard and
    /// VoiceOver.
    /// - Parameters:
    ///   - id: Tells the rows apart, also from the rows of other lists.
    ///   - isTargeted: Set while something is held over the row, so it can show that.
    ///   - onDrop: Runs with the `id` of the row that was dropped on this one.
    func brevReorderableRow(
        id: String,
        isTargeted: Binding<Bool>,
        onDrop: @escaping (String) -> Void
    ) -> some View {
        contentShape(Rectangle())
            .draggable(ReorderableRowDrag.prefix + id)
            .dropDestination(for: String.self) { items, _ in
                guard let moved = items.first.flatMap(ReorderableRowDrag.rowID), moved != id else { return false }
                onDrop(moved)
                return true
            } isTargeted: { isTargeted.wrappedValue = $0 }
    }
}

/// Tells a dragged row apart from other text that can be dropped.
private enum ReorderableRowDrag {
    static let prefix = "brev.row.v1:"

    static func rowID(in text: String) -> String? {
        text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
    }
}
#endif
