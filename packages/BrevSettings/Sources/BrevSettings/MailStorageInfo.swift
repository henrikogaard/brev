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

/// What takes room in Brev's own folder on this device.
struct MailStorageUsage: Equatable, Sendable {
    /// Downloaded mail, attachments, drafts and the search index of every account.
    var mailBytes: Int64 = 0
    /// Folders that exist only on this device.
    var localFolderBytes: Int64 = 0
    /// Downloaded AI models.
    var modelBytes: Int64 = 0

    var totalBytes: Int64 { mailBytes + localFolderBytes + modelBytes }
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

    /// Measures everything Brev keeps, for all accounts together. Some accounts share
    /// a database, so there is no honest number for each of them.
    static func usage(fileManager: FileManager = .default) -> MailStorageUsage {
        guard let root = cacheRoot(fileManager: fileManager)?.deletingLastPathComponent() else {
            return MailStorageUsage()
        }
        func bytes(in folder: String) -> Int64 {
            directoryMetrics(at: root.appendingPathComponent(folder, isDirectory: true), fileManager: fileManager).bytes
        }
        let localFolders = bytes(in: "LocalFolders")
        let models = bytes(in: "LocalModels")
        let everything = directoryMetrics(at: root, fileManager: fileManager).bytes
        return MailStorageUsage(
            mailBytes: max(0, everything - localFolders - models), localFolderBytes: localFolders, modelBytes: models
        )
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

    static func formattedObjectCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 object", bundle: .module) : String(localized: "\(count) objects", bundle: .module)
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

struct MailStorageRowPresentation: Equatable {
    let title: String
    let value: String
    let detail: String
}

struct MailStorageResetConfirmationPresentation: Equatable {
    let title: String
    let message: String
    let confirmTitle: String
}

enum MailStorageRepairAction: Equatable {
    case downloadAllMail
    case resetAndRedownload
}

enum MailStorageRepairStep: Equatable {
    case resetLocalCacheAndIndex
    case rebuildSearchIndex
}

struct MailStorageSyncHealthLoadFailure: Equatable {
    let sourceID: MailSourceID?
    let syncHealth: AccountSyncHealth?
    let statusMessage: String
}

enum MailStorageSyncHealthLoadPolicy {
    private static let failurePrefix = String(localized: "Could not load storage health:", bundle: .module)

    static func failure(for error: any Error) -> MailStorageSyncHealthLoadFailure {
        MailStorageSyncHealthLoadFailure(
            sourceID: nil,
            syncHealth: nil,
            statusMessage: "\(failurePrefix) \(error.localizedDescription)"
        )
    }

    static func statusMessageAfterSuccessfulLoad(current: String?) -> String? {
        guard current?.hasPrefix(failurePrefix) == true else { return current }
        return nil
    }
}

struct MailStorageReloadKey: Hashable {
    let accountID: BrevAccount.ID?
    let backendID: ObjectIdentifier?

    init(
        accountID: BrevAccount.ID?,
        backend: (any MailBackend)?
    ) {
        self.accountID = accountID
        backendID = backend.map(ObjectIdentifier.init)
    }
}

enum MailStorageRepairPlan {
    static func steps(for action: MailStorageRepairAction) -> [MailStorageRepairStep] {
        switch action {
        case .downloadAllMail:
            return [.rebuildSearchIndex]
        case .resetAndRedownload:
            return [.resetLocalCacheAndIndex, .rebuildSearchIndex]
        }
    }

    static func pollsSyncHealth(during action: MailStorageRepairAction) -> Bool {
        steps(for: action).contains(.rebuildSearchIndex)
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

enum MailStoragePresentation {
    static func resetConfirmation(
        breakdown: MailStorageBreakdown?,
        indexMetrics: LocalSearchIndexMetrics?
    ) -> MailStorageResetConfirmationPresentation {
        let target = totalBytes(for: breakdown, indexMetrics: indexMetrics).map {
            MailStorageInfo.formattedSize($0)
        } ?? String(localized: "this account's local mail data", bundle: .module)
        return MailStorageResetConfirmationPresentation(
            title: String(localized: "Reset & re-download local mail?", bundle: .module),
            message: String(
                localized: "Brev will delete \(target) from this device, including drafts and changes that have not reached the server, then download your mail again. Mail on the server, accounts, and settings are not affected.",
                bundle: .module
            ),
            confirmTitle: String(localized: "Reset & re-download", bundle: .module)
        )
    }

    static func rows(
        for breakdown: MailStorageBreakdown,
        indexMetrics: LocalSearchIndexMetrics?
    ) -> [MailStorageRowPresentation] {
        var rows = [
            MailStorageRowPresentation(
                title: String(localized: "Mail cache", bundle: .module),
                value: MailStorageInfo.formattedSize(breakdown.cacheBytes),
                detail: MailStorageInfo.formattedObjectCount(breakdown.cacheObjectCount)
            ),
            MailStorageRowPresentation(
                title: String(localized: "Draft staging", bundle: .module),
                value: MailStorageInfo.formattedSize(breakdown.draftStagingBytes),
                detail: MailStorageInfo.formattedObjectCount(breakdown.draftStagingObjectCount)
            ),
            MailStorageRowPresentation(
                title: String(localized: "Offline sync metadata", bundle: .module),
                value: MailStorageInfo.formattedSize(breakdown.offlineMetadataBytes),
                detail: MailStorageInfo.formattedObjectCount(breakdown.offlineMetadataObjectCount)
            ),
        ]
        if let indexMetrics {
            rows.append(MailStorageRowPresentation(
                title: String(localized: "Search index database", bundle: .module),
                value: MailStorageInfo.formattedSize(indexMetrics.databaseBytes),
                detail: indexDetail(for: indexMetrics)
            ))
        }
        return rows
    }

    private static func totalBytes(
        for breakdown: MailStorageBreakdown?,
        indexMetrics: LocalSearchIndexMetrics?
    ) -> Int64? {
        guard let breakdown else { return nil }
        return breakdown.totalBytes + (indexMetrics?.databaseBytes ?? 0)
    }

    static func actionTitle(
        for action: MailStorageRepairAction,
        isRunning: Bool
    ) -> String {
        if isRunning {
            switch action {
            case .downloadAllMail:
                return String(localized: "Downloading mail...", bundle: .module)
            case .resetAndRedownload:
                return String(localized: "Resetting and downloading...", bundle: .module)
            }
        }
        switch action {
        case .downloadAllMail:
            return String(localized: "Download all mail", bundle: .module)
        case .resetAndRedownload:
            return String(localized: "Reset & re-download", bundle: .module)
        }
    }

    static func indexSummary(for health: AccountSyncHealth?) -> String {
        guard let health else { return String(localized: "Index status unavailable.", bundle: .module) }
        switch health.indexStatus {
        case .notBuilt:
            return String(localized: "Local search index has not been built.", bundle: .module)
        case .ready(let messageCount):
            if let metrics = health.localSearchIndexMetrics {
                return String(
                    localized: "Local search index ready: \(indexRecordCount(metrics)) index objects, \(metrics.indexedHeaderCount) headers, \(metrics.cachedBodyCount) bodies, \(metrics.searchDocumentCount) search docs, \(metrics.syncedFolderCount) folders.",
                    bundle: .module
                )
            }
            return String(localized: "Local search index ready: \(messageCount) messages.", bundle: .module)
        case .rebuilding(let progress):
            let prefix: String
            if let progress {
                let percent = Int((progress * 100).rounded())
                prefix = String(localized: "Downloading and indexing mail: \(percent)% complete.", bundle: .module)
            } else {
                prefix = String(localized: "Downloading and indexing mail.", bundle: .module)
            }
            if let metrics = health.localSearchIndexMetrics {
                return String(
                    localized: "\(prefix) \(indexRecordCount(metrics)) index objects, \(metrics.indexedHeaderCount) headers, \(metrics.cachedBodyCount) bodies, \(metrics.searchDocumentCount) search docs, \(metrics.syncedFolderCount) folders.",
                    bundle: .module
                )
                    + indexProgressDetail(health.searchIndexProgress)
            }
            return prefix + indexProgressDetail(health.searchIndexProgress)
        case .failed(let message):
            return String(localized: "Local search index failed: \(message)", bundle: .module)
        }
    }

    private static func indexDetail(for metrics: LocalSearchIndexMetrics) -> String {
        String(
            localized: "\(indexRecordCount(metrics)) index objects - \(metrics.indexedHeaderCount) headers - \(metrics.cachedBodyCount) bodies - \(metrics.searchDocumentCount) docs - \(metrics.syncedFolderCount) folders",
            bundle: .module
        )
    }

    private static func indexProgressDetail(_ progress: SearchIndexProgressSnapshot?) -> String {
        guard let progress else { return "" }
        let failureSuffix: String
        if progress.bodyBackfillFailureCount > 0 {
            let noun = progress.bodyBackfillFailureCount == 1 ? String(localized: "body cache failure", bundle: .module) : String(
                localized: "body cache failures",
                bundle: .module
            )
            failureSuffix = ", \(progress.bodyBackfillFailureCount) \(noun)"
        } else {
            failureSuffix = ""
        }
        return String(
            localized: " \(progress.completedFolderCount)/\(progress.totalFolderCount) folders complete, \(progress.indexedMessageCount) messages indexed",
            bundle: .module
        )
            + failureSuffix
            + "."
    }

    private static func indexRecordCount(_ metrics: LocalSearchIndexMetrics) -> Int {
        metrics.indexedHeaderCount
            + metrics.cachedBodyCount
            + metrics.searchDocumentCount
            + metrics.syncedFolderCount
    }
}
