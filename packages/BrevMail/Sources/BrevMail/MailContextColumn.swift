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
import BrevSettings
import BrevThemes
import SwiftUI

#if os(macOS)
import AppKit

extension EnvironmentValues {
    @Entry var inspectorChat: MailboxChatController?
}

/// Keep one conversation above the replaceable split-view layouts. Only the panel
/// observes transcript updates, so streaming an answer never invalidates the whole window.
struct MailInspectorChatSession: ViewModifier {
    struct Route: Equatable {
        let sourceID: MailSourceID?
        let provider: String?
        let revision: Int
    }

    let route: Route
    @State private var chat = MailboxChatController(
        scope: .account, sourceID: nil, aiBackend: nil, search: { _, _ in [] }
    )

    func body(content: Content) -> some View {
        content.environment(\.inspectorChat, chat)
            .onChange(of: route) {
                // The panel's configuration task doesn't run while the inspector is hidden.
                chat.discardIfRouteChanged(sourceID: route.sourceID, provider: route.provider, revision: route.revision)
            }
    }
}

/// Window-local draft text survives transitions between Mail layouts.
struct MailContextDrafts {
    private var drafts: [MailSourceID?: String] = [:]

    subscript(sourceID: MailSourceID?) -> String {
        get { drafts[sourceID] ?? "" }
        set { drafts[sourceID] = newValue.isEmpty ? nil : newValue }
    }
}

/// Trailing AI Sidebar inspector: sender facts above a mailbox chat shell.
struct MailContextColumn: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.inspectorChat) private var inspectorChat

    var selectedHeader: MessageHeader?
    var sourceID: MailSourceID?
    var backend: (any MailBackend)?
    var aiBackend: (any AIBackend)?
    var aiRouteRevision = 0
    var actionFolders: [Folder] = []
    var focusedFolder: Folder?
    var actionSourceScope: MailboxActionAgentSourceScope = .currentMailbox
    var executeAction: MailboxChatActionExecute?
    var toolRuntime: MailboxToolRuntime?
    var memoryStore: AgentMemoryStore?
    var undoQueue: UndoQueue?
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
    var onOpenCalendar: (() -> Void)?
    var onOpenContacts: (() -> Void)?
    var onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?
    /// Set by a host that shows the tabs in its own toolbar (the inspector);
    /// nil draws them at the top of the column.
    var tabSelection: Binding<MailContextColumnTab>?
    var usesInlineTabs = false
    var chatDraft: Binding<String>?

    @State private var inlineTab = MailContextColumnTab.sender
    @State private var hasMountedChat = false
    @State private var chatSelectedHeader: MessageHeader?

    private var activeTab: Binding<MailContextColumnTab> {
        tabSelection ?? $inlineTab
    }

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
            if usesInlineTabs || tabSelection == nil {
                MailContextTabBar(selection: activeTab)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.xs)
            }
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
        // message actions cross the inspector's leading divider. The surface is
        // the mailbox sidebar's (#405): an opaque bgSecondary made this the
        // brightest pane in the window, even over the toolbar band.
        .brevMacSidebarPaneSurface()
        .overlay(alignment: .leading) { MailContextColumnLeadingEdge() }
        // Without an element of its own, the label would replace the name of everything in the column.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MailContextColumnVisibility.toolbarLabel)
        .onChange(of: activeTab.wrappedValue, initial: true) { oldTab, tab in
            if tab == .chat {
                if !hasMountedChat { hasMountedChat = true }
                if chatSelectedHeader != selectedHeader { chatSelectedHeader = selectedHeader }
            } else if oldTab == .chat, chatSelectedHeader != selectedHeader {
                chatSelectedHeader = selectedHeader
            }
        }
        .onChange(of: selectedHeader) { _, header in
            if activeTab.wrappedValue == .chat, chatSelectedHeader != header {
                chatSelectedHeader = header
            }
        }
    }

    /// Mount Mailbox chat lazily once visited and keep it alive so switching
    /// back to Sender preserves the field and scroll state without updating
    /// the hidden chat panel on every arrow-key selection step (#269).
    private var selectedTabContent: some View {
        let isChatSelected = activeTab.wrappedValue == .chat
        let effectiveChatHeader = isChatSelected ? selectedHeader : chatSelectedHeader
        return ZStack {
            tabPane(.sender) {
                SenderContextTabPane(
                    selectedHeader: selectedHeader,
                    sourceID: sourceID,
                    backend: backend,
                    folderNameByID: folderNameByID,
                    composeActions: composeActions,
                    onOpenMessage: onOpenMessage,
                    onShowAllFromSender: onShowAllFromSender,
                    contactActions: contactActions,
                    onOpenCalendar: onOpenCalendar,
                    onOpenContacts: onOpenContacts,
                    onOpenChat: { activeTab.wrappedValue = .chat }
                )
            }
            tabPane(.chat) {
                if hasMountedChat || isChatSelected {
                    if aiBackend != nil {
                        MailboxChatPanel(
                            scope: MailContextColumnScopePolicy.chatScope(
                                selectedHeader: effectiveChatHeader,
                                focusedFolder: focusedFolder
                            ),
                            draft: chatDraft,
                            sharedController: inspectorChat,
                            sourceID: sourceID,
                            senderDisplayName: resolvedSenderDisplayName(for: effectiveChatHeader),
                            aiBackend: aiBackend,
                            aiRouteRevision: aiRouteRevision,
                            actionFolders: actionFolders,
                            focusedFolder: focusedFolder,
                            focusedFolderDisplayName: focusedFolder.flatMap { folderNameByID[$0.id] },
                            actionSourceScope: actionSourceScope,
                            executeAction: executeAction,
                            toolRuntime: toolRuntime,
                            memoryStore: memoryStore,
                            activeContext: MailboxAgentActiveContext(
                                accountID: sourceID?.accountID,
                                sourceID: sourceID,
                                selectedMessageID: effectiveChatHeader?.id,
                                selectedThreadID: effectiveChatHeader?.threadID,
                                selectedSenderName: effectiveChatHeader?.from.name,
                                selectedSenderEmail: effectiveChatHeader?.from.email,
                                selectedFolderID: focusedFolder?.id,
                                selectedFolderName: focusedFolder?.name
                            ),
                            undoQueue: undoQueue,
                            search: mailboxChatSearch,
                            onOpenCitation: { citation in
                                onOpenMessage(citation.recentItem)
                            },
                            onOpenSettings: onOpenSettings,
                            onScheduleFollowUpReminder: onScheduleFollowUpReminder
                        )
                    } else {
                        unconfiguredChatState
                    }
                } else {
                    Color.clear
                }
            }
        }
    }

    private func tabPane<Content: View>(
        _ tab: MailContextColumnTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isSelected = activeTab.wrappedValue == tab
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
    }

    /// The Mailbox chat tab before an AI provider is set up: what is missing
    /// and the one action that fixes it (#405). The tab above already names
    /// the panel, so the state does not repeat "Mailbox chat" as a title.
    private var unconfiguredChatState: some View {
        VStack(spacing: BrevSpacing.md) {
            Image(systemName: "sparkles")
                .brevFont(.largeTitle)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            Text("Mailbox chat needs an AI provider for this account.", bundle: .module)
                .brevFont(.body)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let onOpenSettings {
                BrevButton(verbatim: String(localized: "Set Up Provider…", bundle: .module)) {
                    onOpenSettings()
                }
            }
        }
        .padding(.horizontal, BrevSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func resolvedSenderDisplayName(for header: MessageHeader?) -> String? {
        if let header,
           let cacheKey = senderCacheKey(for: header),
           let cached = SenderContextSnapshotCache.shared.cachedValueSynchronously(for: cacheKey) {
            let candidate = cached.identity.contactDisplayName ?? cached.identity.displayName
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               candidate.caseInsensitiveCompare(cached.identity.email) != .orderedSame {
                return candidate
            }
        }
        return header?.from.name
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
}

/// Non-observed bookkeeping for `SenderContextTabPane` so debounce timestamps,
/// generation counters, and synchronous cache hits do not trigger extra SwiftUI
/// body evaluations (#269).
@MainActor
private final class SenderContextLoadBox {
    var generation = 0
    var lastSelectionChangeAt: Date?
    var cachedRenderState: (headerID: MessageHeader.ID, state: SenderContextPanelState)?
}

/// Owns the Sender tab's async loading state so transitions between `.pending`,
/// `.loading`, and `.loaded` never invalidate `MailContextColumn` or the chat tab (#269).
private struct SenderContextTabPane: View {
    @Environment(\.brevTheme) private var theme

    let selectedHeader: MessageHeader?
    let sourceID: MailSourceID?
    let backend: (any MailBackend)?
    let folderNameByID: [String: String]
    let composeActions: MailComposePresentationActions
    let onOpenMessage: (SenderContextRecentItem) -> Void
    let onShowAllFromSender: (String) -> Void
    var contactActions: MailSenderContactActions?
    var onOpenCalendar: (() -> Void)?
    var onOpenContacts: (() -> Void)?
    let onOpenChat: () -> Void

    @State private var senderPanelState: SenderContextPanelState = .idle
    @State private var loadBox = SenderContextLoadBox()
    private let senderContextCache = SenderContextSnapshotCache.shared

    private static let loadingPlaceholderDelayNanoseconds: UInt64 = 120_000_000

    var body: some View {
        SenderContextPanel(
            state: effectiveSenderPanelState,
            sourceID: sourceID,
            composeActions: composeActions,
            onOpenMessage: onOpenMessage,
            onShowAllFromSender: onShowAllFromSender,
            contactActions: contactActions,
            onOpenCalendar: onOpenCalendar,
            onOpenContacts: onOpenContacts
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            askEntry
        }
        .task(id: senderLoadTaskID) {
            await loadSenderContext()
        }
    }

    /// The foot of the Sender tab: a one-line field, level with the reader's
    /// reply field, that opens Mailbox chat (#405). It gives the column a
    /// bottom edge the way Canary's "Ask me anything" field does, instead of
    /// ending wherever the sender's recent mail runs out.
    private var askEntry: some View {
        let prompt = String(localized: "Ask about your mail", bundle: .module)
        return Button(action: onOpenChat) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: "sparkles")
                    .accessibilityHidden(true)
                Text(verbatim: prompt)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .brevFont(.body)
            .foregroundStyle(theme.textTertiary.color)
            .padding(.horizontal, BrevSpacing.sm)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(theme.bgPrimary.color.opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .stroke(BrevSeparator.color(for: theme, opacity: BrevSeparator.edgeOpacity), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .accessibilityLabel(prompt)
        .accessibilityHint(String(localized: "Opens Mailbox chat", bundle: .module))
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
        if let cachedRender = loadBox.cachedRenderState,
           cachedRender.headerID == selectedHeader.id {
            return cachedRender.state
        }
        if let cacheKey = senderCacheKey(for: selectedHeader),
           let cached = senderContextCache.cachedValueSynchronously(for: cacheKey) {
            let state = SenderContextPanelState.loaded(
                selectedHeader,
                cached.replacingSelectedIdentity(selectedHeader)
            )
            loadBox.cachedRenderState = (selectedHeader.id, state)
            return state
        }
        return .pending(selectedHeader)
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

    @MainActor
    private func loadSenderContext() async {
        guard let selectedHeader else {
            loadBox.cachedRenderState = nil
            if senderPanelState != .idle { senderPanelState = .idle }
            return
        }
        guard let backend else {
            loadBox.cachedRenderState = nil
            let next = SenderContextPanelState.failed(
                selectedHeader,
                String(localized: "No backend is available for the current selection.", bundle: .module)
            )
            if senderPanelState != next { senderPanelState = next }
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
            let next = SenderContextPanelState.loaded(
                selectedHeader,
                cached.replacingSelectedIdentity(selectedHeader)
            )
            // Already rendered synchronously on frame 0; avoid a redundant body pass.
            if loadBox.cachedRenderState?.headerID == selectedHeader.id,
               loadBox.cachedRenderState?.state == next {
                return
            }
            loadBox.cachedRenderState = (selectedHeader.id, next)
            if senderPanelState != next { senderPanelState = next }
            return
        }

        let now = Date()
        let shouldDebounce = MailContextSenderLoadPolicy.shouldDebounce(
            since: loadBox.lastSelectionChangeAt,
            now: now
        )
        loadBox.lastSelectionChangeAt = now

        loadBox.generation += 1
        let generation = loadBox.generation
        loadBox.cachedRenderState = nil

        if shouldDebounce {
            do {
                try await Task.sleep(nanoseconds: MailContextSenderLoadPolicy.debounceNanoseconds)
                try Task.checkCancellation()
            } catch {
                return
            }
        }

        let placeholderTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.loadingPlaceholderDelayNanoseconds)
            guard !Task.isCancelled, loadBox.generation == generation else { return }
            let loading = SenderContextPanelState.loading(selectedHeader)
            if senderPanelState != loading {
                senderPanelState = loading
            }
        }
        defer { placeholderTask.cancel() }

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

        placeholderTask.cancel()
        guard !Task.isCancelled, generation == loadBox.generation else { return }

        if case .success(let snapshot) = result {
            await senderContextCache.insert(snapshot, for: cacheKey)
        }

        let next = SenderContextPanelStatePolicy.state(
            for: selectedHeader,
            result: result
        )
        if senderPanelState != next {
            senderPanelState = next
        }
    }
}

/// The two halves of the AI Sidebar (#405).
enum MailContextColumnTab: String, CaseIterable, Identifiable, Sendable {
    case sender
    case chat

    var id: Self { self }

    var title: String {
        switch self {
        case .sender: String(localized: "Sender", bundle: .module)
        case .chat: String(localized: "Mailbox chat", bundle: .module)
        }
    }
}

/// One control keeps the tab hit areas and selected background aligned.
struct MailContextTabBar: View {
    @Binding var selection: MailContextColumnTab

    var body: some View {
        BrevSegmentedTabs(
            label: MailContextColumnVisibility.toolbarLabel,
            options: MailContextColumnTab.allCases,
            title: \.title,
            selection: $selection,
            style: .inspector
        )
    }
}

/// The hairline between the reader and the AI Sidebar. The list and reader
/// already meet at one; the inspector's edge had only a change of grey (#405).
private struct MailContextColumnLeadingEdge: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            // The interior weight: over the sidebar surface the edge weight
            // came out brighter than the system divider between list and reader.
            .fill(BrevSeparator.color(for: theme, opacity: MailContextSeparator.interiorOpacity))
            .frame(width: 1 / max(displayScale, 1))
            .frame(maxHeight: .infinity)
            .ignoresSafeArea()
            .accessibilityHidden(true)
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
    @Environment(\.brevTheme) private var theme
    @Binding var isPresented: Bool
    @Binding var selectedTab: MailContextColumnTab
    let onToggle: () -> Void
    let platform: MailPanePlatform
    /// Called inside `MailContextColumnHost` so reading the selection invalidates
    /// only the inspector column, not this modifier, the split view, or the
    /// inspector toolbar (#269).
    let selectedHeader: () -> MessageHeader?
    let sourceID: MailSourceID?
    let backend: (any MailBackend)?
    let aiBackend: (any AIBackend)?
    var aiRouteRevision = 0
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
    var onOpenCalendar: (() -> Void)?
    var onOpenContacts: (() -> Void)?
    var showsOverlay = false
    var chatDraft: Binding<String>?
    var onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?
    var toolRuntime: MailboxToolRuntime?
    var memoryStore: AgentMemoryStore?
    var undoQueue: UndoQueue?

    /// The column's own copy of `isPresented`, which changes without animation.
    ///
    /// AppKit animates an inspector by putting every view it wraps into live
    /// resize. In some layouts, such as the reading pane at the bottom, those
    /// views include the message list. Choosing a folder clears the selection,
    /// which hides the column, and can swap the list for its loading or empty
    /// state at the same moment. AppKit then ends the live resize on the
    /// departing list, asks it for rows, and SwiftUI traps in
    /// `-[NSTableView makeRowViewForRow:]`. A change without animation starts no
    /// live resize. Nil only before `onChange(initial:)` first runs; until then
    /// the column follows `isPresented` directly.
    @State private var columnPresentation: Bool?

    /// Shows or hides the column without animation, so AppKit starts no live
    /// resize.
    private func setColumnPresentation(_ presented: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { columnPresentation = presented }
    }

    @ViewBuilder
    private var toggleButton: some View {
        let title = isPresented || showsOverlay
            ? String(localized: "Hide AI Sidebar", bundle: .module)
            : String(localized: "AI Sidebar", bundle: .module)
        return Button(action: onToggle) {
            Label(title, systemImage: MailContextColumnVisibility.toolbarSymbolName)
                .labelStyle(.iconOnly)
                .foregroundStyle(theme.textPrimary.color)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isPresented || showsOverlay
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

        let columnHost = MailContextColumnHost(
            isActive: isPresented || showsOverlay,
            selectedHeader: selectedHeader,
            sourceID: sourceID,
            backend: backend,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            executeAction: columnExecuteAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            undoQueue: undoQueue,
            folderNameByID: folderNameByID,
            composeActions: composeActions,
            onOpenMessage: onOpenMessage,
            onShowAllFromSender: onShowAllFromSender,
            onOpenSettings: onOpenSettings,
            contactActions: contactActions,
            onOpenCalendar: onOpenCalendar,
            onOpenContacts: onOpenContacts,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            // The opt-in AppKit toolbar has no SwiftUI items, so the
            // column draws its own tabs there.
            tabSelection: $selectedTab,
            usesInlineTabs: showsOverlay || BrevMailToolbarRuntime.usesNativeToolbar,
            chatDraft: chatDraft
        )

        if platform == .macOS, let width = MailPaneColumnWidthPolicy.mailContext(platform: platform) {
            content
                .inspector(isPresented: Binding(
                    get: { columnPresentation ?? isPresented },
                    set: { presented in
                        // A close that starts in AppKit, such as dragging the
                        // divider, must not be undone by the stale copy. Keep
                        // what the owner settled on, since it can refuse.
                        isPresented = presented
                        setColumnPresentation(isPresented)
                    }
                )) {
                    columnHost
                        .inspectorColumnWidth(
                            min: width.minimum,
                            ideal: width.ideal,
                            max: width.maximum
                        )
                        .brevMailFallbackToolbar {
                            // The tabs own the inspector's toolbar row, the way the
                            // list's title owns its column's (#405). Under the
                            // toolbar they floated in an empty band. Only while the
                            // column is open: SwiftUI keeps an inspector's toolbar
                            // items when it closes (that is how the toggle stays),
                            // and the tabs then crowded the reader's toolbar into
                            // its overflow menu.
                            #if compiler(>=6.2)
                            if #available(macOS 26.0, *) {
                                ToolbarSpacer(.flexible, placement: .primaryAction)
                                if isPresented {
                                    ToolbarItem(placement: .primaryAction) {
                                        MailContextTabBar(selection: $selectedTab)
                                            .padding(.leading, BrevSpacing.xs)
                                    }
                                    .sharedBackgroundVisibility(.hidden)
                                }
                            } else if isPresented {
                                ToolbarItem(placement: .primaryAction) {
                                    MailContextTabBar(selection: $selectedTab)
                                }
                            }
                            #else
                            if isPresented {
                                ToolbarItem(placement: .primaryAction) {
                                    MailContextTabBar(selection: $selectedTab)
                                }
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
                .onChange(of: isPresented, initial: true) { _, presented in
                    setColumnPresentation(presented)
                }
                .overlay(alignment: .trailing) {
                    if showsOverlay {
                        columnHost
                            .frame(width: width.ideal)
                            .background(BrevWindowSurfaceBackground(role: .sidebar))
                    }
                }
        } else {
            content
        }
    }
}

/// Reads `selectedHeader` inside the inspector subtree so selection steps never
/// invalidate `MailContextInspectorModifier`, the split view, or the inspector
/// toolbar (#269).
private struct MailContextColumnHost: View {
    let isActive: Bool
    let selectedHeader: () -> MessageHeader?
    let sourceID: MailSourceID?
    let backend: (any MailBackend)?
    let aiBackend: (any AIBackend)?
    let aiRouteRevision: Int
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let actionSourceScope: MailboxActionAgentSourceScope
    let executeAction: MailboxChatActionExecute?
    let toolRuntime: MailboxToolRuntime?
    let memoryStore: AgentMemoryStore?
    let undoQueue: UndoQueue?
    let folderNameByID: [String: String]
    let composeActions: MailComposePresentationActions
    let onOpenMessage: (SenderContextRecentItem) -> Void
    let onShowAllFromSender: (String) -> Void
    let onOpenSettings: (() -> Void)?
    let contactActions: MailSenderContactActions?
    let onOpenCalendar: (() -> Void)?
    let onOpenContacts: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?
    let tabSelection: Binding<MailContextColumnTab>?
    let usesInlineTabs: Bool
    let chatDraft: Binding<String>?

    var body: some View {
        if isActive {
            MailContextColumn(
                selectedHeader: selectedHeader(),
                sourceID: sourceID,
                backend: backend,
                aiBackend: aiBackend,
                aiRouteRevision: aiRouteRevision,
                actionFolders: actionFolders,
                focusedFolder: focusedFolder,
                actionSourceScope: actionSourceScope,
                executeAction: executeAction,
                toolRuntime: toolRuntime,
                memoryStore: memoryStore,
                undoQueue: undoQueue,
                folderNameByID: folderNameByID,
                composeActions: composeActions,
                onOpenMessage: onOpenMessage,
                onShowAllFromSender: onShowAllFromSender,
                onOpenSettings: onOpenSettings,
                contactActions: contactActions,
                onOpenCalendar: onOpenCalendar,
                onOpenContacts: onOpenContacts,
                onScheduleFollowUpReminder: onScheduleFollowUpReminder,
                tabSelection: tabSelection,
                usesInlineTabs: usesInlineTabs,
                chatDraft: chatDraft
            )
        } else {
            Color.clear
        }
    }
}
#endif
