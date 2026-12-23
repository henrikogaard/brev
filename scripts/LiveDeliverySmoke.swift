import BrevBackend
import CryptoKit
import Foundation

// Proves what happens to a message after Brev says it was sent: it arrives once,
// intact, with one Sent copy and no draft left. Sends go through the connector
// the app uses. Only copies with this run's subject and Message-ID are removed.
//
// The expectations are the same everywhere: one copy in the Inbox, one in Sent,
// none in Drafts. Gmail shows one message under every label it has, so there the
// run also requires that All Mail holds one message per send and not several.

struct DeliverySmoke {
    enum Scope {
        /// One new message with an attachment.
        case newMessage
        /// Every scenario: at most six messages delivered, one withdrawn.
        case all
    }

    let reporter: Reporter
    let sender: LiveMailAccount
    /// The same account as `sender` when the run mails itself.
    let recipient: LiveMailAccount
    let settleSeconds: TimeInterval
    private let budget = SendBudget(limit: 6)

    init(reporter: Reporter, sender: LiveMailAccount, recipient: LiveMailAccount, settleSeconds: TimeInterval) {
        self.reporter = reporter
        self.sender = sender
        self.recipient = recipient
        self.settleSeconds = settleSeconds
    }

    private var mailsItself: Bool { sender.email.lowercased() == recipient.email.lowercased() }

    func run(_ scope: Scope) async {
        reporter.protect(sender.secrets + recipient.secrets)
        // Schedules, the sent ledger and the offline queue live in this process's defaults.
        let domain = ProcessInfo.processInfo.processName
        UserDefaults.standard.removePersistentDomain(forName: domain)
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }

        let session: Session
        do {
            let backend = try await sender.connect()
            let recipientBackend = mailsItself ? backend : try await recipient.connect()
            session = try await Session(
                smoke: self,
                backend: backend,
                recipientBackend: recipientBackend,
                sourceID: backend.sourceID(for: backend.currentMailbox()),
                senderFolders: backend.folders(),
                recipientFolders: recipientBackend.folders()
            )
            reporter.pass("delivery: connect through IMAPAccountConnector.standard")
        } catch {
            reporter.fail("delivery: connect through IMAPAccountConnector.standard", error)
            return
        }
        await session.run(scope)
        await session.finish()
        print(budget.summary)
    }

    /// One connected run and everything it has created.
    private final class Session {
        private struct Submitted {
            let label: String
            let fixture: IMAPSmokeFixture
            /// `nil` when the send reported an unknown outcome: one copy at most.
            let copies: Int?
            let alsoToSender: Bool
        }

        private let smoke: DeliverySmoke
        private let backend: IMAPSMTPBackend
        private let recipientBackend: IMAPSMTPBackend
        private let sourceID: MailSourceID
        private let senderFolders: [Folder]
        private let recipientFolders: [Folder]
        private let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        private let recipientAddress: Correspondent
        private var submitted: [Submitted] = []

        private var reporter: Reporter { smoke.reporter }

        init(
            smoke: DeliverySmoke,
            backend: IMAPSMTPBackend,
            recipientBackend: IMAPSMTPBackend,
            sourceID: MailSourceID,
            senderFolders: [Folder],
            recipientFolders: [Folder]
        ) throws {
            for role in [FolderRole.sent, .drafts] where !senderFolders.contains(where: { $0.role == role }) {
                throw SmokeError("the sending account has no \(role.rawValue) folder")
            }
            guard recipientFolders.contains(where: { $0.role == .inbox }) else {
                throw SmokeError("the receiving account has no Inbox")
            }
            try smoke.sender.requireAllMail(in: senderFolders)
            try smoke.recipient.requireAllMail(in: recipientFolders)
            self.smoke = smoke
            self.backend = backend
            self.recipientBackend = recipientBackend
            self.sourceID = sourceID
            self.senderFolders = senderFolders
            self.recipientFolders = recipientFolders
            recipientAddress = Correspondent(email: smoke.recipient.email)
        }

        func run(_ scope: Scope) async {
            print("Run tag: Brev delivery \(tag)")
            var parent: IMAPMessageListing?
            await reporter.step("delivery: new message with attachment") {
                parent = try await self.sendAndVerify("new", withAttachment: true)
            }
            guard scope == .all else { return }
            if let parent {
                await reporter.step("delivery: reply") {
                    try await self.sendAndVerify("reply", replyingTo: parent.messageID)
                }
                await reporter.step("delivery: reply all") {
                    try await self.sendAndVerify("replyall", replyingTo: parent.messageID, copyToSender: true)
                }
                await reporter.step("delivery: forward with attachment") {
                    try await self.sendAndVerify("forward", forwarding: parent.messageID, withAttachment: true)
                }
            } else {
                for name in ["reply", "reply all", "forward with attachment"] {
                    reporter.skip("delivery: \(name)", "the first message never arrived")
                }
            }
            await reporter.step("delivery: Send Later goes out once") { try await self.sendLater() }
            await reporter.step("delivery: cancelled Send Later never goes out") { try await self.cancelSendLater() }
            await reporter.step("delivery: a send cancelled midway is never duplicated") { try await self.cancelSend() }
        }

        // MARK: Scenarios

        @discardableResult
        private func sendAndVerify(
            _ label: String,
            replyingTo parentID: String? = nil,
            forwarding forwardedID: String? = nil,
            copyToSender: Bool = false,
            withAttachment: Bool = false
        ) async throws -> IMAPMessageListing {
            var draft = makeDraft(label)
            draft.inReplyToMessageID = parentID
            draft.forwardedMessageID = forwardedID
            if copyToSender { draft.cc = [Correspondent(email: smoke.sender.email)] }
            var payload: Data?
            if withAttachment {
                let data = Data((0 ..< 6000).map { _ in UInt8.random(in: .min ... .max) })
                payload = data
                draft.attachmentIDs = try await [backend.uploadAttachment(
                    draftID: draft.id, data: data, filename: "brev-smoke.bin",
                    mimeType: "application/octet-stream", sourceID: sourceID
                )]
            }
            let fixture = track(draft, label, copies: 1, alsoToSender: copyToSender && !smoke.mailsItself)
            let saved = try await backend.save(draft: draft, sourceID: sourceID)
            guard let drafts = senderFolder(.drafts), saved.remoteID?.hasPrefix("\(drafts.id):") == true else {
                throw SmokeError("the draft was not saved on the server")
            }
            try smoke.budget.spend()
            let result = try await backend.send(draft: saved, sourceID: sourceID)
            var observation = try await observe(fixture, warnings: result.warnings, waitingForArrival: true)
            if let copy = try await deliveredCopies(fixture).first {
                observation.damage = try await damage(
                    to: copy.listing, in: copy.folder, payload: payload, ancestor: parentID ?? forwardedID,
                    isReply: parentID != nil
                )
                try observation.require(copies: 1)
                return copy.listing
            }
            try observation.require(copies: 1)
            throw SmokeError("the message did not arrive")
        }

        private func sendLater() async throws {
            let service = try scheduling()
            var draft = makeDraft("later")
            draft.scheduledFor = Date().addingTimeInterval(15)
            let fixture = track(draft, "Send Later", copies: 1)
            try smoke.budget.spend()
            let result = try await backend.send(draft: draft, sourceID: sourceID)
            guard result.scheduledFor != nil, service.pendingScheduledSends().contains(where: { $0.draftID == draft.id }) else {
                throw SmokeError("the message was not scheduled")
            }
            guard try await deliveredCopies(fixture).isEmpty else { throw SmokeError("the message went out before it was due") }
            try await Task.sleep(nanoseconds: 17_000_000_000)
            // Two triggers at the same time, as when the poller and a refresh overlap.
            async let first: Void = service.deliverDueScheduledSends()
            async let second: Void = service.deliverDueScheduledSends()
            _ = await (first, second)
            let finished = try await poll(60) { !service.pendingScheduledSends().contains { $0.draftID == draft.id } }
            guard finished else { throw SmokeError("the message is still scheduled 60 s after it was due") }
            try await observe(fixture, waitingForArrival: true).require(copies: 1)
        }

        private func cancelSendLater() async throws {
            let service = try scheduling()
            var draft = makeDraft("withdrawn")
            draft.scheduledFor = Date().addingTimeInterval(15)
            let fixture = track(draft, "cancelled Send Later", copies: 0)
            _ = try await backend.send(draft: draft, sourceID: sourceID)
            guard let returned = try await service.cancelScheduledSend(id: draft.id), returned.subject == draft.subject else {
                throw SmokeError("cancelling did not return the draft")
            }
            guard !service.pendingScheduledSends().contains(where: { $0.draftID == draft.id }) else {
                throw SmokeError("the message is still scheduled")
            }
            try await Task.sleep(nanoseconds: 17_000_000_000)
            await service.deliverDueScheduledSends()
            try await observe(fixture, waitingForArrival: false).require(copies: 0)
            try await backend.discard(draftID: draft.id, sourceID: sourceID)
        }

        /// Undo Send withdraws a message before the backend is called. This covers the harder case:
        /// the task is cancelled when the server has the whole message but has not confirmed it.
        /// Brev asks the user to check Sent then, and must not send the message again.
        private func cancelSend() async throws {
            let backend = try await smoke.sender.connect { CancellingSMTPTransport() }
            let sourceID = sourceID
            let draft = makeDraft("cancelled")
            let fixture = track(draft, "send cancelled midway", copies: nil)
            try smoke.budget.spend()
            let outcome = await Task { try await backend.send(draft: draft, sourceID: sourceID) }.result
            // A retry queued by the cancelled attempt must not go out later.
            await backend.extensionService(OutboxManaging.self)?.discardAllMutations()
            await backend.disconnect()
            switch outcome {
            case .success(let result) where result.warnings.contains(.queuedForRetry):
                throw SmokeError("Brev queued the message again, although the server may have accepted it")
            case .success, .failure(SMTPClientError.deliveryOutcomeUnknown), .failure(is CancellationError):
                break
            case .failure(let error):
                throw error
            }
            // One copy is likely and none is correct too. finish() counts again for a slow second copy.
            _ = try await poll(60, every: 5) { try await !self.deliveredCopies(fixture).isEmpty }
            let delivered = try await deliveredCopies(fixture).count
            guard delivered <= 1 else { throw SmokeError("the recipient has \(delivered) copies, expected at most 1") }
            print("INFO delivery: the send cancelled midway arrived \(delivered) time(s)")
        }

        // MARK: Finish

        /// Waits, counts every message again, then removes what the run created.
        /// The late count finds a second Sent copy filed by the provider and slow duplicates.
        func finish() async {
            try? await Task.sleep(nanoseconds: UInt64(smoke.settleSeconds * 1_000_000_000))
            await reporter.step("delivery: counts are unchanged after \(Int(smoke.settleSeconds)) s") {
                var problems: [String] = []
                for message in self.submitted {
                    let observation = try await self.observe(message.fixture, waitingForArrival: false)
                    if let copies = message.copies {
                        problems += observation.problems(expecting: copies).map { "\(message.label): \($0)" }
                    } else if observation.delivered > 1 {
                        problems.append("\(message.label): the recipient has \(observation.delivered) copies, expected at most 1")
                    }
                    if message.alsoToSender {
                        let count = try await self.copies(
                            of: message.fixture, account: self.smoke.sender, folders: self.senderFolders, roles: [.inbox, .spam]
                        ).count
                        if count != 1 { problems.append("\(message.label): the copied sender has \(count) copies, expected 1") }
                    }
                }
                guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
            }
            if smoke.sender.isGmail {
                await reporter.step("delivery: Gmail stores one message per send") { try await self.checkGmailMessageCounts() }
            }
            await backend.extensionService(OutboxManaging.self)?.discardAllMutations()
            await reporter.step("delivery: cleanup") {
                let fixtures = self.submitted.map(\.fixture)
                var removed = try await self.smoke.sender.removeCopies(of: fixtures, folders: self.senderFolders)
                if !self.smoke.mailsItself {
                    removed += try await self.smoke.recipient.removeCopies(of: fixtures, folders: self.recipientFolders)
                }
                print("INFO delivery: removed \(removed) message(s) of this run, 0 left")
            }
            await backend.disconnect()
            if !smoke.mailsItself { await recipientBackend.disconnect() }
        }

        // MARK: Helpers

        private func makeDraft(_ label: String) -> Draft {
            Draft(
                id: "live-smoke-\(label)-\(UUID().uuidString)",
                to: [recipientAddress],
                subject: "Brev delivery \(tag) \(label)",
                htmlBody: "<p>Brev live delivery test.</p><p>Marker \(marker(label))</p>"
            )
        }

        private func marker(_ label: String) -> String { "\(label)-\(tag.prefix(12))" }

        private func track(_ draft: Draft, _ label: String, copies: Int?, alsoToSender: Bool = false) -> IMAPSmokeFixture {
            let fixture = IMAPSmokeFixture(
                subject: draft.subject,
                // The connector sends with a lowercase domain.
                messageID: MIMEMessageBuilder.messageIDHeaderValue(
                    draftID: draft.id, fromEmail: smoke.sender.email.lowercased()
                )
            )
            submitted.append(Submitted(label: label, fixture: fixture, copies: copies, alsoToSender: alsoToSender))
            return fixture
        }

        private func scheduling() throws -> any ScheduledSendEditing {
            guard let service = backend.extensionService(ScheduledSendEditing.self) else {
                throw SmokeError("the backend offers no Send Later service")
            }
            return service
        }

        private func senderFolder(_ role: FolderRole) -> Folder? { senderFolders.first { $0.role == role } }

        private func copies(
            of fixture: IMAPSmokeFixture, account: LiveMailAccount, folders: [Folder], roles: Set<FolderRole>
        ) async throws -> [(listing: IMAPMessageListing, folder: Folder)] {
            var found: [(listing: IMAPMessageListing, folder: Folder)] = []
            for folder in folders where roles.contains(folder.role) {
                found += try await account.copies(of: fixture, in: folder.id).map { ($0, folder) }
            }
            // An open session may keep showing the folder as it was.
            await account.disconnect()
            return found
        }

        private func deliveredCopies(_ fixture: IMAPSmokeFixture) async throws -> [(
            listing: IMAPMessageListing,
            folder: Folder
        )] {
            try await copies(of: fixture, account: smoke.recipient, folders: recipientFolders, roles: [.inbox, .spam])
        }

        private func observe(
            _ fixture: IMAPSmokeFixture, warnings: [SendResultWarning] = [], waitingForArrival: Bool
        ) async throws -> DeliveryObservation {
            if waitingForArrival {
                _ = try await poll(180, every: 5) { try await !self.deliveredCopies(fixture).isEmpty }
                _ = try await poll(30, every: 5) {
                    try await !self.copies(
                        of: fixture, account: self.smoke.sender, folders: self.senderFolders, roles: [.sent]
                    ).isEmpty
                }
            }
            let delivered = try await deliveredCopies(fixture)
            if delivered.contains(where: { $0.folder.role == .spam }) {
                print("WARN delivery: a message arrived in Junk")
            }
            return try await DeliveryObservation(
                warnings: warnings.map(\.rawValue),
                delivered: delivered.count,
                sent: copies(of: fixture, account: smoke.sender, folders: senderFolders, roles: [.sent]).count,
                drafts: copies(of: fixture, account: smoke.sender, folders: senderFolders, roles: [.drafts]).count
            )
        }

        /// All Mail holds every message once, whatever its labels, except the ones in Spam and Trash.
        /// More than expected means a duplicate, a second Sent copy or a draft that was only archived.
        private func checkGmailMessageCounts() async throws {
            var problems: [String] = []
            for message in submitted {
                let count = try await copies(
                    of: message.fixture, account: smoke.sender, folders: senderFolders, roles: [.allMail, .spam]
                ).count
                guard let expected = message.copies, count != expected else { continue }
                problems.append("\(message.label): Gmail stores \(count) messages, expected \(expected)")
            }
            guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
        }

        private func damage(
            to listing: IMAPMessageListing, in folder: Folder, payload: Data?, ancestor: String?, isReply: Bool
        ) async throws -> [String] {
            var damage: [String] = []
            let body = try await recipientBackend.body(for: "\(folder.id):\(listing.uid)")
            let label = listing.subject.split(separator: " ").last.map(String.init) ?? ""
            for (kind, text) in [("plain text", body.plainText), ("HTML", body.html)]
                where text?.contains(marker(label)) != true {
                damage.append("the \(kind) body changed on the way")
            }
            if let payload {
                if let attachment = body.attachments.first, body.attachments.count == 1 {
                    let data = try await recipientBackend.downloadAttachment(attachment)
                    if SHA256.hash(data: data) != SHA256.hash(data: payload) {
                        damage.append("the attachment changed on the way")
                    }
                } else {
                    damage.append("the message has \(body.attachments.count) attachments, expected 1")
                }
            }
            if let ancestor {
                let bare = Self.bareIdentifier(ancestor)
                if isReply, listing.inReplyTo.map(Self.bareIdentifier) != bare {
                    damage.append("In-Reply-To does not name the original message")
                }
                if listing.references?.map(Self.bareIdentifier).contains(bare) != true {
                    damage.append("References does not name the original message")
                }
            }
            return damage
        }

        private static func bareIdentifier(_ value: String) -> String {
            value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        }
    }
}

/// Cancels the sending task right after the message is written, before the server's answer is read.
private final class CancellingSMTPTransport: SMTPSessionTransport {
    private let network = NetworkSMTPSessionTransport()

    func connect(to server: MailServerSettings) async throws { try await network.connect(to: server) }
    func upgradeToTLS(server: MailServerSettings) async throws { try await network.upgradeToTLS(server: server) }
    func readLine() async throws -> String { try await network.readLine() }
    func writeLine(_ line: String) async throws { try await network.writeLine(line) }
    func disconnect() async { await network.disconnect() }

    func writeData(_ data: Data) async throws {
        try await network.writeData(data)
        withUnsafeCurrentTask { $0?.cancel() }
    }
}
