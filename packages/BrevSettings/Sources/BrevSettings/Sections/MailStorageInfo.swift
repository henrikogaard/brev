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
import Foundation

struct MailStorageBreakdown: Equatable, Sendable {
    let cacheBytes: Int64
    let cacheObjectCount: Int
    let draftStagingBytes: Int64
    let draftStagingObjectCount: Int
    let offlineMetadataBytes: Int64
    let offlineMetadataObjectCount: Int

    var totalBytes: Int64 {
        cacheBytes + draftStagingBytes + offlineMetadataBytes
    }

    var totalObjectCount: Int {
        cacheObjectCount + draftStagingObjectCount + offlineMetadataObjectCount
    }
}

private struct MailStorageDirectoryMetrics: Equatable, Sendable {
    var bytes: Int64 = 0
    var objectCount = 0
}

enum MailStorageInfo {
    static func cacheRoot(fileManager: FileManager = .default) -> URL? {
        fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Brev/Cache", isDirectory: true)
    }

    static func accountDirectory(
        accountID: String,
        fileManager: FileManager = .default
    ) -> URL? {
        cacheRoot(fileManager: fileManager)?
            .appendingPathComponent(hexKey(accountID), isDirectory: true)
    }

    static func draftsRoot(fileManager: FileManager = .default) -> URL? {
        fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Brev/Drafts", isDirectory: true)
    }

    static func draftsDirectory(
        accountID: String,
        fileManager: FileManager = .default
    ) -> URL? {
        draftsRoot(fileManager: fileManager)?
            .appendingPathComponent(hexKey(accountID), isDirectory: true)
    }

    static func storageBreakdown(
        accountID: String,
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard
    ) -> MailStorageBreakdown {
        var cacheMetrics = MailStorageDirectoryMetrics()
        if let cacheURL = accountDirectory(accountID: accountID, fileManager: fileManager) {
            cacheMetrics = directoryMetrics(at: cacheURL, fileManager: fileManager)
            cacheMetrics.objectCount = cacheObjectCount(at: cacheURL, fileManager: fileManager)
        }

        var draftMetrics = MailStorageDirectoryMetrics()
        if let draftsURL = draftsDirectory(accountID: accountID, fileManager: fileManager) {
            draftMetrics = directoryMetrics(at: draftsURL, fileManager: fileManager)
        }

        let offlineMetrics = offlineMetadataMetrics(accountID: accountID, defaults: defaults)
        return MailStorageBreakdown(
            cacheBytes: cacheMetrics.bytes,
            cacheObjectCount: cacheMetrics.objectCount,
            draftStagingBytes: draftMetrics.bytes,
            draftStagingObjectCount: draftMetrics.objectCount,
            offlineMetadataBytes: offlineMetrics.bytes,
            offlineMetadataObjectCount: offlineMetrics.objectCount
        )
    }

    static func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Delegates to the shared `MailCacheKeyNaming` so this and the mailbox
    /// storage helper stay byte-for-byte consistent (parity is relied on for
    /// object counts and path redaction).
    static func displayPath(for url: URL) -> String {
        MailCacheKeyNaming.displayPath(for: url)
    }

    static func hexKey(_ value: String) -> String {
        MailCacheKeyNaming.hexKey(value)
    }

    private static func directoryMetrics(
        at url: URL,
        fileManager: FileManager
    ) -> MailStorageDirectoryMetrics {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [],
            errorHandler: nil
        ) else {
            return MailStorageDirectoryMetrics()
        }

        var metrics = MailStorageDirectoryMetrics()
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
            )
            guard values?.isRegularFile == true else { continue }
            metrics.bytes += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
            metrics.objectCount += 1
        }
        return metrics
    }

    private static func offlineMetadataMetrics(
        accountID: String,
        defaults: UserDefaults
    ) -> MailStorageDirectoryMetrics {
        [
            OfflineMutationQueueStorage.storageKey(accountID: accountID),
            OfflineMutationQueueStorage.conflictStorageKey(accountID: accountID),
        ].reduce(into: MailStorageDirectoryMetrics()) { metrics, key in
            guard let data = defaults.data(forKey: key) else { return }
            metrics.bytes += Int64(data.count)
            metrics.objectCount += 1
        }
    }

    private static func cacheObjectCount(
        at accountURL: URL,
        fileManager: FileManager
    ) -> Int {
        folderSnapshotObjectCount(
            at: accountURL.appendingPathComponent("folders.json", isDirectory: false),
            fileManager: fileManager
        )
            + headerSnapshotObjectCount(
                at: accountURL.appendingPathComponent("headers", isDirectory: true),
                fileManager: fileManager
            )
            + rootMessageSourceObjectCount(at: accountURL, fileManager: fileManager)
    }

    private static func folderSnapshotObjectCount(
        at url: URL,
        fileManager: FileManager
    ) -> Int {
        guard fileManager.fileExists(atPath: url.path) else { return 0 }
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(IMAPFolderCacheSnapshot.self, from: data)
        else {
            return 1
        }
        return snapshot.folders.count
    }

    private static func headerSnapshotObjectCount(
        at headersURL: URL,
        fileManager: FileManager
    ) -> Int {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: headersURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return 0
        }
        return urls.reduce(into: 0) { count, url in
            // Skip non-regular entries (e.g. subdirectories) entirely; only a
            // regular-but-undecodable file counts as one object. Matches
            // MailboxStorageInfo so the two storage views report the same count.
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true
            else {
                return
            }
            // Legacy snapshots count as files. Indexed header counts come from backend metrics.
            count += 1
        }
    }

    private static func rootMessageSourceObjectCount(
        at accountURL: URL,
        fileManager: FileManager
    ) -> Int {
        let headersURL = accountURL.appendingPathComponent("headers", isDirectory: true)
        guard let enumerator = fileManager.enumerator(
            at: accountURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return 0
        }
        var count = 0
        for case let url as URL in enumerator {
            guard url.lastPathComponent != "folders.json",
                  !isDescendant(url, of: headersURL),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true
            else {
                continue
            }
            count += 1
        }
        return count
    }

    private static func isDescendant(_ url: URL, of directory: URL) -> Bool {
        let directoryPath = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == directoryPath || path.hasPrefix(directoryPath + "/")
    }
}

enum MailStorageRepairAction: Equatable {
    case downloadAllMail
    case resetAndRedownload
}

enum MailStorageRepairStep: Equatable {
    case resetLocalCacheAndIndex
    case rebuildSearchIndex
    case applyRetentionAfterDownload
}

struct MailStorageRetentionApplication: Equatable {
    let sourceID: MailSourceID
    let folderID: Folder.ID
    let retentionDays: Int?
    let keepsBodies: Bool
}

struct MailStorageReloadKey: Hashable {
    let accountID: BrevAccount.ID?
    let backendID: ObjectIdentifier?
    let sourceID: MailSourceID?

    init(
        accountID: BrevAccount.ID?,
        backend: (any MailBackend)?,
        sourceID: MailSourceID? = nil
    ) {
        self.accountID = accountID
        backendID = backend.map(ObjectIdentifier.init)
        self.sourceID = sourceID
    }
}

enum MailStorageRepairPlan {
    static func steps(for action: MailStorageRepairAction) -> [MailStorageRepairStep] {
        switch action {
        case .downloadAllMail:
            return [.rebuildSearchIndex, .applyRetentionAfterDownload]
        case .resetAndRedownload:
            return [.resetLocalCacheAndIndex, .rebuildSearchIndex, .applyRetentionAfterDownload]
        }
    }

    static func pollsSyncHealth(during action: MailStorageRepairAction) -> Bool {
        steps(for: action).contains(.rebuildSearchIndex)
    }
}

enum MailStorageRetentionPlan {
    static func applications(
        for folders: [Folder],
        sourceID: MailSourceID,
        settings: AccountMailboxSyncSettings
    ) -> [MailStorageRetentionApplication] {
        var seenFolderIDs = Set<Folder.ID>()
        return folders.compactMap { folder in
            guard seenFolderIDs.insert(folder.id).inserted else { return nil }
            let policy = settings.policy(for: folder.id, sourceID: sourceID)
            return MailStorageRetentionApplication(
                sourceID: sourceID,
                folderID: folder.id,
                retentionDays: policy.retentionDays,
                keepsBodies: policy.keepsBodies
            )
        }
    }
}

struct MailStorageRetentionChangeDecision: Equatable {
    let appliesImmediately: Bool
    let postsChangeNotification: Bool
    let statusMessage: String?
}

enum MailStorageRetentionChangePolicy {
    static func decision(
        hasBackend: Bool,
        hasSourceID: Bool,
        isActionRunning: Bool,
        syncHealthState: SyncHealthState?
    ) -> MailStorageRetentionChangeDecision {
        guard !isActionRunning, syncHealthState != .indexing else {
            return MailStorageRetentionChangeDecision(
                appliesImmediately: false,
                postsChangeNotification: false,
                statusMessage: String(
                    localized: "Takes effect when the download is done.",
                    bundle: .module
                )
            )
        }
        return MailStorageRetentionChangeDecision(
            appliesImmediately: hasBackend && hasSourceID,
            postsChangeNotification: true,
            statusMessage: nil
        )
    }
}

enum MailStorageActionAvailability {
    static func canRun(
        hasRepairService: Bool,
        hasSourceID: Bool,
        isActionRunning: Bool,
        syncHealthState: SyncHealthState?,
        indexStatus: SearchIndexStatus?
    ) -> Bool {
        guard hasRepairService, hasSourceID, !isActionRunning else { return false }
        guard syncHealthState != .indexing else { return false }
        guard case .rebuilding = indexStatus else { return true }
        return false
    }
}
