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

/// Brings mail in from files, saves folders as files, and makes a backup of
/// Brev itself. Only the Mac imports mail.
struct ImportExportSection: View {
    @State private var list = SettingsFolderList()
    @State private var backup: BackupSettingsModel
    #if os(macOS)
    @State private var mailImport: MailImportModel
    #endif

    private let scope: SettingsMailboxScope
    private let mailboxes: [SettingsMailbox]
    @Binding private var selection: MailSourceID?
    private let accounts: [BrevAccount]
    private let exportController: MailFolderExportController

    /// Creates the page.
    /// - Parameters:
    ///   - scope: The mailbox to export from.
    ///   - mailboxes: The mailboxes to choose between.
    ///   - selection: The chosen mailbox, shared with the other pages about one.
    ///   - accounts: The accounts a backup includes.
    ///   - exportController: Runs an export also after the page is left.
    ///   - settingsStore: The settings a backup includes.
    ///   - localBackend: The mail that only exists on this device (ADR-0077).
    ///   - onLocalFoldersChanged: Tells the mail window about imported mail.
    init(
        scope: SettingsMailboxScope,
        mailboxes: [SettingsMailbox] = [],
        selection: Binding<MailSourceID?> = .constant(nil),
        accounts: [BrevAccount],
        exportController: MailFolderExportController,
        settingsStore: SettingsPersistenceStore = .standard,
        localBackend: LocalMailBackend? = nil,
        onLocalFoldersChanged: @escaping () -> Void = {}
    ) {
        self.scope = scope
        self.mailboxes = mailboxes
        _selection = selection
        self.accounts = accounts
        self.exportController = exportController
        _backup = State(initialValue: BackupSettingsModel(
            settingsStore: settingsStore,
            localBackendProvider: { localBackend },
            onLocalFoldersChanged: onLocalFoldersChanged
        ))
        #if os(macOS)
        _mailImport = State(initialValue: MailImportModel(
            localBackend: localBackend, onFoldersChanged: onLocalFoldersChanged
        ))
        #endif
    }

    var body: some View {
        SectionScaffold(title: SettingsSection.importExport.title) {
            SettingsGroupStack {
                #if os(macOS)
                if mailImport.isAvailable { MailImportGroup(model: mailImport) }
                #endif
                MailExportGroup(
                    list: list,
                    mailboxes: mailboxes,
                    selection: $selection,
                    controller: exportController,
                    isBlocked: isImporting
                )
                BackupSettingsGroup(model: backup, accounts: accounts)
            }
        }
        .task(id: scope.id) { await list.open(scope) }
        .task(id: isImporting) {
            #if os(macOS)
            await mailImport.loadFolders()
            #endif
            await backup.loadLocalMailSummary()
        }
        .sheet(item: $backup.restorePreview, onDismiss: backup.releaseRestoreScope) { preview in
            BackupPreviewSheet(
                preview: preview,
                onCancel: { backup.restorePreview = nil },
                onRestore: { mode, includesMail in
                    Task {
                        await backup.applyRestore(
                            preview: preview, mode: mode, includeMail: includesMail, accounts: accounts
                        )
                        backup.restorePreview = nil
                    }
                }
            )
        }
    }

    private var isImporting: Bool {
        #if os(macOS)
        mailImport.isRunning
        #else
        false
        #endif
    }
}
