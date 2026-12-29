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
import BrevDesign
import BrevThemes
import SwiftUI

/// The page for one cached calendar event (ADR-0072).
///
/// Leads with the title and the time, and with Join when the event has a video call. The place,
/// repeats and reminders follow, then the people with their answers, the files and the notes.
/// The calendar it is saved in is one of the facts. Edit and Delete come from the parent when
/// the source can be changed (issue #7). Deleting a repeating event asks how much of it here,
/// so the editor sheet only creates and saves.
public struct CalendarEventDetailView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.openURL) private var openURL

    let event: PIMEvent
    /// The occurrence row the pane was opened from. When present, the
    /// "When" line renders its projected bounds instead of the master
    /// record's stored start/end (ADR-0089).
    let occurrence: PIMEventOccurrence?
    let collection: PIMCollection?
    let source: PIMSource?
    /// Opens the editor for this event; nil hides the Edit action.
    let onEdit: (() -> Void)?
    /// Deletes the event under the chosen recurring scope; nil hides
    /// the Delete action. nil scope means a non-recurring delete.
    let onDelete: ((CalendarRecurringEditScope?) -> Void)?
    /// Saves one supported Drive attachment into a user-selected folder.
    let onSaveAttachment: ((PIMEventAttachment) -> Void)?
    /// The source-qualified attachments resolved for the live selection.
    /// nil preserves the standalone detail view's test/caller behavior.
    let eligibleSaveAttachments: Set<PIMEventAttachment>?
    /// Whether the event belongs to a repeating series — the delete
    /// confirmation asks for a scope only then.
    let isRecurring: Bool
    /// The selected row is a projected occurrence past the first —
    /// single-occurrence mutation is not available yet (ADR-0089 §4),
    /// so the pane explains instead of offering Edit/Delete.
    let laterOccurrenceReadOnly: Bool
    /// The series is not fully projected (unsupported rule, exceptions,
    /// or limits) — the pane notes the incomplete coverage.
    let seriesCoverageLimited: Bool
    /// Whether this event has a queued offline edit waiting to sync.
    let isPendingSync: Bool
    /// Valid delete scopes when `isRecurring` is true.
    let recurringDeleteScopes: [CalendarRecurringEditScope]

    /// A long guest list starts with the first ones.
    @State private var showsEveryone = false
    private static let peopleShownFirst = 8

    public init(
        event: PIMEvent,
        occurrence: PIMEventOccurrence? = nil,
        collection: PIMCollection? = nil,
        source: PIMSource? = nil,
        onEdit: (() -> Void)? = nil,
        onDelete: ((CalendarRecurringEditScope?) -> Void)? = nil,
        onSaveAttachment: ((PIMEventAttachment) -> Void)? = nil,
        eligibleSaveAttachments: Set<PIMEventAttachment>? = nil,
        isRecurring: Bool = false,
        laterOccurrenceReadOnly: Bool = false,
        seriesCoverageLimited: Bool = false,
        isPendingSync: Bool = false,
        recurringDeleteScopes: [CalendarRecurringEditScope] = CalendarRecurringEditScope.allCases
    ) {
        self.event = event
        self.occurrence = occurrence
        self.collection = collection
        self.source = source
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onSaveAttachment = onSaveAttachment
        self.eligibleSaveAttachments = eligibleSaveAttachments
        self.isRecurring = isRecurring
        self.laterOccurrenceReadOnly = laterOccurrenceReadOnly
        self.seriesCoverageLimited = seriesCoverageLimited
        self.isPendingSync = isPendingSync
        self.recurringDeleteScopes = recurringDeleteScopes
    }

    public var body: some View {
        PIMDetailPage(
            label: String(localized: "Event details", bundle: .module),
            onEdit: onEdit,
            deletion: deletion,
            link: PIMDeepLinkPolicy.url(forEventID: event.id),
            linkHint: String(localized: "Copies a link that reopens this event in Brev", bundle: .module)
        ) {
            header
        } facts: {
            ForEach(notices, id: \.self) { PIMDetailNotice(message: $0) }
            PIMDetailSection { summary }
            if !people.isEmpty {
                PIMDetailSection(peopleTitle) { peopleRows }
            }
            if !event.attachments.isEmpty {
                PIMDetailSection(String(localized: "Attachments", bundle: .module)) { attachmentRows }
            }
            if let description = event.eventDescription, !description.allSatisfy(\.isWhitespace) {
                PIMDetailSection(String(localized: "Notes", bundle: .module)) { PIMDetailNotes(text: description) }
            }
        }
    }

    private var notices: [String] {
        [
            laterOccurrenceReadOnly ? CalendarEventPresentation.laterOccurrenceNote() : nil,
            seriesCoverageLimited ? CalendarEventPresentation.incompleteSeriesNote() : nil,
            PIMDetailEditabilityHint.text(
                source: source, collection: collection, editActionsAvailable: onEdit != nil || onDelete != nil
            )
        ].compactMap { $0 }
    }

    private var deletion: PIMDeletion? {
        guard let onDelete else { return nil }
        let asksForScope = isRecurring && recurringDeleteScopes.count > 1
        let onlyScope = isRecurring ? recurringDeleteScopes.first : nil
        return PIMDeletion(
            question: String(localized: "Delete this event?", bundle: .module),
            message: asksForScope ? String(
                localized: "This is a repeating event. Choose whether to delete only this occurrence, this and future events, or all events.",
                bundle: .module
            ) : nil,
            choices: asksForScope
                ? recurringDeleteScopes.map { scope in .init(title: scope.title) { onDelete(scope) } }
                : [.init(title: String(localized: "Delete Event", bundle: .module)) { onDelete(onlyScope) }]
        )
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            HStack(spacing: BrevSpacing.md) {
                Capsule()
                    .fill(collectionColor)
                    .frame(width: 4)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(event.summary ?? CalendarEventPresentation.untitledTitle())
                        .brevFont(.title)
                        .foregroundStyle(theme.textPrimary.color)
                        .strikethrough(event.status == .cancelled)
                        .accessibilityAddTraits(.isHeader)
                    time
                    if event.status != .confirmed || isPendingSync {
                        HStack(spacing: BrevSpacing.sm) {
                            if let status = CalendarEventPresentation.statusText(for: event.status) {
                                Text(status)
                                    .brevFont(.callout)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(theme.warning.color)
                            }
                            if isPendingSync { PIMPendingSyncBadge() }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let joinURL { joinButton(joinURL) }
        }
    }

    private var time: some View {
        let times = CalendarEventPresentation.detailTimes(
            start: occurrence.map(\.start) ?? event.start, end: occurrence.map(\.end) ?? event.end,
            isAllDay: event.isAllDay, calendar: calendar
        )
        return VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: times.day)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            if let hours = times.hours {
                Text(verbatim: hours)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            occurrence.map { CalendarEventPresentation.detailRangeText(for: $0, calendar: calendar) }
                ?? CalendarEventPresentation.detailRangeText(for: event, calendar: calendar)
        )
    }

    private var joinURL: URL? {
        let link = event.conference == nil ? event.conferenceURL : event.conference?.joinURL
        return link.flatMap { URL(string: $0) }
    }

    private func joinButton(_ url: URL) -> some View {
        BrevButton(
            verbatim: String(localized: "Join Meeting", bundle: .module), systemImage: "video", expands: expandsJoin
        ) { openURL(url) }
            .accessibilityHint(String(localized: "Opens the conference link", bundle: .module))
    }

    private var expandsJoin: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    // MARK: - Facts

    @ViewBuilder
    private var summary: some View {
        if let location = event.location, !location.allSatisfy(\.isWhitespace) {
            PIMDetailRow(String(localized: "Location", bundle: .module), copies: location) {
                PIMDetailLink(text: location, url: PIMDetailText.webURL(location))
            } accessory: {
                PIMMapsButton(place: location)
            }
        }
        if let conference = event.conference { call(conference) }
        if let rule = event.recurrenceRule {
            PIMDetailRow(String(localized: "Repeats", bundle: .module)) {
                Text(CalendarEventPresentation.recurrenceSummary(for: rule, calendar: calendar))
            }
        }
        if !event.reminders.isEmpty {
            PIMDetailRow(String(localized: "Reminders", bundle: .module)) {
                Text(verbatim: event.reminders.map(CalendarEventPresentation.reminderText).formatted(.list(type: .and)))
            }
        }
        if let zone = CalendarEventPresentation.elsewhere(event: event, occurrence: occurrence, calendar: calendar) {
            PIMDetailRow(String(localized: "Time zone", bundle: .module)) { Text(verbatim: zone) }
        }
        PIMDetailOrigin(
            label: String(localized: "Calendar", bundle: .module), collection: collection, source: source,
            color: collectionColor
        )
    }

    /// The call's name, its phone numbers, and what went wrong when it has no link (#13).
    @ViewBuilder
    private func call(_ conference: PIMConference) -> some View {
        PIMDetailRow(String(localized: "Video call", bundle: .module)) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                if let name = conference.name { Text(verbatim: name) }
                switch conference.status {
                case .pending:
                    Text("The video call is being created and appears after the next sync.", bundle: .module)
                        .foregroundStyle(theme.textSecondary.color)
                case .failure:
                    Text("The video call couldn't be created. The event itself is saved.", bundle: .module)
                        .foregroundStyle(theme.danger.color)
                case .success, nil:
                    if conference.name == nil { Text("Ready to join", bundle: .module) }
                }
            }
        }
        ForEach(Array(conference.dialIns.enumerated()), id: \.offset) { _, dialIn in
            PIMDetailRow(String(localized: "Phone", bundle: .module), copies: dialIn.label ?? dialIn.uri) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    PIMDetailLink(text: dialIn.label ?? dialIn.uri, url: URL(string: dialIn.uri))
                    if let pin = dialIn.pin, !pin.isEmpty {
                        Text("PIN \(pin)", bundle: .module)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    // MARK: - People

    /// The organizer first, and once, even when the calendar lists them as a guest too.
    private var people: [PIMEventPerson] {
        guard let organizer = event.organizer else { return event.attendees }
        let guest = event.attendees.first { $0.email.caseInsensitiveCompare(organizer.email) == .orderedSame }
        return [guest ?? organizer] + event.attendees.filter { $0 != guest }
    }

    private var peopleTitle: String {
        people.count == 1
            ? String(localized: "People", bundle: .module)
            : String(localized: "People (\(people.count))", bundle: .module)
    }

    @ViewBuilder
    private var peopleRows: some View {
        let people = people
        let short = !showsEveryone && people.count > Self.peopleShownFirst + 1
        ForEach(Array((short ? people.prefix(Self.peopleShownFirst) : people[...]).enumerated()), id: \.offset) { _, person in
            personRow(person)
        }
        if short {
            Button { showsEveryone = true } label: {
                Text("Show All \(people.count)", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.semanticAccent.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func personRow(_ person: PIMEventPerson) -> some View {
        let organizes = event.organizer.map { $0.email.caseInsensitiveCompare(person.email) == .orderedSame } ?? false
        let name = person.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let details = [name.isEmpty ? nil : person.email, organizes ? String(localized: "Organizer", bundle: .module) : nil]
            .compactMap { $0 }
        return HStack(spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: name.isEmpty ? person.email : name)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                if !details.isEmpty {
                    Text(verbatim: details.joined(separator: " · "))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !organizes || person.rsvp == .declined || person.rsvp == .tentative { answer(person.rsvp) }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if let url = PIMDetailText.mailURL(person.email) {
                Button { openURL(url) } label: {
                    Label(String(localized: "New Message", bundle: .module), systemImage: "envelope")
                }
            }
            Button { TextClipboard.copy(person.email) } label: {
                Label(String(localized: "Copy Address", bundle: .module), systemImage: "doc.on.doc")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func answer(_ rsvp: PIMEventPerson.RSVP) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            Group {
                switch rsvp {
                case .accepted: Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success.color)
                case .declined: Image(systemName: "xmark.circle.fill").foregroundStyle(theme.danger.color)
                case .tentative: Image(systemName: "questionmark.circle.fill").foregroundStyle(theme.warning.color)
                case .needsAction, .delegated, .unknown: EmptyView()
                }
            }
            .accessibilityHidden(true)
            Text(CalendarEventPresentation.rsvpText(for: rsvp))
                .foregroundStyle(theme.textSecondary.color)
        }
        .brevFont(.callout)
        .fixedSize()
    }

    // MARK: - Files

    /// Drive link attachments (#14). Pressing one opens it.
    private var attachmentRows: some View {
        ForEach(Array(event.attachments.enumerated()), id: \.offset) { _, attachment in
            if let url = URL(string: attachment.url) {
                HStack(spacing: BrevSpacing.md) {
                    Button { openURL(url) } label: {
                        HStack(spacing: BrevSpacing.sm) {
                            Image(systemName: "doc")
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityHidden(true)
                            Text(attachment.title ?? attachment.url)
                                .brevFont(.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let onSaveAttachment, eligibleSaveAttachments?.contains(attachment) ?? true,
                       GoogleDriveEventSaveModel.fileID(in: attachment.url) != nil {
                        Button { onSaveAttachment(attachment) } label: {
                            Image(systemName: "square.and.arrow.down")
                                .foregroundStyle(theme.semanticAccent.color)
                            #if os(iOS)
                                .frame(width: 44, height: 44)
                            #endif
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Save to Google Drive", bundle: .module))
                        .accessibilityLabel(String(localized: "Save to Google Drive", bundle: .module))
                    }
                }
            }
        }
    }

    private var collectionColor: Color {
        collection?.colorHex.map { BrevColor($0).color } ?? theme.info.color
    }
}
