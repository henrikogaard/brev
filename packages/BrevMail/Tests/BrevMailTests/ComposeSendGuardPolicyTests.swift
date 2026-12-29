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

@testable import BrevMail
import Foundation
import Testing
#if os(macOS)
import AppKit
import SwiftUI
#endif

@Suite("ComposeSendGuardPolicy")
struct ComposeSendGuardPolicyTests {
    @Test("only the attachment reminder is on until someone changes the settings")
    func defaultPreferences() throws {
        let name = "ComposeSendGuardPolicyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(ComposeSendGuardPreferences.load(from: defaults)
            == .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: false))
        defaults.set(true, forKey: ComposeSendGuardPreferences.externalRecipientWarningKey)
        #expect(ComposeSendGuardPreferences.load(from: defaults).externalRecipientWarningEnabled)
    }

    @Test("attachment reminder warns when attachment language has no attachments")
    func attachmentReminderWarnsWhenAttachmentLanguageHasNoAttachments() {
        let warning = ComposeSendGuardPolicy.warning(
            for: Self.snapshot(subject: "Invoice", bodyText: "I attached the signed invoice."),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        )

        #expect(warning == .missingAttachment)
    }

    @Test("attachment reminder stays quiet when disabled or attachments exist")
    func attachmentReminderHonorsPreferenceAndExistingAttachments() {
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(bodyText: "See attached", hasAttachments: true),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        ) == nil)
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(bodyText: "See attached"),
            preferences: .init(attachmentReminderEnabled: false, externalRecipientWarningEnabled: true)
        ) == nil)
    }

    @Test("external recipient warning catches domains outside the sender account")
    func externalRecipientWarningCatchesOutsideDomains() {
        let warning = ComposeSendGuardPolicy.warning(
            for: Self.snapshot(to: ["ada@example.org", "grace@external.test"]),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        )

        #expect(warning == .externalRecipients)
    }

    @Test("external recipient warning ignores same-domain recipients and disabled preference")
    func externalRecipientWarningHonorsSameDomainAndPreference() {
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(to: ["Ada <ada@example.org>"], cc: ["team@example.org"]),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        ) == nil)
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(to: ["ada@external.test"]),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: false)
        ) == nil)
    }

    @Test("Norwegian attachment reminders work in the subject and body", arguments: [
        "Se vedlegget.", "Rapporten er vedlagt.", "Her er vedleggene.", "Eg legg ved rapporten."
    ])
    func norwegianAttachmentReminder(text: String) {
        let enabled = ComposeSendGuardPreferences(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        #expect(ComposeSendGuardPolicy.warning(for: Self.snapshot(subject: text), preferences: enabled) == .missingAttachment)
        #expect(ComposeSendGuardPolicy.warning(for: Self.snapshot(bodyText: text), preferences: enabled) == .missingAttachment)
        let attached = Self.snapshot(bodyText: text, hasAttachments: true)
        #expect(ComposeSendGuardPolicy.warning(for: attached, preferences: enabled) == nil)
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(bodyText: text),
            preferences: .init(attachmentReminderEnabled: false, externalRecipientWarningEnabled: true)
        ) == nil)
    }

    @Test("attachment language in the quoted original does not warn on a reply")
    func quotedAttachment() {
        let marker = "On Jan 1, Ada wrote:"
        let reply = ComposeDismissalContent.userBody(
            from: "Takk!\n\n\(marker)\n> Se vedlegget.",
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom),
            managedSignatureBody: nil
        )
        #expect(ComposeSendGuardPolicy.warning(
            for: Self.snapshot(bodyText: reply),
            preferences: .init(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        ) == nil)
    }

    @Test("Send Anyway must acknowledge both a missing attachment and external recipients")
    func combinedWarning() throws {
        let enabled = ComposeSendGuardPreferences(attachmentReminderEnabled: true, externalRecipientWarningEnabled: true)
        for snapshot in [
            Self.snapshot(to: ["ada@external.test"], bodyText: "Please see attached."),
            Self.snapshot(cc: ["ada@external.test"], subject: "Attachment"),
            Self.snapshot(bcc: ["ada@external.test"], bodyText: "Vedlagt finner du rapporten.")
        ] {
            let warning = try #require(ComposeSendGuardPolicy.warning(for: snapshot, preferences: enabled))
            #expect(warning.message.contains(ComposeSendGuardWarning.missingAttachment.message))
            #expect(warning.message.contains(ComposeSendGuardWarning.externalRecipients.message))
        }
    }

    #if os(macOS)
    private struct WarningHost: View {
        @State private var warning: ComposeSendGuardWarning?

        var body: some View {
            Color.clear.frame(width: 600, height: 400)
                .sendAnywayAlert(warning: $warning) {}
                .onAppear { warning = .missingAttachmentAndExternalRecipients }
        }
    }

    @Test("the native Send Anyway alert includes both risks and a way back")
    @MainActor
    func combinedWarningAlert() async throws {
        let window = NSWindow(contentViewController: NSHostingController(rootView: WarningHost()))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(5)
        while window.attachedSheet == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let sheet = try #require(window.attachedSheet)
        for warning in [ComposeSendGuardWarning.missingAttachment, .externalRecipients] {
            _ = try await MailHostedControl.element(in: sheet, containing: warning.message, role: .staticText)
        }
        for label in [String(localized: "Send Anyway", bundle: .module), String(localized: "Cancel", bundle: .module)] {
            _ = try await MailHostedControl.element(in: sheet, containing: label, role: .button)
        }
    }
    #endif

    private static func snapshot(
        fromEmail: String = "henrik@example.org",
        to: [String] = ["ada@example.org"],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String = "Status",
        bodyText: String = "Body",
        hasAttachments: Bool = false
    ) -> ComposeSendGuardSnapshot {
        ComposeSendGuardSnapshot(
            fromEmail: fromEmail,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            bodyText: bodyText,
            hasAttachments: hasAttachments
        )
    }
}
