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

#if os(macOS)
import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("Mail Context column state")
struct MailContextColumnStateTests {
    @Test("a reader layout change keeps chat scope, answers and confirmation text within one mailbox and route")
    @MainActor
    func inspectorChatSession() {
        let source = MailSourceID(accountID: "work", mailboxID: "inbox")
        let context = MailboxChatScopeContext(senderEmail: "ada@example.com", folder: Self.inbox, sourceID: source)
        let card = UUID()
        let answer = MailboxChatTurnKind.answer(text: "Two messages", citations: [], providerLabel: "Test")
        let chat = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: nil, turns: [answer], search: { _, _ in [] }
        )
        chat.selectChip(.account, in: context)
        chat.actionConfirmations[card] = "pending"
        var restored = context
        restored.senderName = "Ada"
        #expect(chat.selectedChip(in: restored) == .account)
        chat.configure(scope: .account, sourceID: source, aiBackend: nil, search: { _, _ in [] })
        #expect(chat.turns == [answer])
        #expect(chat.actionConfirmations[card] == "pending")
        #expect(!chat.matchesSession(
            scope: .account, sourceID: source, aiBackend: nil, aiRouteRevision: 2, focusedFolder: Self.inbox
        ))

        restored.senderEmail = "grace@example.com"
        #expect(chat.selectedChip(in: restored) == .account)
        chat.configure(scope: .account, sourceID: source, aiBackend: nil, aiRouteRevision: 2, search: { _, _ in [] })
        #expect(chat.turns.isEmpty)
        #expect(chat.actionConfirmations.isEmpty)
        chat.actionConfirmations[card] = "other"
        let home = MailSourceID(accountID: "home", mailboxID: "inbox")
        chat.configure(scope: .account, sourceID: home, aiBackend: nil, aiRouteRevision: 2, search: { _, _ in [] })
        #expect(chat.actionConfirmations.isEmpty)
        chat.actionConfirmations[card] = "current"
        chat.discardIfRouteChanged(sourceID: home, provider: nil, revision: 2)
        #expect(chat.actionConfirmations[card] == "current")
        chat.discardIfRouteChanged(sourceID: home, provider: "new-provider", revision: 2)
        #expect(chat.actionConfirmations.isEmpty)
    }

    @Test("selected message provides the available sender scope")
    func selectedMessageSuppliesSenderScope() {
        let selected = Self.header(senderEmail: "ada@example.com")

        let scope = MailContextColumnScopePolicy.chatScope(
            selectedHeader: selected,
            focusedFolder: Self.inbox
        )

        #expect(scope == .sender(email: "ada@example.com"))
    }

    @Test("no selection defaults chat to the focused folder")
    func noSelectionDefaultsChatToFocusedFolder() {
        let scope = MailContextColumnScopePolicy.chatScope(
            selectedHeader: nil,
            focusedFolder: Self.inbox
        )

        #expect(scope == .folder)
    }

    @Test("clearing selection does not retain the previous sender")
    func clearingSelectionDoesNotRetainPreviousSender() {
        let selected = Self.header(senderEmail: "ada@example.com")
        #expect(
            MailContextColumnScopePolicy.chatScope(
                selectedHeader: selected,
                focusedFolder: Self.inbox
            ) == .sender(email: "ada@example.com")
        )

        #expect(
            MailContextColumnScopePolicy.chatScope(
                selectedHeader: nil,
                focusedFolder: Self.inbox
            ) == .folder
        )
    }

    @Test("no selection and no folder falls back to account chat")
    func noSelectionAndNoFolderFallsBackToAccountChat() {
        let scope = MailContextColumnScopePolicy.chatScope(
            selectedHeader: nil,
            focusedFolder: nil
        )

        #expect(scope == .account)
    }

    @Test("sender context keys normalize email within a mailbox")
    func senderContextKeysNormalizeEmailWithinMailbox() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")

        #expect(
            SenderContextCacheKey(sourceID: sourceID, senderEmail: " Ada@Example.COM ")
                == SenderContextCacheKey(sourceID: sourceID, senderEmail: "ada@example.com")
        )
    }

    @Test("sender context cache expires old entries and stays bounded")
    func senderContextCacheExpiresAndEvicts() async {
        let cache = SenderContextSnapshotCache(capacity: 1, timeToLive: 30)
        let firstKey = SenderContextCacheKey(
            sourceID: MailSourceID(accountID: "account", mailboxID: "primary"),
            senderEmail: "first@example.com"
        )
        let secondKey = SenderContextCacheKey(
            sourceID: MailSourceID(accountID: "account", mailboxID: "primary"),
            senderEmail: "second@example.com"
        )
        let first = Self.snapshot(email: "first@example.com")
        let second = Self.snapshot(email: "second@example.com")
        let start = Date(timeIntervalSince1970: 1000)

        await cache.insert(first, for: firstKey, now: start)
        #expect(await cache.value(for: firstKey, now: start.addingTimeInterval(29)) == first)
        #expect(await cache.value(for: firstKey, now: start.addingTimeInterval(31)) == nil)

        await cache.insert(first, for: firstKey, now: start)
        await cache.insert(second, for: secondKey, now: start)
        #expect(await cache.value(for: firstKey, now: start) == nil)
        #expect(await cache.value(for: secondKey, now: start) == second)
    }

    @Test("sender history is read again after mail has changed")
    @MainActor
    func senderHistoryIsStaleAfterAChange() async {
        let cache = SenderContextSnapshotCache(capacity: 4, timeToLive: 60)
        let key = SenderContextCacheKey(
            sourceID: MailSourceID(accountID: "account", mailboxID: "primary"), senderEmail: "stale@example.com"
        )
        let navigation = MailNavigationState(selectedFolderID: "inbox")
        let before = SenderContextFreshness.shared.revision
        await cache.insert(Self.snapshot(email: "stale@example.com"), for: key, revision: before)
        #expect(cache.isCurrent(key, revision: before))

        // A move out of a folder that isn't open counts too.
        navigation.requestReloadIfVisibleFolderChanged(.messagesRemoved(folderID: "archive", messageIDs: ["a"]))

        #expect(!cache.isCurrent(key, revision: SenderContextFreshness.shared.revision))
        #expect(cache.cachedValueSynchronously(for: key) != nil)
    }

    @Test("sender history loads immediately on first click and debounces only rapid key-repeat")
    func senderHistoryUsesShortDebounce() async {
        #expect(MailContextSenderLoadPolicy.debounceNanoseconds > 0)
        #expect(MailContextSenderLoadPolicy.debounceNanoseconds <= 500_000_000)

        let t0 = Date(timeIntervalSince1970: 5000)
        #expect(!MailContextSenderLoadPolicy.shouldDebounce(since: nil, now: t0))
        #expect(MailContextSenderLoadPolicy.shouldDebounce(since: t0, now: t0.addingTimeInterval(0.04)))
        #expect(!MailContextSenderLoadPolicy.shouldDebounce(since: t0, now: t0.addingTimeInterval(0.25)))

        let cache = SenderContextSnapshotCache(capacity: 4, timeToLive: 60)
        let key = SenderContextCacheKey(
            sourceID: MailSourceID(accountID: "account", mailboxID: "primary"),
            senderEmail: "sync@example.com"
        )
        let snap = Self.snapshot(email: "sync@example.com")
        await cache.insert(snap, for: key, now: t0)
        #expect(cache.cachedValueSynchronously(for: key, now: t0.addingTimeInterval(5)) == snap)
    }

    @Test("empty state is reachable when sender search returns no headers")
    func emptyStateWhenSearchReturnsNoHeaders() {
        let selected = MessageHeader(
            id: "selected",
            threadID: "thread-selected",
            folderID: "archive",
            from: Correspondent(name: "Ada Lovelace", email: "ada@example.com"),
            subject: "Selected",
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 86400)
        )
        let snapshot = SenderContextSnapshot(
            identity: SenderContextIdentity(
                email: "ada@example.com",
                displayName: "Ada Lovelace",
                contactDisplayName: "Ada"
            ),
            messageCount: 0,
            firstSeen: nil,
            lastSeen: nil,
            recent: []
        )

        let state = SenderContextPanelStatePolicy.state(
            for: selected,
            result: .success(snapshot)
        )

        #expect(state == .empty(selected))
    }

    private static let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)

    private static func snapshot(email: String) -> SenderContextSnapshot {
        SenderContextSnapshot(
            identity: SenderContextIdentity(email: email, displayName: email, contactDisplayName: nil),
            messageCount: 1,
            firstSeen: Date(timeIntervalSince1970: 1),
            lastSeen: Date(timeIntervalSince1970: 1),
            recent: []
        )
    }

    private static func header(senderEmail: String) -> MessageHeader {
        MessageHeader(
            id: "selected",
            threadID: "thread-selected",
            folderID: "inbox",
            from: Correspondent(name: "Ada Lovelace", email: senderEmail),
            subject: "Selected",
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 86400)
        )
    }
}
#endif
