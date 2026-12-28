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

import BrevBackend
import Foundation
#if canImport(EventKit)
@preconcurrency import EventKit
#endif

/// An editable calendar-event draft derived from a message ("Create Meeting
/// from Message", #268). The user confirms/edits it before it is written to the
/// system calendar via EventKit — a one-off local handoff, mirroring the
/// Create Task → Reminders flow. Brev does not become a calendar client
/// (ADR-0007): no sync, no browsing, write-only on explicit user action.
struct MessageEventDraft: Equatable, Sendable {
    var title: String
    /// What the person writes. What the message adds is in `source`.
    var notes: String = ""
    var startDate: Date
    var endDate: Date
    /// Email addresses of the sender and the recipients. They are saved in the
    /// notes, because EventKit's attendee list is read-only through the public
    /// API and nobody can be invited.
    let people: [String]
    let source: MessageHandoffSource

    var isCreateEnabled: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && endDate >= startDate
    }

    /// The notes as they are saved: the person's own text, then the message.
    var savedNotes: String {
        source.savedNotes(
            after: notes,
            title: title,
            extraLines: people.isEmpty
                ? []
                : [String(localized: "Attendees: \(people.joined(separator: ", "))", bundle: .module)]
        )
    }
}

struct MessageEventCreationResult: Equatable, Sendable {
    let message: String
}

protocol MessageEventCreating {
    func createEvent(from draft: MessageEventDraft) async throws -> MessageEventCreationResult
}

enum MessageEventCreationError: LocalizedError, Equatable {
    case calendarsUnavailable
    case calendarsAccessDenied

    var errorDescription: String? {
        switch self {
        case .calendarsUnavailable:
            String(localized: "Apple Calendar is unavailable.", bundle: .module)
        case .calendarsAccessDenied:
            String(localized: "Brev does not have permission to create calendar events.", bundle: .module)
        }
    }
}

enum MessageEventDraftBuilder {
    /// Builds an event draft from a message. The start defaults to
    /// `referenceDate` for a `defaultDuration`-long event; the user adjusts the
    /// time in the editor. The people are the deduplicated sender + recipients.
    static func draft(
        for header: MessageHeader,
        accountID: String,
        referenceDate: Date,
        defaultDuration: TimeInterval = 3600
    ) -> MessageEventDraft? {
        guard let deepLink = MessageTaskDeepLinkBuilder.url(for: header, accountID: accountID) else {
            return nil
        }
        return MessageEventDraft(
            title: title(for: header),
            startDate: referenceDate,
            endDate: referenceDate.addingTimeInterval(defaultDuration),
            people: people(in: header),
            source: MessageHandoffSource(header: header, link: deepLink)
        )
    }

    /// Builds a shared-editor draft from a message (#10). Same pre-fill
    /// contract as the EventKit path: subject as title, the message in
    /// the notes, and a defaultDuration-long event anchored at
    /// referenceDate. Sender and recipients are real attendees here, so
    /// the notes leave them out. The user picks the writable calendar
    /// target in the editor itself.
    static func calendarDraft(
        for header: MessageHeader,
        accountID: String,
        referenceDate: Date,
        defaultDuration: TimeInterval = 3600
    ) -> CalendarEventDraft? {
        guard let deepLink = MessageTaskDeepLinkBuilder.url(for: header, accountID: accountID) else {
            return nil
        }
        var draft = CalendarEventDraft(
            start: referenceDate,
            duration: defaultDuration
        )
        draft.summary = title(for: header)
        // The shared editor saves its notes as they are, so the link is part of them.
        draft.notes = MessageHandoffSource(header: header, link: deepLink)
            .savedNotes(after: "", title: draft.summary)
        draft.attendeeEmails = people(in: header)
        return draft
    }

    static func title(for header: MessageHeader) -> String {
        let subject = header.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty
            ? String(localized: "Meeting about email from \(header.from.displayName)", bundle: .module)
            : subject
    }

    /// Sender + To + Cc emails, deduplicated case-insensitively, order preserved.
    static func people(in header: MessageHeader) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for correspondent in [header.from] + header.to + header.cc {
            let email = correspondent.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !email.isEmpty, seen.insert(email.lowercased()).inserted else { continue }
            result.append(email)
        }
        return result
    }
}

#if canImport(EventKit)
final class AppleCalendarEventCreator: MessageEventCreating {
    private let eventStore: EKEventStore

    init(eventStore: EKEventStore = EKEventStore()) {
        self.eventStore = eventStore
    }

    func createEvent(from draft: MessageEventDraft) async throws -> MessageEventCreationResult {
        let granted = try await eventStore.requestFullAccessToEvents()
        guard granted else {
            throw MessageEventCreationError.calendarsAccessDenied
        }
        guard let calendar = eventStore.defaultCalendarForNewEvents else {
            throw MessageEventCreationError.calendarsUnavailable
        }
        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.notes = draft.savedNotes
        event.url = draft.source.link
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        try eventStore.save(event, span: .thisEvent, commit: true)
        return MessageEventCreationResult(message: String(localized: "Event created in Calendar.", bundle: .module))
    }
}
#else
struct AppleCalendarEventCreator: MessageEventCreating {
    func createEvent(from _: MessageEventDraft) async throws -> MessageEventCreationResult {
        throw MessageEventCreationError.calendarsUnavailable
    }
}
#endif
