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

/// One account as its mail server sees it: SMTP on one side and the Sent folder on the other.
private actor SentMailServer: SMTPSessionTransport {
    enum Outage { case unreachable, droppedBeforeData }

    struct Copy: Equatable {
        let uid: Int
        let messageID: String
        let isFromBrev: Bool
    }

    enum SentFolder { case readable, broken, stalled, fullOfNewerMail }

    /// How many looks miss the server's own copy before it shows. Nil when the server files none.
    private let ownCopyDelay: Int?
    private var outage: Outage?
    private var sentFolder = SentFolder.readable
    private var replies: [String] = []
    private(set) var submissions: [String] = []
    private(set) var lookCount = 0
    /// Everything in the Sent folder, also what Brev cannot see yet.
    private(set) var sent: [Copy] = []

    init(ownCopyDelay: Int?) { self.ownCopyDelay = ownCopyDelay }

    func set(_ outage: Outage?) { self.outage = outage }
    func set(_ sentFolder: SentFolder) { self.sentFolder = sentFolder }

    // MARK: SMTP

    func connect(to _: MailServerSettings) throws {
        if outage == .unreachable { throw SMTPClientError.transport("The Internet connection appears to be offline.") }
        replies = ["220 ready"]
    }

    func readLine() throws -> String {
        guard !replies.isEmpty else { throw SMTPClientError.transport("Connection reset by peer.") }
        return replies.removeFirst()
    }

    func writeLine(_ line: String) {
        switch line.prefix(4) {
        case "EHLO": replies = ["250 AUTH PLAIN"]
        case "AUTH": replies = ["235 accepted"]
        case "DATA": replies = ["354 go ahead"]
        case "QUIT": replies = ["221 bye"]
        case "RCPT" where outage == .droppedBeforeData: replies = []
        default: replies = ["250 OK"]
        }
    }

    func writeData(_ data: Data) {
        let messageID = Self.messageID(of: data)
        submissions.append(messageID)
        if ownCopyDelay != nil { file(messageID, isFromBrev: false) }
        replies = ["250 accepted"]
    }

    func disconnect() { replies = [] }

    // MARK: IMAP

    func append(_ data: Data) -> Int {
        file(Self.messageID(of: data), isFromBrev: true)
    }

    /// The newest page of the folder.
    func list() async throws -> IMAPMessageListingPage {
        let visible = try await visibleCopies()
        return IMAPMessageListingPage(messages: sentFolder == .fullOfNewerMail
            ? [Self.listing(uid: 900, messageID: "<newer@example.org>")] : visible)
    }

    /// A reply in the same folder cites the message and is a candidate too.
    func search(_ identifiers: [String]) async throws -> IMAPMessageListingPage {
        let reply = Self.listing(uid: 901, messageID: "<reply@example.org>", inReplyTo: identifiers.first)
        return try await IMAPMessageListingPage(messages: [reply] + visibleCopies().filter {
            identifiers.contains($0.messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))
        })
    }

    private func visibleCopies() async throws -> [IMAPMessageListing] {
        lookCount += 1
        if sentFolder == .stalled { try await Task.sleep(nanoseconds: 60_000_000_000) }
        if sentFolder == .broken { throw IMAPClientError.transport("Connection reset by peer.") }
        guard lookCount > ownCopyDelay ?? 0 else { return [] }
        return sent.map { Self.listing(uid: $0.uid, messageID: "<\($0.messageID)>") }
    }

    @discardableResult
    private func file(_ messageID: String, isFromBrev: Bool) -> Int {
        let uid = 41 + sent.count
        sent.append(Copy(uid: uid, messageID: messageID, isFromBrev: isFromBrev))
        return uid
    }

    private static func messageID(of data: Data) -> String {
        String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            .first { $0.hasPrefix("Message-ID: ") }
            .map { $0.dropFirst("Message-ID: ".count).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) } ?? ""
    }

    private static func listing(uid: Int, messageID: String, inReplyTo: String? = nil) -> IMAPMessageListing {
        IMAPMessageListing(
            uid: uid, messageID: messageID, inReplyTo: inReplyTo, subject: "Hello",
            from: Correspondent(email: "person@example.org"), to: [], cc: [], bcc: [],
            date: Date(timeIntervalSince1970: 1), isRead: true, isFlagged: false, isAnswered: false
        )
    }
}

/// What a relaunch keeps: the account and everything stored on this device.
private struct SendFixture {
    let server: SentMailServer
    let account: BrevAccount
    let configuration: IMAPAccountConfiguration
    let drafts = InMemoryIMAPDraftStagingStore()
    let queue: UserDefaultsMutationQueue
    let ledger: SentMessageLedger
    let removeStores: @Sendable () -> Void

    init(
        ownCopyDelay: Int?,
        incomingHost: String = "imap.gmail.com",
        outgoingHost: String = "smtp.gmail.com"
    ) throws {
        let id = "imap-smtp:gmail-over-imap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: id))
        removeStores = {
            UserDefaults.standard.removePersistentDomain(forName: id)
            UserDefaults.standard.removeObject(forKey: "scheduledSends.\(id)")
        }
        server = SentMailServer(ownCopyDelay: ownCopyDelay)
        account = BrevAccount(id: id, displayName: "Person", emailAddress: "person@example.org")
        configuration = IMAPAccountConfiguration(
            accountID: id, emailAddress: account.emailAddress, displayName: account.displayName,
            incoming: MailServerSettings(
                kind: .imap, host: incomingHost, port: 993, tlsMode: .implicit, authentication: .password
            ),
            outgoing: MailServerSettings(
                kind: .smtp, host: outgoingHost, port: 465, tlsMode: .implicit, authentication: .password
            ),
            credentialID: id
        )
        queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        ledger = SentMessageLedger(defaults: defaults)
    }

    /// Launches Brev with the stores of this device.
    func launch() async throws -> IMAPSMTPBackend {
        let server = server
        let backend = IMAPSMTPBackend(
            account: account,
            configuration: configuration,
            credential: MailAccountCredential(
                incomingUsername: account.emailAddress, outgoingUsername: account.emailAddress,
                secret: "secret", authentication: .password
            ),
            listFolders: { _, _ in [
                IMAPFolderListing(
                    path: "[Gmail]/Sent Mail", displayName: "Sent Mail", delimiter: "/", flags: ["sent"], role: .sent
                )
            ] },
            listMessages: { _, _, _, _, _ in try await server.list() },
            sendMessage: { configuration, credential, submission in
                try await SMTPSessionClient(transport: server).loginAndSubmitMessage(
                    configuration: configuration, credential: credential, submission: submission
                )
                return SendResult()
            },
            appendSentMessage: { _, _, _, data, _ in await server.append(data) },
            searchRelatedHeaders: { _, _, _, identifiers, _, _ in try await server.search(identifiers) },
            draftStagingStore: drafts,
            offlineMutationQueue: queue,
            sentMessageLedger: ledger,
            sentCopyCheckDelays: [0, 0, 0]
        )
        try await backend.connect()
        return backend
    }

    static func draft(scheduledFor: Date? = nil) -> Draft {
        Draft(
            id: "draft-1", to: [Correspondent(email: "recipient@example.org")],
            subject: "Hello", htmlBody: "<p>Hello</p>", scheduledFor: scheduledFor
        )
    }
}

@Suite("Sent copies of mail sent through Google's SMTP server")
struct GmailSentCopyTests {
    @Test("the copy Google files is used, also when it arrives late", arguments: [0, 2])
    func serverCopyIsUsed(ownCopyDelay: Int) async throws {
        let fixture = try SendFixture(ownCopyDelay: ownCopyDelay)
        defer { fixture.removeStores() }
        let result = try await fixture.launch().send(draft: SendFixture.draft())
        #expect(result == SendResult(sentMessageID: "41"))
        #expect(await fixture.server.submissions.count == 1)
        #expect(await fixture.server.sent.map(\.isFromBrev) == [false])
    }

    @Test("a copy that newer mail has pushed off the first page is found by its Message-ID")
    func olderServerCopyIsUsed() async throws {
        let fixture = try SendFixture(ownCopyDelay: 0)
        defer { fixture.removeStores() }
        await fixture.server.set(.fullOfNewerMail)
        let result = try await fixture.launch().send(draft: SendFixture.draft())
        #expect(result == SendResult(sentMessageID: "41"))
        #expect(await fixture.server.sent.map(\.isFromBrev) == [false])
    }

    @Test("Brev files the copy when Google's never arrives")
    func missingServerCopyIsFiled() async throws {
        let fixture = try SendFixture(ownCopyDelay: nil)
        defer { fixture.removeStores() }
        let result = try await fixture.launch().send(draft: SendFixture.draft())
        #expect(result == SendResult(sentMessageID: "41"))
        // Three looks at the newest page and one search.
        #expect(await fixture.server.lookCount == 4)
        #expect(await fixture.server.sent.map(\.isFromBrev) == [true])
    }

    @Test("a Sent folder that cannot be read gets no second copy, only a warning")
    func unverifiedCopyIsReported() async throws {
        let fixture = try SendFixture(ownCopyDelay: 0)
        defer { fixture.removeStores() }
        await fixture.server.set(.broken)
        let result = try await fixture.launch().send(draft: SendFixture.draft())
        #expect(result.warnings == [.sentCopyAppendFailed])
        #expect(await fixture.server.sent.map(\.isFromBrev) == [false])
    }

    @Test("other servers get Brev's copy at once", arguments: [
        ("imap.example.org", "smtp.example.org"), ("imap.example.org", "smtp.gmail.com")
    ])
    func otherServersAreUnchanged(incomingHost: String, outgoingHost: String) async throws {
        let fixture = try SendFixture(ownCopyDelay: nil, incomingHost: incomingHost, outgoingHost: outgoingHost)
        defer { fixture.removeStores() }
        let result = try await fixture.launch().send(draft: SendFixture.draft())
        #expect(result == SendResult(sentMessageID: "41"))
        #expect(await fixture.server.lookCount == 0)
        #expect(await fixture.server.sent.map(\.isFromBrev) == [true])
    }

    @Test("a relaunch between the send and the check finishes the check without another send", arguments: [0, nil])
    func relaunchFinishesTheCheck(ownCopyDelay: Int?) async throws {
        let fixture = try SendFixture(ownCopyDelay: ownCopyDelay)
        defer { fixture.removeStores() }
        let firstLaunch = try await fixture.launch()
        await fixture.server.set(.unreachable)
        #expect(try await firstLaunch.send(draft: SendFixture.draft()).warnings == [.queuedForRetry])

        // Google accepts the message, and Brev stops while it looks for the copy.
        await fixture.server.set(SentMailServer.Outage?.none)
        await fixture.server.set(.stalled)
        let interrupted = Task { try await firstLaunch.replayPendingMutations() }
        defer { interrupted.cancel() }
        for _ in 0 ..< 500 {
            if await fixture.server.lookCount > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await fixture.server.lookCount == 1)
        #expect(await fixture.server.submissions.count == 1)

        await fixture.server.set(.readable)
        let secondLaunch = try await fixture.launch()
        #expect(try await secondLaunch.replayPendingMutations().succeeded.count == 1)
        #expect(await fixture.server.submissions.count == 1)
        #expect(await fixture.server.sent.map(\.isFromBrev) == [ownCopyDelay == nil])
        #expect(try await fixture.queue.pending().isEmpty)
        #expect(await fixture.drafts.draft(accountID: fixture.account.id, draftID: "draft-1") == nil)
    }
}

@Suite("A send that fails and is repeated leaves once")
struct ExactlyOnceSendTests {
    enum Provider: CaseIterable { case google, other }

    private static func fixture(_ provider: Provider) throws -> SendFixture {
        switch provider {
        case .google: try SendFixture(ownCopyDelay: 0)
        case .other: try SendFixture(ownCopyDelay: nil, incomingHost: "imap.example.org", outgoingHost: "smtp.example.org")
        }
    }

    @Test("an ordinary send", arguments: Provider.allCases, [SentMailServer.Outage.unreachable, .droppedBeforeData])
    private func ordinarySend(provider: Provider, outage: SentMailServer.Outage) async throws {
        let fixture = try Self.fixture(provider)
        defer { fixture.removeStores() }
        let backend = try await fixture.launch()
        await fixture.server.set(outage)
        #expect(try await backend.send(draft: SendFixture.draft()) == SendResult(warnings: [.queuedForRetry]))
        #expect(await fixture.server.submissions.isEmpty)

        await fixture.server.set(SentMailServer.Outage?.none)
        #expect(try await backend.replayPendingMutations().succeeded.count == 1)
        #expect(try await backend.replayPendingMutations().succeeded.isEmpty)
        #expect(await fixture.server.submissions.count == 1)
        #expect(await fixture.server.sent.count == 1)
        #expect(try await fixture.queue.pending().isEmpty)
    }

    @Test("Send Later", arguments: Provider.allCases, [SentMailServer.Outage.unreachable, .droppedBeforeData])
    private func scheduledSend(provider: Provider, outage: SentMailServer.Outage) async throws {
        let fixture = try Self.fixture(provider)
        defer { fixture.removeStores() }
        let backend = try await fixture.launch()
        _ = try await backend.send(draft: SendFixture.draft(scheduledFor: Date(timeIntervalSinceNow: -60)))
        await fixture.server.set(outage)
        await backend.deliverDueScheduledSends()
        #expect(backend.pendingScheduledSends().map(\.state) == [.waiting])
        #expect(await fixture.server.submissions.isEmpty)

        await fixture.server.set(SentMailServer.Outage?.none)
        // The retry waits a minute. Bring it forward instead of waiting here.
        try await backend.rescheduleSend(id: "draft-1", for: .distantPast)
        await backend.deliverDueScheduledSends()
        await backend.deliverDueScheduledSends()
        #expect(await fixture.server.submissions.count == 1)
        #expect(await fixture.server.sent.count == 1)
        #expect(backend.pendingScheduledSends().isEmpty)
    }
}

@Suite("A revoked Google sign-in over IMAP")
struct RevokedGoogleSignInTests {
    private static let account = BrevAccount(
        id: "imap-smtp:revoked@example.org", displayName: "Person", emailAddress: "revoked@example.org"
    )
    private static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
    private static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)

    private static func backend(refreshError: OAuthRefreshError) -> IMAPSMTPBackend {
        IMAPSMTPBackend(
            account: account,
            configuration: IMAPAccountConfiguration(
                accountID: account.id, emailAddress: account.emailAddress, displayName: account.displayName,
                incoming: MailServerSettings(
                    kind: .imap, host: "imap.gmail.com", port: 993, tlsMode: .implicit, authentication: .xoauth2
                ),
                outgoing: MailServerSettings(
                    kind: .smtp, host: "smtp.gmail.com", port: 465, tlsMode: .implicit, authentication: .xoauth2
                ),
                credentialID: account.id
            ),
            credential: MailAccountCredential(
                incomingUsername: account.emailAddress, outgoingUsername: account.emailAddress,
                secret: "revoked-access-token", authentication: .xoauth2
            ),
            listFolders: { _, _ in throw IMAPClientError.authenticationFailed("Invalid credentials") },
            listMessages: { _, _, _, _, _ in throw IMAPClientError.authenticationFailed("Invalid credentials") },
            refreshOAuthCredential: { _, _, _ in throw refreshError },
            folderCache: InMemoryIMAPFolderSnapshotCache(snapshotsByAccount: [
                account.id: IMAPFolderCacheSnapshot(folders: [inbox])
            ]),
            headerCache: InMemoryIMAPMailboxHeaderCache(snapshotsByFolderByAccount: [
                account.id: [inbox.id: IMAPMailboxHeaderCacheSnapshot(headers: [
                    MessageHeader(
                        id: "INBOX:7", threadID: "INBOX:7", folderID: inbox.id,
                        from: Correspondent(email: "sender@example.org"),
                        to: [Correspondent(email: "revoked@example.org")],
                        subject: "Cached", snippet: "", date: Date(timeIntervalSince1970: 7)
                    )
                ])]
            ])
        )
    }

    @Test("a relaunch asks for sign-in and keeps cached mail readable")
    func relaunchAsksForSignIn() async throws {
        let backend = Self.backend(refreshError: .reauthenticationRequired)
        #expect(await backend.restoreCachedFoldersForStartup())
        await #expect(throws: OAuthRefreshError.reauthenticationRequired) { try await backend.connect() }

        let health = await backend.syncHealth(for: Self.sourceID)
        #expect(health.state == .authenticationRequired)
        #expect(health.lastErrorDescription == OAuthRefreshError.reauthenticationRequired.errorDescription)
        #expect(try await backend.folders() == [Self.inbox])
        #expect(try await backend.cachedMessageHeaders(in: Self.inbox, sourceID: Self.sourceID).map(\.id) == ["INBOX:7"])
    }

    @Test("a refresh that can succeed later does not ask for sign-in")
    func temporaryRefreshFailureIsNotASignInProblem() async throws {
        let backend = Self.backend(refreshError: .refreshFailed(statusCode: 503, bodyByteCount: 0))
        #expect(await backend.restoreCachedFoldersForStartup())
        try await backend.connect()

        #expect(await backend.syncHealth(for: Self.sourceID).state == .degraded)
        #expect(try await backend.folders() == [Self.inbox])
    }
}
