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

@Suite("IMAP copies are never repeated")
struct IMAPCopyReplayTests {
    private static let account = BrevAccount(
        id: "imap-smtp:copy@example.org", displayName: "Person", emailAddress: "copy@example.org"
    )
    private static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
    private static let configuration = IMAPAccountConfiguration(
        accountID: account.id, emailAddress: account.emailAddress, displayName: account.displayName,
        incoming: MailServerSettings(
            kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
        ),
        outgoing: MailServerSettings(
            kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
        ),
        credentialID: account.id
    )
    private static let credential = MailAccountCredential(
        incomingUsername: account.emailAddress, outgoingUsername: account.emailAddress,
        secret: "secret", authentication: .password
    )
    private static let archive = Folder(id: "Archive", name: "Archive", role: .archive)

    /// Answers IMAP commands like a server, and drops the connection on request.
    private actor CopyServer: IMAPSessionTransport {
        private var responses: [String] = []
        private var selected = ""
        private(set) var copies: [String] = []
        private var isOffline = false
        private var folderLosingCopyResponse: String?
        private var folderRefusingSelection: String?

        func setOffline(_ value: Bool) { isOffline = value }
        func loseCopyResponse(in folder: String?) { folderLosingCopyResponse = folder }
        func dropSelection(of folder: String?) { folderRefusingSelection = folder }

        func connect(to _: MailServerSettings) throws {
            if isOffline { throw IMAPClientError.transport("The Internet connection appears to be offline.") }
            responses = ["* OK IMAP4rev1 ready"]
        }

        func readLine() throws -> String {
            guard !responses.isEmpty else { throw IMAPClientError.transport("Connection reset by peer.") }
            return responses.removeFirst()
        }

        func writeLine(_ line: String) throws {
            if isOffline { throw IMAPClientError.transport("The Internet connection appears to be offline.") }
            let tag = line.prefix { $0 != " " }
            if line.contains(" SELECT ") {
                selected = line.split(separator: "\"")[1].description
                if selected == folderRefusingSelection { return }
            }
            if let range = line.range(of: "UID COPY ") {
                copies.append("\(selected) \(line[range.upperBound...].prefix { $0 != " " })")
                if selected == folderLosingCopyResponse { return }
            }
            responses.append("\(tag) OK completed")
        }

        func disconnect() { responses = [] }
    }

    private struct Fixture {
        let server = CopyServer()
        let queue: UserDefaultsMutationQueue
        let conflicts: UserDefaultsMutationConflictStore
        let backend: IMAPSMTPBackend
        let removeStores: @Sendable () -> Void

        init() async throws {
            let suite = "IMAPCopyReplay.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            removeStores = { UserDefaults.standard.removePersistentDomain(forName: suite) }
            queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
            conflicts = UserDefaultsMutationConflictStore(defaults: defaults, storageKey: "conflicts")
            let client = IMAPSessionClient(transport: server, reusesAuthenticatedSession: true)
            backend = IMAPSMTPBackend(
                account: account, configuration: configuration, credential: credential,
                listFolders: { _, _ in [] },
                copyMessages: { configuration, credential, source, uids, destination in
                    try await client.loginAndCopyMessages(
                        configuration: configuration, credential: credential,
                        sourceFolderPath: source, uids: uids, destinationFolderPath: destination
                    )
                },
                offlineMutationQueue: queue,
                offlineMutationConflictStore: conflicts
            )
            try await backend.connect()
        }
    }

    @Test("a copy whose confirmation is lost is reported and never replayed")
    func lostConfirmationIsNotQueued() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeStores() }
        await fixture.server.loseCopyResponse(in: "INBOX")
        await #expect(throws: (any Error).self) {
            try await fixture.backend.copy(messageIDs: ["INBOX:43"], to: Self.archive, sourceID: Self.sourceID)
        }
        await fixture.server.loseCopyResponse(in: nil)
        #expect(try await fixture.queue.pending().isEmpty)
        _ = try await fixture.backend.replayPendingMutations()
        #expect(await fixture.server.copies == ["INBOX 43"])
    }

    @Test("only the folders that were not copied are queued")
    func completedFolderIsNotQueued() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeStores() }
        await fixture.server.dropSelection(of: "Projects")
        try await fixture.backend.copy(
            messageIDs: ["INBOX:43", "Projects:9", "INBOX:44", "Projects:10"], to: Self.archive, sourceID: Self.sourceID
        )
        let queued = try #require(await fixture.queue.pending().first)
        #expect(queued.messageIDs == ["Projects:9", "Projects:10"])
        #expect(queued.sourceID == Self.sourceID)

        await fixture.server.dropSelection(of: nil)
        #expect(try await fixture.backend.replayPendingMutations().succeeded.count == 1)
        #expect(await fixture.server.copies == ["INBOX 43,44", "Projects 9,10"])
        #expect(try await fixture.queue.pending().isEmpty)
    }

    @Test("an offline copy still queues and copies once after reconnecting")
    func offlineCopyQueues() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeStores() }
        await fixture.server.setOffline(true)
        try await fixture.backend.copy(messageIDs: ["INBOX:43", "Projects:9"], to: Self.archive, sourceID: Self.sourceID)
        #expect(try await fixture.queue.pending().map(\.messageIDs) == [["INBOX:43", "Projects:9"]])
        await fixture.server.setOffline(false)
        #expect(try await fixture.backend.replayPendingMutations().succeeded.count == 1)
        #expect(await fixture.server.copies == ["INBOX 43", "Projects 9"])
    }

    @Test("a replay that stops between folders resumes with the remaining folders")
    func replayKeepsProgress() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeStores() }
        try await fixture.queue.enqueue(PendingMutation(
            kind: .copy(folderID: "Archive"), sourceID: Self.sourceID, messageIDs: ["INBOX:43", "Projects:9"]
        ))
        await fixture.server.dropSelection(of: "Projects")
        #expect(try await fixture.backend.replayPendingMutations().retrying.count == 1)
        #expect(try await fixture.queue.pending().map(\.messageIDs) == [["Projects:9"]])
        await fixture.server.dropSelection(of: nil)
        #expect(try await fixture.backend.replayPendingMutations().succeeded.count == 1)
        #expect(await fixture.server.copies == ["INBOX 43", "Projects 9"])
    }

    @Test("a replayed copy with a lost confirmation waits for review and an explicit retry")
    func uncertainReplayRequiresReview() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeStores() }
        try await fixture.queue.enqueue(PendingMutation(
            kind: .copy(folderID: "Archive"), sourceID: Self.sourceID, messageIDs: ["INBOX:43", "Projects:9"]
        ))
        await fixture.server.loseCopyResponse(in: "Projects")
        let result = try await fixture.backend.replayPendingMutations()
        await fixture.server.loseCopyResponse(in: nil)
        #expect(result.retrying.isEmpty)
        #expect(result.conflicts.count == 1)
        _ = try await fixture.backend.replayPendingMutations()
        #expect(await fixture.server.copies == ["INBOX 43", "Projects 9"])

        let conflict = try #require(await fixture.conflicts.conflicts().first)
        #expect(conflict.reason == .deliveryUncertain)
        #expect(conflict.mutation.messageIDs == ["Projects:9"])
        #expect(!conflict.message.contains("Sent"))
        try await fixture.backend.retryConflict(id: conflict.id, sourceID: Self.sourceID)
        #expect(try await fixture.backend.replayPendingMutations().succeeded.count == 1)
        #expect(await fixture.server.copies == ["INBOX 43", "Projects 9", "Projects 9"])
    }
}
