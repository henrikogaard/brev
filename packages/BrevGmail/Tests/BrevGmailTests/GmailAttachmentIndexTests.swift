/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions of the LICENSE file.
 */

import BrevBackend
@testable import BrevGmail
import Foundation
import Testing

/// `.localAttachmentIndex` (ADR-0078 §8) is advertised only when a local
/// search index is wired; every indexing control in the UI gates on it.
@Suite("Gmail attachment index capability")
struct GmailAttachmentIndexTests {
    private static let account = BrevAccount(
        id: "gmail:person@example.org",
        displayName: "Person",
        emailAddress: "person@example.org"
    )

    @Test("capability is present with a local index, absent without")
    func capabilityGating() {
        let withIndex = GmailAPIBackend(
            account: Self.account,
            transport: ThrowingTransport(),
            store: InMemoryGmailAccountStore(),
            localSearchIndex: StubLocalSearchIndex()
        )
        #expect(withIndex.extendedCapabilities.contains(.localAttachmentIndex))

        let without = GmailAPIBackend(
            account: Self.account,
            transport: ThrowingTransport(),
            store: InMemoryGmailAccountStore()
        )
        #expect(!without.extendedCapabilities.contains(.localAttachmentIndex))
    }

    @Test("Gmail attachment read APIs enforce current indexing consent immediately")
    func attachmentReadAPIsRespectConsentImmediately() async throws {
        let suiteName = "brev.tests.gmail-att-consent.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let index = StubLocalSearchIndex()
        try await index.indexAttachmentText(
            accountID: Self.account.id,
            messageID: "msg-att-1",
            folderID: "INBOX",
            attachmentID: "att-1",
            name: "agreement.pdf",
            text: "Annual fee renewal schedule."
        )

        // Without consent wired, attachment text reads fail closed.
        let unwired = GmailAPIBackend(
            account: Self.account,
            transport: ThrowingTransport(),
            store: InMemoryGmailAccountStore(),
            localSearchIndex: index
        )
        let unwiredTexts = await unwired.indexedAttachmentTexts(for: "msg-att-1")
        let unwiredSearch = await unwired.searchIndexedAttachments(
            query: "renewal",
            excludedFolderIDs: [],
            limit: 5
        )
        let unwiredMatchedNames = await unwired.matchedAttachmentNames(
            matching: SearchQuery(text: "renewal"),
            account: Self.account,
            messageIDs: ["msg-att-1"]
        )
        #expect(unwiredTexts.isEmpty)
        #expect(unwiredSearch.isEmpty)
        #expect(unwiredMatchedNames.isEmpty)

        // With consent wired, reads and filename matches follow effective consent synchronously even while rows remain in
        // storage.
        let consent = AttachmentIndexConsentStore(defaults: defaults, notificationCenter: NotificationCenter())
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: ThrowingTransport(),
            store: InMemoryGmailAccountStore(),
            localSearchIndex: index,
            attachmentIndexConsent: consent
        )
        let disabledTexts = await backend.indexedAttachmentTexts(for: "msg-att-1")
        let disabledNames = await backend.matchedAttachmentNames(
            matching: SearchQuery(text: "renewal"),
            account: Self.account,
            messageIDs: ["msg-att-1"]
        )
        #expect(disabledTexts.isEmpty)
        #expect(disabledNames.isEmpty)

        consent.setEnabled(true, accountID: Self.account.id)
        let enabledTexts = await backend.indexedAttachmentTexts(for: "msg-att-1")
        let enabledSearch = await backend.searchIndexedAttachments(
            query: "renewal",
            excludedFolderIDs: [],
            limit: 5
        )
        let enabledNames = await backend.matchedAttachmentNames(
            matching: SearchQuery(text: "renewal"),
            account: Self.account,
            messageIDs: ["msg-att-1"]
        )
        #expect(enabledTexts.map(\.filename) == ["agreement.pdf"])
        #expect(enabledSearch.map(\.filename) == ["agreement.pdf"])
        #expect(enabledNames["msg-att-1"] == "agreement.pdf")

        consent.setEnabled(false, accountID: Self.account.id)
        let revokedTexts = await backend.indexedAttachmentTexts(for: "msg-att-1")
        let revokedSearch = await backend.searchIndexedAttachments(
            query: "renewal",
            excludedFolderIDs: [],
            limit: 5
        )
        let revokedNames = await backend.matchedAttachmentNames(
            matching: SearchQuery(text: "renewal"),
            account: Self.account,
            messageIDs: ["msg-att-1"]
        )
        #expect(revokedTexts.isEmpty)
        #expect(revokedSearch.isEmpty)
        #expect(revokedNames.isEmpty)
    }

    @Test("offline cached search matches cached bodies and indexed attachments while respecting label and metadata filters")
    func offlineCachedSearchMatchesBodiesAndIndexedAttachments() async throws {
        let store = InMemoryGmailAccountStore()
        let index = StubLocalSearchIndex()
        let labels = [
            GmailLabel(id: "INBOX", name: "INBOX", type: "system"),
            GmailLabel(id: "TRASH", name: "TRASH", type: "system"),
            GmailLabel(id: "SPAM", name: "SPAM", type: "system"),
            GmailLabel(id: "Label_Work", name: "Work", type: "user")
        ]

        let bodyMessage = GmailMessage(
            id: "msg-body",
            threadID: "t-body",
            labelIDs: ["INBOX"],
            snippet: "Generic preview",
            internalDate: "1750000000000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                filename: nil,
                headers: [
                    GmailMessageHeader(name: "From", value: "Alice <alice@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Status update")
                ],
                body: GmailMessageBody(
                    size: 40,
                    data: Data("Hidden body-only token: aurora-borealis-77".utf8)
                        .base64EncodedString()
                        .replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "=", with: ""),
                    attachmentID: nil
                ),
                parts: []
            )
        )
        let attachmentMessage = GmailMessage(
            id: "msg-att",
            threadID: "t-att",
            labelIDs: ["INBOX", "Label_Work"],
            snippet: "See attached",
            internalDate: "1750000001000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                filename: nil,
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Contract")
                ],
                body: nil,
                parts: []
            )
        )
        let trashedDualLabelMessage = GmailMessage(
            id: "msg-trash-work",
            threadID: "t-trash",
            labelIDs: ["Label_Work", "TRASH"],
            snippet: "Old draft",
            internalDate: "1750000002000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                filename: nil,
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Deleted contract")
                ],
                body: nil,
                parts: []
            )
        )

        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(
                accountID: Self.account.id,
                emailAddress: Self.account.emailAddress,
                historyID: "1"
            ),
            labels: labels,
            messages: [bodyMessage, attachmentMessage, trashedDualLabelMessage]
        ))
        try await index.indexAttachmentText(
            accountID: Self.account.id,
            messageID: "msg-att",
            folderID: "INBOX",
            attachmentID: "att-1",
            name: "spec.pdf",
            text: "Confidential solstice-clause-88 inside PDF"
        )
        try await index.indexAttachmentText(
            accountID: Self.account.id,
            messageID: "msg-trash-work",
            folderID: "Label_Work",
            attachmentID: "att-trash",
            name: "old.pdf",
            text: "Confidential solstice-clause-88 inside trashed PDF"
        )

        let suite = "GmailOfflineAttachmentConsent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = AttachmentIndexConsentStore(defaults: defaults, notificationCenter: NotificationCenter())
        consent.setEnabled(true, accountID: Self.account.id)

        let transport = OfflineSearchTransport(labels: labels)
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: store,
            localSearchIndex: index,
            attachmentIndexConsent: consent
        )
        try await backend.connect()

        // Body-only offline hit.
        let bodyHits: [MessageHeader] = try await backend.search(SearchQuery(text: "aurora-borealis-77"))
        #expect(bodyHits.map(\.id) == ["msg-body"])

        // Metadata filter still excludes body hit when sender doesn't match.
        let wrongSender: [MessageHeader] = try await backend.search(SearchQuery(
            text: "aurora-borealis-77",
            from: "bob@example.org"
        ))
        #expect(wrongSender.isEmpty)

        // Indexed-attachment-only offline hit respects ALL_MAIL Trash exclusion.
        let attHitsAllMail: [MessageHeader] = try await backend.search(SearchQuery(
            text: "solstice-clause-88",
            folderID: "ALL_MAIL"
        ))
        #expect(attHitsAllMail.map(\.id) == ["msg-att"])

        // A message in Trash is listed only there, and its header says so and still names its label.
        let source = try await backend.sourceID(for: backend.currentMailbox())
        let workHeaders = try await backend.cachedMessageHeaders(
            in: Folder(id: "Label_Work", name: "Work", role: .custom), sourceID: source
        )
        #expect(!workHeaders.contains { $0.id == "msg-trash-work" })
        let trashHeaders = try await backend.cachedMessageHeaders(
            in: Folder(id: "TRASH", name: "Trash", role: .trash), sourceID: source
        )
        let dualLabeled = try #require(trashHeaders.first { $0.id == "msg-trash-work" })
        #expect(dualLabeled.labels.contains("Work"))
        #expect(dualLabeled.labels.contains { $0.caseInsensitiveCompare("\\Trash") == .orderedSame })
    }

    @Test("online search merges deduplicated local attachment FTS hits while respecting folder and metadata filters")
    func onlineSearchMergesLocalAttachmentHits() async throws {
        let store = InMemoryGmailAccountStore()
        let index = StubLocalSearchIndex()
        let labels = [
            GmailLabel(id: "INBOX", name: "INBOX", type: "system"),
            GmailLabel(id: "TRASH", name: "TRASH", type: "system"),
            GmailLabel(id: "Label_Work", name: "Work", type: "user")
        ]

        let onlineMessage = GmailMessage(
            id: "msg-online",
            threadID: "t-online",
            labelIDs: ["INBOX"],
            snippet: "Server hit for solstice-clause-88",
            internalDate: "1750000003000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "From", value: "Alice <alice@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Online match")
                ]
            )
        )
        let localOnlyAttachmentMessage = GmailMessage(
            id: "msg-local-att",
            threadID: "t-local",
            labelIDs: ["INBOX", "Label_Work"],
            snippet: "See attached",
            internalDate: "1750000002000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Scanned contract")
                ]
            )
        )
        let quotedPhraseAdjacentMessage = GmailMessage(
            id: "msg-quoted-adjacent",
            threadID: "t-q-adj",
            labelIDs: ["INBOX"],
            snippet: "Quarterly numbers",
            internalDate: "1750000001500",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Quarterly pack")
                ]
            )
        )
        let quotedPhraseSplitMessage = GmailMessage(
            id: "msg-quoted-split",
            threadID: "t-q-split",
            labelIDs: ["INBOX"],
            snippet: "Quarterly draft",
            internalDate: "1750000001400",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Draft pack")
                ]
            )
        )
        let trashedAttachmentMessage = GmailMessage(
            id: "msg-trashed-att",
            threadID: "t-trash",
            labelIDs: ["Label_Work", "TRASH"],
            snippet: "Deleted",
            internalDate: "1750000001000",
            payload: GmailMessagePart(
                partID: "",
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "From", value: "Bob <bob@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Old scanned contract")
                ]
            )
        )

        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(
                accountID: Self.account.id,
                emailAddress: Self.account.emailAddress,
                historyID: "1"
            ),
            labels: labels,
            messages: [
                onlineMessage,
                localOnlyAttachmentMessage,
                quotedPhraseAdjacentMessage,
                quotedPhraseSplitMessage,
                trashedAttachmentMessage
            ]
        ))

        for (id, folder, text) in [
            ("msg-online", "INBOX", "solstice-clause-88"),
            ("msg-local-att", "INBOX", "solstice-clause-88"),
            ("msg-trashed-att", "Label_Work", "solstice-clause-88 memo in:anywhere examples"),
            ("msg-quoted-adjacent", "INBOX", "Budgeting Q4 (final) budget"),
            ("msg-quoted-split", "INBOX", "Approved Q4 report final; 15 desktop and laptop repairs")
        ] {
            try await index.indexAttachmentText(
                accountID: Self.account.id,
                messageID: id,
                folderID: folder,
                attachmentID: "att-\(id)",
                name: "contract.pdf",
                text: text
            )
        }

        let suite = "GmailOnlineAttachmentConsent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = AttachmentIndexConsentStore(defaults: defaults, notificationCenter: NotificationCenter())
        consent.setEnabled(true, accountID: Self.account.id)

        let transport = OnlineSearchTransport(
            labels: labels,
            messagesByID: ["msg-online": onlineMessage]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: store,
            localSearchIndex: index,
            attachmentIndexConsent: consent
        )
        try await backend.connect()

        // Online search returns msg-online from server + deduplicated msg-local-att from FTS,
        // while excluding msg-trashed-att (TRASH excluded by default online searchScope).
        let merged: [MessageHeader] = try await backend.search(SearchQuery(text: "solstice-clause-88"))
        #expect(merged.map(\.id) == ["msg-online", "msg-local-att"])

        // Custom-label online search also excludes messages carrying TRASH alongside that label.
        let workLabelHits: [MessageHeader] = try await backend.search(SearchQuery(
            text: "solstice-clause-88",
            folderID: "Label_Work"
        ))
        #expect(workLabelHits.map(\.id) == ["msg-online", "msg-local-att"])

        // Quoted phrase containing parentheses merges the adjacent hit and excludes non-adjacent `Q4 report final`.
        await index.resetRecordedQueries()
        let quotedHits: [MessageHeader] = try await backend.search(SearchQuery(text: #""Q4 (final)""#))
        #expect(quotedHits.map(\.id) == ["msg-online", "msg-quoted-adjacent"])
        #expect(await index.recordedQueryTexts().contains(#""Q4 (final)""#))

        // Quoted `in:anywhere` is literal phrase text, NOT a Gmail Spam/Trash scope operator;
        // it must send `includeSpamTrash == false` to Gmail and exclude trashed local attachment hits.
        await index.resetRecordedQueries()
        await transport.resetRecordedRequests()
        let quotedAnywhereHits: [MessageHeader] = try await backend.search(
            SearchQuery(text: #""memo in:anywhere examples""#)
        )
        #expect(quotedAnywhereHits.map(\.id) == ["msg-online"])
        #expect(await transport.recordedIncludeSpamTrashFlags() == [false])

        // Escaped quotes inside quoted subject filter (`subject:"15\" laptop" in:trash`) must not
        // corrupt quote tracking or suppress `includeSpamTrash == true` (both with folderID and inline).
        await transport.resetRecordedRequests()
        _ = try await backend.search(SearchQuery(
            text: "",
            folderID: "TRASH",
            subject: #"15" laptop"#
        ))
        #expect(await transport.recordedIncludeSpamTrashFlags() == [true])

        await transport.resetRecordedRequests()
        _ = try await backend.search(SearchQuery(
            text: #"subject:"15\" laptop" in:trash"#
        ))
        #expect(await transport.recordedIncludeSpamTrashFlags() == [true])

        // Escaped quote inside a quoted phrase keeps `in:anywhere` inside quotes (`includeSpamTrash == false`).
        await transport.resetRecordedRequests()
        await index.resetRecordedQueries()
        let escapedQuotedAnywhere: [MessageHeader] = try await backend.search(SearchQuery(
            text: #""memo \" in:anywhere examples""#
        ))
        #expect(escapedQuotedAnywhere.map(\.id) == ["msg-online"])
        #expect(await transport.recordedIncludeSpamTrashFlags() == [false])
        #expect(await index.recordedQueryTexts().isEmpty)

        // Backslash-escaped quote phrase (`"15\" laptop"`) skips local FTS merge in both Auto and cacheOnly
        // so it cannot split into non-adjacent matches (`15 desktop and laptop repairs`).
        await index.resetRecordedQueries()
        let escapedAutoHits: [MessageHeader] = try await backend.search(SearchQuery(
            text: #""15\" laptop""#
        ))
        #expect(escapedAutoHits.map(\.id) == ["msg-online"])
        #expect(await index.recordedQueryTexts().isEmpty)

        await index.resetRecordedQueries()
        let escapedCachedHits: [MessageHeader] = try await backend.search(SearchQuery(
            text: #""15\" laptop""#,
            execution: .cacheOnly
        ))
        #expect(escapedCachedHits.isEmpty)
        #expect(await index.recordedQueryTexts().isEmpty)

        // Negation, exact-word `+word`, inline operators, unquoted grouping, and unbalanced quotes
        // must NOT invoke local FTS merge (and `+budget "Q4 (final)"` must not match `Budgeting Q4 (final)`).
        for blockedText in [
            "solstice-clause-88 -draft",
            #"+budget "Q4 (final)""#,
            "solstice-clause-88 from:alice@example.org",
            "(solstice-clause-88 OR other)",
            #""Q4 (final)"#
        ] {
            await index.resetRecordedQueries()
            let hits: [MessageHeader] = try await backend.search(SearchQuery(text: blockedText))
            #expect(hits.map(\.id) == ["msg-online"])
            #expect(await index.recordedQueryTexts().isEmpty)
        }

        // Cache-only search also skips local attachment FTS for `+budget "Q4 (final)"`.
        await index.resetRecordedQueries()
        let cachedPlusHits: [MessageHeader] = try await backend.search(SearchQuery(
            text: #"+budget "Q4 (final)""#,
            execution: .cacheOnly
        ))
        #expect(cachedPlusHits.isEmpty)
        #expect(await index.recordedQueryTexts().isEmpty)

        // Metadata filter excludes local attachment hit when sender does not match.
        let aliceOnly: [MessageHeader] = try await backend.search(SearchQuery(
            text: "solstice-clause-88",
            from: "alice@example.org"
        ))
        #expect(aliceOnly.map(\.id) == ["msg-online"])

        // Server-only execution does not merge local FTS hits.
        let serverOnly: [MessageHeader] = try await backend.search(SearchQuery(
            text: "solstice-clause-88",
            execution: .serverOnly
        ))
        #expect(serverOnly.map(\.id) == ["msg-online"])
    }
}

/// Transport returning a fixed online search page so `GmailAPIBackend.performSearch`
/// can be verified when merging local attachment FTS hits alongside server results.
private actor OnlineSearchTransport: GmailAPITransporting {
    private let labels: [GmailLabel]
    private let messagesByID: [String: GmailMessage]
    private var includeSpamTrashFlags: [Bool] = []

    init(labels: [GmailLabel], messagesByID: [String: GmailMessage]) {
        self.labels = labels
        self.messagesByID = messagesByID
    }

    func recordedIncludeSpamTrashFlags() -> [Bool] { includeSpamTrashFlags }
    func resetRecordedRequests() { includeSpamTrashFlags.removeAll() }

    func profile() async throws -> GmailProfile {
        GmailProfile(
            emailAddress: "person@example.org",
            messagesTotal: messagesByID.count,
            threadsTotal: messagesByID.count,
            historyID: "1"
        )
    }

    func listLabels() async throws -> [GmailLabel] { labels }

    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage {
        try await listMessages(
            labelID: labelID,
            query: query,
            pageToken: pageToken,
            maxResults: maxResults,
            includeSpamTrash: false
        )
    }

    func listMessages(
        labelID _: String?,
        query _: String?,
        pageToken _: String?,
        maxResults _: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage {
        includeSpamTrashFlags.append(includeSpamTrash)
        let refs = messagesByID.keys.sorted().map { GmailMessageReference(id: $0, threadID: messagesByID[$0]?.threadID) }
        return GmailMessagePage(messages: refs, nextPageToken: nil, resultSizeEstimate: refs.count)
    }

    func getMessage(messageID: String, format _: GmailMessageFormat) async throws -> GmailMessage {
        guard let message = messagesByID[messageID] else { throw GmailAPIError.invalidRequest }
        return message
    }

    func getThread(threadID _: String, metadataHeaders _: [String]) async throws -> GmailThread {
        throw GmailAPIError.invalidRequest
    }

    func getAttachment(messageID _: String, attachmentID _: String) async throws -> GmailAttachment {
        throw GmailAPIError.invalidRequest
    }

    func createDraft(rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func updateDraft(id _: String, rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func deleteDraft(id _: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id _: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME _: String, threadID _: String?) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func listSendAs() async throws -> [GmailSendAs] { [] }
}

/// Transport that allows `connect()` (profile/labels) and fails `listMessages` with an
/// offline URL error so `GmailAPIBackend.search` exercises its local `cachedSearch` fallback.
private actor OfflineSearchTransport: GmailAPITransporting {
    private let labels: [GmailLabel]
    init(labels: [GmailLabel]) { self.labels = labels }
    func profile() async throws -> GmailProfile {
        GmailProfile(emailAddress: "person@example.org", messagesTotal: 3, threadsTotal: 3, historyID: "1")
    }

    func listLabels() async throws -> [GmailLabel] { labels }
    func listMessages(
        labelID _: String?,
        query _: String?,
        pageToken _: String?,
        maxResults _: Int
    ) async throws -> GmailMessagePage {
        throw URLError(.notConnectedToInternet)
    }

    func getMessage(messageID _: String, format _: GmailMessageFormat) async throws -> GmailMessage {
        throw URLError(.notConnectedToInternet)
    }

    func getThread(threadID _: String, metadataHeaders _: [String]) async throws -> GmailThread {
        throw URLError(.notConnectedToInternet)
    }

    func getAttachment(messageID _: String, attachmentID _: String) async throws -> GmailAttachment {
        throw URLError(.notConnectedToInternet)
    }

    func createDraft(rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
        throw URLError(.notConnectedToInternet)
    }

    func updateDraft(id _: String, rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
        throw URLError(.notConnectedToInternet)
    }

    func deleteDraft(id _: String) async throws { throw URLError(.notConnectedToInternet) }
    func sendDraft(id _: String) async throws -> GmailMessage { throw URLError(.notConnectedToInternet) }
    func sendMessage(rawMIME _: String, threadID _: String?) async throws -> GmailMessage {
        throw URLError(.notConnectedToInternet)
    }

    func listSendAs() async throws -> [GmailSendAs] { [] }
}

/// Transport that never performs network I/O in these tests.
private actor ThrowingTransport: GmailAPITransporting {
    func profile() async throws -> GmailProfile { throw GmailAPIError.invalidRequest }
    func listLabels() async throws -> [GmailLabel] { throw GmailAPIError.invalidRequest }
    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage { throw GmailAPIError.invalidRequest }
    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func getThread(threadID: String, metadataHeaders: [String]) async throws -> GmailThread {
        throw GmailAPIError.invalidRequest
    }

    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        throw GmailAPIError.invalidRequest
    }

    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }
}

/// Minimal local-index stub supporting attachment FTS storage, quoted-phrase
/// adjacency, token-wise fallback matching, and call recording so tests prove
/// operator/negation guards block local attachment lookup.
actor StubLocalSearchIndex: MailLocalSearchIndex {
    private var attachments: [String: [(folderID: String, attachmentID: String, name: String, text: String)]] = [:]
    private var queryHistory: [String] = []

    func recordedQueryTexts() -> [String] { queryHistory }
    func resetRecordedQueries() { queryHistory.removeAll() }

    func cachedHeaders(
        for folder: Folder, account: BrevAccount, pageToken: String?
    ) async -> (headers: [MessageHeader], nextPageToken: String?)? { nil }
    func cachedRawMessage(for messageID: MessageHeader.ID, account: BrevAccount) async -> Data? { nil }
    func storeRawMessage(_ data: Data, for messageID: MessageHeader.ID, account: BrevAccount) async {}
    func search(_ query: SearchQuery, account: BrevAccount, limit: Int) async -> [MessageHeader] { [] }
    func storeHeaders(_ newHeaders: [MessageHeader], account: BrevAccount) async {}
    func deleteMessages(_ messageIDs: [MessageHeader.ID], account: BrevAccount) async {}
    func deleteRawMessages(_ messageIDs: [MessageHeader.ID], account: BrevAccount) async {}
    func deleteRawMessages(inFolder folderID: Folder.ID, account: BrevAccount) async {}
    func deleteRawMessages(
        inFolder folderID: Folder.ID,
        except exceptMessageIDs: Set<MessageHeader.ID>,
        account: BrevAccount
    ) async {}
    func clearFolder(folderID: Folder.ID, account: BrevAccount) async {}
    func clearAccount(_ account: BrevAccount) async {}
    func metrics(for account: BrevAccount) async -> LocalSearchIndexMetrics? { nil }

    func indexAttachmentText(
        accountID _: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws {
        attachments[messageID, default: []].append((folderID, attachmentID, name, text))
    }

    func indexedAttachmentIDs(accountID _: String) async -> [MessageHeader.ID: Set<String>] {
        attachments.mapValues { Set($0.map(\.attachmentID)) }
    }

    func indexedAttachmentMessageIDs(accountID _: String) async -> Set<MessageHeader.ID> {
        Set(attachments.keys)
    }

    func removeAttachmentText(accountID _: String, messageIDs: [MessageHeader.ID]) async throws {
        for messageID in messageIDs {
            attachments.removeValue(forKey: messageID)
        }
    }

    func indexedAttachmentTexts(
        accountID _: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText] {
        (attachments[messageID] ?? []).map { entry in
            LocalIndexedAttachmentText(
                messageID: messageID,
                folderID: entry.folderID,
                attachmentID: entry.attachmentID,
                filename: entry.name,
                text: entry.text
            )
        }
    }

    func searchIndexedAttachments(
        accountID _: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        let needle = query.lowercased()
        var matches: [LocalIndexedAttachmentText] = []
        for (messageID, entries) in attachments {
            for entry in entries {
                guard !excludedFolderIDs.contains(entry.folderID) else { continue }
                if entry.name.lowercased().contains(needle) || entry.text.lowercased().contains(needle) {
                    matches.append(LocalIndexedAttachmentText(
                        messageID: messageID,
                        folderID: entry.folderID,
                        attachmentID: entry.attachmentID,
                        filename: entry.name,
                        text: entry.text
                    ))
                }
            }
        }
        return Array(matches.prefix(limit))
    }

    func matchingAttachmentMessageIDs(
        for query: SearchQuery,
        account _: BrevAccount
    ) async -> Set<MessageHeader.ID> {
        queryHistory.append(query.text)
        let trimmed = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var hits = Set<MessageHeader.ID>()
        for (messageID, entries) in attachments {
            if entries.contains(where: { Self.matches(text: $0.text, queryText: trimmed) }) {
                hits.insert(messageID)
            }
        }
        return hits
    }

    func matchedAttachmentNames(
        matching query: SearchQuery,
        account _: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] {
        let trimmed = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [MessageHeader.ID: String] = [:]
        for messageID in messageIDs {
            if let match = (attachments[messageID] ?? []).first(where: { Self.matches(text: $0.text, queryText: trimmed) }) {
                result[messageID] = match.name
            }
        }
        return result
    }

    private static func matches(text: String, queryText: String) -> Bool {
        let haystackTokens = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        if queryText.hasPrefix("\""), queryText.hasSuffix("\""), queryText.count >= 2 {
            let inner = String(queryText.dropFirst().dropLast())
            let phraseTokens = inner
                .lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
            guard !phraseTokens.isEmpty, phraseTokens.count <= haystackTokens.count else { return false }
            for start in 0 ... (haystackTokens.count - phraseTokens.count) {
                if Array(haystackTokens[start ..< (start + phraseTokens.count)]) == phraseTokens {
                    return true
                }
            }
            return false
        }
        // Intentionally permissive token-wise match: if an unguarded negation or
        // operator query reached this stub, any positive token would falsely match.
        let lowered = text.lowercased()
        let positiveTokens = queryText
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "(){}\"")) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains(":") && $0 != "OR" && $0 != "AND" && $0 != "NOT" }
        guard !positiveTokens.isEmpty else { return false }
        return positiveTokens.contains { lowered.contains($0.lowercased()) }
    }
}
