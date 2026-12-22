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

extension PIMEventICSWriter {
    /// The calendar object to store for an edited event.
    ///
    /// Compares `event` with `event.rawPayload`, the object the edit started from, and rewrites
    /// only the properties that changed, in the component the event came from. Everything else in
    /// `document` keeps its original text: other occurrences, time zones, alarms and properties
    /// Brev does not read.
    ///
    /// - Parameter addingOccurrence: Whether an occurrence that `document` does not list still follows
    ///   the series, and so becomes a changed occurrence beside it.
    /// - Returns: `nil` when `document` does not hold the event. Writing the event on its own would
    ///   then replace everything else in the object.
    static func calendarData(
        for event: PIMEvent, into document: String, addingOccurrence: Bool = true, dtstamp: Date = Date()
    ) -> String? {
        guard var root = PIMICSComponent(calendar: document) else { return nil }
        let parsed = ICSParser.parseEvents(from: document)
        let slots = root.indices(of: "VEVENT")
        guard slots.count == parsed.count, let index = parsed.firstIndex(where: event.isStored(as:)),
              let component = root[slots[index]] else {
            guard addingOccurrence, let recurrenceID = event.recurrenceID,
                  parsed.contains(where: { $0.recurrenceID == nil && $0.uid == event.uid })
            else { return nil }
            var series = event
            series.recurrenceID = nil
            series.rawPayload = document
            return upsertingOccurrenceException(event, originalStart: recurrenceID, in: series, dtstamp: dtstamp)
        }
        var merge = EventMerge(
            event: event,
            original: event.rawPayload.map(ICSParser.parseEvents)?.first(where: event.isStored(as:)) ?? parsed[index],
            current: parsed[index],
            tzOffsets: root.tzOffsets,
            oldStart: component.lines("DTSTART").first,
            component: component
        )
        merge.mergeText()
        merge.mergeTimes()
        merge.mergePeople()
        merge.mergeLinksAndAlarms()
        if event.recurrenceID == nil { merge.mergeRepeat() }
        merge.component.markRevised(dtstamp)
        root[slots[index]] = merge.component

        let uid = component.lines("UID").first?.value
        root.items = root.items.compactMap { item in
            guard case .component(var occurrence) = item, occurrence.name == "VEVENT",
                  occurrence.lines("UID").first?.value == uid else { return item }
            for change in merge.occurrenceChanges {
                guard let date = occurrence.lines("RECURRENCE-ID").first else { break }
                guard let changed = change(date) else { return nil }
                occurrence.rewrite("RECURRENCE-ID") { _ in changed }
            }
            return .component(occurrence)
        }
        // RFC 4791 §4.1: a stored calendar object has no METHOD.
        root.replace("METHOD", with: [])
        return root.serialized
    }

    /// Applies the repeat rule from the editor to the provider's own rule text.
    ///
    /// Only the parts that changed are rewritten. What the editor cannot show stays, such as
    /// `BYDAY=2TU`. A `nil` rule leaves `rules` alone when Brev could not read them to begin with.
    static func rruleValues(
        _ rules: [String],
        applying rule: ICSParser.RecurrenceRule?,
        isAllDay: Bool,
        wasAllDay: Bool
    ) -> [String] {
        let old = rules.first.flatMap(ICSParser.parseRecurrenceRule)
        guard let rule else { return old == nil ? rules : [] }
        guard let old, rule.frequency == old.frequency else { return [rruleValue(for: rule, isAllDay: isAllDay)] }
        // UNTIL has the same form as DTSTART.
        let changesEnd = rule.count != old.count || rule.until != old.until || (rule.until != nil && isAllDay != wasAllDay)
        return rules.enumerated().map { position, text in
            var parts = text.split(separator: ";").map(String.init)
            func set(_ name: String, to value: String?) {
                let part = value.map { [name + "=" + $0] } ?? []
                if let index = parts.firstIndex(where: { $0.uppercased().hasPrefix(name + "=") }) {
                    parts.replaceSubrange(index ... index, with: part)
                } else {
                    parts += part
                }
            }
            if position == 0, rule.interval != old.interval {
                set("INTERVAL", to: rule.interval > 1 ? String(rule.interval) : nil)
            }
            if position == 0, !hasSameWeekdays(rule, as: old) {
                set("BYDAY", to: rule.byDay.map { $0.map(\.rawValue).joined(separator: ",") }.nonEmpty)
            }
            if changesEnd {
                set("COUNT", to: rule.count.map(String.init))
                set("UNTIL", to: rule.until.map { isAllDay ? utcDayStamp($0) : utcStamp($0) })
            }
            return parts.joined(separator: ";")
        }
    }

    fileprivate static func isSameRepeat(_ rule: ICSParser.RecurrenceRule?, as other: ICSParser.RecurrenceRule?) -> Bool {
        guard let rule, let other else { return rule == nil && other == nil }
        return rule.frequency == other.frequency && rule.interval == other.interval
            && rule.count == other.count && rule.until == other.until && hasSameWeekdays(rule, as: other)
    }

    /// The editor shows weekdays for weekly rules only, so their absence elsewhere is not an edit.
    private static func hasSameWeekdays(_ rule: ICSParser.RecurrenceRule, as other: ICSParser.RecurrenceRule) -> Bool {
        Set(rule.byDay ?? []) == Set(other.byDay ?? []) || (rule.frequency != .weekly && rule.byDay == nil)
    }
}

extension PIMEvent {
    /// The RRULE values to write: the provider's own text, with any edit to the repeat settings applied.
    var rruleValues: [String] {
        PIMEventICSWriter.rruleValues(
            recurrenceDescriptor?.rrules ?? [], applying: recurrenceRule,
            isAllDay: isAllDay, wasAllDay: recurrenceDescriptor?.startBasis == .dateOnly
        )
    }

    /// Whether `parsed` holds this event: the series itself, or the same occurrence of it.
    fileprivate func isStored(as parsed: ICSParser.ParsedEvent) -> Bool {
        guard uid == nil || parsed.uid == nil || uid == parsed.uid else { return false }
        guard let recurrenceID, let other = parsed.recurrenceID else {
            return recurrenceID == nil && parsed.recurrenceID == nil
        }
        return abs(other.timeIntervalSince(recurrenceID)) < 1
    }
}

/// One edit on its way into a stored `VEVENT`.
private struct EventMerge {
    typealias Parsed = ICSParser.ParsedEvent

    let event: PIMEvent
    /// What the user saw when the edit started.
    let original: Parsed
    /// What `component` says now.
    let current: Parsed
    let tzOffsets: [String: Int]
    let oldStart: PIMICSLine?
    var component: PIMICSComponent
    /// Follow-up changes to the RECURRENCE-ID of changed occurrences. `nil` removes the occurrence.
    private(set) var occurrenceChanges: [(PIMICSLine) -> PIMICSLine?] = []

    /// Whether the user changed a value that the stored object does not already have.
    private func isEdited<Value: Equatable>(_ value: Value, _ read: (Parsed) -> Value) -> Bool {
        value != read(original) && value != read(current)
    }

    mutating func mergeText() {
        let fields: [(String, String?, (Parsed) -> String?)] = [
            ("SUMMARY", event.summary, \.summary),
            ("LOCATION", event.location, \.location),
            ("DESCRIPTION", event.eventDescription, \.description),
        ]
        for (name, value, read) in fields where isEdited(value.nonEmpty, { read($0).nonEmpty }) {
            component.replace(name, with: value.nonEmpty.map { [name + ":" + PIMEventICSWriter.escape($0)] } ?? [])
        }
        if isEdited(event.status, { PIMEventStatus(rawValue: $0.status) }) {
            component.replace("STATUS", with: ["STATUS:" + PIMEventICSWriter.statusText(event.status)])
        }
    }

    /// The start and end describe one choice, so an edit to either writes both.
    private struct Times: Equatable {
        let start: Date?
        let end: Date?
        let isAllDay: Bool
        let zone: String?
    }

    mutating func mergeTimes() {
        func times(_ parsed: Parsed) -> Times {
            Times(
                start: parsed.start, end: parsed.end, isAllDay: parsed.isAllDay,
                zone: parsed.isAllDay ? nil : parsed.timeZoneIdentifier
            )
        }
        let new = Times(
            start: event.start, end: event.end, isAllDay: event.isAllDay,
            zone: event.isAllDay ? nil : event.timeZoneIdentifier
        )
        guard isEdited(new, times) else { return }
        let old = times(current)
        let changesForm = new.zone != old.zone || new.isAllDay != old.isAllDay
        let startLine = component.lines("DTSTART").first
        if changesForm || new.start != old.start {
            component.replace("DTSTART", with: new.start.map { start in
                ["DTSTART" + PIMEventICSWriter.dateValueSuffix(
                    start, isAllDay: new.isAllDay, timeZoneIdentifier: new.zone, replacing: startLine, tzOffsets: tzOffsets
                )]
            } ?? [])
        }
        let hasDuration = !component.lines("DURATION").isEmpty
        if hasDuration, let start = new.start, let end = new.end, let oldStart = old.start, let oldEnd = old.end,
           end.timeIntervalSince(start) == oldEnd.timeIntervalSince(oldStart) {
            return
        }
        guard hasDuration || changesForm || new.end != old.end else { return }
        let endLine = component.lines("DTEND").first
        // The end may be in another zone than the start, as for a flight.
        let zone = changesForm ? new.zone : endLine.map { $0.parameter("TZID") } ?? new.zone
        component.replace("DTEND", "DURATION", with: new.end.map { end in
            ["DTEND" + PIMEventICSWriter.dateValueSuffix(
                end, isAllDay: new.isAllDay, timeZoneIdentifier: zone, replacing: endLine ?? startLine, tzOffsets: tzOffsets
            )]
        } ?? [])
    }

    mutating func mergePeople() {
        // The organizer is never edited here, only claimed for an event that gets its first guests.
        if let organizer = event.organizer, original.organizer == nil, component.lines("ORGANIZER").isEmpty {
            component.append(PIMEventICSWriter.personLine("ORGANIZER", organizer))
        }
        func find(_ email: String, in people: [ICSParser.ParsedPerson]) -> ICSParser.ParsedPerson? {
            people.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }
        }
        func isAttendee(_ line: PIMICSLine, _ email: String) -> Bool {
            let address = line.value.trimmingCharacters(in: .whitespaces)
            return [email, "mailto:" + email].contains { $0.caseInsensitiveCompare(address) == .orderedSame }
        }
        for person in event.attendees {
            guard let before = find(person.email, in: original.attendees) else {
                if find(person.email, in: current.attendees) == nil {
                    component.append(PIMEventICSWriter.personLine("ATTENDEE", person))
                }
                continue
            }
            let answers = [before, find(person.email, in: current.attendees)].map {
                PIMEventPerson.RSVP(rawValue: $0?.participation)
            }
            guard person.rsvp != .unknown, !answers.contains(person.rsvp) else { continue }
            component.rewrite("ATTENDEE") { line in
                isAttendee(line, person.email)
                    ? line.setting("PARTSTAT", to: PIMEventICSWriter.partstat(person.rsvp)) : line
            }
        }
        for person in original.attendees
            where !event.attendees.contains(where: { $0.email.caseInsensitiveCompare(person.email) == .orderedSame }) {
            component.rewrite("ATTENDEE") { isAttendee($0, person.email) ? nil : $0 }
        }
    }

    mutating func mergeLinksAndAlarms() {
        let join = event.conference?.joinURL ?? event.conferenceURL
        if isEdited(join.nonEmpty, \.conferenceURL.nonEmpty) {
            component.replace("CONFERENCE", "X-GOOGLE-CONFERENCE", with: join.nonEmpty.map {
                [PIMEventICSWriter.conferenceLine(name: event.conference?.name, joinURL: $0)]
            } ?? []) { [current] in $0.value.trimmingCharacters(in: .whitespaces) == current.conferenceURL }
        }
        let links = event.attachments.map(\.url)
        let (oldLinks, currentLinks) = (original.attachments.map(\.url), current.attachments.map(\.url))
        component.rewrite("ATTACH") { line in
            let url = line.value.trimmingCharacters(in: .whitespaces)
            return oldLinks.contains(url) && !links.contains(url) ? nil : line
        }
        for attachment in event.attachments
            where !attachment.url.isEmpty && !oldLinks.contains(attachment.url) && !currentLinks.contains(attachment.url) {
            component.append(PIMEventICSWriter.attachmentLine(attachment))
        }

        let minutes = event.reminders.compactMap(\.minutesBefore)
        component.items.removeAll { [original] item in
            guard case .component(let alarm) = item, alarm.name == "VALARM", let trigger = alarm.lines("TRIGGER").first,
                  let old = ICSParser.parseTriggerMinutes(trigger.value) else { return false }
            return original.reminderMinutes.contains(old) && !minutes.contains(old)
        }
        for reminder in event.reminders {
            guard let new = reminder.minutesBefore, !original.reminderMinutes.contains(new),
                  !current.reminderMinutes.contains(new) else { continue }
            let lines = PIMEventICSWriter.alarmLines(reminder).dropFirst().dropLast()
            component.items.append(.component(PIMICSComponent(name: "VALARM", items: lines.map { .line(PIMICSLine($0)) })))
        }
    }

    mutating func mergeRepeat() {
        let newStart = component.lines("DTSTART").first
        let dates = OccurrenceDates(oldStart: oldStart, tzOffsets: tzOffsets)
        if let newStart, newStart.text != oldStart?.text {
            component.rewrite("EXDATE", "RDATE") { dates.moved($0, to: newStart) }
            occurrenceChanges.append { dates.moved($0, to: newStart) }
        }
        let isRuleEdited = !PIMEventICSWriter.isSameRepeat(event.recurrenceRule, as: original.recurrenceRule)
            && !PIMEventICSWriter.isSameRepeat(event.recurrenceRule, as: current.recurrenceRule)
        let isAllDay = newStart?.isDateOnly == true
        guard isRuleEdited || isAllDay != current.isAllDay else { return }
        let rule = isRuleEdited ? event.recurrenceRule : current.recurrenceRule
        let rules = PIMEventICSWriter.rruleValues(
            component.lines("RRULE").map(\.value), applying: rule, isAllDay: isAllDay, wasAllDay: current.isAllDay
        )
        component.replace("RRULE", with: rules.map { "RRULE:" + $0 })
        if rules.isEmpty, isRuleEdited {
            component.replace("RDATE", "EXDATE", "EXRULE", with: [])
            occurrenceChanges.append { _ in nil }
        } else if let until = rule?.until, until != current.recurrenceRule?.until {
            // Changed and added occurrences after the new end go away with the rest of the series.
            component.rewrite("RDATE") { dates.dropping($0, after: until) }
            occurrenceChanges.append { dates.dropping($0, after: until) }
        }
    }
}

/// EXDATE, RDATE and RECURRENCE-ID name an occurrence by the start the series gives it.
private struct OccurrenceDates {
    let oldStart: PIMICSLine?
    let tzOffsets: [String: Int]

    private func date(_ value: String, in line: PIMICSLine) -> Date? {
        PIMEventICSWriter.parseICSDate(
            value, isAllDay: line.isDateOnly, tzid: line.parameter("TZID"), tzOffsets: tzOffsets
        )
    }

    /// The time on the clock of `start`, written as if that clock were UTC. Occurrences repeat on
    /// this clock, so a move by one hour is one hour here on both sides of a daylight saving change.
    private func clock(_ date: Date, of start: PIMICSLine) -> Date {
        guard !start.isDateOnly, !start.value.hasSuffix("Z") else { return date }
        let zone = PIMEventICSWriter.zone(start.parameter("TZID"), tzOffsets: tzOffsets)
        return date.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: date)))
    }

    /// Moves the dates on `line` as far as the start of the series moved, in the form of the new start.
    func moved(_ line: PIMICSLine, to newStart: PIMICSLine) -> PIMICSLine {
        guard let oldStart, line.isDateOnly == oldStart.isDateOnly,
              let from = date(oldStart.value, in: oldStart), let to = date(newStart.value, in: newStart)
        else { return line }
        let distance = clock(to, of: newStart).timeIntervalSince(clock(from, of: oldStart))
        var stamps: [String] = []
        for value in line.value.split(separator: ",") {
            guard let date = date(String(value), in: line) else { return line }
            let time = clock(date, of: oldStart).addingTimeInterval(distance)
            if newStart.isDateOnly {
                stamps.append(PIMEventICSWriter.utcDayStamp(time))
            } else {
                let stamp = PIMEventICSWriter.utcStamp(time)
                stamps.append(newStart.value.hasSuffix("Z") ? stamp : String(stamp.dropLast()))
            }
        }
        let form = ["VALUE", "TZID"]
        let parameters = newStart.parameters.filter { form.contains($0.name.uppercased()) }
            + line.parameters.filter { !form.contains($0.name.uppercased()) }
        return PIMICSLine(
            line.name + parameters.map { ";\($0.name)=\($0.value)" }.joined() + ":" + stamps.joined(separator: ",")
        )
    }

    /// Removes the dates after `end`. Returns `nil` when none are left.
    func dropping(_ line: PIMICSLine, after end: Date) -> PIMICSLine? {
        let values = line.value.split(separator: ",").map(String.init)
        let kept = values.filter { value in date(value, in: line).map { $0 <= end } ?? true }
        guard kept.count < values.count else { return line }
        guard !kept.isEmpty else { return nil }
        let head = line.text.unicodeScalars.dropLast(line.value.unicodeScalars.count)
        return PIMICSLine(String(head) + kept.joined(separator: ","))
    }
}
