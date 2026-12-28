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
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// Snapshot coverage for global sidebar controls above the account tree.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Folder sidebar snapshots")
@MainActor
struct FolderSidebarSnapshotTests {
    @Test("Folder editor previews a color override with an inherited icon")
    func folderAppearance() {
        let view = FolderAppearanceEditor(
            title: "Project plans", role: .custom, symbol: "folder",
            inherited: FolderAppearance(icon: .briefcase, color: .blue),
            initial: FolderAppearance(color: .teal)
        ) { _ in }
            .brevTheme(.brevMonoDark)
            .environment(\.colorScheme, .dark)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        assertSnapshot(
            of: organizerImage(of: host, size: host.view.fittingSize),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "editor",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Compact mail columns align folder overrides with inbox type", arguments: [false, true])
    func compactMail(dark: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(MailboxListDensity.compact.rawValue, forKey: MailboxViewPreferenceKey.listDensity)
        let account = BrevAccount(id: "fixture", displayName: "Work", emailAddress: "work@example.org")
        let source = MailSourceID(accountID: account.id, mailboxID: "work")
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 3827),
            Folder(id: "drafts", name: "Drafts", role: .drafts),
            Folder(id: "sent", name: "Sent", role: .sent),
            Folder(id: "projects", name: "Projects", role: .custom),
            Folder(id: "plans", name: "Project plans", role: .custom, parentID: "projects"),
            Folder(id: "travel", name: "Travel", role: .custom, parentID: "projects"),
            Folder(id: "archive", name: "Archive", role: .archive)
        ]
        let section = MailSourceSection(id: source, account: account,
                                        mailbox: Mailbox(id: "work", email: "work@example.org", displayName: "Work"),
                                        folders: folders)
        var styles = FolderAppearancePreferences()
        styles[SourceFolderID(sourceID: source, folderID: "projects")] = FolderAppearance(icon: .briefcase, color: .purple)
        styles[SourceFolderID(sourceID: source, folderID: "plans")] = FolderAppearance(color: .teal)
        styles[SourceFolderID(sourceID: source, folderID: "travel")] = FolderAppearance(icon: .airplane)
        defaults.set(styles.data, forKey: FolderAppearancePreferences.storageKey)
        let state = FolderDisclosureState(expandedBySource: [source: ["projects"]], usesDefaultCollapsed: true)
        defaults.set(FolderDisclosureState.encode(state), forKey: "folder.disclosureState")
        try defaults.set(JSONEncoder().encode(Set([source])), forKey: "mailbox.disclosureState")
        let navigation = MailNavigationState()
        navigation.selectFolder("inbox", in: source)
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = HStack(alignment: .top, spacing: 0) {
            FolderSidebar(navigation: navigation, folders: [], sourceSections: [section])
                .frame(width: 220)
                .background(theme.bgSecondary.color)
            VStack(alignment: .leading, spacing: 0) {
                MailListTitle(title: "Inbox", context: "work@example.org", unreadCount: 3827)
                MessageListSearchField(text: .constant(""), prompt: "Search inbox")
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.sm)
                MessageListDateSectionHeader(title: "Today", count: 2, isCollapsed: false, onToggle: {})
                Self.compactRow(sender: "Marte Solheim", subject: "Launch plan", read: false)
                Self.compactRow(sender: "Jonas Ryland", subject: "Project schedule", read: true)
            }
            .frame(width: 360)
        }
        .frame(height: 290, alignment: .top)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
        .background(theme.bgPrimary.color)
        .brevDesktopSizing()
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .defaultAppStorage(defaults)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        assertSnapshot(of: organizerImage(of: host, size: CGSize(width: 580, height: 290)),
                       as: .image(precision: 0.99, perceptualPrecision: 0.98),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    private static func compactRow(sender: String, subject: String, read: Bool) -> some View {
        let header = MessageHeader(id: sender, threadID: sender, folderID: "inbox",
                                   from: Correspondent(name: sender, email: "sender@example.org"), subject: subject,
                                   snippet: "I've attached the notes from our meeting. Let's review the schedule tomorrow.",
                                   date: Date(timeIntervalSince1970: 1_800_000_000), isRead: read)
        return MessageListRow(
            header: header, threadCount: 1, isSelected: !read, isChecked: false, isInSelectionMode: false,
            isPinned: false, isThreadExpanded: false, showAvatar: true, previewLineCount: 2,
            fontFamily: .system, textSize: .medium, density: .compact, showsAbsoluteArrivalTime: false,
            sourceContext: nil, isBlockedSender: false, hasFollowUp: false, referenceDate: header.date.addingTimeInterval(600),
            onActivate: {}, onToggleCheck: {}, onToggleThread: {}
        )
    }

    @Test("Desktop switcher has four equal slots in both appearances", arguments: ["dark", "light"])
    func workspaceDock(mode: String) {
        let theme = mode == "dark" ? BrevTheme.graphite : .paper
        let view = BrevSectionSwitcher(selection: .constant(.calendar))
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.colorScheme, theme.mode.colorScheme)
        let host = NSHostingController(rootView: view)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(
                width: MailPaneColumnWidthPolicy.macSidebar.ideal, height: BrevSectionSwitcher.desktopHeight
            )),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("The dock's space is reserved only in the leading column", arguments: [1800, 1000] as [CGFloat])
    func organizerColumns(width: CGFloat) async throws {
        let route = BrevWorkspaceRoute()
        let workspace = BrevWorkspace(route: route, selection: .constant(.calendar)) { _ in AnyView(EmptyView()) }
        func corner(_ title: String, _ alignment: Alignment) -> some View {
            Button(title) {}
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
        let view = PIMNavigation(
            columnVisibility: .constant(.doubleColumn),
            preferredCompactColumn: .constant(.sidebar),
            layout: .calendarGrid, hasSources: true,
            searchText: .constant(""), searchPrompt: "Search events", onDismiss: nil
        ) {
            corner("Last calendar", .bottomLeading)
        } list: {
            corner("Last event", .bottomTrailing)
        } detail: {
            corner("Event detail", .bottomLeading)
        }
        .environment(\.brevWorkspace, workspace)
        .workspaceDock(selection: workspace.selection, width: MailPaneColumnWidthPolicy.macSidebar.ideal)
        .frame(width: width, height: 900)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        let last = try await MailHostedControl.element(in: window, containing: "Last event", role: .button)
        let detail = try await MailHostedControl.element(in: window, containing: "Event detail", role: .button)
        let dock = try await MailHostedControl.element(in: window, containing: BrevSection.mail.title, role: .button)
        #expect(detail.frame.minY < dock.frame.midY)
        if width > 1180 {
            // The sidebar holds the dock, so the month goes all the way down.
            let calendar = try await MailHostedControl.element(in: window, containing: "Last calendar", role: .button)
            #expect(calendar.frame.minY > dock.frame.maxY)
            #expect(last.frame.minY < dock.frame.midY)
            #expect(last.frame.maxX - dock.frame.minX > 950)
        } else {
            #expect(last.frame.minY > dock.frame.maxY)
        }
    }

    @Test("Desktop destinations fill the sidebar evenly and stay put when the section changes")
    func stableWorkspaceButtons() async throws {
        func frames(for section: BrevSection, width: CGFloat, available: CGFloat) async throws -> [CGRect] {
            // Keep the host narrower than the 1024 pt headless CI virtual display
            // so AppKit does not clamp the window width and center the root view.
            let view = Color.clear
                .frame(width: available, height: 420)
                .workspaceDockBoundary(visible: true)
                .frame(width: 960, alignment: .leading)
                .workspaceDock(selection: .constant(section), width: width)
                .brevTheme(.brevMonoDark)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 960, height: 420))
            window.setFrameOrigin(CGPoint(x: -4000, y: 0))
            window.orderBack(nil)
            defer { window.close() }
            var result: [CGRect] = []
            for destination in BrevSection.switcher {
                let button = try await MailHostedControl.element(in: window, containing: destination.title, role: .button)
                result.append(button.frame.offsetBy(dx: -window.frame.minX, dy: 0))
            }
            return result
        }
        let bounds = try #require(MailPaneColumnWidthPolicy.folderSidebar(platform: .macOS))
        for width in [bounds.minimum, bounds.ideal, bounds.maximum] {
            let reference = try await frames(for: .mail, width: width, available: width)
            let slot = (width - 2 * (BrevSpacing.md + BrevSpacing.xs)) / CGFloat(BrevSection.switcher.count)
            for (index, frame) in reference.enumerated() {
                #expect(abs(frame.width - slot) <= 1)
                #expect(frame.height >= 36)
                #expect(abs(frame.minX - BrevSpacing.md - BrevSpacing.xs - CGFloat(index) * slot) <= 1)
            }
            for section in BrevSection.switcher where section != .mail {
                let current = try await frames(for: section, width: width, available: 560)
                #expect(current == reference)
            }
            let constrained = try await frames(for: .contacts, width: bounds.maximum, available: width)
            #expect(constrained == reference)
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
            of: organizerImage(of: host, size: CGSize(width: 260, height: 480)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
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
        // Native list separators vary slightly in shade between macOS renderers.
        assertSnapshot(
            of: editorHost,
            as: .image(perceptualPrecision: 0.98, size: CGSize(width: 520, height: 440)),
            named: "editor-" + name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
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
