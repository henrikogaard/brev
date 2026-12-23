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
import SwiftUI
import Testing

/// Text typed in the reader's quick-reply bar is saved as a draft when the
/// main window closes or Brev quits.
@MainActor
@Suite("ReaderReplyDraft teardown")
struct ReaderReplyDraftTeardownTests {
    private let policy = MailRootQuickReplyPolicy(
        sections: [], owner: nil, defaultSourceID: nil, accountEmail: "henrik@example.org"
    )

    @Test("typed replies are handed out once, blank ones never")
    func typedRepliesAreHandedOutOnce() throws {
        let draft = ReaderReplyDraft()
        let first = try #require(policy.reply(to: Self.header(id: "a")))
        let second = try #require(policy.reply(to: Self.header(id: "b")))
        draft.binding(to: first, isConversation: false, accountID: "acct").wrappedValue = "Hello there"
        draft.binding(to: second, isConversation: false, accountID: "acct").wrappedValue = "   \n"

        var ids = ["draft-1"]
        let saved = draft.takeRepliesForTeardown { ids.removeFirst() }
        #expect(saved.count == 1)
        #expect(saved.first?.text == "Hello there")
        #expect(saved.first?.target.header.id == "a")
        #expect(saved.first?.accountID == "acct")
        #expect(saved.first?.draftID == "draft-1")
        #expect(saved.first?.remoteID == nil)
        #expect(draft.takeRepliesForTeardown { "unused" }.isEmpty)
    }

    @Test("a reply being sent is left to its send")
    func deliveringReplyIsSkipped() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        draft.binding(to: reply, isConversation: false, accountID: "acct").wrappedValue = "Sending now"
        #expect(draft.beginDelivery(of: reply.draftID))
        #expect(draft.isDelivering)
        #expect(draft.takeRepliesForTeardown { "new" }.isEmpty)
    }

    @Test("a reply already saved by a failed send updates that draft only when changed")
    func failedSendDraftIsReused() async throws {
        let backend = MockBackend()
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        let text = draft.binding(to: reply, isConversation: false, accountID: "acct")
        text.wrappedValue = "First"
        try await failSend("First", of: reply, in: draft, backend: backend)
        await save(draft, in: Self.store(backend)) { "new" }
        #expect(try await Self.drafts(in: backend) == ["First"], "a reply already in Drafts is not written again")

        text.wrappedValue = "First, then more"
        await save(draft, in: Self.store(backend)) { "new" }
        // The server copy must be replaced, not joined by a second draft.
        #expect(try await Self.drafts(in: backend) == ["First, then more"])
        #expect(try await backend.draft(for: "sent-1")?.htmlBody == "First, then more")
    }

    @Test("a resend after a failed send replaces the draft that send saved")
    func resendReusesFailedSendDraft() async throws {
        let backend = MockBackend()
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        let fresh = await draft.draftIdentityForSend(of: reply.draftID, in: Self.store(backend)) { "new-1" }
        #expect(fresh.id == "new-1")
        #expect(fresh.remoteID == nil)

        try await failSend("First", of: reply, in: draft, backend: backend)
        let retry = await draft.draftIdentityForSend(of: reply.draftID, in: Self.store(backend)) { "new-2" }
        // The retry's save replaces the failed send's draft, and the
        // successful send then removes it, so nothing is left in Drafts.
        #expect(retry.id == "sent-1")
        #expect(retry.remoteID == "draft-sent-1")

        draft.forgetSavedDraft(for: reply.draftID)
        #expect(await draft.draftIdentityForSend(of: reply.draftID, in: Self.store(backend)) { "new-3" }.id == "new-3")
    }

    @Test("an undo-send countdown cannot send once the window is torn down")
    func teardownBlocksLaterDelivery() throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        draft.binding(to: reply, isConversation: false, accountID: "acct").wrappedValue = "Counting down"
        let saved = draft.takeRepliesForTeardown { "draft-1" }
        #expect(saved.map(\.text) == ["Counting down"])
        #expect(!draft.beginDelivery(of: reply.draftID))
        #expect(!draft.isDelivering)
    }

    private struct Offline: Error {}

    @Test("a reply whose save fails is saved again under the same draft ID, a saved one is not", arguments: [true, false])
    func failedSaveKeepsTheReplyUnsaved(isTeardown: Bool) async throws {
        let backend = MockBackend()
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        draft.binding(to: reply, isConversation: false, accountID: "acct").wrappedValue = "Typed offline"
        var attempts: [String] = []
        var isOnline = false
        var kept: Draft?
        var ids = ["draft-1", "draft-2", "draft-3"]
        // Like IMAP: a refused upload stays on this device under the same ID.
        var store = Self.store(backend)
        let upload = store.save
        store.storedDraft = { _ in kept }
        store.save = { draft in
            attempts.append("\(draft.id): \(draft.htmlBody)")
            kept = draft
            guard isOnline else { throw Offline() }
            let saved = try await upload(draft)
            kept = saved
            return saved
        }

        await save(draft, in: store, isTeardown: isTeardown) { ids.removeFirst() }
        await save(draft, in: store, isTeardown: isTeardown) { ids.removeFirst() }
        #expect(attempts == ["draft-1: Typed offline", "draft-1: Typed offline"])
        isOnline = true
        await save(draft, in: store, isTeardown: isTeardown) { ids.removeFirst() }
        await save(draft, in: store, isTeardown: isTeardown) { ids.removeFirst() }
        #expect(attempts.count == 3, "a reply already in Drafts is not written again")
        let identity = await draft.draftIdentityForSend(of: reply.draftID, in: store) { "new" }
        #expect(identity.id == "draft-1")
        #expect(identity.remoteID == "draft-draft-1")
        #expect(draft.beginDelivery(of: reply.draftID) == !isTeardown)
    }

    @Test("a save of newer text waits for the running one and replaces its server copy")
    func overlappingSavesShareOneDraft() async throws {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        let text = draft.binding(to: reply, isConversation: false, accountID: "acct")
        let gate = AsyncStream<Void>.makeStream()
        var writes: [Draft] = []
        var stored: Draft?
        // Like IMAP: every save gets a new remote ID.
        var store = Self.store(MockBackend())
        store.storedDraft = { _ in stored }
        store.save = { draft in
            writes.append(draft)
            if writes.count == 1 { for await _ in gate.stream {} }
            var saved = draft
            saved.remoteID = "Drafts:\(writes.count)"
            stored = saved
            return saved
        }

        text.wrappedValue = "First"
        startSave(draft, in: store) { UUID().uuidString }
        while writes.isEmpty {
            await Task.yield()
        }
        text.wrappedValue = "First, then more"
        startSave(draft, in: store) { UUID().uuidString }
        await Task.yield()
        #expect(writes.count == 1)
        gate.continuation.finish()
        await draft.waitForDraftSave(of: reply.draftID)

        #expect(writes.map(\.htmlBody) == ["First", "First, then more"])
        #expect(Set(writes.map(\.id)).count == 1)
        #expect(writes.map(\.remoteID) == [nil, "Drafts:1"])
        #expect(await draft.draftIdentityForSend(of: reply.draftID, in: store).remoteID == "Drafts:2")
    }

    // MARK: Moving a quick reply to the full composer

    @Test("a moved reply's draft stays until the composer saved its own copy, even while its save is running")
    func movedDraftWaitsForTheComposer() async throws {
        let backend = MockBackend()
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Typed"
        let gate = AsyncStream<Void>.makeStream()
        var store = Self.store(backend)
        let upload = store.save
        store.save = { draft in
            for await _ in gate.stream {}
            return try await upload(draft)
        }
        startSave(draft, in: store) { "draft-1" }
        draft.moveSavedDraft(for: reply.draftID, text: "Typed", toComposer: 1)
        text.wrappedValue = ""
        gate.continuation.finish()
        await draft.waitForDraftSave(of: reply.draftID)
        #expect(try await Self.drafts(in: backend) == ["Typed"])

        await composerSaved(2, draft, in: store)
        #expect(try await Self.drafts(in: backend) == ["Typed"], "another composer's save leaves it alone")
        await composerSaved(1, draft, in: store)
        #expect(try await Self.drafts(in: backend).isEmpty)
    }

    @Test("a reply opened without the saved text leaves its draft in Drafts", arguments: ["", "  \n", "A long"])
    func draftStaysWhenItsTextDidNotMove(moved: String) async throws {
        let backend = MockBackend()
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "A long saved reply"
        await save(draft, in: Self.store(backend)) { "draft-1" }

        text.wrappedValue = moved
        draft.moveSavedDraft(for: reply.draftID, text: moved, toComposer: 1)
        text.wrappedValue = ""
        await composerSaved(1, draft, in: Self.store(backend))
        #expect(try await Self.drafts(in: backend) == ["A long saved reply"])

        // What is typed next is a new reply, not an edit of that draft.
        text.wrappedValue = "Next"
        await save(draft, in: Self.store(backend)) { "draft-2" }
        #expect(try await Self.drafts(in: backend) == ["A long saved reply", "Next"])
    }

    @Test("a failed deletion of the moved draft is tried again when the composer saves next")
    func failedDiscardIsRetried() async throws {
        let backend = MockBackend()
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Typed"
        await save(draft, in: Self.store(backend)) { "draft-1" }
        draft.moveSavedDraft(for: reply.draftID, text: "Typed, then more", toComposer: 1)

        var offline = Self.store(backend)
        offline.discard = { _ in throw Offline() }
        await composerSaved(1, draft, in: offline)
        offline = Self.store(backend)
        offline.storedDraft = { _ in throw Offline() }
        await composerSaved(1, draft, in: offline)
        #expect(try await Self.drafts(in: backend) == ["Typed"])
        await composerSaved(1, draft, in: Self.store(backend))
        #expect(try await Self.drafts(in: backend).isEmpty)
    }

    // MARK: A saved draft that was edited from Drafts

    @Test("a send leaves a draft alone that was edited from Drafts", arguments: ["body", "subject", "recipients"])
    func sendLeavesAnEditedDraftAlone(edit: String) async throws {
        let backend = MockBackend()
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Short"
        await save(draft, in: Self.store(backend)) { "draft-1" }
        // The remote ID stays the same, as on Gmail and Microsoft Graph.
        var edited = try #require(await backend.draft(for: "draft-1"))
        switch edit {
        case "body": edited.htmlBody = "Short, then several paragraphs"
        case "subject": edited.subject = "Another subject"
        default: edited.cc = [Correspondent(email: "cc@example.org")]
        }
        #expect(try await backend.save(draft: edited).remoteID == edited.remoteID)

        let identity = await draft.draftIdentityForSend(of: reply.draftID, in: Self.store(backend)) { "sent-1" }
        #expect(identity.id == "sent-1")
        #expect(identity.remoteID == nil)
    }

    @Test("changed text goes to a new draft when the saved one was edited, deleted, open or unreadable",
          arguments: ["edited", "deleted", "open", "unreadable"])
    func changedTextGetsItsOwnDraft(state: String) async throws {
        let backend = MockBackend()
        let (draft, _, text) = try openReply()
        text.wrappedValue = "Short"
        await save(draft, in: Self.store(backend)) { "draft-1" }
        var store = Self.store(backend)
        switch state {
        case "edited":
            var edited = try #require(await backend.draft(for: "draft-1"))
            edited.htmlBody = "Short, then several paragraphs"
            _ = try await backend.save(draft: edited)
        case "deleted": try await backend.discard(draftID: "draft-1")
        case "open": store.isOpenInComposer = { $0 == "draft-1" }
        default: store.storedDraft = { _ in throw Offline() }
        }
        let before = try await backend.draft(for: "draft-1")

        text.wrappedValue = "Short and changed"
        await save(draft, in: store) { "draft-2" }
        #expect(try await backend.draft(for: "draft-1") == before)
        #expect(try await backend.draft(for: "draft-2")?.htmlBody == "Short and changed")
    }

    @Test("a draft open in another window is left alone, also when it opens while the account answers",
          arguments: [false, true], [false, true])
    func openInAnotherWindow(opensWhileReading: Bool, movesToComposer: Bool) async throws {
        let backend = MockBackend()
        let id = UUID().uuidString
        let newID = UUID().uuidString
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Hello"
        await save(draft, in: Self.store(backend)) { id }
        let before = try await backend.draft(for: id)

        let otherWindow = NSObject()
        var store = Self.store(backend)
        if opensWhileReading {
            let read = store.storedDraft
            store.storedDraft = { draftID in
                let stored = try await read(draftID)
                ComposeOpenDrafts.shared.open(id, in: otherWindow)
                return stored
            }
        } else {
            ComposeOpenDrafts.shared.open(id, in: otherWindow)
        }
        if movesToComposer {
            draft.moveSavedDraft(for: reply.draftID, text: "Hello", toComposer: 1)
            await composerSaved(1, draft, in: store)
        } else {
            text.wrappedValue = "Hello, and a paragraph"
            await save(draft, in: store) { newID }
            #expect(try await backend.draft(for: newID)?.htmlBody == "Hello, and a paragraph")
        }
        #expect(try await backend.draft(for: id) == before)
        ComposeOpenDrafts.shared.close(otherWindow)
    }

    @Test("a moved draft that was edited from Drafts is not deleted")
    func movedDraftEditedElsewhereStays() async throws {
        let backend = MockBackend()
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Short"
        await save(draft, in: Self.store(backend)) { "draft-1" }
        var edited = try #require(await backend.draft(for: "draft-1"))
        edited.htmlBody = "Short, then several paragraphs"
        _ = try await backend.save(draft: edited)

        draft.moveSavedDraft(for: reply.draftID, text: "Short", toComposer: 1)
        await composerSaved(1, draft, in: Self.store(backend))
        #expect(try await backend.draft(for: "draft-1") == edited)
    }

    // MARK: A saved draft whose server copy is gone

    /// Like Microsoft Graph: the text is staged first, and a draft keeps its server ID. Moving or deleting the
    /// draft gives it another ID, so writing to the old one answers 404.
    @MainActor
    private final class ServerIDAccount {
        private(set) var staged: [String: Draft] = [:]
        private(set) var server: [String: String] = [:]
        private var lastRemoteID = 0
        /// Keeps the text as a draft without a server copy when the server has none.
        let letsGoOfDeadID: Bool

        init(letsGoOfDeadID: Bool) { self.letsGoOfDeadID = letsGoOfDeadID }

        func deleteOnServer() { server = [:] }

        func save(_ draft: Draft) throws -> Draft {
            var draft = draft
            draft.remoteID = draft.remoteID ?? staged[draft.id]?.remoteID
            staged[draft.id] = draft
            if let remoteID = draft.remoteID, server[remoteID] == nil {
                if letsGoOfDeadID { staged[draft.id]?.remoteID = nil }
                throw MailBackendError.notFound(id: remoteID)
            }
            lastRemoteID += 1
            draft.remoteID = draft.remoteID ?? "R\(lastRemoteID)"
            staged[draft.id] = draft
            server[draft.remoteID ?? ""] = draft.htmlBody
            return draft
        }

        var store: QuickReplyDraftStore {
            var store = QuickReplyDraftStore(backend: MockBackend(), sourceID: nil)
            store.storedDraft = { self.staged[$0] }
            store.save = { try self.save($0) }
            return store
        }
    }

    @Test("a reply whose server draft was deleted or moved is saved as one new draft", arguments: [false, true])
    func goneServerDraftDoesNotTrapTheReply(letsGoOfDeadID: Bool) async throws {
        let account = ServerIDAccount(letsGoOfDeadID: letsGoOfDeadID)
        let (draft, _, text) = try openReply()
        var ids = ["draft-1", "draft-2", "draft-3"]
        text.wrappedValue = "Typed"
        await save(draft, in: account.store) { ids.removeFirst() }
        #expect(account.server == ["R1": "Typed"])
        account.deleteOnServer()

        text.wrappedValue = "Typed, then more"
        await save(draft, in: account.store) { ids.removeFirst() }
        #expect(account.server == ["R2": "Typed, then more"])
        // Drafts lists what is on the server and what has no server copy: one row, not two.
        #expect(account.staged.values.filter { $0.remoteID == nil }.isEmpty)
        await save(draft, in: account.store) { ids.removeFirst() }
        text.wrappedValue = "Typed, then more, then done"
        await save(draft, in: account.store) { ids.removeFirst() }
        #expect(account.server == ["R2": "Typed, then more, then done"])
    }

    @Test("a send whose server draft was deleted goes out as a new draft")
    func goneServerDraftDoesNotStopTheSend() async throws {
        let account = ServerIDAccount(letsGoOfDeadID: false)
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Typed"
        await save(draft, in: account.store) { "draft-1" }
        account.deleteOnServer()
        let identity = await draft.draftIdentityForSend(of: reply.draftID, in: account.store) { "unused" }
        #expect(identity.remoteID == "R1")
        let saved = try await draft.saveForSend(
            Draft(id: identity.id, remoteID: identity.remoteID, subject: "Subject", htmlBody: "Typed"),
            text: "Typed", for: reply.draftID, in: account.store, newDraftID: { "draft-2" },
            renamed: { Draft(id: $0, subject: "Subject", htmlBody: "Typed") }
        )
        // The send uses the draft the server has, and a later save the same one.
        #expect(saved.id == "draft-2" && saved.remoteID == "R2")
        #expect(account.server == ["R2": "Typed"])
        #expect(await draft.draftIdentityForSend(of: reply.draftID, in: account.store) { "unused" }.id == "draft-2")
    }

    @Test("a new reply that the server refuses is not written under a second draft ID")
    func refusedNewReplyKeepsOneDraft() async throws {
        let (draft, _, text) = try openReply()
        var written: [String] = []
        var kept: Draft?
        var store = Self.store(MockBackend())
        store.storedDraft = { _ in kept }
        // The message it answers is gone, so the server cannot make the reply.
        store.save = { draft in
            written.append(draft.id)
            kept = draft
            throw MailBackendError.notFound(id: "parent")
        }
        var ids = ["draft-1", "draft-2"]
        text.wrappedValue = "Typed"
        await save(draft, in: store) { ids.removeFirst() }
        await save(draft, in: store) { ids.removeFirst() }
        #expect(written == ["draft-1", "draft-1"])
    }

    // MARK: A saved draft that waits in the Outbox

    @Test("a scheduled message counts as waiting to be sent")
    func scheduledDraftIsWaiting() async throws {
        let backend = MockBackend(automaticDeliveryEnabled: false)
        _ = try await backend.send(draft: Draft(
            id: "scheduled", to: [Correspondent(email: "alex@example.org")], scheduledFor: Date().addingTimeInterval(3600)
        ))
        let store = Self.store(backend)
        #expect(await store.isWaitingToSend("scheduled"))
        #expect(await !store.isWaitingToSend("draft-1"))
    }

    /// An IMAP server that can be unreachable.
    private actor OfflineServer {
        private(set) var isOffline = false
        private(set) var sent: [String] = []
        private var uid = 0

        func setOffline(_ value: Bool) { isOffline = value }

        func append() throws -> Int {
            guard !isOffline else { throw MailBackendError.network(underlying: "offline") }
            uid += 1
            return uid
        }

        func send(_ body: Data) throws {
            guard !isOffline else { throw MailBackendError.network(underlying: "offline") }
            sent.append(String(decoding: body, as: UTF8.self))
        }
    }

    @Test("a queued message is sent as it was, and the reply typed after it gets its own draft", arguments: [false, true])
    func queuedDraftIsLeftAlone(movesToComposer: Bool) async throws {
        let suite = "ReaderReplyDraftTeardown.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = OfflineServer()
        let backend = Self.imapBackend(server, queue: queue)
        try await backend.connect()
        let store = QuickReplyDraftStore(backend: backend, sourceID: nil)
        let (draft, reply, text) = try openReply()
        text.wrappedValue = "Short"
        await save(draft, in: store) { "draft-1" }

        // Opened from Drafts and sent unchanged while offline.
        await server.setOffline(true)
        let opened = try #require(await backend.draft(for: "draft-1"))
        #expect(try await backend.send(draft: opened).warnings == [.queuedForRetry])
        if movesToComposer {
            draft.moveSavedDraft(for: reply.draftID, text: "Short", toComposer: 1)
            await composerSaved(1, draft, in: store)
        } else {
            text.wrappedValue = "Short and changed"
            await save(draft, in: store) { "draft-2" }
            #expect(try await backend.draft(for: "draft-2")?.htmlBody == "Short and changed")
        }
        #expect(try await backend.draft(for: "draft-1") == opened)

        await server.setOffline(false)
        await backend.replayOfflineMutations()
        let sent = await server.sent
        #expect(sent.count == 1)
        #expect(sent.first?.contains("Short") == true && sent.first?.contains("changed") == false)
        #expect(try await queue.pending().isEmpty)
        await backend.disconnect()
    }

    private static func imapBackend(_ server: OfflineServer, queue: any OfflineMutationQueue) -> IMAPSMTPBackend {
        let account = BrevAccount(
            id: "imap-smtp:reply-\(UUID().uuidString)", displayName: "Person", emailAddress: "henrik@example.org"
        )
        return IMAPSMTPBackend(
            account: account,
            configuration: IMAPAccountConfiguration(
                accountID: account.id, emailAddress: account.emailAddress, displayName: account.displayName,
                incoming: MailServerSettings(
                    kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
                ),
                outgoing: MailServerSettings(
                    kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
                ),
                credentialID: account.id
            ),
            credential: MailAccountCredential(
                incomingUsername: "henrik@example.org", outgoingUsername: "henrik@example.org",
                secret: "secret", authentication: .password
            ),
            listFolders: { _, _ in
                [IMAPFolderListing(path: "Drafts", displayName: "Drafts", delimiter: "/", flags: [], role: .drafts)]
            },
            permanentlyDeleteMessages: { _, _, _, _ in },
            sendMessage: { _, _, message in
                try await server.send(message.messageData)
                return SendResult(sentMessageID: "accepted")
            },
            appendDraftMessage: { _, _, _, _, _ in try await server.append() },
            draftStagingStore: InMemoryIMAPDraftStagingStore(),
            offlineMutationQueue: queue
        )
    }

    private func openReply() throws -> (ReaderReplyDraft, MailRootReplyTarget, Binding<String>) {
        let draft = ReaderReplyDraft()
        let reply = try #require(policy.reply(to: Self.header(id: "a")))
        return (draft, reply, draft.binding(to: reply, isConversation: false, accountID: "acct"))
    }

    /// Saves typed replies as leaving Brev or closing the window does.
    private func startSave(
        _ draft: ReaderReplyDraft,
        in store: QuickReplyDraftStore,
        isTeardown: Bool = false,
        tracker: ComposeDismissalSaveTracker? = nil,
        newDraftID: @escaping @MainActor () -> String
    ) {
        draft.saveUnsavedReplies(
            isTeardown: isTeardown, tracker: tracker ?? ComposeDismissalSaveTracker(),
            newDraftID: newDraftID, store: { _, _ in store }
        ) { reply in
            Draft(
                id: reply.draftID, remoteID: reply.remoteID, to: [Correspondent(email: "alex@example.org")],
                subject: "Subject", htmlBody: reply.text
            )
        }
    }

    private func save(
        _ draft: ReaderReplyDraft,
        in store: QuickReplyDraftStore,
        isTeardown: Bool = false,
        newDraftID: @escaping @MainActor () -> String
    ) async {
        let tracker = ComposeDismissalSaveTracker()
        startSave(draft, in: store, isTeardown: isTeardown, tracker: tracker, newDraftID: newDraftID)
        _ = await tracker.waitForPendingSaves(timeout: .seconds(30))
    }

    /// The composer opened as `presentationID` saved its own copy.
    private func composerSaved(_ presentationID: Int, _ draft: ReaderReplyDraft, in store: QuickReplyDraftStore) async {
        let tracker = ComposeDismissalSaveTracker()
        draft.discardMovedDraft(ofComposer: presentationID, tracker: tracker) { _, _ in store }
        _ = await tracker.waitForPendingSaves(timeout: .seconds(30))
    }

    /// A send that saved its draft and then failed.
    private func failSend(
        _ text: String, of reply: MailRootReplyTarget, in draft: ReaderReplyDraft, backend: MockBackend
    ) async throws {
        let store = Self.store(backend)
        draft.forgetSavedDraft(for: reply.draftID)
        let identity = await draft.draftIdentityForSend(of: reply.draftID, in: store) { "sent-1" }
        _ = try await draft.saveForSend(
            Draft(id: identity.id, remoteID: identity.remoteID, subject: "Subject", htmlBody: text),
            text: text, for: reply.draftID, in: store
        ) { Draft(id: $0, subject: "Subject", htmlBody: text) }
    }

    private static func store(_ backend: MockBackend) -> QuickReplyDraftStore {
        QuickReplyDraftStore(backend: backend, sourceID: nil)
    }

    /// The bodies of the drafts these tests can create.
    private static func drafts(in backend: MockBackend) async throws -> [String] {
        var bodies: [String] = []
        for id in ["sent-1", "draft-1", "draft-2", "new"] {
            if let draft = try await backend.draft(for: id) { bodies.append(draft.htmlBody) }
        }
        return bodies
    }

    private static func header(id: String) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            to: [Correspondent(email: "henrik@example.org")],
            subject: "Subject",
            snippet: "Snippet",
            date: Date(timeIntervalSince1970: 1),
            messageID: "\(id)@example.org"
        )
    }
}
