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

/// Serializes a `PIMTask` into an RFC 5545 `VCALENDAR`/`VTODO`
/// payload for CalDAV PUT and as the interchange form for edits
/// (ADR-0072 #12).
///
/// The writer emits the fields the shared model owns: UID, DTSTAMP,
/// SUMMARY, DESCRIPTION, DUE (UTC timestamp or `VALUE=DATE` when
/// `task.isDueDateOnly` is true), COMPLETED, STATUS, X-APPLE-SORT-ORDER,
/// RELATED-TO;RELTYPE=PARENT, URL, and LAST-MODIFIED. `vcalendar(for:)`
/// emits a clean canonical VTODO for a new item. Edits go through
/// `mergedCalendar(for:into:)`, which changes only the edited properties
/// inside the stored object.
public enum PIMTaskICSWriter {
    /// Serializes one task as a complete VCALENDAR document with CRLF
    /// line endings and 75-octet folding.
    ///
    /// - Parameters:
    ///   - task: The task to serialize. `uid` falls back to the
    ///     provider item key when absent.
    ///   - dtstamp: The DTSTAMP value — injectable for tests.
    public static func vcalendar(
        for task: PIMTask,
        dtstamp: Date = Date()
    ) -> String {
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:\(PIMEventICSWriter.productID)",
            "CALSCALE:GREGORIAN",
            "BEGIN:VTODO",
        ]
        lines.append("UID:" + (task.uid ?? task.providerItemKey))
        lines.append("DTSTAMP:" + utcStamp(dtstamp))
        if let summary = task.title, !summary.isEmpty {
            lines.append("SUMMARY:" + escape(summary))
        }
        if let notes = task.notes, !notes.isEmpty {
            lines.append("DESCRIPTION:" + escape(notes))
        }
        if let due = task.due {
            if task.isDueDateOnly {
                lines.append("DUE;VALUE=DATE:" + utcDateOnly(due))
            } else {
                lines.append("DUE:" + utcStamp(due))
            }
        }
        if let completedAt = task.completedAt {
            lines.append("COMPLETED:" + utcStamp(completedAt))
        }
        lines.append("STATUS:" + statusText(task.status))
        if task.status == .completed {
            // PERCENT-COMPLETE is implied by STATUS:COMPLETED; emit it
            // so clients that filter on percent see the task as done.
            lines.append("PERCENT-COMPLETE:100")
        }
        if let position = task.position, !position.isEmpty {
            lines.append("X-APPLE-SORT-ORDER:" + position)
        }
        if let parentKey = task.parentKey, !parentKey.isEmpty {
            lines.append("RELATED-TO;RELTYPE=PARENT:" + parentKey)
        }
        for link in task.links where !link.isEmpty {
            lines.append("URL:" + link)
        }
        if let updated = task.providerUpdatedAt {
            lines.append("LAST-MODIFIED:" + utcStamp(updated))
        }
        lines.append("END:VTODO")
        lines.append("END:VCALENDAR")
        return lines.map(PIMEventICSWriter.fold).joined(separator: "\r\n") + "\r\n"
    }

    // MARK: - Status

    static func statusText(_ status: PIMTaskStatus) -> String {
        switch status {
        case .needsAction: "NEEDS-ACTION"
        case .inProcess: "IN-PROCESS"
        case .completed: "COMPLETED"
        case .cancelled: "CANCELLED"
        }
    }

    // MARK: - Escaping and folding

    /// RFC 5545 TEXT escaping: backslash first, then semicolon, comma,
    /// and newline.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// "yyyyMMdd" in UTC — date-only DUE (`VALUE=DATE`).
    private static func utcDateOnly(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "yyyyMMddTHHmmssZ" in UTC — DUE/COMPLETED/DTSTAMP/LAST-MODIFIED.
    private static func utcStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }
}

// MARK: - Editing a stored object

extension PIMTaskICSWriter {
    /// Applies an edit to the task object last read from the server.
    ///
    /// Compares `task` with `task.rawPayload`, the object the edit started from, and rewrites
    /// only the properties that changed. Everything else in `document` keeps its original text,
    /// including the repeat rule, alarms, time zones and properties Brev does not read.
    ///
    /// - Parameter replacementUID: Gives a copy in another list its own identity.
    /// - Returns: The edited object and the position of the edited task in it, or `nil` when
    ///   `document` does not contain the task.
    static func mergedCalendar(
        for task: PIMTask,
        into document: String,
        replacementUID: String? = nil,
        dtstamp: Date = Date()
    ) -> (ics: String, index: Int)? {
        guard var root = PIMICSComponent(calendar: document) else { return nil }
        let parsed = ICSParser.parseTasks(from: document)
        let slots = root.indices(of: "VTODO")
        guard slots.count == parsed.count, let index = editedComponent(for: task, in: parsed),
              var todo = root[slots[index]] else { return nil }
        let current = parsed[index]
        let originals = task.rawPayload.map(ICSParser.parseTasks) ?? []
        let original = editedComponent(for: task, in: originals).map { originals[$0] } ?? current
        func edited<Value: Equatable>(_ value: Value, _ read: (ICSParser.ParsedTask) -> Value) -> Bool {
            value != read(original) && value != read(current)
        }

        if edited(task.title.nonEmpty, \.summary.nonEmpty) {
            todo.replace("SUMMARY", with: task.title.nonEmpty.map { ["SUMMARY:" + escape($0)] } ?? [])
        }
        if edited(task.notes.nonEmpty, \.description.nonEmpty) {
            todo.replace("DESCRIPTION", with: task.notes.nonEmpty.map { ["DESCRIPTION:" + escape($0)] } ?? [])
        }
        if edited(DueValue(date: task.due, isDateOnly: task.isDueDateOnly), {
            DueValue(date: $0.due, isDateOnly: $0.dueIsDateOnly)
        }) {
            // A new time follows the zone of the old one, or of DTSTART.
            let zoned = (todo.lines("DUE") + todo.lines("DTSTART")).first { !$0.isDateOnly }
            todo.replace("DUE", with: task.due.map { due in
                ["DUE" + PIMEventICSWriter.dateValueSuffix(
                    due, isAllDay: task.isDueDateOnly, timeZoneIdentifier: zoned?.parameter("TZID"),
                    replacing: zoned, tzOffsets: root.tzOffsets
                )]
            } ?? [])
            // RFC 5545 §3.6.2: a task has DUE or DURATION, not both.
            if task.due != nil { todo.replace("DURATION", with: []) }
        }
        // The status and its timestamp describe one choice, so an edit to either writes both.
        if edited(Completion(status: task.status, date: task.completedAt), {
            Completion(status: PIMTaskStatus(rawValue: $0.status), date: $0.completed)
        }) {
            if task.status != PIMTaskStatus(rawValue: current.status) {
                todo.replace("STATUS", with: ["STATUS:" + statusText(task.status)])
            }
            if task.status == .completed {
                todo.replace("PERCENT-COMPLETE", with: ["PERCENT-COMPLETE:100"])
            } else if current.percentComplete == 100 {
                todo.replace("PERCENT-COMPLETE", with: [])
            }
            todo.replace("COMPLETED", with: task.completedAt.map { ["COMPLETED:" + utcStamp($0)] } ?? [])
        }
        if edited(task.position.nonEmpty, \.sortOrder.nonEmpty) {
            let name = todo.lines("X-APPLE-SORT-ORDER").isEmpty && !todo.lines("X-SORT-ORDER").isEmpty
                ? "X-SORT-ORDER" : "X-APPLE-SORT-ORDER"
            todo.replace(name, with: task.position.nonEmpty.map { ["\(name):\($0)"] } ?? [])
        }
        if edited(task.parentKey.nonEmpty, \.parentUID.nonEmpty) {
            todo.replace("RELATED-TO", with: task.parentKey.nonEmpty.map { ["RELATED-TO;RELTYPE=PARENT:" + $0] } ?? []) {
                // PARENT is the default relationship.
                ($0.parameter("RELTYPE") ?? "PARENT").uppercased() == "PARENT"
            }
        }
        let links = task.links.filter { !$0.isEmpty }
        if edited(links, \.links) {
            todo.rewrite("URL", "ATTACH") { line in
                original.links.contains(line.value) && !links.contains(line.value) ? nil : line
            }
            for link in links where !current.links.contains(link) && !original.links.contains(link) {
                // RFC 5545 allows one URL per task. Other links are attachments.
                let property = todo.lines("URL").isEmpty ? "URL:" : "ATTACH;VALUE=URI:"
                todo.append(property + link)
            }
        }
        todo.markRevised(dtstamp)

        root[slots[index]] = todo
        if let replacementUID {
            for slot in slots {
                root[slot]?.replace("UID", with: ["UID:" + replacementUID])
            }
        }
        root.replace("METHOD", with: [])
        return (root.serialized, index)
    }

    /// Removes one changed occurrence from the task object last read from the server.
    ///
    /// The series excludes the date with EXDATE, or it would show an unchanged occurrence there instead.
    ///
    /// - Returns: The rest of the object and whether it still holds a task, or `nil` when `document` has
    ///   neither the occurrence nor its exclusion, or when the change also covers later occurrences.
    static func removingOccurrence(
        _ recurrenceID: Date,
        uid: String?,
        from document: String,
        dtstamp: Date = Date()
    ) -> (ics: String, isEmpty: Bool)? {
        guard var root = PIMICSComponent(calendar: document) else { return nil }
        let parsed = ICSParser.parseTasks(from: document)
        let slots = root.indices(of: "VTODO")
        guard slots.count == parsed.count else { return nil }
        let positions = parsed.indices.filter { parsed[$0].uid == uid }
        let removed = positions.filter { parsed[$0].recurrenceID == recurrenceID }.map { slots[$0] }
        let dates = removed.compactMap { root[$0]?.lines("RECURRENCE-ID").first }
        guard dates.allSatisfy({ $0.parameter("RANGE") == nil }) else { return nil }

        let tzOffsets = root.tzOffsets
        func excludes(_ line: PIMICSLine) -> Bool {
            line.value.split(separator: ",").contains { value in
                PIMEventICSWriter.parseICSDate(
                    String(value), isAllDay: line.isDateOnly, tzid: line.parameter("TZID"), tzOffsets: tzOffsets
                ) == recurrenceID
            }
        }
        var isExcluded = false
        for slot in positions.filter({ parsed[$0].recurrenceID == nil }).map({ slots[$0] }) {
            guard var series = root[slot] else { continue }
            if series.lines("EXDATE").contains(where: excludes) {
                isExcluded = true
            } else if let date = dates.first {
                let form = date.parameters.filter { ["VALUE", "TZID"].contains($0.name.uppercased()) }
                series.append("EXDATE" + form.map { ";\($0.name)=\($0.value)" }.joined() + ":" + date.value)
                series.markRevised(dtstamp)
                root[slot] = series
            }
        }
        guard isExcluded || !removed.isEmpty else { return nil }
        for slot in removed.reversed() {
            root.items.remove(at: slot)
        }
        root.replace("METHOD", with: [])
        return (root.serialized, root.indices(of: "VTODO").isEmpty)
    }

    private struct DueValue: Equatable {
        let date: Date?
        let isDateOnly: Bool
    }

    private struct Completion: Equatable {
        let status: PIMTaskStatus
        let date: Date?
    }

    /// The component `task` was read from. A series and its changed occurrences differ only in
    /// `RECURRENCE-ID`; every other field can be part of the edit.
    static func editedComponent(for task: PIMTask, in parsed: [ICSParser.ParsedTask]) -> Int? {
        let occurrences = parsed.indices.filter { parsed[$0].recurrenceID == task.recurrenceID }
        return closestComponent(to: task, in: parsed, among: occurrences)
    }

    /// The component among `candidates` whose fields match `task` best.
    static func closestComponent(
        to task: PIMTask,
        in parsed: [ICSParser.ParsedTask],
        among candidates: some Sequence<Int>
    ) -> Int? {
        func score(_ component: ICSParser.ParsedTask) -> Int {
            [
                component.uid == task.uid, component.due == task.due, component.summary == task.title,
                component.description == task.notes, component.completed == task.completedAt,
                PIMTaskStatus(rawValue: component.status) == task.status,
            ].filter(\.self).count
        }
        return candidates.reduce(nil as Int?) { best, index in
            guard let best else { return index }
            return score(parsed[index]) > score(parsed[best]) ? index : best
        }
    }
}

extension String? {
    /// Providers report an absent text property as either `nil` or an empty value.
    var nonEmpty: String? { self?.isEmpty == false ? self : nil }
}
