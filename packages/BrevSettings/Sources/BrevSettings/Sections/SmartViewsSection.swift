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
    @BrevPreference(SmartMailboxSettings.storageKey) private var settingsData = Data()
    @State private var settings: SmartMailboxSettings
    @State private var editing: Editing?
    private let mailboxes: [SettingsMailbox]
    private let settingsStore: SettingsPersistenceStore

    /// The Smart View that is open for editing, or a new one.
    private struct Editing: Identifiable, Hashable {
        var mailbox: SmartMailbox?
        var id: String { mailbox?.id ?? "new" }

        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// Creates the page.
    public init(mailboxes: [SettingsMailbox] = [], settingsStore: SettingsPersistenceStore = .standard) {
        self.mailboxes = mailboxes
        self.settingsStore = settingsStore
        _settingsData = BrevPreference(wrappedValue: Data(), SmartMailboxSettings.storageKey, store: settingsStore.defaults)
        // Decoded once at init and again only when the persisted payload
        // changes — body evaluation never re-runs the JSON decode.
        _settings = State(initialValue: SmartMailboxSettings.load(from: settingsStore.defaults))
    }

    static let inSidebarTitle = String(localized: "Show Smart Views in sidebar", bundle: .module)
    static let viewsTitle = String(localized: "Shown in the sidebar", bundle: .module)
    static let newTitle = String(localized: "newSmartView.action", defaultValue: "New Smart View…", bundle: .module)

    public var body: some View {
        SectionScaffold(
            title: SettingsSubpage.smartViews.title,
            subtitle: String(
                localized: "A Smart View gathers mail that fits a description, such as unread or flagged.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                SettingsGroup {
                    SettingsToggleRow(
                        title: Self.inSidebarTitle,
                        isOn: Binding(
                            get: { settings.showInSidebar }, set: { value in update { $0.showInSidebar = value } }
                        )
                    )
                }
                SettingsListGroup(title: Self.viewsTitle) {
                    SettingsList(settings.orderedEntries, onMove: { source, destination in
                        update { $0.moveEntries(from: source, to: destination) }
                    }) { entry in
                        row(entry)
                    }
                } actions: {
                    SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) { editing = Editing() }
                }
            }
        }
        .settingsForm(item: $editing) { editing, isPushed in
            SavedSearchEditorView(
                editing: editing.mailbox, mailboxes: mailboxes, settingsStore: settingsStore, isPushed: isPushed
            ) { self.editing = nil }
        }
        .onChange(of: settingsData) { _, data in
            // External writers (editor sheet, sidebar) share this setting
            // key, so the cached value follows the persisted payload.
            settings = (try? JSONDecoder().decode(SmartMailboxSettings.self, from: data)) ?? .defaults
        }
    }

    private func row(_ entry: SmartViewDisplayEntry) -> some View {
        SettingsItemRow(
            title: entry.title,
            onEdit: entry.mailbox.map { mailbox in { editing = Editing(mailbox: mailbox) } },
            deleteQuestion: String(localized: "Delete the Smart View “\(entry.title)”? No mail is deleted.", bundle: .module),
            onDelete: entry.mailbox.map { mailbox in { update { $0.remove(id: mailbox.id) } } },
            leading: { SettingsSymbol(symbolName: entry.symbolName) },
            trailing: {
                SettingsSwitch(
                    label: String(localized: "Show \(entry.title)", bundle: .module),
                    isOn: Binding(get: { entry.isEnabled }, set: { enabled in
                        update { $0.setEntry(entry, isEnabled: enabled) }
                    })
                )
            },
            menuItems: { EmptyView() }
        )
    }

    private func update(_ change: (inout SmartMailboxSettings) -> Void) {
        var current = settings
        change(&current)
        if let data = try? JSONEncoder().encode(current) { settingsData = data }
    }
}
