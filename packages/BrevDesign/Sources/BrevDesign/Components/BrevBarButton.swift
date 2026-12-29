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

public extension View {
    /// Gives a button or menu in a bar on iPhone and iPad the text colour, like the system's own Back and Search
    /// beside it.
    ///
    /// The accent is left for what the page is there for: New Message, Save, Done, or a filter that is on.
    /// Toolbars on the Mac are not changed.
    func brevBarButton() -> some View {
        modifier(BrevBarButtonModifier())
    }
}

private struct BrevBarButtonModifier: ViewModifier {
    #if os(iOS)
    @Environment(\.brevTheme) private var theme
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content.tint(theme.textPrimary.color)
        #else
        content
        #endif
    }
}
