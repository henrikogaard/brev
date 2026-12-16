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
import BrevSettings
import Foundation
import Testing

@Suite("RecentRecipientObservationBuilder")
struct RecentRecipientObservationBuilderTests {
    @Test("opening compose learns from unopened Inbox and Sent caches only and respects removals")
    @MainActor
    func learnsCachedCorrespondence() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentRecipientStore(defaults: defaults)
        let recorder = RecentRecipientRecorder(store: store)
        let me = Correspondent(email: "me@example.org")
        let alias = Correspondent(email: "work@example.org")
        let account = BrevAccount(id: "a", displayName: "Me", emailAddress: me.email)
        let source = MailSourceID(accountID: account.id, mailboxID: "work")
        let section = MailSourceSection(
            id: source, account: account, mailbox: Mailbox(id: "work", email: alias.email, displayName: "Work"),
            folders: [Folder(id: "i", name: "Inbox", role: .inbox), Folder(id: "s", name: "Sent", role: .sent),
                      Folder(id: "junk", name: "Spam", role: .spam)]
        )
        func message(_ id: String, from: Correspondent, to: Correspondent) -> MessageHeader {
            MessageHeader(id: id, threadID: id, folderID: id, from: from, to: [to],
                          subject: "", snippet: "", date: .now.addingTimeInterval(-60))
        }
        let backend = BoundedHeaderTrackingBackend(account: account, headersByFolderID: [
            "i": [message("i", from: Correspondent(name: "Ada", email: "one@example.org"), to: alias)],
            "s": [message("s", from: me, to: Correspondent(email: "two@example.org"))]
        ])
        await recorder.recordCachedHistory(backend: backend, source: source, sections: [section])
        #expect(backend.boundedRequests.map(\.folderID) == ["i", "s"])
        #expect(backend.boundedRequests.allSatisfy { $0.limit <= 250 })
        #expect(backend.unboundedCallCount == 0 && backend.folderReadCount == 0)
        #expect(store.recipients(matching: "Ada", accountID: "a").first?.email == "one@example.org")
        #expect(store.recipients(matching: "two", accountID: "other").isEmpty)
        #expect(store.allRecipients().map(\.email).sorted() == ["one@example.org", "two@example.org"])
        #expect(store.writtenAddresses(accountID: "a").isEmpty)
        store.remove(email: "two@example.org")
        await recorder.recordCachedHistory(backend: backend, source: source, sections: [section])
        #expect(store.allRecipients().map(\.email) == ["one@example.org"])
        store.removeAll()
        await recorder.recordCachedHistory(backend: backend, source: source, sections: [section])
        #expect(store.allRecipients().isEmpty)
    }

    @Test("indexes cached correspondents while excluding the owning account")
    func indexesCachedCorrespondentsWhileExcludingOwningAccount() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let header = MessageHeader(
            id: "m1",
            threadID: "thread-1",
            folderID: "inbox",
            from: Correspondent(name: "Ada Lovelace", email: "ada@example.org"),
            replyTo: [Correspondent(name: "Ada Replies", email: "reply@example.org")],
            to: [Correspondent(name: "Me", email: "me@example.org")],
            cc: [
                Correspondent(name: "Grace Hopper", email: "grace@example.org"),
                Correspondent(name: "Me at work", email: "me@work.example.org"),
            ],
            bcc: [Correspondent(name: "Lin", email: "lin@example.org")],
            subject: "Hello",
            snippet: "Hello",
            date: date
        )

        let observations = RecentRecipientObservationBuilder.observations(
            from: [header],
            accountID: "account",
            excludingEmails: ["me@example.org", "me@work.example.org"]
        )

        #expect(observations.map(\.email) == [
            "ada@example.org",
            "reply@example.org",
            "grace@example.org",
            "lin@example.org"
        ])
        #expect(observations.allSatisfy { $0.accountID == "account" && $0.date == date })
    }
}
