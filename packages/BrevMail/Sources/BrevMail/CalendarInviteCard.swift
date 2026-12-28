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

import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// A calendar page with the month and the day, for an event shown outside the calendar.
struct EventDateTile: View {
    @Environment(\.brevTheme) private var theme

    let date: Date
    let calendar: Calendar

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: date.formatted(CalendarGridLayout.displayStyle(.dateTime.month(.abbreviated), calendar: calendar)))
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            Text(verbatim: "\(calendar.component(.day, from: date))")
                .brevFont(.title)
                .foregroundStyle(theme.textPrimary.color)
        }
        .lineLimit(1)
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(minWidth: 48)
        .background(theme.bgPrimary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .strokeBorder(theme.border.color, lineWidth: 1)
        }
    }
}

/// An invitation in a message: what, when and where, and your answer. Both readers show this one.
struct CalendarInviteCard: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    let event: CalendarEvent
    /// Decides the language, the clock and the time zone of the date and the times.
    let calendar: Calendar
    /// The answer on record, or why this account can't send one.
    var answer: String?
    var showsAnswerButtons = true
    /// How the last answer went.
    var confirmation: MailRootStatus?
    var problem: String?
    var isSending = false
    var isBlocked = false
    /// Opens the copy of the event in Brev's own calendar, when there is one.
    var eventLink: URL?
    let onAnswer: (AttendeeState) -> Void
    var onRetry: () -> Void = {}
    var onDismissConfirmation: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                EventDateTile(date: event.start, calendar: dayCalendar)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: event.title)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(verbatim: time)
                        .foregroundStyle(theme.textPrimary.color)
                    if let place {
                        Text(verbatim: place).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    }
                    if let organizer {
                        Text(verbatim: organizer).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    }
                }
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([event.title, time, place, organizer].compactMap(\.self).joined(separator: ", "))

            if let confirmation {
                BrevInlineStatus(
                    message: confirmation.message,
                    tone: confirmation.tone.inlineStatusTone,
                    onDismiss: onDismissConfirmation,
                    lineLimit: nil
                )
            }
            if let problem {
                BrevInlineStatus(
                    message: problem,
                    tone: .danger,
                    actionTitle: String(localized: "Try Again", bundle: .module),
                    onAction: isSending || isBlocked ? nil : onRetry,
                    lineLimit: nil
                )
            }
            footer
        }
        .brevInlineStatusPlacement(.form)
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .brevQuietSurface(cornerRadius: BrevRadius.lg)
    }

    @ViewBuilder
    private var footer: some View {
        // The confirmation already says what the answer was.
        let answer = confirmation == nil ? answer : nil
        if showsAnswerButtons || answer != nil || eventLink != nil {
            FlowLayout(spacing: BrevSpacing.sm) {
                if showsAnswerButtons {
                    answerButton(.accepted, String(localized: "Accept", bundle: .module), style: .primary)
                    answerButton(.tentative, String(localized: "Maybe", bundle: .module), style: .secondary)
                    answerButton(.declined, String(localized: "Decline", bundle: .module), style: .secondary)
                } else if let answer {
                    Text(verbatim: answer)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.vertical, BrevSpacing.xs)
                }
                if let eventLink {
                    BrevButton(
                        verbatim: String(localized: "Open in Calendar", bundle: .module),
                        systemImage: "calendar",
                        style: showsAnswerButtons ? .tertiary : .secondary,
                        size: .compact
                    ) {
                        openURL(eventLink)
                    }
                }
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                        .padding(BrevSpacing.xs)
                        .accessibilityLabel(String(localized: "sendingNow.status", defaultValue: "Sending…", bundle: .module))
                }
            }
        }
    }

    private func answerButton(_ state: AttendeeState, _ title: String, style: BrevButtonStyle) -> some View {
        BrevButton(verbatim: title, style: style, size: .compact) { onAnswer(state) }
            .disabled(isSending || isBlocked)
    }

    /// A whole-day event has no time zone: its date is the same everywhere.
    private var dayCalendar: Calendar {
        guard event.isAllDay else { return calendar }
        var day = calendar
        day.timeZone = .gmt
        return day
    }

    private var time: String {
        CalendarEventRangeFormatter.string(
            start: event.start, end: event.end, isAllDay: event.isAllDay, separator: "–", calendar: calendar
        )
    }

    private var place: String? {
        event.location.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var organizer: String? {
        event.organizer.map { String(localized: "Organizer: \($0.name ?? $0.email)", bundle: .module) }
    }
}
