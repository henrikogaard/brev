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

@Suite("JMAPBackend SQLite hydration, BoundedCachedHeaderProviding, and RFC 8621 sendAt")
struct JMAPCacheAndSendAtTests {
    private static let sessionURL = URL(string: "https://api.fastmail.com/jmap/session")!
    private static let apiURL = URL(string: "https://api.fastmail.com/jmap/api/")!

    private actor RequestLog {
        private(set) var urls: [URL] = []
        private(set) var requests: [JMAPRequest] = []

        func record(url: URL, request: JMAPRequest? = nil) {
            urls.append(url)
            if let request {
                requests.append(request)
            }
        }
    }

    private static func makeTempDatabaseURL() -> (directory: URL, databaseURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-jmap-backend-\(UUID().uuidString)", isDirectory: true)
        return (directory, directory.appendingPathComponent("jmap-cache.sqlite", isDirectory: false))
    }

    private static func makeAccount(email: String = "henrik@fastmail.com") -> BrevAccount {
        BrevAccount(
            id: BrevAccount.jmapAccountID(forEmailAddress: email),
            displayName: "Henrik",
            emailAddress: email,
            backendIdentifier: BrevAccount.jmapBackendIdentifier,
            backendDisplayName: BrevAccount.jmapBackendDisplayName
        )
    }

    private static func makeSessionJSON(
        maxDelayedSend: Int? = nil,
        includeFutureReleaseExtension: Bool = false
    ) -> Data {
        var submissionFields: [String] = []
        if let maxDelayedSend {
            submissionFields.append("\"maxDelayedSend\": \(maxDelayedSend)")
        }
        if includeFutureReleaseExtension {
            submissionFields.append("\"submissionExtensions\": { \"FUTURERELEASE\": [] }")
        }
        let submissionObj = "{\(submissionFields.joined(separator: ", "))}"
        return Data("""
        {
          "capabilities": {
            "urn:ietf:params:jmap:core": {
              "maxSizeUpload": 50000000,
              "maxCallsInRequest": 32,
              "maxObjectsInGet": 500
            },
            "urn:ietf:params:jmap:mail": {},
            "urn:ietf:params:jmap:submission": {}
          },
          "accounts": {
            "u123": {
              "name": "henrik@fastmail.com",
              "isPersonal": true,
              "isReadOnly": false,
              "accountCapabilities": {
                "urn:ietf:params:jmap:mail": {},
                "urn:ietf:params:jmap:submission": \(submissionObj)
              }
            }
          },
          "primaryAccounts": {
            "urn:ietf:params:jmap:mail": "u123",
            "urn:ietf:params:jmap:submission": "u123"
          },
          "username": "henrik@fastmail.com",
          "apiUrl": "https://api.fastmail.com/jmap/api/",
          "downloadUrl": "https://api.fastmail.com/jmap/download/{accountId}/{blobId}/{name}?accept={type}",
          "uploadUrl": "https://api.fastmail.com/jmap/upload/{accountId}/",
          "eventSourceUrl": "https://api.fastmail.com/jmap/eventsource/?types={types}&closeafter={closeafter}&ping={ping}",
          "state": "sess-1"
        }
        """.utf8)
    }

    private static func bootstrapResponse(includeScheduledMailbox: Bool = false) -> JMAPResponse {
        var mailboxes: [JMAPJSONValue] = [
            .object([
                "id": .string("mb-inbox"),
                "name": .string("Inbox"),
                "role": .string("inbox"),
                "sortOrder": .int(1),
                "totalEmails": .int(3),
                "unreadEmails": .int(1)
            ]),
            .object([
                "id": .string("mb-sent"),
                "name": .string("Sent"),
                "role": .string("sent"),
                "sortOrder": .int(2),
                "totalEmails": .int(1),
                "unreadEmails": .int(0)
            ]),
            .object([
                "id": .string("mb-drafts"),
                "name": .string("Drafts"),
                "role": .string("drafts"),
                "sortOrder": .int(3),
                "totalEmails": .int(0),
                "unreadEmails": .int(0)
            ]),
            .object([
                "id": .string("mb-archive"),
                "name": .string("Archive"),
                "role": .string("archive"),
                "sortOrder": .int(4),
                "totalEmails": .int(0),
                "unreadEmails": .int(0)
            ]),
            .object([
                "id": .string("mb-trash"),
                "name": .string("Trash"),
                "role": .string("trash"),
                "sortOrder": .int(5),
                "totalEmails": .int(1),
                "unreadEmails": .int(0)
            ])
        ]
        if includeScheduledMailbox {
            mailboxes.append(
                .object([
                    "id": .string("mb-scheduled"),
                    "name": .string("Scheduled"),
                    "role": .string("scheduled"),
                    "sortOrder": .int(6),
                    "totalEmails": .int(0),
                    "unreadEmails": .int(0)
                ])
            )
        }
        let identities: [JMAPJSONValue] = [
            .object([
                "id": .string("id-1"),
                "name": .string("Henrik"),
                "email": .string("henrik@fastmail.com"),
                "textSignature": .string("-- Henrik"),
                "htmlSignature": .string("<p>-- Henrik</p>")
            ])
        ]
        return JMAPResponse(
            methodResponses: [
                JMAPInvocation(
                    name: "Mailbox/get",
                    arguments: [
                        "accountId": .string("u123"),
                        "state": .string("mb-state-1"),
                        "list": .array(mailboxes)
                    ],
                    callID: "m0"
                ),
                JMAPInvocation(
                    name: "Identity/get",
                    arguments: [
                        "accountId": .string("u123"),
                        "state": .string("id-state-1"),
                        "list": .array(identities)
                    ],
                    callID: "i0"
                )
            ],
            sessionState: "sess-1"
        )
    }

    private static func emailJSON(
        id: String,
        threadID: String = "thr-1",
        mailboxIDs: [String: Bool],
        subject: String,
        receivedAt: String,
        isRead: Bool = false,
        isFlagged: Bool = false,
        hasAttachment: Bool = false,
        includeBody: Bool = false
    ) -> JMAPJSONValue {
        var keywords: [String: JMAPJSONValue] = [:]
        if isRead { keywords["$seen"] = .bool(true) }
        if isFlagged { keywords["$flagged"] = .bool(true) }
        var dict: [String: JMAPJSONValue] = [
            "id": .string(id),
            "blobId": .string("blob-\(id)"),
            "threadId": .string(threadID),
            "mailboxIds": .object(mailboxIDs.mapValues { .bool($0) }),
            "keywords": .object(keywords),
            "size": .int(1024),
            "receivedAt": .string(receivedAt),
            "sentAt": .string(receivedAt),
            "from": .array([.object(["name": .string("Alice"), "email": .string("alice@example.org")])]),
            "to": .array([.object(["email": .string("henrik@fastmail.com")])]),
            "subject": .string(subject),
            "preview": .string("Preview of \(subject)"),
            "hasAttachment": .bool(hasAttachment)
        ]
        if includeBody {
            dict["bodyValues"] = .object([
                "txt": .object(["value": .string("Plain body for \(id)")]),
                "htm": .object(["value": .string("<p>HTML body for \(id)</p>")])
            ])
            dict["textBody"] = .array([.object(["partId": .string("txt"), "type": .string("text/plain")])])
            dict["htmlBody"] = .array([.object(["partId": .string("htm"), "type": .string("text/html")])])
            dict["headers"] = .array([
                .object(["name": .string("List-Unsubscribe"), "value": .string("<https://example.org/unsub>")]),
                .object(["name": .string("Precedence"), "value": .string("bulk")])
            ])
        }
        return .object(dict)
    }

    private static func jsonResponse(_ response: JMAPResponse, url: URL = apiURL) throws -> JMAPHTTPResponse {
        let data = try JSONEncoder().encode(response)
        return JMAPHTTPResponse(statusCode: 200, body: data, finalURL: url)
    }

    @Test("a JMAP account connects and syncs again when its local encryption key is gone")
    func replacedEncryptionKeyConnectsAndSyncs() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        let account = Self.makeAccount()
        let log = RequestLog()
        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await log.record(url: request.url, request: decoded)
            switch decoded.methodCalls.first?.name {
            case "Mailbox/get":
                return try Self.jsonResponse(Self.bootstrapResponse())
            case "Email/query":
                let list = [Self.emailJSON(
                    id: "e-1", mailboxIDs: ["mb-inbox": true], subject: "Rent for January", receivedAt: "2026-12-01T12:00:00Z"
                )]
                return try Self.jsonResponse(JMAPResponse(methodResponses: [
                    JMAPInvocation(name: "Email/query", arguments: [
                        "accountId": .string("u123"), "position": .int(0), "ids": .array([.string("e-1")]), "total": .int(1)
                    ], callID: "q0"),
                    JMAPInvocation(name: "Email/get", arguments: [
                        "accountId": .string("u123"), "state": .string("em-state-1"), "list": .array(list)
                    ], callID: "g0")
                ], sessionState: "sess-1"))
            default:
                throw JMAPError.invalidResponse
            }
        }
        func open(_ cipher: LocalStoreCipher) throws -> (JMAPBackend, SQLiteJMAPAccountStore) {
            let store = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: cipher)
            return (JMAPBackend(account: account, sessionURL: Self.sessionURL,
                                tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
                                transport: transport, store: store), store)
        }
        do {
            let (backend, _) = try open(keyA)
            try await backend.connect()
            let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
            _ = try await backend.messages(in: inbox, pageToken: nil)
            let sent = try #require(try await backend.folders().first(where: { $0.role == .sent }))
            _ = try await backend.messages(in: sent, pageToken: nil)
            await backend.disconnect()
        }
        let (backend, store) = try open(keyB)
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        let page = try await backend.messages(in: inbox, pageToken: nil)
        #expect(page.headers.map(\.subject) == ["Rent for January"])
        #expect(try await store.headers(accountID: account.id, folderID: inbox.id).map(\.subject) == ["Rent for January"])
        #expect(try await store.accountState(accountID: account.id)?.mailboxState == "mb-state-1")
        // Rows no page load has replaced yet must not block offline reads.
        let sent = try #require(try await backend.folders().first(where: { $0.role == .sent }))
        #expect(try await backend.cachedMessageHeaders(in: sent, sourceID: .init(accountID: account.id, mailboxID: account.id))
            .isEmpty)
        await backend.disconnect()
    }

    // MARK: - Cold-Start Hydration, Offline Search, Conversations & BoundedCachedHeaderProviding

    @Test(
        "cold-start JMAPBackend hydrates folders, headers, body, raw source, search, and conversations from disk without network"
    )
    func coldStartHydrationWithoutNetworkCalls() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let account = Self.makeAccount()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
        let rawBytes = Data("From: alice@example.org\r\nSubject: Thread anchor\r\n\r\nRaw content\r\n".utf8)

        let transport1 = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            if request.url.path.contains("/jmap/download/") {
                return JMAPHTTPResponse(statusCode: 200, body: rawBytes, finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            switch decoded.methodCalls.first?.name {
            case "Mailbox/get":
                return try Self.jsonResponse(Self.bootstrapResponse())
            case "Email/query":
                let folderID = decoded.methodCalls[0].arguments["filter"]?.objectValue?["inMailbox"]?.stringValue ?? ""
                let list: [JMAPJSONValue]
                switch folderID {
                case "mb-inbox":
                    list = [
                        Self.emailJSON(
                            id: "e-new",
                            threadID: "thr-1",
                            mailboxIDs: ["mb-inbox": true],
                            subject: "Project Apollo Update",
                            receivedAt: "2026-12-01T12:00:00Z",
                            isRead: false,
                            isFlagged: true,
                            hasAttachment: true
                        ),
                        Self.emailJSON(
                            id: "e-mid",
                            threadID: "thr-2",
                            mailboxIDs: ["mb-inbox": true],
                            subject: "Lunch plans",
                            receivedAt: "2026-12-01T10:00:00Z",
                            isRead: true
                        ),
                        Self.emailJSON(
                            id: "e-old",
                            threadID: "thr-3",
                            mailboxIDs: ["mb-inbox": true],
                            subject: "Older note",
                            receivedAt: "2026-11-28T09:00:00Z",
                            isRead: true
                        )
                    ]
                case "mb-sent":
                    list = [
                        Self.emailJSON(
                            id: "e-reply",
                            threadID: "thr-1",
                            mailboxIDs: ["mb-sent": true],
                            subject: "Re: Project Apollo Update",
                            receivedAt: "2026-12-01T13:00:00Z",
                            isRead: true
                        )
                    ]
                case "mb-trash":
                    list = [
                        Self.emailJSON(
                            id: "e-trashed",
                            threadID: "thr-1",
                            mailboxIDs: ["mb-trash": true],
                            subject: "Old Apollo draft",
                            receivedAt: "2026-12-01T11:00:00Z",
                            isRead: true
                        )
                    ]
                default:
                    list = []
                }
                let ids = list.compactMap { $0.objectValue?["id"] }
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/query",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "position": .int(0),
                                    "ids": .array(ids),
                                    "total": .int(ids.count)
                                ],
                                callID: "q0"
                            ),
                            JMAPInvocation(
                                name: "Email/get",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "state": .string("em-state-1"),
                                    "list": .array(list)
                                ],
                                callID: "g0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            case "Email/get":
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/get",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "state": .string("em-state-1"),
                                    "list": .array([
                                        Self.emailJSON(
                                            id: "e-new",
                                            threadID: "thr-1",
                                            mailboxIDs: ["mb-inbox": true],
                                            subject: "Project Apollo Update",
                                            receivedAt: "2026-12-01T12:00:00Z",
                                            includeBody: true
                                        )
                                    ])
                                ],
                                callID: "g0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            default:
                throw JMAPError.invalidResponse
            }
        }

        // Session 1 populates the disk SQLite cache.
        do {
            let store1 = try SQLiteJMAPAccountStore(databaseURL: dbURL)
            let backend1 = JMAPBackend(
                account: account,
                sessionURL: Self.sessionURL,
                tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
                transport: transport1,
                store: store1
            )
            try await backend1.connect()
            let folders = try await backend1.folders()
            let inbox = try #require(folders.first(where: { $0.role == .inbox }))
            let sent = try #require(folders.first(where: { $0.role == .sent }))
            let trash = try #require(folders.first(where: { $0.role == .trash }))

            _ = try await backend1.messages(in: inbox, pageToken: nil)
            _ = try await backend1.messages(in: sent, pageToken: nil)
            _ = try await backend1.messages(in: trash, pageToken: nil)
            _ = try await backend1.body(for: "e-new")
            _ = try await backend1.rawMessageData(for: "e-new")
            await backend1.disconnect()
        }

        // Session 2 opens the same SQLite database cold with a transport that fails on any network request.
        let networkCalls = RequestLog()
        let offlineTransport = MockJMAPHTTPTransport { request in
            await networkCalls.record(url: request.url)
            throw JMAPError.networkFailure
        }
        let store2 = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        let backend2 = JMAPBackend(
            account: account,
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: offlineTransport,
            store: store2
        )

        #expect(backend2.currentMailboxState == "mb-state-1")
        #expect(backend2.currentEmailState == "em-state-1")

        let cachedFolders = try await backend2.folders()
        #expect(cachedFolders.count == 5)
        let inbox = try #require(cachedFolders.first(where: { $0.role == .inbox }))

        // Cold offline messages() + cachedMessageHeaders() + BoundedCachedHeaderProviding.
        let offlinePage = try await backend2.messages(in: inbox, pageToken: nil)
        #expect(offlinePage.headers.map(\.id) == ["e-new", "e-mid", "e-old"])

        let allCached = try await backend2.cachedMessageHeaders(in: inbox, sourceID: sourceID)
        #expect(allCached.map(\.id) == ["e-new", "e-mid", "e-old"])

        let bounded = try #require(backend2.extensionService(BoundedCachedHeaderProviding.self))
        let topTwo = try await bounded.cachedMessageHeaders(in: inbox, sourceID: sourceID, limit: 2, since: nil)
        #expect(topTwo.map(\.id) == ["e-new", "e-mid"])

        let sinceCutoff = try #require(JMAPDateCoding.parse("2026-12-01T00:00:00Z"))
        let recentOnly = try await bounded.cachedMessageHeaders(in: inbox, sourceID: sourceID, limit: 10, since: sinceCutoff)
        #expect(recentOnly.map(\.id) == ["e-new", "e-mid"])

        let singleHeader = await backend2.cachedMessageHeader(messageID: "e-mid", folderID: inbox.id)
        #expect(singleHeader?.subject == "Lunch plans")

        // Cached body, List-Unsubscribe, bulk precedence, and raw RFC 5322 source hydrate offline.
        let cachedBodyProvider = try #require(backend2.extensionService(CachedMessageBodyProviding.self))
        let hydratedBody = try #require(await cachedBodyProvider.cachedBody(for: "e-new", sourceID: sourceID))
        #expect(hydratedBody.plainText == "Plain body for e-new")
        #expect(try await backend2.body(for: "e-new") == hydratedBody)

        let unsubProvider = try #require(backend2.extensionService(CachedListUnsubscribeProviding.self))
        #expect(await unsubProvider.cachedIsBulkPrecedence(for: "e-new", sourceID: sourceID) == true)
        #expect(await unsubProvider.cachedListUnsubscribe(for: "e-new", sourceID: sourceID) != nil)

        #expect(try await backend2.rawMessageData(for: "e-new") == rawBytes)
        #expect(try await backend2.rawSource(for: "e-new").contains("Raw content"))

        // Offline cache-only search hits SQLite.
        let searchHits = try await backend2.search(
            SearchQuery(text: "apollo", isUnread: true, execution: .cacheOnly)
        )
        #expect(searchHits.map(\.id) == ["e-new"])

        // CachedConversationProviding resolves thread members offline and honors includeSpamAndTrash.
        let conversationProvider = try #require(backend2.extensionService(CachedConversationProviding.self))
        let anchorHeader = try #require(allCached.first(where: { $0.id == "e-new" }))
        let anchor = ConversationMember(sourceID: sourceID, header: anchorHeader)

        let withoutTrash = try await conversationProvider.cachedConversation(around: anchor, includeSpamAndTrash: false)
        #expect(withoutTrash.members.map(\.header.id) == ["e-new", "e-reply"])
        #expect(withoutTrash.excludedFolderIDs == ["mb-trash"])

        let withTrash = try await conversationProvider.cachedConversation(around: anchor, includeSpamAndTrash: true)
        #expect(withTrash.members.map(\.header.id) == ["e-trashed", "e-new", "e-reply"])

        let health = await backend2.syncHealth(for: sourceID)
        #expect(health.cacheSizeBytes > rawBytes.count)
        #expect(await networkCalls.urls.isEmpty)
    }

    @Test("delta sync resumes from persisted Mailbox and Email state tokens across backend instances")
    func deltaSyncResumesFromPersistedStateTokensAcrossRelaunch() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let account = Self.makeAccount()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

        // Session 1 performs initial connect + Inbox page load.
        let transport1 = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            let initialEmail = Self.emailJSON(
                id: "e-1",
                mailboxIDs: ["mb-inbox": true],
                subject: "Initial message",
                receivedAt: "2026-12-01T08:00:00Z"
            )
            return try Self.jsonResponse(
                JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/query",
                            arguments: [
                                "accountId": .string("u123"),
                                "position": .int(0),
                                "ids": .array([.string("e-1")]),
                                "total": .int(1)
                            ],
                            callID: "q0"
                        ),
                        JMAPInvocation(
                            name: "Email/get",
                            arguments: [
                                "accountId": .string("u123"),
                                "state": .string("em-state-1"),
                                "list": .array([initialEmail])
                            ],
                            callID: "g0"
                        )
                    ],
                    sessionState: "sess-1"
                )
            )
        }

        do {
            let store1 = try SQLiteJMAPAccountStore(databaseURL: dbURL)
            let backend1 = JMAPBackend(
                account: account,
                sessionURL: Self.sessionURL,
                tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
                transport: transport1,
                store: store1
            )
            try await backend1.connect()
            let inbox = try #require(try await backend1.folders().first(where: { $0.role == .inbox }))
            _ = try await backend1.messages(in: inbox, pageToken: nil)
            await backend1.disconnect()
        }

        // Session 2 cold-starts from disk, connects (no Mailbox/get!), and runs delta sync from persisted tokens.
        let log2 = RequestLog()
        let transport2 = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                await log2.record(url: request.url)
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await log2.record(url: request.url, request: decoded)
            switch decoded.methodCalls.first?.name {
            case "Mailbox/changes":
                #expect(decoded.methodCalls[0].arguments["sinceState"]?.stringValue == "mb-state-1")
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Mailbox/changes",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "oldState": .string("mb-state-1"),
                                    "newState": .string("mb-state-2"),
                                    "hasMoreChanges": .bool(false),
                                    "created": .array([]),
                                    "updated": .array([]),
                                    "destroyed": .array([])
                                ],
                                callID: "mc0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            case "Email/changes":
                #expect(decoded.methodCalls[0].arguments["sinceState"]?.stringValue == "em-state-1")
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/changes",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "oldState": .string("em-state-1"),
                                    "newState": .string("em-state-2"),
                                    "hasMoreChanges": .bool(false),
                                    "created": .array([.string("e-2")]),
                                    "updated": .array([]),
                                    "destroyed": .array([.string("e-1")])
                                ],
                                callID: "ec0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            case "Email/get":
                let added = Self.emailJSON(
                    id: "e-2",
                    mailboxIDs: ["mb-inbox": true],
                    subject: "Delivered while offline",
                    receivedAt: "2026-12-01T09:00:00Z"
                )
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/get",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "state": .string("em-state-2"),
                                    "list": .array([added])
                                ],
                                callID: "g0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            default:
                throw JMAPError.invalidResponse
            }
        }

        do {
            let store2 = try SQLiteJMAPAccountStore(databaseURL: dbURL)
            let backend2 = JMAPBackend(
                account: account,
                sessionURL: Self.sessionURL,
                tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
                transport: transport2,
                store: store2
            )
            try await backend2.connect()
            let inbox = try #require(try await backend2.folders().first(where: { $0.role == .inbox }))
            let priorRevision = try #require(await backend2.cachedMutationRevision(in: inbox))
            try await backend2.refresh(folder: inbox)
            #expect(await backend2.cachedMutationRevision(in: inbox) != priorRevision)

            let methodNames = await log2.requests.flatMap { $0.methodCalls.map(\.name) }
            #expect(!methodNames.contains("Mailbox/get"))
            #expect(!methodNames.contains("Email/query"))
            #expect(methodNames == ["Mailbox/changes", "Email/changes", "Email/get"])

            #expect(backend2.currentMailboxState == "mb-state-2")
            #expect(backend2.currentEmailState == "em-state-2")
            let headers = try await backend2.cachedMessageHeaders(in: inbox, sourceID: sourceID)
            #expect(headers.map(\.id) == ["e-2"])
            await backend2.disconnect()
        }

        // Session 3 confirms the advanced state tokens and delta-synced headers persisted on disk.
        let store3 = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        let backend3 = JMAPBackend(
            account: account,
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: MockJMAPHTTPTransport { _ in throw JMAPError.networkFailure },
            store: store3
        )
        #expect(backend3.currentMailboxState == "mb-state-2")
        #expect(backend3.currentEmailState == "em-state-2")
        let inbox3 = try #require(try await backend3.folders().first(where: { $0.role == .inbox }))
        #expect(try await backend3.cachedMessageHeaders(in: inbox3, sourceID: sourceID).map(\.id) == ["e-2"])
    }

    @Test("local mutations persist transactionally into SQLite and JMAPAccountConnector.remove purges only the removed account")
    func mutationsPersistAndConnectorRemoveIsolatesAccounts() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        let configStore = InMemoryJMAPAccountConfigurationStore()
        let tokenStore = TestJMAPTokenStore()

        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            switch decoded.methodCalls.first?.name {
            case "Mailbox/get":
                return try Self.jsonResponse(Self.bootstrapResponse())
            case "Email/query":
                let email = Self.emailJSON(
                    id: "e-mut",
                    mailboxIDs: ["mb-inbox": true],
                    subject: "Mutate me",
                    receivedAt: "2026-12-01T10:00:00Z",
                    isRead: false,
                    isFlagged: false
                )
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/query",
                                arguments: [
                                    "accountId": .string("u123"),
                                    "position": .int(0),
                                    "ids": .array([.string("e-mut")]),
                                    "total": .int(1)
                                ],
                                callID: "q0"
                            ),
                            JMAPInvocation(
                                name: "Email/get",
                                arguments: ["accountId": .string("u123"), "state": .string("em-1"), "list": .array([email])],
                                callID: "g0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            case "Email/set":
                return try Self.jsonResponse(
                    JMAPResponse(
                        methodResponses: [
                            JMAPInvocation(
                                name: "Email/set",
                                arguments: ["accountId": .string("u123"), "updated": .object(["e-mut": .null])],
                                callID: "es0"
                            )
                        ],
                        sessionState: "sess-1"
                    )
                )
            default:
                throw JMAPError.invalidResponse
            }
        }

        let connector = JMAPAccountConnector(
            configurationStore: configStore,
            tokenStore: tokenStore,
            transport: transport,
            accountStore: store
        )

        let alice = try await connector.provision(
            JMAPAccountSetupRequest(
                emailAddress: "alice@fastmail.com",
                displayName: "Alice",
                sessionURLString: Self.sessionURL.absoluteString,
                bearerToken: "tok-alice"
            )
        )
        let bob = try await connector.provision(
            JMAPAccountSetupRequest(
                emailAddress: "bob@fastmail.com",
                displayName: "Bob",
                sessionURLString: Self.sessionURL.absoluteString,
                bearerToken: "tok-bob"
            )
        )

        let aliceFolders = try await alice.backend.folders()
        let aliceInbox = try #require(aliceFolders.first(where: { $0.role == .inbox }))
        let aliceArchive = try #require(aliceFolders.first(where: { $0.role == .archive }))
        _ = try await alice.backend.messages(in: aliceInbox, pageToken: nil)

        let bobInbox = try #require(try await bob.backend.folders().first(where: { $0.role == .inbox }))
        _ = try await bob.backend.messages(in: bobInbox, pageToken: nil)

        try await alice.backend.setRead(true, for: ["e-mut"])
        try await alice.backend.setFlagged(true, for: ["e-mut"])
        try await alice.backend.move(messageIDs: ["e-mut"], to: aliceArchive)

        // Verify mutations persisted in SQLite.
        #expect(try await store.headers(accountID: alice.account.id, folderID: aliceInbox.id).isEmpty)
        let movedHeader = try #require(try await store.header(
            accountID: alice.account.id,
            folderID: aliceArchive.id,
            messageID: "e-mut"
        ))
        #expect(movedHeader.isRead == true)
        #expect(movedHeader.isFlagged == true)

        // Removing Alice wipes Alice's SQLite cache while keeping Bob's intact.
        try await connector.remove(accountID: alice.account.id)
        #expect(try await store.accountState(accountID: alice.account.id) == nil)
        #expect(try await store.headers(accountID: alice.account.id, folderID: aliceArchive.id).isEmpty)
        #expect(try await store.accountState(accountID: bob.account.id) != nil)
        #expect(try await store.headers(accountID: bob.account.id, folderID: bobInbox.id).map(\.id) == ["e-mut"])
    }

    @Test("in-memory JMAPBackend conforms to BoundedCachedHeaderProviding without a disk store")
    func inMemoryBoundedCachedHeaderProviding() async throws {
        let account = Self.makeAccount()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            let list = [
                Self.emailJSON(id: "e-3", mailboxIDs: ["mb-inbox": true], subject: "Three", receivedAt: "2026-12-02T03:00:00Z"),
                Self.emailJSON(id: "e-2", mailboxIDs: ["mb-inbox": true], subject: "Two", receivedAt: "2026-12-02T02:00:00Z"),
                Self.emailJSON(id: "e-1", mailboxIDs: ["mb-inbox": true], subject: "One", receivedAt: "2026-12-02T01:00:00Z")
            ]
            return try Self.jsonResponse(
                JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/query",
                            arguments: [
                                "accountId": .string("u123"),
                                "position": .int(0),
                                "ids": .array([.string("e-3"), .string("e-2"), .string("e-1")]),
                                "total": .int(3)
                            ],
                            callID: "q0"
                        ),
                        JMAPInvocation(
                            name: "Email/get",
                            arguments: ["accountId": .string("u123"), "state": .string("em-1"), "list": .array(list)],
                            callID: "g0"
                        )
                    ],
                    sessionState: "sess-1"
                )
            )
        }

        let backend = JMAPBackend(
            account: account,
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: transport
        )
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        _ = try await backend.messages(in: inbox, pageToken: nil)

        let bounded = try #require(backend.extensionService(BoundedCachedHeaderProviding.self))
        let cutoff = try #require(JMAPDateCoding.parse("2026-12-02T02:00:00Z"))
        let slice = try await bounded.cachedMessageHeaders(in: inbox, sourceID: sourceID, limit: 1, since: cutoff)
        #expect(slice.map(\.id) == ["e-3"])
    }

    // MARK: - RFC 8621 Server-Side Send-Later (`sendAt` / `maxDelayedSend` / `FUTURERELEASE`)

    @Test("maxDelayedSend + FUTURERELEASE gates ScheduledSendManaging and schedules via HOLDUNTIL without server-set fields")
    func rfc8621ScheduledSendSerializationAndCapabilityGating() async throws {
        let fixedNow = try #require(JMAPDateCoding.parse("2026-12-02T10:00:00Z"))
        let scheduledAt = fixedNow.addingTimeInterval(2 * 3600) // 2026-12-02T12:00:00Z
        let log = RequestLog()

        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(
                    statusCode: 200,
                    body: Self.makeSessionJSON(maxDelayedSend: 86400, includeFutureReleaseExtension: true),
                    finalURL: request.url
                )
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await log.record(url: request.url, request: decoded)
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse(includeScheduledMailbox: true))
            }
            return try Self.jsonResponse(
                JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/set",
                            arguments: [
                                "accountId": .string("u123"),
                                "created": .object(["draft": .object(["id": .string("e-scheduled-1")])])
                            ],
                            callID: "es0"
                        ),
                        JMAPInvocation(
                            name: "EmailSubmission/set",
                            arguments: [
                                "accountId": .string("u123"),
                                "created": .object(["send": .object(["id": .string("sub-scheduled-1")])])
                            ],
                            callID: "sub0"
                        )
                    ],
                    sessionState: "sess-1"
                )
            )
        }

        let backend = JMAPBackend(
            account: Self.makeAccount(),
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: transport,
            now: { fixedNow }
        )

        #expect(backend.supportsDelayedSend == false)
        #expect(backend.extensionService(ScheduledSendManaging.self) == nil)

        try await backend.connect()

        #expect(backend.maxDelayedSendSeconds == 86400)
        #expect(backend.supportsDelayedSend == true)
        let scheduler = try #require(backend.extensionService(ScheduledSendManaging.self))
        #expect(scheduler.pendingScheduledSends().isEmpty)

        let draft = Draft(
            id: UUID().uuidString,
            to: [Correspondent(name: "Alice", email: "alice@example.org")],
            subject: "Scheduled update",
            htmlBody: "<p>Deliver at noon UTC</p>",
            scheduledFor: scheduledAt
        )
        let result = try await backend.send(draft: draft)
        #expect(result.sentMessageID == "e-scheduled-1")
        #expect(result.scheduledFor == scheduledAt)
        #expect(result.warnings.isEmpty)

        let submitRequest = try #require(await log.requests.last)
        let submitCall = try #require(submitRequest.methodCalls.first(where: { $0.name == "EmailSubmission/set" }))
        let sendObj = try #require(submitCall.arguments["create"]?.objectValue?["send"]?.objectValue)
        // RFC 8621 §7: `sendAt` and `undoStatus` are server-set on creation.
        #expect(sendObj["sendAt"] == nil)
        #expect(sendObj["undoStatus"] == nil)

        let mailFrom = try #require(sendObj["envelope"]?.objectValue?["mailFrom"]?.objectValue)
        #expect(mailFrom["parameters"]?.objectValue?["HOLDUNTIL"]?.stringValue == "2026-12-02T12:00:00Z")

        let onSuccessPatch = try #require(submitCall.arguments["onSuccessUpdateEmail"]?.objectValue?["#send"]?.objectValue)
        #expect(onSuccessPatch["keywords/$draft"] == .null)
        #expect(onSuccessPatch["mailboxIds/mb-drafts"] == .null)
        #expect(onSuccessPatch["mailboxIds/mb-scheduled"] == .bool(true))
    }

    @Test("scheduled send validates maxDelayedSend upper bound and unsupported servers without transmitting")
    func scheduledSendBoundsAndUnsupportedServerValidation() async throws {
        let fixedNow = try #require(JMAPDateCoding.parse("2026-12-02T10:00:00Z"))

        // 1. Server with maxDelayedSend = 0 does not advertise ScheduledSendManaging and rejects future scheduledFor.
        let zeroLog = RequestLog()
        let zeroTransport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(maxDelayedSend: 0), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await zeroLog.record(url: request.url, request: decoded)
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            throw JMAPError.invalidResponse
        }
        let unsupportedBackend = JMAPBackend(
            account: Self.makeAccount(),
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: zeroTransport,
            now: { fixedNow }
        )
        try await unsupportedBackend.connect()
        #expect(unsupportedBackend.maxDelayedSendSeconds == 0)
        #expect(unsupportedBackend.supportsDelayedSend == false)
        #expect(unsupportedBackend.extensionService(ScheduledSendManaging.self) == nil)

        let futureDraft = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "alice@example.org")],
            subject: "Too futuristic",
            htmlBody: "<p>Hi</p>",
            scheduledFor: fixedNow.addingTimeInterval(3600)
        )
        do {
            _ = try await unsupportedBackend.send(draft: futureDraft)
            Issue.record("Expected delayedSendUnsupported error")
        } catch let error as MailBackendError {
            if case .backendSpecific(let message) = error {
                #expect(message == JMAPError.delayedSendUnsupported.localizedDescription)
            } else {
                Issue.record("Unexpected MailBackendError: \(error)")
            }
        }
        let zeroMethods = await zeroLog.requests.flatMap { $0.methodCalls.map(\.name) }
        #expect(!zeroMethods.contains("EmailSubmission/set"))

        // 2. Server with maxDelayedSend = 3600 + FUTURERELEASE rejects a 7200-second delay without sending.
        let capLog = RequestLog()
        let capTransport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(
                    statusCode: 200,
                    body: Self.makeSessionJSON(maxDelayedSend: 3600, includeFutureReleaseExtension: true),
                    finalURL: request.url
                )
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await capLog.record(url: request.url, request: decoded)
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            return try Self.jsonResponse(
                JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/set",
                            arguments: [
                                "accountId": .string("u123"),
                                "created": .object(["draft": .object(["id": .string("e-imm")])])
                            ],
                            callID: "es0"
                        ),
                        JMAPInvocation(
                            name: "EmailSubmission/set",
                            arguments: [
                                "accountId": .string("u123"),
                                "created": .object(["send": .object(["id": .string("sub-imm")])])
                            ],
                            callID: "sub0"
                        )
                    ],
                    sessionState: "sess-1"
                )
            )
        }
        let cappedBackend = JMAPBackend(
            account: Self.makeAccount(),
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: capTransport,
            now: { fixedNow }
        )
        try await cappedBackend.connect()
        #expect(cappedBackend.maxDelayedSendSeconds == 3600)

        let overLimitDraft = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "alice@example.org")],
            subject: "Beyond maxDelayedSend",
            htmlBody: "<p>Hi</p>",
            scheduledFor: fixedNow.addingTimeInterval(7200)
        )
        do {
            _ = try await cappedBackend.send(draft: overLimitDraft)
            Issue.record("Expected delayedSendExceedsLimit error")
        } catch let error as MailBackendError {
            if case .backendSpecific(let message) = error {
                #expect(message == JMAPError.delayedSendExceedsLimit(maxSeconds: 3600).localizedDescription)
            } else {
                Issue.record("Unexpected MailBackendError: \(error)")
            }
        }
        let capMethodsBeforeImmediate = await capLog.requests.flatMap { $0.methodCalls.map(\.name) }
        #expect(!capMethodsBeforeImmediate.contains("EmailSubmission/set"))

        // 3. Past/due scheduledFor sends immediately without sendAt/undoStatus.
        let dueDraft = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "alice@example.org")],
            subject: "Already due",
            htmlBody: "<p>Send now</p>",
            scheduledFor: fixedNow.addingTimeInterval(-60)
        )
        let immediateResult = try await cappedBackend.send(draft: dueDraft)
        #expect(immediateResult.sentMessageID == "e-imm")
        #expect(immediateResult.scheduledFor == nil)
        let lastSubmit = try #require(await capLog.requests.last?.methodCalls.first(where: { $0.name == "EmailSubmission/set" }))
        let sendObj = try #require(lastSubmit.arguments["create"]?.objectValue?["send"]?.objectValue)
        #expect(sendObj["sendAt"] == nil)
        #expect(sendObj["undoStatus"] == nil)

        // 4. Server with maxDelayedSend > 0 WITHOUT FUTURERELEASE does not advertise ScheduledSendManaging
        //    and rejects future-dated drafts without transmitting (avoiding immediate unintended delivery).
        let noExtLog = RequestLog()
        let noExtTransport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(
                    statusCode: 200,
                    body: Self.makeSessionJSON(maxDelayedSend: 3600, includeFutureReleaseExtension: false),
                    finalURL: request.url
                )
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            await noExtLog.record(url: request.url, request: decoded)
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            throw JMAPError.invalidResponse
        }
        let noFutureReleaseBackend = JMAPBackend(
            account: Self.makeAccount(),
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: noExtTransport,
            now: { fixedNow }
        )
        try await noFutureReleaseBackend.connect()
        #expect(noFutureReleaseBackend.maxDelayedSendSeconds == 3600)
        #expect(noFutureReleaseBackend.supportsDelayedSend == false)
        #expect(noFutureReleaseBackend.extensionService(ScheduledSendManaging.self) == nil)

        let validFutureDraft = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "alice@example.org")],
            subject: "Requires FUTURERELEASE",
            htmlBody: "<p>Send in 30 minutes</p>",
            scheduledFor: fixedNow.addingTimeInterval(1800)
        )
        do {
            _ = try await noFutureReleaseBackend.send(draft: validFutureDraft)
            Issue.record("Expected delayedSendUnsupported when FUTURERELEASE is absent")
        } catch let error as MailBackendError {
            if case .backendSpecific(let message) = error {
                #expect(message == JMAPError.delayedSendUnsupported.localizedDescription)
            } else {
                Issue.record("Unexpected MailBackendError: \(error)")
            }
        }
        let noExtMethods = await noExtLog.requests.flatMap { $0.methodCalls.map(\.name) }
        #expect(!noExtMethods.contains("EmailSubmission/set"))
    }

    @Test("refreshing page 0 of a multi-page folder preserves boundary ties and divergent sentAt rows on later pages")
    func multiPageRefreshPreservesBoundaryTiesAndDivergentSentAt() async throws {
        let store = try SQLiteJMAPAccountStore.inMemory()
        let account = Self.makeAccount()
        let inbox = Folder(id: "mb-inbox", name: "Inbox", role: .inbox)

        let tBoundary = try #require(JMAPDateCoding.parse("2026-12-01T10:00:00Z"))
        let tNewer = try #require(JMAPDateCoding.parse("2026-12-01T12:00:00Z"))
        let tOlder = try #require(JMAPDateCoding.parse("2026-12-01T09:00:00Z"))

        // Pre-populate SQLite cache with:
        // - `e-stale`: strictly newer receivedAt (12:00) -> absent from refreshed page 0 -> MUST be pruned.
        // - `e-tie`: exact same receivedAt as page 0 boundary (10:00) -> belongs to page 1 -> MUST be preserved.
        // - `e-skewed`: older receivedAt (09:00) on page 1, but sentAt/header.date is 14:00 (newer!) -> MUST be preserved.
        let staleHeader = MessageHeader(
            id: "e-stale",
            threadID: "thr-stale",
            folderID: inbox.id,
            from: Correspondent(email: "a@example.org"),
            subject: "Deleted from page 0",
            snippet: "",
            date: tNewer,
            isRead: true
        )
        let tieHeader = MessageHeader(
            id: "e-tie",
            threadID: "thr-tie",
            folderID: inbox.id,
            from: Correspondent(email: "b@example.org"),
            subject: "Boundary tie on page 1",
            snippet: "",
            date: tBoundary,
            isRead: true
        )
        let skewedHeader = try MessageHeader(
            id: "e-skewed",
            threadID: "thr-skewed",
            folderID: inbox.id,
            from: Correspondent(email: "c@example.org"),
            subject: "Future sentAt on page 1",
            snippet: "",
            date: #require(JMAPDateCoding.parse("2026-12-01T14:00:00Z")),
            isRead: true
        )
        try await store.upsertHeaders(
            [staleHeader, tieHeader, skewedHeader],
            blobIDsByMessageID: [:],
            serverReceivedAtByMessageID: [
                "e-stale": tNewer,
                "e-tie": tBoundary,
                "e-skewed": tOlder
            ],
            accountID: account.id
        )

        // Server returns page 0 with 2 items (`e-keep-top` at 13:00, `e-keep-boundary` at 10:00) and `total: 60` (`nextToken !=
        // nil`).
        let transport = MockJMAPHTTPTransport { request in
            if request.url == Self.sessionURL {
                return JMAPHTTPResponse(statusCode: 200, body: Self.makeSessionJSON(), finalURL: request.url)
            }
            let decoded = try JSONDecoder().decode(JMAPRequest.self, from: request.body ?? Data())
            if decoded.methodCalls.first?.name == "Mailbox/get" {
                return try Self.jsonResponse(Self.bootstrapResponse())
            }
            let list = [
                Self.emailJSON(
                    id: "e-keep-top",
                    mailboxIDs: ["mb-inbox": true],
                    subject: "Top of page 0",
                    receivedAt: "2026-12-01T13:00:00Z"
                ),
                Self.emailJSON(
                    id: "e-keep-boundary",
                    mailboxIDs: ["mb-inbox": true],
                    subject: "Bottom of page 0",
                    receivedAt: "2026-12-01T10:00:00Z"
                )
            ]
            return try Self.jsonResponse(
                JMAPResponse(
                    methodResponses: [
                        JMAPInvocation(
                            name: "Email/query",
                            arguments: [
                                "accountId": .string("u123"),
                                "position": .int(0),
                                "ids": .array([.string("e-keep-top"), .string("e-keep-boundary")]),
                                "total": .int(60)
                            ],
                            callID: "q0"
                        ),
                        JMAPInvocation(
                            name: "Email/get",
                            arguments: ["accountId": .string("u123"), "state": .string("em-2"), "list": .array(list)],
                            callID: "g0"
                        )
                    ],
                    sessionState: "sess-1"
                )
            )
        }

        let backend = JMAPBackend(
            account: account,
            sessionURL: Self.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "tok-1"),
            transport: transport,
            store: store
        )
        try await backend.connect()
        let (_, nextToken) = try await backend.messages(in: inbox, pageToken: nil)
        #expect(nextToken != nil)

        let cachedIDs = try await Set(store.headers(accountID: account.id, folderID: inbox.id).map(\.id))
        #expect(cachedIDs.contains("e-keep-top"))
        #expect(cachedIDs.contains("e-keep-boundary"))
        #expect(!cachedIDs.contains("e-stale"))
        #expect(cachedIDs.contains("e-tie"))
        #expect(cachedIDs.contains("e-skewed"))
    }
}
