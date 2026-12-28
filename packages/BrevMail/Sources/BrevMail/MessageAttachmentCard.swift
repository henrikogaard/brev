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
import Foundation
import SwiftUI

/// Text for a macOS attachment card (#306 slice 4, part 2).
enum MessageAttachmentCardPresentation {
    /// "PDF · 240 KB": the file extension as a kind, then the size. Names
    /// without a short extension show the size only.
    static func subtitle(filename: String, sizeText: String) -> String {
        let ext = (filename as NSString).pathExtension
        // A kind is short, alphanumeric and has a letter, so "v1.2" or
        // "backup-2026" are not mistaken for one.
        let isPlausibleKind = !ext.isEmpty && ext.count <= 5
            && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && ext.contains(where: \.isLetter)
            && !(filename as NSString).deletingPathExtension.isEmpty
        guard isPlausibleKind else { return sizeText }
        return [ext.uppercased(), sizeText].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// What kind of file an attachment is, as a symbol on a small tile. The reader
/// and All Attachments share it.
struct AttachmentTypeTile: View {
    @Environment(\.brevTheme) private var theme
    #if os(macOS)
    @ScaledMetric(relativeTo: .callout) private var fullSide: CGFloat = 32
    #else
    @ScaledMetric(relativeTo: .callout) private var fullSide: CGFloat = 40
    #endif
    let filename: String
    /// For something whose name does not say what it is.
    var symbolName: String?
    /// Smaller than on a card, for a row with one line.
    var side: CGFloat?
    /// Swaps shades, so the tile stays visible on a card that is lit up.
    var isOnHighlight = false

    var body: some View {
        Image(systemName: symbolName ?? MessageAttachmentsSection.fileTypeSymbol(for: filename))
            .foregroundStyle(theme.textSecondary.color)
            .frame(width: side ?? fullSide, height: side ?? fullSide)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                    .fill(isOnHighlight ? theme.bgSecondary.color : theme.bgTertiary.color)
            )
            .accessibilityHidden(true)
    }
}

#if os(iOS)
/// One attachment in a message on iPhone and iPad. Tapping it opens a preview;
/// holding it, or the ••• button, offers the rest.
struct MessageAttachmentRow: View {
    @Environment(\.brevTheme) private var theme
    let name: String
    let subtitle: String
    let isDownloading: Bool
    let primaryAction: MessageAttachmentActionPresentation?
    let overflowActions: [MessageAttachmentActionPresentation]
    let onAction: (MessageAttachmentActionKind) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if let primaryAction { onAction(primaryAction.kind) }
            } label: {
                HStack(spacing: BrevSpacing.md) {
                    AttachmentTypeTile(filename: name)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                        Text(verbatim: subtitle)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, BrevSpacing.sm)
                .padding(.leading, BrevSpacing.sm)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(primaryAction?.isDisabled ?? true)
            .accessibilityHint(primaryAction?.title ?? "")
            if isDownloading {
                ProgressView()
                    .frame(width: BrevHitTarget.minimum, height: BrevHitTarget.minimum)
            } else {
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: BrevHitTarget.minimum, height: BrevHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "More attachment actions", bundle: .module))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .fill(theme.bgSecondary.color)
        )
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
        .contextMenu {
            if let primaryAction { item(primaryAction) }
            menuItems
        }
    }

    private var menuItems: some View {
        ForEach(overflowActions) { item($0) }
    }

    private func item(_ action: MessageAttachmentActionPresentation) -> some View {
        Button {
            onAction(action.kind)
        } label: {
            Label(action.title, systemImage: action.systemImage)
        }
        .disabled(action.isDisabled)
    }
}
#endif

/// One attachment as a card: a file-type icon, the name, "kind · size", the
/// primary action and a ••• menu with the rest. The reader wraps it with the
/// macOS pointer interactions (hover, double-click to open, drag out).
struct MessageAttachmentCard: View {
    let name: String
    let subtitle: String
    let isHovered: Bool
    let isDownloading: Bool
    let primaryAction: MessageAttachmentActionPresentation?
    let overflowActions: [MessageAttachmentActionPresentation]
    let onAction: (MessageAttachmentActionKind) -> Void

    @Environment(\.brevTheme) private var theme

    /// Columns for a grid of cards: as many as leave room for a file name.
    static let gridColumns = [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: BrevSpacing.sm)]

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            AttachmentTypeTile(filename: name, isOnHighlight: isHovered)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: name)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: subtitle)
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if isDownloading {
                ProgressView()
                    .controlSize(.small)
            } else if let primaryAction {
                BrevIconButton(
                    systemName: primaryAction.systemImage,
                    verbatimLabel: primaryAction.title,
                    macHitSize: 26
                ) {
                    onAction(primaryAction.kind)
                }
                .disabled(primaryAction.isDisabled)
            }
            Menu {
                ForEach(overflowActions) { action in
                    Button {
                        onAction(action.kind)
                    } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .disabled(action.isDisabled)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            #endif
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(String(localized: "More attachment actions", bundle: .module))
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .fill(isHovered ? theme.bgTertiary.color : theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .stroke(theme.border.color, lineWidth: 0.5)
        )
    }
}
