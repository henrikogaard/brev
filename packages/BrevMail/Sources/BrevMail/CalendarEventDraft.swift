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

/// Editable form state for the calendar event editor (ADR-0072 #7).
///
/// The draft owns every field the editor renders and converts to and
/// from PIMEvent. Provider identity fields (uid, providerItemKey,
/// providerVersion, recurrenceID, rawPayload, organizer, conferenceURL)
/// ride along untouched so an edit round-trips the record the provider
/// owns while the user-facing fields carry the edits.
public struct CalendarEventDraft: Sendable, Hashable {
    /// How often the event repeats in the editor.
    public enum RepeatFrequency: String, CaseIterable, Sendable {
        case never
        case daily
        case weekly
        case monthly
        case yearly

        /// The picker label for the frequency.
        public var title: String {
            switch self {
            case .never:
                String(localized: "Never", bundle: .module)
            case .daily:
                String(localized: "Daily", bundle: .module)
            case .weekly:
                String(localized: "Weekly", bundle: .module)
            case .monthly:
                String(localized: "Monthly", bundle: .module)
            case .yearly:
                String(localized: "Yearly", bundle: .module)
            }
        }

        /// How often the event comes back, such as “Every 2 weeks”.
        func phrase(interval: Int) -> String {
            switch self {
            case .never: title
            case .daily: CalendarEventPresentation.frequencyText(.daily, interval: interval)
            case .weekly: CalendarEventPresentation.frequencyText(.weekly, interval: interval)
            case .monthly: CalendarEventPresentation.frequencyText(.monthly, interval: interval)
            case .yearly: CalendarEventPresentation.frequencyText(.yearly, interval: interval)
            }
        }
    }

    /// How a repeating series ends.
    public enum RepeatEnd: String, CaseIterable, Sendable {
        case never
        case onDate
        case afterCount

        /// The picker label for the end mode.
        public var title: String {
            switch self {
            case .never:
                String(localized: "Never", bundle: .module)
            case .onDate:
                String(localized: "On date", bundle: .module)
            case .afterCount:
                String(localized: "After count", bundle: .module)
            }
        }
    }

    private struct TimedValues: Hashable, Sendable {
        let start, end, repeatUntil: Date
    }

    private var timedValues: TimedValues?
    public var summary = ""
    public var isAllDay = false
    public var start: Date
    public var end: Date
    /// IANA zone identifier; empty means floating/local time.
    public var timeZoneIdentifier = ""
    public var location = ""
    public var notes = ""
    public var status: PIMEventStatus = .confirmed
    public var repeatFrequency: RepeatFrequency = .never
    /// Interval between recurrences; ignored when frequency is never.
    public var repeatInterval = 1
    /// Weekdays for weekly repeats; empty means the start day.
    public var repeatWeekdays: Set<ICSParser.Weekday> = []
    public var repeatEnd: RepeatEnd = .never
    public var repeatUntil: Date
    public var repeatCount = 10
    /// Reminder offsets in minutes before the event.
    public var reminderMinutes: [Int] = []
    /// Attendee email addresses, normalized on commit.
    public var attendeeEmails: [String] = []
    /// The collection the event belongs to after saving — create picks
    /// the target; an edit with a different target moves the event.
    public var targetCollectionID: PIMCollection.ID?

    // Provider identity carried through edits; always nil on create.
    var uid: String?
    var providerItemKey: String?
    var providerVersion: String?
    var recurrenceID: Date?
    var rawPayload: String?
    var organizer: PIMEventPerson?
    var attendeesWithRSVP: [PIMEventPerson] = []
    var conferenceURL: String?
    /// The event's synced conference, preserved across edits (#13).
    var conference: PIMConference?
    /// Editor intent: create a provider conference on save. Only
    /// meaningful for providers that can create conferences (Google);
    /// the write service drops it elsewhere.
    public var requestsConference = false
    var providerUpdatedAt: Date?
    /// Drive link attachments (#14): URLs plus display metadata; the
    /// writers emit Google `attachments[]` or ICS `ATTACH`.
    public var attachments: [PIMEventAttachment] = []
    /// The unedited event identifies the owning source and calendar for every edit.
    var originalEvent: PIMEvent?
    /// The original start boundary of the specific occurrence being edited,
    /// when the editor was opened from a projected occurrence row.
    public var occurrenceOriginalStart: Date?
    /// Preserved lossless recurrence metadata across edits.
    var recurrenceDescriptor: PIMRecurrenceDescriptor?
    /// Preserved master item key on Google recurring exception instances.
    var seriesMasterItemKey: String?

    /// A blank draft for a new event anchored at start.
    public init(start: Date, duration: TimeInterval = 3600) {
        self.start = start
        end = start.addingTimeInterval(duration)
        repeatUntil = start
    }

    /// A draft pre-filled from a cached event for editing.
    public init(event: PIMEvent) {
        originalEvent = event
        summary = event.summary ?? ""
        isAllDay = event.isAllDay
        let fallbackStart = event.start ?? Date()
        start = fallbackStart
        end = event.end ?? fallbackStart.addingTimeInterval(event.isAllDay ? 86400 : 3600)
        timeZoneIdentifier = event.timeZoneIdentifier ?? ""
        location = event.location ?? ""
        notes = event.eventDescription ?? ""
        status = event.status
        reminderMinutes = event.reminders.compactMap(\.minutesBefore)
        attendeeEmails = event.attendees.map(\.email)
        targetCollectionID = event.collectionID
        repeatUntil = fallbackStart
        if let rule = event.recurrenceRule {
            repeatFrequency = switch rule.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            case .yearly: .yearly
            }
            repeatInterval = rule.interval
            repeatWeekdays = Set(rule.byDay ?? [])
            if let count = rule.count {
                repeatEnd = .afterCount
                repeatCount = count
            } else if let until = rule.until {
                repeatEnd = .onDate
                repeatUntil = until
            }
        }
        uid = event.uid
        providerItemKey = event.providerItemKey
        providerVersion = event.providerVersion
        recurrenceID = event.recurrenceID
        rawPayload = event.rawPayload
        organizer = event.organizer
        attendeesWithRSVP = event.attendees
        conferenceURL = event.conferenceURL
        conference = event.conference
        attachments = event.attachments
        providerUpdatedAt = event.providerUpdatedAt
        occurrenceOriginalStart = event.recurrenceID
        recurrenceDescriptor = event.recurrenceDescriptor
        seriesMasterItemKey = event.seriesMasterItemKey
    }

    /// A draft pre-filled from a specific calendar occurrence row (projected
    /// or detached) so single-occurrence and this-and-future edits carry the
    /// exact occurrence boundary.
    public init(occurrence: PIMEventOccurrence) {
        self.init(event: occurrence.event)
        let duration = end.timeIntervalSince(start)
        start = occurrence.start ?? start
        end = occurrence.end ?? start.addingTimeInterval(duration)
        occurrenceOriginalStart = occurrence.originalStart
            ?? occurrence.event.recurrenceID
            ?? occurrence.start
    }

    // All-day values are calendar dates at midnight UTC. The editor shows
    // the last included date, whereas the stored end is exclusive.
    var lastDay: Date {
        get { max(start, end.addingTimeInterval(-86400)) }
        set { end = max(start, newValue).addingTimeInterval(86400) }
    }

    mutating func setAllDay(_ enabled: Bool, timeZone: TimeZone) {
        guard enabled != isAllDay else { return }
        func day(_ date: Date) -> Date {
            CalendarEventPresentation.floatingDay(date, from: timeZone, to: .gmt)
        }
        func local(_ date: Date) -> Date {
            CalendarEventPresentation.floatingDay(date, from: .gmt, to: timeZone)
        }
        if enabled {
            timedValues = TimedValues(start: start, end: end, repeatUntil: repeatUntil)
            let last = day(max(start, end.addingTimeInterval(-1)))
            start = day(start)
            lastDay = last
            repeatUntil = day(repeatUntil)
        } else {
            // A temporary toggle must not erase the original hours. A changed
            // date range still uses the newly selected local day boundaries.
            if let timedValues, day(timedValues.start) == start,
               day(max(timedValues.start, timedValues.end.addingTimeInterval(-1))) == lastDay {
                start = timedValues.start
                end = timedValues.end
            } else {
                start = local(start)
                end = local(end)
            }
            if let timedValues, day(timedValues.repeatUntil) == repeatUntil {
                repeatUntil = timedValues.repeatUntil
            } else {
                repeatUntil = local(repeatUntil)
            }
            timedValues = nil
        }
        isAllDay = enabled
    }

    /// Move a timed proposal without losing the duration or any message prefill.
    mutating func applySuggestedStart(_ date: Date) {
        guard !isEditing, !isAllDay else { return }
        moveStart(to: date)
        if end <= start { end = start.addingTimeInterval(3600) }
        if repeatEnd == .never { repeatUntil = date }
    }

    /// Moves the whole event, so it keeps its length, and its weekdays with it.
    mutating func moveStart(to date: Date) {
        let length = max(0, end.timeIntervalSince(start))
        let old = startWeekday
        start = date
        end = date.addingTimeInterval(length)
        let all = ICSParser.Weekday.allCases
        guard let from = all.firstIndex(of: old), let to = all.firstIndex(of: startWeekday), from != to else { return }
        if isEditing {
            // All Events moves each date of the series by as much.
            repeatWeekdays = Set(repeatWeekdays.compactMap(all.firstIndex(of:)).map { all[($0 + to - from + 7) % 7] })
        } else if repeatWeekdays.remove(old) != nil {
            repeatWeekdays.insert(all[to])
        }
    }

    /// The calendar that decides which day and weekday a date of the event is.
    private var eventCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = isAllDay ? .gmt : TimeZone(identifier: timeZoneIdentifier) ?? .current
        return calendar
    }

    private func weekday(of date: Date) -> ICSParser.Weekday {
        ICSParser.Weekday.allCases[(eventCalendar.component(.weekday, from: date) + 5) % 7]
    }

    private var startWeekday: ICSParser.Weekday { weekday(of: start) }

    /// The weekdays of a weekly series. The day it starts on is always one of them, unless another app left it out.
    var weeklyDays: Set<ICSParser.Weekday> {
        if let original = originalEvent, let days = original.recurrenceRule?.byDay, Set(days) == repeatWeekdays,
           let first = original.start, weekday(of: first) == startWeekday { return repeatWeekdays }
        return repeatWeekdays.union([startWeekday])
    }

    /// The time the event starts at, on the day of `date`.
    private func startTime(_ start: Date, on date: Date) -> Date {
        let time = eventCalendar.dateComponents([.hour, .minute, .second], from: start)
        return eventCalendar.date(
            bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: date
        ) ?? date
    }

    /// The end of the series. The chosen day is part of it, whatever time the event starts at.
    private var lastStart: Date {
        guard !isAllDay else { return repeatUntil }
        let slot = startTime(start, on: repeatUntil)
        guard let original = originalEvent, original.recurrenceRule?.until == repeatUntil, let first = original.start
        else { return slot }
        // An unchanged end keeps or leaves out its last day as before.
        return repeatUntil >= startTime(first, on: repeatUntil)
            ? max(repeatUntil, slot) : min(repeatUntil, slot.addingTimeInterval(-1))
    }

    /// Whether the required fields hold: a title and a sane range.
    public var isValid: Bool {
        !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && end >= start
            && (repeatEnd != .onDate || lastStart >= start)
            && (repeatEnd != .afterCount || repeatCount > 0)
    }

    /// Whether this draft edits an existing cached event.
    public var isEditing: Bool { providerItemKey != nil }

    /// Whether the draft describes a repeating series.
    public var repeats: Bool { repeatFrequency != .never }

    /// The RRULE the form describes, or nil when it never repeats.
    public var recurrenceRule: ICSParser.RecurrenceRule? {
        guard repeatFrequency != .never else { return nil }
        let frequency: ICSParser.Frequency = switch repeatFrequency {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        case .never: .daily // unreachable — guarded above
        }
        var byDay: [ICSParser.Weekday]?
        if repeatFrequency == .weekly {
            byDay = repeatWeekdays.isEmpty ? nil : weeklyDays.sorted { $0.rawValue < $1.rawValue }
        }
        var count: Int?
        var until: Date?
        switch repeatEnd {
        case .never: break
        case .onDate: until = lastStart
        case .afterCount: count = repeatCount
        }
        return ICSParser.RecurrenceRule(
            frequency: frequency,
            interval: max(1, repeatInterval),
            count: count,
            until: until,
            byDay: byDay
        )
    }

    /// Builds the provider-facing event record for a target collection.
    /// Identity fields come from the edited event; on create they stay
    /// nil so the write service assigns them.
    public func makeEvent(
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) -> PIMEvent {
        let attendees = attendeeEmails
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { email -> PIMEventPerson in
                // Preserve the RSVP state of an attendee who was already
                // on the event; new attendees start at needsAction.
                attendeesWithRSVP.first {
                    $0.email.caseInsensitiveCompare(email) == .orderedSame
                } ?? PIMEventPerson(email: email, rsvp: .needsAction)
            }
        return PIMEvent(
            id: PIMEvent.makeID(
                collectionID: collectionID,
                providerItemKey: providerItemKey ?? "draft",
                recurrenceID: recurrenceID
            ),
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: providerItemKey ?? "draft",
            providerVersion: providerVersion,
            uid: uid,
            summary: summary.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),
            eventDescription: notes.isEmpty ? nil : notes,
            location: location.isEmpty ? nil : location,
            start: start,
            end: end,
            isAllDay: isAllDay,
            timeZoneIdentifier: timeZoneIdentifier.isEmpty
                ? nil
                : timeZoneIdentifier,
            status: status,
            organizer: organizer,
            attendees: attendees,
            reminders: reminderMinutes.map {
                PIMEventReminder(minutesBefore: $0, method: .alert)
            },
            conferenceURL: conferenceURL,
            conference: conference
                ?? (requestsConference
                    ? PIMConference(
                        kind: .meet,
                        status: .pending,
                        isCreationRequest: true
                    )
                    : nil),
            attachments: attachments,
            recurrenceRule: recurrenceRule,
            recurrenceID: recurrenceID,
            rawPayload: rawPayload,
            providerUpdatedAt: providerUpdatedAt,
            recurrenceDescriptor: recurrenceDescriptor,
            seriesMasterItemKey: seriesMasterItemKey
        )
    }
}
