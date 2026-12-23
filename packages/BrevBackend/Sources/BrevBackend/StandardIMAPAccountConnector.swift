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

import Foundation

public extension IMAPAccountConnector {
    typealias IMAPTransportFactory = @Sendable () -> any IMAPSessionTransport
    typealias SMTPTransportFactory = @Sendable () -> any SMTPSessionTransport
    typealias ManageSieveTransportFactory = @Sendable () -> any ManageSieveSessionTransport

    /// Creates a fully wired connector using real IMAP/SMTP transports and
    /// file-backed persistent caches by default. Pass `nil` to disable a cache
    /// or an explicit implementation to override.
    static func standard(
        accountStore: any AccountStore,
        configurationStore: any IMAPAccountConfigurationStore,
        credentialStore: any MailCredentialStore,
        folderCache: (any IMAPFolderSnapshotCache)? = FileBackedIMAPFolderSnapshotCache(),
        headerCache: (any IMAPMailboxHeaderCache)? = LegacyIMAPMailboxHeaderCache(),
        sourceCache: (any IMAPMessageSourceCache)? = FileBackedIMAPMessageSourceCache(),
        bodyCache: (any IMAPMessageBodyCache)? = FileBackedIMAPMessageBodyCache(),
        localSearchIndex: IMAPAccountConnector.LocalSearchIndexFactory? = nil,
        draftStagingStore: (any IMAPDraftStagingStore)? = nil,
        offlineMutationQueue: (@Sendable (BrevAccount.ID) -> (any OfflineMutationQueue))? = nil,
        offlineMutationConflictStore: (@Sendable (BrevAccount.ID) -> (any OfflineMutationConflictStore))? = nil,
        tokenStore: (any TokenStore)? = nil,
        outboundMessagePreparer: (any OutboundMessagePreparing)? = nil,
        relatedConversationConsent: (any RelatedConversationConsenting)? = RelatedConversationConsentStore.shared,
        attachmentIndexConsent: AttachmentIndexConsentStore? = AttachmentIndexConsentStore.shared,
        imapTransportFactory: @escaping IMAPTransportFactory = {
            NetworkIMAPSessionTransport()
        },
        smtpTransportFactory: @escaping SMTPTransportFactory = {
            NetworkSMTPSessionTransport()
        },
        manageSieveTransportFactory: @escaping ManageSieveTransportFactory = {
            NetworkManageSieveSessionTransport()
        },
        googleTokenRevoker: GoogleOAuthTokenRevocationOperation? = nil
    ) -> IMAPAccountConnector {
        let imapSessionPool = StandardIMAPSessionPool(
            transportFactory: imapTransportFactory
        )
        let resolvedGoogleTokenRevoker = googleTokenRevoker ?? { token in
            _ = await GoogleOAuthTokenRevoker().revoke(token: token)
        }
        return IMAPAccountConnector(
            accountStore: accountStore,
            configurationStore: configurationStore,
            credentialStore: credentialStore,
            listFolders: { configuration, credential in
                // Counts feed the dock badge and sidebar folder badges;
                // without STATUS every real account reads as zero unread.
                return try await imapSessionPool.runRoutingByTaskPriority(for: configuration) { client in
                    try await client.loginAndListFolders(
                        configuration: configuration,
                        credential: credential,
                        includingUnreadCounts: true
                    )
                }
            },
            validateOutgoingServer: { configuration, credential in
                let client = SMTPSessionClient(transport: smtpTransportFactory())
                try await client.loginAndValidateCredentials(
                    configuration: configuration,
                    credential: credential
                )
            },
            createFolder: { configuration, credential, folderID in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndCreateFolder(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID
                )
            },
            renameFolder: { configuration, credential, folderID, newFolderID in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndRenameFolder(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    newFolderPath: newFolderID
                )
            },
            deleteFolder: { configuration, credential, folderID in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndDeleteFolder(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID
                )
            },
            listMessages: { configuration, credential, folderID, pageToken, limit in
                return try await imapSessionPool.runRoutingByTaskPriority(for: configuration) { client in
                    try await client.loginAndListMessages(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderID,
                        pageToken: pageToken,
                        limit: limit
                    )
                }
            },
            searchMessages: { configuration, credential, folderID, query, limit in
                let client = await imapSessionPool.client(for: configuration)
                return try await client.loginAndSearchMessages(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    query: query,
                    limit: limit
                )
            },
            searchMessagePage: { configuration, credential, folderID, query, pageToken, limit in
                let client = await imapSessionPool.client(for: configuration)
                return try await client.loginAndSearchMessagePage(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    query: query,
                    pageToken: pageToken,
                    limit: limit
                )
            },
            fetchMessageSource: { configuration, credential, folderID, uid in
                return try await imapSessionPool.runRoutingByTaskPriority(for: configuration) { client in
                    try await client.loginAndFetchMessageSource(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderID,
                        uid: uid
                    )
                }
            },
            fetchMessageBody: { configuration, credential, folderID, uid in
                return try await imapSessionPool.runRoutingByTaskPriority(for: configuration) { client in
                    try await client.loginAndFetchMessageBody(
                        configuration: configuration,
                        credential: credential,
                        messageID: "\(folderID):\(uid)",
                        folderPath: folderID,
                        uid: uid
                    )
                }
            },
            fetchMessagePart: { configuration, credential, folderID, uid, section, transferEncoding in
                return try await imapSessionPool.runRoutingByTaskPriority(for: configuration) { client in
                    try await client.loginAndFetchMessagePart(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderID,
                        uid: uid,
                        section: section,
                        transferEncoding: transferEncoding
                    )
                }
            },
            setMessageFlag: { configuration, credential, folderID, uids, flag, isEnabled in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndSetMessageFlag(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    uids: uids,
                    flag: flag,
                    isEnabled: isEnabled
                )
            },
            setMessageKeyword: { configuration, credential, folderID, uids, keyword, isEnabled in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndSetMessageKeyword(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    uids: uids,
                    keyword: keyword,
                    isEnabled: isEnabled
                )
            },
            setMessageLabels: { configuration, credential, folderID, uids, labels, isEnabled in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndSetMessageLabels(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    uids: uids,
                    labels: labels,
                    isEnabled: isEnabled
                )
            },
            moveMessages: { configuration, credential, sourceFolderID, uids, destinationFolderID in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndMoveMessages(
                    configuration: configuration,
                    credential: credential,
                    sourceFolderPath: sourceFolderID,
                    uids: uids,
                    destinationFolderPath: destinationFolderID
                )
            },
            moveMessagesWithResult: { configuration, credential, sourceFolderID, uids, destinationFolderID, generation in
                let client = await imapSessionPool.client(for: configuration)
                return try await client.loginAndMoveMessagesWithResult(
                    configuration: configuration, credential: credential, sourceFolderPath: sourceFolderID,
                    uids: uids, destinationFolderPath: destinationFolderID, expectedSourceUIDValidity: generation
                )
            },
            copyMessages: { configuration, credential, sourceFolderID, uids, destinationFolderID in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndCopyMessages(
                    configuration: configuration,
                    credential: credential,
                    sourceFolderPath: sourceFolderID,
                    uids: uids,
                    destinationFolderPath: destinationFolderID
                )
            },
            permanentlyDeleteMessages: { configuration, credential, folderID, uids in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndPermanentlyDeleteMessages(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    uids: uids
                )
            },
            sendMessage: { configuration, credential, submission in
                let client = SMTPSessionClient(transport: smtpTransportFactory())
                try await client.loginAndSubmitMessage(
                    configuration: configuration,
                    credential: credential,
                    submission: submission
                )
                return SendResult()
            },
            appendSentMessage: { configuration, credential, folderID, messageData, flags in
                let client = await imapSessionPool.client(for: configuration)
                let result = try await client.loginAndAppendMessage(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    messageData: messageData,
                    flags: flags
                )
                return result.uid
            },
            appendDraftMessageWithResult: { configuration, credential, folderID, messageData, flags in
                let client = await imapSessionPool.client(for: configuration)
                return try await client.loginAndAppendMessage(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    messageData: messageData,
                    flags: flags
                )
            },
            deleteDraft: { configuration, credential, folderID, uid, uidValidity in
                let client = await imapSessionPool.client(for: configuration)
                try await client.loginAndPermanentlyDeleteMessages(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID,
                    uids: [uid],
                    expectedUIDValidity: uidValidity
                )
            },
            idleEvents: { configuration, credential, folderID in
                // Dedicated idle lease (max one) so IDLE never steals the command
                // session and never opens unbounded fresh clients.
                let client = await imapSessionPool.idleClient(for: configuration)
                return await client.loginAndIdleEvents(
                    configuration: configuration,
                    credential: credential,
                    folderPath: folderID
                )
            },
            condstoreSync: { configuration, credential, folderID, sinceModSeq in
                return try await imapSessionPool.runOnBackgroundLane(for: configuration) { client in
                    try await client.loginAndCONDSTORESync(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderID,
                        since: sinceModSeq
                    )
                }
            },
            manageSieveRuleSync: { configuration, credential, rules, scriptName in
                guard let server = configuration.manageSieve else {
                    throw MailBackendError.notSupported(.manageSieve)
                }
                let sync = ManageSieveRuleSync(
                    transportFactory: { manageSieveTransportFactory() }
                )
                return try await sync.sync(
                    rules: rules,
                    server: server,
                    username: credential.incomingUsername,
                    password: credential.secret,
                    scriptName: scriptName
                )
            },
            searchRelatedHeaders: { configuration, credential, folderID, identifiers, limit, pageToken in
                return try await imapSessionPool.runOnBackgroundLane(for: configuration) { client in
                    try await client.loginAndSearchRelatedHeaders(
                        configuration: configuration,
                        credential: credential,
                        folderPath: folderID,
                        identifiers: identifiers,
                        limit: limit,
                        pageToken: pageToken
                    )
                }
            },
            relatedConversationConsent: relatedConversationConsent,
            attachmentIndexConsent: attachmentIndexConsent,
            disconnectSession: { configuration in
                await imapSessionPool.disconnect(accountID: configuration.accountID)
            },
            folderCache: folderCache,
            headerCache: headerCache,
            sourceCache: sourceCache,
            bodyCache: bodyCache,
            localSearchIndex: localSearchIndex,
            draftStagingStore: draftStagingStore,
            offlineMutationQueue: offlineMutationQueue,
            offlineMutationConflictStore: offlineMutationConflictStore,
            tokenStore: tokenStore,
            outboundMessagePreparer: outboundMessagePreparer,
            googleTokenRevoker: resolvedGoogleTokenRevoker
        )
    }
}

/// Per-account IMAP connection budget.
///
/// Bounded dual-lane pool: one high-priority interactive command session + one
/// background/bulk command session (with automatic fallback to the interactive
/// session if a capped server refuses the second command connection) + one IDLE
/// session. Foreground message opens and folder clicks never queue behind
/// background indexing, cross-folder conversation searches, or polling sweeps.
private actor StandardIMAPSessionPool {
    private let transportFactory: IMAPAccountConnector.IMAPTransportFactory
    private var commandClientsByAccountID: [BrevAccount.ID: IMAPSessionClient] = [:]
    private var backgroundClientsByAccountID: [BrevAccount.ID: IMAPSessionClient] = [:]
    private var idleClientsByAccountID: [BrevAccount.ID: IMAPSessionClient] = [:]
    private var singleCommandLaneAccountIDs: Set<BrevAccount.ID> = []

    init(transportFactory: @escaping IMAPAccountConnector.IMAPTransportFactory) {
        self.transportFactory = transportFactory
    }

    func client(for configuration: IMAPAccountConfiguration) -> IMAPSessionClient {
        if let client = commandClientsByAccountID[configuration.accountID] {
            return client
        }
        let client = IMAPSessionClient(
            transport: transportFactory(),
            reusesAuthenticatedSession: true
        )
        commandClientsByAccountID[configuration.accountID] = client
        return client
    }

    private func backgroundClient(for configuration: IMAPAccountConfiguration) -> IMAPSessionClient {
        if singleCommandLaneAccountIDs.contains(configuration.accountID) {
            return client(for: configuration)
        }
        if let existing = backgroundClientsByAccountID[configuration.accountID] {
            return existing
        }
        let created = IMAPSessionClient(
            transport: transportFactory(),
            reusesAuthenticatedSession: true
        )
        backgroundClientsByAccountID[configuration.accountID] = created
        return created
    }

    nonisolated func runRoutingByTaskPriority<T: Sendable>(
        for configuration: IMAPAccountConfiguration,
        operation: @Sendable (IMAPSessionClient) async throws -> T
    ) async throws -> T {
        if Task.currentPriority <= .utility {
            return try await runOnBackgroundLane(for: configuration, operation: operation)
        }
        let interactive = await client(for: configuration)
        return try await operation(interactive)
    }

    nonisolated func runOnBackgroundLane<T: Sendable>(
        for configuration: IMAPAccountConfiguration,
        operation: @Sendable (IMAPSessionClient) async throws -> T
    ) async throws -> T {
        let lane = await backgroundClient(for: configuration)
        let interactive = await client(for: configuration)
        if lane === interactive {
            return try await operation(interactive)
        }
        do {
            return try await operation(lane)
        } catch {
            if error is CancellationError {
                throw error
            }
            if Self.shouldFallbackToSingleCommandLane(for: error) {
                await disableBackgroundLane(for: configuration.accountID)
                return try await operation(interactive)
            }
            throw error
        }
    }

    private func disableBackgroundLane(for accountID: BrevAccount.ID) async {
        singleCommandLaneAccountIDs.insert(accountID)
        if let bg = backgroundClientsByAccountID.removeValue(forKey: accountID) {
            await bg.disconnect()
        }
    }

    private nonisolated static func shouldFallbackToSingleCommandLane(for error: any Error) -> Bool {
        let message = String(describing: error).lowercased()
        return message.contains("too many")
            || message.contains("simultaneous")
            || message.contains("connection limit")
            || message.contains("[limit]")
            || message.contains("max_userip_connections")
    }

    func idleClient(for configuration: IMAPAccountConfiguration) -> IMAPSessionClient {
        if let client = idleClientsByAccountID[configuration.accountID] {
            return client
        }
        let client = IMAPSessionClient(
            transport: transportFactory(),
            reusesAuthenticatedSession: true
        )
        idleClientsByAccountID[configuration.accountID] = client
        return client
    }

    func disconnect(accountID: BrevAccount.ID) async {
        singleCommandLaneAccountIDs.remove(accountID)
        if let command = commandClientsByAccountID.removeValue(forKey: accountID) {
            await command.disconnect()
        }
        if let background = backgroundClientsByAccountID.removeValue(forKey: accountID) {
            await background.disconnect()
        }
        if let idle = idleClientsByAccountID.removeValue(forKey: accountID) {
            await idle.disconnect()
        }
    }
}
