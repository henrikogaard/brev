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

/// What a remembered fact is about.
public enum AgentMemorySettingsCategory: String, CaseIterable, Identifiable, Equatable, Sendable {
    case identityAndStyle
    case keyPeople
    case schedulingPreferences
    case triageAndRules
    case activeProjects

    public var id: String { rawValue }

    /// Localized human-readable title for this memory category.
    public var title: String {
        switch self {
        case .identityAndStyle:
            return String(localized: "Identity & style", bundle: .module)
        case .keyPeople:
            return String(localized: "Key people", bundle: .module)
        case .schedulingPreferences:
            return String(localized: "Scheduling", bundle: .module)
        case .triageAndRules:
            return String(localized: "Triage & rules", bundle: .module)
        case .activeProjects:
            return String(localized: "Active projects", bundle: .module)
        }
    }
}

/// Decoupled view model row representing one persisted encrypted memory fact.
public struct AgentMemorySettingsEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fact: String
    public let category: AgentMemorySettingsCategory
    public let pinned: Bool
    public let updatedAt: Date

    /// Creates a settings-facing representation of one Agent Memory entry.
    public init(
        id: UUID,
        fact: String,
        category: AgentMemorySettingsCategory,
        pinned: Bool,
        updatedAt: Date
    ) {
        self.id = id
        self.fact = fact
        self.category = category
        self.pinned = pinned
        self.updatedAt = updatedAt
    }
}

/// What the memory page shows.
public struct AgentMemorySettingsSnapshot: Equatable, Sendable {
    public let isPaused: Bool
    public let entries: [AgentMemorySettingsEntry]

    /// Creates an Agent Memory settings snapshot.
    public init(isPaused: Bool, entries: [AgentMemorySettingsEntry]) {
        self.isPaused = isPaused
        self.entries = entries
    }
}

/// Decoupled async adapter bridging `BrevMail.AgentMemoryStore` into `BrevSettings`.
public struct AgentMemorySettingsController: Sendable {
    public let load: @Sendable () async -> AgentMemorySettingsSnapshot
    public let addFact: @Sendable (_ fact: String, _ category: AgentMemorySettingsCategory) async throws
        -> AgentMemorySettingsSnapshot
    public let updateFact: @Sendable (_ id: UUID, _ fact: String, _ category: AgentMemorySettingsCategory,
                                      _ pinned: Bool) async throws -> AgentMemorySettingsSnapshot
    public let deleteFact: @Sendable (_ id: UUID) async throws -> AgentMemorySettingsSnapshot
    public let setPaused: @Sendable (_ paused: Bool) async throws -> AgentMemorySettingsSnapshot
    public let clearAll: @Sendable () async throws -> AgentMemorySettingsSnapshot

    /// Connects the memory page to the encrypted store.
    public init(
        load: @escaping @Sendable () async -> AgentMemorySettingsSnapshot,
        addFact: @escaping @Sendable (String, AgentMemorySettingsCategory) async throws -> AgentMemorySettingsSnapshot,
        updateFact: @escaping @Sendable (UUID, String, AgentMemorySettingsCategory, Bool) async throws
            -> AgentMemorySettingsSnapshot,
        deleteFact: @escaping @Sendable (UUID) async throws -> AgentMemorySettingsSnapshot,
        setPaused: @escaping @Sendable (Bool) async throws -> AgentMemorySettingsSnapshot,
        clearAll: @escaping @Sendable () async throws -> AgentMemorySettingsSnapshot
    ) {
        self.load = load
        self.addFact = addFact
        self.updateFact = updateFact
        self.deleteFact = deleteFact
        self.setPaused = setPaused
        self.clearAll = clearAll
    }
}
