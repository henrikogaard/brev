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

import BrevAvatars
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// Locally discovered message carrying parsed `List-Unsubscribe` headers (#295).
struct SubscriptionsCandidate: Equatable, Sendable {
    let sourceID: MailSourceID
    let header: MessageHeader
    let listUnsubscribe: ListUnsubscribeOptions?
    var isArchived = false
}

/// Tells archived mail from mail that Archive all still has to move.
struct SubscriptionsArchiveScope {
    let archiveFolder: Folder
    private let rolesByFolderID: [Folder.ID: FolderRole]
    private let archivedFolderIDs: Set<Folder.ID>

    /// Nil when the account has nowhere to archive to.
    init?(folders: [Folder], capabilities: BackendCapabilities) {
        guard let archive = MailArchiveFolderPolicy.resolve(in: folders, capabilities: capabilities) else { return nil }
        archiveFolder = archive
        rolesByFolderID = Dictionary(folders.map { ($0.id, $0.role) }, uniquingKeysWith: { first, _ in first })
        var archived: Set<Folder.ID> = [archive.id]
        var pending = [archive.id]
        while let parent = pending.popLast() {
            for folder in folders where folder.parentID == parent && archived.insert(folder.id).inserted {
                pending.append(folder.id)
            }
        }
        archivedFolderIDs = archived
    }

    func isArchived(folderID: Folder.ID) -> Bool {
        if archivedFolderIDs.contains(folderID) { return true }
        let role = rolesByFolderID[folderID]
        // Gmail archives by taking mail out of Inbox. Its stars and labels stay on the message.
        if archiveFolder.role == .allMail { return role != .inbox }
        // Starred and All Mail list mail that lives in another folder.
        return role == .starred || role == .allMail
    }
}

/// One newsletter/subscription sender row in the Subscriptions view (#295).
struct SubscriptionSenderGroup: Identifiable, Equatable, Sendable {
    let id: String
    let sourceID: MailSourceID
    let senderName: String
    let senderEmail: String
    let headers: [MessageHeader]
    let lastReceived: Date
    let unsubscribeOptions: ListUnsubscribeOptions

    var messageCount: Int { headers.count }

    /// The question before leaving the list.
    var unsubscribeQuestion: UnsubscribeQuestion? {
        UnsubscribeQuestion(senderName: senderName, options: unsubscribeOptions)
    }
}

/// Senders that Undo brought back before the local cache has their mail again. IMAP gives restored
/// mail new IDs and caches it on the next sync, so until then the catalog can't find the sender.
struct SubscriptionRestorations: Equatable {
    private struct Entry: Equatable {
        let group: SubscriptionSenderGroup
        var wasCached = false
    }

    private var entries: [Entry] = []
    /// Changes when a sender comes back, so an open page reloads.
    private(set) var revision = 0

    mutating func add(_ group: SubscriptionSenderGroup) {
        remove(id: group.id)
        entries.append(Entry(group: group))
        revision += 1
    }

    mutating func remove(id: SubscriptionSenderGroup.ID) {
        entries.removeAll { $0.group.id == id }
    }

    /// Adds the senders still waiting for the cache to `loaded`. A sender stops waiting when the catalog has
    /// found it, or when its mail was cached and has since been archived or deleted.
    /// `cachedIDs` holds the cached mail outside the archive for each mailbox that was read.
    mutating func merge(
        into loaded: [SubscriptionSenderGroup], cachedIDs: [MailSourceID: Set<MessageHeader.ID>]
    ) -> [SubscriptionSenderGroup] {
        let loadedIDs = Set(loaded.map(\.id))
        entries = entries.compactMap { entry in
            guard !loadedIDs.contains(entry.group.id) else { return nil }
            guard let cached = cachedIDs[entry.group.sourceID] else { return entry }
            var entry = entry
            let isCached = entry.group.headers.contains { cached.contains($0.id) }
            if entry.wasCached, !isCached { return nil }
            entry.wasCached = isCached
            return entry
        }
        let waiting = entries.map(\.group).filter { cachedIDs[$0.sourceID] != nil }
        return (loaded + waiting).sorted(by: SubscriptionsCatalogBuilder.newestFirst)
    }
}

/// Builds the Subscriptions catalog strictly from locally cached headers and
/// cached `List-Unsubscribe` metadata — never fetches from the network (#295, ADR-0006).
enum SubscriptionsCatalogBuilder {
    static func newestFirst(_ lhs: SubscriptionSenderGroup, _ rhs: SubscriptionSenderGroup) -> Bool {
        if lhs.lastReceived != rhs.lastReceived { return lhs.lastReceived > rhs.lastReceived }
        return lhs.senderName.localizedCaseInsensitiveCompare(rhs.senderName) == .orderedAscending
    }

    /// Leaves out senders whose mail is all archived.
    static func build(candidates: [SubscriptionsCandidate]) -> [SubscriptionSenderGroup] {
        struct SenderKey: Hashable {
            let sourceID: MailSourceID
            let senderEmail: String
        }

        var grouped: [SenderKey: [SubscriptionsCandidate]] = [:]
        for candidate in candidates {
            guard let options = candidate.listUnsubscribe, !options.methods.isEmpty else { continue }
            let email = candidate.header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !email.isEmpty else { continue }
            let key = SenderKey(sourceID: candidate.sourceID, senderEmail: email)
            grouped[key, default: []].append(candidate)
        }

        return grouped.compactMap { key, members in
            guard members.contains(where: { !$0.isArchived }) else { return nil }
            let sorted = members.sorted { lhs, rhs in
                if lhs.header.date != rhs.header.date { return lhs.header.date > rhs.header.date }
                return lhs.header.id < rhs.header.id
            }
            guard let newest = sorted.first, let options = newest.listUnsubscribe else { return nil }
            let displayName = newest.header.from.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (displayName?.isEmpty == false ? displayName : nil) ?? newest.header.from.email
            return SubscriptionSenderGroup(
                id: "\(key.sourceID.accountID)|\(key.sourceID.mailboxID)|\(key.senderEmail)",
                sourceID: key.sourceID,
                senderName: resolvedName,
                senderEmail: newest.header.from.email,
                headers: sorted.map(\.header),
                lastReceived: newest.header.date,
                unsubscribeOptions: options
            )
        }
        .sorted(by: newestFirst)
    }
}

private extension SubscriptionSenderGroup {
    func remapped(using idMap: [MessageHeader.ID: MessageHeader.ID]) -> SubscriptionSenderGroup {
        SubscriptionSenderGroup(
            id: id,
            sourceID: sourceID,
            senderName: senderName,
            senderEmail: senderEmail,
            headers: headers.map { $0.remapped(using: idMap) },
            lastReceived: lastReceived,
            unsubscribeOptions: unsubscribeOptions
        )
    }
}

/// Collects the IDs that Undo gives the messages, folder by folder.
private actor RestoredMessageIDs {
    private(set) var idMap: [MessageHeader.ID: MessageHeader.ID] = [:]

    func add(_ ids: [MessageHeader.ID: MessageHeader.ID]) {
        idMap.merge(ids) { _, new in new }
    }
}

/// Reusable archive-all helper for Subscriptions with full `UndoQueue` support (#295).
enum SubscriptionsActions {
    /// Archives a single folder's subscription messages and registers undo.
    @MainActor
    @discardableResult
    static func archiveAll(
        headers: [MessageHeader],
        sourceID: MailSourceID,
        from sourceFolder: Folder,
        to archiveFolder: Folder,
        backend: any MailBackend,
        undoQueue: UndoQueue
    ) async -> Bool {
        let messageIDs = headers.map(\.id)
        guard !messageIDs.isEmpty else { return false }
        let lease = undoQueue.beginMutation()
        defer { undoQueue.endMutation(lease) }
        do {
            let receipt = try await backend.moveWithUndo(
                messageIDs: messageIDs,
                from: sourceFolder,
                to: archiveFolder,
                sourceID: sourceID
            )
            undoQueue.registerMoves(
                [receipt],
                description: String(localized: "Archived", bundle: .module),
                lease: lease
            )
            return true
        } catch {
            return false
        }
    }

    /// Archives every non-archived message in `group` across all source folders
    /// and registers one combined `UndoQueue` entry. Returns `true` only when
    /// every folder move succeeds without error (#295). `onUndone` gets the group
    /// with its restored message IDs once Undo has moved everything back.
    @MainActor
    @discardableResult
    static func archiveAllMessages(
        in group: SubscriptionSenderGroup,
        folders: [Folder],
        backend: any MailBackend,
        undoQueue: UndoQueue,
        onUndone: @escaping @MainActor @Sendable (SubscriptionSenderGroup) -> Void = { _ in }
    ) async -> Bool {
        guard let scope = SubscriptionsArchiveScope(folders: folders, capabilities: backend.capabilities) else {
            return false
        }
        let archiveFolder = scope.archiveFolder
        let byFolder = Dictionary(grouping: group.headers, by: \.folderID)
            .filter { !scope.isArchived(folderID: $0.key) }
            .sorted { $0.key < $1.key }
        guard !byFolder.isEmpty else { return true }

        var receipts: [MailMoveUndo?] = []
        var allSucceeded = true
        let lease = undoQueue.beginMutation()
        defer { undoQueue.endMutation(lease) }

        for (folderID, folderHeaders) in byFolder {
            let sourceFolder = folders.first { $0.id == folderID }
                ?? Folder(id: folderID, name: folderID, role: .custom)
            do {
                let receipt = try await backend.moveWithUndo(
                    messageIDs: folderHeaders.map(\.id),
                    from: sourceFolder,
                    to: archiveFolder,
                    sourceID: group.sourceID
                )
                receipts.append(receipt)
            } catch {
                allSucceeded = false
                // Some of them moved without an Undo receipt.
                if error is PartialMutationError { receipts.append(nil) }
            }
        }

        // Preserve every folder's optional receipt so `MailMoveUndoRegistration`
        // suppresses partial Undo if any completed move lacks an Undo receipt.
        if !receipts.isEmpty {
            let description = String(localized: "Archived", bundle: .module)
            let restoredIDs = RestoredMessageIDs()
            var actions: [UndoableMutation?] = receipts.map { receipt in
                receipt.map { receipt in
                    UndoableMutation(description: description) { try await restoredIDs.add(receipt.restore()) }
                }
            }
            actions.append(UndoableMutation(description: description) {
                await onUndone(group.remapped(using: restoredIDs.idMap))
            })
            undoQueue.registerBatch(actions, description: description, lease: lease)
        }
        return allSucceeded
    }
}

/// Sidebar destination listing every locally detected newsletter/subscription
/// sender with confirmed Unsubscribe and undoable Archive all (#295).
struct SubscriptionsView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 36
    private static let senderWidth: CGFloat = 280
    #else
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 30
    private static let senderWidth: CGFloat = 190
    #endif

    let refreshKey: Int
    let load: () async -> [SubscriptionSenderGroup]
    let canArchive: (SubscriptionSenderGroup) -> Bool
    let onArchiveAll: (SubscriptionSenderGroup) async -> Bool
    let onConfirmedUnsubscribe: (SubscriptionSenderGroup, ListUnsubscribeMethod) -> Void
    let onSelectMessage: (MailSourceID, MessageHeader) -> Void

    @State private var groups: [SubscriptionSenderGroup] = []
    @State private var isLoading = false
    @State private var pendingConfirmationGroup: SubscriptionSenderGroup?
    @State private var archiveErrorGroupID: String?

    init(
        refreshKey: Int,
        load: @escaping () async -> [SubscriptionSenderGroup],
        canArchive: @escaping (SubscriptionSenderGroup) -> Bool,
        onArchiveAll: @escaping (SubscriptionSenderGroup) async -> Bool,
        onConfirmedUnsubscribe: @escaping (SubscriptionSenderGroup, ListUnsubscribeMethod) -> Void,
        onSelectMessage: @escaping (MailSourceID, MessageHeader) -> Void,
        preloaded: [SubscriptionSenderGroup]? = nil
    ) {
        self.refreshKey = refreshKey
        self.load = load
        self.canArchive = canArchive
        self.onArchiveAll = onArchiveAll
        self.onConfirmedUnsubscribe = onConfirmedUnsubscribe
        self.onSelectMessage = onSelectMessage
        _groups = State(initialValue: preloaded ?? [])
    }

    var body: some View {
        Group {
            if isLoading, groups.isEmpty {
                BrevSkeletonList(rowCount: 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(theme.bgPrimary.color)
        .task(id: refreshKey) {
            if groups.isEmpty { isLoading = true }
            let loaded = await load()
            guard !Task.isCancelled else { return }
            groups = loaded
            isLoading = false
        }
        .unsubscribeAlert(for: $pendingConfirmationGroup, question: \.unsubscribeQuestion) { group, method in
            onConfirmedUnsubscribe(group, method)
        }
    }

    #if os(macOS)
    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(groups) { group in
                    row(for: group)
                        .padding(.horizontal, BrevSpacing.lg)
                        .overlay(alignment: .bottom) {
                            BrevHairline(BrevSeparator.color(for: theme))
                        }
                        .contextMenu { menu(for: group) }
                }
            }
            // Under the page's title, with the buttons near the sender they
            // belong to in a wide window.
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
    }
    #else
    private var list: some View {
        List(groups) { group in
            row(for: group)
                .listRowBackground(theme.bgPrimary.color)
                .listRowSeparatorTint(theme.separator.color)
                .listRowInsets(EdgeInsets(top: 0, leading: BrevSpacing.md, bottom: 0, trailing: BrevSpacing.xs))
                // Lines start under the names, and none is needed under the bar.
                .alignmentGuide(.listRowSeparatorLeading) { _ in avatarSize + BrevSpacing.md }
                .listRowSeparator(group.id == groups.first?.id ? .hidden : .automatic, edges: .top)
                .swipeActions(edge: .trailing) {
                    if canArchive(group) {
                        Button { archiveAll(group) } label: {
                            Label(String(localized: "Archive All", bundle: .module), systemImage: "archivebox")
                        }
                        .tint(theme.accent.color)
                    }
                }
                .contextMenu { menu(for: group) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
    #endif

    /// The dots say that a question follows.
    private static var unsubscribeTitle: String {
        String(localized: "unsubscribe.action", defaultValue: "Unsubscribe…", bundle: .module)
    }

    @ViewBuilder
    private func menu(for group: SubscriptionSenderGroup) -> some View {
        Button { pendingConfirmationGroup = group } label: {
            Label(Self.unsubscribeTitle, systemImage: "hand.raised")
        }
        .disabled(group.unsubscribeOptions.methods.isEmpty)
        if canArchive(group) {
            Button { archiveAll(group) } label: {
                Label(String(localized: "Archive All", bundle: .module), systemImage: "archivebox")
            }
        }
    }

    private var emptyState: some View {
        BrevEmptyState(
            title: String(localized: "No subscriptions found", bundle: .module),
            message: String(
                localized: "Newsletters you can unsubscribe from appear here once their mail is on this device.",
                bundle: .module
            ),
            systemImage: "newspaper"
        )
    }

    private func row(for group: SubscriptionSenderGroup) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            ViewThatFits(in: .horizontal) {
                // The same width for every name, so all rows get the same layout.
                HStack(spacing: BrevSpacing.md) {
                    sender(for: group)
                        .frame(minWidth: Self.senderWidth, idealWidth: Self.senderWidth, maxWidth: .infinity)
                    actions(for: group)
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    sender(for: group)
                    actions(for: group)
                    #if os(macOS)
                        .padding(.leading, avatarSize + BrevSpacing.md)
                    #else
                        // The title, not the button's edge, lines up with the name.
                        .padding(.leading, avatarSize)
                    #endif
                }
            }
            if archiveErrorGroupID == group.id {
                Text("Couldn't archive all messages from this sender.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, avatarSize + BrevSpacing.md)
            }
        }
        #if os(macOS)
        .padding(.vertical, BrevSpacing.md)
        #else
        .padding(.vertical, BrevSpacing.sm)
        #endif
    }

    private func sender(for group: SubscriptionSenderGroup) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.md) {
            Text(verbatim: InitialsAvatar.initials(displayName: group.senderName, email: group.senderEmail))
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: avatarSize, height: avatarSize)
                .background(Circle().fill(theme.bgTertiary.color))
                .accessibilityHidden(true)

            Button {
                if let latest = group.headers.first {
                    onSelectMessage(group.sourceID, latest)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: group.senderName)
                        .brevFont(.body, desktopSize: 15)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(verbatim: subtitle(for: group))
                        .brevFont(.footnote, desktopSize: 13)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// Unsubscribing is what the page is for. Archiving stays beside it on the
    /// Mac as a quiet symbol; iPhone and iPad have it as a swipe and in the menu.
    private func actions(for group: SubscriptionSenderGroup) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            #if os(macOS)
            BrevButton(verbatim: Self.unsubscribeTitle, style: .secondary, size: .compact) {
                pendingConfirmationGroup = group
            }
            .fixedSize()
            .disabled(group.unsubscribeOptions.methods.isEmpty)
            if canArchive(group) {
                BrevIconButton(
                    systemName: "archivebox",
                    verbatimLabel: String(localized: "Archive all from \(group.senderName)", bundle: .module),
                    macHitSize: 26
                ) {
                    archiveAll(group)
                }
            }
            #else
            BrevButton(verbatim: Self.unsubscribeTitle, style: .tertiary, size: .compact) {
                pendingConfirmationGroup = group
            }
            .fixedSize()
            .disabled(group.unsubscribeOptions.methods.isEmpty)
            #endif
        }
    }

    private func archiveAll(_ group: SubscriptionSenderGroup) {
        Task {
            archiveErrorGroupID = nil
            let succeeded = await onArchiveAll(group)
            if succeeded {
                groups.removeAll { $0.id == group.id }
            } else {
                archiveErrorGroupID = group.id
                let reloaded = await load()
                guard !Task.isCancelled else { return }
                groups = reloaded
            }
        }
    }

    private func subtitle(for group: SubscriptionSenderGroup) -> String {
        let countText = String(
            format: String(localized: "%lld messages", bundle: .module, locale: locale),
            locale: locale,
            Int64(group.messageCount)
        )
        let dateText = group.lastReceived.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        return "\(countText) · \(dateText)"
    }
}
