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

/// Saves and restores a `.brevbackup` package. The page that shows
/// ``BackupSettingsGroup`` owns it and adds `backupSettingsPresentations`.
@MainActor
@Observable
final class BackupSettingsModel {
    /// The name offered for a new package.
    static let suggestedName = "Brev backup.\(BackupWriter.packageExtension)"

    private(set) var resultMessage: String?
    private(set) var errorMessage: String?
    private(set) var localMailSummary: (folderCount: Int, bytes: Int64)?
    var includesLocalMail = true
    var restorePreview: BackupPreview?
    #if os(iOS)
    var isChoosingDestination = false
    var isChoosingPackage = false
    /// Security scope held while the restore preview sheet is on screen;
    /// `applyRestore` re-reads `mail/*.mbox` payloads after the user confirms.
    @ObservationIgnored var accessedScope: URL?
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let accountConfigurationProvider: (String) async -> IMAPAccountConfiguration?
    private let pendingRestoredStore: PendingRestoredAccountsStore
    /// Returns the device's local-mail backend, when one is registered.
    private let localBackendProvider: @MainActor () -> LocalMailBackend?

    init(
        settingsStore: SettingsPersistenceStore,
        accountConfigurationProvider: @escaping (String) async -> IMAPAccountConfiguration? = { accountID in
            UserDefaultsIMAPAccountConfigurationStore().configuration(for: accountID)
        },
        pendingRestoredStore: PendingRestoredAccountsStore = .init(),
        localBackendProvider: @escaping @MainActor () -> LocalMailBackend?
    ) {
        self.settingsStore = settingsStore
        self.accountConfigurationProvider = accountConfigurationProvider
        self.pendingRestoredStore = pendingRestoredStore
        self.localBackendProvider = localBackendProvider
    }

    /// Writes the whole package; shared by the macOS save panel and the iOS
    /// folder picker (which wraps this in the picked folder's security scope).
    func writePackage(to url: URL, accounts: [BrevAccount]) async {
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
            errorMessage = nil
            resultMessage = String(
                localized: "Backup saved to \(url.lastPathComponent). Passwords and tokens were not included.",
                bundle: .module
            )
        } catch {
            resultMessage = nil
            errorMessage = String(
                localized: "Backup failed: \(error.localizedDescription)",
                bundle: .module
            )
        }
    }

    /// Validates the picked package and opens the preview sheet on success.
    func presentRestorePreview(for url: URL, accounts: [BrevAccount]) {
        do {
            var preview = try BackupReader.validate(url: url)
            preview = preview.countingSignedIn(emails: Set(accounts.map(\.emailAddress)))
            errorMessage = nil
            restorePreview = preview
        } catch {
            resultMessage = nil
            errorMessage = error.localizedDescription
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
        resultMessage = nil
        errorMessage = error.localizedDescription
    }

    #if os(macOS)
    func startExport(accounts: [BrevAccount]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await writePackage(to: url, accounts: accounts)
        }
    }

    func startRestore(accounts: [BrevAccount]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        presentRestorePreview(for: url, accounts: accounts)
    }
    #endif

    #if os(iOS)
    func startExport(accounts: [BrevAccount]) {
        isChoosingDestination = true
    }

    func startRestore(accounts: [BrevAccount]) {
        isChoosingPackage = true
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
        var parts = [
            String(
                localized: "Restored \(report.succeededCategories.count) settings groups.",
                bundle: .module
            )
        ]
        if report.pendingRestoredAccounts > 0 {
            parts.append(String(
                localized: "\(report.pendingRestoredAccounts) accounts need sign-in — see Accounts.",
                bundle: .module
            ))
        }
        if report.alreadySignedInAccounts > 0 {
            parts.append(String(
                localized: "\(report.alreadySignedInAccounts) accounts were already signed in.",
                bundle: .module
            ))
        }
        if let mail = report.mailRestore {
            parts.append(String(
                localized: "Imported \(mail.messagesImported) messages into \(mail.foldersRestored) local folders.",
                bundle: .module
            ))
            if mail.skippedDuplicates > 0 {
                parts.append(String(
                    localized: "Skipped \(mail.skippedDuplicates) messages already present.",
                    bundle: .module
                ))
            }
        }
        resultMessage = parts.joined(separator: " ")
        errorMessage = report.failedCategories.isEmpty ? nil : String(
            localized: "Couldn't restore \(report.failedCategories.count) settings groups.",
            bundle: .module
        )
    }

    /// Loads the local-folder count and byte size for the backup toggle.
    func loadLocalMailSummary() async {
        guard let local = localBackendProvider() else {
            localMailSummary = nil
            return
        }
        let folders = await (try? local.folders()) ?? []
        guard !folders.isEmpty else {
            localMailSummary = nil
            return
        }
        localMailSummary = await (folders.count, local.store.size())
    }
}

/// The settings group that makes and restores a Brev backup.
struct BackupSettingsGroup: View {
    @Environment(\.brevTheme) private var theme
    @Bindable var model: BackupSettingsModel
    let accounts: [BrevAccount]

    var body: some View {
        SettingsGroup(
            title: String(localized: "Brev backup", bundle: .module),
            subtitle: String(
                localized: "Save settings and account setup to a .brevbackup package. Passwords and tokens are never included.",
                bundle: .module
            ),
            symbolName: "archivebox"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                HStack(spacing: BrevSpacing.sm) {
                    SettingsButton(String(localized: "Back up settings and accounts…", bundle: .module), style: .primary) {
                        model.startExport(accounts: accounts)
                    }
                    SettingsButton(String(localized: "Restore from backup…", bundle: .module)) {
                        model.startRestore(accounts: accounts)
                    }
                }

                if let localMailSummary = model.localMailSummary, localMailSummary.folderCount > 0 {
                    #if os(macOS)
                    SettingsToggleRow(
                        symbolName: "externaldrive",
                        title: String(
                            localized: "Include local folders (\(ByteCountFormatter.string(fromByteCount: localMailSummary.bytes, countStyle: .file)))",
                            bundle: .module
                        ),
                        subtitle: String(
                            localized: "Local folders are your mail, not a cache. The backup carries one MBOX file per folder.",
                            bundle: .module
                        ),
                        isOn: $model.includesLocalMail
                    )
                    #else
                    Toggle(
                        String(
                            localized: "Include local folders (\(ByteCountFormatter.string(fromByteCount: localMailSummary.bytes, countStyle: .file)))",
                            bundle: .module
                        ),
                        isOn: $model.includesLocalMail
                    )
                    Text("Local folders are your mail, not a cache. The backup carries one MBOX file per folder.",
                         bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    #endif
                }

                if let resultMessage = model.resultMessage {
                    SettingsInfoCallout(
                        symbolName: "checkmark.circle",
                        message: resultMessage,
                        tone: .success
                    )
                }
                if let errorMessage = model.errorMessage {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .warning
                    )
                }
            }
        }
    }
}

extension View {
    /// The restore preview and, on iPhone and iPad, the file pickers of a Brev backup.
    func backupSettingsPresentations(_ model: BackupSettingsModel, accounts: [BrevAccount]) -> some View {
        modifier(BackupSettingsPresentations(model: model, accounts: accounts))
    }
}

private struct BackupSettingsPresentations: ViewModifier {
    @Bindable var model: BackupSettingsModel
    let accounts: [BrevAccount]

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.restorePreview, onDismiss: model.releaseRestoreScope) { preview in
                BackupPreviewSheet(
                    preview: preview,
                    onCancel: { model.restorePreview = nil },
                    onRestore: { mode, includeMail in
                        Task {
                            await model.applyRestore(
                                preview: preview, mode: mode, includeMail: includeMail, accounts: accounts
                            )
                            model.restorePreview = nil
                        }
                    }
                )
            }
        #if os(iOS)
            .fileImporter(isPresented: $model.isChoosingDestination, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let directory):
                    let package = directory
                        .appendingPathComponent(BackupSettingsModel.suggestedName)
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
            .fileImporter(isPresented: $model.isChoosingPackage, allowedContentTypes: [.folder]) { result in
                // `.brevbackup` has no exported UTI, so the document picker treats
                // the package as a plain folder; `BackupReader.validate` rejects
                // anything that is not a real backup package.
                switch result {
                case .success(let url):
                    if url.startAccessingSecurityScopedResource() {
                        model.accessedScope = url
                    }
                    model.presentRestorePreview(for: url, accounts: accounts)
                    if model.restorePreview == nil { model.releaseRestoreScope() }
                case .failure(let error):
                    model.reportPickerFailure(error)
                }
            }
        #endif
    }
}
