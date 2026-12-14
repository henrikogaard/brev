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

/// Shared action order and wrapping for events, contacts and tasks.
struct PIMDetailActions: View {
    @Environment(\.brevTheme) private var theme
    let onEdit: (() -> Void)?
    let onDelete: (() -> Void)?
    let link: URL?
    var linkHint = ""

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.lg) { buttons }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: BrevSpacing.sm) { buttons }
        }
        .buttonStyle(.plain)
        .brevFont(.subheadline)
        .foregroundStyle(theme.semanticAccent.color)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var buttons: some View {
        if let onEdit {
            Button(action: onEdit) {
                label(String(localized: "Edit", bundle: .module), "pencil")
            }
        }
        if let onDelete {
            Button(role: .destructive, action: onDelete) {
                label(String(localized: "Delete", bundle: .module), "trash")
                    .foregroundStyle(theme.danger.color)
            }
        }
        if let link {
            Button { PIMDeepLinkCopy.copy(link) } label: {
                label(String(localized: "Copy Link", bundle: .module), "link")
            }
            .accessibilityHint(linkHint)
        }
    }

    private func label(_ title: String, _ image: String) -> some View {
        Label(title, systemImage: image)
        #if os(iOS)
            .frame(minHeight: 44)
        #endif
            .contentShape(Rectangle())
    }
}
