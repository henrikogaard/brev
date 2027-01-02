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

@Suite("JMAP bulk changes that only partly succeed")
struct JMAPPartialChangeTests {
    enum Change: CaseIterable {
        case read, flag, color, move, trash, copy

        func apply(to ids: [String], on backend: JMAPBackend) async throws {
            switch self {
            case .read: try await backend.setRead(true, for: ids)
            case .flag: try await backend.setFlagged(true, for: ids)
            case .color: try await backend.setFlagColor(.green, for: ids)
            case .move: try await backend.move(messageIDs: ids, to: FakeJMAPServer.archive)
            case .trash: try await backend.delete(messageIDs: ids)
            case .copy: try await backend.copy(messageIDs: ids, to: FakeJMAPServer.archive)
            }
        }

        /// Whether the server has the change.
        func isDone(_ id: String, on server: FakeJMAPServer) async -> Bool {
            let keywords = await server.emails[id]?["keywords"]?.objectValue ?? [:]
            let mailboxes = await server.mailboxes(of: id)
            return switch self {
            case .read: keywords["$seen"] == .bool(true)
            case .flag, .color: keywords["$flagged"] == .bool(true)
            case .move: mailboxes == ["mb-archive"]
            case .trash: mailboxes == ["mb-trash"]
            case .copy: mailboxes == ["mb-inbox", "mb-archive"]
            }
        }

        /// The messages whose rows in `store` have the change.
        func changedIDs(in store: SQLiteJMAPAccountStore) async throws -> Set<String> {
            let folder = switch self {
            case .read, .flag, .color: "mb-inbox"
            case .move, .copy: "mb-archive"
            case .trash: "mb-trash"
            }
            let rows = try await store.headers(accountID: FakeJMAPServer.account.id, folderID: folder)
            return Set(rows.filter { row in
                switch self {
                case .read: row.isRead
                case .flag: row.isFlagged
                case .color: row.flagColor == .green
                case .move, .trash, .copy: true
                }
            }.map(\.id))
        }
    }

    private static let roles = ["inbox", "drafts", "sent", "trash", "archive"]

    private static func backend(
        on server: FakeJMAPServer, store: SQLiteJMAPAccountStore, folder: Folder = FakeJMAPServer.inbox
    ) async throws -> JMAPBackend {
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        var token: String?
        repeat {
            token = try await backend.messages(in: folder, pageToken: token).nextPageToken
        } while token != nil
        return backend
    }

    @Test("messages the server changed stay changed here when it refuses others", arguments: Change.allCases)
    func refusedMessage(change: Change) async throws {
        let server = FakeJMAPServer(mailboxRoles: Self.roles)
        let store = try SQLiteJMAPAccountStore.inMemory()
        for id in ["a", "locked", "b"] {
            await server.seed(id: id, in: ["mb-inbox"])
        }
        await server.lock(ids: ["locked"])
        let backend = try await Self.backend(on: server, store: store)

        let error = await #expect(throws: PartialMutationError.self) {
            try await change.apply(to: ["b", "locked", "a", "b"], on: backend)
        }

        #expect(error?.completedMessageIDs == ["b", "a"])
        #expect(error?.underlying is MailBackendError)
        #expect(await change.isDone("a", on: server))
        #expect(await !change.isDone("locked", on: server))
        #expect(try await change.changedIDs(in: store) == ["a", "b"])

        // Nothing changed, so there is nothing for the caller to keep.
        await #expect(throws: MailBackendError.self) { try await change.apply(to: ["locked"], on: backend) }
        #expect(try await change.changedIDs(in: store) == ["a", "b"])
    }

    @Test("a selection larger than one request is changed in parts, and what got through is kept",
          arguments: Change.allCases, [false, true])
    func largeSelection(change: Change, losesConnection: Bool) async throws {
        let server = FakeJMAPServer(mailboxRoles: Self.roles)
        let store = try SQLiteJMAPAccountStore.inMemory()
        let ids = (0 ..< 510).map { "m\(1000 + $0)" }
        for id in ids {
            await server.seed(id: id, in: ["mb-inbox"])
        }
        let backend = try await Self.backend(on: server, store: store)
        if losesConnection {
            await server.failRequests { request in
                if request.methodCalls.first?.arguments["update"]?.objectValue?.count == 10 { throw JMAPError.networkFailure }
            }
            let error = await #expect(throws: PartialMutationError.self) { try await change.apply(to: ids, on: backend) }
            #expect(error?.completedMessageIDs == Array(ids.prefix(500)))
        } else {
            try await change.apply(to: ids, on: backend)
        }
        #expect(try await change.changedIDs(in: store) == Set(losesConnection ? Array(ids.prefix(500)) : ids))
    }

    @Test("messages deleted for good are reported when the server refuses another one")
    func refusedPermanentDelete() async throws {
        let server = FakeJMAPServer(mailboxRoles: Self.roles)
        let store = try SQLiteJMAPAccountStore.inMemory()
        for id in ["a", "locked"] {
            await server.seed(id: id, in: ["mb-trash"])
        }
        await server.seed(id: "copied", in: ["mb-trash", "mb-archive"])
        await server.lock(ids: ["locked"])
        let backend = try await Self.backend(on: server, store: store, folder: FakeJMAPServer.trash)

        let error = await #expect(throws: PartialMutationError.self) {
            try await backend.delete(messageIDs: ["locked", "copied", "a"])
        }

        #expect(error?.completedMessageIDs == ["copied", "a"])
        #expect(backend.loadedMessageIDs(in: "mb-trash") == ["locked"])
        #expect(try await Change.trash.changedIDs(in: store) == ["locked"])
        await #expect(throws: MailBackendError.self) { try await backend.delete(messageIDs: ["locked"]) }
    }

    @Test("a message moved out of two folders is listed once where it ends up", arguments: [Change.move, .copy])
    func movedFromTwoFolders(change: Change) async throws {
        let server = FakeJMAPServer(mailboxRoles: Self.roles)
        await server.seed(id: "a", in: ["mb-inbox", "mb-sent"])
        let backend = try await Self.backend(on: server, store: .inMemory())
        _ = try await backend.messages(in: FakeJMAPServer.sent, pageToken: nil)
        _ = try await backend.messages(in: FakeJMAPServer.archive, pageToken: nil)

        try await change.apply(to: ["a"], on: backend)

        #expect(backend.loadedMessageIDs(in: "mb-archive") == ["a"])
    }
}
