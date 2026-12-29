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
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("FollowUpReminderPresentation")
struct FollowUpReminderPresentationTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private static func reminder(dueAt: Date) -> FollowUpReminder {
        FollowUpReminder(messageID: "message-1", threadID: "thread-1", dueAt: dueAt)
    }

    @Test("a date of your own starts at the time already set, or this time tomorrow")
    func customDateStartsAtTheSetTime() {
        let now = Date(timeIntervalSince1970: 1_800_000)
        let day: TimeInterval = 86400

        func start(_ existing: FollowUpReminder?) -> Date {
            FollowUpReminderPresentation.initialCustomDate(existing: existing, now: now, calendar: Self.calendar)
        }

        #expect(start(nil) == now.addingTimeInterval(day))
        #expect(start(Self.reminder(dueAt: now.addingTimeInterval(3 * day))) == now.addingTimeInterval(3 * day))
        #expect(start(Self.reminder(dueAt: now.addingTimeInterval(-day))) == now.addingTimeInterval(day))
    }

    @Test("the note says when the reminder is set, and never promises a notification that won't come")
    func noteFollowsTheReminderAndTheSystem() {
        let now = Date(timeIntervalSince1970: 1_800_000)

        func note(_ existing: FollowUpReminder?, off: Bool = false) -> String {
            FollowUpReminderPresentation.note(
                existing: existing,
                notificationsAreOff: off,
                now: now,
                calendar: Self.calendar,
                locale: Locale(identifier: "en_US")
            )
        }

        let later = Self.reminder(dueAt: now.addingTimeInterval(3600))
        let earlier = Self.reminder(dueAt: now.addingTimeInterval(-3600))
        #expect(note(nil).hasPrefix("You get a notification"))
        #expect(note(nil, off: true).hasPrefix("Notifications are off for Brev"))
        #expect(note(later).hasPrefix("The reminder is set for Jan 21, 1970"))
        #expect(!note(later).contains("notification"))
        #expect(note(earlier).hasPrefix("The reminder was set for Jan 21, 1970"))
        #expect(note(later, off: true).hasSuffix("in the message list."))
    }

    @Test("reminder factory keeps message and thread scope and clamps due date")
    func reminderFactoryKeepsMessageAndThreadScopeAndClampsDueDate() {
        let header = MessageHeader(
            id: "message-1",
            threadID: "thread-1",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            subject: "Hello",
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 1_779_960_600),
            isRead: false,
            isFlagged: false
        )
        let sourceID = MailSourceID(accountID: "acct-1", mailboxID: "box-1")
        let now = Date(timeIntervalSince1970: 1_800_000)

        let reminder = FollowUpReminderPresentation.reminder(
            for: header,
            sourceID: sourceID,
            dueAt: Date(timeIntervalSince1970: 1_700_000),
            now: now
        )

        #expect(reminder.messageID == "message-1")
        #expect(reminder.threadID == "thread-1")
        #expect(reminder.accountID == "acct-1")
        #expect(reminder.mailboxID == "box-1")
        #expect(reminder.folderID == "inbox")
        #expect(reminder.dueAt == now)
    }
}
