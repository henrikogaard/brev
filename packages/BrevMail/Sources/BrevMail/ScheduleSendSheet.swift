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

import Foundation
import SwiftUI

/// Lets the user pick when a message is sent.
///
/// Choosing a time finishes the sheet. `onConfirm` gets `nil` for the last row,
/// which is only there when the message already has a time.
struct ScheduleSendSheet: View {
    /// What taking the time away means where the sheet is opened.
    enum Unscheduled {
        /// Compose keeps the message open without a time.
        case removesSchedule
        /// The Outbox delivers the message at once.
        case sendsNow
    }

    @Environment(\.dismiss) private var dismiss

    let scheduledDate: Date?
    let unscheduled: Unscheduled
    let showsCustomDate: Bool
    let now: () -> Date
    /// Calendar and locale used to resolve and label the times; injectable so
    /// snapshots do not depend on the machine's zone or 24-hour setting.
    let calendar: Calendar
    let locale: Locale
    let onConfirm: (Date?) -> Void

    /// Creates the sheet.
    /// - Parameters:
    ///   - scheduledDate: The time the message has now, if any.
    ///   - unscheduled: What the row without a time does.
    ///   - showsCustomDate: Opens with the date and time of your own.
    ///   - now: The current time.
    ///   - calendar: Calendar and time zone for the ready-made times.
    ///   - locale: Language and hour format of the times.
    ///   - onConfirm: Called with the chosen time, or `nil` for none.
    init(
        scheduledDate: Date?,
        unscheduled: Unscheduled,
        showsCustomDate: Bool = false,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        locale: Locale = .current,
        onConfirm: @escaping (Date?) -> Void
    ) {
        self.scheduledDate = scheduledDate
        self.unscheduled = unscheduled
        self.showsCustomDate = showsCustomDate
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.onConfirm = onConfirm
    }

    var body: some View {
        TimeChoiceSheet(
            wording: .init(
                title: String(localized: "Schedule Send", bundle: .module),
                systemImage: "calendar.badge.clock",
                context: scheduledDate.map { date in
                    let time = ScheduleSendDateResolver.formattedScheduleDate(date, calendar: calendar, locale: locale)
                    return String(localized: "Scheduled for \(time)", bundle: .module)
                },
                confirm: String(localized: "Schedule", bundle: .module),
                note: ScheduleSendReliabilityPresentation.localDeliveryNotice
            ),
            choices: { ScheduleSendDateResolver.choices(now: $0, calendar: calendar) },
            customDate: ScheduleSendDateResolver.initialCustomDate(
                scheduled: scheduledDate, now: now(), calendar: calendar
            ),
            showsCustomDate: showsCustomDate,
            extraAction: extraAction,
            now: now,
            calendar: calendar,
            onConfirm: finish,
            onCancel: { dismiss() }
        )
        .environment(\.locale, locale)
    }

    private var extraAction: TimeChoiceSheet.ExtraAction? {
        guard scheduledDate != nil else { return nil }
        switch unscheduled {
        case .removesSchedule:
            return .init(
                title: String(localized: "Remove Schedule", bundle: .module),
                systemImage: "calendar.badge.minus",
                perform: { finish(nil) }
            )
        case .sendsNow:
            return .init(
                title: String(localized: "Send Now", bundle: .module),
                systemImage: "paperplane",
                perform: { finish(nil) }
            )
        }
    }

    private func finish(_ date: Date?) {
        onConfirm(date)
        dismiss()
    }
}
