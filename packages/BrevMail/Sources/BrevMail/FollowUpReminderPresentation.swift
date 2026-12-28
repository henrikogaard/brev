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

enum FollowUpReminderPresentation {
    static let menuTitle = String(localized: "Follow Up", bundle: .module)

    /// The reminder's mark in menus, bars and the message list. Flags have their own.
    static let symbolName = "bell"

    /// The mark of a reminder whose time has come.
    static let dueSymbolName = "bell.fill"

    /// Where the date of your own starts: the time already set, or this time tomorrow.
    static func initialCustomDate(existing: FollowUpReminder?, now: Date, calendar: Calendar) -> Date {
        if let dueAt = existing?.dueAt, dueAt > now { return dueAt }
        return calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(24 * 3600)
    }

    /// The quiet line under the choices: the time already set, and how the reminder shows itself.
    static func note(
        existing: FollowUpReminder?,
        notificationsAreOff: Bool,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        var sentences: [String] = []
        if let dueAt = existing?.dueAt {
            let time = ScheduleSendDateResolver.formattedScheduleDate(dueAt, calendar: calendar, locale: locale)
            sentences.append(
                dueAt > now
                    ? String(localized: "The reminder is set for \(time).", bundle: .module)
                    : String(localized: "The reminder was set for \(time).", bundle: .module)
            )
        }
        if notificationsAreOff {
            sentences.append(String(
                localized: "Notifications are off for Brev, so the reminder only shows as a bell in the message list.",
                bundle: .module
            ))
        } else if existing == nil {
            sentences.append(String(
                localized: "You get a notification at the chosen time. The message stays where it is.",
                bundle: .module
            ))
        }
        return sentences.joined(separator: " ")
    }

    static func reminder(
        for header: MessageHeader,
        sourceID: MailSourceID?,
        dueAt: Date,
        now: Date = Date()
    ) -> FollowUpReminder {
        FollowUpReminder(
            messageID: header.id,
            threadID: header.threadID,
            accountID: sourceID?.accountID,
            mailboxID: sourceID?.mailboxID,
            folderID: header.folderID,
            dueAt: max(dueAt, now)
        )
    }
}
