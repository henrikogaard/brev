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

/// Serializes a `PIMEvent` into an RFC 5545 `VCALENDAR` payload for
/// CardDAV PUT and as the interchange form for edits (ADR-0072 #7).
///
/// The writer emits the fields the shared model owns: UID, DTSTAMP,
/// DTSTART/DTEND (VALUE=DATE with an exclusive end for all-day events,
/// TZID for timed events whose zone is known), SUMMARY, LOCATION,
/// DESCRIPTION, STATUS, RRULE, ORGANIZER, ATTENDEE, VALARM reminders,
/// and the conference URL as URL. Repeat rules keep the provider's own
/// text. `vcalendar(for:dtstamp:)` writes a new object. Edits to a stored
/// one go through `calendarData(for:into:dtstamp:)`, which keeps the
/// fields the model does not read.
public enum PIMEventICSWriter {
    /// The product identifier emitted in PRODID.
    public static let productID = "-//Brev//Brev Calendar//EN"

    /// Serializes one event as a complete VCALENDAR document with CRLF
    /// line endings and 75-octet folding.
    ///
    /// - Parameters:
    ///   - event: The event to serialize. `uid` falls back to the
    ///     provider item key when absent; both must exist for a stable
    ///     resource name.
    ///   - dtstamp: The DTSTAMP value — injectable for tests.
    public static func vcalendar(
        for event: PIMEvent,
        dtstamp: Date = Date()
    ) -> String {
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:\(productID)",
            "CALSCALE:GREGORIAN",
        ]
        lines.append("BEGIN:VEVENT")
        lines.append(contentsOf: eventPropertyLines(for: event, dtstamp: dtstamp))
        lines.append("END:VEVENT")
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Produces an updated `VCALENDAR` payload that excludes a single
    /// recurring occurrence via `EXDATE` on the master `VEVENT` and removes
    /// any existing detached `RECURRENCE-ID` subcomponent for that timestamp.
    ///
    /// Preserves all other master properties (including unknown RFC 5545
    /// properties and `VTIMEZONE` blocks) and unrelated sibling exception
    /// subcomponents verbatim.
    public static func excludingOccurrence(
        originalStart: Date,
        in master: PIMEvent,
        existingExceptions: [PIMEvent] = [],
        dtstamp: Date = Date()
    ) -> String {
        var doc = baseDocument(
            master: master,
            existingExceptions: existingExceptions,
            dtstamp: dtstamp
        )
        let basis = resolvedStartBasis(for: master, in: doc)
        let isDateOnly = basis == .dateOnly

        // Remove any detached exception subcomponent matching `originalStart`.
        doc.segments.removeAll { segment in
            guard case .vevent(let lines) = segment else { return false }
            guard let recDate = recurrenceIDDate(in: lines, tzOffsets: doc.tzOffsets) else {
                return false
            }
            return datesMatch(recDate, originalStart, isDateOnly: isDateOnly)
        }

        // Ensure the master VEVENT carries an EXDATE covering `originalStart`.
        if let masterIndex = doc.segments.firstIndex(where: isMasterSegment),
           case .vevent(var masterLines) = doc.segments[masterIndex] {
            let alreadyExcluded = masterLines.contains { line in
                exdateLineMatches(
                    line,
                    target: originalStart,
                    isDateOnly: isDateOnly,
                    tzOffsets: doc.tzOffsets
                )
            }
            if !alreadyExcluded {
                let exdateLine = "EXDATE" + dateValueSuffix(originalStart, basis: basis)
                insertExDateLine(exdateLine, into: &masterLines)
            }
            doc.segments[masterIndex] = .vevent(masterLines)
        }

        return serialize(doc)
    }

    /// Produces an updated `VCALENDAR` payload carrying a detached
    /// `RECURRENCE-ID` exception `VEVENT` subcomponent inside the series
    /// resource.
    ///
    /// - Removes any conflicting `EXDATE` value matching `originalStart` on
    ///   the master `VEVENT` (while keeping unrelated `EXDATE` entries).
    /// - Upserts the detached `VEVENT` carrying the master `UID`, an exact
    ///   `RECURRENCE-ID` matching the master's value type (UTC / TZID /
    ///   all-day), updated display/scheduling fields, and any unknown RFC 5545
    ///   properties preserved from a prior detached subcomponent.
    /// - Leaves all unrelated sibling exceptions and unknown master/calendar
    ///   properties untouched.
    public static func upsertingOccurrenceException(
        _ exception: PIMEvent,
        originalStart: Date,
        in master: PIMEvent,
        existingExceptions: [PIMEvent] = [],
        dtstamp: Date = Date()
    ) -> String {
        var doc = baseDocument(
            master: master,
            existingExceptions: existingExceptions,
            dtstamp: dtstamp
        )
        let basis = resolvedStartBasis(for: master, in: doc)
        let isDateOnly = basis == .dateOnly

        // Remove any conflicting EXDATE entry for `originalStart` on the master.
        if let masterIndex = doc.segments.firstIndex(where: isMasterSegment),
           case .vevent(let masterLines) = doc.segments[masterIndex] {
            let cleanedMaster = removingExDate(
                matching: originalStart,
                isDateOnly: isDateOnly,
                tzOffsets: doc.tzOffsets,
                from: masterLines
            )
            doc.segments[masterIndex] = .vevent(cleanedMaster)
        }

        // Normalize exception identity: must carry master UID, exact
        // originalStart RECURRENCE-ID, and never an RRULE.
        var normalized = exception
        normalized.uid = master.uid ?? exception.uid ?? master.providerItemKey
        normalized.recurrenceRule = nil
        normalized.recurrenceDescriptor = nil
        normalized.recurrenceID = originalStart
        if normalized.timeZoneIdentifier == nil, !normalized.isAllDay {
            normalized.timeZoneIdentifier = master.timeZoneIdentifier
        }

        // Preserve any unmanaged/unknown properties if replacing an existing
        // detached VEVENT for this RECURRENCE-ID.
        let existingIndex = doc.segments.firstIndex { segment in
            guard case .vevent(let lines) = segment,
                  let recDate = recurrenceIDDate(in: lines, tzOffsets: doc.tzOffsets)
            else { return false }
            return datesMatch(recDate, originalStart, isDateOnly: isDateOnly)
        }
        var preservedUnknownLines: [String] = []
        if let existingIndex, case .vevent(let existingLines) = doc.segments[existingIndex] {
            preservedUnknownLines = unmanagedEventLines(from: existingLines)
        }

        var exceptionLines = eventPropertyLines(
            for: normalized,
            dtstamp: dtstamp,
            recurrenceIDBasis: basis
        )
        exceptionLines.append(contentsOf: preservedUnknownLines)

        if let existingIndex {
            doc.segments[existingIndex] = .vevent(exceptionLines)
        } else {
            insertVEventSegment(.vevent(exceptionLines), into: &doc.segments)
        }

        return serialize(doc)
    }

    /// Formats an `RRULE` value (without the `RRULE:` prefix) suitable for
    /// both ICS emission and `PIMRecurrenceDescriptor.rrules`.
    public static func rruleValue(
        for rule: ICSParser.RecurrenceRule,
        isAllDay: Bool = false
    ) -> String {
        recurrenceText(rule, isAllDay: isAllDay)
    }

    /// Formats an `EXDATE` descriptor body (`<params>:<value>`) matching
    /// `basis`, in the exact representation `PIMRecurrenceValidator` expects.
    public static func exdateDescriptorBody(
        for date: Date,
        basis: PIMRecurrenceDescriptor.StartBasis
    ) -> String {
        let suffix = dateValueSuffix(date, basis: basis)
        if suffix.hasPrefix(";") {
            return String(suffix.dropFirst())
        }
        return suffix
    }

    /// Emits all inner property lines (including `VALARM` blocks) for a single
    /// `VEVENT` without `BEGIN:VEVENT` / `END:VEVENT`.
    private static func eventPropertyLines(
        for event: PIMEvent,
        dtstamp: Date,
        recurrenceIDBasis: PIMRecurrenceDescriptor.StartBasis? = nil
    ) -> [String] {
        var lines: [String] = []
        lines.append(
            "UID:" + (event.uid ?? event.providerItemKey)
        )
        lines.append("DTSTAMP:" + utcStamp(dtstamp))
        lines.append(contentsOf: dateLines(for: event))
        if let summary = event.summary, !summary.isEmpty {
            lines.append("SUMMARY:" + escape(summary))
        }
        if let location = event.location, !location.isEmpty {
            lines.append("LOCATION:" + escape(location))
        }
        if let description = event.eventDescription, !description.isEmpty {
            lines.append("DESCRIPTION:" + escape(description))
        }
        if event.status != .confirmed {
            lines.append("STATUS:" + statusText(event.status))
        }
        lines.append(contentsOf: event.rruleValues.map { "RRULE:" + $0 })
        if let exdates = event.recurrenceDescriptor?.exdates,
           !exdates.isEmpty,
           event.recurrenceID == nil {
            for body in exdates {
                let prefix = body.hasPrefix(":") ? "EXDATE" : "EXDATE;"
                lines.append(prefix + body)
            }
        }
        if let recurrenceID = event.recurrenceID {
            let suffix: String
            if let recurrenceIDBasis {
                suffix = dateValueSuffix(recurrenceID, basis: recurrenceIDBasis)
            } else {
                suffix = dateValueSuffix(
                    recurrenceID,
                    isAllDay: event.isAllDay,
                    timeZoneIdentifier: event.timeZoneIdentifier
                )
            }
            lines.append("RECURRENCE-ID" + suffix)
        }
        if let organizer = event.organizer {
            lines.append(personLine("ORGANIZER", organizer))
        }
        for attendee in event.attendees {
            lines.append(personLine("ATTENDEE", attendee))
        }
        // #13: the conference rides as CONFERENCE;VALUE=URI (RFC 7986)
        // — the property the parser reads back — with the LABEL
        // parameter preserved; URL stays for clients that only know
        // the flat link.
        if let conference = event.conference,
           let joinURL = conference.joinURL, !joinURL.isEmpty {
            lines.append(conferenceLine(name: conference.name, joinURL: joinURL))
        }
        if let conferenceURL = event.conferenceURL, !conferenceURL.isEmpty,
           conferenceURL != event.conference?.joinURL {
            lines.append("URL:" + conferenceURL)
        }
        // #14: link attachments ride as ATTACH;VALUE=URI with FMTTYPE
        // and X-FILENAME display metadata — the parser reads both back.
        for attachment in event.attachments where !attachment.url.isEmpty {
            lines.append(attachmentLine(attachment))
        }
        for reminder in event.reminders {
            lines.append(contentsOf: alarmLines(reminder))
        }
        return lines
    }

    static func conferenceLine(name: String?, joinURL: String) -> String {
        var line = "CONFERENCE;VALUE=URI"
        if let name, !name.isEmpty {
            line += ";LABEL=" + name
                .replacingOccurrences(of: ";", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .replacingOccurrences(of: "\n", with: " ")
        }
        return line + ":" + joinURL
    }

    static func attachmentLine(_ attachment: PIMEventAttachment) -> String {
        var line = "ATTACH;VALUE=URI"
        if let mimeType = attachment.mimeType, !mimeType.isEmpty {
            line += ";FMTTYPE=" + escapeParam(mimeType)
        }
        if let title = attachment.title, !title.isEmpty {
            line += ";X-FILENAME=" + escapeParam(title)
        }
        return line + ":" + attachment.url
    }

    // MARK: - Dates

    /// DTSTART/DTEND lines. All-day events emit VALUE=DATE with the
    /// exclusive end the provider stored; timed events emit TZID when
    /// the event carries one, else UTC.
    private static func dateLines(for event: PIMEvent) -> [String] {
        var lines: [String] = []
        if let start = event.start {
            lines.append(
                "DTSTART" + dateValueSuffix(
                    start,
                    isAllDay: event.isAllDay,
                    timeZoneIdentifier: event.timeZoneIdentifier
                )
            )
        }
        if let end = event.end {
            lines.append(
                "DTEND" + dateValueSuffix(
                    end,
                    isAllDay: event.isAllDay,
                    timeZoneIdentifier: event.timeZoneIdentifier
                )
            )
        }
        return lines
    }

    /// The parameter + value suffix for a date property:
    /// ";VALUE=DATE:20260921", ";TZID=Europe/Oslo:20260921T090000", or
    /// ":20260921T090000Z".
    private static func dateValueSuffix(
        _ date: Date,
        isAllDay: Bool,
        timeZoneIdentifier: String?
    ) -> String {
        if isAllDay {
            return ";VALUE=DATE:" + utcDayStamp(date)
        }
        if let tzid = timeZoneIdentifier,
           let zone = TimeZone(identifier: tzid) {
            return ";TZID=" + tzid + ":" + zonedStamp(date, in: zone)
        }
        return ":" + utcStamp(date)
    }

    /// The suffix for a changed date in a stored object. It keeps the zone the property already
    /// had, including floating times and zones that only the object's VTIMEZONE defines.
    static func dateValueSuffix(
        _ date: Date,
        isAllDay: Bool,
        timeZoneIdentifier: String?,
        replacing line: PIMICSLine?,
        tzOffsets: [String: Int]
    ) -> String {
        if isAllDay { return ";VALUE=DATE:" + utcDayStamp(date) }
        guard let tzid = timeZoneIdentifier else {
            guard let line, !line.isDateOnly, line.parameter("TZID") == nil, !line.value.hasSuffix("Z")
            else { return ":" + utcStamp(date) }
            return ":" + zonedStamp(date, in: .current)
        }
        return ";TZID=" + tzid + ":" + zonedStamp(date, in: zone(tzid, tzOffsets: tzOffsets))
    }

    /// The zone `ICSParser` reads `tzid` in, so that a rewritten value parses back to the same time.
    static func zone(_ tzid: String?, tzOffsets: [String: Int]) -> TimeZone {
        tzid.flatMap { TimeZone(identifier: $0) ?? tzOffsets[$0].flatMap(TimeZone.init(secondsFromGMT:)) } ?? .current
    }

    /// The parameter + value suffix for a date property given an explicit
    /// `PIMRecurrenceDescriptor.StartBasis`.
    private static func dateValueSuffix(
        _ date: Date,
        basis: PIMRecurrenceDescriptor.StartBasis
    ) -> String {
        switch basis {
        case .dateOnly:
            return ";VALUE=DATE:" + utcDayStamp(date)
        case .zoned(let tzid):
            if let zone = TimeZone(identifier: tzid) {
                return ";TZID=" + tzid + ":" + zonedStamp(date, in: zone)
            }
            return ":" + utcStamp(date)
        case .utc, .floating, .unknown:
            return ":" + utcStamp(date)
        }
    }

    // MARK: - Recurrence

    private static func recurrenceText(
        _ rule: ICSParser.RecurrenceRule,
        isAllDay: Bool = false
    ) -> String {
        var parts = ["FREQ=" + rule.frequency.rawValue]
        if rule.interval > 1 {
            parts.append("INTERVAL=\(rule.interval)")
        }
        if let count = rule.count {
            parts.append("COUNT=\(count)")
        }
        if let until = rule.until {
            parts.append(
                "UNTIL=" + (isAllDay ? utcDayStamp(until) : utcStamp(until))
            )
        }
        if let byDay = rule.byDay, !byDay.isEmpty {
            parts.append(
                "BYDAY=" + byDay.map(\.rawValue).joined(separator: ",")
            )
        }
        return parts.joined(separator: ";")
    }

    // MARK: - People

    static func personLine(
        _ property: String,
        _ person: PIMEventPerson
    ) -> String {
        var line = property
        if let name = person.name, !name.isEmpty {
            line += ";CN=" + escapeParam(name)
        }
        if person.rsvp != .unknown {
            line += ";PARTSTAT=" + partstat(person.rsvp)
        }
        return line + ":" + address(person.email)
    }

    /// RFC 5545 cal-address is a URI: mailboxes carry the conventional
    /// `mailto:` prefix, while values that are already URIs — a
    /// source's principal URL claimed as ORGANIZER — pass through.
    private static func address(_ value: String) -> String {
        value.contains(":") ? value : "mailto:" + value
    }

    static func partstat(_ rsvp: PIMEventPerson.RSVP) -> String {
        switch rsvp {
        case .accepted: "ACCEPTED"
        case .declined: "DECLINED"
        case .tentative: "TENTATIVE"
        case .needsAction, .unknown: "NEEDS-ACTION"
        case .delegated: "DELEGATED"
        }
    }

    // MARK: - Reminders

    static func alarmLines(_ reminder: PIMEventReminder) -> [String] {
        guard let minutes = reminder.minutesBefore else {
            // Provider-default reminders have no portable trigger —
            // emit nothing rather than inventing one.
            return []
        }
        return [
            "BEGIN:VALARM",
            "ACTION:DISPLAY",
            "TRIGGER:-PT\(minutes)M",
            "END:VALARM",
        ]
    }

    // MARK: - Status

    static func statusText(_ status: PIMEventStatus) -> String {
        switch status {
        case .confirmed: "CONFIRMED"
        case .tentative: "TENTATIVE"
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

    /// Parameter values escape double quotes and the TEXT specials.
    private static func escapeParam(_ text: String) -> String {
        escape(text).replacingOccurrences(of: "\"", with: "'")
    }

    /// Folds a content line at 75 octets per RFC 5545 §3.1 — continuation
    /// lines open with a single space.
    static func fold(_ line: String) -> String {
        var bytes = Array(line.utf8)
        guard bytes.count > 75 else { return line }
        var folded = ""
        var first = true
        while !bytes.isEmpty {
            let limit = first ? 75 : 74
            let chunk = bytes.prefix(limit)
            // Never split inside a multi-byte UTF-8 sequence — back off
            // to the last scalar boundary.
            var take = chunk.count
            // A continuation byte (10xxxxxx) right after the cut means
            // the character straddles the boundary — back off to its
            // lead byte. Checking bytes[take] (first byte of the next
            // chunk) rather than bytes[take - 1] keeps a complete
            // trailing sequence intact.
            while take > 0, take < bytes.count,
                  (bytes[take] & 0b1100_0000) == 0b1000_0000 {
                take -= 1
            }
            if take == 0 { take = chunk.count }
            let piece = bytes.prefix(take)
            folded += (first ? "" : "\r\n ")
                + String(decoding: piece, as: UTF8.self)
            bytes = Array(bytes.dropFirst(take))
            first = false
        }
        return folded
    }

    // MARK: - Date stamps

    /// "yyyyMMddTHHmmssZ" in UTC — the DTSTAMP and floating-free fallback.
    static func utcStamp(_ date: Date) -> String {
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

    /// "yyyyMMdd" in UTC — the VALUE=DATE form for all-day events.
    static func utcDayStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        return String(
            format: "%04d%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0
        )
    }

    /// "yyyyMMddTHHmmss" in the named zone — the TZID form.
    static func zonedStamp(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        return String(
            format: "%04d%02d%02dT%02d%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    // MARK: - Multi-component VCALENDAR manipulation

    private enum CalendarSegment {
        case raw([String])
        case vevent([String])
    }

    private struct CalendarDocument {
        var segments: [CalendarSegment]
        var tzOffsets: [String: Int]
    }

    private struct ParsedLine {
        let name: String
        let params: [String: String]
        let paramsPrefix: String
        let value: String
    }

    private static let managedExceptionProperties: Set<String> = [
        "UID",
        "DTSTAMP",
        "DTSTART",
        "DTEND",
        "SUMMARY",
        "LOCATION",
        "DESCRIPTION",
        "STATUS",
        "RRULE",
        "RECURRENCE-ID",
        "ORGANIZER",
        "ATTENDEE",
        "CONFERENCE",
        "URL",
        "ATTACH",
    ]

    private static func baseDocument(
        master: PIMEvent,
        existingExceptions: [PIMEvent],
        dtstamp: Date
    ) -> CalendarDocument {
        if let raw = master.rawPayload,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = parseDocument(from: raw)
            // An object can hold changed occurrences without their series, for a guest invited to those only.
            if parsed.segments.contains(where: { if case .vevent = $0 { true } else { false } }) {
                return parsed
            }
        }
        var segments: [CalendarSegment] = [
            .raw([
                "BEGIN:VCALENDAR",
                "VERSION:2.0",
                "PRODID:\(productID)",
                "CALSCALE:GREGORIAN",
            ]),
            .vevent(eventPropertyLines(for: master, dtstamp: dtstamp)),
        ]
        let basis = master.recurrenceDescriptor?.startBasis
            ?? (master.isAllDay
                ? .dateOnly
                : (master.timeZoneIdentifier.map { .zoned($0) } ?? .utc))
        for exception in existingExceptions where exception.recurrenceID != nil {
            segments.append(
                .vevent(
                    eventPropertyLines(
                        for: exception,
                        dtstamp: dtstamp,
                        recurrenceIDBasis: basis
                    )
                )
            )
        }
        segments.append(.raw(["END:VCALENDAR"]))
        return CalendarDocument(segments: segments, tzOffsets: [:])
    }

    private static func parseDocument(from raw: String) -> CalendarDocument {
        let unfolded = unfold(raw)
        let lines = unfolded
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        let tzOffsets = parseTimezoneOffsets(from: lines)

        var segments: [CalendarSegment] = []
        var rawBuffer: [String] = []
        var eventBuffer: [String] = []
        var inEvent = false

        func flushRaw() {
            if !rawBuffer.isEmpty {
                segments.append(.raw(rawBuffer))
                rawBuffer.removeAll()
            }
        }

        for line in lines {
            if line == "BEGIN:VEVENT", !inEvent {
                flushRaw()
                inEvent = true
                eventBuffer.removeAll()
                continue
            }
            if line == "END:VEVENT", inEvent {
                segments.append(.vevent(eventBuffer))
                eventBuffer.removeAll()
                inEvent = false
                continue
            }
            if inEvent {
                eventBuffer.append(line)
            } else {
                rawBuffer.append(line)
            }
        }
        if inEvent, !eventBuffer.isEmpty {
            segments.append(.vevent(eventBuffer))
        }
        flushRaw()

        return CalendarDocument(segments: segments, tzOffsets: tzOffsets)
    }

    private static func serialize(_ document: CalendarDocument) -> String {
        var lines: [String] = []
        for segment in document.segments {
            switch segment {
            case .raw(let rawLines):
                // RFC 4791 §4.1: a stored calendar object has no METHOD.
                lines.append(contentsOf: rawLines.filter { parseLine($0)?.name != "METHOD" })
            case .vevent(let eventLines):
                lines.append("BEGIN:VEVENT")
                lines.append(contentsOf: eventLines)
                lines.append("END:VEVENT")
            }
        }
        if lines.first != "BEGIN:VCALENDAR" {
            lines.insert("BEGIN:VCALENDAR", at: 0)
        }
        if lines.last != "END:VCALENDAR" {
            lines.append("END:VCALENDAR")
        }
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func isMasterSegment(_ segment: CalendarSegment) -> Bool {
        guard case .vevent(let lines) = segment else { return false }
        return !lines.contains { parseLine($0)?.name == "RECURRENCE-ID" }
    }

    private static func insertVEventSegment(
        _ segment: CalendarSegment,
        into segments: inout [CalendarSegment]
    ) {
        if let lastIndex = segments.indices.last,
           case .raw(let trailing) = segments[lastIndex],
           let endIndex = trailing.lastIndex(of: "END:VCALENDAR") {
            let before = Array(trailing[..<endIndex])
            let after = Array(trailing[endIndex...])
            segments.remove(at: lastIndex)
            if !before.isEmpty {
                segments.append(.raw(before))
            }
            segments.append(segment)
            segments.append(.raw(after))
        } else {
            segments.append(segment)
        }
    }

    private static func insertExDateLine(
        _ exdateLine: String,
        into masterLines: inout [String]
    ) {
        if let lastRecurrenceIdx = masterLines.lastIndex(where: { line in
            let name = parseLine(line)?.name
            return name == "EXDATE" || name == "RRULE"
        }) {
            masterLines.insert(exdateLine, at: lastRecurrenceIdx + 1)
        } else if let alarmStart = masterLines.firstIndex(of: "BEGIN:VALARM") {
            masterLines.insert(exdateLine, at: alarmStart)
        } else {
            masterLines.append(exdateLine)
        }
    }

    private static func resolvedStartBasis(
        for master: PIMEvent,
        in doc: CalendarDocument
    ) -> PIMRecurrenceDescriptor.StartBasis {
        if let masterSegment = doc.segments.first(where: isMasterSegment),
           case .vevent(let lines) = masterSegment,
           let dtstart = lines.compactMap(parseLine).first(where: { $0.name == "DTSTART" }) {
            if dtstart.params["VALUE"]?.uppercased() == "DATE" {
                return .dateOnly
            }
            if dtstart.value.trimmingCharacters(in: .whitespaces).hasSuffix("Z") {
                return .utc
            }
            if let tzid = dtstart.params["TZID"] {
                return .zoned(tzid)
            }
        }
        if let basis = master.recurrenceDescriptor?.startBasis,
           basis != .unknown, basis != .floating {
            return basis
        }
        if master.isAllDay {
            return .dateOnly
        }
        if let tzid = master.timeZoneIdentifier, !tzid.isEmpty {
            return .zoned(tzid)
        }
        return .utc
    }

    private static func recurrenceIDDate(
        in eventLines: [String],
        tzOffsets: [String: Int]
    ) -> Date? {
        guard let prop = eventLines.compactMap(parseLine).first(where: {
            $0.name == "RECURRENCE-ID"
        }) else { return nil }
        return parseICSDate(
            prop.value,
            isAllDay: prop.params["VALUE"]?.uppercased() == "DATE",
            tzid: prop.params["TZID"],
            tzOffsets: tzOffsets
        )
    }

    private static func exdateLineMatches(
        _ line: String,
        target: Date,
        isDateOnly: Bool,
        tzOffsets: [String: Int]
    ) -> Bool {
        guard let prop = parseLine(line), prop.name == "EXDATE" else {
            return false
        }
        let lineIsAllDay = isDateOnly || prop.params["VALUE"]?.uppercased() == "DATE"
        let values = prop.value.split(separator: ",").map(String.init)
        return values.contains { raw in
            guard let parsed = parseICSDate(
                raw,
                isAllDay: lineIsAllDay,
                tzid: prop.params["TZID"],
                tzOffsets: tzOffsets
            ) else { return false }
            return datesMatch(parsed, target, isDateOnly: lineIsAllDay)
        }
    }

    private static func removingExDate(
        matching target: Date,
        isDateOnly: Bool,
        tzOffsets: [String: Int],
        from masterLines: [String]
    ) -> [String] {
        var output: [String] = []
        for line in masterLines {
            guard let prop = parseLine(line), prop.name == "EXDATE" else {
                output.append(line)
                continue
            }
            let lineIsAllDay = isDateOnly || prop.params["VALUE"]?.uppercased() == "DATE"
            let rawValues = prop.value.split(separator: ",").map(String.init)
            let kept = rawValues.filter { raw in
                guard let parsed = parseICSDate(
                    raw,
                    isAllDay: lineIsAllDay,
                    tzid: prop.params["TZID"],
                    tzOffsets: tzOffsets
                ) else { return true }
                return !datesMatch(parsed, target, isDateOnly: lineIsAllDay)
            }
            if kept.count == rawValues.count {
                output.append(line)
            } else if !kept.isEmpty {
                output.append("EXDATE" + prop.paramsPrefix + ":" + kept.joined(separator: ","))
            }
        }
        return output
    }

    private static func unmanagedEventLines(from lines: [String]) -> [String] {
        var kept: [String] = []
        var inAlarm = false
        for line in lines {
            if line == "BEGIN:VALARM" {
                inAlarm = true
                continue
            }
            if line == "END:VALARM" {
                inAlarm = false
                continue
            }
            if inAlarm { continue }
            guard let prop = parseLine(line) else { continue }
            if !managedExceptionProperties.contains(prop.name) {
                kept.append(line)
            }
        }
        return kept
    }

    static func datesMatch(
        _ lhs: Date,
        _ rhs: Date,
        isDateOnly: Bool
    ) -> Bool {
        if isDateOnly {
            return utcDayStamp(lhs) == utcDayStamp(rhs)
        }
        return abs(lhs.timeIntervalSince(rhs)) < 1.0
    }

    private static func unfold(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n ", with: "")
            .replacingOccurrences(of: "\r\n\t", with: "")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
            .replacingOccurrences(of: "\r ", with: "")
            .replacingOccurrences(of: "\r\t", with: "")
    }

    private static func parseLine(_ line: String) -> ParsedLine? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let lhs = line[..<colon]
        let value = String(line[line.index(after: colon)...])
        let parts = lhs.split(separator: ";", omittingEmptySubsequences: true)
        guard let first = parts.first else { return nil }
        let name = String(first).uppercased()
        let paramsPrefix = String(lhs.dropFirst(first.count))
        var params: [String: String] = [:]
        for piece in parts.dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true)
            if kv.count == 2 {
                params[String(kv[0]).uppercased()] = String(kv[1])
            }
        }
        return ParsedLine(
            name: name,
            params: params,
            paramsPrefix: paramsPrefix,
            value: value
        )
    }

    static func parseTimezoneOffsets(from lines: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        var inVTZ = false
        var inStandard = false
        var currentTZID: String?
        var standardOffset: Int?
        for line in lines {
            if line == "BEGIN:VTIMEZONE" {
                inVTZ = true
                currentTZID = nil
                standardOffset = nil
                continue
            }
            if line == "END:VTIMEZONE" {
                if let tzid = currentTZID, let offset = standardOffset {
                    result[tzid] = offset
                }
                inVTZ = false
                inStandard = false
                continue
            }
            guard inVTZ else { continue }
            if line == "BEGIN:STANDARD" {
                inStandard = true
                continue
            }
            if line == "END:STANDARD" {
                inStandard = false
                continue
            }
            if let prop = parseLine(line) {
                if prop.name == "TZID" {
                    currentTZID = prop.value
                } else if inStandard, prop.name == "TZOFFSETTO" {
                    standardOffset = parseUTCOffset(prop.value)
                }
            }
        }
        return result
    }

    private static func parseUTCOffset(_ raw: String) -> Int? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        let sign: Int
        if s.hasPrefix("+") {
            sign = 1
            s = String(s.dropFirst())
        } else if s.hasPrefix("-") {
            sign = -1
            s = String(s.dropFirst())
        } else {
            sign = 1
        }
        let digits = s.filter(\.isNumber)
        guard digits.count >= 4 else { return nil }
        let hh = Int(digits.prefix(2)) ?? 0
        let mm = Int(digits.dropFirst(2).prefix(2)) ?? 0
        let ss = digits.count >= 6 ? (Int(digits.dropFirst(4).prefix(2)) ?? 0) : 0
        return sign * (hh * 3600 + mm * 60 + ss)
    }

    static func parseICSDate(
        _ raw: String,
        isAllDay: Bool,
        tzid: String?,
        tzOffsets: [String: Int]
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if isAllDay {
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd"
            return formatter.date(from: trimmed)
        }
        if trimmed.hasSuffix("Z") {
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return formatter.date(from: trimmed)
        }
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        if let tzid {
            if let zone = TimeZone(identifier: tzid) {
                formatter.timeZone = zone
                return formatter.date(from: trimmed)
            }
            if let offset = tzOffsets[tzid],
               let zone = TimeZone(secondsFromGMT: offset) {
                formatter.timeZone = zone
                return formatter.date(from: trimmed)
            }
        }
        formatter.timeZone = .current
        return formatter.date(from: trimmed)
    }
}
