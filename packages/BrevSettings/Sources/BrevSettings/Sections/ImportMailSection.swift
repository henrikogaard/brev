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
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI
import UniformTypeIdentifiers

/// Adds the messages of an MBOX file or a Maildir folder to a folder of an account.
struct ImportMailSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var accountID: BrevAccount.ID?
    @State private var folders: [Folder] = []
    @State private var sourceID: MailSourceID?
    @State private var isLoadingFolders = false
    @State private var folderError: String?
    @State private var importState: ImportState = .idle
    @State private var destination: ImportDestination = .newFolder
    @State private var selectedFolderID: Folder.ID?

    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    /// Brev does one of the two at a time.
    private let exportController: MailFolderExportController

    private enum ImportState: Equatable {
        case idle
        case parsing
        case importing(current: Int, total: Int?)
        case completed(count: Int, errors: [String])
        case failed(String)
    }

    private enum ImportDestination: String, CaseIterable, Identifiable {
        case newFolder
        case mergeExisting

        var id: String { rawValue }
        var title: String {
            switch self {
            case .newFolder: return String(localized: "Create new folder", bundle: .module)
            case .mergeExisting: return String(localized: "Merge into existing folder", bundle: .module)
            }
        }
    }

    init(
        accounts: [BrevAccount],
        initialAccountID: BrevAccount.ID? = nil,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?,
        exportController: MailFolderExportController
    ) {
        self.accounts = accounts
        self.backendProvider = backendProvider
        self.exportController = exportController
        _accountID = State(initialValue: SettingsAccountPickerGroup.initialSelection(initialAccountID, among: accounts))
    }

    private var backend: (any MailBackend)? { accountID.flatMap(backendProvider) }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.importMail.title) {
            SettingsGroupStack {
                SettingsAccountPickerGroup(accounts: accounts, selection: $accountID)
                    .disabled(isImporting)
                importGroup
                SettingsFootnote(String(
                    localized: "Brev reads the files on this Mac. The messages are then added to the account, and most mail services copy them to their server.",
                    bundle: .module
                ), endsPage: true)
            }
        }
        .task(id: MailStorageReloadKey(accountID: accountID, backend: backend)) { await loadFolders() }
    }

    private var importGroup: some View {
        SettingsGroup {
            SettingsPickerRow(title: String(localized: "Destination", bundle: .module), selection: $destination) {
                ForEach(ImportDestination.allCases) { Text($0.title).tag($0) }
            }
            if destination == .mergeExisting {
                SettingsPickerRow(
                    title: String(localized: "Target folder", bundle: .module), selection: $selectedFolderID
                ) {
                    Text("Select folder…", bundle: .module).tag(Folder.ID?.none)
                    let aliases = FolderAliasPreferencesStorage.load()
                    ForEach(folders) { folder in
                        Text(folder.sidebarName(in: sourceID, aliases: aliases)).tag(Folder.ID?.some(folder.id))
                    }
                }
                .disabled(folders.isEmpty)
                folderStatus
            }
            SettingsButtonRow {
                SettingsButton(String(localized: "Import MBOX File…", bundle: .module), action: chooseMBOXFile)
                SettingsButton(String(localized: "Import Maildir Folder…", bundle: .module), action: chooseMaildirFolder)
            }
            .disabled(!canImport)
            if let unavailableReason {
                SettingsEmptyRow(unavailableReason)
            }
            importProgressView
        }
    }

    private var unavailableReason: String? {
        guard let backend else { return String(localized: "Sign in to an account to import mail.", bundle: .module) }
        guard backend.extensionService(MailImporting.self) == nil else { return nil }
        return String(localized: "Mail import is not supported by this account yet.", bundle: .module)
    }

    @ViewBuilder
    private var folderStatus: some View {
        switch ImportExportFolderLoadPresentation.status(
            hasBackend: backend != nil,
            isLoading: isLoadingFolders,
            folderCount: folders.count,
            errorMessage: folderError
        ) {
        case .ready:
            EmptyView()
        case .loading:
            SettingsProgressRow(String(localized: "Loading folders…", bundle: .module))
        case .failed(let message):
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: message, tone: .warning)
        case .unavailable(let message):
            SettingsEmptyRow(message)
        }
    }

    @ViewBuilder
    private var importProgressView: some View {
        switch importState {
        case .idle:
            EmptyView()
        case .parsing:
            SettingsProgressRow(String(localized: "Parsing file…", bundle: .module))
        case .importing(let current, let total):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if let total {
                    ProgressView(value: Double(current), total: Double(total))
                        .tint(theme.accent.color)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(total.map { String(localized: "Importing \(current) of \($0)…", bundle: .module) } ?? String(
                    localized: "Importing \(current) messages…",
                    bundle: .module
                ))
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            }
        case .completed(let count, let errors):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                SettingsInfoCallout(
                    symbolName: "checkmark.circle",
                    message: String(localized: "Imported \(count) messages.", bundle: .module),
                    tone: .success
                )
                if !errors.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: String(localized: "\(errors.count) parse errors encountered.", bundle: .module),
                        tone: .warning
                    )
                }
            }
        case .failed(let reason):
            SettingsInfoCallout(
                symbolName: "xmark.circle",
                message: String(localized: "Import failed: \(reason)", bundle: .module),
                tone: .warning
            )
        }
    }

    private var isImporting: Bool {
        switch importState {
        case .parsing, .importing: true
        default: false
        }
    }

    private var canImport: Bool {
        !isImporting && !exportController.isRunning && !isLoadingFolders
            && backend?.extensionService(MailImporting.self) != nil
    }

    private func loadFolders() async {
        folders = []
        selectedFolderID = nil
        sourceID = nil
        folderError = nil
        guard let backend else { return }
        isLoadingFolders = true
        defer { isLoadingFolders = false }
        do {
            let source = try await backend.sourceID(for: backend.currentMailbox())
            let loaded = try await backend.folders(in: source)
            guard !Task.isCancelled else { return }
            sourceID = source
            folders = loaded
        } catch {
            guard !Task.isCancelled else { return }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            folderError = message.isEmpty ? String(localized: "Unknown error", bundle: .module) : message
        }
    }

    // MARK: - Import

    private func chooseMBOXFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select MBOX File", bundle: .module)
        panel.allowedContentTypes = [UTType.data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await performMBOXImport(url: url) }
    }

    private func chooseMaildirFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Maildir Folder", bundle: .module)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await performMaildirImport(url: url) }
    }

    private func performMBOXImport(url: URL) async {
        importState = .parsing
        let parser = MBOXParser()
        await importStreaming(sourceName: "file") { batchSize, onBatch in
            try await parser.parseBatches(
                contentsOf: url,
                batchSize: batchSize,
                onBatch: onBatch
            )
        }
    }

    private func performMaildirImport(url: URL) async {
        importState = .parsing
        let reader = MaildirReader()
        await importStreaming(sourceName: "Maildir") { batchSize, onBatch in
            try await reader.readBatches(
                contentsOf: url,
                batchSize: batchSize,
                onBatch: onBatch
            )
        }
    }

    private func importStreaming(
        sourceName: String,
        readBatches: (
            _ batchSize: Int,
            _ onBatch: @escaping ([ImportedMessage]) async throws -> Void
        ) async throws -> MailImportStreamSummary
    ) async {
        do {
            var importTarget: (importer: any MailImporting, folder: Folder)?
            var importedCount = 0
            var importErrors: [String] = []

            importState = .importing(current: 0, total: nil)
            let parseSummary = try await readBatches(100) { batch in
                if importTarget == nil {
                    importTarget = try await resolveImportTarget()
                }
                guard let target = importTarget else {
                    throw ImportExportOperationError.noImportTarget
                }

                let summary = try await target.importer.importMessages(batch, into: target.folder)
                importedCount += summary.importedCount
                importErrors.append(contentsOf: summary.errors)
                importState = .importing(current: importedCount, total: nil)
            }

            guard parseSummary.messageCount > 0 else {
                importState = .failed(String(localized: "No messages found in \(sourceName).", bundle: .module))
                return
            }

            importState = .completed(
                count: importedCount,
                errors: parseSummary.parseErrors + importErrors
            )
        } catch {
            importState = .failed(error.localizedDescription)
        }
    }

    private func resolveImportTarget() async throws -> (importer: any MailImporting, folder: Folder) {
        guard let backend else {
            throw ImportExportOperationError.noSignedInAccount
        }
        guard let importer = backend.extensionService(MailImporting.self) else {
            throw ImportExportOperationError.importNotSupported
        }

        if destination == .newFolder {
            let timestamp = DateFormatter.localizedString(
                from: Date(),
                dateStyle: .short,
                timeStyle: .short
            )
            let folder = try await backend.createFolder(
                name: String(localized: "Imported \(timestamp)", bundle: .module),
                parentID: nil
            )
            return (importer, folder)
        }

        guard let targetID = selectedFolderID,
              let target = folders.first(where: { $0.id == targetID }) else {
            throw ImportExportOperationError.noDestinationFolder
        }
        return (importer, target)
    }
}

private enum ImportExportOperationError: Error, LocalizedError {
    case noSignedInAccount
    case importNotSupported
    case noDestinationFolder
    case noImportTarget

    var errorDescription: String? {
        switch self {
        case .noSignedInAccount:
            String(localized: "No account is signed in.", bundle: .module)
        case .importNotSupported:
            String(localized: "This account does not support importing messages yet.", bundle: .module)
        case .noDestinationFolder:
            String(localized: "Select a destination folder.", bundle: .module)
        case .noImportTarget:
            String(localized: "Import destination could not be prepared.", bundle: .module)
        }
    }
}
#endif
