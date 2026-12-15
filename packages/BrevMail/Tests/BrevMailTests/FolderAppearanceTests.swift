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
@testable import BrevMail
import Foundation
import Testing

@Suite("Folder appearance")
struct FolderAppearanceTests {
    private let source = MailSourceID(accountID: "account", mailboxID: "one")
    private let folders = [
        Folder(id: "Label_44", name: "Archive", role: .custom),
        Folder(id: "Label_19", name: "Archive/Travel", role: .custom, parentID: "Label_44"),
        Folder(id: "Label_8", name: "Tickets", role: .custom, parentID: "Label_19")
    ]

    private func key(_ id: String) -> SourceFolderID {
        SourceFolderID(sourceID: source, folderID: id)
    }

    @Test("Icon and color follow the nearest explicit choice independently through opaque folder IDs")
    func inheritedStyles() {
        var preferences = FolderAppearancePreferences()
        let root = FolderAppearance(icon: .briefcase, color: .blue)
        preferences[key("Label_44")] = root
        preferences[key("Label_19")] = FolderAppearance(color: .orange)
        preferences[key("Label_8")] = FolderAppearance(icon: .star)
        var resolved = preferences.resolved(in: folders.reversed(), sourceID: source)
        #expect(resolved["Label_19"] == FolderAppearance(icon: .briefcase, color: .orange))
        #expect(resolved["Label_8"] == FolderAppearance(icon: .star, color: .orange))
        preferences[key("Label_19")] = FolderAppearance()
        preferences[key("Label_44")] = FolderAppearance(icon: .house, color: .green)
        resolved = preferences.resolved(in: folders, sourceID: source)
        #expect(resolved["Label_19"] == FolderAppearance(icon: .house, color: .green))
        #expect(resolved["Label_8"] == FolderAppearance(icon: .star, color: .green))
        preferences[key("Label_8")] = FolderAppearance()
        preferences[key("Label_44")] = FolderAppearance()
        #expect(preferences.data.isEmpty)
    }

    @Test("Preferences round trip locally, follow a rename and isolate accounts and mailboxes")
    func persistence() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = MailSourceID(accountID: "other", mailboxID: source.mailboxID)
        let second = MailSourceID(accountID: source.accountID, mailboxID: "another")
        var preferences = FolderAppearancePreferences()
        let style = FolderAppearance(icon: .star, color: .purple)
        preferences[key("Label_44")] = style
        #expect(preferences.resolved(in: folders, sourceID: second).isEmpty)
        #expect(preferences.resolved(in: folders, sourceID: other).isEmpty)
        #expect(preferences.resolved(in: folders, sourceID: nil).isEmpty)
        preferences[SourceFolderID(sourceID: other, folderID: "Label_44")] = style
        preferences.move(key("Label_44"), to: "updated", in: folders)
        #expect(preferences[key("Label_44")] == FolderAppearance())
        #expect(FolderAppearancePreferences(data: preferences.data)[key("updated")] == style)
        defaults.set(preferences.data, forKey: FolderAppearancePreferences.storageKey)
        FolderAppearancePreferences.removeAccount(source.accountID, from: defaults)
        let saved = try FolderAppearancePreferences(data: #require(defaults.data(forKey: FolderAppearancePreferences.storageKey)))
        #expect(saved[key("updated")] == FolderAppearance())
        #expect(saved.resolved(in: folders, sourceID: other)["Label_8"] == style)
    }

    @Test("Renaming a path also moves nested overrides without touching similar sibling paths")
    func renameParent() {
        let tree = [
            Folder(id: "Work", name: "Work", role: .custom),
            Folder(id: "Work.A", name: "A", role: .custom, parentID: "Work"),
            Folder(id: "Work.A.B", name: "B", role: .custom, parentID: "Work.A"),
            Folder(id: "Workshop", name: "Workshop", role: .custom)
        ]
        var preferences = FolderAppearancePreferences()
        preferences[key("Work.A.B")] = FolderAppearance(color: .purple)
        preferences[key("Workshop")] = FolderAppearance(icon: .star)
        preferences.move(key("Work"), to: "Projects", in: tree)
        #expect(preferences[key("Work.A.B")] == FolderAppearance())
        #expect(preferences[key("Projects.A.B")].color == .purple)
        #expect(preferences[key("Workshop")].icon == .star)
    }

    @Test("Missing ancestors, invalid data and cycles are safe")
    func malformedHierarchy() {
        var preferences = FolderAppearancePreferences(data: Data([0]))
        preferences[key("a")] = FolderAppearance(icon: .house)
        let rows = [
            Folder(id: "a", name: "A", role: .custom, parentID: "b"),
            Folder(id: "b", name: "B", role: .custom, parentID: "a"),
            Folder(id: "c", name: "A/C", role: .custom, parentID: "missing")
        ]
        let resolved = preferences.resolved(in: rows, sourceID: source)
        #expect(resolved["a"]?.icon == .house)
        #expect(resolved["c"] == nil)
    }
}
