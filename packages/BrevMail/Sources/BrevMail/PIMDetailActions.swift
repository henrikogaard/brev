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
            HStack(spacing: BrevSpacing.sm) { buttons }
                .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: BrevSpacing.sm) { buttons }
                .labelStyle(.titleOnly)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: BrevSpacing.sm) { buttons }
        }
        .buttonStyle(.plain)
        .brevFont(.subheadline)
        .foregroundStyle(theme.textPrimary.color)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var buttons: some View {
        if let onEdit {
            Button(action: onEdit) {
                label(String(localized: "Edit", bundle: .module), "pencil")
                    .foregroundStyle(theme.semanticAccent.color)
                    .fontWeight(.semibold)
            }
        }
        if let onDelete {
            Button(role: .destructive, action: onDelete) {
                label(String(localized: "Delete", bundle: .module), "trash")
                    .foregroundStyle(theme.danger.color)
            }
        }
        #if os(iOS)
        if let link {
            Button { PIMDeepLinkCopy.copy(link) } label: {
                label(String(localized: "Copy Link", bundle: .module), "link")
            }
            .accessibilityHint(linkHint)
        }
        #endif
    }

    private func label(_ title: String, _ image: String) -> some View {
        Label(title, systemImage: image)
            .padding(.horizontal, BrevSpacing.md)
        #if os(iOS)
            .frame(minHeight: 44)
        #else
            .frame(minHeight: 32)
        #endif
            .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md))
            .contentShape(Rectangle())
    }
}

extension View {
    /// Puts the link of an event, contact or task in a menu beside its title on
    /// the Mac. iOS keeps Copy Link among the buttons below.
    @ViewBuilder
    func pimDetailMenu(link: URL?, hint: String = "") -> some View {
        #if os(macOS)
        if let link {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                frame(maxWidth: .infinity, alignment: .leading)
                PIMDetailMenu(link: link, linkHint: hint)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PIMDetailMenu: View {
    @Environment(\.brevTheme) private var theme
    let link: URL
    let linkHint: String

    var body: some View {
        Menu {
            Button { PIMDeepLinkCopy.copy(link) } label: {
                Label(String(localized: "Copy Link", bundle: .module), systemImage: "link")
            }
            .accessibilityHint(linkHint)
        } label: {
            Image(systemName: "ellipsis.circle")
                .brevFont(.body, desktopSize: 16)
                .foregroundStyle(theme.textSecondary.color)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "More actions", bundle: .module))
        .accessibilityLabel(String(localized: "More actions", bundle: .module))
    }
}
#endif
