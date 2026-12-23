import BrevBackend
import BrevGmail
import BrevMail
import BrevSettings
import Foundation

// Built by sign-in-live-evidence.sh. Connects a Gmail API account and an IMAP
// account the way the app does, mails them synthetic sign-in messages and
// prints one verdict per case. Never prints a code, link, address or header.

/// A delivered message as the receiving backend knows it.
struct Arrival {
    let id: String
    let inSpam: Bool
}

protocol SignInReceiver {
    associatedtype Backend: MailBackend & SignInTrustAssessing
    var provider: String { get }
    var address: String { get }
    var backend: Backend { get }
    /// The `authserv-id` this account's server writes, for the forged copies.
    var receivingServer: String { get }
    /// Looks for the message in Inbox and Spam after a refresh.
    func find(_ message: SignInMessage) async throws -> Arrival?
    func headers(of id: String) async throws -> [(name: String, value: String)]
    /// Moves the message and returns its new ID.
    func move(_ message: SignInMessage, id: String, to role: FolderRole) async throws -> String
    /// Delivers `message` while Brev is not watching, and assesses it on a new connection.
    func assessAfterReconnect(_ message: SignInMessage, send: () async throws -> Void) async throws -> SignInTrustAssessment
    /// Removes this run's messages by the IDs or UIDs it captured. Returns how many.
    func removeMessages(_ messages: [SignInMessage]) async throws -> Int
}

/// Stands in for the sign-in panel and remembers what it was asked to show.
@MainActor
final class RecordingPresenter: SignInCodePresenting {
    private(set) var shown: [String: SignInCodePresentation.Content] = [:]

    func present(_ presentation: SignInCodePresentation) { shown[presentation.messageID] = presentation.content }
    func dismiss(accountID _: String) {}
}

/// Feeds a backend's own events to the controller the app uses.
@MainActor
final class NoticeWatcher {
    private let presenter = RecordingPresenter()
    private let controller: SignInCodeArrivalController
    private var task: Task<Void, Never>?
    let isOffered: Bool

    init(_ backend: any MailBackend) {
        var settings = SignInCodeSettings()
        settings.setAccountOverride(accountID: backend.account.id, codesEnabled: true, linksEnabled: true)
        controller = SignInCodeArrivalController(settings: { settings }, presenter: presenter)
        isOffered = backend.extendedCapabilities.contains(.trustedSignInAssessment)
        let events = backend.subscribeToChanges()
        task = Task { [controller] in
            for await event in events {
                controller.handle(event, from: backend)
            }
        }
    }

    /// Whether a notice appeared, or `nil` when the account does not offer notices.
    func noticeShown(for id: String, message: SignInMessage, wait: TimeInterval) async throws -> Bool? {
        guard isOffered else { return nil }
        guard try await poll(wait, every: 1, { presenter.shown[id] != nil }) else { return false }
        let matches = switch presenter.shown[id] {
        case .code(let code): !message.isLink && code == message.secret
        case .link(let destination, _): message.isLink && destination == message.secret
        case nil: false
        }
        guard matches else { throw SmokeError("the notice does not hold the code or link from the message") }
        return true
    }

    func stop() { task?.cancel() }
}

struct AccessTokenProvider: GmailAccessTokenProvider {
    let connector: GmailAccountConnector
    let accountID: String

    func accessToken() async throws -> String { try await connector.accessToken(for: accountID) }
}

struct GmailReceiver: SignInReceiver {
    let provider = "gmail-api"
    let receivingServer = "mx.google.com"
    let account: LiveGmailAccount
    let connected: GmailConnectedAccount
    let client: GmailAPIClient
    let inbox: Folder
    let trash: Folder

    var address: String { account.email }
    var backend: GmailAPIBackend { connected.backend }

    init(_ account: LiveGmailAccount) async throws {
        self.account = account
        connected = try await account.connect()
        client = GmailAPIClient(transport: GmailAPITransport(accessTokenProvider: AccessTokenProvider(
            connector: account.connector, accountID: connected.account.id
        )))
        let folders = try await connected.backend.folders()
        guard let inbox = folders.first(where: { $0.role == .inbox }),
              let trash = folders.first(where: { $0.role == .trash })
        else { throw SmokeError("the Gmail account has no Inbox or Trash") }
        self.inbox = inbox
        self.trash = trash
        try await connected.backend.refresh(folder: inbox)
    }

    /// IDs on the server for this exact Message-ID and subject.
    private func serverIDs(messageID: String, subject: String) async throws -> [(id: String, labels: Set<String>)] {
        let query = "rfc822msgid:" + messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        let page = try await client.listMessages(maxResults: 10, query: query, includeSpamTrash: true)
        var owned: [(id: String, labels: Set<String>)] = []
        for reference in page.messages {
            let details = try await client.getMessage(id: reference.id, format: .metadata, metadataHeaders: ["Subject"])
            guard details.payload?.headers.first(where: { $0.name.lowercased() == "subject" })?.value == subject else {
                throw SmokeScopeError.unverifiedTarget
            }
            owned.append((reference.id, Set(details.labelIDs)))
        }
        return owned
    }

    func find(_ message: SignInMessage) async throws -> Arrival? {
        guard let found = try await serverIDs(messageID: message.messageID, subject: message.subject)
            .first(where: { !$0.labels.isDisjoint(with: ["INBOX", "SPAM"]) })
        else { return nil }
        // The message must come through Brev's own sync, not through this lookup.
        try await backend.refresh(folder: inbox)
        return Arrival(id: found.id, inSpam: found.labels.contains("SPAM"))
    }

    func headers(of id: String) async throws -> [(name: String, value: String)] {
        try await client.getMessage(id: id, format: .metadata, metadataHeaders: ["Authentication-Results"])
            .payload?.headers.map { ($0.name, $0.value) } ?? []
    }

    func move(_: SignInMessage, id: String, to role: FolderRole) async throws -> String {
        switch role {
        case .spam: try await backend.setJunk(true, for: [id])
        case .inbox: try await backend.setJunk(false, for: [id])
        default: try await backend.move(messageIDs: [id], to: trash)
        }
        try await backend.refresh(folder: inbox)
        return id
    }

    func assessAfterReconnect(_ message: SignInMessage, send: () async throws -> Void) async throws -> SignInTrustAssessment {
        await backend.disconnect()
        // Google answers an expired history ID with 404, and Brev then lists the mailbox again.
        let expired = "1"
        let accountID = connected.account.id
        let store = try SQLiteGmailAccountStore(databaseURL: account.storeURL, cipher: .processEphemeral)
        try await store.apply(GmailStoreDelta(accountID: accountID, historyID: expired))
        try await send()
        var id = ""
        guard try await poll(300, every: 5, {
            id = try await serverIDs(messageID: message.messageID, subject: message.subject).first?.id ?? ""
            return !id.isEmpty
        }) else { throw SmokeError("the message did not arrive within 5 minutes") }
        guard let restored = try await account.connector.restore(connected.account)?.backend else {
            throw SmokeError("the Gmail account did not reconnect")
        }
        let listed = try await poll(120) {
            try await restored.refresh(folder: inbox)
            return try await store.message(accountID: accountID, messageID: id) != nil
        }
        let recovered = try await store.accountState(accountID: accountID)?.historyID != expired
        let assessment = await restored.signInTrustAssessment(for: id)
        await restored.disconnect()
        guard listed, recovered else { throw SmokeError("Brev did not list the mailbox again after the expired history ID") }
        return assessment
    }

    /// Sends prepared bytes and returns the Message-ID Gmail kept or assigned.
    func send(_ message: SignInMessage) async throws -> String {
        let sent = try await client.sendMessage(rawMIME: message.raw)
        let details = try await client.getMessage(id: sent.id, format: .metadata, metadataHeaders: ["Message-ID"])
        guard let messageID = details.payload?.headers.first(where: { $0.name.lowercased() == "message-id" })?.value else {
            throw SmokeError("the Sent copy has no Message-ID")
        }
        return messageID
    }

    func removeMessages(_ messages: [SignInMessage]) async throws -> Int {
        try await removeMessages(messages.map { ($0.messageID, $0.subject) })
    }

    func removeMessages(_ messages: [(messageID: String, subject: String)]) async throws -> Int {
        var removed = 0
        for message in messages {
            for owned in try await serverIDs(messageID: message.messageID, subject: message.subject) {
                _ = try await client.trashMessage(id: owned.id)
                removed += 1
            }
        }
        return removed
    }
}

final class IMAPReceiver: SignInReceiver {
    let provider = "imap"
    let account: LiveMailAccount
    let backend: IMAPSMTPBackend
    private let folders: [Folder]
    private let inbox: Folder
    /// Gmail may replace the Message-ID of a message it sends, so the real one is kept here. The key is
    /// the original Message-ID, because a case has the same subject in both directions.
    private(set) var fixtures: [String: IMAPSmokeFixture] = [:]
    private(set) var receivingServer: String

    var address: String { account.email }

    init(_ account: LiveMailAccount) async throws {
        guard let provenance = IMAPSignInReceiverProvenance(incomingHost: account.configuration.incoming.host),
              let server = provenance.trustedAuthServSuffixes.min()
        else { throw SmokeError("the IMAP host is not a public name, so Brev cannot trust its results") }
        self.account = account
        receivingServer = server
        backend = try await account.connect()
        folders = try await backend.folders()
        guard let inbox = folders.first(where: { $0.role == .inbox }) else { throw SmokeError("the IMAP account has no Inbox") }
        self.inbox = inbox
        // Later messages only count as new once Brev has listed the Inbox.
        _ = try await backend.messages(in: inbox, pageToken: nil)
        try await backend.refresh(folder: inbox)
    }

    func record(_ message: SignInMessage, sentAs messageID: String) {
        fixtures[message.messageID] = IMAPSmokeFixture(subject: message.subject, messageID: messageID)
    }

    private func locate(_ message: SignInMessage, in folder: Folder) async throws -> String? {
        try await backend.refresh(folder: folder)
        return try await backend.messages(in: folder, pageToken: nil).headers.first { $0.subject == message.subject }?.id
    }

    func find(_ message: SignInMessage) async throws -> Arrival? {
        if let id = try await locate(message, in: inbox) { return Arrival(id: id, inSpam: false) }
        guard let spam = folders.first(where: { $0.role == .spam }),
              let id = try await locate(message, in: spam)
        else { return nil }
        return Arrival(id: id, inSpam: true)
    }

    func headers(of id: String) async throws -> [(name: String, value: String)] {
        let source = try await backend.rawMessageData(for: id)
        let headers = AuthenticationResultsParser.parseRawHeaderFields(String(decoding: source, as: UTF8.self))
        // The first result names the server, which the forged copies must imitate.
        if let first = headers.first(where: { $0.name.lowercased() == "authentication-results" }),
           let server = AuthenticationResultsParser.parseHeader(first.value)?.authservID, server != SignInMessage.otherServer {
            receivingServer = server
        }
        return headers
    }

    func move(_ message: SignInMessage, id: String, to role: FolderRole) async throws -> String {
        guard let folder = folders.first(where: { $0.role == role }) else { throw SmokeError("no \(role.rawValue) folder") }
        switch role {
        case .spam: try await backend.setJunk(true, for: [id])
        case .inbox: try await backend.setJunk(false, for: [id])
        default: try await backend.move(messageIDs: [id], to: folder)
        }
        var moved: String?
        _ = try await poll(30) {
            moved = try await locate(message, in: folder)
            return moved != nil
        }
        guard let moved else { throw SmokeError("the message is not in the \(role.rawValue) folder") }
        return moved
    }

    func assessAfterReconnect(_ message: SignInMessage, send: () async throws -> Void) async throws -> SignInTrustAssessment {
        try await send()
        guard let fixture = fixtures[message.messageID] else { throw SmokeScopeError.unverifiedTarget }
        // Watch the server directly, so that only the new connection lists the message in Brev.
        guard try await poll(300, every: 5, { try await !account.copies(of: fixture, in: inbox.id).isEmpty }) else {
            throw SmokeError("the message did not arrive in Inbox within 5 minutes")
        }
        let cold = try await account.connect()
        try await cold.refresh(folder: inbox)
        let page = try await cold.messages(in: inbox, pageToken: nil)
        guard let id = page.headers.first(where: { $0.subject == message.subject })?.id else {
            throw SmokeError("the new connection did not list the message")
        }
        let assessment = await cold.signInTrustAssessment(for: id)
        await cold.disconnect()
        return assessment
    }

    func removeMessages(_ messages: [SignInMessage]) async throws -> Int {
        try await account.removeCopies(
            of: messages.map { fixtures[$0.messageID] ?? IMAPSmokeFixture(subject: $0.subject, messageID: $0.messageID) },
            folders: folders
        )
    }
}

/// Runs every case against one receiving account.
@MainActor
struct SignInEvidence<Receiver: SignInReceiver> {
    typealias Send = @MainActor (SignInMessage) async throws -> Void

    let reporter: Reporter
    let receiver: Receiver
    let run: String
    let allowForgedHeaders: Bool
    /// An address whose mail passes DMARC, and how to send from it.
    let trusted: (address: String, send: Send)
    /// An address whose mail does not pass DMARC. Optional.
    let failing: (address: String, send: Send)?

    /// Returns every message that may have reached a server.
    func perform() async -> (sent: [SignInMessage], needsReview: Bool) {
        let watcher = NoticeWatcher(receiver.backend)
        defer { watcher.stop() }
        var sent: [SignInMessage] = []
        var needsReview = false

        func record(_ verdict: SignInVerdict, latency: Int? = nil) {
            print(verdict.line(provider: receiver.provider, latency: latency))
            switch verdict.result {
            case .match: break
            case .review: needsReview = true
            case .mismatch: reporter.fail("\(verdict.signInCase.rawValue) \(receiver.provider)", "not the expected result")
            }
        }

        for signInCase in SignInCase.allCases where signInCase != .spam && signInCase != .trash {
            let name = "\(signInCase.rawValue) \(receiver.provider)"
            let usesFailingSender = signInCase == .failingDMARC || signInCase == .failingDMARCForgedPass
            guard let sender = usesFailingSender ? failing : trusted else {
                reporter.skip(name, "BREV_LIVE_E4_* is not set")
                continue
            }
            guard allowForgedHeaders || !signInCase.needsForgedHeader else {
                reporter.skip(name, "needs --allow-forged-headers")
                continue
            }
            let message = SignInMessage(
                signInCase, run: run, from: sender.address, to: receiver.address, receivingServer: receiver.receivingServer
            )
            reporter.protect([message.secret, message.forgeryMarker])
            sent.append(message)
            do {
                if signInCase == .fullSyncFallback {
                    let assessment = try await receiver.assessAfterReconnect(message) { try await sender.send(message) }
                    record(SignInVerdict(signInCase: signInCase, refusal: assessment.refusal))
                    continue
                }
                let started = Date()
                try await sender.send(message)
                var arrival: Arrival?
                _ = try await poll(300, every: 2) {
                    arrival = try await receiver.find(message)
                    return arrival != nil
                }
                guard let arrival else {
                    reporter.skip(name, "the message did not arrive within 5 minutes")
                    continue
                }
                let latency = Int(Date().timeIntervalSince(started))
                var verdict = try await assess(message, arrival, watcher)
                if signInCase.needsForgedHeader || signInCase == .genuine {
                    let headers = try await receiver.headers(of: verdict.id)
                    if signInCase.needsForgedHeader {
                        verdict.verdict.forgedHeaderKept = headers.contains {
                            $0.name.lowercased() == "authentication-results" && $0.value.contains(message.forgeryMarker)
                        }
                    }
                }
                record(verdict.verdict, latency: latency)
                if signInCase == .genuine { try await assessMoves(message, id: verdict.id, record) }
            } catch {
                reporter.fail(name, error)
            }
        }
        return (sent, needsReview)
    }

    private func assess(
        _ message: SignInMessage, _ arrival: Arrival, _ watcher: NoticeWatcher
    ) async throws -> (verdict: SignInVerdict, id: String) {
        guard arrival.inSpam else {
            let refusal = await receiver.backend.signInTrustAssessment(for: arrival.id).refusal
            let shown = try await watcher.noticeShown(for: arrival.id, message: message, wait: refusal == nil ? 20 : 5)
            return (SignInVerdict(signInCase: message.signInCase, refusal: refusal, noticeShown: shown), arrival.id)
        }
        // Spam hides the header check behind the folder check, so move the message out first.
        let id = try await receiver.move(message, id: arrival.id, to: .inbox)
        let refusal = await receiver.backend.signInTrustAssessmentForDeliveredNotification(for: id).refusal
        return (SignInVerdict(signInCase: message.signInCase, refusal: refusal, landedInSpam: true), id)
    }

    private func assessMoves(_ message: SignInMessage, id: String, _ record: (SignInVerdict, Int?) -> Void) async throws {
        let spamID = try await receiver.move(message, id: id, to: .spam)
        await record(SignInVerdict(
            signInCase: .spam, refusal: receiver.backend.signInTrustAssessment(for: spamID).refusal
        ), nil)
        let trashID = try await receiver.move(message, id: spamID, to: .trash)
        await record(SignInVerdict(
            signInCase: .trash, refusal: receiver.backend.signInTrustAssessment(for: trashID).refusal
        ), nil)
    }
}

extension SignInTrustAssessment {
    var refusal: String? {
        switch self {
        case .pass: nil
        case .unavailable(let failure): failure.rawValue
        }
    }
}

@MainActor
func run() async -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let reporter = Reporter()
    let only = environment["BREV_LIVE_SIGN_IN_ONLY"]
    let allowForgedHeaders = environment["BREV_LIVE_SIGN_IN_ALLOW_FORGED"] == "1"
    let run = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("brev-sign-in-evidence-\(run)")
    // The connectors keep their offline queues in this process's defaults.
    let domain = ProcessInfo.processInfo.processName
    UserDefaults.standard.removePersistentDomain(forName: domain)
    defer {
        UserDefaults.standard.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: workDirectory)
    }
    print("Run tag: Brev sign-in test \(run)")

    let gmail: GmailReceiver
    let imap: IMAPReceiver
    let failingSender: LiveMailAccount?
    do {
        let imapAccount = try await LiveMailAccount.load(identity: "BREV_LIVE_MAIL_", servers: "BREV_LIVE_")
        reporter.protect(imapAccount.secrets)
        failingSender = LiveMailAccount.optional("BREV_LIVE_E4_EMAIL") == nil
            ? nil
            : try await LiveMailAccount.load(identity: "BREV_LIVE_E4_", servers: "BREV_LIVE_E4_", incoming: false)
        reporter.protect(failingSender?.secrets ?? [])
        if let failingSender {
            try await failingSender.checkOutgoingLogin()
            reporter.pass("sign in to the E4 sender")
        }
        gmail = try await GmailReceiver(LiveGmailAccount.signIn(reporter: reporter, workDirectory: workDirectory))
        reporter.pass("connect the Gmail account")
        imap = try await IMAPReceiver(imapAccount)
        reporter.pass("connect the IMAP account")
    } catch {
        reporter.fail("connect", error)
        return 1
    }

    var toGmail: [SignInMessage] = []
    var toIMAP: [SignInMessage] = []
    var needsReview = false
    if only != "imap" {
        let outcome = await SignInEvidence(
            reporter: reporter, receiver: gmail, run: run, allowForgedHeaders: allowForgedHeaders,
            trusted: (imap.address, { try await imap.account.submit(Data($0.raw.utf8), to: gmail.address) }),
            failing: failingSender.map { sender in
                (sender.email, { try await sender.submit(Data($0.raw.utf8), to: gmail.address) })
            }
        ).perform()
        toGmail = outcome.sent
        needsReview = needsReview || outcome.needsReview
    }
    if only != "gmail" {
        let outcome = await SignInEvidence(
            reporter: reporter, receiver: imap, run: run, allowForgedHeaders: allowForgedHeaders,
            trusted: (gmail.address, { try await imap.record($0, sentAs: gmail.send($0)) }),
            failing: failingSender.map { sender in
                (sender.email, { try await sender.submit(Data($0.raw.utf8), to: imap.address) })
            }
        ).perform()
        toIMAP = outcome.sent
        needsReview = needsReview || outcome.needsReview
    }

    // Received and Sent copies, on both accounts. Late arrivals are looked up again here.
    await reporter.step("cleanup") {
        let sentFromGmail = toIMAP.map { (imap.fixtures[$0.messageID]?.messageID ?? $0.messageID, $0.subject) }
        let trashed = try await gmail.removeMessages(toGmail) + gmail.removeMessages(sentFromGmail)
        let removed = try await imap.removeMessages(toGmail + toIMAP)
        print("Moved \(trashed) Gmail messages to Trash and deleted \(removed) IMAP messages.")
    }
    if failingSender != nil { print("Sent copies on the E4 account, if any, must be removed by hand.") }
    await gmail.backend.disconnect()
    await imap.backend.disconnect()

    if reporter.failures > 0 {
        print("sign-in-live-evidence: \(reporter.failures) failure(s)")
        return 1
    }
    if needsReview || reporter.skips > 0 {
        print("sign-in-live-evidence: incomplete, \(reporter.skips) case(s) skipped")
        return 3
    }
    print("sign-in-live-evidence: OK")
    return 0
}

await exit(run())
