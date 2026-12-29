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
import Observation

/// What one account takes up on this device, and the tools that download its
/// mail again. For the page behind Advanced on the Storage page.
@MainActor
@Observable
final class MailStorageModel {
    /// How the last thing the user started went.
    struct Note: Equatable {
        let message: String
        var isProblem = false
    }

    private(set) var account: BrevAccount?
    private(set) var breakdown: MailStorageBreakdown?
    private(set) var health: AccountSyncHealth?
    private(set) var searchesAttachments = false
    private(set) var attachmentIndexBytes: Int?
    private(set) var localFoldersBytes: Int64?
    private(set) var activeAction: MailStorageRepairAction?
    private(set) var isChangingAttachmentIndex = false
    private(set) var note: Note?

    private var backend: (any MailBackend)?
    private var sourceID: MailSourceID?
    private let settingsStore: SettingsPersistenceStore
    private let localBackend: LocalMailBackend?
    private let attachmentConsentStore: AttachmentIndexConsentStore
    private var healthPolling: Task<Void, Never>?

    /// Creates a model.
    /// - Parameters:
    ///   - settingsStore: Where the progress of the background download is kept.
    ///   - localBackend: The mail that only exists on this device (ADR-0077).
    ///   - attachmentConsentStore: Which accounts may read attachments for search (ADR-0078).
    init(
        settingsStore: SettingsPersistenceStore,
        localBackend: LocalMailBackend? = nil,
        attachmentConsentStore: AttachmentIndexConsentStore = .shared
    ) {
        self.settingsStore = settingsStore
        self.localBackend = localBackend
        self.attachmentConsentStore = attachmentConsentStore
    }

    // MARK: Loading

    /// Shows another account. What was measured for the last one goes away first.
    func open(_ account: BrevAccount?, backend: (any MailBackend)?) async {
        if account?.id != self.account?.id {
            breakdown = nil
            health = nil
            attachmentIndexBytes = nil
        }
        if account?.id != self.account?.id || note?.isProblem == true { note = nil }
        if account?.id != self.account?.id || self.backend !== backend { sourceID = nil }
        self.account = account
        self.backend = backend
        searchesAttachments = account.map { attachmentConsentStore.isEnabled(accountID: $0.id) } ?? false
        if let backend {
            do {
                let mailbox = try await backend.currentMailbox()
                if self.backend === backend { sourceID = backend.sourceID(for: mailbox) }
            } catch is CancellationError {
                return
            } catch {
                // Without the mailbox nothing can be downloaded again. Say why the buttons are off.
                if self.backend === backend {
                    sourceID = nil
                    note = Note(
                        message: String(localized: "Brev can't reach this mailbox.", bundle: .module).explained(by: error),
                        isProblem: true
                    )
                }
            }
        }
        await measure()
    }

    /// Measures what is stored on this device for the account.
    func measure() async {
        if let localBackend { localFoldersBytes = try? await localBackend.size() }
        guard let account else { return }
        let measured = await Task.detached { MailStorageInfo.storageBreakdown(accountID: account.id) }.value
        let attachments = supportsAttachmentSearch ? await backend?.attachmentIndexBytes() : nil
        guard self.account?.id == account.id else { return }
        breakdown = measured
        attachmentIndexBytes = attachments
        await loadHealth()
    }

    private func loadHealth() async {
        guard let backend, let sourceID else { return }
        let latest = await backend.extensionService(SyncHealthReporting.self)?.syncHealth(for: sourceID)
        guard self.sourceID == sourceID else { return }
        health = latest
    }

    /// Everything Brev stores on this device for the account.
    var totalBytes: Int64? {
        breakdown.map { $0.totalBytes + (health?.localSearchIndexMetrics?.databaseBytes ?? 0) }
    }

    // MARK: Attachments

    /// Whether the account can search the text inside attachments here (ADR-0078).
    var supportsAttachmentSearch: Bool {
        backend?.extendedCapabilities.contains(.localAttachmentIndex) ?? false
    }

    func setSearchesAttachments(_ isOn: Bool) {
        guard let account else { return }
        searchesAttachments = isOn
        attachmentConsentStore.setEnabled(isOn, accountID: account.id)
    }

    /// Reads the attachments on this device again, or forgets their text.
    func changeAttachmentIndex(rebuilding: Bool) async {
        guard let backend, !isChangingAttachmentIndex else { return }
        isChangingAttachmentIndex = true
        defer { isChangingAttachmentIndex = false }
        if rebuilding {
            await backend.rebuildAttachmentIndex()
        } else {
            await backend.removeAttachmentIndex()
            BackgroundIndexingProgressStore(defaults: settingsStore.defaults)
                .clearAttachmentProgress(accountID: backend.account.id)
            announceClearedAttachments(of: backend)
        }
        attachmentIndexBytes = await backend.attachmentIndexBytes()
    }

    private func announceClearedAttachments(of backend: any MailBackend) {
        NotificationCenter.default.post(
            name: .brevBackgroundAttachmentIndexDidInvalidate,
            object: nil,
            userInfo: ["accountID": backend.account.id]
        )
    }

    // MARK: Downloading

    /// Whether the mail of this account can be downloaded on request at all.
    /// Some providers fetch it only as needed.
    var canDownloadAgain: Bool { backend?.extensionService(SyncHealthRepairing.self) != nil }

    /// Whether that can start right now.
    var canRunActions: Bool {
        MailStorageActionAvailability.canRun(
            hasRepairService: canDownloadAgain,
            hasSourceID: sourceID != nil,
            isActionRunning: activeAction != nil,
            syncHealthState: health?.state,
            indexStatus: health?.indexStatus
        )
    }

    func run(_ action: MailStorageRepairAction) async {
        guard let backend,
              let sourceID,
              let repair = backend.extensionService(SyncHealthRepairing.self),
              activeAction == nil
        else { return }
        activeAction = action
        note = nil
        startPollingHealth()
        defer {
            healthPolling?.cancel()
            healthPolling = nil
            activeAction = nil
        }
        do {
            for step in MailStorageRepairPlan.steps(for: action) {
                switch step {
                case .resetLocalCacheAndIndex:
                    try await repair.resetLocalCacheAndIndex(for: sourceID)
                    BackgroundIndexingProgressStore(defaults: settingsStore.defaults).clear(accountID: backend.account.id)
                    announceClearedAttachments(of: backend)
                case .rebuildSearchIndex:
                    try await repair.rebuildSearchIndex(for: sourceID)
                }
            }
            // The mail window removes what is older than the person keeps, except pinned messages.
            NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
            note = Note(message: String(localized: "The mail is downloaded.", bundle: .module))
            await measure()
        } catch {
            note = Note(
                message: String(localized: "The download stopped.", bundle: .module).explained(by: error),
                isProblem: true
            )
            await loadHealth()
        }
    }

    /// Follows the progress of a download, which the backend only reports when asked.
    private func startPollingHealth() {
        healthPolling?.cancel()
        healthPolling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await loadHealth()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func dismissNote() { note = nil }

    /// The running download, or how the last one went.
    var status: Note? {
        if activeAction != nil || health?.state == .indexing {
            return Note(message: MailDownloadProgress.text(for: health))
        }
        if let note { return note }
        guard case .failed(let message) = health?.indexStatus else { return nil }
        return Note(
            message: String(localized: "Search on this device stopped: \(message)", bundle: .module), isProblem: true
        )
    }
}

/// What the room on this device goes to.
enum MailStoragePart: CaseIterable {
    case messages
    case drafts
    case waiting
    case searchIndex
    case attachmentText

    var title: String {
        switch self {
        case .messages: String(localized: "Messages and attachments", bundle: .module)
        case .drafts: String(localized: "Drafts being written", bundle: .module)
        case .waiting: String(localized: "Changes not yet on the server", bundle: .module)
        case .searchIndex: String(localized: "Search index", bundle: .module)
        case .attachmentText: String(localized: "Text from attachments", bundle: .module)
        }
    }
}

/// A running download in one line.
enum MailDownloadProgress {
    static func text(for health: AccountSyncHealth?) -> String {
        if let folders = health?.searchIndexProgress, folders.totalFolderCount > 0 {
            return String(
                localized: "Downloading: \(folders.completedFolderCount) of \(folders.totalFolderCount) folders, \(folders.indexedMessageCount) messages.",
                bundle: .module
            )
        }
        if case .rebuilding(let progress?) = health?.indexStatus {
            return String(localized: "Downloading: \(Int((progress * 100).rounded())) percent.", bundle: .module)
        }
        return String(localized: "Downloading…", bundle: .module)
    }
}
