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
import BrevDesign
import BrevThemes
import SwiftUI

/// One entry in an editable list of a form: a remove button in front, as in
/// Contacts, and the entry's own controls. The Mac dialogs use `BrevRemovableRow`.
struct RemovableFormRow<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    private let removeLabel: String
    private let onRemove: () -> Void
    private let content: Content

    /// Creates a row.
    /// - Parameters:
    ///   - removeLabel: Already-localized name of the remove button.
    ///   - onRemove: Runs when the remove button is pressed.
    ///   - content: The entry.
    init(removeLabel: String, onRemove: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.removeLabel = removeLabel
        self.onRemove = onRemove
        self.content = content()
    }

    var body: some View {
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
    }
}
#endif
