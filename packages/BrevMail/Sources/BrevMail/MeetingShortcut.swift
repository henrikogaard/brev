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

/// An in-memory shortcut from a structured conference field on a visible calendar occurrence.
/// Never scan descriptions or locations for possible links, or display a meeting token.
struct MeetingShortcut: Identifiable, Equatable, Sendable {
    static let leadTime: TimeInterval = 5 * 60
    let id: String
    let title: String
    let start: Date
    let end: Date
    let url: URL
    let host: String

    var availableFrom: Date { start.addingTimeInterval(-Self.leadTime) }

    func isAvailable(at date: Date) -> Bool {
        date >= availableFrom && date < end
    }

    init?(occurrence: PIMEventOccurrence, userEmails: Set<String>) {
        let event = occurrence.event
        guard !event.isAllDay, event.status != .cancelled,
              let start = occurrence.start, let end = occurrence.end, end > start,
              event.conference?.status != .failure, event.conference?.status != .pending,
              event.conference?.isCreationRequest != true,
              let raw = event.conference?.joinURL ?? event.conferenceURL,
              let url = URL(string: raw, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host(percentEncoded: true)?.lowercased(),
              Self.isMeetingHost(host), url.path.count > 1
        else { return nil }
        guard !Self.declined(event, by: userEmails) else { return nil }

        id = occurrence.id
        title = event.summary ?? String(localized: "Untitled event", bundle: .module)
        self.start = start
        self.end = end
        self.url = url
        self.host = host
    }

    /// Leave unfamiliar destinations to Calendar's full event detail.
    private static func isMeetingHost(_ host: String) -> Bool {
        switch host {
        case "meet.google.com", "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
             "zoom.us", "zoom.com", "webex.com", "whereby.com", "meet.jit.si", "facetime.apple.com":
            return true
        default:
            return [".zoom.us", ".zoom.com", ".webex.com", ".whereby.com"].contains { host.hasSuffix($0) }
        }
    }

    static func declined(_ event: PIMEvent, by userEmails: Set<String>) -> Bool {
        event.attendees.contains { attendee in
            guard attendee.rsvp == .declined else { return false }
            let address = attendee.email.trimmingCharacters(in: .whitespacesAndNewlines)
            return userEmails.contains { $0.caseInsensitiveCompare(address) == .orderedSame }
        }
    }
}
