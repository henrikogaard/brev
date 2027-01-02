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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail bulk changes")
struct GmailBulkMutationTests {
    // MARK: Requests

    @Test("moving messages to a label takes one request per thousand and fetches nothing again")
    func moveRequests() async throws {
        let box = try await BulkMailbox(count: 1001)
        defer { box.remove() }
        try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.work)
        #expect(await box.server.requests == ["batchModify", "batchModify"])
        #expect(try await box.outdatedIDs().isEmpty)
        #expect(try await box.labels("m0000") == ["UNREAD", "work"])
        #expect(try await box.store.message(accountID: BulkMailbox.account.id, messageID: "m0000")?.snippet == "Kept")
    }

    @Test("a move tells open lists which folders the messages left", arguments: [BulkMailbox.work, BulkMailbox.trash])
    func moveIsAnnounced(to folder: Folder) async throws {
        let box = try await BulkMailbox(count: 3, labels: ["INBOX", "UNREAD", "STARRED"])
        defer { box.remove() }
        let stream = box.backend.subscribeToChanges()
        try await box.backend.move(messageIDs: box.ids, to: folder)
        var left: [String: [String]] = [:]
        for await event in stream {
            if case .messagesRemoved(let folderID, let ids) = event { left[folderID] = ids }
            if case .folderRefreshed(folder.id) = event { break }
        }
        #expect(left["INBOX"] == box.ids)
        #expect(left["ALL_MAIL"] == (folder == BulkMailbox.trash ? box.ids : nil))
        // The messages stay starred in Trash, but Gmail lists them only there.
        #expect(left["STARRED"] == (folder == BulkMailbox.trash ? box.ids : nil))
        #expect(left["UNREAD"] == nil)
    }

    @Test("a move that stops halfway announces the messages that were moved")
    func partialMoveIsAnnounced() async throws {
        let box = try await BulkMailbox(count: 4, queues: false)
        defer { box.remove() }
        await box.server.set(.refuse(403), for: "trash", id: box.ids[3])
        let stream = box.backend.subscribeToChanges()
        await #expect(throws: PartialMutationError.self) {
            try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.trash)
        }
        for await event in stream {
            guard case .messagesRemoved("INBOX", let ids) = event else { continue }
            #expect(ids == Array(box.ids.prefix(3)))
            break
        }
    }

    @Test("mail that only a search in Gmail has found can be changed, moved, deleted and put back")
    func changesMailThatIsNotStored() async throws {
        let box = try await BulkMailbox(count: 4)
        defer { box.remove() }
        try await box.store.apply(GmailStoreDelta(accountID: BulkMailbox.account.id, removedMessageIDs: box.ids))
        try await box.backend.setRead(true, for: ["m0000"])
        try await box.backend.move(messageIDs: ["m0001"], to: BulkMailbox.work)
        let undo = try #require(try await box.backend.moveWithUndo(
            messageIDs: ["m0002"], from: BulkMailbox.inbox, to: BulkMailbox.trash, sourceID: BulkMailbox.source
        ))
        try await box.backend.delete(messageIDs: ["m0003"])
        #expect(try await box.outdatedIDs().isEmpty)
        #expect(try await box.labels("m0000") == ["INBOX"])
        #expect(try await box.labels("m0001") == ["UNREAD", "work"])
        #expect(try await box.labels("m0003") == ["TRASH", "UNREAD"])
        _ = try await undo.restore()
        #expect(try await box.labels("m0002") == ["INBOX", "UNREAD"])
    }

    @Test("a deletion, a junk report and a move with Undo are announced as well")
    func otherMovesAreAnnounced() async throws {
        let box = try await BulkMailbox(count: 3)
        defer { box.remove() }
        let stream = box.backend.subscribeToChanges()
        try await box.backend.delete(messageIDs: ["m0000"])
        try await box.backend.setJunk(true, for: ["m0001"])
        let undo = try #require(try await box.backend.moveWithUndo(
            messageIDs: ["m0002"], from: BulkMailbox.inbox, to: BulkMailbox.work, sourceID: BulkMailbox.source
        ))
        _ = try await undo.restore()
        var left: [String: [String]] = [:]
        var refreshed: [String] = []
        for await event in stream {
            if case .messagesRemoved(let folderID, let ids) = event { left[folderID, default: []] += ids }
            guard case .folderRefreshed(let folderID) = event else { continue }
            refreshed.append(folderID)
            if folderID == "INBOX" { break }
        }
        #expect(left == ["INBOX": box.ids, "ALL_MAIL": ["m0000", "m0001"]])
        #expect(refreshed == ["TRASH", "SPAM", "work", "work", "INBOX"])
    }

    @Test("messages in Trash are taken out of it before they are moved together")
    func moveOutOfTrash() async throws {
        let box = try await BulkMailbox(count: 6, labels: ["TRASH", "STARRED"])
        defer { box.remove() }
        try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.inbox)
        #expect(await box.server.requests == Array(repeating: "untrash", count: 6) + ["batchModify"])
        #expect(try await box.labels("m0003") == ["INBOX", "STARRED"])
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("moving to Trash takes one request per message, a few at a time", arguments: [false, true])
    func trashRequests(isDelete: Bool) async throws {
        let box = try await BulkMailbox(count: 120)
        defer { box.remove() }
        if isDelete { try await box.backend.delete(messageIDs: box.ids) }
        else { try await box.backend.move(messageIDs: box.ids + box.ids, to: BulkMailbox.trash) }
        #expect(await box.server.requests == Array(repeating: "trash", count: 120))
        #expect(await (2 ... 4).contains(box.server.maximumConcurrency))
        #expect(try await box.labels("m0119") == ["TRASH", "UNREAD"])
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("a Trash answer without labels is looked up in batches")
    func trashWithoutLabels() async throws {
        let box = try await BulkMailbox(count: 20)
        defer { box.remove() }
        await box.server.setOmitsLabels(true)
        try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.trash)
        #expect(await box.server.requests == Array(repeating: "trash", count: 20) + ["batch"])
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("a label that is new in Gmail does not stop a move to Trash from being stored")
    func trashWithUnknownLabel() async throws {
        let box = try await BulkMailbox(count: 2)
        defer { box.remove() }
        // Another app adds a label that this device has not synced.
        await box.modifyElsewhere(["m0000"], add: ["new-label"])
        try await box.backend.delete(messageIDs: box.ids)
        #expect(try await box.labels("m0000") == ["TRASH", "UNREAD"])
        #expect(try await box.labels("m0001") == ["TRASH", "UNREAD"])
    }

    @Test("the next history sync corrects labels that were worked out here")
    func historyWins() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        await mailbox.server.deliver(id: "a")
        await mailbox.server.deliver(id: "b")
        let backend = try await mailbox.connect()
        try await backend.move(messageIDs: ["a", "b"], to: Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail))
        #expect(try await mailbox.store.messageLabelIDs(accountID: TestMailbox.account.id, messageID: "a").isEmpty)
        // Another device puts one of them back.
        let elsewhere: any GmailAPIClientProtocol = mailbox.server
        _ = try await elsewhere.modifyMessageLabels(id: "a", addLabelIDs: ["INBOX"], removeLabelIDs: [])
        try await backend.refreshMailbox(for: mailbox.source)
        #expect(try await mailbox.store.messageLabelIDs(accountID: TestMailbox.account.id, messageID: "a") == ["INBOX"])
        #expect(try await mailbox.store.messageLabelIDs(accountID: TestMailbox.account.id, messageID: "b").isEmpty)
        await backend.disconnect()
    }

    // MARK: Labels of deleted mail

    private static func expectWork(_ box: BulkMailbox, lists ids: [String], trash: [String]) async throws {
        #expect(try await box.backend.messages(in: BulkMailbox.work, pageToken: nil).headers.map(\.id) == ids)
        #expect(await Set(box.backend.cachedMessageHeaders(messageIDs: box.ids, folderID: "work").keys) == Set(ids))
        let folders = try await box.backend.folders()
        let work = try #require(folders.first { $0.id == "work" })
        #expect(work.totalCount == ids.count)
        #expect(work.unreadCount == ids.count)
        #expect(folders.first { $0.id == "TRASH" }?.totalCount == trash.count)
        if !trash.isEmpty {
            #expect(try await box.backend.messages(in: BulkMailbox.trash, pageToken: nil).headers.map(\.id) == trash)
        }
    }

    @Test("mail deleted from a label leaves its list and count, and comes back when it is moved out of Trash")
    func deletedMailLeavesLabel() async throws {
        let box = try await BulkMailbox(count: 5, labels: ["UNREAD", "work"])
        defer { box.remove() }
        let deleted = Array(box.ids.prefix(2))
        try await box.backend.move(messageIDs: deleted, to: BulkMailbox.trash)
        // Gmail keeps the label on the message.
        #expect(try await box.labels("m0000") == ["TRASH", "UNREAD", "work"])
        try await Self.expectWork(box, lists: Array(box.ids.dropFirst(2)), trash: deleted)

        try await box.backend.move(messageIDs: deleted, to: BulkMailbox.inbox)
        try await Self.expectWork(box, lists: box.ids, trash: [])
    }

    @Test("Undo brings mail deleted from a label back to its list and count")
    func undoReturnsMailToLabel() async throws {
        let box = try await BulkMailbox(count: 4, labels: ["UNREAD", "work"])
        defer { box.remove() }
        let undo = try #require(try await box.backend.moveWithUndo(
            messageIDs: [box.ids[0]], from: BulkMailbox.work, to: BulkMailbox.trash, sourceID: BulkMailbox.source
        ))
        try await Self.expectWork(box, lists: Array(box.ids.dropFirst()), trash: [box.ids[0]])
        _ = try await undo.restore()
        try await Self.expectWork(box, lists: box.ids, trash: [])
    }

    // MARK: Partial failures

    @Test("messages that reached Trash are stored and reported when a later one is refused", arguments: [false, true])
    func refusedTrash(isDelete: Bool) async throws {
        let box = try await BulkMailbox(count: 130)
        defer { box.remove() }
        await box.server.set(.refuse(404), for: "trash", id: "m0115")
        let error = try #require(await #expect(throws: PartialMutationError.self) {
            if isDelete { try await box.backend.delete(messageIDs: box.ids) }
            else { try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.trash) }
        })
        #expect(error.underlying as? GmailAPIError == .httpFailure(statusCode: 404))
        let trashed = await box.server.labels.filter { $0.value.contains("TRASH") }.map(\.key).sorted()
        #expect(error.completedMessageIDs == trashed)
        #expect(Set(box.ids[..<115]).isSubset(of: trashed))
        #expect(!trashed.contains("m0129"))
        #expect(try await box.outdatedIDs().isEmpty)
        #expect(await box.queue.pending().isEmpty)
    }

    @Test("a change that Gmail refuses for every message throws the plain error")
    func refusedCompletely() async throws {
        let box = try await BulkMailbox(count: 10)
        defer { box.remove() }
        await box.server.set(.refuse(403), for: "trash")
        await box.server.set(.refuse(403), for: "batchModify")
        let refused = GmailAPIError.httpFailure(statusCode: 403)
        await #expect(throws: refused) { try await box.backend.delete(messageIDs: box.ids) }
        await #expect(throws: refused) { try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.trash) }
        await #expect(throws: refused) { try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.work) }
        await #expect(throws: refused) { try await box.backend.setRead(true, for: box.ids) }
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("only the messages Gmail did not confirm wait for the next replay")
    func queuesTheRest() async throws {
        let box = try await BulkMailbox(count: 130)
        defer { box.remove() }
        await box.server.set(.refuse(503), for: "trash", id: "m0110")
        try await box.backend.delete(messageIDs: box.ids)
        let trashed = await box.server.labels.filter { $0.value.contains("TRASH") }.map(\.key)
        let waiting = try #require(await box.queue.pending().first)
        #expect(waiting.kind == .delete)
        #expect(Set(waiting.messageIDs) == Set(box.ids).subtracting(trashed))
        #expect(try await box.outdatedIDs().isEmpty)

        await box.server.set(nil, for: "trash", id: "m0110")
        await box.server.resetRequests()
        await box.backend.replayOfflineMutations()
        #expect(await box.server.count(of: "trash") == waiting.messageIDs.count)
        #expect(await box.queue.pending().isEmpty)
        #expect(try await box.outdatedIDs().isEmpty)
        #expect(try await box.labels("m0129").contains("TRASH"))
    }

    @Test("without a queue, a passing failure also reports what was changed")
    func partialWithoutQueue() async throws {
        let box = try await BulkMailbox(count: 8, queues: false)
        defer { box.remove() }
        await box.server.set(.offline, for: "trash", id: "m0007")
        let error = try #require(await #expect(throws: PartialMutationError.self) {
            try await box.backend.delete(messageIDs: box.ids)
        })
        #expect(error.completedMessageIDs == Array(box.ids[..<7]))
        #expect(PartialMutationError.reason(for: error) as? GmailAPIError == .transportFailure)
    }

    @Test("a label change that fails in the second thousand keeps the first", arguments: [403, 503])
    func secondChunkFails(status: Int) async throws {
        let box = try await BulkMailbox(count: 1200)
        defer { box.remove() }
        await box.server.set(.refuse(status), for: "batchModify", id: "m1100")
        let first = Array(box.ids[..<1000])
        if status == 503 {
            try await box.backend.setRead(true, for: box.ids)
            #expect(await box.queue.pending().map(\.messageIDs) == [Array(box.ids[1000...])])
        } else {
            let error = try #require(await #expect(throws: PartialMutationError.self) {
                try await box.backend.setRead(true, for: box.ids)
            })
            #expect(error.completedMessageIDs == first)
            #expect(await box.queue.pending().isEmpty)
        }
        #expect(try await box.labels("m0999") == ["INBOX"])
        #expect(try await box.labels("m1000") == ["INBOX", "UNREAD"])
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("when Gmail refuses a bulk request, the messages it accepts one by one are stored")
    func refusedBulkRequest() async throws {
        let box = try await BulkMailbox(count: 5)
        defer { box.remove() }
        await box.server.set(.refuse(400), for: "batchModify")
        await box.server.set(.refuse(400), for: "modify", id: "m0003")
        let error = try #require(await #expect(throws: PartialMutationError.self) {
            try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.work)
        })
        #expect(error.completedMessageIDs == ["m0000", "m0001", "m0002"])
        #expect(try await box.outdatedIDs().isEmpty)
        #expect(try await box.labels("m0004") == ["INBOX", "UNREAD"])
    }

    @Test("a message that left Trash is stored that way when its move then fails")
    func moveFailsAfterUntrash() async throws {
        let box = try await BulkMailbox(count: 3, labels: ["TRASH"])
        defer { box.remove() }
        await box.server.set(.refuse(403), for: "batchModify")
        await #expect(throws: GmailAPIError.httpFailure(statusCode: 403)) {
            try await box.backend.move(messageIDs: box.ids, to: BulkMailbox.work)
        }
        #expect(try await box.labels("m0000").isEmpty)
        #expect(try await box.outdatedIDs().isEmpty)
    }

    @Test("a message that is not stored here is reported, and the others are moved")
    func missingMessage() async throws {
        let box = try await BulkMailbox(count: 2)
        defer { box.remove() }
        let error = try #require(await #expect(throws: PartialMutationError.self) {
            try await box.backend.move(messageIDs: ["m0000", "gone", "m0001"], to: BulkMailbox.work)
        })
        #expect(error.completedMessageIDs == ["m0000", "m0001"])
        guard case .notFound(id: "gone") = error.underlying as? MailBackendError else {
            Issue.record("Expected notFound, got \(error.underlying)")
            return
        }
    }

    @Test("permanent deletion reports the messages that are gone")
    func partialPermanentDelete() async throws {
        let box = try await BulkMailbox(count: 4, labels: ["TRASH"])
        defer { box.remove() }
        await box.server.set(.refuse(403), for: "delete", id: "m0002")
        let error = try #require(await #expect(throws: PartialMutationError.self) {
            try await box.backend.delete(messageIDs: box.ids)
        })
        #expect(error.completedMessageIDs == ["m0000", "m0001"])
        #expect(try await box.store.messages(accountID: BulkMailbox.account.id).map(\.id) == ["m0002", "m0003"])
    }

    // MARK: Replay and Undo

    @Test("a replay that stops halfway repeats only the rest, and a refusal concerns only the rest")
    func partialReplay() async throws {
        let box = try await BulkMailbox(count: 1200)
        defer { box.remove() }
        let mutation = PendingMutation(kind: .move(folderID: "work"), sourceID: BulkMailbox.source, messageIDs: box.ids)
        await box.queue.enqueue(mutation)
        await box.server.set(.refuse(503), for: "batchModify", id: "m1100")
        await box.backend.replayOfflineMutations()
        let waiting = try #require(await box.queue.pending().first)
        #expect(waiting.id == mutation.id)
        #expect(waiting.messageIDs == Array(box.ids[1000...]))
        #expect(try await box.outdatedIDs().isEmpty)

        await box.server.set(.refuse(403), for: "batchModify", id: "m1100")
        await box.queue.update(mutation)
        await box.backend.replayOfflineMutations()
        #expect(await box.queue.pending().isEmpty)
        #expect(await box.conflicts.conflicts().map(\.mutation.messageIDs) == [Array(box.ids[1000...])])
    }

    @Test("Undo of an interrupted move restores what was moved, also without Gmail's answer, and leaves the rest alone")
    func undoInterruptedMove() async throws {
        let box = try await BulkMailbox(count: 40)
        defer { box.remove() }
        // Only a move together with a draft from this device can be undone while the rest waits.
        try await box.store.setStagedDraft(
            GmailStagedDraft(draft: Draft(id: "local", subject: "Here"), isUnsynced: true), accountID: BulkMailbox.account.id
        )
        await box.server.set(.loseAnswer, for: "trash", id: "m0010")
        let undo = try #require(try await box.backend.moveWithUndo(
            messageIDs: box.ids + ["local"], from: BulkMailbox.inbox, to: BulkMailbox.trash, sourceID: BulkMailbox.source
        ))
        let waiting = try #require(await box.queue.pending().first).messageIDs
        #expect(waiting.contains("m0010"))
        #expect(await box.server.labels["m0010"]?.contains("TRASH") == true)
        #expect(!waiting.contains("m0009"))

        await box.server.resetRequests()
        _ = try await undo.restore()
        #expect(await box.queue.pending().isEmpty)
        #expect(await box.server.labels.values.allSatisfy { $0 == ["INBOX", "UNREAD"] })
        #expect(try await box.outdatedIDs().isEmpty)
        // The moved messages and the one without an answer, but none that Gmail was never asked about.
        #expect(await box.server.count(of: "untrash") == box.ids.count - waiting.count + 1)
    }

    // MARK: Cached headers

    @Test("cached headers for many messages take one store read and one label lookup")
    func cachedHeaders() async throws {
        let store = CountingAcceleratedGmailStore(base: InMemoryGmailAccountStore())
        let messages = (0 ..< 50).map { GmailMessage(id: "m\($0)", labelIDs: [$0 < 40 ? "INBOX" : "TRASH", "work"]) }
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: BulkMailbox.account.id,
            state: GmailAccountState(accountID: BulkMailbox.account.id, emailAddress: "bulk@example.com"),
            labels: [GmailLabel(id: "work", name: "Work")], messages: messages
        ))
        let client = GmailAPIClient(transport: GmailAPITransport(
            accessTokenProvider: BulkMailbox.BulkToken(), httpExecutor: BulkMailServer(labels: [:])
        ))
        let backend = GmailAPIBackend(account: BulkMailbox.account, transport: client, store: store, client: client)
        let provider = try #require(backend.extensionService(CachedMessageHeaderProviding.self))
        let ids = messages.map(\.id) + ["absent"]

        let inbox = await provider.cachedMessageHeaders(messageIDs: ids, folderID: "INBOX")
        #expect(Set(inbox.keys) == Set(ids[..<40]))
        #expect(await store.batchReadCount == 1)
        #expect(await store.labelReadCount == 1)
        #expect(await provider.cachedMessageHeaders(messageIDs: ids, folderID: "ALL_MAIL").count == 40)
        #expect(await provider.cachedMessageHeaders(messageIDs: ids, folderID: "work").count == 40)
        #expect(await provider.cachedMessageHeaders(messageIDs: ids, folderID: "TRASH").count == 10)
        let single = await provider.cachedMessageHeader(messageID: "m1", folderID: "INBOX")
        #expect(single != nil)
        #expect(single == inbox["m1"])
        #expect(await provider.cachedMessageHeader(messageID: "m45", folderID: "INBOX") == nil)
    }

    @Test("cached headers include drafts that exist only on this device")
    func cachedLocalDraftHeaders() async throws {
        let box = try await BulkMailbox(count: 1)
        defer { box.remove() }
        try await box.store.setStagedDraft(
            GmailStagedDraft(draft: Draft(id: "local", subject: "Here"), isUnsynced: true), accountID: BulkMailbox.account.id
        )
        let headers = await box.backend.cachedMessageHeaders(messageIDs: ["local", "m0000"], folderID: "DRAFT")
        #expect(headers.mapValues(\.subject) == ["local": "Here"])
        #expect(await box.backend.cachedMessageHeaders(messageIDs: ["local"], folderID: "INBOX").isEmpty)
    }
}
