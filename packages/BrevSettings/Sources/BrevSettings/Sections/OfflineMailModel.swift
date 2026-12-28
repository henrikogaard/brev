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

/// What the Offline Mail page shows and changes: how long mail stays on this
/// device, for every account and folder by folder, and what one account takes
/// up here.
@MainActor
@Observable
final class OfflineMailModel {
    /// How the last thing the user started went.
    struct Note: Equatable {
        let message: String
        var isProblem = false
    }

    let list = SettingsFolderList()
    var scope: SettingsMailboxScope { list.scope }

    // Choices
    private(set) var sync: AccountMailboxSyncSettings
    private(set) var visibility: FolderVisibilityPreferences
    private(set) var findsRelatedMail = false
    private(set) var searchesAttachments = false

    // Storage
    private(set) var breakdown: MailStorageBreakdown?
    private(set) var health: AccountSyncHealth?
    private(set) var attachmentIndexBytes: Int?
    private(set) var localFoldersBytes: Int64?
    private(set) var activeAction: MailStorageRepairAction?
    private(set) var isChangingAttachmentIndex = false
    /// About the choice on top of the page.
    private(set) var choiceNote: Note?
    /// About a download or a reset.
    private(set) var actionNote: Note?

    let settingsStore: SettingsPersistenceStore
    private let localBackend: LocalMailBackend?
    private let relatedConsentStore: RelatedConversationConsentStore
    private let attachmentConsentStore: AttachmentIndexConsentStore
    private var healthPolling: Task<Void, Never>?

    init(
        settingsStore: SettingsPersistenceStore,
        localBackend: LocalMailBackend? = nil,
        relatedConsentStore: RelatedConversationConsentStore = .shared,
        attachmentConsentStore: AttachmentIndexConsentStore = .shared
    ) {
        self.settingsStore = settingsStore
        self.localBackend = localBackend
        self.relatedConsentStore = relatedConsentStore
        self.attachmentConsentStore = attachmentConsentStore
        sync = settingsStore.accountMailboxSyncSettings()
        visibility = settingsStore.folderVisibilityPreferences()
    }

    // MARK: Loading

    /// Shows another mailbox. What was measured for the last account goes away first.
    func open(_ next: SettingsMailboxScope) async {
        if next.account?.id != scope.account?.id {
            breakdown = nil
            health = nil
            attachmentIndexBytes = nil
            choiceNote = nil
            actionNote = nil
        }
        await list.open(next)
        reloadChoices()
        await measure()
    }

    /// Reads the stored choices again, after another page or device changed them.
    func reloadChoices() {
        sync = settingsStore.accountMailboxSyncSettings()
        visibility = settingsStore.folderVisibilityPreferences()
        let accountID = scope.sourceID?.accountID
        findsRelatedMail = accountID.map { relatedConsentStore.isAutoLoadEnabled(accountID: $0) } ?? false
        searchesAttachments = accountID.map { attachmentConsentStore.isEnabled(accountID: $0) } ?? false
    }

    /// Measures what is stored on this device for the account.
    func measure() async {
        if let localBackend { localFoldersBytes = try? await localBackend.size() }
        guard let account = scope.account else { return }
        let measured = await Task.detached { MailStorageInfo.storageBreakdown(accountID: account.id) }.value
        let attachments = supportsAttachmentSearch ? await scope.backend?.attachmentIndexBytes() : nil
        guard scope.account?.id == account.id else { return }
        breakdown = measured
        attachmentIndexBytes = attachments
        await loadHealth()
    }

    private func loadHealth() async {
        guard let backend = scope.backend, let sourceID = scope.sourceID else { return }
        let latest = await backend.extensionService(SyncHealthReporting.self)?.syncHealth(for: sourceID)
        guard scope.sourceID == sourceID else { return }
        health = latest
    }

    // MARK: How long mail stays

    /// The choice every folder without its own follows.
    var retention: OfflineRetentionPolicy { sync.offlineRetentionPolicy }

    func setRetention(_ policy: OfflineRetentionPolicy) {
        changeSync { $0.offlineRetentionPolicy = policy }
        let decision = MailStorageRetentionChangePolicy.decision(
            hasBackend: scope.backend != nil,
            hasSourceID: scope.sourceID != nil,
            isActionRunning: activeAction != nil,
            syncHealthState: health?.state
        )
        if decision.postsChangeNotification {
            NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
        }
        choiceNote = decision.statusMessage.map { Note(message: $0) }
        if decision.appliesImmediately {
            Task { await applyChosenRetention() }
        }
    }

    /// The folder's own choice, or nothing when it follows the one for all folders.
    func retention(of folder: Folder) -> OfflineRetentionPolicy? {
        sync.override(for: folder.id, sourceID: scope.sourceID)?.retentionPolicy
    }

    func setRetention(_ policy: OfflineRetentionPolicy?, of folder: Folder) {
        changeSync { $0.setRetentionPolicy(policy, forFolderID: folder.id, sourceID: scope.sourceID) }
        NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
    }

    private func changeSync(_ change: (inout AccountMailboxSyncSettings) -> Void) {
        sync = settingsStore.accountMailboxSyncSettings()
        change(&sync)
        settingsStore.save(sync)
    }

    private func applyChosenRetention() async {
        guard activeAction == nil, let backend = scope.backend, let sourceID = scope.sourceID else { return }
        do {
            try await applyRetention(backend: backend, sourceID: sourceID)
            await measure()
        } catch {
            choiceNote = Note(
                message: String(
                    localized: "Couldn’t update the mail on this device: \(error.localizedDescription)", bundle: .module
                ),
                isProblem: true
            )
        }
    }

    private func applyRetention(backend: any MailBackend, sourceID: MailSourceID) async throws {
        let applications = try await MailStorageRetentionPlan.applications(
            for: backend.folders(in: sourceID),
            sourceID: sourceID,
            settings: settingsStore.accountMailboxSyncSettings()
        )
        for application in applications {
            try await backend.applyRetention(
                folderID: application.folderID,
                sourceID: application.sourceID,
                retentionDays: application.retentionDays,
                keepsBodies: application.keepsBodies
            )
        }
    }

    // MARK: Sidebar

    func isInSidebar(_ folder: Folder) -> Bool {
        guard let sourceID = scope.sourceID else { return true }
        return !FolderVisibilityPreferencesPolicy.isHidden(folder.id, sourceID: sourceID, preferences: visibility)
    }

    func setInSidebar(_ isShown: Bool, _ folder: Folder) {
        guard let sourceID = scope.sourceID else { return }
        visibility = FolderVisibilityPreferencesPolicy.settingHidden(
            !isShown,
            folderID: folder.id,
            sourceID: sourceID,
            in: settingsStore.folderVisibilityPreferences()
        )
        settingsStore.save(visibility)
    }

    /// How many folders differ from the others, to say so before the list is opened.
    var changedFolderCount: Int {
        scope.folders.filter { retention(of: $0) != nil || !isInSidebar($0) }.count
    }

    // MARK: Search and conversations

    func setFindsRelatedMail(_ isOn: Bool) {
        guard let accountID = scope.sourceID?.accountID else { return }
        findsRelatedMail = isOn
        relatedConsentStore.setAutoLoadEnabled(isOn, accountID: accountID)
    }

    /// Whether the account can search the text inside attachments here (ADR-0078).
    var supportsAttachmentSearch: Bool {
        scope.backend?.extendedCapabilities.contains(.localAttachmentIndex) ?? false
    }

    func setSearchesAttachments(_ isOn: Bool) {
        guard let accountID = scope.sourceID?.accountID else { return }
        searchesAttachments = isOn
        attachmentConsentStore.setEnabled(isOn, accountID: accountID)
    }

    /// Reads the attachments on this device again, or forgets their text.
    func changeAttachmentIndex(rebuilding: Bool) async {
        guard let backend = scope.backend, !isChangingAttachmentIndex else { return }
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

    // MARK: Storage

    /// Everything Brev stores on this device for the account.
    var totalBytes: Int64? {
        breakdown.map { $0.totalBytes + (health?.localSearchIndexMetrics?.databaseBytes ?? 0) }
    }

    var canRunActions: Bool {
        MailStorageActionAvailability.canRun(
            hasRepairService: scope.backend?.extensionService(SyncHealthRepairing.self) != nil,
            hasSourceID: scope.sourceID != nil,
            isActionRunning: activeAction != nil,
            syncHealthState: health?.state,
            indexStatus: health?.indexStatus
        )
    }

    func run(_ action: MailStorageRepairAction) async {
        guard let backend = scope.backend,
              let sourceID = scope.sourceID,
              let repair = backend.extensionService(SyncHealthRepairing.self),
              activeAction == nil
        else { return }
        activeAction = action
        actionNote = nil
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
                case .applyRetentionAfterDownload:
                    try await applyRetention(backend: backend, sourceID: sourceID)
                }
            }
            actionNote = Note(message: String(localized: "The mail is downloaded.", bundle: .module))
            await measure()
        } catch {
            actionNote = Note(
                message: String(localized: "The download stopped: \(error.localizedDescription)", bundle: .module),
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

    func dismissChoiceNote() { choiceNote = nil }
    func dismissActionNote() { actionNote = nil }
}
