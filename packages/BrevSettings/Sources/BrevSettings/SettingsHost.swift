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

/// The window around Settings when Settings is a section of the mail window
/// and not a window of its own.
@MainActor
public struct SettingsHost {
    /// Dresses one column of the split view like the window's other sections.
    public typealias Column = @MainActor (AnyView) -> AnyView

    let backTitle: String
    let back: @MainActor () -> Void
    let sidebarColumn: Column
    let detailColumn: Column

    /// - Parameters:
    ///   - backTitle: Where `back` leads, such as "Mail". The sidebar's first row shows it.
    ///   - back: Leaves Settings.
    ///   - sidebarColumn: Gives the sidebar the window's surface, width and room for its section switcher.
    ///   - detailColumn: Gives the page the window's surface.
    public init(
        backTitle: String,
        back: @escaping @MainActor () -> Void,
        sidebarColumn: @escaping Column,
        detailColumn: @escaping Column
    ) {
        self.backTitle = backTitle
        self.back = back
        self.sidebarColumn = sidebarColumn
        self.detailColumn = detailColumn
    }
}
#endif
