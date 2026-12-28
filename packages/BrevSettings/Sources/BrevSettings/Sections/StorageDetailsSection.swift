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

#if os(macOS)
import AppKit
#endif
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// What is stored for each account and the tools that build it again: background
/// indexing, the search index, and downloading or resetting local mail.
struct StorageDetailsSection: View {
    @State private var accountID: BrevAccount.ID?
    @State private var breakdown: MailStorageBreakdown?
    @State private var localFolderBytes: Int64?
    @State private var attachmentIndexBytes: Int?
    @State private var isChangingAttachmentIndex = false
    @State private var storageURL: URL?
    @State private var sourceID: MailSourceID?
    @State private var syncHealth: AccountSyncHealth?
    @State private var activeAction: MailStorageRepairAction?
    @State private var statusMessage: String?
    @State private var isAskingToReset = false
    @State private var syncHealthPollingTask: Task<Void, Never>?

    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let settingsStore: SettingsPersistenceStore
    /// Mail that exists only on this device (ADR-0077).
    private let localBackend: LocalMailBackend?
    private let backgroundIndexingModel: BackgroundIndexingStatusModel?

    init(
        accounts: [BrevAccount],
        initialAccountID: BrevAccount.ID? = nil,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?,
        settingsStore: SettingsPersistenceStore,
        localBackend: LocalMailBackend? = nil,
        backgroundIndexingModel: BackgroundIndexingStatusModel? = nil
    ) {
        self.accounts = accounts
        self.backendProvider = backendProvider
        self.settingsStore = settingsStore
        self.localBackend = localBackend
        self.backgroundIndexingModel = backgroundIndexingModel
        _accountID = State(initialValue: SettingsAccountPickerGroup.initialSelection(initialAccountID, among: accounts))
    }

    private var account: BrevAccount? { accounts.first { $0.id == accountID } ?? accounts.first }
    private var backend: (any MailBackend)? { account.flatMap { backendProvider($0.id) } }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.storageDetails.title) {
            SettingsGroupStack {
                BackgroundIndexingSettingsGroup(settingsStore: settingsStore, statusModel: backgroundIndexingModel)
                if account == nil {
                    SettingsFootnote(String(
                        localized: "Add or select an account to inspect local mail storage.", bundle: .module
                    ))
                } else {
                    SettingsAccountPickerGroup(accounts: accounts, selection: $accountID)
                    storedGroup
                    indexGroup
                    rebuildGroup
                }
                if localBackend != nil { localFoldersGroup }
            }
        }
        .task(id: MailStorageReloadKey(accountID: account?.id, backend: backend)) { await reload() }
        .onDisappear { stopSyncHealthPolling() }
        .alert(resetQuestion.title, isPresented: $isAskingToReset) {
            Button(resetQuestion.confirmTitle, role: .destructive) {
                Task { await run(.resetAndRedownload) }
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(resetQuestion.message)
        }
    }

    // MARK: - What is stored

    private var storedGroup: some View {
        SettingsGroup(title: String(localized: "Local data", bundle: .module)) {
            if let breakdown {
                ForEach(MailStoragePresentation.rows(for: breakdown, indexMetrics: indexMetrics), id: \.title) { row in
                    SettingsValueRow(title: row.title, value: "\(row.value) · \(row.detail)")
                }
            } else {
                SettingsEmptyRow(String(localized: "Calculating...", bundle: .module))
            }
            // An iPhone path is not something anyone can open.
            #if os(macOS)
            if let storageURL {
                SettingsButton(String(localized: "Reveal Cache in Finder", bundle: .module)) {
                    NSWorkspace.shared.activateFileViewerSelecting([storageURL])
                }
            }
            #endif
        }
    }

    private var localFoldersGroup: some View {
        SettingsGroup(subtitle: String(
            localized: "Not a cache. Cleared only when you delete a local folder.", bundle: .module
        )) {
            SettingsValueRow(
                title: String(localized: "Local folders", bundle: .module),
                value: localFolderBytes.map(MailStorageInfo.formattedSize)
                    ?? String(localized: "Calculating...", bundle: .module)
            )
        }
    }

    private var indexMetrics: LocalSearchIndexMetrics? { syncHealth?.localSearchIndexMetrics }

    // MARK: - Search index

    private var indexGroup: some View {
        SettingsGroup(title: String(localized: "Search index", bundle: .module)) {
            SettingsInfoCallout(
                symbolName: "doc.text.magnifyingglass",
                message: MailStoragePresentation.indexSummary(for: syncHealth),
                tone: indexTone
            )
            if supportsAttachmentIndex {
                SettingsValueRow(
                    title: String(localized: "Attachment index", bundle: .module),
                    value: attachmentIndexBytes.map { MailStorageInfo.formattedSize(Int64($0)) }
                        ?? String(localized: "Calculating...", bundle: .module)
                )
                SettingsButtonRow {
                    SettingsButton(String(localized: "Rebuild", bundle: .module)) {
                        Task { await changeAttachmentIndex(rebuild: true) }
                    }
                    SettingsButton(String(localized: "Remove", bundle: .module), style: .destructive) {
                        Task { await changeAttachmentIndex(rebuild: false) }
                    }
                }
                .disabled(isChangingAttachmentIndex)
            }
        }
    }

    /// Whether the account's backend can index attachment text on this device (ADR-0078).
    private var supportsAttachmentIndex: Bool {
        backend?.extendedCapabilities.contains(.localAttachmentIndex) ?? false
    }

    private var indexTone: SettingsCalloutTone {
        switch syncHealth?.indexStatus {
        case .ready: .success
        case .failed: .warning
        case .notBuilt, .rebuilding, .none: .info
        }
    }

    /// Removing clears every indexed row; rebuilding reads the cached mail again.
    private func changeAttachmentIndex(rebuild: Bool) async {
        guard let backend, !isChangingAttachmentIndex else { return }
        isChangingAttachmentIndex = true
        defer { isChangingAttachmentIndex = false }
        if rebuild {
            await backend.rebuildAttachmentIndex()
            statusMessage = String(localized: "Rebuilding the attachment index from cached mail.", bundle: .module)
        } else {
            await backend.removeAttachmentIndex()
            BackgroundIndexingProgressStore(defaults: settingsStore.defaults)
                .clearAttachmentProgress(accountID: backend.account.id)
            postAttachmentIndexInvalidation(accountID: backend.account.id)
            statusMessage = String(localized: "Removed the attachment index.", bundle: .module)
        }
        attachmentIndexBytes = await backend.attachmentIndexBytes()
    }

    private func postAttachmentIndexInvalidation(accountID: BrevAccount.ID) {
        NotificationCenter.default.post(
            name: .brevBackgroundAttachmentIndexDidInvalidate, object: nil, userInfo: ["accountID": accountID]
        )
    }

    // MARK: - Download and reset

    private var rebuildGroup: some View {
        SettingsGroup(
            title: String(localized: "Build again", bundle: .module),
            subtitle: String(
                localized: "Rebuild local mail data without changing server mail, accounts, credentials, or settings.",
                bundle: .module
            )
        ) {
            SettingsButtonRow {
                SettingsButton(MailStoragePresentation.actionTitle(
                    for: .downloadAllMail, isRunning: activeAction == .downloadAllMail
                )) {
                    Task { await run(.downloadAllMail) }
                }
                SettingsButton(
                    MailStoragePresentation.actionTitle(
                        for: .resetAndRedownload, isRunning: activeAction == .resetAndRedownload
                    ),
                    style: .destructive
                ) {
                    isAskingToReset = true
                }
            }
            .disabled(!canRunActions)
            if let statusMessage {
                SettingsInfoCallout(symbolName: "info.circle", message: statusMessage, tone: .info)
            }
        }
    }

    private var resetQuestion: MailStorageResetConfirmationPresentation {
        MailStoragePresentation.resetConfirmation(breakdown: breakdown, indexMetrics: indexMetrics)
    }

    private var canRunActions: Bool {
        MailStorageActionAvailability.canRun(
            hasRepairService: backend?.extensionService(SyncHealthRepairing.self) != nil,
            hasSourceID: sourceID != nil,
            isActionRunning: activeAction != nil,
            syncHealthState: syncHealth?.state,
            indexStatus: syncHealth?.indexStatus
        )
    }

    private func run(_ action: MailStorageRepairAction) async {
        guard let backend,
              let sourceID,
              let repair = backend.extensionService(SyncHealthRepairing.self),
              activeAction == nil
        else { return }
        activeAction = action
        statusMessage = nil
        startSyncHealthPolling()
        defer {
            stopSyncHealthPolling()
            activeAction = nil
        }
        do {
            for step in MailStorageRepairPlan.steps(for: action) {
                switch step {
                case .resetLocalCacheAndIndex:
                    try await repair.resetLocalCacheAndIndex(for: sourceID)
                    BackgroundIndexingProgressStore(defaults: settingsStore.defaults)
                        .clear(accountID: backend.account.id)
                    postAttachmentIndexInvalidation(accountID: backend.account.id)
                case .rebuildSearchIndex:
                    try await repair.rebuildSearchIndex(for: sourceID)
                }
            }
            // The mail window removes what is older than the person keeps, except pinned messages.
            NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
            statusMessage = action == .downloadAllMail
                ? String(localized: "Downloaded and indexed local mail.", bundle: .module)
                : String(localized: "Reset and rebuilt local mail data.", bundle: .module)
            await reload()
        } catch {
            statusMessage = String(localized: "Storage action failed: \(error.localizedDescription)", bundle: .module)
            await loadSyncHealth()
        }
    }

    // MARK: - Loading

    private func reload() async {
        sourceID = nil
        syncHealth = nil
        if let localBackend {
            localFolderBytes = try? await localBackend.size()
        }
        attachmentIndexBytes = supportsAttachmentIndex ? await backend?.attachmentIndexBytes() : nil
        guard let account else {
            breakdown = nil
            storageURL = nil
            return
        }
        storageURL = MailStorageInfo.accountDirectory(accountID: account.id)
        let accountID = account.id
        breakdown = await Task.detached { MailStorageInfo.storageBreakdown(accountID: accountID) }.value
        await loadSyncHealth()
    }

    private func loadSyncHealth() async {
        guard let backend else {
            sourceID = nil
            syncHealth = nil
            return
        }
        do {
            let sourceID = try await backend.sourceID(for: backend.currentMailbox())
            self.sourceID = sourceID
            syncHealth = await backend.extensionService(SyncHealthReporting.self)?.syncHealth(for: sourceID)
            statusMessage = MailStorageSyncHealthLoadPolicy.statusMessageAfterSuccessfulLoad(current: statusMessage)
        } catch {
            let failure = MailStorageSyncHealthLoadPolicy.failure(for: error)
            sourceID = failure.sourceID
            syncHealth = failure.syncHealth
            statusMessage = failure.statusMessage
        }
    }

    private func startSyncHealthPolling() {
        syncHealthPollingTask?.cancel()
        syncHealthPollingTask = Task {
            while !Task.isCancelled {
                await loadSyncHealth()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func stopSyncHealthPolling() {
        syncHealthPollingTask?.cancel()
        syncHealthPollingTask = nil
    }
}
