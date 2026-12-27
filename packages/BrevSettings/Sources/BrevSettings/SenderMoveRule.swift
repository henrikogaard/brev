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
import Foundation

/// A device-local instruction to file new Inbox deliveries from one exact address.
/// Kept out of portable preferences, server rules and the general filtering switch.
public struct SenderMoveRule: Codable, Equatable, Sendable, Identifiable {
    /// Stable identity for the settings list.
    public let id: UUID
    /// Account and mailbox that own both folders.
    public let sourceID: MailSourceID
    /// Exact sender address, normalized once at creation.
    public let sender: String
    /// Server folder identifier in this mailbox.
    public let folderID: Folder.ID
    /// Name at the time of the move, for display only.
    public let folderName: String
    /// Never apply the instruction to history.
    public let createdAt: Date

    /// Creates a rule only for ordinary filing destinations.
    public init?(sourceID: MailSourceID, sender: String, destination: Folder, now: Date = Date()) {
        let address = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isFilingDestination(destination), address.contains("@"),
              !address.contains(where: \.isWhitespace) else { return nil }
        id = UUID()
        self.sourceID = sourceID
        self.sender = address
        folderID = destination.id
        folderName = destination.name
        createdAt = now
    }

    /// Check again just before execution, since a folder's role may have changed.
    public static func isFilingDestination(_ folder: Folder) -> Bool {
        folder.role == .custom || folder.role == .archive
    }

    /// Reads only rules belonging to this account.
    public static func load(accountID: String, store: SettingsPersistenceStore = .standard) -> [Self] {
        guard let data = store.data(forKey: storageKey(accountID)),
              let rules = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return rules.filter { $0.sourceID.accountID == accountID }
    }

    /// Saving a new destination supersedes this sender's earlier choice for this mailbox.
    public func save(to store: SettingsPersistenceStore = .standard) {
        var rules = Self.load(accountID: sourceID.accountID, store: store)
        rules.removeAll { $0.sourceID == sourceID && $0.sender == sender }
        rules.append(self)
        persist(rules, to: store)
    }

    /// Removes just this instruction, leaving other mailboxes untouched.
    public func remove(from store: SettingsPersistenceStore) {
        let rules = Self.load(accountID: sourceID.accountID, store: store)
        persist(rules.filter { $0.id != id }, to: store)
    }

    static func storageKey(_ accountID: String) -> String {
        "localRules.senderMoves.v1." + accountID
    }

    private func persist(_ rules: [Self], to store: SettingsPersistenceStore) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        store.saveData(rules.isEmpty ? nil : data, forKey: Self.storageKey(sourceID.accountID))
        NotificationCenter.default.post(name: .brevLocalRulesDidChange, object: nil)
    }
}
