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
import Observation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Saves and restores a `.brevbackup` package for ``BackupSection``.
@MainActor
@Observable
final class BackupSettingsModel {
    /// The name offered for a new package.
    static let suggestedName = "Brev backup.\(BackupWriter.packageExtension)"

    /// How the last backup or restore went.
    struct Note: Equatable {
        let message: String
        var isProblem = false
    }

    private(set) var note: Note?
    private(set) var isSaving = false
    /// The size of the mail that only exists on this device; nothing without any.
    private(set) var localMailBytes: Int64?
    var includesLocalMail = true
    var restorePreview: BackupPreview?
    #if os(iOS)
    /// Security scope held while the restore preview sheet is on screen;
    /// `applyRestore` re-reads `mail/*.mbox` payloads after the user confirms.
    @ObservationIgnored var accessedScope: URL?
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let accountConfigurationProvider: (String) async -> IMAPAccountConfiguration?
    private let pendingRestoredStore: PendingRestoredAccountsStore
    /// Returns the device's local-mail backend, when one is registered.
    private let localBackendProvider: @MainActor () -> LocalMailBackend?
    private let onLocalFoldersChanged: () -> Void

    init(
        settingsStore: SettingsPersistenceStore,
        accountConfigurationProvider: @escaping (String) async -> IMAPAccountConfiguration? = { accountID in
            UserDefaultsIMAPAccountConfigurationStore().configuration(for: accountID)
        },
        pendingRestoredStore: PendingRestoredAccountsStore = .init(),
        localBackendProvider: @escaping @MainActor () -> LocalMailBackend?,
        onLocalFoldersChanged: @escaping () -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.accountConfigurationProvider = accountConfigurationProvider
        self.pendingRestoredStore = pendingRestoredStore
        self.localBackendProvider = localBackendProvider
        self.onLocalFoldersChanged = onLocalFoldersChanged
    }

    /// Writes the whole package; shared by the macOS save panel and the iOS
    /// folder picker (which wraps this in the picked folder's security scope).
    func writePackage(to url: URL, accounts: [BrevAccount]) async {
        isSaving = true
        note = nil
        defer { isSaving = false }
        do {
            let settings = SettingsBackupCodec.export(
                from: settingsStore,
                accountIDs: accounts.map(\.id)
            )
            let accountsPayload = await AccountsBackupCodec.export(
                accounts: accounts,
                configurationProvider: accountConfigurationProvider
            )
            let info = Bundle.main.infoDictionary
            try await BackupWriter.write(
                to: url,
                settings: settings,
                accounts: accountsPayload,
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                appBuild: info?["CFBundleVersion"] as? String ?? "unknown",
                mailPayloads: includesLocalMail ? localMailPayloads() : []
            )
            note = Note(message: String(localized: "Saved as “\(url.lastPathComponent)”.", bundle: .module))
        } catch {
            note = Note(
                message: String(localized: "Couldn't save the backup: \(error.localizedDescription)", bundle: .module),
                isProblem: true
            )
        }
    }

    /// Validates the picked package and opens the preview sheet on success.
    func presentRestorePreview(for url: URL, accounts: [BrevAccount]) {
        do {
            var preview = try BackupReader.validate(url: url)
            preview = preview.countingSignedIn(emails: Set(accounts.map(\.emailAddress)))
            note = nil
            restorePreview = preview
        } catch {
            note = Note(message: error.localizedDescription, isProblem: true)
        }
    }

    /// Drops the iOS security scope held while a restore preview was shown;
    /// a no-op on macOS where panels return persistent URLs.
    func releaseRestoreScope() {
        #if os(iOS)
        accessedScope?.stopAccessingSecurityScopedResource()
        accessedScope = nil
        #endif
    }

    /// Surfaces a fileImporter failure; user cancellation stays silent.
    func reportPickerFailure(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        note = Note(message: error.localizedDescription, isProblem: true)
    }

    func dismissNote() { note = nil }

    #if os(macOS)
    func save(accounts: [BrevAccount]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await writePackage(to: url, accounts: accounts)
        }
    }

    func restore(accounts: [BrevAccount]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        presentRestorePreview(for: url, accounts: accounts)
    }
    #endif

    /// Builds `mail/*.mbox` payload writers for every local folder by
    /// streaming through `MailFolderExporter` (ADR-0077 decision 5).
    private func localMailPayloads() async -> [BackupWriter.MailFile] {
        guard let local = localBackendProvider(),
              let folders = try? await local.folders() else { return [] }
        let sourceID = MailSourceID(accountID: local.account.id, mailboxID: local.account.id)
        return folders.map { folder in
            BackupWriter.MailFile(
                name: "mail/\(folder.id).mbox",
                folderName: folder.name
            ) { destination in
                let exporter = MailFolderExporter(
                    backend: local, sourceID: sourceID, folder: folder
                )
                _ = try await exporter.export(to: destination, format: .mbox)
            }
        }
    }

    /// Applies a confirmed restore and says what came back.
    func applyRestore(
        preview: BackupPreview,
        mode: BackupRestoreMode,
        includeMail: Bool,
        accounts: [BrevAccount]
    ) async {
        let localBackend = localBackendProvider()
        let report = await BackupRestorer.apply(
            preview: preview,
            mode: mode,
            store: settingsStore,
            signedInEmails: Set(accounts.map(\.emailAddress)),
            pendingStore: pendingRestoredStore,
            includeMail: includeMail,
            mailRestoreHandler: localBackend.map { backend in
                { payloads, mailMode in
                    await LocalMailBackupImporter.restore(
                        payloads: payloads, into: backend, mode: mailMode
                    )
                }
            }
        )
        var parts = [String(localized: "The backup is restored.", bundle: .module)]
        if report.pendingRestoredAccounts > 0 {
            parts.append(String(
                localized: "Sign in to \(report.pendingRestoredAccounts) accounts on the Accounts page.", bundle: .module
            ))
        }
        if let mail = report.mailRestore {
            if mail.messagesImported > 0 {
                parts.append(String(localized: "\(mail.messagesImported) messages are back in local folders.", bundle: .module))
            } else if mail.skippedDuplicates > 0 {
                parts.append(String(localized: "The local folders already had all of the mail.", bundle: .module))
            }
            onLocalFoldersChanged()
        }
        let failures = report.failedCategories.count
        if failures > 0 {
            parts.append(String(localized: "\(failures) kinds of settings couldn't be restored.", bundle: .module))
        }
        note = Note(message: parts.joined(separator: " "), isProblem: failures > 0)
        await loadLocalMailSummary()
    }

    /// Measures the local folders for the choice to include them.
    func loadLocalMailSummary() async {
        let bytes = await localBackendProvider()?.store.size() ?? 0
        localMailBytes = bytes > 0 ? bytes : nil
    }
}

/// Makes a backup of Brev's own data and restores one.
struct BackupSection: View {
    @State private var model: BackupSettingsModel
    private let accounts: [BrevAccount]
    #if os(iOS)
    @State private var isChoosingDestination = false
    @State private var isChoosingPackage = false
    #endif

    /// Creates the page.
    /// - Parameters:
    ///   - settingsStore: The settings a backup includes.
    ///   - accounts: The accounts a backup includes.
    ///   - localBackendProvider: The mail that only exists on this device (ADR-0077).
    ///   - onLocalFoldersChanged: Tells the mail window about restored mail.
    init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        localBackendProvider: @escaping @MainActor () -> LocalMailBackend? = { nil },
        onLocalFoldersChanged: @escaping () -> Void = {}
    ) {
        self.accounts = accounts
        _model = State(initialValue: BackupSettingsModel(
            settingsStore: settingsStore,
            localBackendProvider: localBackendProvider,
            onLocalFoldersChanged: onLocalFoldersChanged
        ))
    }

    private static let localMailNote = String(localized: "Mail that is only on this device.", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.backup.title,
            subtitle: String(
                localized: "Saves your settings, signatures, rules, templates and list of accounts. Passwords are never included.",
                bundle: .module
            )
        ) {
            content
        }
        .task { await model.loadLocalMailSummary() }
        .settingsForm(item: $model.restorePreview) { preview, isPushed in
            BackupPreviewSheet(
                preview: preview,
                isPushed: isPushed,
                onCancel: { model.restorePreview = nil },
                onRestore: { mode, includesMail in
                    await model.applyRestore(preview: preview, mode: mode, includeMail: includesMail, accounts: accounts)
                    model.restorePreview = nil
                }
            )
        }
        .onChange(of: model.restorePreview) { _, preview in
            if preview == nil { model.releaseRestoreScope() }
        }
    }

    @ViewBuilder
    private var content: some View {
        #if os(iOS)
        SettingsGroup(subtitle: model.localMailBytes == nil ? "" : Self.localMailNote) {
            rows
            buttons.disabled(model.isSaving)
        }
        #else
        // Without mail that is only on this Mac there are no choices, so there is no card.
        if model.localMailBytes != nil || model.note != nil {
            SettingsListGroup { rows } actions: { buttons.disabled(model.isSaving) }
        } else {
            SettingsActionGroup { buttons }
                .disabled(model.isSaving)
        }
        #endif
    }

    @ViewBuilder
    private var rows: some View {
        if let bytes = model.localMailBytes {
            SettingsToggleRow(
                title: String(
                    localized: "Include local folders (\(MailStorageInfo.formattedSize(bytes)))", bundle: .module
                ),
                subtitle: Self.localMailNote,
                isOn: $model.includesLocalMail
            )
        }
        if let note = model.note {
            BrevInlineStatus(
                message: note.message,
                tone: note.isProblem ? .warning : .success,
                onDismiss: { model.dismissNote() },
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    private var saveTitle: String {
        model.isSaving
            ? String(localized: "Saving…", bundle: .module) : String(localized: "Save Backup…", bundle: .module)
    }

    private static let restoreTitle = String(localized: "restoreBackup.action", defaultValue: "Restore Backup…", bundle: .module)

    #if os(macOS)
    @ViewBuilder
    private var buttons: some View {
        SettingsButton(saveTitle) { model.save(accounts: accounts) }
        SettingsButton(Self.restoreTitle) { model.restore(accounts: accounts) }
    }
    #else
    // Two file pickers on one view would hide each other.
    @ViewBuilder
    private var buttons: some View {
        SettingsButton(saveTitle) { isChoosingDestination = true }
            .fileImporter(isPresented: $isChoosingDestination, allowedContentTypes: [.folder]) { save(in: $0) }
        SettingsButton(Self.restoreTitle) { isChoosingPackage = true }
            .fileImporter(isPresented: $isChoosingPackage, allowedContentTypes: [.folder]) { open($0) }
    }

    private func save(in result: Result<URL, any Error>) {
        switch result {
        case .success(let directory):
            let package = directory.appendingPathComponent(BackupSettingsModel.suggestedName)
            // The picker's security scope must span the whole write.
            let accessed = directory.startAccessingSecurityScopedResource()
            Task {
                defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
                await model.writePackage(to: package, accounts: accounts)
            }
        case .failure(let error):
            model.reportPickerFailure(error)
        }
    }

    /// `.brevbackup` has no exported type, so the picker treats a package as a
    /// plain folder; anything that is not a backup is turned down when it is read.
    private func open(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            if url.startAccessingSecurityScopedResource() { model.accessedScope = url }
            model.presentRestorePreview(for: url, accounts: accounts)
            if model.restorePreview == nil { model.releaseRestoreScope() }
        case .failure(let error):
            model.reportPickerFailure(error)
        }
    }
    #endif
}
