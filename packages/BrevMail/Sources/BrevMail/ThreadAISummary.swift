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
            "Thread summaries need an AI provider for this account."
        case .notEnabled:
            "AI is turned off."
        case .consentRequired:
            "AI needs consent before sending message text."
        case .busy:
            "Finish the current mail action first."
        case .requestInFlight:
            "A thread summary is already running."
        case .messageRequired:
            "Open a thread before summarizing."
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
        now: Date = Date()
    ) -> ThreadCalendarSummaryContext {
        let normalizedUserEmail = userEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let participantEmails = Set(
            headers.flatMap { [$0.from.email] + $0.to.map(\.email) + $0.cc.map(\.email) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0 != normalizedUserEmail }
        )
        let distinctiveSubjectTokens = Set(
            headers.flatMap { Self.distinctiveTitleTokens(from: $0.subject) }
        )

        var meetingLines: [String] = []
        var conflictNotes: [String] = []
        if allowCalendarContext, let snapshot = calendarSnapshot, !snapshot.events.isEmpty {
            let window = DateInterval(start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(7 * 86400))
            let occurrences = PIMOccurrenceProjector.project(snapshot.events, in: window).occurrences
            let report = CalendarConflictAnalyzer.analyze(
                events: snapshot.events,
                in: window,
                userEmails: snapshot.userEmails
            )
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short

            func isRelevantToThread(_ occurrence: PIMEventOccurrence) -> Bool {
                let attendees = Set(occurrence.event.attendees.map { $0.email.lowercased() })
                if !participantEmails.isEmpty, !attendees.isDisjoint(with: participantEmails) {
                    return true
                }
                // Without direct attendee overlap, require at least two distinctive (non-generic)
                // shared title tokens so generic subjects like "Weekly meeting" never disclose
                // unrelated private calendar appointments containing "meeting".
                guard distinctiveSubjectTokens.count >= 2 else { return false }
                let titleTokens = Self.distinctiveTitleTokens(from: occurrence.event.summary ?? "")
                return titleTokens.intersection(distinctiveSubjectTokens).count >= 2
            }

            var relevantOccurrenceIDs: Set<String> = []
            for occurrence in occurrences where isRelevantToThread(occurrence) {
                relevantOccurrenceIDs.insert(occurrence.id)
                let title = occurrence.event.summary ?? String(localized: "Untitled event", bundle: .module)
                if let start = occurrence.start {
                    meetingLines.append("\(title) (\(formatter.string(from: start)))")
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
            let isFromUser = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedUserEmail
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

    private static let genericSubjectStopWords: Set<String> = [
        "meeting", "meetings", "sync", "call", "calls", "weekly", "daily", "monthly",
        "standup", "review", "update", "updates", "chat", "check", "checkin", "status",
        "agenda", "follow", "followup", "notes", "invite", "invitation", "reminder",
        "session", "catch", "catchup", "quick", "team", "project", "discussion",
        "planning", "briefing", "lunch", "dinner", "coffee", "appointment", "schedule",
        "calendar", "event", "time", "today", "tomorrow", "general", "private", "personal",
        "mote", "møte", "ukentlig", "daglig", "månedlig", "oppdatering", "samtale",
        "statusmøte", "avtale", "planlegging", "invitasjon", "påminnelse", "lunsj",
        "middag", "kaffe",
    ]

    private static func distinctiveTitleTokens(from text: String) -> Set<String> {
        Set(
            text
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 4 && !genericSubjectStopWords.contains($0) }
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
    let threadID: String?
    let messageIDs: [MessageHeader.ID]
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
