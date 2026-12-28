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
@testable import BrevSettings
import Testing

@Suite("AccountsSectionPresentation")
struct AccountsSectionPresentationTests {
    private static func source(_ kind: PIMSourceKind, of accountID: String = "acct-1", isOn: Bool = true) -> PIMSource {
        PIMSource(
            id: "\(accountID)-\(kind.rawValue)",
            kind: kind,
            provider: .google,
            linkedAccountID: accountID,
            displayName: "Google",
            syncEnabled: isOn
        )
    }

    @Test("the line under an account says what it is used for")
    func detailNamesUses() {
        let account = BrevAccount(id: "acct-1", displayName: "Work", emailAddress: "work@example.org")
        #expect(AccountsSectionPresentation.detail(for: account, sources: []) == "work@example.org · Mail")
        // In a fixed order, without what is switched off or belongs to another account.
        #expect(AccountsSectionPresentation.detail(for: account, sources: [
            Self.source(.tasks, isOn: false),
            Self.source(.contacts),
            Self.source(.calendar),
            Self.source(.tasks, of: "acct-2")
        ]) == "work@example.org · Mail, Calendar, Contacts")
    }

    @Test("an account without a name doesn't repeat its address")
    func detailWithoutName() {
        let account = BrevAccount(id: "acct-1", displayName: "", emailAddress: "work@example.org")
        #expect(AccountsSectionPresentation.title(for: account) == "work@example.org")
        #expect(AccountsSectionPresentation.detail(for: account, sources: []) == "Mail")
    }

    @Test("removal message keeps the single-line copy without linked sources")
    func removalMessageWithoutLinkedSources() {
        let message = AccountsSectionPresentation.removalMessage(.init())

        #expect(message == "Brev removes this account from the local app. Server mail is not deleted.")
    }

    @Test("removal message names linked sources and the draft/cache contract")
    func removalMessageNamesLinkedSources() {
        let sources = [
            PIMSource(
                id: "cal",
                kind: .calendar,
                provider: .google,
                linkedAccountID: "acct-1",
                displayName: "Calendar (Google)"
            ),
            PIMSource(
                id: "contacts",
                kind: .contacts,
                provider: .google,
                linkedAccountID: "acct-1",
                displayName: "Contacts (Google)"
            ),
        ]

        let message = AccountsSectionPresentation.removalMessage(.init(linkedSources: sources))

        #expect(message.contains("Calendar (Google), Contacts (Google)"))
        #expect(message.contains("unsent drafts"))
        #expect(message.contains("provider data is never deleted"))
        #expect(!message.contains("unsynced"))
    }
}

@Suite("AccountMailboxSelectionPresentation")
struct AccountMailboxSelectionPresentationTests {
    private let first = MailSourceID(accountID: "acct-1", mailboxID: "first")
    private let second = MailSourceID(accountID: "acct-1", mailboxID: "second")

    @Test("empty preferences enable all mailboxes and choose first default")
    func emptyPreferencesEnableAllMailboxes() {
        let presentation = AccountMailboxSelectionPresentation.row(
            sourceID: first,
            availableSourceIDs: [first, second],
            preferences: .defaults
        )

        #expect(presentation == AccountMailboxRowPresentation(
            isEnabled: true,
            canToggle: true,
            isDefault: true
        ))
    }

    @Test("last enabled mailbox cannot be toggled off")
    func lastEnabledMailboxCannotBeToggledOff() {
        let presentation = AccountMailboxSelectionPresentation.row(
            sourceID: first,
            availableSourceIDs: [first, second],
            preferences: MailboxSourcePreferences(
                enabledSourceIDs: [first],
                defaultSourceID: first
            )
        )

        #expect(presentation.canToggle == false)
        #expect(presentation.isDefault)
    }

    @Test("a mailbox that is off can be turned on again and is not the default")
    func disabledMailboxCanBeReenabled() {
        let presentation = AccountMailboxSelectionPresentation.row(
            sourceID: second,
            availableSourceIDs: [first, second],
            preferences: MailboxSourcePreferences(
                enabledSourceIDs: [first],
                defaultSourceID: first
            )
        )

        #expect(presentation.isEnabled == false)
        #expect(presentation.canToggle)
        #expect(presentation.isDefault == false)
    }
}

@Suite("ConflictReviewPresentation")
struct ConflictReviewPresentationTests {
    @Test("zero conflicts → button hidden (title is nil)")
    func zeroConflictsHidesButton() {
        #expect(ConflictReviewPresentation.reviewButtonTitle(conflictCount: 0) == nil)
    }

    @Test("one conflict → singular title")
    func oneConflictSingularTitle() {
        #expect(ConflictReviewPresentation.reviewButtonTitle(conflictCount: 1) == "Review 1 conflict")
    }

    @Test("multiple conflicts → plural title")
    func multipleConflictsPluralTitle() {
        #expect(ConflictReviewPresentation.reviewButtonTitle(conflictCount: 3) == "Review 3 conflicts")
    }

    @Test("large count formats correctly")
    func largeCountFormatsCorrectly() {
        #expect(ConflictReviewPresentation.reviewButtonTitle(conflictCount: 100) == "Review 100 conflicts")
    }
}
