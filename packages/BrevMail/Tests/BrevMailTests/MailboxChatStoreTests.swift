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

import BrevAI
import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("Mailbox conversations")
@MainActor
struct MailboxChatStoreTests {
    private let source = MailSourceID(accountID: "work", mailboxID: "primary")
    private let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    private let sender = MailboxChatScope.sender(email: "ada@example.com")

    private func key(
        _ scope: MailboxChatScope, source: MailSourceID? = nil, profile: String = "work", provider: String = "provider"
    ) throws -> MailboxChatKey {
        try #require(MailboxChatKey(
            source: source ?? self.source, profile: profile, provider: provider, scope: scope, folder: inbox
        ))
    }

    private func header(
        _ id: String, thread: String = "one", email: String = "ada@example.com", folder: String = "INBOX"
    ) -> MessageHeader {
        MessageHeader(
            id: id, threadID: thread, folderID: folder, from: Correspondent(email: email),
            subject: "Private subject \(id)", snippet: "Do not save this snippet", date: .now
        )
    }

    @Test("Inbox stays selected on sender and folder changes, Thread and Sender follow selection")
    func stickyModes() {
        let controller = MailboxChatController(scope: .account, sourceID: source, aiBackend: nil, search: { _, _ in [] })
        var context = MailboxChatScopeContext(
            senderEmail: "ada@example.com", folder: inbox, sourceID: source, threadID: "one", inbox: inbox
        )
        #expect(controller.selectedChip(in: context) == .inbox)
        let menu = context.promptScope(selected: .inbox) { _ in }
        #expect(menu.choices.map(\.kind) == [.inbox, .thread, .sender, .account])
        controller.selectChip(.inbox, in: context)
        context.folder = Folder(id: "archive", name: "Archive", role: .archive)
        context.senderEmail = "grace@example.com"
        #expect(controller.selectedChip(in: context) == .inbox)
        controller.selectChip(.thread, in: context)
        context.threadID = "two"
        #expect(context.scope(for: controller.selectedChip(in: context)) == .thread(id: "two"))
        controller.selectChip(.sender, in: context)
        context.senderEmail = "ada@example.com"
        #expect(context.scope(for: controller.selectedChip(in: context)) == sender)
        controller.discardIfRouteChanged(sourceID: source, provider: "assistant", revision: 1)
        #expect(controller.selectedChip(in: context) == .sender)
        controller.discardIfRouteChanged(sourceID: source, provider: "assistant", revision: 2)
        #expect(controller.selectedChip(in: context) == .sender)
        let home = MailSourceID(accountID: "home", mailboxID: "primary")
        controller.discardIfRouteChanged(sourceID: home, provider: "assistant", revision: 2)
        #expect(controller.selectedChip(in: context) == .inbox)
    }

    @Test("Restart restores only completed encrypted text. Reset and account removal affect only their own records")
    func encryptedRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.brv1")
        let cipher = LocalStoreCipher.ephemeral()
        let store = MailboxChatStore(fileURL: url, cipher: cipher)
        await store.prepare()
        let inboxKey = try key(.folder)
        let thread = try key(.thread(id: "one"))
        let senderKey = try key(sender)
        let other = try key(.thread(id: "one"), source: MailSourceID(accountID: "other", mailboxID: "primary"))
        let pair = MailboxChatExchange(question: "Prior question", answer: "Prior answer")
        let senderPair = MailboxChatExchange(question: "About Ada", answer: "Sender answer")
        store.append(senderPair, to: senderKey)
        for target in [inboxKey, thread, other] {
            store.append(pair, to: target)
        }
        store.setDraft("Unsent text", for: thread)
        store.append(MailboxChatExchange(question: "Verification code 123456", answer: "Hidden"), to: inboxKey)
        store.append(MailboxChatExchange(question: "password: example-private", answer: "Hidden"), to: inboxKey)
        try await store.flush()

        let data = try Data(contentsOf: url)
        #expect(LocalStoreCipher.isEncrypted(data))
        #expect(!String(decoding: data, as: UTF8.self).contains("Prior question"))
        let plain = try String(decoding: cipher.open(data), as: UTF8.self)
        #expect(!plain.contains("123456"))
        #expect(!plain.contains("example-private"))
        #expect(!plain.contains("Unsent text"))
        let restored = MailboxChatStore(fileURL: url, cipher: cipher)
        await restored.prepare()
        #expect(restored.exchanges(for: inboxKey).first == pair)
        #expect(restored.exchanges(for: senderKey) == [senderPair])
        #expect(restored.exchanges(for: thread) == [pair])
        #expect(restored.draft(for: thread).isEmpty)
        #expect(!plain.contains(pair.prompt.id.uuidString))
        let legacy = Data(#"{"question":"Prior question","answer":"Prior answer"}"#.utf8)
        #expect(try JSONDecoder().decode(MailboxChatExchange.self, from: legacy) == pair)
        let position = try #require(restored.exchanges(for: thread).first?.prompt.id)
        #expect(position != pair.prompt.id)
        for target in [inboxKey, thread, other] {
            restored.setReadingPosition(position, for: target)
        }
        restored.clear(inboxKey)
        #expect(restored.readingPosition(for: inboxKey) == nil)
        #expect(restored.readingPosition(for: thread) == position)
        #expect(restored.exchanges(for: inboxKey).isEmpty)
        #expect(restored.exchanges(for: thread) == [pair])
        await restored.removeAccount("work")
        #expect(restored.readingPosition(for: thread) == nil)
        #expect(restored.readingPosition(for: other) == position)
        let afterRemoval = MailboxChatStore(fileURL: url, cipher: cipher)
        await afterRemoval.prepare()
        #expect(afterRemoval.exchanges(for: thread).isEmpty)
        #expect(afterRemoval.exchanges(for: senderKey).isEmpty)
        #expect(afterRemoval.exchanges(for: other) == [pair])
    }

    @Test("Conversation keys partition exact senders, threads, sources, profiles and providers")
    func isolation() throws {
        let store = MailboxChatStore(fileURL: nil)
        let target = try key(sender)
        store.setDraft("Lunch?", for: target)
        store.setDraft(String(repeating: "a", count: 65537), for: target)
        for index in 1 ... 30 {
            store.append(MailboxChatExchange(question: "Question \(index)", answer: "Answer"), to: target)
        }
        let same = try key(.sender(email: "  ADA@example.com "))
        #expect(store.exchanges(for: same).count == 16)
        #expect(store.exchanges(for: same).first?.question == "Question 15")
        #expect(store.draft(for: same) == "Lunch?")
        let different = try [
            key(.folder), key(.account), key(.thread(id: "ada@example.com")),
            key(.sender(email: "grace@example.com")), key(sender, profile: "other"), key(sender, provider: "other"),
            key(sender, source: MailSourceID(accountID: "work", mailboxID: "other")),
        ]
        for alternate in different {
            #expect(store.exchanges(for: alternate).isEmpty)
            #expect(store.draft(for: alternate).isEmpty)
        }
    }

    @Test("A → B → A restores history and the draft with no pending approval or raw mail")
    func switchBack() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let backend = RecordingBackend()
        let match = header("selected")
        let unrelated = header("other", thread: "two", email: "not-ada@example.com")
        let search: MailboxChatSearch = { query, _ in query.text.isEmpty ? [match, unrelated] : [] }
        let controller = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: backend, store: store, search: search
        )
        let members = [match, unrelated].map { ConversationMember(sourceID: source, header: $0) }
        let thread = try ConversationMembershipResolver.cached(around: members[0], candidates: members)
        func select(_ scope: MailboxChatScope) {
            controller.configure(
                scope: scope, sourceID: source, aiBackend: backend, focusedFolder: inbox,
                activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source,
                    selectedMessageID: match.id, selectedThreadID: match.threadID
                ),
                thread: thread, search: search
            )
        }
        select(sender)
        await controller.send(userText: "What happened?", starterIntent: .summarizeRecentThreads)
        controller.actionConfirmations[UUID()] = "do not restore"
        controller.draft = "My follow-up"
        let senderPrompt = await backend.last
        #expect(!senderPrompt.contains { $0.content.contains(unrelated.subject) })
        select(.thread(id: "one"))
        #expect(controller.turns.isEmpty)
        #expect(controller.draft.isEmpty)
        await controller.send(userText: "Thread question")
        let threadPrompt = await backend.last
        #expect(threadPrompt.contains { $0.content.contains(match.subject) })
        #expect(!threadPrompt.contains { $0.content.contains(unrelated.subject) })
        #expect(!threadPrompt.contains { $0.content.contains("What happened?") })
        select(sender)
        #expect(controller.actionConfirmations.isEmpty)
        #expect(controller.draft == "My follow-up")
        #expect(controller.turns.first == .user("What happened?"))
        guard case .answer(let text, let citations, _)? = controller.turns.last else {
            Issue.record("The prior answer did not return")
            return
        }
        #expect(text == "Summary")
        #expect(citations.map(\.id) == [match.id])
        await controller.send(userText: "And then?")
        let followUp = await backend.last
        #expect(followUp.contains(AIMessage(role: .user, content: "What happened?")))
        #expect(followUp.contains(AIMessage(role: .assistant, content: "Summary")))
        controller.startOver()
        select(.thread(id: "one"))
        #expect(controller.turns.count == 2)
        select(sender)
        #expect(controller.turns.isEmpty)
        #expect(controller.draft.isEmpty)
    }

    @Test("A reference-linked reply resumes its parent's chat and includes both messages in the fallback prompt")
    func referenceLinkedThread() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let ai = RecordingBackend()
        func linked(_ id: String, identifier: String) -> MessageHeader {
            MessageHeader(
                id: id, threadID: identifier, folderID: inbox.id, from: Correspondent(email: "ada@example.org"),
                subject: "Project \(id)", snippet: "Update", date: .now, messageID: identifier
            )
        }
        let root = linked("parent", identifier: "parent@example.org")
        let reply = linked("reply", identifier: "reply@example.org")
        let controller = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: ai, store: store, search: { _, _ in [] }
        )
        let members = [root, reply].map { ConversationMember(sourceID: source, header: $0) }
        func select(_ member: ConversationMember, members: [ConversationMember]) throws {
            try controller.configure(
                scope: .thread(id: member.header.threadID), sourceID: source, aiBackend: ai,
                activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source,
                    selectedMessageID: member.header.id, selectedThreadID: member.header.threadID,
                    selectedFolderID: member.header.folderID
                ),
                thread: ConversationSnapshot(anchor: member.location, members: members, coverage: .cached),
                search: { _, _ in [] }
            )
        }
        try select(members[1], members: [members[1]])
        controller.draft = "Continue here"
        let key = controller.conversationKey
        try select(members[0], members: members)
        #expect(controller.conversationKey == key)
        #expect(controller.draft == "Continue here")
        await controller.send(userText: "Thread question")
        let prompt = await ai.last
        #expect(prompt.contains { $0.content.contains(root.subject) })
        #expect(prompt.contains { $0.content.contains(reply.subject) })
        try select(members[1], members: members)
        #expect(controller.turns.first == .user("Thread question"))
        let duplicate = ConversationMember(sourceID: source, header: linked("unrelated", identifier: reply.threadID))
        func isCurrent(_ message: MessageHeader, folder: String) -> Bool {
            controller.matchesSession(
                scope: .thread(id: message.threadID), sourceID: source, aiBackend: ai, aiRouteRevision: 0,
                focusedFolder: nil, activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source, selectedMessageID: message.id,
                    selectedThreadID: message.threadID, selectedFolderID: folder
                )
            )
        }
        #expect(isCurrent(reply, folder: inbox.id))
        #expect(!isCurrent(duplicate.header, folder: inbox.id))
        #expect(!isCurrent(reply, folder: "archive"))
        try select(duplicate, members: [duplicate])
        #expect(controller.conversationKey != key)
        #expect(controller.turns.isEmpty)
        #expect(controller.draft.isEmpty)
    }

    @Test("Opening a newly cached parent keeps the first reply's pending answer in the thread")
    func liveLinkedThread() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let ai = RecordingBackend {
            signal.yield(())
            for await _ in gate {}
        }
        let controller = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: ai, store: store, search: { _, _ in [] }
        )
        func member(_ id: String, at seconds: TimeInterval) -> ConversationMember {
            let identifier = "\(id)@example.org"
            let message = MessageHeader(
                id: id, threadID: identifier, folderID: inbox.id, from: Correspondent(email: "ada@example.org"),
                subject: "Project \(id)", snippet: "Update", date: Date(timeIntervalSince1970: seconds),
                messageID: identifier
            )
            return ConversationMember(sourceID: source, header: message)
        }
        let parent = member("parent", at: 1)
        let reply = member("reply", at: 2)
        func select(_ anchor: ConversationMember, members: [ConversationMember]) throws {
            try controller.configure(
                scope: .thread(id: anchor.header.threadID), sourceID: source, aiBackend: ai,
                activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source, selectedMessageID: anchor.header.id,
                    selectedThreadID: anchor.header.threadID, selectedFolderID: inbox.id
                ),
                thread: ConversationSnapshot(anchor: anchor.location, members: members, coverage: .cached),
                search: { _, _ in [] }
            )
        }
        try select(reply, members: [reply])
        let initial = try #require(controller.conversationKey)
        controller.draft = "Thread question"
        let task = controller.submit(userText: controller.draft, starterIntent: nil, allowAttachmentReading: false)
        defer { release.finish() }
        Task {
            await task.value
            signal.finish()
        }
        for await _ in started {
            break
        }
        #expect(controller.draft.isEmpty)
        try select(parent, members: [parent, reply])
        #expect(controller.conversationKey == initial)
        #expect(controller.isSending)
        release.finish()
        await task.value
        #expect(controller.turns.count == 2)
        #expect(store.exchanges(for: initial).first?.answer == "Summary")
    }

    @Test("A queued send cannot cross a provider refresh, and its draft remains in the original chat")
    func queuedSend() async {
        let store = MailboxChatStore(fileURL: nil)
        let ai = RecordingBackend()
        let selected = header("selected")
        let search: MailboxChatSearch = { _, _ in [selected] }
        let controller = MailboxChatController(
            scope: .account, sourceID: source, aiBackend: ai, store: store, search: search
        )
        controller.configure(scope: sender, sourceID: source, aiBackend: ai, search: search)
        controller.draft = "Waiting question"
        let task = controller.submit(userText: controller.draft, starterIntent: nil, allowAttachmentReading: false)
        controller.configure(scope: sender, sourceID: source, aiBackend: ai, aiRouteRevision: 1, search: search)
        await task.value
        #expect(await ai.last.isEmpty)
        #expect(controller.turns.isEmpty)
        #expect(controller.draft == "Waiting question")
    }

    @Test("A queued thread question stays in the draft if its anchor changes before dispatch")
    func queuedThreadAnchor() async throws {
        let ai = RecordingBackend()
        let scope = MailboxChatScope.thread(id: "one")
        let members = ["first", "second"].map { ConversationMember(sourceID: source, header: header($0)) }
        let controller = MailboxChatController(
            scope: scope, sourceID: source, aiBackend: ai, store: MailboxChatStore(fileURL: nil), search: { _, _ in [] }
        )
        func select(_ anchor: ConversationMember) throws {
            try controller.configure(
                scope: scope, sourceID: source, aiBackend: ai, focusedFolder: inbox,
                activeContext: MailboxAgentActiveContext(
                    accountID: source.accountID, sourceID: source, selectedMessageID: anchor.header.id,
                    selectedThreadID: anchor.header.threadID, selectedFolderID: inbox.id
                ),
                thread: ConversationSnapshot(anchor: anchor.location, members: members, coverage: .cached),
                search: { _, _ in [] }
            )
        }
        try select(members[0])
        controller.draft = "Explain this reply"
        let task = controller.submit(userText: controller.draft, starterIntent: nil, allowAttachmentReading: false)
        try select(members[1])
        await task.value
        #expect(await ai.last.isEmpty)
        #expect(controller.turns.isEmpty)
        #expect(controller.draft == "Explain this reply")
    }

    @Test("Double Send queues one question even when the answer is an immediate local clarification")
    func duplicateSubmission() async {
        let controller = MailboxChatController(
            scope: .folder, sourceID: source, aiBackend: RecordingBackend(), focusedFolder: nil,
            search: { _, _ in [] }
        )
        controller.draft = "What needs my attention?"
        let first = controller.submit(userText: controller.draft, starterIntent: nil, allowAttachmentReading: false)
        let second = controller.submit(userText: controller.draft, starterIntent: nil, allowAttachmentReading: false)
        await first.value
        await second.value
        #expect(controller.turns.first == .user("What needs my attention?"))
        #expect(controller.turns.count == 2)
        guard case .clarification = controller.turns.last else {
            Issue.record("An unavailable folder should produce a clarification")
            return
        }
    }

    @Test("The retained inspector and full page share completed turns, drafts and resets")
    func sharedSurfaces() async {
        let store = MailboxChatStore(fileURL: nil)
        let backend = RecordingBackend()
        let message = header("selected")
        let search: MailboxChatSearch = { _, _ in [message] }
        func makeController() -> MailboxChatController {
            let controller = MailboxChatController(
                scope: .folder, sourceID: source, aiBackend: backend, store: store, search: search
            )
            controller.configure(scope: .folder, sourceID: source, aiBackend: backend, focusedFolder: inbox, search: search)
            return controller
        }
        let inspector = makeController()
        let page = makeController()
        page.draft = "My question"
        #expect(inspector.draft == page.draft)
        await page.send(userText: "What happened?")
        #expect(page.turns.count == 2)
        #expect(inspector.turns == page.turns)
        inspector.startOver()
        #expect(page.turns.isEmpty)
        #expect(page.draft.isEmpty)
    }

    @Test("Try Again preserves the next draft and does not consume its attachment permission")
    func retryKeepsDraft() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let backend = RecordingBackend()
        let message = header("selected")
        let search: MailboxChatSearch = { _, _ in [message] }
        let controller = MailboxChatController(
            scope: .folder, sourceID: source, aiBackend: backend, store: store, search: search
        )
        controller.configure(scope: .folder, sourceID: source, aiBackend: backend, focusedFolder: inbox, search: search)
        controller.draft = "Check the attached contract"
        let retry = controller.submit(
            userText: "What happened?", starterIntent: nil, allowAttachmentReading: true, origin: .retry
        )
        await retry.value
        #expect(controller.draft == "Check the attached contract")
        // Attachment-enabled answers are excluded from shared history.
        let key = try #require(controller.conversationKey)
        #expect(store.exchanges(for: key).map(\.question) == ["What happened?"])
    }

    @Test("Overlapping sends in the inspector and full page preserve both replies and follow-up context", .timeLimit(.minutes(1)))
    func overlappingSurfaces() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let slow = RecordingBackend {
            signal.yield(())
            for await _ in gate {}
        }
        let message = header("selected")
        let search: MailboxChatSearch = { _, _ in [message] }
        func makeController(_ backend: RecordingBackend) -> MailboxChatController {
            let controller = MailboxChatController(
                scope: .folder, sourceID: source, aiBackend: backend, store: store, search: search
            )
            controller.configure(scope: .folder, sourceID: source, aiBackend: backend, focusedFolder: inbox, search: search)
            return controller
        }
        let inspector = makeController(slow)
        let page = makeController(RecordingBackend())
        let task = Task {
            await inspector.send(userText: "What happened?")
            signal.finish()
        }
        for await _ in started {
            break
        }
        let local = try #require(inspector.lastSubmittedQuestionID)
        #expect(AssistantExchange.split(inspector.turns).last?.id == local)
        await page.send(userText: "Who replied?")
        let remote = try #require(page.lastSubmittedQuestionID)
        let key = try #require(inspector.conversationKey)
        page.setReadingPosition(remote, for: key)
        #expect(inspector.isSending)
        #expect(inspector.turns == [.user("What happened?")])
        release.finish()
        await task.value

        #expect(store.exchanges(for: key).map(\.question) == ["Who replied?", "What happened?"])
        let reopened = makeController(RecordingBackend())
        for controller in [inspector, page, reopened] {
            #expect(controller.turns == page.turns)
            #expect(AssistantExchange.split(controller.turns).map(\.id) == [remote, local])
        }
        #expect(store.readingPosition(for: key) == remote)
        #expect(inspector.lastSubmittedQuestionID == local)
        #expect(page.lastSubmittedQuestionID == remote)
        #expect(reopened.lastSubmittedQuestionID == nil)
        await inspector.send(userText: "And then?")
        #expect(inspector.lastSubmittedQuestionID != local)
        #expect(page.lastSubmittedQuestionID == remote)
        let prompt = await slow.last
        #expect(prompt.contains(AIMessage(role: .user, content: "Who replied?")))
        #expect(prompt.contains(AIMessage(role: .user, content: "What happened?")))
    }

    @Test("Inbox prompts never name a message selected outside Inbox")
    func selectionBoundary() {
        let selected = MailboxAgentActiveContext(
            accountID: source.accountID, sourceID: source, selectedMessageID: "archive-message",
            selectedThreadID: "archive-thread", selectedSenderName: "Ada", selectedSenderEmail: "ada@example.com",
            selectedFolderID: "archive", selectedFolderName: "Archive"
        )
        let context = MailboxChatController.resolvedActiveContext(
            explicit: selected, scope: .folder, sourceID: source, focusedFolder: inbox
        )
        #expect(context.restrictedFolderID == inbox.id)
        #expect(context.selectedFolderName == inbox.name)
        #expect(context.selectedSenderEmail == nil)
        #expect(context.selectedSenderName == nil)
        #expect(context.selectedThreadID == nil)
        #expect(context.selectedMessageID == nil)
    }

    @Test("Removing an account invalidates a waiting request and every live copy of the draft")
    func lateCompletion() async throws {
        let store = MailboxChatStore(fileURL: nil)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let message = header("late")
        let search: MailboxChatSearch = { _, _ in
            signal.yield(())
            for await _ in gate {}
            return [message]
        }
        let backend = RecordingBackend()
        let controller = MailboxChatController(
            scope: .folder, sourceID: source, aiBackend: backend, focusedFolder: inbox, store: store, search: search
        )
        controller.configure(scope: .folder, sourceID: source, aiBackend: backend, focusedFolder: inbox, search: search)
        controller.draft = "Draft"
        let task = Task { await controller.send(userText: "Delivery status?") }
        for await _ in started {
            break
        }
        await store.removeAccount(source.accountID)
        release.finish()
        await task.value
        #expect(controller.turns.isEmpty)
        #expect(controller.draft.isEmpty)
        #expect(await backend.last.isEmpty)
    }

    @Test("The quit deadline can stop waiting without cancelling a chat save", .timeLimit(.minutes(1)))
    func boundedFlush() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let write = Task<Void, Error> {
            for await _ in gate {}
            try Task.checkCancellation()
        }
        defer { release.finish() }
        let waiting = Task { try await MailboxChatStore.waitForWrite(write) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(!write.isCancelled)
        release.finish()
        try await write.value
    }

    @Test("Flush observes the replacement queued while the first write was running")
    func flushFollowsReplacement() async {
        let first = Task<Void, Error> {}
        let replacement = Task<Void, Error> { throw CocoaError(.fileWriteNoPermission) }
        var pending = first
        await #expect(throws: CocoaError.self) {
            try await MailboxChatStore.waitForWrites {
                defer { pending = replacement }
                return pending
            }
        }
    }

    @Test("An unreadable archive stays intact and a failed write is visible")
    func archiveUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("history.brv1")
        let invalid = Data("not a sealed archive".utf8)
        try invalid.write(to: url)
        let store = MailboxChatStore(fileURL: url, cipher: .ephemeral())
        await store.prepare()
        #expect(store.isUnavailable)
        let pair = MailboxChatExchange(question: "Question", answer: "Answer")
        let target = try key(.folder)
        store.append(pair, to: target)
        #expect(try Data(contentsOf: url) == invalid)
        let blocked = MailboxChatStore(fileURL: url.appendingPathComponent("file"), cipher: .ephemeral())
        await blocked.prepare()
        blocked.append(pair, to: target)
        await #expect(throws: (any Error).self) { try await blocked.flush() }
        #expect(blocked.isUnavailable)
        #expect(blocked.exchanges(for: target) == [pair])
    }

    @Test("Turning off history removes the archive, keeps live answers, and excludes old text on opt-in")
    func retention() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.brv1")
        let cipher = LocalStoreCipher.ephemeral()
        let store = MailboxChatStore(fileURL: url, cipher: cipher)
        await store.prepare()
        let target = try key(.folder)
        let citation = MailboxChatCitation(
            id: "id", folderID: "INBOX", sourceID: source, subject: "Raw subject", date: .now, snippet: "Raw snippet"
        )
        let pair = MailboxChatExchange(question: "Remember this?", answer: "Yes", citations: [citation])
        store.append(pair, to: target)
        try await store.flush()
        let decoded = try String(decoding: cipher.open(Data(contentsOf: url)), as: UTF8.self)
        #expect(!decoded.contains("Raw subject"))
        #expect(!decoded.contains("Raw snippet"))
        store.setSavesHistory(false)
        store.append(MailboxChatExchange(question: "Off the record", answer: "Only in RAM"), to: target)
        try await store.flush()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.exchanges(for: target).first?.citations == [citation])
        store.setSavesHistory(true)
        let fresh = MailboxChatExchange(question: "A fresh question", answer: "Saved")
        store.append(fresh, to: target)
        try await store.flush()
        let restored = MailboxChatStore(fileURL: url, cipher: cipher)
        await restored.prepare()
        #expect(restored.exchanges(for: target) == [fresh])
    }

    private actor RecordingBackend: AIBackend {
        let identifier = "test"
        let displayName = "Test"
        let transparencyLabel = "Test"
        private(set) var last: [AIMessage] = []
        private let beforeReply: @Sendable () async -> Void

        init(beforeReply: @escaping @Sendable () async -> Void = {}) {
            self.beforeReply = beforeReply
        }

        func generateReply(to messages: [AIMessage], instruction: String?) async throws -> AIResponse {
            last = messages
            await beforeReply()
            return AIResponse(text: "Summary")
        }

        func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
            AIResponse(text: "")
        }
    }
}
