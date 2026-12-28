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

    /// Confirmation presentation describing the exact unsubscribe action before execution.
    var primaryUnsubscribeAction: MessageListUnsubscribeActionPresentation? {
        MessageListUnsubscribePresentation.resolve(options: unsubscribeOptions)?.actions.first
    }

    /// Plain-language explanation of what confirming Unsubscribe will do.
    var confirmationSummary: String? {
        guard let action = primaryUnsubscribeAction else { return nil }
        switch action.method {
        case .https(let url, _):
            let host = url.host ?? url.absoluteString
            // Brev opens HTTPS unsubscribe targets in the user's browser rather
            // than issuing an automatic background POST (ADR-0006).
            return String(
                format: String(
                    localized: "Brev will open %@ in your browser. The site may learn your IP address and request time.",
                    bundle: .module
                ),
                host
            )
        case .mailto(let url):
            let target = url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            return String(
                format: String(
                    localized: "Brev will open an unsubscribe email draft addressed to %@. Nothing is sent until you press Send.",
                    bundle: .module
                ),
                target
            )
        }
    }
}

/// Builds the Subscriptions catalog strictly from locally cached headers and
/// cached `List-Unsubscribe` metadata — never fetches from the network (#295, ADR-0006).
enum SubscriptionsCatalogBuilder {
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
        .sorted { lhs, rhs in
            if lhs.lastReceived != rhs.lastReceived { return lhs.lastReceived > rhs.lastReceived }
            return lhs.senderName.localizedCaseInsensitiveCompare(rhs.senderName) == .orderedAscending
        }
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
    /// every folder move succeeds without error (#295).
    @MainActor
    @discardableResult
    static func archiveAllMessages(
        in group: SubscriptionSenderGroup,
        folders: [Folder],
        backend: any MailBackend,
        undoQueue: UndoQueue
    ) async -> Bool {
        guard let archiveFolder = MailArchiveFolderPolicy.resolve(
            in: folders,
            capabilities: backend.capabilities
        ) else {
            return false
        }
        let byFolder = Dictionary(grouping: group.headers, by: \.folderID)
            .filter { $0.key != archiveFolder.id }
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
            }
        }

        // Preserve every folder's optional receipt so `MailMoveUndoRegistration`
        // suppresses partial Undo if any completed move lacks an Undo receipt.
        if !receipts.isEmpty {
            undoQueue.registerMoves(
                receipts,
                description: String(localized: "Archived", bundle: .module),
                lease: lease
            )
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
    #else
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 30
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
        .alert(
            pendingConfirmationGroup?.primaryUnsubscribeAction?.confirmationTitle
                ?? String(localized: "Unsubscribe", bundle: .module),
            isPresented: Binding(
                get: { pendingConfirmationGroup != nil },
                set: { if !$0 { pendingConfirmationGroup = nil } }
            )
        ) {
            if let group = pendingConfirmationGroup,
               let action = group.primaryUnsubscribeAction {
                Button(action.confirmButtonTitle, role: .destructive) {
                    pendingConfirmationGroup = nil
                    onConfirmedUnsubscribe(group, action.method)
                }
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                pendingConfirmationGroup = nil
            }
        } message: {
            if let summary = pendingConfirmationGroup?.confirmationSummary {
                Text(verbatim: summary)
            }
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
                            Rectangle()
                                .fill(BrevSeparator.color(for: theme))
                                .frame(height: 0.5)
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
                .listRowInsets(EdgeInsets(top: 0, leading: BrevSpacing.md, bottom: 0, trailing: BrevSpacing.md))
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
        .disabled(group.primaryUnsubscribeAction == nil)
        if canArchive(group) {
            Button { archiveAll(group) } label: {
                Label(String(localized: "Archive All", bundle: .module), systemImage: "archivebox")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: BrevSpacing.sm) {
            Image(systemName: "newspaper")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            Text("No subscriptions found", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Newsletters you can unsubscribe from appear here once their mail is on this device.", bundle: .module)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(BrevSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(for group: SubscriptionSenderGroup) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.md) {
                    sender(for: group).frame(minWidth: 280)
                    actions(for: group)
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    sender(for: group)
                    actions(for: group)
                        .padding(.leading, avatarSize + BrevSpacing.md)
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
        .padding(.vertical, BrevSpacing.xs)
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
            .disabled(group.primaryUnsubscribeAction == nil)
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
            Button { pendingConfirmationGroup = group } label: {
                Text(verbatim: Self.unsubscribeTitle)
                    .brevFont(.subheadline)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.bordered)
            .frame(minHeight: BrevHitTarget.minimum)
            .disabled(group.primaryUnsubscribeAction == nil)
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
