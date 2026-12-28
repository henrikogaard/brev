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

@Suite("Settings search")
struct SettingsSearchTests {
    #if os(macOS)
    private static let build = SettingsSectionAvailability.macOSDirectDownload
    #else
    private static let build = SettingsSectionAvailability.v1Default
    #endif

    /// The other words for a setting are only in the String Catalog. `swift test` with Xcode 16, as on
    /// GitHub, copies the catalog without compiling it, and a lookup there returns the key.
    private static let hasSearchTerms = String(localized: "search.terms.ai", bundle: .module) != "search.terms.ai"

    private func find(_ query: String, accounts: [BrevAccount] = []) -> [SettingsSearchEntry] {
        SettingsSearch.results(for: query, in: SettingsSearch.entries(availability: Self.build, accounts: accounts))
    }

    // MARK: - What people type

    @Test("the words people use lead to the setting", .enabled(if: Self.hasSearchTerms), arguments: [
        ("gmail", SettingsPlace(.accounts), "Accounts"),
        ("fetch schedule", SettingsPlace(.accounts), "Check for mail"),
        ("vacation", SettingsPlace(.autoReply), "Auto-Reply"),
        ("caldav", SettingsPlace(.accounts), "Calendars, contacts and tasks"),
        ("dark mode", SettingsPlace(.appearance), "Appearance"),
        ("font size", SettingsPlace(.appearance), "Text size"),
        ("compact", SettingsPlace(.appearance), "Density"),
        ("font", SettingsPlace(.appearanceDetails), "Font"),
        ("threading", SettingsPlace(.mailboxes), "Group conversations"),
        ("saved search", SettingsPlace(.smartViews), "Smart Views"),
        ("Undo send", SettingsPlace(.writing), "Undo send"),
        ("canned reply", SettingsPlace(.templates), "Templates"),
        ("do not disturb", SettingsPlace(.notifications), "Quiet hours"),
        ("sieve", SettingsPlace(.mailRules), "Mail rules"),
        ("spam", SettingsPlace(.blockedSenders), "Blocked senders"),
        ("claude", SettingsPlace(.ai), "AI"),
        ("codex", SettingsPlace(.ai), "AI"),
        ("opencode", SettingsPlace(.ai), "AI"),
        ("mistral vibe", SettingsPlace(.ai), "AI"),
        ("ollama", SettingsPlace(.ai), "AI"),
        ("remote images", SettingsPlace(.privacy), PrivacySection.loadImagesTitle),
        ("gravatar", SettingsPlace(.senderImages), "Gravatar"),
        ("s/mime", SettingsPlace(.encryption), "Use S/MIME"),
        ("offline", SettingsPlace(.storage), "Storage"),
        ("background", SettingsPlace(.storageDetails), RecentMailSearchGroup.switchTitle),
        ("24-hour", SettingsPlace(.general), "Time format"),
        ("open source", SettingsPlace(.about), "About Brev"),
    ])
    func words(query: String, place: SettingsPlace, title: String) throws {
        let results = find(query)
        #expect(results.contains { $0.place == place && $0.title == title }, "\(query) finds \(results.map(\.title))")
    }

    @Test("a setting's own name comes before pages that only mention it")
    func order() {
        #expect(find("Rules").first?.place == SettingsPlace(.mailRules))
        #expect(find("Themes").first?.title == "Themes")
        #expect(find("Memory").first?.place == SettingsPlace(.aiMemory))
        #expect(find("Privacy").first?.isPage == true)
        #expect(find("Font").first?.title == "Font")
    }

    @Test("nothing is found for nonsense or an empty field")
    func nothing() {
        #expect(find("zz-no-setting").isEmpty)
        #expect(find("").isEmpty)
        #expect(find(" - ").isEmpty)
    }

    @Test("the licenses are only found where About Brev has them")
    func macRows() {
        #if os(macOS)
        #expect(!find(AboutSection.licensesTitle).isEmpty)
        #else
        #expect(find(AboutSection.licensesTitle).isEmpty)
        #endif
    }

    @Test("an account is found by its name and its address")
    func accounts() {
        let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "robin@example.com")
        let home = BrevAccount(id: "home", displayName: "Home", emailAddress: "robin@example.org")
        #expect(find("robin example com", accounts: [work, home]).first?.place == SettingsPlace(.account("work")))
        // With one account its buttons are on its own page. With several the list comes first.
        #expect(find("Sign out", accounts: [work]).first?.place == SettingsPlace(.account("work")))
        #expect(find("Sign out", accounts: [work, home]).first?.place == SettingsPlace(.accounts))
    }

    @Test("the command palette finds a page by what is on it")
    func palette() {
        #expect(SettingsSection.appearance.matches(searchQuery: "font"))
        #expect(!SettingsSection.accounts.matches(searchQuery: "font"))
        #expect(SettingsSection.privacy.matches(searchQuery: "tracking"))
        #expect(!SettingsSection.aiWriter.matches(searchQuery: ""))
    }

    @Test("the command palette knows other words for a page", .enabled(if: Self.hasSearchTerms))
    func paletteWords() {
        #expect(SettingsSection.aiWriter.matches(searchQuery: "claude"))
    }

    // MARK: - How words are compared

    private func ranked(_ query: String, _ entries: [(title: String, terms: String)]) -> [String] {
        SettingsSearch.results(for: query, in: entries.map {
            SettingsSearchEntry(section: .accounts, place: SettingsPlace(.accounts), title: $0.title, terms: $0.terms)
        }).map(\.title)
    }

    @Test("exact names come first, then beginnings, whole words, parts of words and other words for it")
    func ranking() {
        let entries = [
            (title: "Other", terms: "sound"), (title: "Ultrasound", terms: ""), (title: "Alert sound", terms: ""),
            (title: "Sound level", terms: ""), (title: "Sound", terms: ""), (title: "Unrelated", terms: "noise"),
        ]
        #expect(ranked("sound", entries) == ["Sound", "Sound level", "Alert sound", "Ultrasound", "Other"])
    }

    @Test("one or two letters only match the start of a word")
    func shortWords() {
        let entries = [(title: "Email", terms: ""), (title: "KI", terms: "ai"), (title: "Skin", terms: "")]
        #expect(ranked("ai", entries) == ["KI"])
        #expect(ranked("ki", entries) == ["KI"])
    }

    @Test("case, accents, hyphens and word order do not matter")
    func spelling() {
        let entries = [(title: "E-post på Mac", terms: "blåkopi, S/MIME")]
        for query in ["e-post", "e post", "epost", "E-POST", "pa mac", "mac epost", "blakopi", "s/mime", "mime mac"] {
            #expect(ranked(query, entries) == ["E-post på Mac"], "\(query) finds it")
        }
        #expect(ranked("epost linux", entries).isEmpty)
    }

    // MARK: - What each app offers

    @Test("search only lists what this build has")
    func builds() {
        func titles(_ build: SettingsSectionAvailability) -> Set<String> {
            Set(SettingsSearch.entries(availability: build).map(\.title))
        }
        #expect(titles(.allVisible).contains("Demo mailbox"))
        #expect(!titles(.macOSDirectDownload).contains("Demo mailbox"))
        #expect(!titles(.v1Default).contains("Look for updates"))
        let macOnly = [
            "Open Brev at login", "Check mail when the window is closed", "Single-key shortcuts", "Transparency",
            "Panel at the top of the screen", "Import mail", "Downloaded models", "Unread count on the Dock icon",
        ]
        let found = titles(.v1Default)
        #if os(macOS)
        #expect(found.isSuperset(of: macOnly))
        #expect(!found.contains("Unread count on the app icon"))
        #else
        #expect(found.isDisjoint(with: macOnly))
        #expect(found.contains("Unread count on the app icon"))
        #endif
    }

    @Test("each result names its page once and says where it is")
    func trails() throws {
        let entries = SettingsSearch.entries(availability: .allVisible)
        #expect(Set(entries.map(\.id)).count == entries.count)
        let page = try #require(entries.first { $0.place == SettingsPlace(.privacy) && $0.isPage })
        #expect(page.trail.isEmpty)
        let fonts = try #require(entries.first { $0.title == "Font" })
        #expect(fonts.trail == "Appearance › Advanced")
        let signatures = try #require(entries.first { $0.place == SettingsPlace(.signatures) })
        #expect(signatures.trail == "Writing")
    }
}

#if os(macOS)
import SwiftUI

@Suite("Settings search rows on the Mac", .serialized)
@MainActor
struct SettingsSearchRowTests {
    /// The pages that have rows a result scrolls to.
    private static let places: [SettingsPlace] = {
        var seen = Set<SettingsPlace>()
        return SettingsSearch.pageEntries.filter { $0.row != nil }.map(\.place).filter { seen.insert($0).inserted }
    }()

    /// Rows a test can't look for: the theme cards have no heading, and a test build can't open at login.
    private static let unnamed: Set<String> = ["Themes", "Open Brev at login"]

    @Test("a result scrolls to a row that is on the page", arguments: places)
    func rows(place: SettingsPlace) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let rows = SettingsSearch.pageEntries.filter { $0.place == place }.compactMap(\.row)
        // Picking a row that is folded away opens the part it is in.
        let page = fixture.page(place, row: rows.last)
        try await LoadedSettingsImage.host(page, size: CGSize(width: 1000, height: 2400)) { view in
            for row in rows where !Self.unnamed.contains(row) {
                let isShown = try await LoadedSettingsImage.waits(for: row, in: view)
                #expect(isShown, "\(place) has no row named \(row)")
            }
        }
    }
}
#endif
