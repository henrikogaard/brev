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

@MainActor
struct MailWorkflowTests {
    private let inbox = Folder(id: "in", name: "Inbox", role: .inbox)
    private let receipts = Folder(id: "receipts", name: "Receipts", role: .custom)
    private let trash = Folder(id: "receipts", name: "Trash", role: .trash)
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func header(_ id: String, sender: String = "alex@example.org", after: TimeInterval = 1) -> MessageHeader {
        MessageHeader(
            id: id, threadID: id, folderID: inbox.id, from: Correspondent(email: sender),
            subject: "Order", snippet: "", date: start.addingTimeInterval(after), isRead: false
        )
    }

    @Test("Move rules apply only to later deliveries from the exact sender in the chosen mailbox")
    func moveBySender() async throws {
        let suite = "sender-moves-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        let mailbox = Mailbox(id: "work", email: "work@example.org", displayName: "Work")
        var old = header("old")
        old.internalDate = start.addingTimeInterval(-1)
        var draft = header("draft")
        draft.isOnlyOnThisDevice = true
        let messages = [old, draft, header("unrelated", sender: "notalex@example.org"), header("new")]
        let backend = MockBackend(folders: [inbox, receipts], messagesByFolder: [inbox.id: messages], mailboxes: [mailbox])
        let source = MailSourceID(accountID: backend.account.id, mailboxID: mailbox.id)
        let sender = "Alex@Example.org"
        #expect(SenderMoveRule(sourceID: source, sender: sender, destination: trash) == nil)
        let rule = try #require(SenderMoveRule(sourceID: source, sender: sender, destination: receipts, now: start))
        rule.save(to: store)
        rule.save(to: store)
        #expect(SenderMoveRule.load(accountID: source.accountID, store: store) == [rule])
        #expect(SenderMoveRule.load(accountID: "other", store: store).isEmpty)
        #expect(!store.localRulesSettings().isAutomaticExecutionEnabled)
        let other = MailSourceID(accountID: source.accountID, mailboxID: "personal")
        let wrongMailbox = try await SenderMoveRuntime.apply(
            headers: messages, inbox: inbox, folders: [inbox, receipts], sourceID: other, backend: backend, store: store
        )
        #expect(!wrongMailbox)
        let changedRole = try await SenderMoveRuntime.apply(
            headers: messages, inbox: inbox, folders: [inbox, trash], sourceID: source, backend: backend, store: store
        )
        #expect(!changedRole)
        let badMailbox = SenderMoveRule(sourceID: other, sender: sender, destination: receipts, now: start)
        badMailbox?.save(to: store)
        let failed = try await SenderMoveRuntime.filePage(
            (messages, "later"), token: nil, inbox: inbox, folders: [inbox, receipts],
            sourceID: other, backend: backend, store: store
        )
        #expect(failed.error != nil)
        #expect(failed.page.headers == messages)
        #expect(failed.page.nextPageToken == "later")
        badMailbox?.remove(from: store)
        let result = try await SenderMoveRuntime.filePage(
            (messages, nil), token: nil, inbox: inbox, folders: [inbox, receipts],
            sourceID: source, backend: backend, store: store
        )
        #expect(result.error == nil)
        #expect(!result.page.headers.contains { $0.id == "new" })
        let filed = try await backend.messages(in: receipts, sourceID: source, pageToken: nil)
        #expect(filed.headers.map(\.id) == ["new"])
        rule.remove(from: store)
        #expect(SenderMoveRule.load(accountID: source.accountID, store: store).isEmpty)
        rule.save(to: store)
        store.removeAccountScopedState(accountID: "unrelated")
        #expect(SenderMoveRule.load(accountID: source.accountID, store: store) == [rule])
        store.removeAccountScopedState(accountID: source.accountID)
        #expect(SenderMoveRule.load(accountID: source.accountID, store: store).isEmpty)
    }

    @Test("Translation prefers decoded text, reduces HTML-only mail to text and follows the reader selection")
    func translation() async {
        let plain = await ReaderTranslationText.input(subject: "Hei", plainText: " Hei! ", html: "<p>Other</p>")
        #expect(plain == ReaderTranslationText(subject: "Hei", body: "Hei!"))
        let html = await ReaderTranslationText.input(
            subject: "Hei", plainText: nil, html: "<style>secret</style><p>Hei &amp; takk</p><script>a()</script>"
        )
        #expect(html.body == "Hei & takk")
        let navigation = MailNavigationState(selectedMessageID: "one")
        let target = ReaderTranslationSelection.Target(header("one"), sourceID: nil, accountID: "a")
        #expect(target != .init(header("one"), sourceID: nil, accountID: "b"))
        navigation.translation.target = target
        navigation.selectedMessageID = "two"
        #expect(navigation.translation.target == nil)
    }
}
