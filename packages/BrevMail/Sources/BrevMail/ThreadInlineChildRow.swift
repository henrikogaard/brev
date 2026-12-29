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

/// Shared connector rail and indentation geometry for expanded inline threads.
enum ThreadInlineChildRowPresentation {
    static let selectionCornerRadius = BrevRadius.md
    static let selectionTrailingInset = BrevSpacing.xs
    static let railLineWidth: CGFloat = 1.5
    static let railCornerRadius: CGFloat = 6
    static let railOpacity = 0.36
    /// Subtle top breathing room above the first child's rounded container so it
    /// doesn't crowd the parent row's preview text while the rail stays seamless.
    static let threadOpeningSpacing: CGFloat = 2
    /// Extra breathing space beneath the final child row so an expanded thread
    /// visually closes before the next unrelated top-level conversation.
    static let threadClosingSpacing: CGFloat = 6

    /// Horizontal x-coordinate of the vertical thread connector spine.
    /// Aligns beneath the parent row's avatar center when avatars are shown,
    /// or beneath the parent's leading unread-dot column when avatars are hidden.
    static func railX(
        showAvatar: Bool,
        isInSelectionMode: Bool = false,
        textSize: MailboxTextSize,
        density: MailboxListDensity,
        platform: MailPanePlatform = defaultPlatform,
        unreadDotSize: CGFloat? = nil,
        selectionControlWidth: CGFloat? = nil
    ) -> CGFloat {
        let dotSize = unreadDotSize ?? defaultUnreadDotSize(textSize: textSize, platform: platform)
        let selectionWidth = selectionControlWidth ?? defaultSelectionControlWidth(platform: platform)
        let selectionInset = isInSelectionMode ? (selectionWidth + BrevSpacing.sm) : 0
        if showAvatar {
            let parentAvatarSize = MessageListRowPresentationPolicy.avatarSize(
                density: density,
                platform: platform
            )
            return (BrevSpacing.md + selectionInset + dotSize + BrevSpacing.sm + parentAvatarSize / 2).rounded()
        }
        return (BrevSpacing.md + selectionInset + dotSize / 2).rounded()
    }

    /// Leading x-coordinate where the nested child container and selection tile
    /// begin, clearly stepped inward to the right of the vertical thread rail.
    static func cardLeadingInset(
        showAvatar: Bool,
        isInSelectionMode: Bool = false,
        textSize: MailboxTextSize,
        density: MailboxListDensity,
        platform: MailPanePlatform = defaultPlatform,
        unreadDotSize: CGFloat? = nil,
        selectionControlWidth: CGFloat? = nil
    ) -> CGFloat {
        let spineX = railX(
            showAvatar: showAvatar,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: platform,
            unreadDotSize: unreadDotSize,
            selectionControlWidth: selectionControlWidth
        )
        let branchReach: CGFloat = showAvatar ? 16 : 14
        return spineX + branchReach
    }

    /// Subordinate avatar diameter for nested replies inside an expanded thread.
    static func childAvatarSize(density: MailboxListDensity) -> CGFloat {
        switch density {
        case .compact: 20
        case .comfortable: 22
        case .spacious: 24
        }
    }

    /// Subordinate unread-dot diameter inside the indented child card.
    static func childUnreadDotSize(textScale: CGFloat = 1) -> CGFloat {
        max(6, 6 * textScale)
    }

    static var defaultPlatform: MailPanePlatform {
        #if os(macOS)
        .macOS
        #else
        .iPhone
        #endif
    }

    private static func defaultUnreadDotSize(
        textSize: MailboxTextSize,
        platform: MailPanePlatform
    ) -> CGFloat {
        switch platform {
        case .macOS:
            max(7, textSize.listTitlePointSize * 0.6)
        case .iPhone, .iPad:
            8
        }
    }

    private static func defaultSelectionControlWidth(platform: MailPanePlatform) -> CGFloat {
        switch platform {
        case .macOS:
            20
        case .iPhone, .iPad:
            BrevHitTarget.minimum
        }
    }
}

/// Vertical stem drawn beneath an expanded parent row's avatar (or unread dot)
/// down to the bottom edge so it connects seamlessly into the first child row.
struct ThreadParentConnectorStem: View {
    @Environment(\.brevTheme) private var theme

    let railX: CGFloat
    let stemTopY: CGFloat

    var body: some View {
        ThreadParentConnectorStemShape(railX: railX, stemTopY: stemTopY)
            .stroke(
                theme.textTertiary.color.opacity(ThreadInlineChildRowPresentation.railOpacity),
                style: StrokeStyle(
                    lineWidth: ThreadInlineChildRowPresentation.railLineWidth,
                    lineCap: .round
                )
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ThreadParentConnectorStemShape: Shape {
    let railX: CGFloat
    let stemTopY: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.height > stemTopY + 1 else { return path }
        path.move(to: CGPoint(x: railX, y: stemTopY))
        path.addLine(to: CGPoint(x: railX, y: rect.maxY))
        return path
    }
}

/// Curved vertical tree connector drawn in the leading gutter of each nested
/// child row (`├─` for middle rows, `╰─` for the final child).
private struct ThreadInlineConnectorShape: Shape {
    let railX: CGFloat
    let branchEndX: CGFloat
    let topOpeningSpacing: CGFloat
    let bottomClosingSpacing: CGFloat
    let isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let contentHeight = max(0, rect.height - topOpeningSpacing - bottomClosingSpacing)
        guard contentHeight > 4 else { return path }
        let branchY = (topOpeningSpacing + contentHeight * 0.5).rounded()
        let maxRadius = max(0, min(
            ThreadInlineChildRowPresentation.railCornerRadius,
            branchY,
            branchEndX - railX
        ))

        if isLast {
            path.move(to: CGPoint(x: railX, y: rect.minY))
            path.addLine(to: CGPoint(x: railX, y: max(rect.minY, branchY - maxRadius)))
            path.addQuadCurve(
                to: CGPoint(x: railX + maxRadius, y: branchY),
                control: CGPoint(x: railX, y: branchY)
            )
            path.addLine(to: CGPoint(x: branchEndX, y: branchY))
        } else {
            // Continuous vertical spine to connect cleanly into the next child.
            path.move(to: CGPoint(x: railX, y: rect.minY))
            path.addLine(to: CGPoint(x: railX, y: rect.maxY))
            // Rounded horizontal branch into this child's indented card.
            path.move(to: CGPoint(x: railX, y: max(rect.minY, branchY - maxRadius)))
            path.addQuadCurve(
                to: CGPoint(x: railX + maxRadius, y: branchY),
                control: CGPoint(x: railX, y: branchY)
            )
            path.addLine(to: CGPoint(x: branchEndX, y: branchY))
        }

        return path
    }
}

#if os(iOS)
/// The whole row toggles. Keep the check column aligned across parent and child rows.
struct MailRowSelectionIndicator: View {
    @Environment(\.brevTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 22
    let isChecked: Bool

    var body: some View {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(isChecked ? MailAccentHierarchyPolicy.semanticAccentToken(in: theme).color : theme.textTertiary
                .color)
            .font(.system(size: min(size, BrevHitTarget.minimum - BrevSpacing.sm)))
            .frame(width: BrevHitTarget.minimum, height: BrevHitTarget.minimum)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }
}
#endif

/// An indented child row shown inside the message list when a thread is expanded inline.
///
/// Tapping the row calls `onSelect`. Each child sits inside a recessed nested
/// container to the right of a continuous curved thread connector rail so expanded
/// conversations read immediately as grouped replies distinct from sibling threads.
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
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @ScaledMetric(relativeTo: .caption) private var metadataScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var parentUnreadDotSize: CGFloat = 8
    #endif

    @State private var hoverState = MessageListRowHoverState()

    private var usesAccessibilityLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var showsNestedAvatar: Bool {
        showAvatar && !usesAccessibilityLayout
    }

    private var railX: CGFloat {
        #if os(iOS)
        ThreadInlineChildRowPresentation.railX(
            showAvatar: showsNestedAvatar,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .iPhone,
            unreadDotSize: parentUnreadDotSize,
            selectionControlWidth: BrevHitTarget.minimum
        )
        #else
        ThreadInlineChildRowPresentation.railX(
            showAvatar: showsNestedAvatar,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .macOS
        )
        #endif
    }

    private var cardLeadingInset: CGFloat {
        #if os(iOS)
        ThreadInlineChildRowPresentation.cardLeadingInset(
            showAvatar: showsNestedAvatar,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .iPhone,
            unreadDotSize: parentUnreadDotSize,
            selectionControlWidth: BrevHitTarget.minimum
        )
        #else
        ThreadInlineChildRowPresentation.cardLeadingInset(
            showAvatar: showsNestedAvatar,
            isInSelectionMode: isInSelectionMode,
            textSize: textSize,
            density: density,
            platform: .macOS
        )
        #endif
    }

    private var trailingInset: CGFloat {
        #if os(iOS)
        BrevSpacing.xs
        #else
        ThreadInlineChildRowPresentation.selectionTrailingInset
        #endif
    }

    private var topOpeningSpacing: CGFloat {
        position.isFirst ? ThreadInlineChildRowPresentation.threadOpeningSpacing : 0
    }

    private var bottomClosingSpacing: CGFloat {
        position.isLast ? ThreadInlineChildRowPresentation.threadClosingSpacing : 0
    }

    #if os(iOS)
    private var phoneMetrics: PhoneMailRowMetrics {
        PhoneMailRowMetrics(density: density, size: textSize, accessible: usesAccessibilityLayout)
    }
    #endif

    private var senderPointSize: CGFloat {
        #if os(iOS)
        phoneMetrics.childSender * textScale
        #else
        MailListTypography(density: density).childSender(textSize)
        #endif
    }

    private var previewPointSize: CGFloat {
        #if os(iOS)
        phoneMetrics.childDetail * textScale
        #else
        MailListTypography(density: density).childDetail(textSize)
        #endif
    }

    private var datePointSize: CGFloat {
        #if os(iOS)
        max(11.5, textSize.captionPointSize) * metadataScale
        #else
        MailListTypography(density: density).childDetail(textSize)
        #endif
    }

    private var senderWeight: Font.Weight {
        header.isRead ? .medium : .semibold
    }

    private var senderColor: Color {
        if isHighlighted {
            return selectionPalette.text.color
        }
        return header.isRead ? theme.textSecondary.color : theme.textPrimary.color
    }

    private var unreadDotColor: Color {
        #if os(iOS)
        MailAccentHierarchyPolicy.iOSUnreadIndicatorColor(in: theme)
        #else
        theme.accent.color
        #endif
    }

    private var rowSelectionFill: Color {
        #if os(macOS)
        let focused = isFocusedPane && controlActiveState != .inactive
        return MailAccentHierarchyPolicy.macOSSelectionFill(
            isFocused: focused, in: theme,
            fallback: isSelected && !focused ? theme.bgTertiary.color : selectionPalette.background.color
        )
        #else
        MailAccentHierarchyPolicy.iOSMessageListSelectionFill(
            in: theme,
            fallback: selectionPalette.background.color
        )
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
    var position: InlineThreadChildPosition = .only
    var showAvatar = true
    var isInSelectionMode = false
    var isChecked = false

    private var minimumRowHeight: CGFloat? {
        #if os(iOS)
        BrevHitTarget.minimum
        #else
        nil
        #endif
    }

    private var isHighlighted: Bool {
        MessageListRowPresentationPolicy.isHighlighted(
            isSelected: isSelected, isInSelectionMode: isInSelectionMode, isChecked: isChecked
        )
    }

    let onSelect: () -> Void
    /// Mailbox typography preferences, matching `MessageListRow` so expanded
    /// thread children honor the same font family, text size, and density.
    var fontFamily: MailboxFontFamily = .system
    var textSize: MailboxTextSize = .medium
    var density: MailboxListDensity = .comfortable
    /// "Now" for the relative date label. Injectable so snapshots don't
    /// drift as wall-clock time passes the fixture date.
    var referenceDate = Date()
    /// macOS hover quick-triage actions; nil shows none.
    var quickActions: MessageRowQuickActions?

    var body: some View {
        let dotDiameter: CGFloat = {
            #if os(iOS)
            ThreadInlineChildRowPresentation.childUnreadDotSize(textScale: textScale)
            #else
            ThreadInlineChildRowPresentation.childUnreadDotSize()
            #endif
        }()
        let rowVerticalPadding = usesAccessibilityLayout
            ? BrevSpacing.sm
            : max(5, (density.verticalPadding * 0.85).rounded())

        HStack(alignment: usesAccessibilityLayout ? .top : .center, spacing: BrevSpacing.sm) {
            HStack(alignment: usesAccessibilityLayout ? .top : .center, spacing: 6) {
                // Unread indicator sits indented inside the nested child card so
                // child rows never look aligned with top-level messages.
                Circle()
                    .fill(header.isRead ? Color.clear : unreadDotColor)
                    .frame(width: dotDiameter, height: dotDiameter)
                    .padding(.top, usesAccessibilityLayout ? 6 : 0)
                    .accessibilityLabel(String(localized: "Unread", bundle: .module))
                    .accessibilityHidden(header.isRead)

                if showsNestedAvatar {
                    BrevAvatarView(
                        email: header.from.email,
                        displayName: header.from.name,
                        size: ThreadInlineChildRowPresentation.childAvatarSize(density: density)
                    )
                    #if os(iOS)
                    // The initials' circle can have the selection's own colour.
                    .overlay {
                        if isHighlighted {
                            Circle().strokeBorder(selectionPalette.detail.color.opacity(0.45), lineWidth: 1)
                        }
                    }
                    #endif
                    .accessibilityHidden(true)
                }
            }

            // Sender + date + 1-line snippet
            VStack(alignment: .leading, spacing: 2) {
                let identityLayout = usesAccessibilityLayout
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: BrevSpacing.xs))
                identityLayout {
                    Text(header.from.displayName)
                        .font(fontFamily.font(size: senderPointSize, weight: senderWeight))
                        .foregroundStyle(senderColor)
                        .lineLimit(usesAccessibilityLayout ? nil : 1)
                        .truncationMode(.tail)

                    if !usesAccessibilityLayout { Spacer(minLength: BrevSpacing.xs) }

                    Text(dateLabel)
                        .font(fontFamily.font(size: datePointSize))
                        .foregroundStyle(isHighlighted ? selectionPalette.detail.color : theme.textTertiary.color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                let preview = MessageListPresentation.previewText(from: header.snippet, subject: header.subject)
                Text(verbatim: preview.isEmpty ? " " : preview)
                    .font(fontFamily.font(size: previewPointSize))
                    .foregroundStyle(isHighlighted ? selectionPalette.detail.color : theme.textTertiary.color)
                    .lineLimit(usesAccessibilityLayout ? 2 : 1, reservesSpace: !usesAccessibilityLayout)
                    .accessibilityHidden(preview.isEmpty)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, rowVerticalPadding)
        .padding(.leading, cardLeadingInset + BrevSpacing.sm)
        .padding(.trailing, BrevSpacing.md)
        .padding(.top, topOpeningSpacing)
        .padding(.bottom, bottomClosingSpacing)
        .frame(minHeight: minimumRowHeight)
        .background {
            ZStack {
                ThreadInlineChildRowCardBackground(
                    hoverState: hoverState,
                    isSelected: isHighlighted,
                    position: position,
                    leadingInset: cardLeadingInset,
                    trailingInset: trailingInset,
                    topOpeningSpacing: topOpeningSpacing,
                    bottomClosingSpacing: bottomClosingSpacing,
                    selectionFill: rowSelectionFill,
                    selectionBorder: isHighlighted ? selectionPalette.edge(
                        in: theme, increasedContrast: contrast == .increased
                    )?.color : nil,
                    hoverFill: (theme.usesLayeredSurfaces ? theme.bgTertiary : theme.bgSecondary).color,
                    restingWellFill: theme.bgSecondary.color.opacity(0.55),
                    innerSeparatorColor: theme.separator.color.opacity(0.75)
                )

                ThreadInlineConnectorShape(
                    railX: railX,
                    branchEndX: cardLeadingInset - 2,
                    topOpeningSpacing: topOpeningSpacing,
                    bottomClosingSpacing: bottomClosingSpacing,
                    isLast: position.isLast
                )
                .stroke(
                    theme.textTertiary.color.opacity(ThreadInlineChildRowPresentation.railOpacity),
                    style: StrokeStyle(
                        lineWidth: ThreadInlineChildRowPresentation.railLineWidth,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        #if os(iOS)
        .overlay(alignment: .leading) {
            if isInSelectionMode {
                MailRowSelectionIndicator(isChecked: isChecked)
                    .padding(.leading, BrevSpacing.md)
                    .allowsHitTesting(false)
            }
        }
        #endif
        #if os(macOS)
        .overlay(alignment: .bottom) {
            if position.isLast {
                Rectangle()
                    .fill(theme.separator.color)
                    .frame(height: 0.5)
                    .padding(.leading, BrevSpacing.md)
            }
        }
        #endif
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        // After the tap gesture so the buttons get their own clicks; before
        // `onHover` so the pointer on the bar keeps the row hovered.
        .overlay(alignment: .topTrailing) { quickActionsBar(rowVerticalPadding: rowVerticalPadding) }
        .onHover { hovering in
            #if os(macOS)
            if hovering, MailLiveScrollMonitor.shared.isLiveScrolling {
                return
            }
            #endif
            if hoverState.isHovered != hovering {
                hoverState.isHovered = hovering
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(MessageListRowPresentationPolicy.isAccessibilitySelected(
            isSelected: isSelected, isInSelectionMode: isInSelectionMode, isChecked: isChecked
        ) ? .isSelected : [])
        .accessibilityAction { onSelect() }
        .messageRowQuickActionAccessibility(quickActions, header: header)
    }

    /// Hover quick-triage bar over the sender line's trailing date (macOS).
    @ViewBuilder
    private func quickActionsBar(rowVerticalPadding: CGFloat) -> some View {
        #if os(macOS)
        if let quickActions {
            let controlSide: CGFloat = 18
            let barHeight = controlSide + 2 * BrevSpacing.xxs
            MessageRowQuickActionsBar(
                hoverState: hoverState,
                quickActions: quickActions,
                header: header,
                isInSelectionMode: isInSelectionMode,
                backing: isHighlighted ? rowSelectionFill : theme.bgSecondary.color,
                foreground: isHighlighted ? selectionPalette.text.color : theme.textSecondary.color,
                controlSide: controlSide
            )
            .padding(.top, topOpeningSpacing + max(0, rowVerticalPadding + (senderPointSize * 1.2 - barHeight) / 2))
            .padding(.trailing, BrevSpacing.md)
        }
        #endif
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
}

/// Isolated background chrome for `ThreadInlineChildRow` so pointer hover on
/// macOS updates only this lightweight view instead of re-evaluating the row body.
private struct ThreadInlineChildRowCardBackground: View {
    let hoverState: MessageListRowHoverState
    let isSelected: Bool
    let position: InlineThreadChildPosition
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let topOpeningSpacing: CGFloat
    let bottomClosingSpacing: CGFloat
    let selectionFill: Color
    let selectionBorder: Color?
    let hoverFill: Color
    let restingWellFill: Color
    let innerSeparatorColor: Color

    var body: some View {
        let topRadius = position.isFirst ? ThreadInlineChildRowPresentation.selectionCornerRadius : 0
        let bottomRadius = position.isLast ? ThreadInlineChildRowPresentation.selectionCornerRadius : 0
        let groupShape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )

        ZStack {
            // Subtle recessed container unifying all nested replies into one
            // indented block to the right of the vertical thread connector rail.
            groupShape
                .fill(restingWellFill)

            if isSelected || hoverState.isHovered {
                let tileShape = RoundedRectangle(
                    cornerRadius: ThreadInlineChildRowPresentation.selectionCornerRadius,
                    style: .continuous
                )
                tileShape
                    .fill(isSelected ? selectionFill : hoverFill)
                    .overlay {
                        if isSelected, let selectionBorder {
                            tileShape.strokeBorder(selectionBorder)
                        }
                    }
                    .padding(.vertical, 0.5)
            } else if !position.isLast {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(innerSeparatorColor)
                        .frame(height: 0.5)
                        .padding(.leading, BrevSpacing.sm)
                }
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
        .padding(.top, topOpeningSpacing)
        .padding(.bottom, bottomClosingSpacing)
    }
}
