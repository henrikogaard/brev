import BrevBackend
import BrevGmail
import CryptoKit
import Foundation

// A day of mail on a Gmail API account, through the app's own wiring: arrival,
// compose, reply, drafts, Send Later, search, offline work, relaunch, older pages,
// a revoked sign-in and account removal. GmailWitness reads every result back from
// Gmail with its own client. The run mails only the account itself, and removes
// only messages that appeared after it began and carry its 128-bit tag.

/// What Gmail itself holds of this run's mail.
private actor GmailWitness {
    private struct Access: GmailAccessTokenProvider {
        let token: String
        func accessToken() async throws -> String { token }
    }

    nonisolated let client: GmailAPIClient
    private let tag: String
    private var cursor: String
    private var known: [String: String] = [:]
    private var seen = Set<String>()

    init(accessToken: String, tag: String) async throws {
        client = GmailAPIClient(transport: GmailAPITransport(accessTokenProvider: Access(token: accessToken)))
        self.tag = tag
        guard let start = try await client.getProfile().historyID else { throw SmokeError("Gmail gave no history ID") }
        cursor = start
    }

    /// Messages of this run with exactly this subject, with their current labels.
    func messages(_ subject: String) async throws -> [GmailMessage] {
        try await update()
        var found: [GmailMessage] = []
        for id in known.filter({ $0.value == subject }).keys {
            if let message = try await message(id) { found.append(message) } else { known[id] = nil }
        }
        return found
    }

    /// The subjects of this run's messages, without reading each message again.
    func subjects() async throws -> Set<String> {
        try await update()
        return Set(known.values)
    }

    /// Every message this run created that Gmail still has, wherever it is.
    func ownedIDs() async throws -> Set<String> {
        try await update()
        return Set(known.keys)
    }

    func labels(_ id: String) async throws -> Set<String> {
        try await Set(client.getMessage(id: id, format: .minimal).labelIDs)
    }

    func delete(_ id: String) async throws {
        guard known[id] != nil else { throw SmokeScopeError.unverifiedTarget }
        do { try await client.deleteMessage(id: id) } catch GmailAPIError.httpFailure(statusCode: 404) {}
        guard try await message(id, format: .minimal) == nil else { throw SmokeError("still on the server after it was deleted") }
        known[id] = nil
    }

    func message(_ id: String, format: GmailMessageFormat = .metadata) async throws -> GmailMessage? {
        do {
            return try await client.getMessage(
                id: id, format: format,
                metadataHeaders: format == .metadata ? ["Subject", "Message-ID", "In-Reply-To", "References"] : []
            )
        } catch GmailAPIError.httpFailure(statusCode: 404) { return nil }
    }

    private func update() async throws {
        var added: [String] = []
        var latest = cursor
        var pageToken: String?
        repeat {
            let page = try await client.listHistory(
                startHistoryID: cursor, pageToken: pageToken, historyTypes: [.messageAdded]
            )
            added += page.history.flatMap(\.messagesAdded).map(\.message.id)
            latest = page.historyID ?? latest
            pageToken = page.nextPageToken
        } while pageToken != nil
        for id in added where !seen.contains(id) {
            if let subject = try await message(id)?.header("Subject"), subject.contains(tag) { known[id] = subject }
            seen.insert(id)
        }
        cursor = latest
    }
}

private extension GmailMessage {
    func header(_ name: String) -> String? {
        payload?.headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

private extension GmailMessagePart {
    var shape: MIMEShape {
        MIMEShape(
            type: mimeType ?? "unknown",
            hasFilename: filename?.isEmpty == false,
            hasAttachmentID: body?.attachmentID != nil,
            hasData: body?.data?.isEmpty == false,
            parts: parts.map(\.shape)
        )
    }

    /// The decoded text of the first part of this type.
    func text(_ type: String) -> String? {
        if mimeType == type, var encoded = body?.data {
            encoded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            return Data(base64Encoded: encoded).map { String(decoding: $0, as: UTF8.self) }
        }
        return parts.lazy.compactMap { $0.text(type) }.first
    }
}

private actor SeenMessages {
    private var ids = Set<String>()
    func add(_ new: [String]) { ids.formUnion(new) }
    func contains(_ id: String) -> Bool { ids.contains(id) }
}

final class GmailAcceptance {
    /// The file every message with an attachment carries, compared byte for byte.
    private struct Content {
        let marker: String
        let file: Data
        var pictureID: String?
    }

    private static let olderMessages = 52
    private static let picture = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private let reporter: Reporter
    private let google: LiveGoogleSignIn
    private let tag: String
    private let budget: SendBudget
    private let workDirectory: URL
    private let account: LiveGmailAccount
    /// Files messages like another mail app would, without sending them.
    private let otherApp: LiveMailAccount
    private let witness: GmailWitness
    private let source: MailSourceID
    private var connected: GmailConnectedAccount
    private var folders: [Folder]
    /// Subject and expected copies of everything the run sent or withdrew.
    private var submitted: [(subject: String, copies: Int)] = []
    private var draftIDs = Set<String>()
    private var labelID: String?

    private var backend: GmailAPIBackend { connected.backend }

    static func run(
        reporter: Reporter, google: LiveGoogleSignIn, tag: String, budget: SendBudget, workDirectory: URL
    ) async {
        URLProtocol.registerClass(NetworkSwitch.self)
        let session: GmailAcceptance
        do {
            session = try await GmailAcceptance(reporter, google, tag, budget, workDirectory)
            reporter.pass("daily driver: add the account")
        } catch {
            reporter.fail("daily driver: add the account", error)
            return
        }
        await session.run()
    }

    private init(
        _ reporter: Reporter, _ google: LiveGoogleSignIn, _ tag: String, _ budget: SendBudget, _ workDirectory: URL
    ) async throws {
        self.reporter = reporter
        self.google = google
        self.tag = tag
        self.budget = budget
        self.workDirectory = workDirectory
        account = LiveGmailAccount(google: google, supportURL: workDirectory.appendingPathComponent("daily-driver"))
        otherApp = try LiveMailAccount(google)
        witness = try await GmailWitness(accessToken: google.accessToken, tag: tag)
        connected = try await account.connect()
        source = MailSourceID(accountID: connected.account.id, mailboxID: connected.account.id)
        folders = try await connected.backend.folders()
        for role in [FolderRole.inbox, .drafts, .allMail] {
            _ = try folder(role)
        }
    }

    private func run() async {
        let arrival = await value("mail: a new message is noticed without a refresh") { try await self.noticeNewMail() }
        let content = Content(marker: word("formatted"), file: Self.randomFile(), pictureID: "picture-\(word("cid"))")
        let parent = await value("compose: a formatted message with a picture and a file arrives once, with one Sent copy") {
            try await self.sendFormatted(content)
        }
        if let parent {
            await step("read: the text, the inline picture and the downloaded file are intact") {
                try await self.checkContent(of: parent, content)
            }
            await step("compose: a reply stays in the conversation") { try await self.reply(to: parent) }
            await step("compose: a forward carries the file") { try await self.forward(parent) }
            await step("search: finds the message by subject and text, and nothing for an unused word") {
                try await self.search(for: parent, marker: content.marker)
            }
        } else {
            skip(["compose: reply", "compose: forward", "read: content", "search"], "the first message never arrived")
        }
        if let arrival {
            await step("compose: a reply to all stays in the conversation") {
                try await self.reply(to: self.header(arrival, in: .inbox), toAll: true)
            }
        }
        await step("drafts: a formatted draft opens on another device and stays one draft when edited") {
            try await self.editDraftElsewhere()
        }
        await step("Send Later: goes out once") { try await self.sendLater() }
        await step("Send Later: a cancelled message never goes out") { try await self.cancelSendLater() }
        if let arrival {
            await step("organize: read, flag and archive reach Gmail") { try await self.organize(arrival) }
            await step("offline: changes wait and reach Gmail once") { try await self.changeOffline(arrival) }
        } else {
            skip(["compose: reply to all", "organize", "offline changes"], "no message was noticed")
        }
        if let parent {
            await step("relaunch: folders, messages, text and file open without network") {
                try await self.relaunchOffline(parent, content)
            }
            await step("sign-in: a revoked sign-in is reported and keeps cached mail readable") {
                try await self.revokeSignIn(parent, content)
            }
        } else {
            skip(["relaunch", "sign-in: revoked"], "the first message never arrived")
        }
        await step("sign-in: a wrong token cannot add the account") { try await self.addWithWrongToken() }
        await step("mailbox: older pages load without gaps or repeats") { try await self.loadOlderPages() }
        await step("fact: what messages.trash does to a draft") { try await self.trashDraft() }
        await step("fact: how a draft shows an attached message") { try await self.attachMessage() }
        await step("compose: counts are unchanged at the end") {
            var problems: [String] = []
            for (subject, copies) in self.submitted {
                problems += try await self.problems(with: subject, expecting: copies)
            }
            guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
        }
        await reporter.step("daily driver: cleanup") { try await self.cleanUp() }
        await backend.disconnect()
        await otherApp.disconnect()
        await reporter.step("account: removing it leaves a second account untouched") { try await self.removeAccount() }
    }

    // MARK: Mail

    private func noticeNewMail() async throws -> String {
        let events = backend.subscribeToChanges()
        let noticed = SeenMessages()
        let listener = Task {
            for await event in events {
                if case .messagesAdded(_, let ids) = event { await noticed.add(ids) }
            }
        }
        defer { listener.cancel() }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let subject = "\(tag) arrival"
        try await file(subject, in: "INBOX")
        // Its connection would sit idle until the older pages are filed, long enough for Gmail to drop it.
        await otherApp.disconnect()
        guard try await poll(60, { try await self.reading { try await self.witness.messages(subject).count == 1 } }),
              let id = try await reading({ try await self.witness.messages(subject).first?.id })
        else { throw SmokeError("Gmail does not show the new message") }
        guard try await poll(90, every: 1, { await noticed.contains(id) }) else {
            throw SmokeError("Brev did not announce the message within 90 s")
        }
        _ = try await reading { try await self.header(id, in: .inbox) }
        return id
    }

    private func sendFormatted(_ content: Content) async throws -> MessageHeader {
        var draft = makeDraft("formatted")
        draft.htmlBody = html(content.marker) + "<p><img src=\"cid:\(content.pictureID ?? "")\" alt=\"dot\"></p>"
        let picture = try await backend.stageInlineAttachment(
            draftID: draft.id, contentID: content.pictureID ?? "", filename: "brev-smoke.png",
            mimeType: "image/png", data: Self.picture
        )
        draft.attachmentIDs = try await [picture, attach(content.file, to: draft)]
        return try await send(draft)
    }

    private func checkContent(of header: MessageHeader, _ content: Content) async throws {
        let body = try await backend.body(for: header.id)
        guard body.html?.contains(content.marker) == true, body.html?.contains("<strong>") == true,
              body.html?.contains("<li>") == true, body.plainText?.contains(content.marker) == true
        else { throw SmokeError("the text or its formatting changed on the way") }
        let expected = content.pictureID == nil ? 1 : 2
        guard body.attachments.count == expected else {
            throw SmokeError("the message has \(body.attachments.count) attachments, expected \(expected)")
        }
        guard let file = body.attachments.first(where: { !$0.isInline }), file.name == "brev-smoke.bin",
              try await SHA256.hash(data: backend.downloadAttachment(file)) == SHA256.hash(data: content.file)
        else { throw SmokeError("the attachment changed on the way") }
        guard let pictureID = content.pictureID else { return }
        guard body.html?.contains("cid:\(pictureID)") == true,
              let picture = body.attachments.first(where: \.isInline), picture.contentID == pictureID,
              try await backend.downloadAttachment(picture) == Self.picture
        else { throw SmokeError("the inline picture changed on the way") }
    }

    private func reply(to parent: MessageHeader, toAll: Bool = false) async throws {
        var draft = makeDraft("reply", subject: "Re: \(parent.subject)")
        draft.threadID = parent.threadID
        draft.inReplyToMessageID = parent.rfcMessageID
        if toAll { draft.cc = [Correspondent(email: google.email)] }
        let reply = try await send(draft)
        guard reply.threadID == parent.threadID else { throw SmokeError("the reply started a new conversation") }
        try await requireAncestor(parent, of: reply, isReply: true)
    }

    private func forward(_ parent: MessageHeader) async throws {
        let content = Content(marker: word("forward"), file: Self.randomFile())
        var draft = makeDraft("forward", subject: "Fwd: \(parent.subject)")
        draft.htmlBody = html(content.marker)
        draft.forwardedMessageID = parent.rfcMessageID
        draft.attachmentIDs = try await [attach(content.file, to: draft)]
        let forward = try await send(draft)
        try await requireAncestor(parent, of: forward, isReply: false)
        try await checkContent(of: forward, content)
    }

    private func requireAncestor(_ parent: MessageHeader, of child: MessageHeader, isReply: Bool) async throws {
        func bare(_ value: String) -> String { value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")) }
        guard let ancestor = parent.rfcMessageID.map(bare), let message = try await witness.message(child.id) else {
            throw SmokeError("Gmail does not show the message or its parent's Message-ID")
        }
        if isReply, message.header("In-Reply-To").map(bare) != ancestor {
            throw SmokeError("In-Reply-To does not name the original message")
        }
        guard message.header("References")?.contains(ancestor) == true else {
            throw SmokeError("References does not name the original message")
        }
    }

    private func search(for message: MessageHeader, marker: String) async throws {
        for query in [
            SearchQuery(subject: message.subject, execution: .serverOnly),
            SearchQuery(text: marker, execution: .serverOnly)
        ] {
            let found = try await poll(90, every: 5) {
                try await self.backend.search(query).contains { $0.id == message.id }
            }
            guard found else { throw SmokeError("search does not find the message") }
        }
        guard try await backend.search(SearchQuery(text: word("unused"), execution: .serverOnly)).isEmpty else {
            throw SmokeError("search returns messages for a word that no message contains")
        }
    }

    // MARK: Drafts and Send Later

    private func editDraftElsewhere() async throws {
        let content = Content(marker: word("draft"), file: Self.randomFile())
        var draft = makeDraft("other device")
        draft.htmlBody = html(content.marker)
        draft.attachmentIDs = try await [attach(content.file, to: draft)]
        let draftID = try await save(draft)

        let device = LiveGmailAccount(google: google, supportURL: workDirectory.appendingPathComponent("second-device"))
        let other = try await device.connect().backend
        do {
            // The way the app opens a row in Drafts that it has never edited.
            guard let row = try await other.messages(in: folder(.drafts), pageToken: nil).headers
                .first(where: { $0.subject == draft.subject }),
                try await other.remoteDraftID(forMessageID: row.id, sourceID: source) == draftID,
                var reopened = try await other.draft(for: draftID)
            else { throw SmokeError("the other device cannot open the draft") }
            let files = try await other.localDraftAttachments(for: reopened)
            guard reopened.htmlBody.contains(content.marker), reopened.htmlBody.contains("<strong>"),
                  reopened.htmlBody.contains("<li>"), files.map(\.data) == [content.file]
            else { throw SmokeError("the draft lost text, formatting or its file") }
            let addition = word("edited")
            reopened.htmlBody += "<p>\(addition)</p>"
            guard try await other.save(draft: reopened).remoteID == draftID else {
                throw SmokeError("saving the edit created another draft")
            }
            var stored: [GmailMessage] = []
            _ = try await poll(30) {
                stored = try await self.witness.messages(draft.subject)
                return stored.count == 1 && stored[0].labelIDs.contains("DRAFT")
            }
            guard stored.count == 1, let id = stored.first?.id, stored.first?.labelIDs.contains("DRAFT") == true else {
                throw SmokeError("Gmail stores \(stored.count) versions of the draft, expected 1")
            }
            let html = try await witness.message(id, format: .full)?.payload?.text("text/html")
            guard html?.contains(addition) == true, html?.contains(content.marker) == true else {
                throw SmokeError("Gmail does not have the edited text")
            }
            try await other.discard(draftID: reopened.id)
            guard try await poll(30, { try await self.witness.messages(draft.subject).isEmpty }) else {
                throw SmokeError("the discarded draft is still on the server")
            }
        } catch {
            await other.disconnect()
            throw error
        }
        await other.disconnect()
    }

    private func sendLater() async throws {
        let service = try scheduling()
        var draft = makeDraft("later")
        draft.scheduledFor = Date().addingTimeInterval(15)
        submitted.append((draft.subject, 1))
        try budget.spend()
        let result = try await backend.send(draft: draft)
        guard result.scheduledFor != nil, service.pendingScheduledSends().contains(where: { $0.draftID == draft.id }) else {
            throw SmokeError("the message was not scheduled")
        }
        guard try await witness.messages(draft.subject).isEmpty else {
            throw SmokeError("the message went out before it was due")
        }
        try await Task.sleep(nanoseconds: 17_000_000_000)
        // Two triggers at the same time, as when the poller and a refresh overlap.
        async let first: Void = service.deliverDueScheduledSends()
        async let second: Void = service.deliverDueScheduledSends()
        _ = await (first, second)
        guard try await poll(60, { !service.pendingScheduledSends().contains { $0.draftID == draft.id } }) else {
            throw SmokeError("the message is still scheduled 60 s after it was due")
        }
        try await requireDelivery(draft.subject)
    }

    private func cancelSendLater() async throws {
        let service = try scheduling()
        var draft = makeDraft("withdrawn")
        draft.scheduledFor = Date().addingTimeInterval(15)
        submitted.append((draft.subject, 0))
        _ = try await backend.send(draft: draft)
        guard let entry = service.pendingScheduledSends().first(where: { $0.draftID == draft.id }) else {
            throw SmokeError("the message was not scheduled")
        }
        guard let returned = try await service.cancelScheduledSend(id: entry.id), returned.subject == draft.subject else {
            throw SmokeError("cancelling did not return the draft")
        }
        try await Task.sleep(nanoseconds: 17_000_000_000)
        await service.deliverDueScheduledSends()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let problems = try await problems(with: draft.subject, expecting: 0)
        guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
        try await backend.discard(draftID: draft.id)
    }

    // MARK: Changes to mail

    private func organize(_ id: String) async throws {
        try await backend.setRead(true, for: [id])
        try await requireLabels(id, without: ["UNREAD"])
        try await backend.setFlagged(true, for: [id])
        try await requireLabels(id, with: ["STARRED"])
        try await backend.move(messageIDs: [id], to: folder(.allMail))
        try await requireLabels(id, with: ["STARRED"], without: ["INBOX", "TRASH", "SPAM"])
        try await backend.move(messageIDs: [id], to: folder(.inbox))
        try await backend.setRead(false, for: [id])
        try await requireLabels(id, with: ["INBOX", "UNREAD", "STARRED"])
    }

    /// Starts from an unread, flagged message in the Inbox.
    private func changeOffline(_ id: String) async throws {
        guard let outbox = backend.extensionService(OutboxManaging.self) else {
            throw SmokeError("the backend offers no offline queue")
        }
        try await requireLabels(id, with: ["INBOX", "UNREAD", "STARRED"])
        NetworkSwitch.isOff = true
        do {
            defer { NetworkSwitch.isOff = false }
            try await backend.setRead(true, for: [id])
            try await backend.setFlagged(false, for: [id])
            try await backend.move(messageIDs: [id], to: folder(.allMail))
            let waiting = await outbox.pendingMutations().count
            guard waiting == 3 else { throw SmokeError("\(waiting) changes wait, expected 3") }
        }
        // Two triggers at the same time, as when the network returns and the user presses Retry.
        async let first: Void = backend.replayOfflineMutations()
        async let second: Void = backend.replayOfflineMutations()
        _ = await (first, second)
        guard try await poll(30, { await outbox.pendingMutations().isEmpty }) else {
            throw SmokeError("changes still wait after the reconnect")
        }
        try await requireLabels(id, without: ["INBOX", "UNREAD", "STARRED"])
        guard await backend.replayConflicts(for: source).isEmpty else { throw SmokeError("the sync reported a conflict") }
        // A change made elsewhere afterwards must survive the next sync.
        _ = try await witness.client.modifyMessageLabels(id: id, addLabelIDs: ["STARRED"], removeLabelIDs: [])
        await backend.replayOfflineMutations()
        try await refresh()
        try await requireLabels(id, with: ["STARRED"], without: ["INBOX", "UNREAD"])
    }

    // MARK: Relaunch, sign-in and removal

    private func relaunchOffline(_ message: MessageHeader, _ content: Content) async throws {
        await backend.disconnect()
        NetworkSwitch.isOff = true
        do {
            defer { NetworkSwitch.isOff = false }
            try await relaunch()
            guard try await !backend.folders().isEmpty else { throw SmokeError("no folders without network") }
            _ = try await header(message.id, in: .inbox)
            try await checkContent(of: message, content)
        }
        try await refresh()
        try await requireHealth(.healthy)
    }

    /// A new connector on the stores the previous one left behind.
    private func relaunch() async throws {
        let device = LiveGmailAccount(
            google: google, supportURL: account.supportURL,
            configurationStore: account.configurationStore, tokenStore: account.tokenStore
        )
        guard let restored = try await device.connector.restore(connected.account) else {
            throw SmokeError("the account was not restored")
        }
        connected = restored
    }

    private func revokeSignIn(_ message: MessageHeader, _ content: Content) async throws {
        await backend.disconnect()
        try await account.tokenStore.setToken(
            Token(accessToken: "", refreshToken: "revoked-refresh-token", expiresAt: .distantPast), for: connected.account.id
        )
        var problem: (any Error)?
        do {
            try await relaunch()
            try await requireHealth(.authenticationRequired)
            _ = try await header(message.id, in: .inbox)
            try await checkContent(of: message, content)
        } catch { problem = error }
        // Sign in again, as the user would, also when the check failed: the remaining steps need the account.
        await backend.disconnect()
        connected = try await account.connect()
        if let problem { throw problem }
        try await refresh()
        try await requireHealth(.healthy)
        _ = try await header(message.id, in: .inbox)
    }

    private func addWithWrongToken() async throws {
        let wrong = LiveGoogleSignIn(
            clientID: google.clientID, clientSecret: google.clientSecret, refreshToken: "wrong-refresh-token",
            accessToken: "wrong-access-token", expiresAt: google.expiresAt, grantedScopes: google.grantedScopes,
            subject: google.subject, email: google.email
        )
        let device = LiveGmailAccount(google: wrong, supportURL: workDirectory.appendingPathComponent("wrong-token"))
        do {
            _ = try await device.connect()
        } catch MailBackendError.authenticationRequired {
            guard await device.tokenStore.token(for: connected.account.id) == nil else {
                throw SmokeError("the rejected token was kept")
            }
            return
        }
        throw SmokeError("the account was added with a wrong token")
    }

    private func removeAccount() async throws {
        let id = connected.account.id
        let store = try SQLiteGmailAccountStore(databaseURL: account.storeURL, cipher: .processEphemeral)
        let configuration = GoogleOAuthAccountConfiguration(
            subject: "brev-live-second-account", email: "second@example.invalid", platform: .macOS
        )
        let second = configuration.accountID
        let token = Token(accessToken: "second-access", refreshToken: "second-refresh", expiresAt: .distantFuture)
        // In this tool's own preferences, never the app's.
        let queue = OfflineMutationQueueStorage.queue(accountID: second)
        try await queue.removeAll()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: second,
            state: GmailAccountState(accountID: second, emailAddress: configuration.email, historyID: "1"),
            labels: [GmailLabel(id: "INBOX", name: "INBOX", type: "system")],
            messages: [GmailMessage(id: "second-message", threadID: "second-thread", labelIDs: ["INBOX"])]
        ))
        try await store.storeBody(MessageBody(messageID: "second-message", plainText: "kept"), accountID: second)
        try await account.tokenStore.setToken(token, for: second)
        try await account.configurationStore.setConfiguration(configuration)
        try await queue.enqueue(PendingMutation(kind: .setRead(true), messageIDs: ["second-message"]))
        guard try await !store.messages(accountID: id).isEmpty else { throw SmokeError("there is no local mail to remove") }

        try await account.connector.remove(accountID: id)

        guard try await store.accountState(accountID: id) == nil, try await store.messages(accountID: id).isEmpty,
              try await store.labels(accountID: id).isEmpty, await account.tokenStore.token(for: id) == nil,
              await account.configurationStore.configuration(for: id) == nil
        else { throw SmokeError("the removed account left data behind") }
        guard try await store.messages(accountID: second).map(\.id) == ["second-message"],
              try await store.labels(accountID: second).map(\.id) == ["INBOX"],
              try await store.cachedBody(accountID: second, messageID: "second-message")?.plainText == "kept",
              await account.tokenStore.token(for: second) == token,
              await account.configurationStore.configuration(for: second) == configuration,
              try await queue.pending().map(\.messageIDs) == [["second-message"]]
        else { throw SmokeError("the second account lost data") }
        try await queue.removeAll()
    }

    // MARK: Older pages

    private func loadOlderPages() async throws {
        let label = try await backend.createFolder(name: "\(tag) older", parentID: nil)
        labelID = label.id
        let subjects = Set((1 ... Self.olderMessages).map { "\(tag) older \($0)" })
        for subject in subjects.sorted() {
            try await file(subject, in: label.name)
        }
        guard try await poll(60, { try await self.witness.subjects().isSuperset(of: subjects) }) else {
            throw SmokeError("Gmail does not show every filed message")
        }
        try await refresh()
        var pages: [[MessageHeader]] = []
        var pageToken: String?
        repeat {
            let page = try await backend.messages(in: label, pageToken: pageToken)
            pages.append(page.headers)
            pageToken = page.nextPageToken
        } while pageToken != nil && pages.count < 5
        let headers = pages.flatMap { $0 }
        guard pages.count > 1, pages[0].count < subjects.count else {
            throw SmokeError("everything came in one page")
        }
        guard headers.count == subjects.count, Set(headers.map(\.id)).count == headers.count,
              Set(headers.map(\.subject)) == subjects
        else { throw SmokeError("\(headers.count) of \(subjects.count) messages were listed, or some twice") }
    }

    // MARK: Facts

    private func trashDraft() async throws {
        let draftID = try await save(makeDraft("trashed draft"))
        guard let id = try await witness.client.getDraft(id: draftID).message?.id else { throw SmokeError("no draft message") }
        _ = try await witness.client.trashMessage(id: id)
        // Lists can trail a change. A stale one would record the wrong fact.
        try await Task.sleep(nanoseconds: 10_000_000_000)
        try await reporter.fact("messages.trash on a draft: \(draftState(draftID, messageID: id))")
        _ = try await witness.client.untrashMessage(id: id)
        try await Task.sleep(nanoseconds: 10_000_000_000)
        try await reporter.fact("messages.untrash on that draft: \(draftState(draftID, messageID: id))")
    }

    private func draftState(_ draftID: String, messageID: String) async throws -> String {
        var isListed = false
        var pageToken: String?
        repeat {
            let page = try await witness.client.listDrafts(maxResults: 500, pageToken: pageToken)
            isListed = isListed || page.drafts.contains { $0.id == draftID }
            pageToken = page.nextPageToken
        } while pageToken != nil && !isListed
        let answer: String
        do {
            _ = try await witness.client.getDraft(id: draftID)
            answer = "200"
        } catch GmailAPIError.httpFailure(let status) { answer = "\(status)" }
        let labels = try await witness.message(messageID, format: .minimal)?.labelIDs ?? []
        // Only Gmail's own labels, which are the same in every account.
        let system = labels.filter { ["DRAFT", "TRASH", "INBOX", "SENT", "UNREAD", "SPAM"].contains($0) }.sorted()
        return "drafts.list=\(isListed ? "yes" : "no") drafts.get=\(answer) labels=\(system.joined(separator: ","))"
    }

    /// Once as Brev writes it, and once as other apps do: the attached message as plain text between boundaries.
    private func attachMessage() async throws {
        let attached = Data("""
        From: \(google.email)\r
        To: \(google.email)\r
        Subject: attached\r
        MIME-Version: 1.0\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Attached text\r

        """.utf8)
        var draft = makeDraft("attached message")
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: draft.id, data: attached, filename: "attached.eml", mimeType: "message/rfc822"
        )]
        try await reporter.fact("attached message, written by Brev: \(shape(ofDraft: save(draft)))")

        let raw = """
        From: \(google.email)\r
        To: \(google.email)\r
        Subject: \(tag) attached message elsewhere\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="brev-smoke"\r
        \r
        --brev-smoke\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>Brev live test</p>\r
        --brev-smoke\r
        Content-Type: message/rfc822; name="attached.eml"\r
        Content-Disposition: attachment; filename="attached.eml"\r
        \r
        \(String(decoding: attached, as: UTF8.self))--brev-smoke--\r

        """
        let draftID = try await witness.client.createDraft(rawMIME: raw).id
        draftIDs.insert(draftID)
        try await reporter.fact("attached message, written by another app: \(shape(ofDraft: draftID))")
    }

    private func shape(ofDraft draftID: String) async throws -> String {
        guard let id = try await witness.client.getDraft(id: draftID).message?.id,
              let shape = try await witness.message(id, format: .full)?.payload?.shape
        else { throw SmokeError("Gmail returned no payload") }
        guard shape.part(ofType: "message/rfc822") != nil else { return "no message/rfc822 part in \(shape.description)" }
        return shape.description
    }

    // MARK: Cleanup

    /// Goes on for a while after a failure: a rate limit stops every Gmail call for 30 s.
    private func cleanUp() async throws {
        NetworkSwitch.isOff = false
        var removed = 0
        var problems: [String] = []
        _ = try await poll(120, every: 15) {
            problems = await self.removeOwned(&removed)
            return problems.isEmpty
        }
        guard problems.isEmpty else { throw SmokeError(Set(problems).sorted().joined(separator: "; ")) }
        print("INFO daily driver: removed \(removed) message(s) of this run, 0 left")
    }

    /// Removes what the run created, by the IDs it captured, and returns what is still there.
    private func removeOwned(_ removed: inout Int) async -> [String] {
        var problems: [String] = []
        /// True once the target is gone, also when it already was, as a sent draft is.
        func attempt(_ name: String, _ body: () async throws -> Void) async -> Bool {
            do { try await body() } catch GmailAPIError.httpFailure(statusCode: 404) {
            } catch {
                problems.append("\(name): \(error.localizedDescription)")
                return false
            }
            return true
        }
        // A message that is still waiting would go out after the cleanup.
        if let service = backend.extensionService(ScheduledSendEditing.self) {
            for entry in service.pendingScheduledSends() {
                _ = await attempt("Send Later") { _ = try await service.cancelScheduledSend(id: entry.id) }
            }
        }
        await backend.extensionService(OutboxManaging.self)?.discardAllMutations()
        for id in draftIDs where await attempt("draft", { try await self.witness.client.deleteDraft(id: id) }) {
            draftIDs.remove(id)
        }
        do {
            for id in try await witness.ownedIDs() where await attempt("message", { try await self.witness.delete(id) }) {
                removed += 1
            }
            // Catches a message that arrived while the others were being removed.
            let left = try await witness.ownedIDs().count
            if left > 0 { problems.append("\(left) message(s) of this run are still on the server") }
        } catch { problems.append("messages: \(error.localizedDescription)") }
        if let id = labelID, await attempt("label", { try await self.witness.client.deleteLabel(id: id) }) { labelID = nil }
        return problems
    }

    // MARK: Helpers

    /// A word no other mail contains, so that search and content checks can only match this run.
    private func word(_ prefix: String) -> String { "\(prefix)\(UUID().uuidString.prefix(8).lowercased())" }

    private static func randomFile() -> Data { Data((0 ..< 6000).map { _ in UInt8.random(in: .min ... .max) }) }

    private func html(_ marker: String) -> String {
        "<p>Brev live test <strong>\(marker)</strong></p><ul><li>first</li><li>second</li></ul>"
    }

    private func makeDraft(_ label: String, subject: String? = nil) -> Draft {
        Draft(
            id: UUID().uuidString, to: [Correspondent(email: google.email)],
            subject: subject ?? "\(tag) \(label)", htmlBody: html(word("text"))
        )
    }

    private func attach(_ data: Data, to draft: Draft) async throws -> String {
        try await backend.uploadAttachment(
            draftID: draft.id, data: data, filename: "brev-smoke.bin", mimeType: "application/octet-stream"
        )
    }

    private func file(_ subject: String, in folderPath: String) async throws {
        let sender = Correspondent(email: google.email)
        try await otherApp.file(
            MIMEMessageBuilder(draft: makeDraft("", subject: subject), from: sender, attachments: []).build(),
            in: folderPath
        )
    }

    private func save(_ draft: Draft) async throws -> String {
        guard let id = try await backend.save(draft: draft).remoteID else { throw SmokeError("the draft was not saved in Gmail") }
        draftIDs.insert(id)
        return id
    }

    /// Saves the draft like the composer does, sends it, and requires one message with one Sent copy and no draft.
    private func send(_ draft: Draft) async throws -> MessageHeader {
        var saved = draft
        saved.remoteID = try await save(draft)
        submitted.append((draft.subject, 1))
        try budget.spend()
        let result = try await backend.send(draft: saved)
        try await requireDelivery(draft.subject, warnings: result.warnings.map(\.rawValue))
        guard let id = try await witness.messages(draft.subject).first?.id else { throw SmokeError("the message is gone") }
        try await refresh()
        return try await header(id, in: .inbox)
    }

    /// Gmail can show the draft for a moment after the send. A copy too many also fails the recount at the end.
    private func requireDelivery(_ subject: String, warnings: [String] = []) async throws {
        var problems: [String] = []
        _ = try await poll(120) {
            problems = try await self.problems(with: subject, expecting: 1)
            return problems.isEmpty
        }
        problems += warnings.map { "the send returned the warning \($0)" }
        guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
    }

    /// Mail to oneself is one message with both the Inbox and the Sent label.
    private func problems(with subject: String, expecting copies: Int) async throws -> [String] {
        let messages = try await witness.messages(subject)
        func count(_ labels: Set<String>) -> Int { messages.filter { !labels.isDisjoint(with: $0.labelIDs) }.count }
        let observation = DeliveryObservation(
            delivered: count(["INBOX", "SPAM"]), sent: count(["SENT"]), drafts: count(["DRAFT"]),
            damage: messages.count == copies ? [] : ["Gmail stores \(messages.count) messages, expected \(copies)"]
        )
        return observation.problems(expecting: copies)
    }

    /// Twice, because the first may join a pass that is under way. That one can miss the newest change, or fail
    /// because it began without network.
    private func refresh() async throws {
        try? await backend.refreshMailbox(for: source)
        try await backend.refreshMailbox(for: source)
    }

    private func requireLabels(_ id: String, with present: Set<String> = [], without absent: Set<String> = []) async throws {
        let matches = try await poll(20, every: 2) {
            let labels = try await self.witness.labels(id)
            return present.isSubset(of: labels) && absent.isDisjoint(with: labels)
        }
        guard matches else {
            throw SmokeError("Gmail does not show the change (with \(present.sorted()), without \(absent.sorted()))")
        }
    }

    private func requireHealth(_ expected: SyncHealthState) async throws {
        guard try await poll(60, every: 2, { await self.backend.syncHealth(for: self.source).state == expected }) else {
            throw await SmokeError(
                "the account shows \(backend.syncHealth(for: source).state.rawValue), expected \(expected.rawValue)"
            )
        }
    }

    private func folder(_ role: FolderRole) throws -> Folder {
        guard let folder = folders.first(where: { $0.role == role }) else { throw SmokeError("no \(role.rawValue) folder") }
        return folder
    }

    private func header(_ id: String, in role: FolderRole) async throws -> MessageHeader {
        guard let header = try await backend.messages(in: folder(role), pageToken: nil).headers.first(where: { $0.id == id })
        else { throw SmokeError("Brev does not list the message in \(role.rawValue)") }
        return header
    }

    private func scheduling() throws -> any ScheduledSendEditing {
        guard let service = backend.extensionService(ScheduledSendEditing.self) else {
            throw SmokeError("the backend offers no Send Later service")
        }
        return service
    }

    private func value<Value>(_ name: String, _ body: @escaping () async throws -> Value) async -> Value? {
        var value: Value?
        await step(name) { value = try await body() }
        return value
    }

    /// Repeats a read that Gmail refused because of too many requests, and says so. Never use it for a change or a send.
    private func reading<Value>(_ body: () async throws -> Value) async throws -> Value {
        for _ in 0 ..< 2 {
            do { return try await body() } catch let error as GmailAPIError {
                guard case .quotaExceeded = error, error.isRetryable else { throw error }
                reporter.fact("Gmail refused a read because of too many requests; tried again after 35 s")
                try await Task.sleep(nanoseconds: 35_000_000_000)
            }
        }
        return try await body()
    }

    /// A rate limit or an outage stops every Gmail call for a while. Wait it out, or it fails all the steps after this one.
    private func step(_ name: String, _ body: () async throws -> Void) async {
        guard await !reporter.step(name, body) else { return }
        _ = try? await poll(90, every: 5) {
            do {
                try await self.backend.refreshMailbox(for: self.source)
                _ = try await self.witness.client.getProfile()
                return true
            } catch { return false }
        }
    }

    private func skip(_ names: [String], _ reason: String) {
        for name in names {
            reporter.skip(name, reason)
        }
    }
}
