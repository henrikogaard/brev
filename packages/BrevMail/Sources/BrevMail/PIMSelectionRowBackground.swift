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
import SwiftUI

/// The rounded selection fill shared by the PIM lists
/// (calendar agenda, contacts, tasks) so they match the mail list's
/// selection instead of the system accent List highlight. It has no bar at
/// the leading edge, where an agenda row has the colour of its calendar.
struct PIMSelectionRowBackground: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    let isSelected: Bool

    private var selectionEdge: Color? {
        #if os(macOS)
        let active = controlActiveState != .inactive
        #else
        let active = true
        #endif
        return BrevSelectionPalette(theme: theme, isActive: active)
            .edge(in: theme, increasedContrast: contrast == .increased)?.color
    }

    private var selection: Color {
        #if os(macOS)
        MailAccentHierarchyPolicy.macOSSelectionFill(
            isFocused: controlActiveState != .inactive, in: theme, fallback: theme.selection.color
        )
        #else
        MailAccentHierarchyPolicy.iOSSidebarSelectionFill(in: theme)
        #endif
    }

    var body: some View {
        if isSelected {
            let chrome = MessageListRowSelectionChrome.current
            let shape = RoundedRectangle(cornerRadius: chrome.cornerRadius, style: .continuous)
            shape.fill(selection)
                .overlay {
                    if let selectionEdge { shape.strokeBorder(selectionEdge) }
                }
                .padding(.horizontal, chrome.horizontalInset)
                .padding(.vertical, chrome.verticalInset)
                .allowsHitTesting(false)
        } else {
            Color.clear
        }
    }
}
