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

#if os(macOS)
/// One choice in a Mac dialog where picking a row finishes the task, such as a
/// time to snooze until or a folder to move to. The whole row is the button and
/// lights up under the pointer.
///
/// iOS shows the same choices as rows in an inset-grouped list, so this type is
/// macOS only.
public struct BrevChoiceRow: View {
    /// The room for the symbol, the same in every row.
    public static let iconWidth: CGFloat = 24
    /// Where the title starts, for content that belongs under a row.
    public static var titleInset: CGFloat { BrevSpacing.sm + iconWidth + BrevSpacing.sm }

    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    private let title: String
    private let systemImage: String
    private let iconColor: Color?
    private let detail: String?
    private let disclosure: Bool?
    private let isHighlighted: Bool
    private let action: () -> Void

    /// Creates a row from already-localized text.
    /// - Parameters:
    ///   - title: Names the choice.
    ///   - systemImage: SF Symbol before the title.
    ///   - iconColor: The symbol's colour when it means something. The accent otherwise.
    ///   - detail: What tells the choice apart, for example the time or the parent folder.
    ///   - disclosure: Set for a row that opens something under it: whether it is open.
    ///   - isHighlighted: Marks the row that Return picks.
    ///   - action: Runs when the row is clicked.
    public init(
        title: String,
        systemImage: String,
        iconColor: Color? = nil,
        detail: String? = nil,
        disclosure: Bool? = nil,
        isHighlighted: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.iconColor = iconColor
        self.detail = detail
        self.disclosure = disclosure
        self.isHighlighted = isHighlighted
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: systemImage)
                    .foregroundStyle(iconColor ?? theme.accent.color)
                    .frame(width: Self.iconWidth)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: BrevSpacing.sm)
                if let detail {
                    Text(verbatim: detail)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityHidden(true)
                }
                if let disclosure {
                    Image(systemName: disclosure ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, BrevSpacing.sm)
            .frame(minHeight: 34)
            .background {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(isHighlighted ? theme.selection.color : theme.textPrimary.color.opacity(isHovered ? 0.06 : 0))
            }
            .contentShape(Rectangle())
        }
        .brevPlainButtonStyle()
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}
#endif
