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

/// What a repeating event would leave behind when Brev has to rebuild it from the fields it reads,
/// because the other calendar belongs to another provider or account.
enum PIMSeriesLoss: Sendable {
    /// Occurrences with changes of their own, or deleted ones that only the provider knows about.
    case occurrences
    /// Properties that Brev does not read, or that the other calendar would give another meaning.
    case details
}

extension PIMEventICSWriter {
    /// Whether the stored object repeats, or holds changed occurrences of something that does.
    static func isSeries(_ document: String) -> Bool {
        guard let root = PIMICSComponent(calendar: document) else { return false }
        let events = root.indices(of: "VEVENT").compactMap { root[$0] }
        return events.count > 1 || events.contains { !$0.lines("RRULE").isEmpty || !$0.lines("RDATE").isEmpty }
    }

    /// Whether `saved` has every property of every event in `copy`. Servers may add their own, but
    /// one that dropped something did not store the whole copy.
    static func holdsAll(of copy: String, in saved: String) -> Bool {
        func events(_ document: String) -> [Set<String>] {
            guard let root = PIMICSComponent(calendar: document) else { return [] }
            return root.indices(of: "VEVENT").compactMap { root[$0] }.map { event in
                Set(event.unfoldedLines.filter { !hasRevisionDate($0) })
            }
        }
        let (sent, found) = (events(copy), events(saved))
        return !sent.isEmpty && sent.count == found.count
            && sent.allSatisfy { event in found.contains { event.isSubset(of: $0) } }
    }

    private static func hasRevisionDate(_ line: String) -> Bool {
        ["DTSTAMP", "LAST-MODIFIED", "CREATED", "SEQUENCE"].contains { line.hasPrefix($0) }
    }

    /// What the repeating event in `document` would lose on its way to Google, or `nil` when Brev
    /// can rebuild all of it.
    static func seriesLoss(in document: String) -> PIMSeriesLoss? {
        guard let root = PIMICSComponent(calendar: document) else { return .details }
        let events = root.indices(of: "VEVENT").compactMap { root[$0] }
        guard events.count == 1, let event = events.first, event.lines("RECURRENCE-ID").isEmpty,
              event.lines("RDATE").isEmpty else { return .occurrences }
        let others = root.items.indices.compactMap { root[$0]?.name }.filter { $0 != "VTIMEZONE" }
        let summary = event.lines("SUMMARY").first?.value
        guard others.count == 1, event.lines("RRULE").count == 1, let start = event.lines("DTSTART").first,
              hasSharedForm(start) else { return .details }
        let canRebuild = event.items.allSatisfy { item in
            switch item {
            case .line(let line): isPlain(line, start: start)
            case .component(let alarm): isPlain(alarm: alarm, summary: summary)
            }
        }
        return canRebuild ? nil : .details
    }

    /// Google repeats an event on the clock of a named zone. A series on UTC or on the device's own
    /// clock would move when daylight saving starts or ends.
    private static func hasSharedForm(_ start: PIMICSLine) -> Bool {
        start.isDateOnly || start.parameter("TZID").map { TimeZone(identifier: $0) != nil } == true
    }

    private static func isPlain(_ line: PIMICSLine, start: PIMICSLine) -> Bool {
        let value = line.value.uppercased()
        switch line.name {
        case "UID", "DTSTAMP", "CREATED", "LAST-MODIFIED", "SEQUENCE", "RRULE", "DURATION":
            return true
        case "SUMMARY", "LOCATION", "DESCRIPTION":
            return line.parameters.allSatisfy { $0.name.uppercased() == "LANGUAGE" }
        case "DTSTART", "DTEND", "EXDATE":
            return line.isDateOnly == start.isDateOnly && line.parameter("TZID") == start.parameter("TZID")
        case "STATUS":
            return ["CONFIRMED", "TENTATIVE"].contains(value)
        // The values an event without the property has.
        case "TRANSP":
            return value == "OPAQUE"
        case "CLASS":
            return value == "PUBLIC"
        case "PRIORITY":
            return value == "0"
        default:
            return false
        }
    }

    /// Whether `alarm` is nothing more than a message some time before the start.
    private static func isPlain(alarm: PIMICSComponent, summary: String?) -> Bool {
        guard alarm.name == "VALARM", let trigger = alarm.lines("TRIGGER").first,
              let minutes = ICSParser.parseTriggerMinutes(trigger.value), (0 ... 40320).contains(minutes),
              trigger.parameters.allSatisfy({ ["START", "DURATION"].contains($0.value.uppercased()) })
        else { return false }
        let texts = [summary, "Reminder", "This is an event reminder"].compactMap(\.self)
        return alarm.items.allSatisfy { item in
            guard case .line(let line) = item else { return false }
            switch line.name {
            case "TRIGGER", "UID", "X-WR-ALARMUID": return true
            case "ACTION": return line.value.uppercased() == "DISPLAY"
            case "DESCRIPTION": return texts.contains(line.value)
            default: return false
            }
        }
    }
}

extension GoogleCalendarEventWriter {
    /// Whether a Google event has only fields that Brev reads and every calendar can hold.
    static func hasOnlyPlainFields(_ event: [String: Any]) -> Bool {
        let bookkeeping: Set<String> = [
            "kind", "etag", "id", "status", "htmlLink", "created", "updated", "creator", "iCalUID", "sequence",
            "summary", "description", "location", "start", "end",
        ]
        return event.allSatisfy { key, value in
            switch key {
            case "recurrence":
                let rules = value as? [String] ?? []
                return rules.count == 1 && rules[0].uppercased().hasPrefix("RRULE:")
            case "organizer":
                return (value as? [String: Any])?["self"] as? Bool == true
            case "reminders":
                let overrides = (value as? [String: Any])?["overrides"] as? [[String: Any]] ?? []
                return overrides.allSatisfy { $0["method"] as? String == "popup" }
            case "eventType", "visibility":
                return value as? String == "default"
            case "transparency":
                return value as? String == "opaque"
            default:
                return bookkeeping.contains(key)
            }
        }
    }
}
