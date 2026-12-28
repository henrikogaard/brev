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
import Observation
import SwiftUI

/// What the Folders page shows and changes for one mailbox.
@MainActor
@Observable
final class MailFoldersModel {
    let list = SettingsFolderList()
    private(set) var sync: AccountMailboxSyncSettings
    private(set) var visibility: FolderVisibilityPreferences
    private(set) var findsRelatedMail = false

    private let settingsStore: SettingsPersistenceStore
    private let relatedConsentStore: RelatedConversationConsentStore

    /// Creates a model.
    /// - Parameter relatedConsentStore: Which accounts may look for the rest of a conversation (ADR-0074).
    init(
        settingsStore: SettingsPersistenceStore,
        relatedConsentStore: RelatedConversationConsentStore = .shared
    ) {
        self.settingsStore = settingsStore
        self.relatedConsentStore = relatedConsentStore
        sync = settingsStore.accountMailboxSyncSettings()
        visibility = settingsStore.folderVisibilityPreferences()
    }

    private var sourceID: MailSourceID? { list.scope.sourceID }

    /// Shows another mailbox.
    func open(_ scope: SettingsMailboxScope) async {
        reload(for: scope.sourceID)
        await list.open(scope)
        reload(for: sourceID)
    }

    /// Reads the stored choices again, after another page or device changed them.
    func reload() { reload(for: sourceID) }

    private func reload(for sourceID: MailSourceID?) {
        sync = settingsStore.accountMailboxSyncSettings()
        visibility = settingsStore.folderVisibilityPreferences()
        findsRelatedMail = sourceID.map { relatedConsentStore.isAutoLoadEnabled(accountID: $0.accountID) } ?? false
    }

    /// The choice every folder without its own follows.
    var sharedRetention: OfflineRetentionPolicy { sync.policy(forAccountID: sourceID?.accountID) }

    /// The folder's own choice, or nothing when it follows the others.
    func retention(of folder: Folder) -> OfflineRetentionPolicy? {
        sync.override(for: folder.id, sourceID: sourceID)?.retentionPolicy
    }

    func setRetention(_ policy: OfflineRetentionPolicy?, of folder: Folder) {
        sync = settingsStore.accountMailboxSyncSettings()
        sync.setRetentionPolicy(policy, forFolderID: folder.id, sourceID: sourceID)
        settingsStore.save(sync)
        NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
    }

    func isInSidebar(_ folder: Folder) -> Bool {
        guard let sourceID else { return true }
        return !FolderVisibilityPreferencesPolicy.isHidden(folder.id, sourceID: sourceID, preferences: visibility)
    }

    func setInSidebar(_ isShown: Bool, _ folder: Folder) {
        guard let sourceID else { return }
        visibility = FolderVisibilityPreferencesPolicy.settingHidden(
            !isShown,
            folderID: folder.id,
            sourceID: sourceID,
            in: settingsStore.folderVisibilityPreferences()
        )
        settingsStore.save(visibility)
    }

    func setFindsRelatedMail(_ isOn: Bool) {
        guard let accountID = sourceID?.accountID else { return }
        findsRelatedMail = isOn
        relatedConsentStore.setAutoLoadEnabled(isOn, accountID: accountID)
    }
}

/// The folders of one mailbox: how long mail stays on this device when a
/// folder differs from the others, and whether the sidebar shows it. A table on
/// macOS; on iPhone and iPad a list where every folder has its own page.
struct FoldersSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var model: MailFoldersModel
    @State private var selection: MailSourceID?
    @State private var filter = ""

    private let mailboxes: [SettingsMailbox]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let aliases: FolderAliasPreferences

    /// Creates the page.
    /// - Parameters:
    ///   - mailboxes: The mailboxes to choose between.
    ///   - initialSourceID: The one that is shown first.
    init(
        mailboxes: [SettingsMailbox],
        initialSourceID: MailSourceID? = nil,
        backendProvider: @MainActor @escaping (BrevAccount.ID) -> (any MailBackend)?,
        settingsStore: SettingsPersistenceStore,
        relatedConsentStore: RelatedConversationConsentStore = .shared
    ) {
        self.mailboxes = mailboxes
        self.backendProvider = backendProvider
        aliases = FolderAliasPreferencesStorage.load(from: settingsStore.defaults)
        let hasInitial = mailboxes.contains { $0.id == initialSourceID }
        _selection = State(initialValue: hasInitial ? initialSourceID : mailboxes.first?.id)
        _model = State(initialValue: MailFoldersModel(
            settingsStore: settingsStore, relatedConsentStore: relatedConsentStore
        ))
    }

    static let relatedTitle = String(localized: "Find related mail automatically", bundle: .module)
    private static let relatedNote = String(
        localized: "Asks the server for the rest of a conversation when you open it, also in folders that aren't on this device.",
        bundle: .module
    )
    private static let filterTitle = String(localized: "Filter folders", bundle: .module)
    private static let keepTitle = String(localized: "On this device", bundle: .module)
    private static let sidebarTitle = String(localized: "In sidebar", bundle: .module)
    /// A short list is read faster than it is filtered.
    private static let filterThreshold = 8

    private var mailbox: SettingsMailbox? { mailboxes.first { $0.id == selection } ?? mailboxes.first }

    private var scope: SettingsMailboxScope {
        SettingsMailboxScope(
            account: mailbox?.account,
            backend: mailbox.flatMap { backendProvider($0.account.id) },
            sourceID: mailbox?.id,
            folders: mailbox?.folders ?? []
        )
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.folders(nil).title,
            subtitle: String(
                localized: "How much of a folder stays on this device, and whether the sidebar shows it.", bundle: .module
            )
        ) {
            SettingsGroupStack {
                mailboxGroup
                foldersGroup
                if mailbox != nil { relatedGroup }
            }
        }
        #if os(iOS)
        .searchable(text: $filter, prompt: Text(verbatim: Self.filterTitle))
        #endif
        .task(id: scope.id) { await model.open(scope) }
        .onChange(of: scope.folders) { _, folders in model.list.update(folders: folders) }
        // How long mail stays can also change on the Storage page.
        .onReceive(NotificationCenter.default.publisher(for: .brevMailboxSyncSettingsDidChange)) { _ in
            model.reload()
        }
    }

    // MARK: - Mailbox

    @ViewBuilder
    private var mailboxGroup: some View {
        if mailboxes.count > 1 {
            SettingsGroup {
                SettingsPickerRow(
                    title: String(localized: "Mailbox", bundle: .module), selection: $selection, mailbox: mailbox
                ) {
                    ForEach(mailboxes) {
                        Text(verbatim: SettingsMailbox.pickerTitle($0, among: mailboxes)).tag(Optional($0.id))
                    }
                }
            }
        }
    }

    // MARK: - Folders

    private var rows: [FolderSyncRow] {
        let rows = FolderSyncRows.make(model.list.folders)
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? rows : rows.filter {
            name(of: $0.folder).localizedStandardContains(query) || $0.folder.name.localizedStandardContains(query)
        }
    }

    private func name(of folder: Folder) -> String {
        folder.sidebarName(in: model.list.scope.sourceID, aliases: aliases)
    }

    @ViewBuilder
    private var choices: some View {
        // Says what the folder gets, so "like the others" does not hide it.
        Text("Default (\(model.sharedRetention.displayName))", bundle: .module).tag(OfflineRetentionPolicy?.none)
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
        if mailbox == nil {
            return String(localized: "The folders appear here when the account is connected.", bundle: .module)
        }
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

    private var foldersGroup: some View {
        let rows = rows
        return SettingsGroup {
            problem
            if model.list.folders.count > Self.filterThreshold || !filter.isEmpty {
                BrevSearchField(text: $filter, prompt: Self.filterTitle)
            }
            if rows.isEmpty {
                SettingsEmptyRow(emptyText)
            } else {
                // A mailbox can have hundreds of folders, each with a menu.
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(rows) { row in
                        BrevDivider().padding(.horizontal, -SettingsLayout.rowInset)
                        tableRow(row)
                    }
                }
            }
        }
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
            .brevMenuPicker()
            .labelsHidden()
            .frame(width: Self.keepWidth, alignment: .leading)
            Toggle(String(localized: "Show \(name) in sidebar", bundle: .module), isOn: inSidebar(row.folder))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .frame(width: Self.sidebarWidth, alignment: .center)
        }
        .padding(.vertical, BrevSpacing.xs)
    }
    #else
    private var foldersGroup: some View {
        let rows = rows
        return SettingsGroup {
            problem
            if rows.isEmpty { SettingsEmptyRow(emptyText) }
            ForEach(rows) { row in
                NavigationLink { page(for: row.folder) } label: { summary(row) }
            }
        }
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
                .brevMenuPicker()
                Toggle(isOn: inSidebar(folder)) {
                    Text("Show in sidebar", bundle: .module).foregroundStyle(theme.textPrimary.color)
                }
                .brevSwitchStyle()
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
                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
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

    // MARK: - Conversations

    private var relatedGroup: some View {
        SettingsGroup(
            title: String(localized: "Conversations", bundle: .module), subtitle: settingsPhoneNote(Self.relatedNote)
        ) {
            SettingsToggleRow(
                title: Self.relatedTitle,
                subtitle: Self.relatedNote,
                isOn: Binding(get: { model.findsRelatedMail }, set: { model.setFindsRelatedMail($0) })
            )
        }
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
