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
    // Scene-scoped so each mail window retains its own AI Sidebar split.
    @SceneStorage("mail.context.senderPanelHeight")
    private var senderPanelHeight = Double(MailContextPanelSplitPolicy.defaultSenderHeight)
    @State private var liveSenderPanelHeight: CGFloat?
    @State private var panelResizeStartHeight: CGFloat?
    @State private var isPanelResizeHandleHovered = false
    @State private var isResizeCursorPushed = false
    private let senderContextCache = SenderContextSnapshotCache.shared

    var body: some View {
        // No title row. The column labelled itself "AI Sidebar" directly under a
        // toolbar button whose own label is "AI Sidebar", on a surface that is
        // visibly a sidebar — macOS inspectors do not title themselves. Dropping
        // it also takes the rule that had to sit under it, and gives the sender
        // block the top of the column.
        VStack(spacing: 0) {
            if aiBackend != nil {
                GeometryReader { geometry in
                    let availablePanelHeight = max(
                        0,
                        geometry.size.height - MailContextPanelSplitPolicy.resizeHandleHeight
                    )
                    let effectiveSenderPanelHeight = MailContextPanelSplitPolicy.senderHeight(
                        preferred: liveSenderPanelHeight ?? CGFloat(senderPanelHeight),
                        available: availablePanelHeight
                    )

                    VStack(spacing: 0) {
                        SenderContextPanel(
                            state: effectiveSenderPanelState,
                            sourceID: sourceID,
                            composeActions: composeActions,
                            onOpenMessage: onOpenMessage,
                            onShowAllFromSender: onShowAllFromSender,
                            contactActions: contactActions,
                            showsMailboxChat: true
                        )
                        .frame(height: effectiveSenderPanelHeight)

                        panelResizeHandle(availablePanelHeight: availablePanelHeight)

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
                        .frame(maxHeight: .infinity)
                    }
                }
            } else {
                // When no AI provider is configured, let sender details and
                // recent history use the column naturally instead of giving
                // 65% of the inspector to an empty disabled chat shell.
                SenderContextPanel(
                    state: effectiveSenderPanelState,
                    sourceID: sourceID,
                    composeActions: composeActions,
                    onOpenMessage: onOpenMessage,
                    onShowAllFromSender: onShowAllFromSender,
                    contactActions: contactActions,
                    showsMailboxChat: false
                )
                .frame(maxHeight: .infinity)

                MailContextDivider()

                unconfiguredChatFooter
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

    private var unconfiguredChatFooter: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "sparkles")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
                Text("Mailbox chat", bundle: .module)
                    .brevFont(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: BrevSpacing.xs)
                if let onOpenSettings {
                    Button(String(localized: "Set Up Provider…", bundle: .module)) {
                        onOpenSettings()
                    }
                    .buttonStyle(.borderless)
                    .brevFont(.caption)
                    .foregroundStyle(theme.accent.color)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            Text("Mailbox chat needs an AI provider for this account.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }

    /// The split between the sender panel and the chat panel.
    ///
    /// At rest it is the same neutral hairline as every other separator in the
    /// column, running the full width the way an `NSSplitView` divider does. As
    /// a short accent-tinted capsule it read as a broken row separator rather
    /// than a control. The grabber only appears under the pointer, where it
    /// answers "can I drag this?" without competing at rest.
    private func panelResizeHandle(availablePanelHeight: CGFloat) -> some View {
        ZStack {
            MailContextDivider()

            if isPanelResizeHandleHovered {
                Capsule()
                    .fill(theme.accent.color.opacity(0.62))
                    .frame(
                        width: MailContextPanelSplitPolicy.resizeHandleWidth,
                        height: 3
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: MailContextPanelSplitPolicy.resizeHandleHeight)
        .contentShape(Rectangle())
        .onHover { isHovering in
            isPanelResizeHandleHovered = isHovering
            guard isResizeCursorPushed != isHovering else { return }
            isResizeCursorPushed = isHovering
            if isHovering {
                NSCursor.resizeUpDown.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            guard isResizeCursorPushed else { return }
            NSCursor.pop()
            isResizeCursorPushed = false
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let startHeight = panelResizeStartHeight
                        ?? MailContextPanelSplitPolicy.dragStartHeight(
                            preferred: CGFloat(senderPanelHeight),
                            available: availablePanelHeight
                        )
                    panelResizeStartHeight = startHeight
                    liveSenderPanelHeight = MailContextPanelSplitPolicy.senderHeight(
                        preferred: startHeight + value.translation.height,
                        available: availablePanelHeight
                    )
                }
                .onEnded { _ in
                    if let liveSenderPanelHeight {
                        senderPanelHeight = Double(liveSenderPanelHeight)
                    }
                    liveSenderPanelHeight = nil
                    panelResizeStartHeight = nil
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Resize AI Sidebar panels", bundle: .module))
        .accessibilityHint(String(localized: "Drag up or down to resize sender context and mailbox chat.", bundle: .module))
        .accessibilityAdjustableAction { direction in
            let adjustment: CGFloat
            switch direction {
            case .increment:
                adjustment = MailContextPanelSplitPolicy.keyboardAdjustment
            case .decrement:
                adjustment = -MailContextPanelSplitPolicy.keyboardAdjustment
            @unknown default:
                adjustment = 0
            }
            senderPanelHeight = Double(
                MailContextPanelSplitPolicy.senderHeight(
                    preferred: CGFloat(senderPanelHeight) + adjustment,
                    available: availablePanelHeight
                )
            )
            liveSenderPanelHeight = nil
        }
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

/// Sizing rules for the vertically resizable panes in the AI Sidebar.
enum MailContextPanelSplitPolicy {
    static let defaultSenderHeight: CGFloat = 330
    static let senderMinimumHeight: CGFloat = 180
    static let chatMinimumHeight: CGFloat = 220
    static let resizeHandleHeight: CGFloat = 10
    static let resizeHandleWidth: CGFloat = 32
    static let keyboardAdjustment: CGFloat = 40

    static func senderHeight(preferred: CGFloat, available: CGFloat) -> CGFloat {
        let available = max(available, 0)
        guard available >= senderMinimumHeight + chatMinimumHeight else {
            return available / 2
        }

        return min(
            max(preferred, senderMinimumHeight),
            available - chatMinimumHeight
        )
    }

    /// The displayed divider position used as the first drag sample.
    static func dragStartHeight(preferred: CGFloat, available: CGFloat) -> CGFloat {
        senderHeight(preferred: preferred, available: available)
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
                        ToolbarItem(placement: .primaryAction) {
                            let title = isPresented
                                ? String(localized: "Hide AI Sidebar", bundle: .module)
                                : String(localized: "AI Sidebar", bundle: .module)
                            Button {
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
                    }
                }
        } else {
            content
        }
    }
}
#endif
