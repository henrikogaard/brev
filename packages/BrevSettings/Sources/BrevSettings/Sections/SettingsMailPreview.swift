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

import BrevAvatars
import BrevDesign
import BrevThemes
import SwiftUI

/// Local sample mail makes theme, text, and density choices visible immediately.
struct SettingsMailPreview: View {
    @Environment(\.brevTheme) private var theme
    @SectionFontFamily(.messageList) private var listFamily
    /// Scales the preview's chosen point size and avatar with Dynamic Type,
    /// so the preview follows the same text styles as the real list.
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 30
    #else
    private var avatarSize: CGFloat { settings.listDensity.avatarSize }
    #endif
    var settings: MailboxViewSettings = .defaults

    var body: some View {
        #if os(iOS)
        Group {
            sample(sender: String(localized: "Alex Morgan", bundle: .module),
                   subject: String(localized: "Plans for the weekend", bundle: .module), selected: true)
            sample(sender: String(localized: "Design team", bundle: .module),
                   subject: String(localized: "Updated project notes", bundle: .module), selected: false)
        }
        #else
        macBody
        #endif
    }

    private var macBody: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text("Mail preview", bundle: .module)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
            VStack(spacing: 0) {
                sample(sender: String(localized: "Alex Morgan", bundle: .module),
                       subject: String(localized: "Plans for the weekend", bundle: .module), selected: true)
                sample(sender: String(localized: "Design team", bundle: .module),
                       subject: String(localized: "Updated project notes", bundle: .module), selected: false)
            }
            .padding(.vertical, BrevSpacing.xxs)
            .background(theme.bgPrimary.color)
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .strokeBorder(theme.border.color, lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func sample(sender: String, subject: String, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            if settings.showSenderAvatars {
                avatar(for: sender)
                #if os(macOS)
                    // As in the list: the circle can have the selection's own colour.
                    .overlay {
                        if selected {
                            Circle().strokeBorder(
                                BrevSelectionPalette(theme: theme).detail.color.opacity(0.45), lineWidth: 1
                            )
                        }
                    }
                #endif
            }
            VStack(alignment: .leading, spacing: settings.listDensity == .compact ? BrevSpacing.xxs : BrevSpacing.xs) {
                Text(sender)
                    .font(listFamily.font(size: senderSize * typeScale, weight: .semibold))
                Text(subject)
                    .font(listFamily.font(size: subjectSize * typeScale, weight: .medium))
                if settings.previewLineCount.rawValue > 0 {
                    Text("Thanks for the update. I'll send the details before our next meeting.", bundle: .module)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(settings.previewLineCount.rawValue)
                }
            }
            .font(listFamily.font(size: previewSize * typeScale))
            Spacer(minLength: 0)
            Text("10:30", bundle: .module).brevFont(.footnote).foregroundStyle(theme.textSecondary.color)
        }
        .foregroundStyle(theme.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, verticalPadding)
        #if os(iOS)
            .background(selected ? theme.selection.color : theme.bgPrimary.color)
            .overlay(alignment: .leading) {
                if selected {
                    Rectangle().fill(theme.textPrimary.color).frame(width: 2)
                }
            }
            .listRowInsets(EdgeInsets())
        #else
            // The real list's selected row: an inset rounded fill, no accent bar.
            .background {
                ZStack {
                    theme.bgPrimary.color
                    if selected {
                        RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                            .fill(BrevSelectionPalette(theme: theme).background.color)
                            .padding(.horizontal, BrevSpacing.xxs)
                    }
                }
            }
        #endif
    }

    @ViewBuilder
    private func avatar(for sender: String) -> some View {
        #if os(iOS)
        Text(String(sender.prefix(1)))
            .brevFont(.body)
            .frame(width: avatarSize, height: avatarSize)
            .background(theme.bgTertiary.color, in: Circle())
        #else
        // The list's initials avatar: a theme palette swatch with a readable initial.
        let palette = theme.avatarPalette
        let swatch = palette.isEmpty
            ? theme.accent
            : palette[InitialsAvatar.colorIndex(email: sender, paletteCount: palette.count)]
        let foreground = theme.avatarForeground(on: swatch).color
        Text(InitialsAvatar.initials(displayName: sender, email: sender))
            .font(.system(size: avatarSize * 0.42, weight: .semibold, design: .rounded))
            .foregroundStyle(foreground)
            .frame(width: avatarSize, height: avatarSize)
            .background(swatch.color, in: Circle())
        #endif
    }

    #if os(macOS)
    private var senderSize: CGFloat { settings.textSize.bodyPointSize }
    private var subjectSize: CGFloat { settings.textSize.listTitlePointSize }
    private var previewSize: CGFloat { settings.textSize.listDetailPointSize }
    #else
    private var senderSize: CGFloat { settings.textSize.listTitlePointSize + 3 }
    private var subjectSize: CGFloat { settings.textSize.listDetailPointSize + 2 }
    private var previewSize: CGFloat { subjectSize }
    #endif

    private var verticalPadding: CGFloat {
        switch settings.listDensity {
        case .compact: 6
        case .comfortable: 10
        case .spacious: 14
        }
    }
}
