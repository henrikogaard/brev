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

import Foundation

/// Which AI app on this Mac helps with mail.
///
/// Stays on this Mac: it is neither synced through iCloud nor part of a backup.
public struct LocalAssistantSettings: Codable, Equatable, Sendable {
    static let key = "ai.acp.localBridgeSettings.v1"
    /// Identifier of the user's own command, next to the clients Brev knows.
    public static let customClientID = "custom"

    /// The app in use, or `nil`.
    public private(set) var clientID: String?
    /// A command for an app Brev doesn't know.
    public var customCommand: String
    /// Arguments for ``customCommand``, as the user typed them.
    public var customArguments: String
    /// Accounts that use something else while an app is in use.
    private(set) var optedOutAccountIDs: Set<String> = []
    /// The only accounts that use the app, as older versions of Brev stored them.
    private var onlyAccountIDs: Set<String>?

    /// Creates settings.
    public init(clientID: String? = nil, customCommand: String = "", customArguments: String = "") {
        self.clientID = clientID
        self.customCommand = customCommand
        self.customArguments = customArguments
    }

    /// Returns whether the app helps with `accountID`.
    func includes(accountID: String) -> Bool {
        clientID != nil && !optedOutAccountIDs.contains(accountID) && onlyAccountIDs?.contains(accountID) != false
    }

    mutating func use(_ clientID: String?, optedOut: Set<String>) {
        self.clientID = clientID
        optedOutAccountIDs = optedOut
        onlyAccountIDs = nil
    }

    mutating func setIncluded(_ isIncluded: Bool, accountID: String) {
        if isIncluded {
            optedOutAccountIDs.remove(accountID)
            onlyAccountIDs?.insert(accountID)
        } else {
            optedOutAccountIDs.insert(accountID)
        }
    }

    /// The program in ``customCommand``, or an empty text while there is none.
    public var customName: String {
        let command = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? "" : URL(fileURLWithPath: command).lastPathComponent
    }

    /// ``customArguments`` as a list. Quotes keep words together.
    public var customArgumentList: [String] {
        var list: [String] = []
        var current: String?
        var quote: Character?
        for character in customArguments {
            if character == quote {
                quote = nil
            } else if quote == nil, character == "\"" || character == "'" {
                quote = character
                current = current ?? ""
            } else if quote == nil, character.isWhitespace {
                if let word = current { list.append(word) }
                current = nil
            } else {
                current = (current ?? "") + String(character)
            }
        }
        return list + [current].compactMap { $0 }
    }

    /// Loads the settings.
    public static func load(from defaults: UserDefaults = .standard) -> LocalAssistantSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    /// Saves the settings.
    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    // MARK: Stored form

    private enum CodingKeys: String, CodingKey {
        case clientID = "activeHarnessID"
        case customCommand, customArguments, optedOutAccountIDs
        case onlyAccountIDs = "participatingAccountIDs"
        /// Off in older versions of Brev meant that no app was in use, even with one stored.
        case wasEnabled = "isBridgeListenerEnabled"
    }

    /// Reads the settings, also those of older versions of Brev.
    public init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        let wasEnabled = try stored.decodeIfPresent(Bool.self, forKey: .wasEnabled) ?? true
        clientID = try wasEnabled ? stored.decodeIfPresent(String.self, forKey: .clientID) : nil
        customCommand = try stored.decodeIfPresent(String.self, forKey: .customCommand) ?? ""
        customArguments = try stored.decodeIfPresent(String.self, forKey: .customArguments) ?? ""
        optedOutAccountIDs = try stored.decodeIfPresent(Set<String>.self, forKey: .optedOutAccountIDs) ?? []
        onlyAccountIDs = try stored.decodeIfPresent(Set<String>.self, forKey: .onlyAccountIDs)
    }

    /// Writes the settings.
    public func encode(to encoder: any Encoder) throws {
        var stored = encoder.container(keyedBy: CodingKeys.self)
        try stored.encodeIfPresent(clientID, forKey: .clientID)
        try stored.encode(customCommand, forKey: .customCommand)
        try stored.encode(customArguments, forKey: .customArguments)
        try stored.encode(optedOutAccountIDs, forKey: .optedOutAccountIDs)
        try stored.encodeIfPresent(onlyAccountIDs, forKey: .onlyAccountIDs)
    }
}
