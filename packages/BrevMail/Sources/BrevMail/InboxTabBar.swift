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

import BrevDesign
import BrevThemes
import SwiftUI

/// The row of tabs over an inbox: People and Updates, or the mail categories.
enum InboxCategoryBarPresentation {
    /// The least height of the row. On iPhone it grows with the text size.
    static func height(platform: MessageListSearchFieldPlatform) -> CGFloat {
        switch platform {
        case .iOS: 44
        case .macOS: 34
        }
    }

    /// The text size of a tab.
    static var font: BrevFont {
        #if os(iOS)
        .subheadline
        #else
        .callout
        #endif
    }
}

extension View {
    /// Gives a row of tabs over an inbox its height, background and bottom line.
    func inboxTabBar() -> some View {
        modifier(InboxTabBarModifier())
    }
}

private struct InboxTabBarModifier: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        bar(content)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(BrevSeparator.color(for: theme))
                    .frame(height: 0.5)
            }
            .mailDenseListChromeDynamicType()
    }

    private func bar(_ content: Content) -> some View {
        #if os(iOS)
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: InboxCategoryBarPresentation.height(platform: .iOS))
            .background(BrevWindowSurfaceBackground(role: .content))
        #else
        content
            .frame(height: InboxCategoryBarPresentation.height(platform: .macOS))
        #endif
    }
}
