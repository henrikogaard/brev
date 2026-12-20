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

/// Grounded, cache-only preparation brief for an upcoming calendar event (Slice 7).
public struct MeetingPrepBrief: Identifiable, Equatable, Sendable {
    public var id: String { event.id }
    public let event: PIMEventOccurrence
    public let attendeeEmails: [String]
    public let relatedMessages: [MessageHeader]
    public let openTasks: [PIMTask]
    public let conflictSummary: String?
    /// Number of busy recurring calendar series in the prep window that could not be projected.
    public let incompleteRecurrenceSeriesCount: Int
    /// Number of local calendar sources that failed to load in the prep window.
    public let unreadableCalendarSourceCount: Int
    public let oneLineSummary: String

    /// True when all local calendar sources were readable and all busy recurring series in the
    /// prep window were projected for conflict detection.
    public var isConflictCoverageComplete: Bool {
        incompleteRecurrenceSeriesCount == 0 && unreadableCalendarSourceCount == 0
    }

    /// Creates a meeting preparation brief.
    public init(
        event: PIMEventOccurrence,
        attendeeEmails: [String],
        relatedMessages: [MessageHeader],
        openTasks: [PIMTask],
        conflictSummary: String?,
        incompleteRecurrenceSeriesCount: Int = 0,
        unreadableCalendarSourceCount: Int = 0,
        oneLineSummary: String
    ) {
        self.event = event
        self.attendeeEmails = attendeeEmails
        self.relatedMessages = relatedMessages
        self.openTasks = openTasks
        self.conflictSummary = conflictSummary
        self.incompleteRecurrenceSeriesCount = max(0, incompleteRecurrenceSeriesCount)
        self.unreadableCalendarSourceCount = max(0, unreadableCalendarSourceCount)
        self.oneLineSummary = oneLineSummary
    }
}

/// Report-level result of preparing meeting briefs across a window together with recurrence
/// and local calendar source coverage completeness (Slice 7).
public struct MeetingPrepBriefReport: Equatable, Sendable {
    public let briefs: [MeetingPrepBrief]
    /// Number of busy recurring calendar series in the prep window that could not be projected.
    public let incompleteRecurrenceSeriesCount: Int
    /// Number of local calendar sources that failed to load in the prep window.
    public let unreadableCalendarSourceCount: Int

    /// True when every local calendar source was readable and every busy recurring series
    /// in the prep window was projected.
    public var isCoverageComplete: Bool {
        incompleteRecurrenceSeriesCount == 0 && unreadableCalendarSourceCount == 0
    }

    /// Human-readable warning explaining why meeting-prep coverage is incomplete, or `nil` when complete.
    public var coverageWarning: String? {
        guard let reason = MailboxToolRuntime.calendarIncompleteCoverageReason(
            incompleteRecurrenceSeriesCount: incompleteRecurrenceSeriesCount,
            unreadableCalendarSourceCount: unreadableCalendarSourceCount
        ) else {
            return nil
        }
        return "Meeting prep coverage is incomplete because \(reason)."
    }

    /// Creates a meeting preparation report with coverage completeness metadata.
    public init(
        briefs: [MeetingPrepBrief],
        incompleteRecurrenceSeriesCount: Int = 0,
        unreadableCalendarSourceCount: Int = 0
    ) {
        self.briefs = briefs
        self.incompleteRecurrenceSeriesCount = max(0, incompleteRecurrenceSeriesCount)
        self.unreadableCalendarSourceCount = max(0, unreadableCalendarSourceCount)
    }
}

/// Pure, zero-network builder assembling meeting preparation briefs from already-cached
/// calendar events, mail headers, conflict reports, and open tasks.
public enum MeetingPrepBriefBuilder {
    public static let maxRelatedMessages = 5
    public static let maxOpenTasks = 4

    /// Builds a prep brief for `occurrence` using only locally cached mail and tasks.
    public static func build(
        for occurrence: PIMEventOccurrence,
        cachedHeaders: [MessageHeader],
        excludedFolderIDs: Set<Folder.ID> = [],
        tasks: [PIMTask] = [],
        conflicts: [CalendarConflict] = [],
        userEmails: Set<String> = [],
        incompleteRecurrenceSeriesCount: Int = 0,
        unreadableCalendarSourceCount: Int = 0
    ) -> MeetingPrepBrief {
        let normalizedUserEmails = Set(userEmails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var attendeeSet: Set<String> = []
        if let organizer = occurrence.event.organizer?.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !organizer.isEmpty, !normalizedUserEmails.contains(organizer) {
            attendeeSet.insert(organizer)
        }
        for attendee in occurrence.event.attendees {
            let email = attendee.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !email.isEmpty, !normalizedUserEmails.contains(email) {
                attendeeSet.insert(email)
            }
        }
        let sortedAttendees = attendeeSet.sorted()
        let titleKeywords = meaningfulKeywords(from: occurrence.event.summary ?? "")

        // Rank cached non-Trash/non-Spam messages by attendee match first, then title keyword match.
        let scoredMessages: [(score: Int, header: MessageHeader)] = cachedHeaders.compactMap { header -> (Int, MessageHeader)? in
            guard !excludedFolderIDs.contains(header.folderID) else { return nil }
            let fromEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let recipientEmails = (header.to + header.cc).map {
                $0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let participants = Set([fromEmail] + recipientEmails)

            var score = 0
            if !attendeeSet.isEmpty, !attendeeSet.isDisjoint(with: participants) {
                score += 10
            }
            if !titleKeywords.isEmpty {
                let haystack = "\(header.subject) \(header.snippet)".lowercased()
                let hits = titleKeywords.filter { haystack.contains($0) }.count
                if hits >= min(2, titleKeywords.count) {
                    score += hits * 3
                }
            }
            guard score > 0 else { return nil }
            return (score, header)
        }
        let relatedMessages = scoredMessages
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.header.date > rhs.header.date
            }
            .prefix(maxRelatedMessages)
            .map(\.header)

        let openTasks: [PIMTask] = tasks
            .filter { task in
                guard !task.isCompleted else { return false }
                let taskText = "\(task.title ?? "") \(task.notes ?? "")".lowercased()
                guard !taskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                if !titleKeywords.isEmpty, titleKeywords.contains(where: { taskText.contains($0) }) {
                    return true
                }
                for email in sortedAttendees {
                    let localPart = email.split(separator: "@").first.map(String.init) ?? email
                    if localPart.count >= 3, taskText.contains(localPart) {
                        return true
                    }
                }
                return false
            }
            .prefix(maxOpenTasks)
            .map { $0 }

        let matchingConflict = conflicts.first {
            $0.primary.id == occurrence.id || $0.secondary.id == occurrence.id
        }
        let conflictSummary: String? = matchingConflict.map { conflict in
            let other = conflict.primary.id == occurrence.id ? conflict.secondary : conflict.primary
            let otherTitle = other.event.summary ?? ""
            switch conflict.kind {
            case .duplicateBooking:
                return "Possible duplicate booking with '\(otherTitle)'."
            case .overlap:
                return "Overlaps with '\(otherTitle)'."
            }
        }

        let clampedIncompleteCount = max(0, incompleteRecurrenceSeriesCount)
        let clampedUnreadableCount = max(0, unreadableCalendarSourceCount)
        let coverageWarning: String? = MailboxToolRuntime.calendarIncompleteCoverageReason(
            incompleteRecurrenceSeriesCount: clampedIncompleteCount,
            unreadableCalendarSourceCount: clampedUnreadableCount
        ).map { "Conflict check incomplete (\($0))." }

        var summaryBits: [String] = []
        if !relatedMessages.isEmpty {
            summaryBits.append("\(relatedMessages.count) recent thread\(relatedMessages.count == 1 ? "" : "s")")
        }
        if !openTasks.isEmpty {
            summaryBits.append("\(openTasks.count) open task\(openTasks.count == 1 ? "" : "s")")
        }
        if let conflictSummary {
            summaryBits.append(conflictSummary)
        }
        if let coverageWarning {
            summaryBits.append(coverageWarning)
        }
        let oneLineSummary = summaryBits.isEmpty
            ? "No linked cached threads or conflicts."
            : summaryBits.joined(separator: " · ")

        return MeetingPrepBrief(
            event: occurrence,
            attendeeEmails: sortedAttendees,
            relatedMessages: relatedMessages,
            openTasks: openTasks,
            conflictSummary: conflictSummary,
            incompleteRecurrenceSeriesCount: clampedIncompleteCount,
            unreadableCalendarSourceCount: clampedUnreadableCount,
            oneLineSummary: oneLineSummary
        )
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "meeting", "sync", "call", "chat",
        "weekly", "daily", "monthly", "standup", "review", "update", "møte", "med", "fra", "til", "om",
    ]

    private static func meaningfulKeywords(from title: String) -> [String] {
        title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }
}
