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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// When a task is due, as the task forms keep it: not at all, on a day, or on a day at a time.
struct TaskDueChoice: Equatable {
    var isOn: Bool
    /// In the user's own time zone. The hour only counts together with `hasTime`.
    var date: Date
    var hasTime: Bool

    /// - Parameters:
    ///   - date: The due date so far; `nil` when the task has none.
    ///   - hasTime: Whether the date has a time.
    ///   - now: Decides the date that is suggested, tomorrow at nine.
    ///   - calendar: The user's calendar.
    init(date: Date?, hasTime: Bool = false, now: Date = Date(), calendar: Calendar = .current) {
        isOn = date != nil
        self.date = date ?? Self.atNine(calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar: calendar)
        self.hasTime = hasTime
    }

    /// Adds or removes the time. A day without a time is stored as midnight, which is not a time
    /// anyone chose, so the morning is suggested instead.
    mutating func setHasTime(_ hasTime: Bool, calendar: Calendar = .current) {
        self.hasTime = hasTime
        if hasTime, calendar.startOfDay(for: date) == date { date = Self.atNine(date, calendar: calendar) }
    }

    private static func atNine(_ date: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
    }
}

/// Chooses when a task is due. Most tasks are due on a day, so the time is an extra step.
///
/// iOS has one control per row and belongs in a form section. The Mac has them on one line.
struct TaskDueField: View {
    @Environment(\.calendar) private var calendar
    @Binding var due: TaskDueChoice
    /// False for a list that only keeps the day, such as those in Google Tasks.
    var keepsTime = true

    private var showsTime: Bool { due.hasTime && keepsTime }

    var body: some View {
        #if os(iOS)
        Toggle(String(localized: "Due date", bundle: .module), isOn: $due.isOn.animation())
            .brevSwitchStyle()
        if due.isOn {
            datePicker
            if keepsTime { timeToggle }
        }
        #else
        HStack(spacing: BrevSpacing.md) {
            Toggle(String(localized: "Due date", bundle: .module), isOn: $due.isOn)
            if due.isOn {
                datePicker.labelsHidden()
                if keepsTime { timeToggle }
            }
        }
        .frame(minHeight: 28)
        #endif
    }

    private var datePicker: some View {
        DatePicker(
            String(localized: "Date", bundle: .module),
            selection: $due.date,
            displayedComponents: showsTime ? [.date, .hourAndMinute] : [.date]
        )
    }

    private var timeToggle: some View {
        Toggle(
            String(localized: "Include a time", bundle: .module),
            isOn: Binding(get: { due.hasTime }, set: { due.setHasTime($0, calendar: calendar) })
        )
        .brevFormToggleStyle()
    }
}
