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
import BrevAI
import BrevBackend
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The Settings pages of the Mac as they look with real content in them.
@Suite("Mac settings page snapshots", .serialized)
@MainActor
struct MacSettingsPagesSnapshotTests {
    private static let size = CGSize(width: 1020, height: 860)
    private static let personal = BrevAccount(
        id: "personal", displayName: "Personal", emailAddress: "robin@example.org"
    )
    private static let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "robin@example.com")

    @Test("each page starts under its tabs and says things once", arguments: [
        SettingsSection.profiles, .signature, .templates, .rules, .autoReply, .vipAndReminders, .privacy,
        .preferenceSync, .importExport, .about,
    ])
    func page(_ section: SettingsSection) async throws {
        try await capture(section, theme: .brevMonoLight)
    }

    @Test("pages stay readable in a dark theme", arguments: [SettingsSection.profiles, .rules, .autoReply])
    func darkPage(_ section: SettingsSection) async throws {
        try await capture(section, theme: .brevMonoDark)
    }

    @Test("pages without content explain what they are for", arguments: [SettingsSection.profiles, .signature, .rules])
    func emptyPage(_ section: SettingsSection) async throws {
        try await capture(section, theme: .brevMonoLight, isEmpty: true)
    }

    @Test("a profile is a name and a set of mailboxes")
    func profileEditor() {
        for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
            let size = CGSize(width: 440, height: 440)
            let view = MailProfileEditorSheet(
                profile: MailProfile(
                    id: "p1", name: "Work", sourceIDs: [MailSourceID(accountID: "work", mailboxID: "work")]
                ),
                mailboxes: Self.mailboxes, onSave: { _ in }
            )
            assertSnapshot(
                of: host(view, size: size, theme: theme),
                as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size),
                named: theme.mode == .dark ? "dark" : "light",
                record: Self.isRecording ? .all : nil
            )
        }
    }

    private static let mailboxes: [SettingsMailbox] = [personal, work].map { account in
        SettingsMailbox(
            account: account,
            mailbox: Mailbox(id: account.id, email: account.emailAddress, displayName: account.displayName),
            folders: []
        )
    }

    private func capture(
        _ section: SettingsSection, theme: BrevTheme, isEmpty: Bool = false, testName: String = #function
    ) async throws {
        let suite = "MacSettingsPages-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        if !isEmpty { try fill(store) }
        let accounts = [Self.personal, Self.work]
        let backends = accounts.map { MockBackend(account: $0, automaticDeliveryEnabled: false) }
        let view = SettingsView(
            accountStore: InMemoryAccountStore(accounts: accounts, current: Self.personal),
            activeTheme: .constant(theme),
            sectionAvailability: .allVisible,
            initialSection: section,
            initialAccounts: accounts,
            initialCurrentAccountID: Self.personal.id,
            mailboxContext: SettingsMailboxContext(
                selectedSourceID: Self.mailboxes[0].id, mailboxes: Self.mailboxes,
                sidebarSourceIDs: Self.mailboxes.map(\.id)
            ),
            settingsStore: store,
            backendProvider: { id in backends.first { $0.account.id == id } }
        )
        let hosted = host(view, size: Self.size, theme: theme)
        // Pages that ask the provider first show their answer.
        for _ in 0 ..< 12 {
            hosted.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        assertSnapshot(
            of: hosted,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: Self.size),
            named: section.rawValue,
            record: Self.isRecording ? .all : nil,
            testName: testName
        )
    }

    private static let isRecording = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"

    private func host(_ view: some View, size: CGSize, theme: BrevTheme) -> NSHostingController<some View> {
        let isDark = theme.mode == .dark
        let host = NSHostingController(rootView: view
            .frame(width: size.width, height: size.height)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .tint(theme.accent.color)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.controlActiveState, .key)
            .environment(\.locale, Locale(identifier: "en_US")))
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        host.view.frame = CGRect(origin: .zero, size: size)
        return host
    }

    private func fill(_ store: SettingsPersistenceStore) throws {
        let sources = Self.mailboxes.map(\.id)
        store.defaults.set(MailProfileStorage.encode([
            MailProfile(id: "p1", name: "Work", sourceIDs: [sources[1]]),
            MailProfile(id: "p2", name: "Home", sourceIDs: sources),
        ]), forKey: MailProfileStorage.storageKey)

        var signatures = SignatureSettings.defaults
        let signature = signatures.addSignature(
            name: "Work", body: "Robin Berg\nExample AS · +47 00 00 00 00", isEnabled: true
        )
        signatures.setDefaultSignature(signatureID: signature.id, forAccountID: Self.work.id)
        store.save(signatures)

        var templates = MessageTemplateSettings.defaults
        templates.add(MessageTemplate(id: "t1", name: "Thanks", body: "Thank you, I will look at it today."))
        templates.add(MessageTemplate(id: "t2", name: "Meeting", body: "Can we meet on Thursday?", subject: "Meeting"))
        store.save(templates)

        var rules = LocalRulesSettings.defaults
        rules.add(ServerRule(
            id: "r1", name: "Receipts", isEnabled: true,
            conditions: [.senderContains("shop@example.org")], actions: [.moveToFolder(id: "Receipts"), .markRead]
        ))
        rules.add(ServerRule(
            id: "r2", name: "Newsletters", isEnabled: false,
            conditions: [.subjectContains("Weekly")], actions: [.archive]
        ))
        store.save(rules)

        var senders = VIPSenderSettings.defaults
        senders.add(VIPSender(email: "kim@example.org", displayName: "Kim Dahl"))
        store.save(senders)
        var blocked = BlockedSendersSettings.defaults
        blocked.block("offers@example.net")
        blocked.save(to: store.defaults)

        let day = try #require(DateComponents(
            calendar: Calendar(identifier: .gregorian), year: 2026, month: 5, day: 28, hour: 9, minute: 30
        ).date)
        var reminders = FollowUpSettings.defaults
        reminders.add(FollowUpReminder(
            id: "f1", messageID: "m1", threadID: "m1", accountID: Self.personal.id,
            dueAt: day.addingTimeInterval(7 * 86400), createdAt: day
        ))
        store.save(reminders)
    }
}
#endif
