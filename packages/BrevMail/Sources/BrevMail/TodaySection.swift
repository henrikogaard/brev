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

/// The one thing a heading on the Today page can do, at its trailing edge.
struct TodaySectionLink {
    let title: String
    /// What VoiceOver says when the title alone doesn't name the section.
    var spokenTitle: String?
    let action: () -> Void
}

/// A group on the Today page: a heading with a count, over a card of rows.
/// Every group has the same edges, so the page reads as one list.
struct TodaySection<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let count: Int?
    private let link: TodaySectionLink?
    private let content: Content

    /// Creates a group.
    /// - Parameters:
    ///   - title: Already-localized heading.
    ///   - count: How many there are, also when the card shows fewer.
    ///   - link: Shown at the trailing edge of the heading.
    ///   - content: The rows, with a ``TodayRowDivider`` between them.
    init(_ title: String, count: Int? = nil, link: TodaySectionLink? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.link = link
        self.content = content()
    }

    #if os(macOS)
    private let headingFont = BrevFont.callout
    private let headingHeight: CGFloat = 24
    #else
    private let headingFont = BrevFont.subheadline
    private let headingHeight = BrevHitTarget.minimum
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: BrevSpacing.sm) {
                HStack(spacing: BrevSpacing.xs) {
                    Text(verbatim: title)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textSecondary.color)
                    if let count {
                        Text(count, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textTertiary.color)
                    }
                }
                .brevFont(headingFont)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let link { linkButton(link) }
            }
            .frame(minHeight: headingHeight)
            .padding(.bottom, BrevSpacing.xs)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .brevQuietSurface(cornerRadius: BrevRadius.lg)
        }
    }

    private func linkButton(_ link: TodaySectionLink) -> some View {
        #if os(macOS)
        BrevButton(verbatim: link.title, style: .tertiary, size: .compact, action: link.action)
            // The text ends where the card does. The button's own margin hangs outside.
            .padding(.trailing, -BrevSpacing.md)
            .accessibilityLabel(Text(verbatim: link.spokenTitle ?? link.title))
        #else
        Button(action: link.action) {
            Text(verbatim: link.title)
                .brevFont(headingFont)
                .foregroundStyle(theme.semanticAccent.color)
                .frame(minHeight: headingHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: link.spokenTitle ?? link.title))
        #endif
    }
}

/// The line between two rows of a ``TodaySection``. It starts where the text does.
struct TodayRowDivider: View {
    @ScaledMetric(relativeTo: .body) private var pictureSize = TodayRowMetrics.pictureSize

    var body: some View {
        BrevDivider().padding(.leading, BrevSpacing.md + pictureSize + BrevSpacing.md)
    }
}

/// Rows of the same kind, with a line between them.
struct TodayRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ForEach(items) { item in
            row(item)
            if item.id != items.last?.id { TodayRowDivider() }
        }
    }
}

enum TodayRowMetrics {
    /// The picture at the start of a row, before it grows with the text size.
    static let pictureSize: CGFloat = 28
}

/// What a row on the Today page looks like: a picture, a title over one line of
/// detail, and a time or a button at the end.
struct TodayRow<Picture: View, Accessory: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var pictureSize = TodayRowMetrics.pictureSize

    let title: String
    var isStrong = false
    var detail: Text?
    /// Stands after the detail, or under it when there is no room.
    var secondDetail: Text?
    /// How many lines the title and the detail may take each.
    var lineLimit = 1
    @ViewBuilder let picture: Picture
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: BrevSpacing.md) {
            picture
                .frame(width: pictureSize, height: pictureSize)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    text
                    accessory
                }
            } else {
                text
                Spacer(minLength: 0)
                accessory
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .frame(maxWidth: .infinity, minHeight: BrevHitTarget.minimum, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            if !title.isEmpty {
                Text(verbatim: title)
                    .brevFont(.body)
                    .fontWeight(isStrong ? .semibold : .regular)
                    .foregroundStyle(theme.textPrimary.color)
            }
            if let detail {
                FactPair(first: detail, second: secondDetail)
                #if os(macOS)
                    .brevFont(.callout)
                #else
                    .brevFont(.subheadline)
                #endif
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : lineLimit)
        .multilineTextAlignment(.leading)
    }
}

/// A symbol in a round field, where a row about a person has their picture.
struct TodayRowSymbol: View {
    @Environment(\.brevTheme) private var theme

    let systemImage: String
    /// Set when the row asks for attention.
    var tint: Color?

    var body: some View {
        Image(systemName: systemImage)
        #if os(macOS)
            .font(.system(size: 13, weight: .medium))
        #else
            .font(.subheadline.weight(.medium))
        #endif
            .foregroundStyle(tint ?? theme.textSecondary.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((tint ?? theme.textPrimary.color).opacity(tint == nil ? 0.07 : 0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

/// The time at the end of a row.
struct TodayRowTime: View {
    @Environment(\.brevTheme) private var theme

    let text: String

    var body: some View {
        Text(verbatim: text)
            .brevFont(.caption)
            .monospacedDigit()
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize()
    }
}

/// Fills a pressed or pointed-at row from edge to edge of its card.
struct TodayRowButtonStyle: ButtonStyle {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(fill(isPressed: configuration.isPressed))
            .onHover { isHovered = $0 }
    }

    private func fill(isPressed: Bool) -> Color {
        if isSelected { return theme.selection.color }
        return theme.textPrimary.color.opacity(isPressed ? 0.1 : isHovered ? 0.05 : 0)
    }
}
