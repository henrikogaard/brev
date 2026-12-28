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

/// The page behind Advanced on the Storage page: the download that makes older
/// mail searchable, what each account takes up, and downloading it all again.
struct StorageDetailsSection: View {
    @State private var model: MailStorageModel
    @State private var accountID: BrevAccount.ID?
    @State private var isConfirmingReset = false

    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let settingsStore: SettingsPersistenceStore
    private let backgroundIndexing: BackgroundIndexingStatusModel?

    /// Creates the page.
    /// - Parameters:
    ///   - accounts: The accounts to choose between.
    ///   - initialAccountID: The one that is shown first.
    ///   - localBackend: The mail that only exists on this device (ADR-0077).
    ///   - backgroundIndexing: How the download for search is going.
    init(
        accounts: [BrevAccount],
        initialAccountID: BrevAccount.ID? = nil,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?,
        settingsStore: SettingsPersistenceStore,
        localBackend: LocalMailBackend? = nil,
        backgroundIndexing: BackgroundIndexingStatusModel? = nil
    ) {
        self.accounts = accounts
        self.backendProvider = backendProvider
        self.settingsStore = settingsStore
        self.backgroundIndexing = backgroundIndexing
        _accountID = State(initialValue: SettingsAccountPickerGroup.initialSelection(initialAccountID, among: accounts))
        _model = State(initialValue: MailStorageModel(settingsStore: settingsStore, localBackend: localBackend))
    }

    static let storedTitle = settingsText(
        mac: String(localized: "On this Mac", bundle: .module), phone: String(localized: "On this device", bundle: .module)
    )
    static let downloadTitle = String(localized: "Download All Mail Now", bundle: .module)
    static let resetTitle = String(localized: "Delete and Download Again…", bundle: .module)
    private static let measuring = String(localized: "Measuring…", bundle: .module)

    private var account: BrevAccount? { accounts.first { $0.id == accountID } ?? accounts.first }

    var body: some View {
        let backend = account.flatMap { backendProvider($0.id) }
        SectionScaffold(title: SettingsSubpage.storageDetails.title) {
            SettingsGroupStack {
                RecentMailSearchGroup(settingsStore: settingsStore, statusModel: backgroundIndexing)
                SettingsAccountPickerGroup(accounts: accounts, selection: $accountID)
                if account != nil { storedGroup }
                localFoldersGroup
            }
        }
        .task(id: MailStorageReloadKey(accountID: account?.id, backend: backend)) {
            await model.open(account, backend: backend)
        }
        .settingsConfirmation(
            String(localized: "Delete the mail on this device and download it again?", bundle: .module),
            message: resetExplanation,
            confirm: String(localized: "Delete and Download", bundle: .module),
            isPresented: $isConfirmingReset
        ) { Task { await model.run(.resetAndRedownload) } }
    }

    // MARK: - What is stored

    private var storedGroup: some View {
        SettingsListGroup(
            title: Self.storedTitle,
            note: model.totalBytes.map(MailStorageInfo.formattedSize) ?? ""
        ) {
            ForEach(parts, id: \.part) { item in
                SettingsValueRow(
                    title: item.part.title,
                    subtitle: item.part == .searchIndex ? searchIndexNote : "",
                    value: item.bytes.map(MailStorageInfo.formattedSize) ?? Self.measuring
                ) {
                    if item.part == .attachmentText { attachmentMenu(named: item.part.title) }
                }
            }
            if model.supportsAttachmentSearch, hasOwnAttachmentChoice {
                SettingsToggleRow(
                    title: StorageSection.attachmentTitle,
                    subtitle: String(localized: "For this account only.", bundle: .module),
                    isOn: Binding(get: { model.searchesAttachments }, set: { model.setSearchesAttachments($0) })
                )
            }
            if let status = model.status {
                BrevInlineStatus(
                    message: status.message,
                    tone: status.isProblem ? .danger : .info,
                    onDismiss: model.activeAction == nil ? { model.dismissNote() } : nil,
                    lineLimit: nil
                )
                .settingsStatusPlacement()
            }
        } actions: {
            // An iPhone path is not something anyone can open.
            #if os(macOS)
            if let account, let folder = MailStorageInfo.accountDirectory(accountID: account.id) {
                SettingsButton(String(localized: "Show in Finder", bundle: .module)) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }
            #endif
            if model.canDownloadAgain {
                SettingsButton(Self.downloadTitle) { Task { await model.run(.downloadAllMail) } }
                    .disabled(!model.canRunActions)
                SettingsButtonSpacer()
                SettingsButton(Self.resetTitle, style: settingsDestructiveStyle) { isConfirmingReset = true }
                    .disabled(!model.canRunActions)
            }
        }
    }

    /// The switch on the page above this one covers every account, so a single account needs none here.
    private var hasOwnAttachmentChoice: Bool {
        accounts.count { backendProvider($0.id)?.extendedCapabilities.contains(.localAttachmentIndex) ?? false } > 1
    }

    private func attachmentMenu(named title: String) -> some View {
        BrevOverflowMenu(label: String(localized: "Actions for \(title)", bundle: .module)) {
            Button(String(localized: "Read Again", bundle: .module), systemImage: "arrow.clockwise") {
                Task { await model.changeAttachmentIndex(rebuilding: true) }
            }
            Button(String(localized: "Delete", bundle: .module), systemImage: "trash", role: .destructive) {
                Task { await model.changeAttachmentIndex(rebuilding: false) }
            }
        }
        .disabled(model.isChangingAttachmentIndex)
    }

    /// The parts that take up room, or that are still measured.
    private var parts: [(part: MailStoragePart, bytes: Int64?)] {
        let breakdown = model.breakdown
        let index = model.health?.localSearchIndexMetrics
        var parts: [(MailStoragePart, Int64?)] = [
            (.messages, breakdown?.cacheBytes),
            (.drafts, breakdown?.draftStagingBytes),
            (.waiting, breakdown?.offlineMetadataBytes),
        ]
        if let index { parts.append((.searchIndex, index.databaseBytes)) }
        if model.supportsAttachmentSearch {
            parts.append((.attachmentText, model.attachmentIndexBytes.map(Int64.init)))
        }
        return parts.filter { $0.1 != 0 || $0.0 == .messages }
    }

    private var searchIndexNote: String {
        guard let count = model.health?.localSearchIndexMetrics?.indexedHeaderCount else { return "" }
        return String(localized: "Search finds \(count) messages.", bundle: .module)
    }

    @ViewBuilder
    private var localFoldersGroup: some View {
        if let bytes = model.localFoldersBytes, bytes > 0 {
            SettingsGroup {
                SettingsValueRow(
                    title: String(localized: "Local folders", bundle: .module),
                    subtitle: String(localized: "Only on this device. Brev never removes this mail.", bundle: .module),
                    value: MailStorageInfo.formattedSize(bytes)
                )
            }
        }
    }

    // MARK: - Downloading it again

    private var resetExplanation: String {
        let size = model.totalBytes.map(MailStorageInfo.formattedSize)
            ?? String(localized: "All stored mail", bundle: .module)
        return String(
            localized: "\(size) is deleted, with drafts and changes that haven't reached the server. Mail on the server, your accounts and your settings stay as they are.",
            bundle: .module
        )
    }
}
