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
@testable import BrevGmail
import Foundation
import SQLite3
import Testing

@Suite("Durable Gmail draft staging")
struct GmailDurableDraftStagingTests {
    @Test("staging adapters retire old remote aliases and clear pre-save attachments", arguments: [false, true])
    func stagingAdaptersShareIdentityCleanup(inMemory: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let staging: any GmailDraftStagingStore
        if inMemory { staging = InMemoryGmailDraftStagingStore() }
        else { staging = try await Self.store(at: url, accounts: ["a"]) }
        try await staging.setDraft(Draft(id: "local", remoteID: "old"), accountID: "a")
        try await staging.setDraft(Draft(id: "local", remoteID: "new"), accountID: "a")
        #expect(try await staging.draft(accountID: "a", draftID: "old") == nil)
        #expect(try await staging.draft(accountID: "a", draftID: "new")?.id == "local")
        try await staging.setAttachment(GmailStagedAttachment(id: "part", draftID: "not-saved", filename: "note",
                                                              mimeType: "text/plain", data: Data([1])), accountID: "a")
        try await staging.removeDraft(accountID: "a", draftID: "not-saved")
        #expect(try await staging.attachment(accountID: "a", attachmentID: "part") == nil)
    }

    @Test("database write failures surface without replacing the recoverable draft")
    func failedWriteKeepsPreviousDraft() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let staging: any GmailDraftStagingStore = try await Self.store(at: url, accounts: ["a"])
        let original = Draft(id: "local", subject: "Keep this version")
        try await staging.setDraft(original, accountID: "a")
        try Self.execute("""
        CREATE TRIGGER reject_draft_write BEFORE INSERT ON gmail_staged_drafts
        BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END;
        """, at: url)
        await #expect(throws: GmailAccountStoreError.databaseFailure) {
            try await staging.setDraft(Draft(id: "local", subject: "Uncommitted"), accountID: "a")
        }
        #expect(try await staging.draft(accountID: "a", draftID: "local") == original)
    }

    @Test("version one account data survives adding durable staging")
    func migratesVersionOne() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.execute("""
        CREATE TABLE gmail_accounts(account_id TEXT PRIMARY KEY NOT NULL, email_address TEXT NOT NULL,
          history_id TEXT, last_full_sync_at REAL, last_delta_sync_at REAL);
        INSERT INTO gmail_accounts(account_id, email_address, history_id) VALUES ('a', 'a@example.org', '42');
        PRAGMA user_version = 1;
        """, at: url)
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await store.accountState(accountID: "a")?.historyID == "42")
        let staging: any GmailDraftStagingStore = store
        try await staging.setDraft(Draft(id: "local", subject: "After migration"), accountID: "a")
        #expect(try await staging.draft(accountID: "a", draftID: "local")?.subject == "After migration")
    }

    @Test("attachment limits survive restart and failed replacement preserves original content")
    func boundedAttachmentsAndRemoval() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first: any GmailDraftStagingStore = try await Self.store(at: url, accounts: ["a"], limit: 4)
        let original = GmailStagedAttachment(id: "part", draftID: "local", filename: "note", mimeType: "text/plain",
                                             data: Data([1, 2, 3]))
        try await first.setAttachment(original, accountID: "a")
        let second: any GmailDraftStagingStore = try SQLiteGmailAccountStore(databaseURL: url, maxStagedAttachmentBytes: 4)
        let another = GmailStagedAttachment(id: "another", draftID: "other", filename: "note", mimeType: "text/plain",
                                            data: Data([4, 5]))
        await #expect(throws: GmailDraftStagingError.capacityExceeded(limit: 4)) {
            try await second.setAttachment(another, accountID: "a")
        }
        let oversized = GmailStagedAttachment(id: "part", draftID: "local", filename: "note", mimeType: "text/plain",
                                              data: Data([1, 2, 3, 4, 5]))
        await #expect(throws: GmailDraftStagingError.capacityExceeded(limit: 4)) {
            try await second.setAttachment(oversized, accountID: "a")
        }
        #expect(try await second.attachment(accountID: "a", attachmentID: "part") == original)
        // Attachments can exist before the first draft save.
        try await second.removeDraft(accountID: "a", draftID: "local")
        #expect(try await first.attachment(accountID: "a", attachmentID: "part") == nil)
        try await second.setAttachment(another, accountID: "a")
        try await second.setDraft(Draft(id: "other", remoteID: "remote"), accountID: "a")
        try await first.removeDraft(accountID: "a", draftID: "remote")
        #expect(try await second.attachment(accountID: "a", attachmentID: "another") == nil)
        #expect(try await second.draft(accountID: "a", draftID: "other") == nil)
    }

    private static func file(_ id: String, of draftID: String, size: Int) -> GmailStagedAttachment {
        GmailStagedAttachment(
            id: id, draftID: draftID, filename: id, mimeType: "text/plain", data: Data(repeating: 1, count: size)
        )
    }

    @Test("only files that Gmail lacks use up the limit for other drafts", arguments: [false, true])
    func syncedFilesDoNotCount(inMemory: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let staging: any GmailDraftStagingStore
        if inMemory {
            staging = InMemoryGmailDraftStagingStore(maxBytes: 4)
        } else {
            staging = try await Self.store(at: url, accounts: ["a"], limit: 4)
        }
        try await staging.setAttachment(Self.file("first", of: "local", size: 3), accountID: "a")
        let draft = Draft(id: "local", remoteID: "remote", attachmentIDs: ["first"])
        let limit = GmailDraftStagingError.capacityExceeded(limit: 4)

        try await staging.setStagedDraft(GmailStagedDraft(draft: draft, isUnsynced: true), accountID: "a")
        await #expect(throws: limit) { try await staging.setAttachment(Self.file("other", of: "new", size: 3), accountID: "a") }
        try await staging.setStagedDraft(GmailStagedDraft(draft: draft), accountID: "a")
        // The draft's own files always count, whichever of its IDs names the owner.
        for owner in ["local", "remote"] {
            await #expect(throws: limit) { try await staging.setAttachment(Self.file("own", of: owner, size: 2), accountID: "a") }
        }
        try await staging.setAttachment(Self.file("other", of: "new", size: 3), accountID: "a")
        await #expect(throws: limit) { try await staging.setAttachment(Self.file("third", of: "newer", size: 2), accountID: "a") }

        // A later edit needs its files again. Giving a stored file another owner still works.
        try await staging.setStagedDraft(GmailStagedDraft(draft: draft, isUnsynced: true), accountID: "a")
        try await staging.setAttachment(Self.file("first", of: "remote", size: 3), accountID: "a")
        #expect(try await staging.attachment(accountID: "a", attachmentID: "first")?.draftID == "remote")
        #expect(try await staging.attachment(accountID: "a", attachmentID: "other") != nil)
    }

    @Test("a draft is stored with all its files or not at all", arguments: [false, true])
    func storesDraftWithFiles(inMemory: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let staging: any GmailDraftStagingStore
        if inMemory {
            staging = InMemoryGmailDraftStagingStore(maxBytes: 4)
        } else {
            staging = try await Self.store(at: url, accounts: ["a"], limit: 4)
        }
        // Text that waits for Gmail does not keep another draft from opening.
        try await staging.setAttachment(Self.file("waiting", of: "waiting", size: 4), accountID: "a")
        let record = GmailStagedDraft(draft: Draft(id: "opened", remoteID: "remote", attachmentIDs: ["one", "two"]))
        await #expect(throws: GmailDraftStagingError.capacityExceeded(limit: 4)) {
            try await staging.setStagedDraft(
                record, files: [Self.file("one", of: "opened", size: 2), Self.file("two", of: "opened", size: 3)], accountID: "a"
            )
        }
        #expect(try await staging.stagedDraft(accountID: "a", draftID: "remote") == nil)
        #expect(try await staging.attachment(accountID: "a", attachmentID: "one") == nil)

        let files = [Self.file("one", of: "opened", size: 2), Self.file("two", of: "opened", size: 2)]
        try await staging.setStagedDraft(record, files: files, accountID: "a")
        #expect(try await staging.stagedDraft(accountID: "a", draftID: "remote") == record)
        #expect(try await staging.attachment(accountID: "a", attachmentID: "two") == files[1])
    }

    @Test("sync snapshots preserve compose staging while account removal deletes only its owner")
    func stagingLifetimeFollowsAccount() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try await Self.store(at: url, accounts: ["a", "b"])
        let staging: any GmailDraftStagingStore = store
        let draft = Draft(id: "local", remoteID: "old-remote", subject: "Keep")
        let part = GmailStagedAttachment(id: "part", draftID: "local", filename: "note", mimeType: "text/plain", data: Data([1]))
        for account in ["a", "b"] {
            try await staging.setDraft(draft, accountID: account)
            try await staging.setAttachment(part, accountID: account)
        }
        try await store.replaceSnapshot(GmailAccountSnapshot(accountID: "a", state: GmailAccountState(
            accountID: "a", emailAddress: "a@example.org"
        ), labels: [], messages: []))
        try await store.removeAllCachedContent(accountID: "a")
        #expect(try await staging.draft(accountID: "a", draftID: "local") == draft)
        #expect(try await staging.attachment(accountID: "a", attachmentID: "part") == part)
        var updated = draft
        updated.remoteID = "new-remote"
        try await staging.setDraft(updated, accountID: "a")
        #expect(try await staging.draft(accountID: "a", draftID: "old-remote") == nil)
        #expect(try await staging.draft(accountID: "a", draftID: "new-remote") == updated)
        try await store.removeAccount(accountID: "a")
        #expect(try await staging.draft(accountID: "a", draftID: "local") == nil)
        #expect(try await staging.attachment(accountID: "a", attachmentID: "part") == nil)
        await #expect(throws: GmailAccountStoreError.databaseFailure) { try await staging.setDraft(draft, accountID: "a") }
        await #expect(throws: GmailAccountStoreError.databaseFailure) { try await staging.setAttachment(part, accountID: "a") }
        #expect(try await staging.draft(accountID: "b", draftID: "local") == draft)
        #expect(try await staging.attachment(accountID: "b", attachmentID: "part") == part)
    }

    @Test("draft identities and exact attachment bytes survive reopening the database")
    func stagingSurvivesRestart() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let draft = Draft(id: "local", remoteID: "remote", to: [.init(email: "to@example.org")],
                          subject: "Recovery", htmlBody: "<p>Keep this</p>", attachmentIDs: ["part"])
        let attachment = GmailStagedAttachment(id: "part", draftID: "local", filename: "original.bin",
                                               mimeType: "application/octet-stream", data: Data([0, 255, 128, 1]))
        do {
            let store: any GmailDraftStagingStore = try await Self.store(at: url, accounts: ["account"])
            try await store.setAttachment(attachment, accountID: "account")
            try await store.setDraft(draft, accountID: "account")
        }
        let reopened: any GmailDraftStagingStore = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await reopened.draft(accountID: "account", draftID: "local") == draft)
        #expect(try await reopened.draft(accountID: "account", draftID: "remote") == draft)
        #expect(try await reopened.attachment(accountID: "account", attachmentID: "part") == attachment)
        #expect(try await reopened.draft(accountID: "another", draftID: "local") == nil)
    }

    @Test("rows of earlier and later builds open in both, and a damaged row still counts")
    func recordCompatibility() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-draft-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try await Self.store(at: url, accounts: ["a"])
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        func insert(_ id: String, remoteID: String?, json: Data) throws {
            let hex = json.map { String(format: "%02x", $0) }.joined()
            let remote = remoteID.map { "'\($0)'" } ?? "NULL"
            try #require(sqlite3_exec(
                database, "INSERT INTO gmail_staged_drafts VALUES ('a', '\(id)', \(remote), X'\(hex)');", nil, nil, nil
            ) == SQLITE_OK)
        }
        let unsaved = Draft(id: "unsaved", subject: "Never reached Gmail")
        let saved = Draft(id: "saved", remoteID: "r1", subject: "Saved")
        try insert("unsaved", remoteID: nil, json: JSONEncoder().encode(unsaved))
        try insert("saved", remoteID: "r1", json: JSONEncoder().encode(saved))
        try insert("damaged", remoteID: nil, json: Data("{".utf8))
        try insert("damaged-saved", remoteID: "r2", json: Data("{".utf8))
        #expect(try await store.stagedDrafts(accountID: "a").map(\.draft) == [saved, unsaved])
        #expect(try await store.unsyncedDraftIDs(accountID: "a") == ["unsaved", "damaged"])

        let record = GmailStagedDraft(
            draft: saved, messageID: "m1", isUnsynced: true, lostRemoteID: "r0", mayBeSent: true,
            savedAt: Date(timeIntervalSince1970: 5)
        )
        try await store.setStagedDraft(record, accountID: "a")
        #expect(try await store.stagedDraft(accountID: "a", draftID: "r1") == record)
        // An earlier build decodes the same JSON as a plain draft.
        #expect(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(record)) == saved)
    }

    private static func store(at url: URL, accounts: [String],
                              limit: Int = 25 * 1024 * 1024) async throws -> SQLiteGmailAccountStore {
        let store = try SQLiteGmailAccountStore(databaseURL: url, maxStagedAttachmentBytes: limit)
        for account in accounts {
            try await store.replaceSnapshot(GmailAccountSnapshot(accountID: account, state: GmailAccountState(
                accountID: account, emailAddress: account + "@example.org"
            ), labels: [], messages: []))
        }
        return store
    }

    private static func execute(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        let opened = sqlite3_open(url.path, &database)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }
}
