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
import SwiftUI

/// What Brev remembers for someone, and whether it may use it.
struct AIMemorySection: View {
    @Environment(\.brevTheme) private var theme
    let controller: AgentMemorySettingsController
    @State private var memory: AgentMemorySettingsSnapshot?
    @State private var edited: EditedFact?
    @State private var query = ""
    #if os(iOS)
    @FocusState private var isSearching: Bool
    #endif
    @State private var isWorking = false
    @State private var problem: String?

    /// - Parameter memory: Shown from the start instead of loading it, for pictures.
    init(controller: AgentMemorySettingsController, memory: AgentMemorySettingsSnapshot? = nil) {
        self.controller = controller
        _memory = State(initialValue: memory)
    }

    private var useNote: String {
        String(
            localized: "Brev can use saved facts in Today and share them with your assistant for answers and writing help. Turning memory off keeps the facts saved.",
            bundle: .module
        )
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.aiMemory.title) {
            SettingsGroupStack {
                SettingsGroup(subtitle: settingsPhoneNote(useNote)) {
                    SettingsToggleRow(
                        title: String(localized: "Use memory", bundle: .module),
                        subtitle: useNote,
                        isOn: isInUse,
                        isEnabled: memory != nil && !isWorking
                    )
                }
                facts
            }
        }
        .settingsForm(item: $edited) { fact, isPushed in
            AIMemoryFactForm(fact: fact, isPushed: isPushed) { edited = nil } save: { fact in
                try await store(fact)
            }
        }
        .task { memory = await controller.load() }
    }

    private var isInUse: Binding<Bool> {
        Binding(
            get: { memory?.isPaused == false },
            set: { isOn in change { try await controller.setPaused(!isOn) } }
        )
    }

    // MARK: - Facts

    private var entries: [AgentMemorySettingsEntry] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return (memory?.entries ?? []).filter { entry in
            words.allSatisfy { "\(entry.fact) \(entry.category.title)".localizedStandardContains($0) }
        }
    }

    /// A few facts are quicker to read than to search.
    private var isSearchable: Bool { (memory?.entries.count ?? 0) > 8 || !query.isEmpty }

    private var facts: some View {
        SettingsListGroup(
            title: String(localized: "What Brev remembers", bundle: .module),
            subtitle: String(
                localized: "Stored encrypted on this device only, never in iCloud or in backups.", bundle: .module
            )
        ) {
            rows
        } actions: {
            SettingsButton(
                String(localized: "Add Memory…", bundle: .module), systemImage: SettingsButton.addSymbol
            ) { edited = EditedFact() }
                .disabled(memory == nil || isWorking)
            if memory?.entries.isEmpty == false {
                SettingsButtonSpacer()
                deleteAllButton
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let problem {
            BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                .settingsStatusPlacement()
        }
        if isSearchable { search }
        if memory == nil {
            SettingsProgressRow(String(localized: "Loading…", bundle: .module))
        } else if entries.isEmpty {
            SettingsEmptyRow(query.isEmpty
                ? String(localized: "Nothing yet. Add your writing tone, working hours or important people.", bundle: .module)
                : String(localized: "No matches", bundle: .module))
        } else {
            ForEach(entries) { row(for: $0) }
        }
    }

    private var search: some View {
        let title = String(localized: "Search", bundle: .module)
        #if os(macOS)
        return BrevSearchField(text: $query, prompt: title)
        #else
        return BrevSearchField(text: $query, prompt: title, surface: .row, isFocused: $isSearching)
        #endif
    }

    private func row(for entry: AgentMemorySettingsEntry) -> some View {
        SettingsItemRow(
            title: entry.fact,
            detail: entry.category.title,
            onEdit: { edited = EditedFact(entry) },
            onDelete: { delete(entry) },
            leading: { EmptyView() },
            trailing: {
                if entry.pinned {
                    Image(systemName: "pin.fill")
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel(String(localized: "Pinned", bundle: .module))
                }
            },
            menuItems: {
                Button(
                    entry.pinned
                        ? String(localized: "Unpin", bundle: .module)
                        : String(localized: "Pin", bundle: .module),
                    systemImage: entry.pinned ? "pin.slash" : "pin"
                ) { togglePin(entry) }
            }
        )
        .disabled(isWorking)
    }

    private var deleteAllButton: some View {
        SettingsButton(
            String(localized: "Delete Everything", bundle: .module),
            style: settingsDestructiveStyle,
            confirmationTitle: String(localized: "Delete everything Brev remembers?", bundle: .module)
        ) {
            change { try await controller.clearAll() }
        }
        .disabled(isWorking)
    }

    // MARK: - Changes

    private func togglePin(_ entry: AgentMemorySettingsEntry) {
        change { try await controller.updateFact(entry.id, entry.fact, entry.category, !entry.pinned) }
    }

    private func delete(_ entry: AgentMemorySettingsEntry) {
        change { try await controller.deleteFact(entry.id) }
    }

    private func change(_ action: @escaping () async throws -> AgentMemorySettingsSnapshot) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            do {
                memory = try await action()
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }

    /// Saves what the form holds. The form shows what went wrong.
    private func store(_ fact: EditedFact) async throws {
        let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = fact.entry {
            memory = try await controller.updateFact(entry.id, text, fact.category, entry.pinned)
        } else {
            memory = try await controller.addFact(text, fact.category)
        }
    }
}

/// A fact someone writes or changes.
struct EditedFact: Hashable, Identifiable {
    let id: UUID
    /// The fact as it is stored. Nil for a new one.
    let entry: AgentMemorySettingsEntry?
    var text: String
    var category: AgentMemorySettingsCategory

    init(_ entry: AgentMemorySettingsEntry? = nil) {
        id = entry?.id ?? UUID()
        self.entry = entry
        text = entry?.fact ?? ""
        category = entry?.category ?? .identityAndStyle
    }

    static func == (first: EditedFact, second: EditedFact) -> Bool { first.id == second.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One fact to remember and what it is about.
struct AIMemoryFactForm: View {
    private let isPushed: Bool
    private let close: () -> Void
    private let save: (EditedFact) async throws -> Void
    @State private var fact: EditedFact
    @State private var isSaving = false
    @State private var problem: String?

    init(
        fact: EditedFact, isPushed: Bool, close: @escaping () -> Void,
        save: @escaping (EditedFact) async throws -> Void
    ) {
        self.isPushed = isPushed
        self.close = close
        self.save = save
        _fact = State(initialValue: fact)
    }

    private static let factTitle = String(localized: "Remember this", bundle: .module)
    private static let categoryTitle = String(localized: "Category", bundle: .module)

    private var title: String {
        fact.entry == nil
            ? String(localized: "New Memory", bundle: .module)
            : String(localized: "Edit Memory", bundle: .module)
    }

    private var example: String {
        String(localized: "For example: short replies in Norwegian to local customers", bundle: .module)
    }

    private var canSave: Bool {
        !isSaving && !fact.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var categoryPicker: some View {
        Picker(Self.categoryTitle, selection: $fact.category) {
            ForEach(AgentMemorySettingsCategory.allCases) { Text(verbatim: $0.title).tag($0) }
        }
        .brevMenuPicker()
    }

    private func submit() {
        isSaving = true
        Task {
            do {
                try await save(fact)
                close()
            } catch {
                problem = error.localizedDescription
            }
            isSaving = false
        }
    }

    var body: some View {
        SettingsEditorFrame(
            title: title, width: 440, canSave: canSave, isSaving: isSaving, problem: problem,
            isPushed: isPushed, onCancel: close, onSave: submit
        ) {
            SettingsEditorField(Self.factTitle, note: example) {
                SettingsEditorTextArea(label: Self.factTitle, text: $fact.text, minHeight: 64)
            }
            #if os(macOS)
            SettingsEditorField(Self.categoryTitle) { categoryPicker.labelsHidden().fixedSize() }
            #else
            Section { categoryPicker }
            #endif
        }
    }
}
