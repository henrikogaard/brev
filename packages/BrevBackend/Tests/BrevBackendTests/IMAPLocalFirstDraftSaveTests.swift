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

@Suite("IMAP drafts are kept locally before upload")
struct IMAPLocalFirstDraftSaveTests {
    private static let account = BrevAccount(
        id: "imap-smtp:local-first@example.org", displayName: "Person", emailAddress: "local-first@example.org"
    )
    private static let configuration = IMAPAccountConfiguration(
        accountID: account.id, emailAddress: account.emailAddress, displayName: account.displayName,
        incoming: MailServerSettings(
            kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
        ),
        outgoing: MailServerSettings(
            kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
        ),
        credentialID: account.id
    )
    private static let credential = MailAccountCredential(
        incomingUsername: account.emailAddress, outgoingUsername: account.emailAddress,
        secret: "secret", authentication: .password
    )
    private static let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
    private static let trash = Folder(id: "Trash", name: "Trash", role: .trash)
    private static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
    private static let offline = IMAPClientError.transport("Connection reset during APPEND.")

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("IMAPLocalFirst-\(UUID().uuidString)")
    }

    private static func newDraft(_ body: String = "<p>Quarterly numbers <b>attached</b></p>") -> Draft {
        Draft(id: "9C1F-new", to: [.init(email: "bob@example.org")], subject: "Budget", htmlBody: body)
    }

    /// A Drafts mailbox whose APPEND can be made to fail, as a lost connection would.
    private actor Server {
        private(set) var uids: [Int]
        private var nextUID: Int
        private(set) var isFailing = false
        var beforeAppend: (@Sendable () async -> Void)?

        init(uids: [Int] = [], nextUID: Int = 78) {
            self.uids = uids
            self.nextUID = nextUID
        }

        func setFailing(_ value: Bool) { isFailing = value }
        func setBeforeAppend(_ hook: @escaping @Sendable () async -> Void) { beforeAppend = hook }

        func append() async throws -> Int {
            await beforeAppend?()
            if isFailing { throw IMAPLocalFirstDraftSaveTests.offline }
            defer { nextUID += 1 }
            uids.append(nextUID)
            return nextUID
        }

        func delete(_ removed: [Int]) { uids.removeAll { removed.contains($0) } }

        func page() throws -> IMAPMessageListingPage {
            if isFailing { throw IMAPLocalFirstDraftSaveTests.offline }
            return IMAPMessageListingPage(messages: uids.map {
                IMAPMessageListing(
                    uid: $0, messageID: "<\($0)@example.org>", subject: "Server draft",
                    from: .init(email: "local-first@example.org"), to: [], cc: [], bcc: [],
                    date: Date(timeIntervalSince1970: Double($0)), isRead: true, isFlagged: false, isAnswered: false
                )
            })
        }
    }

    private static func makeBackend(
        _ server: Server, store: any IMAPDraftStagingStore, queue: (any OfflineMutationQueue)? = nil,
        sendMessage: IMAPSMTPBackend.MessageSendOperation? = nil
    ) -> IMAPSMTPBackend {
        IMAPSMTPBackend(
            account: account, configuration: configuration, credential: credential,
            listFolders: { _, _ in [
                IMAPFolderListing(path: "Drafts", displayName: "Drafts", delimiter: "/", flags: [], role: .drafts),
                IMAPFolderListing(path: "Trash", displayName: "Trash", delimiter: "/", flags: [], role: .trash),
            ] },
            listMessages: { _, _, _, _, _ in try await server.page() },
            permanentlyDeleteMessages: { _, _, _, uids in await server.delete(uids) },
            sendMessage: sendMessage,
            appendDraftMessage: { _, _, _, _, _ in try await server.append() },
            draftStagingStore: store,
            offlineMutationQueue: queue
        )
    }

    private static func listedDrafts(_ backend: IMAPSMTPBackend) async throws -> [MessageHeader] {
        try await backend.messages(in: drafts, sourceID: sourceID, pageToken: nil).headers
    }

    @Test("a new draft whose upload fails is listed in Drafts with its full text after a relaunch")
    func failedFirstUploadSurvivesRelaunch() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server(uids: [12])
        await server.setFailing(true)
        let first = Self.makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await first.connect()
        let draft = Self.newDraft()
        await #expect(throws: Self.offline) { _ = try await first.save(draft: draft, sourceID: Self.sourceID) }
        await first.disconnect()
        await server.setFailing(false)

        let relaunched = Self.makeBackend(server, store: FileIMAPDraftStagingStore(rootDirectory: directory))
        try await relaunched.connect()
        let headers = try await Self.listedDrafts(relaunched)
        #expect(headers.map(\.subject) == ["Budget", "Server draft"])
        let header = try #require(headers.first)
        #expect(header.folderID == "Drafts")
        #expect(header.to == draft.to)
        #expect(header.snippet == "Quarterly numbers attached")
        #expect(try await relaunched.draft(for: header.id, sourceID: Self.sourceID) == draft)
        #expect(try await relaunched.body(for: header.id, sourceID: Self.sourceID).html == draft.htmlBody)

        // The next save uploads one copy and leaves no local duplicate behind.
        let saved = try await relaunched.save(draft: draft, sourceID: Self.sourceID)
        #expect(saved.remoteID == "Drafts:78")
        #expect(try await Self.listedDrafts(relaunched).map(\.id) == ["Drafts:12", "Drafts:78"])
        await relaunched.disconnect()
    }

    @Test("a disconnected save keeps the text and still reports the failure")
    func disconnectedSaveKeepsText() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let backend = Self.makeBackend(Server(), store: store)
        let draft = Self.newDraft()
        await #expect(throws: MailBackendError.self) { _ = try await backend.save(draft: draft) }
        #expect(await store.draft(accountID: Self.account.id, draftID: draft.id) == draft)
        #expect(try await backend.draft(for: draft.id) == draft)
        try await backend.connect()
        #expect(try await Self.listedDrafts(backend).map(\.subject) == ["Budget"])
        await backend.disconnect()

        // Signing out drains and clears local stores. A late save must not refill them.
        await store.clear(accountID: Self.account.id)
        await #expect(throws: MailBackendError.self) { _ = try await backend.save(draft: draft) }
        #expect(await store.draft(accountID: Self.account.id, draftID: draft.id) == nil)
    }

    @Test("edits to an uploaded draft survive a failed upload and replace that revision once")
    func failedReplacementKeepsEdits() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let server = Server(uids: [77])
        // 0.3.0 stored a placeholder without a body for every listed draft.
        await store.setDraft(
            Draft(id: "remote-77-Drafts", remoteID: "Drafts:77", subject: "Budget"), accountID: Self.account.id
        )
        let backend = Self.makeBackend(server, store: store)
        try await backend.connect()
        var edited = Self.newDraft("<p>First edit</p>")
        edited.remoteID = "Drafts:77"
        await server.setFailing(true)
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: edited) }
        edited.htmlBody = "<p>Second edit</p>"
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: edited) }
        #expect(try await backend.draft(for: "Drafts:77") == edited)
        #expect(await server.uids == [77])

        await server.setFailing(false)
        let saved = try await backend.save(draft: edited)
        #expect(saved.remoteID == "Drafts:78")
        #expect(await server.uids == [78])
        #expect(try await backend.draft(for: "Drafts:78")?.htmlBody == "<p>Second edit</p>")
        #expect(try await Self.listedDrafts(backend).map(\.id) == ["Drafts:78"])
        await backend.disconnect()
    }

    @Test("a failed upload cannot replace another editor's newer revision")
    func failedUploadKeepsNewerRevision() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let server = Server(uids: [78])
        await server.setFailing(true)
        let newer = Draft(id: "9C1F-new", remoteID: "Drafts:78", subject: "Newer", htmlBody: "<p>Newer</p>")
        await store.setDraft(newer, accountID: Self.account.id)
        let backend = Self.makeBackend(server, store: store)
        try await backend.connect()
        var stale = Self.newDraft()
        stale.remoteID = "Drafts:77"
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: stale) }
        #expect(try await backend.draft(for: "Drafts:78") == newer)
        #expect(try await backend.draft(for: newer.id) == newer)
        await backend.disconnect()
    }

    @Test("an edit staged during the upload is not replaced by the older upload")
    func editDuringUploadIsKept() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let server = Server(uids: [77])
        let backend = Self.makeBackend(server, store: store)
        try await backend.connect()
        var draft = Self.newDraft()
        draft.remoteID = "Drafts:77"
        let newer = Draft(id: draft.id, remoteID: "Drafts:77", subject: "Budget", htmlBody: "<p>Typed later</p>")
        await server.setBeforeAppend { await store.setDraft(newer, accountID: Self.account.id) }
        let saved = try await backend.save(draft: draft)
        #expect(saved.remoteID == "Drafts:78")
        #expect(try await backend.draft(for: newer.id) == newer)
        // The newer edit still replaces UID 77, so this upload must leave it in place.
        #expect(await server.uids == [77, 78])
        await backend.disconnect()
    }

    @Test("queued and scheduled sends stay in Outbox instead of appearing as drafts")
    func pendingSendsAreNotListedAsDrafts() async throws {
        let suite = "IMAPLocalFirst.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ScheduledSendStore.purge(accountID: Self.account.id)
        }
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let backend = Self.makeBackend(Server(), store: InMemoryIMAPDraftStagingStore(), queue: queue) { _, _, _ in
            throw SMTPClientError.transport("offline")
        }
        try await backend.connect()
        let result = try await backend.send(draft: Draft(id: "queued", to: [.init(email: "bob@example.org")], subject: "Queued"))
        #expect(result.warnings == [.queuedForRetry])
        _ = try await backend.send(draft: Draft(
            id: "scheduled", to: [.init(email: "bob@example.org")], subject: "Scheduled",
            scheduledFor: Date().addingTimeInterval(3600)
        ))
        #expect(try await Self.listedDrafts(backend).isEmpty)
        // Once the send leaves the queue unsent, its text must be reachable again.
        try await queue.removeAll()
        #expect(try await Self.listedDrafts(backend).map(\.subject) == ["Queued"])
        await backend.disconnect()
    }

    @Test("a draft that exists only on this device can be deleted and restored from the list")
    func deleteLocalOnlyDraft() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let server = Server()
        await server.setFailing(true)
        let backend = Self.makeBackend(server, store: store)
        try await backend.connect()
        let file = try await backend.uploadAttachment(
            draftID: "9C1F-new", data: Data([1, 2]), filename: "notes.txt", mimeType: "text/plain"
        )
        var draft = Self.newDraft()
        draft.attachmentIDs = [file]
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: draft) }
        // Listing fails while offline, but the local copy must stay reachable.
        let header = try #require(try await Self.listedDrafts(backend).first)
        #expect(header.hasAttachments)

        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: [header.id], from: Self.drafts, to: Self.trash, sourceID: Self.sourceID
        ))
        #expect(try await backend.draft(for: header.id) == nil)
        _ = try await undo.restore()
        #expect(try await backend.draft(for: header.id) == draft)
        #expect(try await backend.localDraftAttachments(for: draft).map(\.data) == [Data([1, 2])])

        try await backend.delete(messageIDs: [header.id], sourceID: Self.sourceID)
        #expect(try await backend.draft(for: header.id) == nil)
        #expect(await store.attachment(accountID: Self.account.id, attachmentID: file) == nil)
        await backend.disconnect()
    }

    @Test("discarding or sending after a failed upload removes the local copy")
    func finishedDraftLeavesNoLocalCopy() async throws {
        let store = InMemoryIMAPDraftStagingStore()
        let server = Server()
        let backend = Self.makeBackend(server, store: store) { _, _, _ in SendResult(sentMessageID: "accepted") }
        try await backend.connect()
        let draft = Self.newDraft()
        await server.setFailing(true)
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: draft) }
        let composer: any MailBackend = backend
        try await composer.discard(draftID: draft.id, confirmedRemoteID: nil, sourceID: Self.sourceID)
        await server.setFailing(false)
        #expect(try await Self.listedDrafts(backend).isEmpty)

        await server.setFailing(true)
        await #expect(throws: Self.offline) { _ = try await backend.save(draft: draft) }
        #expect(try await backend.send(draft: draft).warnings.isEmpty)
        await server.setFailing(false)
        #expect(try await Self.listedDrafts(backend).isEmpty)
        await backend.disconnect()
    }
}
