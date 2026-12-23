import BrevBackend
import Foundation

// An IMAP/SMTP test account read from the environment. Shared by the IMAP
// delivery proof and the sign-in evidence runner.

/// Runs one command on a connection of its own and closes it. Servers limit simultaneous connections, Gmail to 15,
/// and a connection that is only dropped stays open until the process ends.
func withIMAPSession<Value: Sendable>(_ body: (IMAPSessionClient) async throws -> Value) async throws -> Value {
    let session = IMAPSessionClient(transport: NetworkIMAPSessionTransport())
    do {
        let value = try await body(session)
        await session.disconnect()
        return value
    } catch {
        await session.disconnect()
        throw error
    }
}

struct LiveMailAccount: Sendable {
    let email: String
    let configuration: IMAPAccountConfiguration
    let credential: MailAccountCredential
    let hasOutgoingServer: Bool
    /// Set when the account signs in with Google's OAuth instead of a password.
    let googleToken: Token?
    /// UIDs are only unique per account, so every account has its own scope.
    let scope = IMAPSmokeScope()
    /// Gmail slows down accounts that sign in often, so its checks share one session.
    private let gmailSession: IMAPSessionClient?

    private init(
        email: String, configuration: IMAPAccountConfiguration, credential: MailAccountCredential,
        hasOutgoingServer: Bool, googleToken: Token? = nil
    ) {
        self.email = email
        self.configuration = configuration
        self.credential = credential
        self.hasOutgoingServer = hasOutgoingServer
        self.googleToken = googleToken
        gmailSession = Self.isGmail(configuration)
            ? IMAPSessionClient(transport: NetworkIMAPSessionTransport(), reusesAuthenticatedSession: true)
            : nil
    }

    /// Gmail stores each message once and shows labels as folders:
    /// - Removing a message from the Inbox, a label or Drafts only archives it. It is deleted from Trash alone.
    /// - A message mailed to oneself is one message with both the Inbox and the Sent label.
    /// - Search follows an append or a move with a delay.
    var isGmail: Bool { Self.isGmail(configuration) }

    /// Archived copies can only be counted and removed in All Mail.
    func requireAllMail(in folders: [Folder]) throws {
        guard isGmail, !folders.contains(where: { $0.role == .allMail }) else { return }
        throw SmokeError("Gmail hides All Mail: turn on Show in IMAP for it under Settings, Labels")
    }

    private static func isGmail(_ configuration: IMAPAccountConfiguration) -> Bool {
        configuration.incoming.host.lowercased() == "imap.gmail.com"
    }

    /// Values that must never reach the output.
    var secrets: [String] {
        [credential.secret, email, credential.incomingUsername, credential.outgoingUsername, googleToken?.refreshToken ?? ""]
    }

    /// Reads `<prefix>EMAIL`, `<prefix>PASSWORD`, `<prefix>AUTH` and the server settings.
    /// The first account keeps the original BREV_LIVE_MAIL_*, BREV_LIVE_IMAP_* and BREV_LIVE_SMTP_* names.
    /// `<prefix>AUTH=oauth` takes the account and its servers from Google instead.
    static func load(
        identity: String,
        servers: String,
        incoming needsIncoming: Bool = true,
        outgoing needsOutgoing: Bool = true
    ) async throws -> LiveMailAccount {
        if optional("\(identity)AUTH")?.lowercased() == "oauth" {
            let google = try await LiveGoogleSignIn.fromEnvironment()
            guard let address = optional("\(identity)EMAIL"), address.caseInsensitiveCompare(google.email) != .orderedSame
            else { return try LiveMailAccount(google) }
            throw SmokeError("The refresh token belongs to another account than the one named for this run.")
        }
        let email = try required("\(identity)EMAIL")
        let password = try required("\(identity)PASSWORD")
        let authentication = try authentication("\(identity)AUTH")
        let incomingUsername = optional("\(servers)IMAP_USERNAME") ?? email
        let outgoingUsername = optional("\(servers)SMTP_USERNAME") ?? incomingUsername
        let incoming = try server(.imap, "\(servers)IMAP_", incomingUsername, authentication, isRequired: needsIncoming)
        let outgoing = try server(.smtp, "\(servers)SMTP_", outgoingUsername, authentication, isRequired: needsOutgoing)
        return LiveMailAccount(
            email: email,
            configuration: IMAPAccountConfiguration(
                accountID: "live-smoke-\(UUID().uuidString)",
                emailAddress: email,
                displayName: "Brev Live Smoke",
                incoming: incoming,
                outgoing: outgoing,
                credentialID: "live-smoke"
            ),
            credential: MailAccountCredential(
                incomingUsername: incomingUsername,
                outgoingUsername: outgoingUsername,
                secret: password,
                authentication: authentication
            ),
            hasOutgoingServer: needsOutgoing
        )
    }

    /// The Gmail account behind the refresh token, set up the way Brev's "Gmail over IMAP" sign-in does it.
    /// The servers come from Brev's own Google profile, so the token can only be sent to Google.
    init(_ google: LiveGoogleSignIn) throws {
        guard let profile = MailAccountAutodiscovery.googleProfile(forEmailAddress: google.email),
              let incoming = profile.incoming, let outgoing = profile.outgoing
        else {
            throw SmokeError("Brev has no Google profile")
        }
        let accountID = BrevAccount.imapSMTPAccountID(forEmailAddress: google.email)
        self.init(
            email: google.email,
            configuration: IMAPAccountConfiguration(
                accountID: accountID,
                emailAddress: google.email,
                displayName: "Brev Live Smoke",
                incoming: incoming,
                outgoing: outgoing,
                credentialID: accountID
            ),
            credential: MailAccountCredential(
                incomingUsername: google.email,
                outgoingUsername: google.email,
                secret: google.accessToken,
                authentication: .xoauth2
            ),
            hasOutgoingServer: true,
            googleToken: Token(
                accessToken: google.accessToken, refreshToken: google.refreshToken, expiresAt: google.expiresAt
            )
        )
    }

    private var account: BrevAccount {
        BrevAccount(
            id: configuration.accountID,
            displayName: configuration.displayName,
            emailAddress: email,
            backendIdentifier: BrevAccount.imapSMTPBackendIdentifier,
            backendDisplayName: "IMAP/SMTP"
        )
    }

    /// Connects through the connector the app uses, with stores that end with this run.
    /// Every call starts from empty caches, like an account that was just added.
    /// An account without an SMTP server is restored instead of added, which skips the SMTP check.
    func connect(
        smtpTransport: @escaping IMAPAccountConnector.SMTPTransportFactory = { NetworkSMTPSessionTransport() }
    ) async throws -> IMAPSMTPBackend {
        let tokens = MemoryTokenStore()
        let connector = standardConnector(credential: credential, tokens: tokens, smtpTransport: smtpTransport)
        guard hasOutgoingServer else {
            guard let backend = try await connector.restore(account) else { throw SmokeError("the account did not connect") }
            return backend
        }
        return try await add(through: connector, tokens: tokens).backend
    }

    /// Adds the account the way the app's sign-in forms do: with a password, or with a Google token.
    func add(through connector: IMAPAccountConnector, tokens: MemoryTokenStore) async throws
        -> IMAPAccountConnector.ConnectedAccount {
        if let googleToken {
            return try await tokens.withTokenInstalled(googleToken, for: configuration.accountID) {
                try await connector.provisionAndConnectOAuth(IMAPOAuthSetupRequest(
                    emailAddress: email,
                    displayName: configuration.displayName,
                    incoming: configuration.incoming,
                    outgoing: configuration.outgoing,
                    accessToken: googleToken.accessToken
                ))
            }
        }
        return try await connector.provisionAndConnect(IMAPAccountSetupRequest(
            emailAddress: email,
            displayName: configuration.displayName,
            password: credential.secret,
            discovery: MailAccountDiscoveryResult(
                domain: email.split(separator: "@").last.map { $0.lowercased() } ?? "",
                displayName: configuration.displayName,
                source: .manualFallback,
                incoming: configuration.incoming,
                outgoing: configuration.outgoing,
                requiresManualReview: true
            )
        ))
    }

    /// Google's access tokens last an hour, and the user can revoke the refresh token at any time.
    /// Proves that the app renews the first quietly and reports the second. Touches no mail.
    func checkGoogleSignIn(_ reporter: Reporter) async {
        guard let googleToken else { return }
        let stale = MailAccountCredential(
            incomingUsername: email, outgoingUsername: email, secret: "expired-access-token", authentication: .xoauth2
        )
        let folders = InMemoryIMAPFolderSnapshotCache()
        await reporter.step("sign-in: an expired access token is renewed without asking") {
            let tokens = MemoryTokenStore()
            try await tokens.setToken(googleToken, for: configuration.accountID)
            let credentials = InMemoryMailCredentialStore(credentials: [configuration.credentialID: stale])
            let connector = standardConnector(credentials: credentials, tokens: tokens, folderCache: folders)
            guard let backend = try await connector.restore(account) else { throw SmokeError("the account did not connect") }
            let hasInbox = try await backend.folders().contains { $0.role == .inbox }
            await backend.disconnect()
            guard hasInbox else { throw SmokeError("the renewed session lists no Inbox") }
            let renewed = await credentials.credential(for: configuration.credentialID)?.secret
            guard let renewed, renewed != stale.secret else { throw SmokeError("the expired access token is still stored") }
            reporter.protect([renewed])
        }
        let revoked = Token(accessToken: stale.secret, refreshToken: "revoked-refresh-token", expiresAt: .distantPast)
        await reporter.step("sign-in: a revoked sign-in is reported as one") {
            let tokens = MemoryTokenStore()
            try await tokens.setToken(revoked, for: configuration.accountID)
            do {
                _ = try await standardConnector(credential: stale, tokens: tokens).restore(account)
            } catch let error as OAuthRefreshError where error.isPermanent {
                return
            } catch MailBackendError.authenticationRequired {
                return
            }
            throw SmokeError("the account connected without a valid sign-in")
        }
        await reporter.step("sign-in: a revoked sign-in keeps the cached folder list") {
            let tokens = MemoryTokenStore()
            try await tokens.setToken(revoked, for: configuration.accountID)
            let connector = standardConnector(credential: stale, tokens: tokens, folderCache: folders)
            guard let backend = try await connector.restore(account) else { throw SmokeError("the account is gone") }
            // Let the background reconnect fail before looking.
            try await Task.sleep(nanoseconds: 5_000_000_000)
            let hasInbox = try await backend.folders().contains { $0.role == .inbox }
            await backend.disconnect()
            guard hasInbox else { throw SmokeError("the cached folders are gone") }
        }
    }

    private func standardConnector(
        credential: MailAccountCredential,
        tokens: MemoryTokenStore,
        folderCache: InMemoryIMAPFolderSnapshotCache = InMemoryIMAPFolderSnapshotCache(),
        smtpTransport: @escaping IMAPAccountConnector.SMTPTransportFactory = { NetworkSMTPSessionTransport() }
    ) -> IMAPAccountConnector {
        standardConnector(
            credentials: InMemoryMailCredentialStore(credentials: [configuration.credentialID: credential]),
            tokens: tokens, folderCache: folderCache, smtpTransport: smtpTransport
        )
    }

    private func standardConnector(
        credentials: InMemoryMailCredentialStore,
        tokens: MemoryTokenStore,
        folderCache: InMemoryIMAPFolderSnapshotCache,
        smtpTransport: @escaping IMAPAccountConnector.SMTPTransportFactory = { NetworkSMTPSessionTransport() }
    ) -> IMAPAccountConnector {
        IMAPAccountConnector.standard(
            accountStore: InMemoryAccountStore(),
            configurationStore: InMemoryIMAPAccountConfigurationStore(configurations: [configuration]),
            credentialStore: credentials,
            folderCache: folderCache,
            headerCache: InMemoryIMAPMailboxHeaderCache(),
            sourceCache: InMemoryIMAPMessageSourceCache(),
            bodyCache: InMemoryIMAPMessageBodyCache(),
            draftStagingStore: InMemoryIMAPDraftStagingStore(),
            offlineMutationQueue: { OfflineMutationQueueStorage.queue(accountID: $0) },
            offlineMutationConflictStore: { OfflineMutationQueueStorage.conflictStore(accountID: $0) },
            tokenStore: tokens,
            relatedConversationConsent: nil,
            attachmentIndexConsent: nil,
            smtpTransportFactory: smtpTransport
        )
    }

    /// Signs in to the SMTP server without sending anything.
    func checkOutgoingLogin() async throws {
        try await SMTPSessionClient(transport: NetworkSMTPSessionTransport()).loginAndValidateCredentials(
            configuration: configuration, credential: credential
        )
    }

    /// Submits prepared bytes over SMTP. The only way to send headers Brev itself never writes.
    func submit(_ message: Data, to recipient: String) async throws {
        try await SMTPSessionClient(transport: NetworkSMTPSessionTransport()).loginAndSubmitMessage(
            configuration: configuration,
            credential: credential,
            submission: SMTPMessageSubmission(messageData: message, senderEmail: email, recipientEmails: [recipient])
        )
    }

    /// Files a message in a folder without sending it, like another mail app would.
    func file(_ message: Data, in folderPath: String, flags: Set<IMAPSystemFlag> = []) async throws {
        _ = try await withSession {
            try await $0.loginAndAppendMessage(
                configuration: configuration, credential: credential, folderPath: folderPath,
                messageData: message, flags: flags
            )
        }
    }

    /// Copies of `fixture` in `folderID`, matched on subject and Message-ID and
    /// recorded in the scope so that only they can be removed later.
    func copies(of fixture: IMAPSmokeFixture, in folderID: Folder.ID) async throws -> [IMAPMessageListing] {
        let page = try await search(fixture.subject, in: folderID)
        let owned = Set(fixture.ownedUIDs(in: page.messages.map { ($0.uid, $0.subject, $0.messageID) }))
        for uid in owned {
            try await scope.record(folder: folderID, uid: uid, uidValidity: page.uidValidity)
        }
        return page.messages.filter { owned.contains($0.uid) }
    }

    private func search(_ subject: String, in folderID: Folder.ID) async throws -> IMAPMessageListingPage {
        // One rare word: some servers reject searches for several words.
        let word = subject.components(separatedBy: " ").max { $0.count < $1.count } ?? subject
        let page = try await withSession {
            try await $0.loginAndSearchMessagePage(
                configuration: configuration,
                credential: credential,
                folderPath: folderID,
                query: SearchQuery(subject: word, execution: .serverOnly),
                limit: 50
            )
        }
        guard page.nextPageToken == nil else { throw SmokeScopeError.unverifiedTarget }
        return page
    }

    /// Permanently removes this run's copies from the given folders and returns how many.
    /// They pass through Trash first, because Gmail over IMAP otherwise archives them.
    /// On Gmail, All Mail is searched too, and again until nothing is left: its search lags behind.
    func removeCopies(of fixtures: [IMAPSmokeFixture], folders: [Folder]) async throws -> Int {
        var removed = 0
        var left = 0
        _ = try await poll(isGmail ? 60 : 0, every: 10) {
            removed += try await removeFoundCopies(of: fixtures, folders: folders)
            left = try await remainingCopies(of: fixtures, folders: folders)
            return left == 0
        }
        guard left == 0 else { throw SmokeError("\(left) message(s) with this run's subject are still on the server") }
        return removed
    }

    private func searchedFolders(_ folders: [Folder]) -> [Folder] {
        var roles: Set<FolderRole> = [.inbox, .spam, .sent, .drafts]
        if isGmail { roles.insert(.allMail) }
        return folders.filter { roles.contains($0.role) } + folders.filter { $0.role == .trash }.prefix(1)
    }

    private func removeFoundCopies(of fixtures: [IMAPSmokeFixture], folders: [Folder]) async throws -> Int {
        let trash = folders.first { $0.role == .trash }
        var removed = 0
        for fixture in fixtures {
            for folder in searchedFolders(folders) {
                let uids = try await copies(of: fixture, in: folder.id).map(\.uid)
                guard !uids.isEmpty else { continue }
                let validity = try await scope.consume(folder: folder.id, uids: uids)
                if let trash, folder.id != trash.id {
                    _ = try await withSession {
                        try await $0.loginAndMoveMessagesWithResult(
                            configuration: configuration,
                            credential: credential,
                            sourceFolderPath: folder.id,
                            uids: uids,
                            destinationFolderPath: trash.id,
                            expectedSourceUIDValidity: validity
                        )
                    }
                } else {
                    try await withSession {
                        try await $0.loginAndPermanentlyDeleteMessages(
                            configuration: configuration,
                            credential: credential,
                            folderPath: folder.id,
                            uids: uids,
                            expectedUIDValidity: validity
                        )
                    }
                    removed += uids.count
                }
            }
        }
        return removed
    }

    /// A provider that rewrites the Message-ID hides a copy from the removal above. Count by subject once
    /// every fixture is gone, but delete nothing here: the subject alone does not prove ownership.
    private func remainingCopies(of fixtures: [IMAPSmokeFixture], folders: [Folder]) async throws -> Int {
        var left = 0
        for subject in Set(fixtures.map(\.subject)) {
            for folder in searchedFolders(folders) {
                left += try await search(subject, in: folder.id).messages.filter { $0.subject == subject }.count
            }
        }
        return left
    }

    private func withSession<Value: Sendable>(_ body: (IMAPSessionClient) async throws -> Value) async throws -> Value {
        if let gmailSession { return try await body(gmailSession) }
        return try await withIMAPSession(body)
    }

    /// Closes the session the Gmail checks share. The next check opens it again.
    func disconnect() async { await gmailSession?.disconnect() }

    // MARK: Environment

    static func optional(_ key: String) -> String? {
        let value = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    static func required(_ key: String) throws -> String {
        guard let value = optional(key) else { throw SmokeError("Missing environment variable \(key).") }
        return value
    }

    private static func authentication(_ key: String) throws -> MailServerAuthentication {
        switch optional(key)?.lowercased() ?? "password" {
        case "password": return .password
        case "apppassword", "app_password", "app-password": return .appPassword
        default: throw SmokeError("\(key) must be password, appPassword or oauth.")
        }
    }

    private static func server(
        _ kind: MailServerProtocolKind,
        _ prefix: String,
        _ username: String,
        _ authentication: MailServerAuthentication,
        isRequired: Bool
    ) throws -> MailServerSettings {
        let host = isRequired ? try required("\(prefix)HOST") : optional("\(prefix)HOST") ?? "unused.invalid"
        let tlsMode: MailServerTLSMode
        switch optional("\(prefix)TLS")?.lowercased() ?? "implicit" {
        case "implicit", "ssl", "tls": tlsMode = .implicit
        case "starttls", "start_tls", "start-tls": tlsMode = .startTLS
        default: throw SmokeError("\(prefix)TLS must be implicit or startTLS.")
        }
        let defaultPort: UInt16 = switch (kind, tlsMode) {
        case (.imap, .implicit): 993
        case (.imap, _): 143
        case (_, .implicit): 465
        default: 587
        }
        let port = try optional("\(prefix)PORT").map { value in
            guard let port = UInt16(value) else { throw SmokeError("\(prefix)PORT must be a port number.") }
            return port
        } ?? defaultPort
        return MailServerSettings(
            kind: kind,
            host: host,
            port: port,
            tlsMode: tlsMode,
            authentication: authentication,
            usernameTemplate: username
        )
    }
}
