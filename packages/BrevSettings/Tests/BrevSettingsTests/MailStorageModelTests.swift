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
@testable import BrevSettings
import Foundation
import Testing

@Suite("Storage of one account")
@MainActor
struct MailStorageModelTests {
    private static let account = BrevAccount(
        id: "storage-model", displayName: "Me", emailAddress: "me@example.org"
    )

    /// A model with settings and consent that belong to this test alone.
    private func withModel(
        _ backend: MockBackend, _ body: (MailStorageModel, AttachmentIndexConsentStore) async throws -> Void
    ) async throws {
        let suite = "MailStorageModel-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = AttachmentIndexConsentStore(defaults: defaults)
        let model = MailStorageModel(
            settingsStore: SettingsPersistenceStore(defaults: defaults), attachmentConsentStore: consent
        )
        await model.open(backend.account, backend: backend)
        try await body(model, consent)
    }

    @Test("an account is measured when its page opens")
    func measuring() async throws {
        try await withModel(MockBackend(account: Self.account, automaticDeliveryEnabled: false)) { model, _ in
            #expect(model.account == Self.account)
            #expect(model.breakdown != nil && model.totalBytes != nil)
            #expect(model.status == nil)
            await model.open(nil, backend: nil)
            #expect(model.breakdown == nil && model.totalBytes == nil && !model.canRunActions)
        }
    }

    @Test("a mailbox that can't be reached says why, until it answers")
    func unreachable() async throws {
        let service = SampleMailBackend(Self.account, mailboxes: nil)
        try await withModel(MockBackend(account: Self.account, automaticDeliveryEnabled: false)) { model, _ in
            await model.open(Self.account, backend: service)
            #expect(model.note?.isProblem == true && !model.canRunActions)
            #expect(model.note?.message.contains("The server did not answer.") == true)

            service.mailboxList = [Mailbox(id: "me", email: Self.account.emailAddress, displayName: "Me")]
            await model.open(Self.account, backend: service)
            #expect(model.note == nil)
        }
    }

    @Test("searching inside attachments is stored for this account only")
    func attachments() async throws {
        let backend = MockBackend(
            account: Self.account, extendedCapabilities: [.localAttachmentIndex], automaticDeliveryEnabled: false
        )
        try await withModel(backend) { model, consent in
            #expect(model.supportsAttachmentSearch && !model.searchesAttachments)
            model.setSearchesAttachments(true)
            #expect(model.searchesAttachments)
            #expect(consent.isEnabled(accountID: Self.account.id) && !consent.isEnabled(accountID: "other"))
        }
        try await withModel(MockBackend(account: Self.account, automaticDeliveryEnabled: false)) { model, _ in
            #expect(!model.supportsAttachmentSearch)
        }
    }

    @Test("a download reports how it went, and the note can be closed")
    func downloading() async throws {
        try await withModel(MockBackend(account: Self.account, automaticDeliveryEnabled: false)) { model, _ in
            #expect(model.canRunActions)
            await model.run(.downloadAllMail)
            #expect(model.activeAction == nil)
            #expect(model.note?.isProblem == false)
            model.dismissNote()
            #expect(model.note == nil)
        }
    }

    @Test("a provider that fetches mail only as needed has nothing to download again")
    func nothingToDownload() async throws {
        let mailbox = Mailbox(id: "me", email: Self.account.emailAddress, displayName: "Me")
        let service = SampleMailBackend(Self.account, mailboxes: [mailbox])
        try await withModel(MockBackend(account: Self.account, automaticDeliveryEnabled: false)) { model, _ in
            #expect(model.canDownloadAgain && model.canRunActions)
            await model.open(Self.account, backend: service)
            #expect(!model.canDownloadAgain && !model.canRunActions)
            #expect(model.note == nil)
        }
    }
}
