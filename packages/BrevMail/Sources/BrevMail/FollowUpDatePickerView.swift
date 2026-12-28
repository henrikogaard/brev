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
import BrevSettings
import Foundation
import SwiftUI

/// Sets, moves or removes the reminder to follow up on a message.
///
/// It offers the same times as Snooze: both ask when to come back to a message.
struct FollowUpDatePickerView: View {
    @Environment(\.locale) private var locale

    private let header: MessageHeader
    private let existingReminder: FollowUpReminder?
    private let notificationsAreOff: Bool
    private let now: () -> Date
    private let calendar: Calendar
    private let onConfirm: (Date) -> Void
    private let onRemove: (() -> Void)?
    private let onCancel: () -> Void

    /// - Parameters:
    ///   - header: The message to follow up on; its subject is shown for context.
    ///   - existingReminder: The reminder the message already has.
    ///   - notificationsAreOff: Whether the system keeps Brev from notifying.
    ///   - now: Current time for resolving the choices.
    ///   - calendar: Calendar and time zone used for day arithmetic.
    ///   - onConfirm: Called with the chosen time.
    ///   - onRemove: Called when the reminder is taken away.
    ///   - onCancel: Called when the sheet is dismissed without a choice.
    init(
        header: MessageHeader,
        existingReminder: FollowUpReminder? = nil,
        notificationsAreOff: Bool = false,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        onConfirm: @escaping (Date) -> Void,
        onRemove: (() -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.header = header
        self.existingReminder = existingReminder
        self.notificationsAreOff = notificationsAreOff
        self.now = now
        self.calendar = calendar
        self.onConfirm = onConfirm
        self.onRemove = onRemove
        self.onCancel = onCancel
    }

    var body: some View {
        TimeChoiceSheet(
            wording: .init(
                title: FollowUpReminderPresentation.menuTitle,
                systemImage: FollowUpReminderPresentation.symbolName,
                context: header.subject,
                confirm: String(localized: "Set Reminder", bundle: .module),
                note: FollowUpReminderPresentation.note(
                    existing: existingReminder,
                    notificationsAreOff: notificationsAreOff,
                    now: now(),
                    calendar: calendar,
                    locale: locale
                )
            ),
            choices: { SnoozeSchedule.choices(now: $0, calendar: calendar) },
            customDate: FollowUpReminderPresentation.initialCustomDate(
                existing: existingReminder, now: now(), calendar: calendar
            ),
            extraAction: removal,
            now: now,
            calendar: calendar,
            onConfirm: onConfirm,
            onCancel: onCancel
        )
    }

    private var removal: TimeChoiceSheet.ExtraAction? {
        guard existingReminder != nil, let onRemove else { return nil }
        return .init(
            title: String(localized: "Remove Follow-Up Reminder", bundle: .module),
            systemImage: "bell.slash",
            perform: onRemove
        )
    }
}
