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

@Suite("MailRootAccountEventPolicy")
struct MailRootAccountEventPolicyTests {
    @Test("outbox metadata changes do not reload message bodies or post new-mail alerts")
    func outboxMetadataStaysLocal() {
        let effects = MailRootAccountEventPolicy.mailboxEventEffects(
            for: .outboxChanged,
            eventAccountID: "a",
            selectedAccountID: "a"
        )
        #expect(effects.refreshVisibleContent == false)
        #expect(effects.refreshBackgroundAccountState == false)
        #expect(effects.postNewMailNotification == false)
    }

    @Test("an account that connects or disconnects changes nothing in the mail window", arguments: [
        MailEvent.accountConnected(accountID: "a"), .accountDisconnected(accountID: "a")
    ])
    func connectionEventsHaveNoEffect(event: MailEvent) {
        for selectedAccountID in ["a", "b"] {
            #expect(MailRootAccountEventPolicy.mailboxEventEffects(
                for: event, eventAccountID: "a", selectedAccountID: selectedAccountID
            ) == .init(refreshVisibleContent: false, refreshBackgroundAccountState: false, postNewMailNotification: false))
        }
    }

    @Test("background message events still notify and refresh badge state")
    func backgroundMessageEventsStillNotifyAndRefreshBadgeState() {
        let effects = MailRootAccountEventPolicy.mailboxEventEffects(
            for: .messagesAdded(folderID: "inbox", messageIDs: ["message-1"]),
            eventAccountID: "account-2",
            selectedAccountID: "account-1"
        )

        #expect(effects.refreshVisibleContent == false)
        #expect(effects.refreshBackgroundAccountState == true)
        #expect(effects.postNewMailNotification == true)
    }

    @Test("background folder refreshes refresh badge state without a notification")
    func backgroundFolderRefreshesRefreshBadgeStateWithoutNotification() {
        let effects = MailRootAccountEventPolicy.mailboxEventEffects(
            for: .folderRefreshed(folderID: "inbox"),
            eventAccountID: "account-2",
            selectedAccountID: "account-1"
        )

        #expect(effects.refreshVisibleContent == false)
        #expect(effects.refreshBackgroundAccountState == true)
        #expect(effects.postNewMailNotification == false)
    }

    @Test("selected message events retain visible refresh behavior")
    func selectedMessageEventsRetainVisibleRefreshBehavior() {
        let effects = MailRootAccountEventPolicy.mailboxEventEffects(
            for: .messagesAdded(folderID: "inbox", messageIDs: ["message-1"]),
            eventAccountID: "account-1",
            selectedAccountID: "account-1"
        )

        #expect(effects.refreshVisibleContent == true)
        #expect(effects.refreshBackgroundAccountState == false)
        #expect(effects.postNewMailNotification == true)
    }
}
