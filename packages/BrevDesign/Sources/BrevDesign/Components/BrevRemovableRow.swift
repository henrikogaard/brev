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

/// One entry in an editable list of a form: the entry's own controls and a
/// remove button, at the trailing edge in a Mac dialog and in front on iPhone
/// and iPad, as in Contacts.
public struct BrevRemovableRow<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    private let removeLabel: String
    private let onRemove: () -> Void
    private let content: Content

    /// Creates a row.
    /// - Parameters:
    ///   - removeLabel: Already-localized name of the remove button, for example
    ///     “Remove reminder”.
    ///   - onRemove: Runs when the remove button is pressed.
    ///   - content: The entry.
    public init(removeLabel: String, onRemove: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.removeLabel = removeLabel
        self.onRemove = onRemove
        self.content = content()
    }

    #if os(iOS)
    public var body: some View {
        HStack(spacing: BrevSpacing.xs) {
            Button(role: .destructive) {
                withAnimation { onRemove() }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(theme.danger.color)
                    .frame(width: 32, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(verbatim: removeLabel))
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The line below starts here for every entry. The system would look for a text to start at.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
    #else
    public var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(removeLabel)
            .accessibilityLabel(Text(verbatim: removeLabel))
        }
    }
    #endif
}
