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
        try await snapshot("local-rule", showing: "Receipts") {
            LocalRuleEditorSheet(
                draft: RuleEditorDraft(rule: Self.rule), loadFolders: { MacSettingsFixture.mailboxes[0].folders },
                onSave: { _ in }, onClose: {}
            )
        }
        try await snapshot("new-server-rule", showing: "Cancel") {
            ServerRuleEditorView(draft: .newServerRule(), backend: MockBackend(), onSave: { _ in }, onClose: {})
        }
    }

    @Test("connecting a server says which account it is for and what went wrong")
    func calendarServer() async throws {
        try await snapshot("calendar-server", showing: "Connect") {
            PIMSourceConnectSheet(
                kind: .calendar, accountAddress: "robin@example.com", isSubmitting: false, connectError: nil, onSubmit: { _ in }
            )
        }
        try await snapshot("calendar-server-failed", showing: "accept this sign-in") {
            PIMSourceConnectSheet(
                kind: nil, accountAddress: nil, isSubmitting: false,
                connectError: "The server didn't accept this sign-in.", hasSubmitted: true, onSubmit: { _ in }
            )
        }
    }

    @Test("a profile is a name and a set of mailboxes")
    func profile() async throws {
        let work = MailProfile(id: "p1", name: "Work", sourceIDs: [MacSettingsFixture.mailboxes[1].id])
        try await snapshot("profile", showing: "robin@example.com") {
            MailProfileEditorSheet(profile: work, mailboxes: MacSettingsFixture.mailboxes, onCancel: {}) { _ in }
        }
    }

    @Test("signatures, templates and VIP senders are written in the same kind of form")
    func texts() async throws {
        var signature = SignatureDraft()
        signature.name = "Work"
        signature.body = "Robin Berg\nExample AS"
        try await snapshot("signature", showing: "Work") { [signature] in
            SignatureEditor(draft: signature, onCancel: {}, onSave: { _ in })
        }
        let template = MessageTemplate(id: "t2", name: "Meeting", body: "Can we meet on Thursday?", subject: "Meeting")
        try await snapshot("template", showing: "Meeting") {
            TemplateEditor(
                template: template, isNew: false, accounts: MacSettingsFixture.accounts, onCancel: {}, onSave: { _ in }
            )
        }
        try await snapshot("vip", showing: "Cancel") {
            VIPSenderEditor(isPushed: false, onCancel: {}, onSave: { _ in })
        }
    }

    @Test("an automatic reply has a text and a last day")
    func autoReply() async throws {
        let fixture = try MacSettingsFixture()
        defer { fixture.cleanUp() }
        let model = AutoReplyModel(
            account: MacSettingsFixture.personal, service: SampleAutoReplyService(MacSettingsFixture.reply)
        )
        await model.load()
        try await snapshot("auto-reply", showing: "Cancel") {
            AutoReplyEditor(model: model, settingsStore: fixture.store, now: { MacSettingsFixture.now }) {}
        }
    }

    @Test("a certificate comes from a file and says whom it is for")
    func certificates() async throws {
        let fixture = try MacSettingsFixture(isEmpty: true)
        defer { fixture.cleanUp() }
        let model = CertificatesModel(settingsStore: fixture.store, materialStore: SampleKeychain())
        await model.open(SampleCertificates.locked, fileName: "Robin Berg.p12")
        try await snapshot("locked", showing: "Robin Berg.p12") { CertificateAddSheet(model: model) }
        await model.unlock(password: "wrong")
        try await snapshot("wrong-password", showing: "doesn't open the file") { CertificateAddSheet(model: model) }
        await model.unlock(password: SampleCertificates.password)
        let record = try #require(model.records.first)
        let content = await CertificateDetails.Content(record: record, certificate: model.certificate(of: record))
        try await snapshot("details", showing: record.fingerprint) { CertificateDetails(model: model, content: content) {} }
    }

    @Test("licences stay readable")
    func licenses() async throws {
        try await snapshot("licenses", showing: "Sparkle") { ThirdPartyLicensesSheet {} }
    }

    @Test("the theme picker shows the themes in their own colours", arguments: [BrevTheme.basaltShore, .carbonNight])
    func themes(_ theme: BrevTheme) async throws {
        var settings = AppearanceThemeSettings.defaults
        settings.selectTheme(theme)
        let picker = ThemePickerSheet(themeSettings: .constant(settings), initialMode: .dark, onSettingsChanged: {})
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(picker, theme: theme), size: CGSize(width: 640, height: 560), showing: theme.name
        )
        LoadedSettingsImage.assert(image, named: theme.id, testName: #function)
    }

    /// Draws a dialog in one light and one dark theme. It is as large as it makes itself.
    private func snapshot(
        _ name: String, showing text: String, testName: String = #function,
        @ViewBuilder _ content: () -> some View
    ) async throws {
        for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
            let image = try await LoadedSettingsImage.capture(
                MacSettingsFixture.host(
                    content().environment(\.settingsAccountSources, MacSettingsFixture.mailboxes.map(\.id)), theme: theme
                ),
                size: CGSize(width: 560, height: 480), showing: text
            )
            LoadedSettingsImage.assert(
                image, named: name + (theme.mode == .dark ? "-dark" : "-light"), testName: testName
            )
        }
    }
}
#endif
