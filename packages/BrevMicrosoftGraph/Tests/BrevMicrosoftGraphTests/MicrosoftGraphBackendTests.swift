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

actor MockGraphClient: MicrosoftGraphClientProtocol {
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
    var wellKnownFolderIDsByScope: [String: [String: String]] = [:]
    var messagesByScope: [String: [MicrosoftGraphMessage]] = [:]
    var attachmentsByMessageID: [String: [MicrosoftGraphAttachment]] = [:]
    var rawMIMEByMessageID: [String: Data] = [:]
    var categoriesByScope: [String: [MicrosoftGraphOutlookCategory]] = [
        "me": [MicrosoftGraphOutlookCategory(id: "cat-1", displayName: "Projects", color: "preset7")]
    ]
    var expireNextMessageDeltaForFolders: Set<String> = []
    private(set) var recordedCalls: [String] = []
    private(set) var sentDraftScopes: [(id: String, scope: MicrosoftGraphMailboxScope)] = []
    private(set) var sentMailScopes: [MicrosoftGraphMailboxScope] = []
    private(set) var deletedAttachments: [(messageID: String, attachmentID: String)] = []
    private var nextIDCounter = 1
    private var deltaCounter = 0
    private var deltaListedIDs: [String: Set<String>] = [:]
    private(set) var requestedDeltaLinks: [String?] = []
    private(set) var requestedFolderDeltaLinks: [String?] = []
    private var queuedFolderDelta: MicrosoftGraphFolderDeltaResult?
    private(set) var sentMail: [MicrosoftGraphSendMailRequest] = []
    private var failingMove: (remaining: Int, error: MicrosoftGraphError)?
    private(set) var createdDraftPayloads: [MicrosoftGraphDraftPayload] = []
    private(set) var updatedDraftPayloads: [MicrosoftGraphDraftPayload] = []
    private var queuedDeltas: [MicrosoftGraphMessageDeltaResult] = []
    private var queuedUploadFailures: [String: MicrosoftGraphError] = [:]
    private var queuedFailures: [(callPrefix: String, error: MicrosoftGraphError)] = []
    private var versions: [String: Int] = [:]
    private var queuedRemoval: (callPrefix: String, id: String)?
    private var duringCall: (callPrefix: String, action: @Sendable () async throws -> Void)?

    /// Rewrites a draft the way another mail app would, which gives it a new version.
    func editElsewhere(_ id: String, subject: String = "Outlook subject", html: String = "<p>From Outlook</p>") {
        _ = try? apply(MicrosoftGraphMessagePatch(
            subject: subject, body: MicrosoftGraphItemBody(contentType: "html", content: html)
        ), to: id, scope: .me)
    }

    /// Flags a message in another mail app, which also gives it a new version.
    func flagElsewhere(_ id: String) {
        _ = try? apply(MicrosoftGraphMessagePatch(flag: MicrosoftGraphFollowupFlag(flagStatus: "flagged")), to: id, scope: .me)
    }

    /// Deletes or sends a draft the way another mail app would, which uses up its ID. With `callPrefix`, that
    /// happens just before the next such call reaches the server.
    func removeElsewhere(_ id: String, before callPrefix: String? = nil) {
        if let callPrefix {
            queuedRemoval = (callPrefix, id)
        } else {
            messagesByScope["me"]?.removeAll { $0.id == id }
        }
    }

    /// Removes every file from a draft in another mail app.
    func removeFilesElsewhere(from id: String) {
        attachmentsByMessageID[id] = []
        versions[id, default: 0] += 1
    }

    /// Forgets failures that no request has met yet.
    func clearQueuedFailures() {
        queuedFailures = []
        duringCall = nil
    }

    /// Runs `action` after the next such change, or `deltaMessages`, has reached the server, before Brev gets the
    /// answer. An action that throws loses the answer.
    func runDuringNext(_ callPrefix: String, _ action: @escaping @Sendable () async throws -> Void) {
        duringCall = (callPrefix, action)
    }

    private func runQueuedAction(during call: String) async throws {
        guard let queued = duringCall, call.hasPrefix(queued.callPrefix) else { return }
        duringCall = nil
        try await queued.action()
    }

    /// Keeps a saved draft on the server, so later requests can read it back with its current version.
    private func storeDraft(_ draft: MicrosoftGraphMessage, scope: MicrosoftGraphMailboxScope) -> MicrosoftGraphMessage {
        versions[draft.id, default: 0] += 1
        messagesByScope[scope.mailboxKey, default: []].removeAll { $0.id == draft.id }
        messagesByScope[scope.mailboxKey, default: []].append(draft)
        return versioned(draft)
    }

    /// Exchange answers "not found" for an ID that never existed or that a move, send or delete used up.
    private func existing(_ id: String, _ scope: MicrosoftGraphMailboxScope) throws -> MicrosoftGraphMessage {
        guard let message = messagesByScope[scope.mailboxKey]?.first(where: { $0.id == id }) else {
            throw MicrosoftGraphError.notFound(id)
        }
        return message
    }

    /// Changes only the fields in `patch` and gives the message a new version, like PATCH.
    private func apply(
        _ patch: MicrosoftGraphMessagePatch,
        to id: String,
        scope: MicrosoftGraphMailboxScope
    ) throws -> MicrosoftGraphMessage {
        let updated = try Self.copy(existing(id, scope), id: id, patch: patch)
        versions[id, default: 0] += 1
        messagesByScope[scope.mailboxKey] = messagesByScope[scope.mailboxKey]?.map { $0.id == id ? updated : $0 }
        return versioned(updated)
    }

    private static func copy(
        _ message: MicrosoftGraphMessage,
        id: String,
        folderID: String? = nil,
        isDraft: Bool? = nil,
        hasAttachments: Bool? = nil,
        patch: MicrosoftGraphMessagePatch = MicrosoftGraphMessagePatch()
    ) -> MicrosoftGraphMessage {
        MicrosoftGraphMessage(
            id: id,
            conversationId: message.conversationId,
            parentFolderId: folderID ?? message.parentFolderId,
            subject: patch.subject ?? message.subject,
            bodyPreview: message.bodyPreview,
            receivedDateTime: message.receivedDateTime,
            isRead: patch.isRead ?? message.isRead,
            isDraft: isDraft ?? message.isDraft,
            hasAttachments: hasAttachments ?? message.hasAttachments,
            flag: patch.flag ?? message.flag,
            from: message.from,
            toRecipients: patch.toRecipients ?? message.toRecipients,
            ccRecipients: patch.ccRecipients ?? message.ccRecipients,
            bccRecipients: patch.bccRecipients ?? message.bccRecipients,
            internetMessageId: message.internetMessageId,
            internetMessageHeaders: message.internetMessageHeaders,
            categories: patch.categories ?? message.categories,
            body: patch.body ?? message.body
        )
    }

    /// Moves a message, which uses up its ID.
    private func relocate(
        _ message: MicrosoftGraphMessage,
        to folderID: String,
        isDraft: Bool? = nil,
        scope: MicrosoftGraphMailboxScope
    ) -> MicrosoftGraphMessage {
        nextIDCounter += 1
        let moved = Self.copy(message, id: "moved-\(nextIDCounter)", folderID: folderID, isDraft: isDraft)
        versions[moved.id] = 1
        attachmentsByMessageID[moved.id] = attachmentsByMessageID[message.id]
        messagesByScope[scope.mailboxKey]?.removeAll { $0.id == message.id }
        messagesByScope[scope.mailboxKey, default: []].append(moved)
        return versioned(moved)
    }

    /// What GET answers: Exchange stores its own version of the HTML, and `$select` leaves the body out.
    private static func read(_ message: MicrosoftGraphMessage, includeBody: Bool) -> MicrosoftGraphMessage {
        guard message.isDraft == true, let body = message.body else { return message }
        return copy(message, id: message.id, patch: MicrosoftGraphMessagePatch(body: MicrosoftGraphItemBody(
            contentType: body.contentType,
            content: includeBody ? """
            <html><head>\r\n<meta http-equiv="Content-Type" content="text/html; charset=utf-8"></head>\
            <body>\r\n\(body.content)\r\n</body></html>
            """ : ""
        )))
    }

    /// What the server has in a folder, read without counting as a call.
    func onServer(in folderID: String = "drafts") -> [MicrosoftGraphMessage] {
        (messagesByScope["me"] ?? []).filter { $0.parentFolderId == folderID }
    }

    private func versioned(_ message: MicrosoftGraphMessage) -> MicrosoftGraphMessage {
        let hasFiles = attachmentsByMessageID[message.id]?.contains { $0.isInline != true } == true
        var message = Self.copy(message, id: message.id, hasAttachments: hasFiles ? true : nil)
        message.changeKey = "\(message.id)-v\(versions[message.id] ?? 0)"
        return message
    }

    /// Records the next call that starts with `callPrefix`, then throws `error` once.
    func failNext(_ callPrefix: String, with error: MicrosoftGraphError) {
        queuedFailures.append((callPrefix, error))
    }

    /// Fails the move that is `number` moves from now, whichever message it is for.
    func failNextMove(number: Int, with error: MicrosoftGraphError) {
        failingMove = (number, error)
    }

    func failNextUpload(named name: String, with error: MicrosoftGraphError) {
        queuedUploadFailures[name] = error
    }

    /// Answers the next `deltaMessages` calls with these results, in order.
    func queueDeltas(_ results: [MicrosoftGraphMessageDeltaResult]) {
        queuedDeltas += results
    }

    /// Answers the next `deltaFolders` call with this result.
    func queueFolderDelta(_ result: MicrosoftGraphFolderDeltaResult) {
        queuedFolderDelta = result
    }

    func calls(_ prefix: String) -> [String] {
        recordedCalls.filter { $0.hasPrefix(prefix) }
    }

    func setExpireNextMessageDelta(for folderID: String) {
        expireNextMessageDeltaForFolders.insert(folderID)
    }

    func attachments(for messageID: String) -> [MicrosoftGraphAttachment] {
        attachmentsByMessageID[messageID] ?? []
    }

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
        if let index = queuedFailures.firstIndex(where: { call.hasPrefix($0.callPrefix) }) {
            throw queuedFailures.remove(at: index).error
        }
        if let removal = queuedRemoval, call.hasPrefix(removal.callPrefix) {
            queuedRemoval = nil
            removeElsewhere(removal.id)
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

    /// Replaces a mailbox's folders and, separately, what Graph resolves for well-known names.
    func setFolders(_ folders: [MicrosoftGraphMailFolder], wellKnown: [String: String], scopeKey: String = "me") {
        foldersByScope[scopeKey] = folders
        wellKnownFolderIDsByScope[scopeKey] = wellKnown
    }

    func wellKnownFolderID(_ name: String, scope: MicrosoftGraphMailboxScope) async throws -> String? {
        try guardOnline("wellKnownFolder:\(scope.mailboxKey):\(name)")
        if let resolved = wellKnownFolderIDsByScope[scope.mailboxKey] {
            return resolved[name]
        }
        return foldersByScope[scope.mailboxKey]?.first(where: { $0.wellKnownName == name })?.id
    }

    func listFolders(scope: MicrosoftGraphMailboxScope) async throws -> [MicrosoftGraphMailFolder] {
        try guardOnline("listFolders:\(scope.mailboxKey)")
        return foldersByScope[scope.mailboxKey] ?? []
    }

    func deltaFolders(scope: MicrosoftGraphMailboxScope, deltaLink: String?) async throws -> MicrosoftGraphFolderDeltaResult {
        try guardOnline("deltaFolders:\(scope.mailboxKey)")
        requestedFolderDeltaLinks.append(deltaLink)
        if let queuedFolderDelta {
            self.queuedFolderDelta = nil
            return queuedFolderDelta
        }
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
        return Self.page(of: items, size: pageSize, nextLink: nextLink)
    }

    /// Pages by position like Graph, so a change between two pages moves the later ones.
    private static func page(
        of items: [MicrosoftGraphMessage],
        size: Int,
        nextLink: String?
    ) -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
        let start = nextLink.flatMap(Int.init) ?? 0
        let end = start + size
        return (Array(items.dropFirst(start).prefix(size)), end < items.count ? "\(end)" : nil)
    }

    func deltaMessages(
        folderID: String,
        scope: MicrosoftGraphMailboxScope,
        deltaLink: String?,
        pageSize: Int
    ) async throws -> MicrosoftGraphMessageDeltaResult {
        try guardOnline("deltaMessages:\(scope.mailboxKey):\(folderID)")
        if deltaLink != nil, expireNextMessageDeltaForFolders.remove(folderID) != nil {
            throw MicrosoftGraphError.syncTokenExpired
        }
        requestedDeltaLinks.append(deltaLink)
        if !queuedDeltas.isEmpty {
            return queuedDeltas.removeFirst()
        }
        deltaCounter += 1
        let items = (messagesByScope[scope.mailboxKey] ?? []).filter { $0.parentFolderId == folderID }
        let ids = Set(items.map(\.id))
        let removedIDs = deltaLink == nil ? [] : (deltaListedIDs[folderID] ?? []).subtracting(ids).sorted()
        deltaListedIDs[folderID] = ids
        try await runQueuedAction(during: "deltaMessages")
        return MicrosoftGraphMessageDeltaResult(
            upserted: items,
            removedIDs: removedIDs,
            deltaLink: "https://graph.microsoft.com/v1.0/me/mailFolders/\(folderID)/messages/delta?$deltatoken=d\(deltaCounter)"
        )
    }

    func fetchMessage(id: String, scope: MicrosoftGraphMailboxScope, includeBody: Bool) async throws -> MicrosoftGraphMessage {
        try guardOnline("fetchMessage:\(scope.mailboxKey):\(id)")
        return try versioned(Self.read(existing(id, scope), includeBody: includeBody))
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
        _ = try existing(messageID, scope)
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
        let updated = try apply(patch, to: id, scope: scope)
        try await runQueuedAction(during: "updateMessage")
        return updated
    }

    func moveMessage(id: String, destinationFolderID: String,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("moveMessage:\(scope.mailboxKey):\(id)->\(destinationFolderID)")
        if let move = failingMove {
            failingMove = move.remaining > 1 ? (move.remaining - 1, move.error) : nil
            if move.remaining == 1 { throw move.error }
        }
        return try relocate(existing(id, scope), to: destinationFolderID, scope: scope)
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
        _ = try existing(id, scope)
        messagesByScope[scope.mailboxKey]?.removeAll { $0.id == id }
        try await runQueuedAction(during: "deleteMessage")
    }

    func createDraft(_ payload: MicrosoftGraphDraftPayload,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        createdDraftPayloads.append(payload)
        try guardOnline("createDraft:\(scope.mailboxKey)")
        nextIDCounter += 1
        let created = storeDraft(MicrosoftGraphMessage(
            id: "draft-\(nextIDCounter)",
            parentFolderId: "drafts",
            subject: payload.subject,
            receivedDateTime: "2026-12-01T12:00:00Z",
            isDraft: true,
            toRecipients: payload.toRecipients,
            ccRecipients: payload.ccRecipients,
            bccRecipients: payload.bccRecipients,
            body: payload.body
        ), scope: scope)
        try await runQueuedAction(during: "createDraft")
        return created
    }

    /// Answers like Graph: a new draft with the parent's quoted text and its inline images.
    func createReply(messageID: String, scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        try guardOnline("createReply:\(scope.mailboxKey):\(messageID)")
        nextIDCounter += 1
        let id = "reply-\(nextIDCounter)"
        attachmentsByMessageID[id] = [
            MicrosoftGraphAttachment(
                id: "copied-\(id)", name: "logo.png", isInline: true, contentId: "logo", contentBytes: "bG9nbw=="
            )
        ]
        return storeDraft(MicrosoftGraphMessage(
            id: id, conversationId: "conv-\(messageID)", parentFolderId: "drafts", subject: "RE: parent", isDraft: true,
            hasAttachments: true, toRecipients: [MicrosoftGraphRecipient(correspondent: Correspondent(email: "bob@contoso.com"))],
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>From: Bob</p>")
        ), scope: scope)
    }

    func updateDraft(id: String, payload: MicrosoftGraphDraftPayload,
                     scope: MicrosoftGraphMailboxScope) async throws -> MicrosoftGraphMessage {
        updatedDraftPayloads.append(payload)
        try guardOnline("updateDraft:\(scope.mailboxKey):\(id)")
        let updated = try apply(MicrosoftGraphMessagePatch(
            subject: payload.subject,
            body: payload.body,
            toRecipients: payload.toRecipients,
            ccRecipients: payload.ccRecipients,
            bccRecipients: payload.bccRecipients
        ), to: id, scope: scope)
        try await runQueuedAction(during: "updateDraft")
        return updated
    }

    func addAttachment(
        messageID: String,
        attachment: MicrosoftGraphFileAttachmentUpload,
        scope: MicrosoftGraphMailboxScope
    ) async throws -> MicrosoftGraphAttachment {
        try guardOnline("addAttachment:\(scope.mailboxKey):\(messageID)")
        if let error = queuedUploadFailures.removeValue(forKey: attachment.name) {
            throw error
        }
        _ = try existing(messageID, scope)
        nextIDCounter += 1
        let uploaded = MicrosoftGraphAttachment(
            id: "att-\(nextIDCounter)",
            name: attachment.name,
            contentType: attachment.contentType,
            isInline: attachment.isInline,
            contentId: attachment.contentId,
            contentBytes: attachment.contentBytes
        )
        attachmentsByMessageID[messageID, default: []].append(uploaded)
        versions[messageID, default: 0] += 1
        try await runQueuedAction(during: "addAttachment")
        return uploaded
    }

    func deleteAttachment(messageID: String, attachmentID: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("deleteAttachment:\(scope.mailboxKey):\(attachmentID)")
        _ = try existing(messageID, scope)
        deletedAttachments.append((messageID, attachmentID))
        attachmentsByMessageID[messageID]?.removeAll { $0.id == attachmentID }
        versions[messageID, default: 0] += 1
        try await runQueuedAction(during: "deleteAttachment")
    }

    /// Attaches a file in another mail app, or an image in the text when it has a Content-ID.
    func attachElsewhere(_ name: String, data: Data, contentID: String? = nil, to id: String) {
        nextIDCounter += 1
        attachmentsByMessageID[id, default: []].append(MicrosoftGraphAttachment(
            id: "att-\(nextIDCounter)", name: name, contentType: contentID == nil ? "text/plain" : "image/png",
            isInline: contentID != nil, contentId: contentID, contentBytes: data.base64EncodedString()
        ))
        versions[id, default: 0] += 1
    }

    func sendDraft(id: String, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("sendDraft:\(scope.mailboxKey):\(id)")
        _ = try relocate(existing(id, scope), to: "sent", isDraft: false, scope: scope)
        sentDraftScopes.append((id, scope))
        try await runQueuedAction(during: "sendDraft")
    }

    func sendMail(_ request: MicrosoftGraphSendMailRequest, scope: MicrosoftGraphMailboxScope) async throws {
        try guardOnline("sendMail:\(scope.mailboxKey)")
        sentMailScopes.append(scope)
        sentMail.append(request)
    }

    func findMessages(
        _ query: MicrosoftGraphMessageQuery,
        folderID: String?,
        scope: MicrosoftGraphMailboxScope,
        pageSize: Int,
        nextLink: String?
    ) async throws -> (messages: [MicrosoftGraphMessage], nextLink: String?) {
        var items = messagesByScope[scope.mailboxKey] ?? []
        if let folderID { items.removeAll { $0.parentFolderId != folderID } }
        switch query {
        case .search(let text):
            try guardOnline("search:\(scope.mailboxKey):\(text)")
            items.removeAll { !($0.subject ?? "").localizedCaseInsensitiveContains(text) }
        case .filter(let conditions):
            try guardOnline("filter:\(scope.mailboxKey):\(conditions.joined(separator: " and "))")
            if conditions.contains("isRead eq false") { items.removeAll { $0.isRead == true } }
        }
        return Self.page(of: items, size: pageSize, nextLink: nextLink)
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
    @Test("A failed discard remains retryable and a server-only draft uses its mailbox header")
    func discardRetryAndServerDraft() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        let saved = try await backend.save(draft: Draft(id: "local", subject: "Keep"), sourceID: source)
        let remote = try #require(saved.remoteID)
        await client.setNetworkOffline(true)
        await #expect(throws: (any Error).self) { try await backend.discard(draftID: "local", sourceID: source) }
        #expect(try await backend.draft(for: "local", sourceID: source) == saved)
        await client.setNetworkOffline(false)
        await client.resetRecordedCalls()
        try await backend.discard(draftID: "local", sourceID: source)
        #expect(try await backend.draft(for: "local", sourceID: source) == nil)
        let headers = ["drafts", "inbox"].map { folder in
            MessageHeader(id: "only-\(folder)", threadID: "t", folderID: folder, from: Correspondent(email: account.emailAddress),
                          to: [], subject: "Test", snippet: "", date: .now)
        }
        try await store.upsertMessages(headers, accountID: account.id, mailboxKey: "me")
        try await backend.discard(draftID: "only-drafts", sourceID: source)
        try await backend.discard(draftID: "only-inbox", sourceID: source)
        #expect(await client.recordedCalls.filter { $0.hasPrefix("deleteMessage:") } ==
            ["deleteMessage:me:\(remote)", "deleteMessage:me:only-drafts"])
    }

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
        // Outlook's categories are labels, but its folders are folders.
        #expect(!backend.extendedCapabilities.contains(.foldersAreLabels))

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
        // Lookups that name only the folder find the shared mailbox while the primary one is active.
        #expect(await backend.cachedMessageHeader(messageID: "sh-msg-1", folderID: "sh-inbox")?.id == "sh-msg-1")
        #expect(await backend.cachedMessageHeaders(messageIDs: ["sh-msg-1"], folderID: "sh-inbox").count == 1)
        #expect(await backend.cachedMessageHeader(messageID: "sh-msg-1", folderID: "inbox") == nil)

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
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        #expect(try await offlineBackend.cachedFolders(in: source) == offlineFolders)
        let (offlineHeaders, _) = try await offlineBackend.messages(in: inbox, pageToken: nil)
        #expect(offlineHeaders.map(\.id) == ["cached-1"])

        let searchHits = try await offlineBackend.search(
            SearchQuery(text: "Offline", execution: .cacheOnly)
        )
        #expect(searchHits.map(\.id) == ["cached-1"])
    }

    @Test("a Graph account connects and syncs again when its local encryption key is gone")
    func replacedEncryptionKeyConnectsAndSyncs() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-graph-new-key-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("microsoft-graph-cache.sqlite")
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        let account = Self.makeAccount()
        let client = MockGraphClient()
        await client.seedMessages(
            ["m1", "m2"].map { id in
                MicrosoftGraphMessage(id: id, conversationId: "c-\(id)", parentFolderId: "inbox",
                                      subject: "Subject \(id)", receivedDateTime: "2026-12-01T15:00:00Z")
            },
            scopeKey: "me"
        )
        do {
            let backend = try MicrosoftGraphBackend(
                account: account, client: client, store: SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: keyA)
            )
            try await backend.connect()
            _ = try await backend.addSharedMailbox(email: "support@contoso.com")
            let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
            _ = try await backend.messages(in: inbox, pageToken: nil)
            try await backend.refresh(folder: inbox)
            _ = try await backend.uploadAttachment(
                draftID: "d-1", data: Data("Only here".utf8), filename: "offer.txt", mimeType: "text/plain"
            )
            await backend.disconnect()
        }

        var losses: [LocalStoreRecoveryLoss] = []
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url, cipher: keyB) { losses = $0 }
        #expect(losses == [.init(accountName: account.emailAddress, localDrafts: 1)])
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        try await backend.refresh(folder: inbox)
        let cached = try await store.boundedMessages(
            accountID: account.id, mailboxKey: "me", folderID: "inbox", since: nil, limit: 10
        )
        #expect(Set(cached.map(\.subject)) == ["Subject m1", "Subject m2"])
        // A shared mailbox is a user setting, not cache.
        #expect(try await backend.sharedMailboxes().map(\.email) == ["support@contoso.com"])
        await backend.disconnect()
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
        await restored?.backend.disconnect()
        await connected.backend.disconnect()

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

    @Test("staged attachment uploaded under remote draft ID uploads on save and send")
    func stagedAttachmentUnderRemoteDraftIDUploadsOnSaveAndSend() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

        // Mirrors ComposeView.persistDraft: save draft first, then uploadAttachment(draftID: saved.remoteID!).
        let initial = Draft(
            id: "local-draft-att",
            to: [Correspondent(email: "alex@contoso.com")],
            subject: "Quarterly report",
            htmlBody: "<p>Attached</p>"
        )
        let saved = try await backend.save(draft: initial, sourceID: sourceID)
        let remoteID = try #require(saved.remoteID)

        let pdfBytes = Data("%PDF-1.7 report".utf8)
        let attachmentID = try await backend.uploadAttachment(
            draftID: remoteID,
            data: pdfBytes,
            filename: "report.pdf",
            mimeType: "application/pdf",
            sourceID: sourceID
        )

        var withAttachment = saved
        withAttachment.attachmentIDs = [attachmentID]
        let savedWithAttachment = try await backend.save(draft: withAttachment, sourceID: sourceID)
        #expect(savedWithAttachment.attachmentIDs == [attachmentID])

        let remoteBeforeSend = await client.attachments(for: remoteID)
        #expect(remoteBeforeSend.count == 1)
        #expect(remoteBeforeSend.first?.name == "report.pdf")
        #expect(remoteBeforeSend.first?.decodedBytes == pdfBytes)

        // Sending does not duplicate the already-uploaded attachment and clears local staging.
        _ = try await backend.send(draft: savedWithAttachment, sourceID: sourceID)
        #expect(await client.attachments(for: remoteID).count == 1)
        #expect(await client.sentDraftScopes.map(\.id) == [remoteID])
        #expect(try await backend.draft(for: remoteID, sourceID: sourceID) == nil)
    }

    @Test("removing a previously uploaded inline image deletes its remote attachment before save and send")
    func removingPreviouslyUploadedInlineImageDeletesRemoteAttachment() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        let inlineID = try await backend.stageInlineAttachment(
            draftID: "local-inline-draft",
            contentID: "cid-hero",
            filename: "hero.png",
            mimeType: "image/png",
            data: pngBytes,
            sourceID: sourceID
        )
        let initial = Draft(
            id: "local-inline-draft",
            to: [Correspondent(email: "alex@contoso.com")],
            subject: "Inline test",
            htmlBody: #"<p><img src="cid:cid-hero"></p>"#,
            attachmentIDs: [inlineID]
        )
        let saved1 = try await backend.save(draft: initial, sourceID: sourceID)
        let remoteID = try #require(saved1.remoteID)
        let uploadedRemoteAtt = try #require(await client.attachments(for: remoteID).first)

        // User removes the inline image from the composer and saves/sends.
        var withoutImage = saved1
        withoutImage.htmlBody = "<p>Plain text only</p>"
        withoutImage.attachmentIDs = []
        _ = try await backend.send(draft: withoutImage, sourceID: sourceID)

        let deleted = await client.deletedAttachments
        #expect(deleted.count == 1)
        #expect(deleted.first?.messageID == remoteID)
        #expect(deleted.first?.attachmentID == uploadedRemoteAtt.id)
        #expect(await client.attachments(for: remoteID).isEmpty)
    }

    @Test("exposes LocalDraftAttachmentProviding and restores saved draft attachments in-session and after restart")
    func localDraftAttachmentsRestoreInSessionAndAcrossRestart() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let backend1 = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend1.connect()
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

        let inlineData = Data([0x89, 0x50, 0x4E, 0x47])
        let fileData = Data("contract bytes".utf8)
        let inlineID = try await backend1.stageInlineAttachment(
            draftID: "restore-draft-1",
            contentID: "sig-logo",
            filename: "logo.png",
            mimeType: "image/png",
            data: inlineData,
            sourceID: sourceID
        )
        let draft1 = Draft(
            id: "restore-draft-1",
            to: [Correspondent(email: "partner@contoso.com")],
            subject: "Contract",
            htmlBody: #"<p><img src="cid:sig-logo"></p>"#,
            attachmentIDs: [inlineID]
        )
        let saved1 = try await backend1.save(draft: draft1, sourceID: sourceID)
        let remoteID = try #require(saved1.remoteID)
        let fileID = try await backend1.uploadAttachment(
            draftID: remoteID,
            data: fileData,
            filename: "contract.txt",
            mimeType: "text/plain",
            sourceID: sourceID
        )
        var draft2 = saved1
        draft2.attachmentIDs = [inlineID, fileID]
        let saved2 = try await backend1.save(draft: draft2, sourceID: sourceID)

        // 1. In-session restoration only asks whether the server has a newer version.
        await client.resetRecordedCalls()
        let service1 = try #require(backend1.extensionService(LocalDraftAttachmentProviding.self))
        let reopened1 = try #require(try await backend1.draft(for: remoteID, sourceID: sourceID))
        #expect(reopened1 == saved2)
        let restored1 = try await service1.localDraftAttachments(for: reopened1, sourceID: sourceID)
        #expect(restored1.map(\.id) == [inlineID, fileID])
        #expect(restored1[0].isInline)
        #expect(restored1[0].contentID == "sig-logo")
        #expect(restored1[0].data == inlineData)
        #expect(!restored1[1].isInline)
        #expect(restored1[1].data == fileData)
        #expect(await client.recordedCalls == ["fetchMessage:me:\(remoteID)"])

        // 2. Before a new backend with the same SQLite store connects, it restores with zero network calls.
        await client.resetRecordedCalls()
        let backend2 = MicrosoftGraphBackend(account: account, client: client, store: store)
        let service2 = try #require(backend2.extensionService(LocalDraftAttachmentProviding.self))
        let reopened2 = try #require(try await backend2.draft(for: remoteID, sourceID: sourceID))
        #expect(reopened2 == saved2)
        let restored2 = try await service2.localDraftAttachments(for: reopened2, sourceID: sourceID)
        #expect(restored2.map(\.id) == [inlineID, fileID])
        #expect(restored2[0].data == inlineData)
        #expect(restored2[1].data == fileData)
        #expect(await client.recordedCalls.isEmpty)
    }

    @Test("expired message delta token reconciles cached headers and bodies against the full reset snapshot")
    func expiredDeltaTokenReconcilesDeletedAndMovedMessages() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let keptMessage = MicrosoftGraphMessage(
            id: "m-keep",
            conversationId: "conv-1",
            parentFolderId: "inbox",
            subject: "Still here",
            receivedDateTime: "2026-12-01T08:00:00Z",
            isRead: false,
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>Keep</p>")
        )
        let deletedRemotely = MicrosoftGraphMessage(
            id: "m-gone",
            conversationId: "conv-2",
            parentFolderId: "inbox",
            subject: "Deleted elsewhere",
            receivedDateTime: "2026-12-01T09:00:00Z",
            isRead: false,
            body: MicrosoftGraphItemBody(contentType: "html", content: "<p>Gone</p>")
        )
        await client.seedMessages([keptMessage, deletedRemotely], scopeKey: "me")

        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first(where: { $0.role == .inbox }))
        let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

        // Initial delta sync populates both messages + delta link; cache body for m-gone too.
        try await backend.refresh(folder: inbox, in: sourceID)
        _ = try await backend.body(for: "m-gone", sourceID: sourceID)
        #expect(await backend.cachedBody(for: "m-gone", sourceID: sourceID) != nil)

        let beforeReset = try #require(await backend.cachedMutationRevision(in: inbox))
        // Remote deletes m-gone and expires the delta token -> reset snapshot contains only m-keep.
        await client.seedMessages([keptMessage], scopeKey: "me")
        await client.setExpireNextMessageDelta(for: inbox.id)

        try await backend.refresh(folder: inbox, in: sourceID)

        #expect(await backend.cachedMutationRevision(in: inbox) != beforeReset)
        let cachedAfterReset = try await backend.cachedMessageHeaders(
            in: inbox,
            sourceID: sourceID,
            limit: 50,
            since: nil
        )
        #expect(cachedAfterReset.map(\.id) == ["m-keep"])
        #expect(await backend.cachedBody(for: "m-gone", sourceID: sourceID) == nil)
        let persistedLink = try await store.messageDeltaLink(
            accountID: account.id,
            mailboxKey: "me",
            folderID: inbox.id
        )
        #expect(persistedLink?.contains("d2") == true)
        let revision = await backend.cachedMutationRevision(in: inbox)
        try await backend.refresh(folder: inbox, in: sourceID)
        #expect(await backend.cachedMutationRevision(in: inbox) == revision)
        #expect(await backend.freshDeliveryMessageIDs(since: .distantPast).isEmpty)
    }

    @Test("live delta sync polls automatically while subscribed and stops on disconnect")
    func liveDeltaSyncPollsWhileSubscribedAndStopsOnDisconnect() async throws {
        let account = Self.makeAccount()
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        let liveConfig = MicrosoftGraphLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 0.05,
            isAutomaticModeEnabled: { true }
        )
        let backend = MicrosoftGraphBackend(
            account: account,
            client: client,
            store: store,
            liveSyncConfiguration: liveConfig
        )
        try await backend.connect()
        await client.resetRecordedCalls()

        let stream = backend.subscribeToChanges()
        let consumer = Task {
            for await _ in stream {}
        }
        var didPoll = false
        for _ in 0 ..< 100 {
            if await client.recordedCalls.contains(where: { $0.contains("deltaMessages") }) {
                didPoll = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(didPoll)

        await backend.disconnect()
        consumer.cancel()
        await client.resetRecordedCalls()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await client.recordedCalls.isEmpty)
    }
}

private extension MockTokenStore {
    func setFailClear(_ fail: Bool) {
        failClear = fail
    }
}
