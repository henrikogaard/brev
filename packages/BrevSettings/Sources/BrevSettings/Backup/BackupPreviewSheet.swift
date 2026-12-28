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

import BrevDesign
import BrevThemes
import SwiftUI

extension BackupPreview: Identifiable, Hashable {
    var id: URL { url }

    static func == (one: BackupPreview, other: BackupPreview) -> Bool { one.url == other.url }

    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Asks how a backup is restored: what is in it, and what happens to the
/// settings that are already here (ADR-0076 decision 4).
struct BackupPreviewSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var mode: BackupRestoreMode
    @State private var includesMail = true
    @State private var isRestoring = false

    private let preview: BackupPreview
    private let isPushed: Bool
    private let onCancel: () -> Void
    private let onRestore: (BackupRestoreMode, _ includesMail: Bool) async -> Void

    /// Creates the dialog.
    /// - Parameters:
    ///   - preview: The backup that was opened.
    ///   - mode: The choice that is made at first.
    ///   - isPushed: Whether it is a page on a navigation stack, as `settingsForm` says.
    ///   - onCancel: Closes the dialog without a change.
    ///   - onRestore: Restores the backup; the dialog waits for it.
    init(
        preview: BackupPreview,
        mode: BackupRestoreMode = .merge,
        isPushed: Bool = false,
        onCancel: @escaping () -> Void,
        onRestore: @escaping (BackupRestoreMode, _ includesMail: Bool) async -> Void
    ) {
        self.preview = preview
        self.isPushed = isPushed
        _mode = State(initialValue: mode)
        self.onCancel = onCancel
        self.onRestore = onRestore
    }

    var body: some View {
        SettingsEditorFrame(
            title: String(localized: "Restore Backup", bundle: .module),
            subtitle: preview.url.lastPathComponent,
            systemImage: "archivebox",
            confirmTitle: isRestoring
                ? String(localized: "Restoring…", bundle: .module) : String(localized: "Restore", bundle: .module),
            isDestructive: mode == .replace,
            canSave: true,
            isSaving: isRestoring,
            isPushed: isPushed,
            onCancel: onCancel,
            onSave: restore
        ) {
            SettingsEditorField(String(localized: "In this backup", bundle: .module), note: note) {
                Text(verbatim: BackupContents.summary(of: preview))
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if preview.mailFolderCount > 0 {
                    Toggle(isOn: $includesMail) {
                        Text(
                            "Restore local folders too (\(MailStorageInfo.formattedSize(preview.mailBytes)))", bundle: .module
                        )
                        .foregroundStyle(theme.textPrimary.color)
                    }
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #else
                    .tint(theme.accent.color)
                    #endif
                }
            }
            SettingsEditorField(String(localized: "Settings you already have", bundle: .module)) {
                choice(
                    .merge,
                    title: String(localized: "Keep them and add what’s missing", bundle: .module),
                    detail: ""
                )
                choice(
                    .replace,
                    title: String(localized: "Replace them", bundle: .module),
                    detail: String(localized: "Rules, signatures and lists that aren’t in the backup are lost.", bundle: .module)
                )
            }
        }
        .interactiveDismissDisabled(isRestoring)
    }

    private func choice(_ choice: BackupRestoreMode, title: String, detail: String) -> some View {
        SettingsChoiceRow(title: title, detail: detail, isSelected: mode == choice, canSelect: !isRestoring) {
            mode = choice
        } accessory: {}
    }

    private var note: String? {
        var parts: [String] = []
        let missing = preview.accountCount - preview.alreadySignedInAccounts
        if missing > 0 {
            parts.append(String(
                localized: "Passwords aren’t in a backup, so you sign in to \(missing) accounts afterwards.", bundle: .module
            ))
        }
        if preview.skippedUnknownKeys > 0 {
            parts.append(String(
                localized: "It was made with a newer Brev. What this version doesn’t know is left out.", bundle: .module
            ))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func restore() {
        isRestoring = true
        Task {
            await onRestore(mode, includesMail)
            isRestoring = false
        }
    }
}

/// Says what a backup holds in one sentence.
enum BackupContents {
    static func summary(of preview: BackupPreview) -> String {
        let counted: [(Int, String)] = [
            (preview.accountCount, String(localized: "\(preview.accountCount) accounts", bundle: .module)),
            (preview.rulesCount, String(localized: "\(preview.rulesCount) rules", bundle: .module)),
            (preview.signatureCount, String(localized: "\(preview.signatureCount) signatures", bundle: .module)),
            (preview.templateCount, String(localized: "\(preview.templateCount) templates", bundle: .module)),
            (preview.smartViewCount, String(localized: "\(preview.smartViewCount) Smart Views", bundle: .module)),
            (preview.vipSenderCount, String(localized: "\(preview.vipSenderCount) VIP senders", bundle: .module)),
            (preview.mailFolderCount, String(localized: "\(preview.mailFolderCount) local folders", bundle: .module)),
            (preview.otherFamiliesCount, String(localized: "your other settings", bundle: .module)),
        ]
        let parts = counted.filter { $0.0 > 0 }.map(\.1)
        guard let first = parts.first else { return String(localized: "The backup is empty.", bundle: .module) }
        // The sentence starts with a number, or with the only part there is.
        let sentence = parts.formatted(.list(type: .and))
        return first.first?.isNumber == true ? sentence : sentence.prefix(1).localizedUppercase + sentence.dropFirst()
    }
}
