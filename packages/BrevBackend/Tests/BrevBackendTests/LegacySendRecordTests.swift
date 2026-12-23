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

/// Records written by 0.3.0, before sends were bound to a draft revision.
@Suite("Send records from 0.3.0")
struct LegacySendRecordTests {
    private static func makeBackend(
        accountID: String, store: any IMAPDraftStagingStore, queue: (any OfflineMutationQueue)? = nil,
        conflicts: (any OfflineMutationConflictStore)? = nil
    ) -> IMAPSMTPBackend {
        let settings = { (kind: MailServerProtocolKind) in
            MailServerSettings(kind: kind, host: "mail.example.org", port: 993, tlsMode: .implicit, authentication: .password)
        }
        return IMAPSMTPBackend(
            account: BrevAccount(id: accountID, displayName: "Person", emailAddress: "legacy@example.org"),
            configuration: IMAPAccountConfiguration(
                accountID: accountID, emailAddress: "legacy@example.org", displayName: "Person",
                incoming: settings(.imap), outgoing: settings(.smtp), credentialID: accountID
            ),
            credential: MailAccountCredential(
                incomingUsername: "legacy", outgoingUsername: "legacy", secret: "secret", authentication: .password
            ),
            listFolders: { _, _ in
                [IMAPFolderListing(path: "Drafts", displayName: "Drafts", delimiter: "/", flags: [], role: .drafts)]
            },
            listMessages: { _, _, _, _, _ in IMAPMessageListingPage(messages: []) },
            sendMessage: { _, _, _ in
                Issue.record("Sent a message that needed review")
                return SendResult(sentMessageID: "unexpected")
            },
            draftStagingStore: store,
            offlineMutationQueue: queue,
            offlineMutationConflictStore: conflicts
        )
    }

    private static func draft(_ id: String) -> Draft {
        Draft(id: id, to: [.init(email: "bob@example.org")], subject: id, htmlBody: "<p>Text</p>", scheduledFor: .distantFuture)
    }

    @Test("schedules from 0.3.0 need review at once and are never sent")
    func scheduleIsHeld() async throws {
        let accountID = "imap-smtp:\(UUID().uuidString)"
        defer { ScheduledSendStore.purge(accountID: accountID) }
        let future = Date().addingTimeInterval(86400).timeIntervalSinceReferenceDate
        let json = """
        [{"draftID":"future","scheduledFor":\(future),"attemptCount":0},
         {"draftID":"overdue","scheduledFor":700000000.5,"attemptCount":0},
         {"draftID":"retrying","scheduledFor":700000000.5,"attemptCount":2,"nextAttemptAt":700000120.5}]
        """
        UserDefaults.standard.set(Data(json.utf8), forKey: "scheduledSends.\(accountID)")
        let store = InMemoryIMAPDraftStagingStore()
        for id in ["future", "overdue", "retrying"] {
            await store.setDraft(Self.draft(id), accountID: accountID)
        }
        let backend = Self.makeBackend(accountID: accountID, store: store)
        try await backend.connect()

        // Waiting for the delivery time would hide a message that can never be sent.
        #expect(backend.pendingScheduledSends().map(\.state) == [.needsReview, .needsReview, .needsReview])
        #expect(backend.pendingScheduledSends()
            .allSatisfy { $0.lastError == ScheduledSendEditingError.draftChanged.errorDescription })
        await backend.deliverDueScheduledSends()
        #expect(backend.pendingScheduledSends().map(\.draftID) == ["future", "overdue", "retrying"])

        // Canceling the schedule moves the text back to Drafts.
        let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
        #expect(try await backend.messages(in: drafts, pageToken: nil).headers.isEmpty)
        _ = try await backend.cancelScheduledSend(id: "overdue")
        #expect(try await backend.messages(in: drafts, pageToken: nil).headers.map(\.subject) == ["overdue"])
        await backend.disconnect()
    }

    @Test("a queued send from 0.3.0 becomes a conflict and its draft returns to Drafts")
    func queuedSendIsHeld() async throws {
        let accountID = "imap-smtp:\(UUID().uuidString)"
        let suite = "LegacySendRecord.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = """
        [{"id":"0C5B2B5E-6B9E-4C39-9C52-6C1B3F9B2A10","kind":{"send":{"stagedDraftID":"queued"}},
          "messageIDs":[],"createdAt":700000000.5,"attempt":1}]
        """
        defaults.set(Data(json.utf8), forKey: "queue")
        let queue = UserDefaultsMutationQueue(defaults: defaults, storageKey: "queue")
        let conflicts = UserDefaultsMutationConflictStore(defaults: defaults, storageKey: "conflicts")
        let store = InMemoryIMAPDraftStagingStore()
        await store.setDraft(Self.draft("queued"), accountID: accountID)
        let backend = Self.makeBackend(accountID: accountID, store: store, queue: queue, conflicts: conflicts)
        try await backend.connect()
        _ = try await backend.replayPendingMutations()
        #expect(try await queue.pending().isEmpty)
        #expect(try await conflicts.conflicts().map(\.reason) == [.targetMissing])
        let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
        #expect(try await backend.messages(in: drafts, pageToken: nil).headers.map(\.subject) == ["queued"])
        await backend.disconnect()
    }
}
