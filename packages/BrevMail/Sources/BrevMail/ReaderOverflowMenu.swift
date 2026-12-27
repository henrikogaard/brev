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

/// The message actions of the pushed iPhone reader's ••• menu. The bottom bar
/// already has Archive, Delete, Move and Reply, so the menu starts with what the
/// bar lacks and keeps rarely used actions under More.
struct ReaderOverflowMenu<Item: View, Assist: View, Extras: View>: View {
    let menu: MessageContextMenuPresentation
    @ViewBuilder let item: (MessageContextMenuActionPresentation) -> Item
    /// Ask AI, Translate and, in a conversation, its summary.
    @ViewBuilder let assist: () -> Assist
    /// Goes under More, after the follow-up and planning actions.
    @ViewBuilder let extras: () -> Extras

    var body: some View {
        rows(menu.sections)
        Divider()
        assist()
        Menu {
            rows(menu.overflowSections.prefix(1))
            Divider()
            extras()
            Divider()
            rows(menu.overflowSections.dropFirst())
        } label: {
            Label(String(localized: "More", bundle: .module), systemImage: "ellipsis.circle")
        }
    }

    private func rows(_ sections: some RandomAccessCollection<MessageContextMenuSection>) -> some View {
        let sections = Array(sections)
        return ForEach(sections.indices, id: \.self) { index in
            if index > 0 {
                Divider()
            }
            ForEach(sections[index].actions, id: \.action, content: item)
        }
    }
}
