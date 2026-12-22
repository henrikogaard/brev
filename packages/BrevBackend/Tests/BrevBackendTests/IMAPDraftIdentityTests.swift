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
import Foundation
import Testing

/// A Drafts mailbox that can be renumbered, lose messages to another device and go offline.
private actor DraftsServer {
    struct Message: Sendable, Equatable {
        var uid: Int
        var subject: String
    }

    static let offline = IMAPClientError.transport("Connection reset.")

    private(set) var messages: [Message]
    private(set) var uidValidity = 100
    private(set) var deletedSubjects: [String] = []
    private(set) var movedUIDs: [Int] = []
    private(set) var flaggedUIDs: [Int] = []
    private(set) var copiedUIDs: [Int] = []
    private var nextUID: Int
    private var isFailing = false
    private var refusesMoves = false
    private var beforeAppend: (@Sendable () async -> Void)?

    init(_ messages: [Message] = [], nextUID: Int = 5) {
        self.messages = messages
        self.nextUID = nextUID
    }

    var subjects: [String] { messages.map(\.subject) }

    func setFailing(_ value: Bool) { isFailing = value }
    func setRefusesMoves(_ value: Bool) { refusesMoves = value }
    func setBeforeAppend(_ hook: (@Sendable () async -> Void)?) { beforeAppend = hook }

    /// The folder is recreated with the same mail under new UIDs.
    func renumber(_ messages: [Message]) {
        uidValidity += 100
        self.messages = messages
        nextUID = (messages.map(\.uid).max() ?? 0) + 1
    }

    /// Another device sends or deletes the draft.
    func removeElsewhere(_ uid: Int) { messages.removeAll { $0.uid == uid } }

    func append(_ data: Data) async throws -> IMAPAppendResult {
        await beforeAppend?()
        if isFailing { throw Self.offline }
        defer { nextUID += 1 }
        let subject = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("Subject: ") }?.dropFirst("Subject: ".count)
        messages.append(Message(uid: nextUID, subject: subject.map(String.init) ?? ""))
        return IMAPAppendResult(uidValidity: uidValidity, uid: nextUID)
    }

    /// `UID EXPUNGE` after a SELECT that must still show the expected UIDVALIDITY.
    func delete(_ uids: [Int], expecting expected: Int? = nil) throws {
        if isFailing { throw Self.offline }
        if let expected, expected != uidValidity {
            throw IMAPClientError.commandFailed(command: "SELECT", response: "UIDVALIDITY changed")
        }
        deletedSubjects += messages.filter { uids.contains($0.uid) }.map(\.subject)
        messages.removeAll { uids.contains($0.uid) }
    }

    func move(_ uids: [Int]) throws -> IMAPMoveResult {
        if isFailing { throw Self.offline }
        if refusesMoves { throw IMAPClientError.commandFailed(command: "UID MOVE", response: "NO") }
        movedUIDs += uids
        messages.removeAll { uids.contains($0.uid) }
        return IMAPMoveResult(uidValidity: 1, uidMappings: Dictionary(uniqueKeysWithValues: uids.map { ($0, $0) }))
    }

    func flag(_ uids: [Int]) { flaggedUIDs += uids }
    func copy(_ uids: [Int]) { copiedUIDs += uids }

    func page(before token: String?, limit: Int) throws -> IMAPMessageListingPage {
        if isFailing { throw Self.offline }
        let boundary = token.flatMap { Int($0.dropFirst("before:".count)) } ?? .max
        let candidates = messages.filter { $0.uid < boundary }.sorted { $0.uid < $1.uid }
        let shown = candidates.suffix(limit)
        return IMAPMessageListingPage(
            messages: shown.reversed().map {
                IMAPMessageListing(
                    uid: $0.uid, messageID: "<\(uidValidity)-\($0.uid)@example.org>", subject: $0.subject,
                    from: .init(email: "drafts@example.org"), to: [], cc: [], bcc: [],
                    date: Date(timeIntervalSince1970: Double($0.uid)), isRead: true, isFlagged: false, isAnswered: false
                )
            },
            uidValidity: uidValidity,
            nextPageToken: candidates.count > shown.count ? "before:\(shown.first?.uid ?? 0)" : nil
        )
    }

    func body(_ uid: Int) throws -> MessageBody {
        guard let message = messages.first(where: { $0.uid == uid }) else { throw MailBackendError.notFound(id: "\(uid)") }
        return MessageBody(messageID: "Drafts:\(uid)", html: "<p>\(message.subject)</p>")
    }
}

/// Answers the IMAP commands that saving a draft sends, so the real client and connector are tested too.
private actor DraftsWire: IMAPSessionTransport {
    private var replies = ["* OK [CAPABILITY IMAP4rev1 UIDPLUS] ready"]
    private var pendingAppend: String?
    private var uid = 4
    private var uidValidity = 100
    private(set) var commands: [String] = []

    func setUIDValidity(_ value: Int) { uidValidity = value }
    func connect(to _: MailServerSettings) async throws {}
    func disconnect() async {}

    func writeLine(_ line: String) async throws {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let (tag, command) = (parts[0], parts.count > 1 ? parts[1] : "")
        commands.append(command)
        if command.hasPrefix("APPEND") {
            pendingAppend = tag
            replies.append("+ go ahead")
            return
        }
        if command.hasPrefix("LIST") { replies.append(#"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#) }
        if command.hasPrefix("SELECT") { replies.append("* OK [UIDVALIDITY \(uidValidity)] valid") }
        replies.append("\(tag) OK done")
    }

    func writeData(_ data: Data) async throws {
        guard let tag = pendingAppend, data == Data("\r\n".utf8) else { return }
        pendingAppend = nil
        uid += 1
        replies.append("\(tag) OK [APPENDUID 100 \(uid)] done")
    }

    func readLine() async throws -> String {
        guard !replies.isEmpty else { throw IMAPClientError.transport("Nothing to read.") }
        return replies.removeFirst()
    }

    func readData(maxLength _: Int) async throws -> Data { throw IMAPClientError.transport("Nothing to read.") }
}

@Suite("IMAP drafts keep their identity when UIDs change")
struct IMAPDraftIdentityTests {
    private typealias Message = DraftsServer.Message

    /// Each test has its own account, because scheduled sends are kept in the shared defaults.
    private let account = BrevAccount(
        id: "imap-smtp:drafts-\(UUID().uuidString)@example.org", displayName: "Person", emailAddress: "drafts@example.org"
    )
    private var configuration: IMAPAccountConfiguration { IMAPAccountConfiguration(
        accountID: account.id, emailAddress: account.emailAddress, displayName: account.displayName,
        incoming: MailServerSettings(
            kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
        ),
        outgoing: MailServerSettings(
            kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
        ),
        credentialID: account.id
    ) }

    private static let credential = MailAccountCredential(
        incomingUsername: "drafts@example.org", outgoingUsername: "drafts@example.org",
        secret: "secret", authentication: .password
    )
    private static let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
    private static let trash = Folder(id: "Trash", name: "Trash", role: .trash)
    private static let archive = Folder(id: "Archive", name: "Archive", role: .archive)
    private var sourceID: MailSourceID { MailSourceID(accountID: account.id, mailboxID: account.id) }

    private func makeBackend(
        _ server: DraftsServer, store: any IMAPDraftStagingStore, queue: (any OfflineMutationQueue)? = nil,
        draftsFolder: Folder = drafts
    ) -> IMAPSMTPBackend {
        IMAPSMTPBackend(
            account: account, configuration: configuration, credential: Self.credential,
            listFolders: { _, _ in [draftsFolder, Self.trash, Self.archive].map {
                IMAPFolderListing(path: $0.id, displayName: $0.name, delimiter: "/", flags: [], role: $0.role)
            } },
            listMessages: { _, _, folderID, token, limit in
                guard folderID == draftsFolder.id else { return IMAPMessageListingPage(messages: []) }
                return try await server.page(before: token, limit: limit)
            },
            fetchMessageBody: { _, _, _, uid in try await server.body(uid) },
            setMessageFlag: { _, _, _, uids, _, _ in await server.flag(uids) },
            moveMessages: { _, _, _, uids, _ in _ = try await server.move(uids) },
            moveMessagesWithResult: { _, _, _, uids, _, _ in try await server.move(uids) },
            copyMessages: { _, _, _, uids, _ in await server.copy(uids) },
            permanentlyDeleteMessages: { _, _, _, uids in try await server.delete(uids) },
            sendMessage: { _, _, _ in SendResult(sentMessageID: "accepted") },
            appendDraftMessageWithResult: { _, _, _, data, _ in try await server.append(data) },
            deleteDraft: { _, _, _, uid, uidValidity in try await server.delete([uid], expecting: uidValidity) },
            draftStagingStore: store,
            offlineMutationQueue: queue
        )
    }

    private static func draft(_ subject: String, id: String = "9C1F-new", remoteID: String? = nil) -> Draft {
        Draft(id: id, remoteID: remoteID, to: [.init(email: "bob@example.org")], subject: subject, htmlBody: "<p>\(subject)</p>")
    }

    private func listedDrafts(_ backend: IMAPSMTPBackend) async throws -> [MessageHeader] {
        try await backend.messages(in: Self.drafts, sourceID: sourceID, pageToken: nil).headers
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("IMAPDraftIdentity-\(UUID().uuidString)")
    }

    // MARK: A renumbered Drafts folder

    @Test("after a renumbering, the old UID opens and replaces only the message that now has it")
    func renumberedUIDBelongsToAnotherDraft() async throws {
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        #expect(try await backend.save(draft: Self.draft("A")).remoteID == "Drafts:5")
        _ = try await listedDrafts(backend)

        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:9", "Drafts:5"])
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        #expect(try await backend.body(for: "Drafts:5").html == "<p>B</p>")

        // Editing B replaces B and nothing else, and its next revision is found under the new UID.
        let saved = try await backend.save(draft: Self.draft("B edited", id: "editor-b", remoteID: "Drafts:5"))
        #expect(saved.remoteID == "Drafts:10")
        #expect(await server.messages == [Message(uid: 9, subject: "A"), Message(uid: 10, subject: "B edited")])
        #expect(try await backend.draft(for: "Drafts:10") == saved)
        await backend.disconnect()
    }

    @Test("an editor that was open before the renumbering cannot delete another draft", arguments: ["save", "send", "discard"])
    func openEditorKeepsItsHandsOff(action: String) async throws {
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var open = try await backend.save(draft: Self.draft("A"))
        _ = try await listedDrafts(backend)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        _ = try await listedDrafts(backend)

        open.subject = "A edited"
        switch action {
        case "save":
            let saved = try await backend.save(draft: open)
            #expect(saved.remoteID == "Drafts:10")
            #expect(await server.subjects == ["B", "A", "A edited"])
            #expect(try await backend.draft(for: "Drafts:10") == saved)
            // From here on the draft has a UID Brev can trust again.
            _ = try await backend.save(draft: saved)
            #expect(await server.subjects == ["B", "A", "A edited"])
        case "send":
            #expect(try await backend.send(draft: open).warnings == [.remoteDraftCleanupFailed])
            #expect(await server.subjects == ["B", "A"])
        default:
            let editor: any MailBackend = backend
            await #expect(throws: MailBackendError.self) {
                try await editor.discard(draftID: open.id, confirmedRemoteID: open.remoteID, sourceID: sourceID)
            }
            #expect(await server.subjects == ["B", "A"])
        }
        #expect(await !server.deletedSubjects.contains("B"))
        await backend.disconnect()
    }

    @Test("a renumbering that Brev has not listed yet cannot delete another draft", arguments: ["save", "send", "discard"])
    func unnoticedRenumbering(action: String) async throws {
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var open = try await backend.save(draft: Self.draft("A"))
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])

        open.subject = "A edited"
        switch action {
        case "save":
            let saved = try await backend.save(draft: open)
            #expect(await server.subjects == ["B", "A", "A edited"])
            #expect(try await backend.save(draft: saved).remoteID == "Drafts:11")
            #expect(await server.subjects == ["B", "A", "A edited"])
        case "send":
            #expect(try await backend.send(draft: open).warnings == [.remoteDraftCleanupFailed])
            #expect(await server.subjects == ["B", "A"])
        default:
            let editor: any MailBackend = backend
            let error = await #expect(throws: MailBackendError.self) {
                try await editor.discard(draftID: open.id, confirmedRemoteID: open.remoteID, sourceID: sourceID)
            }
            #expect(error?.errorDescription?.contains("Nothing was deleted") == true)
            #expect(await server.subjects == ["B", "A"])
            #expect(await store.draft(accountID: account.id, draftID: open.id) != nil)
        }
        #expect(await !server.deletedSubjects.contains("B"))
        await backend.disconnect()
    }

    @Test("the standard connector deletes a replaced draft only under the UIDVALIDITY that named it")
    func connectorChecksUIDValidityBeforeDelete() async throws {
        let wire = DraftsWire()
        let connector = IMAPAccountConnector.standard(
            accountStore: InMemoryAccountStore(accounts: [account], current: account),
            configurationStore: InMemoryIMAPAccountConfigurationStore(configurations: [configuration]),
            credentialStore: InMemoryMailCredentialStore(credentials: [account.id: Self.credential]),
            folderCache: nil, headerCache: nil, sourceCache: nil, bodyCache: nil,
            draftStagingStore: InMemoryIMAPDraftStagingStore(),
            imapTransportFactory: { wire }
        )
        let backend = try #require(try await connector.restore(account))
        var saved = try await backend.save(draft: Self.draft("A"))
        #expect(saved.remoteID == "Drafts:5")
        saved.subject = "A edited"
        saved = try await backend.save(draft: saved)
        #expect(saved.remoteID == "Drafts:6")
        #expect(await wire.commands.suffix(3) == [
            #"SELECT "Drafts""#, #"UID STORE 5 +FLAGS.SILENT (\Deleted)"#, "UID EXPUNGE 5",
        ])
        // The folder is replaced between the upload and the delete.
        await wire.setUIDValidity(200)
        _ = try await backend.save(draft: saved)
        #expect(await wire.commands.last == #"SELECT "Drafts""#)
        await backend.disconnect()
    }

    @Test("a draft that an earlier version stored lets go of its UID after a renumbering")
    func recordFromEarlierVersion() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = Self.draft("A", remoteID: "Drafts:5")
        for key in [old.id, "Drafts:5"] {
            try Self.write(JSONEncoder().encode(old), draftID: key, accountID: account.id, in: directory)
        }
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let backend = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await backend.connect()
        _ = try await listedDrafts(backend)
        #expect(try await backend.draft(for: "Drafts:5") == old)
        #expect(await backend.unsyncedChangeCount() == 0)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:9", "Drafts:5"])
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        _ = try await backend.save(draft: old)
        #expect(await server.subjects == ["B", "A", "A"])
        await backend.disconnect()
    }

    @Test("a renumbering between launches is noticed without a header cache")
    func renumberedBetweenLaunches() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = Self.draft("A", remoteID: "Drafts:5")
        for key in [old.id, "Drafts:5"] {
            try Self.write(JSONEncoder().encode(old), draftID: key, accountID: account.id, in: directory)
        }
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let first = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await first.connect()
        _ = try await listedDrafts(first)
        await first.disconnect()
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])

        let relaunched = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await relaunched.connect()
        _ = try await listedDrafts(relaunched)
        #expect(try await relaunched.draft(for: "Drafts:5") == nil)
        #expect(try await relaunched.draft(for: old.id) == old)
        await relaunched.disconnect()
    }

    @Test("files uploaded under an earlier UID still belong to the draft after a renumbering", arguments: [true, false])
    func attachmentsKeepTheirOwner(onDisk: Bool) async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store: any IMAPDraftStagingStore = onDisk
            ? FileIMAPDraftStagingStore(rootDirectory: directory) : InMemoryIMAPDraftStagingStore()
        let file = IMAPDraftStagedAttachment(
            id: "file", draftID: "Drafts:5", filename: "notes.txt", mimeType: "text/plain", data: Data([1])
        )
        await store.setAttachment(file, accountID: account.id)
        var draft = Self.draft("A", remoteID: "Drafts:5")
        draft.attachmentIDs = ["file"]
        await store.setDraft(draft, accountID: account.id, uidValidity: 100)
        var uploaded = draft
        uploaded.remoteID = "Drafts:10"
        #expect(await store.replaceDraft(uploaded, accountID: account.id, ifMatching: draft, uidValidity: 100))
        await store.recordUIDValidity(200, replacing: 100, folderID: "Drafts", accountID: account.id)

        let backend = makeBackend(DraftsServer(), store: store)
        #expect(try await backend.localDraftAttachments(for: uploaded).map(\.data) == [Data([1])])
        // Another draft with the old UID does not take the files along when it is removed.
        let other = Self.draft("B", id: "editor-b", remoteID: "Drafts:5")
        await store.setDraft(other, accountID: account.id, uidValidity: 200)
        await store.removeDraft(accountID: account.id, draftID: other.id)
        #expect(try await backend.localDraftAttachments(for: uploaded).count == 1)
    }

    @Test("an upload from another editor does not replace an edit that exists only here")
    func uploadKeepsAnotherEditorsUnsyncedEdit() async throws {
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var first = try await backend.save(draft: Self.draft("Start"))
        var second = first
        second.subject = "Second editor"
        second = try await backend.save(draft: second)
        second.subject = "Second editor, offline"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: second) }
        await server.setFailing(false)

        first.subject = "First editor"
        _ = try await backend.save(draft: first)
        #expect(await store.draft(accountID: account.id, draftID: second.id) == second)
        #expect(await server.subjects == ["Second editor", "First editor"])
        await backend.disconnect()
    }

    @Test("a server draft opened before the renumbering is not mistaken for the one that took its UID")
    func serverDraftOpenedBeforeRenumbering() async throws {
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let backend = makeBackend(server, store: InMemoryIMAPDraftStagingStore())
        try await backend.connect()
        _ = try await listedDrafts(backend)
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        _ = try await listedDrafts(backend)
        _ = try await backend.save(draft: Self.draft("A edited", remoteID: "Drafts:5"))
        #expect(await server.deletedSubjects.isEmpty)
        #expect(await server.subjects == ["B", "A", "A edited"])
        await backend.disconnect()
    }

    @Test("a scheduled send still goes out after a renumbering and leaves the other draft alone")
    func scheduledSendSurvivesRenumbering() async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var scheduled = try await backend.save(draft: Self.draft("A"))
        scheduled.scheduledFor = Date().addingTimeInterval(0.2)
        _ = try await backend.send(draft: scheduled)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:9", "Drafts:5"])
        // B now has the UID that the scheduled draft still carries, and an edit that is only here.
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        let editOfB = Self.draft("B edited", id: "editor-b", remoteID: "Drafts:5")
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: editOfB) }
        await server.setFailing(false)
        try await Task.sleep(nanoseconds: 300_000_000)
        backend.startDeferredStartupWork()
        for _ in 0 ..< 200 where !backend.pendingScheduledSends().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await store.draft(accountID: account.id, draftID: scheduled.id) == nil)
        #expect(await server.subjects == ["B", "A"])
        #expect(try await backend.draft(for: "Drafts:5") == editOfB)
        await backend.disconnect()
    }

    @Test("a withdrawn scheduled send opens its own text after a renumbering")
    func withdrawnScheduledSend() async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let server = DraftsServer()
        let backend = makeBackend(server, store: InMemoryIMAPDraftStagingStore())
        try await backend.connect()
        var scheduled = try await backend.save(draft: Self.draft("A"))
        scheduled.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: scheduled)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])
        _ = try await listedDrafts(backend)
        #expect(try await backend.scheduledDraft(id: scheduled.id).subject == "A")
        let withdrawn = try #require(try await backend.cancelScheduledSend(id: scheduled.id))
        #expect(try await backend.draft(for: withdrawn.remoteID ?? withdrawn.id) == withdrawn)
        #expect(try await listedDrafts(backend).map(\.subject) == ["A", "A", "B"])
        await backend.disconnect()
    }

    @Test("an edit that never reached the server is listed on its own after a renumbering")
    func unsyncedEditSurvivesRenumbering() async throws {
        let server = DraftsServer()
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var edited = try await backend.save(draft: Self.draft("A"))
        _ = try await listedDrafts(backend)
        edited.subject = "A edited offline"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: edited) }
        await server.setFailing(false)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])

        let headers = try await listedDrafts(backend)
        #expect(headers.map(\.subject) == ["A edited offline", "A", "B"])
        let header = try #require(headers.first)
        #expect(header.isOnlyOnThisDevice)
        #expect(headers.dropFirst().allSatisfy { !$0.isOnlyOnThisDevice })
        let reopened = try #require(try await backend.draft(for: header.id))
        #expect(reopened.subject == "A edited offline")
        // Compose looks the draft up again by the identity it was given.
        #expect(try await backend.draft(for: reopened.remoteID ?? reopened.id) == reopened)
        _ = try await backend.save(draft: reopened)
        #expect(await server.subjects == ["B", "A", "A edited offline"])
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:10", "Drafts:9", "Drafts:5"])
        await backend.disconnect()
    }

    @Test("an unsynced edit is listed when the server has another Drafts folder")
    func draftsFolderWasRenamed() async throws {
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let store = InMemoryIMAPDraftStagingStore()
        let first = makeBackend(server, store: store)
        try await first.connect()
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) {
            _ = try await first.save(draft: Self.draft("A edited", remoteID: "Drafts:5"))
        }
        await first.disconnect()
        await server.setFailing(false)

        let renamed = Folder(id: "Utkast", name: "Utkast", role: .drafts)
        let relaunched = makeBackend(server, store: store, draftsFolder: renamed)
        try await relaunched.connect()
        let headers = try await relaunched.messages(in: renamed, sourceID: sourceID, pageToken: nil).headers
        #expect(headers.map(\.subject) == ["A edited", "A"])
        #expect(headers.map(\.isOnlyOnThisDevice) == [true, false])
        await relaunched.disconnect()
    }

    // MARK: A server copy that another device removed

    @Test("a failed edit stays reachable after a relaunch when another device removed the server draft")
    func failedEditSurvivesRemovalElsewhere() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let first = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await first.connect()
        _ = try await listedDrafts(first)
        // Compose files an upload under the UID when it opened the server's version.
        let file = try await first.uploadAttachment(
            draftID: "Drafts:77", data: Data([1, 2]), filename: "notes.txt", mimeType: "text/plain"
        )
        var edited = Self.draft("Edited offline", remoteID: "Drafts:77")
        edited.attachmentIDs = [file]
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await first.save(draft: edited) }
        await first.disconnect()
        await server.setFailing(false)
        await server.removeElsewhere(77)

        let relaunched = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await relaunched.connect()
        let header = try #require(try await listedDrafts(relaunched).first)
        #expect(header.subject == "Edited offline")
        #expect(header.isOnlyOnThisDevice)
        let reopened = try #require(try await relaunched.draft(for: header.id))
        #expect(reopened.htmlBody == edited.htmlBody)
        #expect(try await relaunched.localDraftAttachments(for: reopened).map(\.data) == [Data([1, 2])])
        #expect(try await relaunched.body(for: header.id).html == edited.htmlBody)

        let saved = try await relaunched.save(draft: reopened)
        #expect(await server.messages == [Message(uid: 78, subject: "Edited offline")])
        #expect(try await listedDrafts(relaunched).map(\.id) == [saved.remoteID])
        await relaunched.disconnect()
    }

    @Test("a saved draft that another device sent or deleted does not come back")
    func syncedDraftRemovedElsewhereStaysGone() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = DraftsServer()
        let first = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await first.connect()
        _ = try await first.save(draft: Self.draft("Sent from the phone"))
        await first.disconnect()
        await server.removeElsewhere(5)
        let relaunched = makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await relaunched.connect()
        #expect(try await listedDrafts(relaunched).isEmpty)
        await relaunched.disconnect()
    }

    @Test("a missing UID is found even when Drafts has more messages than one page", arguments: [true, false])
    func missingUIDBeyondFirstPage(isRemoved: Bool) async throws {
        let server = DraftsServer((1 ... 60).map { Message(uid: $0, subject: "Draft \($0)") }, nextUID: 61)
        let backend = makeBackend(server, store: InMemoryIMAPDraftStagingStore())
        try await backend.connect()
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) {
            _ = try await backend.save(draft: Self.draft("Edited offline", remoteID: "Drafts:3"))
        }
        await server.setFailing(false)
        if isRemoved { await server.removeElsewhere(3) }
        let headers = try await listedDrafts(backend)
        #expect(headers.contains { $0.isOnlyOnThisDevice } == isRemoved)
        await backend.disconnect()
    }

    @Test("an open editor keeps saving after its server draft was removed", arguments: [true, false])
    func openEditorAfterRemovalElsewhere(uploadWorks: Bool) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: InMemoryIMAPDraftStagingStore())
        try await backend.connect()
        var open = Self.draft("First edit", remoteID: "Drafts:77")
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: open) }
        await server.setFailing(false)
        await server.removeElsewhere(77)
        #expect(try await listedDrafts(backend).map(\.subject) == ["First edit"])

        open.subject = "Second edit"
        if uploadWorks {
            let saved = try await backend.save(draft: open)
            #expect(await server.messages == [Message(uid: 78, subject: "Second edit")])
            #expect(try await listedDrafts(backend).map(\.id) == [saved.remoteID])
        } else {
            await server.setFailing(true)
            await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: open) }
            #expect(await backend.keepsLocalCopy(of: open))
            #expect(try await listedDrafts(backend).map(\.subject) == ["Second edit"])
            let editor: any MailBackend = backend
            // Nothing is left on the server, so discarding works without a connection.
            try await editor.discard(draftID: open.id, confirmedRemoteID: open.remoteID, sourceID: sourceID)
            #expect(try await backend.draft(for: open.id) == nil)
        }
        await backend.disconnect()
    }

    @Test("an editor that never saved discards the server draft it opened, unless another editor saved it",
          arguments: ["none", "placeholder from 0.3.0", "edited offline", "saved"])
    func unsavedEditorDiscards(otherEditor: String) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        let theirs = Self.draft("Their edit", id: "their-editor", remoteID: "Drafts:77")
        switch otherEditor {
        case "placeholder from 0.3.0":
            // That version stored one without a body for every draft it listed.
            let placeholder = Draft(id: "remote-77-Drafts", remoteID: "Drafts:77", subject: "Report")
            await store.setDraft(placeholder, accountID: account.id)
        case "edited offline":
            await server.setFailing(true)
            await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: theirs) }
            await server.setFailing(false)
        case "saved": _ = try await backend.save(draft: theirs)
        default: break
        }

        let isTheirs = otherEditor == "edited offline" || otherEditor == "saved"
        if isTheirs {
            await #expect(throws: MailBackendError.self) {
                try await backend.discard(draftID: "my-editor", confirmedRemoteID: "Drafts:77", sourceID: sourceID)
            }
        } else {
            #expect(try await backend.draft(for: "Drafts:77") == nil)
            try await backend.discard(draftID: "my-editor", confirmedRemoteID: "Drafts:77", sourceID: sourceID)
        }
        // An offline edit exists only here, and Drafts lists it through the server copy.
        #expect(await server.subjects == (isTheirs ? [otherEditor == "saved" ? "Their edit" : "Report"] : []))
        #expect(try await backend.draft(for: "their-editor")?.subject == (isTheirs ? "Their edit" : nil))
        #expect(await store.draft(accountID: account.id, draftID: "remote-77-Drafts") == nil)
        await backend.disconnect()
    }

    @Test("a queued send whose server draft is gone stays in Outbox and is sent once")
    func queuedSendKeepsItsRevision() async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store, queue: queue)
        // Not connected yet, so the send is queued.
        let result = try await backend.send(draft: Self.draft("Report", remoteID: "Drafts:77"))
        #expect(result.warnings == [.queuedForRetry])
        await server.removeElsewhere(77)
        try await backend.connect()
        #expect(try await listedDrafts(backend).isEmpty)
        await backend.replayOfflineMutations()
        #expect(try await queue.pending().isEmpty)
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new") == nil)
        #expect(try await listedDrafts(backend).isEmpty)
        await backend.disconnect()
    }

    // MARK: Selections that include a draft on this device

    /// Drafts shows a local-only draft and Drafts:12.
    private func mixedSelection(
        queue: (any OfflineMutationQueue)? = nil
    ) async throws -> (IMAPSMTPBackend, DraftsServer, InMemoryIMAPDraftStagingStore) {
        let server = DraftsServer([Message(uid: 12, subject: "Server draft")], nextUID: 13)
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store, queue: queue)
        try await backend.connect()
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: Self.draft("Only here")) }
        await server.setFailing(false)
        #expect(try await listedDrafts(backend).map(\.isOnlyOnThisDevice) == [true, false])
        return (backend, server, store)
    }

    @Test("moving, copying or flagging a selection with a local draft changes nothing and says why", arguments: [
        "moveWithUndo", "move", "copy", "flag", "read", "offline move",
    ])
    func localDraftStopsTheWholeSelection(action: String) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let (backend, server, store) = try await mixedSelection(queue: queue)
        let ids = ["Drafts:12", "9C1F-new"]
        let error = await #expect(throws: MailBackendError.self) {
            switch action {
            case "moveWithUndo":
                _ = try await backend.moveWithUndo(messageIDs: ids, from: Self.drafts, to: Self.archive, sourceID: sourceID)
            case "move": try await backend.move(messageIDs: ids, to: Self.archive, sourceID: sourceID)
            case "copy": try await backend.copy(messageIDs: ids, to: Self.archive, sourceID: sourceID)
            case "flag": try await backend.setFlagged(true, for: ids, sourceID: sourceID)
            case "read": try await backend.setRead(true, for: ids, sourceID: sourceID)
            default:
                await backend.disconnect()
                try await backend.move(messageIDs: ids, to: Self.archive, sourceID: sourceID)
            }
        }
        #expect(error?.errorDescription?.contains("9C1F") == false)
        #expect(await server.movedUIDs.isEmpty)
        #expect(await server.flaggedUIDs.isEmpty)
        #expect(await server.copiedUIDs.isEmpty)
        #expect(await server.subjects == ["Server draft"])
        #expect(try await queue.pending().isEmpty)
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new") != nil)
        await backend.disconnect()
    }

    @Test("a refused server delete does not erase the only copy of a local draft", arguments: [true, false])
    func refusedDeleteKeepsLocalDraft(withUndo: Bool) async throws {
        let (backend, server, store) = try await mixedSelection()
        await server.setRefusesMoves(true)
        let ids = ["9C1F-new", "Drafts:12"]
        await #expect(throws: IMAPClientError.self) {
            if withUndo {
                _ = try await backend.moveWithUndo(messageIDs: ids, from: Self.drafts, to: Self.trash, sourceID: sourceID)
            } else {
                try await backend.delete(messageIDs: ids, sourceID: sourceID)
            }
        }
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new") != nil)
        #expect(try await listedDrafts(backend).count == 2)

        await server.setRefusesMoves(false)
        try await backend.delete(messageIDs: ids, sourceID: sourceID)
        #expect(try await listedDrafts(backend).isEmpty)
        #expect(await server.movedUIDs == [12])
        await backend.disconnect()
    }

    @Test("undo gives back the text on this device even when the server refuses to restore the rest", arguments: [true, false])
    func undoRestoresLocalDraftFirst(serverRestores: Bool) async throws {
        let (backend, server, store) = try await mixedSelection()
        let ids = ["Drafts:12", "9C1F-new"]
        let undo = try #require(
            try await backend.moveWithUndo(messageIDs: ids, from: Self.drafts, to: Self.trash, sourceID: sourceID)
        )
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new") == nil)
        await server.setRefusesMoves(!serverRestores)
        if serverRestores {
            #expect(try await undo.restore()["9C1F-new"] == "9C1F-new")
        } else {
            await #expect(throws: IMAPClientError.self) { _ = try await undo.restore() }
        }
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new")?.subject == "Only here")
        #expect(try await listedDrafts(backend).contains { $0.isOnlyOnThisDevice })
        await backend.disconnect()
    }

    // MARK: Files on disk

    @Test("drafts stored by earlier versions open, and earlier versions can read new files")
    func stagedFileFormat() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = Self.draft("Before the update", remoteID: "Drafts:5")
        try Self.write(JSONEncoder().encode(old), draftID: old.id, accountID: account.id, in: directory)
        let damaged = try JSONSerialization.data(withJSONObject: {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.draft("Damaged", id: "damaged")))
                as? [String: Any]
            object?["brevServerState"] = "unreadable"
            return try #require(object)
        }())
        try Self.write(damaged, draftID: "damaged", accountID: account.id, in: directory)

        let store: any IMAPDraftStagingStore = FileIMAPDraftStagingStore(rootDirectory: directory)
        #expect(await store.draft(accountID: account.id, draftID: old.id) == old)
        #expect(await store.serverState(accountID: account.id, draftID: old.id) == IMAPDraftServerState())
        #expect(await store.draft(accountID: account.id, draftID: "damaged")?.subject == "Damaged")
        #expect(await store.localDrafts(accountID: account.id).count == 2)

        var edited = old
        edited.subject = "After the update"
        #expect(await store.stageBeforeUpload(edited, accountID: account.id, uidValidity: 100))
        let file = Self.draftFile(old.id, accountID: account.id, in: directory)
        #expect(try JSONDecoder().decode(Draft.self, from: Data(contentsOf: file)) == edited)
        let reopened = FileIMAPDraftStagingStore(rootDirectory: directory)
        #expect(
            await reopened.serverState(accountID: account.id, draftID: "Drafts:5")
                == IMAPDraftServerState(uidValidity: 100, isUnsynced: true)
        )
    }

    /// Where every version keeps a draft.
    private static func draftFile(_ draftID: String, accountID: String, in root: URL) -> URL {
        func key(_ value: String) -> String { value.utf8.map { String(format: "%02x", $0) }.joined() }
        return root.appendingPathComponent(key(accountID)).appendingPathComponent("drafts")
            .appendingPathComponent(key(draftID) + ".json")
    }

    private static func write(_ data: Data, draftID: String, accountID: String, in root: URL) throws {
        let file = draftFile(draftID, accountID: accountID, in: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    // MARK: What exists only on this device

    @Test("compose may close only when exactly this draft is stored here and listed")
    func keepsLocalCopyIsExact() async throws {
        let server = DraftsServer([Message(uid: 12, subject: "Server draft")], nextUID: 13)
        let store = InMemoryIMAPDraftStagingStore()
        let backend = makeBackend(server, store: store)
        let draft = Self.draft("Only here")
        #expect(await !backend.keepsLocalCopy(of: draft))
        try await backend.connect()
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
        #expect(await backend.keepsLocalCopy(of: draft))
        var newer = draft
        newer.htmlBody = "<p>Typed later</p>"
        #expect(await !backend.keepsLocalCopy(of: newer))
        // The stored text refers to a file that never reached the store.
        newer.attachmentIDs = ["never-stored"]
        await #expect(throws: MailBackendError.self) { _ = try await backend.save(draft: newer) }
        #expect(await store.draft(accountID: account.id, draftID: newer.id) == newer)
        #expect(await !backend.keepsLocalCopy(of: newer))

        // The row of an uploaded draft opens the edit that is stored here.
        let edit = Self.draft("Edited", id: "editor-12", remoteID: "Drafts:12")
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: edit) }
        #expect(await backend.keepsLocalCopy(of: edit))
        #expect(try await backend.draft(for: "Drafts:12") == edit)
        await backend.disconnect()
        #expect(await makeBackend(server, store: InMemoryIMAPDraftStagingStore()).keepsLocalCopy(of: edit) == false)
    }

    @Test("unsynced changes count each local draft and queued change once")
    func unsyncedChangesAreCountedOnce() async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ScheduledSendStore.purge(accountID: account.id)
        }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let (backend, server, _) = try await mixedSelection(queue: queue)
        #expect(await backend.unsyncedChangeCount() == 1)
        _ = try await backend.save(draft: Self.draft("Uploaded", id: "uploaded"))
        #expect(await backend.unsyncedChangeCount() == 1)
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) {
            _ = try await backend.save(draft: Self.draft("Edited", id: "editor-12", remoteID: "Drafts:12"))
        }
        #expect(await backend.unsyncedChangeCount() == 2)
        try await queue.enqueue(PendingMutation(kind: .setRead(true), messageIDs: ["INBOX:1", "INBOX:2"]))
        #expect(await backend.unsyncedChangeCount() == 3)
        var scheduled = Self.draft("Later", id: "scheduled")
        scheduled.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: scheduled)
        #expect(await backend.unsyncedChangeCount() == 4)
        await backend.disconnect()
        // A send queued while offline also has a stored draft. It counts once.
        #expect(try await backend.send(draft: Self.draft("Queued", id: "queued")).warnings == [.queuedForRetry])
        #expect(await backend.unsyncedChangeCount() == 5)
    }
}
