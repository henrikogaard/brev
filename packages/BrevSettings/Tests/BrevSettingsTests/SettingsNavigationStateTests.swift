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

import BrevBackend
import BrevPlugins
@testable import BrevSettings
import Testing

@Suite("Settings navigation")
@MainActor
struct SettingsNavigationStateTests {
    private static let builds: [SettingsSectionAvailability] = [
        .v1Default, .macOSDirectDownload, .macOSDeveloperDirectDownload, .allVisible,
    ]

    /// Every page below a sidebar page.
    private static let subpages: [SettingsSubpage] = [
        .account("a"), .service("s"), .failedChanges("a"), .autoReply, .folders("a"), .folders(nil),
        .appearanceDetails, .sidebarFolders, .smartViews, .profiles, .signatures, .templates, .writingDetails, .recentRecipients,
        .notificationAccounts, .signInCodes, .mailRules, .followUps, .vipSenders, .trustedSenders, .blockedSenders,
        .aiAccounts, .aiMemory, .agentAccess, .aiDetails, .senderImages, .encryption,
        .importMail, .exportMail, .backup, .storageDetails, .about,
    ]

    // MARK: - Pages and links

    @Test("six pages are about everyday mail, and come before the rest")
    func pages() {
        let pages = SettingsSectionAvailability.v1Default.visiblePages
        #expect(pages == [
            .accounts, .appearance, .mailboxes, .writing, .notifications, .rules, .ai, .privacy, .storage, .general,
        ])
        #expect(pages.prefix(6).allSatisfy { $0.isEverydayMail })
        #expect(!pages.dropFirst(6).contains { $0.isEverydayMail })
        #expect(SettingsSectionAvailability.macOSDirectDownload.visiblePages == pages)
        #expect(SettingsSectionAvailability.macOSDeveloperDirectDownload.visiblePages == pages + [.developer])
    }

    @Test("every page and subpage has a name")
    func names() {
        for page in SettingsPage.allCases {
            #expect(!page.title.isEmpty)
            #expect(!page.symbolName.isEmpty)
        }
        for subpage in Self.subpages {
            #expect(!subpage.title.isEmpty)
        }
        #expect(SettingsPlace(.aiMemory).title == SettingsSubpage.aiMemory.title)
        #expect(SettingsPlace(.ai).title == SettingsPage.ai.title)
    }

    @Test("each link a build offers opens the page it names", arguments: builds)
    func links(build: SettingsSectionAvailability) {
        for section in build.visibleSections {
            let nav = SettingsNavigationState(selected: section, availability: build)
            #expect(nav.place == section.place, "\(section) opens \(nav.place)")
            #expect(!section.title.isEmpty)
        }
    }

    /// Menus, the command palette and saved requests store these names.
    @Test("links keep the names they are saved under")
    func linkNames() {
        #expect(SettingsSection.allCases.map(\.rawValue).sorted() == [
            "about", "accounts", "agentAccess", "aiWriter", "appearance", "autoReply", "blockedSenders",
            "calendarContacts", "compose", "developer", "folderSync", "followUps", "general", "importExport",
            "mailStorage", "mailboxView", "notifications", "preferenceSync", "privacy", "profiles", "rules",
            "security", "signature", "smartViews", "templates", "trustedSenders", "updates", "vipAndReminders",
        ])
    }

    @Test("Settings starts on Accounts, also when a link leads to a page the build leaves out")
    func start() {
        #expect(SettingsNavigationState().place == SettingsPlace(.accounts))
        #expect(SettingsNavigationState(selected: .developer).place == SettingsPlace(.accounts))
        #expect(SettingsNavigationState(selected: .privacy).place == SettingsPlace(.privacy))
        let nav = SettingsNavigationState(selected: .privacy)
        nav.select(.developer)
        #expect(nav.place == SettingsPlace(.accounts))
    }

    @Test("a page that goes away gives way to the first one")
    func availabilityChange() {
        let nav = SettingsNavigationState(selected: .developer, availability: .allVisible)
        #expect(nav.place == SettingsPlace(.developer))
        nav.updateAvailability(.v1Default)
        #expect(nav.place == SettingsPlace(.accounts))

        nav.updateAvailability(.allVisible)
        nav.go(to: SettingsPlace(.ai, path: [.agentAccess]))
        nav.updateAvailability(.v1Default)
        #expect(nav.place == SettingsPlace(.ai))
    }

    // MARK: - Subpages

    @Test("subpages open on top of each other and lead back one at a time")
    func subpages() {
        let nav = SettingsNavigationState()
        nav.open(SettingsSubpage.account("a"))
        nav.open(SettingsSubpage.service("s"))
        #expect(nav.place == SettingsPlace(.accounts, path: [.account("a"), .service("s")]))
        nav.back()
        #expect(nav.place == SettingsPlace(.account("a")))
        nav.back()
        nav.back()
        #expect(nav.place == SettingsPlace(.accounts))

        nav.open(SettingsSubpage.folders("a"))
        nav.open(SettingsPage.storage)
        #expect(nav.place == SettingsPlace(.storage))
    }

    @Test("a subpage the build leaves out opens the page above it")
    func unavailableSubpage() {
        let nav = SettingsNavigationState(selected: .aiWriter)
        nav.open(SettingsSubpage.agentAccess)
        #expect(nav.place == SettingsPlace(.ai))
        nav.open(SettingsSubpage.aiMemory)
        #expect(nav.place == SettingsPlace(.aiMemory))
        #if os(iOS)
        // Commands and downloaded models only run on a Mac, and profiles open from the mailbox list.
        #expect(!SettingsSectionAvailability.v1Default.contains(SettingsSubpage.aiDetails))
        #expect(!SettingsSectionAvailability.v1Default.contains(SettingsSubpage.profiles))
        #else
        #expect(SettingsSectionAvailability.v1Default.contains(SettingsSubpage.aiDetails))
        #expect(SettingsSectionAvailability.v1Default.contains(SettingsSubpage.profiles))
        #endif
    }

    @Test("an account's pages close when the account is removed")
    func removedAccount() {
        let nav = SettingsNavigationState()
        nav.go(to: SettingsPlace(.accounts, path: [.account("a"), .folders("a")]))
        nav.keepAccounts(["a", "b"])
        #expect(nav.place.path == [.account("a"), .folders("a")])
        nav.keepAccounts(["b"])
        #expect(nav.place == SettingsPlace(.accounts))

        nav.go(to: SettingsPlace(.folders(nil)))
        nav.keepAccounts([])
        #expect(nav.place == SettingsPlace(.folders(nil)))
    }

    @Test("Settings opens where someone left it, as far as that page is still there")
    func lastPlace() {
        func reopened(_ place: SettingsPlace, accounts: Set<BrevAccount.ID> = ["a"]) -> SettingsPlace {
            SettingsNavigationState(place: place, availability: .v1Default, accountIDs: accounts).place
        }
        let folders = SettingsPlace(.accounts, path: [.account("a"), .folders("a")])
        #expect(reopened(folders) == folders)
        #expect(reopened(folders, accounts: []) == SettingsPlace(.accounts))
        #expect(reopened(SettingsPlace(.agentAccess)) == SettingsPlace(.ai))
        #expect(reopened(SettingsPlace(.developer)) == SettingsPlace(.accounts))
    }

    @Test("an extension's page is shown until another page is opened")
    func extensionPage() {
        let page = RegisteredContribution(
            pluginID: "org.example.notes",
            definition: ContributionDefinition(
                id: "settings", kind: .settingsPanel, displayName: "Notes", sfSymbolName: "note.text"
            )
        )
        let nav = SettingsNavigationState(selected: .privacy)
        nav.open(page)
        #expect(nav.extensionPage == page)
        #expect(nav.searchTarget == nil)
        nav.open(SettingsPage.privacy)
        #expect(nav.extensionPage == nil)
        #expect(nav.place == SettingsPlace(.privacy))
    }

    // MARK: - Search results

    @Test("a search result scrolls to its row until another page is opened")
    func searchTarget() throws {
        let nav = SettingsNavigationState()
        let result = SettingsSearchEntry(
            section: .appearance, place: SettingsPlace(.appearanceDetails), title: "Fonts", row: "Fonts"
        )
        nav.open(result)
        #expect(nav.place == SettingsPlace(.appearanceDetails))
        #expect(nav.openedResult?.id == result.id)
        #expect(nav.searchTarget == "Fonts")
        nav.back()
        #expect(nav.searchTarget == nil)
        #expect(nav.place == SettingsPlace(.appearance))
    }

    // MARK: - iPhone and iPad

    @Test("a phone starts on the list, or on the page a link leads to")
    func phonePath() {
        let nav = SettingsNavigationState()
        #expect(nav.phonePath.isEmpty)
        nav.phonePath = [.page(.ai)]
        nav.open(SettingsSubpage.aiMemory)
        #expect(nav.phonePath == [.page(.ai), .subpage(.aiMemory)])
        nav.phonePath = [.page(.ai)]
        #expect(nav.place == SettingsPlace(.ai))
        nav.phonePath = []
        #expect(nav.phonePath.isEmpty)

        nav.select(.signature)
        #expect(nav.phonePath == [.page(.writing), .subpage(.signatures)])
        #expect(SettingsNavigationState(selected: .privacy, showsPage: true).phonePath == [.page(.privacy)])
    }

    @Test("a tablet stacks subpages on the page its sidebar shows")
    func tabletPath() {
        let nav = SettingsNavigationState()
        #expect(nav.tabletPath.isEmpty)
        nav.tabletPath = [.subpage(.account("a")), .subpage(.folders("a"))]
        #expect(nav.place == SettingsPlace(.accounts, path: [.account("a"), .folders("a")]))
        nav.tabletPath = []
        #expect(nav.place == SettingsPlace(.accounts))
    }

    // MARK: - What a build offers

    @Test("only parts of the app that need something extra are left out of a build")
    func availability() {
        let standard = SettingsSectionAvailability.v1Default
        #expect(standard.visibleSections == SettingsSection.allCases.filter { $0.availability == .shipped })
        for section in [SettingsSection.updates, .agentAccess, .developer] {
            #expect(section.availability == .capabilityGated)
            #expect(!standard.contains(section))
        }
        let direct = SettingsSectionAvailability.macOSDirectDownload
        #expect(direct.contains(SettingsSection.updates) && direct.contains(SettingsSection.agentAccess))
        #expect(!direct.contains(SettingsSection.developer))
        #expect(SettingsSectionAvailability.macOSDeveloperDirectDownload.contains(.developer))
        #if os(macOS)
        #expect(standard.contains(SettingsSection.profiles))
        #else
        #expect(!standard.contains(SettingsSection.profiles))
        #endif
    }

    @Test("a build never lists a page twice, and never none")
    func uniqueSections() {
        let doubled = SettingsSectionAvailability(visibleSections: [.privacy, .privacy, .accounts, .accounts])
        #expect(doubled.visibleSections == [.privacy, .accounts])
        #expect(doubled.visiblePages == [.accounts, .privacy])
        #expect(SettingsSectionAvailability(visibleSections: []).visibleSections == [.accounts])
    }

    @Test("Settings starts with the account in use, or else the first one")
    func initialAccount() {
        let accounts = ["first", "second"].map {
            BrevAccount(id: $0, displayName: $0, emailAddress: "\($0)@example.org")
        }
        func selected(_ current: BrevAccount.ID?) -> BrevAccount.ID? {
            SettingsInitialAccountSelection.currentAccountID(from: current, accounts: accounts)
        }
        #expect(selected("second") == "second")
        #expect(selected("missing") == "first")
        #expect(selected(nil) == "first")
        #expect(SettingsInitialAccountSelection.currentAccountID(from: "second", accounts: []) == nil)
    }
}
