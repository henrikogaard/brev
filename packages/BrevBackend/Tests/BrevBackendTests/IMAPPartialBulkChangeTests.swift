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

@testable import BrevBackend
import Foundation
import Testing

@Suite("IMAP bulk changes across folders")
struct IMAPPartialBulkChangeTests {
    private static let configuration = FakeIMAPServer.configuration
    private static let account = BrevAccount(
        id: configuration.accountID, displayName: "Person", emailAddress: configuration.emailAddress
    )
    private static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
    private static let ids = ["Work:1", "INBOX:1", "Work:2"]

    enum Change: CaseIterable, Sendable {
        case read, flag, move, delete, labels
    }

    /// Accepts changes in every folder except `INBOX`, where it fails with the current error.
    private actor Server {
        private(set) var changes: [String] = []
        private var failure: (any Error)?

        init(failure: any Error) { self.failure = failure }

        func recover() { failure = nil }

        func change(_ folderID: Folder.ID, _ uids: [Int]) throws {
            if folderID == "INBOX", let failure { throw failure }
            changes += uids.map { "\(folderID):\($0)" }
        }
    }

    private struct Fixture {
        let backend: IMAPSMTPBackend
        let server: Server
        let queue: UserDefaultsMutationQueue
        let headers: InMemoryIMAPMailboxHeaderCache
    }

    private static func fixture(failure: any Error) async throws -> Fixture {
        let server = Server(failure: failure)
        let defaults = try #require(UserDefaults(suiteName: "IMAPPartialBulkChangeTests-\(UUID().uuidString)"))
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let headers = InMemoryIMAPMailboxHeaderCache()
        for folderID in ["Work", "INBOX"] {
            await headers.setSnapshot(
                IMAPMailboxHeaderCacheSnapshot(headers: ids.filter { $0.hasPrefix(folderID) }.map { header($0, folderID) }),
                accountID: account.id, folderID: folderID
            )
        }
        let backend = IMAPSMTPBackend(
            account: account, configuration: configuration, credential: FakeIMAPServer.credential(),
            listFolders: { _, _ in
                [("INBOX", FolderRole.inbox), ("Work", .custom), ("Trash", .trash)].map {
                    IMAPFolderListing(path: $0.0, displayName: $0.0, delimiter: "/", flags: [], role: $0.1)
                }
            },
            listMessages: { _, _, _, _, _ in IMAPMessageListingPage(messages: [], supportsGmailLabels: true) },
            setMessageFlag: { _, _, folderID, uids, _, _ in try await server.change(folderID, uids) },
            setMessageLabels: { _, _, folderID, uids, _, _ in try await server.change(folderID, uids) },
            moveMessages: { _, _, folderID, uids, _ in try await server.change(folderID, uids) },
            headerCache: headers,
            offlineMutationQueue: queue
        )
        try await backend.connect()
        // Label support is known only after a listing.
        _ = try await backend.messages(in: Folder(id: "Trash", name: "Trash", role: .trash), pageToken: nil)
        return Fixture(backend: backend, server: server, queue: queue, headers: headers)
    }

    private static func header(_ id: String, _ folderID: String) -> MessageHeader {
        MessageHeader(
            id: id, threadID: id, folderID: folderID, from: Correspondent(email: "ada@example.org"),
            subject: id, snippet: "", date: Date(timeIntervalSince1970: 0)
        )
    }

    private static func perform(_ change: Change, on backend: IMAPSMTPBackend) async throws {
        switch change {
        case .read: try await backend.setRead(true, for: ids, sourceID: sourceID)
        case .flag: try await backend.setFlagged(true, for: ids, sourceID: sourceID)
        case .move:
            try await backend.move(messageIDs: ids, to: Folder(id: "Trash", name: "Trash", role: .trash), sourceID: sourceID)
        case .delete: try await backend.delete(messageIDs: ids, sourceID: sourceID)
        case .labels: try await backend.setLabels(["Later"], isEnabled: true, for: ids, sourceID: sourceID)
        }
    }

    @Test("a refused folder names the messages that did change", arguments: Change.allCases)
    func refusedFolder(_ change: Change) async throws {
        let refusal = MailBackendError.permissionDenied(message: "Read-only")
        let fixture = try await Self.fixture(failure: refusal)

        let error = await #expect(throws: PartialMutationError.self) {
            try await Self.perform(change, on: fixture.backend)
        }

        #expect(error?.completedMessageIDs == ["Work:1", "Work:2"])
        #expect(error?.underlying is MailBackendError)
        #expect(error?.localizedDescription == refusal.localizedDescription)
        #expect(try await fixture.queue.pending().isEmpty)
        let work = await fixture.headers.snapshot(accountID: Self.account.id, folderID: "Work")?.headers ?? []
        switch change {
        case .read: #expect(work.map(\.isRead) == [true, true])
        case .flag: #expect(work.map(\.isFlagged) == [true, true])
        case .labels: #expect(work.map(\.labels) == [["Later"], ["Later"]])
        case .move, .delete: #expect(work.isEmpty)
        }
        #expect(await fixture.headers.snapshot(accountID: Self.account.id, folderID: "INBOX")?.headers
            == [Self.header("INBOX:1", "INBOX")])
    }

    @Test("a change that reached no message keeps its plain error")
    func nothingChanged() async throws {
        let fixture = try await Self.fixture(failure: MailBackendError.permissionDenied(message: "Read-only"))
        await #expect(throws: MailBackendError.self) {
            try await fixture.backend.setRead(true, for: ["INBOX:1", "Work:1"], sourceID: Self.sourceID)
        }
    }

    @Test("when the connection fails, only the remaining messages are queued and replayed", arguments: Change.allCases)
    func lostConnection(_ change: Change) async throws {
        let fixture = try await Self.fixture(failure: IMAPClientError.transport("Connection reset by peer."))

        try await Self.perform(change, on: fixture.backend)

        #expect(try await fixture.queue.pending().map(\.messageIDs) == [["INBOX:1"]])
        await fixture.server.recover()
        _ = try await fixture.backend.replayPendingMutations()
        #expect(await fixture.server.changes == ["Work:1", "Work:2", "INBOX:1"])
        #expect(try await fixture.queue.pending().isEmpty)
    }

    @Test("a replay that stops halfway keeps only the remaining messages in the queue")
    func partialReplay() async throws {
        let fixture = try await Self.fixture(failure: IMAPClientError.transport("Connection reset by peer."))
        try await fixture.queue.enqueue(PendingMutation(
            kind: .setRead(true), sourceID: Self.sourceID, messageIDs: Self.ids
        ))

        _ = try await fixture.backend.replayPendingMutations()

        #expect(try await fixture.queue.pending().map(\.messageIDs) == [["INBOX:1"]])
    }
}
