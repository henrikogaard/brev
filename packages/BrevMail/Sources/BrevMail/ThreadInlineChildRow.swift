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
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// Shared selection metrics for inline thread rows.
enum ThreadInlineChildRowPresentation {
    static let selectionCornerRadius = BrevRadius.md
    static let selectionHorizontalInset = BrevSpacing.xxs
}

/// An indented child row shown inside the message list when a thread is expanded inline.
///
/// Tapping the row calls `onSelect`. The row is visually lighter than a top-level
/// `MessageListRow` to indicate subordinate status.
struct ThreadInlineChildRow: View {
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    private var selectionPalette: MailSelectionPalette {
        #if os(macOS)
        // Same focused-pane tint contract as the parent MessageListRow —
        // an expanded child demotes when the list loses keyboard focus.
        MailSelectionPalette(
            theme: theme,
            isActive: controlActiveState != .inactive && isFocusedPane
        )
        #else
        MailSelectionPalette(theme: theme)
        #endif
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @ScaledMetric(relativeTo: .caption) private var metadataScale: CGFloat = 1
    #endif

    private var usesAccessibilityLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var senderPointSize: CGFloat {
        #if os(iOS)
        (textSize.listTitlePointSize + 3) * textScale
        #else
        textSize.listTitlePointSize
        #endif
    }

    private var previewPointSize: CGFloat {
        #if os(iOS)
        (textSize.listDetailPointSize + 2) * textScale
        #else
        max(12, textSize.captionPointSize)
        #endif
    }

    private var datePointSize: CGFloat {
        #if os(iOS)
        max(12, textSize.captionPointSize) * metadataScale
        #else
        max(12, textSize.captionPointSize)
        #endif
    }

    // Read from the environment so locale/time-zone overrides reach the row
    // and snapshots stay deterministic, matching MessageListRow.
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    let header: MessageHeader
    let isSelected: Bool
    /// macOS: whether the owning list column holds keyboard focus —
    /// mirrors `MessageListRow.isFocusedPane`.
    var isFocusedPane = true
    let onSelect: () -> Void
    /// Mailbox typography preferences, matching `MessageListRow` so expanded
    /// thread children honor the same font family, text size, and density.
    var fontFamily: MailboxFontFamily = .system
    var textSize: MailboxTextSize = .medium
    var density: MailboxListDensity = .comfortable
    /// "Now" for the relative date label. Injectable so snapshots don't
    /// drift as wall-clock time passes the fixture date.
    var referenceDate = Date()

    var body: some View {
        HStack(alignment: usesAccessibilityLayout ? .top : .center, spacing: BrevSpacing.sm) {
            // Unread indicator — labelled so the combined row element
            // announces the state instead of a bare dot being skipped.
            // Diameter matches the parent row's dot so children align to
            // the same dot column; the child indent lives on the avatar.
            Circle()
            #if os(iOS)
                .fill(header.isRead ? Color.clear : MailAccentHierarchyPolicy.iOSUnreadIndicatorColor(in: theme))
                .frame(width: max(8, 8 * textScale), height: max(8, 8 * textScale))
            #else
                .fill(header.isRead ? Color.clear : theme.textPrimary.color)
                .frame(width: 8, height: 8)
            #endif
                .accessibilityLabel(String(localized: "Unread", bundle: .module))
                .accessibilityHidden(header.isRead)

            // Sender avatar — slightly smaller than the top-level row to keep
            // the subordinate hierarchy, but still density-driven. The leading
            // padding is the child indent (HStack spacing already adds .sm).
            if !usesAccessibilityLayout {
                BrevAvatarView(
                    email: header.from.email,
                    displayName: header.from.name,
                    size: max(20, density.avatarSize - 8)
                )
                .padding(.leading, BrevSpacing.xl - BrevSpacing.sm)
            }

            // Sender + snippet
            VStack(alignment: .leading, spacing: 2) {
                let identityLayout = usesAccessibilityLayout
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
                    : AnyLayout(HStackLayout())
                identityLayout {
                    Text(header.from.name ?? header.from.email)
                    #if os(iOS)
                        .font(fontFamily.font(
                            size: senderPointSize,
                            weight: MessageListSenderPresentation.fontWeight(
                                isRead: header.isRead,
                                usesUnreadDot: true
                            )
                        ))
                    #else
                        .font(fontFamily.font(
                            size: senderPointSize,
                            weight: MessageListSenderPresentation.fontWeight
                        ))
                    #endif
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(usesAccessibilityLayout ? nil : 1)

                    if !usesAccessibilityLayout { Spacer() }

                    Text(dateLabel)
                        .font(fontFamily.font(size: datePointSize))
                        .foregroundStyle(isSelected ? selectionPalette.detail.color : theme.textTertiary.color)
                }

                Text(MessageListPresentation.previewText(from: header.snippet, subject: header.subject))
                    .font(fontFamily.font(size: previewPointSize))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(usesAccessibilityLayout ? 2 : 1)
            }
        }
        .padding(.vertical, usesAccessibilityLayout ? BrevSpacing.md : density.verticalPadding * 0.75)
        .padding(.horizontal, BrevSpacing.md)
        .background(rowBackground)
        #if os(macOS)
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1).fill(selectionPalette.indicator.color)
                        .frame(width: 2).padding(.vertical, BrevSpacing.xs)
                        .padding(.leading, ThreadInlineChildRowPresentation.selectionHorizontalInset)
                }
            }
        #endif
            .contentShape(Rectangle())
            .onTapGesture { onSelect() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Relative label via the shared list formatter instead of SwiftUI's
    /// live `.relative` text style: deterministic under test, and the same
    /// wording as the top-level row. Stays relative pending ADR-0054's
    /// decision on the arrival timestamp format.
    private var dateLabel: String {
        Self.dateLabel(
            for: header,
            referenceDate: referenceDate,
            calendar: calendar,
            locale: locale,
            timeZone: timeZone
        )
    }

    /// Static so tests can pin every input; the view passes its environment.
    static func dateLabel(
        for header: MessageHeader,
        referenceDate: Date,
        calendar: Calendar,
        locale: Locale,
        timeZone: TimeZone
    ) -> String {
        MessageListDatePresentation.label(
            for: header.date,
            showsAbsoluteArrivalTime: false,
            relativeStyle: MessageListDatePresentation.rowStyle,
            referenceDate: referenceDate,
            calendar: calendar,
            locale: locale,
            timeZone: timeZone
        )
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            #if os(iOS)
            let chrome = MessageListRowSelectionChrome.resolve(platform: .iPhone)
            RoundedRectangle(
                cornerRadius: chrome.cornerRadius,
                style: .continuous
            )
            .fill(MailAccentHierarchyPolicy.iOSMessageListSelectionFill(
                in: theme,
                fallback: selectionPalette.background.color
            ))
            .padding(.horizontal, chrome.horizontalInset)
            .padding(.vertical, chrome.verticalInset)
            #else
            RoundedRectangle(
                cornerRadius: ThreadInlineChildRowPresentation.selectionCornerRadius,
                style: .continuous
            )
            .fill(selectionPalette.background.color)
            .padding(.horizontal, ThreadInlineChildRowPresentation.selectionHorizontalInset)
            #endif
        } else {
            Color.clear
        }
    }
}
