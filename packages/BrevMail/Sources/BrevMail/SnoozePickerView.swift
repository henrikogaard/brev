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
import Foundation
import SwiftUI

/// Lets the user pick when a snoozed message returns to the inbox.
///
/// The list offers the times that make sense now, each with the hour it
/// resolves to, and a date and time of your own.
struct SnoozePickerView: View {
    let header: MessageHeader
    let sourceID: MailSourceID?
    let onConfirm: (Date) -> Void
    let onCancel: () -> Void
    private let now: () -> Date
    private let calendar: Calendar

    /// - Parameters:
    ///   - header: The message being snoozed; its subject is shown for context.
    ///   - sourceID: Source (account and mailbox) the message belongs to.
    ///   - now: Current time for resolving the quick options.
    ///   - calendar: Calendar and time zone used for day arithmetic.
    ///   - onConfirm: Called with the chosen wake time.
    ///   - onCancel: Called when the sheet is dismissed without a choice.
    init(
        header: MessageHeader,
        sourceID: MailSourceID?,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        onConfirm: @escaping (Date) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.header = header
        self.sourceID = sourceID
        self.now = now
        self.calendar = calendar
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    var body: some View {
        TimeChoiceSheet(
            wording: .init(
                title: title,
                systemImage: "moon.zzz",
                context: header.subject,
                confirm: String(localized: "snooze.action", bundle: .module)
            ),
            choices: { SnoozeSchedule.choices(now: $0, calendar: calendar) },
            customDate: now().addingTimeInterval(3 * 3600),
            now: now,
            calendar: calendar,
            onConfirm: onConfirm,
            onCancel: onCancel
        )
    }

    private var title: String {
        #if os(macOS)
        String(localized: "Snooze Message", bundle: .module)
        #else
        String(localized: "snooze.action", bundle: .module)
        #endif
    }
}

extension SnoozeSchedule {
    /// The ready-made times as rows of a ``TimeChoiceSheet``, for Snooze and Follow Up.
    static func choices(now: Date, calendar: Calendar) -> [TimeChoice] {
        suggestions(now: now, calendar: calendar).map { suggestion in
            TimeChoice(
                id: suggestion.id,
                title: suggestion.option.title,
                symbolName: suggestion.option.symbolName,
                date: suggestion.wakeDate
            )
        }
    }
}

private extension SnoozeQuickOption {
    var title: String {
        switch self {
        case .laterToday: return String(localized: "laterToday.lower", bundle: .module)
        case .thisEvening: return String(localized: "This evening", bundle: .module)
        case .tomorrowMorning: return String(localized: "Tomorrow morning", bundle: .module)
        case .thisWeekend: return String(localized: "This weekend", bundle: .module)
        case .nextWeek: return String(localized: "nextWeek.lower", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .laterToday: return "clock"
        case .thisEvening: return "moon"
        case .tomorrowMorning: return "sunrise"
        case .thisWeekend: return "sofa"
        case .nextWeek: return "calendar.badge.plus"
        }
    }
}
