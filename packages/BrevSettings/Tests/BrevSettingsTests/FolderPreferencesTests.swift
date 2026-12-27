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
import Foundation
import Testing

@Suite("FolderPreferences")
struct FolderPreferencesTests {
    @Test("defaults show common folders")
    func defaultsShowCommonFolders() throws {
        let defaults = try Self.makeDefaults()
        let prefs = FolderPreferences.load(from: defaults)

        #expect(prefs.showStarred == true)
        #expect(prefs.showSnoozed == true)
        #expect(prefs.showScheduled == true)
        #expect(prefs.showAllMail == false)
        #expect(prefs.showSpam == true)
        #expect(prefs.showTrash == true)
        #expect(prefs.showArchive == true)
    }

    @Test("saving and loading preserves every folder preference")
    func savingAndLoadingPreserves() throws {
        let defaults = try Self.makeDefaults()
        var prefs = FolderPreferences.defaults
        prefs.showAllMail = true
        prefs.showSpam = false

        prefs.save(to: defaults)
        let restored = FolderPreferences.load(from: defaults)

        #expect(restored.showAllMail == true)
        #expect(restored.showSpam == false)
    }

    @Test("Settings names folders the way the sidebar does")
    func sidebarNames() {
        let source = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let junk = Folder(id: "junk", name: "Junk E-mail", role: .spam)
        let project = Folder(id: "project", name: "Projects", role: .custom)
        let aliases = FolderAliasPreferencesPolicy.settingAlias(
            "Clients", folderID: "project", sourceID: source, in: .defaults
        )

        #expect(junk.sidebarName(in: source, aliases: aliases) == FolderAliasPreferencesPolicy.standardDisplayName(for: .spam))
        #expect(project.sidebarName(in: source, aliases: aliases) == "Clients")
        #expect(project.sidebarName(in: source, aliases: .defaults) == "Projects")
        #expect(project.sidebarName(in: nil, aliases: aliases) == "Projects")
    }

    @Test("unwritten folder keys fall back to defaults")
    func unwrittenKeysFallBack() throws {
        let defaults = try Self.makeDefaults()
        defaults.set(true, forKey: FolderPreferences.Key.showAllMail)

        let prefs = FolderPreferences.load(from: defaults)
        #expect(prefs.showAllMail == true)
        #expect(prefs.showArchive == FolderPreferences.defaults.showArchive)
    }

    @Test("decodes backups written before a key existed")
    func decodesPreIconBackups() throws {
        let json = """
        {
            "showStarred": false,
            "showSnoozed": true,
            "showScheduled": true,
            "showAllMail": true,
            "showSpam": true,
            "showTrash": true,
            "showArchive": false
        }
        """.data(using: .utf8)!

        let prefs = try JSONDecoder().decode(FolderPreferences.self, from: json)

        #expect(prefs.showStarred == false)
        #expect(prefs.showAllMail == true)
        #expect(prefs.showArchive == false)
        #expect(prefs.showIcons == FolderPreferences.defaults.showIcons)
    }

    @Test("settings store persists hidden folder preferences")
    func settingsStorePersistsHiddenFolderPreferences() throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let sourceID = MailSourceID(accountID: "acct-1", mailboxID: "work")
        let preferences = FolderVisibilityPreferences(hiddenFolderIDs: [
            SourceFolderID(sourceID: sourceID, folderID: "archive")
        ])

        store.save(preferences)

        #expect(store.folderVisibilityPreferences() == preferences)
    }

    private static func makeDefaults() throws -> UserDefaults {
        let suite = "FolderPreferencesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
