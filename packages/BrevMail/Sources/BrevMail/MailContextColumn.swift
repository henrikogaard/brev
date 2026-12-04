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

import BrevAI
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

#if os(macOS)
import AppKit

/// Trailing AI Sidebar inspector: sender facts above a mailbox chat shell.
struct MailContextColumn: View {
    @Environment(\.brevTheme) private var theme

    var selectedHeader: MessageHeader?
    var sourceID: MailSourceID?
    var backend: (any MailBackend)?
    var aiBackend: (any AIBackend)?
    var actionFolders: [Folder] = []
    var focusedFolder: Folder?
    var actionSourceScope: MailboxActionAgentSourceScope = .currentMailbox
    var executeAction: MailboxChatActionExecute?
    var folderNameByID: [String: String] = [:]
    var composeActions = MailComposePresentationActions(
        isBlocked: true,
        newMessage: {},
        reply: { _ in },
        replyAll: { _ in },
        forward: { _ in }
    )
    var onOpenMessage: (SenderContextRecentItem) -> Void = { _ in }
    var onShowAllFromSender: (String) -> Void = { _ in }
    var onOpenSettings: (() -> Void)?
    /// Shared contact-cache actions for the sender panel (#10).
    var contactActions: MailSenderContactActions?

    @State private var senderPanelState: SenderContextPanelState = .idle
    @State private var senderLoadGeneration = 0
    @State private var lastSenderSelectionChangeAt: Date?
    // Scene-scoped so each mail window keeps its own tab.
    @SceneStorage("mail.context.tab")
    private var selectedTab = MailContextColumnTab.sender
    private let senderContextCache = SenderContextSnapshotCache.shared

    var body: some View {
        // No title row. The column labelled itself "AI Sidebar" directly under a
        // toolbar button whose own label is "AI Sidebar", on a surface that is
        // visibly a sidebar — macOS inspectors do not title themselves. Dropping
        // it also takes the rule that had to sit under it, and gives the sender
        // block the top of the column.
        //
        // Sender and Mailbox chat are tabs rather than a split (#405): each gets
        // the full height, and the chat no longer starts in a sliver under a
        // long sender history.
        VStack(spacing: 0) {
            MailContextTabBar(selection: $selectedTab)
            // The GeometryReader hands each tab an exact size. Without it the chat's
            // scope chips (`ViewThatFits` over fixed-size chips) report their
            // ideal width up to the inspector's split view, and AppKit loops
            // on constraint updates until it throws.
            GeometryReader { geometry in
                selectedTabContent
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        // Keep SwiftUI's native full-height inspector layout so AppKit gives
        // the inspector its own toolbar section instead of letting reader
        // message actions cross the inspector's leading divider.
        .background(theme.bgSecondary.color.ignoresSafeArea())
        .accessibilityLabel(MailContextColumnVisibility.toolbarLabel)
        .task(id: senderLoadTaskID) {
            await loadSenderContext()
        }
    }

    /// Both tabs stay mounted and the inactive one is hidden, so switching to
    /// Sender keeps the chat's conversation, draft and pending confirmations
    /// (its controller lives in the panel's state).
    private var selectedTabContent: some View {
        ZStack {
            tabPane(.sender) {
                SenderContextPanel(
                    state: effectiveSenderPanelState,
                    sourceID: sourceID,
                    composeActions: composeActions,
                    onOpenMessage: onOpenMessage,
                    onShowAllFromSender: onShowAllFromSender,
                    contactActions: contactActions
                )
            }
            tabPane(.chat) {
                if aiBackend != nil {
                    MailboxChatPanel(
                        scope: mailboxChatScope,
                        sourceID: sourceID,
                        senderDisplayName: resolvedSenderDisplayName,
                        aiBackend: aiBackend,
                        actionFolders: actionFolders,
                        focusedFolder: focusedFolder,
                        focusedFolderDisplayName: focusedFolder.flatMap { folderNameByID[$0.id] },
                        actionSourceScope: actionSourceScope,
                        executeAction: executeAction,
                        search: mailboxChatSearch,
                        onOpenCitation: { citation in
                            onOpenMessage(citation.recentItem)
                        },
                        onOpenSettings: onOpenSettings
                    )
                } else {
                    unconfiguredChatState
                }
            }
        }
    }

    private func tabPane<Content: View>(
        _ tab: MailContextColumnTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isSelected = selectedTab == tab
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
    }

    /// The Mailbox chat tab before an AI provider is set up: a centred empty
    /// state like the Sender tab's, with setup as its one action (#405).
    private var unconfiguredChatState: some View {
        ContentUnavailableView {
            Label {
                Text("Mailbox chat", bundle: .module)
            } icon: {
                Image(systemName: "sparkles")
            }
            .foregroundStyle(theme.textPrimary.color)
        } description: {
            Text("Mailbox chat needs an AI provider for this account.", bundle: .module)
                .foregroundStyle(theme.textSecondary.color)
        } actions: {
            if let onOpenSettings {
                Button(String(localized: "Set Up Provider…", bundle: .module)) {
                    onOpenSettings()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var senderLoadTaskID: String {
        [
            selectedHeader?.id ?? "none",
            sourceID?.accountID ?? "no-account",
            sourceID?.mailboxID ?? "no-mailbox",
        ]
        .joined(separator: "|")
    }

    private var effectiveSenderPanelState: SenderContextPanelState {
        guard let selectedHeader else { return .idle }
        if senderPanelState.header?.id == selectedHeader.id {
            return senderPanelState
        }
        if let cacheKey = senderCacheKey(for: selectedHeader),
           let cached = senderContextCache.cachedValueSynchronously(for: cacheKey) {
            return .loaded(selectedHeader, cached.replacingSelectedIdentity(selectedHeader))
        }
        return .loading(selectedHeader)
    }

    private func senderCacheKey(for header: MessageHeader) -> SenderContextCacheKey? {
        guard let backend else { return nil }
        let cacheSourceID = sourceID ?? MailSourceID(
            accountID: backend.account.id,
            mailboxID: backend.account.id
        )
        return SenderContextCacheKey(
            sourceID: cacheSourceID,
            senderEmail: header.from.email
        )
    }

    private var resolvedSenderDisplayName: String? {
        if case .loaded(_, let snapshot) = effectiveSenderPanelState {
            let candidate = snapshot.identity.contactDisplayName ?? snapshot.identity.displayName
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               candidate.caseInsensitiveCompare(snapshot.identity.email) != .orderedSame {
                return candidate
            }
        }
        return selectedHeader?.from.name
    }

    private var mailboxChatScope: MailboxChatScope {
        MailContextColumnScopePolicy.chatScope(
            selectedHeader: selectedHeader,
            focusedFolder: focusedFolder
        )
    }

    private var mailboxChatSearch: MailboxChatSearch {
        let capturedBackend = backend
        return { query, sourceID in
            guard let capturedBackend else {
                throw MailBackendError.notConnected
            }
            if let sourceID {
                return try await capturedBackend.search(query, sourceID: sourceID)
            }
            return try await capturedBackend.search(query)
        }
    }

    @MainActor
    private func loadSenderContext() async {
        guard let selectedHeader else {
            senderPanelState = .idle
            return
        }
        guard let backend else {
            senderPanelState = .failed(
                selectedHeader,
                String(localized: "No backend is available for the current selection.", bundle: .module)
            )
            return
        }

        let cacheSourceID = sourceID ?? MailSourceID(
            accountID: backend.account.id,
            mailboxID: backend.account.id
        )
        let cacheKey = SenderContextCacheKey(
            sourceID: cacheSourceID,
            senderEmail: selectedHeader.from.email
        )
        if let cached = await senderContextCache.value(for: cacheKey) {
            senderPanelState = .loaded(
                selectedHeader,
                cached.replacingSelectedIdentity(selectedHeader)
            )
            return
        }

        let now = Date()
        let shouldDebounce = MailContextSenderLoadPolicy.shouldDebounce(
            since: lastSenderSelectionChangeAt,
            now: now
        )
        lastSenderSelectionChangeAt = now

        senderLoadGeneration += 1
        let generation = senderLoadGeneration
        senderPanelState = .loading(selectedHeader)

        if shouldDebounce {
            do {
                try await Task.sleep(nanoseconds: MailContextSenderLoadPolicy.debounceNanoseconds)
                try Task.checkCancellation()
            } catch {
                return
            }
        }

        let loader = SenderContextLoader(folderNameByID: folderNameByID)
        let loadTask = Task.detached(priority: .utility) {
            await loader.load(
                selected: selectedHeader,
                sourceID: sourceID,
                backend: backend
            )
        }
        let result = await withTaskCancellationHandler {
            await loadTask.value
        } onCancel: {
            loadTask.cancel()
        }

        guard !Task.isCancelled, generation == senderLoadGeneration else { return }

        if case .success(let snapshot) = result {
            await senderContextCache.insert(snapshot, for: cacheKey)
        }

        senderPanelState = SenderContextPanelStatePolicy.state(
            for: selectedHeader,
            result: result
        )
    }
}

/// The two halves of the AI Sidebar (#405).
enum MailContextColumnTab: String, CaseIterable, Sendable {
    case sender
    case chat

    var title: String {
        switch self {
        case .sender: String(localized: "Sender", bundle: .module)
        case .chat: String(localized: "Mailbox chat", bundle: .module)
        }
    }
}

/// Text tabs with an underline, in the column's own type rather than a
/// system segmented control (#405).
struct MailContextTabBar: View {
    @Environment(\.brevTheme) private var theme
    @Binding var selection: MailContextColumnTab

    var body: some View {
        HStack(spacing: BrevSpacing.lg) {
            ForEach(MailContextColumnTab.allCases, id: \.self) { tab in
                let isSelected = selection == tab
                Button {
                    selection = tab
                } label: {
                    Text(verbatim: tab.title)
                        .brevFont(.subheadline)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? theme.textPrimary.color : theme.textSecondary.color)
                        .padding(.vertical, BrevSpacing.sm)
                        .overlay(alignment: .bottom) {
                            Capsule()
                                .fill(isSelected ? theme.textPrimary.color : Color.clear)
                                .frame(height: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BrevSpacing.md)
        .overlay(alignment: .bottom) { MailContextDivider() }
        .accessibilityElement(children: .contain)
    }
}

/// Sizing rules for the AI Sidebar's own width.
///
/// The column shipped at a fixed 320pt with no way to change it, while every
/// other column in the window is draggable. Its bounds are the same ones
/// `MailPaneColumnWidthPolicy.mailContext` already declares.
enum MailContextColumnWidthPolicy {
    static let resizeHandleWidth: CGFloat = 6
    static let grabberHeight: CGFloat = 32
    static let keyboardAdjustment: CGFloat = 40

    /// Clamps a preferred width to the column's declared bounds.
    static func width(preferred: CGFloat, bounds: MailPaneColumnWidth) -> CGFloat {
        min(max(preferred, bounds.minimum), bounds.maximum)
    }

    /// A drag on the leading edge widens the column as the pointer moves left,
    /// so the translation is subtracted rather than added.
    static func width(
        dragStartWidth: CGFloat,
        translation: CGFloat,
        bounds: MailPaneColumnWidth
    ) -> CGFloat {
        width(preferred: dragStartWidth - translation, bounds: bounds)
    }
}

/// Uses successive pointer positions so reversing after a size clamp has no dead zone.
struct MailContextColumnResizeState {
    private(set) var width: CGFloat?
    private var previousPointerX: CGFloat?

    mutating func update(pointerX: CGFloat, startX: CGFloat, initialWidth: CGFloat, bounds: MailPaneColumnWidth) {
        let delta = pointerX - (previousPointerX ?? startX)
        width = MailContextColumnWidthPolicy.width(dragStartWidth: width ?? initialWidth,
                                                   translation: delta, bounds: bounds)
        previousPointerX = pointerX
    }

    mutating func finish() -> CGFloat? {
        let finalWidth = width
        self = Self()
        return finalWidth
    }
}

/// The boundary between the reader and the AI Sidebar.
///
/// An explicit hairline in the theme's separator colour rather than SwiftUI's
/// `Divider()`. Inside an `HStack` that drew a washed-out vertical bar whose
/// weight did not match any other edge in the window, so the column read as a
/// strip pasted over the reader instead of a column of the window. The edge
/// carries the boundary together with the column's own sidebar material — the
/// material is what makes it legible as a sidebar; the hairline just resolves
/// it crisply.
struct MailContextColumnEdge: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(BrevSeparator.color(for: theme, opacity: BrevSeparator.edgeOpacity))
            .frame(width: 1 / max(displayScale, 1))
            .frame(width: MailContextColumnWidthPolicy.resizeHandleWidth)
            // The six-point hit target must own its backdrop. A transparent
            // gutter exposed AppKit's window backing as a full-height white bar.
            .background(BrevWindowSurfaceBackground(role: .sidebar))
            .accessibilityHidden(true)
    }
}

enum SenderContextPanelStatePolicy {
    static func state(
        for selectedHeader: MessageHeader,
        result: Result<SenderContextSnapshot, any Error>
    ) -> SenderContextPanelState {
        switch result {
        case .success(let snapshot):
            if (snapshot.messageCount ?? snapshot.recent.count) == 0 {
                return .empty(selectedHeader)
            }
            return .loaded(selectedHeader, snapshot)
        case .failure(let error):
            let message = error.localizedDescription.isEmpty
                ? String(localized: "Unknown error.", bundle: .module)
                : error.localizedDescription
            return .failed(selectedHeader, message)
        }
    }
}

/// Applies the macOS AI Sidebar as an in-window trailing column.
struct MailContextInspectorModifier: ViewModifier {
    @Binding var isPresented: Bool
    let platform: MailPanePlatform
    let selectedHeader: MessageHeader?
    let sourceID: MailSourceID?
    let backend: (any MailBackend)?
    let aiBackend: (any AIBackend)?
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let actionSourceScope: MailboxActionAgentSourceScope
    let executeAction: MailboxChatActionExecute?
    let folderNameByID: [String: String]
    let composeActions: MailComposePresentationActions
    let onOpenMessage: (SenderContextRecentItem) -> Void
    let onShowAllFromSender: (String) -> Void
    var onOpenSettings: (() -> Void)?
    var contactActions: MailSenderContactActions?

    @ViewBuilder
    private var toggleButton: some View {
        let title = isPresented
            ? String(localized: "Hide AI Sidebar", bundle: .module)
            : String(localized: "AI Sidebar", bundle: .module)
        return Button {
            isPresented.toggle()
        } label: {
            Label(title, systemImage: MailContextColumnVisibility.toolbarSymbolName)
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isPresented
            ? String(localized: "Shown", bundle: .module)
            : String(localized: "Hidden", bundle: .module))
        .help(title)
    }

    func body(content: Content) -> some View {
        let columnExecuteAction: MailboxChatActionExecute? = executeAction.map { executeAction in
            { @Sendable [executeAction] plan in
                try await executeAction(plan)
            }
        }

        if platform == .macOS, let width = MailPaneColumnWidthPolicy.mailContext(platform: platform) {
            content
                .inspector(isPresented: $isPresented) {
                    MailContextColumn(
                        selectedHeader: selectedHeader,
                        sourceID: sourceID,
                        backend: backend,
                        aiBackend: aiBackend,
                        actionFolders: actionFolders,
                        focusedFolder: focusedFolder,
                        actionSourceScope: actionSourceScope,
                        executeAction: columnExecuteAction,
                        folderNameByID: folderNameByID,
                        composeActions: composeActions,
                        onOpenMessage: onOpenMessage,
                        onShowAllFromSender: onShowAllFromSender,
                        onOpenSettings: onOpenSettings,
                        contactActions: contactActions
                    )
                    .inspectorColumnWidth(
                        min: width.minimum,
                        ideal: width.ideal,
                        max: width.maximum
                    )
                    .brevMailFallbackToolbar {
                        #if compiler(>=6.2)
                        if #available(macOS 26.0, *) {
                            ToolbarSpacer(.flexible, placement: .primaryAction)
                        }
                        #endif
                        // Flat like the reader actions beside it (#405).
                        #if compiler(>=6.2)
                        if #available(macOS 26.0, *) {
                            ToolbarItem(placement: .primaryAction) {
                                toggleButton
                            }
                            .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .primaryAction) {
                                toggleButton
                            }
                        }
                        #else
                        ToolbarItem(placement: .primaryAction) {
                            toggleButton
                        }
                        #endif
                    }
                }
        } else {
            content
        }
    }
}
#endif
