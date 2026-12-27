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

/// Visibility, order, and saved conditions for the sidebar's Smart Views.
public struct SmartViewsSection: View {
    @Environment(\.brevTheme) private var theme
    @AppStorage(SmartMailboxSettings.storageKey) private var settingsData = Data()
    @State private var settings: SmartMailboxSettings
    @State private var editing: SmartMailbox?
    @State private var showsEditor = false
    private let mailboxes: [SettingsMailbox]
    private let settingsStore: SettingsPersistenceStore

    /// Creates the same management panel for the sidebar and the Settings window.
    public init(mailboxes: [SettingsMailbox] = [], settingsStore: SettingsPersistenceStore = .standard) {
        self.mailboxes = mailboxes
        self.settingsStore = settingsStore
        _settingsData = AppStorage(wrappedValue: Data(), SmartMailboxSettings.storageKey, store: settingsStore.defaults)
        // Decoded once at init and again only when the persisted payload
        // changes — body evaluation never re-runs the JSON decode.
        _settings = State(initialValue: SmartMailboxSettings.load(from: settingsStore.defaults))
    }

    public var body: some View {
        #if os(iOS)
        iOSBody
        #else
        macBody
        #endif
    }

    #if os(iOS)
    /// Rows reorder by dragging in edit mode, like `MailboxFavoritesEditor`,
    /// instead of per-row up and down buttons.
    private var iOSBody: some View {
        SectionScaffold(title: String(localized: "Smart Views", bundle: .module),
                        subtitle: String(
                            localized: "Choose what appears in the sidebar and arrange it in your preferred order.",
                            bundle: .module
                        )) {
            Section {
                Toggle(String(localized: "Show Smart Views in sidebar", bundle: .module), isOn: Binding(
                    get: { settings.showInSidebar }, set: { value in update { $0.showInSidebar = value } }
                ))
                .id(String(localized: "Show Smart Views in sidebar", bundle: .module))
                .tint(theme.accent.color)
            }
            .listRowBackground(theme.bgPrimary.color)
            Section {
                ForEach(settings.orderedEntries) { entry in
                    iOSRow(entry)
                }
                .onMove { source, destination in
                    update { $0.moveEntries(from: source, to: destination) }
                }
            } header: {
                Text("Display order", bundle: .module)
                    .id(String(localized: "Display order", bundle: .module))
                    .textCase(nil)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            } footer: {
                Text("Tap Edit, then drag the handles to reorder.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .listRowBackground(theme.bgPrimary.color)
            Section {
                Button {
                    editing = nil
                    showsEditor = true
                } label: {
                    Label(String(localized: "New Smart View", bundle: .module), systemImage: "plus")
                }
                .foregroundStyle(theme.accent.color)
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .toolbar { EditButton() }
        .sheet(isPresented: $showsEditor) {
            SavedSearchEditorView(editing: editing, mailboxes: mailboxes, settingsStore: settingsStore) {
                showsEditor = false
            }
        }
        .onChange(of: settingsData) { _, data in
            settings = (try? JSONDecoder().decode(SmartMailboxSettings.self, from: data)) ?? .defaults
        }
    }

    private func iOSRow(_ entry: SmartViewDisplayEntry) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Toggle(isOn: Binding(get: { entry.isEnabled }, set: { enabled in
                update { $0.setEntry(entry, isEnabled: enabled) }
            })) {
                Label(entry.title, systemImage: entry.symbolName)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .tint(theme.accent.color)
            .accessibilityLabel(String(localized: "Show \(entry.title)", bundle: .module))
            if let mailbox = entry.mailbox {
                Button {
                    editing = mailbox
                    showsEditor = true
                } label: {
                    Image(systemName: "info.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.accent.color)
                .accessibilityLabel(String(localized: "Edit \(entry.title)", bundle: .module))
            }
        }
    }
    #endif

    private var macBody: some View {
        SectionScaffold(title: String(localized: "Smart Views", bundle: .module),
                        subtitle: String(
                            localized: "Choose what appears in the sidebar and arrange it in your preferred order.",
                            bundle: .module
                        )) {
            SettingsGroupStack {
                SettingsGroup(
                    title: String(localized: "Sidebar", bundle: .module),
                    subtitle: "",
                    symbolName: "sidebar.left"
                ) {
                    SettingsToggleRow(
                        symbolName: "sidebar.left",
                        title: String(localized: "Show Smart Views in sidebar", bundle: .module),
                        subtitle: String(localized: "List them together with your mailboxes.", bundle: .module),
                        isOn: Binding(
                            get: { settings.showInSidebar }, set: { value in update { $0.showInSidebar = value } }
                        )
                    )
                }
                SettingsGroup(
                    title: String(localized: "Display order", bundle: .module),
                    subtitle: String(localized: "Drag a row, or use its arrows, to move it.", bundle: .module),
                    symbolName: "list.number"
                ) {
                    SettingsList(settings.orderedEntries) { entry in
                        row(entry)
                    }
                    SettingsButton(
                        String(localized: "New Smart View", bundle: .module),
                        systemImage: "plus"
                    ) {
                        editing = nil
                        showsEditor = true
                    }
                }
            }
        }
        .sheet(isPresented: $showsEditor) {
            SavedSearchEditorView(editing: editing, mailboxes: mailboxes, settingsStore: settingsStore) {
                showsEditor = false
            }
        }
        .onChange(of: settingsData) { _, data in
            // External writers (editor sheet, sidebar) share this AppStorage
            // key, so the cached value follows the persisted payload.
            settings = (try? JSONDecoder().decode(SmartMailboxSettings.self, from: data)) ?? .defaults
        }
    }

    private func update(_ change: (inout SmartMailboxSettings) -> Void) {
        var current = settings
        change(&current)
        if let data = try? JSONEncoder().encode(current) { settingsData = data }
    }

    private func row(_ entry: SmartViewDisplayEntry) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Toggle(isOn: Binding(get: { entry.isEnabled }, set: { enabled in
                update { $0.setEntry(entry, isEnabled: enabled) }
            })) {
                HStack(spacing: BrevSpacing.sm) {
                    SettingsSymbol(symbolName: entry.symbolName)
                    Text(entry.title)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.checkboxOnMac)
            .accessibilityLabel(String(localized: "Show \(entry.title)", bundle: .module))
            if let mailbox = entry.mailbox {
                SettingsButton(String(localized: "Edit", bundle: .module), style: .tertiary) {
                    editing = mailbox
                    showsEditor = true
                }
                .accessibilityLabel(String(localized: "Edit \(entry.title)", bundle: .module))
            }
            moveButton(entry, offset: -1, disabled: entry.id == settings.orderedEntries.first?.id)
            moveButton(entry, offset: 1, disabled: entry.id == settings.orderedEntries.last?.id)
        }
        .brevFont(.body)
        .foregroundStyle(theme.textPrimary.color)
        #if os(macOS)
            .settingsReorderableRow(id: entry.id) { moved in
                update { settings in
                    let ids = settings.orderedEntries.map(\.id)
                    guard let from = ids.firstIndex(of: moved), let to = ids.firstIndex(of: entry.id) else { return }
                    settings.moveEntries(from: IndexSet(integer: from), to: from < to ? to + 1 : to)
                }
            }
        #endif
    }

    @ViewBuilder
    private func moveButton(_ entry: SmartViewDisplayEntry, offset: Int, disabled: Bool) -> some View {
        #if os(macOS)
        SettingsIconButton(
            systemName: offset < 0 ? "chevron.up" : "chevron.down",
            label: offset < 0
                ? String(localized: "Move \(entry.title) up", bundle: .module)
                : String(localized: "Move \(entry.title) down", bundle: .module)
        ) { update { $0.moveEntry(id: entry.id, by: offset) } }
            .disabled(disabled)
        #else
        Button { update { $0.moveEntry(id: entry.id, by: offset) } } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
            #endif
        }
        .disabled(disabled)
        .accessibilityLabel(offset < 0
            ? String(localized: "Move \(entry.title) up", bundle: .module)
            : String(localized: "Move \(entry.title) down", bundle: .module))
        .help(offset < 0 ? String(localized: "Move up", bundle: .module) : String(localized: "Move down", bundle: .module))
        #endif
    }
}

private struct SmartViewToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        Toggle(configuration).toggleStyle(.checkbox)
        #else
        Toggle(configuration).toggleStyle(.switch)
        #endif
    }
}

private extension ToggleStyle where Self == SmartViewToggleStyle {
    static var checkboxOnMac: SmartViewToggleStyle { SmartViewToggleStyle() }
}
