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
import SQLite3
import Testing

@Suite("Gmail API draft backend")
struct GmailAPIDraftBackendTests {
    @Test("failed schedule initialization does not publish a connected backend or live delivery owner")
    func failedScheduleInitializationStaysDisconnected() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let account = BrevAccount(id: UUID().uuidString, displayName: "Test", emailAddress: "primary@example.com")
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "DROP TABLE gmail_scheduled_sends;", nil, nil, nil) == SQLITE_OK)
        let backend = GmailAPIBackend(account: account, transport: DraftBackendTransport(), store: store)
        await #expect(throws: GmailAccountStoreError.self) { try await backend.connect() }
        #expect(backend.capabilities.isEmpty)
        #expect(GmailScheduledSessionRegistry.shared.activeIDs(accountID: account.id).isEmpty)
        await backend.disconnect()
    }

    @Test("a second live backend does not recover another active delivery as interrupted")
    func liveDeliveryOwnerIsPreserved() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        await transport.pauseNextSend()
        defer { Task { await transport.releaseSend() } }
        let first = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await first.connect()
        _ = try await first.send(draft: Draft(
            id: "owned",
            to: [.init(email: "to@example.org")],
            subject: "One owner",
            scheduledFor: .distantPast
        ))
        let delivery = Task { await first.deliverDueScheduledSends() }
        await transport.waitForSendStart()
        let second = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await second.connect()
        // Warm-cache connect returns after the cached hydrate; scheduled-send
        // recovery completes on the background pass.
        await second.initialSyncSettled()
        #expect(second.pendingScheduledSends().first?.state == .delivering)
        await transport.releaseSend()
        await delivery.value
        await second.deliverDueScheduledSends()
        #expect(second.pendingScheduledSends().isEmpty)
        #expect(await transport.rawSendCount() == 1)
        await first.disconnect()
        await second.disconnect()
    }

    @Test("confirmed delivery with failed local cleanup is held for review without resend")
    func scheduledCleanupFailureDoesNotResend() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        _ = try await backend.send(draft: Draft(id: "cleanup", to: [.init(email: "to@example.org")], subject: "Already sent",
                                                scheduledFor: Date().addingTimeInterval(3600)))
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(
            database,
            "CREATE TRIGGER fail_schedule_cleanup BEFORE DELETE ON gmail_scheduled_sends BEGIN SELECT RAISE(ABORT, 'test cleanup failure'); END;",
            nil,
            nil,
            nil
        ) == SQLITE_OK)
        try await backend.rescheduleSend(id: "cleanup", for: .distantPast)
        await backend.deliverDueScheduledSends()
        await backend.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 1)
        #expect(backend.pendingScheduledSends().first?.state == .needsReview)
        await backend.disconnect()
    }

    @Test("rate-limited schedules keep their content and backoff across restart")
    func scheduledBackoffSurvivesRestart() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        await transport.setSendError(.retryable(statusCode: 429, retryAfter: 600))
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await backend.connect()
        _ = try await backend.send(draft: Draft(
            id: "limited",
            to: [.init(email: "to@example.org")],
            subject: "Wait",
            scheduledFor: .distantPast
        ))
        await backend.deliverDueScheduledSends()
        let entry = try #require(backend.pendingScheduledSends().first)
        #expect(entry.state == .waiting)
        #expect(try #require(entry.nextAttemptAt) > Date().addingTimeInterval(500))
        await backend.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 1)
        await backend.disconnect()
        let restored = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await restored.connect()
        await restored.initialSyncSettled()
        await restored.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 1)
        #expect(restored.pendingScheduledSends().first?.nextAttemptAt == entry.nextAttemptAt)
        let retained = try #require(try await restored.cancelScheduledSend(id: "limited"))
        #expect(retained.subject == "Wait")
        #expect(retained.scheduledFor == nil)
        #expect(restored.pendingScheduledSends().isEmpty)
        await restored.disconnect()
    }

    @Test(
        "unsupported signing and encryption are never queued or sent as plaintext",
        arguments: [OutboundMessageSecurityMode.sign, .encrypt, .signAndEncrypt]
    )
    func protectedMailRequiresCrypto(_ mode: OutboundMessageSecurityMode) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await backend.connect()
        #expect(!backend.extendedCapabilities.contains(.outboundSMIME))
        let draft = Draft(id: "protected", to: [.init(email: "to@example.org")], subject: "Protected",
                          scheduledFor: Date().addingTimeInterval(3600), securityMode: mode)
        await #expect(throws: OutboundCryptoEngineUnavailableError.self) { _ = try await backend.send(draft: draft) }
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }

    @Test("ambiguous scheduled delivery remains held across repeat passes and restart")
    func ambiguousScheduleRequiresReview() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        await transport.setSendError(.ambiguousSendOutcome)
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        _ = try await backend.send(draft: Draft(id: "uncertain", to: [.init(email: "to@example.org")], subject: "Review",
                                                scheduledFor: .distantPast))
        let firstAttemptDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            await backend.deliverDueScheduledSends()
            if backend.pendingScheduledSends().first?.state == .needsReview { break }
            await Task.yield()
        } while ContinuousClock.now < firstAttemptDeadline
        await backend.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 1)
        #expect(backend.pendingScheduledSends().first?.state == .needsReview)
        await backend.disconnect()
        let restored = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await restored.connect()
        await restored.initialSyncSettled()
        await restored.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 1)
        #expect(restored.pendingScheduledSends().first?.state == .needsReview)
        await #expect(throws: GmailScheduledSendError.self) {
            try await restored.rescheduleSend(id: "uncertain", for: .distantPast)
        }
        #expect(restored.pendingScheduledSends().first?.state == .needsReview)
        await transport.setSendError(nil)
        try await restored.retryReviewedScheduledSend(id: "uncertain", for: .distantPast)
        // A request may join the startup poller's already-running pass, whose
        // due-message snapshot predates the reviewed retry. Drive subsequent
        // passes within a bound; the delivery contract is coalesced, not a
        // guarantee that each request starts a fresh pass.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            await restored.deliverDueScheduledSends()
            if restored.pendingScheduledSends().isEmpty { break }
            await Task.yield()
        } while ContinuousClock.now < deadline
        #expect(await transport.rawSendCount() == 2)
        #expect(restored.pendingScheduledSends().isEmpty)
        await restored.disconnect()
    }

    @Test("delivery uses submitted content and preserves later unscheduled edits", arguments: [false, true])
    func scheduledContentIsFrozen(subjectOnly: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let draft = try await backend.save(draft: Draft(id: "frozen-local", to: [.init(email: "to@example.org")],
                                                        subject: "Café", htmlBody: "<p>Submitted snapshot</p>",
                                                        scheduledFor: Date().addingTimeInterval(3600)))
        _ = try await backend.send(draft: draft)
        var edited = draft
        if subjectOnly {
            edited.subject = "Cafe\u{301}"
        } else {
            edited.htmlBody = "<p>Later unscheduled edits</p>"
        }
        edited.scheduledFor = nil
        _ = try await backend.save(draft: edited)
        try await backend.rescheduleSend(id: draft.id, for: .distantPast)
        await backend.deliverDueScheduledSends()
        let sent = try #require(await transport.sentRawMIME())
        #expect(sent.contains("Submitted snapshot"))
        #expect(!sent.contains("Later unscheduled edits"))
        let recovered = try #require(try await store.draft(accountID: Self.account.id, draftID: draft.id))
        #expect(recovered.htmlBody == edited.htmlBody)
        #expect(recovered.subject.utf8.elementsEqual(edited.subject.utf8))
        #expect(await transport.deletedDraftIDs().isEmpty)
        await backend.disconnect()
    }

    @Test("saving a draft with a chosen date does not submit scheduling intent")
    func autosaveDoesNotSchedule() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let backend = try GmailAPIBackend(account: Self.account, transport: DraftBackendTransport(),
                                          store: SQLiteGmailAccountStore(databaseURL: url))
        try await backend.connect()
        _ = try await backend.save(draft: Draft(
            id: "not-submitted",
            subject: "Still composing",
            scheduledFor: Date().addingTimeInterval(3600)
        ))
        let service = try #require(backend.extensionService(ScheduledSendManaging.self))
        #expect(service.pendingScheduledSends().isEmpty)
        await backend.disconnect()
    }

    @Test("due scheduled mail is sent once and removed from the durable queue")
    func deliversDueScheduleOnce() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let draft = Draft(id: "due-local", to: [.init(email: "to@example.org")], subject: "Due now",
                          htmlBody: "<p>Submitted content</p>", scheduledFor: .distantPast)
        _ = try await backend.send(draft: draft)
        await backend.deliverDueScheduledSends()
        await backend.deliverDueScheduledSends()
        #expect(await transport.sentRawMIME()?.contains("Submitted content") == true)
        #expect(await transport.rawSendCount() == 1)
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(try await store.scheduledDraft(accountID: Self.account.id, draftID: draft.id) == nil)
        await backend.disconnect()
    }

    // Gmail's `messages.send` takes recipients from the raw headers and strips
    // Bcc on delivery, so a raw send without a Bcc header drops those recipients.
    @Test("raw sends without a remote draft keep Bcc recipients")
    func rawSendKeepsBccRecipients() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport)
        try await backend.connect()
        let draft = Draft(id: "bcc-direct", to: [.init(email: "to@example.org")],
                          bcc: [.init(email: "hidden@example.org")], subject: "Bcc", htmlBody: "<p>Hi</p>")

        _ = try await backend.send(draft: draft)

        let raw = try #require(await transport.sentRawMIME())
        #expect(raw.contains("Bcc:"))
        #expect(raw.contains("hidden@example.org"))
    }

    @Test("scheduled sends keep Bcc recipients")
    func scheduledSendKeepsBccRecipients() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let draft = Draft(id: "bcc-scheduled", to: [.init(email: "to@example.org")],
                          bcc: [.init(email: "hidden@example.org")], subject: "Bcc later",
                          htmlBody: "<p>Hi</p>", scheduledFor: .distantPast)

        _ = try await backend.send(draft: draft)
        await backend.deliverDueScheduledSends()

        let raw = try #require(await transport.sentRawMIME())
        #expect(raw.contains("Bcc:"))
        #expect(raw.contains("hidden@example.org"))
        await backend.disconnect()
    }

    @Test("explicit scheduling persists without submitting mail and survives restart")
    func schedulesWithoutSending() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let due = Date().addingTimeInterval(3600)
        let draft = Draft(id: "scheduled-local", to: [.init(email: "to@example.org")], subject: "Later",
                          htmlBody: "<p>Frozen content</p>", scheduledFor: due)
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            try await backend.connect()
            let result = try await backend.send(draft: draft)
            #expect(result.sentMessageID == nil)
            #expect(result.scheduledFor == due)
            let service = try #require(backend.extensionService(ScheduledSendManaging.self))
            #expect(service.pendingScheduledSends().map(\.draftID) == [draft.id])
            #expect(await transport.sentRawMIME() == nil)
            #expect(await transport.sentDraftID() == nil)
            await backend.disconnect()
        }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let restored = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await restored.connect()
        await restored.initialSyncSettled()
        let service = try #require(restored.extensionService(ScheduledSendManaging.self))
        #expect(service.pendingScheduledSends().map(\.draftID) == [draft.id])
        #expect(await transport.sentRawMIME() == nil)
        await restored.disconnect()
    }

    @Test("disconnect prevents a late connect response from reactivating compose writes")
    func lateConnectCannotReactivateDrafts() async throws {
        let transport = DraftBackendTransport()
        await transport.pauseNextProfile()
        let backend = Self.backend(transport: transport)
        let connection = Task { try await backend.connect() }
        await transport.waitForProfileStart()
        await backend.disconnect()
        await transport.releaseProfile()
        await #expect(throws: MailBackendError.self) { try await connection.value }
        await #expect(throws: MailBackendError.self) {
            _ = try await backend.uploadAttachment(draftID: "retired", data: Data([1]), filename: "note", mimeType: "text/plain")
        }
        #expect(backend.capabilities.isEmpty)
    }

    @Test("a pending save rejects overlapping save, send and discard for the same draft")
    func draftMutationsAreSingleFlight() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport)
        try await backend.connect()
        await transport.pauseNextSave()
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "One operation")
        let first = Task { try await backend.save(draft: draft) }
        await transport.waitForSaveStart()
        await #expect(throws: GmailDraftOperationError.busy) { _ = try await backend.save(draft: draft) }
        await #expect(throws: GmailDraftOperationError.busy) { _ = try await backend.send(draft: draft) }
        await #expect(throws: GmailDraftOperationError.busy) { try await backend.discard(draftID: draft.id) }
        await transport.releaseSave()
        _ = try await first.value
        #expect(await transport.sentRawMIME() == nil)
        #expect(await transport.deletedDraftIDs().isEmpty)
        _ = try await backend.save(draft: draft)
        await backend.disconnect()
    }

    @Test("an old save acknowledgement cannot recreate staging after removing and re-adding the account")
    func retiredSaveCannotRecreateStaging() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-compose-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let old = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await old.connect()
        await transport.pauseNextSave()
        let save = Task { try await old.save(draft: Draft(id: "old-local", subject: "Old session")) }
        await transport.waitForSaveStart()
        await old.disconnect()
        do {
            try await store.removeAccount(accountID: Self.account.id)
            let replacement = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            try await replacement.connect()
            await transport.releaseSave()
            let result = try await save.value
            #expect(result.remoteID == "remote-draft-1")
            #expect(try await store.draft(accountID: Self.account.id, draftID: "old-local") == nil)
            await replacement.disconnect()
        } catch {
            await transport.releaseSave()
            _ = await save.result
            throw error
        }
    }

    @Test("failed remote discard preserves local draft recovery", arguments: [403, 500])
    func failedDiscardKeepsStaging(_ status: Int) async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let draft = Draft(id: "local", remoteID: "remote", subject: "Keep until confirmed")
        await staging.setDraft(draft, accountID: Self.account.id)
        let backend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        await transport.setDeleteError(.httpFailure(statusCode: status))
        await #expect(throws: GmailAPIError.httpFailure(statusCode: status)) { try await backend.discard(draftID: "local") }
        #expect(await staging.draft(accountID: Self.account.id, draftID: "local") == draft)
    }

    @Test("discard can finish local cleanup when the remote draft is already gone")
    func discardMissingRemoteDraft() async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let draft = Draft(id: "local", remoteID: "remote", subject: "Discarded")
        await staging.setDraft(draft, accountID: Self.account.id)
        let backend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        await transport.setDeleteError(.httpFailure(statusCode: 404))
        try await backend.discard(draftID: "local")
        #expect(await staging.draft(accountID: Self.account.id, draftID: "local") == nil)
    }

    @Test("composer discard skips an unsaved UUID and uses a confirmed ID missing from staging")
    func composerDiscardIdentity() async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let backend: any MailBackend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        try await backend.discard(draftID: UUID().uuidString, confirmedRemoteID: nil, sourceID: source)
        #expect(await transport.deletedDraftIDs().isEmpty)
        // A composer that opened a server draft and never saved it.
        try await backend.discard(draftID: UUID().uuidString, confirmedRemoteID: "opened", sourceID: source)
        #expect(await transport.deletedDraftIDs() == ["opened"])
        await staging.setDraft(Draft(id: "local"), accountID: backend.account.id)
        try await backend.discard(draftID: "local", confirmedRemoteID: "confirmed", sourceID: source)
        #expect(await transport.deletedDraftIDs() == ["opened", "confirmed"])
        #expect(await staging.draft(accountID: backend.account.id, draftID: "local") == nil)
    }

    @Test("discard cannot delete a newer or reassigned Gmail draft", arguments: [false, true])
    func staleDiscard(reassigned: Bool) async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let backend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        let id = reassigned ? "other" : "local"
        let remote = reassigned ? "confirmed" : "replacement"
        let part = try await backend.uploadAttachment(
            draftID: id, data: Data([7]), filename: "file.bin", mimeType: "application/octet-stream"
        )
        let draft = Draft(id: id, remoteID: remote, attachmentIDs: [part])
        await staging.setDraft(draft, accountID: Self.account.id)
        await #expect(throws: MailBackendError.self) {
            try await backend.discard(draftID: "local", confirmedRemoteID: "confirmed", sourceID: nil)
        }
        await #expect(throws: MailBackendError.self) {
            try await backend.discard(draftID: id, confirmedRemoteID: nil, sourceID: nil)
        }
        #expect(await transport.deletedDraftIDs().isEmpty)
        #expect(try await backend.draft(for: id) == draft)
        #expect(try await backend.localDraftAttachments(for: draft).first?.data == Data([7]))
    }

    @Test("files staged with the local or saved Gmail ID survive composer restart", arguments: [false, true])
    func savedFileRecovery(useRemoteID: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gmail-file-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let remoteID: String
        let bytes = Data([0, 255, 128, 1])
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            try await backend.connect()
            var saved = try await backend.save(draft: Draft(id: "local", subject: "Café", htmlBody: "<p>Café</p>"))
            remoteID = try #require(saved.remoteID)
            let file = try await backend.uploadAttachment(
                draftID: useRemoteID ? remoteID : saved.id, data: bytes,
                filename: "original.bin", mimeType: "application/octet-stream"
            )
            saved.attachmentIDs = [file]
            _ = try await backend.save(draft: saved)
            await backend.disconnect()
        }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        var saved = try #require(try await backend.draft(for: remoteID))
        #expect(try await backend.localDraftAttachments(for: saved).first?.data == bytes)
        saved.htmlBody = "<p>Cafe\u{301}</p>"
        await #expect(throws: MailBackendError.self) { try await backend.localDraftAttachments(for: saved) }
        await backend.disconnect()
    }

    @Test("an attachment from another draft cannot enter a save or send", arguments: [false, true], [false, true])
    func rejectForeignFile(send: Bool, claimAlias: Bool) async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let backend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        let part = try await backend.uploadAttachment(
            draftID: "other", data: Data([1]), filename: "other.txt", mimeType: "text/plain"
        )
        let original = Draft(id: "mine", to: [.init(email: "to@example.org")], subject: "Keep")
        await staging.setDraft(original, accountID: Self.account.id)
        let other = Draft(id: "other-local", remoteID: "other", attachmentIDs: [part])
        await staging.setDraft(other, accountID: Self.account.id)
        var draft = original
        if claimAlias { draft.remoteID = other.remoteID }
        draft.attachmentIDs = [part]
        await #expect(throws: MailBackendError.self) {
            if send {
                _ = try await backend.send(draft: draft)
            } else {
                _ = try await backend.save(draft: draft)
            }
        }
        #expect(await transport.createdRawMIME() == nil)
        #expect(await transport.sentRawMIME() == nil)
        #expect(try await backend.draft(for: original.id) == original)
        #expect(try await backend.draft(for: "other") == other)
    }

    @Test("a missing Gmail acknowledgement keeps the draft and its file", arguments: [false, true])
    func incompleteSendResponse(saved: Bool) async throws {
        let transport = DraftBackendTransport()
        await transport.omitDeliveryID()
        let backend = Self.backend(transport: transport)
        try await backend.connect()
        let file = try await backend.uploadAttachment(
            draftID: "local", data: Data([42]), filename: "note", mimeType: "text/plain"
        )
        let draft = Draft(id: "local", remoteID: saved ? "remote" : nil, to: [.init(email: "to@example.org")],
                          subject: "Retain", attachmentIDs: [file])
        await #expect(throws: GmailAPIError.ambiguousSendOutcome) { try await backend.send(draft: draft) }
        #expect(await transport.deletedDraftIDs().isEmpty)
        #expect(try await backend.draft(for: draft.id) == draft)
        #expect(try await backend.localDraftAttachments(for: draft).first?.data == Data([42]))
    }

    @Test("a staging failure prevents provider submission")
    func stagingFailureStopsSubmission() async throws {
        let transport = DraftBackendTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore(),
                                      draftStaging: FailingDraftStaging(failRemoteAcknowledgement: false))
        try await backend.connect()
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Do not lose")
        await #expect(throws: GmailAccountStoreError.databaseFailure) { _ = try await backend.save(draft: draft) }
        await #expect(throws: GmailAccountStoreError.databaseFailure) { _ = try await backend.send(draft: draft) }
        #expect(await transport.createdRawMIME() == nil)
        #expect(await transport.sentRawMIME() == nil)
        #expect(await transport.sentDraftID() == nil)
    }

    @Test("a local cleanup failure cannot turn confirmed delivery into a failed send")
    func sentMessageSurvivesCleanupFailure() async throws {
        let transport = DraftBackendTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore(),
                                      draftStaging: FailingDraftStaging(failRemoteAcknowledgement: true))
        try await backend.connect()
        let result = try await backend.send(draft: Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Once"))
        #expect(result.sentMessageID == "sent-message-1")
        let health = await backend.syncHealth(for: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id))
        #expect(health.lastErrorDescription != nil)
    }

    @Test("a confirmed remote draft save returns its identity even if local acknowledgement fails")
    func remoteSaveSurvivesLocalAcknowledgementFailure() async throws {
        let transport = DraftBackendTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore(),
                                      draftStaging: FailingDraftStaging(failRemoteAcknowledgement: true))
        try await backend.connect()
        let saved = try await backend.save(draft: Draft(id: "local", subject: "Keep remote identity"))
        #expect(saved.remoteID == "remote-draft-1")
        let health = await backend.syncHealth(for: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id))
        #expect(health.lastErrorDescription != nil)
    }

    @Test("the default SQLite-backed adapter retains compose attachments across restart")
    func defaultStagingSurvivesRestart() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-compose-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        var saved: Draft
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            try await backend.connect()
            let part = try await backend.uploadAttachment(draftID: "local-restart", data: Data([0, 255, 128, 1]),
                                                          filename: "original.bin", mimeType: "application/octet-stream")
            saved = try await backend.save(draft: Draft(id: "local-restart", to: [.init(email: "to@example.org")],
                                                        subject: "Recovery", htmlBody: "<p>First</p>", attachmentIDs: [part]))
            await backend.disconnect()
        }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        saved.htmlBody = "<p>Recovered and edited</p>"
        _ = try await backend.save(draft: saved)
        let MIME = try #require(await transport.createdRawMIME())
        #expect(MIME.contains("AP+AAQ=="))
        #expect(MIME.contains("Recovered and edited"))
        #expect(await transport.updatedDraftID() == saved.remoteID)
        await backend.disconnect()
    }

    @Test("saves drafts with Gmail MIME and staged attachments")
    func savesDraft() async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let backend = Self.backend(
            transport: transport,
            staging: staging,
            grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"]
        )
        try await backend.connect()
        let attachmentID = try await backend.uploadAttachment(
            draftID: "local-1",
            data: Data("attachment".utf8),
            filename: "note.txt",
            mimeType: "text/plain"
        )
        let draft = Draft(
            id: "local-1",
            to: [Correspondent(email: "to@example.com")],
            subject: "Draft subject",
            htmlBody: "<p>Draft body</p>",
            attachmentIDs: [attachmentID]
        )

        let saved = try await backend.save(draft: draft)

        #expect(saved.remoteID == "remote-draft-1")
        let raw = try #require(await transport.createdRawMIME())
        #expect(raw.contains("From: Primary <primary@example.com>"))
        #expect(raw.contains("Subject: Draft subject"))
        #expect(raw.contains("note.txt"))
        #expect(raw.contains("Draft body"))

        var updated = saved
        updated.subject = "Updated subject"
        _ = try await backend.save(draft: updated)
        #expect(await transport.updatedDraftID() == "remote-draft-1")
        try await backend.discard(draftID: "remote-draft-1")
        #expect(await transport.deletedDraftIDs() == ["remote-draft-1"])
    }

    @Test("saving an opted-in existing Gmail draft writes its canonical RFC Message-ID")
    func optedInExistingDraftSaveWritesCanonicalMessageID() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport)
        try await backend.connect()
        let draftID = "canonical-follow-up"
        let expectedMessageID = MIMEMessageBuilder.messageIDHeaderValue(
            draftID: draftID,
            fromEmail: "primary@example.com"
        )
        let followUpRequest = DraftNoReplyFollowUpRequest(expectedMessageID: expectedMessageID)
        let draft = Draft(
            id: draftID,
            remoteID: "existing-remote-draft",
            to: [Correspondent(email: "to@example.com")],
            subject: "No-reply draft",
            htmlBody: "<p>Preserved Gmail content</p>",
            scheduledFor: Date(timeIntervalSince1970: 2_000_000_000),
            followUpRequest: followUpRequest
        )

        let saved = try await backend.save(draft: draft)

        let rawMIME = try #require(await transport.createdRawMIME())
        #expect(await transport.updatedDraftID() == "existing-remote-draft")
        #expect(rawMIME.contains("Message-ID: \(expectedMessageID)"))
        #expect(saved.followUpRequest == followUpRequest)
        #expect(saved.scheduledFor == draft.scheduledFor)
        #expect(saved.htmlBody == draft.htmlBody)
    }

    @Test("preserves the provider-neutral thread ID across draft writes and raw sends")
    func preservesThreadIDAcrossWritesAndSends() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(
            transport: transport,
            grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"]
        )
        try await backend.connect()
        let draft = Draft(
            id: "reply-1",
            threadID: "gmail-thread-42",
            inReplyToMessageID: "original@example.com",
            to: [Correspondent(email: "to@example.com")],
            subject: "Re: Thread",
            htmlBody: "<p>Reply</p>"
        )

        var saved = try await backend.save(draft: draft)
        #expect(await transport.createdThreadID() == "gmail-thread-42")

        saved.htmlBody = "<p>Longer reply</p>"
        _ = try await backend.save(draft: saved)
        #expect(await transport.updatedThreadID() == "gmail-thread-42")

        var unsaved = draft
        unsaved.remoteID = nil
        _ = try await backend.send(draft: unsaved)
        #expect(await transport.sentThreadID() == "gmail-thread-42")
        let raw = try #require(await transport.sentRawMIME())
        #expect(raw.contains("In-Reply-To: <original@example.com>"))
        #expect(raw.contains("References: <original@example.com>"))
    }

    @Test("sending an edited Gmail draft uses final recipients, thread, text and attachments")
    func sendsCurrentDraftMIME() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport)
        try await backend.connect()
        let file = try await backend.uploadAttachment(
            draftID: "edited", data: Data("attachment".utf8), filename: "note.txt", mimeType: "text/plain"
        )
        var draft = try await backend.save(draft: Draft(
            id: "edited", threadID: "gmail-thread-42",
            to: [.init(email: "old@example.org")], subject: "Old subject", htmlBody: "<p>Old body</p>",
            attachmentIDs: [file]
        ))
        draft.to = [.init(email: "current@example.org")]
        draft.bcc = [.init(email: "hidden@example.org")]
        draft.subject = "Final subject"
        draft.htmlBody = "<p>Final body</p>"
        _ = try await backend.send(draft: draft)

        #expect(await transport.sentDraftID() == draft.remoteID)
        #expect(await transport.rawSendCount() == 0)
        #expect(await transport.sentThreadID() == draft.threadID)
        let mime = try #require(await transport.sentRawMIME())
        #expect(mime.contains("current@example.org"))
        #expect(mime.contains("Bcc: hidden@example.org"))
        #expect(!mime.contains("old@example.org"))
        #expect(mime.contains("Subject: Final subject"))
        #expect(mime.contains("Final body"))
        #expect(mime.contains("note.txt"))
        await backend.disconnect()
    }

    @Test("sends through Gmail and preserves staged draft on ambiguous delivery")
    func sendsAndPreservesAmbiguous() async throws {
        let transport = DraftBackendTransport()
        let staging = InMemoryGmailDraftStagingStore()
        let backend = Self.backend(transport: transport, staging: staging)
        try await backend.connect()
        let draft = Draft(
            id: "local-send",
            remoteID: "remote-send",
            to: [Correspondent(email: "to@example.com")],
            subject: "Send subject",
            htmlBody: "<p>Send body</p>"
        )

        let result = try await backend.send(draft: draft)
        #expect(result.sentMessageID == "sent-message-1")
        #expect(await transport.sentDraftID() == "remote-send")

        await transport.setSendDraftError(.ambiguousSendOutcome)
        let uncertain = Draft(id: "local-uncertain", remoteID: "remote-uncertain", to: draft.to, subject: "Uncertain")
        do {
            _ = try await backend.send(draft: uncertain)
            Issue.record("Expected ambiguous delivery")
        } catch let error as GmailAPIError {
            #expect(error.isAmbiguousSend)
            #expect(await staging.draft(accountID: Self.account.id, draftID: uncertain.id) != nil)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Quick Reply offers only confirmed senders from the connected account")
    func quickReplySenders() async throws {
        let transport = DraftBackendTransport(sendAs: [
            GmailSendAs(sendAsEmail: "primary@example.com", isPrimary: true),
            GmailSendAs(sendAsEmail: "team@example.com", verificationStatus: "accepted"),
            GmailSendAs(sendAsEmail: "unknown@example.com"),
            GmailSendAs(sendAsEmail: "pending@example.com", verificationStatus: "pending")
        ])
        let backend = Self.backend(transport: transport, grantedScopes: ["https://mail.google.com/"])
        #expect(backend.extensionService(QuickReplySenders.self) == nil)
        try await backend.connect()
        let senders = try #require(backend.extensionService(QuickReplySenders.self))
        #expect(senders.fallback == nil)
        #expect(senders.aliases.map(\.email) == ["team@example.com"])
        await backend.disconnect()
        #expect(backend.extensionService(QuickReplySenders.self) == nil)
    }

    @Test("maps existing Gmail aliases and per-alias signatures")
    func mapsAliasesAndSignatures() async throws {
        let transport = DraftBackendTransport(sendAs: [
            GmailSendAs(
                sendAsEmail: "primary@example.com",
                displayName: "Primary",
                signature: "<p>Primary</p>",
                isPrimary: true,
                isDefault: true
            ),
            GmailSendAs(
                sendAsEmail: "team@example.com",
                displayName: "Team",
                signature: "<p>Team</p>",
                isPrimary: false,
                isDefault: false
            )
        ])
        let backend = Self.backend(
            transport: transport,
            grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"]
        )
        try await backend.connect()

        let aliases = try await backend.listAliases()
        let signatures = try await backend.listServerSignatures()

        #expect(aliases.map(\.email) == ["primary@example.com", "team@example.com"])
        #expect(aliases.first?.isDefault == true)
        // The settings grant alone does not authorize mail submission.
        #expect(backend.extensionService(QuickReplySenders.self) == nil)
        #expect(signatures.map(\.body) == ["<p>Primary</p>", "<p>Team</p>"])
        #expect(backend.extendedCapabilities.contains(.serverAliases))
        #expect(backend.extendedCapabilities.contains(.serverSignatures))
    }

    @Test("a draft written as an alias reaches Gmail with that address and display name")
    func savesDraftFromChosenAlias() async throws {
        let transport = DraftBackendTransport.withAlias()
        let backend = Self.backend(transport: transport, grantedScopes: DraftBackendTransport.sendAsScope)
        try await backend.connect()

        let saved = try await backend.save(draft: Draft(
            id: "from-alias",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "From the team"
        ))

        #expect(saved.identityID == "team@example.com")
        #expect(try await fromHeader(transport.createdRawMIME()) == "Team Blå <team@example.com>")
        await backend.disconnect()
    }

    @Test("choosing another sender alone updates the draft in Gmail")
    func switchingSenderUpdatesSavedDraft() async throws {
        let transport = DraftBackendTransport.withAlias()
        let backend = Self.backend(transport: transport, grantedScopes: DraftBackendTransport.sendAsScope)
        try await backend.connect()
        var draft = try await backend.save(draft: Draft(
            id: "switched",
            to: [.init(email: "to@example.org")],
            subject: "Same text"
        ))
        #expect(try await fromHeader(transport.createdRawMIME()) == "Primary <primary@example.com>")

        draft.identityID = "team@example.com"
        _ = try await backend.save(draft: draft)

        #expect(await transport.updatedDraftID() == draft.remoteID)
        #expect(try await fromHeader(transport.createdRawMIME()) == "Team Blå <team@example.com>")
        await backend.disconnect()
    }

    @Test("mail is sent from the chosen alias, with and without a draft in Gmail", arguments: [true, false])
    func sendsFromChosenAlias(isSaved: Bool) async throws {
        let transport = DraftBackendTransport.withAlias()
        let backend = Self.backend(transport: transport, grantedScopes: DraftBackendTransport.sendAsScope)
        try await backend.connect()
        var draft = Draft(
            id: "from-alias",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "From the team"
        )
        if isSaved { draft = try await backend.save(draft: draft) }

        _ = try await backend.send(draft: draft)

        #expect(await transport.sentDraftID() == draft.remoteID)
        #expect(await transport.rawSendCount() == (isSaved ? 0 : 1))
        #expect(try await fromHeader(transport.sentRawMIME()) == "Team Blå <team@example.com>")
        await backend.disconnect()
    }

    @Test("without a chosen sender, mail is saved and sent from the primary address")
    func usesPrimaryAddressWithoutChoice() async throws {
        let transport = DraftBackendTransport.withAlias()
        let backend = Self.backend(transport: transport, grantedScopes: DraftBackendTransport.sendAsScope)
        try await backend.connect()

        let saved = try await backend.save(draft: Draft(
            id: "no-choice",
            to: [.init(email: "to@example.org")],
            subject: "Usual sender"
        ))
        #expect(try await fromHeader(transport.createdRawMIME()) == "Primary <primary@example.com>")

        _ = try await backend.send(draft: saved)
        #expect(try await fromHeader(transport.sentRawMIME()) == "Primary <primary@example.com>")
        await backend.disconnect()
    }

    @Test("Send Later keeps the chosen alias")
    func scheduledSendKeepsChosenAlias() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport.withAlias()
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url),
            grantedScopes: DraftBackendTransport.sendAsScope
        )
        try await backend.connect()
        _ = try await backend.send(draft: Draft(
            id: "alias-later",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "Later",
            scheduledFor: .distantPast
        ))
        #expect(await transport.rawSendCount() == 0)

        await backend.deliverDueScheduledSends()

        #expect(await transport.rawSendCount() == 1)
        #expect(try await fromHeader(transport.sentRawMIME()) == "Team Blå <team@example.com>")
        await backend.disconnect()
    }

    @Test("an alias that is gone keeps the text but never sends from the main address", arguments: [false, true])
    func refusesMissingAlias(isScheduled: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-sender-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport.withAlias()
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url),
            grantedScopes: DraftBackendTransport.sendAsScope
        )
        try await backend.connect()
        await transport.removeAliases()
        var draft = try await backend.save(draft: Draft(
            id: "gone-alias",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "From the team"
        ))
        #expect(draft.remoteID != nil)
        draft.scheduledFor = isScheduled ? .distantPast : nil

        await #expect(throws: DraftValidationError.senderUnavailable) { _ = try await backend.send(draft: draft) }

        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await transport.sentRawMIME() == nil)
        draft.subject = "Still being written"
        draft = try await backend.save(draft: draft)
        #expect(await transport.createdRawMIME()?.contains("Still being written") == true)
        // Another sender is all it takes.
        draft.identityID = nil
        _ = try await backend.send(draft: draft)
        await backend.deliverDueScheduledSends()
        #expect(try await fromHeader(transport.sentRawMIME()) == "Primary <primary@example.com>")
        await backend.disconnect()
    }

    @Test("a scheduled message stops when its alias has been removed since")
    func scheduledSendStopsWithoutAlias() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-schedule-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport.withAlias()
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url),
            grantedScopes: DraftBackendTransport.sendAsScope
        )
        try await backend.connect()
        _ = try await backend.send(draft: Draft(
            id: "alias-later",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "Later",
            scheduledFor: .distantPast
        ))
        await transport.removeAliases()

        await backend.deliverDueScheduledSends()

        #expect(await transport.rawSendCount() == 0)
        let stopped = try #require(backend.pendingScheduledSends().first)
        #expect(stopped.state == .needsReview)
        #expect(stopped.lastError == DraftValidationError.senderUnavailable.errorDescription)
        #expect(stopped.nextAttemptAt == nil)
        await backend.disconnect()
    }

    @Test("while Gmail can't say which addresses exist, mail from an alias waits", arguments: [false, true])
    func waitsForAliasList(isScheduled: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-sender-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport.withAlias()
        let backend = try GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url),
            grantedScopes: DraftBackendTransport.sendAsScope
        )
        try await backend.connect()
        let draft = Draft(
            id: "unknown-alias",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "Waiting",
            scheduledFor: isScheduled ? .distantPast : nil
        )
        if isScheduled { _ = try await backend.send(draft: draft) }
        await transport.failSendAs(.transportFailure)

        if isScheduled {
            await backend.deliverDueScheduledSends()
            let waiting = try #require(backend.pendingScheduledSends().first)
            #expect(waiting.state == .waiting)
            #expect(waiting.nextAttemptAt != nil)
        } else {
            await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.send(draft: draft) }
        }

        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }

    @Test("does not advertise send-as capabilities without a granted settings scope")
    func hidesSendAsWithoutScope() async throws {
        let backend = Self.backend(transport: DraftBackendTransport(sendAs: []))
        try await backend.connect()

        #expect(!backend.capabilities.contains(.aliases))
        #expect(!backend.capabilities.contains(.serverSignatures))
        #expect(!backend.extendedCapabilities.contains(.serverAliases))
        #expect(!backend.extendedCapabilities.contains(.sendAs))
    }

    @Test("Workspace policy failure keeps send-as capabilities disabled")
    func hidesSendAsWhenWorkspacePolicyBlocksMetadata() async throws {
        let transport = DraftBackendTransport(
            sendAs: [],
            sendAsError: .domainPolicy
        )
        let backend = Self.backend(
            transport: transport,
            grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"]
        )
        try await backend.connect()

        #expect(!backend.capabilities.contains(.aliases))
        #expect(!backend.capabilities.contains(.serverSignatures))
        #expect(!backend.extendedCapabilities.contains(.serverAliases))
    }

    @Test("does not offer pending verification aliases for send or signatures")
    func hidesPendingVerificationAliases() async throws {
        let transport = DraftBackendTransport(sendAs: [
            GmailSendAs(
                sendAsEmail: "primary@example.com",
                isPrimary: true,
                isDefault: true
            ),
            GmailSendAs(
                sendAsEmail: "pending@example.com",
                signature: "Pending",
                verificationStatus: "pending"
            )
        ])
        let backend = Self.backend(
            transport: transport,
            grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"]
        )
        try await backend.connect()

        #expect(try await backend.listAliases().map(\.email) == ["primary@example.com"])
        #expect(try await backend.listServerSignatures().isEmpty)
        #expect(!backend.extendedCapabilities.contains(.sendAs))
    }

    @Test("staging enforces an explicit aggregate byte bound")
    func stagingBound() async throws {
        let staging = InMemoryGmailDraftStagingStore(maxBytes: 4)
        let attachment = GmailStagedAttachment(
            id: "a1",
            draftID: "d1",
            filename: "a.txt",
            mimeType: "text/plain",
            data: Data(repeating: 1, count: 5)
        )
        await #expect(throws: GmailDraftStagingError.capacityExceeded(limit: 4)) {
            try await staging.setAttachment(attachment, accountID: Self.account.id)
        }
    }

    private static let account = BrevAccount(
        id: "gmail-api:subject",
        displayName: "Primary",
        emailAddress: "primary@example.com",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static func backend(
        transport: DraftBackendTransport,
        staging: InMemoryGmailDraftStagingStore = InMemoryGmailDraftStagingStore(),
        grantedScopes: Set<String> = []
    ) -> GmailAPIBackend {
        GmailAPIBackend(
            account: account,
            transport: transport,
            store: InMemoryGmailAccountStore(),
            grantedScopes: grantedScopes,
            draftStaging: staging
        )
    }
}

/// ADR-0093: Gmail answers local Draft lookups from its staging store.
@Suite("Gmail local Draft lookup")
struct GmailLocalDraftLookupTests {
    @Test("a Drafts-folder message maps to its provider draft across pages")
    func mapsMessageToProviderDraft() async throws {
        let transport = DraftBackendTransport()
        await transport.setDraftPages([
            GmailDraftPage(drafts: [GmailDraft(id: "r1", message: GmailMessage(id: "m1"))], nextPageToken: "1"),
            GmailDraftPage(drafts: [GmailDraft(id: "r2", message: GmailMessage(id: "m2"))])
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let account = BrevAccount(id: UUID().uuidString, displayName: "Test", emailAddress: "primary@example.com")
        let backend = try GmailAPIBackend(
            account: account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        let resolver = try #require(backend.extensionService(DraftIdentityResolving.self))

        #expect(try await resolver.remoteDraftID(forMessageID: "m2", sourceID: nil) == "r2")
        #expect(try await resolver.remoteDraftID(forMessageID: "m9", sourceID: nil) == nil)
        await #expect(throws: (any Error).self) {
            _ = try await resolver.remoteDraftID(
                forMessageID: "m2",
                sourceID: MailSourceID(accountID: "foreign", mailboxID: "mailbox")
            )
        }
    }

    @Test("the draft search stops at its page limit")
    func draftSearchIsBounded() async throws {
        let transport = DraftBackendTransport()
        await transport.setDraftPages(Array(repeating: GmailDraftPage(drafts: [], nextPageToken: "more"), count: 50))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let account = BrevAccount(id: UUID().uuidString, displayName: "Test", emailAddress: "primary@example.com")
        let backend = try GmailAPIBackend(
            account: account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        let resolver = try #require(backend.extensionService(DraftIdentityResolving.self))

        #expect(try await resolver.remoteDraftID(forMessageID: "m1", sourceID: nil) == nil)
        #expect(await transport.draftPageRequests == 10)
    }

    private func makeBackend() throws -> (GmailAPIBackend, InMemoryGmailDraftStagingStore, BrevAccount, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        let account = BrevAccount(id: UUID().uuidString, displayName: "Test", emailAddress: "primary@example.com")
        let staging = InMemoryGmailDraftStagingStore()
        let backend = try GmailAPIBackend(
            account: account,
            transport: DraftBackendTransport(),
            store: SQLiteGmailAccountStore(databaseURL: url),
            draftStaging: staging
        )
        return (backend, staging, account, url)
    }

    @Test("a staged Draft is found by local and provider ID, only in its own source")
    func lookup() async throws {
        let (backend, staging, account, url) = try makeBackend()
        defer { try? FileManager.default.removeItem(at: url) }
        let draft = Draft(id: "local", remoteID: "r1", subject: "Saved")
        await staging.setDraft(draft, accountID: account.id)

        #expect(try await backend.draft(for: "local") == draft)
        #expect(try await backend.draft(for: "r1") == draft)
        #expect(try await backend.draft(for: "other") == nil)
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        #expect(try await backend.draft(for: "r1", sourceID: source) == draft)
        for other in [MailSourceID(accountID: "foreign", mailboxID: source.mailboxID),
                      MailSourceID(accountID: source.accountID, mailboxID: "foreign")] {
            await #expect(throws: MailBackendError.self) {
                _ = try await backend.draft(for: "r1", sourceID: other)
            }
        }
    }

    @Test("owned attachment bytes load in order, and foreign or missing ones throw")
    func attachments() async throws {
        let (backend, staging, account, url) = try makeBackend()
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try #require(backend.extensionService(LocalDraftAttachmentProviding.self))
        func staged(_ id: String, owner: String) -> GmailStagedAttachment {
            GmailStagedAttachment(id: id, draftID: owner, filename: "\(id).txt", mimeType: "text/plain", data: Data(id.utf8))
        }
        try await staging.setAttachment(staged("a", owner: "local"), accountID: account.id)
        try await staging.setAttachment(staged("b", owner: "local"), accountID: account.id)
        try await staging.setAttachment(staged("foreign", owner: "other"), accountID: account.id)

        let draft = Draft(id: "local", attachmentIDs: ["b", "a"])
        await staging.setDraft(draft, accountID: account.id)
        #expect(try await service.localDraftAttachments(for: draft).map(\.id) == ["b", "a"])

        for ids in [["foreign"], ["missing"]] {
            let unowned = Draft(id: "local", attachmentIDs: ids)
            await staging.setDraft(unowned, accountID: account.id)
            await #expect(throws: (any Error).self) { _ = try await service.localDraftAttachments(for: unowned) }
        }
        await #expect(throws: (any Error).self) {
            _ = try await service.localDraftAttachments(for: Draft(id: "not-canonical", attachmentIDs: ["a"]))
        }
    }

    @Test("save(draft:) preserves Bcc header in Gmail createDraft and updateDraft MIME payloads")
    func saveDraftPreservesBccHeaderInMIME() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-gmail-bcc-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let account = BrevAccount(
            id: "gmail-api:sub-bcc",
            displayName: "Primary",
            emailAddress: "primary@example.com",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
            backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
        )
        let transport = DraftBackendTransport()
        let backend = try GmailAPIBackend(
            account: account,
            transport: transport,
            store: SQLiteGmailAccountStore(databaseURL: url)
        )
        try await backend.connect()

        let initial = Draft(
            id: "draft-bcc",
            to: [Correspondent(email: "maya@example.org")],
            cc: [Correspondent(email: "sam@example.org")],
            bcc: [Correspondent(email: "audit@example.org")],
            subject: "With Bcc",
            htmlBody: "<p>Hello</p>"
        )
        let saved = try await backend.save(draft: initial)
        let createdMIME = try #require(await transport.createdRawMIME())
        #expect(createdMIME.contains("Bcc: audit@example.org\r\n"))

        var updated = saved
        updated.bcc.append(Correspondent(email: "archive@example.org"))
        let updatedSaved = try await backend.save(draft: updated)
        let updatedMIME = try #require(await transport.createdRawMIME())
        #expect(updatedMIME.contains("Bcc: audit@example.org, archive@example.org\r\n"))
        #expect(await transport.updatedDraftID() == saved.remoteID)

        let sendResult = try await backend.send(draft: updatedSaved)
        #expect(sendResult.sentMessageID == "sent-message-1")
        #expect(await transport.sentDraftID() == updatedSaved.remoteID)
        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }
}

private actor FailingDraftStaging: GmailDraftStagingStore {
    let failRemoteAcknowledgement: Bool
    init(failRemoteAcknowledgement: Bool) { self.failRemoteAcknowledgement = failRemoteAcknowledgement }
    func stagedDraft(accountID: String, draftID: String) -> GmailStagedDraft? { nil }
    func setStagedDraft(_ record: GmailStagedDraft, accountID: String) throws {
        if !failRemoteAcknowledgement || record.draft.remoteID != nil { throw GmailAccountStoreError.databaseFailure }
    }

    func setStagedDraft(_ record: GmailStagedDraft, files: [GmailStagedAttachment], accountID: String) throws {
        throw GmailAccountStoreError.databaseFailure
    }

    func stagedDrafts(accountID: String) -> [GmailStagedDraft] { [] }
    func unsyncedDraftIDs(accountID: String) -> Set<String> { [] }

    func attachment(accountID: String, attachmentID: String) -> GmailStagedAttachment? { nil }
    func setAttachment(_ attachment: GmailStagedAttachment, accountID: String) throws {
        throw GmailAccountStoreError.databaseFailure
    }

    func removeDraft(accountID: String, draftID: String) throws { throw GmailAccountStoreError.databaseFailure }
    func clear(accountID: String) {}
}

actor DraftBackendTransport: GmailAPITransporting {
    private var sendAs: [GmailSendAs]
    private var sendAsError: GmailAPIError?
    private var createdMIME: String?
    private var sentMIME: String?
    private var rawSendAttempts = 0
    private var sentID = "sent-message-1"

    func omitDeliveryID() { sentID = " " }
    func removeAliases() { sendAs.removeAll { $0.isPrimary != true } }
    func failSendAs(_ error: GmailAPIError?) { sendAsError = error }

    private var updatedID: String?
    private var deletedIDs: [String] = []
    private var sentDraft: String?
    private var createdThread: String?
    private var updatedThread: String?
    private var sentThread: String?
    var sendError: GmailAPIError?
    var sendDraftError: GmailAPIError?
    private var deleteError: GmailAPIError?
    private var pausesSave = false
    private var saveStarted = false
    private var saveRelease: CheckedContinuation<Void, Never>?
    private var saveStartedWaiter: CheckedContinuation<Void, Never>?
    private var pausesProfile = false
    private var profileStarted = false
    private var profileRelease: CheckedContinuation<Void, Never>?
    private var profileStartedWaiter: CheckedContinuation<Void, Never>?
    private var pausesSend = false
    private var sendStarted = false
    private var sendRelease: CheckedContinuation<Void, Never>?
    private var sendStartedWaiter: CheckedContinuation<Void, Never>?

    init(sendAs: [GmailSendAs] = [GmailSendAs(
        sendAsEmail: "primary@example.com",
        displayName: "Primary",
        isPrimary: true,
        isDefault: true
    )], sendAsError: GmailAPIError? = nil) {
        self.sendAs = sendAs
        self.sendAsError = sendAsError
    }

    func profile() async throws -> GmailProfile {
        if pausesProfile {
            profileStarted = true
            profileStartedWaiter?.resume()
            profileStartedWaiter = nil
            await withCheckedContinuation { profileRelease = $0 }
        }
        return GmailProfile(emailAddress: "primary@example.com", historyID: "history-1")
    }

    func listLabels() async throws -> [GmailLabel] {
        [GmailLabel(id: "INBOX", name: "Inbox", type: "system")]
    }

    func listMessages(labelID: String?, query: String?, pageToken: String?, maxResults: Int) async throws -> GmailMessagePage {
        GmailMessagePage()
    }

    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage {
        GmailMessage(id: messageID)
    }

    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        GmailAttachment(id: attachmentID, messageID: messageID)
    }

    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft {
        createdMIME = rawMIME
        createdThread = threadID
        if pausesSave {
            saveStarted = true
            saveStartedWaiter?.resume()
            saveStartedWaiter = nil
            await withCheckedContinuation { saveRelease = $0 }
        }
        return GmailDraft(id: "remote-draft-1")
    }

    private var draftPages: [GmailDraftPage] = []
    private var draftPageIndex = 0
    private(set) var draftPageRequests = 0

    func setDraftPages(_ pages: [GmailDraftPage]) { draftPages = pages }

    func listDrafts(maxResults _: Int, pageToken: String?) async throws -> GmailDraftPage {
        draftPageIndex = pageToken == nil ? 0 : draftPageIndex + 1
        draftPageRequests += 1
        return draftPages[draftPageIndex]
    }

    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft {
        createdMIME = rawMIME
        updatedID = id
        updatedThread = threadID
        return GmailDraft(id: id)
    }

    func getDraft(id: String) async throws -> GmailDraft {
        guard !deletedIDs.contains(id), sentDraft != id else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return GmailDraft(id: id)
    }

    func deleteDraft(id: String) async throws {
        if let deleteError { throw deleteError }
        deletedIDs.append(id)
    }

    func sendDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailMessage {
        sentMIME = rawMIME
        sentThread = threadID
        return try await sendDraft(id: id)
    }

    func sendDraft(id: String) async throws -> GmailMessage {
        if let sendDraftError { throw sendDraftError }
        sentDraft = id
        return GmailMessage(id: sentID)
    }

    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage {
        rawSendAttempts += 1
        if let sendError { throw sendError }
        if pausesSend {
            sendStarted = true
            sendStartedWaiter?.resume()
            sendStartedWaiter = nil
            await withCheckedContinuation { sendRelease = $0 }
        }
        sentMIME = rawMIME
        sentThread = threadID
        return GmailMessage(id: sentID)
    }

    func listSendAs() async throws -> [GmailSendAs] {
        if let sendAsError { throw sendAsError }
        return sendAs
    }

    func setSendError(_ error: GmailAPIError?) { sendError = error }
    func pauseNextSend() { pausesSend = true; sendStarted = false }
    func waitForSendStart() async {
        if sendStarted { return }
        await withCheckedContinuation { sendStartedWaiter = $0 }
    }

    func releaseSend() {
        pausesSend = false
        sendRelease?.resume()
        sendRelease = nil
    }

    func pauseNextProfile() { pausesProfile = true; profileStarted = false }
    func waitForProfileStart() async {
        if profileStarted { return }
        await withCheckedContinuation { profileStartedWaiter = $0 }
    }

    func releaseProfile() {
        pausesProfile = false
        profileRelease?.resume()
        profileRelease = nil
    }

    func pauseNextSave() { pausesSave = true; saveStarted = false }
    func waitForSaveStart() async {
        if saveStarted { return }
        await withCheckedContinuation { saveStartedWaiter = $0 }
    }

    func releaseSave() {
        pausesSave = false
        saveRelease?.resume()
        saveRelease = nil
    }

    func setDeleteError(_ error: GmailAPIError?) { deleteError = error }
    func setSendDraftError(_ error: GmailAPIError?) { sendDraftError = error }

    func createdRawMIME() -> String? { createdMIME }
    func sentRawMIME() -> String? { sentMIME }
    func rawSendCount() -> Int { rawSendAttempts }
    func updatedDraftID() -> String? { updatedID }
    func deletedDraftIDs() -> [String] { deletedIDs }
    func sentDraftID() -> String? { sentDraft }
    func createdThreadID() -> String? { createdThread }
    func updatedThreadID() -> String? { updatedThread }
    func sentThreadID() -> String? { sentThread }
}

private extension DraftBackendTransport {
    static let sendAsScope: Set = ["https://www.googleapis.com/auth/gmail.settings.basic"]

    /// A user with two addresses. The alias comes first, so that taking any address is not enough.
    static func withAlias() -> DraftBackendTransport {
        DraftBackendTransport(sendAs: [
            GmailSendAs(
                sendAsEmail: "team@example.com",
                displayName: "Team Blå",
                isPrimary: false,
                isDefault: false,
                verificationStatus: "accepted"
            ),
            GmailSendAs(
                sendAsEmail: "primary@example.com",
                displayName: "Primary",
                isPrimary: true,
                isDefault: true
            )
        ])
    }
}

/// The sender as a mail app shows it.
private func fromHeader(_ rawMIME: String?) throws -> String {
    let raw = try #require(rawMIME)
    return try RFC2047HeaderDecoder.decode(#require(IMAPDateParser.headerValue(named: "From", in: raw)))
}

// MARK: - S/MIME protected sends

/// Fake engine that wraps the plaintext MIME so tests can tell prepared bytes from the original.
private actor FakeOutboundPreparer: OutboundMessagePreparing {
    private(set) var requests: [OutboundMessageSecurityRequest] = []
    private(set) var inputs: [Data] = []
    private let failure: (any Error & Sendable)?

    init(failure: (any Error & Sendable)? = nil) { self.failure = failure }

    func prepare(mimeData: Data, request: OutboundMessageSecurityRequest) async throws -> Data {
        requests.append(request)
        inputs.append(mimeData)
        if let failure { throw failure }
        return Data("X-Prepared: \(request.mode)\r\n\r\nPREPARED-OUTPUT".utf8)
    }

    func prepareCount() -> Int { requests.count }
    func lastRequest() -> OutboundMessageSecurityRequest? { requests.last }
    func lastInput() -> Data? { inputs.last }
}

private struct PrepareFailure: Error, Sendable {}

@Suite("Gmail API S/MIME sending")
struct GmailAPISMIMESendTests {
    private static let account = BrevAccount(
        id: "gmail-api:subject",
        displayName: "Primary",
        emailAddress: "primary@example.com",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static func backend(
        transport: DraftBackendTransport,
        preparer: (any OutboundMessagePreparing)?,
        store: any GmailAccountStore = InMemoryGmailAccountStore(),
        grantedScopes: Set<String> = []
    ) -> GmailAPIBackend {
        GmailAPIBackend(
            account: account,
            transport: transport,
            store: store,
            grantedScopes: grantedScopes,
            draftStaging: InMemoryGmailDraftStagingStore(),
            outboundMessagePreparer: preparer
        )
    }

    @Test("outbound S/MIME is advertised only when an engine is injected")
    func capabilityTracksEngine() async throws {
        let with = Self.backend(transport: DraftBackendTransport(), preparer: FakeOutboundPreparer())
        let without = Self.backend(transport: DraftBackendTransport(), preparer: nil)
        #expect(with.extendedCapabilities.contains(.outboundSMIME))
        #expect(!without.extendedCapabilities.contains(.outboundSMIME))
    }

    @Test("signed send uses messages.send with the prepared MIME and keeps the thread")
    func signedSendUsesPreparedMIME() async throws {
        let transport = DraftBackendTransport()
        let preparer = FakeOutboundPreparer()
        let backend = Self.backend(transport: transport, preparer: preparer)
        try await backend.connect()
        let draft = Draft(id: "signed", threadID: "thread-1", to: [.init(email: "to@example.org")],
                          bcc: [.init(email: "hidden@example.org")],
                          subject: "Signed", htmlBody: "<p>Body</p>", securityMode: .sign)
        let result = try await backend.send(draft: draft)
        #expect(result.sentMessageID == "sent-message-1")
        let sent = try #require(await transport.sentRawMIME())
        #expect(sent.hasSuffix("PREPARED-OUTPUT"))
        #expect(await transport.sentThreadID() == "thread-1")
        #expect(await transport.sentDraftID() == nil)
        let request = try #require(await preparer.lastRequest())
        #expect(request.mode == .sign)
        #expect(request.senderEmail == "primary@example.com")
        #expect(request.to == ["to@example.org"])
        #expect(request.bcc == ["hidden@example.org"])
        let input = try String(decoding: #require(await preparer.lastInput()), as: UTF8.self)
        #expect(input.contains("Bcc:"))
        #expect(input.contains("Body"))
        #expect(await preparer.prepareCount() == 1)
        await backend.disconnect()
    }

    @Test("protected send with a remote draft never calls drafts.send and deletes the draft")
    func protectedSendWithRemoteDraft() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport, preparer: FakeOutboundPreparer())
        try await backend.connect()
        let draft = Draft(id: "local", remoteID: "remote-1", to: [.init(email: "to@example.org")],
                          subject: "Enc", securityMode: .encrypt)
        _ = try await backend.send(draft: draft)
        #expect(await transport.sentDraftID() == nil)
        #expect(await transport.rawSendCount() == 1)
        #expect(await transport.deletedDraftIDs() == ["remote-1"])
        await backend.disconnect()
    }

    @Test("engine failure sends nothing and keeps the remote draft")
    func engineFailureSendsNothing() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport, preparer: FakeOutboundPreparer(failure: PrepareFailure()))
        try await backend.connect()
        let draft = Draft(id: "local", remoteID: "remote-1", to: [.init(email: "to@example.org")],
                          subject: "Enc", securityMode: .signAndEncrypt)
        await #expect(throws: PrepareFailure.self) { _ = try await backend.send(draft: draft) }
        #expect(await transport.rawSendCount() == 0)
        #expect(await transport.sentDraftID() == nil)
        #expect(await transport.deletedDraftIDs().isEmpty)
        await backend.disconnect()
    }

    @Test("without an engine protected sends still throw the unavailable error")
    func noEngineStillFails() async throws {
        let transport = DraftBackendTransport()
        let backend = Self.backend(transport: transport, preparer: nil)
        try await backend.connect()
        let draft = Draft(id: "x", to: [.init(email: "to@example.org")], subject: "S", securityMode: .sign)
        await #expect(throws: OutboundCryptoEngineUnavailableError.self) { _ = try await backend.send(draft: draft) }
        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }

    @Test("encrypted mail with Bcc recipients is refused before anything is prepared or sent")
    func encryptedBccRefused() async throws {
        let transport = DraftBackendTransport()
        let preparer = FakeOutboundPreparer()
        let backend = Self.backend(transport: transport, preparer: preparer)
        try await backend.connect()
        let draft = Draft(id: "x", to: [.init(email: "to@example.org")], bcc: [.init(email: "b@example.org")],
                          subject: "S", securityMode: .encrypt)
        await #expect(throws: GmailProtectedSendError.encryptedBccUnsupported) { _ = try await backend.send(draft: draft) }
        #expect(await preparer.prepareCount() == 0)
        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }

    @Test("unprotected send is unchanged and never touches the engine")
    func unprotectedSendUnchanged() async throws {
        let transport = DraftBackendTransport()
        let preparer = FakeOutboundPreparer()
        let backend = Self.backend(transport: transport, preparer: preparer)
        try await backend.connect()
        _ = try await backend.send(draft: Draft(id: "a", remoteID: "r", to: [.init(email: "to@example.org")], subject: "S"))
        #expect(await transport.sentDraftID() == "r")
        _ = try await backend.send(draft: Draft(
            id: "b",
            to: [.init(email: "to@example.org")],
            subject: "S",
            htmlBody: "<p>Plain</p>"
        ))
        #expect(try #require(await transport.sentRawMIME()).contains("Plain"))
        #expect(await preparer.prepareCount() == 0)
        await backend.disconnect()
    }

    @Test("scheduled protected mail stores plaintext and is prepared once at delivery")
    func scheduledProtectedPreparedAtDelivery() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-smime-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let preparer = FakeOutboundPreparer()
        let backend = try Self.backend(transport: transport, preparer: preparer,
                                       store: SQLiteGmailAccountStore(databaseURL: url))
        try await backend.connect()
        let draft = Draft(id: "sched", to: [.init(email: "to@example.org")], subject: "Later",
                          htmlBody: "<p>Secret</p>", scheduledFor: .distantPast, securityMode: .sign)
        _ = try await backend.send(draft: draft)
        #expect(await preparer.prepareCount() == 0)
        #expect(await transport.rawSendCount() == 0)
        await backend.deliverDueScheduledSends()
        await backend.deliverDueScheduledSends()
        #expect(await preparer.prepareCount() == 1)
        #expect(await transport.rawSendCount() == 1)
        #expect(try #require(await transport.sentRawMIME()).hasSuffix("PREPARED-OUTPUT"))
        await backend.disconnect()
    }

    @Test("scheduled protected delivery signs as the same Gmail sender as an immediate send")
    func scheduledProtectedSignsAsPrimarySendAs() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-smime-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport(sendAs: [GmailSendAs(
            sendAsEmail: "alias@custom.example",
            displayName: "Alias",
            isPrimary: true,
            isDefault: true
        )])
        let preparer = FakeOutboundPreparer()
        let backend = try Self.backend(transport: transport, preparer: preparer,
                                       store: SQLiteGmailAccountStore(databaseURL: url),
                                       grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"])
        try await backend.connect()
        let draft = Draft(id: "sched", to: [.init(email: "to@example.org")], subject: "Later",
                          htmlBody: "<p>Secret</p>", scheduledFor: .distantPast, securityMode: .sign)
        _ = try await backend.send(draft: draft)
        await backend.deliverDueScheduledSends()
        #expect(try #require(await preparer.lastRequest()).senderEmail == "alias@custom.example")
        await backend.disconnect()
    }

    @Test("protected mail is written and signed as the chosen alias, now and with Send Later", arguments: [false, true])
    func protectedSendUsesChosenAlias(isScheduled: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-smime-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport.withAlias()
        let preparer = FakeOutboundPreparer()
        let backend = try Self.backend(transport: transport, preparer: preparer,
                                       store: SQLiteGmailAccountStore(databaseURL: url),
                                       grantedScopes: DraftBackendTransport.sendAsScope)
        try await backend.connect()
        _ = try await backend.send(draft: Draft(
            id: "signed-alias",
            identityID: "team@example.com",
            to: [.init(email: "to@example.org")],
            subject: "Signed",
            scheduledFor: isScheduled ? .distantPast : nil,
            securityMode: .sign
        ))
        await backend.deliverDueScheduledSends()

        #expect(await transport.rawSendCount() == 1)
        #expect(try #require(await preparer.lastRequest()).senderEmail == "team@example.com")
        let input = try String(decoding: #require(await preparer.lastInput()), as: UTF8.self)
        #expect(try fromHeader(input) == "Team Blå <team@example.com>")
        await backend.disconnect()
    }

    @Test("scheduled protected delivery with a failing engine never sends plaintext")
    func scheduledEngineFailureNeverSendsPlaintext() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-smime-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = DraftBackendTransport()
        let backend = try Self.backend(transport: transport, preparer: FakeOutboundPreparer(failure: PrepareFailure()),
                                       store: SQLiteGmailAccountStore(databaseURL: url))
        try await backend.connect()
        let draft = Draft(id: "sched", to: [.init(email: "to@example.org")], subject: "Later",
                          htmlBody: "<p>Secret</p>", scheduledFor: .distantPast, securityMode: .encrypt)
        _ = try await backend.send(draft: draft)
        await backend.deliverDueScheduledSends()
        #expect(await transport.rawSendCount() == 0)
        await backend.disconnect()
    }
}
