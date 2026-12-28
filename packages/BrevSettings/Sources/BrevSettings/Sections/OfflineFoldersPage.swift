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
import BrevDesign
import BrevThemes
import SwiftUI

/// The folders of one mailbox: how long mail stays on this device when a
/// folder differs from the others, and whether the sidebar shows it. A table on
/// macOS; on iPhone and iPad a list where every folder has its own page.
struct OfflineFoldersPage: View {
    @Environment(\.brevTheme) private var theme
    @State private var filter = ""
    private let aliases: FolderAliasPreferences

    let model: OfflineMailModel
    let mailboxName: String
    #if os(macOS)
    let onClose: () -> Void

    init(model: OfflineMailModel, mailboxName: String, onClose: @escaping () -> Void) {
        self.model = model
        self.mailboxName = mailboxName
        self.onClose = onClose
        aliases = FolderAliasPreferencesStorage.load(from: model.settingsStore.defaults)
    }
    #else
    init(model: OfflineMailModel, mailboxName: String) {
        self.model = model
        self.mailboxName = mailboxName
        aliases = FolderAliasPreferencesStorage.load(from: model.settingsStore.defaults)
    }
    #endif

    private static let filterTitle = String(localized: "Filter folders", bundle: .module)
    private static let keepTitle = String(localized: "On this device", bundle: .module)
    private static let sidebarTitle = String(localized: "In sidebar", bundle: .module)
    /// A short list is read faster than it is filtered.
    private static let filterThreshold = 8

    private var rows: [FolderSyncRow] {
        let rows = FolderSyncRows.make(model.scope.folders)
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? rows : rows.filter {
            name(of: $0.folder).localizedStandardContains(query) || $0.folder.name.localizedStandardContains(query)
        }
    }

    private func name(of folder: Folder) -> String {
        folder.sidebarName(in: model.scope.sourceID, aliases: aliases)
    }

    /// Says what the folder gets, so "same as the others" does not hide it.
    private var followsTitle: String {
        String(localized: "Like the others (\(model.retention.displayName))", bundle: .module)
    }

    @ViewBuilder
    private var choices: some View {
        Text(verbatim: followsTitle).tag(OfflineRetentionPolicy?.none)
        Divider()
        ForEach(OfflineRetentionPolicy.allCases) { Text(verbatim: $0.displayName).tag(Optional($0)) }
    }

    private func keep(_ folder: Folder) -> Binding<OfflineRetentionPolicy?> {
        Binding(get: { model.retention(of: folder) }, set: { model.setRetention($0, of: folder) })
    }

    private func inSidebar(_ folder: Folder) -> Binding<Bool> {
        Binding(get: { model.isInSidebar(folder) }, set: { model.setInSidebar($0, folder) })
    }

    private var emptyText: String {
        if model.list.isLoading { return String(localized: "Loading folders…", bundle: .module) }
        return filter.isEmpty
            ? String(localized: "No folders", bundle: .module)
            : String(localized: "No matching folders", bundle: .module)
    }

    @ViewBuilder
    private var problem: some View {
        if let message = model.list.problem {
            BrevInlineStatus(
                message: message,
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { Task { await model.list.load() } },
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    #if os(macOS)
    private static let keepWidth: CGFloat = 210
    private static let sidebarWidth: CGFloat = 72

    var body: some View {
        BrevDialog(
            String(localized: "Folders in \(mailboxName)", bundle: .module),
            systemImage: "folder",
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                problem
                if model.scope.folders.count > Self.filterThreshold {
                    BrevTextField(Self.filterTitle, text: $filter, prompt: Self.filterTitle)
                }
                if rows.isEmpty {
                    SettingsEmptyNote(emptyText)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        ForEach(rows) { row in
                            BrevDivider()
                            tableRow(row)
                        }
                    }
                }
            }
        }
        .brevDialogSize(width: 620)
    }

    private var header: some View {
        HStack(spacing: BrevSpacing.md) {
            Text("Folder", bundle: .module).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: Self.keepTitle).frame(width: Self.keepWidth, alignment: .leading)
            Text(verbatim: Self.sidebarTitle).frame(width: Self.sidebarWidth, alignment: .center)
        }
        .brevFont(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(theme.textSecondary.color)
        .padding(.bottom, BrevSpacing.sm)
        // Every control says what it is for.
        .accessibilityHidden(true)
    }

    private func tableRow(_ row: FolderSyncRow) -> some View {
        let name = name(of: row.folder)
        return HStack(spacing: BrevSpacing.md) {
            identity(row)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker(String(localized: "Mail from \(name) on this device", bundle: .module), selection: keep(row.folder)) {
                choices
            }
            .labelsHidden()
            .frame(width: Self.keepWidth, alignment: .leading)
            Toggle(String(localized: "Show \(name) in sidebar", bundle: .module), isOn: inSidebar(row.folder))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(model.scope.sourceID == nil)
                .frame(width: Self.sidebarWidth, alignment: .center)
        }
        .padding(.vertical, BrevSpacing.xs)
    }
    #else
    var body: some View {
        Form {
            Group {
                Section {
                    problem
                    if rows.isEmpty { SettingsEmptyNote(emptyText) }
                    ForEach(rows) { row in
                        NavigationLink { page(for: row.folder) } label: { summary(row) }
                    }
                } footer: {
                    Text("Choose a folder to keep more or less of it, or to leave it out of the sidebar.", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .searchable(text: $filter, prompt: Text(verbatim: Self.filterTitle))
        .navigationTitle(OfflineMailSection.foldersTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func summary(_ row: FolderSyncRow) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            identity(row)
            Spacer(minLength: BrevSpacing.sm)
            if let state = state(of: row.folder) {
                Text(verbatim: state)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// What is different about the folder; nothing for one like the others.
    private func state(of folder: Folder) -> String? {
        guard model.isInSidebar(folder) else { return String(localized: "Hidden", bundle: .module) }
        return model.retention(of: folder)?.displayName
    }

    private func page(for folder: Folder) -> some View {
        Form {
            Section {
                Picker(selection: keep(folder)) {
                    choices
                } label: {
                    Text(verbatim: Self.keepTitle).foregroundStyle(theme.textPrimary.color)
                }
                .tint(theme.textSecondary.color)
                Toggle(isOn: inSidebar(folder)) {
                    Text("Show in sidebar", bundle: .module).foregroundStyle(theme.textPrimary.color)
                }
                .tint(theme.accent.color)
                .disabled(model.scope.sourceID == nil)
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(name(of: folder))
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    private func identity(_ row: FolderSyncRow) -> some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: row.folder.role.settingsSymbolName, color: symbolColor(for: row.folder))
            Text(verbatim: name(of: row.folder))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .help(name(of: row.folder))
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 14)
    }

    /// The folder's colour in the sidebar; plain folders stay neutral.
    private func symbolColor(for folder: Folder) -> BrevColor {
        MailIdentityColorPolicy.category(for: folder.role).map { theme.categoryColor($0) } ?? theme.textSecondary
    }
}

private extension FolderRole {
    var settingsSymbolName: String {
        switch self {
        case .inbox: "tray"
        case .sent: "paperplane"
        case .drafts: "doc.text"
        case .trash: "trash"
        case .spam: "exclamationmark.octagon"
        case .archive: "archivebox"
        case .snoozed: "clock"
        case .scheduled: "calendar.badge.clock"
        case .starred: "flag"
        case .allMail: "tray.full"
        case .custom: "folder"
        }
    }
}

/// A folder and how deep it lies in the tree.
struct FolderSyncRow: Identifiable {
    let folder: Folder
    let depth: Int
    var id: Folder.ID { folder.id }
}

/// Puts folders in the order of the sidebar's tree, each under its parent.
enum FolderSyncRows {
    static func make(_ folders: [Folder]) -> [FolderSyncRow] {
        let ids = Set(folders.map(\.id))
        let children = Dictionary(grouping: folders, by: { $0.parentID ?? "" })
        let roots = folders.filter { $0.parentID == nil || !ids.contains($0.parentID!) }
        var seen = Set<Folder.ID>()
        var result: [FolderSyncRow] = []
        for root in roots + folders {
            var pending: [(Folder, Int)] = [(root, 0)]
            while let (folder, depth) = pending.popLast() {
                guard seen.insert(folder.id).inserted else { continue }
                result.append(FolderSyncRow(folder: folder, depth: depth))
                for child in (children[folder.id] ?? []).reversed() {
                    pending.append((child, depth + 1))
                }
            }
        }
        return result
    }
}
