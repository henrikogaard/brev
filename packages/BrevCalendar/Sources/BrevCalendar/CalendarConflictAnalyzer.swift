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

/// Classification of a conflict detected between two projected calendar occurrences.
public enum CalendarConflictKind: String, Sendable, Hashable, Codable {
    /// Two distinct timed busy meetings overlap in time.
    case overlap
    /// Two busy meetings represent the same booking (same/near-identical time and matching UID or title).
    case duplicateBooking
}

/// One detected overlap or duplicate booking between two projected busy occurrences.
public struct CalendarConflict: Identifiable, Sendable, Hashable {
    /// Deterministic identifier derived from the conflict kind and sorted occurrence IDs.
    public let id: String
    /// Whether this pair is a hard overlap or a duplicate booking.
    public let kind: CalendarConflictKind
    /// Earlier (or canonically first) projected occurrence.
    public let primary: PIMEventOccurrence
    /// Conflicting or duplicated projected occurrence.
    public let secondary: PIMEventOccurrence
    /// Exact time range shared by both occurrences.
    public let overlapInterval: DateInterval

    /// `true` when the two occurrences come from different calendars or PIM sources.
    public var isCrossCalendar: Bool {
        primary.event.collectionID != secondary.event.collectionID
            || primary.event.sourceID != secondary.event.sourceID
    }

    /// Creates a calendar conflict record.
    public init(
        kind: CalendarConflictKind,
        primary: PIMEventOccurrence,
        secondary: PIMEventOccurrence,
        overlapInterval: DateInterval
    ) {
        let sortedIDs = [primary.id, secondary.id].sorted()
        id = "\(kind.rawValue)|\(sortedIDs[0])|\(sortedIDs[1])"
        self.kind = kind
        self.primary = primary
        self.secondary = secondary
        self.overlapInterval = overlapInterval
    }
}

/// A collision between an incoming iCalendar invite and an existing busy calendar occurrence.
public struct CalendarInviteCollision: Identifiable, Sendable, Hashable {
    /// Stable identifier for this collision row.
    public var id: String { occurrence.id }
    /// Existing busy calendar occurrence that collides with the invite.
    public let occurrence: PIMEventOccurrence
    /// Exact overlapping interval between the invite and the existing occurrence.
    public let overlapInterval: DateInterval
    /// `true` when the existing occurrence appears to be the same booking already on the calendar.
    public let isDuplicate: Bool

    /// Creates an invite collision record.
    public init(
        occurrence: PIMEventOccurrence,
        overlapInterval: DateInterval,
        isDuplicate: Bool
    ) {
        self.occurrence = occurrence
        self.overlapInterval = overlapInterval
        self.isDuplicate = isDuplicate
    }
}

/// Bounded local conflict and schedule report produced from cached `PIMEvent`s.
public struct CalendarConflictReport: Sendable, Hashable {
    /// The analyzed half-open date window.
    public let interval: DateInterval
    /// All projected occurrences inside `interval`, sorted chronologically.
    public let occurrences: [PIMEventOccurrence]
    /// Hard double-bookings between distinct timed busy meetings.
    public let overlaps: [CalendarConflict]
    /// Duplicate bookings matching time and title/UID (within or across calendars).
    public let duplicates: [CalendarConflict]
    /// Series that could not be fully projected inside `interval`.
    public let incompleteSeries: [PIMIncompleteSeries]

    /// All detected conflicts (duplicates and overlaps) ordered by overlap start time.
    public var allConflicts: [CalendarConflict] {
        (duplicates + overlaps).sorted { lhs, rhs in
            if lhs.overlapInterval.start != rhs.overlapInterval.start {
                return lhs.overlapInterval.start < rhs.overlapInterval.start
            }
            return lhs.id < rhs.id
        }
    }

    /// Creates a calendar conflict report.
    public init(
        interval: DateInterval,
        occurrences: [PIMEventOccurrence],
        overlaps: [CalendarConflict],
        duplicates: [CalendarConflict],
        incompleteSeries: [PIMIncompleteSeries]
    ) {
        self.interval = interval
        self.occurrences = occurrences
        self.overlaps = overlaps
        self.duplicates = duplicates
        self.incompleteSeries = incompleteSeries
    }
}

/// Result of free meeting-slot computation over a bounded interval, including any busy
/// recurring series whose occurrences could not be fully projected inside that window or
/// calendar sources whose cache could not be read.
public struct CalendarFreeSlotReport: Sendable, Hashable {
    /// The analyzed half-open date window.
    public let interval: DateInterval
    /// Suggested open meeting slots (`[]` whenever `isComplete` is `false`).
    public let slots: [MeetingTimeSlot]
    /// Busy recurring series that could not be reliably projected into `interval`.
    public let incompleteSeries: [PIMIncompleteSeries]
    /// Number of connected calendar sources whose collection index or events could not be read.
    public let unreadableCalendarSourceCount: Int

    /// `true` when every calendar source was readable and every busy recurring series projected cleanly.
    public var isComplete: Bool {
        incompleteSeries.isEmpty && unreadableCalendarSourceCount == 0
    }

    /// Creates a free-slot analysis report.
    public init(
        interval: DateInterval,
        slots: [MeetingTimeSlot],
        incompleteSeries: [PIMIncompleteSeries],
        unreadableCalendarSourceCount: Int = 0
    ) {
        self.interval = interval
        self.slots = slots
        self.incompleteSeries = incompleteSeries
        self.unreadableCalendarSourceCount = max(0, unreadableCalendarSourceCount)
    }
}

/// Local working-hours window used when proposing open meeting slots.
public struct CalendarWorkingHours: Sendable, Hashable {
    /// Daily start hour (0...23) in `timeZone`.
    public let startHour: Int
    /// Daily start minute (0...59) in `timeZone`.
    public let startMinute: Int
    /// Daily end hour (0...23) in `timeZone`.
    public let endHour: Int
    /// Daily end minute (0...59) in `timeZone`.
    public let endMinute: Int
    /// Active Gregorian weekday numbers (`1 = Sunday ... 7 = Saturday`).
    public let weekdays: Set<Int>
    /// Time zone interpreting the working-hours wall clock.
    public let timeZone: TimeZone

    /// Standard Monday–Friday 09:00–17:00 working hours in the given time zone.
    public static func standard(timeZone: TimeZone = .current) -> CalendarWorkingHours {
        CalendarWorkingHours(
            startHour: 9,
            startMinute: 0,
            endHour: 17,
            endMinute: 0,
            weekdays: [2, 3, 4, 5, 6],
            timeZone: timeZone
        )
    }

    /// Creates a working-hours specification clamped to valid clock bounds.
    public init(
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 17,
        endMinute: Int = 0,
        weekdays: Set<Int> = [2, 3, 4, 5, 6],
        timeZone: TimeZone = .current
    ) {
        self.startHour = min(max(startHour, 0), 23)
        self.startMinute = min(max(startMinute, 0), 59)
        self.endHour = min(max(endHour, 0), 23)
        self.endMinute = min(max(endMinute, 0), 59)
        self.weekdays = weekdays
        self.timeZone = timeZone
    }
}

/// Pure, local, zero-network analyzer for calendar overlaps, duplicate bookings,
/// incoming invite collisions, and free meeting-slot computation.
public enum CalendarConflictAnalyzer {
    /// Maximum start/end drift (5 minutes) still treated as matching times for duplicate bookings.
    public static let duplicateToleranceSeconds: TimeInterval = 300

    /// Projects `events` across `interval` and detects timed overlaps and duplicate bookings.
    ///
    /// Cancelled events, all-day events, undated events, and events explicitly declined by any
    /// address in `userEmails` are ignored as busy conflicts.
    public static func analyze(
        events: [PIMEvent],
        in interval: DateInterval,
        userEmails: Set<String> = []
    ) -> CalendarConflictReport {
        let projection = PIMOccurrenceProjector.project(events, in: interval)
        let normalizedUsers = Set(userEmails.map { normalizedToken($0) }.filter { !$0.isEmpty })
        let busyOccurrences = projection.occurrences.compactMap { occurrence -> TimedOccurrence? in
            timedBusyOccurrence(occurrence, userEmails: normalizedUsers)
        }

        var overlaps: [CalendarConflict] = []
        var duplicates: [CalendarConflict] = []

        for lhsIndex in busyOccurrences.indices {
            let lhs = busyOccurrences[lhsIndex]
            for rhsIndex in (lhsIndex + 1) ..< busyOccurrences.count {
                let rhs = busyOccurrences[rhsIndex]
                // Occurrences are sorted by start; once rhs starts at/after lhs ends, no later item can overlap lhs.
                if rhs.start >= lhs.end {
                    break
                }
                let overlapStart = max(lhs.start, rhs.start)
                let overlapEnd = min(lhs.end, rhs.end)
                guard overlapEnd > overlapStart else { continue }
                let overlap = DateInterval(start: overlapStart, end: overlapEnd)

                if isDuplicateBooking(lhs: lhs, rhs: rhs) {
                    duplicates.append(
                        CalendarConflict(
                            kind: .duplicateBooking,
                            primary: lhs.occurrence,
                            secondary: rhs.occurrence,
                            overlapInterval: overlap
                        )
                    )
                } else {
                    overlaps.append(
                        CalendarConflict(
                            kind: .overlap,
                            primary: lhs.occurrence,
                            secondary: rhs.occurrence,
                            overlapInterval: overlap
                        )
                    )
                }
            }
        }

        return CalendarConflictReport(
            interval: interval,
            occurrences: projection.occurrences,
            overlaps: overlaps,
            duplicates: duplicates,
            incompleteSeries: projection.incompleteSeries
        )
    }

    /// Checks a parsed incoming `.ics` invite against cached `events` and returns colliding busy occurrences.
    public static func inviteCollisions(
        for invite: ICSParser.ParsedEvent,
        against events: [PIMEvent],
        userEmails: Set<String> = []
    ) -> [CalendarInviteCollision] {
        guard !invite.isAllDay,
              invite.status?.lowercased() != "cancelled",
              let inviteStart = invite.start,
              let inviteEnd = invite.end,
              inviteEnd > inviteStart
        else { return [] }

        let window = DateInterval(
            start: inviteStart.addingTimeInterval(-duplicateToleranceSeconds),
            end: inviteEnd.addingTimeInterval(duplicateToleranceSeconds)
        )
        let projection = PIMOccurrenceProjector.project(events, in: window)
        let normalizedUsers = Set(userEmails.map { normalizedToken($0) }.filter { !$0.isEmpty })
        let inviteTitle = normalizedTitle(invite.summary)
        let inviteUID = normalizedToken(invite.uid ?? "")

        var collisions: [CalendarInviteCollision] = []
        for occurrence in projection.occurrences {
            guard let busy = timedBusyOccurrence(occurrence, userEmails: normalizedUsers) else { continue }
            let overlapStart = max(inviteStart, busy.start)
            let overlapEnd = min(inviteEnd, busy.end)
            guard overlapEnd > overlapStart else { continue }

            let sameTime = abs(inviteStart.timeIntervalSince(busy.start)) <= duplicateToleranceSeconds
                && abs(inviteEnd.timeIntervalSince(busy.end)) <= duplicateToleranceSeconds
            let busyUID = normalizedToken(busy.occurrence.event.uid ?? "")
            let sameUID = !inviteUID.isEmpty && inviteUID == busyUID
            let sameTitle = !inviteTitle.isEmpty && inviteTitle == normalizedTitle(busy.occurrence.event.summary)

            collisions.append(
                CalendarInviteCollision(
                    occurrence: occurrence,
                    overlapInterval: DateInterval(start: overlapStart, end: overlapEnd),
                    isDuplicate: sameTime && (sameUID || sameTitle)
                )
            )
        }
        return collisions
    }

    /// Computes open meeting slots inside `interval` after subtracting busy projected events
    /// and optional pre/post-meeting buffer minutes from `workingHours`.
    ///
    /// Fails closed (returning `slots: []` with `incompleteSeries` populated) when any busy
    /// recurring series starting before the queried window could not be fully projected,
    /// preventing false "free" suggestions on top of unprojected recurring meetings.
    public static func analyzeFreeSlots(
        events: [PIMEvent],
        in interval: DateInterval,
        duration: TimeInterval,
        workingHours: CalendarWorkingHours = .standard(),
        bufferMinutes: Int = 0,
        maxSuggestions: Int = 5,
        granularity: TimeInterval = 1800,
        userEmails: Set<String> = []
    ) -> CalendarFreeSlotReport {
        guard duration > 0, maxSuggestions > 0, interval.duration >= duration else {
            return CalendarFreeSlotReport(interval: interval, slots: [], incompleteSeries: [])
        }
        // Clamp and widen to TimeInterval before multiplying so extreme inputs cannot overflow.
        let clampedBuffer = TimeInterval(min(max(0, bufferMinutes), 1440)) * 60

        let queryInterval = DateInterval(
            start: interval.start.addingTimeInterval(-clampedBuffer),
            end: interval.end.addingTimeInterval(clampedBuffer)
        )
        let projection = PIMOccurrenceProjector.project(events, in: queryInterval)
        let normalizedUsers = Set(userEmails.map { normalizedToken($0) }.filter { !$0.isEmpty })

        let blockingIncomplete = projection.incompleteSeries.filter { series in
            isBusyIncompleteSeries(series.event, in: queryInterval, userEmails: normalizedUsers)
        }
        guard blockingIncomplete.isEmpty else {
            return CalendarFreeSlotReport(
                interval: interval,
                slots: [],
                incompleteSeries: blockingIncomplete
            )
        }

        let busyBlocks = mergedIntervals(
            projection.occurrences.compactMap { occurrence -> DateInterval? in
                guard let timed = timedBusyOccurrence(occurrence, userEmails: normalizedUsers) else { return nil }
                let paddedStart = max(interval.start, timed.start.addingTimeInterval(-clampedBuffer))
                let paddedEnd = min(interval.end, timed.end.addingTimeInterval(clampedBuffer))
                guard paddedEnd > paddedStart else { return nil }
                return DateInterval(start: paddedStart, end: paddedEnd)
            }
        )

        let dailyWindows = workingWindows(in: interval, workingHours: workingHours)
        let freeWindows = subtractBusy(busyBlocks, from: dailyWindows)
        let slots = MeetingTimeSuggester.suggest(
            availability: freeWindows,
            duration: duration,
            maxSuggestions: maxSuggestions,
            granularity: granularity
        )
        return CalendarFreeSlotReport(interval: interval, slots: slots, incompleteSeries: [])
    }

    /// Computes open meeting slots inside `interval` after subtracting busy projected events
    /// and optional pre/post-meeting buffer minutes from `workingHours`.
    ///
    /// Returns `[]` when incomplete recurrence projections make availability unreliable.
    public static func findFreeSlots(
        events: [PIMEvent],
        in interval: DateInterval,
        duration: TimeInterval,
        workingHours: CalendarWorkingHours = .standard(),
        bufferMinutes: Int = 0,
        maxSuggestions: Int = 5,
        granularity: TimeInterval = 1800,
        userEmails: Set<String> = []
    ) -> [MeetingTimeSlot] {
        analyzeFreeSlots(
            events: events,
            in: interval,
            duration: duration,
            workingHours: workingHours,
            bufferMinutes: bufferMinutes,
            maxSuggestions: maxSuggestions,
            granularity: granularity,
            userEmails: userEmails
        ).slots
    }

    // MARK: - Helpers

    private struct TimedOccurrence {
        let occurrence: PIMEventOccurrence
        let start: Date
        let end: Date
    }

    private static func isBusyIncompleteSeries(
        _ event: PIMEvent,
        in queryInterval: DateInterval,
        userEmails: Set<String>
    ) -> Bool {
        guard !event.isAllDay, event.status != .cancelled else { return false }
        if let start = event.start, start >= queryInterval.end {
            return false
        }
        if !userEmails.isEmpty {
            let declinedByUser = event.attendees.contains { attendee in
                attendee.rsvp == .declined && userEmails.contains(normalizedToken(attendee.email))
            }
            if declinedByUser { return false }
        }
        return true
    }

    private static func timedBusyOccurrence(
        _ occurrence: PIMEventOccurrence,
        userEmails: Set<String>
    ) -> TimedOccurrence? {
        let event = occurrence.event
        guard !event.isAllDay,
              event.status != .cancelled,
              let start = occurrence.start,
              let end = occurrence.end,
              end > start
        else { return nil }

        if !userEmails.isEmpty {
            let declinedByUser = event.attendees.contains { attendee in
                attendee.rsvp == .declined && userEmails.contains(normalizedToken(attendee.email))
            }
            if declinedByUser { return nil }
        }
        return TimedOccurrence(occurrence: occurrence, start: start, end: end)
    }

    private static func isDuplicateBooking(lhs: TimedOccurrence, rhs: TimedOccurrence) -> Bool {
        let sameTiming = abs(lhs.start.timeIntervalSince(rhs.start)) <= duplicateToleranceSeconds
            && abs(lhs.end.timeIntervalSince(rhs.end)) <= duplicateToleranceSeconds
        guard sameTiming else { return false }

        let lhsUID = normalizedToken(lhs.occurrence.event.uid ?? "")
        let rhsUID = normalizedToken(rhs.occurrence.event.uid ?? "")
        if !lhsUID.isEmpty, lhsUID == rhsUID {
            return true
        }

        let lhsTitle = normalizedTitle(lhs.occurrence.event.summary)
        let rhsTitle = normalizedTitle(rhs.occurrence.event.summary)
        return !lhsTitle.isEmpty && lhsTitle == rhsTitle
    }

    private static func normalizedToken(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedTitle(_ rawTitle: String?) -> String {
        guard let rawTitle else { return "" }
        var normalized = rawTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let prefixes = ["invitation:", "updated invitation:", "re:", "fwd:", "fw:", "copy of "]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where normalized.hasPrefix(prefix) {
                normalized = String(normalized.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
            }
        }
        return normalized
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func workingWindows(
        in interval: DateInterval,
        workingHours: CalendarWorkingHours
    ) -> [DateInterval] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = workingHours.timeZone

        let startMinutes = workingHours.startHour * 60 + workingHours.startMinute
        let endMinutes = workingHours.endHour * 60 + workingHours.endMinute
        guard endMinutes > startMinutes else { return [] }

        var windows: [DateInterval] = []
        var cursorDay = calendar.startOfDay(for: interval.start)
        let maxDays = PIMOccurrenceProjector.maxIntervalDays + 2
        var dayCount = 0

        while cursorDay < interval.end, dayCount < maxDays {
            dayCount += 1
            let weekday = calendar.component(.weekday, from: cursorDay)
            if workingHours.weekdays.contains(weekday) {
                let dayParts = calendar.dateComponents([.year, .month, .day], from: cursorDay)
                var startParts = dayParts
                startParts.hour = workingHours.startHour
                startParts.minute = workingHours.startMinute
                var endParts = dayParts
                endParts.hour = workingHours.endHour
                endParts.minute = workingHours.endMinute

                if let workStart = calendar.date(from: startParts),
                   let workEnd = calendar.date(from: endParts),
                   workEnd > workStart {
                    let clampedStart = max(workStart, interval.start)
                    let clampedEnd = min(workEnd, interval.end)
                    if clampedEnd > clampedStart {
                        windows.append(DateInterval(start: clampedStart, end: clampedEnd))
                    }
                }
            }
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: cursorDay) else { break }
            cursorDay = nextDay
        }
        return windows
    }

    private static func mergedIntervals(_ intervals: [DateInterval]) -> [DateInterval] {
        let sorted = intervals.sorted { $0.start < $1.start }
        var merged: [DateInterval] = []
        for item in sorted {
            if let last = merged.last, item.start <= last.end {
                merged[merged.count - 1] = DateInterval(
                    start: last.start,
                    end: max(last.end, item.end)
                )
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    private static func subtractBusy(
        _ busyBlocks: [DateInterval],
        from windows: [DateInterval]
    ) -> [MeetingAvailabilityWindow] {
        var result: [MeetingAvailabilityWindow] = []
        for window in windows {
            var cursor = window.start
            for busy in busyBlocks {
                if busy.end <= cursor { continue }
                if busy.start >= window.end { break }
                if busy.start > cursor {
                    result.append(MeetingAvailabilityWindow(start: cursor, end: busy.start))
                }
                cursor = max(cursor, busy.end)
                if cursor >= window.end { break }
            }
            if cursor < window.end {
                result.append(MeetingAvailabilityWindow(start: cursor, end: window.end))
            }
        }
        return result
    }
}
