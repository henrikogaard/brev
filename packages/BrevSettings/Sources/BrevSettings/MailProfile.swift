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

/// A local saved workspace that filters which mail sources are visible.
///
/// Profiles are presentation state only: switching profiles does not
/// disconnect accounts, switch backend auth state, or mutate provider
/// configuration. The same source can appear in any number of profiles.
public struct MailProfile: Identifiable, Equatable, Hashable, Codable, Sendable {
    public static let allMailboxesID = "__brev_all_mailboxes"

    public var id: String
    public var name: String
    public var sourceIDs: [MailSourceID]
    /// `true` for the built-in All Mailboxes profile, which is never saved.
    public var isSystem: Bool

    /// Creates a profile that shows `sourceIDs`.
    public init(
        id: String = UUID().uuidString,
        name: String,
        sourceIDs: [MailSourceID],
        isSystem: Bool = false
    ) {
        self.id = id
        self.name = name
        self.sourceIDs = sourceIDs
        self.isSystem = isSystem
    }

    /// A saved profile has a name and at least one mailbox.
    public var isValidForSaving: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sourceIDs.isEmpty
    }

    /// The built-in profile that shows every mailbox.
    public static func allMailboxes(sourceIDs: [MailSourceID]) -> MailProfile {
        MailProfile(
            id: allMailboxesID,
            name: String(localized: "allMailboxes.title", bundle: .module),
            sourceIDs: sourceIDs,
            isSystem: true
        )
    }
}

/// Reads and writes the profiles a person has made.
public enum MailProfileStorage {
    /// The preference that holds the encoded profiles.
    public static let storageKey = "mail.profiles.custom.v1"

    /// Reads the persisted custom-profile payload. Used to seed the root
    /// view's cached decode before `AppStorage` values are readable.
    public static func load(from defaults: UserDefaults = .standard) -> [MailProfile] {
        decode(defaults.string(forKey: storageKey) ?? "")
    }

    /// Decodes a stored payload. Anything unreadable counts as no profiles.
    public static func decode(_ rawValue: String) -> [MailProfile] {
        guard let data = rawValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([MailProfile].self, from: data)
        else { return [] }
        return decoded.filter { !$0.isSystem }
    }

    /// Encodes the profiles a person has made, without the built-in one.
    public static func encode(_ profiles: [MailProfile]) -> String {
        let customProfiles = profiles.filter { !$0.isSystem }
        guard let data = try? JSONEncoder().encode(customProfiles),
              let rawValue = String(data: data, encoding: .utf8)
        else { return "[]" }
        return rawValue
    }
}

/// Which way a profile moves in the list.
public enum MailProfileMoveDirection: Sendable {
    case up
    case down
}

/// Which profiles exist, which one is active and what it shows.
public enum MailProfileSelectionPolicy {
    /// The built-in profile followed by the valid custom ones.
    public static func resolvedProfiles(
        customProfiles: [MailProfile],
        availableSourceIDs: [MailSourceID]
    ) -> [MailProfile] {
        let normalizedCustomProfiles = normalizedCustomProfiles(
            customProfiles,
            availableSourceIDs: availableSourceIDs
        )
        return [
            .allMailboxes(sourceIDs: availableSourceIDs),
        ] + normalizedCustomProfiles
    }

    /// Trims names, drops duplicates and leaves out profiles that cannot be saved.
    public static func normalizedCustomProfiles(
        _ customProfiles: [MailProfile],
        availableSourceIDs _: [MailSourceID]
    ) -> [MailProfile] {
        // Availability is transient. Only explicit profile edits remove membership.
        return customProfiles
            .filter { !$0.isSystem }
            .compactMap { profile in
                guard profile.isValidForSaving else { return nil }
                let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let sourceIDs = orderedUnique(profile.sourceIDs)
                return MailProfile(
                    id: profile.id,
                    name: name,
                    sourceIDs: sourceIDs,
                    isSystem: false
                )
            }
    }

    /// The proposed profile if it still exists, otherwise All Mailboxes.
    public static func selectedProfileID(
        _ proposedID: MailProfile.ID,
        profiles: [MailProfile]
    ) -> MailProfile.ID {
        profiles.contains { $0.id == proposedID }
            ? proposedID
            : MailProfile.allMailboxesID
    }

    /// The mailboxes a custom profile shows, or `nil` when all are shown.
    public static func sourceIDs(
        for activeProfileID: MailProfile.ID,
        profiles: [MailProfile]
    ) -> Set<MailSourceID>? {
        let selectedID = selectedProfileID(activeProfileID, profiles: profiles)
        guard let profile = profiles.first(where: { $0.id == selectedID }),
              !profile.isSystem
        else { return nil }
        return Set(profile.sourceIDs)
    }

    /// Moves a custom profile one step in the list.
    public static func moveCustomProfile(
        id: MailProfile.ID,
        direction: MailProfileMoveDirection,
        in profiles: [MailProfile]
    ) -> [MailProfile] {
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              !profiles[index].isSystem
        else {
            return profiles
        }
        let destinationIndex: Int
        switch direction {
        case .up:
            destinationIndex = index - 1
        case .down:
            destinationIndex = index + 1
        }
        guard profiles.indices.contains(destinationIndex) else {
            return profiles
        }
        var movedProfiles = profiles
        movedProfiles.swapAt(index, destinationIndex)
        return movedProfiles
    }

    private static func orderedUnique(_ sourceIDs: [MailSourceID]) -> [MailSourceID] {
        var seen: Set<MailSourceID> = []
        var result: [MailSourceID] = []
        for sourceID in sourceIDs where seen.insert(sourceID).inserted {
            result.append(sourceID)
        }
        return result
    }
}
