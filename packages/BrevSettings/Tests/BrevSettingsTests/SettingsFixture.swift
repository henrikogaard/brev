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
    static let personal = BrevAccount(
        id: "personal", displayName: "Personal", emailAddress: "robin@example.org",
        backendIdentifier: BrevAccount.gmailAPIBackendIdentifier, backendDisplayName: "Gmail"
    )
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

    /// The day the pages are shown on, where they tell how long something lasts.
    static let now = Date(timeIntervalSince1970: 1_779_960_600)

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
            account: $0, extendedCapabilities: $0.id == "personal"
                ? [.localAttachmentIndex, .rawMessageBytes, .trustedSignInAssessment] : [],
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

    /// Two changes the server of the work account refused.
    func refuseChanges() async throws {
        let backend = try #require(backends.first { $0.account.id == Self.work.id } as? MockBackend)
        let mailbox = try await backend.currentMailbox()
        for (hours, folder, change, reason) in [
            (30.0, "Inbox", "Mark read", "The message no longer exists on the server."),
            (2.0, "Sent", "Send draft", "The connection was lost while the message was on its way. It may have been delivered."),
        ] {
            try await backend.seedConflict(ReplayConflict(
                id: UUID(), folderName: folder, operationDescription: change, failureReason: reason,
                detectedAt: Self.now.addingTimeInterval(-hours * 3600)
            ), mailboxID: mailbox.id)
        }
    }

    /// Puts a rule on the server of the first account. The backends also have their folders ready
    /// then, so no page is drawn while it waits for them.
    func fillServer() async throws {
        for backend in backends.prefix(2) {
            let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
            _ = try await backend.folders(in: source)
            guard backend.account.id == Self.personal.id else { continue }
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
    func settings(at place: SettingsPlace, theme: BrevTheme = .brevMonoLight) -> SettingsView {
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
            pimEventSyncService: isEmpty ? nil : sources.events,
            pimContactSyncService: isEmpty ? nil : sources.contacts,
            pimTaskSyncService: isEmpty ? nil : sources.tasks,
            onEnableGooglePIMFeature: { _, _, _ in },
            onEnableGooglePIMWrite: { _, _ in },
            onReauthorizeGooglePIMSource: { _, _ in },
            agentMemoryController: memory
        )
        view.navigation.go(to: place)
        return view
    }

    /// A page that asks the system, the Keychain or a mail server, with sample answers instead.
    /// Nil for the pages that need none.
    private func sampled(_ place: SettingsPlace, model: AIAssistantsModel) -> AnyView? {
        switch place {
        case SettingsPlace(.notifications): AnyView(NotificationSection(
                settingsStore: store, accounts: Self.accounts,
                authorizationStatus: { .authorized }, backgroundMail: { .available }
            ))
        case SettingsPlace(.storage): AnyView(StorageSection(
                accounts: Self.accounts,
                backendProvider: { [backends] id in backends.first { $0.account.id == id } },
                settingsStore: store,
                attachmentConsentStore: AttachmentIndexConsentStore(defaults: store.defaults),
                loadUsage: { MailStorageUsage(mailBytes: 1_250_000_000, localFolderBytes: 32_000_000) }
            ))
        case SettingsPlace(.autoReply): AnyView(AutoReplySection(
                settingsStore: store, accounts: Self.accounts, now: { Self.now }
            ) { [isEmpty] id in
                isEmpty ? nil : id == Self.personal.id ? SampleAutoReplyService(Self.reply) : SampleAutoReplyService()
            })
        case SettingsPlace(.encryption): AnyView(EncryptionSection(
                settingsStore: store,
                materialStore: SampleKeychain(["own": Data("sample".utf8), "ola": Data("sample".utf8)])
            ))
        case SettingsPlace(.ai): AnyView(AISection(model: model, settingsStore: store, memoryController: memory))
        case SettingsPlace(.aiAccounts): AnyView(AIAccountsSection(model: model, accounts: Self.accounts))
        #if os(macOS)
        case SettingsPlace(.aiDetails): AnyView(AIDetailsSection(model: model, modelStates: modelStates))
        case SettingsPlace(.agentAccess): AnyView(AgentAccessSection(
                settingsStore: store, auditStore: auditLog, accounts: Self.accounts,
                helperPath: "/Applications/Brev.app/Contents/Helpers/brev-mcp",
                socketPath: "/Users/demo/Library/Group Containers/group.eu.brevmail.brev/mcp.sock"
            ))
        #endif
        default: nil
        }
    }

    #if os(iOS)
    /// One page as Settings shows it on iPhone.
    func page(_ place: SettingsPlace) -> AnyView {
        guard let page = sampled(place, model: assistants()) else { return AnyView(settings(at: place, theme: .brevPaper)) }
        return AnyView(
            NavigationStack {
                page
                    .navigationTitle(place.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .environment(SettingsNavigationState(selected: .accounts))
            .brevPreferenceStore(store.defaults)
        )
    }
    #endif

    #if os(macOS)
    /// One page. Those that ask macOS or read shared files get sample answers.
    /// - Parameters:
    ///   - model: The assistants on the AI pages, when a test needs others than the usual ones.
    ///   - row: The row someone picked in the search results.
    func page(
        _ place: SettingsPlace, theme: BrevTheme = .brevMonoLight, model: AIAssistantsModel? = nil, row: String? = nil
    ) -> NSHostingController<some View> {
        // A page on its own leaves room for the sidebar, so it is as wide as in Settings.
        let view = sampled(place, model: model ?? assistants()).map { page in
            AnyView(page
                .padding(.leading, Self.sidebarWidth)
                // Settings puts a way back above the title of a page that another one opens.
                .environment(\.settingsBackLink, place.path.isEmpty ? nil : SettingsBackLink(
                    title: place.page.title, action: {}
                )))
        } ?? AnyView(settings(at: place, theme: theme))
        return Self.host(view
            .environment(SettingsNavigationState(selected: .accounts, availability: .allVisible))
            .environment(\.settingsAccountSources, Self.mailboxes.map(\.id))
            .environment(\.settingsSearchTarget, row)
            .brevPreferenceStore(store.defaults), theme: theme, fillsWindow: true)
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

    /// A picture of one page from top to bottom, without the sidebar next to it, once it shows `text`.
    func picture(
        of place: SettingsPlace, theme: BrevTheme, model: AIAssistantsModel? = nil, showing text: String
    ) async throws -> NSImage {
        // Higher than any page, so everything on it is in the picture.
        try await LoadedSettingsImage.capture(
            page(place, theme: theme, model: model), size: CGSize(width: 1000, height: 2400), showing: text
        ) { view in
            let start = Self.sidebarWidth + 1
            return NSRect(x: start, y: 0, width: view.bounds.width - start, height: Self.end(of: view))
        }
    }

    /// Where the page to the right of the sidebar ends.
    private static func end(of view: NSView) -> CGFloat {
        var views = [view]
        var end: CGFloat = 0
        while let next = views.popLast() {
            views += next.subviews
            guard let page = next as? NSScrollView, let content = page.documentView else { continue }
            let frame = page.convert(page.bounds, to: view)
            // The list in the sidebar ends where the page begins. The page itself may reach under the sidebar.
            if frame.maxX > sidebarWidth { end = max(end, frame.minY + content.frame.height) }
        }
        return min(end, view.bounds.height)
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

        RecentRecipientStore(defaults: store.defaults).record([
            ("Nora Lind", "nora@example.org"), ("Ola Vik", "ola@example.com"), (nil, "billing@shop.example"),
        ].enumerated().map { offset, person in
            RecentRecipientObservation(
                accountID: Self.personal.id, displayName: person.0, email: person.1,
                date: day.addingTimeInterval(-Double(offset) * 86400), wasSentTo: true
            )
        })

        EncryptionSettings(smimeEnabled: true, preferSign: true, preferEncrypt: false).save(to: store.defaults)
        // Far from the day the tests run, so the state of a certificate never changes.
        let noon = day.addingTimeInterval(2.5 * 3600)
        SecurityKeyMaterialSettings(records: [
            Self.certificate(
                "own",
                of: "Robin Berg",
                "robin@example.com",
                isOwn: true,
                until: noon.addingTimeInterval(5000 * 86400)
            ),
            Self.certificate("anna", of: "Anna Berg", "anna@example.org", until: noon.addingTimeInterval(-2000 * 86400)),
            Self.certificate("ola", of: "Ola Vik", "ola@example.com", until: noon.addingTimeInterval(4000 * 86400)),
        ]).save(to: store.defaults)
    }

    static func certificate(
        _ id: String, of name: String, _ address: String, isOwn: Bool = false, until end: Date
    ) -> SecurityKeyMaterialSettings.Record {
        SecurityKeyMaterialSettings.Record(
            id: id, family: .smime, label: name, emailAddress: address, fingerprint: "9F86 D081 884C 7D65", algorithm: "RSA 2048",
            canSign: isOwn, canEncrypt: true, hasPrivateMaterial: isOwn, trust: .trusted, importedAt: now, expiresAt: end
        )
    }

    /// The reply of someone who is away for twelve more days.
    static let reply = VacationResponderSettings(
        id: "r1", name: "Reply", isEnabled: true,
        message: "Hi,\n\nThank you for your message. I'm away until 9 June and will answer when I'm back.\n\nRobin",
        schedule: VacationResponderSchedule(endsAt: now.addingTimeInterval(12 * 86400)), subject: "I'm away"
    )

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
