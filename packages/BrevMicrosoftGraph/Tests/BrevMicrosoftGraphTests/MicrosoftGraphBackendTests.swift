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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

private actor MockGraphClient: MicrosoftGraphClientProtocol {
    var shouldFailNetwork = false
    var shouldFailConnectWithForbidden = false
    var profilesByScope: [String: MicrosoftGraphUserProfile] = [
        "me": MicrosoftGraphUserProfile(id: "me-1", displayName: "Henrik", mail: "henrik@contoso.com"),
        "shared:support@contoso.com": MicrosoftGraphUserProfile(
            id: "shared-1",
            displayName: "Support Desk",
            mail: "support@contoso.com"
        )
    ]
    var foldersByScope: [String: [MicrosoftGraphMailFolder]] = [
        "me": [
            MicrosoftGraphMailFolder(
                id: "inbox",
                displayName: "Inbox",
                unreadItemCount: 1,
                totalItemCount: 2,
                wellKnownName: "inbox"
            ),
            MicrosoftGraphMailFolder(
                id: "sent",
                displayName: "Sent Items",
                unreadItemCount: 0,
                totalItemCount: 1,
                wellKnownName: "sentitems"
            ),
            MicrosoftGraphMailFolder(
                id: "drafts",
                displayName: "Drafts",
                unreadItemCount: 0,
                totalItemCount: 0,
                wellKnownName: "drafts"
            ),
            MicrosoftGraphMailFolder(
                id: "trash",
                displayName: "Deleted Items",
                unreadItemCount: 0,
                totalItemCount: 0,
                wellKnownName: "deleteditems"
            ),
            MicrosoftGraphMailFolder(
                id: "archive",
                displayName: "Archive",
                unreadItemCount: 0,
                totalItemCount: 0,
                wellKnownName: "archive"
            )
        ],
        "shared:support@contoso.com": [
            MicrosoftGraphMailFolder(
                id: "sh-inbox",
                displayName: "Inbox",
                unreadItemCount: 3,
                totalItemCount: 3,
                wellKnownName: "inbox"
            ),
            MicrosoftGraphMailFolder(
                id: "sh-sent",
                displayName: "Sent Items",
                unreadItemCount: 0,
                totalItemCount: 1,
                wellKnownName: "sentitems"
            )
        ]
    ]
    var messagesByScope: [String: [MicrosoftGraphMessage]] = [:]
    var attachmentsByMessageID: [String: [MicrosoftGraphAttachment]] = [:]
    var rawMIMEByMessageID: [String: Data] = [:]
    var categoriesByScope: [String: [MicrosoftGraphOutlookCategory]] = [
        "me": [MicrosoftGraphOutlookCategory(id: "cat-1", displayName: "Projects", color: "preset7")]
    ]
    private(set) var recordedCalls: [String] = []
    private(set) var sentDraftScopes: [(id: String, scope: MicrosoftGraphMailboxScope)] = []
    private(set) var sentMailScopes: [MicrosoftGraphMailboxScope] = []
    private var nextIDCounter = 1

    func setNetworkOffline(_ offline: Bool) {
        shouldFailNetwork = offline
    }

    func seedMessages(_ messages: [MicrosoftGraphMessage], scopeKey: String) {
        messagesByScope[scopeKey] = messages
    }

    func seedAttachment(_ attachment: MicrosoftGraphAttachment, for messageID: String) {
        attachmentsByMessageID[messageID, default: []].append(attachment)
    }

    func seedRawMIME(_ data: Data, for messageID: String) {
        rawMIMEByMessageID[messageID] = data
    }

    func resetRecordedCalls() {
        recordedCalls.removeAll()
    }

    private func guardOnline(_ call: String) throws {
        recordedCalls.append(call)
        if shouldFailNetwork {
            throw MicrosoftGraphError.networkFailure
        }
    }

    func fetchProfile(scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphUserProfile {
        try guardOnline("fetchProfile:\(scope.mailboxKey)")
        if shouldFailConnectWithForbidden {
            throw MicrosoftGraphError.forbidden(code: "ErrorAccessDenied", message: "Blocked by tenant")
        }
        guard let profile = profilesByScope[scope.mailboxKey] else {
            throw MicrosoftGraphError.notFound(scope.mailboxKey)
        }
        return profile
    }

    func listFolders(scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphMailFolder] {
        try guardOnline("listFolders:\(scope.mailboxKey)")
        return foldersByScope[scope.mailboxKey] ?? []
    }

    func deltaFolders(scope: MicrosoftGraphMailboxScope, deltaLink: String?) async throws -> MicrosoftGraphFolderDeltaResult {
        try guardOnline("deltaFolders:\(scope.mailboxKey)")
        let folders = foldersByScope[scope.mailboxKey] ?? []
        return MicrosoftGraphFolderDeltaResult(
            upserted: folders,
            removedIDs: [],
            deltaLink: "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=\(scope.mailboxKey)-v1"
        )
    }

    func createFolder(name: String, parentID: String?,
                      scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMailFolder {
        try guardOnline("createFolder:\(scope.mailboxKey):\(name)")
        nextIDCounter += 1
        let folder = MicrosoftGraphMailFolder(id: "folder-\(nextIDCounter)", displayName: name, parentFolderId: parentID)
        foldersByScope[scope.mailboxKey, default: []].append(folder)
        return folder
    }

    func renameFolder(id: String, name: String, scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMailFolder {
        try guardOnline("renameFolder:\(scope.mailboxKey):\(id)")
        let updated = MicrosoftGraphMailFolder(id: id, displayName: name)
        return updated
    }

    func deleteFolder(id: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("deleteFolder:\(scope.mailboxKey):\(id)")
        foldersByScope[scope.mailboxKey]?.removeAll { $0.id == id }
    }

    func listMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope,
        pageSize: Int,
        nextLink: String?
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
        try guardOnline("listMessages:\(scope.mailboxKey):\(folderID)")
        let items = (messagesByScope[scope.mailboxKey] ?? []).filter { $0.parentFolderId == folderID }
        return (Array(items.prefix(pageSize)), nil)
    }

    func deltaMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope,
        deltaLink: String?,
        pageSize: Int
    ) async throws -> MicrosoftGraphMessageDeltaResult {
        try guardOnline("deltaMessages:\(scope.mailboxKey):\(folderID)")
        let items = (messagesByScope[scope.mailboxKey] ?? []).filter { $0.parentFolderId == folderID }
        return MicrosoftGraphMessageDeltaResult(
            upserted: items,
            removedIDs: [],
            deltaLink: "https://graph.microsoft.com/v1.0/me/mailFolders/\(folderID)/messages/delta?$deltatoken=d1"
        )
    }

    func fetchMessage(id: String, scope: MicrosoftGraphMailboxScope, includeBody: Bool) async throws -> MicrosoftGraphMessage {
        try guardOnline("fetchMessage:\(scope.mailboxKey):\(id)")
        guard let msg = (messagesByScope[scope.mailboxKey] ?? []).first(where: { $0.id == id }) else {
            throw MicrosoftGraphError.notFound(id)
        }
        return msg
    }

    func fetchRawMIME(messageID: String, scope: MicrosoftGraphMailboxScope) async throws -> Data {
        try guardOnline("fetchRawMIME:\(scope.mailboxKey):\(messageID)")
        guard let data = rawMIMEByMessageID[messageID] else {
            throw MicrosoftGraphError.notFound(messageID)
        }
        return data
    }

    func listAttachments(messageID: String, scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphAttachment] {
        try guardOnline("listAttachments:\(scope.mailboxKey):\(messageID)")
        return attachmentsByMessageID[messageID] ?? []
    }

    func fetchAttachment(messageID: String, attachmentID: String,
                         scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphAttachment {
        try guardOnline("fetchAttachment:\(scope.mailboxKey):\(attachmentID)")
        guard let att = (attachmentsByMessageID[messageID] ?? []).first(where: { $0.id == attachmentID }) else {
            throw MicrosoftGraphError.notFound(attachmentID)
        }
        return att
    }

    func updateMessage(id: String, patch: MicrosoftGraphMessagePatch,
                       scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("updateMessage:\(scope.mailboxKey):\(id)")
        guard let existing = (messagesByScope[scope.mailboxKey] ?? []).first(where: { $0.id == id }) else {
            return MicrosoftGraphMessage(id: id, isRead: patch.isRead, flag: patch.flag, categories: patch.categories)
        }
        let updated = MicrosoftGraphMessage(
            id: existing.id,
            conversationId: existing.conversationId,
            parentFolderId: existing.parentFolderId,
            subject: patch.subject ?? existing.subject,
            bodyPreview: existing.bodyPreview,
            receivedDateTime: existing.receivedDateTime,
            isRead: patch.isRead ?? existing.isRead,
            hasAttachments: existing.hasAttachments,
            flag: patch.flag ?? existing.flag,
            from: existing.from,
            toRecipients: patch.toRecipients ?? existing.toRecipients,
            categories: patch.categories ?? existing.categories,
            body: patch.body ?? existing.body
        )
        if let idx = messagesByScope[scope.mailboxKey]?.firstIndex(where: { $0.id == id }) {
            messagesByScope[scope.mailboxKey]?[idx] = updated
        }
        return updated
    }

    func moveMessage(id: String, destinationFolderID: String,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("moveMessage:\(scope.mailboxKey):\(id)->\(destinationFolderID)")
        nextIDCounter += 1
        let movedID = "moved-\(nextIDCounter)"
        let existing = (messagesByScope[scope.mailboxKey] ?? []).first(where: { $0.id == id })
        let moved = MicrosoftGraphMessage(
            id: movedID,
            conversationId: existing?.conversationId ?? "conv-1",
            parentFolderId: destinationFolderID,
            subject: existing?.subject ?? "Moved",
            bodyPreview: existing?.bodyPreview ?? "",
            receivedDateTime: existing?.receivedDateTime ?? "2026-12-01T12:00:00Z",
            isRead: existing?.isRead ?? false,
            from: existing?.from
        )
        messagesByScope[scope.mailboxKey]?.removeAll { $0.id == id }
        messagesByScope[scope.mailboxKey, default: []].append(moved)
        return moved
    }

    func copyMessage(id: String, destinationFolderID: String,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("copyMessage:\(scope.mailboxKey):\(id)->\(destinationFolderID)")
        nextIDCounter += 1
        let existing = (messagesByScope[scope.mailboxKey] ?? []).first(where: { $0.id == id })
        return MicrosoftGraphMessage(
            id: "copy-\(nextIDCounter)",
            conversationId: existing?.conversationId,
            parentFolderId: destinationFolderID,
            subject: existing?.subject ?? "Copied",
            receivedDateTime: existing?.receivedDateTime ?? "2026-12-01T12:00:00Z"
        )
    }

    func deleteMessage(id: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("deleteMessage:\(scope.mailboxKey):\(id)")
        messagesByScope[scope.mailboxKey]?.removeAll { $0.id == id }
    }

    func createDraft(_ payload: MicrosoftGraphDraftPayload,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("createDraft:\(scope.mailboxKey)")
        nextIDCounter += 1
        return MicrosoftGraphMessage(
            id: "draft-\(nextIDCounter)",
            parentFolderId: "drafts",
            subject: payload.subject,
            receivedDateTime: "2026-12-01T12:00:00Z",
            isDraft: true,
            toRecipients: payload.toRecipients,
            body: payload.body
        )
    }

    func updateDraft(id: String, payload: MicrosoftGraphDraftPayload,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("updateDraft:\(scope.mailboxKey):\(id)")
        return MicrosoftGraphMessage(
            id: id,
            parentFolderId: "drafts",
            subject: payload.subject,
            receivedDateTime: "2026-12-01T12:00:00Z",
            isDraft: true,
            toRecipients: payload.toRecipients,
            body: payload.body
        )
    }

    func addAttachment(
        messageID: String,
        attachment: MicrosoftGraphFileAttachmentUpload,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphAttachment {
        try guardOnline("addAttachment:\(scope.mailboxKey):\(messageID)")
        nextIDCounter += 1
        return MicrosoftGraphAttachment(
            id: "att-\(nextIDCounter)",
            name: attachment.name,
            contentType: attachment.contentType,
            isInline: attachment.isInline,
            contentId: attachment.contentId,
            contentBytes: attachment.contentBytes
        )
    }

    func deleteAttachment(messageID: String, attachmentID: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("deleteAttachment:\(scope.mailboxKey):\(attachmentID)")
    }

    func sendDraft(id: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("sendDraft:\(scope.mailboxKey):\(id)")
        sentDraftScopes.append((id, scope))
    }

    func sendMail(_ request: MicrosoftGraphSendMailRequest, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("sendMail:\(scope.mailboxKey)")
        sentMailScopes.append(scope)
    }

    func searchMessages(query: String, folderID: String?, scope: MicrosoftGraphMailboxScope,
                        pageSize: Int) async throws -> [MicrosoftGraphMessage] {
        try guardOnline("search:\(scope.mailboxKey):\(query)")
        return (messagesByScope[scope.mailboxKey] ?? []).filter {
            ($0.subject ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    func listCategories(scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphOutlookCategory] {
        try guardOnline("listCategories:\(scope.mailboxKey)")
        return categoriesByScope[scope.mailboxKey] ?? []
    }

    func createCategory(displayName: String, colorPreset: String?,
                        scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphOutlookCategory {
        try guardOnline("createCategory:\(scope.mailboxKey):\(displayName)")
        nextIDCounter += 1
        let category = MicrosoftGraphOutlookCategory(
            id: "cat-\(nextIDCounter)",
            displayName: displayName,
            color: colorPreset ?? "preset7"
        )
        categoriesByScope[scope.mailboxKey, default: []].append(category)
        return category
    }

    func updateCategory(id: String, colorPreset: String,
                        scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphOutlookCategory {
        try guardOnline("updateCategory:\(scope.mailboxKey):\(id)")
        let existing = categoriesByScope[scope.mailboxKey]?.first(where: { $0.id == id })
        return MicrosoftGraphOutlookCategory(id: id, displayName: existing?.displayName ?? "Updated", color: colorPreset)
    }

    func deleteCategory(id: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("deleteCategory:\(scope.mailboxKey):\(id)")
        categoriesByScope[scope.mailboxKey]?.removeAll { $0.id == id }
    }
}

private actor MockTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]
    var failClear = false

    func token(for accountID: String) async -> Token? {
        tokens[accountID]
    }

    func setToken(_ token: Token, for accountID: String) async throws {
        tokens[accountID] = token
    }

    func clearToken(for accountID: String) async {
        tokens.removeValue(forKey: accountID)
    }

    func clearTokenChecked(for accountID: String) async throws {
        if failClear {
            throw MailBackendError.credentialStoreUnavailable
        }
        tokens.removeValue(forKey: accountID)
    }
}

@Suite("MicrosoftGraphBackend")
struct MicrosoftGraphBackendTests {
    private static func makeAccount() -> BrevAccount {
        BrevAccount(
            id: BrevAccount.microsoftGraphAccountID(forEmailAddress: "henrik@contoso.com"),
            displayName: "Henrik",
            emailAddress: "henrik@contoso.com",
            backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
            backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
        )
    }

    @Test("advertises capabilities, syncs folders/messages, handles moveWithUndo, raw MIME, and inline CID bodies")
    func coreMailBackendContract() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let inlinePNG = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        await client.seedMessages(
            [
                MicrosoftGraphMessage(
                    id: "m1",
                    conversationId: "conv-1",
                    parentFolderId: "inbox",
                    subject: "Quarterly Plan",
                    bodyPreview: "See image",
                    receivedDateTime: "2026-12-01T10:00:00Z",
                    isRead: false,
                    hasAttachments: true,
                    from: MicrosoftGraphRecipient(correspondent: Correspondent(name: "Alex", email: "alex@contoso.com")),
                    internetMessageHeaders: [
                        MicrosoftGraphInternetMessageHeader(
                            name: "List-Unsubscribe",
                            value: "<https://lists.contoso.com/unsub>"
                        )
                    ],
                    categories: ["Projects"],
                    body: MicrosoftGraphItemBody(contentType: "html", content: #"<p><img src="cid:logo1"></p>"#)
                ),
                MicrosoftGraphMessage(
                    id: "m2",
                    conversationId: "conv-1",
                    parentFolderId: "sent",
                    subject: "Re: Quarterly Plan",
                    bodyPreview: "Thanks",
                    receivedDateTime: "2026-12-01T11:00:00Z",
                    isRead: true
                )
            ],
            scopeKey: "me"
        )
        await client.seedAttachment(
            MicrosoftGraphAttachment(
                id: "att-inline",
                name: "logo.png",
                contentType: "image/png",
                size: 4,
                isInline: true,
                contentId: "<logo1>",
                contentBytes: inlinePNG
            ),
            for: "m1"
        )
        await client.seedRawMIME(Data("Subject: Quarterly Plan\r\n\r\nRaw MIME".utf8), for: "m1")

        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()

        #expect(backend.capabilities.contains(.providerAPI))
        #expect(backend.capabilities.contains(.oauthAuth))
        #expect(backend.capabilities.contains(.labels))
        #expect(backend.capabilities.contains(.sharedMailboxes))
        #expect(backend.extendedCapabilities.contains(.rawMessageSource))
        #expect(backend.extendedCapabilities.contains(.cachedConversations))

        let folders = try await backend.folders()
        let inbox = try #require(folders.first(where: { $0.role == .inbox }))
        let archive = try #require(folders.first(where: { $0.role == .archive }))

        let (headers, _) = try await backend.messages(in: inbox, pageToken: nil)
        #expect(headers.map(\.id) == ["m1"])
        #expect(headers.first?.labels == ["Projects"])

        // Body fetch resolves inline cid: to data: URI and parses List-Unsubscribe.
        let body = try await backend.body(for: "m1")
        #expect(body.html?.contains("data:image/png;base64,\(inlinePNG)") == true)
        #expect(body.listUnsubscribe?.methods.count == 1)

        // Raw MIME is cache-first after initial fetch.
        let raw = try await backend.rawSource(for: "m1")
        #expect(raw.contains("Raw MIME"))

        // Read/flag/moveWithUndo update server and cache cleanly.
        try await backend.setRead(true, for: ["m1"])
        let updatedHeader = await backend.cachedMessageHeader(messageID: "m1", folderID: inbox.id)
        #expect(updatedHeader?.isRead == true)

        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
        let undo = try #require(
            try await backend.moveWithUndo(messageIDs: ["m1"], from: inbox, to: archive, sourceID: sourceID)
        )
        let restored = try await undo.restore()
        #expect(restored["m1"] != nil)
    }

    @Test("exposes bounded headers, cached conversations, Exchange categories, and background refresh via extensionService")
    func extensionServicesAndExchangeCategories() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        await client.seedMessages(
            [
                MicrosoftGraphMessage(
                    id: "m1",
                    conversationId: "conv-42",
                    parentFolderId: "inbox",
                    subject: "Thread start",
                    receivedDateTime: "2026-12-01T08:00:00Z",
                    isRead: false
                ),
                MicrosoftGraphMessage(
                    id: "m2",
                    conversationId: "conv-42",
                    parentFolderId: "sent",
                    subject: "Thread reply",
                    receivedDateTime: "2026-12-01T09:00:00Z",
                    isRead: true
                ),
                MicrosoftGraphMessage(
                    id: "m3",
                    conversationId: "conv-42",
                    parentFolderId: "trash",
                    subject: "Deleted reply",
                    receivedDateTime: "2026-12-01T10:00:00Z",
                    isRead: true
                )
            ],
            scopeKey: "me"
        )

        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
        let folders = try await backend.folders(in: sourceID)
        let inbox = try #require(folders.first(where: { $0.role == .inbox }))
        let trash = try #require(folders.first(where: { $0.role == .trash }))

        // Background refresh syncs inbox + sent via delta.
        let refresher = try #require(backend.extensionService(MailboxBackgroundRefreshing.self))
        try await refresher.refreshMailbox(for: sourceID)
        // Also cache trash message to test spam/trash exclusion in cachedConversation.
        _ = try await backend.messages(in: trash, sourceID: sourceID, pageToken: nil)

        // Verify cache-only bounded header and conversation reads trigger ZERO network calls.
        await client.resetRecordedCalls()
        let bounded = try #require(backend.extensionService(BoundedCachedHeaderProviding.self))
        let topInbox = try await bounded.cachedMessageHeaders(in: inbox, sourceID: sourceID, limit: 1, since: nil)
        #expect(topInbox.map(\.id) == ["m1"])

        let convService = try #require(backend.extensionService(CachedConversationProviding.self))
        let anchor = try ConversationMember(sourceID: sourceID, header: #require(topInbox.first))
        let snapshot = try await convService.cachedConversation(around: anchor, includeSpamAndTrash: false)
        #expect(snapshot.members.map(\.header.id) == ["m1", "m2"])
        #expect(snapshot.excludedFolderIDs.contains("trash"))
        #expect(await client.recordedCalls.isEmpty)

        // Exchange categories via ProviderLabelCatalogManaging + MessageLabelManaging.
        let catalog = try #require(backend.extensionService(ProviderLabelCatalogManaging.self))
        let messageLabels = try #require(backend.extensionService(MessageLabelManaging.self))

        let created = try await catalog.createLabel(name: "Finance", parentID: nil, sourceID: sourceID)
        #expect(created.name == "Finance")
        try await messageLabels.setLabels([created.id], isEnabled: true, for: ["m1"], sourceID: sourceID)
        let headerAfterTag = await backend.cachedMessageHeader(messageID: "m1", folderID: inbox.id)
        #expect(headerAfterTag?.labels.contains("Finance") == true)

        try await messageLabels.setLabels(["Finance"], isEnabled: false, for: ["m1"], sourceID: sourceID)
        let headerAfterUntag = await backend.cachedMessageHeader(messageID: "m1", folderID: inbox.id)
        #expect(headerAfterUntag?.labels.contains("Finance") == false)
    }

    @Test("shared mailbox management surfaces folders alongside primary and routes message/draft/send operations")
    func sharedMailboxRouting() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        await client.seedMessages(
            [
                MicrosoftGraphMessage(
                    id: "sh-msg-1",
                    conversationId: "sh-conv-1",
                    parentFolderId: "sh-inbox",
                    subject: "Customer ticket #104",
                    receivedDateTime: "2026-12-01T14:00:00Z",
                    isRead: false
                )
            ],
            scopeKey: "shared:support@contoso.com"
        )

        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()

        let sharedMailbox = try await backend.addSharedMailbox(email: "support@contoso.com")
        #expect(!sharedMailbox.isPrimary)
        #expect(sharedMailbox.displayName == "Support Desk")
        #expect(try await backend.mailboxes().count == 2)
        #expect(try await backend.sharedMailboxes().map(\.email) == ["support@contoso.com"])

        let sharedSource = backend.sourceID(for: sharedMailbox)
        let sharedFolders = try await backend.folders(in: sharedSource)
        let sharedInbox = try #require(sharedFolders.first(where: { $0.role == .inbox }))
        #expect(sharedInbox.id == "sh-inbox")

        let (sharedHeaders, _) = try await backend.messages(in: sharedInbox, sourceID: sharedSource, pageToken: nil)
        #expect(sharedHeaders.map(\.id) == ["sh-msg-1"])

        // Draft save & send in shared mailbox routes strictly to `.shared("support@contoso.com")`.
        let draft = Draft(
            id: "local-draft-1",
            to: [Correspondent(email: "customer@example.org")],
            subject: "Re: Ticket #104",
            htmlBody: "<p>On it!</p>"
        )
        let saved = try await backend.save(draft: draft, sourceID: sharedSource)
        #expect(saved.remoteID != nil)
        _ = try await backend.send(draft: saved, sourceID: sharedSource)

        let sentDrafts = await client.sentDraftScopes
        #expect(sentDrafts.count == 1)
        #expect(sentDrafts.first?.scope == .shared(email: "support@contoso.com"))

        // Direct sendMail in primary routes to `.me`.
        let primarySource = MailSourceID(accountID: account.id, mailboxID: account.id)
        let directDraft = Draft(
            id: "local-draft-2",
            to: [Correspondent(email: "colleague@contoso.com")],
            subject: "Quick note",
            htmlBody: "<p>Hello</p>"
        )
        _ = try await backend.send(draft: directDraft, sourceID: primarySource)
        #expect(await client.sentMailScopes == [.me])

        // Removing shared mailbox removes it from mailboxes() and purges its cached folders.
        try await backend.removeSharedMailbox(email: "support@contoso.com")
        #expect(try await backend.mailboxes().count == 1)
    }

    @Test("falls back cleanly to SQLite cache when offline")
    func offlineFallback() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        await client.seedMessages(
            [
                MicrosoftGraphMessage(
                    id: "cached-1",
                    conversationId: "c-1",
                    parentFolderId: "inbox",
                    subject: "Offline readable",
                    receivedDateTime: "2026-12-01T15:00:00Z"
                )
            ],
            scopeKey: "me"
        )

        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        _ = try await backend.messages(in: inbox, pageToken: nil)

        // Go offline and verify warm reconnect + cached folder/message/search reads succeed.
        await client.setNetworkOffline(true)
        let offlineBackend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await offlineBackend.connect()

        let offlineFolders = try await offlineBackend.folders()
        #expect(!offlineFolders.isEmpty)
        let (offlineHeaders, _) = try await offlineBackend.messages(in: inbox, pageToken: nil)
        #expect(offlineHeaders.map(\.id) == ["cached-1"])

        let searchHits = try await offlineBackend.search(
            SearchQuery(text: "Offline", execution: .cacheOnly)
        )
        #expect(searchHits.map(\.id) == ["cached-1"])
    }

    @Test("connector provisions, restores, purges on remove, and fails closed if Keychain cleanup fails")
    func connectorLifecycleAndFailClosedRemoval() async throws {
        let configStore = InMemoryMicrosoftGraphAccountConfigurationStore()
        let tokenStore = MockTokenStore()
        let sqliteStore = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let refresher = MicrosoftGraphOAuthScopes.makeTokenRefresher(
            tokenStore: tokenStore,
            clientID: "ms-client-id"
        )

        let connector = MicrosoftGraphAccountConnector(
            configurationStore: configStore,
            tokenStore: tokenStore,
            storeFactory: { _ in sqliteStore },
            clientFactory: { _, _ in client },
            refresher: refresher
        )

        let oauthResult = OutlookOAuthResult(
            accessToken: "graph-access",
            refreshToken: "graph-refresh",
            email: "henrik@contoso.com",
            expiresAt: Date().addingTimeInterval(3600),
            subject: "oid-123",
            tenantID: "tid-456",
            grantedScopes: Set(MicrosoftGraphOAuthScopes.coreMailScopes)
        )

        let connected = try await connector.provision(oauthResult)
        #expect(connected.account.id == "microsoft-graph:henrik@contoso.com")
        #expect(connected.account.backendIdentifier == BrevAccount.microsoftGraphBackendIdentifier)
        #expect(connected.account.displayName == "Henrik")
        #expect(await tokenStore.token(for: connected.account.id) != nil)

        // Restore succeeds from saved metadata + token.
        let restored = try await connector.restore(connected.account)
        #expect(restored?.account.id == connected.account.id)

        // Fail-closed removal: if Keychain clear fails, metadata is retained so removal can be retried.
        await tokenStore.setFailClear(true)
        await #expect(throws: MicrosoftGraphAccountConnectorError.removalCleanupFailed) {
            try await connector.remove(accountID: connected.account.id)
        }
        #expect(await configStore.configuration(for: connected.account.id) != nil)

        // Once Keychain succeeds, removal purges SQLite, Keychain, and configuration cleanly.
        await tokenStore.setFailClear(false)
        try await connector.remove(accountID: connected.account.id)
        #expect(await tokenStore.token(for: connected.account.id) == nil)
        #expect(await configStore.configuration(for: connected.account.id) == nil)
        #expect(try await sqliteStore.folders(accountID: connected.account.id, mailboxKey: "me").isEmpty)
    }
}

private extension MockTokenStore {
    func setFailClear(_ fail: Bool) {
        failClear = fail
    }
}
