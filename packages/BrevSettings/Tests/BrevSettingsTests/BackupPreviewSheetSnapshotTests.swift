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
@testable import BrevSettings
import BrevThemes
import Testing

@Suite("Backup preview sheet snapshots", .serialized)
@MainActor
struct BackupPreviewSheetSnapshotTests {
    @Test("Preview sheet renders in light and dark",
          arguments: ["light", "dark"], [false, true])
    func previewSheetRenders(_ mode: String, _ withMail: Bool) async throws {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let preview = BackupPreview(
            url: URL(fileURLWithPath: "/tmp/Brev backup.brevbackup"),
            manifest: BrevBackupManifest(
                createdAt: Date(timeIntervalSince1970: 1_770_000_000),
                appVersion: "1.2.3",
                appBuild: "45",
                platform: "macOS",
                payloads: []
            ),
            settings: SettingsBackupPayload(
                localRules: LocalRulesSettings(
                    rules: [
                        ServerRule(
                            id: "r1", name: "Receipts", isEnabled: true,
                            conditions: [.subjectContains("receipt")], actions: [.archive]
                        )
                    ],
                    isAutomaticExecutionEnabled: true
                )
            ),
            accounts: [
                AccountBackupEntry(
                    account: BrevAccount(
                        id: "imap-smtp:ada@example.org",
                        displayName: "Ada",
                        emailAddress: "ada@example.org"
                    ),
                    imapConfiguration: nil
                )
            ],
            skippedUnknownKeys: 1,
            strippedFields: ["calDAV.credentialAccount"],
            mailPayloads: withMail
                ? [LocalMailBackupPayload(
                    fileName: "mail/saved.mbox",
                    folderName: "Saved receipts",
                    fileURL: URL(fileURLWithPath: "/tmp/fake/saved.mbox")
                )]
                : [],
            // A whole number of megabytes. The decimal separator would follow the region of the Mac.
            mailBytes: withMail ? 1_000_000 : 0,
            alreadySignedInAccounts: 0
        )
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(BackupPreviewSheet(preview: preview, onCancel: {}, onRestore: { _, _ in }), theme: theme),
            size: CGSize(width: 460, height: 560), showing: "In this backup"
        )
        LoadedSettingsImage.assert(image, named: mode + (withMail ? "-with-mail" : ""), testName: #function)
    }
}
#endif
