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

#if os(iOS)
import BrevAI
import BrevBackend
@testable import BrevMail
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

@Suite("Phone mailbox snapshots", .serialized)
@MainActor
struct PhoneMailboxSnapshotTests {
    private actor PickerTokenStore: TokenStore {
        func token(for accountID: String) async -> Token? { nil }
        func setToken(_ token: Token, for accountID: String) async throws {}
        func clearToken(for accountID: String) async {}
    }

    @Test("Ask Brev shows the mailbox, provider and editable questions on a folded phone")
    func askBrev() {
        let theme = BrevTheme.graphite.withActionAccent
        let source = MailSourceID(accountID: "studio", mailboxID: "office")
        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: AppleIntelligenceAIBackend(transparencyLabel: "On this iPhone"),
            actionSourceScope: .init(sourceID: source, accountName: "Studio", mailboxName: nil,
                                     mailboxAddress: "alex@example.org"),
            search: { _, _ in [] }, onOpenCard: { _ in }, onReplyCard: { _ in },
            availabilityOverride: .init(settings: AIWriterSettings(isEnabled: true, consentGiven: true),
                                        hasProviderBackend: true)
        )
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .dark
        assertSnapshot(of: host, as: .image(size: CGSize(width: 340, height: 540), traits: .init(displayScale: 2)),
                       named: "graphite",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Home keeps Ask, the next plan and replies in view", arguments: [false, true])
    func home(dark: Bool) {
        let theme = (dark ? BrevTheme.graphite : .paper).withActionAccent
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9))!
        let source = MailSourceID(accountID: "studio", mailboxID: "office")
        let person = Correspondent(name: "Ingrid Dahl", email: "ingrid@example.org")
        let header = MessageHeader(id: "1", threadID: "1", folderID: "inbox", from: person,
                                   subject: "Choose photos for the winter edition", snippet: "",
                                   date: now.addingTimeInterval(-900), isRead: false)
        let schedule = ProactiveScheduleBriefing(
            todayEvents: [
                snapshotMeeting(title: "Design review", start: now.addingTimeInterval(300), end: now.addingTimeInterval(3600))
            ],
            conflicts: [],
            dueTasks: [ProactiveTaskItem(id: "1", title: "Send the proofs", listName: "Work", due: now, isOverdue: false)]
        )
        let digest = TodayDigest(
            waitingOnYou: [.init(sourceID: source, header: header, person: person)],
            waitingOnYouCount: 1,
            briefing: TodayProactiveBriefing(schedule: schedule, alerts: [], quickSweep: .empty,
                                             memoryContext: [], generatedAt: now)
        )
        let view = TodayPageView(
            displayName: "Alex", refreshKey: 1, load: { _ in digest }, onOpen: { _ in }, onAsk: {},
            onOpenInbox: {}, profileName: "Studio", onOpenCalendar: {}, onOpenTasks: {}, now: now, preloaded: digest
        )
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(size: CGSize(width: 340, height: 580), traits: .init(displayScale: 2)),
                       named: dark ? "graphite" : "paper",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("the email-only picker explains the next step in both appearances", arguments: [false, true])
    func accountPicker(dark: Bool) {
        let session = AppSession(
            accountStore: InMemoryAccountStore(), tokenStore: PickerTokenStore(),
            imapAccountDiscoveryCoordinator: { _ in fatalError("snapshot") }
        )
        let view = MailAccountSetupSheet(session: session, onClose: {})
            .brevTheme(dark ? .brevMonoDark : .brevMonoLight)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("iPhone onboarding introduces the optional services before sign-in")
    func organizerPicker() {
        let session = AppSessionTests.organizerSession(provider: BrevAccount.imapSMTPBackendIdentifier)
        let host = lightHost(LoginView(session: session).brevTheme(.brevMonoLight))
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: "services",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("the last setup step offers calendar, contacts and tasks", arguments: [false, true])
    func accountServices(dark: Bool) async throws {
        let services = try AccountServicesSetupFixture.setup()
        await services.model.load()
        let view = AccountServicesSetupView(account: services.account, model: services.model, onFinish: {})
            .brevTheme(dark ? .brevMonoDark : .brevMonoLight)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("the Outbox fits a phone", arguments: [false, true])
    func outbox(accessibility: Bool) {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = OutboxFixture.list()
            .brevSheetAppearance(theme)
            .background(theme.bgPrimary.color.ignoresSafeArea())
            .environment(\.dynamicTypeSize, accessibility ? .accessibility3 : .large)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraLarge : .large)
        ])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits),
                       named: accessibility ? "accessibility" : "standard",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    // UIKit controls otherwise inherit the simulator's last appearance during a light fixture.
    private func lightHost<Content: View>(_ view: Content) -> UIHostingController<Content> {
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .light
        return host
    }

    @Test("attachment controls retain their tap targets when selected and unselected")
    func attachmentToggle() {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { selected in
                HStack {
                    AttachmentReadingToggle(isIncluded: .constant(selected))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        let host = lightHost(view)
        let size = host.sizeThatFits(in: CGSize(width: 320, height: 500))
        #expect(size.height >= 88)
        #expect(size.width <= 320)
        assertSnapshot(of: host, as: .image(size: size, traits: .init(displayScale: 2)),
                       named: "attachment-controls",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Profiles list the built-in one, your own and the way to a new one", arguments: [false, true])
    func profiles(hasOwn: Bool) throws {
        let defaults = try #require(UserDefaults(suiteName: "PhoneProfiles-" + UUID().uuidString))
        let account = BrevAccount.preview
        let mailboxes = MockBackend.previewMailboxes(for: account).map { mailbox in
            SettingsMailbox(account: account, mailbox: mailbox, folders: [])
        }
        if hasOwn {
            let work = MailProfile(id: "work", name: "Work", sourceIDs: mailboxes.suffix(1).map(\.id))
            defaults.set(MailProfileStorage.encode([work]), forKey: MailProfileStorage.storageKey)
        }
        let view = MailProfilesSheet(
            context: SettingsMailboxContext(mailboxes: mailboxes, sidebarSourceIDs: mailboxes.map(\.id)),
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            onClose: {}
        )
        .brevTheme(hasOwn ? .brevMonoLight : .brevMonoDark)
        .environment(\.colorScheme, hasOwn ? .light : .dark)
        .environment(\.horizontalSizeClass, .compact)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = hasOwn ? .light : .dark
        // Attach the sheet before measuring the scroll view's navigation inset.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 610))
        window.overrideUserInterfaceStyle = host.overrideUserInterfaceStyle
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2), .init(horizontalSizeClass: .compact),
            .init(userInterfaceStyle: host.overrideUserInterfaceStyle),
        ])
        assertSnapshot(of: host, as: .image(size: window.bounds.size, traits: traits),
                       named: hasOwn ? "work" : "none",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Mailboxes pairs leading Settings with inline Favorites Edit")
    func mailboxesToolbar() {
        let account = BrevAccount(id: "account", displayName: "Henrik", emailAddress: "me@example.org")
        let source = MailSourceID(accountID: account.id, mailboxID: "private")
        let section = MailSourceSection(
            id: source,
            account: account,
            mailbox: Mailbox(id: "private", email: "me@example.org", displayName: "Personal"),
            folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 3)]
        )
        let view = NavigationStack {
            FolderSidebar(
                navigation: MailNavigationState(),
                folders: [],
                sourceSections: [section],
                profiles: [.allMailboxes(sourceIDs: [source])],
                activeProfileID: MailProfile.allMailboxesID,
                onSelectProfile: { _ in },
                onManageProfiles: {},
                onOpenSettings: {}
            )
            .navigationTitle("Mailboxes")
        }
        .frame(width: 390, height: 844)
        .brevTheme(.brevMonoLight)
        .environment(\.colorScheme, .light)
        let host = lightHost(view)
        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: "mailboxes-toolbar",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Favorites editor distinguishes account inboxes and optional shortcuts")
    func favoritesEditor() {
        let account = BrevAccount(id: "account", displayName: "Henrik", emailAddress: "me@example.org")
        let sections = ["Personal", "Work"].map { name in
            MailSourceSection(id: MailSourceID(accountID: account.id, mailboxID: name), account: account,
                              mailbox: Mailbox(id: name, email: "me@example.org", displayName: name),
                              folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 3),
                                        Folder(id: "drafts", name: "Drafts", role: .drafts, totalCount: 2),
                                        Folder(id: "sent", name: "Sent", role: .sent)])
        }
        let candidates = MailboxFavorite.candidates(sections: sections)
        var preferences = MailboxFavorites(data: Data())
        preferences.setVisible(true, id: candidates[3].id)
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let view = MailboxFavoritesEditor(data: .constant(preferences.data), candidates: candidates)
            .brevSheetAppearance(theme)
            .background(theme.bgPrimary.color.ignoresSafeArea())
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: "favorites-editor",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Favorites keep long account identities readable at accessibility text sizes")
    func accessibleFavorites() throws {
        let defaults = try #require(UserDefaults(suiteName: "AccessibleFavorites-" + UUID().uuidString))
        let account = BrevAccount(id: "account", displayName: "Harbour Logistics", emailAddress: "team@example.org")
        let mailbox = Mailbox(id: "operations", email: "team@example.org", displayName: "International Operations")
        let source = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        let sections = [MailSourceSection(id: source, account: account, mailbox: mailbox,
                                          folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 123),
                                                    Folder(id: "drafts", name: "Drafts", role: .drafts, totalCount: 3)])]
        let candidates = MailboxFavorite.candidates(sections: sections)
        var preferences = MailboxFavorites(data: Data())
        preferences.setVisible(true, id: candidates[2].id)
        defaults.set(preferences.data, forKey: MailboxFavorites.storageKey)
        let view = FolderSidebar(navigation: MailNavigationState(), folders: [], sourceSections: sections)
            .defaultAppStorage(defaults)
            .brevTheme(.brevMonoLight)
            .environment(\.dynamicTypeSize, .accessibility3)
            .background(BrevTheme.brevMonoLight.bgSecondary.color)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: .accessibilityExtraLarge)
        ])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits), named: "accessible-favorites",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("phone settings uses compact task categories with readable large text", arguments: [false, true])
    func settingsCategories(accessibility: Bool) throws {
        let defaults = try #require(UserDefaults(suiteName: "PhoneSettings-" + UUID().uuidString))
        let view = SettingsView(accountStore: InMemoryAccountStore(), activeTheme: .constant(.brevMonoLight),
                                settingsStore: SettingsPersistenceStore(defaults: defaults))
            .brevTheme(.brevMonoLight)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, accessibility ? .accessibility3 : .large)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [.init(displayScale: 2),
                                                    .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraLarge :
                                                        .large)])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits),
                       named: accessibility ? "accessibility" : "standard",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("expanded inbox keeps parent and reply typography coherent", arguments: [false, true])
    func expandedInbox(accessibility: Bool) {
        let header = MessageHeader(id: "parent", threadID: "thread", folderID: "inbox",
                                   from: Correspondent(name: "Marte Solheim", email: "marte@example.org"),
                                   subject: "Stavanger rollout — terminal go-live window",
                                   snippet: "We can take the terminal offline Tuesday morning.", date: .distantPast,
                                   isRead: false)
        let reply = MessageHeader(id: "reply", threadID: "thread", folderID: "inbox",
                                  from: Correspondent(name: "Ingrid Halvorsen", email: "ingrid@example.org"),
                                  subject: header.subject, snippet: "Tuesday works. I'll have the rollback plan signed off.",
                                  date: .distantPast, isRead: false)
        let view = ScrollView {
            VStack(spacing: 0) {
                MessageListRow(header: header, threadCount: 2, isSelected: true, isChecked: false,
                               isInSelectionMode: false, isPinned: false, isThreadExpanded: true, showAvatar: true,
                               previewLineCount: 1, isCompactWidth: true, fontFamily: .system, textSize: .medium,
                               density: .comfortable, showsAbsoluteArrivalTime: false, sourceContext: nil,
                               isBlockedSender: false, hasFollowUp: false, onActivate: {}, onToggleCheck: {}, onToggleThread: {})
                ThreadInlineChildRow(header: reply, isSelected: false, onSelect: {})
            }
        }
        .brevTheme(.brevMonoLight)
        .environment(\.dynamicTypeSize, accessibility ? .accessibility3 : .large)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [.init(displayScale: 2),
                                                    .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraLarge :
                                                        .large)])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits),
                       named: accessibility ? "expanded-accessibility" : "expanded-standard",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Search suggestions fill the phone pane in Graphite and Paper", arguments: [true, false])
    func searchPanel(dark: Bool) {
        let sender = MailSearchSenderSuggestion(email: "studio@example.org", name: "Studio North")
        let set = MailSearchSuggestionSet(senders: [sender], fieldTokens: [.field(.from), .field(.subject)])
        let theme = (dark ? BrevTheme.graphite : .paper).withActionAccent
        let panel = MailSearchSuggestionPanel(
            navigation: MailNavigationState(searchText: "Studio"), recents: .constant([]),
            set: set, executions: [], finish: {}
        )
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        let host = UIHostingController(rootView: panel)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(size: CGSize(width: 390, height: 292), traits: .init(displayScale: 2)),
                       named: dark ? "graphite" : "paper",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("a sender prefix leaves room for message results above the keyboard", arguments: [true, false])
    func liveSearchResults(dark: Bool) {
        let theme = (dark ? BrevTheme.graphite : .paper).withActionAccent
        let headers = ["Your weekly playlist", "Your new track is ready"].map { subject in
            MessageHeader(id: subject, threadID: subject, folderID: "inbox",
                          from: Correspondent(name: "Suno", email: "studio@example.org"),
                          subject: subject, snippet: "Listen to your latest tracks.",
                          date: Date(timeIntervalSince1970: 1_779_960_600), isRead: false)
        }
        let navigation = MailNavigationState(searchText: "Sun", currentFolderHeaders: headers)
        let set = MailSearchSuggestions.make(typedText: navigation.searchFreeText, tokens: [], headers: headers,
                                             recents: ["Sunday"], offersFieldTokens: true)
        let view = ScrollView {
            VStack(spacing: 0) {
                ForEach(headers) { header in
                    MessageListRow(
                        header: header, threadCount: 1, isSelected: false, isChecked: false,
                        isInSelectionMode: false, isPinned: false, isThreadExpanded: false,
                        showAvatar: true, previewLineCount: 1, isCompactWidth: true,
                        fontFamily: .system, textSize: .medium, density: .comfortable,
                        showsAbsoluteArrivalTime: true, sourceContext: nil,
                        isBlockedSender: false, hasFollowUp: false,
                        referenceDate: Date(timeIntervalSince1970: 1_780_128_000),
                        onActivate: { navigation.selectMessage(header, from: headers) }, onToggleCheck: {}, onToggleThread: {}
                    )
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MailSearchSuggestionStrip(navigation: navigation, set: set, executions: [], finish: {})
        }
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(size: CGSize(width: 390, height: 292), traits: .init(displayScale: 2)),
                       named: dark ? "graphite" : "paper",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("the count sits above the results and the scope beside the field", arguments: [true, false])
    func searchCountAndScope(dark: Bool) {
        let theme = (dark ? BrevTheme.graphite : .paper).withActionAccent
        let view = VStack(spacing: 0) {
            MailSearchResultHeader(resultCount: 2, isSearching: false)
            MailSearchResultHeader(resultCount: 50, isSearching: false, hasMore: true)
            Spacer(minLength: 0)
            MailSearchScopeRow(scope: .constant(.allMailboxes))
        }
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        assertSnapshot(of: host, as: .image(size: CGSize(width: 390, height: 140), traits: .init(displayScale: 2)),
                       named: dark ? "graphite" : "paper",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("search scope and filters fit a compact phone")
    func compactSearchOptions() {
        let view = MailSearchOptionsBar(execution: .constant(.cacheThenServer),
                                        availableExecutions: [.cacheOnly, .cacheThenServer, .serverOnly],
                                        folderScope: .constant(false), fieldScope: .constant(.all))
            .brevTheme(.brevMonoLight)
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 320, height: 100), traits: .init(displayScale: 2)),
                       named: "compact-search-options",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("invalid recipient shows a visible correction")
    func invalidRecipient() {
        let view = RecipientChipField(label: "To", recipients: .constant(["not-an-email"]), inputText: .constant(""))
            .padding(12).brevTheme(.brevMonoLight)
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 320, height: 170), traits: .init(displayScale: 2)),
                       named: "invalid-recipient",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("detached reader controls have touch-sized layout")
    func detachedReader() {
        let header = MessageHeader(id: "message", threadID: "thread", folderID: "inbox",
                                   from: Correspondent(name: "Harbour Logistics", email: "team@example.org"),
                                   subject: "Terminal update", snippet: "Preview", date: .distantPast)
        let view = MessageDetailView(backend: MockBackend(), header: header,
                                     allFolders: MockBackend.previewFolders, closeWindow: {})
            .environment(\.horizontalSizeClass, .regular)
            .brevTheme(.brevMonoLight)
            .htmlBodyRenderTarget(.staticSnapshot)
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 660, height: 560),
                                            traits: .init(displayScale: 2)), named: "detached-reader",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("summary retry has a touch-sized layout")
    func summaryRetry() {
        let view = ThreadAISummaryPanel(
            state: .failure(message: "The AI service took too long to answer. Try again.", providerLabel: "OpenAI"),
            onRetry: {}
        )
        .brevTheme(.brevMonoLight)
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 350, height: 220),
                                            traits: .init(displayScale: 2)), named: "summary-retry",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("compose actions fit a narrow regular-width scene")
    func narrowCompose() {
        let backend = MockBackend()
        let view = ComposeView(backend: backend, from: backend.account,
                               signatureContext: ComposeSignatureContext(
                                   selectedSignatureID: "work",
                                   options: [.init(id: "work", title: "Work signature", body: "Best regards")]
                               ))
                               .environment(\.horizontalSizeClass, .regular)
                               .brevTheme(.brevMonoLight)
                               .htmlBodyRenderTarget(.staticSnapshot)
        let host = lightHost(view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 660, height: 560),
                                            traits: .init(displayScale: 2)), named: "narrow-compose",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("conversation metadata stays secondary at phone text sizes", arguments: [false, true])
    func conversation(accessibility: Bool) throws {
        let header = MessageHeader(
            id: "message", threadID: "thread", folderID: "inbox",
            from: Correspondent(name: "Marte Solheim", email: "marte@example.org"),
            subject: "Stavanger rollout — terminal go-live window",
            snippet: "The rollback plan is ready.", date: .distantPast
        )
        let defaults = try #require(UserDefaults(suiteName: "PhoneReader-" + UUID().uuidString))
        let view = ThreadConversationView(
            threadHeaders: [header], backend: MockBackend(),
            mailboxLabel: "henrik@ogard.example",
            navigation: MailNavigationState(selectedMessageID: header.id),
            preloadedBodies: [header.id: RenderedBody(html: nil,
                                                      plainText: "Hi team,\n\nThe rollback plan is ready. We can confirm Tuesday's launch window.\n\nThanks,\nMarte",
                                                      attachments: [])],
            showsAvatars: false, autoScrollsToExpandedMessage: false,
            dateTextProvider: { _ in "10:38" }
        )
        .brevTheme(.brevMonoLight)
        .htmlBodyRenderTarget(.staticSnapshot)
        .defaultAppStorage(defaults)
        .environment(\.dynamicTypeSize, accessibility ? .accessibility5 : .large)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraExtraExtraLarge : .large)
        ])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits),
                       named: accessibility ? "accessibility" : "standard",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("phone compose stays inside the viewport", arguments: [false, true])
    func phoneCompose(accessibility: Bool) {
        let backend = MockBackend()
        let view = ComposeView(backend: backend, from: backend.account)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, accessibility ? .accessibility5 : .large)
            .brevTheme(.brevMonoLight)
            .htmlBodyRenderTarget(.staticSnapshot)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraExtraExtraLarge : .large)
        ])
        assertSnapshot(of: host, as: .image(size: CGSize(width: 320, height: 720),
                                            traits: traits),
                       named: accessibility ? "accessibility" : "standard",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Folder icon and color editor fits a phone", arguments: [false, true])
    func folderAppearance(accessibility: Bool) {
        let view = FolderAppearanceEditor(
            title: "Travel", role: .custom, symbol: "folder",
            inherited: FolderAppearance(icon: .briefcase, color: .teal),
            initial: FolderAppearance(icon: .airplane)
        ) { _ in }
            .environment(\.dynamicTypeSize, accessibility ? .accessibility3 : .large)
            .brevTheme(accessibility ? .brevMonoLight : .brevMonoDark)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = accessibility ? .light : .dark
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: accessibility ? .accessibilityExtraLarge : .large)
        ])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits),
                       named: accessibility ? "accessibility" : "dark",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("phone folder hierarchy", arguments: [false, true])
    func mailboxes(dark: Bool) throws {
        let theme = (dark ? BrevTheme.brevMonoDark : .brevMonoLight).withActionAccent
        let defaults = try #require(UserDefaults(suiteName: "PhoneMailboxSnapshots-" + UUID().uuidString))
        let navigation = MailNavigationState()
        let account = BrevAccount(id: "account", displayName: "Personal", emailAddress: "me@example.org")
        let mailbox = Mailbox(id: "personal", email: "me@example.org", displayName: "Personal", isPrimary: true)
        let source = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        navigation.selectFolder("inbox", in: source)
        let host = UIHostingController(rootView: NavigationStack {
            FolderSidebar(navigation: navigation, folders: [], sourceSections: [
                MailSourceSection(id: source, account: account, mailbox: mailbox,
                                  folders: MockBackend.previewFolders)
            ], onOpenCalendar: {}, onOpenContacts: {}, onOpenTasks: {})
                .navigationTitle("Mailboxes")
                .navigationBarTitleDisplayMode(.large)
        }
        .background(theme.bgSecondary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .defaultAppStorage(defaults))
        assertSnapshot(of: host,
                       as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("phone sidebar distinguishes account sections from nested folders", arguments: [false, true])
    func twoAccountMailboxes(dark: Bool) throws {
        let theme = (dark ? BrevTheme.brevMonoDark : .brevMonoLight).withActionAccent
        let defaults = try #require(UserDefaults(suiteName: "TwoAccountSidebar-" + UUID().uuidString))
        let navigation = MailNavigationState()
        let account = BrevAccount(id: "account", displayName: "Henrik Øgård", emailAddress: "henrik@example.org")
        let personal = Mailbox(id: "personal", email: "personal@example.org", displayName: "Personal", isPrimary: true)
        let work = Mailbox(id: "work", email: "work@example.org", displayName: "Harbour Logistics and Operations")
        let personalSource = MailSourceID(accountID: account.id, mailboxID: personal.id)
        let workSource = MailSourceID(accountID: account.id, mailboxID: work.id)
        try defaults.set(JSONEncoder().encode(Set([personalSource, workSource])), forKey: "mailbox.disclosureState")
        navigation.selectFolder("inbox", in: workSource)
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
            Folder(id: "drafts", name: "Drafts", role: .drafts),
            Folder(id: "archive", name: "Archive", role: .archive),
            Folder(id: "receipts", name: "Receipts", role: .custom, parentID: "archive"),
            Folder(id: "software", name: "Software", role: .custom, parentID: "receipts")
        ]
        let view = NavigationStack {
            FolderSidebar(navigation: navigation, folders: [], sourceSections: [
                MailSourceSection(id: personalSource, account: account, mailbox: personal, folders: folders),
                MailSourceSection(id: workSource, account: account, mailbox: work, folders: Array(folders.prefix(2)))
            ])
            .navigationTitle("Mailboxes")
            .navigationBarTitleDisplayMode(.large)
        }
        .background(theme.bgSecondary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .defaultAppStorage(defaults)
        let host = UIHostingController(rootView: view)
        assertSnapshot(of: host,
                       as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("mailboxes list with apps at the largest accessibility size")
    func mailboxesAccessibility5() throws {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let defaults = try #require(UserDefaults(suiteName: "MailboxesAX5-" + UUID().uuidString))
        let navigation = MailNavigationState()
        let account = BrevAccount(id: "account", displayName: "Henrik Øgård", emailAddress: "henrik@example.org")
        let personal = Mailbox(
            id: "personal",
            email: "personal@example.org",
            displayName: "Henrik Øgård (private)",
            isPrimary: true
        )
        let personalSource = MailSourceID(accountID: account.id, mailboxID: personal.id)
        try defaults.set(JSONEncoder().encode(Set([personalSource])), forKey: "mailbox.disclosureState")
        navigation.selectUnifiedInbox()
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
            Folder(id: "drafts", name: "Drafts", role: .drafts),
            Folder(id: "sent", name: "Sent", role: .sent)
        ]
        let view = NavigationStack {
            FolderSidebar(
                navigation: navigation, folders: [],
                sourceSections: [MailSourceSection(id: personalSource, account: account, mailbox: personal, folders: folders)],
                onOpenCalendar: {}, onOpenContacts: {}, onOpenTasks: {}
            )
            .navigationTitle("Mailboxes")
            .navigationBarTitleDisplayMode(.large)
        }
        .background(theme.bgSecondary.color)
        .brevTheme(theme)
        .environment(\.dynamicTypeSize, .accessibility5)
        .defaultAppStorage(defaults)
        let host = lightHost(view)
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        ])
        assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: traits), named: "ax5",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("iPad sidebar wraps long account names instead of truncating them")
    func ipadSidebarLongAccountName() throws {
        let theme = BrevTheme.brevMonoLight.withActionAccent
        let defaults = try #require(UserDefaults(suiteName: "IPadSidebar-" + UUID().uuidString))
        let navigation = MailNavigationState()
        let account = BrevAccount(id: "account", displayName: "Henrik Øgård", emailAddress: "henrik@example.org")
        let personal = Mailbox(
            id: "personal",
            email: "personal@example.org",
            displayName: "Henrik Øgård (private)",
            isPrimary: true
        )
        let work = Mailbox(id: "work", email: "work@example.org", displayName: "Henrik Øgård (work, Harbour Logistics)")
        let personalSource = MailSourceID(accountID: account.id, mailboxID: personal.id)
        let workSource = MailSourceID(accountID: account.id, mailboxID: work.id)
        try defaults.set(JSONEncoder().encode(Set([personalSource])), forKey: "mailbox.disclosureState")
        navigation.selectFolder("inbox", in: personalSource)
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
            Folder(id: "drafts", name: "Drafts", role: .drafts)
        ]
        let view = NavigationStack {
            FolderSidebar(navigation: navigation, folders: [], sourceSections: [
                MailSourceSection(id: personalSource, account: account, mailbox: personal, folders: folders),
                MailSourceSection(id: workSource, account: account, mailbox: work, folders: folders)
            ])
            .navigationTitle("Mailboxes")
            .navigationBarTitleDisplayMode(.large)
        }
        .background(theme.bgSecondary.color)
        .brevTheme(theme)
        .defaultAppStorage(defaults)
        let host = lightHost(view)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 320, height: 640), traits: .init(displayScale: 2)),
                       named: "ipad-sidebar",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("phone message typography (search is the system field, not drawn here)", arguments: [false, true])
    func inbox(dark: Bool) {
        let theme = (dark ? BrevTheme.brevMonoDark : .brevMonoLight).withActionAccent
        let header = MessageHeader(
            id: "message", threadID: "thread", folderID: "inbox",
            from: Correspondent(name: "Harbour Logistics", email: "team@example.org"),
            subject: "Stavanger rollout — terminal go-live window",
            snippet: "We can take the terminal offline Tuesday morning. Does that work for you?",
            date: .distantPast, isRead: false
        )
        let view = VStack(spacing: 0) {
            MessageListRow(
                header: header, threadCount: 1, isSelected: false, isChecked: false,
                isInSelectionMode: false, isPinned: false, isThreadExpanded: false,
                showAvatar: true, previewLineCount: 1, isCompactWidth: true,
                fontFamily: .system, textSize: .medium, density: .comfortable,
                showsAbsoluteArrivalTime: true, sourceContext: nil,
                isBlockedSender: false, hasFollowUp: false,
                onActivate: {}, onToggleCheck: {}, onToggleThread: {}
            )
            Spacer()
        }
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        let host = UIHostingController(rootView: view)
        assertSnapshot(of: host,
                       as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test(
        "Norwegian compact accessibility heading stays visible without truncation in the navigation bar",
        arguments: [DynamicTypeSize.accessibility3, .accessibility5]
    )
    func compactAccessibilityHeading(size: DynamicTypeSize) {
        let theme = BrevTheme.graphite.withActionAccent
        let category: UIContentSizeCategory = size == .accessibility5
            ? .accessibilityExtraExtraExtraLarge
            : .accessibilityExtraLarge
        let maxWidth = MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: size.isAccessibilitySize,
            isVerticalSplit: false,
            roomyContainerWidth: 390
        )
        let view = NavigationStack {
            VStack(spacing: 0) {
                Color.clear.frame(height: 1)
                Spacer()
            }
            .background(theme.bgPrimary.color)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {} label: {
                        Label("Back", systemImage: "chevron.backward").labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {} label: {
                        Label("Search", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .principal) {
                    MailCompactListHeading(
                        title: "Innboks",
                        subtitle: "11 uleste",
                        unreadCount: 11,
                        isCompactWidth: true,
                        maxWidth: maxWidth
                    )
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {} label: {
                        Label("Filter", systemImage: "line.3.horizontal.decrease").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .brevTheme(theme)
        .environment(\.colorScheme, .dark)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.dynamicTypeSize, size)
        .environment(\.locale, Locale(identifier: "nb_NO"))

        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .dark
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2),
            .init(horizontalSizeClass: .compact),
            .init(userInterfaceStyle: .dark),
            .init(preferredContentSizeCategory: category)
        ])
        assertSnapshot(
            of: host,
            as: .image(size: CGSize(width: 390, height: 140), traits: traits),
            named: size == .accessibility5 ? "nb-ax5" : "nb-ax3",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
