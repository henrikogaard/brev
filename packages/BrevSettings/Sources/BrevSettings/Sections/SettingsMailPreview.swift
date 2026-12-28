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

/// Sample mail that shows a change to the message list right away. The Mac needs none:
/// its own window shows the change.
struct SettingsMailPreview: View {
    @Environment(\.brevTheme) private var theme
    @SectionFontFamily(.messageList) private var listFamily
    /// Scales the preview's chosen point size and avatar with Dynamic Type,
    /// so the preview follows the same text styles as the real list.
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 30
    var settings: MailboxViewSettings = .defaults

    var body: some View {
        Group {
            sample(sender: String(localized: "Alex Morgan", bundle: .module),
                   subject: String(localized: "Plans for the weekend", bundle: .module), selected: true)
            sample(sender: String(localized: "Design team", bundle: .module),
                   subject: String(localized: "Updated project notes", bundle: .module), selected: false)
        }
    }

    private func sample(sender: String, subject: String, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            if settings.showSenderAvatars {
                Text(String(sender.prefix(1)))
                    .brevFont(.body)
                    .frame(width: avatarSize, height: avatarSize)
                    .background(theme.bgTertiary.color, in: Circle())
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
            .font(listFamily.font(size: subjectSize * typeScale))
            Spacer(minLength: 0)
            Text("10:30", bundle: .module).brevFont(.footnote).foregroundStyle(theme.textSecondary.color)
        }
        .foregroundStyle(theme.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, verticalPadding)
        .background {
            // The shape of a selected row in the list itself.
            if selected {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(theme.selection.color)
                    .padding(.horizontal, BrevSpacing.xs)
                    .padding(.vertical, BrevSpacing.xxs)
            }
        }
        .background(theme.bgPrimary.color)
        .listRowInsets(EdgeInsets())
    }

    private var senderSize: CGFloat { settings.textSize.listTitlePointSize + 3 }
    private var subjectSize: CGFloat { settings.textSize.listDetailPointSize + 2 }

    private var verticalPadding: CGFloat {
        switch settings.listDensity {
        case .compact: 6
        case .comfortable: 10
        case .spacious: 14
        }
    }
}
#endif
