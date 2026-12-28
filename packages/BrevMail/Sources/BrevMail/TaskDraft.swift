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

/// Editable form state for the task editor (ADR-0072 #12).
///
/// The draft owns every field the editor renders and converts to and
/// from PIMTask. Provider identity fields (uid, providerItemKey,
/// providerVersion, rawPayload) ride along untouched so an edit
/// round-trips the record the provider owns while the user-facing
/// fields carry the edits.
public struct TaskDraft: Sendable, Hashable {
    public var title = ""
    public var notes = ""
    /// Due date; nil clears it. Google stores the date only.
    public var due: Date?
    public var status: PIMTaskStatus = .needsAction
    /// The write target: a collection ID on the source being edited.
    public var targetID: String?

    // Provider identity carried through edits; always nil on create.
    var uid: String?
    var recurrenceID: Date?
    var providerItemKey: String?
    var providerVersion: String?
    var rawPayload: String?
    var providerUpdatedAt: Date?
    var position: String?
    var parentKey: String?
    var links: [String] = []
    var completedAt: Date?
    var originalDue: Date?
    var dueIsDateOnly = false
    /// True once the user explicitly selected a date/time in the editor picker,
    /// ensuring timed conversions survive even when the chosen local instant
    /// equals the original UTC midnight instant (e.g. 01:00 CET or Dec 11 16:00 PST).
    public private(set) var didExplicitlySetTimedDue = false
    /// The day the user chose without a time, stored like every such day, at midnight UTC.
    private var chosenDay: Date?
    /// The collection the edited task belongs to, for move detection.
    var originalCollectionID: PIMCollection.ID?

    /// A blank draft for a new task.
    public init() {}

    /// A draft pre-filled from a cached task for editing.
    public init(task: PIMTask) {
        title = task.title ?? ""
        notes = task.notes ?? ""
        due = task.due
        status = task.status
        targetID = task.collectionID
        originalCollectionID = task.collectionID
        uid = task.uid
        recurrenceID = task.recurrenceID
        providerItemKey = task.providerItemKey
        providerVersion = task.providerVersion
        rawPayload = task.rawPayload
        providerUpdatedAt = task.providerUpdatedAt
        position = task.position
        parentKey = task.parentKey
        links = task.links
        completedAt = task.completedAt
        originalDue = task.due
        dueIsDateOnly = task.isDueDateOnly
    }

    /// Whether the due date is a day without a time: the user chose one, or the
    /// task had one and `due` was not changed.
    var resolvedDueIsDateOnly: Bool {
        guard let due, !didExplicitlySetTimedDue else { return false }
        return due == chosenDay || (dueIsDateOnly && due == originalDue)
    }

    /// Sets the due date the way the editor shows it.
    /// - Parameters:
    ///   - date: A moment in the user's time zone, or `nil` for no due date.
    ///   - hasTime: Whether the hour counts, or only the day.
    ///   - calendar: The user's calendar, which decides the day `date` is on.
    public mutating func setDue(_ date: Date?, hasTime: Bool, calendar: Calendar = .current) {
        guard let date else {
            due = nil
            return
        }
        guard !hasTime else {
            setDueFromPicker(date)
            return
        }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        chosenDay = utc.date(from: local.dateComponents([.year, .month, .day], from: date))
        due = chosenDay
        didExplicitlySetTimedDue = false
    }

    /// Updates `due` from an explicit date+time picker edit, marking the draft
    /// timed even if the selected local date+time lands on the same UTC instant
    /// as the original floating midnight-UTC value.
    public mutating func setDueFromPicker(_ pickedDate: Date) {
        due = pickedDate
        didExplicitlySetTimedDue = true
    }

    /// Returns the local `Date` a date+time picker should display for `task` (or `defaultDate`
    /// when creating a task or editing an undated task).
    ///
    /// Floating date-only tasks (`DUE;VALUE=DATE:...` / Google Tasks) are stored at UTC midnight;
    /// presenting that raw instant west of UTC shows the previous calendar day (e.g. Dec 11 16:00
    /// in Los Angeles for Dec 12). Mapping the floating UTC `(year, month, day)` onto that same
    /// local calendar day ensures hour-only edits keep the intended day while `draft.due` stays
    /// untouched until the picker changes.
    public static func initialPickerDueDate(
        for task: PIMTask?,
        calendar: Calendar = .current,
        defaultDate: Date = Date().addingTimeInterval(86400)
    ) -> Date {
        guard let task, let due = task.due else { return defaultDate }
        guard task.isDueDateOnly else { return due }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let floatingDay = utc.dateComponents([.year, .month, .day], from: due)
        var localGregorian = Calendar(identifier: .gregorian)
        localGregorian.timeZone = calendar.timeZone
        return localGregorian.date(from: floatingDay) ?? due
    }

    /// Whether the draft has enough to save — a non-empty title.
    public var isSaveEnabled: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Folds the draft into a PIMTask for the write path. On create the
    /// caller supplies the target collection; identity fields are nil
    /// and the service assigns provider keys.
    public func task(
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) -> PIMTask {
        var result = PIMTask(
            id: providerItemKey.map {
                PIMTask.makeID(
                    collectionID: collectionID,
                    providerItemKey: $0
                )
            } ?? "draft",
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: providerItemKey ?? "",
            providerVersion: providerVersion,
            uid: uid,
            recurrenceID: recurrenceID,
            title: title,
            notes: notes.isEmpty ? nil : notes,
            due: due,
            dueIsDateOnly: resolvedDueIsDateOnly,
            completedAt: status == .completed
                ? (completedAt ?? Date())
                : nil,
            status: status,
            position: position,
            parentKey: parentKey,
            links: links,
            rawPayload: rawPayload,
            providerUpdatedAt: providerUpdatedAt
        )
        if didExplicitlySetTimedDue || resolvedDueIsDateOnly {
            result.dueIsDateOnly = resolvedDueIsDateOnly
        }
        return result
    }
}
