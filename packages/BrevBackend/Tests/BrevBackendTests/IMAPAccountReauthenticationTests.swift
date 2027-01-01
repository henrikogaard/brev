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

@Suite("IMAP account re-authentication")
struct IMAPAccountReauthenticationTests {
    /// Ways "Update password" can resubmit the same mailbox.
    enum SameMailboxUpdate: String, CaseIterable, Sendable {
        /// Only the password changes.
        case passwordOnly
        /// The account was set up as `Person@Example.org`; the sheet prefills
        /// the account's lowercased address.
        case lowercasedAddress
        /// The SMTP server changes; cached UIDs belong to the IMAP mailbox.
        case outgoingServer
    }

    /// Incoming settings that point the account at another IMAP mailbox.
    enum MailboxChange: String, CaseIterable, Sendable {
        case host
        case port
        case username
    }

    @Test("updating the password keeps local data and replays the queue", arguments: SameMailboxUpdate.allCases)
    func passwordUpdateKeepsLocalData(update: SameMailboxUpdate) async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addAccount(
            emailAddress: update == .lowercasedAddress ? "Person@Example.org" : "person@example.org",
            displayName: "Person",
            discovery: ReauthenticationFixture.discovery,
            password: "old-password"
        )
        try await fixture.seedLocalData()
        var discovery = ReauthenticationFixture.discovery
        if update == .outgoingServer {
            discovery.outgoing?.host = "smtp.other.example.org"
        }

        let connected = try await fixture.connector().provisionAndConnect(IMAPAccountSetupRequest(
            emailAddress: "person@example.org",
            displayName: "Person",
            password: "new-password",
            discovery: discovery
        ))

        #expect(connected.account.id == ReauthenticationFixture.accountID)
        try await fixture.waitForQueuedReadReplay()
        #expect(await fixture.flagRecorder.records == [
            ReplayFlagRecorder.Record(folderID: "INBOX", uids: [7], secret: "new-password"),
        ])
        try await fixture.expectLocalDataKept()
    }

    @Test("signing in again without a name keeps the account's name", arguments: ["", "  ", "Private"])
    func nameIsKept(typed: String) async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addAccount(
            emailAddress: "Person@Example.org",
            displayName: "Work",
            discovery: ReauthenticationFixture.discovery,
            password: "old-password"
        )
        let connected = try await fixture.connector().provisionAndConnect(IMAPAccountSetupRequest(
            emailAddress: "person@example.org",
            displayName: typed,
            password: "new-password",
            discovery: ReauthenticationFixture.discovery
        ))
        #expect(connected.account.displayName == (typed == "Private" ? "Private" : "Work"))
    }

    @Test("pointing the account at another mailbox clears local data", arguments: MailboxChange.allCases)
    func mailboxChangeClearsLocalData(change: MailboxChange) async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addAccount(
            emailAddress: "person@example.org",
            displayName: "Person",
            discovery: ReauthenticationFixture.discovery,
            password: "old-password"
        )
        try await fixture.seedLocalData()
        var discovery = ReauthenticationFixture.discovery
        switch change {
        case .host:
            discovery.incoming?.host = "imap.other.example.org"
        case .port:
            discovery.incoming?.port = 143
        case .username:
            discovery.incoming?.usernameTemplate = "%LOCALPART%"
        }

        _ = try await fixture.connector().provisionAndConnect(IMAPAccountSetupRequest(
            emailAddress: "person@example.org",
            displayName: "Person",
            password: "new-password",
            discovery: discovery
        ))

        try await Task.sleep(nanoseconds: 200_000_000)
        // The old mailbox's queued change must never reach the new server.
        #expect(await fixture.flagRecorder.records.isEmpty)
        try await fixture.expectLocalDataCleared()
    }

    @Test("the throwaway validation backend gets no offline queue to replay")
    func validationBackendHasNoOfflineQueue() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        let account = try await fixture.provisioner.addAccount(
            emailAddress: "person@example.org",
            displayName: "Person",
            discovery: ReauthenticationFixture.discovery,
            password: "old-password"
        )
        try await fixture.seedLocalData()

        let backend = try #require(try await fixture.connector().restore(account, includeLocalStores: false))
        // Sync health reads the same queue and conflict store that replay
        // uses, so this proves without timing that replay has nothing to run.
        let health = await backend.syncHealth(for: MailSourceID(accountID: account.id, mailboxID: account.id))
        await backend.disconnect()

        #expect(health.pendingMutationCount == 0)
        #expect(health.replayConflictCount == 0)
        #expect(try await fixture.queue.pending().count == 2)
    }

    @Test("updating the OAuth token keeps local data and replays the queue")
    func oauthUpdateKeepsLocalData() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addOAuthAccount(
            emailAddress: "person@example.org",
            displayName: "Person",
            incoming: ReauthenticationFixture.oauthIncoming,
            outgoing: ReauthenticationFixture.oauthOutgoing,
            accessToken: "old-token"
        )
        try await fixture.seedLocalData()

        _ = try await fixture.connector().provisionAndConnectOAuth(IMAPOAuthSetupRequest(
            emailAddress: "person@example.org",
            incoming: ReauthenticationFixture.oauthIncoming,
            outgoing: ReauthenticationFixture.oauthOutgoing,
            accessToken: "new-token"
        ))

        try await fixture.waitForQueuedReadReplay()
        #expect(await fixture.flagRecorder.records == [
            ReplayFlagRecorder.Record(folderID: "INBOX", uids: [7], secret: "new-token"),
        ])
        try await fixture.expectLocalDataKept()
    }

    @Test("an OAuth sign-in on another IMAP server clears local data")
    func oauthServerChangeClearsLocalData() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addOAuthAccount(
            emailAddress: "person@example.org",
            displayName: "Person",
            incoming: ReauthenticationFixture.oauthIncoming,
            outgoing: ReauthenticationFixture.oauthOutgoing,
            accessToken: "old-token"
        )
        try await fixture.seedLocalData()
        var incoming = ReauthenticationFixture.oauthIncoming
        incoming.host = "imap.other.example.org"

        _ = try await fixture.connector().provisionAndConnectOAuth(IMAPOAuthSetupRequest(
            emailAddress: "person@example.org",
            incoming: incoming,
            outgoing: ReauthenticationFixture.oauthOutgoing,
            accessToken: "new-token"
        ))

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await fixture.flagRecorder.records.isEmpty)
        try await fixture.expectLocalDataCleared()
    }

    @Test("adding a new account clears stale local data for its ID")
    func newAccountClearsStaleLocalData() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.seedLocalData()

        _ = try await fixture.connector().provisionAndConnect(IMAPAccountSetupRequest(
            emailAddress: "person@example.org",
            displayName: "Person",
            password: "new-password",
            discovery: ReauthenticationFixture.discovery
        ))

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await fixture.flagRecorder.records.isEmpty)
        try await fixture.expectLocalDataCleared()
    }

    /// The app can be killed while the servers are checked, so whatever is
    /// stored at that point is what the next launch finds.
    @Test("a new account is stored only after both servers accept it", arguments: [false, true])
    func newAccountIsStoredAfterTheCheck(usesOAuth: Bool) async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        let stored = StoredSignInRecorder()

        try await fixture.signIn(usesOAuth: usesOAuth, secret: "new-secret") {
            await stored.record(fixture.storedSignIn())
        }

        #expect(await stored.records == [StoredSignIn(accountIDs: [], currentID: nil, host: nil, secret: nil)])
        #expect(await fixture.storedSignIn() == StoredSignIn(
            accountIDs: [ReauthenticationFixture.accountID],
            currentID: ReauthenticationFixture.accountID,
            host: "imap.example.org",
            secret: "new-secret"
        ))
    }

    @Test("signing in again keeps the working sign-in until the check has passed", arguments: [false, true])
    func workingSignInIsKeptDuringTheCheck(usesOAuth: Bool) async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.signIn(usesOAuth: usesOAuth, secret: "old-secret")
        let other = BrevAccount(id: "other", displayName: "Other", emailAddress: "other@example.org")
        await fixture.accountStore.add(other)
        await fixture.accountStore.setCurrent(other.id)
        let before = await fixture.storedSignIn()
        let stored = StoredSignInRecorder()

        try await fixture.signIn(usesOAuth: usesOAuth, secret: "new-secret") {
            await stored.record(fixture.storedSignIn())
        }

        #expect(before.secret == "old-secret")
        #expect(before.currentID == other.id)
        #expect(await stored.records == [before])
        #expect(await fixture.storedSignIn().secret == "new-secret")
        #expect(await fixture.storedSignIn().currentID == ReauthenticationFixture.accountID)
    }

    @Test("a token refreshed during the check is stored with the account")
    func tokenRefreshedDuringTheCheckIsStored() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        let refreshed = Token(accessToken: "refreshed-token", refreshToken: "refresh", expiresAt: .distantFuture)
        let stored = StoredSignInRecorder()
        let checkedSecrets = CheckedSecretRecorder()
        let connector = IMAPAccountConnector(
            accountStore: fixture.accountStore,
            configurationStore: fixture.configurationStore,
            credentialStore: fixture.credentialStore,
            listFolders: { _, credential in
                guard credential.secret == refreshed.accessToken else {
                    throw MailBackendError.authenticationRequired
                }
                return []
            },
            validateOutgoingServer: { _, credential in
                await checkedSecrets.record(credential.secret)
                await stored.record(fixture.storedSignIn())
            },
            tokenStore: InMemoryTokenStore(),
            refreshOAuthToken: { _, _, _ in refreshed }
        )

        _ = try await connector.provisionAndConnectOAuth(IMAPOAuthSetupRequest(
            emailAddress: "person@example.org",
            incoming: ReauthenticationFixture.oauthIncoming,
            outgoing: ReauthenticationFixture.oauthOutgoing,
            accessToken: "expired-token"
        ))

        #expect(await checkedSecrets.secrets == ["refreshed-token"])
        #expect(await stored.records.map(\.secret) == [nil])
        #expect(await fixture.storedSignIn().secret == "refreshed-token")
    }

    @Test("removing the account deletes its local data")
    func removeAccountDeletesLocalData() async throws {
        let fixture = try ReauthenticationFixture()
        defer { fixture.cleanUp() }
        try await fixture.provisioner.addAccount(
            emailAddress: "person@example.org",
            displayName: "Person",
            discovery: ReauthenticationFixture.discovery,
            password: "old-password"
        )
        try await fixture.seedLocalData()

        await fixture.connector().removeAccount(ReauthenticationFixture.accountID)

        #expect(await fixture.folderCache.snapshot(accountID: ReauthenticationFixture.accountID) == nil)
        try await fixture.expectLocalDataCleared()
    }
}

/// The parts of a sign-in that are stored on the device.
private struct StoredSignIn: Equatable, Sendable {
    let accountIDs: [BrevAccount.ID]
    let currentID: BrevAccount.ID?
    let host: String?
    let secret: String?
}

private actor StoredSignInRecorder {
    private(set) var records: [StoredSignIn] = []

    func record(_ signIn: StoredSignIn) {
        records.append(signIn)
    }
}

private actor CheckedSecretRecorder {
    private(set) var secrets: [String] = []

    func record(_ secret: String) {
        secrets.append(secret)
    }
}

/// Seeds every local store `IMAPAccountConnector` owns for one account, with
/// header snapshots in the production legacy JSON cache.
private struct ReauthenticationFixture {
    static let accountID = "imap-smtp:person@example.org"
    static let discovery = MailAccountAutodiscovery.manualFallback(forEmailAddress: "person@example.org")
    static let oauthIncoming = MailServerSettings(
        kind: .imap,
        host: "imap.example.org",
        port: 993,
        tlsMode: .implicit,
        authentication: .xoauth2
    )
    static let oauthOutgoing = MailServerSettings(
        kind: .smtp,
        host: "smtp.example.org",
        port: 465,
        tlsMode: .implicit,
        authentication: .xoauth2
    )

    let root: URL
    let defaultsSuiteName: String
    let accountStore = InMemoryAccountStore()
    let configurationStore = InMemoryIMAPAccountConfigurationStore()
    let credentialStore = InMemoryMailCredentialStore()
    let folderCache = InMemoryIMAPFolderSnapshotCache()
    let headerCache: LegacyIMAPMailboxHeaderCache
    let sourceCache = InMemoryIMAPMessageSourceCache()
    let bodyCache = InMemoryIMAPMessageBodyCache()
    let draftStagingStore = InMemoryIMAPDraftStagingStore()
    let queue: UserDefaultsMutationQueue
    let conflictStore: UserDefaultsMutationConflictStore
    let flagRecorder = ReplayFlagRecorder()
    let readMutation = PendingMutation(kind: .setRead(true), messageIDs: ["INBOX:7"])
    let sendMutation = PendingMutation(kind: .sendStagedDraft(stagedDraftID: "draft-1"), messageIDs: [])
    let conflict = MutationConflict(
        mutation: PendingMutation(kind: .move(folderID: "Archive"), messageIDs: ["INBOX:3"]),
        reason: .targetMissing,
        message: "The message or folder no longer exists on the server."
    )

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-reauth-\(UUID().uuidString)", isDirectory: true)
        defaultsSuiteName = "app.brev.tests.imap-reauthentication.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        headerCache = LegacyIMAPMailboxHeaderCache(rootDirectory: root)
        queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        conflictStore = UserDefaultsMutationConflictStore(defaults: defaults, storageKey: "conflicts")
    }

    var provisioner: IMAPAccountProvisioner {
        IMAPAccountProvisioner(
            accountStore: accountStore,
            configurationStore: configurationStore,
            credentialStore: credentialStore
        )
    }

    /// What the next launch would find if the app was killed now.
    func storedSignIn() async -> StoredSignIn {
        await StoredSignIn(
            accountIDs: accountStore.accounts.map(\.id),
            currentID: accountStore.current?.id,
            host: configurationStore.configuration(for: Self.accountID)?.incoming.host,
            secret: credentialStore.credential(for: Self.accountID)?.secret
        )
    }

    func signIn(
        usesOAuth: Bool,
        secret: String,
        duringCheck: @escaping @Sendable () async -> Void = {}
    ) async throws {
        let connector = connector(duringCheck: duringCheck)
        if usesOAuth {
            _ = try await connector.provisionAndConnectOAuth(IMAPOAuthSetupRequest(
                emailAddress: "person@example.org",
                incoming: Self.oauthIncoming,
                outgoing: Self.oauthOutgoing,
                accessToken: secret
            ))
        } else {
            _ = try await connector.provisionAndConnect(IMAPAccountSetupRequest(
                emailAddress: "person@example.org",
                displayName: "Person",
                password: secret,
                discovery: Self.discovery
            ))
        }
    }

    /// `duringCheck` runs in the last step of the sign-in check, after the
    /// incoming server has accepted it.
    func connector(
        duringCheck: @escaping @Sendable () async -> Void = {}
    ) -> IMAPAccountConnector {
        let flagRecorder = flagRecorder
        let queue = queue
        let conflictStore = conflictStore
        return IMAPAccountConnector(
            accountStore: accountStore,
            configurationStore: configurationStore,
            credentialStore: credentialStore,
            listFolders: { _, _ in
                [
                    IMAPFolderListing(
                        path: "INBOX",
                        displayName: "INBOX",
                        delimiter: "/",
                        flags: ["\\Inbox"],
                        role: .inbox
                    ),
                ]
            },
            // Gives a replay started by the throwaway validation backend time
            // to run before the connector decides whether to clear the queue.
            validateOutgoingServer: { _, _ in
                try await Task.sleep(nanoseconds: 100_000_000)
                await duringCheck()
            },
            setMessageFlag: { _, credential, folderID, uids, _, _ in
                await flagRecorder.record(folderID: folderID, uids: uids, secret: credential.secret)
            },
            folderCache: folderCache,
            headerCache: headerCache,
            sourceCache: sourceCache,
            bodyCache: bodyCache,
            draftStagingStore: draftStagingStore,
            offlineMutationQueue: { _ in queue },
            offlineMutationConflictStore: { _ in conflictStore }
        )
    }

    func seedLocalData() async throws {
        let accountID = Self.accountID
        await folderCache.setSnapshot(
            IMAPFolderCacheSnapshot(folders: [Folder(id: "INBOX", name: "Inbox", role: .inbox)]),
            accountID: accountID
        )
        // Production header snapshots that were never imported into the index.
        let headersDirectory = root
            .appendingPathComponent(MailCacheKeyNaming.hexKey(accountID), isDirectory: true)
            .appendingPathComponent("headers", isDirectory: true)
        try FileManager.default.createDirectory(at: headersDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(IMAPMailboxHeaderCacheSnapshot(headers: [Self.header], uidValidity: 1))
            .write(to: headersDirectory.appendingPathComponent("\(MailCacheKeyNaming.hexKey("INBOX")).json"))
        await sourceCache.setSource(
            IMAPMessageSource(uid: 7, rawMessage: "Content-Type: text/plain\n\nCached"),
            accountID: accountID,
            messageID: "INBOX:7"
        )
        await bodyCache.setBody(
            MessageBody(messageID: "INBOX:7", plainText: "Cached"),
            accountID: accountID,
            messageID: "INBOX:7"
        )
        await draftStagingStore.setDraft(
            Draft(
                id: "draft-1",
                to: [Correspondent(email: "friend@example.org")],
                subject: "Queued while offline",
                htmlBody: "<p>Queued</p>"
            ),
            accountID: accountID
        )
        try await queue.enqueue(readMutation)
        try await queue.enqueue(sendMutation)
        try await conflictStore.append([conflict])
    }

    /// Waits until background replay has applied the queued read change and
    /// left only the queued send, which connect-time replay skips.
    func waitForQueuedReadReplay() async throws {
        for _ in 0 ..< 500 {
            if try await queue.pending().map(\.id) == [sendMutation.id] { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // Lets an unexpected second replay finish before callers count calls.
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    func expectLocalDataKept() async throws {
        let accountID = Self.accountID
        #expect(await headerCache.snapshot(accountID: accountID, folderID: "INBOX")?.headers.map(\.id) == ["INBOX:7"])
        #expect(await folderCache.snapshot(accountID: accountID)?.folders.map(\.id) == ["INBOX"])
        #expect(await sourceCache.source(accountID: accountID, messageID: "INBOX:7") != nil)
        #expect(await bodyCache.body(accountID: accountID, messageID: "INBOX:7") != nil)
        #expect(await draftStagingStore.draft(accountID: accountID, draftID: "draft-1") != nil)
        #expect(try await queue.pending().map(\.id) == [sendMutation.id])
        #expect(try await conflictStore.conflicts().map(\.id) == [conflict.id])
    }

    func expectLocalDataCleared() async throws {
        let accountID = Self.accountID
        #expect(await headerCache.snapshot(accountID: accountID, folderID: "INBOX") == nil)
        #expect(await sourceCache.source(accountID: accountID, messageID: "INBOX:7") == nil)
        #expect(await bodyCache.body(accountID: accountID, messageID: "INBOX:7") == nil)
        #expect(await draftStagingStore.draft(accountID: accountID, draftID: "draft-1") == nil)
        #expect(try await queue.pending().isEmpty)
        #expect(try await conflictStore.conflicts().isEmpty)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
    }

    private static let header = MessageHeader(
        id: "INBOX:7",
        threadID: "<message-7@example.org>",
        folderID: "INBOX",
        from: Correspondent(email: "sender@example.org"),
        to: [Correspondent(email: "person@example.org")],
        cc: [],
        bcc: [],
        subject: "Cached",
        snippet: "Cached",
        date: Date(timeIntervalSince1970: 1_780_750_800),
        isRead: false,
        isFlagged: false,
        hasAttachments: false
    )
}

/// Records flag changes the IMAP transport receives during replay.
private actor ReplayFlagRecorder {
    struct Record: Equatable, Sendable {
        let folderID: String
        let uids: [Int]
        let secret: String
    }

    private(set) var records: [Record] = []

    func record(folderID: String, uids: [Int], secret: String) {
        records.append(Record(folderID: folderID, uids: uids, secret: secret))
    }
}
