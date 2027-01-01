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

/// How much room mail takes on this device, how long it stays, and the ways to
/// move mail in and out.
struct StorageSection: View {
    @State private var syncSettings: AccountMailboxSyncSettings
    @State private var usage: MailStorageUsage?
    @State private var searchesAttachments = false

    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let settingsStore: SettingsPersistenceStore
    private let attachmentConsentStore: AttachmentIndexConsentStore
    private let loadUsage: @Sendable () -> MailStorageUsage

    /// - Parameter loadUsage: Measures what is stored, off the main thread. Tests pass a fixed answer.
    init(
        accounts: [BrevAccount],
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?,
        settingsStore: SettingsPersistenceStore = .standard,
        attachmentConsentStore: AttachmentIndexConsentStore = .shared,
        loadUsage: @escaping @Sendable () -> MailStorageUsage = { MailStorageInfo.usage() }
    ) {
        self.accounts = accounts
        self.backendProvider = backendProvider
        self.settingsStore = settingsStore
        self.attachmentConsentStore = attachmentConsentStore
        self.loadUsage = loadUsage
        _syncSettings = State(initialValue: settingsStore.accountMailboxSyncSettings())
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.storage.title) {
            SettingsGroupStack {
                mailGroup
                moveGroup
                SettingsGroup {
                    SettingsNavigationRow(
                        SettingsSubpage.storageDetails.title,
                        subtitle: String(
                            localized: "Search in older mail, room for each account, downloading everything again",
                            bundle: .module
                        ),
                        to: .storageDetails
                    )
                }
            }
        }
        .task {
            let accountIDs = attachmentAccountIDs
            searchesAttachments = !accountIDs.isEmpty
                && accountIDs.allSatisfy { attachmentConsentStore.isEnabled(accountID: $0) }
            let load = loadUsage
            usage = await Task.detached { load() }.value
        }
    }

    // MARK: - Mail on this device

    /// Also on each account's page, and the name search finds it by.
    static let retentionTitle = settingsText(
        mac: String(localized: "Keep mail on this Mac", bundle: .module),
        phone: String(localized: "Keep mail", bundle: .module)
    )

    static let retentionNote = String(
        localized: "Older mail stays on the server and opens when you need it.", bundle: .module
    )
    static let attachmentTitle = String(localized: "Search inside attachments", bundle: .module)
    static let attachmentNote = settingsText(
        mac: String(
            localized: "Indexes attachments on this Mac. Chat needs permission for each question. Other AI apps with mail access can read excerpts without asking again.",
            bundle: .module
        ),
        phone: String(
            localized: "Indexes attachments on this device. In chat, allow excerpts one question at a time.",
            bundle: .module
        )
    )

    private var mailGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(
            attachmentAccountIDs.isEmpty ? Self.retentionNote : Self.retentionNote + " " + Self.attachmentNote
        )) {
            StorageUsageRow(usage: usage)
            SettingsPickerRow(
                title: Self.retentionTitle,
                subtitle: Self.retentionNote,
                selection: retention
            ) {
                ForEach(OfflineRetentionPolicy.allCases) { Text($0.displayName).tag($0) }
            }
            if !attachmentAccountIDs.isEmpty {
                SettingsToggleRow(
                    title: Self.attachmentTitle,
                    subtitle: Self.attachmentNote,
                    isOn: Binding(
                        get: { searchesAttachments },
                        set: { isOn in
                            searchesAttachments = isOn
                            for accountID in attachmentAccountIDs {
                                attachmentConsentStore.setEnabled(isOn, accountID: accountID)
                            }
                        }
                    )
                )
            }
        }
    }

    /// The accounts whose attachments Brev can search on this device.
    private var attachmentAccountIDs: [BrevAccount.ID] {
        accounts.map(\.id).filter {
            backendProvider($0)?.extendedCapabilities.contains(.localAttachmentIndex) ?? false
        }
    }

    /// The mail window removes what the new choice no longer keeps.
    private var retention: Binding<OfflineRetentionPolicy> {
        Binding(
            get: { syncSettings.offlineRetentionPolicy },
            set: { policy in
                syncSettings = settingsStore.accountMailboxSyncSettings()
                syncSettings.offlineRetentionPolicy = policy
                settingsStore.save(syncSettings)
                NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
            }
        )
    }

    // MARK: - In and out

    private var moveGroup: some View {
        SettingsGroup(title: String(localized: "Move and back up", bundle: .module)) {
            #if os(macOS)
            SettingsNavigationRow(
                SettingsSubpage.importMail.title,
                subtitle: String(localized: "From an MBOX file, an EML file or a Maildir folder", bundle: .module),
                to: .importMail
            )
            #endif
            SettingsNavigationRow(
                SettingsSubpage.exportMail.title,
                subtitle: String(localized: "Save a folder as files", bundle: .module),
                to: .exportMail
            )
            SettingsNavigationRow(
                SettingsSubpage.backup.title,
                subtitle: String(localized: "Settings, list of accounts and local folders", bundle: .module),
                to: .backup
            )
        }
    }
}

/// The room mail takes, with a bar when there is more than one kind of thing to compare.
private struct StorageUsageRow: View {
    @Environment(\.brevTheme) private var theme
    let usage: MailStorageUsage?

    private struct Part: Identifiable {
        let title: String
        let bytes: Int64
        let color: BrevCategoryColor
        var id: String { title }
    }

    private var parts: [Part] {
        guard let usage else { return [] }
        return [
            Part(title: String(localized: "Mail", bundle: .module), bytes: usage.mailBytes, color: .blue),
            Part(title: String(localized: "Local folders", bundle: .module), bytes: usage.localFolderBytes, color: .teal),
            Part(title: String(localized: "AI models", bundle: .module), bytes: usage.modelBytes, color: .purple)
        ]
        .filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsValueRow(
                title: settingsText(
                    mac: String(localized: "Mail on this Mac", bundle: .module),
                    phone: String(localized: "Mail on this device", bundle: .module)
                ),
                value: usage.map { MailStorageInfo.formattedSize($0.totalBytes) }
                    ?? String(localized: "Measuring…", bundle: .module)
            )
            if parts.count > 1 {
                bar
                legend
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bar: some View {
        GeometryReader { geometry in
            let gaps = CGFloat(parts.count - 1) * BrevSpacing.xxs
            let total = CGFloat(parts.reduce(0) { $0 + $1.bytes })
            HStack(spacing: BrevSpacing.xxs) {
                ForEach(parts) { part in
                    // A small part keeps a visible sliver.
                    Rectangle()
                        .fill(theme.categoryColor(part.color).color)
                        .frame(width: max(3, (geometry.size.width - gaps) * CGFloat(part.bytes) / total))
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.lg) { legendItems }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) { legendItems }
        }
    }

    private var legendItems: some View {
        ForEach(parts) { part in
            HStack(spacing: BrevSpacing.xs) {
                Circle()
                    .fill(theme.categoryColor(part.color).color)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(verbatim: "\(part.title) \(MailStorageInfo.formattedSize(part.bytes))")
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
