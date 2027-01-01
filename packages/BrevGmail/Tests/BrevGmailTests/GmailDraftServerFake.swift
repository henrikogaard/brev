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
@testable import BrevGmail
import Foundation
import Testing

/// One Gmail account with a stored database that survives a new backend.
struct TestMailbox: Sendable {
    static let account = BrevAccount(
        id: "gmail-api:device-only", displayName: "Primary", emailAddress: "primary@example.com",
        backendIdentifier: "gmail-api", backendDisplayName: "Gmail"
    )
    static let drafts = Folder(id: "DRAFT", name: "Drafts", role: .drafts)
    static let trash = Folder(id: "TRASH", name: "Trash", role: .trash)

    let server = GmailDraftServer()
    let queue = PendingChanges()
    let conflicts = RefusedChanges()
    let store: SQLiteGmailAccountStore
    let source = MailSourceID(accountID: account.id, mailboxID: account.id)
    private let directory: URL

    init(fileLimit: Int = 25 * 1024 * 1024) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("brev-device-only-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteGmailAccountStore(
            databaseURL: directory.appendingPathComponent("gmail.sqlite"), maxStagedAttachmentBytes: fileLimit
        )
    }

    /// The whole directory, because SQLite keeps files beside the database.
    func remove() { try? FileManager.default.removeItem(at: directory) }

    func makeBackend(grantedScopes: Set<String> = []) -> GmailAPIBackend {
        GmailAPIBackend(
            account: Self.account,
            transport: server,
            store: store,
            client: server,
            grantedScopes: grantedScopes,
            syncReconciler: GmailSyncReconciler(client: server, store: store, accountID: Self.account.id),
            offlineMutationQueue: queue,
            offlineMutationConflictStore: conflicts,
            outboundMessagePreparer: UnchangedMessagePreparer()
        )
    }

    func connect(grantedScopes: Set<String> = []) async throws -> GmailAPIBackend {
        let backend = makeBackend(grantedScopes: grantedScopes)
        try await backend.connect()
        await backend.initialSyncSettled()
        return backend
    }

    /// A draft with one file whose save fails because the server is offline.
    func stageOffline(id: String, backend: GmailAPIBackend) async throws -> Draft {
        let file = try await backend.uploadAttachment(
            draftID: id, data: Data([7]), filename: "file.bin", mimeType: "application/octet-stream"
        )
        let draft = Draft(id: id, to: [.init(email: "to@example.org")], subject: "Only here", attachmentIDs: [file])
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.save(draft: draft) }
        return draft
    }

    func rows(_ backend: GmailAPIBackend) async throws -> [MessageHeader] {
        try await backend.messages(in: Self.drafts, pageToken: nil).headers
    }

    /// Opens a row in Drafts the way BrevMail does.
    func open(_ rowID: MessageHeader.ID, backend: GmailAPIBackend) async throws -> Draft? {
        if let draft = try await backend.draft(for: rowID) { return draft }
        guard let draftID = try await backend.remoteDraftID(forMessageID: rowID, sourceID: source) else { return nil }
        return try await backend.draft(for: draftID)
    }
}

struct UnchangedMessagePreparer: OutboundMessagePreparing {
    func prepare(mimeData: Data, request _: OutboundMessageSecurityRequest) async throws -> Data { mimeData }
}

actor PendingChanges: OfflineMutationQueue {
    private var values: [PendingMutation] = []
    func enqueue(_ mutation: PendingMutation) {
        values.removeAll { $0.dedupKey == mutation.dedupKey }
        values.append(mutation)
    }

    func pending() -> [PendingMutation] { values }
    func update(_ mutation: PendingMutation) {
        if let index = values.firstIndex(where: { $0.id == mutation.id }) { values[index] = mutation }
    }

    func remove(id: UUID) { values.removeAll { $0.id == id } }
    func removeAll() { values.removeAll() }
}

actor RefusedChanges: OfflineMutationConflictStore {
    private var values: [MutationConflict] = []
    func append(_ conflicts: [MutationConflict]) { values += conflicts }
    func conflicts() -> [MutationConflict] { values }
    func remove(id: UUID) { values.removeAll { $0.id == id } }
    func removeAll() { values.removeAll() }
}

/// A Gmail mailbox that treats drafts as the API documents them: an update replaces the draft's message and so
/// changes the message ID, sending deletes the draft, deleting is permanent, and a request that names a draft,
/// message or conversation that does not exist gets HTTP 404.
///
/// The reference does not say what `messages.trash` does to a draft. Here it ends the draft, like moving it to
/// Trash in Gmail does, unless a test asks for the other answer.
actor GmailDraftServer: GmailAPIClientProtocol, GmailAPITransporting {
    struct StoredDraft: Sendable {
        var messageID: String
        var raw: String
    }

    private(set) var drafts: [String: StoredDraft] = [:]
    private(set) var sent: [String] = []
    /// The draft requests Brev made, also those that failed.
    private(set) var draftRequests: [String] = []
    private var messages: [String: GmailMessage] = [:]
    private var files: [String: Data] = [:]
    private var history: [GmailHistory] = []
    private var nextID = 0
    private var isOffline = false
    private var isSignedOut = false
    private var failsCreates = false
    private var losesNextAnswer = false
    private var trashKeepsDraft = false
    private var sendAs: [GmailSendAs]?
    private var holdsLookups = false
    private var heldLookups: [CheckedContinuation<Void, Never>] = []
    private var holdsNextSend = false
    private var heldSend: CheckedContinuation<Void, Never>?
    private var stopsNextSend = false

    func setSendAs(_ value: [GmailSendAs]) { sendAs = value }
    func setOffline(_ value: Bool) { isOffline = value }
    /// Gmail answers every request with a demand for a new sign-in.
    func setSignedOut(_ value: Bool) { isSignedOut = value }
    func failCreates(_ value: Bool) { failsCreates = value }
    func setTrashKeepsDraft(_ value: Bool) { trashKeepsDraft = value }
    /// The next change reaches Gmail, but Brev never hears about it.
    func loseNextAnswer() { losesNextAnswer = true }
    func forgetRequests() { draftRequests = [] }

    /// Makes `drafts.get` wait until `releaseLookups()`.
    func holdLookups() { holdsLookups = true }

    func waitForLookup() async throws {
        while heldLookups.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// How many lookups are waiting now.
    var lookupCount: Int { heldLookups.count }

    func releaseLookups() {
        holdsLookups = false
        heldLookups.forEach { $0.resume() }
        heldLookups = []
    }

    /// Makes the answer to the next `messages.send` wait until `releaseSend()`. The message is delivered at once.
    func holdNextSend() { holdsNextSend = true }

    func waitForSend() async throws {
        while heldSend == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Cancels the task of the next `messages.send` before the message leaves.
    func stopNextSend() { stopsNextSend = true }

    func releaseSend() {
        heldSend?.resume()
        heldSend = nil
    }

    // MARK: What happens outside Brev

    func deliver(id: String, threadID: String? = nil) {
        messages[id] = GmailMessage(id: id, threadID: threadID ?? id, labelIDs: ["INBOX"], internalDate: "1")
        record(added: id)
    }

    func removeElsewhere(draftID: String, sends: Bool) {
        guard let draft = drafts.removeValue(forKey: draftID) else { return }
        remove(draft.messageID)
        if sends { deliverSent(draft.raw, threadID: nil) }
    }

    func isInTrash(_ messageID: String) -> Bool { messages[messageID]?.labelIDs.contains("TRASH") == true }

    /// Another app moves the draft to Trash, where it can still be a draft.
    func trashElsewhere(draftID: String, keepsDraft: Bool = false) {
        guard let draft = drafts[draftID], let message = messages[draft.messageID] else { return }
        if !keepsDraft { drafts[draftID] = nil }
        _ = change(message, add: ["TRASH"], remove: keepsDraft ? [] : ["DRAFT"])
    }

    /// Another app writes a draft, given as a MIME message.
    func createElsewhere(raw: String) -> String { store(raw, in: newID("r"), threadID: nil).id }

    /// Another app replaces the whole message of the draft.
    func editElsewhere(draftID: String, raw: String) {
        guard let old = drafts[draftID] else { return }
        let threadID = messages[old.messageID]?.threadID
        remove(old.messageID)
        _ = store(raw, in: draftID, threadID: threadID)
    }

    /// Another app saves new text in the draft, which gives it a new message.
    func editElsewhere(draftID: String, subject: String = "Draft", from sender: String = "primary@example.com",
                       html: String, file: String? = nil) {
        let part = file.map { MIMEMessageAttachment(id: $0, filename: $0, mimeType: "text/plain", data: Data($0.utf8)) }
        let edited = Draft(id: "elsewhere", to: [.init(name: "Maya", email: "maya@example.org")], subject: subject,
                           htmlBody: html, attachmentIDs: file.map { [$0] } ?? [])
        editElsewhere(draftID: draftID, raw: String(decoding: MIMEMessageBuilder(
            draft: edited, from: .init(email: sender), attachments: part.map { [$0] } ?? []
        ).build(), as: UTF8.self))
    }

    /// Permanently deletes the messages of a conversation. A draft in it keeps the conversation alive.
    func removeConversation(_ threadID: String) {
        let draftMessages = Set(drafts.values.map(\.messageID))
        for message in messages.values where message.threadID == threadID && !draftMessages.contains(message.id) {
            remove(message.id)
        }
    }

    // MARK: Drafts

    func createDraft(rawMIME: String, threadID: String?) throws -> GmailDraft {
        try answer("create")
        try requireConversation(threadID)
        if failsCreates { throw GmailAPIError.httpFailure(statusCode: 500) }
        let id = newID("r")
        let draft = store(rawMIME, in: id, threadID: threadID)
        try loseAnswer(as: .ambiguousDraftWriteOutcome)
        return draft
    }

    func updateDraft(id: String, rawMIME: String, threadID: String?) throws -> GmailDraft {
        try answer("update")
        guard let old = drafts[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        try requireConversation(threadID)
        remove(old.messageID)
        let draft = store(rawMIME, in: id, threadID: threadID)
        try loseAnswer(as: .ambiguousDraftWriteOutcome)
        return draft
    }

    func getDraft(id: String) async throws -> GmailDraft {
        try answer("get")
        if holdsLookups {
            await withCheckedContinuation { heldLookups.append($0) }
            try Task.checkCancellation()
        }
        guard let draft = drafts[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return try GmailDraft(id: id, message: message(draft.messageID, format: .minimal))
    }

    func listDrafts(maxResults _: Int, pageToken _: String?) throws -> GmailDraftPage {
        try answer("list")
        return GmailDraftPage(drafts: drafts.map { id, draft in
            GmailDraft(id: id, message: GmailMessage(id: draft.messageID, threadID: messages[draft.messageID]?.threadID))
        })
    }

    func deleteDraft(id: String) throws {
        try answer("delete")
        guard let draft = drafts.removeValue(forKey: id) else { throw GmailAPIError.httpFailure(statusCode: 404) }
        remove(draft.messageID)
        try loseAnswer(as: .transportFailure)
    }

    func sendDraft(id: String) throws -> GmailMessage {
        guard let draft = drafts[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return try sendDraft(id: id, rawMIME: draft.raw, threadID: nil)
    }

    func sendDraft(id: String, rawMIME: String, threadID: String?) throws -> GmailMessage {
        try answer("send")
        guard let draft = drafts[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        try requireConversation(threadID)
        drafts[id] = nil
        remove(draft.messageID)
        let message = deliverSent(rawMIME, threadID: threadID)
        try loseAnswer(as: .ambiguousSendOutcome)
        return message
    }

    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage {
        try answer("sendMessage")
        if stopsNextSend {
            stopsNextSend = false
            withUnsafeCurrentTask { $0?.cancel() }
            throw CancellationError()
        }
        try requireConversation(threadID)
        let message = deliverSent(rawMIME, threadID: threadID)
        if holdsNextSend {
            holdsNextSend = false
            await withCheckedContinuation { heldSend = $0 }
        }
        try loseAnswer(as: .ambiguousSendOutcome)
        return message
    }

    func listSendAs() throws -> [GmailSendAs] {
        guard let sendAs else { throw GmailAPIError.insufficientPermissions }
        return sendAs
    }

    // MARK: Messages

    func trashMessage(id: String) throws -> GmailMessage {
        try answer()
        let message = try message(id)
        if trashKeepsDraft { return change(message, add: ["TRASH"], remove: ["INBOX"]) }
        drafts = drafts.filter { $0.value.messageID != id }
        return change(message, add: ["TRASH"], remove: ["INBOX", "DRAFT"])
    }

    func untrashMessage(id: String) throws -> GmailMessage {
        try answer()
        return try change(message(id), add: [], remove: ["TRASH"])
    }

    func modifyMessageLabels(id: String, addLabelIDs: [String], removeLabelIDs: [String]) throws -> GmailMessage {
        try answer()
        let message = try message(id)
        guard trashKeepsDraft || !message.labelIDs.contains("DRAFT"), !addLabelIDs.contains("DRAFT") else {
            throw GmailAPIError.httpFailure(statusCode: 400)
        }
        return change(message, add: addLabelIDs, remove: removeLabelIDs)
    }

    func batchModifyMessageLabels(messageIDs: [String], addLabelIDs: [String], removeLabelIDs: [String]) throws {
        try answer()
        for id in messageIDs {
            _ = try modifyMessageLabels(id: id, addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs)
        }
    }

    func getMessage(id: String, format: GmailMessageFormat, metadataHeaders _: [String]) throws -> GmailMessage {
        try answer()
        return try message(id, format: format)
    }

    func getMessage(messageID: String, format: GmailMessageFormat) throws -> GmailMessage {
        try answer()
        return try message(messageID, format: format)
    }

    func getAttachment(messageID: String, attachmentID: String) throws -> GmailAttachment {
        try answer()
        guard messages[messageID] != nil, let data = files[attachmentID] else {
            throw GmailAPIError.httpFailure(statusCode: 404)
        }
        return GmailAttachment(id: attachmentID, messageID: messageID, size: data.count, data: Self.base64URL(data))
    }

    func listMessages(maxResults _: Int, pageToken _: String?, labelIDs: [String], query _: String?,
                      includeSpamTrash _: Bool) throws -> GmailMessagePage {
        try answer()
        let found = messages.values.filter { Set($0.labelIDs).isSuperset(of: labelIDs) }.map(\.id).sorted()
        return GmailMessagePage(messages: found.map { GmailMessageReference(id: $0, threadID: $0) })
    }

    func listMessages(labelID: String?, query: String?, pageToken: String?, maxResults: Int) throws -> GmailMessagePage {
        try listMessages(maxResults: maxResults, pageToken: pageToken, labelIDs: labelID.map { [$0] } ?? [],
                         query: query, includeSpamTrash: false)
    }

    // MARK: Account

    func profile() throws -> GmailProfile {
        try answer()
        return GmailProfile(emailAddress: "primary@example.com", historyID: String(history.count))
    }

    func getProfile() throws -> GmailProfile { try profile() }

    func listLabels() throws -> [GmailLabel] {
        try answer()
        return ["INBOX", "SENT", "DRAFT", "TRASH"].map { GmailLabel(id: $0, name: $0.capitalized, type: "system") }
    }

    func getLabel(id: String) throws -> GmailLabel {
        try answer()
        return GmailLabel(id: id, name: id.capitalized, type: "system",
                          messagesTotal: messages.values.filter { $0.labelIDs.contains(id) }.count, messagesUnread: 0)
    }

    func listHistory(startHistoryID: String, maxResults _: Int, pageToken _: String?, labelID _: String?,
                     historyTypes _: [GmailHistoryType]) throws -> GmailHistoryPage {
        try answer()
        return GmailHistoryPage(history: Array(history.dropFirst(Int(startHistoryID) ?? 0)),
                                historyID: String(history.count))
    }

    // MARK: Storage

    private func answer(_ draftRequest: String? = nil) throws {
        if let draftRequest { draftRequests.append(draftRequest) }
        if isOffline { throw GmailAPIError.transportFailure }
        if isSignedOut { throw GmailAPIError.reauthenticationRequired }
    }

    private func loseAnswer(as error: GmailAPIError) throws {
        guard losesNextAnswer else { return }
        losesNextAnswer = false
        throw error
    }

    private func newID(_ prefix: String) -> String {
        nextID += 1
        return "\(prefix)\(nextID)"
    }

    private func message(_ id: String) throws -> GmailMessage {
        guard let message = messages[id] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return message
    }

    /// Only `full` answers with the text and the parts.
    private func message(_ id: String, format: GmailMessageFormat) throws -> GmailMessage {
        let message = try message(id)
        guard format != .full else { return message }
        let payload = format == .metadata
            ? message.payload.map { GmailMessagePart(mimeType: $0.mimeType, headers: $0.headers) } : nil
        return GmailMessage(id: id, threadID: message.threadID, labelIDs: message.labelIDs, snippet: message.snippet,
                            internalDate: message.internalDate, payload: payload)
    }

    private func requireConversation(_ threadID: String?) throws {
        guard let threadID else { return }
        guard messages.values.contains(where: { $0.threadID == threadID }) else {
            throw GmailAPIError.httpFailure(statusCode: 404)
        }
    }

    private func store(_ raw: String, in draftID: String, threadID: String?) -> GmailDraft {
        let messageID = insert(raw, label: "DRAFT", threadID: threadID)
        drafts[draftID] = StoredDraft(messageID: messageID, raw: raw)
        // The write response names the message, its conversation and its labels, but not its headers.
        return GmailDraft(id: draftID, message: GmailMessage(
            id: messageID, threadID: messages[messageID]?.threadID, labelIDs: ["DRAFT"]
        ))
    }

    @discardableResult
    private func deliverSent(_ raw: String, threadID: String?) -> GmailMessage {
        sent.append(raw)
        let id = insert(raw, label: "SENT", threadID: threadID)
        return GmailMessage(id: id, threadID: messages[id]?.threadID, labelIDs: ["SENT"])
    }

    private func insert(_ raw: String, label: String, threadID: String?) -> String {
        let id = newID("m")
        messages[id] = GmailMessage(
            id: id, threadID: threadID ?? id, labelIDs: [label], internalDate: String(nextID * 1000),
            payload: part(raw, partID: "", messageID: id)
        )
        record(added: id)
        return id
    }

    /// Splits a MIME message the way `format=full` shows it.
    private func part(_ raw: String, partID: String, messageID: String) -> GmailMessagePart {
        let split = raw.range(of: "\r\n\r\n")
        let headers = raw[..<(split?.lowerBound ?? raw.endIndex)].replacingOccurrences(of: "\r\n ", with: " ")
            .components(separatedBy: "\r\n").compactMap { line -> GmailMessageHeader? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return GmailMessageHeader(name: String(line[..<colon]), value: RFC2047HeaderDecoder.decode(value))
            }
        func value(_ name: String) -> String { headers.first { $0.name == name }?.value ?? "" }
        let type = value("Content-Type")
        let mimeType = type.components(separatedBy: ";")[0]
        let content = split.map { String(raw[$0.upperBound...]) } ?? ""
        if let boundary = Self.parameter("boundary", in: type) {
            // The text before the first boundary and after the last one is not a part.
            let parts = ("\r\n" + content).components(separatedBy: "\r\n--\(boundary)").dropFirst().dropLast()
            return GmailMessagePart(
                partID: partID, mimeType: mimeType, headers: headers,
                parts: parts.enumerated().map { index, text in
                    part(String(text.dropFirst()), partID: partID.isEmpty ? "\(index)" : "\(partID).\(index)",
                         messageID: messageID)
                }
            )
        }
        let filename = Self.parameter("filename", in: value("Content-Disposition"))
        let bytes = Self.decode(content, encoding: value("Content-Transfer-Encoding"))
        // An attached message is listed with its own parts below it. Here only one with a name can be downloaded.
        let parts = mimeType == "message/rfc822"
            ? [part(String(decoding: bytes, as: UTF8.self), partID: "\(partID).0", messageID: messageID)] : []
        guard let filename else {
            return GmailMessagePart(
                partID: partID, mimeType: mimeType, headers: headers,
                body: GmailMessageBody(size: bytes.count, data: parts.isEmpty ? Self.base64URL(bytes) : nil), parts: parts
            )
        }
        let fileID = "file-\(messageID)-\(partID)"
        files[fileID] = bytes
        return GmailMessagePart(partID: partID, mimeType: mimeType, filename: filename, headers: headers,
                                body: GmailMessageBody(size: bytes.count, attachmentID: fileID), parts: parts)
    }

    private static func parameter(_ name: String, in value: String) -> String? {
        guard let start = value.range(of: "\(name)=\"") else { return nil }
        return value[start.upperBound...].components(separatedBy: "\"").first
    }

    private static func decode(_ text: String, encoding: String) -> Data {
        if encoding == "base64" { return Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data() }
        guard encoding == "quoted-printable" else { return Data(text.utf8) }
        var result = Data()
        var bytes = Array(text.replacingOccurrences(of: "=\r\n", with: "").utf8)[...]
        while let byte = bytes.popFirst() {
            if byte == UInt8(ascii: "="), let code = UInt8(String(decoding: bytes.prefix(2), as: UTF8.self), radix: 16) {
                result.append(code)
                bytes = bytes.dropFirst(2)
            } else {
                result.append(byte)
            }
        }
        return result
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func remove(_ id: String) {
        messages[id] = nil
        history.append(GmailHistory(id: String(history.count + 1), messagesDeleted: [
            GmailHistoryMessageChange(message: GmailMessageReference(id: id))
        ]))
    }

    private func record(added id: String) {
        history.append(GmailHistory(id: String(history.count + 1), messagesAdded: [
            GmailHistoryMessageChange(message: GmailMessageReference(id: id))
        ]))
    }

    private func change(_ message: GmailMessage, add: [String], remove: [String]) -> GmailMessage {
        let labels = Set(message.labelIDs).subtracting(remove).union(add).sorted()
        let updated = GmailMessage(id: message.id, threadID: message.threadID, labelIDs: labels,
                                   snippet: message.snippet, internalDate: message.internalDate, payload: message.payload)
        messages[message.id] = updated
        history.append(GmailHistory(id: String(history.count + 1), labelsAdded: [
            GmailHistoryLabelChange(message: GmailMessageReference(id: message.id), labelIDs: add)
        ]))
        return updated
    }
}
