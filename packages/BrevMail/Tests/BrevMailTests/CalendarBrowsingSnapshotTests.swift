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

#if os(macOS)
import AppKit
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevThemes
import Foundation
import SnapshotTesting
import SwiftUI
import Testing

/// Snapshot coverage for the Calendar browsing surface (ADR-0072 #6).
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baselines.
@Suite("Calendar browsing snapshots")
@MainActor
struct CalendarBrowsingSnapshotTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func event(
        id: String,
        summary: String?,
        startOffset: TimeInterval = 0,
        isAllDay: Bool = false,
        location: String? = nil,
        status: PIMEventStatus = .confirmed,
        attendees: [PIMEventPerson] = [],
        conferenceURL: String? = nil
    ) -> PIMEvent {
        PIMEvent(
            id: id,
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: id,
            summary: summary,
            location: location,
            start: start.addingTimeInterval(startOffset),
            end: start.addingTimeInterval(startOffset + 3600),
            isAllDay: isAllDay,
            status: status,
            attendees: attendees,
            conferenceURL: conferenceURL,
            syncedAt: start
        )
    }

    @Test("a disconnected calendar offers a clear route to Settings", arguments: ["light", "dark"])
    func noSources(mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = PIMNoSourcesView(kind: .calendar, symbol: "calendar.badge.plus", onOpenSettings: { _ in })
            .frame(width: 520, height: 340)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 520, height: 340)),
            as: .image,
            named: "no-sources-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("agenda rows render time, title, and status", arguments: ["light", "dark"])
    func agendaRow(mode: String) {
        // Rows render standalone — List cells never materialize inside a
        // bare NSHostingController, so the suite snapshots the row view
        // the List reuses (same convention as MessageListRowSnapshotTests).
        let rows = VStack(alignment: .leading, spacing: 0) {
            CalendarEventRowView(
                occurrence: Self.occurrence(
                    Self.event(
                        id: "e1",
                        summary: "Design review",
                        location: "Oslo office",
                        conferenceURL: "https://meet.example.com/x"
                    )
                )
            )
            CalendarEventRowView(
                occurrence: Self.occurrence(
                    Self.event(
                        id: "e2",
                        summary: "Cancelled sync",
                        startOffset: 7200,
                        status: .cancelled
                    )
                )
            )
        }

        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = rows
            .frame(width: 360, height: 200)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 200)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 360, height: 200)),
            as: .image,
            named: "agenda-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// A raw (non-projected) occurrence row wrapping the record —
    /// rows render `PIMEventOccurrence` (ADR-0089).
    private static func occurrence(
        _ event: PIMEvent
    ) -> PIMEventOccurrence {
        PIMEventOccurrence(
            id: event.id,
            event: event,
            originalStart: event.start,
            start: event.start,
            end: event.end,
            occurrenceIndex: nil
        )
    }

    private static func source(writable: Bool = false) -> PIMSource {
        PIMSource(
            id: "s1",
            kind: .calendar,
            provider: .calDAV,
            displayName: "CalDAV",
            enabledCapabilities: writable ? [.read, .write] : [.read],
            status: .ready,
            createdAt: start,
            updatedAt: start
        )
    }

    private static func collection(isReadOnly: Bool = false) -> PIMCollection {
        PIMCollection(
            id: "c1",
            sourceID: "s1",
            kind: .calendar,
            displayName: "Work",
            colorHex: nil,
            isReadOnly: isReadOnly,
            isPrimary: true,
            supportsSyncToken: true,
            providerKey: "c1",
            providerVersion: nil,
            isVisible: true,
            updatedAt: start
        )
    }

    @Test("event detail renders all fields", arguments: ["light", "dark"])
    func eventDetail(mode: String) {
        var event = Self.event(
            id: "e1",
            summary: "Quarterly planning",
            location: "Meeting room 3",
            attendees: [
                PIMEventPerson(
                    name: "Ada",
                    email: "ada@example.com",
                    rsvp: .accepted
                ),
                PIMEventPerson(
                    name: "Bo",
                    email: "bo@example.com",
                    rsvp: .tentative
                ),
            ],
            conferenceURL: "https://meet.example.com/planning"
        )
        event.eventDescription = "Quarterly planning session."
        event.reminders = [PIMEventReminder(minutesBefore: 15)]
        event.organizer = PIMEventPerson(
            name: "Carol",
            email: "carol@example.com"
        )

        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(event: event)
            .frame(width: 420, height: 560)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("event actions remain readable in a narrow detail pane", arguments: ["light", "dark"])
    func eventDetailNarrowActions(mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(
            event: Self.event(id: "narrow-actions", summary: "Planning"),
            onEdit: {},
            onDelete: { _ in }
        )
        .frame(width: 200, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 200, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 200, height: 560)),
            as: .image,
            named: "detail-narrow-actions-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("event detail explains why editing is hidden", arguments: ["light", "dark"])
    func eventDetailReadOnlyHint(mode: String) {
        let event = Self.event(
            id: "e1",
            summary: "Quarterly planning",
            location: "Meeting room 3"
        )
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(
            event: event,
            collection: Self.collection(),
            source: Self.source()
        )
        .frame(width: 420, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-readonly-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("read-only Google events retain the attachment save action", arguments: ["light", "dark"])
    func eventDetailDriveSaveReadOnly(mode: String) async {
        var event = Self.event(id: "e-drive", summary: "Planning")
        event.attachments = [
            PIMEventAttachment(
                url: "https://drive.google.com/file/d/source-file/view",
                title: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
        ]
        let googleSource = PIMSource(
            id: "s1",
            kind: .calendar,
            provider: .google,
            linkedAccountID: "acct1",
            displayName: "Google",
            enabledCapabilities: [.read],
            status: .ready,
            createdAt: Self.start,
            updatedAt: Self.start
        )
        let collection = Self.collection(isReadOnly: true)
        let feature = GoogleDriveFeature(
            configuration: { _ in
                GoogleOAuthAccountConfiguration(
                    subject: "subject",
                    email: "user@gmail.com",
                    grantedScopes: [],
                    platform: .macOS
                )
            }
        )
        let resolved = await CalendarDriveSaveEligibility.resolve(
            eventID: event.id,
            attachment: event.attachments[0],
            feature: feature,
            state: {
                CalendarDriveSaveState(
                    event: event,
                    collection: collection,
                    source: googleSource
                )
            }
        )
        #expect(resolved != nil)
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(
            event: event,
            collection: collection,
            source: googleSource,
            onSaveAttachment: { _ in },
            eligibleSaveAttachments: Set(
                resolved.map { [$0.attachment] } ?? []
            )
        )
        .frame(width: 420, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-drive-save-readonly-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("a later projected occurrence explains the read-only state", arguments: ["light", "dark"])
    func eventDetailLaterOccurrence(mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let master = Self.event(id: "e-later", summary: "Weekly sync")
        // The selected row is the series' third date: the pane shows
        // that date, not the master's start (ADR-0089 §4).
        let third = PIMEventOccurrence(
            id: "e-later|occ|172800",
            event: master,
            originalStart: master.start?.addingTimeInterval(2 * 86400),
            start: master.start?.addingTimeInterval(2 * 86400),
            end: master.end?.addingTimeInterval(2 * 86400),
            occurrenceIndex: 2
        )
        let view = CalendarEventDetailView(
            event: master,
            occurrence: third,
            collection: Self.collection(),
            source: Self.source(writable: true),
            laterOccurrenceReadOnly: true,
            seriesCoverageLimited: false
        )
        .frame(width: 420, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-later-occurrence-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("an incomplete series explains the limited coverage", arguments: ["light", "dark"])
    func eventDetailIncompleteSeries(mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(
            event: Self.event(id: "e-inc", summary: "Weekly sync"),
            collection: Self.collection(),
            source: Self.source(writable: true),
            onEdit: {},
            onDelete: { _ in },
            laterOccurrenceReadOnly: false,
            seriesCoverageLimited: true
        )
        .frame(width: 420, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-incomplete-series-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Drive links without an eligible account have no save action", arguments: ["light", "dark"])
    func eventDetailDriveSaveUnavailable(mode: String) async {
        var event = Self.event(id: "e-drive", summary: "Planning")
        event.attachments = [
            PIMEventAttachment(
                url: "https://drive.google.com/file/d/source-file/view",
                title: "Agenda.pdf",
                mimeType: "application/pdf"
            ),
        ]
        let collection = Self.collection()
        let source = Self.source()
        let feature = GoogleDriveFeature(
            configuration: { _ in
                GoogleOAuthAccountConfiguration(
                    subject: "subject",
                    email: "user@gmail.com",
                    grantedScopes: [],
                    platform: .macOS
                )
            }
        )
        let resolved = await CalendarDriveSaveEligibility.resolve(
            eventID: event.id,
            attachment: event.attachments[0],
            feature: feature,
            state: {
                CalendarDriveSaveState(
                    event: event,
                    collection: collection,
                    source: source
                )
            }
        )
        #expect(resolved == nil)
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarEventDetailView(
            event: event,
            collection: collection,
            source: source,
            onSaveAttachment: { _ in },
            eligibleSaveAttachments: Set(
                resolved.map { [$0.attachment] } ?? []
            )
        )
        .frame(width: 420, height: 560)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 560)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 560)),
            as: .image,
            named: "detail-drive-save-unavailable-\(mode)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
