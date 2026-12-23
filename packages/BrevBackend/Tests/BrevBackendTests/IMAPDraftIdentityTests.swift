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

    private(set) var messages: [Message] {
        didSet { if messages != oldValue { modSeq += 1 } }
    }

    private(set) var trash: [Message] = []
    private(set) var uidValidity = 100
    private(set) var listCount = 0
    private(set) var sentCount = 0
    private(set) var deletedSubjects: [String] = []
    private(set) var movedUIDs: [Int] = []
    private(set) var flaggedUIDs: [Int] = []
    private(set) var copiedUIDs: [Int] = []
    private let supportsUIDPLUS: Bool
    private var modSeq: UInt64 = 1
    private var nextUID: Int
    private var isFailing = false
    private var refusesMoves = false
    private var refusesAppends = false
    private var sendError: (any Error)?
    private var beforeAppend: (@Sendable () async -> Void)?

    init(_ messages: [Message] = [], nextUID: Int = 5, supportsUIDPLUS: Bool = true) {
        self.messages = messages
        self.nextUID = nextUID
        self.supportsUIDPLUS = supportsUIDPLUS
    }

    var subjects: [String] { messages.map(\.subject) }

    func setFailing(_ value: Bool) { isFailing = value }
    func setRefusesMoves(_ value: Bool) { refusesMoves = value }
    func setRefusesAppends(_ value: Bool) { refusesAppends = value }
    func setSendError(_ error: (any Error)?) { sendError = error }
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
        if refusesAppends { throw IMAPClientError.commandFailed(command: "APPEND", response: "NO [OVERQUOTA] Full") }
        defer { nextUID += 1 }
        let subject = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("Subject: ") }?.dropFirst("Subject: ".count)
        messages.append(Message(uid: nextUID, subject: subject.map(String.init) ?? ""))
        // Without UIDPLUS the message is stored, but the answer does not name it.
        return supportsUIDPLUS ? IMAPAppendResult(uidValidity: uidValidity, uid: nextUID) : IMAPAppendResult()
    }

    func send() throws -> SendResult {
        if let sendError { throw sendError }
        sentCount += 1
        return SendResult(sentMessageID: "accepted")
    }

    /// `UID EXPUNGE` after a SELECT that must still show the expected UIDVALIDITY.
    func delete(_ uids: [Int], expecting expected: Int? = nil) throws {
        if isFailing { throw Self.offline }
        if let expected, expected != uidValidity {
            throw IMAPClientError.commandFailed(command: "SELECT", response: "UIDVALIDITY changed")
        }
        guard supportsUIDPLUS else {
            throw IMAPClientError.commandNotSupported(command: "UID EXPUNGE", response: "No UIDPLUS")
        }
        deletedSubjects += messages.filter { uids.contains($0.uid) }.map(\.subject)
        messages.removeAll { uids.contains($0.uid) }
    }

    /// Moves between Drafts and Trash. Each message gets a new UID where it lands.
    func move(_ uids: [Int], from folderID: Folder.ID) throws -> IMAPMoveResult {
        if isFailing { throw Self.offline }
        if refusesMoves { throw IMAPClientError.commandFailed(command: "UID MOVE", response: "NO") }
        movedUIDs += uids
        var mappings: [Int: Int] = [:]
        for uid in uids {
            if folderID == "Trash" {
                guard let index = trash.firstIndex(where: { $0.uid == uid }) else { continue }
                mappings[uid] = nextUID
                messages.append(Message(uid: nextUID, subject: trash.remove(at: index).subject))
                nextUID += 1
            } else {
                guard let index = messages.firstIndex(where: { $0.uid == uid }) else { continue }
                mappings[uid] = 900 + trash.count
                trash.append(Message(uid: 900 + trash.count, subject: messages.remove(at: index).subject))
            }
        }
        return supportsUIDPLUS ? IMAPMoveResult(uidValidity: 1, uidMappings: mappings) : IMAPMoveResult()
    }

    func flag(_ uids: [Int]) { flaggedUIDs += uids }
    func copy(_ uids: [Int]) { copiedUIDs += uids }

    /// What SELECT and FETCH CHANGEDSINCE answer. Flags never change here.
    func changes() throws -> (highestModSeq: UInt64?, uidValidity: Int?, changes: [(uid: Int, flags: [String])]) {
        if isFailing { throw Self.offline }
        return (modSeq, uidValidity, [])
    }

    func page(before token: String?, limit: Int) throws -> IMAPMessageListingPage {
        if isFailing { throw Self.offline }
        listCount += 1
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
            uidValidity: uidValidity, highestModSeq: modSeq,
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

/// Both stores follow the same rules, so the tests run against each of them.
enum DraftStorage: CaseIterable, Sendable { case memory, disk }

/// The stores of one test. Opening again after a relaunch gives the same files, or the same memory.
private final class DraftStores: @unchecked Sendable {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("IMAPDraftIdentity-\(UUID().uuidString)")
    private let memory = InMemoryIMAPDraftStagingStore()
    private let lock = NSLock()
    private var isRefused: (@Sendable (URL) -> Bool)?

    deinit { try? FileManager.default.removeItem(at: directory) }

    func open(_ storage: DraftStorage) -> any IMAPDraftStagingStore {
        guard storage == .disk else { return memory }
        return FileIMAPDraftStagingStore(rootDirectory: directory) { [self] data, url in
            if lock.withLock({ isRefused })?(url) == true { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }
    }

    /// A full disk refuses writes. Reading and deleting still work.
    func refuseWrites(_ isRefused: (@Sendable (URL) -> Bool)?) { lock.withLock { self.isRefused = isRefused } }
}

@Suite("IMAP drafts keep their identity when UIDs change")
struct IMAPDraftIdentityTests {
    private typealias Message = DraftsServer.Message

    private let stores = DraftStores()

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
        conflicts: (any OfflineMutationConflictStore)? = nil, headers: (any IMAPMailboxHeaderCache)? = nil,
        condstore: Bool = false, draftsFolder: Folder = drafts
    ) -> IMAPSMTPBackend {
        let changes: IMAPSMTPBackend.CONDSTORESyncOperation = { _, _, _, _ in try await server.changes() }
        return IMAPSMTPBackend(
            account: account, configuration: configuration, credential: Self.credential,
            listFolders: { _, _ in [draftsFolder, Self.trash, Self.archive].map {
                IMAPFolderListing(path: $0.id, displayName: $0.name, delimiter: "/", flags: [], role: $0.role)
            } },
            listMessages: { _, _, folderID, token, limit in
                guard folderID == draftsFolder.id else {
                    return await IMAPMessageListingPage(messages: [], uidValidity: server.uidValidity)
                }
                return try await server.page(before: token, limit: limit)
            },
            fetchMessageBody: { _, _, _, uid in try await server.body(uid) },
            setMessageFlag: { _, _, _, uids, _, _ in await server.flag(uids) },
            moveMessages: { _, _, folderID, uids, _ in _ = try await server.move(uids, from: folderID) },
            moveMessagesWithResult: { _, _, folderID, uids, _, _ in try await server.move(uids, from: folderID) },
            copyMessages: { _, _, _, uids, _ in await server.copy(uids) },
            permanentlyDeleteMessages: { _, _, _, uids in try await server.delete(uids) },
            sendMessage: { _, _, _ in try await server.send() },
            appendDraftMessageWithResult: { _, _, _, data, _ in try await server.append(data) },
            deleteDraft: { _, _, _, uid, uidValidity in try await server.delete([uid], expecting: uidValidity) },
            condstoreSync: condstore ? changes : nil,
            headerCache: headers,
            draftStagingStore: store,
            offlineMutationQueue: queue,
            offlineMutationConflictStore: conflicts
        )
    }

    private static func draft(_ subject: String, id: String = "9C1F-new", remoteID: String? = nil) -> Draft {
        Draft(id: id, remoteID: remoteID, to: [.init(email: "bob@example.org")], subject: subject, htmlBody: "<p>\(subject)</p>")
    }

    private func listedDrafts(_ backend: IMAPSMTPBackend) async throws -> [MessageHeader] {
        try await backend.messages(in: Self.drafts, sourceID: sourceID, pageToken: nil).headers
    }

    // MARK: A renumbered Drafts folder

    @Test(
        "after a renumbering, the old UID opens and replaces only the message that now has it",
        arguments: DraftStorage.allCases
    )
    func renumberedUIDBelongsToAnotherDraft(storage: DraftStorage) async throws {
        let server = DraftsServer()
        let store = stores.open(storage)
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

    @Test(
        "an editor that was open before the renumbering cannot delete another draft",
        arguments: ["save", "send", "discard"], DraftStorage.allCases
    )
    func openEditorKeepsItsHandsOff(action: String, storage: DraftStorage) async throws {
        let server = DraftsServer()
        let store = stores.open(storage)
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

    @Test(
        "a renumbering that Brev has not listed yet cannot delete another draft",
        arguments: ["save", "send", "discard"], DraftStorage.allCases
    )
    func unnoticedRenumbering(action: String, storage: DraftStorage) async throws {
        let server = DraftsServer()
        let store = stores.open(storage)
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
        let old = Self.draft("A", remoteID: "Drafts:5")
        for key in [old.id, "Drafts:5"] {
            try Self.write(JSONEncoder().encode(old), draftID: key, accountID: account.id, in: stores.directory)
        }
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let backend = makeBackend(server, store: stores.open(.disk))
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
        let old = Self.draft("A", remoteID: "Drafts:5")
        for key in [old.id, "Drafts:5"] {
            try Self.write(JSONEncoder().encode(old), draftID: key, accountID: account.id, in: stores.directory)
        }
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let first = makeBackend(server, store: stores.open(.disk))
        try await first.connect()
        _ = try await listedDrafts(first)
        await first.disconnect()
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])

        let relaunched = makeBackend(server, store: stores.open(.disk))
        try await relaunched.connect()
        _ = try await listedDrafts(relaunched)
        #expect(try await relaunched.draft(for: "Drafts:5") == nil)
        #expect(try await relaunched.draft(for: old.id) == old)
        await relaunched.disconnect()
    }

    /// What 0.3.0 left after it saved, filed an upload under that UID and saved again.
    private func draftFrom030(_ storage: DraftStorage) async throws -> (store: any IMAPDraftStagingStore, draft: Draft) {
        let first = Self.draft("X", id: "X-local", remoteID: "Drafts:5")
        var second = first
        second.remoteID = "Drafts:6"
        second.attachmentIDs = ["file"]
        let file = IMAPDraftStagedAttachment(
            id: "file", draftID: "Drafts:5", filename: "notes.txt", mimeType: "text/plain", data: Data([1])
        )
        if storage == .memory {
            let store = InMemoryIMAPDraftStagingStore(
                draftsByIDByAccount: [account.id: ["Drafts:5": first, "Drafts:6": second, second.id: second]],
                attachmentsByIDByAccount: [account.id: [file.id: file]]
            )
            return (store, second)
        }
        for (key, draft) in [("Drafts:5", first), ("Drafts:6", second), (second.id, second)] {
            try Self.write(JSONEncoder().encode(draft), draftID: key, accountID: account.id, in: stores.directory)
        }
        let store = stores.open(.disk)
        await store.setAttachment(file, accountID: account.id)
        return (store, second)
    }

    @Test(
        "a file that 0.3.0 kept under an older UID stays with its draft after a renumbering",
        arguments: ["discard", "send"], DraftStorage.allCases
    )
    func attachmentsKeepTheirOwner(actionOnOtherDraft: String, storage: DraftStorage) async throws {
        let (store, second) = try await draftFrom030(storage)
        let server = DraftsServer([Message(uid: 6, subject: "X")], nextUID: 7)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        _ = try await listedDrafts(backend)
        var edited = try #require(try await backend.draft(for: "Drafts:6"))
        #expect(try await backend.localDraftAttachments(for: edited).map(\.data) == [Data([1])])
        edited.subject = "X edited offline"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: edited) }
        await server.setFailing(false)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "X")])
        #expect(try await listedDrafts(backend).map(\.subject) == ["X edited offline", "X", "B"])
        let reopened = try #require(try await backend.draft(for: second.id))
        #expect(try await backend.localDraftAttachments(for: reopened).map(\.data) == [Data([1])])

        // B has the UID that the file was kept under.
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        if actionOnOtherDraft == "send" {
            #expect(try await backend.send(draft: Self.draft("B", id: "editor-b", remoteID: "Drafts:5")).warnings.isEmpty)
        } else {
            let editor: any MailBackend = backend
            try await editor.discard(draftID: "Drafts:5", confirmedRemoteID: "Drafts:5", sourceID: sourceID)
        }
        #expect(await server.subjects == ["X"])
        #expect(try await backend.localDraftAttachments(for: reopened).map(\.data) == [Data([1])])
        _ = try await backend.save(draft: reopened)
        #expect(await server.subjects == ["X", "X edited offline"])
        await backend.disconnect()
    }

    @Test(
        "a scheduled message from 0.3.0 keeps its file after a renumbering and is sent",
        arguments: DraftStorage.allCases
    )
    func scheduledAttachmentsKeepTheirOwner(storage: DraftStorage) async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let (store, _) = try await draftFrom030(storage)
        let server = DraftsServer([Message(uid: 6, subject: "X")], nextUID: 7)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        _ = try await listedDrafts(backend)
        var scheduled = try #require(try await backend.draft(for: "Drafts:6"))
        scheduled.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: scheduled)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "X")])
        _ = try await listedDrafts(backend)
        // B has the UID that the file was kept under. Open it and discard it.
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        let editor: any MailBackend = backend
        try await editor.discard(draftID: "Drafts:5", confirmedRemoteID: "Drafts:5", sourceID: sourceID)
        #expect(await server.subjects == ["X"])
        try await backend.rescheduleSend(id: scheduled.id, for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await server.sentCount == 1)
        await backend.disconnect()
    }

    @Test("a full disk during a renumbering does not cost a draft its file", arguments: [true, false])
    func attachmentsSurviveFullDisk(refusesOnlyFiles: Bool) async throws {
        let (store, draft) = try await draftFrom030(.disk)
        await store.recordUIDValidity(100, replacing: nil, folderID: "Drafts", accountID: account.id)
        // A draft can still fit when its larger file does not.
        stores.refuseWrites { !refusesOnlyFiles || $0.path.contains("/attachments/") }
        await store.recordUIDValidity(200, replacing: 100, folderID: "Drafts", accountID: account.id)
        let backend = makeBackend(DraftsServer(), store: store)
        // The old UID finds nothing, and discarding the draft that has it now leaves the file alone.
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        await store.removeDraft(accountID: account.id, draftID: "Drafts:5")
        #expect(await store.attachment(accountID: account.id, attachmentID: "file") != nil)
        let other = Self.draft("B", id: "editor-b", remoteID: "Drafts:5")
        await store.setDraft(other, accountID: account.id, uidValidity: 200)
        #expect(await store.draft(accountID: account.id, draftID: "Drafts:5") == (refusesOnlyFiles ? other : nil))
        stores.refuseWrites(nil)
        await store.setDraft(other, accountID: account.id, uidValidity: 200)
        await store.removeDraft(accountID: account.id, draftID: other.id)
        #expect(try await backend.localDraftAttachments(for: draft).map(\.data) == [Data([1])])
    }

    // MARK: Two editors

    /// Two editors have the same draft open, and the second one's last edit exists only on this device.
    private func twoEditors(
        _ backend: IMAPSMTPBackend, _ server: DraftsServer
    ) async throws -> (first: Draft, second: Draft) {
        let first = try await backend.save(draft: Self.draft("Start"))
        var second = first
        second.subject = "Second editor"
        second = try await backend.save(draft: second)
        second.subject = "Second editor, offline"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: second) }
        await server.setFailing(false)
        return (first, second)
    }

    @Test(
        "an upload from another editor does not replace an edit that exists only here",
        arguments: DraftStorage.allCases
    )
    func uploadKeepsAnotherEditorsUnsyncedEdit(storage: DraftStorage) async throws {
        let server = DraftsServer()
        let store = stores.open(storage)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var (first, second) = try await twoEditors(backend, server)
        for number in 1 ... 3 {
            first.subject = "First editor \(number)"
            first = try await backend.save(draft: first)
            #expect(await store.draft(accountID: account.id, draftID: second.id) == second)
            // Each editor has one copy on the server.
            #expect(await server.subjects == ["Second editor", "First editor \(number)"])
        }
        second.subject = "Second editor, online"
        _ = try await backend.save(draft: second)
        #expect(await server.subjects == ["First editor 3", "Second editor, online"])
        await backend.disconnect()
    }

    @Test(
        "another editor cannot erase an edit that exists only here",
        arguments: ["save", "send", "queued send", "scheduled send"], DraftStorage.allCases
    )
    func otherEditorsActionsKeepTheEdit(action: String, storage: DraftStorage) async throws {
        try await otherEditorActs(action, storage: storage, afterRenumbering: false)
    }

    @Test(
        "another editor cannot erase that edit after a renumbering either",
        arguments: ["save", "send", "queued send", "scheduled send"], DraftStorage.allCases
    )
    func otherEditorsActionsKeepTheEditAfterRenumbering(action: String, storage: DraftStorage) async throws {
        try await otherEditorActs(action, storage: storage, afterRenumbering: true)
    }

    private func otherEditorActs(_ action: String, storage: DraftStorage, afterRenumbering: Bool) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ScheduledSendStore.purge(accountID: account.id)
        }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = DraftsServer()
        let store = stores.open(storage)
        let backend = makeBackend(server, store: store, queue: queue)
        try await backend.connect()
        _ = try await listedDrafts(backend)
        var (first, second) = try await twoEditors(backend, server)
        if afterRenumbering {
            await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "Second editor")])
            #expect(try await listedDrafts(backend).map(\.isOnlyOnThisDevice) == [true, false, false])
        }
        first.subject = "First editor"
        switch action {
        case "save":
            for number in 1 ... 3 {
                first.subject = "First editor \(number)"
                first = try await backend.save(draft: first)
            }
            #expect(await server.subjects.filter { $0.hasPrefix("First") } == ["First editor 3"])
        case "send":
            #expect(try await backend.send(draft: first).warnings.contains(.remoteDraftCleanupFailed))
        case "queued send":
            await server.setSendError(IMAPClientError.transport("offline"))
            await #expect(throws: IMAPClientError.self) { _ = try await backend.send(draft: first) }
            #expect(try await queue.pending().isEmpty)
        default:
            first.scheduledFor = Date().addingTimeInterval(3600)
            await #expect(throws: ScheduledSendEditingError.self) { _ = try await backend.send(draft: first) }
            #expect(backend.pendingScheduledSends().isEmpty)
        }
        #expect(await store.draft(accountID: account.id, draftID: second.id)?.subject == second.subject)
        #expect(await !server.deletedSubjects.contains("B"))
        #expect(await server.subjects.contains("Second editor"))
        // The second editor's text is still reachable from Drafts.
        let row = try #require(try await listedDrafts(backend).first {
            $0.subject == second.subject || $0.subject == "Second editor"
        })
        #expect(try await backend.draft(for: row.id)?.subject == second.subject)
        await backend.disconnect()
    }

    @Test(
        "a save from another window does not remove the row of an edit that exists only here",
        arguments: DraftStorage.allCases
    )
    func saveKeepsTheOtherEditorsRow(storage: DraftStorage) async throws {
        let server = DraftsServer()
        let backend = makeBackend(server, store: stores.open(storage))
        try await backend.connect()
        _ = try await listedDrafts(backend)
        var (first, second) = try await twoEditors(backend, server)
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "Second editor")])
        let row = try #require(try await listedDrafts(backend).first)
        #expect(row.isOnlyOnThisDevice)
        let events = backend.subscribeToChanges()
        for number in 1 ... 2 {
            first.subject = "First editor \(number)"
            first = try await backend.save(draft: first)
        }
        second = try #require(try await backend.draft(for: row.id))
        try await backend.discard(draftID: second.id)
        // The row goes when its own draft is deleted, after the first window replaced its first copy.
        var removed: [String] = []
        for await event in events {
            if case .messagesRemoved(_, let ids) = event { removed += ids }
            if removed.contains(row.id) { break }
        }
        #expect(removed == ["Drafts:10", row.id])
        await backend.disconnect()
    }

    @Test("two windows with the same server draft both keep their failed edits", arguments: DraftStorage.allCases)
    func secondWindowKeepsItsFailedEdit(storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage))
        try await backend.connect()
        // Compose gave the server's draft a new identity in each window.
        let saved = try await backend.save(draft: Self.draft("First window", id: "window-1", remoteID: "Drafts:77"))
        let other = Self.draft("Second window", id: "window-2", remoteID: "Drafts:77")
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: other) }
        #expect(await backend.keepsLocalCopy(of: other))
        await server.setFailing(false)
        #expect(try await listedDrafts(backend).map(\.subject) == ["Second window", "First window"])
        #expect(try await backend.draft(for: "Drafts:78") == saved)
        await backend.disconnect()
    }

    @Test(
        "an editor with an outdated UID does not change what Brev knows about the draft",
        arguments: ["discard", "send", "save"], DraftStorage.allCases
    )
    func staleEditorLeavesTheDraftAlone(action: String, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage))
        try await backend.connect()
        var stale = Self.draft("First", remoteID: "Drafts:77")
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: stale) }
        await server.setFailing(false)
        await server.removeElsewhere(77)
        let row = try #require(try await listedDrafts(backend).first)
        #expect(row.isOnlyOnThisDevice)
        var current = try #require(try await backend.draft(for: row.id))
        current.subject = "Second"
        current = try await backend.save(draft: current)
        #expect(current.remoteID == "Drafts:78")

        stale.subject = "Stale"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: stale) }
        #expect(await !backend.keepsLocalCopy(of: stale))
        await server.setFailing(false)
        switch action {
        case "send":
            #expect(try await backend.send(draft: current).warnings.isEmpty)
        case "save":
            current.subject = "Second again"
            current = try await backend.save(draft: current)
            #expect(await server.subjects == ["Second again"])
            fallthrough
        default:
            let editor: any MailBackend = backend
            try await editor.discard(draftID: current.id, confirmedRemoteID: current.remoteID, sourceID: sourceID)
        }
        #expect(await server.messages.isEmpty)
        #expect(try await listedDrafts(backend).isEmpty)
        await backend.disconnect()
    }

    @Test(
        "discarding after a failed save or a refused send deletes the text of that editor",
        arguments: ["save", "send"], DraftStorage.allCases
    )
    func editorDiscardsItsOwnEdit(failure: String, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let store = stores.open(storage)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:77"])
        #expect(try await backend.draft(for: "Drafts:77") == nil)
        let edited = Self.draft("Edited", id: "window-1", remoteID: "Drafts:77")
        if failure == "save" {
            await server.setFailing(true)
            await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: edited) }
            await server.setFailing(false)
        } else {
            await server.setSendError(MailBackendError.permissionDenied(message: "550 rejected"))
            await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: edited) }
        }
        #expect(await store.localDrafts(accountID: account.id).map(\.draft) == [edited])
        let editor: any MailBackend = backend
        try await editor.discard(draftID: edited.id, confirmedRemoteID: edited.remoteID, sourceID: sourceID)
        #expect(await server.messages.isEmpty)
        #expect(try await listedDrafts(backend).isEmpty)
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test(
        "a discard never succeeds while an edit from another window stays",
        arguments: ["window-2", "Drafts:77"], DraftStorage.allCases
    )
    func staleEditorCannotDiscardAnUnseenEdit(staleID: String, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage))
        try await backend.connect()
        await server.setFailing(true)
        let edited = Self.draft("Edited", id: "window-1", remoteID: "Drafts:77")
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: edited) }
        await server.setFailing(false)
        // This window opened the server's copy before that edit. It has an ID of its own or knows only the UID.
        let window: any MailBackend = backend
        await #expect(throws: MailBackendError.self) {
            try await window.discard(draftID: staleID, confirmedRemoteID: "Drafts:77", sourceID: sourceID)
        }
        #expect(await server.subjects == ["Report"])
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:77"])
        #expect(try await backend.draft(for: "Drafts:77") == edited)
        // The window that made the edit can still discard it.
        try await window.discard(draftID: edited.id, confirmedRemoteID: edited.remoteID, sourceID: sourceID)
        #expect(try await listedDrafts(backend).isEmpty)
        await backend.disconnect()
    }

    @Test(
        "a sent message does not stay in Drafts when another window had saved the draft",
        arguments: ["scheduled", "queued"], DraftStorage.allCases
    )
    func sentDraftLeavesDrafts(kind: String, storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ScheduledSendStore.purge(accountID: account.id)
        }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let store = stores.open(storage)
        let backend = makeBackend(server, store: store, queue: queue)
        try await backend.connect()
        var first = try await backend.save(draft: Self.draft("First", id: "window-1", remoteID: "Drafts:77"))
        var second = first
        second.subject = "Second"
        second = try await backend.save(draft: second)
        if kind == "scheduled" {
            first.scheduledFor = Date().addingTimeInterval(3600)
            _ = try await backend.send(draft: first)
            try await backend.rescheduleSend(id: first.id, for: .distantPast)
            await backend.deliverDueScheduledSends()
            #expect(await server.sentCount == 1)
            #expect(await server.subjects == ["Second"])
        } else {
            // This window still has the UID that the draft was opened under.
            await server.setSendError(IMAPClientError.transport("offline"))
            let other = Self.draft("Other", id: "window-2", remoteID: "Drafts:77")
            #expect(try await backend.send(draft: other).warnings == [.queuedForRetry])
            await server.setSendError(nil)
            #expect(try await backend.send(draft: second).warnings.isEmpty)
            await backend.replayOfflineMutations()
            #expect(await server.sentCount == 2)
            #expect(await server.messages.isEmpty)
        }
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        await backend.disconnect()
    }

    @Test("a queued message leaves Drafts although a full disk kept the other window's copy off this device")
    func queuedDraftLeavesDraftsAfterFullDisk() async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = DraftsServer()
        let store = stores.open(.disk)
        let backend = makeBackend(server, store: store, queue: queue)
        try await backend.connect()
        stores.refuseWrites { _ in true }
        #expect(try await backend.save(draft: Self.draft("Report", id: "window-1")).remoteID == "Drafts:5")
        stores.refuseWrites(nil)
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        await server.setSendError(IMAPClientError.transport("offline"))
        let other = Self.draft("Report", id: "window-2", remoteID: "Drafts:5")
        #expect(try await backend.send(draft: other).warnings == [.queuedForRetry])
        await server.setSendError(nil)
        await backend.replayOfflineMutations()
        #expect(await server.sentCount == 1)
        #expect(await server.messages.isEmpty)
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        await backend.disconnect()
    }

    // MARK: Interrupted and refused writes

    @Test("a save that stopped before it wrote the UID recovers", arguments: ["older copy", "no copy", "empty record"])
    func interruptedSaveRecovers(leftover: String) async throws {
        let server = DraftsServer([Message(uid: 4, subject: "T1")])
        let placeholder = leftover == "empty record" ? try writePlaceholder(uid: 4) : nil
        let backend = makeBackend(server, store: stores.open(.disk))
        try await backend.connect()
        var draft = Self.draft("T1", remoteID: "Drafts:4")
        if leftover == "older copy" { draft = try await backend.save(draft: draft) }
        let uid = try #require(draft.remoteID)
        // The local ID is written first. The app stops before it writes the UID.
        let uidFile = Self.draftFile(uid, accountID: account.id, in: stores.directory).lastPathComponent
        stores.refuseWrites { $0.lastPathComponent == uidFile }
        draft.subject = "T2"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
        #expect(await backend.keepsLocalCopy(of: draft))
        await server.setFailing(false)
        stores.refuseWrites(nil)
        if let placeholder {
            try Self.write(JSONEncoder().encode(placeholder), draftID: uid, accountID: account.id, in: stores.directory)
        }

        let relaunched = makeBackend(server, store: stores.open(.disk))
        try await relaunched.connect()
        #expect(try await listedDrafts(relaunched).map(\.id) == [uid])
        #expect(try await relaunched.draft(for: uid) == draft)
        #expect(await relaunched.unsyncedChangeCount() == 1)
        for subject in ["T3", "T4", "T5"] {
            draft.subject = subject
            draft = try await relaunched.save(draft: draft)
            #expect(await server.subjects == [subject])
        }
        #expect(try await relaunched.draft(for: draft.id) == draft)
        draft.subject = "T6"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await relaunched.save(draft: draft) }
        #expect(await relaunched.keepsLocalCopy(of: draft))
        await server.setFailing(false)
        let editor: any MailBackend = relaunched
        try await editor.discard(draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: sourceID)
        #expect(await server.messages.isEmpty)
        #expect(try await listedDrafts(relaunched).isEmpty)
        await relaunched.disconnect()
    }

    /// What 0.3.0 kept for a listed draft that had no local copy: an empty record under both IDs.
    private func writePlaceholder(uid: Int) throws -> Draft {
        let empty = Draft(id: "remote-\(uid)-Drafts", remoteID: "Drafts:\(uid)", subject: "Report")
        for key in ["Drafts:\(uid)", empty.id] {
            try Self.write(JSONEncoder().encode(empty), draftID: key, accountID: account.id, in: stores.directory)
        }
        return empty
    }

    @Test(
        "an empty record from 0.3.0 does not hide a draft whose UID was never written",
        arguments: ["edit", "edit, then the app stopped", "upload"]
    )
    func placeholderDoesNotHideADraft(kind: String) async throws {
        // The order in which the disk lists files depends on their names.
        for number in 1 ... 20 {
            let uid = "Drafts:\(number)"
            let empty = try writePlaceholder(uid: number)
            let draft = Self.draft("Edited", id: UUID().uuidString, remoteID: uid)
            let uidFile = Self.draftFile(uid, accountID: account.id, in: stores.directory).lastPathComponent
            let store = stores.open(.disk)
            await store.recordUIDValidity(100, replacing: nil, folderID: "Drafts", accountID: account.id)
            stores.refuseWrites { $0.lastPathComponent == uidFile }
            if kind == "upload" {
                #expect(await store.replaceDraft(draft, accountID: account.id, ifMatching: nil, uidValidity: 100))
            } else {
                #expect(await store.stageBeforeUpload(draft, accountID: account.id, uidValidity: 100))
            }
            stores.refuseWrites(nil)
            if kind == "edit, then the app stopped" {
                // It stopped after the first write, so the empty record is still under the UID.
                try Self.write(JSONEncoder().encode(empty), draftID: uid, accountID: account.id, in: stores.directory)
            }
            #expect(await stores.open(.disk).draft(accountID: account.id, draftID: uid) == draft)
        }
    }

    @Test("without a file under the UID, the edit that exists only here comes before a synced copy")
    func unsyncedEditComesFirst() async throws {
        for number in 1 ... 20 {
            let uid = "Drafts:\(number)"
            let synced = Self.draft("Synced", id: UUID().uuidString, remoteID: uid)
            let edit = Self.draft("Edited", id: UUID().uuidString, remoteID: uid)
            let store = stores.open(.disk)
            #expect(await store.replaceDraft(synced, accountID: account.id, ifMatching: nil, uidValidity: 100))
            await store.setDraft(edit, accountID: account.id, uidValidity: 100)
            try FileManager.default.removeItem(at: Self.draftFile(uid, accountID: account.id, in: stores.directory))
            #expect(await store.draft(accountID: account.id, draftID: uid) == edit)
        }
    }

    @Test(
        "after a renumbering, a record from 0.3.0 never opens as the draft that has its UID now",
        arguments: ["full disk", "no file under the UID", "another folder first"]
    )
    func recordFrom030DoesNotClaimARenumberedUID(kind: String) async throws {
        let old = Self.draft("A", remoteID: "Drafts:5")
        for key in kind == "no file under the UID" ? [old.id] : [old.id, "Drafts:5"] {
            try Self.write(JSONEncoder().encode(old), draftID: key, accountID: account.id, in: stores.directory)
        }
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        // The header cache remembers the numbering that 0.3.0 saw.
        let headers = InMemoryIMAPMailboxHeaderCache()
        let before = makeBackend(server, store: InMemoryIMAPDraftStagingStore(), headers: headers)
        try await before.connect()
        try await before.refresh(folder: Self.archive)
        try await before.refresh(folder: Self.drafts)
        await before.disconnect()
        await server.renumber([Message(uid: 5, subject: "B"), Message(uid: 9, subject: "A")])

        if kind == "full disk" { stores.refuseWrites { _ in true } }
        let updated = makeBackend(server, store: stores.open(.disk), headers: headers)
        try await updated.connect()
        // The whole server was renumbered. Listing another folder first clears the caches of every folder.
        if kind == "another folder first" { try await updated.refresh(folder: Self.archive) }
        try await updated.refresh(folder: Self.drafts)
        #expect(try await updated.draft(for: "Drafts:5") == nil)
        let known = await stores.open(.disk).serverState(accountID: account.id, draftID: old.id)
        #expect(known?.uidValidity == (kind == "full disk" ? nil : 100))
        await updated.disconnect()

        // Now there is room again, and nothing says any more that the folder was renumbered.
        stores.refuseWrites(nil)
        _ = try writePlaceholder(uid: 9)
        let relaunched = makeBackend(server, store: stores.open(.disk), headers: headers)
        try await relaunched.connect()
        try await relaunched.refresh(folder: Self.drafts)
        #expect(try await relaunched.draft(for: "Drafts:5") == nil)
        #expect(try await relaunched.draft(for: old.id) == old)
        _ = try await relaunched.save(draft: Self.draft("B edited", id: "editor-b", remoteID: "Drafts:5"))
        #expect(await server.subjects == ["A", "B edited"])
        #expect(await server.deletedSubjects == ["B"])
        await relaunched.disconnect()
    }

    @Test("a full disk leaves one copy on the server and nothing outdated here", arguments: [true, false])
    func fullDiskLeavesOneCopy(hadUnsyncedEdit: Bool) async throws {
        let server = DraftsServer()
        let store = stores.open(.disk)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var draft = try await backend.save(draft: Self.draft("T1"))
        if hadUnsyncedEdit {
            draft.subject = "T1 edited offline"
            await server.setFailing(true)
            await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
            await server.setFailing(false)
        }
        stores.refuseWrites { _ in true }
        draft.subject = "Never stored"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
        #expect(await !backend.keepsLocalCopy(of: draft))
        await server.setFailing(false)
        for subject in ["T2", "T3"] {
            draft.subject = subject
            draft = try await backend.save(draft: draft)
            #expect(await server.subjects == [subject])
        }
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        #expect(try await listedDrafts(backend).map(\.subject) == ["T3"])

        // Once there is room again, the draft is kept here as before.
        stores.refuseWrites(nil)
        draft.subject = "T4"
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
        #expect(await backend.keepsLocalCopy(of: draft))
        await server.setFailing(false)
        let editor: any MailBackend = backend
        try await editor.discard(draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: sourceID)
        #expect(await server.messages.isEmpty)
        await backend.disconnect()
    }

    // MARK: Opened before a renumbering

    @Test(
        "an editor never deletes another message that has its older UID now",
        arguments: ["second window", "server copy"], DraftStorage.allCases
    )
    func olderUIDNeverDeletesAnotherMessage(editor: String, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 6, subject: "Report")], nextUID: 7)
        let store = stores.open(storage)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        _ = try await listedDrafts(backend)
        if editor == "second window" {
            // Two windows have the draft. One saved it again, so only the other still has the older UID.
            var stale = try await backend.save(draft: Self.draft("A"))
            #expect(stale.remoteID == "Drafts:7")
            var current = stale
            current.subject = "A2"
            current = try await backend.save(draft: current)
            await server.renumber([Message(uid: 7, subject: "B"), Message(uid: 9, subject: "A2")])
            _ = try await listedDrafts(backend)
            #expect(try await backend.draft(for: "Drafts:7") == nil)
            stale.subject = "A3"
            _ = try await backend.save(draft: stale)
            #expect(await server.subjects == ["B", "A2", "A3"])
        } else {
            #expect(try await backend.draft(for: "Drafts:6") == nil)
            await server.renumber([Message(uid: 5, subject: "Report")])
            _ = try await listedDrafts(backend)
            let other = try await backend.save(draft: Self.draft("Other"))
            #expect(other.remoteID == "Drafts:6")
            let window: any MailBackend = backend
            await #expect(throws: MailBackendError.self) {
                try await window.discard(draftID: "Drafts:6", confirmedRemoteID: "Drafts:6", sourceID: sourceID)
            }
            #expect(await server.subjects == ["Report", "Other"])
            #expect(await store.draft(accountID: account.id, draftID: other.id) == other)
        }
        await backend.disconnect()
    }

    @Test("an editor that lost track of its UID keeps its newest failed edit", arguments: DraftStorage.allCases)
    func outdatedEditorKeepsNewestEdit(storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 5, subject: "Report")])
        let backend = makeBackend(server, store: stores.open(storage))
        try await backend.connect()
        _ = try await listedDrafts(backend)
        // The UID was opened both before and after the renumbering, so it proves nothing.
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        await server.renumber([Message(uid: 5, subject: "Report")])
        _ = try await listedDrafts(backend)
        #expect(try await backend.draft(for: "Drafts:5") == nil)
        var open = Self.draft("Report", remoteID: "Drafts:5")
        await server.setFailing(true)
        for subject in ["v1", "v2"] {
            open.subject = subject
            await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: open) }
            #expect(await backend.keepsLocalCopy(of: open))
        }
        await server.setFailing(false)
        #expect(try await listedDrafts(backend).map(\.subject) == ["v2", "Report"])
        open.subject = "v3"
        _ = try await backend.save(draft: open)
        #expect(try await listedDrafts(backend).map(\.subject) == ["v3", "Report"])
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test(
        "a server draft opened before the renumbering is not mistaken for the one that took its UID",
        arguments: DraftStorage.allCases
    )
    func serverDraftOpenedBeforeRenumbering(storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let backend = makeBackend(server, store: stores.open(storage))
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

    @Test(
        "a scheduled send still goes out after a renumbering and leaves the other draft alone",
        arguments: DraftStorage.allCases
    )
    func scheduledSendSurvivesRenumbering(storage: DraftStorage) async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let server = DraftsServer()
        let store = stores.open(storage)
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

    @Test(
        "scheduling names a file that is not on this device and schedules nothing",
        arguments: ["never stored", "full disk"]
    )
    func schedulingNamesAMissingFile(kind: String) async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let store = stores.open(.disk)
        let server = DraftsServer()
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        func upload() async throws -> String {
            try await backend.uploadAttachment(
                draftID: "9C1F-new", data: Data([1]), filename: "notes.txt", mimeType: "text/plain"
            )
        }
        var missing = "gone"
        if kind == "full disk" {
            // The file is in memory only, so a relaunch before the send time would lose it.
            stores.refuseWrites { $0.path.contains("/attachments/") }
            missing = try await upload()
            stores.refuseWrites(nil)
        }
        var draft = Self.draft("Report")
        draft.scheduledFor = Date().addingTimeInterval(3600)
        draft.attachmentIDs = try await [upload(), missing]
        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        guard case .notFound(let id) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(id == missing)
        #expect(backend.pendingScheduledSends().isEmpty)
        // The text stays, and scheduling works once the file is there.
        #expect(await store.draft(accountID: account.id, draftID: draft.id) == draft)
        draft.attachmentIDs[1] = try await upload()
        _ = try await backend.send(draft: draft)
        await backend.disconnect()
        let relaunched = makeBackend(server, store: stores.open(.disk))
        try await relaunched.connect()
        try await relaunched.rescheduleSend(id: draft.id, for: .distantPast)
        await relaunched.deliverDueScheduledSends()
        #expect(relaunched.pendingScheduledSends().isEmpty)
        #expect(await server.sentCount == 1)
        await relaunched.disconnect()
    }

    @Test("a withdrawn scheduled send opens its own text after a renumbering", arguments: DraftStorage.allCases)
    func withdrawnScheduledSend(storage: DraftStorage) async throws {
        defer { ScheduledSendStore.purge(accountID: account.id) }
        let server = DraftsServer()
        let backend = makeBackend(server, store: stores.open(storage))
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

    @Test(
        "an edit that never reached the server is listed on its own after a renumbering",
        arguments: DraftStorage.allCases
    )
    func unsyncedEditSurvivesRenumbering(storage: DraftStorage) async throws {
        let server = DraftsServer()
        let store = stores.open(storage)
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

    @Test("an unsynced edit is listed when the server has another Drafts folder", arguments: DraftStorage.allCases)
    func draftsFolderWasRenamed(storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 5, subject: "A")], nextUID: 6)
        let store = stores.open(storage)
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
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let first = makeBackend(server, store: stores.open(.disk))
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

        let relaunched = makeBackend(server, store: stores.open(.disk))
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

    @Test(
        "a failed edit is listed although Brev already saw that its server draft was gone",
        arguments: [true, false], DraftStorage.allCases
    )
    func failedEditAfterKnownRemoval(condstore: Bool, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 12, subject: "Other")], nextUID: 78)
        let backend = makeBackend(
            server, store: stores.open(storage), headers: InMemoryIMAPMailboxHeaderCache(), condstore: condstore
        )
        try await backend.connect()
        var open = try await backend.save(draft: Self.draft("Report"))
        try await backend.refresh(folder: Self.drafts)
        await server.removeElsewhere(78)
        try await backend.refresh(folder: Self.drafts)
        #expect(try await listedDrafts(backend).map(\.id) == ["Drafts:12"])

        open.subject = "Report v2"
        await server.setRefusesAppends(true)
        await #expect(throws: IMAPClientError.self) { _ = try await backend.save(draft: open) }
        #expect(await backend.keepsLocalCopy(of: open))
        try await backend.refresh(folder: Self.drafts)
        let headers = try await listedDrafts(backend)
        #expect(headers.map(\.subject) == ["Report v2", "Other"])
        #expect(headers.map(\.isOnlyOnThisDevice) == [true, false])
        #expect(try await backend.draft(for: open.id)?.subject == "Report v2")
        if condstore {
            // With no UID left to check, an unchanged folder is not listed again.
            let listings = await server.listCount
            try await backend.refresh(folder: Self.drafts)
            #expect(await server.listCount == listings)
        }
        await backend.disconnect()
    }

    @Test(
        "a listing that overlaps a failing save is repeated, so the edit is still listed",
        arguments: [true, false], DraftStorage.allCases
    )
    func listingDuringFailingSave(condstore: Bool, storage: DraftStorage) async throws {
        let server = DraftsServer(nextUID: 78)
        let backend = makeBackend(
            server, store: stores.open(storage), headers: InMemoryIMAPMailboxHeaderCache(), condstore: condstore
        )
        try await backend.connect()
        var open = try await backend.save(draft: Self.draft("Report"))
        try await backend.refresh(folder: Self.drafts)
        open.subject = "Report v2"
        await server.setRefusesAppends(true)
        await server.setBeforeAppend {
            await server.removeElsewhere(78)
            try? await backend.refresh(folder: Self.drafts)
        }
        await #expect(throws: IMAPClientError.self) { _ = try await backend.save(draft: open) }
        await server.setBeforeAppend(nil)
        try await backend.refresh(folder: Self.drafts)
        #expect(try await listedDrafts(backend).map(\.subject) == ["Report v2"])
        await backend.disconnect()
    }

    @Test("a saved draft that another device sent or deleted does not come back")
    func syncedDraftRemovedElsewhereStaysGone() async throws {
        let server = DraftsServer()
        let first = makeBackend(server, store: stores.open(.disk))
        try await first.connect()
        _ = try await first.save(draft: Self.draft("Sent from the phone"))
        await first.disconnect()
        await server.removeElsewhere(5)
        let relaunched = makeBackend(server, store: stores.open(.disk))
        try await relaunched.connect()
        #expect(try await listedDrafts(relaunched).isEmpty)
        await relaunched.disconnect()
    }

    @Test(
        "a missing UID is found even when Drafts has more messages than one page",
        arguments: [true, false], DraftStorage.allCases
    )
    func missingUIDBeyondFirstPage(isRemoved: Bool, storage: DraftStorage) async throws {
        let server = DraftsServer((1 ... 60).map { Message(uid: $0, subject: "Draft \($0)") }, nextUID: 61)
        let backend = makeBackend(server, store: stores.open(storage))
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

    @Test(
        "an open editor keeps saving after its server draft was removed",
        arguments: [true, false], DraftStorage.allCases
    )
    func openEditorAfterRemovalElsewhere(uploadWorks: Bool, storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage))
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

    @Test("a queued send whose server draft is gone stays in Outbox and is sent once", arguments: DraftStorage.allCases)
    func queuedSendKeepsItsRevision(storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let store = stores.open(storage)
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

    @Test(
        "a failed send can be retried after its server draft disappeared, unless it was edited",
        arguments: ["untouched", "saved again", "edited"], DraftStorage.allCases
    )
    func failedSendAfterRemovalElsewhere(since: String, storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let conflicts = UserDefaultsMutationConflictStore(defaults: defaults, storageKey: "conflicts")
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage), queue: queue, conflicts: conflicts)
        try await backend.connect()
        await server.setSendError(IMAPClientError.transport("offline"))
        let draft = Self.draft("Report", remoteID: "Drafts:77")
        #expect(try await backend.send(draft: draft).warnings == [.queuedForRetry])
        await server.setSendError(MailBackendError.permissionDenied(message: "550 rejected"))
        await backend.replayOfflineMutations()
        let conflict = try #require(try await conflicts.conflicts().first)
        await server.removeElsewhere(77)
        // Nothing but this device has the failed message, so Drafts must show it.
        let row = try #require(try await listedDrafts(backend).first)
        #expect(row.isOnlyOnThisDevice)
        await server.setSendError(nil)

        var opened = try #require(try await backend.draft(for: row.id))
        if since == "edited" { opened.subject = "Another message" }
        if since != "untouched" { _ = try await backend.save(draft: opened) }
        if since == "edited" {
            await #expect(throws: MailBackendError.self) {
                try await backend.retryConflict(id: conflict.id, sourceID: sourceID)
            }
            #expect(try await conflicts.conflicts().map(\.id) == [conflict.id])
            #expect(try await queue.pending().isEmpty)
            #expect(await server.sentCount == 0)
        } else {
            try await backend.retryConflict(id: conflict.id, sourceID: sourceID)
            await backend.replayOfflineMutations()
            await backend.replayOfflineMutations()
            #expect(await server.sentCount == 1)
            #expect(try await conflicts.conflicts().isEmpty)
            #expect(try await queue.pending().isEmpty)
            #expect(try await listedDrafts(backend).isEmpty)
        }
        await backend.disconnect()
    }

    // MARK: Selections that include a draft on this device

    /// Drafts shows a local-only draft and Drafts:12.
    private func mixedSelection(
        _ storage: DraftStorage, queue: (any OfflineMutationQueue)? = nil, supportsUIDPLUS: Bool = true
    ) async throws -> (IMAPSMTPBackend, DraftsServer, any IMAPDraftStagingStore) {
        let server = DraftsServer(
            [Message(uid: 12, subject: "Server draft")], nextUID: 13, supportsUIDPLUS: supportsUIDPLUS
        )
        let store = stores.open(storage)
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
    ], DraftStorage.allCases)
    func localDraftStopsTheWholeSelection(action: String, storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let (backend, server, store) = try await mixedSelection(storage, queue: queue)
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

    @Test(
        "a refused server delete does not erase the only copy of a local draft",
        arguments: [true, false], DraftStorage.allCases
    )
    func refusedDeleteKeepsLocalDraft(withUndo: Bool, storage: DraftStorage) async throws {
        let (backend, server, store) = try await mixedSelection(storage)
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

    @Test(
        "undo gives back the text on this device even when the server refuses to restore the rest",
        arguments: [true, false], DraftStorage.allCases
    )
    func undoRestoresLocalDraftFirst(serverRestores: Bool, storage: DraftStorage) async throws {
        let (backend, server, store) = try await mixedSelection(storage)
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

    @Test(
        "an undo that the server refused once can be finished, whatever happened to the text here since",
        arguments: ["nothing", "edited", "sent"], DraftStorage.allCases
    )
    func undoCanBeRetried(since: String, storage: DraftStorage) async throws {
        let (backend, server, store) = try await mixedSelection(storage)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ["Drafts:12", "9C1F-new"], from: Self.drafts, to: Self.trash, sourceID: sourceID
        ))
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await undo.restore() }
        await server.setFailing(false)
        var local = try #require(await store.draft(accountID: account.id, draftID: "9C1F-new"))
        if since == "edited" {
            local.subject = "Edited"
            local = try await backend.save(draft: local)
        } else if since == "sent" {
            _ = try await backend.send(draft: local)
        }
        let restored = try await undo.restore()
        #expect(Set(restored.keys) == ["Drafts:12", "9C1F-new"])
        #expect(await server.subjects.contains("Server draft"))
        #expect(await server.trash.isEmpty)
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new") == (since == "sent" ? nil : local))
        #expect(await server.sentCount == (since == "sent" ? 1 : 0))
        await backend.disconnect()
    }

    @Test(
        "undo keeps the newer text when an open editor saved the deleted draft again",
        arguments: DraftStorage.allCases
    )
    func undoAfterEditorSavedAgain(storage: DraftStorage) async throws {
        let (backend, server, store) = try await mixedSelection(storage)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ["Drafts:12", "9C1F-new"], from: Self.drafts, to: Self.trash, sourceID: sourceID
        ))
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: Self.draft("Typed later")) }
        await server.setFailing(false)
        _ = try await undo.restore()
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new")?.subject == "Typed later")
        #expect(await server.subjects == ["Server draft"])
        await backend.disconnect()
    }

    @Test(
        "after an undo, an open editor and a failed send still find the draft",
        arguments: ["save", "send", "retry"], DraftStorage.allCases
    )
    func undoKeepsTheFormerUID(action: String, storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let conflicts = UserDefaultsMutationConflictStore(defaults: defaults, storageKey: "conflicts")
        let server = DraftsServer([Message(uid: 77, subject: "Report")], nextUID: 78)
        let backend = makeBackend(server, store: stores.open(storage), queue: queue, conflicts: conflicts)
        try await backend.connect()
        var open = Self.draft("Report", remoteID: "Drafts:77")
        await server.setSendError(IMAPClientError.transport("offline"))
        _ = try await backend.send(draft: open)
        await server.setSendError(MailBackendError.permissionDenied(message: "550 rejected"))
        await backend.replayOfflineMutations()
        await server.setSendError(nil)
        let conflict = try #require(try await conflicts.conflicts().first)
        await server.removeElsewhere(77)
        let row = try #require(try await listedDrafts(backend).first)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: [row.id], from: Self.drafts, to: Self.trash, sourceID: sourceID
        ))
        _ = try await undo.restore()
        switch action {
        case "save":
            open.subject = "Report v2"
            _ = try await backend.save(draft: open)
            #expect(try await listedDrafts(backend).map(\.subject) == ["Report v2"])
            #expect(await backend.unsyncedChangeCount() == 0)
        case "send":
            _ = try await backend.send(draft: open)
        default:
            try await backend.retryConflict(id: conflict.id, sourceID: sourceID)
            await backend.replayOfflineMutations()
        }
        #expect(await server.sentCount == (action == "save" ? 0 : 1))
        if action != "save" { #expect(try await listedDrafts(backend).isEmpty) }
        await backend.disconnect()
    }

    @Test("undo on a full disk says so and gives back text and files once there is room", arguments: [true, false])
    func undoOnFullDisk(refusesOnlyFiles: Bool) async throws {
        let server = DraftsServer()
        let store = stores.open(.disk)
        let backend = makeBackend(server, store: store)
        try await backend.connect()
        var draft = Self.draft("Only here")
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: draft.id, data: Data([1, 2]), filename: "notes.txt", mimeType: "text/plain"
        )]
        await server.setFailing(true)
        await #expect(throws: DraftsServer.offline) { _ = try await backend.save(draft: draft) }
        await server.setFailing(false)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: [draft.id], from: Self.drafts, to: Self.trash, sourceID: sourceID
        ))
        stores.refuseWrites { !refusesOnlyFiles || $0.path.contains("/attachments/") }
        let error = await #expect(throws: MailBackendError.self) { _ = try await undo.restore() }
        #expect(error?.errorDescription?.contains(draft.id) == false)
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        stores.refuseWrites(nil)
        _ = try await undo.restore()
        #expect(try await backend.draft(for: draft.id) == draft)
        #expect(try await backend.localDraftAttachments(for: draft).map(\.data) == [Data([1, 2])])
        await backend.disconnect()
    }

    @Test("a server without UIDPLUS never costs the user the text", arguments: DraftStorage.allCases)
    func serverWithoutUIDPLUS(storage: DraftStorage) async throws {
        let (backend, server, store) = try await mixedSelection(storage, supportsUIDPLUS: false)
        // The server stored the message but did not say where, so the text stays here too.
        await #expect(throws: IMAPClientError.self) { _ = try await backend.save(draft: Self.draft("Only here")) }
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new")?.subject == "Only here")
        #expect(await backend.keepsLocalCopy(of: Self.draft("Only here")))
        // Without the new UID there is nothing to undo the move by.
        let undo = try await backend.moveWithUndo(
            messageIDs: ["Drafts:12"], from: Self.drafts, to: Self.trash, sourceID: sourceID
        )
        #expect(undo == nil)
        #expect(await store.draft(accountID: account.id, draftID: "9C1F-new")?.subject == "Only here")
        #expect(try await backend.send(draft: Self.draft("Only here")).warnings.isEmpty)
        #expect(await store.localDrafts(accountID: account.id).isEmpty)
        #expect(await server.sentCount == 1)
        await backend.disconnect()
    }

    // MARK: Files on disk

    @Test("drafts stored by earlier versions open, and earlier versions can read new files")
    func stagedFileFormat() async throws {
        let old = Self.draft("Before the update", remoteID: "Drafts:5")
        try Self.write(JSONEncoder().encode(old), draftID: old.id, accountID: account.id, in: stores.directory)
        let damaged = try JSONSerialization.data(withJSONObject: {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.draft("Damaged", id: "damaged")))
                as? [String: Any]
            object?["brevServerState"] = "unreadable"
            return try #require(object)
        }())
        try Self.write(damaged, draftID: "damaged", accountID: account.id, in: stores.directory)

        let store: any IMAPDraftStagingStore = stores.open(.disk)
        #expect(await store.draft(accountID: account.id, draftID: old.id) == old)
        #expect(await store.serverState(accountID: account.id, draftID: old.id) == IMAPDraftServerState())
        #expect(await store.draft(accountID: account.id, draftID: "damaged")?.subject == "Damaged")
        #expect(await store.localDrafts(accountID: account.id).count == 2)

        var edited = old
        edited.subject = "After the update"
        #expect(await store.stageBeforeUpload(edited, accountID: account.id, uidValidity: 100))
        let file = Self.draftFile(old.id, accountID: account.id, in: stores.directory)
        #expect(try JSONDecoder().decode(Draft.self, from: Data(contentsOf: file)) == edited)
        let reopened = stores.open(.disk)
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

    @Test("compose may close only when exactly this draft is stored here and listed", arguments: DraftStorage.allCases)
    func keepsLocalCopyIsExact(storage: DraftStorage) async throws {
        let server = DraftsServer([Message(uid: 12, subject: "Server draft")], nextUID: 13)
        let store = stores.open(storage)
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
        #expect(await makeBackend(server, store: stores.open(storage)).keepsLocalCopy(of: edit) == false)
    }

    @Test("unsynced changes count each local draft and queued change once", arguments: DraftStorage.allCases)
    func unsyncedChangesAreCountedOnce(storage: DraftStorage) async throws {
        let suite = "IMAPDraftIdentity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ScheduledSendStore.purge(accountID: account.id)
        }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let (backend, server, _) = try await mixedSelection(storage, queue: queue)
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
