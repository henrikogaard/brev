import BrevBackend
import BrevJMAP
import CryptoKit
import Foundation

// Built by jmap-live-smoke.sh. The account mails only itself. Every deletion
// goes through `OwnedIDs`, which holds only IDs captured by this run.

/// IDs this run created or received. Nothing else may be deleted.
struct OwnedIDs {
    private(set) var messages = Set<String>()
    private(set) var folders = Set<String>()

    /// A listed message belongs to the run when it carries the run's exact subject and,
    /// once the server has assigned one, the Message-ID of the message Brev sent.
    mutating func capture(_ headers: [MessageHeader], subject: String, messageID: String? = nil) -> [MessageHeader] {
        let owned = headers.filter { $0.subject == subject && (messageID == nil || $0.messageID == messageID) }
        messages.formUnion(owned.map(\.id))
        return owned
    }

    mutating func capture(message id: String) { messages.insert(id) }
    mutating func capture(folder id: String) { folders.insert(id) }
    mutating func forget(message id: String) { messages.remove(id) }
    mutating func forget(folder id: String) { folders.remove(id) }

    func require(message id: String) throws {
        guard messages.contains(id) else { throw SmokeScopeError.unverifiedTarget }
    }
}

actor MemoryTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]

    func token(for accountID: String) async -> Token? { tokens[accountID] }
    func setToken(_ token: Token, for accountID: String) async throws { tokens[accountID] = token }
    func clearToken(for accountID: String) async { tokens[accountID] = nil }
}

func run() async -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let email = environment["BREV_LIVE_JMAP_EMAIL"] ?? ""
    let token = environment["BREV_LIVE_JMAP_TOKEN"] ?? ""
    let sessionURL = environment["BREV_LIVE_JMAP_SESSION_URL"] ?? ""
    let reporter = Reporter()
    reporter.protect([token, email])
    guard !email.isEmpty, !token.isEmpty, !sessionURL.isEmpty else {
        reporter.fail("read credentials", "a BREV_LIVE_JMAP_* variable is missing")
        return 2
    }

    let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("brev-jmap-live-smoke-run-\(tag)")
    defer { try? FileManager.default.removeItem(at: workDirectory) }
    print("Run tag: Brev JMAP \(tag)")

    let backend: JMAPBackend
    do {
        backend = try await JMAPAccountConnector(
            configurationStore: InMemoryJMAPAccountConfigurationStore(),
            tokenStore: MemoryTokenStore(),
            accountStore: SQLiteJMAPAccountStore(
                databaseURL: workDirectory.appendingPathComponent("jmap.sqlite"), cipher: .processEphemeral
            )
        ).provision(JMAPAccountSetupRequest(
            emailAddress: email, displayName: "Brev Live Smoke", sessionURLString: sessionURL, bearerToken: token
        )).backend
        reporter.pass("connect through JMAPAccountConnector")
    } catch {
        reporter.fail("connect through JMAPAccountConnector", error)
        return 1
    }

    var owned = OwnedIDs()
    var folders: [Folder] = []
    func folder(_ role: FolderRole) throws -> Folder {
        guard let folder = folders.first(where: { $0.role == role }) else { throw SmokeError("no \(role.rawValue) folder") }
        return folder
    }
    func search(_ subject: String, in folder: Folder? = nil) async throws -> [MessageHeader] {
        try await backend.search(SearchQuery(folderID: folder?.id, subject: subject, execution: .serverOnly))
            .filter { $0.subject == subject }
    }
    func makeDraft(_ label: String, body: String) -> Draft {
        Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: email)],
            subject: "Brev JMAP \(tag) \(label)",
            htmlBody: "<p>Brev live JMAP test.</p><p>\(body)</p>"
        )
    }
    /// The Sent copy names the Message-ID, and with it the delivered copy.
    func requireOneDelivery(of draft: Draft, _ result: SendResult) async throws -> MessageHeader {
        guard let sentID = result.sentMessageID else { throw SmokeError("the send returned no message ID") }
        owned.capture(message: sentID)
        var delivered: [MessageHeader] = []
        var sent: [MessageHeader] = []
        _ = try await poll(180, every: 5) {
            sent = try await search(draft.subject, in: folder(.sent))
            delivered = try await search(draft.subject, in: folder(.inbox))
            if let junk = try? folder(.spam) { delivered += try await search(draft.subject, in: junk) }
            return !delivered.isEmpty && !sent.isEmpty
        }
        let messageID = sent.first { $0.id == sentID }?.messageID
        delivered = owned.capture(delivered, subject: draft.subject, messageID: messageID)
        sent = owned.capture(sent, subject: draft.subject, messageID: messageID)
        let drafts = try await owned.capture(search(draft.subject, in: folder(.drafts)), subject: draft.subject)
        try DeliveryObservation(
            warnings: result.warnings.map(\.rawValue), delivered: delivered.count, sent: sent.count, drafts: drafts.count
        ).require(copies: 1)
        return delivered[0]
    }

    await reporter.step("required folders") {
        folders = try await backend.folders()
        for role in [FolderRole.inbox, .drafts, .sent, .trash] {
            _ = try folder(role)
        }
    }
    await reporter.step("list Inbox") {
        _ = try await backend.messages(in: folder(.inbox), pageToken: nil)
    }

    await reporter.step("draft: save, replace and discard") {
        var draft = makeDraft("draft", body: "First version")
        draft = try await backend.save(draft: draft)
        guard let firstID = draft.remoteID else { throw SmokeError("the saved draft has no ID") }
        owned.capture(message: firstID)
        draft.htmlBody = "<p>Second version \(tag)</p>"
        draft = try await backend.save(draft: draft)
        guard let secondID = draft.remoteID else { throw SmokeError("the replaced draft has no ID") }
        owned.capture(message: secondID)
        let saved = try await search(draft.subject, in: folder(.drafts))
        guard saved.map(\.id) == [secondID] else {
            throw SmokeError("Drafts holds \(saved.count) copies after replacing the draft, expected only the new one")
        }
        let body = try await backend.body(for: secondID)
        guard (body.html ?? body.plainText ?? "").contains(tag) else { throw SmokeError("the server kept the old draft text") }
        try await backend.discard(draftID: draft.id)
        guard try await search(draft.subject).isEmpty else { throw SmokeError("the draft is still on the server") }
        owned.forget(message: firstID)
        owned.forget(message: secondID)
    }

    var delivered: MessageHeader?
    await reporter.step("send to self with attachment arrives once") {
        var draft = makeDraft("mail", body: "Marker \(tag)")
        let payload = Data((0 ..< 6000).map { _ in UInt8.random(in: .min ... .max) })
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: draft.id, data: payload, filename: "brev-smoke.bin", mimeType: "application/octet-stream"
        )]
        let saved = try await backend.save(draft: draft)
        if let remoteID = saved.remoteID { owned.capture(message: remoteID) }
        let header = try await requireOneDelivery(of: saved, backend.send(draft: saved))
        delivered = header
        let body = try await backend.body(for: header.id)
        guard (body.html ?? body.plainText ?? "").contains(tag) else { throw SmokeError("the body changed on the way") }
        guard body.attachments.count == 1, let attachment = body.attachments.first else {
            throw SmokeError("the message has \(body.attachments.count) attachments, expected 1")
        }
        guard try await SHA256.hash(data: backend.downloadAttachment(attachment)) == SHA256.hash(data: payload) else {
            throw SmokeError("the attachment changed on the way")
        }
    }

    // The server holds the message. Brev has no way to withdraw it, so no cancel step exists.
    if backend.supportsDelayedSend {
        await reporter.step("Send Later is held, then arrives once") {
            var draft = makeDraft("later", body: "Scheduled")
            let due = Date().addingTimeInterval(45)
            draft.scheduledFor = due
            let result = try await backend.send(draft: draft)
            if let sentID = result.sentMessageID { owned.capture(message: sentID) }
            guard result.scheduledFor != nil else { throw SmokeError("the message was not scheduled") }
            // Look just before it is due. Right after the send, even an unheld message has not arrived yet.
            try await Task.sleep(nanoseconds: UInt64(max(0, due.timeIntervalSinceNow - 5) * 1_000_000_000))
            guard try await owned.capture(search(draft.subject, in: folder(.inbox)), subject: draft.subject).isEmpty else {
                throw SmokeError("the message arrived before it was due")
            }
            try await Task.sleep(nanoseconds: UInt64(max(0, due.timeIntervalSinceNow) * 1_000_000_000))
            var arrived: [MessageHeader] = []
            _ = try await poll(180, every: 5) {
                arrived = try await search(draft.subject, in: folder(.inbox))
                return !arrived.isEmpty
            }
            // Later duplicates are counted after a pause.
            try await Task.sleep(nanoseconds: 20_000_000_000)
            arrived = try await owned.capture(search(draft.subject, in: folder(.inbox)), subject: draft.subject)
            let drafts = try await owned.capture(search(draft.subject, in: folder(.drafts)), subject: draft.subject)
            // Sent is not counted: a server with a Scheduled mailbox may keep the copy there.
            try DeliveryObservation(
                warnings: result.warnings.map(\.rawValue), delivered: arrived.count, sent: 1, drafts: drafts.count
            ).require(copies: 1)
        }
    } else {
        reporter.skip("Send Later is held, then arrives once", "the server does not support delayed sending")
    }

    if let delivered {
        var created: Folder?
        await reporter.step("move to a new folder") {
            let target = try await backend.createFolder(name: "Brev JMAP \(tag)", parentID: nil)
            owned.capture(folder: target.id)
            created = target
            try owned.require(message: delivered.id)
            try await backend.move(messageIDs: [delivered.id], to: target)
            guard try await search(delivered.subject, in: target).map(\.id) == [delivered.id],
                  try await !search(delivered.subject, in: folder(.inbox)).contains(where: { $0.id == delivered.id })
            else { throw SmokeError("the server does not show the move") }
        }
        await reporter.step("delete moves to Trash, then removes the message") {
            try owned.require(message: delivered.id)
            try await backend.delete(messageIDs: [delivered.id])
            guard try await search(delivered.subject, in: folder(.trash)).contains(where: { $0.id == delivered.id }) else {
                throw SmokeError("the message is not in Trash")
            }
            // A search does not update Brev's cache. Brev only destroys a message it has listed in Trash.
            _ = try await backend.messages(in: folder(.trash), pageToken: nil)
            try await backend.delete(messageIDs: [delivered.id])
            guard try await !search(delivered.subject).contains(where: { $0.id == delivered.id }) else {
                throw SmokeError("the message is still on the server")
            }
            owned.forget(message: delivered.id)
        }
        if let created {
            await reporter.step("delete the empty folder") {
                guard try await backend.messages(in: created, pageToken: nil).headers.isEmpty else {
                    throw SmokeScopeError.unverifiedTarget
                }
                try await backend.deleteFolder(id: created.id)
                owned.forget(folder: created.id)
            }
        }
    } else {
        reporter.skip("move and delete", "the message never arrived")
    }

    await reporter.step("cleanup") {
        // The first round moves messages to Trash. Once Brev has listed Trash, the second removes them.
        // An ID may already be gone, so the count below decides whether cleanup worked.
        for _ in 0 ..< 2 {
            for id in owned.messages.sorted() {
                try? await backend.delete(messageIDs: [id])
            }
            _ = try? await backend.messages(in: folder(.trash), pageToken: nil)
        }
        for id in owned.folders.sorted() {
            try? await backend.deleteFolder(id: id)
        }
        folders = try await backend.folders()
        var left = folders.filter { $0.name.contains(tag) }.count
        for label in ["draft", "mail", "later"] {
            left += try await search("Brev JMAP \(tag) \(label)").count
        }
        guard left == 0 else { throw SmokeError("\(left) item(s) of this run are left") }
    }
    await backend.disconnect()

    print("jmap-live-smoke: \(reporter.failures == 0 ? "OK" : "\(reporter.failures) step(s) failed")")
    return reporter.failures == 0 ? 0 : 1
}

await exit(run())
