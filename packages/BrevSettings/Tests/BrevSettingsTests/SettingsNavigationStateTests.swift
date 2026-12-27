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
@testable import BrevSettings
import Testing

@Suite("SettingsNavigationState")
@MainActor
struct SettingsNavigationStateTests {
    @Test("task navigation exposes eight categories plus About without losing leaf destinations")
    func taskCategories() {
        let availability = SettingsSectionAvailability.macOSDirectDownload
        let categories = availability.visibleCategories
        #expect(categories.count == 9)
        #expect(categories.last == .aboutUpdates)
        let leaves = categories.flatMap { $0.sections(in: availability) }
        #expect(Set(leaves) == Set(availability.visibleSections))
        #expect(leaves.count == Set(leaves).count)
        #expect(SettingsCategory.writing.sections(in: availability) == [.compose, .signature, .templates, .aiWriter])
    }

    @Test("search and deep links retain their leaf destination inside the new category")
    func categoryDeepLinks() throws {
        let nav = SettingsNavigationState(selected: .signature)
        #expect(nav.selected.category == .writing)
        let match = try #require(SettingsSearchResult.results(for: "Undo send", sections: nav.visibleSections).first)
        nav.select(match.section)
        #expect(nav.selected == .compose)
        #expect(nav.selected.category == .writing)
        #expect(match.target == "Undo send delay")
        #expect(SettingsSectionAvailability.v1Default.visibleCategories.contains(.developer) == false)
        #expect(SettingsSectionAvailability.allVisible.visibleCategories.contains(.developer))
    }

    @Test("Rules search routes support and filtering to the right source")
    func ruleTargets() {
        #expect(SettingsSearchResult.results(for: "Account support", sections: [.rules]).first?.target == "Server rules")
        #expect(SettingsSearchResult.results(for: "Automatic filtering", sections: [.rules]).first?.target == "Local rules")
    }

    @Test("search paths omit repeated category, pane and result names")
    func searchPaths() {
        let fonts = SettingsSearchResult(section: .appearance, title: "Fonts", target: "Fonts")
        #expect(fonts.path == SettingsSection.appearance.title)
        let appearance = SettingsSearchResult(section: .appearance, title: SettingsSection.appearance.title, target: nil)
        #expect(appearance.path.isEmpty)
        let library = SettingsSearchResult(section: .signature, title: "Signature library", target: nil)
        #expect(library.path == "Writing › Signature")
    }

    @Test("search results name the matching control and its scroll target")
    func searchDestinations() throws {
        let results = SettingsSearchResult.results(for: "font", sections: [.accounts, .mailboxView, .appearance])
        let font = try #require(results.first { $0.title == "Fonts" })
        #expect(font.section == .appearance)
        #expect(font.target == "Fonts")
        #expect(!results.contains { $0.section == .mailboxView })
        #expect(SettingsSearchResult.results(for: "nonexistent-setting-xyz", sections: [.accounts, .mailboxView]).isEmpty)
    }

    @Test("search finds actual controls instead of only section titles")
    func searchFindsControls() {
        #expect(SettingsSection.appearance.matches(searchQuery: "font"))
        #expect(!SettingsSection.mailboxView.matches(searchQuery: "font"))
        #if os(macOS)
        #expect(SettingsSection.appearance.matches(searchQuery: "text size"))
        #expect(!SettingsSection.mailboxView.matches(searchQuery: "text size"))
        let density = SettingsSearchResult.results(for: "density", sections: SettingsSection.allCases)
        #expect(density.count == 1)
        #expect(density.first?.section == .appearance)
        #expect(density.first?.target == "Interface density")
        #else
        #expect(SettingsSection.mailboxView.matches(searchQuery: "text size"))
        #endif
        #expect(SettingsSection.privacy.matches(searchQuery: "remote images"))
        #expect(SettingsSection.accounts.matches(searchQuery: "fetch schedule"))
    }

    @Test("relocated controls have one searchable owner")
    func relocatedControls() {
        for (query, section) in [("Always load remote images", SettingsSection.privacy),
                                 ("Use Gravatar", .privacy), ("Open links in", .mailboxView),
                                 ("Sync preferences with iCloud", .preferenceSync)] {
            let results = SettingsSearchResult.results(for: query, sections: SettingsSection.allCases)
            #expect(results.count == 1)
            #expect(results.first?.section == section)
            #expect(results.first?.target == query)
        }
    }

    @Test("Default section is Accounts")
    func defaultSection() {
        let nav = SettingsNavigationState()
        #expect(nav.selected == .accounts)
    }

    @Test("All sections have non-empty titles and symbols")
    func metadata() {
        for section in SettingsSection.allCases {
            #expect(!section.title.isEmpty)
            #expect(!section.symbolName.isEmpty)
        }
    }

    @Test("AI Writer section is available from settings navigation")
    func aiWriterSectionIsAvailable() {
        let section = SettingsSection(rawValue: "aiWriter")

        #expect(section?.title == "AI Writer")
        #expect(section?.symbolName == "wand.and.stars")
    }

    @Test("Default section availability hides capability-gated sections")
    func defaultSectionAvailabilityHidesCapabilityGatedSections() {
        let availability = SettingsSectionAvailability.v1Default

        #expect(SettingsSection.updates.availability == .capabilityGated)
        #expect(!SettingsSection.compose.isRoadmapOnly)
        #expect(!SettingsSection.notifications.isRoadmapOnly)
        #expect(availability.visibleSections.contains(.accounts))
        #expect(availability.visibleSections.contains(.appearance))
        #expect(availability.visibleSections.contains(.mailboxView))
        #expect(availability.visibleSections.contains(.signature))
        #expect(availability.visibleSections.contains(.compose))
        #expect(availability.visibleSections.contains(.security))
        #expect(availability.visibleSections.contains(.privacy))
        #expect(availability.visibleSections.contains(.notifications))
        #expect(availability.visibleSections.contains(.aiWriter))
        #expect(availability.visibleSections.contains(.about))
        #expect(!availability.visibleSections.contains(.updates))
        #expect(!availability.visibleSections.contains(.developer))
    }

    @Test("macOS direct-download availability exposes Updates")
    func macOSDirectDownloadAvailabilityExposesUpdates() {
        let availability = SettingsSectionAvailability.macOSDirectDownload

        #expect(SettingsSection.updates.availability == .capabilityGated)
        #expect(availability.visibleSections.contains(.updates))
        #expect(SettingsSectionAvailability.v1Default.visibleSections.contains(.updates) == false)
    }

    @Test("macOS developer direct-download availability exposes Developer")
    func macOSDeveloperDirectDownloadAvailabilityExposesDeveloper() {
        let availability = SettingsSectionAvailability.macOSDeveloperDirectDownload

        #expect(SettingsSection.developer.availability == .capabilityGated)
        #expect(availability.visibleSections.contains(.updates))
        #expect(availability.visibleSections.contains(.developer))
        #expect(!SettingsSectionAvailability.macOSDirectDownload.visibleSections.contains(.developer))
        #expect(!SettingsSectionAvailability.v1Default.visibleSections.contains(.developer))
    }

    @Test("Default section availability follows non-roadmap sections")
    func defaultSectionAvailabilityFollowsNonRoadmapSections() {
        let expected = SettingsSection.allCases.filter { $0.availability == .shipped }

        #expect(SettingsSectionAvailability.v1Default.visibleSections == expected)
    }

    @Test("Each section has explicit availability metadata")
    func eachSectionHasExplicitAvailabilityMetadata() {
        let metadata = SettingsSection.allCases.map(\.availability)

        #expect(metadata.contains(.shipped))
        #expect(metadata.contains(.capabilityGated))
        #expect(SettingsSection.allCases.allSatisfy { !$0.title.isEmpty })
        #expect(SettingsSection.security.availability == .shipped)
    }

    @Test("Section availability removes duplicates and never stores an empty sidebar")
    func sectionAvailabilityRemovesDuplicatesAndNeverStoresEmptySidebar() {
        let duplicated = SettingsSectionAvailability(visibleSections: [
            .privacy,
            .privacy,
            .accounts,
            .accounts
        ])
        let empty = SettingsSectionAvailability(visibleSections: [])

        #expect(duplicated.visibleSections == [.privacy, .accounts])
        #expect(empty.visibleSections == [.accounts])
    }

    @Test("Navigation falls back when selected section is hidden")
    func navigationFallsBackWhenSelectedSectionIsHidden() {
        let nav = SettingsNavigationState(
            selected: .updates,
            availability: .v1Default
        )

        #expect(nav.selected == .accounts)
    }

    @Test("Navigation preserves selected section when it is available")
    func navigationPreservesAvailableSelection() {
        let nav = SettingsNavigationState(
            selected: .privacy,
            availability: .v1Default
        )

        #expect(nav.selected == .privacy)
    }

    @Test("Selecting an available section updates without recursive mutation")
    func selectingAvailableSectionUpdatesWithoutRecursiveMutation() {
        let nav = SettingsNavigationState()

        nav.select(.appearance)

        #expect(nav.selected == .appearance)
    }

    @Test("Selecting a hidden section falls back without recursive mutation")
    func selectingHiddenSectionFallsBackWithoutRecursiveMutation() {
        let nav = SettingsNavigationState()

        nav.select(.updates)

        #expect(nav.selected == .accounts)
    }

    @Test("Updating availability falls back when current section becomes hidden")
    func updatingAvailabilityFallsBackWhenCurrentSectionBecomesHidden() {
        let nav = SettingsNavigationState(
            selected: .updates,
            availability: .allVisible
        )

        nav.updateAvailability(.v1Default)

        #expect(nav.selected == .accounts)
    }

    @Test("Privacy section is available from settings navigation")
    func privacySectionIsAvailable() {
        let section = SettingsSection(rawValue: "privacy")

        #expect(section?.title == "Privacy")
        #expect(section?.symbolName == "hand.raised")
    }

    @Test("Calendar, Contacts and Tasks share a searchable settings destination")
    func calendarContactsSectionIsAvailable() {
        let section = SettingsSection(rawValue: "calendarContacts")

        #expect(section?.title == "Calendar, Contacts & Tasks")
        #expect(section?.compactTitle == "Services")
        #expect(SettingsSearchResult.results(for: "Tasks", sections: [.calendarContacts]).first?.section == section)
        #expect(section?.symbolName == "calendar")
        #expect(section?.availability == .shipped)
        #expect(SettingsSectionAvailability.v1Default.visibleSections.contains(.calendarContacts))
    }

    @Test("Calendar clock searches lead directly to the time format control")
    func calendarClockSearch() {
        #if os(macOS)
        let section = SettingsSection.appearance
        #else
        let section = SettingsSection.calendarContacts
        #endif
        for query in ["Time format", "24-hour", "24h", "12-hour", "klokke"] {
            #expect(section.matches(searchQuery: query))
            let results = SettingsSearchResult.results(for: query, sections: [.appearance, .calendarContacts])
            #expect(results.map(\.target).contains(CalendarClockFormat.settingTitle))
            #expect(results.allSatisfy { $0.section == section })
        }
    }

    #if os(macOS)
    @Test("search finds moved settings on their new Mac page only")
    func movedSettings() {
        let sections = SettingsSectionAvailability.macOSDirectDownload.visibleSections
        for (title, section) in [
            ("Blocked senders", SettingsSection.privacy), ("Brev backup", .preferenceSync),
            ("New Profile", .profiles), ("Configured rules", .rules),
        ] {
            #expect(SettingsSearchResult.results(for: title, sections: sections).map(\.section) == [section])
        }
        #expect(SettingsSection.rules.searchScrollTarget(for: "Configured rules") == "Local rules")
    }

    @Test("the page title is the name the sidebar uses")
    func pageTitles() {
        #expect(SettingsCategory.syncStorage.sidebarTitle == "Sync & Storage")
        #expect(SettingsSection.preferenceSync.title == "iCloud & Backup")
        #expect(SettingsCategory.mailboxesReading.sections(in: .macOSDirectDownload)
            == [.mailboxView, .profiles, .smartViews])
    }
    #endif

    @Test("controls behind settings disclosures stay reachable through search")
    func disclosureControlsStaySearchable() {
        // These toggles moved behind the Security pane's "Advanced"
        // disclosure; search must still name them as its target so the
        // owning disclosure can expand.
        for title in [SecuritySection.privateKeysTitle, SecuritySection.replaceTitle] {
            let results = SettingsSearchResult.results(for: title, sections: [.security])
            #expect(results.contains { $0.section == .security && $0.target == title })
        }
    }

    @Test("every capability row is searchable so the roadmap disclosure opens for it")
    func capabilityRowsStaySearchable() {
        let summary = CalendarContactsScopePresentation.summary
        let capabilityTitles = summary.currentCapabilities.map(\.title)
            + summary.unavailableCapabilities.map(\.title)

        #expect(!capabilityTitles.isEmpty)
        for title in capabilityTitles + ["Available now", "Not available yet"] {
            let results = SettingsSearchResult.results(for: title, sections: [.calendarContacts])
            #if os(macOS)
            #expect(results.contains { $0.section == .calendarContacts && $0.target == title })
            #else
            // iPhone and iPad offer the setup actions but have no capability disclosure.
            #expect(results.isEmpty, "No hidden disclosure result for \(title)")
            #endif
        }

        for query in ["Add DAV Source", "Enable Tasks", "Enable Contacts", "Enable Calendar"] {
            let results = SettingsSearchResult.results(for: query, sections: [.calendarContacts])
            #expect(results.contains { $0.section == .calendarContacts })
        }
    }

    @Test("Mailbox View section is available from settings navigation")
    func mailboxViewSectionIsAvailable() {
        let section = SettingsSection(rawValue: "mailboxView")

        #expect(section?.title == "Mailbox View")
        #expect(section?.symbolName == "list.bullet.rectangle")
    }

    @Test("Initial account selection falls back to first available account")
    func initialAccountSelectionFallsBackToFirstAvailableAccount() {
        let first = BrevAccount(id: "first", displayName: "First", emailAddress: "first@example.org")
        let second = BrevAccount(id: "second", displayName: "Second", emailAddress: "second@example.org")

        #expect(SettingsInitialAccountSelection.currentAccountID(
            from: nil,
            accounts: [first, second]
        ) == "first")
        #expect(SettingsInitialAccountSelection.currentAccountID(
            from: "missing",
            accounts: [first, second]
        ) == "first")
        #expect(SettingsInitialAccountSelection.currentAccountID(
            from: "second",
            accounts: [first, second]
        ) == "second")
        #expect(SettingsInitialAccountSelection.currentAccountID(from: "second", accounts: []) == nil)
    }

    // MARK: - Sidebar grouping

    @Test("Every declared group contains at least one section")
    func everyDeclaredGroupContainsASection() {
        #expect(Set(SettingsSection.allCases.map(\.group)) == Set(SettingsSectionGroup.allCases))
    }

    @Test("Group headers describe user tasks")
    func groupHeaderLabels() {
        #expect(SettingsSectionGroup.app.headerLabel == "App")
        #expect(SettingsSectionGroup.readingComposing.headerLabel == "Reading & Composing")
        #expect(SettingsSectionGroup.organization.headerLabel == "Organization")
        #expect(SettingsSectionGroup.syncStorage.headerLabel == "Sync & Storage")
        #expect(SettingsSectionGroup.privacySecurity.headerLabel == "Privacy & Security")
        #expect(SettingsSectionGroup.advanced.headerLabel == "Advanced")
    }

    @Test("Accounts shares the App group with Appearance")
    func accountsIsInAppGroup() {
        #expect(SettingsSection.accounts.group == .app)
    }

    @Test("Developer, Updates, About are in the advanced group")
    func advancedGroupOrder() {
        let advancedSections = SettingsSection.allCases.filter { $0.group == .advanced }
        #expect(advancedSections == [.developer, .updates, .about])
    }

    @Test("Reading and composing contains frequent mail presentation controls")
    func readingAndComposingGroupOrder() {
        let sections = SettingsSection.allCases.filter { $0.group == .readingComposing }
        #expect(sections == [
            .notifications, .mailboxView, .compose, .signature, .templates, .aiWriter,
        ])
    }

    @Test("Organization contains recurring mailbox workflow controls")
    func organizationGroupOrder() {
        let sections = SettingsSection.allCases.filter { $0.group == .organization }
        #expect(sections == [.vipAndReminders, .profiles, .smartViews, .rules, .autoReply, .calendarContacts])
    }

    @Test("Sync & Storage group contains folder sync, mail storage, and import/export")
    func syncStorageGroupOrder() {
        let syncSections = SettingsSection.allCases.filter { $0.group == .syncStorage }
        #expect(syncSections == [.folderSync, .mailStorage, .importExport, .preferenceSync])
    }

    @Test("Privacy & Security group contains privacy, security, and agentAccess")
    func privacySecurityGroupOrder() {
        let privacySections = SettingsSection.allCases.filter { $0.group == .privacySecurity }
        #expect(privacySections == [.privacy, .security, .agentAccess])
    }

    @Test("App group contains Accounts and Appearance")
    func appGroupOrder() {
        let appSections = SettingsSection.allCases.filter { $0.group == .app }
        #expect(appSections == [.accounts, .appearance])
    }

    @Test("groupedVisibleSections groups v1Default sections in group order and omits empty groups")
    func groupedVisibleSectionsForV1Default() {
        let grouped = SettingsSectionAvailability.v1Default.groupedVisibleSections

        let groupNames = grouped.map(\.group)
        #expect(groupNames == [
            .app, .readingComposing, .organization,
            .syncStorage, .privacySecurity, .advanced,
        ])

        let app = grouped.first { $0.group == .app }?.sections
        #expect(app == [.accounts, .appearance])

        let reading = grouped.first { $0.group == .readingComposing }?.sections
        #expect(reading == [.notifications, .mailboxView, .compose, .signature, .templates, .aiWriter])

        let organization = grouped.first { $0.group == .organization }?.sections
        #if os(macOS)
        #expect(organization == [.vipAndReminders, .profiles, .smartViews, .rules, .autoReply, .calendarContacts])
        #else
        // iPhone and iPad open profiles from the mailbox list instead.
        #expect(organization == [.vipAndReminders, .smartViews, .rules, .autoReply, .calendarContacts])
        #endif

        let sync = grouped.first { $0.group == .syncStorage }?.sections
        #expect(sync == [.folderSync, .mailStorage, .importExport, .preferenceSync])

        let privacy = grouped.first { $0.group == .privacySecurity }?.sections
        #expect(privacy == [.privacy, .security])

        let advanced = grouped.first { $0.group == .advanced }?.sections
        #expect(advanced == [.about])
    }

    @Test("settings search matches section titles and user vocabulary")
    func settingsSearchMatchesTitlesAndKeywords() {
        let appearance = SettingsSectionAvailability.v1Default.groupedVisibleSections(matching: "dark mode")
        let gmail = SettingsSectionAvailability.v1Default.groupedVisibleSections(matching: "gmail")

        #expect(appearance.flatMap(\.sections) == [.appearance])
        #expect(gmail.flatMap(\.sections) == [.accounts])
    }

    @Test("settings search returns an empty result instead of unrelated sections")
    func settingsSearchCanReturnNoResults() {
        #expect(SettingsSectionAvailability.v1Default.groupedVisibleSections(matching: "zz-no-setting").isEmpty)
    }

    @Test("groupedVisibleSections omits groups with no visible sections")
    func groupedVisibleSectionsOmitsEmptyGroups() {
        // Custom availability with only accounts visible — only .app should appear
        let availability = SettingsSectionAvailability(visibleSections: [.accounts])
        let grouped = availability.groupedVisibleSections

        #expect(grouped.count == 1)
        #expect(grouped.first?.group == .app)
        #expect(grouped.first?.sections == [.accounts])
    }

    @Test("groupedVisibleSections preserves all visible sections across groups")
    func groupedVisibleSectionsPreservesAllVisible() {
        let grouped = SettingsSectionAvailability.allVisible.groupedVisibleSections
        let allGrouped = grouped.flatMap(\.sections)
        let expected = SettingsSection.allCases // allVisible includes every section in CaseIterable order

        #expect(allGrouped == expected)
    }
}
