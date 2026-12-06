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

struct NaturalLanguageSearchChip: Equatable, Identifiable, Sendable {
    enum Kind: String, Sendable {
        case keyword
        case sender
        case subject
        case folder
        case date
        case unread
        case attachment
        case cachedPDF
        case flagged
    }

    let kind: Kind
    let label: String
    let value: String

    var id: String { "\(kind.rawValue):\(value)" }
}

struct NaturalLanguageSearchPlan: Equatable, Sendable {
    let originalText: String
    let query: SearchQuery
    let chips: [NaturalLanguageSearchChip]
    let requiresAI: Bool
    let folderPhrase: SearchFolderPhrase?

    var searchesCachedPDFs: Bool { chips.contains { $0.kind == .cachedPDF } }

    /// A missing role cannot silently broaden a request to every folder.
    func resolvedQuery(in folders: [Folder]) -> SearchQuery? {
        guard let folderPhrase else { return query }
        guard let folder = folders.first(where: { $0.role == folderPhrase.role }) else { return nil }
        var resolved = query
        resolved.folderID = folder.id
        return resolved
    }
}

enum NaturalLanguageSearchPlanner {
    private static let emailPattern = #"[A-Z0-9._%+\-']+@[A-Z0-9.\-]+\.[A-Z]{2,}"#
    fileprivate static let senderPrefix = #"\b(?:from|fra)(?:\s*:\s*|\s+)"#
    fileprivate static let unreadPattern = #"\b(is unread|unread|uleste?)\b"#
    fileprivate static let attachmentPattern = #"\b((?:with|has) attachments?|(?:med|har) vedlegg)\b"#
    fileprivate static let flaggedPattern = #"\b(is flagged|flagged|starred|flagget|stjernemerket)\b"#

    fileprivate static func datePattern(_ phrase: String) -> String {
        #"\b(?:(?:from|fra)\s+)?"# + NSRegularExpression.escapedPattern(for: phrase) + #"\b"#
    }

    private static let unreadRegex = try? NSRegularExpression(pattern: unreadPattern, options: [.caseInsensitive])
    private static let attachmentRegex = try? NSRegularExpression(pattern: attachmentPattern, options: [.caseInsensitive])
    private static let flaggedRegex = try? NSRegularExpression(pattern: flaggedPattern, options: [.caseInsensitive])
    private static let cachedPDFRegex = try? NSRegularExpression(pattern: CachedPDFClause.pattern, options: [.caseInsensitive])
    private static let quotedSenderRegex = try? NSRegularExpression(
        pattern: senderPrefix + #""([^"]+)"(?=\s|$)"#,
        options: [.caseInsensitive]
    )
    private static let unquotedSenderRegex = try? NSRegularExpression(
        pattern: senderPrefix + "(" + emailPattern + #"|[\p{L}][\p{L}\p{M}'’-]*)(?=\s|$)"#,
        options: [.caseInsensitive]
    )
    private static let titleWordRegex = try? NSRegularExpression(
        pattern: #"^[\p{Lu}][\p{Ll}\p{M}'’-]+$"#
    )
    private static let nextTitleWordRegex = try? NSRegularExpression(
        pattern: #"^\s+([\p{Lu}][\p{Ll}\p{M}'’-]+)(?=\s|$)"#
    )
    private static let whitespaceRegex = try? NSRegularExpression(pattern: #"\s+"#)
    private static let compiledDatePresets: [(preset: MailSearchDatePreset, phrase: String, regex: NSRegularExpression)] =
        MailSearchDatePreset.allCases.flatMap { preset in
            preset.phrases.compactMap { phrase in
                guard let regex = try? NSRegularExpression(pattern: datePattern(phrase), options: [.caseInsensitive]) else {
                    return nil
                }
                return (preset, phrase, regex)
            }
        }

    private static let leadingFilterRegexes: [NSRegularExpression] = {
        let staticFilters = [unreadPattern, attachmentPattern, flaggedPattern]
        let dateFilters = MailSearchDatePreset.allCases.flatMap(\.phrases).map { datePattern($0) }
        return (staticFilters + dateFilters).compactMap {
            try? NSRegularExpression(pattern: #"^\s*(?:"# + $0 + ")", options: [.caseInsensitive])
        }
    }()

    static func plan(
        for text: String,
        folderID: Folder.ID? = nil,
        execution: SearchExecution,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> NaturalLanguageSearchPlan {
        let originalText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var workingText = originalText
        var query = SearchQuery(folderID: folderID, execution: execution)
        var parsedChips: [NaturalLanguageSearchChip] = []
        // Extract quoted sender clauses first so folder/date/filter keywords
        // inside quotes (e.g. `from "USA TODAY"`) are preserved verbatim.
        var parsedSender: String?
        if let quotedSenderParse = quotedSender(in: workingText) {
            parsedSender = quotedSenderParse.value
            workingText = quotedSenderParse.remainingText
        }

        let folderPhrase = SearchFolderPhrase.extract(from: &workingText)
        if let folderPhrase {
            parsedChips.append(.init(kind: .folder, label: folderPhrase.title, value: folderPhrase.text))
        }

        if let dateParse = dateRange(in: workingText, now: now, calendar: calendar) {
            query.dateRange = dateParse.range
            workingText = removingRegex(dateParse.regex, from: workingText)
            parsedChips.append(.init(
                kind: .date,
                label: String(format: String(localized: "Date: %@", bundle: .module), dateParse.matchedText),
                value: dateParse.matchedText
            ))
        }

        if parsedSender == nil, let senderParse = unquotedSender(in: workingText) {
            parsedSender = senderParse.value
            workingText = senderParse.remainingText
        }

        if let senderValue = parsedSender {
            query.from = senderValue
            parsedChips.append(.init(
                kind: .sender,
                label: String(format: String(localized: "From: %@", bundle: .module), senderValue),
                value: senderValue
            ))
        }

        if let unreadRegex, matchesRegex(unreadRegex, in: workingText) {
            query.isUnread = true
            workingText = removingRegex(unreadRegex, from: workingText)
            parsedChips.append(.init(
                kind: .unread,
                label: String(localized: "Unread", bundle: .module),
                value: "true"
            ))
        }

        if let attachmentRegex, matchesRegex(attachmentRegex, in: workingText) {
            query.hasAttachments = true
            workingText = removingRegex(attachmentRegex, from: workingText)
            parsedChips.append(.init(
                kind: .attachment,
                label: String(localized: "Has attachments", bundle: .module),
                value: "true"
            ))
        }

        if let flaggedRegex, matchesRegex(flaggedRegex, in: workingText) {
            query.isFlagged = true
            workingText = removingRegex(flaggedRegex, from: workingText)
            parsedChips.append(.init(
                kind: .flagged,
                label: String(localized: "Flagged", bundle: .module),
                value: "true"
            ))
        }

        if let cachedPDFRegex,
           let match = cachedPDFRegex.firstMatch(
               in: workingText,
               range: NSRange(workingText.startIndex ..< workingText.endIndex, in: workingText)
           ),
           let range = Range(match.range, in: workingText) {
            parsedChips.append(.init(kind: .cachedPDF, label: CachedPDFClause.title, value: String(workingText[range])))
            workingText.replaceSubrange(range, with: " ")
        }
        query.text = cleanedKeywordText(workingText)

        var chips: [NaturalLanguageSearchChip] = []
        chips.append(contentsOf: parsedChips)

        return NaturalLanguageSearchPlan(
            originalText: originalText,
            query: query,
            chips: chips,
            requiresAI: false,
            folderPhrase: folderPhrase
        )
    }

    static func inferredSender(
        from text: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let plan = plan(for: text, execution: .cacheOnly, now: now, calendar: calendar)
        return plan.query.from ?? plan.query.text
    }

    private static func dateRange(
        in text: String,
        now: Date,
        calendar: Calendar
    ) -> (range: ClosedRange<Date>, matchedText: String, regex: NSRegularExpression)? {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        for entry in compiledDatePresets where entry.regex.firstMatch(in: text, range: range) != nil {
            if let interval = entry.preset.interval(at: now, calendar: calendar) {
                return (interval.start ... interval.end.addingTimeInterval(-0.001), entry.phrase, entry.regex)
            }
        }
        return nil
    }

    private static func quotedSender(in text: String) -> (value: String, remainingText: String)? {
        guard let expression = quotedSenderRegex else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = expression.firstMatch(in: text, range: range),
              let fullRange = Range(match.range(at: 0), in: text),
              let valueRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        let value = String(text[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var remaining = text
        remaining.removeSubrange(fullRange)
        return (value.contains("@") ? value.lowercased() : value, cleanedKeywordText(remaining))
    }

    private static func startsWithFilterPhrase(_ tail: Substring) -> Bool {
        let candidate = String(tail)
        let range = NSRange(candidate.startIndex ..< candidate.endIndex, in: candidate)
        return leadingFilterRegexes.contains { $0.firstMatch(in: candidate, range: range) != nil }
    }

    private static func unquotedSender(in text: String) -> (value: String, remainingText: String)? {
        guard let expression = unquotedSenderRegex else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = expression.firstMatch(in: text, range: range),
              let fullRange = Range(match.range(at: 0), in: text),
              let firstValueRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        let firstWord = String(text[firstValueRange])
        var endIndex = fullRange.upperBound
        // Extend unquoted title-cased sender names up to 4 words, stopping before any
        // recognized filter phrase (e.g. `from Maya Is Unread`, `fra Maya Med Vedlegg`).
        if !firstWord.contains("@"),
           let titleWordRegex,
           matchesRegex(titleWordRegex, in: firstWord) {
            var extraWords = 0
            while extraWords < 3, let nextWordRegex = nextTitleWordRegex {
                let tail = text[endIndex...]
                guard !startsWithFilterPhrase(tail) else { break }
                let tailString = String(tail)
                let tailRange = NSRange(tailString.startIndex ..< tailString.endIndex, in: tailString)
                guard let nextMatch = nextWordRegex.firstMatch(in: tailString, range: tailRange),
                      let matchedSubrange = Range(nextMatch.range(at: 0), in: tailString)
                else { break }
                let distance = tailString.distance(from: tailString.startIndex, to: matchedSubrange.upperBound)
                endIndex = text.index(endIndex, offsetBy: distance)
                extraWords += 1
            }
        }
        let value = String(text[firstValueRange.lowerBound ..< endIndex])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var remaining = text
        remaining.removeSubrange(fullRange.lowerBound ..< endIndex)
        return (value.contains("@") ? value.lowercased() : value, cleanedKeywordText(remaining))
    }

    private static func matchesRegex(_ expression: NSRegularExpression, in text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)) != nil
    }

    private static func removingRegex(_ expression: NSRegularExpression, from text: String) -> String {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return expression.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: " "
        )
    }

    private static func cleanedKeywordText(_ text: String) -> String {
        let collapsed: String = if let whitespaceRegex {
            whitespaceRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex ..< text.endIndex, in: text),
                withTemplate: " "
            )
        } else {
            text
        }
        var words = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)

        while let trailing = words.split(separator: " ").last,
              ["from", "in", "during", "on", "with", "to"].contains(trailing.lowercased()) {
            words = words
                .dropLast(trailing.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return words
    }
}

/// Memoizes `MessageListSearchQueryPolicy.plan(...).chips` per list body.
/// Chip detection runs regexes over the search text and is read several
/// times per body evaluation, so the result is cached on the inputs that
/// can change it — including the calendar day, since relative-date phrases
/// resolve against "today".
final class MessageListSearchChipsCache {
    private struct Input: Equatable {
        let text: String
        let folderID: Folder.ID?
        let execution: SearchExecution
        let searchScope: SearchScope
        let dayStart: Date
    }

    private var lastInput: Input?
    private var lastChips: [NaturalLanguageSearchChip] = []

    func chips(
        text: String,
        folderID: Folder.ID?,
        execution: SearchExecution,
        searchScope: SearchScope,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [NaturalLanguageSearchChip] {
        let input = Input(
            text: text,
            folderID: folderID,
            execution: execution,
            searchScope: searchScope,
            dayStart: calendar.startOfDay(for: now)
        )
        if input != lastInput {
            lastInput = input
            lastChips = MessageListSearchQueryPolicy.plan(
                text: text,
                folderID: folderID,
                execution: execution,
                searchScope: searchScope,
                now: now,
                calendar: calendar
            ).chips
        }
        return lastChips
    }
}

/// Memoizes unified-inbox search-chip detection per body. The chip set is
/// read several times per body evaluation; it only depends on the trimmed
/// text, the search mode (saved search vs. live), the inbox folder, the
/// execution, and "today" for relative-date phrases.
final class UnifiedInboxSearchChipsCache {
    private struct Input: Equatable {
        let text: String
        let isSavedSearch: Bool
        let searchAllFolders: Bool
        let inboxFolderID: Folder.ID?
        let execution: SearchExecution
        let searchScope: SearchScope
        let dayStart: Date
    }

    private var lastInput: Input?
    private var lastChips: [NaturalLanguageSearchChip] = []

    func chips(
        text: String,
        isSavedSearch: Bool,
        searchAllFolders: Bool = false,
        inboxFolderID: Folder.ID?,
        execution: SearchExecution,
        searchScope: SearchScope = .all,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [NaturalLanguageSearchChip] {
        let input = Input(
            text: text,
            isSavedSearch: isSavedSearch,
            searchAllFolders: searchAllFolders,
            inboxFolderID: inboxFolderID,
            execution: execution,
            searchScope: searchScope,
            dayStart: calendar.startOfDay(for: now)
        )
        if input != lastInput {
            lastInput = input
            if isSavedSearch {
                lastChips = NaturalLanguageSearchPlanner.plan(
                    for: text,
                    execution: .cacheOnly,
                    now: now,
                    calendar: calendar
                ).chips
            } else if searchAllFolders {
                lastChips = MessageListSearchQueryPolicy.plan(
                    text: text,
                    folderID: nil,
                    execution: execution,
                    searchScope: searchScope,
                    now: now,
                    calendar: calendar
                ).chips
            } else {
                guard let inboxFolderID else {
                    lastChips = []
                    return lastChips
                }
                lastChips = UnifiedInboxSearchPolicy.searchPlan(
                    text: text,
                    inboxFolderID: inboxFolderID,
                    execution: execution,
                    now: now,
                    calendar: calendar
                ).chips
            }
        }
        return lastChips
    }
}

enum MessageListSearchQueryPolicy {
    static func plan(
        text: String,
        folderID: Folder.ID?,
        execution: SearchExecution,
        searchScope: SearchScope,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> NaturalLanguageSearchPlan {
        let parsedPlan = NaturalLanguageSearchPlanner.plan(
            for: text,
            folderID: folderID,
            execution: execution,
            now: now,
            calendar: calendar
        )
        var query = parsedPlan.query
        var chips = parsedPlan.chips

        switch searchScope {
        case .all:
            break
        case .from:
            let sender = query.from ?? NaturalLanguageSearchPlanner.inferredSender(
                from: text,
                now: now,
                calendar: calendar
            )
            query.from = sender
            query.text = ""
            chips.removeAll { $0.kind == .keyword || $0.kind == .sender }
            if !sender.isEmpty {
                chips.insert(
                    .init(kind: .sender, label: String(format: String(localized: "From: %@", bundle: .module), sender),
                          value: sender),
                    at: 0
                )
            }
        case .subject:
            let subject = query.text
            query.subject = subject
            query.text = ""
            chips.removeAll { $0.kind == .keyword || $0.kind == .subject }
            if !subject.isEmpty {
                chips.insert(
                    .init(kind: .subject, label: String(format: String(localized: "Subject: %@", bundle: .module), subject),
                          value: subject),
                    at: 0
                )
            }
        case .hasAttachment:
            query.hasAttachments = true
            if !chips.contains(where: { $0.kind == .attachment }) {
                chips.append(.init(
                    kind: .attachment,
                    label: String(localized: "Has attachments", bundle: .module),
                    value: "true"
                ))
            }
        case .unread:
            query.isUnread = true
            if !chips.contains(where: { $0.kind == .unread }) {
                chips.append(.init(kind: .unread, label: String(localized: "Unread", bundle: .module), value: "true"))
            }
        }

        return NaturalLanguageSearchPlan(
            originalText: parsedPlan.originalText,
            query: query,
            chips: chips,
            requiresAI: parsedPlan.requiresAI,
            folderPhrase: parsedPlan.folderPhrase
        )
    }

    static func query(
        text: String,
        folderID: Folder.ID?,
        execution: SearchExecution,
        searchScope: SearchScope,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SearchQuery {
        plan(
            text: text,
            folderID: folderID,
            execution: execution,
            searchScope: searchScope,
            now: now,
            calendar: calendar
        ).query
    }
}

extension UnifiedInboxSearchPolicy {
    static func searchPlan(
        text: String,
        inboxFolderID: Folder.ID,
        execution: SearchExecution,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> NaturalLanguageSearchPlan {
        NaturalLanguageSearchPlanner.plan(
            for: text,
            folderID: inboxFolderID,
            execution: execution,
            now: now,
            calendar: calendar
        )
    }
}

enum NaturalLanguageSearchChipEditing {
    static func removing(
        _ chip: NaturalLanguageSearchChip,
        from text: String
    ) -> String {
        switch chip.kind {
        case .folder:
            return removingFolderOutsideQuotedSender(matching: chip.value, from: text)
        case .cachedPDF:
            let tokens = chip.value.split(whereSeparator: \.isWhitespace)
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = #"(?<!\S)"# + tokens.joined(separator: #"\s+"#) + #"(?=\s|$)"#
            return removingPatternOutsideQuotedSender(pattern, from: text)
        case .keyword, .subject:
            return removingLiteral(chip.value, from: text)
        case .sender:
            let escaped = NSRegularExpression.escapedPattern(for: chip.value)
            return removingPattern(
                NaturalLanguageSearchPlanner.senderPrefix
                    + #"(?:"\s*"# + escaped + #"\s*"|"# + escaped + #")(?=\s|$)"#,
                from: text
            )
        case .date:
            return removingPatternOutsideQuotedSender(NaturalLanguageSearchPlanner.datePattern(chip.value), from: text)
        case .unread:
            return removingPatternOutsideQuotedSender(NaturalLanguageSearchPlanner.unreadPattern, from: text)
        case .attachment:
            return removingPatternOutsideQuotedSender(NaturalLanguageSearchPlanner.attachmentPattern, from: text)
        case .flagged:
            return removingPatternOutsideQuotedSender(NaturalLanguageSearchPlanner.flaggedPattern, from: text)
        }
    }

    private static func removingFolderOutsideQuotedSender(matching expectedText: String, from text: String) -> String {
        let normalizedExpected = cleaned(expectedText).lowercased()
        let quotedSenderPattern = NaturalLanguageSearchPlanner.senderPrefix + #""[^"]+"(?=\s|$)"#
        if let quotedExpr = try? NSRegularExpression(pattern: quotedSenderPattern, options: [.caseInsensitive]),
           let match = quotedExpr.firstMatch(
               in: text,
               range: NSRange(text.startIndex ..< text.endIndex, in: text)
           ),
           let quotedRange = Range(match.range(at: 0), in: text) {
            var prefix = String(text[..<quotedRange.lowerBound])
            let preserved = String(text[quotedRange])
            var suffix = String(text[quotedRange.upperBound...])
            if let prefixPhrase = SearchFolderPhrase.extract(from: &prefix),
               cleaned(prefixPhrase.text).lowercased() == normalizedExpected {
                return [cleaned(prefix), preserved, cleaned(suffix)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            if let suffixPhrase = SearchFolderPhrase.extract(from: &suffix),
               cleaned(suffixPhrase.text).lowercased() == normalizedExpected {
                return [cleaned(prefix), preserved, cleaned(suffix)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            return text
        }
        var edited = text
        guard let phrase = SearchFolderPhrase.extract(from: &edited),
              cleaned(phrase.text).lowercased() == normalizedExpected
        else { return text }
        return cleaned(edited)
    }

    private static func removingPatternOutsideQuotedSender(_ pattern: String, from text: String) -> String {
        let quotedSenderPattern = NaturalLanguageSearchPlanner.senderPrefix + #""[^"]+"(?=\s|$)"#
        guard let quotedExpr = try? NSRegularExpression(pattern: quotedSenderPattern, options: [.caseInsensitive]),
              let match = quotedExpr.firstMatch(
                  in: text,
                  range: NSRange(text.startIndex ..< text.endIndex, in: text)
              ),
              let quotedRange = Range(match.range(at: 0), in: text)
        else {
            return removingPattern(pattern, from: text)
        }
        let prefix = String(text[..<quotedRange.lowerBound])
        let preserved = String(text[quotedRange])
        let suffix = String(text[quotedRange.upperBound...])
        let editedPrefix = removingPattern(pattern, from: prefix)
        let editedSuffix = removingPattern(pattern, from: suffix)
        return [editedPrefix, preserved, editedSuffix]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func removingLiteral(_ literal: String, from text: String) -> String {
        guard !literal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return cleaned(text)
        }
        return removingPattern(NSRegularExpression.escapedPattern(for: literal), from: text)
    }

    private static func removingPattern(_ pattern: String, from text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return cleaned(text)
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        let edited = expression.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: " "
        )
        return cleaned(edited)
    }

    private static func cleaned(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
