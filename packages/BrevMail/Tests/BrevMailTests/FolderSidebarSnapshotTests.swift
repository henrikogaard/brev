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
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// Snapshot coverage for global sidebar controls above the account tree.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Folder sidebar snapshots")
@MainActor
struct FolderSidebarSnapshotTests {
    @Test("Desktop switcher has four equal slots in both appearances", arguments: ["dark", "light"])
    func workspaceDock(mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = BrevSectionSwitcher(selection: .constant(.calendar))
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 180, height: BrevSectionSwitcher.desktopHeight)),
            as: .image,
            named: mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("The native split gives the month room and reserves the dock only in the leading column")
    func organizerColumns() async throws {
        let route = BrevWorkspaceRoute()
        let workspace = BrevWorkspace(route: route, selection: .constant(.calendar)) { _ in AnyView(EmptyView()) }
        let view = PIMNavigation(
            columnVisibility: .constant(.doubleColumn),
            preferredCompactColumn: .constant(.sidebar),
            layout: .calendarGrid, hasSources: true,
            searchText: .constant(""), searchPrompt: "Search events", onDismiss: nil
        ) {
            Button("Last event") {}
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        } detail: {
            Button("Event detail") {}
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .environment(\.brevWorkspace, workspace)
        .overlay(alignment: .bottomLeading) {
            BrevSectionSwitcher(selection: workspace.selection)
        }
        .frame(width: 1800, height: 900)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        let last = try await MailHostedControl.element(in: window, containing: "Last event", role: .button)
        let detail = try await MailHostedControl.element(in: window, containing: "Event detail", role: .button)
        let dock = try await MailHostedControl.element(in: window, containing: BrevSection.mail.title, role: .button)
        #expect(last.frame.maxX - dock.frame.minX > 950)
        #expect(last.frame.minY > dock.frame.maxY)
        #expect(detail.frame.minY < dock.frame.midY)
    }

    @Test("The four desktop destinations stay in the same place across sidebar sizes")
    func stableWorkspaceButtons() async throws {
        func frames(for section: BrevSection, width: CGFloat) async throws -> [CGRect] {
            let view = BrevSectionSwitcher(selection: .constant(section))
                .frame(width: width, height: 420, alignment: .bottomLeading)
                .frame(width: 1200, alignment: .leading)
                .brevTheme(.brevMonoDark)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(CGPoint(x: -4000, y: 0))
            window.orderBack(nil)
            defer { window.close() }
            var result: [CGRect] = []
            for destination in BrevSection.allCases {
                let button = try await MailHostedControl.element(in: window, containing: destination.title, role: .button)
                result.append(button.frame)
            }
            return result
        }
        let reference = try await frames(for: .mail, width: 180)
        #expect(reference.allSatisfy { $0.width >= 32 && $0.height >= 32 })
        for section in BrevSection.allCases {
            let current = try await frames(for: section, width: section == .calendar ? 1200 : 360)
            #expect(current == reference)
        }
    }

    @Test("Bokmål Retry fits at the minimum sidebar width beside Settings")
    func localizedRetryFits() async throws {
        let title = "Synkronisering avbrutt"
        let minimumWidth = try #require(MailPaneColumnWidthPolicy.folderSidebar(platform: .macOS)?.minimum)
        var didRetry = false
        let notice = ImportProgressBannerPresentation(
            phase: .recoverableFailure, title: title, message: "Kvoten er midlertidig oppbrukt.",
            style: .warning, showsDeterminateProgress: false, progressCompleted: nil, progressTotal: nil,
            progressFraction: nil, action: .retry, accessibilityLabel: title
        )
        func retryWidth(in width: CGFloat) async throws -> CGFloat {
            let view = FolderSidebar(navigation: MailNavigationState(), folders: [], sourceSections: [])
                .sidebarChrome(onOpenAssistant: nil, onAddAccount: nil, footer: .init(
                    identity: nil, status: .needsAttention, retryNotice: notice,
                    onRetry: { didRetry = true }, onOpenSettings: {}
                ))
                .frame(width: width, height: 420).brevTheme(.brevMonoDark)
                .environment(\.locale, .init(identifier: "nb_NO"))
            let host = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(CGPoint(x: -4000, y: 0))
            window.orderBack(nil)
            defer { window.close() }
            let retry = try await MailHostedControl.element(in: window, containing: "Prøv igjen", role: .button)
            if width == minimumWidth { #expect(retry.press()) }
            return retry.frame.width
        }
        let wide = try await retryWidth(in: 380)
        let narrow = try await retryWidth(in: minimumWidth)
        #expect(wide > 0)
        #expect(narrow >= wide - 1)
        #expect(didRetry)
    }

    @Test("profiles show independently expanded mailbox groups", arguments: ["light", "dark"])
    func compactProfileScopes(_ mode: String) throws {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let account = BrevAccount(id: "account", displayName: "Demo", emailAddress: "me@example.org")
        let privateBox = Mailbox(id: "private", email: "me@example.org", displayName: "Private")
        let workBox = Mailbox(id: "work", email: "me@work.example", displayName: "Work")
        let privateSource = MailSourceID(accountID: account.id, mailboxID: privateBox.id)
        let workSource = MailSourceID(accountID: account.id, mailboxID: workBox.id)
        let folders = [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 5),
                       Folder(id: "drafts", name: "Drafts", role: .drafts),
                       Folder(id: "sent", name: "Sent", role: .sent),
                       Folder(id: "archive", name: "Archive", role: .archive)]
        let sources = [MailSourceSection(id: privateSource, account: account, mailbox: privateBox, folders: folders),
                       MailSourceSection(id: workSource, account: account, mailbox: workBox, folders: folders)]
        let focused = MailProfile(id: "focused", name: "Focused", sourceIDs: [workSource])
        let profiles = [MailProfile.allMailboxes(sourceIDs: [privateSource, workSource]), focused]
        for scope in ["aggregate", "mailbox", "profile", "collapsed"] {
            let suiteName = "MailboxGroupSnapshots-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let expanded: Set<MailSourceID> = scope == "collapsed" ? [] : [privateSource, workSource]
            try defaults.set(JSONEncoder().encode(expanded), forKey: "mailbox.disclosureState")
            let nav = MailNavigationState()
            if scope == "mailbox" {
                nav.selectFolder("inbox", in: workSource)
            } else {
                nav.selectUnifiedInbox()
            }
            let view = FolderSidebar(navigation: nav, folders: [],
                                     sourceSections: scope == "profile" ? [sources[1]] : sources,
                                     profiles: profiles,
                                     activeProfileID: scope == "profile" ? focused.id : MailProfile.allMailboxesID,
                                     onSelectProfile: { _ in }, onManageProfiles: {})
                .frame(width: 240, height: 520)
                .background(theme.bgSecondary.color)
                .brevTheme(theme)
                .environment(\.colorScheme, theme.mode.colorScheme)
                .defaultAppStorage(defaults)
            let host = NSHostingController(rootView: view)
            host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            assertSnapshot(
                of: host,
                as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 240, height: 520)),
                named: scope + "-" + mode,
                record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
            )
        }
    }

    @Test("Desktop Favorites and editor support both sizing extremes", arguments: [false, true], [false, true])
    func desktopFavorites(large: Bool, dark: Bool) throws {
        let suite = "DesktopFavorites-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set((large ? MailboxTextSize.large : .small).rawValue, forKey: MailboxViewPreferenceKey.textSize)
        defaults.set((large ? MailboxListDensity.spacious : .compact).rawValue, forKey: MailboxViewPreferenceKey.listDensity)
        let account = BrevAccount(id: "account", displayName: "Demo", emailAddress: "me@example.org")
        let sections = ["Private", "Work"].map { name in
            MailSourceSection(id: MailSourceID(accountID: account.id, mailboxID: name), account: account,
                              mailbox: Mailbox(id: name, email: "me@example.org", displayName: name),
                              folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 123),
                                        Folder(id: "drafts", name: "Drafts", role: .drafts, totalCount: 2),
                                        Folder(id: "sent", name: "Sent", role: .sent)])
        }
        let candidates = MailboxFavorite.candidates(sections: sections)
        var preferences = MailboxFavorites(data: Data())
        preferences.setVisible(true, id: candidates[3].id)
        defaults.set(preferences.data, forKey: MailboxFavorites.storageKey)
        let navigation = MailNavigationState()
        navigation.selectFolder("inbox", in: sections[1].id)
        let theme = dark ? BrevTheme.brevMonoGrey : .brevMonoLight
        let name = (large ? "large-spacious" : "small-compact") + (dark ? "-dark" : "-light")
        let view = FolderSidebar(navigation: navigation, folders: [], sourceSections: sections)
            .brevDesktopSizing()
            .frame(width: 260, height: 480)
            .background(theme.bgSecondary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
            .defaultAppStorage(defaults)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 260, height: 480)),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
        let editor = MailboxFavoritesEditor(data: .constant(preferences.data), candidates: candidates)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
            .defaultAppStorage(defaults)
        let editorHost = NSHostingController(rootView: editor)
        editorHost.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = editorHost
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.contentViewController = nil; window.close() }
        assertSnapshot(of: editorHost, as: .image(size: CGSize(width: 520, height: 440)), named: "editor-" + name,
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Smart Views expose Today plus create and manage controls")
    func smartViewsExposeTodayAndManagement() throws {
        let suiteName = "FolderSidebarSnapshots-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let account = BrevAccount.preview
        let mailbox = try #require(MockBackend.previewMailboxes(for: account).first)
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        let navigation = MailNavigationState()
        navigation.selectTodaySmartView()

        let theme = BrevTheme.brevPaper
        let view = FolderSidebar(
            navigation: navigation,
            folders: [],
            sourceSections: [
                MailSourceSection(
                    id: sourceID,
                    account: account,
                    mailbox: mailbox,
                    folders: MockBackend.previewFolders
                ),
            ]
        )
        .frame(width: 260, height: 420)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .defaultAppStorage(defaults)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 260, height: 420)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 260, height: 420)),
            named: "smart-views-today-management",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("All Inboxes aligns with the account-level sidebar content")
    func allInboxesGlobalAlignment() throws {
        let suiteName = "FolderSidebarSnapshots-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let personal = BrevAccount.preview
        let personalMailbox = try #require(MockBackend.previewMailboxes(for: personal).first)
        let personalSourceID = MailSourceID(
            accountID: personal.id,
            mailboxID: personalMailbox.id
        )
        let work = BrevAccount(
            id: "work-account",
            displayName: "Henrik Øgård (work)",
            emailAddress: "henrik.ogard@acme.example",
            backendIdentifier: "demo",
            backendDisplayName: "Demo"
        )
        let workMailbox = Mailbox(
            id: work.id,
            email: work.emailAddress,
            displayName: work.displayName,
            isPrimary: true
        )
        let workSourceID = MailSourceID(accountID: work.id, mailboxID: workMailbox.id)
        let navigation = MailNavigationState()
        navigation.selectUnifiedInbox()

        let theme = BrevTheme.brevPaper
        let sections = [
            MailSourceSection(
                id: personalSourceID,
                account: personal,
                mailbox: personalMailbox,
                folders: MockBackend.previewFolders
            ),
            MailSourceSection(
                id: workSourceID,
                account: work,
                mailbox: workMailbox,
                folders: MockBackend.previewFolders
            ),
        ]
        for showIcons in [true, false] {
            let visibility = FolderSidebarVisibilityPreferences(
                showStarred: true,
                showSnoozed: true,
                showScheduled: true,
                showAllMail: false,
                showSpam: true,
                showTrash: true,
                showArchive: true,
                showIcons: showIcons
            )
            let view = FolderSidebar(
                navigation: navigation,
                folders: [],
                sourceSections: sections,
                folderVisibility: visibility
            )
            .frame(width: 240, height: 320)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .defaultAppStorage(defaults)

            let host = NSHostingController(rootView: view)
            host.view.frame = CGRect(x: 0, y: 0, width: 240, height: 320)

            assertSnapshot(
                of: host,
                as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 240, height: 320)),
                named: "all-inboxes-global-alignment" + (showIcons ? "" : "-no-icons"),
                record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
            )
        }
    }

    @Test("Gmail-native source shows provider mailbox names and All Mail")
    func gmailNativeSourceUsesProviderSidebarNames() throws {
        let suiteName = "FolderSidebarSnapshots-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let account = BrevAccount(
            id: "gmail-api:subject",
            displayName: "Henrik Ogard",
            emailAddress: "henrik@example.com",
            backendIdentifier: "gmail-api",
            backendDisplayName: "Gmail"
        )
        let mailbox = Mailbox(
            id: "primary",
            email: account.emailAddress,
            displayName: account.displayName,
            isPrimary: true
        )
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        try defaults.set(JSONEncoder().encode(Set([sourceID])), forKey: "mailbox.disclosureState")
        let navigation = MailNavigationState()
        navigation.selectedSourceID = sourceID
        navigation.selectedFolderID = "INBOX"

        let folders = [
            Folder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 3),
            Folder(id: "STARRED", name: "Starred", role: .starred),
            Folder(id: "IMPORTANT", name: "Important", role: .custom),
            Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail),
            Folder(id: "Projects", name: "Projects", role: .custom),
            Folder(id: "Projects/2026", name: "Projects/2026", role: .custom, parentID: "Projects"),
            Folder(id: "SPAM", name: "Spam", role: .spam),
            Folder(id: "TRASH", name: "Trash", role: .trash),
        ]
        let theme = BrevTheme.brevPaper
        let view = FolderSidebar(
            navigation: navigation,
            folders: [],
            sourceSections: [
                MailSourceSection(
                    id: sourceID,
                    account: account,
                    mailbox: mailbox,
                    folders: folders
                ),
            ],
            capabilitiesForSource: { _ in [.providerAPI, .labels, .serverSideThreading] }
        )
        .frame(width: 260, height: 360)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .defaultAppStorage(defaults)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 260, height: 360)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 260, height: 360)),
            named: "gmail-native-sidebar",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Window chrome: switcher, Assistant, tinted mailboxes, add account and footer (#306)",
          arguments: ["light", "dark"])
    func windowChrome(_ mode: String) throws {
        let suiteName = "SidebarChrome-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let account = BrevAccount(id: "account", displayName: "Alex Chen", emailAddress: "alex@example.org")
        let folders = [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 67),
                       Folder(id: "starred", name: "Starred", role: .starred),
                       Folder(id: "drafts", name: "Drafts", role: .drafts, totalCount: 27),
                       Folder(id: "sent", name: "Sent", role: .sent),
                       Folder(id: "archive", name: "Archive", role: .archive),
                       Folder(id: "spam", name: "Spam", role: .spam),
                       Folder(id: "trash", name: "Trash", role: .trash),
                       Folder(id: "receipts", name: "Receipts", role: .custom)]
        let sections = ["Personal", "Work"].map { name in
            MailSourceSection(id: MailSourceID(accountID: account.id, mailboxID: name), account: account,
                              mailbox: Mailbox(id: name, email: "alex@example.org", displayName: name),
                              folders: folders)
        }
        try defaults.set(JSONEncoder().encode(Set([sections[0].id])), forKey: "mailbox.disclosureState")
        let navigation = MailNavigationState()
        navigation.selectFolder("inbox", in: sections[0].id)
        let view = FolderSidebar(navigation: navigation, folders: [], sourceSections: sections,
                                 profiles: [MailProfile.allMailboxes(sourceIDs: sections.map(\.id))],
                                 onSelectProfile: { _ in }, onManageProfiles: {})
            .sidebarChrome(
                onOpenAssistant: {},
                onAddAccount: {},
                footer: FolderSidebarFooter(
                    identity: FolderSidebarFooterIdentity(accounts: [account]),
                    status: .upToDate,
                    onOpenSettings: {}
                )
            )
            .frame(width: 240, height: 620)
            .background(theme.bgSecondary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
            .defaultAppStorage(defaults)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(of: host, as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 240, height: 620)),
                       named: "window-chrome-" + mode,
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }
}
#endif
