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
@testable import BrevMail
import Testing

@Suite("ComposeRecipientAutocomplete")
struct ComposeRecipientAutocompleteTests {
    @Test("switching fields with the same query or finishing the history load refreshes suggestions")
    func lookupIdentity() throws {
        let source = MailSourceID(accountID: "a", mailboxID: "primary")
        func search(_ field: ComposeFocusField?, loaded: Bool = true) -> ComposeRecipientSearch? {
            ComposeRecipientSearch(focus: field, to: "To", cc: "Ada", bcc: "Ada", source: source, historyLoaded: loaded)
        }
        #expect(try #require(search(.bcc)).query.text == "Ada")
        #expect(search(.cc) != search(.bcc))
        #expect(search(.bcc, loaded: false) != search(.bcc))
        #expect(search(.subject) == nil && search(.body) == nil && search(nil) == nil)
    }

    @Test("cached contacts and direct matches survive a full page of recent aliases")
    func ranksBeforeLimiting() throws {
        let source = MailSourceID(accountID: "a", mailboxID: "a")
        let request = try #require(ComposeRecipientAutocomplete.query(text: "henr", sourceID: source))
        func candidate(_ email: String, name: String? = nil,
                       sourceType: RecipientAutocompleteSource = .recentRecipients) -> RecipientAutocompleteCandidate {
            RecipientAutocompleteCandidate(
                result: ContactLookupResult(id: email, displayName: name, email: email, sourceID: source),
                source: sourceType
            )
        }
        var candidates = (0 ..< 12).map { candidate("henrik+qa-\($0)@example.org") }
        candidates += [
            candidate("henry@example.org", name: "Henry"),
            candidate("HENRIK+qa-1@example.org", name: "Henrik", sourceType: .cardDAV),
            candidate("henr@example.org")
        ]
        var sent = candidate("henri@example.org")
        sent.previouslySentTo = true
        candidates.append(sent)
        let rows = try #require(ComposeRecipientAutocomplete.updatedSuggestions(
            for: request, input: "henr", sourceID: source, candidates: candidates, recipients: [], isFinal: true
        ))
        #expect(rows.count == 8)
        #expect(rows.prefix(4).map(\.title) == ["henr@example.org", "Henrik", "henri@example.org", "Henry"])
        #expect(rows[1].source == .cardDAV)
        #expect(Set(rows.map { $0.email.lowercased() }).count == rows.count)
    }

    @Test("late suggestion stages respect the live query, sender and committed addresses")
    func progressiveLookup() throws {
        let source = MailSourceID(accountID: "a", mailboxID: "a")
        let other = MailSourceID(accountID: "b", mailboxID: "b")
        let request = try #require(ComposeRecipientAutocomplete.query(text: "ad", sourceID: source))
        let ada = RecipientAutocompleteCandidate(
            result: ContactLookupResult(id: "ada", displayName: "Ada", email: "ada@example.org", sourceID: source),
            source: .recentRecipients
        )
        func update(_ input: String, _ source: MailSourceID, _ candidates: [RecipientAutocompleteCandidate],
                    recipients: [String] = [], final: Bool = false) -> [String]? {
            ComposeRecipientAutocomplete.updatedSuggestions(for: request, input: input, sourceID: source,
                                                            candidates: candidates, recipients: recipients, isFinal: final)?
                .map(\.email)
        }
        let batch = RecipientSuggestionBatch(
            request: request, rows: ComposeRecipientAutocomplete.suggestions(from: [ada], existingRecipients: [])
        )
        #expect(batch.visible(input: "ad", sourceID: source).count == 1)
        #expect(batch.visible(input: "bo", sourceID: source).isEmpty)
        #expect(batch.visible(input: "ad", sourceID: other).isEmpty)
        #expect(update("ad", source, []) == nil)
        #expect(update("ad", source, [ada]) == ["ada@example.org"])
        #expect(update("", source, [ada], final: true) == nil)
        #expect(update("ada", source, [ada], final: true) == nil)
        #expect(update("ad", other, [ada], final: true) == nil)
        #expect(update("ad", source, [ada], recipients: ["ADA@example.org"], final: true)?.isEmpty == true)
    }

    @Test("short queries do not trigger lookup")
    func shortQueriesDoNotTriggerLookup() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")

        #expect(ComposeRecipientAutocomplete.query(text: "a", sourceID: sourceID) == nil)
        #expect(ComposeRecipientAutocomplete.query(text: " ad ", sourceID: sourceID)?.text == "ad")
    }

    @Test("suggestions remove duplicates existing recipients and invalid emails")
    func suggestionsRemoveDuplicatesExistingRecipientsAndInvalidEmails() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let results = [
            ContactLookupResult(id: "1", displayName: "Ada Lovelace", email: "ada@example.org", sourceID: sourceID),
            ContactLookupResult(id: "2", displayName: "Ada Duplicate", email: "ADA@example.org", sourceID: sourceID),
            ContactLookupResult(id: "3", displayName: "Grace Hopper", email: "grace@example.org", sourceID: sourceID),
            ContactLookupResult(id: "4", displayName: "Broken", email: "not-an-email", sourceID: sourceID)
        ]

        let suggestions = ComposeRecipientAutocomplete.suggestions(
            from: results,
            existingRecipients: ["grace@example.org"]
        )

        #expect(suggestions.map(\.email) == ["ada@example.org"])
        #expect(suggestions.first?.title == "Ada Lovelace")
        #expect(suggestions.first?.subtitle == "ada@example.org")
    }

    @Test("suggestions fall back to email title when display name is missing")
    func suggestionsFallbackToEmailTitle() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let suggestions = ComposeRecipientAutocomplete.suggestions(
            from: [
                ContactLookupResult(id: "1", email: "solo@example.org", sourceID: sourceID)
            ],
            existingRecipients: []
        )

        #expect(suggestions.first?.title == "solo@example.org")
        #expect(suggestions.first?.subtitle == "Contact")
    }

    @Test("suggestions preserve source priority while removing duplicate addresses")
    func suggestionsPreserveSourcePriorityWhileRemovingDuplicateAddresses() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let suggestions = ComposeRecipientAutocomplete.suggestions(
            from: [
                RecipientAutocompleteCandidate(
                    result: ContactLookupResult(
                        id: "apple-ada",
                        displayName: "Ada Lovelace",
                        email: "ada@example.org",
                        sourceID: sourceID
                    ),
                    source: .appleContacts
                ),
                RecipientAutocompleteCandidate(
                    result: ContactLookupResult(
                        id: "recent-ada",
                        displayName: "Ada Recent",
                        email: "ADA@example.org",
                        sourceID: sourceID
                    ),
                    source: .recentRecipients
                ),
                RecipientAutocompleteCandidate(
                    result: ContactLookupResult(
                        id: "recent-grace",
                        displayName: "Grace Hopper",
                        email: "grace@example.org",
                        sourceID: sourceID
                    ),
                    source: .recentRecipients
                )
            ],
            existingRecipients: []
        )

        #expect(suggestions.map(\.email) == ["ada@example.org", "grace@example.org"])
        #expect(suggestions.map(\.source) == [.appleContacts, .recentRecipients])
        #expect(suggestions.first?.sourceLabel == "Contacts")
        #expect(suggestions.last?.sourceLabel == "Recent")
    }

    @Test("enrichment keeps the keyboard selection even when a local result falls below the limit")
    func retainsHighlightedRecipient() throws {
        let source = MailSourceID(accountID: "a", mailboxID: "a")
        let candidates = (0 ... 8).map {
            ContactLookupResult(id: String($0), email: "person\($0)@example.org", sourceID: source)
        }
        let first = ComposeRecipientAutocomplete.suggestions(from: [candidates[8]], existingRecipients: []).first
        let enriched = ComposeRecipientAutocomplete.suggestions(from: candidates, existingRecipients: [])
        let displayed = ComposeRecipientAutocomplete.preservingHighlight(first, in: enriched)
        #expect(displayed.count == 8)
        #expect(displayed.last == first)
        #expect(ComposeRecipientAutocomplete.preservingHighlight(enriched.first, in: enriched) == enriched)
        #expect(ComposeRecipientAutocomplete.preservingHighlight(first, in: []).isEmpty)
    }

    @Test("provider lookup failures leave local candidates available")
    @MainActor
    func providerLookupFailuresLeaveLocalCandidatesAvailable() async {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let providerCandidates = await ComposeRecipientAutocomplete.providerCandidates {
            throw TestProviderError.unavailable
        }
        let suggestions = ComposeRecipientAutocomplete.suggestions(
            from: [
                RecipientAutocompleteCandidate(
                    result: ContactLookupResult(
                        id: "recent-grace",
                        displayName: "Grace Hopper",
                        email: "grace@example.org",
                        sourceID: sourceID
                    ),
                    source: .recentRecipients
                )
            ] + providerCandidates,
            existingRecipients: []
        )

        #expect(suggestions.map(\.email) == ["grace@example.org"])
    }

    private enum TestProviderError: Error {
        case unavailable
    }
}
