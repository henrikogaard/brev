import BrevBackend
import Foundation

// An IMAP/SMTP test account read from the environment. Shared by the IMAP
// delivery proof and the sign-in evidence runner.

struct LiveMailAccount: Sendable {
    let email: String
    let configuration: IMAPAccountConfiguration
    let credential: MailAccountCredential
    let hasOutgoingServer: Bool
    /// UIDs are only unique per account, so every account has its own scope.
    let scope = IMAPSmokeScope()

    /// Values that must never reach the output.
    var secrets: [String] {
        [credential.secret, email, credential.incomingUsername, credential.outgoingUsername]
    }

    /// Reads `<prefix>EMAIL`, `<prefix>PASSWORD`, `<prefix>AUTH` and the server settings.
    /// The first account keeps the original BREV_LIVE_MAIL_*, BREV_LIVE_IMAP_* and BREV_LIVE_SMTP_* names.
    static func load(
        identity: String,
        servers: String,
        incoming needsIncoming: Bool = true,
        outgoing needsOutgoing: Bool = true
    ) throws -> LiveMailAccount {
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

    /// Connects through the connector the app uses, with stores that end with this run.
    /// Every call starts from empty caches, like an account that was just added.
    /// An account without an SMTP server is restored instead of added, which skips the SMTP check.
    func connect(
        smtpTransport: @escaping IMAPAccountConnector.SMTPTransportFactory = { NetworkSMTPSessionTransport() }
    ) async throws -> IMAPSMTPBackend {
        let account = BrevAccount(
            id: configuration.accountID,
            displayName: configuration.displayName,
            emailAddress: email,
            backendIdentifier: BrevAccount.imapSMTPBackendIdentifier,
            backendDisplayName: "IMAP/SMTP"
        )
        let connector = IMAPAccountConnector.standard(
            accountStore: InMemoryAccountStore(),
            configurationStore: InMemoryIMAPAccountConfigurationStore(configurations: [configuration]),
            credentialStore: InMemoryMailCredentialStore(credentials: [configuration.credentialID: credential]),
            folderCache: InMemoryIMAPFolderSnapshotCache(),
            headerCache: InMemoryIMAPMailboxHeaderCache(),
            sourceCache: InMemoryIMAPMessageSourceCache(),
            bodyCache: InMemoryIMAPMessageBodyCache(),
            draftStagingStore: InMemoryIMAPDraftStagingStore(),
            offlineMutationQueue: { OfflineMutationQueueStorage.queue(accountID: $0) },
            offlineMutationConflictStore: { OfflineMutationQueueStorage.conflictStore(accountID: $0) },
            relatedConversationConsent: nil,
            attachmentIndexConsent: nil,
            smtpTransportFactory: smtpTransport
        )
        guard hasOutgoingServer else {
            guard let backend = try await connector.restore(account) else { throw SmokeError("the account did not connect") }
            return backend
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
        )).backend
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
        let page = try await session().loginAndSearchMessagePage(
            configuration: configuration,
            credential: credential,
            folderPath: folderID,
            query: SearchQuery(subject: word, execution: .serverOnly),
            limit: 50
        )
        guard page.nextPageToken == nil else { throw SmokeScopeError.unverifiedTarget }
        return page
    }

    /// Permanently removes this run's copies from the given folders and returns how many.
    /// They pass through Trash first, because Gmail over IMAP otherwise archives them.
    func removeCopies(of fixtures: [IMAPSmokeFixture], folders: [Folder]) async throws -> Int {
        let trash = folders.first { $0.role == .trash }
        let searched = folders.filter { [.inbox, .spam, .sent, .drafts].contains($0.role) } + [trash].compactMap { $0 }
        var removed = 0
        for fixture in fixtures {
            for folder in searched {
                let uids = try await copies(of: fixture, in: folder.id).map(\.uid)
                guard !uids.isEmpty else { continue }
                let validity = try await scope.consume(folder: folder.id, uids: uids)
                if let trash, folder.id != trash.id {
                    _ = try await session().loginAndMoveMessagesWithResult(
                        configuration: configuration,
                        credential: credential,
                        sourceFolderPath: folder.id,
                        uids: uids,
                        destinationFolderPath: trash.id,
                        expectedSourceUIDValidity: validity
                    )
                } else {
                    try await session().loginAndPermanentlyDeleteMessages(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folder.id,
                        uids: uids,
                        expectedUIDValidity: validity
                    )
                    removed += uids.count
                }
            }
        }
        // A provider that rewrites the Message-ID hides a copy from the search above. Count by subject once
        // every fixture is gone, but delete nothing here: the subject alone does not prove ownership.
        var left = 0
        for subject in Set(fixtures.map(\.subject)) {
            for folder in searched {
                left += try await search(subject, in: folder.id).messages.filter { $0.subject == subject }.count
            }
        }
        guard left == 0 else { throw SmokeError("\(left) message(s) with this run's subject are still on the server") }
        return removed
    }

    private func session() -> IMAPSessionClient {
        IMAPSessionClient(transport: NetworkIMAPSessionTransport())
    }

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
        default: throw SmokeError("\(key) must be password or appPassword.")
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
