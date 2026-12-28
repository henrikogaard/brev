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
import Foundation

/// Due dates and accessibility text shared by task rows and their sections.
enum TaskRowPresentation {
    enum DueGroup: String, CaseIterable {
        case today, upcoming, undated, completed

        var title: String {
            switch self {
            case .today: String(localized: "Today & overdue", bundle: .module)
            case .upcoming: String(localized: "Upcoming", bundle: .module)
            case .undated: String(localized: "No date", bundle: .module)
            case .completed: String(localized: "Completed", bundle: .module)
            }
        }
    }

    static func dueGroup(for task: PIMTask, now: Date, calendar: Calendar) -> DueGroup {
        if task.isCompleted { return .completed }
        guard task.due != nil else { return .undated }
        let localDue = TaskDraft.initialPickerDueDate(for: task, calendar: calendar)
        return calendar.compare(localDue, to: now, toGranularity: .day) == .orderedDescending ? .upcoming : .today
    }

    /// Tells how much of a repeating task a delete removes, or `nil` for a task that does not repeat.
    static func deletionMessage(for task: PIMTask) -> String? {
        if task.recurrenceID != nil {
            String(
                localized: "Only this occurrence is deleted. The rest of the repeating task stays.",
                bundle: .module
            )
        } else if task.isRepeatingSeries {
            String(
                localized: "This task repeats. All its occurrences are deleted, including changed ones.",
                bundle: .module
            )
        } else {
            nil
        }
    }

    /// Smallest touch target for the completion toggle, in points.
    static let minimumToggleSize: CGFloat = 44

    /// The toggle's label.
    static func toggleLabel() -> String {
        String(localized: "Completed", bundle: .module)
    }

    /// The toggle's value: "Yes" when the task is completed, otherwise "No".
    static func toggleValue(for task: PIMTask) -> String {
        task.isCompleted
            ? String(localized: "Yes", bundle: .module)
            : String(localized: "No", bundle: .module)
    }

    /// Whether the due date has passed on a task that is still open.
    ///
    /// Floating date-only tasks (`DUE;VALUE=DATE:...` / Google Tasks) become
    /// overdue only once their floating UTC calendar day is strictly before the
    /// user's local Gregorian calendar day for `now`.
    static func isOverdue(_ task: PIMTask, now: Date, calendar: Calendar = .current) -> Bool {
        guard let due = task.due, !task.isCompleted else { return false }
        if task.isDueDateOnly {
            var localGregorian = Calendar(identifier: .gregorian)
            localGregorian.timeZone = calendar.timeZone
            let localDayComponents = localGregorian.dateComponents([.year, .month, .day], from: now)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let utcTodayStart = utc.date(from: localDayComponents) ?? utc.startOfDay(for: now)
            return utc.startOfDay(for: due) < utcTodayStart
        }
        return due < now
    }

    /// The word shown (and spoken) next to an overdue date.
    static func overdueText() -> String {
        String(localized: "Overdue", bundle: .module)
    }

    /// The title button and completion control are separately accessible.
    static func rowLabel(
        for task: PIMTask, now: Date, calendar: Calendar, listTitle: String? = nil, readOnly: Bool = false
    ) -> String {
        var parts = [task.title ?? String(localized: "Untitled task", bundle: .module)]
        if let listTitle { parts.append(listTitle) }
        if let dueText = dueText(for: task, calendar: calendar) {
            parts.append(String(localized: "Due \(dueText)", bundle: .module))
            if let time = dueTime(for: task, calendar: calendar) { parts.append(time) }
        } else if !task.isCompleted {
            parts.append(DueGroup.undated.title)
        }
        if isOverdue(task, now: now, calendar: calendar) {
            parts.append(overdueText())
        }
        if task.isCompleted { parts.append(completedText(for: task)) }
        if readOnly { parts.append(String(localized: "Read-only", bundle: .module)) }
        return parts.joined(separator: ", ")
    }

    static func completedText(for task: PIMTask) -> String {
        task.status == .cancelled ? String(localized: "Cancelled", bundle: .module) : toggleLabel()
    }

    /// Date sections already say "No date" or "Completed". Keep both in the spoken row label.
    static func showsDateColumn(for task: PIMTask, sectionID: String) -> Bool {
        guard sectionID != task.collectionID else { return true }
        switch DueGroup(rawValue: sectionID) {
        case .undated: return false
        case .completed: return task.status == .cancelled
        default: return true
        }
    }

    static func dateColumn(for task: PIMTask, now: Date, calendar: Calendar) -> String {
        if task.isCompleted { return completedText(for: task) }
        guard task.due != nil else { return DueGroup.undated.title }
        let localDue = TaskDraft.initialPickerDueDate(for: task, calendar: calendar)
        if calendar.isDate(localDue, inSameDayAs: now), let time = dueTime(for: task, calendar: calendar) {
            return time
        }
        return shortDay(localDue, now: now, calendar: calendar)
    }

    /// The shortest text that still tells which day it is: "Tomorrow", "Thursday", "May 26" or,
    /// in another year, "May 26, 2027".
    static func shortDay(_ day: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)
        ).day ?? 0
        let style: Date.FormatStyle
        switch days {
        case -1: return String(localized: "Yesterday", bundle: .module)
        case 0: return String(localized: "Today", bundle: .module)
        case 1: return String(localized: "Tomorrow", bundle: .module)
        case 2 ... 6: style = .dateTime.weekday(.wide)
        default:
            let isThisYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
            style = isThisYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year()
        }
        return day.formatted(CalendarGridLayout.displayStyle(style, calendar: calendar))
    }

    private static func dueTime(for task: PIMTask, calendar: Calendar) -> String? {
        guard !task.isDueDateOnly, let due = task.due else { return nil }
        return due.formatted(CalendarGridLayout.displayStyle(.dateTime.hour().minute(), calendar: calendar))
    }

    /// The abbreviated due date shown for a task, honoring floating date-only semantics.
    static func dueText(for task: PIMTask, calendar: Calendar) -> String? {
        guard let due = task.due else { return nil }
        return dueText(due, isDateOnly: task.isDueDateOnly, calendar: calendar)
    }

    /// The abbreviated due date shown in the row. Floating date-only tasks format
    /// their stored UTC calendar day without shifting into local time.
    static func dueText(_ due: Date, isDateOnly: Bool = false, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        if isDateOnly {
            var utcCalendar = Calendar(identifier: .gregorian)
            utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            style.calendar = utcCalendar
            style.timeZone = utcCalendar.timeZone
        } else {
            style.calendar = calendar
            style.timeZone = calendar.timeZone
        }
        style.locale = calendar.locale ?? .current
        return due.formatted(style)
    }
}

extension PIMTask {
    /// Tells the rows of a repeating task apart. Its changed occurrences have the same `id` as the
    /// series, because the server stores them as one object.
    var rowID: ID {
        recurrenceID.map { "\(id)|\($0.timeIntervalSinceReferenceDate)" } ?? id
    }
}
