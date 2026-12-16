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

struct RecipientAutocompleteSuggestion: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let email: String
    let source: RecipientAutocompleteSource
    /// Provider/source display name when the lookup carried one
    /// (#10); falls back to the generic source label.
    let resultSourceLabel: String?

    var sourceLabel: String { resultSourceLabel ?? source.label }
}

enum RecipientAutocompleteSource: Equatable {
    case appleContacts
    case recentRecipients
    case cardDAV

    var label: String {
        switch self {
        case .appleContacts: return String(localized: "Contacts", bundle: .module)
        case .recentRecipients: return String(localized: "Recent", bundle: .module)
        case .cardDAV: return "CardDAV"
        }
    }
}

struct RecipientAutocompleteCandidate {
    let result: ContactLookupResult
    let source: RecipientAutocompleteSource
    var previouslySentTo = false

    /// Rank before truncation. Equal scores retain provider order and recency.
    func priority(matching query: String) -> Int {
        let email = result.email.lowercased()
        let name = result.displayName?.lowercased() ?? ""
        let exact = email == query || email.hasPrefix(query + "@") || name == query
        let prefix = email.hasPrefix(query) || name.hasPrefix(query)
        let saved = source != .recentRecipients
        let named = !name.isEmpty && name != email
        return (exact ? 16 : 0) + (saved ? 8 : 0) + (previouslySentTo ? 4 : 0)
            + (named ? 2 : 0) + (prefix ? 1 : 0)
    }
}

/// Identical searches in different address rows are distinct interactions.
struct ComposeRecipientSearch: Equatable {
    let field: ComposeFocusField
    let query: ContactLookupQuery
    let historyLoaded: Bool

    init?(focus: ComposeFocusField?, to: String, cc: String, bcc: String, source: MailSourceID, historyLoaded: Bool) {
        guard let focus else { return nil }
        let input: String
        switch focus {
        case .to: input = to
        case .cc: input = cc
        case .bcc: input = bcc
        case .subject, .body: return nil
        }
        guard let query = ComposeRecipientAutocomplete.query(text: input, sourceID: source) else { return nil }
        field = focus
        self.query = query
        self.historyLoaded = historyLoaded
    }
}

/// Rows are interactive only while the field still represents the lookup that produced them.
struct RecipientSuggestionBatch {
    let request: ContactLookupQuery
    let rows: [RecipientAutocompleteSuggestion]

    func visible(input: String, sourceID: MailSourceID) -> [RecipientAutocompleteSuggestion] {
        ComposeRecipientAutocomplete.query(text: input, sourceID: sourceID) == request ? rows : []
    }
}

enum ComposeRecipientAutocomplete {
    static let minimumQueryLength = 2
    static let maxSuggestions = 8

    static func contactLookup(
        backend: any MailBackend, session: (any ContactLookupProviding)?
    ) -> (any ContactLookupProviding)? {
        if let provider = backend.extensionService(ContactLookupProviding.self) { return provider }
        guard backend.account.backendIdentifier != BrevAccount.demoBackendIdentifier else { return nil }
        return session
    }

    /// Keep a keyboard-selected recent address reachable when a higher-priority source fills the list.
    static func preservingHighlight(
        _ selected: RecipientAutocompleteSuggestion?, in rows: [RecipientAutocompleteSuggestion]
    ) -> [RecipientAutocompleteSuggestion] {
        guard let selected, !rows.isEmpty,
              !rows.contains(where: { $0.email.caseInsensitiveCompare(selected.email) == .orderedSame })
        else { return rows }
        return Array(rows.prefix(maxSuggestions - 1)) + [selected]
    }

    /// A stale response or an empty intermediate source leaves the current menu in place.
    static func updatedSuggestions(
        for request: ContactLookupQuery, input: String, sourceID: MailSourceID,
        candidates: [RecipientAutocompleteCandidate], recipients: [String], isFinal: Bool
    ) -> [RecipientAutocompleteSuggestion]? {
        guard query(text: input, sourceID: sourceID) == request else { return nil }
        let needle = request.text.lowercased()
        let ranked = candidates.filter { $0.result.sourceID == sourceID }
            .map { ($0, $0.priority(matching: needle)) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        let rows = suggestions(from: ranked, existingRecipients: recipients)
        return isFinal || !rows.isEmpty ? rows : nil
    }

    static func shouldLookup(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).count >= minimumQueryLength
    }

    static func suggestions(
        from results: [ContactLookupResult],
        existingRecipients: [String],
        limit: Int = maxSuggestions
    ) -> [RecipientAutocompleteSuggestion] {
        suggestions(
            from: results.map {
                RecipientAutocompleteCandidate(result: $0, source: .cardDAV)
            },
            existingRecipients: existingRecipients,
            limit: limit
        )
    }

    static func suggestions(
        from candidates: [RecipientAutocompleteCandidate],
        existingRecipients: [String],
        limit: Int = maxSuggestions
    ) -> [RecipientAutocompleteSuggestion] {
        let existing = Set(existingRecipients.map { $0.lowercased() })
        var seen = Set<String>()
        let mapped = candidates.compactMap { candidate -> RecipientAutocompleteSuggestion? in
            let result = candidate.result
            let email = result.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard RecipientAddressValidator.isLikelyEmailAddress(email) else { return nil }
            let normalized = email.lowercased()
            guard !existing.contains(normalized), !seen.contains(normalized) else { return nil }
            seen.insert(normalized)
            let name = result.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty {
                return RecipientAutocompleteSuggestion(
                    id: result.id,
                    title: name,
                    subtitle: email,
                    email: email,
                    source: candidate.source,
                    resultSourceLabel: result.sourceLabel
                )
            }
            return RecipientAutocompleteSuggestion(
                id: result.id,
                title: email,
                subtitle: String(localized: "Contact", bundle: .module),
                email: email,
                source: candidate.source,
                resultSourceLabel: result.sourceLabel
            )
        }
        return Array(mapped.prefix(max(0, limit)))
    }

    /// Converts a provider lookup into optional suggestions without hiding local results on failure.
    @MainActor
    static func providerCandidates(
        _ load: () async throws -> [ContactLookupResult]
    ) async -> [RecipientAutocompleteCandidate] {
        do {
            let results = try await load()
            return results.map {
                RecipientAutocompleteCandidate(result: $0, source: .cardDAV)
            }
        } catch {
            return []
        }
    }

    static func query(
        text: String,
        sourceID: MailSourceID,
        limit: Int = maxSuggestions
    ) -> ContactLookupQuery? {
        guard shouldLookup(text) else { return nil }
        return ContactLookupQuery(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceID: sourceID,
            limit: limit
        )
    }
}
