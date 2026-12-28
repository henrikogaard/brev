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
import Observation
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

/// The facts Brev remembers, and the changes the user makes to them.
@MainActor
@Observable
final class AgentMemoryModel {
    private(set) var snapshot = AgentMemorySettingsSnapshot(isPaused: false, entries: [])
    private(set) var isWorking = false
    /// Why the last change could not be made.
    private(set) var problem: String?
    private let controller: AgentMemorySettingsController

    init(controller: AgentMemorySettingsController) {
        self.controller = controller
    }

    /// Pinned facts first, then the newest.
    var entries: [AgentMemorySettingsEntry] {
        snapshot.entries.sorted { left, right in
            left.pinned == right.pinned ? left.updatedAt > right.updatedAt : left.pinned
        }
    }

    func load() async { snapshot = await controller.load() }

    func dismissProblem() { problem = nil }

    func setPaused(_ isPaused: Bool) async {
        await change { try await $0.setPaused(isPaused) }
    }

    @discardableResult
    func add(_ fact: String, category: AgentMemorySettingsCategory) async -> Bool {
        await change { try await $0.addFact(fact, category) }
    }

    @discardableResult
    func update(
        _ entry: AgentMemorySettingsEntry,
        fact: String,
        category: AgentMemorySettingsCategory,
        pinned: Bool
    ) async -> Bool {
        await change { try await $0.updateFact(entry.id, fact, category, pinned) }
    }

    func delete(_ entry: AgentMemorySettingsEntry) async {
        await change { try await $0.deleteFact(entry.id) }
    }

    func forgetEverything() async {
        await change { try await $0.clearAll() }
    }

    @discardableResult
    private func change(
        _ work: (AgentMemorySettingsController) async throws -> AgentMemorySettingsSnapshot
    ) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await work(controller)
            problem = nil
            return true
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }
}

/// Whether Brev remembers, and the way to what it remembers.
struct AgentMemoryRows: View {
    static let title = String(localized: "Memory", bundle: .module)

    let model: AgentMemoryModel
    let open: () -> Void

    var body: some View {
        SettingsToggleRow(
            symbolName: "brain",
            title: Self.title,
            subtitle: String(
                localized: "Facts for your Today briefing, drafts and answers. Kept encrypted on this device.",
                bundle: .module
            ),
            isOn: Binding(
                get: { !model.snapshot.isPaused },
                set: { remembers in Task { await model.setPaused(!remembers) } }
            ),
            alwaysExplains: true
        )
        SettingsPageRow(
            symbolName: "list.bullet.rectangle.portrait",
            title: AgentMemoryPage.title,
            value: model.entries.isEmpty
                ? String(localized: "Nothing yet", bundle: .module)
                : String(localized: "\(model.entries.count) facts", bundle: .module),
            action: open
        )
    }
}

/// The facts themselves: add, change, pin and forget them.
struct AgentMemoryPage: View {
    static let title = String(localized: "What Brev remembers", bundle: .module)
    /// A short list is read faster than it is searched.
    static let searchThreshold = 8

    @Environment(\.brevTheme) private var theme

    let model: AgentMemoryModel
    #if os(macOS)
    let onClose: () -> Void
    #endif

    @State private var fact = ""
    @State private var category = AgentMemorySettingsCategory.identityAndStyle
    /// The fact being changed. A new one is written otherwise.
    @State private var edited: AgentMemorySettingsEntry?
    @State private var query = ""
    @State private var isConfirmingForget = false
    @FocusState private var isFactFocused: Bool

    private var factTitle: String {
        edited == nil ? String(localized: "Add a fact", bundle: .module) : String(localized: "Edit fact", bundle: .module)
    }

    private var factPrompt: String {
        String(localized: "For example: I like short replies", bundle: .module)
    }

    private var saveTitle: String {
        edited == nil ? String(localized: "Add", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    private var categoryTitle: String { String(localized: "Category", bundle: .module) }
    private var trimmedFact: String { fact.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !model.isWorking && !trimmedFact.isEmpty }

    private var entries: [AgentMemorySettingsEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return model.entries }
        return model.entries.filter {
            $0.fact.localizedStandardContains(needle) || $0.category.title.localizedStandardContains(needle)
        }
    }

    private var forgetTitle: String { String(localized: "forgetEverything.action", bundle: .module) }

    // MARK: - Actions

    private func save() {
        guard canSave else { return }
        Task {
            let isSaved = if let edited {
                await model.update(edited, fact: trimmedFact, category: category, pinned: edited.pinned)
            } else {
                await model.add(trimmedFact, category: category)
            }
            if isSaved { startOver() }
        }
    }

    private func startOver() {
        edited = nil
        fact = ""
    }

    private func edit(_ entry: AgentMemorySettingsEntry) {
        edited = entry
        fact = entry.fact
        category = entry.category
        isFactFocused = true
    }

    private func delete(_ entry: AgentMemorySettingsEntry) {
        if edited?.id == entry.id { startOver() }
        Task { await model.delete(entry) }
    }

    private func togglePin(_ entry: AgentMemorySettingsEntry) {
        Task {
            await model.update(entry, fact: entry.fact, category: entry.category, pinned: !entry.pinned)
        }
    }

    // MARK: - Body

    #if os(macOS)
    var body: some View {
        BrevDialog(
            Self.title,
            subtitle: String(localized: "Encrypted on this Mac. Never synced or backed up.", bundle: .module),
            systemImage: "brain"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let problem = model.problem {
                    BrevInlineStatus(
                        message: problem, tone: .danger, onDismiss: model.dismissProblem, lineLimit: nil
                    )
                }
                BrevFormField(factTitle) {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        BrevTextField(factTitle, text: $fact, prompt: factPrompt)
                            .focused($isFactFocused)
                            .onSubmit(save)
                        HStack(spacing: BrevSpacing.sm) {
                            categoryPicker
                                .labelsHidden()
                                .fixedSize()
                            Spacer(minLength: BrevSpacing.sm)
                            if edited != nil {
                                BrevButton(
                                    verbatim: String(localized: "Cancel", bundle: .module),
                                    style: .secondary, size: .compact, action: startOver
                                )
                            }
                            BrevButton(verbatim: saveTitle, style: .secondary, size: .compact, action: save)
                                .disabled(!canSave)
                        }
                    }
                }
                if model.entries.count > Self.searchThreshold {
                    BrevTextField(
                        String(localized: "Search", bundle: .module), text: $query,
                        prompt: String(localized: "Search", bundle: .module)
                    )
                }
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { BrevDivider() }
                        row(entry)
                    }
                    if entries.isEmpty { emptyNote }
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: nil,
                confirmTitle: String(localized: "Done", bundle: .module),
                onCancel: onClose,
                onConfirm: onClose
            ) {
                if !model.entries.isEmpty {
                    BrevButton(verbatim: forgetTitle, style: .destructive, size: .compact) { isConfirmingForget = true }
                        .settingsConfirmation(
                            String(localized: "Forget everything Brev remembers about you?", bundle: .module),
                            confirm: String(localized: "Forget Everything", bundle: .module),
                            isPresented: $isConfirmingForget
                        ) { Task { await model.forgetEverything() } }
                }
            }
        }
        .brevDialogSize(width: 460)
        .onExitCommand(perform: onClose)
    }
    #else
    var body: some View {
        Form {
            Group {
                if let problem = model.problem {
                    Section {
                        BrevInlineStatus(
                            message: problem, tone: .danger, onDismiss: model.dismissProblem, lineLimit: nil
                        )
                        .brevInlineStatusPlacement(.row)
                    }
                }
                Section {
                    TextField(
                        factTitle, text: $fact,
                        prompt: Text(verbatim: factPrompt).foregroundStyle(theme.placeholderText.color),
                        axis: .vertical
                    )
                    .focused($isFactFocused)
                    categoryPicker
                    Button(saveTitle, action: save)
                        .foregroundStyle((canSave ? theme.semanticAccent : theme.textSecondary).color)
                        .disabled(!canSave)
                    if edited != nil {
                        Button(String(localized: "Cancel", bundle: .module), action: startOver)
                            .foregroundStyle(theme.semanticAccent.color)
                    }
                } header: {
                    Text(verbatim: factTitle)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Section {
                    ForEach(entries) { entry in
                        row(entry)
                            .swipeActions(edge: .trailing) {
                                Button(String(localized: "Delete", bundle: .module), role: .destructive) { delete(entry) }
                            }
                    }
                    if entries.isEmpty { emptyNote }
                } footer: {
                    Text("Encrypted on this device. Never synced or backed up.", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if !model.entries.isEmpty {
                    Section {
                        Button(forgetTitle, role: .destructive) { isConfirmingForget = true }
                            .foregroundStyle(theme.danger.color)
                            .settingsConfirmation(
                                String(localized: "Forget everything Brev remembers about you?", bundle: .module),
                                confirm: String(localized: "Forget Everything", bundle: .module),
                                isPresented: $isConfirmingForget
                            ) { Task { await model.forgetEverything() } }
                    }
                }
            }
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
        }
        .settingsFormChrome()
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    private var categoryPicker: some View {
        Picker(categoryTitle, selection: $category) {
            ForEach(AgentMemorySettingsCategory.allCases) { category in
                Text(verbatim: category.title).tag(category)
            }
        }
        .pickerStyle(.menu)
    }

    private var emptyNote: some View {
        Text(
            model.entries.isEmpty
                ? String(localized: "Nothing yet. Add how you like to write, when you work or who matters.", bundle: .module)
                : String(localized: "No facts match your search.", bundle: .module)
        )
        .settingsListDetail()
        .foregroundStyle(theme.textSecondary.color)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ entry: AgentMemorySettingsEntry) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: entry.fact)
                    .brevFont(.body, desktopSize: 14)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: BrevSpacing.xs) {
                    if entry.pinned {
                        Image(systemName: "pin.fill")
                            .imageScale(.small)
                            .accessibilityLabel(String(localized: "Pinned", bundle: .module))
                    }
                    Text(verbatim: entry.category.title)
                }
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(
                    entry.pinned ? String(localized: "Unpin", bundle: .module) : String(localized: "Pin", bundle: .module),
                    systemImage: entry.pinned ? "pin.slash" : "pin"
                ) { togglePin(entry) }
                Button(String(localized: "Edit", bundle: .module), systemImage: "pencil") { edit(entry) }
                Button(String(localized: "Delete", bundle: .module), systemImage: "trash", role: .destructive) {
                    delete(entry)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .disabled(model.isWorking)
            .accessibilityLabel(String(localized: "Actions for \(entry.fact)", bundle: .module))
        }
    }
}
