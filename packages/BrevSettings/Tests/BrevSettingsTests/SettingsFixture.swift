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
#endif
import BrevAI
import BrevBackend
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SwiftUI
import Testing

/// Settings with sample accounts and content. Nothing on its pages comes from the Mac or
/// simulator the tests run on.
@MainActor
final class SettingsFixture {
    static let personal = BrevAccount(id: "personal", displayName: "Personal", emailAddress: "robin@example.org")
    static let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "robin@example.com")
    static let accounts = [personal, work]

    static let mailboxes: [SettingsMailbox] = accounts.map { account in
        SettingsMailbox(
            account: account,
            mailbox: Mailbox(id: account.id, email: account.emailAddress, displayName: account.displayName),
            folders: folders
        )
    }

    static let folders = [
        Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
        Folder(id: "drafts", name: "Drafts", role: .drafts),
        Folder(id: "sent", name: "Sent", role: .sent),
        Folder(id: "archive", name: "Archive", role: .archive),
        Folder(id: "receipts", name: "Receipts", role: .custom, parentID: "archive"),
        Folder(id: "travel", name: "Travel", role: .custom, parentID: "receipts"),
    ]

    #if os(macOS)
    /// How much of the window the sidebar takes.
    private static let sidebarWidth: CGFloat = 236
    #endif

    let store: SettingsPersistenceStore
    private let suite = "MacSettings-" + UUID().uuidString
    let isEmpty: Bool
    /// More facts in the assistant's memory than the usual three.
    var projectFacts = 0
    private let localRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-settings-\(UUID().uuidString)", isDirectory: true)
    private lazy var backends: [any MailBackend] = Self.accounts.map {
        MockBackend(
            account: $0, extendedCapabilities: $0.id == "personal" ? [.localAttachmentIndex, .trustedSignInAssessment] : [],
            automaticDeliveryEnabled: false
        )
    } + [LocalMailBackend(store: LocalMaildirStore(rootURL: localRoot))]

    /// - Parameter isEmpty: Leaves out everything someone would have made or chosen.
    init(isEmpty: Bool = false) throws {
        self.isEmpty = isEmpty
        store = try SettingsPersistenceStore(defaults: #require(UserDefaults(suiteName: suite)))
        if !isEmpty {
            try fillMail()
            try fillAssistants()
        }
    }

    /// Puts an automatic reply and a rule on the server of the first account. The backends also
    /// have their folders ready then, so no page is drawn while it waits for them.
    func fillServer() async throws {
        for backend in backends.prefix(2) {
            let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
            _ = try await backend.folders(in: source)
            guard backend.account.id == Self.personal.id else { continue }
            let day = try Self.sampleDay
            _ = try await #require(backend.extensionService(AutoReplyManaging.self)).saveVacationResponder(
                VacationResponderDraft(
                    name: "Away", isEnabled: true, message: "I am away and will reply when I am back.",
                    startsAt: day, endsAt: day.addingTimeInterval(14 * 86400),
                    excludedRecipients: ["kim@example.org"], subject: "Away until June"
                ),
                sourceID: source
            )
            _ = try await #require(backend.extensionService(ServerRuleManaging.self)).saveServerRule(
                ServerRule(
                    id: "s1", name: "Invoices from suppliers", isEnabled: true,
                    conditions: [.subjectContains("Invoice"), .hasAttachment],
                    actions: [.moveToFolder(id: "Receipts"), .markRead]
                ),
                sourceID: source
            )
        }
    }

    func cleanUp() {
        store.defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: localRoot)
    }

    // MARK: - Pages

    /// All of Settings, open at one place.
    /// - Parameter row: The row someone picked in the search results.
    func settings(at place: SettingsPlace, theme: BrevTheme = .brevMonoLight, row: String? = nil) -> SettingsView {
        let accounts = Self.accounts
        let sources = PIMSourcesFixture.services(accountID: Self.personal.id, email: Self.personal.emailAddress)
        let view = SettingsView(
            accountStore: InMemoryAccountStore(accounts: accounts, current: Self.personal),
            activeTheme: .constant(theme),
            sectionAvailability: Self.availability,
            initialAccounts: accounts,
            initialCurrentAccountID: Self.personal.id,
            mailboxContext: SettingsMailboxContext(
                selectedSourceID: Self.mailboxes[0].id, mailboxes: Self.mailboxes,
                sidebarSourceIDs: Self.mailboxes.map(\.id)
            ),
            settingsStore: store,
            updateActions: updates,
            backendProvider: { [backends] id in backends.first { $0.account.id == id } },
            pimSourceCoordinator: isEmpty ? nil : sources.coordinator,
            pimCollectionService: isEmpty ? nil : sources.collections,
            agentMemoryController: memory
        )
        view.navigation.go(to: place)
        if let row {
            view.navigation.open(SettingsSearchEntry(section: .accounts, place: place, title: row, row: row))
        }
        return view
    }

    #if os(macOS)
    /// One page. Those that ask macOS or read shared files get sample answers.
    /// - Parameters:
    ///   - model: The assistants on the AI pages, when a test needs others than the usual ones.
    ///   - row: The row someone picked in the search results.
    func page(
        _ place: SettingsPlace, theme: BrevTheme = .brevMonoLight, model: AIAssistantsModel? = nil, row: String? = nil
    ) -> NSHostingController<some View> {
        let model = model ?? assistants()
        let page: AnyView? = switch place {
        case SettingsPlace(.notifications): AnyView(NotificationSection(
                settingsStore: store, accounts: Self.accounts, authorizationStatus: { .authorized }
            ))
        case SettingsPlace(.storage): AnyView(StorageSection(
                accounts: Self.accounts,
                backendProvider: { [backends] id in backends.first { $0.account.id == id } },
                settingsStore: store,
                attachmentConsentStore: AttachmentIndexConsentStore(defaults: store.defaults),
                loadUsage: { MailStorageUsage(mailBytes: 1_250_000_000, localFolderBytes: 32_000_000) }
            ))
        case SettingsPlace(.ai): AnyView(AISection(model: model, settingsStore: store, memoryController: memory))
        case SettingsPlace(.aiAccounts): AnyView(AIAccountsSection(model: model, accounts: Self.accounts))
        case SettingsPlace(.aiDetails): AnyView(AIDetailsSection(model: model, modelStates: modelStates))
        case SettingsPlace(.agentAccess): AnyView(AgentAccessSection(
                settingsStore: store, auditStore: auditLog, accounts: Self.accounts,
                helperPath: "/Applications/Brev.app/Contents/Helpers/brev-mcp",
                socketPath: "/Users/demo/Library/Group Containers/group.eu.brevmail.brev/mcp.sock"
            ))
        default: nil
        }
        // A page on its own leaves room for the sidebar, so it is as wide as in Settings.
        let view = page.map { AnyView($0.padding(.leading, Self.sidebarWidth)) }
            ?? AnyView(settings(at: place, theme: theme, row: row))
        return Self.host(view
            .environment(SettingsNavigationState(selected: .accounts, availability: .allVisible))
            .environment(\.settingsAccountSources, Self.mailboxes.map(\.id))
            .environment(\.settingsSearchTarget, row)
            .defaultAppStorage(store.defaults), theme: theme, fillsWindow: true)
    }

    /// Dresses a view like a window of the app.
    /// - Parameter fillsWindow: Whether it is as large as the window. Otherwise the window takes the size of the view.
    static func host(
        _ view: some View, theme: BrevTheme, fillsWindow: Bool = false
    ) -> NSHostingController<some View> {
        let isDark = theme.mode == .dark
        let host = NSHostingController(rootView: view
            .background(theme.bgPrimary.color)
            // The text width must not follow the scroll bar setting of the Mac.
            .scrollIndicators(.never)
            .brevTheme(theme)
            .tint(theme.accent.color)
            .environment(\.colorScheme, theme.mode.colorScheme)
            .environment(\.controlActiveState, .key)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, .gmt)
            // The CI Mac has Reduce Transparency on, which disables controls and adds a warning.
            .environment(\._accessibilityReduceTransparency, false))
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        if fillsWindow { host.sizingOptions = [] }
        return host
    }

    /// A picture of one page, without the sidebar next to it, once it shows `text`.
    func picture(
        of place: SettingsPlace, theme: BrevTheme, model: AIAssistantsModel? = nil, row: String? = nil, height: CGFloat,
        showing text: String
    ) async throws -> NSImage {
        // Settings is at least 600 points high. The picture of a shorter page leaves out the room below it.
        try await LoadedSettingsImage.capture(
            page(place, theme: theme, model: model, row: row), size: CGSize(width: 1000, height: max(600, height)), showing: text
        ) { view in
            let start = Self.sidebarWidth + 1
            return NSRect(x: start, y: 0, width: view.bounds.width - start, height: height)
        }
    }
    #endif

    // MARK: - Sample content

    // The iPhone app comes from the App Store, so it offers no updates and none of the Mac's own pages.
    #if os(macOS)
    private static let availability = SettingsSectionAvailability.allVisible
    private let updates = SettingsUpdateActions(
        isManualCheckAvailable: true, checkForUpdates: {}, settingsDidChange: { _ in }
    )
    #else
    private static let availability = SettingsSectionAvailability.v1Default
    private let updates = SettingsUpdateActions.unavailable
    #endif

    private static var sampleDay: Date {
        get throws {
            try #require(DateComponents(
                calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: 2026, month: 5, day: 28, hour: 9, minute: 30
            ).date)
        }
    }

    private func fillMail() throws {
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

        let day = try Self.sampleDay
        var reminders = FollowUpSettings.defaults
        reminders.add(FollowUpReminder(
            id: "f1", messageID: "m1", threadID: "m1", accountID: Self.personal.id,
            dueAt: day.addingTimeInterval(7 * 86400), createdAt: day
        ))
        store.save(reminders)

        EncryptionSettings(smimeEnabled: true, preferSign: true, preferEncrypt: false).save(to: store.defaults)
        SecurityKeyMaterialSettings(records: [
            SecurityKeyMaterialSettings.Record(
                id: "smime-1", family: .smime, label: "Work S/MIME Identity", emailAddress: "robin@example.com",
                fingerprint: "SHA256:9F86D081884C7D65", algorithm: "RSA-2048", canSign: true, canEncrypt: true,
                hasPrivateMaterial: true, trust: .trusted, importedAt: day
            ),
        ], importExport: .defaults).save(to: store.defaults)
    }

    var auditLog: AgentAccessAuditLogStore {
        let log = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        guard !isEmpty else { return log }
        for (minute, tool, summary, outcome) in [
            (0.0, "search_messages", "query_len=12 limit=20 results=4", AgentAccessAuditOutcome.allowed),
            (1.0, "archive_messages", "count=2 folder=archive ids=m1,m2", .approved),
        ] {
            log.record(AgentAccessAuditEntry(
                timestamp: Date(timeIntervalSince1970: 1_780_000_000 + minute * 60), clientName: "claude-code #4102",
                clientPID: 4102, toolName: tool, accountID: Self.personal.id, parameterSummary: summary, outcome: outcome
            ))
        }
        return log
    }
}
