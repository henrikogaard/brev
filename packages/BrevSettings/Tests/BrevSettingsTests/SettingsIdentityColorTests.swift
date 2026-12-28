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
@testable import BrevSettings
import BrevThemes
import Testing

@Suite("Settings identity colours (#405)")
struct SettingsIdentityColorTests {
    private let sources = [
        MailSourceID(accountID: "personal", mailboxID: "main"),
        MailSourceID(accountID: "work", mailboxID: "main"),
        MailSourceID(accountID: "work", mailboxID: "shared")
    ]

    @Test("each page about mail and AI has its own colour, and the rest stay neutral")
    func pageColours() {
        let neutral: Set<SettingsPage> = [.storage, .general, .developer]
        let colourful = SettingsPage.allCases.filter { !neutral.contains($0) }
        let colours = colourful.compactMap(\.identityColor)
        #expect(colours.count == colourful.count)
        #expect(Set(colours).count == colours.count)
        for page in neutral {
            #expect(page.identityColor == nil)
        }
    }

    @Test("an account badge has the colour its first mailbox has in the mail sidebar")
    func accountBadgeFollowsSidebar() {
        for accountID in ["personal", "work"] {
            let first = sources.first { $0.accountID == accountID }!
            #expect(
                SettingsAccountColorPolicy.category(accountID: accountID, orderedSourceIDs: sources)
                    == MailIdentityColorPolicy.sourceCategory(sourceID: first, orderedSourceIDs: sources)
            )
        }
    }

    @Test("a mailbox badge has that mailbox's own colour")
    func mailboxBadgeFollowsSidebar() {
        let shared = sources[2]
        #expect(
            SettingsAccountColorPolicy.category(accountID: "work", sourceID: shared, orderedSourceIDs: sources)
                == MailIdentityColorPolicy.sourceCategory(sourceID: shared, orderedSourceIDs: sources)
        )
    }

    @Test("a single or unknown account is blue")
    func fallbackColour() {
        #expect(SettingsAccountColorPolicy.category(accountID: "personal", orderedSourceIDs: [sources[0]]) == .blue)
        #expect(SettingsAccountColorPolicy.category(accountID: "missing", orderedSourceIDs: sources) == .blue)
    }

    @Test("hiding a mailbox in the sidebar keeps the colours of the ones still shown")
    func hiddenMailboxesComeLast() {
        let boxes = sources.map { source in
            let email = "\(source.accountID)@example.com"
            return SettingsMailbox(
                account: BrevAccount(id: source.accountID, displayName: source.accountID, emailAddress: email),
                mailbox: Mailbox(id: source.mailboxID, email: email, displayName: source.accountID),
                folders: []
            )
        }
        let shown = [sources[1], sources[2]]
        let context = SettingsMailboxContext(mailboxes: boxes, sidebarSourceIDs: shown)

        #expect(context.colorOrder == [sources[1], sources[2], sources[0]])
        #expect(
            SettingsAccountColorPolicy.category(accountID: "work", orderedSourceIDs: context.colorOrder)
                == MailIdentityColorPolicy.sourceCategory(sourceID: sources[1], orderedSourceIDs: shown)
        )
        #expect(SettingsMailboxContext(mailboxes: boxes).colorOrder == sources)
    }
}
