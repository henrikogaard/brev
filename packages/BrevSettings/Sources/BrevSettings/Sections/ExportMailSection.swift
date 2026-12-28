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
import UniformTypeIdentifiers

/// Saves every message of a folder, with attachments, as files.
struct ExportMailSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var accountID: BrevAccount.ID?
    @State private var exportMailboxes: [Mailbox] = []
    @State private var exportMailboxAccountID: BrevAccount.ID?
    @State private var exportMailboxID: Mailbox.ID?
    @State private var exportFolders: [Folder] = []
    @State private var exportFolderID: Folder.ID?
    @State private var loadedExportSourceID: MailSourceID?
    @State private var isLoadingExportFolders = false
    @State private var exportFolderError: String?
    @State private var exportReloadRevision = 0

    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let exportController: MailFolderExportController

    #if os(iOS)
    @State private var isChoosingExportFolder = false
    @State private var mobileExportRequest: MobileExportRequest?

    private struct MobileExportRequest: Sendable {
        let id = UUID()
        let exporter: MailFolderExporter
        let title: String
        let folderName: String
        let format: MailFolderExportFormat
        let sessionToken: MailFolderExportSessionToken
    }
    #endif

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

    private struct LoadKey: Equatable {
        let account: MailStorageReloadKey
        let revision: Int
    }

    var body: some View {
        #if os(iOS)
        let pickerRequest = mobileExportRequest
        #endif
        SectionScaffold(title: SettingsSubpage.exportMail.title) {
            SettingsGroupStack {
                SettingsAccountPickerGroup(accounts: accounts, selection: $accountID)
                exportGroup
                SettingsFootnote(String(
                    localized: "The files are written on this device. Brev may download messages from your mail service to get the originals.",
                    bundle: .module
                ), endsPage: true)
            }
        }
        .task(id: LoadKey(
            account: MailStorageReloadKey(accountID: accountID, backend: backend), revision: exportReloadRevision
        )) {
            await loadExportMailboxes()
        }
        .task(id: selectedExportSourceID) { await loadExportFolders() }
        #if os(iOS)
            .onChange(of: accounts.map(\.id)) { previous, current in
                guard !Set(previous).isSubset(of: Set(current)) else { return }
                mobileExportRequest = nil
                isChoosingExportFolder = false
            }
            .fileImporter(isPresented: $isChoosingExportFolder, allowedContentTypes: [.folder]) { result in
                guard let request = pickerRequest, mobileExportRequest?.id == request.id else { return }
                mobileExportRequest = nil
                let directory: URL
                switch result {
                case .success(let url): directory = url
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        exportController.reportSelectionFailure(error.localizedDescription, sourceTitle: request.title)
                    }
                    return
                }
                let target = request.format == .mbox
                    ? MailFolderExporter.availableArchiveURL(in: directory, folderName: request.folderName) : directory
                exportController.start(request.exporter, to: target, format: request.format, sourceTitle: request.title,
                                       replacingExistingFile: false, accessing: directory, sessionToken: request.sessionToken)
            }
        #endif
    }

    private var exportGroup: some View {
        SettingsGroup(subtitle: String(
            localized: "Save the entire folder, including attachments. EML files are grouped in a new folder.",
            bundle: .module
        )) {
            if exportMailboxes.count > 1 {
                SettingsPickerRow(title: String(localized: "Mailbox", bundle: .module), selection: $exportMailboxID) {
                    ForEach(exportMailboxes) { mailbox in
                        Text(AccountMailboxSelectionPresentation.title(of: mailbox)).tag(Mailbox.ID?.some(mailbox.id))
                    }
                }
            }
            SettingsPickerRow(title: String(localized: "Source folder", bundle: .module), selection: $exportFolderID) {
                Text("Select folder…", bundle: .module).tag(Folder.ID?.none)
                let aliases = FolderAliasPreferencesStorage.load()
                ForEach(exportFolders) { folder in
                    Text(folder.sidebarName(in: loadedExportSourceID, aliases: aliases)).tag(Folder.ID?.some(folder.id))
                }
            }
            .disabled(exportFolders.isEmpty || isLoadingExportFolders)
            folderStatus
            SettingsButtonRow {
                SettingsButton("Export as MBOX…", bundle: .module) { startExportMBOX() }
                SettingsButton("Export as EML…", bundle: .module) { startExportEML() }
            }
            .disabled(!canExport)
        }
    }

    @ViewBuilder
    private var folderStatus: some View {
        if isLoadingExportFolders {
            SettingsProgressRow(String(localized: "Loading folders…", bundle: .module))
        } else if let exportFolderError {
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: exportFolderError, tone: .warning)
            SettingsButton(String(localized: "Retry", bundle: .module)) { exportReloadRevision &+= 1 }
        } else if let backend, !backend.extendedCapabilities.contains(.rawMessageBytes) {
            SettingsEmptyRow(String(
                localized: "This account does not provide original message source for export.", bundle: .module
            ))
        } else if backend == nil {
            SettingsEmptyRow(String(localized: "Sign in to an account to export mail.", bundle: .module))
        }
    }

    private var canExport: Bool {
        exportRequest != nil && !exportController.isRunning && !isLoadingExportFolders
    }

    private var selectedExportSourceID: MailSourceID? {
        guard let accountID, let exportMailboxID else { return nil }
        return MailSourceID(accountID: accountID, mailboxID: exportMailboxID)
    }

    private var exportRequest: (exporter: MailFolderExporter, title: String, folder: Folder,
                                sessionToken: MailFolderExportSessionToken)? {
        guard let source = selectedExportSourceID, loadedExportSourceID == source,
              let folder = exportFolders.first(where: { $0.id == exportFolderID }),
              let backend, backend.extendedCapabilities.contains(.rawMessageBytes) else { return nil }
        let mailbox = exportMailboxes.first { $0.id == source.mailboxID }
        let title = "\(folder.name) · \(mailbox?.displayName ?? backend.account.emailAddress)"
        return (
            MailFolderExporter(backend: backend, sourceID: source, folder: folder),
            title,
            folder,
            exportController.sessionToken
        )
    }

    private func loadExportMailboxes() async {
        let preferred = exportMailboxAccountID == accountID ? exportMailboxID : nil
        exportMailboxes = []
        exportMailboxID = nil
        exportFolders = []
        exportFolderID = nil
        loadedExportSourceID = nil
        exportFolderError = nil
        isLoadingExportFolders = true
        guard let backend else {
            isLoadingExportFolders = false
            return
        }
        do {
            let mailboxes = try await backend.mailboxes()
            let current = try await backend.currentMailbox()
            guard !Task.isCancelled else { return }
            exportMailboxes = mailboxes
            exportMailboxAccountID = accountID
            exportMailboxID = mailboxes.first { $0.id == preferred }?.id
                ?? mailboxes.first { $0.id == current.id }?.id ?? mailboxes.first?.id
            if exportMailboxID == nil {
                exportFolderError = String(localized: "No mailboxes are available for this account.", bundle: .module)
            }
        } catch {
            guard !Task.isCancelled else { return }
            exportFolderError = error.localizedDescription
        }
        isLoadingExportFolders = false
    }

    private func loadExportFolders() async {
        guard !Task.isCancelled else { return }
        exportFolders = []
        exportFolderID = nil
        loadedExportSourceID = nil
        guard let source = selectedExportSourceID, let backend else { return }
        isLoadingExportFolders = true
        exportFolderError = nil
        do {
            let loaded = try await backend.folders(in: source)
            guard !Task.isCancelled else { return }
            exportFolders = loaded
            loadedExportSourceID = source
            if loaded.isEmpty {
                exportFolderError = String(localized: "No folders are available in this mailbox.", bundle: .module)
            }
        } catch {
            guard !Task.isCancelled else { return }
            exportFolderError = error.localizedDescription
        }
        isLoadingExportFolders = false
    }

    // MARK: - Export

    private func startExportMBOX() {
        #if os(macOS)
        guard canExport, let request = exportRequest else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "exportAsMbox.action", bundle: .module)
        panel.message = String(localized: "Export every message from \(request.title).", bundle: .module)
        panel.nameFieldStringValue = MailFolderExporter.suggestedArchiveName(for: request.folder.name)
        panel.allowedContentTypes = [.mboxArchive]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportController.start(
            request.exporter,
            to: url,
            format: .mbox,
            sourceTitle: request.title,
            sessionToken: request.sessionToken
        )
        #elseif os(iOS)
        chooseMobileExportFolder(format: .mbox)
        #endif
    }

    private func startExportEML() {
        #if os(macOS)
        guard canExport, let request = exportRequest else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Destination Folder for EML Files", bundle: .module)
        panel.message = String(
            localized: "A new folder will contain the exported messages from \(request.title).",
            bundle: .module
        )
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportController.start(
            request.exporter,
            to: url,
            format: .emlDirectory,
            sourceTitle: request.title,
            sessionToken: request.sessionToken
        )
        #elseif os(iOS)
        chooseMobileExportFolder(format: .emlDirectory)
        #endif
    }

    #if os(iOS)
    private func chooseMobileExportFolder(format: MailFolderExportFormat) {
        guard canExport, let request = exportRequest else { return }
        mobileExportRequest = MobileExportRequest(exporter: request.exporter, title: request.title,
                                                  folderName: request.folder.name, format: format,
                                                  sessionToken: request.sessionToken)
        isChoosingExportFolder = true
    }
    #endif
}

#if os(macOS)
private extension UTType {
    static let mboxArchive = UTType(filenameExtension: "mbox") ?? .data
}
#endif
