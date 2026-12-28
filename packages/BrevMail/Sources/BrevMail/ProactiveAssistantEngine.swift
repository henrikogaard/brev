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

import BrevAI
import BrevBackend
import BrevCalendar
import BrevDesign
import BrevSettings
import Foundation

/// High-signal alert kind surfaced proactively from already-cached local Inbox mail.
public enum ProactiveAlertKind: String, Equatable, Hashable, Sendable {
    case billingFailure
    case opsFailure
    case securityAlert

    /// SF Symbol name representing this alert category.
    public var systemImage: String {
        switch self {
        case .billingFailure:
            return "creditcard.trianglebadge.exclamationmark"
        case .opsFailure:
            return "exclamationmark.triangle"
        case .securityAlert:
            return "shield.lefthalf.filled"
        }
    }

    /// Short localized label describing why this message needs attention.
    public var reasonLabel: String {
        switch self {
        case .billingFailure:
            return String(localized: "Payment issue", bundle: .module)
        case .opsFailure:
            return String(localized: "System alert", bundle: .module)
        case .securityAlert:
            return String(localized: "Security notice", bundle: .module)
        }
    }
}

/// Relative urgency for proactive inbox alerts.
public enum ProactiveAlertSeverity: Int, Comparable, Equatable, Hashable, Sendable {
    case medium = 0
    case high = 1

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// One unresolved actionable alert detected locally from cached Inbox headers.
public struct ProactiveAlertItem: Identifiable, Equatable, Sendable {
    public let sourceID: MailSourceID
    public let header: MessageHeader
    public let kind: ProactiveAlertKind
    public let severity: ProactiveAlertSeverity
    public let reasonLabel: String

    /// Stable message identity across accounts and mailboxes.
    public var id: SourceMessageID {
        SourceMessageID(sourceID: sourceID, messageID: header.id)
    }

    /// Creates a proactive alert item for a locally cached message.
    public init(
        sourceID: MailSourceID,
        header: MessageHeader,
        kind: ProactiveAlertKind,
        severity: ProactiveAlertSeverity,
        reasonLabel: String? = nil
    ) {
        self.sourceID = sourceID
        self.header = header
        self.kind = kind
        self.severity = severity
        self.reasonLabel = reasonLabel ?? kind.reasonLabel
    }
}

/// One projected calendar occurrence displayed in Today's schedule overview.
public struct ProactiveScheduleItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let eventID: PIMEvent.ID
    public let calendarName: String
    public let title: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let location: String?
    public let hasConflict: Bool
    var meeting: MeetingShortcut?

    /// Creates a schedule item for Today's briefing.
    public init(
        id: String,
        eventID: PIMEvent.ID,
        calendarName: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool,
        location: String?,
        hasConflict: Bool
    ) {
        self.id = id
        self.eventID = eventID
        self.calendarName = calendarName
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
        self.hasConflict = hasConflict
    }
}

/// One locally cached open task due today or overdue.
public struct ProactiveTaskItem: Identifiable, Equatable, Sendable {
    public let id: PIMTask.ID
    public let title: String
    public let listName: String
    public let due: Date?
    public let dueIsDateOnly: Bool
    public let isOverdue: Bool

    /// Creates a task item for Today's briefing.
    public init(
        id: PIMTask.ID,
        title: String,
        listName: String,
        due: Date?,
        dueIsDateOnly: Bool = false,
        isOverdue: Bool
    ) {
        self.id = id
        self.title = title
        self.listName = listName
        self.due = due
        self.dueIsDateOnly = dueIsDateOnly
        self.isOverdue = isOverdue
    }
}

/// One cached incoming iCalendar invitation paired with its owning mailbox message.
public struct ProactiveIncomingInvite: Equatable, Sendable {
    public let sourceID: MailSourceID
    public let header: MessageHeader
    public let parsedEvent: ICSParser.ParsedEvent

    /// Creates a cached incoming invite input for conflict analysis.
    public init(sourceID: MailSourceID, header: MessageHeader, parsedEvent: ICSParser.ParsedEvent) {
        self.sourceID = sourceID
        self.header = header
        self.parsedEvent = parsedEvent
    }
}

/// One detected collision between an incoming email invite and an existing busy calendar occurrence.
public struct ProactiveInviteCollisionItem: Identifiable, Equatable, Sendable {
    public var id: String { "\(sourceID.accountID)|\(sourceID.mailboxID)|\(header.id)|\(collision.id)" }
    public let sourceID: MailSourceID
    public let header: MessageHeader
    public let inviteTitle: String
    public let collision: CalendarInviteCollision

    /// Creates an invite collision item for Today and Assistant briefings.
    public init(
        sourceID: MailSourceID,
        header: MessageHeader,
        inviteTitle: String,
        collision: CalendarInviteCollision
    ) {
        self.sourceID = sourceID
        self.header = header
        self.inviteTitle = inviteTitle
        self.collision = collision
    }
}

/// Deterministic local schedule, conflict, duplicate-booking, invite-collision, and due-task summary for Today.
public struct ProactiveScheduleBriefing: Equatable, Sendable {
    public let todayEvents: [ProactiveScheduleItem]
    public let conflicts: [CalendarConflict]
    public let inviteCollisions: [ProactiveInviteCollisionItem]
    public let dueTasks: [ProactiveTaskItem]

    /// Empty schedule briefing when no local calendars/tasks have items for today.
    public static let empty = Self(todayEvents: [], conflicts: [], inviteCollisions: [], dueTasks: [])

    /// Creates a schedule briefing snapshot.
    public init(
        todayEvents: [ProactiveScheduleItem],
        conflicts: [CalendarConflict],
        inviteCollisions: [ProactiveInviteCollisionItem] = [],
        dueTasks: [ProactiveTaskItem]
    ) {
        self.todayEvents = todayEvents
        self.conflicts = conflicts
        self.inviteCollisions = inviteCollisions
        self.dueTasks = dueTasks
    }

    /// True when there are no events, conflicts, invite collisions, or due tasks to display.
    public var isEmpty: Bool {
        todayEvents.isEmpty && conflicts.isEmpty && inviteCollisions.isEmpty && dueTasks.isEmpty
    }

    /// Count of hard overlapping meeting conflicts.
    public var overlapCount: Int {
        conflicts.filter { $0.kind == .overlap }.count
    }

    /// Count of cross-calendar duplicate bookings.
    public var duplicateBookingCount: Int {
        conflicts.filter { $0.kind == .duplicateBooking }.count
    }
}

/// Ephemeral inbox noise bucket eligible for user-confirmed reversible Quick Sweep.
public enum QuickSweepCategory: String, Equatable, Hashable, Sendable {
    case expiredSignIn
    case resolvedAlerts
    case unreadPromotions

    /// Localized title for this Quick Sweep bucket.
    public var title: String {
        switch self {
        case .expiredSignIn:
            return String(localized: "Expired sign-in codes", bundle: .module)
        case .resolvedAlerts:
            return String(localized: "Resolved system alerts", bundle: .module)
        case .unreadPromotions:
            return String(localized: "Unread promotions", bundle: .module)
        }
    }
}

/// Reference to one locally cached message staged for optional Quick Sweep cleanup.
public struct QuickSweepMessageRef: Identifiable, Equatable, Hashable, Sendable {
    public let sourceID: MailSourceID
    public let header: MessageHeader
    public let category: QuickSweepCategory

    /// Stable identity across accounts and mailboxes.
    public var id: SourceMessageID {
        SourceMessageID(sourceID: sourceID, messageID: header.id)
    }

    /// Creates a Quick Sweep message reference.
    public init(sourceID: MailSourceID, header: MessageHeader, category: QuickSweepCategory) {
        self.sourceID = sourceID
        self.header = header
        self.category = category
    }
}

/// Reversible Quick Sweep action selected by the user from the inline review sheet.
public enum QuickSweepDisposition: String, Equatable, Sendable {
    case archive
    case moveToTrash
}

/// User-confirmed Quick Sweep request handed to the mailbox mutation queue.
public struct QuickSweepAction: Equatable, Sendable {
    public let disposition: QuickSweepDisposition
    public let items: [QuickSweepMessageRef]

    /// Creates a confirmed Quick Sweep action.
    public init(disposition: QuickSweepDisposition, items: [QuickSweepMessageRef]) {
        self.disposition = disposition
        self.items = items
    }
}

/// Aggregated ephemeral inbox noise detected locally with zero network calls.
public struct QuickSweepSummary: Equatable, Sendable {
    public let expiredSignInItems: [QuickSweepMessageRef]
    public let resolvedAlertItems: [QuickSweepMessageRef]
    public let unreadPromotionItems: [QuickSweepMessageRef]

    /// Empty Quick Sweep summary.
    public static let empty = Self(expiredSignInItems: [], resolvedAlertItems: [], unreadPromotionItems: [])

    /// Creates a Quick Sweep summary across the three ephemeral categories.
    public init(
        expiredSignInItems: [QuickSweepMessageRef],
        resolvedAlertItems: [QuickSweepMessageRef],
        unreadPromotionItems: [QuickSweepMessageRef]
    ) {
        self.expiredSignInItems = expiredSignInItems
        self.resolvedAlertItems = resolvedAlertItems
        self.unreadPromotionItems = unreadPromotionItems
    }

    /// Deduplicated list of all eligible items across Quick Sweep buckets.
    public var allItems: [QuickSweepMessageRef] {
        var seen = Set<SourceMessageID>()
        var result: [QuickSweepMessageRef] = []
        for item in expiredSignInItems + resolvedAlertItems + unreadPromotionItems where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    /// Total unique messages eligible for Quick Sweep.
    public var totalCount: Int { allItems.count }

    /// True when no ephemeral items are available to sweep.
    public var isEmpty: Bool { totalCount == 0 }

    /// Compact human-readable pill label summarizing detected ephemeral items.
    public func compactSummaryLine() -> String? {
        var parts: [String] = []
        if !expiredSignInItems.isEmpty {
            parts.append(String(
                localized: "\(expiredSignInItems.count) expired sign-in codes",
                bundle: .module
            ))
        }
        if !resolvedAlertItems.isEmpty {
            parts.append(String(
                localized: "\(resolvedAlertItems.count) resolved alerts",
                bundle: .module
            ))
        }
        if !unreadPromotionItems.isEmpty {
            parts.append(String(
                localized: "\(unreadPromotionItems.count) unread promotions",
                bundle: .module
            ))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }
}

/// Highlighted persistent user-memory fact surfaced quietly on Today / Assistant.
public struct ProactiveMemoryContextItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let category: AgentMemoryCategory
    public let fact: String

    /// Creates a memory highlight item.
    public init(id: UUID, category: AgentMemoryCategory, fact: String) {
        self.id = id
        self.category = category
        self.fact = fact
    }
}

/// Unified deterministic proactive briefing powering both Today and Assistant surfaces.
public struct TodayProactiveBriefing: Equatable, Sendable {
    public let schedule: ProactiveScheduleBriefing
    public let alerts: [ProactiveAlertItem]
    public let quickSweep: QuickSweepSummary
    public let memoryContext: [ProactiveMemoryContextItem]
    public let generatedAt: Date

    /// Empty briefing carrying zero items.
    public static let empty = Self(
        schedule: .empty,
        alerts: [],
        quickSweep: .empty,
        memoryContext: [],
        generatedAt: .distantPast
    )

    /// Creates a unified proactive briefing snapshot.
    public init(
        schedule: ProactiveScheduleBriefing,
        alerts: [ProactiveAlertItem],
        quickSweep: QuickSweepSummary,
        memoryContext: [ProactiveMemoryContextItem],
        generatedAt: Date
    ) {
        self.schedule = schedule
        self.alerts = alerts
        self.quickSweep = quickSweep
        self.memoryContext = memoryContext
        self.generatedAt = generatedAt
    }

    /// True when no schedule, alerts, quick-sweep items, or memory highlights exist.
    public var isEmpty: Bool {
        schedule.isEmpty && alerts.isEmpty && quickSweep.isEmpty && memoryContext.isEmpty
    }

    /// Compact OTP-redacted factual summary used as bounded input for optional zero-network on-device Daily Briefs.
    public func deterministicFactSummary(
        waitingOnYouCount: Int,
        youreWaitingOnCount: Int
    ) -> String {
        var lines: [String] = []
        lines.append("People waiting on user: \(waitingOnYouCount)")
        lines.append("Threads user is waiting on: \(youreWaitingOnCount)")
        if !schedule.todayEvents.isEmpty {
            lines.append("Meetings today: \(schedule.todayEvents.count)")
        }
        if schedule.overlapCount > 0 {
            lines.append("Calendar overlaps today: \(schedule.overlapCount)")
        }
        if schedule.duplicateBookingCount > 0 {
            lines.append("Duplicate calendar bookings today: \(schedule.duplicateBookingCount)")
        }
        if !schedule.dueTasks.isEmpty {
            lines.append("Open due/overdue tasks: \(schedule.dueTasks.count)")
        }
        for alert in alerts.prefix(4) {
            let safeSubject = ProactiveTriageRedactor.redactSignInCodes(
                MailboxToolRuntime.redactSignInCodes(alert.header.subject)
            )
            let sender = alert.header.from.name ?? alert.header.from.email
            lines.append("Alert [\(alert.kind.rawValue)] from \(sender): \(safeSubject)")
        }
        if let sweep = quickSweep.compactSummaryLine() {
            lines.append("Quick sweep available: \(sweep)")
        }
        for memory in memoryContext.prefix(2) {
            lines.append("User focus: \(memory.fact)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Pure, deterministic, zero-network proactive intelligence engine operating strictly on local caches.
public enum ProactiveAssistantEngine {
    /// Sign-in / OTP emails older than 15 minutes are considered expired for Quick Sweep.
    public static let expiredSignInMinimumAge: TimeInterval = 15 * 60
    /// Lookback window for proactive Inbox alert scanning.
    public static let alertScanWindow: TimeInterval = 14 * 24 * 3600
    /// Maximum number of unresolved alerts surfaced on Today.
    public static let maxAlerts = 6
    /// Maximum number of due tasks surfaced on Today.
    public static let maxDueTasks = 4
    /// Maximum number of highlighted active memory pills surfaced on Today.
    public static let maxMemoryContextItems = 2
    /// Maximum cached calendar attachment size parsed during zero-network invite scans.
    public static let maxCachedInviteAttachmentBytes = 512 * 1024

    /// Extracts an incoming iCalendar invite strictly from a cached message body or its cached
    /// `text/calendar` / `.ics` attachments without performing any network request.
    public static func extractCachedIncomingInvite(
        header: MessageHeader,
        body: MessageBody,
        sourceID: MailSourceID,
        cachedAttachmentData: @Sendable (Attachment) async -> Data?
    ) async -> ProactiveIncomingInvite? {
        let inlineCandidates = [body.plainText, body.html].compactMap { $0 }
        for candidate in inlineCandidates where candidate.contains("BEGIN:VCALENDAR") {
            if let parsed = ICSParser.parseFirstEvent(from: candidate) {
                return ProactiveIncomingInvite(sourceID: sourceID, header: header, parsedEvent: parsed)
            }
        }
        for attachment in body.attachments where isCalendarInviteAttachment(attachment) {
            guard attachment.sizeBytes <= maxCachedInviteAttachmentBytes else { continue }
            guard let data = await cachedAttachmentData(attachment),
                  data.count <= maxCachedInviteAttachmentBytes,
                  let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  raw.contains("BEGIN:VCALENDAR"),
                  let parsed = ICSParser.parseFirstEvent(from: raw)
            else { continue }
            return ProactiveIncomingInvite(sourceID: sourceID, header: header, parsedEvent: parsed)
        }
        return nil
    }

    private static func isCalendarInviteAttachment(_ attachment: Attachment) -> Bool {
        let mime = attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mime.hasPrefix("text/calendar") || mime == "application/ics" {
            return true
        }
        return attachment.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(".ics")
    }

    /// Builds a complete deterministic `TodayProactiveBriefing` from cached local mail, calendar, tasks, and memory.
    public static func buildBriefing(
        inbox: [(MailSourceID, [MessageHeader])],
        calendarSnapshot: MailboxToolCalendarSnapshot,
        memoryEntries: [AgentMemoryEntry],
        vipSenders: Set<String>,
        myAddresses: Set<String>,
        now: Date,
        calendar: Calendar = .current,
        incomingInvites: [ProactiveIncomingInvite] = [],
        classify: (MessageHeader, MailSourceID) -> InboxCategory
    ) -> TodayProactiveBriefing {
        let schedule = buildScheduleBriefing(
            calendarSnapshot: calendarSnapshot,
            incomingInvites: incomingInvites,
            now: now,
            calendar: calendar
        )
        let (alerts, quickSweep) = analyzeInbox(
            inbox: inbox,
            vipSenders: Set(vipSenders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }),
            myAddresses: Set(myAddresses.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }),
            memoryEntries: memoryEntries,
            now: now,
            classify: classify
        )
        let memoryContext = selectMemoryHighlights(from: memoryEntries, now: now)
        return TodayProactiveBriefing(
            schedule: schedule,
            alerts: alerts,
            quickSweep: quickSweep,
            memoryContext: memoryContext,
            generatedAt: now
        )
    }

    /// Prioritizes VIP senders and `AgentMemoryCategory.keyPeople` entries ahead of ordinary `Waiting on you` rows.
    static func prioritizedWaitingRows(
        _ rows: [TodayDigest.Row],
        vipSenders: Set<String>,
        memoryEntries: [AgentMemoryEntry]
    ) -> [TodayDigest.Row] {
        guard !rows.isEmpty else { return [] }
        let normalizedVIPs = Set(vipSenders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let keyPeopleFacts = memoryEntries
            .filter { $0.category == .keyPeople }
            .map { $0.fact.lowercased() }

        func priorityTier(for row: TodayDigest.Row) -> Int {
            let email = row.person.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedVIPs.contains(email) {
                return 2
            }
            if !keyPeopleFacts.isEmpty, matchesKeyPeopleMemory(person: row.person, facts: keyPeopleFacts) {
                return 1
            }
            return 0
        }

        return rows.sorted { lhs, rhs in
            let lhsTier = priorityTier(for: lhs)
            let rhsTier = priorityTier(for: rhs)
            if lhsTier != rhsTier { return lhsTier > rhsTier }
            return (lhs.dueAt ?? lhs.header.date) > (rhs.dueAt ?? rhs.header.date)
        }
    }

    // MARK: - Schedule & Conflicts

    private static func buildScheduleBriefing(
        calendarSnapshot: MailboxToolCalendarSnapshot,
        incomingInvites: [ProactiveIncomingInvite],
        now: Date,
        calendar: Calendar
    ) -> ProactiveScheduleBriefing {
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        let dayInterval = DateInterval(start: dayStart, end: dayEnd)

        // All-day events (`VALUE=DATE`) and date-only tasks (`DUE;VALUE=DATE:...` / Google Tasks)
        // are stored as floating Gregorian calendar dates at midnight UTC. Project and compare them
        // against the UTC date matching the user's local Gregorian calendar date for `now` so
        // non-UTC time zones never bleed yesterday/tomorrow or drop today's all-day events early.
        var localGregorian = Calendar(identifier: .gregorian)
        localGregorian.timeZone = calendar.timeZone
        let localDayComponents = localGregorian.dateComponents([.year, .month, .day], from: now)
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let utcDayStart = utcCalendar.date(from: localDayComponents) ?? dayStart
        let utcDayEnd = utcCalendar.date(byAdding: .day, value: 1, to: utcDayStart)
            ?? utcDayStart.addingTimeInterval(86400)
        let utcDayInterval = DateInterval(start: utcDayStart, end: utcDayEnd)

        let report = CalendarConflictAnalyzer.analyze(
            events: calendarSnapshot.events,
            in: dayInterval,
            userEmails: calendarSnapshot.userEmails
        )
        let allDayProjection = PIMOccurrenceProjector.project(
            calendarSnapshot.events,
            in: utcDayInterval
        )
        let conflicts = report.allConflicts.filter {
            $0.overlapInterval.start < dayInterval.end && $0.overlapInterval.end > dayInterval.start
        }
        var inviteCollisions: [ProactiveInviteCollisionItem] = []
        for invite in incomingInvites {
            guard let inviteStart = invite.parsedEvent.start,
                  let inviteEnd = invite.parsedEvent.end,
                  inviteStart < dayInterval.end,
                  inviteEnd > now
            else { continue }
            let hits = CalendarConflictAnalyzer.inviteCollisions(
                for: invite.parsedEvent,
                against: calendarSnapshot.events,
                userEmails: calendarSnapshot.userEmails
            ).filter {
                $0.overlapInterval.start < dayInterval.end && $0.overlapInterval.end > dayInterval.start
            }
            let title = invite.parsedEvent.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (title?.isEmpty == false ? title : nil) ?? invite.header.subject
            for hit in hits {
                inviteCollisions.append(ProactiveInviteCollisionItem(
                    sourceID: invite.sourceID,
                    header: invite.header,
                    inviteTitle: resolvedTitle,
                    collision: hit
                ))
            }
        }
        inviteCollisions.sort { lhs, rhs in
            if lhs.collision.overlapInterval.start != rhs.collision.overlapInterval.start {
                return lhs.collision.overlapInterval.start < rhs.collision.overlapInterval.start
            }
            return lhs.id < rhs.id
        }
        let conflictingOccurrenceIDs = Set(
            conflicts.flatMap { [$0.primary.id, $0.secondary.id] }
                + inviteCollisions.map(\.collision.occurrence.id)
        )

        let allDayItems: [ProactiveScheduleItem] = allDayProjection.occurrences
            .compactMap { occ -> ProactiveScheduleItem? in
                guard occ.event.isAllDay,
                      occ.event.status != .cancelled,
                      let start = occ.start
                else { return nil }
                let effectiveEnd: Date
                if let end = occ.end, end > start {
                    effectiveEnd = end
                } else {
                    effectiveEnd = utcCalendar.date(byAdding: .day, value: 1, to: start)
                        ?? start.addingTimeInterval(86400)
                }
                guard start < utcDayInterval.end,
                      effectiveEnd > utcDayInterval.start
                else { return nil }
                return ProactiveScheduleItem(
                    id: occ.id,
                    eventID: occ.event.id,
                    calendarName: calendarSnapshot.calendarNamesByCollectionID[occ.event.collectionID] ?? "",
                    title: occ.event.summary ?? String(localized: "Untitled event", bundle: .module),
                    start: start,
                    end: effectiveEnd,
                    isAllDay: true,
                    location: occ.event.location,
                    hasConflict: false
                )
            }

        let timedItems: [ProactiveScheduleItem] = report.occurrences
            .compactMap { occ -> ProactiveScheduleItem? in
                guard !occ.event.isAllDay,
                      occ.event.status != .cancelled,
                      let start = occ.start,
                      let end = occ.end,
                      start < dayInterval.end,
                      end > now
                else { return nil }
                var item = ProactiveScheduleItem(
                    id: occ.id,
                    eventID: occ.event.id,
                    calendarName: calendarSnapshot.calendarNamesByCollectionID[occ.event.collectionID] ?? "",
                    title: occ.event.summary ?? String(localized: "Untitled event", bundle: .module),
                    start: start,
                    end: end,
                    isAllDay: false,
                    location: occ.event.location,
                    hasConflict: conflictingOccurrenceIDs.contains(occ.id)
                )
                item.meeting = MeetingShortcut(occurrence: occ, userEmails: calendarSnapshot.userEmails)
                return item
            }

        let todayItems = (allDayItems + timedItems)
            .sorted { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay && !rhs.isAllDay }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.id < rhs.id
            }

        let dueTaskCandidates: [(task: PIMTask, due: Date, isDateOnly: Bool, isOverdue: Bool, sortDate: Date)] =
            calendarSnapshot.tasks.compactMap { task in
                guard !task.isCompleted, let due = task.due else { return nil }
                let isDateOnly = task.isDueDateOnly
                if isDateOnly {
                    let dueDayStartUTC = utcCalendar.startOfDay(for: due)
                    guard dueDayStartUTC < utcDayEnd else { return nil }
                    let dueDayComponents = utcCalendar.dateComponents([.year, .month, .day], from: dueDayStartUTC)
                    let localDueDayStart = localGregorian.date(from: dueDayComponents) ?? dueDayStartUTC
                    let localDueDayEnd = localGregorian.date(byAdding: .day, value: 1, to: localDueDayStart)
                        ?? localDueDayStart.addingTimeInterval(86400)
                    return (
                        task: task,
                        due: due,
                        isDateOnly: true,
                        isOverdue: dueDayStartUTC < utcDayStart,
                        sortDate: localDueDayEnd
                    )
                }
                guard due < dayEnd else { return nil }
                return (
                    task: task,
                    due: due,
                    isDateOnly: false,
                    isOverdue: due < now,
                    sortDate: due
                )
            }

        let dueTasks: [ProactiveTaskItem] = dueTaskCandidates
            .sorted { lhs, rhs in
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate < rhs.sortDate }
                let lhsTitle = lhs.task.title ?? ""
                let rhsTitle = rhs.task.title ?? ""
                if lhsTitle != rhsTitle { return lhsTitle < rhsTitle }
                return lhs.task.id < rhs.task.id
            }
            .prefix(maxDueTasks)
            .map { candidate in
                ProactiveTaskItem(
                    id: candidate.task.id,
                    title: candidate.task.title ?? String(localized: "Untitled task", bundle: .module),
                    listName: calendarSnapshot.taskListNamesByCollectionID[candidate.task.collectionID] ?? "",
                    due: candidate.due,
                    dueIsDateOnly: candidate.isDateOnly,
                    isOverdue: candidate.isOverdue
                )
            }

        return ProactiveScheduleBriefing(
            todayEvents: todayItems,
            conflicts: conflicts,
            inviteCollisions: Array(inviteCollisions.prefix(4)),
            dueTasks: dueTasks
        )
    }

    // MARK: - Inbox Alert Analysis, Pair Folding & Quick Sweep

    private struct AlertCandidate {
        let sourceID: MailSourceID
        let header: MessageHeader
        let kind: ProactiveAlertKind
        let severity: ProactiveAlertSeverity
        let normalizedKey: String
    }

    private struct ResolvedAlertCandidate {
        let sourceID: MailSourceID
        let header: MessageHeader
        let normalizedKey: String
    }

    private static func analyzeInbox(
        inbox: [(MailSourceID, [MessageHeader])],
        vipSenders: Set<String>,
        myAddresses: Set<String>,
        memoryEntries: [AgentMemoryEntry],
        now: Date,
        classify: (MessageHeader, MailSourceID) -> InboxCategory
    ) -> ([ProactiveAlertItem], QuickSweepSummary) {
        let cutoff = now.addingTimeInterval(-alertScanWindow)
        let triageBoostTerms = memoryEntries
            .filter { $0.category == .triageAndRules || $0.category == .activeProjects }
            .flatMap { Self.significantTokens(in: $0.fact) }

        var alertCandidates: [AlertCandidate] = []
        var resolvedCandidates: [ResolvedAlertCandidate] = []
        var expiredSignIn: [QuickSweepMessageRef] = []
        var unreadPromotions: [QuickSweepMessageRef] = []

        for (sourceID, headers) in inbox {
            for header in headers where header.date >= cutoff {
                let senderEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if myAddresses.contains(senderEmail) { continue }
                let isVIP = vipSenders.contains(senderEmail)
                let searchable = "\(header.subject) \(header.snippet)".lowercased()

                if isSignInCodeMessage(header: header, searchable: searchable) {
                    let age = now.timeIntervalSince(header.date)
                    if age >= expiredSignInMinimumAge, !header.isFlagged, !isVIP {
                        expiredSignIn.append(QuickSweepMessageRef(
                            sourceID: sourceID,
                            header: header,
                            category: .expiredSignIn
                        ))
                    }
                    continue
                }

                if isResolvedAlertNotice(subject: header.subject, searchable: searchable) {
                    resolvedCandidates.append(ResolvedAlertCandidate(
                        sourceID: sourceID,
                        header: header,
                        normalizedKey: normalizedAlertPairKey(sourceID: sourceID, header: header)
                    ))
                    continue
                }

                if let (kind, baseSeverity) = detectAlert(subject: header.subject, searchable: searchable) {
                    let boosted = triageBoostTerms.contains { searchable.contains($0) }
                    let severity: ProactiveAlertSeverity = boosted ? .high : baseSeverity
                    alertCandidates.append(AlertCandidate(
                        sourceID: sourceID,
                        header: header,
                        kind: kind,
                        severity: severity,
                        normalizedKey: normalizedAlertPairKey(sourceID: sourceID, header: header)
                    ))
                    continue
                }

                if !header.isRead, !header.isFlagged, !isVIP {
                    let category = classify(header, sourceID)
                    if category == .promotions {
                        unreadPromotions.append(QuickSweepMessageRef(
                            sourceID: sourceID,
                            header: header,
                            category: .unreadPromotions
                        ))
                    }
                }
            }
        }

        // Fold alert pairs where a newer Resolved/Recovered notice exists for the same normalized key.
        var latestResolvedByKey: [String: Date] = [:]
        for resolved in resolvedCandidates {
            latestResolvedByKey[resolved.normalizedKey] = max(
                latestResolvedByKey[resolved.normalizedKey] ?? .distantPast,
                resolved.header.date
            )
        }

        var foldedAlertKeys = Set<String>()
        var unresolvedAlerts: [ProactiveAlertItem] = []
        var resolvedSweepItems: [QuickSweepMessageRef] = []

        for candidate in alertCandidates {
            if let resolvedDate = latestResolvedByKey[candidate.normalizedKey], resolvedDate >= candidate.header.date {
                foldedAlertKeys.insert(candidate.normalizedKey)
                if !candidate.header.isFlagged {
                    resolvedSweepItems.append(QuickSweepMessageRef(
                        sourceID: candidate.sourceID,
                        header: candidate.header,
                        category: .resolvedAlerts
                    ))
                }
            } else {
                unresolvedAlerts.append(ProactiveAlertItem(
                    sourceID: candidate.sourceID,
                    header: candidate.header,
                    kind: candidate.kind,
                    severity: candidate.severity
                ))
            }
        }

        for resolved in resolvedCandidates where foldedAlertKeys.contains(resolved.normalizedKey) && !resolved.header.isFlagged {
            resolvedSweepItems.append(QuickSweepMessageRef(
                sourceID: resolved.sourceID,
                header: resolved.header,
                category: .resolvedAlerts
            ))
        }

        let sortedAlerts = Array(
            unresolvedAlerts
                .sorted { lhs, rhs in
                    if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
                    return lhs.header.date > rhs.header.date
                }
                .prefix(maxAlerts)
        )

        let quickSweep = QuickSweepSummary(
            expiredSignInItems: expiredSignIn.sorted { $0.header.date > $1.header.date },
            resolvedAlertItems: resolvedSweepItems.sorted { $0.header.date > $1.header.date },
            unreadPromotionItems: unreadPromotions.sorted { $0.header.date > $1.header.date }
        )
        return (sortedAlerts, quickSweep)
    }

    private static func detectAlert(
        subject: String,
        searchable: String
    ) -> (ProactiveAlertKind, ProactiveAlertSeverity)? {
        let billingPatterns = [
            "payment failed",
            "payment declined",
            "card declined",
            "unable to charge",
            "past due",
            "betaling",
            "mislyktes",
            "kan ikke belaste",
            "betalingsfeil",
            "kortet ble avvist",
        ]
        if searchable
            .contains("mislyktes") &&
            (searchable.contains("betaling") || searchable.contains("kort") || searchable.contains("faktura"))
            || billingPatterns.contains(where: { $0 != "betaling" && $0 != "mislyktes" && searchable.contains($0) }) {
            return (.billingFailure, .high)
        }

        let opsHighPatterns = [
            "backup failed",
            "backup feilet",
            "appbackup feilet",
            "appbackup krever oppfølging",
            "krever oppfølging",
            "database backups",
            "warning:",
            "critical:",
            "outage",
            "service disruption",
            "build failed",
            "deployment failed",
            "pipeline failed",
        ]
        if opsHighPatterns.contains(where: { searchable.contains($0) }) {
            return (.opsFailure, .high)
        }

        let opsMediumPatterns = [
            "battery status",
            "low battery",
            "lavt batteri",
            "disk space",
            "certificate expiring",
            "ssl expiring",
        ]
        if opsMediumPatterns.contains(where: { searchable.contains($0) }) {
            return (.opsFailure, .medium)
        }

        let securityHighPatterns = [
            "software vulnerability",
            "vulnerability affecting",
            "encryption keys were reset",
            "unauthorized access",
            "suspicious sign-in",
        ]
        if securityHighPatterns.contains(where: { searchable.contains($0) }) {
            return (.securityAlert, .high)
        }

        let securityMediumPatterns = [
            "new sign-in noticed",
            "security alert",
            "password was changed",
            "password changed",
        ]
        let lowerSubject = subject.lowercased()
        if securityMediumPatterns.contains(where: { lowerSubject.contains($0) || searchable.contains($0) }) {
            return (.securityAlert, .medium)
        }

        return nil
    }

    private static func isResolvedAlertNotice(subject: String, searchable: String) -> Bool {
        let lowerSubject = subject.lowercased()
        let subjectSignals = [
            "resolved:",
            "[resolved]",
            "recovered:",
            "[recovered]",
            "back to normal",
            "issue resolved",
            "incident resolved",
        ]
        if subjectSignals.contains(where: { lowerSubject.contains($0) }) {
            return true
        }
        return searchable.contains("is back to normal") || searchable.contains("has been resolved")
    }

    private static func normalizedAlertPairKey(sourceID: MailSourceID, header: MessageHeader) -> String {
        let sender = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var cleaned = header.subject.lowercased()
        let prefixes = [
            "warning:", "alert:", "critical:", "error:", "incident:",
            "resolved:", "recovered:", "ok:", "normal:", "notice:",
            "[warning]", "[alert]", "[critical]", "[resolved]", "[recovered]", "[ok]",
        ]
        // Strip bracketed service tag prefix like "[catchlog]" only after preserving it as part of key,
        // while removing the severity/state word so "[Catchlog] Warning: Database backups" and
        // "[Catchlog] Resolved: Database backups" share the exact same key within the same account/mailbox.
        for token in prefixes {
            cleaned = cleaned.replacingOccurrences(of: token, with: " ")
        }
        let collapsed = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return "\(sourceID.accountID)|\(sourceID.mailboxID)|\(sender)|\(collapsed)"
    }

    private static func isSignInCodeMessage(header: MessageHeader, searchable: String) -> Bool {
        if SignInCodeDetector.detect(in: "\(header.subject)\n\(header.snippet)") != nil {
            return true
        }
        let otpKeywords = [
            "verification code",
            "one-time code",
            "one-time passcode",
            "confirm signing",
            "verify your email",
            "verify your aurora email",
            "login code",
            "sign-in code",
            "bekreftelseskode",
            "engangskode",
        ]
        return otpKeywords.contains(where: { searchable.contains($0) })
    }

    // MARK: - Memory Helpers

    private static func selectMemoryHighlights(
        from entries: [AgentMemoryEntry],
        now: Date
    ) -> [ProactiveMemoryContextItem] {
        entries
            .filter { !$0.isExpired(at: now) && ($0.category == .activeProjects || $0.category == .schedulingPreferences) }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
                if lhs.category != rhs.category { return lhs.category == .activeProjects }
                return lhs.updatedAt > rhs.updatedAt
            }
            .prefix(maxMemoryContextItems)
            .map { ProactiveMemoryContextItem(id: $0.id, category: $0.category, fact: $0.fact) }
    }

    private static func matchesKeyPeopleMemory(person: Correspondent, facts: [String]) -> Bool {
        let email = person.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nameTokens = (person.name ?? "")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
        for fact in facts {
            if !email.isEmpty, fact.contains(email) { return true }
            if nameTokens.contains(where: { fact.contains($0) }) { return true }
        }
        return false
    }

    private static func significantTokens(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 }
    }
}

/// Optional zero-network on-device Daily Brief generator strictly honoring the Two-Tier AI Policy.
public actor ProactiveDailyBriefGenerator {
    private var cachedFingerprint: String?
    private var cachedBrief: String?
    private var generation: UInt64 = 0

    /// Creates a daily brief generator with an empty in-memory cache.
    public init() {}

    /// Clears the cached Daily Brief immediately and invalidates any in-flight generation
    /// (called when AI or proactive triage is turned off or switched away from on-device AI).
    public func clear() {
        generation &+= 1
        cachedFingerprint = nil
        cachedBrief = nil
    }

    /// Generates a concise 1–2 sentence brief strictly when on-device zero-network AI and proactive triage are enabled.
    /// Fails closed (returns `nil`, making zero AI calls) for cloud, BYOK, or localhost endpoints.
    public func generateBrief(
        for briefing: TodayProactiveBriefing,
        waitingOnYouCount: Int,
        youreWaitingOnCount: Int,
        aiBackend: (any AIBackend)?,
        settings: AIWriterSettings
    ) async -> String? {
        guard settings.isEnabled,
              settings.consentGiven,
              settings.proactiveOnDeviceTriageEnabled,
              let aiBackend,
              aiBackend.isOnDeviceZeroNetwork
        else {
            clear()
            return nil
        }

        if briefing.isEmpty && waitingOnYouCount == 0 && youreWaitingOnCount == 0 {
            return nil
        }

        let facts = briefing.deterministicFactSummary(
            waitingOnYouCount: waitingOnYouCount,
            youreWaitingOnCount: youreWaitingOnCount
        )
        let fingerprint = "\(aiBackend.identifier)|\(facts)"
        if cachedFingerprint == fingerprint, let cachedBrief {
            return cachedBrief
        }

        let startedGeneration = generation
        let systemPrompt = """
        You write a calm, concise 1-2 sentence Today briefing for a mail and calendar user.
        Use ONLY the verified local facts provided below. Never invent events, names, or counts.
        Lead with the single most important item (conflicts, failed payments, or people waiting).
        """
        let userMessage = AIMessage(
            role: .user,
            content: "Verified local facts for Today:\n\(facts)\n\nWrite a 1-2 sentence summary."
        )

        do {
            let response = try await aiBackend.generateReply(to: [userMessage], instruction: systemPrompt)
            guard !Task.isCancelled, generation == startedGeneration else {
                return nil
            }
            let cleaned = ProactiveTriageRedactor.redactSignInCodes(
                MailboxToolRuntime.redactSignInCodes(
                    response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
            guard !cleaned.isEmpty else { return nil }
            cachedFingerprint = fingerprint
            cachedBrief = cleaned
            return cleaned
        } catch {
            return nil
        }
    }
}
