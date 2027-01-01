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
import Foundation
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

    @Test("removing an account says what leaves the device and that the server keeps its mail")
    func removalMessageWithoutLinkedSources() {
        #expect(AccountsSectionPresentation.removalMessage(.init())
            ==
            "Brev removes this account. Text from attachments can remain in search. To clear it first, go to Storage. Nothing is deleted from the server.")
    }

    @Test("it names the calendars and contacts that go with the account, in plain words")
    func removalMessageNamesLinkedSources() {
        let sources = [PIMSourceKind.calendar, .contacts].map { kind in
            PIMSource(
                id: kind.rawValue, kind: kind, provider: .google, linkedAccountID: "acct-1", displayName: "\(kind) (Google)"
            )
        }

        let message = AccountsSectionPresentation.removalMessage(.init(linkedSources: sources))

        #expect(message.contains("Text from attachments can remain in search."))
        #expect(message.contains("Nothing is deleted from the server"))
        // Foundation localises the conjunction using the system locale.
        let list = ["Calendar", "Contacts"].formatted(.list(type: .and))
        #expect(message.contains("also has \(list)."))
        #expect(!message.contains("Google"))
        #expect(!message.contains("synced"))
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

@Suite("Changes that didn't go through")
@MainActor
struct FailedChangesPresentationTests {
    @Test("an account says nothing about refused changes while there are none")
    func summary() {
        #expect(FailedChangesSection.summary(count: 0) == nil)
        #expect(FailedChangesSection.summary(count: 1) != nil)
        #expect(FailedChangesSection.summary(count: 3) != FailedChangesSection.summary(count: 1))
    }
}
