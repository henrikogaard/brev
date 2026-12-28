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

@Suite("MailStorageSection")
struct MailStorageSectionTests {
    @Test("mail storage reload key changes when backend availability changes")
    func mailStorageReloadKeyChangesWhenBackendAvailabilityChanges() {
        let firstBackend = MockBackend(account: BrevAccount(
            id: "account",
            displayName: "Account",
            emailAddress: "account@example.com"
        ))
        let secondBackend = MockBackend(account: firstBackend.account)

        let withoutBackend = MailStorageReloadKey(accountID: "account", backend: nil)
        let withFirstBackend = MailStorageReloadKey(accountID: "account", backend: firstBackend)
        let withFirstBackendAgain = MailStorageReloadKey(accountID: "account", backend: firstBackend)
        let withSecondBackend = MailStorageReloadKey(accountID: "account", backend: secondBackend)

        #expect(withoutBackend != withFirstBackend)
        #expect(withFirstBackend == withFirstBackendAgain)
        #expect(withFirstBackend != withSecondBackend)
    }

    @Test("cache location display redacts account storage key")
    func cacheLocationDisplayRedactsAccountStorageKey() throws {
        let accountID = "settings-mail-storage-account"
        let url = try #require(MailStorageInfo.accountDirectory(accountID: accountID))
        let displayPath = MailStorageInfo.displayPath(for: url)

        #expect(displayPath.hasSuffix("/account-cache"))
        #expect(displayPath.contains("Brev/Cache"))
        #expect(!displayPath.contains(MailStorageInfo.hexKey(accountID)))
    }

    @Test("display path keeps ordinary paths readable")
    func displayPathKeepsOrdinaryPathsReadable() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Brev/Cache", isDirectory: true)

        #expect(MailStorageInfo.displayPath(for: url).hasSuffix("Brev/Cache"))
    }

    @Test("storage breakdown counts real file-backed cache records")
    func storageBreakdownCountsFileBackedCacheRecords() async throws {
        let accountID = "settings-storage-\(UUID().uuidString)"
        let cacheRoot = try #require(MailStorageInfo.cacheRoot())
        let cacheURL = try #require(MailStorageInfo.accountDirectory(accountID: accountID))
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let headersURL = cacheURL.appendingPathComponent("headers", isDirectory: true)
        try FileManager.default.createDirectory(at: headersURL, withIntermediateDirectories: true)

        let folders = IMAPFolderCacheSnapshot(folders: [
            Folder(id: "inbox", name: "Inbox", role: .inbox),
            Folder(id: "archive", name: "Archive", role: .archive),
        ])
        try JSONEncoder().encode(folders)
            .write(to: cacheURL.appendingPathComponent("folders.json"))

        let headers = IMAPMailboxHeaderCacheSnapshot(headers: [
            Self.makeHeader(id: "inbox:1"),
            Self.makeHeader(id: "inbox:2"),
        ])
        try JSONEncoder().encode(headers)
            .write(to: headersURL.appendingPathComponent("INBOX.json"))

        let sourceCache = FileBackedIMAPMessageSourceCache(rootDirectory: cacheRoot)
        await sourceCache.setSource(
            IMAPMessageSource(uid: 1, rawMessage: "Subject: Cached\r\n\r\nBody"),
            accountID: accountID,
            messageID: "inbox:1"
        )

        let breakdown = MailStorageInfo.storageBreakdown(accountID: accountID)

        // Legacy header files count once; indexed header records come from backend metrics.
        #expect(breakdown.cacheObjectCount == 4)
        #expect(breakdown.cacheBytes > 0)
    }

    @Test("storage breakdown counts nested cache source records")
    func storageBreakdownCountsNestedCacheSourceRecords() throws {
        let accountID = "settings-nested-storage-\(UUID().uuidString)"
        let cacheURL = try #require(MailStorageInfo.accountDirectory(accountID: accountID))
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let headersURL = cacheURL.appendingPathComponent("headers", isDirectory: true)
        let nestedSourceURL = cacheURL.appendingPathComponent("sources/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: headersURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedSourceURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(IMAPMailboxHeaderCacheSnapshot(headers: [
            Self.makeHeader(id: "inbox:1")
        ])).write(to: headersURL.appendingPathComponent("INBOX.json"))
        try Data("nested source".utf8).write(to: nestedSourceURL.appendingPathComponent("source.json"))

        let breakdown = MailStorageInfo.storageBreakdown(accountID: accountID)

        #expect(breakdown.cacheObjectCount == 2)
    }

    @Test("storage breakdown stays scoped to the selected account")
    func storageBreakdownStaysScopedToSelectedAccount() throws {
        let accountA = "settings-storage-a-\(UUID().uuidString)"
        let accountB = "settings-storage-b-\(UUID().uuidString)"
        let cacheA = try #require(MailStorageInfo.accountDirectory(accountID: accountA))
        let cacheB = try #require(MailStorageInfo.accountDirectory(accountID: accountB))
        let draftsA = try #require(MailStorageInfo.draftsDirectory(accountID: accountA))
        let draftsB = try #require(MailStorageInfo.draftsDirectory(accountID: accountB))
        let defaultsName = "settings-storage-defaults-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer {
            try? FileManager.default.removeItem(at: cacheA)
            try? FileManager.default.removeItem(at: cacheB)
            try? FileManager.default.removeItem(at: draftsA)
            try? FileManager.default.removeItem(at: draftsB)
            defaults.removePersistentDomain(forName: defaultsName)
        }

        try FileManager.default.createDirectory(at: cacheA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: draftsA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: draftsB, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 128).write(to: cacheA.appendingPathComponent("source-a.json"))
        try Data(repeating: 2, count: 128).write(to: cacheB.appendingPathComponent("source-b-1.json"))
        try Data(repeating: 3, count: 128).write(to: cacheB.appendingPathComponent("source-b-2.json"))
        try Data(repeating: 4, count: 64).write(to: draftsA.appendingPathComponent("draft-a.json"))
        try Data(repeating: 5, count: 64).write(to: draftsB.appendingPathComponent("draft-b-1.json"))
        try Data(repeating: 6, count: 64).write(to: draftsB.appendingPathComponent("draft-b-2.json"))
        defaults.set(
            Data(repeating: 7, count: 11),
            forKey: OfflineMutationQueueStorage.storageKey(accountID: accountA)
        )
        defaults.set(
            Data(repeating: 8, count: 22),
            forKey: OfflineMutationQueueStorage.storageKey(accountID: accountB)
        )
        defaults.set(
            Data(repeating: 9, count: 33),
            forKey: OfflineMutationQueueStorage.conflictStorageKey(accountID: accountB)
        )

        let selected = MailStorageInfo.storageBreakdown(accountID: accountA, defaults: defaults)
        let other = MailStorageInfo.storageBreakdown(accountID: accountB, defaults: defaults)

        #expect(selected.cacheObjectCount == 1)
        #expect(selected.draftStagingObjectCount == 1)
        #expect(selected.offlineMetadataObjectCount == 1)
        #expect(selected.offlineMetadataBytes == 11)
        #expect(other.cacheObjectCount == 2)
        #expect(other.draftStagingObjectCount == 2)
        #expect(other.offlineMetadataObjectCount == 2)
        #expect(other.offlineMetadataBytes == 55)
    }

    /// What is older than someone keeps is removed by the mail window, which knows the pinned messages.
    @Test("storage actions download without deciding what stays")
    func repairStepsLeaveRetentionToTheMailWindow() {
        #expect(MailStorageRepairPlan.steps(for: .downloadAllMail) == [.rebuildSearchIndex])
        #expect(MailStorageRepairPlan.steps(for: .resetAndRedownload) == [.resetLocalCacheAndIndex, .rebuildSearchIndex])
    }

    @Test("mail storage actions are enabled only after repair service and source resolve")
    func mailStorageActionsRequireRepairServiceAndSource() {
        #expect(MailStorageActionAvailability.canRun(
            hasRepairService: true,
            hasSourceID: true,
            isActionRunning: false,
            syncHealthState: nil,
            indexStatus: nil
        ))
        #expect(!MailStorageActionAvailability.canRun(
            hasRepairService: false,
            hasSourceID: true,
            isActionRunning: false,
            syncHealthState: nil,
            indexStatus: nil
        ))
        #expect(!MailStorageActionAvailability.canRun(
            hasRepairService: true,
            hasSourceID: false,
            isActionRunning: false,
            syncHealthState: nil,
            indexStatus: nil
        ))
        #expect(!MailStorageActionAvailability.canRun(
            hasRepairService: true,
            hasSourceID: true,
            isActionRunning: true,
            syncHealthState: nil,
            indexStatus: nil
        ))
        #expect(!MailStorageActionAvailability.canRun(
            hasRepairService: true,
            hasSourceID: true,
            isActionRunning: false,
            syncHealthState: nil,
            indexStatus: .rebuilding(progress: 0.42)
        ))
        #expect(!MailStorageActionAvailability.canRun(
            hasRepairService: true,
            hasSourceID: true,
            isActionRunning: false,
            syncHealthState: .indexing,
            indexStatus: nil
        ))
    }

    @Test("a running download says how far it is")
    func downloadProgress() {
        func health(_ index: SearchIndexStatus, _ progress: SearchIndexProgressSnapshot? = nil) -> AccountSyncHealth {
            AccountSyncHealth(
                sourceID: MailSourceID(accountID: "account", mailboxID: "mailbox"), state: .indexing,
                lastSuccessfulSyncAt: nil, lastErrorDescription: nil, indexStatus: index, cacheSizeBytes: 0,
                localSearchIndexMetrics: nil, pendingMutationCount: 0, searchIndexProgress: progress
            )
        }
        #expect(MailDownloadProgress.text(for: nil) == "Downloading…")
        #expect(MailDownloadProgress.text(for: health(.rebuilding(progress: 0.42))) == "Downloading: 42 percent.")
        #expect(MailDownloadProgress.text(for: health(.rebuilding(progress: 0.42), SearchIndexProgressSnapshot(
            completedFolderCount: 2, totalFolderCount: 5, indexedMessageCount: 41, bodyBackfillFailureCount: 1
        ))) == "Downloading: 2 of 5 folders, 41 messages.")
    }

    @Test("nothing stored is 0 KB, not a word")
    func emptySize() {
        #expect(MailStorageInfo.formattedSize(0) == "0 KB")
    }

    private static func makeHeader(id: String) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: id,
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            subject: "Cached",
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 1_779_960_600)
        )
    }
}
