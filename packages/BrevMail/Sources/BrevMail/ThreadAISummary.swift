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
import Foundation

struct ThreadAISummaryAvailabilityState: Equatable, Sendable {
    let settings: AIWriterSettings
    let hasProviderBackend: Bool
    let isBusy: Bool
    let hasActiveRequest: Bool
    let messageCount: Int
}

enum ThreadAISummaryDisabledReason: Equatable, Sendable {
    case missingBackend
    case notEnabled
    case consentRequired
    case busy
    case requestInFlight
    case messageRequired

    var title: String {
        switch self {
        case .missingBackend:
            String(localized: "No AI assistant for this account.", bundle: .module)
        case .notEnabled:
            String(localized: "AI is turned off.", bundle: .module)
        case .consentRequired:
            String(localized: "AI needs your consent before it can send text.", bundle: .module)
        case .busy:
            String(localized: "Finish the current mail action first.", bundle: .module)
        case .requestInFlight:
            String(localized: "A thread summary is already running.", bundle: .module)
        case .messageRequired:
            String(localized: "Open a thread before summarizing.", bundle: .module)
        }
    }
}

enum ThreadAISummaryAvailability {
    static func disabledReason(
        in state: ThreadAISummaryAvailabilityState
    ) -> ThreadAISummaryDisabledReason? {
        if !state.hasProviderBackend { return .missingBackend }
        if !state.settings.isEnabled { return .notEnabled }
        if !state.settings.consentGiven { return .consentRequired }
        if state.isBusy { return .busy }
        if state.hasActiveRequest { return .requestInFlight }
        if state.messageCount <= 0 { return .messageRequired }
        return nil
    }
}

/// Optional cache-only calendar & commitment context enriching a thread "Catch Me Up + Next Step" summary (Slice 7).
public struct ThreadCalendarSummaryContext: Equatable, Sendable {
    public let upcomingMeetingLines: [String]
    public let conflictNotes: [String]
    public let commitmentSummaries: [String]

    /// Creates calendar/commitment enrichment context for a thread summary.
    public init(
        upcomingMeetingLines: [String] = [],
        conflictNotes: [String] = [],
        commitmentSummaries: [String] = []
    ) {
        self.upcomingMeetingLines = upcomingMeetingLines
        self.conflictNotes = conflictNotes
        self.commitmentSummaries = commitmentSummaries
    }

    /// True when no calendar or commitment notes are present.
    public var isEmpty: Bool {
        upcomingMeetingLines.isEmpty && conflictNotes.isEmpty && commitmentSummaries.isEmpty
    }

    /// Formats a compact, redacted context block appended to the thread summary prompt.
    public func renderedBlock() -> String? {
        guard !isEmpty else { return nil }
        var lines = ["Related local calendar & commitment context:"]
        for meeting in upcomingMeetingLines.prefix(3) {
            lines.append("- Upcoming meeting: \(MailboxToolRuntime.redactSignInCodes(meeting))")
        }
        for conflict in conflictNotes.prefix(2) {
            lines.append("- Scheduling conflict: \(MailboxToolRuntime.redactSignInCodes(conflict))")
        }
        for commitment in commitmentSummaries.prefix(3) {
            lines.append("- Open commitment: \(MailboxToolRuntime.redactSignInCodes(commitment))")
        }
        return lines.joined(separator: "\n")
    }

    /// Builds bounded thread-summary calendar and commitment context strictly honoring consent
    /// and anonymizing any unrelated overlapping calendar event titles (Hard Rule 5).
    public static func build(
        headers: [MessageHeader],
        bodies: [MessageHeader.ID: MessageBody],
        userEmail: String,
        calendarSnapshot: MailboxToolCalendarSnapshot?,
        allowCalendarContext: Bool,
        sourceID: MailSourceID?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> ThreadCalendarSummaryContext {
        var normalizedUserEmails = Set(
            (calendarSnapshot?.userEmails ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let normalizedPrimaryUserEmail = userEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedPrimaryUserEmail.isEmpty {
            normalizedUserEmails.insert(normalizedPrimaryUserEmail)
        }
        let participantEmails = Set(
            headers.flatMap { [$0.from.email] + $0.to.map(\.email) + $0.cc.map(\.email) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && !normalizedUserEmails.contains($0) }
        )
        let distinctiveSubjectTokens = Set(
            headers.flatMap { Self.distinctiveTitleTokens(from: $0.subject) }
        )

        var meetingLines: [String] = []
        var conflictNotes: [String] = []
        if allowCalendarContext, let snapshot = calendarSnapshot, !snapshot.events.isEmpty {
            var localGregorian = Calendar(identifier: .gregorian)
            localGregorian.timeZone = timeZone
            let windowEnd = localGregorian.date(byAdding: .day, value: 7, to: now)
                ?? now.addingTimeInterval(7 * 86400)
            let window = DateInterval(start: now.addingTimeInterval(-3600), end: max(now, windowEnd))
            let occurrences = MailboxToolRuntime.projectActiveOccurrences(
                from: snapshot.events,
                in: window,
                timeZone: timeZone
            )
            let report = CalendarConflictAnalyzer.analyze(
                events: snapshot.events,
                in: window,
                userEmails: snapshot.userEmails
            )
            let timedFormatter = DateFormatter()
            timedFormatter.dateStyle = .short
            timedFormatter.timeStyle = .short
            timedFormatter.timeZone = timeZone

            let allDayFormatter = DateFormatter()
            allDayFormatter.dateStyle = .short
            allDayFormatter.timeStyle = .none
            allDayFormatter.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

            func isRelevantToThread(_ occurrence: PIMEventOccurrence) -> Bool {
                var externalParticipants = Set(
                    occurrence.event.attendees
                        .map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                        .filter { !$0.isEmpty && !normalizedUserEmails.contains($0) }
                )
                if let organizer = occurrence.event.organizer?.email
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased(),
                    !organizer.isEmpty,
                    !normalizedUserEmails.contains(organizer) {
                    externalParticipants.insert(organizer)
                }
                if !participantEmails.isEmpty, !externalParticipants.isDisjoint(with: participantEmails) {
                    return true
                }
                // If the event explicitly lists external participants (organizer or attendees) and none overlap
                // this thread, never disclose its private title based on subject-token similarity alone.
                guard externalParticipants.isEmpty else { return false }
                // Without direct attendee overlap, require at least two distinctive (non-generic,
                // non-temporal) shared title tokens so generic subjects like "Monday morning meeting"
                // never disclose unrelated private calendar appointments like "Monday morning therapy".
                guard distinctiveSubjectTokens.count >= 2 else { return false }
                let titleTokens = Self.distinctiveTitleTokens(from: occurrence.event.summary ?? "")
                return titleTokens.intersection(distinctiveSubjectTokens).count >= 2
            }

            var relevantOccurrenceIDs: Set<String> = []
            for occurrence in occurrences where isRelevantToThread(occurrence) {
                relevantOccurrenceIDs.insert(occurrence.id)
                let title = occurrence.event.summary ?? String(localized: "Untitled event", bundle: .module)
                if let start = occurrence.start {
                    if occurrence.event.isAllDay {
                        meetingLines.append("\(title) (\(allDayFormatter.string(from: start)), all-day)")
                    } else {
                        meetingLines.append("\(title) (\(timedFormatter.string(from: start)))")
                    }
                } else {
                    meetingLines.append(title)
                }
                if meetingLines.count >= 3 { break }
            }

            let anonymousOverlapTitle = String(localized: "another calendar commitment", bundle: .module)
            let untitledEventTitle = String(localized: "Untitled event", bundle: .module)
            for conflict in report.allConflicts {
                let primaryRelevant = relevantOccurrenceIDs.contains(conflict.primary.id)
                    || isRelevantToThread(conflict.primary)
                let secondaryRelevant = relevantOccurrenceIDs.contains(conflict.secondary.id)
                    || isRelevantToThread(conflict.secondary)
                guard primaryRelevant || secondaryRelevant else { continue }
                let firstTitle = primaryRelevant
                    ? (conflict.primary.event.summary ?? untitledEventTitle)
                    : anonymousOverlapTitle
                let secondTitle = secondaryRelevant
                    ? (conflict.secondary.event.summary ?? untitledEventTitle)
                    : anonymousOverlapTitle
                conflictNotes.append("\(firstTitle) overlaps \(secondTitle)")
                if conflictNotes.count >= 2 { break }
            }
        }

        var commitmentSummaries: [String] = []
        for header in headers.suffix(4) {
            let senderEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isFromUser = normalizedUserEmails.contains(senderEmail)
            let extracted = CommitmentExtractor.extract(
                from: header,
                bodyText: bodies[header.id]?.plainText,
                sourceID: sourceID,
                isFromUser: isFromUser
            )
            commitmentSummaries.append(contentsOf: extracted.map(\.summary))
            if commitmentSummaries.count >= 3 { break }
        }

        return ThreadCalendarSummaryContext(
            upcomingMeetingLines: meetingLines,
            conflictNotes: conflictNotes,
            commitmentSummaries: Array(commitmentSummaries.prefix(3))
        )
    }

    /// Loads calendar context for a thread summary while revalidating task cancellation,
    /// calendar consent, and request liveness across the async calendar-snapshot await boundary.
    /// Returns `nil` when the task is cancelled or the originating summary request is no longer active.
    @MainActor
    public static func loadWithConsentRevalidation(
        headers: [MessageHeader],
        bodies: [MessageHeader.ID: MessageBody],
        userEmail: String,
        isCalendarConsentAllowed: () -> Bool,
        isRequestStillActive: () -> Bool,
        snapshotProvider: (@Sendable () async -> MailboxToolCalendarSnapshot)?,
        sourceID: MailSourceID?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) async -> ThreadCalendarSummaryContext? {
        guard !Task.isCancelled, isRequestStillActive() else { return nil }
        let allowedBefore = isCalendarConsentAllowed()
        let snapshot: MailboxToolCalendarSnapshot? = allowedBefore
            ? await snapshotProvider?()
            : nil
        guard !Task.isCancelled, isRequestStillActive() else { return nil }
        let allowedAfter = isCalendarConsentAllowed()
        return build(
            headers: headers,
            bodies: bodies,
            userEmail: userEmail,
            calendarSnapshot: allowedAfter ? snapshot : nil,
            allowCalendarContext: allowedAfter,
            sourceID: sourceID,
            now: now,
            timeZone: timeZone
        )
    }

    private static let genericSubjectStopWords: Set<String> = [
        // Generic meeting & office vocabulary (EN + NB)
        "meeting", "meetings", "sync", "call", "calls", "weekly", "daily", "monthly",
        "standup", "review", "update", "updates", "chat", "check", "checkin", "status",
        "agenda", "follow", "followup", "notes", "invite", "invitation", "reminder",
        "session", "catch", "catchup", "quick", "team", "project", "discussion",
        "planning", "briefing", "lunch", "dinner", "coffee", "breakfast", "appointment",
        "schedule", "calendar", "event", "events", "time", "general", "private", "personal",
        "office", "work", "home", "room", "zoom", "teams", "meet", "video", "phone",
        "online", "virtual", "hybrid", "group", "block", "hold", "busy", "focus",
        "mote", "møte", "moter", "møter", "ukentlig", "daglig", "månedlig", "manedlig",
        "oppdatering", "samtale", "statusmøte", "statusmote", "avtale", "avtaler",
        "planlegging", "invitasjon", "påminnelse", "paminnelse", "lunsj", "middag",
        "frokost", "kaffe", "kontor", "jobb", "hjemme", "telefon", "gruppe", "kalender",
        "hendelse", "gjennomgang", "oppfølging", "oppfolging",
        // Weekdays (EN + NB)
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mondays", "tuesdays", "wednesdays", "thursdays", "fridays", "saturdays", "sundays",
        "weekday", "weekdays", "weekend", "weekends",
        "mandag", "tirsdag", "onsdag", "torsdag", "fredag", "lørdag", "lordag", "søndag", "sondag",
        "mandager", "tirsdager", "onsdager", "torsdager", "fredager", "lørdager", "søndager",
        "ukedag", "ukedager", "helg", "helgen",
        // Months & seasons (EN + NB)
        "january", "february", "march", "april", "june", "july", "august", "september",
        "october", "november", "december",
        "januar", "februar", "mars", "juni", "juli", "oktober", "desember",
        "spring", "summer", "autumn", "fall", "winter", "sommer", "høst", "host", "vinter",
        // Time-of-day, relative dates & recurrence (EN + NB)
        "morning", "mornings", "afternoon", "afternoons", "evening", "evenings",
        "night", "nights", "noon", "midday", "midnight", "tonight", "today", "tomorrow",
        "yesterday", "early", "late", "hour", "hours", "minute", "minutes", "week", "weeks",
        "month", "months", "year", "years", "quarter", "quarterly", "biweekly", "annual",
        "yearly", "recurring", "regular", "routine", "next", "this", "last", "first",
        "second", "third", "fourth",
        "morgen", "morgenen", "formiddag", "formiddagen", "ettermiddag", "ettermiddagen",
        "kveld", "kvelden", "natt", "natten", "midnatt", "ikveld", "idag", "imorgen",
        "igår", "igar", "tidlig", "sent", "timer", "minutt", "minutter", "uken", "uker",
        "måned", "måneden", "maned", "maneden", "kvartal", "neste", "denne", "forrige",
        "første", "forste", "andre", "tredje", "årlig", "arlig", "fast", "faste", "vanlig",
        // Common filler / prepositions / pronouns (EN + NB)
        "with", "from", "about", "regarding", "your", "their", "ours", "have", "will",
        "would", "could", "should", "just", "some", "more", "very", "also", "then", "than",
        "that", "them", "they", "into", "onto", "over", "under", "after", "before", "during",
        "between", "other", "another", "each", "every", "both", "still", "here", "there",
        "where", "when", "what", "which", "while",
        "angående", "angaende", "vedrørende", "vedrorende", "omkring", "etter", "mellom",
        "hver", "begge", "bare", "også", "ogsa", "dette", "disse", "deres", "våre", "vare",
    ]

    private static func isTemporalOrNumericToken(_ token: String) -> Bool {
        if token.allSatisfy(\.isNumber) {
            return true
        }
        if token.hasPrefix("kl"), token.count > 2, token.dropFirst(2).allSatisfy(\.isNumber) {
            return true
        }
        let digitPrefixCount = token.prefix(while: \.isNumber).count
        if digitPrefixCount > 0 {
            let suffix = String(token.dropFirst(digitPrefixCount))
            if ["am", "pm", "st", "nd", "rd", "th", "h", "m", "hr", "hrs", "min", "mins"].contains(suffix) {
                return true
            }
        }
        return false
    }

    private static func distinctiveTitleTokens(from text: String) -> Set<String> {
        Set(
            text
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 4 && !genericSubjectStopWords.contains($0) && !isTemporalOrNumericToken($0) }
        )
    }
}

struct ThreadAISummaryContext: Equatable, Sendable {
    let messages: [AIMessage]
    let instruction: String
    let includedMessageCount: Int
    let totalMessageCount: Int
    let wasTruncated: Bool
}

enum ThreadAISummaryContextBuilder {
    static let defaultMaxMessages = AISafetyPolicy.maxSourceMessages
    static let defaultMaxCharacters = AISafetyPolicy.maxTotalContextBytes

    static func includedHeaders(
        from headers: [MessageHeader],
        maxMessages: Int = defaultMaxMessages
    ) -> [MessageHeader] {
        guard maxMessages > 0, headers.count > maxMessages else {
            return headers
        }
        return Array(headers.suffix(maxMessages))
    }

    static func context(
        headers: [MessageHeader],
        bodies: [MessageHeader.ID: MessageBody],
        calendarContext: ThreadCalendarSummaryContext? = nil,
        maxMessages: Int = defaultMaxMessages,
        maxCharacters: Int = defaultMaxCharacters,
        maxUTF8Bytes: Int? = nil
    ) -> ThreadAISummaryContext? {
        let includedHeaders = includedHeaders(from: headers, maxMessages: maxMessages)
        guard !includedHeaders.isEmpty else { return nil }

        let omittedCount = max(0, headers.count - includedHeaders.count)
        var parts: [String] = []
        if omittedCount > 0 {
            parts.append("\(omittedCount) older messages omitted from this bounded summary window.")
        }
        for (offset, header) in includedHeaders.enumerated() {
            parts.append(messageContext(
                index: offset + 1,
                header: header,
                body: bodies[header.id]
            ))
        }
        if let calendarBlock = calendarContext?.renderedBlock() {
            parts.append(calendarBlock)
        }

        let joined = parts.joined(separator: "\n\n")
        let charBounded = truncated(joined, maxCharacters: maxCharacters)
        let content: String
        let byteTruncated: Bool
        if let maxUTF8Bytes {
            let wrapperOverhead = AISafetyPolicy.serializeUntrustedMailContent("").utf8.count
            let allowedContentBytes = max(0, maxUTF8Bytes - wrapperOverhead)
            let bounded = truncatedUTF8(charBounded, maxBytes: allowedContentBytes)
            content = bounded.text
            byteTruncated = bounded.wasTruncated
        } else {
            content = charBounded
            byteTruncated = false
        }
        let hasCalendarContext = calendarContext?.isEmpty == false
        var instructionParts = [
            "Summarize the provided email thread for the user.",
            "Return a concise 'Summary' section with bullets and a separate 'Next actions' section.",
        ]
        if hasCalendarContext {
            instructionParts
                .append("Highlight any relevant upcoming meeting, scheduling conflict, or open commitment in Next actions.")
        }
        instructionParts.append("If there are no clear next actions, write 'None' under Next actions.")
        instructionParts.append("Do not invent facts or commitments.")
        return ThreadAISummaryContext(
            messages: [AIMessage(role: .user, content: content)],
            instruction: instructionParts.joined(separator: " "),
            includedMessageCount: includedHeaders.count,
            totalMessageCount: headers.count,
            wasTruncated: omittedCount > 0 || byteTruncated || content.hasSuffix("...")
        )
    }

    private static func messageContext(
        index: Int,
        header: MessageHeader,
        body: MessageBody?
    ) -> String {
        [
            "Message \(index)",
            "From: \(displayString(header.from))",
            "Date: \(ISO8601DateFormatter().string(from: header.date))",
            "Subject: \(cleaned(header.subject))",
            "Body: \(bodyText(body, fallback: header.snippet))"
        ]
        .filter { !$0.hasSuffix(": ") }
        .joined(separator: "\n")
    }

    private static func bodyText(_ body: MessageBody?, fallback: String) -> String {
        let plainText = cleaned(body?.plainText)
        if !plainText.isEmpty {
            return plainText
        }
        let html = cleaned(body?.html)
        if !html.isEmpty {
            return html
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned(fallback)
    }

    private static func displayString(_ correspondent: Correspondent) -> String {
        let name = cleaned(correspondent.name)
        guard !name.isEmpty else {
            return correspondent.email
        }
        return "\(name) <\(correspondent.email)>"
    }

    private static func truncated(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0, text.count > maxCharacters else {
            return text
        }
        let endIndex = text.index(text.startIndex, offsetBy: max(0, maxCharacters - 3))
        return String(text[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private static func truncatedUTF8(_ text: String, maxBytes: Int) -> (text: String, wasTruncated: Bool) {
        guard maxBytes > 0, text.utf8.count > maxBytes else {
            return (text, false)
        }
        let ellipsis = "..."
        let limit = max(0, maxBytes - ellipsis.utf8.count)
        var bytes = 0
        var end = text.startIndex
        while end < text.endIndex {
            let next = text.index(after: end)
            let charBytes = text[end ..< next].utf8.count
            if bytes + charBytes > limit {
                break
            }
            bytes += charBytes
            end = next
        }
        let prefix = String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (prefix + ellipsis, true)
    }

    private static func cleaned(_ text: String?) -> String {
        text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct ThreadAISummaryPresentation: Equatable, Sendable {
    let summaryBullets: [String]
    let nextActions: [String]
    let providerLabel: String
    let contextNote: String?

    static func make(
        responseText: String,
        providerLabel: String,
        wasTruncated: Bool
    ) -> ThreadAISummaryPresentation {
        let sections = SummarySectionParser.sections(from: responseText)
        let summary = sections.summary.isEmpty
            ? SummarySectionParser.bullets(from: responseText)
            : sections.summary
        return ThreadAISummaryPresentation(
            summaryBullets: summary,
            nextActions: sections.nextActions,
            providerLabel: providerLabel,
            contextNote: wasTruncated ? "Summarized a bounded thread window." : nil
        )
    }
}

private enum SummarySectionParser {
    static func sections(from text: String) -> (summary: [String], nextActions: [String]) {
        enum Section {
            case summary
            case nextActions
        }

        var current: Section = .summary
        var summary: [String] = []
        var nextActions: [String] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let normalizedHeading = line
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            if normalizedHeading == "summary" {
                current = .summary
                continue
            }
            if ["next actions", "action items", "actions"].contains(normalizedHeading) {
                current = .nextActions
                continue
            }

            let bullet = cleanedBullet(line)
            switch current {
            case .summary:
                summary.append(bullet)
            case .nextActions:
                if bullet.lowercased() != "none" {
                    nextActions.append(bullet)
                }
            }
        }

        return (summary, nextActions)
    }

    static func bullets(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { cleanedBullet($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
    }

    private static func cleanedBullet(_ line: String) -> String {
        line.replacingOccurrences(
            of: #"^[-*•]\s*"#,
            with: "",
            options: .regularExpression
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ThreadAISummaryRequest: Equatable, Sendable {
    let id: UUID
    let threadID: String?
    let messageIDs: [MessageHeader.ID]

    init(
        id: UUID = UUID(),
        threadID: String?,
        messageIDs: [MessageHeader.ID]
    ) {
        self.id = id
        self.threadID = threadID
        self.messageIDs = messageIDs
    }
}

/// Manages manual thread-summary UI state scoped to one conversation identity so
/// switching conversations cancels in-flight work and never leaks a prior summary.
struct ThreadAISummarySessionState: Equatable, Sendable {
    var conversationIdentity: String
    var activeRequest: ThreadAISummaryRequest?
    var state: ThreadAISummaryState?

    mutating func beginRequest(_ request: ThreadAISummaryRequest, providerLabel: String) {
        activeRequest = request
        state = .loading(providerLabel: providerLabel)
    }

    func isActive(_ request: ThreadAISummaryRequest) -> Bool {
        activeRequest == request
    }

    mutating func finishRequest(_ request: ThreadAISummaryRequest, state newState: ThreadAISummaryState) {
        guard activeRequest == request else { return }
        state = newState
        activeRequest = nil
    }

    mutating func cancelRequest(_ request: ThreadAISummaryRequest) {
        guard activeRequest == request else { return }
        state = nil
        activeRequest = nil
    }

    mutating func cancelInFlightRequest() {
        activeRequest = nil
        if state?.isLoading == true {
            state = nil
        }
    }

    mutating func switchConversation(to newIdentity: String) -> Bool {
        guard newIdentity != conversationIdentity else { return false }
        conversationIdentity = newIdentity
        activeRequest = nil
        state = nil
        return true
    }

    static func conversationIdentity(
        sourceID: MailSourceID?,
        accountID: BrevAccount.ID,
        headers: [MessageHeader]
    ) -> String {
        let sourceKey = sourceID.map { "\($0.accountID):\($0.mailboxID)" } ?? accountID
        if let threadID = headers.first?.threadID, !threadID.isEmpty {
            return "\(sourceKey)|\(threadID)"
        }
        return "\(sourceKey)|\(headers.first?.id ?? "")"
    }
}

enum ThreadAISummaryState: Equatable, Sendable {
    case loading(providerLabel: String)
    case success(ThreadAISummaryPresentation)
    case failure(message: String, providerLabel: String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

enum ThreadAISummaryErrorPresentation {
    static func message(for error: any Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "Couldn't summarize this thread." : "Couldn't summarize this thread: \(message)"
    }
}
