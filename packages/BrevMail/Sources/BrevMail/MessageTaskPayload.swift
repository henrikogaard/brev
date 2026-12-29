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
import BrevCalendar
import Foundation
#if canImport(EventKit)
@preconcurrency import EventKit
#endif

/// Where a Create Task draft lands (#12): Apple Reminders, the system
/// share sheet, or a writable PIM task list (Google Tasks or a
/// CalDAV VTODO collection).
struct MessageTaskTarget: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
        case appleReminders
        case systemShare
        /// The target task list's collection ID on a PIM tasks source.
        case providerTaskList(PIMCollection.ID)
    }

    let kind: Kind
    /// Display name for the picker row.
    let title: String

    var id: String {
        switch kind {
        case .appleReminders: "appleReminders"
        case .systemShare: "systemShare"
        case .providerTaskList(let id): "pim:\(id)"
        }
    }

    static let appleReminders = MessageTaskTarget(
        kind: .appleReminders,
        title: String(localized: "Reminders", bundle: .module)
    )
    static let systemShare = MessageTaskTarget(
        kind: .systemShare,
        title: String(localized: "Another app…", bundle: .module)
    )

    /// The built-in targets plus one entry per writable task list the
    /// editing model resolved — the sheet's picker options.
    static func all(
        providerTargets: [TaskWriteTarget]
    ) -> [MessageTaskTarget] {
        [appleReminders, systemShare]
            + providerTargets.map {
                MessageTaskTarget(
                    kind: .providerTaskList($0.collection.id),
                    title: $0.title
                )
            }
    }
}

struct MessageTaskDraft: Equatable, Sendable {
    var title: String
    /// What the person writes. What the message adds is in `source`.
    var notes = ""
    var dueDate: Date?
    /// Whether the hour of `dueDate` counts, or only its day.
    var dueHasTime = false
    let source: MessageHandoffSource
    var target: MessageTaskTarget

    var isCreateEnabled: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The notes as they are saved: the person's own text, then the message with
    /// the start of its text.
    var savedNotes: String {
        source.savedNotes(after: notes, title: title, includesPreview: true)
    }
}

/// The message a task or meeting is made from. The form shows it as one row,
/// and the saved notes get it as text.
struct MessageHandoffSource: Equatable, Sendable {
    /// Name and address, or the address alone.
    let sender: String
    let subject: String
    /// The start of the message's text.
    let preview: String
    let date: Date
    /// Opens the message in Brev.
    let link: URL

    init(header: MessageHeader, link: URL) {
        let name = header.from.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        sender = name.isEmpty ? header.from.email : "\(name) <\(header.from.email)>"
        subject = header.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        preview = header.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        date = header.date
        self.link = link
    }

    /// Date and time as people write them, in their own language and time zone.
    static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// The person's notes with the message after them. The subject is left out
    /// while the title still says the same.
    /// - Parameters:
    ///   - notes: What the person wrote.
    ///   - title: The title of the task or meeting.
    ///   - extraLines: More about the message, for example who takes part.
    ///   - includesPreview: Adds the start of the message's text.
    func savedNotes(
        after notes: String, title: String, extraLines: [String] = [], includesPreview: Bool = false
    ) -> String {
        let own = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let repeatsTitle = subject == title.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = [String(localized: "From: \(sender)", bundle: .module)]
        if !subject.isEmpty, !repeatsTitle {
            lines.append(String(localized: "Subject: \(subject)", bundle: .module))
        }
        lines.append(String(localized: "Received: \(Self.dateText(date))", bundle: .module))
        lines += extraLines
        let opens = String(localized: "Open in Brev: \(link.absoluteString)", bundle: .module)
        var parts = own.isEmpty ? [] : [own]
        if includesPreview, !preview.isEmpty {
            parts += [lines.joined(separator: "\n"), preview, opens]
        } else {
            parts.append((lines + [opens]).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

struct MessageTaskCreationResult: Equatable, Sendable {
    let message: String
}

protocol MessageTaskCreating {
    func createTask(from draft: MessageTaskDraft) async throws -> MessageTaskCreationResult
}

enum MessageTaskCreationError: LocalizedError, Equatable {
    case remindersUnavailable
    case remindersAccessDenied
    case unsupportedTarget
    case providerWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .remindersUnavailable:
            String(localized: "Apple Reminders is unavailable.", bundle: .module)
        case .remindersAccessDenied:
            String(localized: "Brev isn't allowed to create reminders.", bundle: .module)
        case .unsupportedTarget:
            String(localized: "Brev can't save tasks there.", bundle: .module)
        case .providerWriteFailed(let message):
            message
        }
    }
}

enum MessageTaskDeepLinkBuilder {
    static func url(
        for header: MessageHeader,
        accountID: String,
        sourceID: MailSourceID? = nil
    ) -> URL? {
        guard sourceID == nil || sourceID?.accountID == accountID else { return nil }
        var components = URLComponents()
        components.scheme = "brev"
        components.host = "message"
        components.queryItems = [
            URLQueryItem(name: "accountID", value: accountID),
            URLQueryItem(name: "folderID", value: header.folderID),
            URLQueryItem(name: "messageID", value: header.id)
        ]
        if let sourceID {
            components.queryItems?.append(URLQueryItem(name: "sourceAccountID", value: sourceID.accountID))
            components.queryItems?.append(URLQueryItem(name: "sourceMailboxID", value: sourceID.mailboxID))
        }
        return components.url
    }
}

enum MessageTaskDraftBuilder {
    static func draft(
        for header: MessageHeader,
        accountID: String,
        dueDate: Date? = nil,
        target: MessageTaskTarget = .appleReminders
    ) -> MessageTaskDraft? {
        guard let deepLink = MessageTaskDeepLinkBuilder.url(
            for: header,
            accountID: accountID
        ) else {
            return nil
        }
        return MessageTaskDraft(
            title: title(for: header),
            dueDate: dueDate,
            source: MessageHandoffSource(header: header, link: deepLink),
            target: target
        )
    }

    private static func title(for header: MessageHeader) -> String {
        let subject = header.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subject.isEmpty {
            return subject
        }
        return String(localized: "Email from \(header.from.displayName)", bundle: .module)
    }
}

enum MessageTaskSharePayload {
    static func text(for draft: MessageTaskDraft) -> String {
        var parts = [draft.title, draft.savedNotes]
        if let dueDate = draft.dueDate {
            parts.append(String(
                format: String(localized: "messageHandoff.due", bundle: .module),
                draft.dueHasTime
                    ? MessageHandoffSource.dateText(dueDate)
                    : dueDate.formatted(date: .abbreviated, time: .omitted)
            ))
        }
        return parts.joined(separator: "\n\n")
    }
}

#if canImport(EventKit)
final class AppleReminderTaskCreator: MessageTaskCreating {
    private let eventStore: EKEventStore
    private let calendar: Calendar

    init(
        eventStore: EKEventStore = EKEventStore(),
        calendar: Calendar = .current
    ) {
        self.eventStore = eventStore
        self.calendar = calendar
    }

    func createTask(from draft: MessageTaskDraft) async throws -> MessageTaskCreationResult {
        guard draft.target.kind == .appleReminders else {
            throw MessageTaskCreationError.unsupportedTarget
        }
        let granted = try await eventStore.requestFullAccessToReminders()
        guard granted else {
            throw MessageTaskCreationError.remindersAccessDenied
        }
        guard let defaultCalendar = eventStore.defaultCalendarForNewReminders() else {
            throw MessageTaskCreationError.remindersUnavailable
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = defaultCalendar
        reminder.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        reminder.notes = draft.savedNotes
        if let dueDate = draft.dueDate {
            // Without a time, Reminders shows the task on the day and reminds at the hour chosen there.
            reminder.dueDateComponents = calendar.dateComponents(
                draft.dueHasTime
                    ? [.calendar, .timeZone, .year, .month, .day, .hour, .minute]
                    : [.calendar, .year, .month, .day],
                from: dueDate
            )
            if draft.dueHasTime { reminder.addAlarm(EKAlarm(absoluteDate: dueDate)) }
        }
        try eventStore.save(reminder, commit: true)
        return MessageTaskCreationResult(message: String(localized: "Task created in Reminders.", bundle: .module))
    }
}
#else
struct AppleReminderTaskCreator: MessageTaskCreating {
    func createTask(from draft: MessageTaskDraft) async throws -> MessageTaskCreationResult {
        throw MessageTaskCreationError.remindersUnavailable
    }
}
#endif

/// Creates a task in a writable PIM task list (Google Tasks or a
/// CalDAV VTODO collection) from a Create Task draft (#12).
///
/// Resolves the draft's target list through the editing model at call
/// time so a stale or freshly-enabled list never writes to the wrong
/// place. The message's brev:// deep link rides in the task's links so
/// the provider record keeps a path back to the mail.
struct PIMTaskMessageCreator: MessageTaskCreating {
    let editing: TasksEditingModel

    func createTask(from draft: MessageTaskDraft) async throws -> MessageTaskCreationResult {
        guard case .providerTaskList(let collectionID) = draft.target.kind
        else {
            throw MessageTaskCreationError.unsupportedTarget
        }
        await editing.load()
        guard let target = await editing.target(for: collectionID) else {
            throw MessageTaskCreationError.unsupportedTarget
        }
        var taskDraft = TaskDraft()
        taskDraft.title = draft.title
        taskDraft.notes = draft.savedNotes
        taskDraft.setDue(draft.dueDate, hasTime: draft.dueHasTime && target.keepsDueTime)
        taskDraft.targetID = target.id
        taskDraft.links = [draft.source.link.absoluteString]
        do {
            _ = try await editing.create(taskDraft)
            return MessageTaskCreationResult(
                message: String(
                    localized: "Task created in \(target.collection.displayName).",
                    bundle: .module
                )
            )
        } catch {
            throw MessageTaskCreationError.providerWriteFailed(
                error.localizedDescription
            )
        }
    }
}
