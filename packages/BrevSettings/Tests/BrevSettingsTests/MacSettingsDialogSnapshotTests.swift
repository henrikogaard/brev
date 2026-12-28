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
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The dialogs Settings opens on the Mac. Those of the AI page are in ``AISettingsSnapshotTests``.
@Suite("Mac settings dialog snapshots", .serialized)
@MainActor
struct MacSettingsDialogSnapshotTests {
    private static let rule = ServerRule(
        id: "1",
        name: "Receipts",
        isEnabled: true,
        conditions: [.senderContains("shop@example.org"), .hasAttachment],
        actions: [.moveToFolder(id: "receipts"), .markRead]
    )

    @Test("rules use the same form on this Mac and on the server")
    func rules() async throws {
        try await snapshot("local-rule", size: CGSize(width: 560, height: 460), showing: "Receipts") {
            LocalRuleEditorSheet(draft: RuleEditorDraft(rule: Self.rule), onSave: { _ in }, onClose: {})
        }
        try await snapshot("new-server-rule", size: CGSize(width: 560, height: 500), showing: "Cancel") {
            ServerRuleEditorView(draft: .newServerRule(), backend: MockBackend(), onSave: { _ in }, onClose: {})
        }
    }

    @Test("a template opens in a dialog of its own")
    func template() async throws {
        try await snapshot("template", size: CGSize(width: 560, height: 520), showing: "Can we meet on Thursday?") {
            TemplateEditorView(
                template: MessageTemplate(name: "Meeting", body: "Can we meet on Thursday?", subject: "Meeting"),
                accounts: SettingsFixture.accounts,
                onSave: { _ in },
                onClose: {}
            )
        }
    }

    @Test("connecting a calendar server follows the theme")
    func calendarServer() async throws {
        try await snapshot("calendar-server", size: CGSize(width: 500, height: 640), showing: "Connect") {
            PIMSourceConnectSheet(
                title: "Connect Calendar or Contacts Server",
                submitTitle: "Connect",
                showsEndpointFields: true,
                isSubmitting: false,
                connectError: nil,
                onSubmit: { _ in false }
            )
        }
        try await snapshot("calendar-server-failed", size: CGSize(width: 500, height: 420), showing: "rejected") {
            PIMSourceConnectSheet(
                title: "Reconnect",
                submitTitle: "Reconnect",
                showsEndpointFields: false,
                isSubmitting: false,
                connectError: "The server rejected the password.",
                didAttemptSubmit: true,
                onSubmit: { _ in false }
            )
        }
    }

    @Test("a profile is a name and a set of mailboxes")
    func profile() async throws {
        let work = MailProfile(id: "p1", name: "Work", sourceIDs: [SettingsFixture.mailboxes[1].id])
        try await snapshot("profile", size: CGSize(width: 440, height: 440), showing: "robin@example.com") {
            MailProfileEditorSheet(profile: work, mailboxes: SettingsFixture.mailboxes, onSave: { _ in })
        }
    }

    @Test("a message that may have been sent says so before it is sent again")
    func conflicts() async throws {
        let conflict = ReplayConflict(
            id: UUID(), folderName: "robin@example.org", operationDescription: "Send draft",
            failureReason: "The message may have been delivered. Check Sent before retrying.", detectedAt: .distantPast
        )
        try await snapshot("conflicts", size: CGSize(width: 480, height: 420), showing: "may have been delivered") {
            ConflictReviewSheet(
                conflicts: .constant([conflict]), onDismissConflict: { _ in }, onDismissAll: {},
                onRetryConflict: { _ in }, onRetryAll: {}
            )
        }
    }

    @Test("an exported certificate can be checked before it is saved")
    func exportedCertificate() async throws {
        let certificate = [
            "-----BEGIN CERTIFICATE-----",
            "MIIDXTCCAkWgAwIBAgIJAJC1HiIAZAiUMA0GCSqGSIb3DQEBCwUAMEUxCzAJBgNV",
            "BAYTAlVTMRMwEQYDVQQIDApDYWxpZm9ybmlhMSEwHwYDVQQKDBhOb3J0aHdpbmQg",
            "U2VjdXJpdHkgQ2VydDAeFw0yNjAxMDEwMDAwMDBaFw0yNzAxMDEwMDAwMDBaMEUx",
            "-----END CERTIFICATE-----",
        ].joined(separator: "\n")
        try await snapshot("certificate", size: CGSize(width: 560, height: 380), showing: "Peer Public Certificate") {
            SecurityMaterialExportPreviewSheet(preview: ExportPreview(
                title: "Peer Public Certificate", payload: certificate,
                formatNote: "Exported as PEM because this record is a public certificate without a private key."
            )) {}
        }
    }

    @Test("licences stay readable")
    func licenses() async throws {
        try await snapshot("licenses", size: CGSize(width: 560, height: 480), showing: "Sparkle") {
            ThirdPartyLicensesSheet()
        }
    }

    @Test("the theme picker shows the themes in their own colours", arguments: [BrevTheme.basaltShore, .carbonNight])
    func themes(_ theme: BrevTheme) async throws {
        var settings = AppearanceThemeSettings.defaults
        settings.selectTheme(theme)
        let picker = ThemePickerSheet(themeSettings: .constant(settings), initialMode: .dark, onSettingsChanged: {})
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(picker, theme: theme), size: CGSize(width: 640, height: 560), showing: theme.name
        )
        LoadedSettingsImage.assert(image, named: theme.id, testName: #function)
    }

    /// Draws a dialog in one light and one dark theme.
    private func snapshot(
        _ name: String, size: CGSize, showing text: String, testName: String = #function,
        @ViewBuilder _ content: () -> some View
    ) async throws {
        for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
            let image = try await LoadedSettingsImage.capture(
                SettingsFixture.host(content(), theme: theme), size: size, showing: text
            )
            LoadedSettingsImage.assert(
                image, named: name + (theme.mode == .dark ? "-dark" : "-light"), testName: testName
            )
        }
    }
}
#endif
