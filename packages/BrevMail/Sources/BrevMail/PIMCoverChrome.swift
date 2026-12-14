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

import BrevThemes
import SwiftUI

/// The navigation-bar Done button the Calendar, Contacts and Tasks covers
/// share on iOS (audit findings P1 and P2).
///
/// It sits at the trailing end like the Settings sheet's Done, and uses the
/// primary text colour so it passes contrast on every theme; the tint
/// accent did not.
struct PIMDoneButton: View {
    @Environment(\.brevTheme) private var theme

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Done", bundle: .module)
                .foregroundStyle(theme.textPrimary.color)
        }
    }
}

/// Grids need seven readable days. Lists share more of the window with
/// the selected record. Keep native split-view resizing within both ranges.
enum PIMColumnLayout {
    case calendarGrid, agenda, contacts, tasks

    #if os(macOS)
    func widths(in width: CGFloat) -> MailPaneColumnWidth {
        switch self {
        case .calendarGrid:
            let detail = min(480, max(340, width * 0.30))
            return MailPaneColumnWidth(
                minimum: max(300, width - max(400, width * 0.34)),
                ideal: max(300, width - detail),
                maximum: max(300, width - 320)
            )
        case .agenda, .contacts, .tasks:
            let proportion: CGFloat = self == .contacts ? 0.34 : 0.43
            let minimum: CGFloat = self == .contacts ? 240 : 300
            return MailPaneColumnWidth(
                minimum: max(minimum, width * (proportion - 0.05)),
                ideal: max(minimum, width * proportion),
                maximum: max(minimum, min(width - 360, width * 0.55))
            )
        }
    }
    #endif
}

/// A disconnected cover needs one full-width setup page with its notices and
/// Settings action. Once connected, Done belongs to the detail toolbar and
/// also to the list when it is the only page visible on a compact display.
struct PIMNavigation<ListColumn: View, Detail: View>: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @Binding var preferredCompactColumn: NavigationSplitViewColumn
    let layout: PIMColumnLayout
    let hasSources: Bool
    let onDismiss: (() -> Void)?
    @ViewBuilder let list: () -> ListColumn
    @ViewBuilder let detail: () -> Detail

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if hasSources {
            NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
                list().toolbar {
                    if horizontalSizeClass == .compact { done }
                }
            } detail: {
                detail().toolbar { done }
            }
        } else {
            NavigationStack {
                list()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { done }
            }
        }
    }

    @ToolbarContentBuilder
    private var done: some ToolbarContent {
        if let onDismiss {
            ToolbarItem(placement: .topBarTrailing) {
                PIMDoneButton(action: onDismiss)
            }
        }
    }
    #else
    @Environment(\.brevWorkspace) private var workspace

    var body: some View {
        GeometryReader { proxy in
            let inset = workspace == nil ? 0 : BrevSectionSwitcher.desktopHeight
            NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
                list()
                    .padding(.bottom, inset)
                    .brevMailPaneColumnWidth(layout.widths(in: proxy.size.width))
            } detail: {
                detail()
                    .padding(.bottom, columnVisibility == .detailOnly ? inset : 0)
            }
        }
    }
    #endif
}

/// Adds the search field only while it has something to search.
///
/// A surface without a connected source has nothing to filter.
struct PIMSearchableModifier: ViewModifier {
    @Binding var text: String
    let prompt: String
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $text, prompt: prompt)
        } else {
            content
        }
    }
}

extension View {
    /// Themes an editor sheet presented from a PIM cover the way every other
    /// iOS sheet is themed. macOS editors keep their current presentation.
    @ViewBuilder
    func pimEditorSheetAppearance(_ theme: BrevTheme) -> some View {
        #if os(iOS)
        brevSheetAppearance(theme)
        #else
        self
        #endif
    }
}
