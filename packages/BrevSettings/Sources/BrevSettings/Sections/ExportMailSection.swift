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
import BrevDesign
import BrevThemes
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Saves every message of a folder, with attachments, as files.
struct ExportMailSection: View {
    @State private var list = SettingsFolderList()
    @State private var selection: MailSourceID?
    @State private var folderID: Folder.ID?
    #if os(iOS)
    @State private var isChoosingDestination = false
    /// What was asked for when the picker opened; the page may show another
    /// mailbox by the time it closes.
    @State private var pickedRequest: Request?
    #endif

    private let mailboxes: [SettingsMailbox]
    private let hasAccounts: Bool
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let controller: MailFolderExportController
    /// Another job works with the same mail.
    private let isBlocked: Bool

    /// Creates the page.
    /// - Parameters:
    ///   - mailboxes: The mailboxes to choose between.
    ///   - hasAccounts: Whether there are accounts, also before their mailboxes are loaded.
    ///   - initialSourceID: The one that is chosen first.
    ///   - controller: Runs an export also after the page is left.
    ///   - isBlocked: Whether mail is being imported at the moment.
    init(
        mailboxes: [SettingsMailbox],
        hasAccounts: Bool,
        initialSourceID: MailSourceID? = nil,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?,
        controller: MailFolderExportController,
        isBlocked: Bool = false
    ) {
        self.mailboxes = mailboxes
        self.hasAccounts = hasAccounts
        self.backendProvider = backendProvider
        self.controller = controller
        self.isBlocked = isBlocked
        let hasInitial = mailboxes.contains { $0.id == initialSourceID }
        _selection = State(initialValue: hasInitial ? initialSourceID : mailboxes.first?.id)
    }

    private var mailbox: SettingsMailbox? { mailboxes.first { $0.id == selection } ?? mailboxes.first }

    private var scope: SettingsMailboxScope {
        SettingsMailboxScope(
            account: mailbox?.account,
            backend: mailbox.flatMap { backendProvider($0.account.id) },
            sourceID: mailbox?.id,
            folders: mailbox?.folders ?? []
        )
    }

    /// One export, complete enough to run after a file panel was open.
    struct Request {
        let exporter: MailFolderExporter
        let title: String
        let folderName: String
        let sessionToken: MailFolderExportSessionToken
        var format = MailFolderExportFormat.mbox
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.exportMail.title,
            subtitle: String(
                localized: "Saves every message in a folder with its attachments. Messages that aren't on this device are downloaded first.",
                bundle: .module
            )
        ) {
            SettingsListGroup {
                if mailboxes.count > 1 { mailboxRow }
                if let note {
                    SettingsEmptyRow(note)
                } else {
                    folderRow
                }
                problem
            } actions: {
                SettingsButton(String(localized: "Save as One File (MBOX)…", bundle: .module)) { export(.mbox) }
                    .disabled(!canExport)
                #if os(iOS)
                    .fileImporter(isPresented: $isChoosingDestination, allowedContentTypes: [.folder]) { save(in: $0) }
                #endif
                SettingsButton(String(localized: "Save as Separate Files (EML)…", bundle: .module)) {
                    export(.emlDirectory)
                }
                .disabled(!canExport)
            }
        }
        .task(id: scope.id) { await list.open(scope) }
        .onChange(of: scope.folders) { _, folders in list.update(folders: folders) }
    }

    private var canExport: Bool { request != nil && !controller.isRunning && !isBlocked }

    private var mailboxRow: some View {
        SettingsPickerRow(
            title: String(localized: "Mailbox", bundle: .module), selection: $selection, mailbox: mailbox
        ) {
            ForEach(mailboxes) {
                Text(verbatim: SettingsMailbox.pickerTitle($0, among: mailboxes)).tag(Optional($0.id))
            }
        }
    }

    private var folderRow: some View {
        SettingsPickerRow(
            title: String(localized: "Folder", bundle: .module),
            selection: Binding(get: { folder?.id }, set: { folderID = $0 })
        ) {
            ForEach(FolderSyncRows.make(list.folders)) { row in
                Text(verbatim: name(of: row.folder)).tag(Optional(row.folder.id))
            }
        }
    }

    @ViewBuilder
    private var problem: some View {
        if let message = list.problem {
            BrevInlineStatus(
                message: message,
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { Task { await list.load() } },
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    /// Why there is no folder to choose.
    private var note: String? {
        guard let backend = list.scope.backend else {
            return hasAccounts
                ? SettingsMailbox.notLoadedText
                : String(localized: "Add an account to export its mail.", bundle: .module)
        }
        guard backend.extendedCapabilities.contains(.rawMessageBytes) else {
            return String(localized: "This account can't export complete messages.", bundle: .module)
        }
        guard list.folders.isEmpty, list.problem == nil else { return nil }
        return list.isLoading
            ? String(localized: "Loading folders…", bundle: .module) : String(localized: "No folders", bundle: .module)
    }

    /// The chosen folder; the inbox until another is chosen.
    private var folder: Folder? {
        list.folders.first { $0.id == folderID } ?? list.folders.first { $0.role == .inbox } ?? list.folders.first
    }

    private func name(of folder: Folder) -> String {
        folder.sidebarName(in: list.scope.sourceID, aliases: FolderAliasPreferencesStorage.load())
    }

    private var request: Request? {
        guard let backend = list.scope.backend, backend.extendedCapabilities.contains(.rawMessageBytes),
              let sourceID = list.scope.sourceID, let folder else { return nil }
        let mailbox = mailboxes.first { $0.id == sourceID }.map { SettingsMailbox.pickerTitle($0, among: mailboxes) }
            ?? backend.account.emailAddress
        return Request(
            exporter: MailFolderExporter(backend: backend, sourceID: sourceID, folder: folder),
            title: "\(name(of: folder)) · \(mailbox)",
            folderName: folder.name,
            sessionToken: controller.sessionToken
        )
    }

    #if os(macOS)
    private func export(_ format: MailFolderExportFormat) {
        guard let request else { return }
        let destination: URL
        switch format {
        case .mbox:
            let panel = NSSavePanel()
            panel.message = String(localized: "Save every message in \(request.title)", bundle: .module)
            panel.nameFieldStringValue = MailFolderExporter.suggestedArchiveName(for: request.folderName)
            panel.allowedContentTypes = [UTType(filenameExtension: "mbox") ?? .data]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        case .emlDirectory:
            let panel = NSOpenPanel()
            panel.message = String(
                localized: "Choose where to put a folder with the messages in \(request.title)",
                bundle: .module
            )
            panel.prompt = String(localized: "Save Here", bundle: .module)
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        controller.start(
            request.exporter,
            to: destination,
            format: format,
            sourceTitle: request.title,
            sessionToken: request.sessionToken
        )
    }
    #else
    private func export(_ format: MailFolderExportFormat) {
        pickedRequest = request
        pickedRequest?.format = format
        isChoosingDestination = pickedRequest != nil
    }

    private func save(in result: Result<URL, any Error>) {
        guard let request = pickedRequest else { return }
        pickedRequest = nil
        switch result {
        case .success(let directory):
            controller.start(
                request.exporter,
                to: request.format == .mbox
                    ? MailFolderExporter.availableArchiveURL(in: directory, folderName: request.folderName) : directory,
                format: request.format,
                sourceTitle: request.title,
                replacingExistingFile: false,
                accessing: directory,
                sessionToken: request.sessionToken
            )
        case .failure(let error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            controller.reportSelectionFailure(error.localizedDescription, sourceTitle: request.title)
        }
    }
    #endif
}
