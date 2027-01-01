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

/// Removing an account or signing out deletes drafts and queued changes that never
/// reached the server, so both dialogs count them first.
@Suite("Unsynced changes in account dialogs")
@MainActor
struct AccountUnsyncedChangesTests {
    private static let calendar = PIMSource(
        id: "cal", kind: .calendar, provider: .google, linkedAccountID: "acct-1", displayName: "Calendar (Google)"
    )
    private static let removal = "Brev removes this account. Text from attachments can remain in search."
        + " To clear it first, go to Storage. Nothing is deleted from the server."
    private static let signOut = "You will need to sign in again to read this account's mail in Brev."
    private static let otherDevices = " If you use Brev with this Google account on other devices,"
        + " you may need to sign in again there."
    private static let mailKey = "%lld mail drafts and changes exist only on this device and will be lost."
    private static let sourceKey = "%lld unsynced calendar, contact and task changes will be lost."

    @Test("removing an account without linked sources still says what is lost")
    func removalWithoutLinkedSources() {
        #expect(AccountsSectionPresentation.removalMessage(.init(unsyncedChanges: .init(mail: 2)))
            == Self.removal + " 2 mail drafts and changes exist only on this device and will be lost.")
        #expect(AccountsSectionPresentation.removalMessage(.init()) == Self.removal)
    }

    @Test("removing an account with linked sources counts mail and source changes")
    func removalWithLinkedSources() {
        let message = AccountsSectionPresentation.removalMessage(
            .init(linkedSources: [Self.calendar], unsyncedChanges: .init(mail: 2, linkedSources: 3))
        )
        #expect(message.contains("The account also has Calendar."))
        #expect(message.hasSuffix(" 2 mail drafts and changes exist only on this device and will be lost."
                + " 3 unsynced calendar, contact and task changes will be lost."))
    }

    @Test("signing out names the same losses as removing the account")
    func signOutNamesLosses() {
        #expect(AccountsSectionPresentation.signOutMessage(.init()) == Self.signOut)
        #expect(AccountsSectionPresentation.signOutMessage(.init(linkedSources: [Self.calendar]))
            == Self.signOut + " Linked calendars, contacts and tasks stay on this device as read-only copies.")
        #expect(AccountsSectionPresentation.signOutMessage(.init(unsyncedChanges: .init(mail: 4, linkedSources: 2)))
            == Self.signOut + " 4 mail drafts and changes exist only on this device and will be lost."
            + " 2 unsynced calendar, contact and task changes will be lost.")
    }

    @Test("both dialogs say that a Google account may be signed out on other devices")
    func googleAccountsNameOtherDevices() {
        let lost = " 2 mail drafts and changes exist only on this device and will be lost."
        #expect(AccountsSectionPresentation.removalMessage(
            .init(affectsOtherDevices: true, unsyncedChanges: .init(mail: 2))
        ) == Self.removal + Self.otherDevices + lost)
        #expect(AccountsSectionPresentation.removalMessage(
            .init(linkedSources: [Self.calendar], affectsOtherDevices: true, unsyncedChanges: .init(mail: 2))
        ).hasSuffix("no longer updated." + Self.otherDevices + lost))
        #expect(AccountsSectionPresentation.signOutMessage(
            .init(affectsOtherDevices: true, unsyncedChanges: .init(mail: 2))
        )
            == Self.signOut + Self.otherDevices + lost)
    }

    @Test("the counts come from the account's backend and its linked sources")
    func countsComeFromTheAccount() async {
        let backend = SampleMailBackend()
        backend.unsyncedChanges = 5
        let changes = await AccountUnsyncedChanges.load(backend: backend, linkedSources: [Self.calendar]) { ids in
            #expect(ids == ["cal"])
            return 3
        }
        #expect(changes == .init(mail: 5, linkedSources: 3))
    }

    @Test("an account that is not running gets a warning instead of a count of zero")
    func stoppedAccountWarns() async {
        let changes = await AccountUnsyncedChanges.load(backend: nil, linkedSources: []) { _ in 0 }
        #expect(changes.mail == nil)
        #expect(AccountsSectionPresentation.signOutMessage(.init(unsyncedChanges: changes)) == Self.signOut
            + " Brev can't count this account's unsynced mail right now."
            + " Drafts and changes that exist only on this device will be lost.")
    }

    @Test("the counts have a singular and a plural form in both languages")
    func pluralForms() throws {
        let expected = [
            Self.mailKey: [
                "en": ["one": "%lld mail draft or change exists only on this device and will be lost.", "other": Self.mailKey],
                "nb": [
                    "one": "%lld e-postutkast eller -endring finnes bare på denne enheten og går tapt.",
                    "other": "%lld e-postutkast og -endringer finnes bare på denne enheten og går tapt."
                ]
            ],
            Self.sourceKey: [
                "en": ["one": "%lld unsynced calendar, contact or task change will be lost.", "other": Self.sourceKey],
                "nb": [
                    "one": "%lld usynkronisert endring i kalender, kontakter eller oppgaver går tapt.",
                    "other": "%lld usynkroniserte endringer i kalender, kontakter og oppgaver går tapt."
                ]
            ]
        ]
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrevSettings/Resources/Localizable.xcstrings")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any]
        let strings = try #require(root?["strings"] as? [String: Any])
        for (key, languages) in expected {
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            for (language, forms) in languages {
                let variations = (localizations?[language] as? [String: Any])?["variations"] as? [String: Any]
                let plural = try #require(variations?["plural"] as? [String: Any], "\(language): \(key)")
                #expect(plural.compactMapValues {
                    (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                } == forms, "\(language): \(key)")
            }
        }
    }
}
