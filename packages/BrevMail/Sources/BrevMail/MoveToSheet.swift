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
/// Presents all available folders filtered by a search query. Tapping
/// a folder invokes `onMove` with the message IDs and selected folder,
/// then dismisses via `onClose`. The current folder is highlighted and
/// excluded from the moveable candidates.
public struct MoveToSheet: View {
    @Environment(\.brevTheme) private var theme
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

    #if os(iOS)
    /// iOS: a standard sheet with Cancel in the navigation bar, the system
    /// search field and an inset-grouped folder list.
    private var nativeBody: some View {
        NavigationStack {
            List {
                senderRuleToggle
                Section {
                    let styles = folderStyles
                    let candidates = filteredFolders
                    if candidates.isEmpty {
                        emptyState
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(candidates) { folder in
                            nativeFolderRow(folder, appearance: styles[folder.id])
                        }
                    }
                } footer: {
                    if let moveError {
                        Label {
                            Text(verbatim: moveError)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .brevFont(.footnote)
                        .foregroundStyle(theme.danger.color)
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

    private func nativeFolderRow(_ folder: Folder, appearance: FolderAppearance?) -> some View {
        let isCurrent = folder.id == currentFolderID
        let name = displayName(for: folder)
        return Button {
            guard !isCurrent, !isMoving else { return }
            Task { await performMove(to: folder) }
        } label: {
            HStack(spacing: BrevSpacing.md) {
                Image(systemName: appearance?.icon?.rawValue ?? systemImage(for: folder.role))
                    .foregroundStyle(appearance?.tint(in: theme) ?? theme.accent.color)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)
                Text(verbatim: name)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: BrevSpacing.xs)
                if isCurrent {
                    Text("Current", bundle: .module)
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                    Image(systemName: "checkmark")
                        .foregroundStyle(theme.accent.color)
                        .accessibilityHidden(true)
                } else if folder.unreadCount > 0 {
                    Text(verbatim: "\(folder.unreadCount)")
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isMoving)
        .brevSheetRow()
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var nativeNewFolderRow: some View {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: BrevSpacing.md) {
            Image(systemName: "folder.badge.plus")
                .foregroundStyle(theme.accent.color)
                .frame(width: 24, alignment: .center)
                .accessibilityHidden(true)
            TextField(
                String(localized: "New folder name", bundle: .module),
                text: $newFolderName
            ) {
                if !trimmed.isEmpty {
                    Task { await createAndMove(named: trimmed) }
                }
            }
            .brevFont(.body)
            Button {
                Task { await createAndMove(named: trimmed) }
            } label: {
                Text("Create", bundle: .module)
                    .brevFont(.body)
            }
            .buttonStyle(.borderless)
            .disabled(trimmed.isEmpty || isMoving)
        }
        .brevSheetRow()
    }
    #endif

    #if os(macOS)
    private var desktopBody: some View {
        VStack(spacing: 0) {
            header
            BrevDivider()
            searchField
            senderRuleToggle
                .padding(.horizontal, BrevSpacing.md)
                .padding(.bottom, BrevSpacing.sm)
            BrevDivider()
            folderList
            if onCreateFolder != nil {
                newFolderFooter
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            if let moveError {
                errorFooter(moveError)
            }
        }
        .frame(minWidth: 320, idealWidth: 380)
        .background(theme.bgPrimary.color)
    }

    // MARK: - Sub-views

    private var header: some View {
        HStack {
            Text(verbatim: title)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Spacer()
            BrevIconButton(
                systemName: "xmark.circle.fill",
                accessibilityLabel: "Close",
                bundle: .module,
                iconSize: 18
            ) {
                onClose?()
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }

    private var searchField: some View {
        BrevSearchField(text: $searchText, prompt: String(localized: "Search folders", bundle: .module))
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
    }

    private var folderList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let styles = folderStyles
                let candidates = filteredFolders
                if candidates.isEmpty {
                    emptyState
                } else {
                    ForEach(candidates) { folder in
                        folderRow(folder, appearance: styles[folder.id])
                        if folder.id != candidates.last?.id {
                            BrevDivider()
                                .padding(.horizontal, BrevSpacing.md)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 400)
    }

    #endif

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: BrevSpacing.xs) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 28))
                .foregroundStyle(theme.textTertiary.color)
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

    #if os(macOS)
    private func folderRow(_ folder: Folder, appearance: FolderAppearance?) -> some View {
        let isCurrent = folder.id == currentFolderID
        let title = displayName(for: folder)
        return Button {
            guard !isCurrent, !isMoving else { return }
            Task { await performMove(to: folder) }
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: appearance?.icon?.rawValue ?? systemImage(for: folder.role))
                    .foregroundStyle(appearance?.tint(in: theme) ?? (isCurrent ? theme.accent.color : theme.textSecondary.color))
                    .frame(width: 20, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .brevFont(.subheadline)
                        .foregroundStyle(isCurrent ? theme.accent.color : theme.textPrimary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: BrevSpacing.xs)
                if isCurrent {
                    Text("Current", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textTertiary.color)
                } else if folder.unreadCount > 0 {
                    Text(verbatim: "\(folder.unreadCount)")
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
            .contentShape(Rectangle())
        }
        .brevPlainButtonStyle(disabledOpacity: isCurrent ? 0.5 : 1)
        .disabled(isCurrent || isMoving)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    @ViewBuilder
    private func errorFooter(_ message: String) -> some View {
        BrevDivider()
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(theme.danger.color)
                .font(.system(size: 13))
            Text(verbatim: message)
                .brevFont(.caption)
                .foregroundStyle(theme.danger.color)
                .lineLimit(2)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }

    private var newFolderFooter: some View {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 0) {
            BrevDivider()
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 20, alignment: .center)
                TextField(
                    String(localized: "New folder name", bundle: .module),
                    text: $newFolderName
                ) {
                    if !trimmed.isEmpty {
                        Task { await createAndMove(named: trimmed) }
                    }
                }
                .brevFont(.subheadline)
                .textFieldStyle(.plain)
                Button {
                    Task { await createAndMove(named: trimmed) }
                } label: {
                    Text("Create", bundle: .module)
                        .brevFont(.subheadline)
                }
                .buttonStyle(.plain)
                .foregroundStyle(trimmed.isEmpty ? theme.textTertiary.color : theme.accent.color)
                .disabled(trimmed.isEmpty || isMoving)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
        }
    }

    #endif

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

    @ViewBuilder
    private var senderRuleToggle: some View {
        if let ruleSender, sourceID != nil, messageIDs.count == 1,
           ruleSender.contains("@"), !ruleSender.contains(where: \.isWhitespace),
           allFolders.contains(where: { $0.id != currentFolderID && SenderMoveRule.isFilingDestination($0) }) {
            Toggle(isOn: $moveFutureMail) {
                Text("Also move future mail from \(ruleSender)", bundle: .module)
                    .brevFont(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("On this device, when this inbox refreshes.", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .disabled(isMoving)
        }
    }

    private var filteredFolders: [Folder] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let candidates = MoveToRecentFolderStore.sortedMoveCandidates(
            from: allFolders,
            currentFolderID: currentFolderID,
            recentFolderIDs: recentFolderIDs
        )
        .filter { !moveFutureMail || SenderMoveRule.isFilingDestination($0) }
        guard !query.isEmpty else { return candidates }
        return candidates.filter { folder in
            displayName(for: folder).lowercased().contains(query)
                || folder.name.lowercased().contains(query)
        }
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
