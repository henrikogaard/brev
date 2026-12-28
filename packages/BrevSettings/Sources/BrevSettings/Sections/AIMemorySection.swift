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
    @State private var isWorking = false
    @State private var problem: String?

    /// - Parameter memory: Shown from the start instead of loading it, for pictures.
    init(controller: AgentMemorySettingsController, memory: AgentMemorySettingsSnapshot? = nil) {
        self.controller = controller
        _memory = State(initialValue: memory)
    }

    private var useNote: String {
        String(localized: "Brev uses what it remembers in Today, drafts and the assistant's answers.", bundle: .module)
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
                SettingsFootnote(String(
                    localized: "Stored encrypted on this device only, never in iCloud or in backups.", bundle: .module
                ), endsPage: true)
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
    private var isSearchable: Bool { (memory?.entries.count ?? 0) > 8 }

    @ViewBuilder
    private var facts: some View {
        #if os(iOS)
        SettingsGroup(title: Self.factsTitle) {
            rows
            addButton
            if memory?.entries.isEmpty == false { deleteAllButton }
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsGroup(title: Self.factsTitle) { rows }
            HStack(spacing: BrevSpacing.sm) {
                addButton
                Spacer(minLength: 0)
                if memory?.entries.isEmpty == false { deleteAllButton }
            }
        }
        #endif
    }

    private static let factsTitle = String(localized: "What Brev remembers", bundle: .module)

    @ViewBuilder
    private var rows: some View {
        if let problem {
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: problem, tone: .warning)
        }
        if isSearchable {
            #if os(macOS)
            BrevSearchField(text: $query, prompt: String(localized: "Search", bundle: .module))
            #else
            TextField(String(localized: "Search", bundle: .module), text: $query)
                .brevFont(.body)
            #endif
        }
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

    @ViewBuilder
    private func row(for entry: AgentMemorySettingsEntry) -> some View {
        let label = SettingsRowLabel(title: entry.fact, subtitle: entry.category.title)
        let pinTitle = entry.pinned
            ? String(localized: "Unpin fact", bundle: .module)
            : String(localized: "Pin fact", bundle: .module)
        #if os(iOS)
        Button { edited = EditedFact(entry) } label: {
            HStack(spacing: BrevSpacing.sm) {
                label
                Spacer(minLength: 0)
                if entry.pinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(theme.accent.color)
                        .accessibilityLabel(String(localized: "Pinned", bundle: .module))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(String(localized: "Delete", bundle: .module), role: .destructive) { delete(entry) }
        }
        .swipeActions(edge: .leading) {
            Button(pinTitle) { togglePin(entry) }.tint(theme.accent.color)
        }
        .accessibilityAction(named: pinTitle) { togglePin(entry) }
        #else
        HStack(spacing: BrevSpacing.xs) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            SettingsIconButton(systemName: entry.pinned ? "pin.fill" : "pin", label: pinTitle) { togglePin(entry) }
            SettingsIconButton(systemName: "pencil", label: String(localized: "Edit fact", bundle: .module)) {
                edited = EditedFact(entry)
            }
            SettingsDeleteButton(label: String(localized: "Delete fact", bundle: .module)) { delete(entry) }
        }
        .disabled(isWorking)
        #endif
    }

    private var addButton: some View {
        SettingsButton(
            String(localized: "Add something to remember", bundle: .module), systemImage: SettingsButton.addSymbol
        ) {
            edited = EditedFact()
        }
        .disabled(memory == nil || isWorking)
    }

    private var deleteAllButton: some View {
        SettingsButton(
            String(localized: "Delete everything…", bundle: .module),
            style: settingsDeleteAllStyle,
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

/// On the Mac the button sits beside a filled one, so it stays quiet until it asks.
private let settingsDeleteAllStyle: BrevButtonStyle = {
    #if os(iOS)
    .destructive
    #else
    .tertiary
    #endif
}()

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
            ? String(localized: "Add something to remember", bundle: .module)
            : String(localized: "Edit fact", bundle: .module)
    }

    private var example: String {
        String(localized: "For example: short replies in Norwegian to local customers", bundle: .module)
    }

    private var canSave: Bool {
        !isSaving && !fact.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var categories: some View {
        ForEach(AgentMemorySettingsCategory.allCases) { Text(verbatim: $0.title).tag($0) }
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

    #if os(macOS)
    var body: some View {
        BrevDialog(title, systemImage: "brain", scrolls: false) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let problem { BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil) }
                BrevFormField(Self.factTitle, note: example) {
                    BrevTextField(Self.factTitle, text: $fact.text, prompt: "")
                }
                BrevFormField(Self.categoryTitle) {
                    Picker(Self.categoryTitle, selection: $fact.category) { categories }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                }
            }
            .padding(BrevSpacing.lg)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                canConfirm: canSave,
                onCancel: close,
                onConfirm: submit
            )
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
    #else
    var body: some View {
        if isPushed {
            form
        } else {
            NavigationStack { form }
        }
    }

    private var form: some View {
        Form {
            if let problem {
                SettingsGroup {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: problem, tone: .warning)
                }
            }
            SettingsGroup(subtitle: example) {
                TextField(Self.factTitle, text: $fact.text, axis: .vertical)
                SettingsPickerRow(title: Self.categoryTitle, selection: $fact.category) { categories }
            }
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: close)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Save", bundle: .module), action: submit).disabled(!canSave)
            }
        }
    }
    #endif
}
