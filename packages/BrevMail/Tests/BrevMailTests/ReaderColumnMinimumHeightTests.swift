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
import AppKit
import BrevBackend
@testable import BrevMail
import SwiftUI
import Testing

/// Regression tests for #407: Brev quit at launch in English on macOS 27
/// when the empty reader asked AppKit for more height than the window had.
@MainActor
@Suite("Reader column minimum height")
struct ReaderColumnMinimumHeightTests {
    /// The content's height for a zero proposal, which is what a split-view
    /// column's hosting view turns into its minimum-height constraint.
    private func minimumHeight(of view: some View) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: .zero).height
    }

    @Test("the column can shrink even when its content requires 800 points")
    func tallContentDoesNotSetColumnMinimum() {
        // Recreate the height seen in #407 without depending on how the
        // current placeholder wraps or switches to scrolling at zero width.
        let tallContent = Color.clear.frame(height: 800)
        #expect(minimumHeight(of: tallContent) == 800)
        #expect(minimumHeight(of: tallContent.brevMailPaneFlexibleHeight()) <= 1)
    }

    @Test("the empty reader column reports no minimum height to AppKit")
    func readerColumnHasNoMinimumHeight() {
        let reader = MessageDetailView(backend: MockBackend(), header: nil)
            .brevMailPaneFlexibleHeight()
        #expect(minimumHeight(of: reader) <= 1)
    }
}
#endif
