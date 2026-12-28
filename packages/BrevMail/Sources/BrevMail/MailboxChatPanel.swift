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

struct MailboxChatAvailabilityState: Equatable, Sendable {
    let settings: AIWriterSettings
    let hasProviderBackend: Bool
}

enum MailboxChatDisabledReason: Equatable, Sendable {
    case missingBackend
    case notEnabled
    case consentRequired

    var title: String {
        switch self {
        case .missingBackend:
            String(localized: "Mailbox chat needs an AI provider for this account.", bundle: .module)
        case .notEnabled:
            String(localized: "AI features are turned off.", bundle: .module)
        case .consentRequired:
            String(localized: "AI features need consent before sending message text.", bundle: .module)
        }
    }
}

enum MailboxChatAvailability {
    static func disabledReason(
        in state: MailboxChatAvailabilityState
    ) -> MailboxChatDisabledReason? {
        if !state.hasProviderBackend {
            return .missingBackend
        }
        if !state.settings.isEnabled {
            return .notEnabled
        }
        if !state.settings.consentGiven {
            return .consentRequired
        }
        return nil
    }
}

enum MailboxChatEmptyTranscriptPolicy {
    /// What the empty transcript says under its title.
    ///
    /// The title already invites the question ("Ask about this sender"), so
    /// this line carries what the title cannot: which mail the answers can draw
    /// on. Restating the invitation, as it did, put one sentence on screen
    /// twice — and the disabled reason, which it said before that, belongs in
    /// the composer callout beside the control it disables.
    static var message: String {
        #if os(iOS)
        String(
            localized: "Answers use only the messages cached on this device.",
            bundle: .module
        )
        #else
        String(
            localized: "Answers use only the messages cached on this Mac.",
            bundle: .module
        )
        #endif
    }
}

enum MailboxChatSendOutcome: Equatable, Sendable {
    case send
    case showConsent
    case ignore
}

/// What the composer's blocked-state notice says and what its button does.
///
/// Every blocked state carries an action. The missing-provider case — the one a
/// new install lands in — used to state the problem and stop, because the only
/// button was gated behind `reason != .missingBackend`.
struct MailboxChatNotice: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case openSettings
        case showConsent
    }

    let reason: MailboxChatDisabledReason

    var message: String {
        reason.title
    }

    /// A missing provider is something the user has to go and fix; the other two
    /// are a switch they can throw from here.
    var tone: SettingsCalloutTone {
        reason == .missingBackend ? .warning : .info
    }

    var action: Action {
        reason == .missingBackend ? .openSettings : .showConsent
    }

    var actionTitle: String {
        switch action {
        case .openSettings: String(localized: "Set Up Provider…", bundle: .module)
        case .showConsent: String(localized: "Enable AI Features", bundle: .module)
        }
    }

    var symbolName: String {
        reason == .missingBackend ? "exclamationmark.triangle" : "lock.shield"
    }
}

enum MailboxChatComposerPolicy {
    static func isComposerInteractive(
        isSending: Bool,
        disabledReason: MailboxChatDisabledReason?
    ) -> Bool {
        !isSending && disabledReason == nil
    }

    static func sendOutcome(
        disabledReason: MailboxChatDisabledReason?
    ) -> MailboxChatSendOutcome {
        switch disabledReason {
        case nil:
            return .send
        case .missingBackend:
            return .ignore
        case .notEnabled, .consentRequired:
            return .showConsent
        }
    }

    /// How many lines of the ask field are visible.
    ///
    /// One line read as a search box in a column this narrow, and a question
    /// about a mailbox is usually a sentence. It still grows with the draft.
    static let visibleLineLimit = 2 ... 6

    /// Send is an arrow rather than the word, the way every chat composer on the
    /// platform draws it. Bare, not a `.circle` variant — the button draws the
    /// circle, and nesting one inside the other is the same mistake the mailbox
    /// filter glyph made.
    static let sendSymbolName = "arrow.up"

    /// A blocked field says what unblocks it rather than inviting a question
    /// it will not take. The notice above carries the full explanation and the
    /// action; the placeholder restates the short version next to the field
    /// that notice disables.
    static func placeholder(
        subject: String,
        disabledReason: MailboxChatDisabledReason?
    ) -> String {
        guard let disabledReason else {
            return String(localized: "Ask about \(subject)…", bundle: .module)
        }
        switch disabledReason {
        case .missingBackend:
            return String(localized: "Set up an AI provider to ask", bundle: .module)
        case .notEnabled:
            return String(localized: "AI features are off", bundle: .module)
        case .consentRequired:
            return String(localized: "Consent required to ask", bundle: .module)
        }
    }
}

/// The inline prompt and the mailbox chat sheet share one per-message opt-in.
struct AttachmentReadingToggle: View {
    @Environment(\.brevTheme) private var theme
    @Binding var isIncluded: Bool
    let compact: Bool

    var body: some View {
        Button {
            isIncluded.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isIncluded ? "paperclip.circle.fill" : "paperclip")
                if !compact {
                    Text("Include indexed attachments", bundle: .module)
                        .brevFont(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #if os(macOS)
                if compact, isIncluded {
                    Text("Attachments", bundle: .module)
                        .brevFont(.caption)
                }
                #endif
            }
            .foregroundStyle(isIncluded ? theme.accent.color : theme.textSecondary.color)
            .padding(.horizontal, compact && !isIncluded ? 4 : BrevSpacing.xs)
            .padding(.vertical, 4)
            .background(Capsule().fill(isIncluded ? theme.accent.color.opacity(0.14) : Color.clear))
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Include indexed attachments for next message", bundle: .module))
        .accessibilityAddTraits(isIncluded ? .isSelected : [])
        .help(String(localized: "Include locally indexed attachments for this message only", bundle: .module))
    }
}

struct MailboxChatPanel: View {
    @Environment(\.brevTheme) private var theme

    @AppStorage(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false

    let scope: MailboxChatScope
    let sourceID: MailSourceID?
    /// Display name of the sender in `scope`, shown on the sender chip.
    let senderDisplayName: String?
    let aiBackend: (any AIBackend)?
    let aiRouteRevision: Int
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let focusedFolderDisplayName: String?
    let actionSourceScope: MailboxActionAgentSourceScope
    let actionProviderLabel: String
    let executeAction: MailboxChatActionExecute?
    let toolRuntime: MailboxToolRuntime?
    let memoryStore: AgentMemoryStore?
    let activeContext: MailboxAgentActiveContext?
    let undoQueue: UndoQueue?
    let search: MailboxChatSearch
    let onOpenCitation: (MailboxChatCitation) -> Void
    /// Absent when the host has no Settings surface to open; the notice's button
    /// disables itself rather than pretending it leads somewhere.
    let onOpenSettings: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?

    @State private var localDraft = ""
    private let sharedDraft: Binding<String>?
    private var draft: Binding<String> { sharedDraft ?? $localDraft }
    @State private var showAIConsent = false
    @State private var includeAttachmentsForNextMessage = false
    @State private var isAttachmentIndexingEnabled = false
    private var selectedChipKind: MailboxChatScopeChipKind { controller.selectedChip(in: scopeContext) }
    @StateObject private var controller: MailboxChatController

    init(
        scope: MailboxChatScope,
        draft: Binding<String>? = nil,
        sharedController: MailboxChatController? = nil,
        sourceID: MailSourceID? = nil,
        senderDisplayName: String? = nil,
        aiBackend: (any AIBackend)?,
        aiRouteRevision: Int = 0,
        actionFolders: [Folder] = [],
        focusedFolder: Folder? = nil,
        focusedFolderDisplayName: String? = nil,
        actionSourceScope: MailboxActionAgentSourceScope = .currentMailbox,
        actionProviderLabel: String = MailboxChatController.localActionProviderLabel,
        executeAction: MailboxChatActionExecute? = nil,
        toolRuntime: MailboxToolRuntime? = nil,
        memoryStore: AgentMemoryStore? = nil,
        activeContext: MailboxAgentActiveContext? = nil,
        undoQueue: UndoQueue? = nil,
        search: @escaping MailboxChatSearch = { _, _ in [] },
        initialTurns: [MailboxChatTurnKind] = [],
        onOpenCitation: @escaping (MailboxChatCitation) -> Void = { _ in },
        onOpenSettings: (() -> Void)? = nil,
        onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)? = nil
    ) {
        let context = MailboxMailContextScopeWiring.chatScopeContext(
            mailboxChatScope: scope,
            sourceID: sourceID,
            focusedFolder: focusedFolder,
            folderDisplayName: focusedFolderDisplayName,
            actionSourceScope: actionSourceScope,
            senderName: senderDisplayName
        )
        let initialChipKind = context.defaultChipKind
        let initialScope = context.scope(for: initialChipKind) ?? scope

        self.scope = scope
        sharedDraft = draft
        self.sourceID = sourceID
        self.senderDisplayName = senderDisplayName
        self.aiBackend = aiBackend
        self.aiRouteRevision = aiRouteRevision
        self.actionFolders = actionFolders
        self.focusedFolder = focusedFolder
        self.focusedFolderDisplayName = focusedFolderDisplayName
        self.actionSourceScope = actionSourceScope
        self.actionProviderLabel = actionProviderLabel
        self.executeAction = executeAction
        self.toolRuntime = toolRuntime
        self.memoryStore = memoryStore
        self.activeContext = activeContext
        self.undoQueue = undoQueue
        self.search = search
        self.onOpenCitation = onOpenCitation
        self.onOpenSettings = onOpenSettings
        self.onScheduleFollowUpReminder = onScheduleFollowUpReminder
        _controller = StateObject(wrappedValue: sharedController ?? MailboxChatController(
            scope: initialScope,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            actionProviderLabel: actionProviderLabel,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            turns: initialTurns,
            search: search
        ))
    }

    var body: some View {
        let controllerSearch: MailboxChatSearch = { @Sendable [search] query, sourceID in
            try await search(query, sourceID)
        }
        let controllerExecuteAction: MailboxChatActionExecute? = executeAction.map { executeAction in
            { @Sendable [executeAction] plan in
                try await executeAction(plan)
            }
        }

        VStack(alignment: .leading, spacing: 0) {
            // No rule under the header. It belongs to the transcript below it,
            // and a rule between them made the panel's own top boundary — the
            // draggable split — compete with an internal one a few points away.
            header
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.top, BrevSpacing.lg)
                .padding(.bottom, BrevSpacing.md)

            transcriptSection
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.vertical, BrevSpacing.md)

            MailContextDivider()

            composerSection
                .padding(BrevSpacing.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(MailboxChatAIConsentAlert(
            showAIConsent: $showAIConsent,
            aiEnabled: $aiEnabled,
            aiConsentGiven: $aiConsentGiven
        ))
        .task(id: controllerConfigurationID) {
            guard !Task.isCancelled else { return }
            controller.configure(
                scope: effectiveScope ?? scope,
                sourceID: sourceID,
                aiBackend: aiBackend,
                aiRouteRevision: aiRouteRevision,
                actionFolders: actionFolders,
                focusedFolder: focusedFolder,
                actionSourceScope: actionSourceScope,
                actionProviderLabel: actionProviderLabel,
                executeAction: controllerExecuteAction,
                toolRuntime: toolRuntime,
                memoryStore: memoryStore,
                activeContext: activeContext,
                undoQueue: undoQueue,
                onScheduleFollowUpReminder: onScheduleFollowUpReminder,
                search: controllerSearch
            )
        }
        .onChange(of: selectedChipKind) { _, _ in
            includeAttachmentsForNextMessage = false
        }
        .onChange(of: controllerConfigurationID) { _, _ in
            includeAttachmentsForNextMessage = false
        }
        .task(id: attachmentConsentAccountID) {
            includeAttachmentsForNextMessage = false
            refreshAttachmentIndexingAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AttachmentIndexConsentStore.didChangeNotification)) { _ in
            refreshAttachmentIndexingAvailability()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            // The sheet's navigation bar (iOS) or the AI Sidebar's tab (macOS,
            // #405) carries the title; the provider label stays as the first
            // line of the panel.
            if let transparencyLabel = aiBackend?.transparencyLabel {
                Text(transparencyLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }

            HStack(spacing: BrevSpacing.sm) {
                Text("Search scope", bundle: .module)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                Spacer(minLength: BrevSpacing.sm)
                if let accountLabel = scopeContext.accountLabel,
                   accountLabel != String(localized: "Account", bundle: .module) {
                    Text(accountLabel)
                        .foregroundStyle(theme.textTertiary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)

            scopeChipRow
                .padding(.vertical, 1)
        }
    }

    private var scopeChipRow: some View {
        let chips = MailboxChatScopeChipPolicy.chips(
            context: scopeContext,
            selected: selectedChipKind
        )
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.xs) {
                ForEach(chips) { chip in
                    scopeChipControl(chip)
                }
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if let first = chips.first {
                    scopeChipControl(first)
                }
                if chips.count > 1 {
                    HStack(spacing: BrevSpacing.xs) {
                        ForEach(chips.dropFirst()) { chip in
                            scopeChipControl(chip)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func scopeChipControl(_ chip: MailboxChatScopeChip) -> some View {
        if chip.isEnabled {
            Button {
                if selectedChipKind != chip.kind {
                    includeAttachmentsForNextMessage = false
                }
                controller.selectChip(chip.kind, in: scopeContext)
            } label: {
                scopeChip(chip)
            }
            .buttonStyle(.plain)
        } else {
            scopeChip(chip)
        }
    }

    private func scopeChip(_ chip: MailboxChatScopeChip) -> some View {
        Text(chip.title)
            .brevFont(.caption)
            .lineLimit(1)
            .truncationMode(.tail)
            .brevChip(selected: chip.isSelected)
        #if os(iOS)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        #endif
            .brevDisabledFade(!chip.isEnabled)
            .accessibilityAddTraits(chip.isSelected ? .isSelected : [])
            .accessibilityLabel(chip.accessibilityLabel)
            .help(chip.isEnabled ? "" : scopeContext.chipDisabledHelp(for: chip.kind))
    }

    @ViewBuilder
    private var transcriptSection: some View {
        if !showsCurrentSession || controller.turns.isEmpty {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text(emptyTranscriptTitle)
                    .brevFont(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                Text(emptyTranscriptMessage)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.bottom, BrevSpacing.xs)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    ForEach(Array(controller.turns.enumerated()), id: \.offset) { index, turn in
                        transcriptBubble(for: turn)
                            .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var composerSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let reason = disabledReason {
                composerNotice(MailboxChatNotice(reason: reason))
            }

            VStack(alignment: .trailing, spacing: BrevSpacing.xs) {
                askField

                if controller.isSending {
                    Button(String(localized: "Cancel", bundle: .module)) {
                        controller.cancel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #if os(iOS)
                        .frame(minHeight: 44)
                    #endif
                } else if disabledReason == nil {
                    if canIncludeAttachmentsForNextMessage {
                        HStack(spacing: BrevSpacing.xs) {
                            AttachmentReadingToggle(isIncluded: $includeAttachmentsForNextMessage, compact: false)
                                .disabled(isComposerDisabled)
                            Spacer(minLength: 0)
                            sendButton
                        }
                    } else {
                        sendButton
                    }
                }
            }
        }
    }

    private var sendButton: some View {
        Button {
            Task {
                await send()
            }
        } label: {
            Image(systemName: MailboxChatComposerPolicy.sendSymbolName)
                .fontWeight(.semibold)
            #if os(iOS)
                .frame(width: 44, height: 44)
            #else
                .frame(width: 22, height: 22)
            #endif
        }
        .buttonStyle(.borderedProminent)
        .clipShape(Circle())
        .tint(theme.accent.color)
        .disabled(isSendDisabled)
        .accessibilityLabel(String(localized: "Send", bundle: .module))
        .help(String(localized: "Send", bundle: .module))
    }

    private var attachmentConsentAccountID: String? {
        sourceID?.accountID ?? activeContext?.accountID
    }

    private var canIncludeAttachmentsForNextMessage: Bool {
        isAttachmentIndexingEnabled
            && MailboxAgentRunner.supportsPerMessageAttachmentReading(for: aiBackend)
    }

    private func refreshAttachmentIndexingAvailability() {
        let enabled = attachmentConsentAccountID.map {
            AttachmentIndexConsentStore.shared.isEnabled(accountID: $0)
        } ?? false
        isAttachmentIndexingEnabled = enabled
        if !enabled {
            includeAttachmentsForNextMessage = false
        }
    }

    /// The ask field.
    ///
    /// Drawn rather than `.roundedBorder`, whose disabled state is almost
    /// indistinguishable from its enabled one — the field looked ready to take a
    /// question it would silently refuse. Send moved below it instead of beside
    /// it so the field gets the column's full width.
    private var askField: some View {
        TextField(
            MailboxChatComposerPolicy.placeholder(
                subject: scopePromptSubject,
                disabledReason: disabledReason
            ),
            text: draft,
            axis: .vertical
        )
        .textFieldStyle(.plain)
        .brevFont(.body)
        .foregroundStyle(isComposerDisabled ? disabledQuestionColor : theme.textPrimary.color)
        .lineLimit(MailboxChatComposerPolicy.visibleLineLimit)
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .fill(theme.bgPrimary.color.opacity(isComposerDisabled ? 0.35 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .stroke(
                    BrevSeparator.color(
                        for: theme,
                        opacity: isComposerDisabled
                            ? BrevSeparator.interiorOpacity
                            : BrevSeparator.edgeOpacity
                    ),
                    lineWidth: 1
                )
        )
        .disabled(isComposerDisabled)
        // Multi-line field, so Return inserts a newline; ⌘Return sends,
        // the standard chat shortcut — discoverable via the send button's
        // keyboard-equivalent hint.
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.command), !isSendDisabled else { return .ignored }
            Task { await send() }
            return .handled
        }
        #if os(macOS)
        .accessibilityHint(
            String(localized: "Press Command-Return to send.", bundle: .module)
        )
        #endif
    }

    /// The disabled field says why it can't be used, so the Mac keeps it readable.
    private var disabledQuestionColor: Color {
        #if os(macOS)
        theme.textSecondary.color
        #else
        theme.textTertiary.color
        #endif
    }

    /// Why the composer is blocked, and the one control that unblocks it.
    ///
    /// A tinted hairline against the pane instead of the filled `bgTertiary` box
    /// `SettingsInfoCallout` draws: in a column this narrow that box was the
    /// heaviest thing on screen, and on a theme whose tertiary surface is blue it
    /// read as a blue panel rather than as a warning. The tone now comes from the
    /// theme's own warning colour, so a warning looks like one.
    private func composerNotice(_ notice: MailboxChatNotice) -> some View {
        let tint = notice.tone.color(in: theme)

        return VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                Image(systemName: notice.symbolName)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)

                Text(notice.message)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(notice.actionTitle) {
                switch notice.action {
                case .openSettings:
                    onOpenSettings?()
                case .showConsent:
                    showAIConsent = true
                }
            }
            // Not `.buttonStyle(.link)`: that renders as an `AXLink` whose
            // `AXPress` fails, so the one control that unblocks the panel was
            // unreachable to assistive technology, and it ignored `.tint` besides.
            .buttonStyle(.borderless)
            .brevFont(.caption)
            .foregroundStyle(tint)
            #if os(iOS)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            #endif
                .disabled(notice.action == .openSettings && onOpenSettings == nil)
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .stroke(tint.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func transcriptBubble(for turn: MailboxChatTurnKind) -> some View {
        switch turn {
        case .user(let text):
            transcriptBubble(
                text: text,
                title: String(localized: "You", bundle: .module),
                fill: theme.accent.color.opacity(0.12),
                border: theme.accent.color.opacity(0.3)
            )
        case .streaming(let text, let status, let providerLabel):
            MailboxAgentStreamingTurnView(
                text: text,
                status: status,
                providerLabel: providerLabel
            )
        case .answer(let text, let citations, let providerLabel):
            transcriptBubble(
                text: text,
                title: providerLabel,
                citations: citations,
                fill: theme.bgSecondary.color,
                border: theme.border.color
            )
        case .actionReview(_, let providerLabel):
            actionReviewBubble(for: turn, providerLabel: providerLabel)
        case .cleanupReview(let plan, let providerLabel):
            MailboxAgentCleanupReviewCard(
                plan: plan,
                providerLabel: providerLabel,
                isConfirming: controller.confirmingPlanID == plan.id,
                isDisabled: controller.isSending,
                onConfirm: { alsoBlock, phrase in
                    Task {
                        await controller.confirmCleanup(
                            plan: plan,
                            alsoBlockSender: alsoBlock,
                            confirmationPhrase: phrase
                        )
                    }
                },
                onCancel: {
                    controller.cancelCleanup(id: plan.id)
                }
            )
        case .memoryReview(let proposal, let providerLabel):
            MailboxAgentMemoryReviewCard(
                proposal: proposal,
                providerLabel: providerLabel,
                onApprove: {
                    Task { await controller.approveMemory(proposal) }
                },
                onDismiss: {
                    controller.dismissMemoryProposal(id: proposal.id)
                }
            )
        case .memorySaved(let entry, let receiptID, _):
            MailboxAgentMemorySavedPill(entry: entry) {
                Task { await controller.undoSavedMemory(receiptID: receiptID) }
            }
        case .draftReview(let proposal, let providerLabel):
            MailboxAgentDraftReviewCard(
                proposal: proposal,
                providerLabel: providerLabel,
                isSaving: controller.confirmingPlanID == proposal.id,
                onSave: {
                    Task { await controller.saveDraftProposal(proposal) }
                },
                onCancel: {
                    controller.cancelDraftProposal(id: proposal.id)
                }
            )
        case .ruleReview(let proposal, let providerLabel):
            MailboxAgentRuleReviewCard(
                proposal: proposal,
                providerLabel: providerLabel,
                onConfirm: {
                    controller.confirmRuleProposal(proposal)
                },
                onCancel: {
                    controller.cancelRuleProposal(id: proposal.id)
                }
            )
        case .smartMailboxReview(let proposal, let providerLabel):
            MailboxAgentSmartMailboxReviewCard(
                proposal: proposal,
                providerLabel: providerLabel,
                onConfirm: {
                    controller.confirmSmartMailboxProposal(proposal)
                },
                onCancel: {
                    controller.cancelSmartMailboxProposal(id: proposal.id)
                }
            )
        case .commitmentReminders(let items, let providerLabel):
            MailboxAgentCommitmentRemindersCard(
                commitments: items,
                providerLabel: providerLabel,
                onRemind: { item in
                    controller.saveCommitmentReminder(item)
                },
                onDismiss: {
                    controller.dismissCommitmentReminders()
                }
            )
        case .receiptFilingReview(let proposal, let accountID, let providerLabel):
            MailboxAgentReceiptFilingReviewCard(
                proposal: proposal,
                providerLabel: providerLabel,
                isExecuting: controller.isSending,
                onConfirm: {
                    Task { await controller.confirmReceiptFiling(proposal, accountID: accountID) }
                },
                onCancel: {
                    controller.cancelReceiptFiling(proposal)
                }
            )
        case .clarification(let text, let providerLabel):
            transcriptBubble(
                text: text,
                title: providerLabel,
                fill: theme.bgSecondary.color,
                border: theme.border.color
            )
        case .error(let text, let providerLabel):
            transcriptBubble(
                text: text,
                title: providerLabel,
                fill: theme.bgSecondary.color,
                border: theme.border.color
            )
        }
    }

    private func transcriptBubble(
        text: String,
        title: String,
        citations: [MailboxChatCitation] = [],
        fill: Color,
        border: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text(title)
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)

            Text(text)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)

            if !citations.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    ForEach(citations, id: \.presentationID) { citation in
                        Button {
                            onOpenCitation(citation)
                        } label: {
                            HStack(alignment: .top, spacing: BrevSpacing.md) {
                                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                    Text(citation.subject)
                                        .brevFont(.subheadline)
                                        .foregroundStyle(theme.textPrimary.color)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(citation.date.formatted(date: .abbreviated, time: .omitted))
                                        .brevFont(.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right.square")
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textTertiary.color)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, BrevSpacing.xs)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill)
        .overlay {
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .stroke(border, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
    }

    @ViewBuilder
    private func actionReviewBubble(
        for turn: MailboxChatTurnKind,
        providerLabel: String
    ) -> some View {
        if case .actionReview(let plan, _) = turn {
            let presentation = MailboxActionAgentReviewPresentation.review(for: plan)
            let isConfirmingCurrentPlan = controller.confirmingPlanID == plan.id
            let confirmationBinding = Binding(
                get: { controller.actionConfirmations[plan.id, default: ""] },
                set: { controller.actionConfirmations[plan.id] = $0 }
            )

            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text(providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)

                Text(presentation.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)

                Text(presentation.message)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)

                if !presentation.detailRows.isEmpty {
                    actionReviewDetails(rows: presentation.detailRows)
                }

                if !presentation.sampleRows.isEmpty {
                    actionReviewSamples(rows: presentation.sampleRows)
                }

                if let warningMessage = presentation.warningMessage {
                    BrevInlineStatus(
                        message: warningMessage,
                        tone: .danger,
                        lineLimit: nil
                    )
                    .brevInlineStatusPlacement(.form)
                }

                if let requiredPhrase = presentation.requiredPhrase {
                    Text("Type \(requiredPhrase) to confirm.", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    TextField(String(localized: "Confirmation", bundle: .module), text: confirmationBinding)
                        .textFieldStyle(.roundedBorder)
                        .disabled(controller.isSending || isConfirmingCurrentPlan)
                }

                HStack {
                    Button(presentation.cancelButtonTitle) {
                        controller.cancelActionReview(planID: plan.id)
                    }
                    .disabled(controller.isSending || isConfirmingCurrentPlan)

                    Spacer()

                    if let confirmButtonTitle = presentation.confirmButtonTitle {
                        Button(confirmButtonTitle, role: presentation.isDestructive ? .destructive : nil) {
                            let phrase = presentation.requiredPhrase == nil
                                ? plan.confirmationChallenge.requiredPhrase
                                : confirmationBinding.wrappedValue
                            controller.actionConfirmations[plan.id] = nil
                            Task {
                                await controller.confirmAction(planID: plan.id, phrase: phrase)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(presentation.isDestructive ? theme.danger.color : theme.accent.color)
                        .disabled(
                            isConfirmingCurrentPlan
                                || !MailboxActionAgentReviewInputPolicy.canConfirm(
                                    confirmationBinding.wrappedValue,
                                    presentation: presentation
                                )
                        )
                    }
                }
            }
            .padding(BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.bgSecondary.color)
            .overlay {
                RoundedRectangle(cornerRadius: BrevRadius.md)
                    .stroke(theme.border.color, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
        }
    }

    private func actionReviewDetails(
        rows: [MailboxActionAgentReviewDetailRow]
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Review Details", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textTertiary.color)
                        Text(row.value)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func actionReviewSamples(
        rows: [MailboxActionAgentReviewSampleRow]
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Matched messages", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: BrevSpacing.xs) {
                        Image(systemName: "envelope")
                            .foregroundStyle(theme.textTertiary.color)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .brevFont(.subheadline)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                            Text(row.subtitle)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var availabilityState: MailboxChatAvailabilityState {
        MailboxChatAvailabilityState(
            settings: AIWriterSettings(isEnabled: aiEnabled, consentGiven: aiConsentGiven),
            hasProviderBackend: aiBackend != nil
        )
    }

    private var disabledReason: MailboxChatDisabledReason? {
        MailboxChatAvailability.disabledReason(in: availabilityState)
    }

    private var isComposerDisabled: Bool {
        !showsCurrentSession || !MailboxChatComposerPolicy.isComposerInteractive(
            isSending: controller.isSending,
            disabledReason: disabledReason
        )
    }

    private var showsCurrentSession: Bool {
        controller.matchesSession(
            scope: effectiveScope ?? scope, sourceID: sourceID, aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision, focusedFolder: focusedFolder
        )
    }

    private var isSendDisabled: Bool {
        isComposerDisabled || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var controllerConfigurationID: String {
        Self.controllerConfigurationID(
            selectedChipKind: selectedChipKind,
            scopeTitle: effectiveScopeTitle,
            sourceID: sourceID,
            aiBackendIdentifier: aiBackend?.identifier,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            selectedMessageID: activeContext?.selectedMessageID,
            selectedThreadID: activeContext?.selectedThreadID,
            selectedSenderEmail: activeContext?.selectedSenderEmail
        )
    }

    private var scopeContext: MailboxChatScopeContext {
        MailboxMailContextScopeWiring.chatScopeContext(
            mailboxChatScope: scope,
            sourceID: sourceID,
            focusedFolder: focusedFolder,
            folderDisplayName: focusedFolderDisplayName,
            actionSourceScope: actionSourceScope,
            senderName: senderDisplayName
        )
    }

    private var effectiveScope: MailboxChatScope? {
        scopeContext.scope(for: selectedChipKind)
    }

    private var effectiveScopeTitle: String {
        guard let effectiveScope else { return scopeTitle }
        switch effectiveScope {
        case .sender(let email):
            return email
        case .folder:
            if let focusedFolderDisplayName,
               !focusedFolderDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return focusedFolderDisplayName
            }
            if let focusedFolder {
                return FolderAliasPreferencesPolicy.standardDisplayName(for: focusedFolder.role)
                    ?? focusedFolder.name
            }
            return String(localized: "Current folder", bundle: .module)
        case .account:
            return actionSourceScope.accountName
                ?? String(localized: "Current account", bundle: .module)
        }
    }

    private var emptyTranscriptTitle: String {
        switch effectiveScope ?? scope {
        case .sender:
            String(localized: "Ask about this sender", bundle: .module)
        case .folder:
            String(localized: "Ask about this folder", bundle: .module)
        case .account:
            String(localized: "Ask across all folders", bundle: .module)
        }
    }

    private var emptyTranscriptMessage: String {
        MailboxChatEmptyTranscriptPolicy.message
    }

    private var scopeTitle: String {
        switch scope {
        case .sender(let email):
            return email
        case .folder:
            return String(localized: "Current folder", bundle: .module)
        case .account:
            return String(localized: "All folders", bundle: .module)
        }
    }

    private var scopePromptSubject: String {
        switch effectiveScope ?? scope {
        case .sender:
            return String(localized: "this sender", bundle: .module)
        case .folder:
            return String(localized: "thisFolder.lower", bundle: .module)
        case .account:
            return String(localized: "allFolders.lower", bundle: .module)
        }
    }

    private func send() async {
        guard showsCurrentSession else { return }
        let message = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        switch MailboxChatComposerPolicy.sendOutcome(disabledReason: disabledReason) {
        case .send:
            break
        case .showConsent:
            showAIConsent = true
            return
        case .ignore:
            return
        }
        let allowAttachments = canIncludeAttachmentsForNextMessage && includeAttachmentsForNextMessage
        includeAttachmentsForNextMessage = false
        draft.wrappedValue = ""
        await controller.send(userText: message, allowAttachmentReading: allowAttachments)
    }

    static func controllerConfigurationID(
        selectedChipKind: MailboxChatScopeChipKind,
        scopeTitle: String,
        sourceID: MailSourceID?,
        aiBackendIdentifier: String?,
        aiRouteRevision: Int = 0,
        actionFolders: [Folder],
        focusedFolder: Folder?,
        actionSourceScope: MailboxActionAgentSourceScope,
        selectedMessageID: String? = nil,
        selectedThreadID: String? = nil,
        selectedSenderEmail: String? = nil
    ) -> String {
        let accountPart: String = sourceID?.accountID ?? "no-account"
        let mailboxPart: String = sourceID?.mailboxID ?? "no-mailbox"
        let backendPart: String = aiBackendIdentifier ?? "no-ai"
        let messagePart: String = selectedMessageID ?? "no-msg"
        let threadPart: String = selectedThreadID ?? "no-thread"
        let senderPart: String = selectedSenderEmail ?? "no-sender"
        let folderSignature: String = actionFolders
            .map { "\($0.id):\($0.name):\(String(describing: $0.role))" }
            .joined(separator: ",")
        let focusedFolderSignature: String = focusedFolder
            .map { "\($0.id):\($0.name):\(String(describing: $0.role))" } ?? "no-focused-folder"
        let parts: [String] = [
            selectedChipKind.rawValue,
            scopeTitle,
            accountPart,
            mailboxPart,
            backendPart,
            String(aiRouteRevision),
            messagePart,
            threadPart,
            senderPart,
            folderSignature,
            focusedFolderSignature,
            sourceScopeIdentity(actionSourceScope),
        ]
        return parts.joined(separator: "|")
    }

    private static func sourceScopeIdentity(_ scope: MailboxActionAgentSourceScope) -> String {
        [
            scope.sourceID?.accountID ?? "no-scope-account",
            scope.sourceID?.mailboxID ?? "no-scope-mailbox",
            scope.accountName ?? "no-account-name",
            scope.mailboxName ?? "no-mailbox-name",
            scope.mailboxAddress ?? "no-mailbox-address"
        ]
        .joined(separator: ":")
    }
}

struct MailboxChatAIConsentAlert: ViewModifier {
    @Binding var showAIConsent: Bool
    @Binding var aiEnabled: Bool
    @Binding var aiConsentGiven: Bool

    func body(content: Content) -> some View {
        content.alert(String(localized: "Enable AI Writer?", bundle: .module), isPresented: $showAIConsent) {
            Button(String(localized: "Enable", bundle: .module)) {
                aiConsentGiven = true
                aiEnabled = true
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(Self.message)
        }
    }

    private static let message = [
        AIWriterDisclosure.defaultProvider.consentMessage,
        String(
            localized: "Mailbox chat uses the same AI Writer consent and can be turned off any time in Settings.",
            bundle: .module
        )
    ].joined(separator: " ")
}
