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
import BrevSettings
import BrevThemes
import SwiftUI

/// Searchable "Move To…" folder chooser sheet.
///
/// Presents all available folders filtered by a search query, those used lately
/// first. Tapping a folder invokes `onMove` with the message IDs and selected
/// folder, then dismisses via `onClose`. The current folder is left out.
public struct MoveToSheet: View {
    @Environment(\.brevTheme) private var theme
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    @State private var searchText = ""
    @State private var isMoving = false
    @State private var moveFutureMail = false
    private let ruleSender: String?
    private let ruleStore: SettingsPersistenceStore
    @State private var moveError: String?
    @State private var recentFolderIDs: [Folder.ID]
    @State private var newFolderName = ""

    @AppStorage(FolderAppearancePreferences.storageKey) private var appearanceData = Data()
    private var folderStyles: [Folder.ID: FolderAppearance] {
        FolderAppearancePreferences(data: appearanceData).resolved(in: allFolders, sourceID: sourceID)
    }

    private let allFolders: [Folder]
    private let messageIDs: [String]
    private let title: String
    private let currentFolderID: Folder.ID?
    private let sourceID: MailSourceID?
    private let folderAliasPreferences: FolderAliasPreferences
    private let recentStore: MoveToRecentFolderStore
    private let onMove: ([String], Folder) async throws -> Void
    /// When set, shows an inline "New Folder" field; the created folder is
    /// then passed to `onMove` (ADR-0077 local-folder destinations).
    private let onCreateFolder: ((String) async throws -> Folder)?
    private let onClose: (() -> Void)?

    public init(
        allFolders: [Folder],
        messageIDs: [String],
        title: String? = nil,
        currentFolderID: Folder.ID? = nil,
        sourceID: MailSourceID? = nil,
        ruleSender: String? = nil,
        ruleStore: SettingsPersistenceStore = .standard,
        folderAliasPreferences: FolderAliasPreferences = .defaults,
        recentStore: MoveToRecentFolderStore = MoveToRecentFolderStore(),
        onMove: @escaping ([String], Folder) async throws -> Void,
        onCreateFolder: ((String) async throws -> Folder)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.ruleSender = ruleSender
        self.ruleStore = ruleStore
        self.allFolders = allFolders
        self.messageIDs = messageIDs
        self.title = title ?? String(localized: "Move To", bundle: .module)
        self.currentFolderID = currentFolderID
        self.sourceID = sourceID
        self.folderAliasPreferences = folderAliasPreferences
        self.recentStore = recentStore
        self.onMove = onMove
        self.onCreateFolder = onCreateFolder
        self.onClose = onClose
        _recentFolderIDs = State(initialValue: sourceID.map { recentStore.recentFolderIDs(for: $0) } ?? [])
    }

    public var body: some View {
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    // MARK: - iOS

    #if os(iOS)
    /// iOS: a standard sheet with Cancel in the navigation bar, the system
    /// search field and an inset-grouped folder list. The choice for future
    /// mail stays in view under the list, because picking a folder closes the
    /// sheet.
    private var nativeBody: some View {
        NavigationStack {
            List {
                if dynamicTypeSize.isAccessibilitySize, offersSenderRule {
                    // Pinned, it would take most of the sheet at these sizes.
                    Section { senderRuleToggle.brevSheetRow() }
                }
                let styles = folderStyles
                let groups = folderGroups
                if groups.isEmpty {
                    emptyState
                        .listRowBackground(Color.clear)
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.folders) { folder in
                            nativeFolderRow(folder, appearance: styles[folder.id])
                        }
                    } header: {
                        if let title = group.title {
                            Text(verbatim: title)
                                .brevFont(.subheadline)
                                .foregroundStyle(theme.textSecondary.color)
                                .textCase(nil)
                        }
                    }
                }

                if onCreateFolder != nil {
                    Section {
                        nativeNewFolderRow
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search folders", bundle: .module)
            )
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onClose?()
                    } label: {
                        Text("Cancel", bundle: .module)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var bottomBar: some View {
        let showsRule = offersSenderRule && !dynamicTypeSize.isAccessibilitySize
        if showsRule || moveError != nil {
            VStack(spacing: BrevSpacing.md) {
                if let moveError {
                    BrevInlineStatus(message: moveError, tone: .danger, lineLimit: nil)
                        .brevInlineStatusPlacement(.form)
                }
                if showsRule { senderRuleToggle }
            }
            .padding(.horizontal, BrevSpacing.lg)
            .padding(.vertical, BrevSpacing.md)
            .background(theme.bgPrimary.color.ignoresSafeArea())
            .overlay(alignment: .top) { BrevDivider() }
        }
    }

    private func nativeFolderRow(_ folder: Folder, appearance: FolderAppearance?) -> some View {
        Button {
            guard !isMoving else { return }
            Task { await performMove(to: folder) }
        } label: {
            HStack(spacing: BrevSpacing.md) {
                Image(systemName: appearance?.icon?.rawValue ?? systemImage(for: folder.role))
                    .foregroundStyle(appearance?.tint(in: theme) ?? theme.accent.color)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: displayName(for: folder))
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                    if let location = location(of: folder) {
                        Text(verbatim: location)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isMoving)
        .brevSheetRow()
    }

    private var nativeNewFolderRow: some View {
        HStack(spacing: BrevSpacing.md) {
            Image(systemName: "folder.badge.plus")
                .foregroundStyle(theme.accent.color)
                .frame(width: 24, alignment: .center)
                .accessibilityHidden(true)
            TextField(
                String(localized: "New folder name", bundle: .module),
                text: $newFolderName,
                prompt: Text("New folder name", bundle: .module).foregroundStyle(theme.textSecondary.color)
            )
            .onSubmit(submitNewFolder)
            .brevFont(.body)
            Button(action: submitNewFolder) {
                Text("Create", bundle: .module)
                    .brevFont(.body)
            }
            .buttonStyle(.borderless)
            .disabled(trimmedNewFolderName.isEmpty || isMoving)
        }
        .brevSheetRow()
    }
    #endif

    // MARK: - macOS

    #if os(macOS)
    private var desktopBody: some View {
        BrevDialog(title, systemImage: "folder", scrolls: false, onClose: { onClose?() }) {
            VStack(spacing: 0) {
                BrevSearchField(
                    text: $searchText,
                    prompt: String(localized: "Search folders", bundle: .module),
                    onCommand: { command in
                        guard command == #selector(NSResponder.insertNewline(_:)), let bestMatch else { return false }
                        Task { await performMove(to: bestMatch) }
                        return true
                    }
                )
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.vertical, BrevSpacing.md)
                folderList
                if offersSenderRule || onCreateFolder != nil || moveError != nil {
                    BrevDivider()
                    VStack(alignment: .leading, spacing: BrevSpacing.md) {
                        if let moveError {
                            BrevInlineStatus(message: moveError, tone: .danger, lineLimit: nil)
                        }
                        if onCreateFolder != nil { newFolderRow }
                        if offersSenderRule { senderRuleToggle.toggleStyle(.checkbox) }
                    }
                    .padding(.horizontal, BrevSpacing.lg)
                    .padding(.vertical, BrevSpacing.md)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 400, minHeight: 320, idealHeight: 460)
    }

    private var folderList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let styles = folderStyles
                let groups = folderGroups
                let returnPick = bestMatch?.id
                if groups.isEmpty { emptyState }
                ForEach(groups) { group in
                    if let title = group.title {
                        Text(verbatim: title)
                            .brevFont(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.top, group.id == groups.first?.id ? 0 : BrevSpacing.md)
                            .padding(.bottom, BrevSpacing.xs)
                    }
                    ForEach(group.folders) { folder in
                        let location = location(of: folder)
                        let appearance = styles[folder.id]
                        BrevChoiceRow(
                            title: displayName(for: folder),
                            systemImage: appearance?.icon?.rawValue ?? systemImage(for: folder.role),
                            iconColor: appearance?.tint(in: theme) ?? theme.textSecondary.color,
                            detail: location,
                            isHighlighted: folder.id == returnPick
                        ) {
                            Task { await performMove(to: folder) }
                        }
                        .accessibilityValue(location ?? "")
                    }
                }
            }
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.bottom, BrevSpacing.sm)
        }
        .frame(maxHeight: .infinity)
        .disabled(isMoving)
    }

    private var newFolderRow: some View {
        HStack(spacing: BrevSpacing.sm) {
            BrevTextField(String(localized: "New folder name", bundle: .module), text: $newFolderName)
                .onSubmit(submitNewFolder)
            BrevButton("Create", style: .secondary, bundle: .module, action: submitNewFolder)
                .disabled(trimmedNewFolderName.isEmpty || isMoving)
        }
    }
    #endif

    // MARK: - Shared

    private var emptyState: some View {
        VStack(spacing: BrevSpacing.xs) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 28))
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            Text(
                searchText.isEmpty
                    ? String(localized: "No folders available", bundle: .module)
                    : String(localized: "No matching folders", bundle: .module)
            )
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
        }
        .padding(.vertical, BrevSpacing.lg)
        .frame(maxWidth: .infinity)
    }

    private var trimmedNewFolderName: String {
        newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitNewFolder() {
        let name = trimmedNewFolderName
        guard !name.isEmpty else { return }
        Task { await createAndMove(named: name) }
    }

    private func createAndMove(named name: String) async {
        guard let onCreateFolder, !isMoving else { return }
        isMoving = true
        moveError = nil
        do {
            let folder = try await onCreateFolder(name)
            newFolderName = ""
            isMoving = false
            await performMove(to: folder)
        } catch {
            moveError = error.localizedDescription
            isMoving = false
        }
    }

    // MARK: - Helpers

    private var offersSenderRule: Bool {
        guard let ruleSender, sourceID != nil, messageIDs.count == 1 else { return false }
        return ruleSender.contains("@") && !ruleSender.contains(where: \.isWhitespace)
            && allFolders.contains(where: { $0.id != currentFolderID && SenderMoveRule.isFilingDestination($0) })
    }

    private var senderRuleToggle: some View {
        Toggle(isOn: $moveFutureMail) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text("Also move future mail from \(ruleSender ?? "")", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textPrimary.color)
                Text("On this device, when this inbox refreshes.", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isMoving)
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespaces)
    }

    private var filteredFolders: [Folder] {
        let candidates = MoveToRecentFolderStore.sortedMoveCandidates(
            from: allFolders,
            currentFolderID: currentFolderID,
            recentFolderIDs: recentFolderIDs
        )
        .filter { !moveFutureMail || SenderMoveRule.isFilingDestination($0) }
        guard !query.isEmpty else { return candidates }
        return candidates.filter { folder in
            displayName(for: folder).localizedCaseInsensitiveContains(query)
                || folder.name.localizedCaseInsensitiveContains(query)
        }
    }

    private var folderGroups: [MoveFolderGroup] {
        MoveFolderGroup.groups(filteredFolders, recentFolderIDs: query.isEmpty ? recentFolderIDs : [])
    }

    /// What Return picks while searching: the first folder in the list.
    private var bestMatch: Folder? {
        query.isEmpty ? nil : filteredFolders.first
    }

    /// The folders a folder is inside, so two with the same name can be told apart.
    private func location(of folder: Folder) -> String? {
        MoveFolderGroup.location(of: folder, in: allFolders, name: displayName)
    }

    private func displayName(for folder: Folder) -> String {
        FolderAliasPreferencesPolicy.displayName(
            for: folder,
            sourceID: sourceID,
            preferences: folderAliasPreferences
        )
    }

    private func performMove(to folder: Folder) async {
        guard !isMoving else { return }
        let rule: SenderMoveRule?
        if moveFutureMail {
            guard let sourceID, let ruleSender, messageIDs.count == 1,
                  let validRule = SenderMoveRule(sourceID: sourceID, sender: ruleSender, destination: folder)
            else { return }
            rule = validRule
        } else {
            rule = nil
        }
        isMoving = true
        moveError = nil
        do {
            try await onMove(messageIDs, folder)
            rule?.save(to: ruleStore)
            if let sourceID {
                recentStore.record(folderID: folder.id, sourceID: sourceID)
                recentFolderIDs = recentStore.recentFolderIDs(for: sourceID)
            }
            onClose?()
        } catch {
            moveError = error.localizedDescription
        }
        isMoving = false
    }

    private func systemImage(for role: FolderRole) -> String {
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

/// Some of the folders to choose from, with a heading when there is more than one group.
struct MoveFolderGroup: Identifiable, Equatable {
    let title: String?
    let folders: [Folder]

    var id: String { title ?? "" }

    /// Splits folders into those used lately and the rest, in the order given.
    static func groups(_ folders: [Folder], recentFolderIDs: [Folder.ID]) -> [Self] {
        let recent = folders.filter { recentFolderIDs.contains($0.id) }
        let others = folders.filter { !recentFolderIDs.contains($0.id) }
        guard !recent.isEmpty, !others.isEmpty else {
            return folders.isEmpty ? [] : [Self(title: nil, folders: folders)]
        }
        return [
            Self(title: String(localized: "Recent", bundle: .module), folders: recent),
            Self(title: String(localized: "Folders", bundle: .module), folders: others)
        ]
    }

    /// The names of the folders around a folder, outermost first.
    static func location(of folder: Folder, in folders: [Folder], name: (Folder) -> String) -> String? {
        var names: [String] = []
        var seen: Set<Folder.ID> = [folder.id]
        var parentID = folder.parentID
        while let id = parentID, seen.insert(id).inserted, let parent = folders.first(where: { $0.id == id }) {
            names.insert(name(parent), at: 0)
            parentID = parent.parentID
        }
        return names.isEmpty ? nil : names.joined(separator: " › ")
    }
}

/// Local-folder destination chooser for Copy/Move to Local Folder
/// (ADR-0077). Loads folders from the local backend, offers an inline
/// "New Folder" field, and forwards the choice to `onMove`/`onCreateFolder`.
public struct LocalFolderDestinationSheet: View {
    @State private var folders: [Folder] = []
    @State private var isLoading = true

    private let localBackend: LocalMailBackend
    private let messageIDs: [String]
    private let title: String
    private let onMove: ([String], Folder) async throws -> Void
    private let onClose: (() -> Void)?

    /// Creates the sheet.
    ///
    /// - Parameters:
    ///   - localBackend: The durable local-mail backend.
    ///   - messageIDs: Messages to file once a destination is chosen.
    ///   - title: Sheet title ("Copy to Local Folder" / "Move to Local Folder").
    ///   - onMove: Performs the transfer into the chosen folder.
    ///   - onClose: Dismisses the sheet.
    public init(
        localBackend: LocalMailBackend,
        messageIDs: [String],
        title: String,
        onMove: @escaping ([String], Folder) async throws -> Void,
        onClose: (() -> Void)? = nil
    ) {
        self.localBackend = localBackend
        self.messageIDs = messageIDs
        self.title = title
        self.onMove = onMove
        self.onClose = onClose
    }

    public var body: some View {
        MoveToSheet(
            allFolders: folders,
            messageIDs: messageIDs,
            title: title,
            sourceID: MailSourceID(accountID: localBackend.account.id, mailboxID: localBackend.account.id),
            onMove: onMove,
            onCreateFolder: { name in
                let folder = try await localBackend.createFolder(name: name, parentID: nil)
                folders = await (try? localBackend.folders()) ?? folders + [folder]
                return folder
            },
            onClose: onClose
        )
        .task {
            folders = await (try? localBackend.folders()) ?? []
            isLoading = false
        }
    }
}
