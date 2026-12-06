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
import Foundation
import Testing

@Suite("Mail archive folder policy")
struct MailArchiveFolderPolicyTests {
    @Test("dedicated archive folder wins over all-mail on every provider")
    func dedicatedArchiveWins() {
        let archive = Folder(id: "Archive", name: "Archive", role: .archive)
        let allMail = Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)
        let resolved = MailArchiveFolderPolicy.resolve(
            in: [allMail, archive],
            capabilities: [.labels]
        )
        #expect(resolved?.id == "Archive")
    }

    @Test("label-based backends resolve ALL_MAIL as archive destination")
    func labelBasedBackendResolvesAllMail() {
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let allMail = Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)
        let resolved = MailArchiveFolderPolicy.resolve(
            in: [inbox, allMail],
            capabilities: [.labels]
        )
        #expect(resolved?.id == "ALL_MAIL")
    }

    @Test("Gmail IMAP All Mail resolves while ordinary IMAP All folder is rejected")
    func gmailIMAPAllMailResolvesOrdinaryIMAPRejected() {
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let gmailIMAPAllMail = Folder(id: "[Gmail]/All Mail", name: "All Mail", role: .allMail)
        let ordinaryAll = Folder(id: "All", name: "All", role: .allMail)

        #expect(MailArchiveFolderPolicy.resolve(
            in: [inbox, gmailIMAPAllMail],
            capabilities: []
        )?.id == "[Gmail]/All Mail")
        #expect(MailArchiveFolderPolicy.resolve(
            in: [inbox, ordinaryAll],
            capabilities: []
        ) == nil)
    }

    @Test("message command state enables Archive for label-based backends with All Mail")
    func commandStateEnablesArchiveForLabelBasedAllMail() {
        let header = MessageHeader(
            id: "m1",
            threadID: "t1",
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.com"),
            to: [Correspondent(email: "henrik@example.com")],
            subject: "Hello",
            snippet: "Body",
            date: Date()
        )
        let folders = [
            Folder(id: "INBOX", name: "Inbox", role: .inbox),
            Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)
        ]

        let gmailState = MailMessageCommandStatePolicy.state(
            selectedHeader: header,
            folders: folders,
            backendCapabilities: [.labels],
            messageActionsAvailable: true,
            composePresentationAvailable: true
        )
        #expect(gmailState.canArchive)

        let genericIMAPState = MailMessageCommandStatePolicy.state(
            selectedHeader: header,
            folders: [
                Folder(id: "INBOX", name: "Inbox", role: .inbox),
                Folder(id: "All", name: "All", role: .allMail)
            ],
            backendCapabilities: [],
            messageActionsAvailable: true,
            composePresentationAvailable: true
        )
        #expect(!genericIMAPState.canArchive)
    }
}
