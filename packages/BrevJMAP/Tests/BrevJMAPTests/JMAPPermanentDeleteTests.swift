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
@testable import BrevJMAP
import Foundation
import Testing

@Suite("JMAP permanent delete")
struct JMAPPermanentDeleteTests {
    private static func loadedBackend(
        on server: FakeJMAPServer,
        store: SQLiteJMAPAccountStore
    ) async throws -> JMAPBackend {
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        _ = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: nil)
        _ = try await backend.messages(in: FakeJMAPServer.trash, pageToken: nil)
        return backend
    }

    /// Row IDs in memory and on disk, which must agree.
    private static func cachedIDs(
        in folder: Folder,
        backend: JMAPBackend,
        store: SQLiteJMAPAccountStore
    ) async throws -> [String] {
        let memory = backend.loadedMessageIDs(in: folder.id)
        let disk = try await store.headers(accountID: backend.account.id, folderID: folder.id, limit: nil, since: nil)
        #expect(Set(memory) == Set(disk.map(\.id)))
        return memory.sorted()
    }

    @Test("deleting a trashed message that Brev copied to Inbox keeps the Inbox copy")
    func copiedMessageSurvivesDeleteFromTrash() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "receipt", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)

        try await backend.copy(messageIDs: ["receipt"], to: FakeJMAPServer.inbox)
        try await backend.delete(messageIDs: ["receipt"], sourceID: FakeJMAPServer.sourceID)

        #expect(await server.destroyedIDs.isEmpty)
        #expect(await server.mailboxes(of: "receipt") == ["mb-inbox"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.inbox, backend: backend, store: store) == ["receipt"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("a message restored on another device is left alone and reported")
    func restoredMessageIsLeftAlone() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        for id in ["old", "gone", "restored"] {
            await server.seed(id: id, in: ["mb-trash"])
        }
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.refile(id: "restored", in: ["mb-inbox"])
        await server.remove(id: "gone")

        let error = await #expect(throws: PartialMutationError.self) {
            try await backend.delete(messageIDs: ["restored", "gone", "old"], sourceID: FakeJMAPServer.sourceID)
        }

        #expect(error?.completedMessageIDs == ["gone", "old"])
        #expect(error?.localizedDescription.contains("no longer in Trash") == true)
        #expect(await server.mailboxes(of: "restored") == ["mb-inbox"])
        #expect(await server.destroyedIDs == ["old"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.inbox, backend: backend, store: store) == ["restored"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("a message only in Trash is destroyed once even when its ID repeats")
    func trashOnlyMessageIsDestroyedOnce() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)

        try await backend.delete(messageIDs: ["newsletter", "newsletter"], sourceID: FakeJMAPServer.sourceID)

        #expect(await server.destroyedIDs == ["newsletter"])
        #expect(await server.mailboxes(of: "newsletter") == nil)
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("emptying Trash keeps messages that are also filed elsewhere")
    func emptyingTrashKeepsCopiedMessage() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "receipt", in: ["mb-trash"])
        await server.seed(id: "newsletter", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)

        try await backend.copy(messageIDs: ["receipt"], to: FakeJMAPServer.inbox)
        try await backend.flushFolder(id: FakeJMAPServer.trash.id)

        #expect(await server.destroyedIDs == ["newsletter"])
        #expect(await server.mailboxes(of: "receipt") == ["mb-inbox"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.inbox, backend: backend, store: store) == ["receipt"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("the first delete moves a message to Trash and the second destroys it")
    func secondDeleteDestroys() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-inbox"])
        let backend = try await Self.loadedBackend(on: server, store: store)

        try await backend.delete(messageIDs: ["newsletter"], sourceID: FakeJMAPServer.sourceID)
        #expect(await server.mailboxes(of: "newsletter") == ["mb-trash"])
        let trashed = try await backend.messages(in: FakeJMAPServer.trash, pageToken: nil).headers
        #expect(trashed.map(\.id) == ["newsletter"])

        try await backend.delete(messageIDs: ["newsletter"], sourceID: FakeJMAPServer.sourceID)
        #expect(await server.mailboxes(of: "newsletter") == nil)
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("without a Trash mailbox, a message that is also filed elsewhere is kept and reported")
    func deleteWithoutTrashKeepsMessageFiledElsewhere() async throws {
        let server = FakeJMAPServer(mailboxRoles: ["inbox", "drafts", "sent", "archive"])
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-inbox"])
        await server.seed(id: "receipt", in: ["mb-inbox", "mb-archive"])
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        _ = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: nil)
        _ = try await backend.messages(in: FakeJMAPServer.archive, pageToken: nil)

        let error = await #expect(throws: PartialMutationError.self) {
            try await backend.delete(messageIDs: ["receipt", "newsletter"], sourceID: FakeJMAPServer.sourceID)
        }

        #expect(error?.completedMessageIDs == ["newsletter"])
        #expect(error?.localizedDescription.contains("also in another folder") == true)
        #expect(await server.mailboxes(of: "receipt") == ["mb-inbox", "mb-archive"])
        #expect(await server.mailboxes(of: "newsletter") == nil)
        for folder in [FakeJMAPServer.inbox, FakeJMAPServer.archive] {
            #expect(try await Self.cachedIDs(in: folder, backend: backend, store: store) == ["receipt"])
        }

        // The way out that the error names.
        try await backend.move(messageIDs: ["receipt"], to: FakeJMAPServer.archive)
        try await backend.delete(messageIDs: ["receipt"], sourceID: FakeJMAPServer.sourceID)
        #expect(await server.mailboxes(of: "receipt") == nil)
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.archive, backend: backend, store: store).isEmpty)
    }

    @Test("a message restored while the delete is on its way to the server is kept")
    func messageRestoredDuringDeleteIsKept() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "receipt", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.interruptDestroys { await server.refile(id: "receipt", in: ["mb-inbox"]) }

        let error = await #expect(throws: MailBackendError.self) {
            try await backend.delete(messageIDs: ["receipt"], sourceID: FakeJMAPServer.sourceID)
        }

        #expect(error?.localizedDescription.contains("no longer in Trash") == true)
        #expect(await server.mailboxes(of: "receipt") == ["mb-inbox"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.inbox, backend: backend, store: store) == ["receipt"])
    }

    @Test("other changes in the account delay a permanent delete, and one that never settles changes nothing",
          arguments: [2, 3])
    func unrelatedChangesAreReadAgain(interruptions: Int) async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.interruptDestroys(interruptions) { await server.seed(id: "new", in: ["mb-inbox"]) }

        if interruptions < 3 {
            try await backend.flushFolder(id: FakeJMAPServer.trash.id)
            #expect(await server.mailboxes(of: "newsletter") == nil)
        } else {
            let error = await #expect(throws: MailBackendError.self) {
                try await backend.flushFolder(id: FakeJMAPServer.trash.id)
            }
            #expect(error?.localizedDescription.contains("not deleted") == true)
            #expect(await server.mailboxes(of: "newsletter") == ["mb-trash"])
            #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store) == ["newsletter"])
        }
    }

    @Test("without a server state, a permanent delete still goes by where the server files each message now",
          arguments: [false, true])
    func deletesWithoutServerState(emptiesTrash: Bool) async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        for id in ["newsletter", "restored"] {
            await server.seed(id: id, in: ["mb-trash"])
        }
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.refile(id: "restored", in: ["mb-inbox"])
        await server.omitEmailState()

        if emptiesTrash {
            try await backend.flushFolder(id: FakeJMAPServer.trash.id)
        } else {
            try await backend.delete(messageIDs: ["newsletter"], sourceID: FakeJMAPServer.sourceID)
            let error = await #expect(throws: MailBackendError.self) {
                try await backend.delete(messageIDs: ["restored"], sourceID: FakeJMAPServer.sourceID)
            }
            #expect(error?.localizedDescription.contains("no longer in Trash") == true)
        }

        #expect(await server.destroyedIDs == ["newsletter"])
        #expect(await server.mailboxes(of: "restored") == ["mb-inbox"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    /// A server with more messages in Trash than one page or one batch holds.
    private static func serverWithFullTrash(count: Int = 1100) async -> FakeJMAPServer {
        let server = FakeJMAPServer()
        for index in 0 ..< count {
            await server.seed(id: "old-\(1000 + index)", in: ["mb-trash"])
        }
        return server
    }

    @Test("emptying Trash deletes every page when the query index keeps listing deleted messages")
    func emptyingTrashReadsEveryPageOfStaleIndex() async throws {
        let server = await Self.serverWithFullTrash()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.freezeQueryIndex()

        try await backend.flushFolder(id: FakeJMAPServer.trash.id)

        #expect(await server.emails.isEmpty)
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("emptying Trash deletes a message trashed so recently that the query index does not list it")
    func emptyingTrashDeletesMessageMissingFromIndex() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-inbox"])
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.freezeQueryIndex()

        try await backend.delete(messageIDs: ["newsletter"], sourceID: FakeJMAPServer.sourceID)
        try await backend.flushFolder(id: FakeJMAPServer.trash.id)

        #expect(await server.mailboxes(of: "newsletter") == nil)
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }

    @Test("emptying Trash skips nothing when another device deletes from it meanwhile, or changes nothing",
          arguments: [2, 3])
    func emptyingTrashReadsMovedListAgain(interruptions: Int) async throws {
        let server = await Self.serverWithFullTrash()
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.interruptLaterPages(interruptions) {
            if let first = await server.emails.keys.min() { await server.remove(id: first) }
        }

        if interruptions < 3 {
            try await backend.flushFolder(id: FakeJMAPServer.trash.id)
            #expect(await server.emails.isEmpty)
        } else {
            let error = await #expect(throws: MailBackendError.self) {
                try await backend.flushFolder(id: FakeJMAPServer.trash.id)
            }
            #expect(error?.localizedDescription.contains("not deleted") == true)
            #expect(await server.destroyedIDs.isEmpty)
        }
    }

    @Test("emptying Trash never succeeds on a server that lists only one message at a time")
    func emptyingTrashNeedsWholeList() async throws {
        let server = FakeJMAPServer(queryPageLimit: 1)
        for id in ["first", "second"] {
            await server.seed(id: id, in: ["mb-trash"])
        }
        let backend = server.makeBackend()
        try await backend.connect()

        await #expect(throws: MailBackendError.self) {
            try await backend.flushFolder(id: FakeJMAPServer.trash.id)
        }

        #expect(await server.emails.count == 2)
    }

    @Test("emptying Trash keeps a message that arrives there after the user confirmed")
    func emptyingTrashKeepsLaterMessage() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "newsletter", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.interruptDestroys {
            await server.seed(id: "later", in: ["mb-trash"])
            _ = try await backend.messages(in: FakeJMAPServer.trash, pageToken: nil)
        }

        try await backend.flushFolder(id: FakeJMAPServer.trash.id)

        #expect(await server.emails.keys.sorted() == ["later"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store) == ["later"])
    }

    @Test("emptying Trash keeps a restored message that the query index still lists there")
    func emptyingTrashKeepsRestoredMessage() async throws {
        let server = FakeJMAPServer()
        let store = try SQLiteJMAPAccountStore.inMemory()
        await server.seed(id: "restored", in: ["mb-trash"])
        let backend = try await Self.loadedBackend(on: server, store: store)
        await server.freezeQueryIndex()
        await server.refile(id: "restored", in: ["mb-inbox"])

        try await backend.flushFolder(id: FakeJMAPServer.trash.id)

        #expect(await server.mailboxes(of: "restored") == ["mb-inbox"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.inbox, backend: backend, store: store) == ["restored"])
        #expect(try await Self.cachedIDs(in: FakeJMAPServer.trash, backend: backend, store: store).isEmpty)
    }
}
