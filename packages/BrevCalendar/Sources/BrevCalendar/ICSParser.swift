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

/// Minimal RFC 5545 (iCalendar) parser sufficient to surface
/// invite metadata in the message viewer.
///
/// This is intentionally a narrow subset:
/// - `parseFirstEvent` reads the first `VEVENT`; `parseEvents` reads every
///   `VEVENT` so CalDAV resources carrying a master plus recurrence
///   exceptions map to one record per component.
/// - `VTIMEZONE` blocks are parsed to build a TZID→UTC-offset map;
///   DTSTART/DTEND with a matching TZID parameter are converted to UTC.
/// - `VALUE=DATE` on DTSTART/DTEND marks the event as all-day.
/// - `RRULE` is parsed into a `RecurrenceRule` value; recurrences are
///   not expanded — that is the caller's responsibility.
/// - Line folding (RFC 5545 §3.1) is unfolded before parsing.
/// - Escaped characters (`\n`, `\,`, `\;`, `\\`) are decoded in
///   text values.
public enum ICSParser {
    public struct ParsedEvent: Sendable, Hashable {
        public let uid: String?
        public let summary: String?
        public let description: String?
        public let location: String?
        public let start: Date?
        public let end: Date?
        public let isAllDay: Bool
        public let organizer: ParsedPerson?
        public let attendees: [ParsedPerson]
        /// Parsed recurrence rule, if the event contains an `RRULE` property.
        /// Recurrences are not expanded; use this to describe the pattern in UI.
        public let recurrenceRule: RecurrenceRule?
        /// Raw `STATUS` value (CONFIRMED / TENTATIVE / CANCELLED), when set.
        public let status: String?
        /// `RECURRENCE-ID` timestamp marking this component as an exception
        /// instance of the series identified by `uid`.
        public let recurrenceID: Date?
        /// `TZID` parameter on DTSTART, when the event carries a named zone.
        public let timeZoneIdentifier: String?
        /// `LAST-MODIFIED` timestamp, when present.
        public let lastModified: Date?
        /// Minutes-before-start values parsed from VALARM `TRIGGER`
        /// properties. Only relative trigger offsets are captured.
        public let reminderMinutes: [Int]
        /// First `CONFERENCE;VALUE=URI` or `X-GOOGLE-CONFERENCE` URI found.
        public let conferenceURL: String?
        /// The CONFERENCE property's LABEL parameter, when present (#13).
        public let conferenceLabel: String?
        /// True when the link came from X-GOOGLE-CONFERENCE (#13).
        public let conferenceIsGoogleMeet: Bool
        /// `ATTACH;VALUE=URI` attachments on the event (#14):
        /// the URI plus `FMTTYPE` and `X-FILENAME`/`FILENAME`
        /// display metadata.
        public let attachments: [ParsedAttachment]
        /// Lossless recurrence metadata (ADR-0089): populated whenever
        /// the component carries RRULE, RDATE or EXDATE, so the
        /// projector validates the complete recurrence set rather than
        /// the lossy `recurrenceRule` summary.
        public let recurrenceDescriptor: PIMRecurrenceDescriptor?

        /// Memberwise initialiser with a `nil` default for `recurrenceRule`
        /// so call-sites that construct `ParsedEvent` directly (e.g. in tests)
        /// do not need updating when the field is irrelevant to the test.
        public init(
            uid: String?,
            summary: String?,
            description: String?,
            location: String?,
            start: Date?,
            end: Date?,
            isAllDay: Bool,
            organizer: ParsedPerson?,
            attendees: [ParsedPerson],
            recurrenceRule: RecurrenceRule? = nil,
            status: String? = nil,
            recurrenceID: Date? = nil,
            timeZoneIdentifier: String? = nil,
            lastModified: Date? = nil,
            reminderMinutes: [Int] = [],
            conferenceURL: String? = nil,
            conferenceLabel: String? = nil,
            conferenceIsGoogleMeet: Bool = false,
            attachments: [ParsedAttachment] = [],
            recurrenceDescriptor: PIMRecurrenceDescriptor? = nil
        ) {
            self.uid = uid
            self.summary = summary
            self.description = description
            self.location = location
            self.start = start
            self.end = end
            self.isAllDay = isAllDay
            self.organizer = organizer
            self.attendees = attendees
            self.recurrenceRule = recurrenceRule
            self.status = status
            self.recurrenceID = recurrenceID
            self.timeZoneIdentifier = timeZoneIdentifier
            self.lastModified = lastModified
            self.reminderMinutes = reminderMinutes
            self.conferenceURL = conferenceURL
            self.conferenceLabel = conferenceLabel
            self.conferenceIsGoogleMeet = conferenceIsGoogleMeet
            self.attachments = attachments
            self.recurrenceDescriptor = recurrenceDescriptor
        }
    }

    /// A URI attachment parsed from an `ATTACH` property (#14).
    public struct ParsedAttachment: Sendable, Hashable {
        /// The URI value itself.
        public let url: String
        /// `X-FILENAME` or `FILENAME` display name, when present.
        public let title: String?
        /// `FMTTYPE` media type, when present.
        public let mimeType: String?

        public init(url: String, title: String? = nil, mimeType: String? = nil) {
            self.url = url
            self.title = title
            self.mimeType = mimeType
        }
    }

    public struct ParsedPerson: Sendable, Hashable {
        public let name: String?
        public let email: String
        /// Raw `PARTSTAT` parameter (NEEDS-ACTION / ACCEPTED / DECLINED /
        /// TENTATIVE / DELEGATED), when the property carried one.
        public let participation: String?

        public init(
            name: String? = nil,
            email: String,
            participation: String? = nil
        ) {
            self.name = name
            self.email = email
            self.participation = participation
        }
    }

    // MARK: - RecurrenceRule support types

    /// Recurrence frequency values, directly mapping RFC 5545 FREQ tokens.
    public enum Frequency: String, Sendable, Hashable, Codable {
        case daily = "DAILY"
        case weekly = "WEEKLY"
        case monthly = "MONTHLY"
        case yearly = "YEARLY"
    }

    /// Days of the week, directly mapping RFC 5545 two-letter BYDAY codes.
    public enum Weekday: String, Sendable, Hashable, Codable, CaseIterable {
        case monday = "MO"
        case tuesday = "TU"
        case wednesday = "WE"
        case thursday = "TH"
        case friday = "FR"
        case saturday = "SA"
        case sunday = "SU"
    }

    // MARK: - RecurrenceRule

    /// Structured representation of an RFC 5545 `RRULE` property value.
    ///
    /// Only the parts relevant to displaying a human-readable repeat
    /// description are captured here.  Full iCalendar expansion (e.g.
    /// generating all occurrence dates) is out of scope for this parser.
    public struct RecurrenceRule: Sendable, Hashable, Codable {
        /// How often the event repeats.
        public let frequency: Frequency
        /// Interval between recurrences (default 1).
        public let interval: Int
        /// Maximum number of occurrences, or `nil` for an open-ended rule.
        public let count: Int?
        /// Last occurrence date, or `nil` when `count` or neither bound is set.
        public let until: Date?
        /// Weekdays on which the event repeats, applicable to `.weekly` rules.
        public let byDay: [Weekday]?

        public init(
            frequency: Frequency,
            interval: Int = 1,
            count: Int? = nil,
            until: Date? = nil,
            byDay: [Weekday]? = nil
        ) {
            self.frequency = frequency
            self.interval = interval
            self.count = count
            self.until = until
            self.byDay = byDay
        }
    }

    // MARK: - Parsing entry point

    /// Parse the supplied ICS payload. Returns `nil` if no
    /// `VEVENT` block is found or required fields are missing.
    public static func parseFirstEvent(from raw: String) -> ParsedEvent? {
        parseEvents(from: raw).first
    }

    /// Parse every `VEVENT` in the payload, in file order. CalDAV resources
    /// commonly carry a master component followed by `RECURRENCE-ID`
    /// exceptions; each becomes its own `ParsedEvent`.
    public static func parseEvents(from raw: String) -> [ParsedEvent] {
        let unfolded = unfold(raw)
        let lines = unfolded.components(separatedBy: .newlines).filter { !$0.isEmpty }

        // ── Step 1: build TZID → UTC-offset map from VTIMEZONE blocks ────────
        let tzOffsets = parseTimezoneOffsets(from: lines)

        // ── Step 2: collect each VEVENT block's properties ───────────────────
        var blocks: [[Property]] = []
        var inEvent = false
        // An alarm has its own DESCRIPTION, ATTACH and DURATION. Only its TRIGGER describes the event.
        var nestedDepth = 0
        var props: [Property] = []
        for line in lines {
            if line == "BEGIN:VEVENT" {
                inEvent = true
                nestedDepth = 0
                props.removeAll()
                continue
            }
            if line == "END:VEVENT" {
                if inEvent, !props.isEmpty {
                    blocks.append(props)
                }
                inEvent = false
                continue
            }
            if inEvent, let parsed = parseProperty(line) {
                nestedDepth += parsed.nestingChange
                if parsed.nestingChange == 0, nestedDepth == 0 || parsed.name == "TRIGGER" { props.append(parsed) }
            }
        }

        return blocks.map { makeEvent(from: $0, tzOffsets: tzOffsets) }
    }

    /// Builds one `ParsedEvent` from a single VEVENT's property list.
    private static func makeEvent(
        from props: [Property],
        tzOffsets: [String: Int]
    ) -> ParsedEvent {
        func first(_ name: String) -> Property? {
            props.first { $0.name == name }
        }

        let summary = first("SUMMARY")?.value.icsUnescaped
        let description = first("DESCRIPTION")?.value.icsUnescaped
        let location = first("LOCATION")?.value.icsUnescaped
        let uid = first("UID")?.value

        let dtstart = first("DTSTART")
        let dtend = first("DTEND")
        let isAllDay = dtstart?.params["VALUE"]?.uppercased() == "DATE"
        let start = dtstart.flatMap { parseDate($0.value, isAllDay: isAllDay, tzid: $0.params["TZID"], tzOffsets: tzOffsets) }
        let end = dtend.flatMap { parseDate($0.value, isAllDay: isAllDay, tzid: $0.params["TZID"], tzOffsets: tzOffsets) }
            ?? first("DURATION").flatMap { parseTriggerMinutes($0.value) }.flatMap { minutes in
                // A trigger counts minutes before the start, so a duration comes back negated.
                start?.addingTimeInterval(TimeInterval(-minutes * 60))
            }

        let organizer = first("ORGANIZER").flatMap { parsePerson(params: $0.params, value: $0.value) }
        let attendees = props
            .filter { $0.name == "ATTENDEE" }
            .compactMap { parsePerson(params: $0.params, value: $0.value) }

        let recurrenceRule = first("RRULE").flatMap { parseRRule($0.value) }

        let status = first("STATUS")?.value.uppercased()
        let recurrenceIDProperty = first("RECURRENCE-ID")
        let recurrenceID = recurrenceIDProperty.flatMap {
            parseDate(
                $0.value,
                isAllDay: $0.params["VALUE"]?.uppercased() == "DATE",
                tzid: $0.params["TZID"],
                tzOffsets: tzOffsets
            )
        }
        let lastModified = first("LAST-MODIFIED").flatMap {
            parseDate($0.value, isAllDay: false, tzid: $0.params["TZID"], tzOffsets: tzOffsets)
        }
        let reminderMinutes = props
            .filter { $0.name == "TRIGGER" }
            .compactMap { parseTriggerMinutes($0.value) }
        let conferenceProp = props
            .first {
                ($0.name == "CONFERENCE" && $0.params["VALUE"]?.uppercased() == "URI")
                    || $0.name == "X-GOOGLE-CONFERENCE"
            }
        let conferenceURL = conferenceProp?
            .value
            .trimmingCharacters(in: .whitespaces)
        let conferenceLabel = conferenceProp?.params["LABEL"]?
            .trimmingCharacters(in: .whitespaces)
        let attachments = props
            .filter { $0.name == "ATTACH" }
            .map { prop -> ParsedAttachment in
                ParsedAttachment(
                    url: prop.value.trimmingCharacters(in: .whitespaces),
                    title: prop.params["X-FILENAME"] ?? prop.params["FILENAME"],
                    mimeType: prop.params["FMTTYPE"]
                )
            }
            .filter { !$0.url.isEmpty }

        let rruleValues = props.filter { $0.name == "RRULE" }
            .map(\.value)
        let hasRDate = props.contains { $0.name == "RDATE" }
        // EXDATE bodies keep their parameters (`TZID`, `VALUE=DATE`) so
        // the validator can place each exclusion in the right zone.
        let exdates = props.filter { $0.name == "EXDATE" }.map { property in
            property.params.keys.sorted()
                .map { "\($0)=\(property.params[$0] ?? "")" }
                .joined(separator: ";") + ":" + property.value
        }
        let hasExDate = !exdates.isEmpty
        let recurrenceDescriptor: PIMRecurrenceDescriptor?
        if !rruleValues.isEmpty || hasRDate || hasExDate {
            recurrenceDescriptor = PIMRecurrenceDescriptor(
                rrules: rruleValues,
                hasRDate: hasRDate,
                hasExDate: hasExDate,
                exdates: exdates,
                startBasis: Self.startBasis(for: dtstart)
            )
        } else {
            recurrenceDescriptor = nil
        }

        return ParsedEvent(
            uid: uid,
            summary: summary,
            description: description,
            location: location,
            start: start,
            end: end,
            isAllDay: isAllDay,
            organizer: organizer,
            attendees: attendees,
            recurrenceRule: recurrenceRule,
            status: status,
            recurrenceID: recurrenceID,
            timeZoneIdentifier: dtstart?.params["TZID"],
            lastModified: lastModified,
            reminderMinutes: reminderMinutes,
            conferenceURL: conferenceURL,
            conferenceLabel: conferenceLabel,
            conferenceIsGoogleMeet: conferenceProp?.name == "X-GOOGLE-CONFERENCE",
            attachments: attachments,
            recurrenceDescriptor: recurrenceDescriptor
        )
    }

    /// The DTSTART basis for a VEVENT (ADR-0089): `VALUE=DATE` is
    /// date-only, a `Z` suffix is UTC, a `TZID` parameter is a named
    /// zone kept verbatim, a bare date-time is floating, and a missing
    /// DTSTART is unknown.
    private static func startBasis(
        for dtstart: Property?
    ) -> PIMRecurrenceDescriptor.StartBasis {
        guard let dtstart else { return .unknown }
        if dtstart.params["VALUE"]?.uppercased() == "DATE" {
            return .dateOnly
        }
        if dtstart.value.trimmingCharacters(in: .whitespaces)
            .hasSuffix("Z") {
            return .utc
        }
        if let tzid = dtstart.params["TZID"] {
            return .zoned(tzid)
        }
        return .floating
    }

    /// Parse an RFC 5545 `RRULE` value (without the `RRULE:` prefix) into a
    /// `RecurrenceRule`. Exposed for adapters whose providers ship bare rule
    /// strings, e.g. Google Calendar's `recurrence` array entries.
    public static func parseRecurrenceRule(_ raw: String) -> RecurrenceRule? {
        parseRRule(raw)
    }

    /// A parsed VTODO component (ADR-0072 task contract, #12).
    ///
    /// Carries the fields the shared task model owns; provider-specific
    /// extras stay in the raw payload.
    public struct ParsedTask: Sendable, Hashable {
        public var uid: String?
        public var summary: String?
        public var description: String?
        /// DUE value; floating UTC midnight when `dueIsDateOnly` is true (`VALUE=DATE`).
        public var due: Date?
        /// True when DUE was encoded as a floating calendar date (`VALUE=DATE`) without a time of day.
        public var dueIsDateOnly: Bool
        /// DTSTART when present.
        public var start: Date?
        /// COMPLETED timestamp.
        public var completed: Date?
        /// Raw STATUS token (NEEDS-ACTION / IN-PROCESS / COMPLETED /
        /// CANCELLED).
        public var status: String?
        /// COMPLETED percentage (PERCENT-COMPLETE), 0-100.
        public var percentComplete: Int?
        /// Ordering hint: X-APPLE-SORT-ORDER or vendor equivalent.
        public var sortOrder: String?
        /// RELATED-TO;RELTYPE=PARENT value — the parent task UID.
        public var parentUID: String?
        /// URL and ATTACH values.
        public var links: [String]
        public var lastModified: Date?
        /// TRIGGER minutes-before values from VALARM blocks.
        public var reminderMinutes: [Int]
        /// RRULE for repeating tasks.
        public var recurrenceRule: RecurrenceRule?
        /// RECURRENCE-ID marker for exception components.
        public var recurrenceID: Date?
        /// Named time zone on DUE/DTSTART.
        public var timeZoneIdentifier: String?

        public init(
            uid: String? = nil,
            summary: String? = nil,
            description: String? = nil,
            due: Date? = nil,
            dueIsDateOnly: Bool = false,
            start: Date? = nil,
            completed: Date? = nil,
            status: String? = nil,
            percentComplete: Int? = nil,
            sortOrder: String? = nil,
            parentUID: String? = nil,
            links: [String] = [],
            lastModified: Date? = nil,
            reminderMinutes: [Int] = [],
            recurrenceRule: RecurrenceRule? = nil,
            recurrenceID: Date? = nil,
            timeZoneIdentifier: String? = nil
        ) {
            self.uid = uid
            self.summary = summary
            self.description = description
            self.due = due
            self.dueIsDateOnly = dueIsDateOnly
            self.start = start
            self.completed = completed
            self.status = status
            self.percentComplete = percentComplete
            self.sortOrder = sortOrder
            self.parentUID = parentUID
            self.links = links
            self.lastModified = lastModified
            self.reminderMinutes = reminderMinutes
            self.recurrenceRule = recurrenceRule
            self.recurrenceID = recurrenceID
            self.timeZoneIdentifier = timeZoneIdentifier
        }
    }

    /// Parse every `VTODO` in the payload, in file order (#12).
    public static func parseTasks(from raw: String) -> [ParsedTask] {
        let unfolded = unfold(raw)
        let lines = unfolded.components(separatedBy: .newlines).filter { !$0.isEmpty }
        let tzOffsets = parseTimezoneOffsets(from: lines)

        var blocks: [[Property]] = []
        var inTask = false
        var nestedDepth = 0
        var props: [Property] = []
        for line in lines {
            if line == "BEGIN:VTODO" {
                inTask = true
                nestedDepth = 0
                props.removeAll()
                continue
            }
            if line == "END:VTODO" {
                if inTask, !props.isEmpty {
                    blocks.append(props)
                }
                inTask = false
                continue
            }
            if inTask, let parsed = parseProperty(line) {
                nestedDepth += parsed.nestingChange
                if parsed.nestingChange == 0, nestedDepth == 0 || parsed.name == "TRIGGER" { props.append(parsed) }
            }
        }
        return blocks.map { makeTask(from: $0, tzOffsets: tzOffsets) }
    }

    /// Builds one `ParsedTask` from a single VTODO's property list.
    private static func makeTask(
        from props: [Property],
        tzOffsets: [String: Int]
    ) -> ParsedTask {
        func first(_ name: String) -> Property? {
            props.first { $0.name == name }
        }
        func date(_ name: String) -> Date? {
            first(name).flatMap {
                parseDate(
                    $0.value,
                    isAllDay: $0.params["VALUE"]?.uppercased() == "DATE",
                    tzid: $0.params["TZID"],
                    tzOffsets: tzOffsets
                )
            }
        }

        let due = first("DUE")
        let dueIsDateOnly = due?.params["VALUE"]?.uppercased() == "DATE"
        let parsedDue = due.flatMap {
            parseDate(
                $0.value,
                isAllDay: dueIsDateOnly,
                tzid: $0.params["TZID"],
                tzOffsets: tzOffsets
            )
        }
        let parent = props.first {
            $0.name == "RELATED-TO"
                && $0.params["RELTYPE"]?.uppercased() == "PARENT"
        }?.value
        let links = props
            .filter { $0.name == "URL" || $0.name == "ATTACH" }
            .map(\.value)
            .filter { !$0.isEmpty }

        return ParsedTask(
            uid: first("UID")?.value,
            summary: first("SUMMARY")?.value.icsUnescaped,
            description: first("DESCRIPTION")?.value.icsUnescaped,
            due: parsedDue,
            dueIsDateOnly: dueIsDateOnly && parsedDue != nil,
            start: date("DTSTART"),
            completed: date("COMPLETED"),
            status: first("STATUS")?.value.uppercased(),
            percentComplete: first("PERCENT-COMPLETE")
                .flatMap { Int($0.value) },
            sortOrder: first("X-APPLE-SORT-ORDER")?.value
                ?? first("X-SORT-ORDER")?.value,
            parentUID: parent,
            links: links,
            lastModified: date("LAST-MODIFIED"),
            reminderMinutes: props
                .filter { $0.name == "TRIGGER" }
                .compactMap { parseTriggerMinutes($0.value) },
            recurrenceRule: first("RRULE").flatMap { parseRRule($0.value) },
            recurrenceID: first("RECURRENCE-ID").flatMap {
                parseDate(
                    $0.value,
                    isAllDay: $0.params["VALUE"]?.uppercased() == "DATE",
                    tzid: $0.params["TZID"],
                    tzOffsets: tzOffsets
                )
            },
            timeZoneIdentifier: due?.params["TZID"]
                ?? first("DTSTART")?.params["TZID"]
        )
    }

    // MARK: - Private helpers

    private struct Property {
        let name: String
        let params: [String: String]
        let value: String

        var nestingChange: Int {
            switch name {
            case "BEGIN": 1
            case "END": -1
            default: 0
            }
        }
    }

    private static func unfold(_ raw: String) -> String {
        // RFC 5545 §3.1: a CRLF followed by a single space/tab is a
        // continuation of the previous line.
        raw
            .replacingOccurrences(of: "\r\n ", with: "")
            .replacingOccurrences(of: "\r\n\t", with: "")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
            .replacingOccurrences(of: "\r ", with: "")
            .replacingOccurrences(of: "\r\t", with: "")
    }

    private static func parseProperty(_ line: String) -> Property? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let lhs = line[..<colon]
        let value = String(line[line.index(after: colon)...])
        let parts = lhs.split(separator: ";", omittingEmptySubsequences: true)
        guard let first = parts.first else { return nil }
        let name = String(first).uppercased()
        var params: [String: String] = [:]
        for piece in parts.dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true)
            if kv.count == 2 {
                params[String(kv[0]).uppercased()] = String(kv[1])
            }
        }
        return Property(name: name, params: params, value: value)
    }

    private static func parsePerson(
        params: [String: String],
        value: String
    ) -> ParsedPerson? {
        // cal-address is a URI: typically "mailto:email@example.com" for
        // mailboxes, or a principal URL when the participant (e.g. a
        // DAV account claimed as ORGANIZER) has no mailbox.
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let email: String
        if trimmed.range(of: "mailto:", options: [.anchored, .caseInsensitive]) != nil {
            email = String(trimmed.dropFirst("mailto:".count))
        } else if let colon = trimmed.firstIndex(of: ":"),
                  isURIScheme(trimmed[..<colon]) {
            email = trimmed
        } else {
            return nil
        }
        let cn = params["CN"]?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return ParsedPerson(
            name: cn?.isEmpty == false ? cn : nil,
            email: email,
            participation: params["PARTSTAT"]?.uppercased()
        )
    }

    /// Whether the text before a value's first colon is a URI scheme
    /// (`ALPHA` then `ALPHA`/`DIGIT`/`+`/`-`/`.`).
    private static func isURIScheme(_ candidate: Substring) -> Bool {
        guard let first = candidate.first, first.isLetter else { return false }
        return candidate.allSatisfy {
            $0.isLetter || $0.isNumber || "+-.".contains($0)
        }
    }

    /// Parses an RFC 5545 duration trigger such as `-PT15M` or `-P1D` into
    /// minutes before the event. Returns `nil` for absolute-time triggers
    /// and unparseable values; positive (after-start) triggers keep their
    /// sign by returning a negative minute count.
    static func parseTriggerMinutes(_ raw: String) -> Int? {
        var value = raw.trimmingCharacters(in: .whitespaces)
        var sign = 1
        if value.hasPrefix("-") {
            value.removeFirst()
        } else if value.hasPrefix("+") {
            value.removeFirst()
            sign = -1
        } else {
            // TRIGGER without a leading sign is a positive offset or an
            // absolute DATE-TIME — only relative before-start triggers map.
            guard value.hasPrefix("P") else { return nil }
            sign = -1
        }
        guard value.hasPrefix("P") else { return nil }
        value.removeFirst()

        var weeks = 0, days = 0, hours = 0, minutes = 0
        var inTime = false
        var number = ""
        for char in value {
            if char == "T" { inTime = true; continue }
            if char.isNumber {
                number.append(char)
                continue
            }
            guard let n = Int(number) else { return nil }
            number = ""
            switch char {
            case "W": weeks = n
            case "D": days = n
            case "H" where inTime: hours = n
            case "M" where inTime: minutes = n
            default: return nil
            }
        }
        guard number.isEmpty else { return nil }
        let total = weeks * 7 * 24 * 60 + days * 24 * 60 + hours * 60 + minutes
        return total * sign
    }

    // MARK: - VTIMEZONE parsing

    /// Scan all `VTIMEZONE` blocks and return a map of TZID → UTC offset
    /// in seconds.  Only the `TZOFFSETTO` value from the first `STANDARD`
    /// sub-component is used; DST complexity is deferred until we need it.
    private static func parseTimezoneOffsets(from lines: [String]) -> [String: Int] {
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
            if line == "BEGIN:DAYLIGHT" || line == "END:DAYLIGHT" {
                // Ignore DAYLIGHT sub-component for now.
                continue
            }

            if let prop = parseProperty(line) {
                if prop.name == "TZID" {
                    currentTZID = prop.value
                } else if inStandard, prop.name == "TZOFFSETTO" {
                    standardOffset = parseUTCOffset(prop.value)
                }
            }
        }

        return result
    }

    /// Convert an RFC 5545 UTC-offset token (e.g. `+0200`, `-0530`) to
    /// a total number of seconds east of UTC.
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

        // Accept both `HHMM` and `HHMMSS` (RFC 5545 allows both).
        let digits = s.filter { $0.isNumber }
        guard digits.count >= 4 else { return nil }
        let hh = Int(digits.prefix(2)) ?? 0
        let mm = Int(digits.dropFirst(2).prefix(2)) ?? 0
        let ss = digits.count >= 6 ? (Int(digits.dropFirst(4).prefix(2)) ?? 0) : 0
        return sign * (hh * 3600 + mm * 60 + ss)
    }

    // MARK: - Date parsing

    private static func parseDate(
        _ raw: String,
        isAllDay: Bool,
        tzid: String?,
        tzOffsets: [String: Int]
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)

        if isAllDay {
            return dateOnlyFormatter.date(from: trimmed)
        }

        // UTC suffix → parse directly as UTC.
        if trimmed.hasSuffix("Z") {
            return utcFormatter.date(from: trimmed)
        }

        // TZID present → look it up in the parsed VTIMEZONE map, then
        // fall back to the named TimeZone identifier (covers IANA names
        // that appear in the file but were not accompanied by a
        // VTIMEZONE block), and finally fall back to TimeZone.current.
        if let tzid {
            // Interpret in the named IANA zone when possible so the offset is
            // correct for the event's own date (DST). Using a single fixed
            // offset from `secondsFromGMT()` would apply today's offset to an
            // event in a different DST state (off by an hour). Brev's VTIMEZONE
            // parsing captures only the STANDARD offset, so it is a fallback for
            // custom (non-IANA) TZIDs.
            if let zone = TimeZone(identifier: tzid) {
                return makeZoneFormatter(zone).date(from: trimmed)
            }
            if let offsetSeconds = tzOffsets[tzid],
               let zone = TimeZone(secondsFromGMT: offsetSeconds) {
                return makeZoneFormatter(zone).date(from: trimmed)
            }
            return floatingFormatter.date(from: trimmed)
        }

        // Floating time — treat as local.
        return floatingFormatter.date(from: trimmed)
    }

    /// A `yyyyMMdd'T'HHmmss` formatter that interprets the value in `zone`,
    /// applying the zone's own DST rules for the parsed date.
    private static func makeZoneFormatter(_ zone: TimeZone) -> DateFormatter {
        zoneFormatterLock.lock()
        defer { zoneFormatterLock.unlock() }
        if let cached = zoneFormatterCache[zone.identifier] {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.timeZone = zone
        zoneFormatterCache[zone.identifier] = formatter
        return formatter
    }

    /// ICS feeds reuse a small set of TZIDs; caching keeps per-event parsing
    /// from rebuilding a `DateFormatter` for every DTSTART/DTEND/RRULE.
    private static let zoneFormatterLock = NSLock()
    private nonisolated(unsafe) static var zoneFormatterCache: [String: DateFormatter] = [:]

    private static let utcFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    private static let floatingFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter
    }()

    private static let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    // MARK: - RRULE parsing

    /// Parse an RFC 5545 `RRULE` property value into a `RecurrenceRule`.
    ///
    /// Unrecognised parts (e.g. `BYMONTHDAY`, `BYSETPOS`) are silently
    /// ignored.  Returns `nil` when `FREQ` is absent or unrecognised.
    private static func parseRRule(_ raw: String) -> RecurrenceRule? {
        var frequency: Frequency?
        var interval = 1
        var count: Int?
        var until: Date?
        var byDay: [Weekday]?

        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = String(kv[0]).uppercased()
            let val = String(kv[1])

            switch key {
            case "FREQ":
                frequency = Frequency(rawValue: val.uppercased())
            case "INTERVAL":
                interval = Int(val) ?? 1
            case "COUNT":
                count = Int(val)
            case "UNTIL":
                // UNTIL can be a DATE or a DATETIME (with or without Z suffix).
                if val.hasSuffix("Z") {
                    until = utcFormatter.date(from: val)
                } else if val.contains("T") {
                    until = floatingFormatter.date(from: val)
                } else {
                    until = dateOnlyFormatter.date(from: val)
                }
            case "BYDAY":
                byDay = val.split(separator: ",").compactMap { token in
                    // BYDAY values may carry an ordinal prefix (e.g. `2MO`);
                    // strip leading digits and sign characters before matching.
                    let code = token.drop { $0.isNumber || $0 == "+" || $0 == "-" }
                    return Weekday(rawValue: String(code).uppercased())
                }
            default:
                break
            }
        }

        guard let frequency else { return nil }
        return RecurrenceRule(
            frequency: frequency,
            interval: interval,
            count: count,
            until: until,
            byDay: byDay?.isEmpty == false ? byDay : nil
        )
    }
}

private extension String {
    /// Decode the small set of escape sequences ICS uses inside
    /// TEXT-typed values.
    var icsUnescaped: String {
        var result = ""
        result.reserveCapacity(count)
        var iterator = unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            if scalar == "\\", let next = iterator.next() {
                switch next {
                case "n", "N": result.append("\n")
                case "t", "T": result.append("\t")
                case ",", ";", "\\": result.unicodeScalars.append(next)
                default:
                    result.append("\\")
                    result.unicodeScalars.append(next)
                }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
