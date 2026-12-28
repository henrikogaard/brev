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

/// Which folders of a mailbox the sidebar shows and how long each keeps mail on this device.
struct PerFolderSyncSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var symbolWidth = SettingsLayout.symbolWidth
    @State private var settings: AccountMailboxSyncSettings
    @State private var visibilityPreferences: FolderVisibilityPreferences
    @State private var relatedAutoLoadEnabled = false
    @State private var attachmentIndexingEnabled = false
    @State private var filter = ""
    private let aliases: FolderAliasPreferences

    private let mailboxes: [SettingsMailbox]
    @Binding private var selection: MailSourceID?
    private let folders: [Folder]
    private let sourceID: MailSourceID?
    private let settingsStore: SettingsPersistenceStore
    private let relatedConsentStore: RelatedConversationConsentStore
    private let attachmentConsentStore: AttachmentIndexConsentStore
    /// Whether the mailbox's backend supports local attachment indexing
    /// (ADR-0078). Gates the "Search inside attachments" control.
    private let supportsAttachmentIndexing: Bool
    private let emptyFolderMessage: String
    private let onReload: (() -> Void)?
    private let isLoading: Bool
    private let onPolicyChanged: ((Folder) -> Void)?
    private let onVisibilityChanged: ((Folder) -> Void)?

    /// - Parameters:
    ///   - mailboxes: The mailboxes to choose from. The page asks only when there are several.
    ///   - selection: The mailbox chosen there.
    init(
        mailboxes: [SettingsMailbox] = [],
        selection: Binding<MailSourceID?> = .constant(nil),
        folders: [Folder],
        sourceID: MailSourceID? = nil,
        settings: AccountMailboxSyncSettings,
        settingsStore: SettingsPersistenceStore = .standard,
        relatedConsentStore: RelatedConversationConsentStore = .shared,
        attachmentConsentStore: AttachmentIndexConsentStore = .shared,
        supportsAttachmentIndexing: Bool = false,
        emptyFolderMessage: String? = nil,
        isLoading: Bool = false,
        onReload: (() -> Void)? = nil,
        onPolicyChanged: ((Folder) -> Void)? = nil,
        onVisibilityChanged: ((Folder) -> Void)? = nil
    ) {
        self.mailboxes = mailboxes
        _selection = selection
        self.folders = folders
        aliases = FolderAliasPreferencesStorage.load(from: settingsStore.defaults)
        self.isLoading = isLoading
        self.onReload = onReload
        self.sourceID = sourceID
        self.settingsStore = settingsStore
        self.relatedConsentStore = relatedConsentStore
        self.attachmentConsentStore = attachmentConsentStore
        self.supportsAttachmentIndexing = supportsAttachmentIndexing
        self.emptyFolderMessage = emptyFolderMessage ?? String(
            localized: "No folders available. Open a mailbox to configure per-folder sync.",
            bundle: .module
        )
        self.onPolicyChanged = onPolicyChanged
        self.onVisibilityChanged = onVisibilityChanged
        _settings = State(initialValue: settings)
        _visibilityPreferences = State(initialValue: settingsStore.folderVisibilityPreferences())
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.folders(nil).title) {
            SettingsGroupStack {
                mailboxGroup
                folderOverridesGroup
                if sourceID != nil {
                    relatedMailGroup
                    attachmentIndexingGroup
                }
            }
        }
        .task(id: sourceID) {
            relatedAutoLoadEnabled = sourceID.map {
                relatedConsentStore.isAutoLoadEnabled(accountID: $0.accountID)
            } ?? false
            attachmentIndexingEnabled = sourceID.map {
                attachmentConsentStore.isEnabled(accountID: $0.accountID)
            } ?? false
        }
        // Retention can also change from the storage section; reload rather
        // than keep decoding the persisted payload during body evaluation.
        .onReceive(NotificationCenter.default.publisher(for: .brevMailboxSyncSettingsDidChange)) { _ in
            settings = settingsStore.accountMailboxSyncSettings()
        }
    }

    @ViewBuilder
    private var mailboxGroup: some View {
        if mailboxes.count > 1 {
            SettingsGroup {
                SettingsPickerRow(
                    title: String(localized: "Mailbox", bundle: .module),
                    selection: $selection,
                    mailbox: mailboxes.first { $0.id == selection }
                ) {
                    if !mailboxes.contains(where: { $0.id == selection }) {
                        Text("Choose mailbox", bundle: .module).tag(MailSourceID?.none)
                    }
                    ForEach(mailboxes) { item in
                        Text(verbatim: SettingsMailbox.pickerTitle(item, among: mailboxes)).tag(Optional(item.id))
                    }
                }
                .accessibilityLabel(String(localized: "Settings mailbox", bundle: .module))
            }
        }
    }

    /// What a folder does when nothing else was chosen for it.
    private var defaultNote: String {
        let policy = settings.policy(forAccountID: sourceID?.accountID).displayName
        return String(
            localized: "Default is \(policy) for this account. Hiding a folder only removes it from the sidebar.",
            bundle: .module
        )
    }

    /// Per-account consent for remote related-header lookup (ADR-0074). The
    /// explicit reader "Load related mail" action always stays available; this
    /// toggle only authorizes the same metadata lookup automatically when a
    /// conversation opens.
    private var relatedMailGroup: some View {
        SettingsGroup(
            title: String(localized: "Related mail", bundle: .module),
            subtitle: String(
                localized: "Headers only. Bodies and attachments are never downloaded, and nothing is marked read. You can always use Load related mail on a single conversation instead.",
                bundle: .module
            )
        ) {
            SettingsToggleRow(
                title: String(localized: "Automatically load related mail", bundle: .module),
                subtitle: String(
                    localized: "When you open a conversation, ask the provider for related headers across this mailbox, including folders that aren't synced.",
                    bundle: .module
                ),
                isOn: relatedAutoLoadBinding
            )
        }
    }

    private var relatedAutoLoadBinding: Binding<Bool> {
        Binding(
            get: { relatedAutoLoadEnabled },
            set: { newValue in
                relatedAutoLoadEnabled = newValue
                guard let accountID = sourceID?.accountID else { return }
                relatedConsentStore.setAutoLoadEnabled(newValue, accountID: accountID)
            }
        )
    }

    /// Per-account opt-in for local attachment-content indexing (ADR-0078).
    /// Capability-gated: only shown when the mailbox's backend advertises
    /// `.localAttachmentIndex`. All extraction is local; nothing is
    /// downloaded for indexing. Disabling removes every indexed row.
    @ViewBuilder
    private var attachmentIndexingGroup: some View {
        if supportsAttachmentIndexing {
            SettingsGroup(
                title: String(localized: "Attachments", bundle: .module),
                subtitle: String(
                    localized: "Local only. Indexed text never leaves this device, and turning this off deletes the index.",
                    bundle: .module
                )
            ) {
                SettingsToggleRow(
                    title: String(localized: "Search inside attachments", bundle: .module),
                    subtitle: attachmentIndexingSubtitle,
                    isOn: attachmentIndexingBinding
                )
            }
        }
    }

    private var attachmentIndexingSubtitle: String {
        #if os(iOS)
        String(
            localized: "Indexes text from attachments already on this iPhone; nothing is downloaded for it.",
            bundle: .module
        )
        #else
        String(
            localized: "Indexes text from attachments already on this Mac; nothing is downloaded for it.",
            bundle: .module
        )
        #endif
    }

    private var attachmentIndexingBinding: Binding<Bool> {
        Binding(
            get: { attachmentIndexingEnabled },
            set: { newValue in
                attachmentIndexingEnabled = newValue
                guard let accountID = sourceID?.accountID else { return }
                attachmentConsentStore.setEnabled(newValue, accountID: accountID)
            }
        )
    }

    @ViewBuilder
    private var refreshButton: some View {
        if let onReload {
            #if os(macOS)
            SettingsButton(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise", action: onReload)
                .disabled(isLoading)
            #else
            Button(action: onReload) {
                Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
            }
            .disabled(isLoading)
            #endif
        }
    }

    @ViewBuilder
    private var filterField: some View {
        #if os(iOS)
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "magnifyingglass")
                .brevFont(.body)
                .foregroundStyle(theme.textTertiary.color)
            TextField(String(localized: "Filter folders", bundle: .module), text: $filter)
                .brevFont(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel(String(localized: "Filter folders", bundle: .module))
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: 36)
        .settingsInlineSurface(cornerRadius: BrevRadius.md)
        #else
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "magnifyingglass")
                .brevFont(.body)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            TextField(
                text: $filter,
                prompt: Text("Filter folders", bundle: .module).foregroundStyle(theme.textTertiary.color)
            ) {
                Text("Filter folders", bundle: .module)
            }
            .textFieldStyle(.plain)
            .brevFont(.body)
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: 28)
        .background(theme.bgPrimary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .strokeBorder(theme.controlBorder.color, lineWidth: 1)
        }
        #endif
    }

    @ViewBuilder
    private var folderOverridesGroup: some View {
        #if os(iOS)
        iOSFolderSections
        #else
        macFolderOverridesGroup
        #endif
    }

    #if os(iOS)
    /// Folders as a plain list; each pushes a page with its own retention
    /// picker and sidebar switch instead of a three-column table.
    @ViewBuilder
    private var iOSFolderSections: some View {
        Section {
            filterField
            if isLoading {
                ProgressView().tint(theme.accent.color)
            }
            refreshButton
        }
        .listRowBackground(theme.bgPrimary.color)

        Section {
            if folders.isEmpty {
                Text(emptyFolderMessage)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                let rows = visibleRows
                ForEach(rows) { row in
                    NavigationLink {
                        folderDetail(row.folder)
                    } label: {
                        folderSummary(row)
                    }
                }
                if rows.isEmpty {
                    Text("No matching folders", bundle: .module)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        } header: {
            Text("Folders", bundle: .module)
                .id(String(localized: "Per-folder overrides", bundle: .module))
                .textCase(nil)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        } footer: {
            Text(verbatim: defaultNote)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
        .listRowBackground(theme.bgPrimary.color)
    }

    private func folderSummary(_ row: FolderSyncRow) -> some View {
        let isHidden = sourceID.map {
            FolderVisibilityPreferencesPolicy.isHidden(row.folder.id, sourceID: $0, preferences: visibilityPreferences)
        } ?? false
        let retention = settings.override(for: row.folder.id, sourceID: sourceID)?.retentionPolicy
        return HStack(spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: folderIcon(for: row.folder.role))
            Text(name(of: row.folder))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.leading, CGFloat(min(row.depth, 6)) * 14)
            Spacer(minLength: BrevSpacing.sm)
            Text(isHidden ? String(localized: "Hidden", bundle: .module) : (retention?.displayName ?? String(
                localized: "Default",
                bundle: .module
            )))
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
    }

    private func folderDetail(_ folder: Folder) -> some View {
        Form {
            Section {
                Toggle(isOn: mailboxListVisibilityBinding(for: folder)) {
                    Text("Show in sidebar", bundle: .module)
                        .foregroundStyle(theme.textPrimary.color)
                }
                .tint(theme.accent.color)
                .disabled(sourceID == nil)
                .accessibilityLabel(String(localized: "Show \(name(of: folder)) in sidebar", bundle: .module))
                Picker(selection: retentionBinding(for: folder)) {
                    Text("Default", bundle: .module).tag(OfflineRetentionPolicy?.none)
                    ForEach(OfflineRetentionPolicy.allCases) { policy in
                        Text(policy.displayName).tag(Optional(policy))
                    }
                } label: {
                    Text("Keep offline", bundle: .module)
                        .foregroundStyle(theme.textPrimary.color)
                }
                .pickerStyle(.menu)
                .tint(theme.textSecondary.color)
                .accessibilityLabel(String(localized: "Offline retention for \(name(of: folder))", bundle: .module))
            } footer: {
                Text(verbatim: defaultNote)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(name(of: folder))
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    private var macFolderOverridesGroup: some View {
        SettingsGroup(
            title: String(localized: "Folders", bundle: .module),
            subtitle: defaultNote
        ) {
            macFolderOverridesContent
        }
        .id(String(localized: "Per-folder overrides", bundle: .module))
    }

    private var macFolderOverridesContent: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: BrevSpacing.sm) {
                        filterField
                        refreshButton
                    }
                }
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    filterField
                    refreshButton
                }
            }
            if isLoading { ProgressView().controlSize(.small) }
            if folders.isEmpty {
                Text(emptyFolderMessage)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, BrevSpacing.lg)
            } else {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    folderTableHeader
                    LazyVStack(spacing: 0) {
                        let rows = visibleRows
                        ForEach(rows) { row in
                            folderRow(row)
                            if row.id != rows.last?.id {
                                Rectangle().fill(theme.separator.color).frame(height: 1)
                            }
                        }
                    }
                }
                .padding(.top, BrevSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                if visibleRows.isEmpty {
                    Text("No matching folders", bundle: .module)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.vertical, BrevSpacing.md)
                }
            }
        }
    }

    /// Stacked accessibility rows carry their own "Keep offline" caption,
    /// so the header drops that column instead of mislabeling the layout.
    private var folderTableHeader: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: BrevSpacing.sm) {
                    Text("Folder", bundle: .module).frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                    Text("Keep offline", bundle: .module).frame(width: 132, alignment: .leading)
                    Text("Show", bundle: .module)
                        .fixedSize()
                        .frame(width: Self.toggleColumnWidth, alignment: .trailing)
                }
            }
            HStack {
                Text("Folder", bundle: .module)
                Spacer()
                Text("Show", bundle: .module)
                    .fixedSize()
                    .frame(width: Self.toggleColumnWidth, alignment: .trailing)
            }
        }
        .brevFont(.footnote)
        .foregroundStyle(theme.textSecondary.color)
    }

    private var visibleRows: [FolderSyncRow] {
        let rows = FolderSyncRows.make(folders)
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? rows : rows.filter {
            name(of: $0.folder).localizedStandardContains(query) || $0.folder.name.localizedStandardContains(query)
        }
    }

    private func name(of folder: Folder) -> String {
        folder.sidebarName(in: sourceID, aliases: aliases)
    }

    @ViewBuilder
    private func folderRow(_ row: FolderSyncRow) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityFolderRow(row)
            } else {
                regularFolderRow(row)
            }
        }
        .frame(minHeight: 40)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, BrevSpacing.xxs)
    }

    /// Accessibility sizes give each control its own line under the folder
    /// name so the menu never clips to a fixed column.
    private func accessibilityFolderRow(_ row: FolderSyncRow) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(alignment: .top) {
                folderIdentity(row)
                Spacer(minLength: BrevSpacing.sm)
                visibilityToggle(row.folder).frame(width: Self.toggleColumnWidth, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text("Keep offline", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                retentionPicker(row.folder, fixedWidth: false)
                    .padding(.leading, -SettingsLayout.stackedMenuButtonInset)
            }
            .padding(.leading, CGFloat(min(row.depth, 6)) * 14 + symbolWidth + SettingsLayout.symbolSpacing)
        }
        .padding(.vertical, BrevSpacing.xs)
    }

    private func regularFolderRow(_ row: FolderSyncRow) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                folderIdentity(row).frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                retentionPicker(row.folder)
                visibilityToggle(row.folder).frame(width: Self.toggleColumnWidth, alignment: .trailing)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    folderIdentity(row)
                    HStack(spacing: BrevSpacing.sm) {
                        Text("Keep offline", bundle: .module)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                        retentionPicker(row.folder)
                    }
                }
                Spacer(minLength: BrevSpacing.sm)
                visibilityToggle(row.folder).frame(width: Self.toggleColumnWidth, alignment: .trailing)
            }
        }
    }

    /// Wide enough for the platform control: a macOS checkbox or a 51 pt iOS switch.
    private static let toggleColumnWidth: CGFloat = {
        #if os(iOS)
        52
        #else
        44
        #endif
    }()

    private func folderIdentity(_ row: FolderSyncRow) -> some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: folderIcon(for: row.folder.role), color: folderIconColor(for: row.folder))
            Text(name(of: row.folder))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .help(name(of: row.folder))
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 14)
    }

    /// The mailbox type's colour, as in the sidebar; plain folders stay neutral.
    private func folderIconColor(for folder: Folder) -> BrevColor {
        MailIdentityColorPolicy.category(for: folder.role).map { theme.categoryColor($0) } ?? theme.textSecondary
    }

    private func retentionPicker(_ folder: Folder, fixedWidth: Bool = true) -> some View {
        Picker(String(localized: "Offline retention for \(name(of: folder))", bundle: .module),
               selection: retentionBinding(for: folder)) {
            Text("Default", bundle: .module).tag(OfflineRetentionPolicy?.none)
            ForEach(OfflineRetentionPolicy.allCases) { policy in
                Text(policy.displayName).tag(Optional(policy))
            }
        }
        .labelsHidden()
        .frame(width: fixedWidth ? 132 : nil, alignment: .leading)
        .accessibilityLabel(String(localized: "Offline retention for \(name(of: folder))", bundle: .module))
    }

    private func visibilityToggle(_ folder: Folder) -> some View {
        Toggle(String(localized: "Show \(name(of: folder)) in sidebar", bundle: .module),
               isOn: mailboxListVisibilityBinding(for: folder))
            .labelsHidden()
        #if os(macOS)
            .toggleStyle(.checkbox)
        #else
            .toggleStyle(.switch)
        #endif
            .disabled(sourceID == nil)
            .accessibilityLabel(String(localized: "Show \(name(of: folder)) in sidebar", bundle: .module))
            .help(String(localized: "Show \(name(of: folder)) in sidebar", bundle: .module))
    }

    private func retentionBinding(for folder: Folder) -> Binding<OfflineRetentionPolicy?> {
        Binding(
            get: { settings.override(for: folder.id, sourceID: sourceID)?.retentionPolicy },
            set: { newValue in
                settings = settingsStore.accountMailboxSyncSettings()
                settings.setRetentionPolicy(newValue, forFolderID: folder.id, sourceID: sourceID)
                settingsStore.save(settings)
                NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
                onPolicyChanged?(folder)
            }
        )
    }

    private func mailboxListVisibilityBinding(for folder: Folder) -> Binding<Bool> {
        Binding(
            get: {
                guard let sourceID else { return true }
                return !FolderVisibilityPreferencesPolicy.isHidden(
                    folder.id,
                    sourceID: sourceID,
                    preferences: visibilityPreferences
                )
            },
            set: { newValue in
                guard let sourceID else { return }
                let next = FolderVisibilityPreferencesPolicy.settingHidden(
                    !newValue,
                    folderID: folder.id,
                    sourceID: sourceID,
                    in: settingsStore.folderVisibilityPreferences()
                )
                visibilityPreferences = next
                settingsStore.save(next)
                onVisibilityChanged?(folder)
            }
        )
    }

    private func folderIcon(for role: FolderRole) -> String {
        switch role {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .drafts: return "doc.text"
        case .trash: return "trash"
        case .spam: return "exclamationmark.octagon"
        case .archive: return "archivebox"
        case .snoozed: return "clock"
        case .scheduled: return "calendar.badge.clock"
        case .starred: return "flag"
        case .allMail: return "tray.full"
        case .custom: return "folder"
        }
    }
}

/// The folders of one mailbox at a time, loaded from its server when Mail has not done it.
struct FolderSyncSettingsSection: View {
    private let mailboxes: [SettingsMailbox]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    private let settingsStore: SettingsPersistenceStore
    @State private var sourceID: MailSourceID?
    /// Folders fetched here, for mailboxes Mail has not opened yet.
    @State private var loadedFolders: [MailSourceID: [Folder]] = [:]
    @State private var isLoading = false
    @State private var loadErrorMessage: String?

    init(
        mailboxes: [SettingsMailbox],
        initialSourceID: MailSourceID?,
        backendProvider: @MainActor @escaping (BrevAccount.ID) -> (any MailBackend)?,
        settingsStore: SettingsPersistenceStore
    ) {
        self.mailboxes = mailboxes
        self.backendProvider = backendProvider
        self.settingsStore = settingsStore
        let hasInitial = mailboxes.contains { $0.id == initialSourceID }
        _sourceID = State(initialValue: hasInitial ? initialSourceID : mailboxes.first?.id)
    }

    var body: some View {
        let backend = sourceID.flatMap { backendProvider($0.accountID) }
        PerFolderSyncSection(
            mailboxes: mailboxes,
            selection: $sourceID,
            folders: folders,
            sourceID: sourceID,
            settings: settingsStore.accountMailboxSyncSettings(),
            settingsStore: settingsStore,
            supportsAttachmentIndexing: backend?.extendedCapabilities.contains(.localAttachmentIndex) ?? false,
            emptyFolderMessage: emptyFolderMessage,
            isLoading: isLoading,
            onReload: backend != nil && sourceID != nil ? { Task { await loadFolders() } } : nil
        )
        .task(id: sourceID) {
            if folders.isEmpty { await loadFolders() }
        }
    }

    private var folders: [Folder] {
        guard let sourceID else { return [] }
        return loadedFolders[sourceID] ?? mailboxes.first { $0.id == sourceID }?.folders ?? []
    }

    private var emptyFolderMessage: String {
        if isLoading {
            return String(localized: "Loading folders for the current mailbox…", bundle: .module)
        }
        if let loadErrorMessage {
            return String(localized: "Couldn't load folders: \(loadErrorMessage)", bundle: .module)
        }
        return String(localized: "No folders available. Open a mailbox to configure per-folder sync.", bundle: .module)
    }

    private func loadFolders() async {
        guard let sourceID, let backend = backendProvider(sourceID.accountID) else { return }

        isLoading = true
        loadErrorMessage = nil
        defer { isLoading = false }
        do {
            loadedFolders[sourceID] = try await backend.folders(in: sourceID)
        } catch {
            guard !Task.isCancelled else { return }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            loadErrorMessage = message.isEmpty ? String(localized: "Unknown error", bundle: .module) : message
        }
    }
}

struct FolderSyncRow: Identifiable {
    let folder: Folder
    let depth: Int
    var id: Folder.ID { folder.id }
}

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
