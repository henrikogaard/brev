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

/// Changes to an event that Google already has.
///
/// `PIMEvent.rawPayload` is Google's own record, as it was when the edit started. Only what the user changed since is
/// sent, and Google keeps every field that a PATCH leaves out. A field that is empty now is cleared by name. Without
/// that record Brev cannot tell an emptied field from one it never knew, so it sends what it has and clears nothing.
extension GoogleCalendarEventWriter {
    /// The fields to send for an edited event.
    /// - Parameter originalStart: Which date of a series `event` is, when it is one.
    func changedFields(of event: PIMEvent, originalStart: Date? = nil) -> [String: Any] {
        var changes = fields(for: event)
        // An unchanged repeat rule is left out. An empty list turns repeat off.
        changes["recurrence"] = originalStart != nil || event.rruleValues == (event.recurrenceDescriptor?.rrules ?? [])
            ? nil : recurrenceEntries(for: event)
        guard let record = Self.decoded(event.rawPayload) else { return changes }

        // Neither is for the user to change.
        changes["organizer"] = nil
        changes["iCalUID"] = nil
        for (key, text) in [
            ("summary", event.summary), ("description", event.eventDescription), ("location", event.location),
        ] {
            if Self.trimmed(text) == Self.trimmed(record[key] as? String) {
                changes[key] = nil
            } else if Self.trimmed(text) == nil {
                changes[key] = NSNull()
            }
        }
        if event.status == PIMEventStatus(rawValue: record["status"] as? String) { changes["status"] = nil }
        keepChangedTimes(in: &changes, of: event, record: record, originalStart: originalStart)
        changes["attendees"] = Self.changedGuests(of: event, in: record)
        // Google left some guests out, and must not take the list for the whole of it.
        if changes["attendees"] != nil, record["attendeesOmitted"] as? Bool == true { changes["attendeesOmitted"] = true }
        changes["reminders"] = Self.changedReminders(of: event, in: record)
        changes["attachments"] = Self.changedFiles(of: event, in: record)
        return changes
    }

    /// The event as Google has it once an edit is saved: the copy in the calendar, which a sync may have renewed
    /// since the edit started, with the changes in it.
    func applyingChanges(of event: PIMEvent, originalStart: Date? = nil, to stored: PIMEvent?) -> PIMEvent {
        let changes = changedFields(of: event, originalStart: originalStart)
        let known = stored?.rawPayload ?? event.rawPayload
        var result = event
        if let record = Self.decoded(event.rawPayload) {
            // An editor shows only reminders with a time of their own.
            if changes["reminders"] == nil {
                result.reminders = GoogleCalendarEventSync.mapReminders(record["reminders"] as? [String: Any])
            }
            if let stored, stored.rawPayload != nil {
                result.takeFields(from: stored, except: Set(changes.keys))
            }
        }
        result.rawPayload = payload(known, merging: changes)
        guard originalStart != nil, var record = Self.decoded(result.rawPayload) else { return result }
        // `known` can be the record of the series.
        record["recurrence"] = nil
        record["recurringEventId"] = event.seriesMasterItemKey
        let shown = fields(for: result)
        record["start"] = shown["start"]
        record["end"] = shown["end"]
        result.rawPayload = Self.payload(record)
        return result
    }

    /// Google's record of an event that Brev creates.
    func payload(forNew event: PIMEvent) -> String? {
        payload(nil, merging: fields(for: event))
    }

    // MARK: - Changes

    /// Leaves out the times when they are the same. Google merges new ones with those it has, and refuses a time that
    /// is both a date and a point in time, so the parts that are gone are cleared.
    private func keepChangedTimes(
        in changes: inout [String: Any], of event: PIMEvent, record: [String: Any], originalStart: Date?
    ) {
        let start = record["start"] as? [String: Any] ?? [:]
        let end = record["end"] as? [String: Any] ?? [:]
        var times = [GoogleCalendarEventSync.parseGoogleStartEnd(start), GoogleCalendarEventSync.parseGoogleStartEnd(end)]
        if let originalStart, record["recurringEventId"] == nil, let first = times[0] {
            // The record is that of the series, which has the times of its first date.
            times = times.map { time in time.map { originalStart + $0.timeIntervalSince(first) } }
        }
        // An event without a zone gets one when it starts to repeat, because Google requires it then.
        let zone = (changes["start"] as? [String: Any])?["timeZone"] as? String
        let isSame = [event.start, event.end] == times && event.isAllDay == (start["date"] != nil)
            && (event.isAllDay || zone == start["timeZone"] as? String)
        for (key, old) in [("start", start), ("end", end)] {
            guard !isSame, let new = changes[key] as? [String: Any], !new.isEmpty else {
                changes[key] = nil
                continue
            }
            changes[key] = new.merging(old.mapValues { _ in NSNull() as Any }) { new, _ in new }
        }
    }

    private static func changedGuests(of event: PIMEvent, in record: [String: Any]) -> [[String: Any]]? {
        let guests = record["attendees"] as? [[String: Any]] ?? []
        guard event.attendees != guests.compactMap(GoogleCalendarEventSync.mapPerson) else { return nil }
        return event.attendees.map { person in
            // What Google says about a guest stays, for example that the guest is optional.
            let known = guests.first { ($0["email"] as? String)?.caseInsensitiveCompare(person.email) == .orderedSame }
            return known.map { $0.merging(entry(for: person)) { $1 } } ?? entry(for: person)
        } + guests.filter { GoogleCalendarEventSync.mapPerson($0) == nil }
    }

    private static func changedReminders(of event: PIMEvent, in record: [String: Any]) -> [String: Any]? {
        let reminders = record["reminders"] as? [String: Any]
        guard event.reminders.compactMap(\.minutesBefore)
            != GoogleCalendarEventSync.mapReminders(reminders).compactMap(\.minutesBefore) else { return nil }
        var known = reminders?["overrides"] as? [[String: Any]] ?? []
        var changed = remindersEntry(for: event)
        changed["overrides"] = (changed["overrides"] as? [[String: Any]] ?? []).map { reminder in
            // A reminder that stays keeps its form, such as an email.
            known.firstIndex { $0["minutes"] as? Int == reminder["minutes"] as? Int }.map { known.remove(at: $0) } ?? reminder
        }
        return changed
    }

    private static func changedFiles(of event: PIMEvent, in record: [String: Any]) -> [[String: Any]]? {
        let files = record["attachments"] as? [[String: Any]] ?? []
        guard event.attachments != GoogleCalendarEventSync.mapAttachments(files) else { return nil }
        return event.attachments.map { file in
            files.first { $0["fileUrl"] as? String == file.url } ?? entry(for: file)
        } + files.filter { GoogleCalendarEventSync.mapAttachments([$0]).isEmpty }
    }

    private static func trimmed(_ text: String?) -> String? {
        (text?.trimmingCharacters(in: .whitespacesAndNewlines)).nonEmpty
    }

    // MARK: - Google's record

    private static func decoded(_ payload: String?) -> [String: Any]? {
        payload.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
    }

    private static func payload(_ record: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: record, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A record after a PATCH, which merges objects and removes what is `null`.
    private func payload(_ known: String?, merging fields: [String: Any]) -> String? {
        var record = Self.decoded(known) ?? [:]
        // The request for a video call is no part of the event.
        for (key, value) in fields where key != "conferenceData" {
            if let part = value as? [String: Any] {
                record[key] = (record[key] as? [String: Any] ?? [:]).merging(part) { $1 }.filter { !($1 is NSNull) }
            } else {
                record[key] = value is NSNull ? nil : value
            }
        }
        return Self.payload(record)
    }
}

private extension PIMEvent {
    /// Takes over what the user did not change, named as in a Google event.
    mutating func takeFields(from stored: PIMEvent, except changed: Set<String>) {
        organizer = stored.organizer
        if !changed.contains("summary") { summary = stored.summary }
        if !changed.contains("description") { eventDescription = stored.eventDescription }
        if !changed.contains("location") { location = stored.location }
        if !changed.contains("status") { status = stored.status }
        if !changed.contains("attendees") { attendees = stored.attendees }
        if !changed.contains("reminders") { reminders = stored.reminders }
        if !changed.contains("attachments") { attachments = stored.attachments }
        if !changed.contains("start") {
            (start, end, isAllDay) = (stored.start, stored.end, stored.isAllDay)
            timeZoneIdentifier = stored.timeZoneIdentifier
        }
        if !changed.contains("recurrence") {
            recurrenceRule = stored.recurrenceRule
            recurrenceDescriptor = stored.recurrenceDescriptor
        }
        if !changed.contains("conferenceData") {
            conference = stored.conference
            conferenceURL = stored.conferenceURL
        }
    }
}
