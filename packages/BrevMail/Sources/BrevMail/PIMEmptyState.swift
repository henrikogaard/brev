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

/// What Calendar, Contacts and Tasks say when their list is empty, with the buttons that can fill it.
///
/// A search without results gets the system's own words instead, which also repeat the search text.
struct PIMEmptyState: View {
    @Environment(\.brevTheme) private var theme

    let symbol: String
    let title: String
    var message: String?
    /// What the user searched for. Empty when nothing is.
    var searchText = ""
    /// Title of the button that makes a new item; `nil` when nothing can be made here.
    var newTitle: String?
    var onNew: () -> Void = {}
    /// Fetches everything again; `nil` when no source can.
    var onSync: (() -> Void)?

    var body: some View {
        Group {
            if searchText.isEmpty {
                ContentUnavailableView {
                    Label(title, systemImage: symbol)
                } description: {
                    if let message { Text(verbatim: message) }
                } actions: {
                    HStack(spacing: BrevSpacing.sm) {
                        if let newTitle {
                            BrevButton(verbatim: newTitle, systemImage: "plus", style: .secondary, action: onNew)
                        }
                        if let onSync {
                            BrevButton(
                                verbatim: String(localized: "Sync Now", bundle: .module),
                                systemImage: "arrow.triangle.2.circlepath", style: .secondary, action: onSync
                            )
                        }
                    }
                }
            } else {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .foregroundStyle(theme.textPrimary.color, theme.textSecondary.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }
}
