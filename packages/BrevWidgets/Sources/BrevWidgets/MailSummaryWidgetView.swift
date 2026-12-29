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

#if canImport(WidgetKit)
import SwiftUI
import WidgetKit

/// The inbox widget's body. Renders purely from the snapshot, in the colours
/// Brev wrote into it — this package intentionally has no BrevDesign
/// dependency (ADR-0083 keeps the extension dependency-free).
struct MailSummaryWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let entry: MailSummaryEntry
    /// Tests and previews pass an explicit family — `widgetFamily` is
    /// read-only in the environment.
    var familyOverride: WidgetFamily?

    private var family: WidgetFamily { familyOverride ?? environmentFamily }
    private var unread: Int { entry.snapshot?.totalUnread ?? 0 }
    private var previews: [WidgetMessagePreview] { entry.snapshot?.previews ?? [] }
    private var colors: WidgetColors { WidgetColors(entry.snapshot?.palette, isDark: colorScheme == .dark) }

    var body: some View {
        content
            // iOS 17+/macOS 14+ render a "please adopt containerBackground"
            // placeholder instead of the widget without this.
            .containerBackground(for: .widget) { Rectangle().fill(colors.background) }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular: circularBody
        case .accessoryRectangular: rectangularBody
        case .accessoryInline: Label(unreadTitle, systemImage: "envelope")
        #endif
        case .systemMedium: mailBody(isWide: true)
        default: mailBody(isWide: false)
        }
    }

    // MARK: - Home Screen and desktop

    private func mailBody(isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(isWide: isWide)
            if previews.isEmpty {
                emptyState
            } else {
                // Large text leaves room for fewer messages.
                ViewThatFits(in: .vertical) {
                    if isWide { rows(3, isWide: isWide) }
                    rows(2, isWide: isWide)
                    rows(1, isWide: isWide)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(isWide: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "tray.fill")
                .imageScale(.small)
                .foregroundStyle(colors.accent)
                .widgetAccentable()
                .accessibilityHidden(true)
            Text("Inbox", bundle: .module)
                .foregroundStyle(colors.text)
            Spacer(minLength: 4)
            if unread > 0 {
                Text(verbatim: isWide ? unreadTitle : unread.formatted(.number.locale(locale)))
                    .foregroundStyle(colors.accent)
                    .widgetAccentable()
                    .accessibilityLabel(unreadTitle)
            }
        }
        .font(.headline)
        .lineLimit(1)
    }

    private var unreadTitle: String {
        String(localized: "\(unread) unread", bundle: .module)
    }

    private func rows(_ count: Int, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(previews.prefix(count)) { preview in
                // The small widget is one single target, so only the wide one has links.
                if isWide, let link = preview.link {
                    Link(destination: link) { row(preview, isWide: isWide) }
                } else {
                    row(preview, isWide: isWide)
                }
            }
        }
    }

    private func row(_ preview: WidgetMessagePreview, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if preview.isUnread == true {
                    Circle()
                        .fill(colors.dot(preview.accountColor))
                        .frame(width: 7, height: 7)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                        .widgetAccentable()
                        .accessibilityLabel(Text("Unread", bundle: .module))
                }
                Text(verbatim: preview.senderName)
                    .font(.subheadline.weight(preview.isUnread == true ? .semibold : .regular))
                    .foregroundStyle(colors.text)
                    .privacySensitive()
                if isWide {
                    if let accountName = preview.accountName {
                        Text(verbatim: accountName)
                            .font(.caption2)
                            .foregroundStyle(colors.secondaryText)
                    }
                    Spacer(minLength: 4)
                    Text(verbatim: time(of: preview))
                        .font(.caption2)
                        .foregroundStyle(colors.secondaryText)
                        .layoutPriority(1)
                }
            }
            Text(verbatim: preview.subject)
                .font(.caption)
                .foregroundStyle(colors.secondaryText)
                .privacySensitive()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func time(of preview: WidgetMessagePreview) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        return MailSummaryTime.text(for: preview.receivedAt, now: entry.date, calendar: calendar, locale: locale)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: emptyNote.symbol)
                .font(.title2)
                .accessibilityHidden(true)
            Text(verbatim: emptyNote.text)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(colors.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyNote: MailSummaryEmptyNote { MailSummaryEmptyNote(entry.snapshot) }

    // MARK: - Lock Screen

    #if os(iOS)
    private var circularBody: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: "envelope.fill")
                    .font(.caption)
                    .widgetAccentable()
                Text(unread, format: .number)
                    .font(.title3.weight(.semibold))
                    .minimumScaleFactor(0.6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(unreadTitle)
    }

    private var rectangularBody: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(unreadTitle, systemImage: "envelope.fill")
                .font(.headline)
                .widgetAccentable()
            if let newest = previews.first {
                Text(verbatim: newest.senderName).privacySensitive()
                Text(verbatim: newest.subject).foregroundStyle(.secondary).privacySensitive()
            } else {
                Text(verbatim: emptyNote.text).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(previews.first?.link)
    }
    #endif
}

/// Why the widget lists no messages.
struct MailSummaryEmptyNote: Equatable {
    let text: String
    let symbol: String

    init(_ snapshot: WidgetSnapshot?) {
        guard let snapshot else {
            text = String(localized: "Open Brev to see your mail.", bundle: .module)
            symbol = "envelope"
            return
        }
        if snapshot.totalUnread > 0, snapshot.showsPreviews == false {
            text = String(localized: "Message previews are off in Brev's settings.", bundle: .module)
            symbol = "eye.slash"
        } else if snapshot.totalUnread > 0 {
            // The number is known, but no message is on this device yet.
            text = String(localized: "Open Brev to see your mail.", bundle: .module)
            symbol = "envelope"
        } else {
            text = String(localized: "You're all caught up.", bundle: .module)
            symbol = "checkmark.circle"
        }
    }
}

/// When a message came, short enough for a widget.
enum MailSummaryTime {
    /// "14:32" for today, then "Yesterday", the weekday, and from a week back the date.
    static func text(for date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ...0: return date.formatted(style.hour().minute())
        case 1: return String(localized: "Yesterday", bundle: .module)
        case 2 ... 6: return date.formatted(style.weekday(.abbreviated))
        default: return date.formatted(style.day().month(.abbreviated))
        }
    }
}

/// The snapshot's colours for one appearance, or the system's without them.
struct WidgetColors {
    let background: AnyShapeStyle
    let text: AnyShapeStyle
    let secondaryText: AnyShapeStyle
    let accent: AnyShapeStyle
    private let isDark: Bool

    init(_ palette: WidgetPalette?, isDark: Bool) {
        self.isDark = isDark
        func style(_ color: WidgetColor?, _ fallback: AnyShapeStyle) -> AnyShapeStyle {
            color.flatMap { Self.color($0, isDark: isDark) }.map { AnyShapeStyle($0) } ?? fallback
        }
        background = style(palette?.background, AnyShapeStyle(.background))
        text = style(palette?.text, AnyShapeStyle(.primary))
        secondaryText = style(palette?.secondaryText, AnyShapeStyle(.secondary))
        accent = style(palette?.accent, AnyShapeStyle(.tint))
    }

    /// The unread dot carries the account's colour when there is more than one account.
    func dot(_ accountColor: WidgetColor?) -> AnyShapeStyle {
        accountColor.flatMap { Self.color($0, isDark: isDark) }.map { AnyShapeStyle($0) } ?? accent
    }

    private static func color(_ color: WidgetColor, isDark: Bool) -> Color? {
        let hex = (isDark ? color.dark : color.light).drop { $0 == "#" }.prefix(6)
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double(value >> 16 & 0xFF) / 255,
            green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

#if DEBUG
#Preview("Small", as: .systemSmall) {
    MailSummaryWidget()
} timeline: {
    MailSummaryEntry(snapshot: WidgetSnapshot(
        generatedAt: .now,
        totalUnread: 7,
        previews: [
            WidgetMessagePreview(
                senderName: "Ina Nordmann", subject: "Re: Release checklist", receivedAt: .now, isUnread: true
            )
        ]
    ))
}
#endif
#endif
