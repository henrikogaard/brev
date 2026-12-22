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

import BrevBackend
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// Failure and recovery paths that must never lose, duplicate or silently change mail.
@Suite("MicrosoftGraphDataSafety")
struct MicrosoftGraphDataSafetyTests {
    private struct Fixture {
        let store: SQLiteMicrosoftGraphAccountStore
        let client: MockGraphClient
        let backend: MicrosoftGraphBackend
        let source: MailSourceID
        var accountID: String { source.accountID }
    }

    private static let account = BrevAccount(
        id: BrevAccount.microsoftGraphAccountID(forEmailAddress: "henrik@contoso.com"),
        displayName: "Henrik",
        emailAddress: "henrik@contoso.com",
        backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier,
        backendDisplayName: BrevAccount.microsoftGraphBackendDisplayName
    )

    private static func makeFixture(
        prepare: (MockGraphClient) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let client = MockGraphClient()
        try await prepare(client)
        let backend = MicrosoftGraphBackend(account: account, client: client, store: store)
        try await backend.connect()
        await client.resetRecordedCalls()
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        return Fixture(store: store, client: client, backend: backend, source: source)
    }

    private static func message(_ id: String, in folder: String = "inbox", subject: String? = nil) -> MicrosoftGraphMessage {
        MicrosoftGraphMessage(
            id: id,
            conversationId: "conv-\(id)",
            parentFolderId: folder,
            subject: subject ?? "Subject \(id)",
            receivedDateTime: "2026-12-01T10:00:00Z",
            from: MicrosoftGraphRecipient(correspondent: Correspondent(name: "Alex", email: "alex@contoso.com"))
        )
    }

    private static func backendError(_ operation: () async throws -> Void) async -> MailBackendError? {
        do {
            try await operation()
            return nil
        } catch {
            return error as? MailBackendError
        }
    }

    // MARK: Unknown delivery

    @Test("a lost send confirmation asks the user to check Sent, is posted once, and keeps staged attachments")
    func lostSendConfirmation() async throws {
        let fixture = try await Self.makeFixture()
        let attachmentID = try await fixture.backend.uploadAttachment(
            draftID: "local", data: Data("offer".utf8), filename: "offer.pdf",
            mimeType: "application/pdf", sourceID: fixture.source
        )
        let draft = Draft(
            id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer", attachmentIDs: [attachmentID]
        )
        await fixture.client.failNext("sendMail", with: .deliveryOutcomeUnknown)
        let error = await Self.backendError {
            _ = try await fixture.backend.send(draft: draft, sourceID: fixture.source)
        }
        guard case .backendSpecific(let text) = error else {
            Issue.record("Expected an unknown-delivery error, got \(String(describing: error))")
            return
        }
        #expect(text.contains("may have been delivered"))
        #expect(text.contains("Check Sent before trying again"))
        #expect(await fixture.client.calls("sendMail").count == 1)
        #expect(try await fixture.store.stagedAttachment(
            id: attachmentID, accountID: fixture.accountID, mailboxKey: "me"
        ) != nil)
    }

    @Test("a send that never left the device stays a network error")
    func offlineSendStaysRetryable() async throws {
        let fixture = try await Self.makeFixture()
        await fixture.client.failNext("sendMail", with: .networkFailure)
        let error = await Self.backendError {
            _ = try await fixture.backend.send(
                draft: Draft(id: "local", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer"),
                sourceID: fixture.source
            )
        }
        #expect(error?.isNetwork == true)
    }
}
