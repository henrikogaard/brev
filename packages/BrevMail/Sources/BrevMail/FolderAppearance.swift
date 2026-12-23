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
import BrevThemes
import Foundation

/// Only explicit choices are saved. Each missing part follows its nearest styled ancestor.
struct FolderAppearance: Codable, Equatable, Sendable {
    enum Icon: String, CaseIterable, Codable, Sendable {
        case folder, tray, archivebox, tag, star, heart, house, briefcase
        case person = "person.2"
        case document = "doc.text"
        case bank = "building.columns"
        case cart, airplane, car, calendar, flag
    }

    var icon: Icon?
    private var category: Int?

    var color: BrevCategoryColor? {
        get { category.flatMap(BrevCategoryColor.init(rawValue:)) }
        set { category = newValue?.rawValue }
    }

    init(icon: Icon? = nil, color: BrevCategoryColor? = nil) {
        self.icon = icon
        category = color?.rawValue
    }

    func inheriting(_ parent: Self) -> Self {
        Self(icon: icon ?? parent.icon, color: color ?? parent.color)
    }
}

struct FolderAppearancePreferences {
    static let storageKey = "folder.appearance"
    private var overrides: [SourceFolderID: FolderAppearance]

    private static let decodeCacheLock = NSLock()
    private nonisolated(unsafe) static var decodeCache: [Data: [SourceFolderID: FolderAppearance]] = [:]
    private static let maxDecodeCacheEntries = 16

    init(data: Data = Data()) {
        guard !data.isEmpty else {
            overrides = [:]
            return
        }
        if let cached = Self.decodeCacheLock.withLock({ Self.decodeCache[data] }) {
            overrides = cached
            return
        }
        let decoded = (try? JSONDecoder().decode([SourceFolderID: FolderAppearance].self, from: data)) ?? [:]
        Self.decodeCacheLock.withLock {
            if Self.decodeCache.count >= Self.maxDecodeCacheEntries {
                Self.decodeCache.removeAll(keepingCapacity: true)
            }
            Self.decodeCache[data] = decoded
        }
        overrides = decoded
    }

    var data: Data {
        guard !overrides.isEmpty,
              let encoded = try? JSONEncoder().encode(overrides) else {
            return Data()
        }
        Self.decodeCacheLock.withLock {
            if Self.decodeCache.count >= Self.maxDecodeCacheEntries {
                Self.decodeCache.removeAll(keepingCapacity: true)
            }
            Self.decodeCache[encoded] = overrides
        }
        return encoded
    }

    subscript(key: SourceFolderID) -> FolderAppearance {
        get { overrides[key] ?? FolderAppearance() }
        set { overrides[key] = newValue == FolderAppearance() ? nil : newValue }
    }

    /// Resolve against the unfiltered provider tree. Gmail IDs and IMAP delimiters are opaque.
    func resolved(in folders: [Folder], sourceID: MailSourceID?) -> [Folder.ID: FolderAppearance] {
        guard let sourceID, !overrides.isEmpty else { return [:] }
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resolved: [Folder.ID: FolderAppearance] = [:]
        for folder in folders {
            let style = appearance(for: folder, sourceID: sourceID) { byID[$0] }
            if style != FolderAppearance() { resolved[folder.id] = style }
        }
        return resolved
    }

    /// Favorites need only the candidate and its own ancestors.
    func appearance(for folder: Folder, in section: MailSourceSection) -> FolderAppearance {
        appearance(for: folder, sourceID: section.id) { id in section.folders.first { $0.id == id } }
    }

    private func appearance(
        for folder: Folder, sourceID: MailSourceID, lookup: (Folder.ID) -> Folder?
    ) -> FolderAppearance {
        guard !overrides.isEmpty else { return FolderAppearance() }
        var style = FolderAppearance()
        var current: Folder? = folder
        var seen: Set<Folder.ID> = []
        while let node = current, seen.insert(node.id).inserted {
            style = style.inheriting(self[SourceFolderID(sourceID: sourceID, folderID: node.id)])
            if style.icon != nil, style.color != nil { break }
            current = node.parentID.flatMap(lookup)
        }
        return style
    }

    mutating func move(_ key: SourceFolderID, to newID: Folder.ID, in folders: [Folder]) {
        guard newID != key.folderID, !overrides.isEmpty else { return }
        // Path-based servers rename a whole subtree. Confirm membership from the
        // original tree, preserving the server's delimiter and the complete suffix.
        let children = Dictionary(grouping: folders, by: \.parentID)
        var stack = [key.folderID]
        var seen: Set<Folder.ID> = []
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else { continue }
            stack.append(contentsOf: (children[id] ?? []).map(\.id))
            let old = SourceFolderID(sourceID: key.sourceID, folderID: id)
            guard id.hasPrefix(key.folderID), let style = overrides.removeValue(forKey: old) else { continue }
            let destination = newID + id.dropFirst(key.folderID.count)
            self[SourceFolderID(sourceID: key.sourceID, folderID: destination)] = style
        }
    }

    static func removeAccount(_ id: BrevAccount.ID, from defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: storageKey) else { return }
        var preferences = Self(data: data)
        preferences.overrides = preferences.overrides.filter { $0.key.sourceID.accountID != id }
        if preferences.overrides.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(preferences.data, forKey: storageKey)
        }
    }
}
