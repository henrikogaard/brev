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

/// Accessibility text for a task row (audit finding P4).
///
/// The row exposes two elements: a text element that speaks the title,
/// notes, due date and "Overdue", and the completion toggle, labelled
/// "Completed" with Yes or No as its value.
enum TaskRowPresentation {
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

    /// Title, notes, due date and "Overdue", comma-joined.
    static func rowLabel(for task: PIMTask, now: Date, calendar: Calendar) -> String {
        var parts = [task.title ?? String(localized: "Untitled task", bundle: .module)]
        if let notes = task.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            parts.append(notes)
        }
        if let dueText = dueText(for: task, calendar: calendar) {
            parts.append(String(localized: "Due \(dueText)", bundle: .module))
        }
        if isOverdue(task, now: now, calendar: calendar) {
            parts.append(overdueText())
        }
        return parts.joined(separator: ", ")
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
