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

import BrevDesign
import BrevThemes
import Foundation
import SwiftUI

/// Category tags displayed in Settings → Writing → AI Writer → Agent Memory.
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

/// Snapshot loaded by `AgentMemorySettingsGroup`.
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

    /// Creates a decoupled controller connecting `AgentMemorySettingsGroup` to the encrypted store.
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

/// **Settings → Writing → AI Writer → Agent Memory** management UI.
///
/// Allows inspecting, searching, adding, pinning, editing, pausing, deleting, or clearing
/// Brev's encrypted sandbox-local Agent Memory (`agent-memory.brv1`).
struct AgentMemorySettingsGroup: View {
    @Environment(\.brevTheme) private var theme

    let controller: AgentMemorySettingsController

    @State private var snapshot = AgentMemorySettingsSnapshot(isPaused: false, entries: [])
    @State private var searchQuery = ""
    @State private var selectedCategory: AgentMemorySettingsCategory?
    @State private var newFactText = ""
    @State private var newFactCategory: AgentMemorySettingsCategory = .identityAndStyle
    @State private var editingEntryID: UUID?
    @State private var editingFactText = ""
    @State private var statusMessage: String?
    @State private var statusTone: SettingsCalloutTone = .info
    @State private var isWorking = false

    private var filteredEntries: [AgentMemorySettingsEntry] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.entries.filter { entry in
            if let selectedCategory, entry.category != selectedCategory {
                return false
            }
            if !needle.isEmpty, !entry.fact.lowercased().contains(needle) {
                return false
            }
            return true
        }
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Agent memory", bundle: .module),
            subtitle: String(
                localized: "Facts Brev remembers to personalize your Today briefing, drafts, and Assistant answers. Stored encrypted on this device only — never synced via iCloud or included in backups.",
                bundle: .module
            ),
            symbolName: "brain"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsToggleRow(
                    symbolName: "pause.circle",
                    title: String(localized: "Pause agent memory", bundle: .module),
                    subtitle: String(
                        localized: "Temporarily stop injecting or saving memory facts without deleting existing items.",
                        bundle: .module
                    ),
                    isOn: pausedBinding
                )

                addFactForm

                if !snapshot.entries.isEmpty {
                    filterControls
                }

                if let statusMessage {
                    SettingsInfoCallout(
                        symbolName: statusTone == .warning ? "exclamationmark.triangle" : "checkmark.circle",
                        message: statusMessage,
                        tone: statusTone
                    )
                }

                if filteredEntries.isEmpty {
                    Text(
                        snapshot.entries.isEmpty
                            ? String(
                                localized: "No saved memory facts yet. Add preferences like your writing tone, working hours, or VIP contacts.",
                                bundle: .module
                            )
                            : String(localized: "No memory facts match the current filter.", bundle: .module)
                    )
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                } else {
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        ForEach(filteredEntries) { entry in
                            entryRow(entry)
                        }
                    }
                }

                if !snapshot.entries.isEmpty {
                    HStack {
                        Spacer(minLength: 0)
                        SettingsButton(
                            String(localized: "Clear all memory", bundle: .module),
                            style: .destructive,
                            confirmationTitle: String(localized: "Delete all saved agent memory facts?", bundle: .module)
                        ) {
                            Task { await performClearAll() }
                        }
                        .disabled(isWorking)
                    }
                }
            }
            .task {
                snapshot = await controller.load()
            }
        }
    }

    private var pausedBinding: Binding<Bool> {
        Binding(
            get: { snapshot.isPaused },
            set: { newValue in
                Task { await performSetPaused(newValue) }
            }
        )
    }

    private var addFactForm: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Add a fact", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)

            TextField(
                String(localized: "e.g., Prefer concise Norwegian replies for local clients", bundle: .module),
                text: $newFactText
            )
            .textFieldStyle(.roundedBorder)

            HStack(spacing: BrevSpacing.sm) {
                Picker(String(localized: "Category", bundle: .module), selection: $newFactCategory) {
                    ForEach(AgentMemorySettingsCategory.allCases) { category in
                        Text(category.title).tag(category)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Spacer(minLength: BrevSpacing.xs)

                SettingsButton(String(localized: "Add fact", bundle: .module), style: .secondary) {
                    Task { await performAddFact() }
                }
                .disabled(isWorking || newFactText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            TextField(
                String(localized: "Search saved facts…", bundle: .module),
                text: $searchQuery
            )
            .textFieldStyle(.roundedBorder)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: BrevSpacing.xs) {
                    categoryFilterPill(
                        title: String(localized: "memoryFilter.all", defaultValue: "All", bundle: .module),
                        category: nil
                    )
                    ForEach(AgentMemorySettingsCategory.allCases) { category in
                        categoryFilterPill(title: category.title, category: category)
                    }
                }
            }
        }
    }

    private func categoryFilterPill(title: String, category: AgentMemorySettingsCategory?) -> some View {
        let isSelected = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .brevFont(.caption)
                .foregroundStyle(isSelected ? theme.accent.color : theme.textSecondary.color)
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.xxs)
                .background(isSelected ? theme.accent.color.opacity(0.14) : theme.bgSecondary.color)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func entryRow(_ entry: AgentMemorySettingsEntry) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            if editingEntryID == entry.id {
                TextField(String(localized: "Memory fact", bundle: .module), text: $editingFactText)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: BrevSpacing.sm) {
                    SettingsButton(String(localized: "Save", bundle: .module), style: .primary) {
                        Task { await performSaveEdit(entry) }
                    }
                    .disabled(isWorking || editingFactText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    SettingsButton(String(localized: "Cancel", bundle: .module), style: .secondary) {
                        editingEntryID = nil
                        editingFactText = ""
                    }
                }
            } else {
                HStack(alignment: .top, spacing: BrevSpacing.sm) {
                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                        Text(entry.fact)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(entry.category.title)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: BrevSpacing.sm)
                    HStack(spacing: BrevSpacing.xs) {
                        Button {
                            Task { await performTogglePin(entry) }
                        } label: {
                            Image(systemName: entry.pinned ? "pin.fill" : "pin")
                                .foregroundStyle(entry.pinned ? theme.accent.color : theme.textSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help(entry.pinned
                            ? String(localized: "Unpin fact", bundle: .module)
                            : String(localized: "Pin fact", bundle: .module))
                        .disabled(isWorking)

                        Button {
                            editingEntryID = entry.id
                            editingFactText = entry.fact
                        } label: {
                            Image(systemName: "pencil")
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Edit fact", bundle: .module))
                        .disabled(isWorking)

                        Button {
                            Task { await performDelete(entry.id) }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Delete fact", bundle: .module))
                        .disabled(isWorking)
                    }
                }
            }
        }
        .padding(BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
    }

    @MainActor
    private func performAddFact() async {
        let trimmed = newFactText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.addFact(trimmed, newFactCategory)
            newFactText = ""
            statusTone = .success
            statusMessage = String(localized: "Saved to encrypted agent memory.", bundle: .module)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performSaveEdit(_ entry: AgentMemorySettingsEntry) async {
        let trimmed = editingFactText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.updateFact(entry.id, trimmed, entry.category, entry.pinned)
            editingEntryID = nil
            editingFactText = ""
            statusTone = .success
            statusMessage = String(localized: "Updated agent memory fact.", bundle: .module)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performTogglePin(_ entry: AgentMemorySettingsEntry) async {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.updateFact(entry.id, entry.fact, entry.category, !entry.pinned)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performDelete(_ id: UUID) async {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.deleteFact(id)
            if editingEntryID == id {
                editingEntryID = nil
                editingFactText = ""
            }
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performSetPaused(_ paused: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.setPaused(paused)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performClearAll() async {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await controller.clearAll()
            editingEntryID = nil
            editingFactText = ""
            statusTone = .success
            statusMessage = String(localized: "Cleared all agent memory facts.", bundle: .module)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}
