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

#if os(iOS)
import BrevThemes
import SwiftUI

public extension View {
    /// The look of the small text above and below a group of rows in a list or form on iPhone and iPad.
    ///
    /// Headings and footnotes share it, so a sheet in the mail window reads like a page in Settings.
    func brevGroupCaption() -> some View {
        modifier(BrevGroupCaption())
    }
}

private struct BrevGroupCaption: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        content
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .textCase(nil)
    }
}
#endif
