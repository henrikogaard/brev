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
        let memory = try await backend.cachedMessageHeaders(in: folder, sourceID: FakeJMAPServer.sourceID).map(\.id)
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

        let error = await #expect(throws: MailBackendError.self) {
            try await backend.delete(messageIDs: ["restored", "gone", "old"], sourceID: FakeJMAPServer.sourceID)
        }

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
}
