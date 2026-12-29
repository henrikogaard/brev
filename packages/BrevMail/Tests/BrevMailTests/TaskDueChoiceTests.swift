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

@testable import BrevMail
import Foundation
import Testing

@Suite("When a task is due")
struct TaskDueChoiceTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .gmt
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    @Test("a new task has no due date and suggests tomorrow morning")
    func newTask() {
        let due = TaskDueChoice(date: nil, now: Self.date(4, 15, 20), calendar: Self.calendar)
        #expect(!due.isOn)
        #expect(!due.hasTime)
        #expect(due.date == Self.date(5, 9))
    }

    @Test("adding a time to a day suggests the morning, never midnight")
    func addsATime() {
        var due = TaskDueChoice(date: Self.date(8), calendar: Self.calendar)
        #expect(due.isOn && !due.hasTime)
        due.setHasTime(true, calendar: Self.calendar)
        #expect(due.hasTime)
        #expect(due.date == Self.date(8, 9))
    }

    @Test("a time that was chosen stays when it is turned off and on again")
    func keepsTheTime() {
        var due = TaskDueChoice(date: Self.date(8, 13, 30), hasTime: true, calendar: Self.calendar)
        due.setHasTime(false, calendar: Self.calendar)
        due.setHasTime(true, calendar: Self.calendar)
        #expect(due.date == Self.date(8, 13, 30))
    }
}
