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
import BrevSettings
import Foundation

/// Direction of an extracted commitment from email text.
public enum CommitmentDirection: String, Codable, Equatable, Sendable {
    /// A promise made by the user (e.g., "I'll send the contract by Friday").
    case promisedByMe
    /// An explicit ask directed at the user (e.g., "Can you review this before Thursday?").
    case requestedFromMe
}

/// Deterministic, cache-only commitment or follow-up item extracted from a message (Slice 7).
public struct ExtractedCommitment: Identifiable, Equatable, Sendable {
    public let id: String
    public let messageID: MessageHeader.ID
    public let threadID: String
    public let folderID: Folder.ID
    public let sourceID: MailSourceID?
    public let direction: CommitmentDirection
    public let summary: String
    public let counterpartName: String
    public let counterpartEmail: String
    public let suggestedDueDate: Date?
    public let sourceDate: Date

    /// Converts this extracted commitment into a local `FollowUpReminder` ready for 1-click saving.
    public func toFollowUpReminder(fallbackDays: Int = 2, now: Date = Date()) -> FollowUpReminder {
        let dueAt = suggestedDueDate ?? now.addingTimeInterval(Double(fallbackDays) * 86400)
        return FollowUpReminder(
            messageID: messageID,
            threadID: threadID,
            accountID: sourceID?.accountID,
            mailboxID: sourceID?.mailboxID,
            folderID: folderID,
            dueAt: dueAt
        )
    }
}

/// Multilingual (English + Norwegian Bokmål) commitment & follow-up scanner operating
/// strictly on already-cached local headers/snippets/plain-text bodies (zero network calls).
public enum CommitmentExtractor {
    private static let promisedByMePatterns: [NSRegularExpression] = compile([
        #"(?i)\b(?:i(?:'|’)ll|i will|i am going to|i'm going to|let me)\s+(?:send|share|follow up|get back|review|prepare|confirm|update|deliver|email|reply)\b[^.!?\n]{0,120}"#,
        #"(?i)\b(?:jeg\s+skal|skal\s+jeg|jeg\s+sender|jeg\s+følger\s+opp|jeg\s+kommer\s+tilbake)\b[^.!?\n]{0,120}"#,
    ])

    private static let requestedFromMePatterns: [NSRegularExpression] = compile([
        #"(?i)\b(?:could you|can you|please|would you|need you to)\s+(?:send|share|review|sign off|confirm|approve|reply|check|update|let me know)\b[^.!?\n]{0,120}"#,
        #"(?i)\b(?:kan du|kunne du|vennligst|trenger at du)\s+(?:sende|dele|se på|godkjenne|bekrefte|svare|sjekke|oppdatere)\b[^.!?\n]{0,120}"#,
    ])

    /// Extracts commitments from a single message's subject + snippet/body text.
    public static func extract(
        from header: MessageHeader,
        bodyText: String? = nil,
        sourceID: MailSourceID? = nil,
        isFromUser: Bool,
        calendar: Calendar = .current
    ) -> [ExtractedCommitment] {
        let rawText = MailboxToolRuntime.redactSignInCodes(
            [header.subject, bodyText ?? header.snippet].joined(separator: "\n")
        )
        let patterns = isFromUser ? promisedByMePatterns : requestedFromMePatterns
        let direction: CommitmentDirection = isFromUser ? .promisedByMe : .requestedFromMe

        var seenNormalized: Set<String> = []
        var items: [ExtractedCommitment] = []

        for regex in patterns {
            let range = NSRange(rawText.startIndex ..< rawText.endIndex, in: rawText)
            for match in regex.matches(in: rawText, range: range) {
                guard let swiftRange = Range(match.range, in: rawText) else { continue }
                let snippet = rawText[swiftRange]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                guard snippet.count >= 12 else { continue }
                let key = snippet.lowercased()
                guard seenNormalized.insert(key).inserted else { continue }

                let counterpart = isFromUser ? header.to.first : header.from
                let dueDate = resolveRelativeDueDate(in: snippet, anchorDate: header.date, calendar: calendar)
                items.append(ExtractedCommitment(
                    id: "\(header.id)-\(items.count)",
                    messageID: header.id,
                    threadID: header.threadID,
                    folderID: header.folderID,
                    sourceID: sourceID,
                    direction: direction,
                    summary: String(snippet.prefix(160)),
                    counterpartName: counterpart?.name ?? counterpart?.email ?? "",
                    counterpartEmail: counterpart?.email ?? "",
                    suggestedDueDate: dueDate,
                    sourceDate: header.date
                ))
                if items.count >= 3 { break }
            }
            if items.count >= 3 { break }
        }
        return items
    }

    /// Resolves common English and Norwegian relative deadlines ("tomorrow", "i morgen", "by Friday", "innen fredag").
    public static func resolveRelativeDueDate(
        in text: String,
        anchorDate: Date,
        calendar: Calendar = .current
    ) -> Date? {
        let lower = text.lowercased()
        if lower.contains("today") || lower.contains("eod") || lower.contains("i dag") {
            return setEndOfWorkday(on: anchorDate, calendar: calendar)
        }
        if lower.contains("tomorrow") || lower.contains("i morgen") {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: anchorDate) else { return nil }
            return setEndOfWorkday(on: nextDay, calendar: calendar)
        }
        if lower.contains("next week") || lower.contains("neste uke") {
            guard let nextWeek = calendar.date(byAdding: .day, value: 7, to: anchorDate) else { return nil }
            return setEndOfWorkday(on: nextWeek, calendar: calendar)
        }

        let weekdayMap: [(tokens: [String], weekday: Int)] = [
            (["monday", "mandag"], 2),
            (["tuesday", "tirsdag"], 3),
            (["wednesday", "onsdag"], 4),
            (["thursday", "torsdag"], 5),
            (["friday", "fredag"], 6),
            (["saturday", "lørdag"], 7),
            (["sunday", "søndag"], 1),
        ]
        for entry in weekdayMap {
            if entry.tokens.contains(where: { lower.contains($0) }) {
                var comps = DateComponents()
                comps.weekday = entry.weekday
                comps.hour = 17
                comps.minute = 0
                if let next = calendar.nextDate(
                    after: anchorDate,
                    matching: comps,
                    matchingPolicy: .nextTimePreservingSmallerComponents
                ) {
                    return next
                }
            }
        }
        return nil
    }

    private static func setEndOfWorkday(on date: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: 17, minute: 0, second: 0, of: date) ?? date
    }

    private static func compile(_ patterns: [String]) -> [NSRegularExpression] {
        patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }
}
