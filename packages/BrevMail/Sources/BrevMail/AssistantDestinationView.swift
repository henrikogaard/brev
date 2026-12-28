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
import BrevAvatars
import BrevBackend
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

/// Deterministic gate applied by `AssistantDestinationView` before sending any prompt (#294).
enum AssistantPromptSubmissionGate {
    enum Outcome: Equatable {
        case ignore
        case requestConsent
        case openSettings
        case send(String)
    }

    static func evaluate(
        prompt: String,
        isSending: Bool,
        disabledReason: MailboxChatDisabledReason?
    ) -> Outcome {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return .ignore }
        if let disabledReason {
            switch disabledReason {
            case .notEnabled, .consentRequired:
                return .requestConsent
            case .missingBackend:
                return .openSettings
            }
        }
        return .send(trimmed)
    }
}

/// Grounded starter prompt displayed in the empty Assistant hero (#294).
struct AssistantStarterPrompt: Identifiable, Equatable {
    let id: String
    let intent: MailboxChatStarterIntent
    let icon: String
    let title: String
    let subtitle: String

    static func defaults(locale: Locale = .current) -> [Self] {
        [
            Self(
                id: "needs-me-today",
                intent: .needsMeToday,
                icon: "sun.max",
                title: String(localized: "What needs me today?", bundle: .module, locale: locale),
                subtitle: String(
                    localized: "Flagged and unread mail needing a reply",
                    bundle: .module,
                    locale: locale
                )
            ),
            Self(
                id: "who-hasnt-replied",
                intent: .whoHasntReplied,
                icon: "clock.arrow.circlepath",
                title: String(localized: "Who hasn't replied?", bundle: .module, locale: locale),
                subtitle: String(
                    localized: "Threads still waiting on someone else",
                    bundle: .module,
                    locale: locale
                )
            ),
            Self(
                id: "summarize-recent",
                intent: .summarizeRecentThreads,
                icon: "text.alignleft",
                title: String(localized: "Summarize recent threads", bundle: .module, locale: locale),
                subtitle: String(
                    localized: "Key decisions and open questions",
                    bundle: .module,
                    locale: locale
                )
            ),
            Self(
                id: "find-attachments",
                intent: .findRecentAttachments,
                icon: "paperclip",
                title: String(localized: "Find recent attachments", bundle: .module, locale: locale),
                subtitle: String(
                    localized: "PDFs, contracts, and shared files",
                    bundle: .module,
                    locale: locale
                )
            ),
        ]
    }
}

/// Full-pane Assistant sidebar destination (#294, ADR-0047 amendment): reuses
/// `MailboxChatController`, renders grounded conversation cards grouped by
/// priority, and keeps AI invocation strictly user-initiated with visible
/// provider destination labels (ADR-0051).
struct AssistantDestinationView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 26

    @AppStorage(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false

    let sourceID: MailSourceID?
    let aiBackend: (any AIBackend)?
    let aiRouteRevision: Int
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let actionSourceScope: MailboxActionAgentSourceScope
    let supportsAllMailArchive: Bool
    let executeAction: MailboxChatActionExecute?
    let toolRuntime: MailboxToolRuntime?
    let memoryStore: AgentMemoryStore?
    let activeContext: MailboxAgentActiveContext?
    let undoQueue: UndoQueue?
    let search: MailboxChatSearch
    let onOpenCard: (AssistantConversationCard) -> Void
    let onReplyCard: (AssistantConversationCard) -> Void
    let onOpenSettings: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?
    let availableAIProviders: [AIProviderConfiguration]
    let onSelectAIProvider: ((AIProviderID) -> Void)?
    let proactiveBriefing: TodayProactiveBriefing?
    let onOpenBriefingMessage: ((MailSourceID, MessageHeader) -> Void)?
    let availabilityOverride: MailboxChatAvailabilityState?

    @StateObject private var controller: MailboxChatController
    @State private var draftPrompt = ""
    @State private var chosenStarter: AssistantStarterPrompt?
    @FocusState private var promptFocused: Bool
    @State private var includeAttachmentsForNextMessage = false
    @State private var isAttachmentIndexingEnabled = false
    @State private var confirmationPhrases: [UUID: String] = [:]
    @State private var showAIConsent = false

    init(
        sourceID: MailSourceID?,
        aiBackend: (any AIBackend)?,
        aiRouteRevision: Int = 0,
        actionFolders: [Folder] = [],
        focusedFolder: Folder? = nil,
        actionSourceScope: MailboxActionAgentSourceScope = .currentMailbox,
        supportsAllMailArchive: Bool = false,
        executeAction: MailboxChatActionExecute? = nil,
        toolRuntime: MailboxToolRuntime? = nil,
        memoryStore: AgentMemoryStore? = nil,
        activeContext: MailboxAgentActiveContext? = nil,
        undoQueue: UndoQueue? = nil,
        search: @escaping MailboxChatSearch,
        onOpenCard: @escaping (AssistantConversationCard) -> Void,
        onReplyCard: @escaping (AssistantConversationCard) -> Void,
        onOpenSettings: (() -> Void)? = nil,
        onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)? = nil,
        availableAIProviders: [AIProviderConfiguration] = [],
        onSelectAIProvider: ((AIProviderID) -> Void)? = nil,
        proactiveBriefing: TodayProactiveBriefing? = nil,
        onOpenBriefingMessage: ((MailSourceID, MessageHeader) -> Void)? = nil,
        availabilityOverride: MailboxChatAvailabilityState? = nil,
        preloadedTurns: [MailboxChatTurnKind] = []
    ) {
        self.sourceID = sourceID
        self.aiBackend = aiBackend
        self.aiRouteRevision = aiRouteRevision
        self.actionFolders = actionFolders
        self.focusedFolder = focusedFolder
        self.actionSourceScope = actionSourceScope
        self.supportsAllMailArchive = supportsAllMailArchive
        self.executeAction = executeAction
        self.toolRuntime = toolRuntime
        self.memoryStore = memoryStore
        self.activeContext = activeContext
        self.undoQueue = undoQueue
        self.search = search
        self.onOpenCard = onOpenCard
        self.onReplyCard = onReplyCard
        self.onOpenSettings = onOpenSettings
        self.onScheduleFollowUpReminder = onScheduleFollowUpReminder
        self.availableAIProviders = availableAIProviders
        self.onSelectAIProvider = onSelectAIProvider
        self.proactiveBriefing = proactiveBriefing
        self.onOpenBriefingMessage = onOpenBriefingMessage
        self.availabilityOverride = availabilityOverride
        _controller = StateObject(wrappedValue: MailboxChatController(
            scope: .account,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            supportsAllMailArchive: supportsAllMailArchive,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            turns: preloadedTurns,
            search: search
        ))
    }

    private var availabilityState: MailboxChatAvailabilityState {
        availabilityOverride ?? MailboxChatAvailabilityState(
            settings: AIWriterSettings(isEnabled: aiEnabled, consentGiven: aiConsentGiven),
            hasProviderBackend: aiBackend != nil
        )
    }

    private var disabledReason: MailboxChatDisabledReason? {
        MailboxChatAvailability.disabledReason(in: availabilityState)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            #if os(iOS)
            if controller.turns.isEmpty {
                ScrollView {
                    mobileWelcome
                        .padding(.horizontal, BrevSpacing.lg)
                        .padding(.vertical, BrevSpacing.md)
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                if disabledReason != .missingBackend {
                    promptBar
                        .padding(.horizontal, BrevSpacing.md)
                        .padding(.vertical, BrevSpacing.sm)
                }
            } else {
                conversation
            }
            #else
            if controller.turns.isEmpty {
                GeometryReader { proxy in
                    ScrollView {
                        VStack {
                            Spacer(minLength: BrevSpacing.lg)
                            welcomeState
                            Spacer(minLength: BrevSpacing.xl)
                        }
                        .frame(maxWidth: 620)
                        .padding(.horizontal, BrevSpacing.xl)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .scrollContentBackground(.hidden)
                }
            } else {
                conversation
            }
            #endif
        }
        .onDisappear { controller.cancel() }
        .background(theme.bgPrimary.color)
        .onChange(of: sourceID) { _, _ in
            includeAttachmentsForNextMessage = false
            reconfigureController()
        }
        .onChange(of: aiRouteIdentity) { _, _ in
            includeAttachmentsForNextMessage = false
            reconfigureController()
        }
        .onChange(of: activeContext) { _, _ in
            includeAttachmentsForNextMessage = false
            reconfigureController()
        }
        .task(id: attachmentConsentAccountID) {
            includeAttachmentsForNextMessage = false
            refreshAttachmentIndexingAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AttachmentIndexConsentStore.didChangeNotification)) { _ in
            refreshAttachmentIndexingAvailability()
        }
        .modifier(MailboxChatAIConsentAlert(
            showAIConsent: $showAIConsent,
            aiEnabled: $aiEnabled,
            aiConsentGiven: $aiConsentGiven
        ))
    }

    @ViewBuilder
    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                let labels = Self.providerChanges(in: controller.turns, current: aiBackend?.transparencyLabel)
                ForEach(Array(controller.turns.enumerated()), id: \.offset) { index, turn in
                    if let label = labels[index] {
                        Text(verbatim: label)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    turnView(turn)
                }
                if controller.isSending {
                    HStack(spacing: BrevSpacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching local mail…", bundle: .module)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.vertical, BrevSpacing.xs)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, BrevSpacing.xl)
            .padding(.vertical, BrevSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        promptBar
            .frame(maxWidth: 680)
            .padding(.horizontal, BrevSpacing.xl)
            .padding(.vertical, BrevSpacing.md)
            .frame(maxWidth: .infinity)
    }

    #if os(iOS)
    private var mobileWelcome: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if disabledReason == .missingBackend {
                Text("Ask about your mail", bundle: .module)
                    .font(.system(.title, design: .serif, weight: .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                ForEach(AssistantStarterPrompt.defaults(locale: locale)) { starter in
                    Label {
                        Text(verbatim: starter.title)
                            .foregroundStyle(theme.textPrimary.color)
                    } icon: {
                        Image(systemName: starter.icon)
                            .foregroundStyle(theme.accent.color)
                    }
                    .padding(.vertical, BrevSpacing.xs)
                }
                Divider()
            }
            if let disabledReason {
                Text(verbatim: disabledReason.title)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                if let onOpenSettings {
                    Button(action: onOpenSettings) {
                        Label(String(localized: "AI settings", bundle: .module), systemImage: "gearshape")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            if disabledReason != .missingBackend {
                Text("Answers link to real conversations in your cached mail and only run when you press Send.", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                VStack(spacing: BrevSpacing.xs) {
                    ForEach(AssistantStarterPrompt.defaults(locale: locale)) { starter in
                        Button {
                            prepare(starter.title, starter: starter)
                        } label: {
                            HStack(spacing: BrevSpacing.md) {
                                Image(systemName: starter.icon)
                                    .foregroundStyle(theme.accent.color)
                                    .frame(width: 24)
                                Text(verbatim: starter.title)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: BrevSpacing.xs)
                                Image(systemName: "arrow.up.left")
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            .padding(.horizontal, BrevSpacing.md)
                            .frame(minHeight: 48)
                            .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text(verbatim: starter.subtitle))
                    }
                }
                if let briefing = radarBriefing {
                    proactiveRadarStrip(briefing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    private func prepare(_ question: String, starter: AssistantStarterPrompt? = nil) {
        chosenStarter = starter
        draftPrompt = question
        promptFocused = true
    }

    private var aiRouteIdentity: String {
        Self.routeIdentity(revision: aiRouteRevision, backend: aiBackend)
    }

    static func routeIdentity(revision: Int, backend: (any AIBackend)?) -> String {
        "\(revision)|\(backend?.identifier ?? "none")|\(backend?.transparencyLabel ?? "")"
    }

    private func reconfigureController() {
        controller.configure(
            scope: .account,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            supportsAllMailArchive: supportsAllMailArchive,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            search: search
        )
    }

    private var headerBar: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "sparkles")
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            if let mailbox = actionSourceScope.mailboxAddress ?? actionSourceScope.mailboxName {
                Text(verbatim: mailbox)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Assistant", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            if let label = aiBackend?.transparencyLabel {
                if availableAIProviders.count > 1, let onSelectAIProvider {
                    Menu {
                        ForEach(availableAIProviders) { provider in
                            Button {
                                onSelectAIProvider(provider.id)
                            } label: {
                                Label(
                                    "\(provider.displayName) — \(provider.transparencyLabel)",
                                    systemImage: provider.transparencyLabel == label ? "checkmark" : "sparkles"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: label)
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, BrevSpacing.sm)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(theme.bgTertiary.color))
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                } else {
                    Text(verbatim: label)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, BrevSpacing.sm)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(theme.bgTertiary.color))
                }
            }
        }
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(height: 0.5)
        }
    }

    private var welcomeState: some View {
        let starters = AssistantStarterPrompt.defaults(locale: locale)
        let columns = [
            GridItem(.flexible(), spacing: BrevSpacing.sm),
            GridItem(.flexible(), spacing: BrevSpacing.sm),
        ]
        return VStack(spacing: BrevSpacing.lg) {
            VStack(spacing: BrevSpacing.sm) {
                Text("Ask about your mail", bundle: .module)
                    .brevFont(.largeTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)

                Text(
                    "Answers link to real conversations in your cached mail and only run when you press Send.",
                    bundle: .module
                )
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
            }

            if let briefing = radarBriefing {
                proactiveRadarStrip(briefing)
            }

            LazyVGrid(columns: columns, spacing: BrevSpacing.sm) {
                ForEach(starters) { starter in
                    Button {
                        prepare(starter.title, starter: starter)
                    } label: {
                        HStack(alignment: .top, spacing: BrevSpacing.sm) {
                            Image(systemName: starter.icon)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(theme.accent.color)
                                .frame(width: 18, height: 18)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: starter.title)
                                    .brevFont(.callout)
                                    .fontWeight(.medium)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: starter.subtitle)
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(BrevSpacing.md)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: BrevRadius.md)
                                .fill(theme.bgSecondary.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: BrevRadius.md)
                                .strokeBorder(theme.border.color, lineWidth: 0.5)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md))
                    }
                    .buttonStyle(.plain)
                }
            }

            promptBar
        }
        .frame(maxWidth: .infinity)
    }

    /// The header names the current provider. Mark transitions in history without repeating it on every turn.
    static func providerChanges(in turns: [MailboxChatTurnKind], current: String?) -> [Int: String] {
        var previous = current
        var changes: [Int: String] = [:]
        for (index, turn) in turns.enumerated() {
            switch turn {
            case .user: continue
            case .streaming(_, _, let label),
                 .answer(_, _, let label),
                 .clarification(_, let label),
                 .error(_, let label),
                 .actionReview(_, let label),
                 .cleanupReview(_, let label),
                 .memoryReview(_, let label),
                 .memorySaved(_, _, let label),
                 .draftReview(_, let label),
                 .ruleReview(_, let label),
                 .smartMailboxReview(_, let label),
                 .commitmentReminders(_, let label),
                 .receiptFilingReview(_, _, let label):
                if previous != label { changes[index] = label }
                previous = label
            }
        }
        return changes
    }

    @ViewBuilder
    private func turnView(_ turn: MailboxChatTurnKind) -> some View {
        switch turn {
        case .user(let text):
            HStack {
                Spacer(minLength: BrevSpacing.xl)
                Text(verbatim: text)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: BrevRadius.lg)
                            .fill(theme.bgTertiary.color)
                    )
            }
        case .streaming(let text, let status, _):
            MailboxAgentStreamingTurnView(
                text: text,
                status: status,
                providerLabel: nil
            )
        case .answer(let text, let citations, _):
            answerTurnView(text: text, citations: citations)
        case .clarification(let text, _):
            calloutTurn(text: text, tone: .info)
        case .error(let text, _):
            calloutTurn(text: text, tone: .danger)
        case .actionReview(let plan, _):
            actionReviewCard(plan: plan)
        case .cleanupReview(let plan, _):
            MailboxAgentCleanupReviewCard(
                plan: plan,
                providerLabel: nil,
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
        case .memoryReview(let proposal, _):
            MailboxAgentMemoryReviewCard(
                proposal: proposal,
                providerLabel: nil,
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
        case .draftReview(let proposal, _):
            MailboxAgentDraftReviewCard(
                proposal: proposal,
                providerLabel: nil,
                isSaving: controller.confirmingPlanID == proposal.id,
                onSave: {
                    Task { await controller.saveDraftProposal(proposal) }
                },
                onCancel: {
                    controller.cancelDraftProposal(id: proposal.id)
                }
            )
        case .ruleReview(let proposal, _):
            MailboxAgentRuleReviewCard(
                proposal: proposal,
                providerLabel: nil,
                onConfirm: {
                    controller.confirmRuleProposal(proposal)
                },
                onCancel: {
                    controller.cancelRuleProposal(id: proposal.id)
                }
            )
        case .smartMailboxReview(let proposal, _):
            MailboxAgentSmartMailboxReviewCard(
                proposal: proposal,
                providerLabel: nil,
                onConfirm: {
                    controller.confirmSmartMailboxProposal(proposal)
                },
                onCancel: {
                    controller.cancelSmartMailboxProposal(id: proposal.id)
                }
            )
        case .commitmentReminders(let items, _):
            MailboxAgentCommitmentRemindersCard(
                commitments: items,
                providerLabel: nil,
                onRemind: { item in
                    controller.saveCommitmentReminder(item)
                },
                onDismiss: {
                    controller.dismissCommitmentReminders()
                }
            )
        case .receiptFilingReview(let proposal, let accountID, _):
            MailboxAgentReceiptFilingReviewCard(
                proposal: proposal,
                providerLabel: nil,
                isExecuting: controller.isSending,
                onConfirm: {
                    Task { await controller.confirmReceiptFiling(proposal, accountID: accountID) }
                },
                onCancel: {
                    controller.cancelReceiptFiling(proposal)
                }
            )
        }
    }

    private func answerTurnView(
        text: String,
        citations: [MailboxChatCitation]
    ) -> some View {
        let presentation = AssistantAnswerCardsBuilder.build(citations: citations, locale: locale)
        return VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Text(verbatim: text)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)

            if !presentation.summaryChips.isEmpty {
                HStack(spacing: BrevSpacing.xs) {
                    ForEach(presentation.summaryChips, id: \.self) { chip in
                        Text(verbatim: chip)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(theme.bgSecondary.color))
                    }
                }
            }

            ForEach(presentation.sections) { section in
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(verbatim: section.kind.title)
                        .brevFont(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textSecondary.color)
                    ForEach(section.cards) { card in
                        conversationCardView(card)
                    }
                }
            }

            if !presentation.actionChips.isEmpty {
                HStack(spacing: BrevSpacing.xs) {
                    ForEach(presentation.actionChips) { chip in
                        Button {
                            handleActionChip(chip)
                        } label: {
                            Text(verbatim: chip.title)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textPrimary.color)
                                .padding(.horizontal, BrevSpacing.sm)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.bgSecondary.color))
                                .overlay(
                                    Capsule().strokeBorder(theme.border.color, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func conversationCardView(_ card: AssistantConversationCard) -> some View {
        Button {
            onOpenCard(card)
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                Text(verbatim: InitialsAvatar.initials(displayName: card.senderName, email: card.senderEmail))
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: avatarSize, height: avatarSize)
                    .background(Circle().fill(theme.bgTertiary.color))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: BrevSpacing.xs) {
                        Text(verbatim: card.senderName)
                            .brevFont(.callout)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        ForEach(card.tags) { tag in
                            Text(verbatim: tag.title)
                                .brevFont(.caption)
                                .foregroundStyle(tag == .urgent ? theme.accent.color : theme.textSecondary.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(theme.bgTertiary.color))
                        }
                        Spacer(minLength: BrevSpacing.xs)
                        Text(verbatim: card.date.formatted(.dateTime.day().month(.abbreviated).locale(locale)))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textTertiary.color)
                            .monospacedDigit()
                    }
                    Text(verbatim: card.subject)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    if !card.snippet.isEmpty {
                        Text(verbatim: card.snippet)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
            }
            .padding(BrevSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.md)
                    .fill(theme.bgSecondary.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: BrevRadius.md)
                    .strokeBorder(theme.border.color, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md))
        }
        .buttonStyle(.plain)
    }

    private func actionReviewCard(plan: MailboxActionAgentPlan) -> some View {
        let phraseBinding = Binding(
            get: { confirmationPhrases[plan.id] ?? "" },
            set: { confirmationPhrases[plan.id] = $0 }
        )
        let confirmTitle = plan.asksForTypedPhrase
            ? String(localized: "Confirm", bundle: .module)
            : MailboxActionAgentReviewPresentation.confirmButtonTitle(
                for: plan.operation, count: plan.matchingMessageIDs.count
            )
        return VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(verbatim: plan.request)
                .brevFont(.callout)
                .foregroundStyle(theme.textPrimary.color)
            Text(verbatim: plan.confirmationChallenge.prompt)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            if !plan.sampleMessages.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(plan.sampleMessages) { sample in
                        Text(verbatim: "\(sample.sender) — \(sample.subject)")
                            .brevFont(.caption)
                            .foregroundStyle(theme.textTertiary.color)
                            .lineLimit(1)
                    }
                }
            }
            HStack(spacing: BrevSpacing.sm) {
                if plan.asksForTypedPhrase {
                    TextField(plan.confirmationChallenge.requiredPhrase, text: phraseBinding)
                        .textFieldStyle(.roundedBorder)
                } else {
                    Button(String(localized: "Cancel", bundle: .module)) {
                        controller.cancelActionReview(planID: plan.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.confirmingPlanID == plan.id)
                    Spacer(minLength: 0)
                }
                Button(confirmTitle) {
                    let typed = plan.asksForTypedPhrase
                        ? confirmationPhrases[plan.id] ?? ""
                        : plan.confirmationChallenge.requiredPhrase
                    Task {
                        await controller.confirmAction(planID: plan.id, phrase: typed)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent.color)
                .disabled(
                    controller.confirmingPlanID == plan.id
                        || (plan.asksForTypedPhrase
                            && phraseBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            != plan.confirmationChallenge.requiredPhrase)
                )
            }
        }
        .padding(BrevSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }

    private func calloutTurn(text: String, tone: BrevInlineStatusTone) -> some View {
        BrevInlineStatus(message: text, tone: tone)
            .brevInlineStatusPlacement(.form)
    }

    private var promptAxis: Axis {
        #if os(iOS)
        .vertical
        #else
        .horizontal
        #endif
    }

    private var promptBar: some View {
        HStack(spacing: BrevSpacing.sm) {
            TextField(
                String(localized: "Ask anything about your mail…", bundle: .module),
                text: $draftPrompt,
                axis: promptAxis
            )
            .lineLimit(1 ... 4)
            .focused($promptFocused)
            .textFieldStyle(.plain)
            .brevFont(.body)
            .onSubmit {
                submitComposerPrompt()
            }
            if canIncludeAttachmentsForNextMessage {
                AttachmentReadingToggle(isIncluded: $includeAttachmentsForNextMessage, compact: true)
                    .disabled(controller.isSending)
            }
            Button {
                submitComposerPrompt()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.accent.color)
                #if os(iOS)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                #endif
            }
            .buttonStyle(.plain)
            .disabled(draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.isSending)
            .accessibilityLabel(String(localized: "Send", bundle: .module))
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.lg)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.lg)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }

    private var attachmentConsentAccountID: String? {
        sourceID?.accountID ?? activeContext?.accountID
    }

    private var canIncludeAttachmentsForNextMessage: Bool {
        toolRuntime != nil && isAttachmentIndexingEnabled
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

    private func submitComposerPrompt() {
        let allowAttachments = canIncludeAttachmentsForNextMessage && includeAttachmentsForNextMessage
        // Indexed attachment text is only available via the consent-aware tool runner.
        let intent = !allowAttachments && chosenStarter?.title == draftPrompt ? chosenStarter?.intent : nil
        submit(draftPrompt, starterIntent: intent, allowAttachmentReading: allowAttachments)
    }

    private func submit(
        _ prompt: String,
        starterIntent: MailboxChatStarterIntent? = nil,
        allowAttachmentReading: Bool = false
    ) {
        switch AssistantPromptSubmissionGate.evaluate(
            prompt: prompt,
            isSending: controller.isSending,
            disabledReason: disabledReason
        ) {
        case .ignore:
            return
        case .requestConsent:
            showAIConsent = true
        case .openSettings:
            onOpenSettings?()
        case .send(let trimmed):
            includeAttachmentsForNextMessage = false
            draftPrompt = ""
            chosenStarter = nil
            promptFocused = false
            Task {
                await controller.send(
                    userText: trimmed,
                    starterIntent: starterIntent,
                    allowAttachmentReading: allowAttachmentReading
                )
            }
        }
    }

    private var nextMeeting: ProactiveScheduleItem? {
        guard let briefing = proactiveBriefing, toolRuntime != nil,
              aiBackend?.capabilities.contains(.toolCalling) == true,
              aiBackend?.capabilities.contains(.externalAgentSession) == false else { return nil }
        return briefing.schedule.todayEvents.first { !$0.isAllDay && $0.start >= briefing.generatedAt }
    }

    private var radarBriefing: TodayProactiveBriefing? {
        guard let briefing = proactiveBriefing,
              nextMeeting != nil || !briefing.schedule.conflicts.isEmpty || !briefing.schedule.inviteCollisions.isEmpty
              || !briefing.alerts.isEmpty || briefing.quickSweep.compactSummaryLine() != nil else { return nil }
        return briefing
    }

    private func proactiveRadarStrip(_ briefing: TodayProactiveBriefing) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Today's radar", bundle: .module)
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if let nextMeeting {
                    Button {
                        prepare(String(localized: "Prepare me for my next meeting. Find related emails and open tasks.",
                                       bundle: .module, locale: locale))
                    } label: {
                        proactiveRadarRow(
                            icon: "calendar", tint: theme.accent.color,
                            title: String(localized: "Prepare for my next meeting", bundle: .module, locale: locale),
                            subtitle: nextMeeting.title
                        )
                    }
                    .buttonStyle(.plain)
                }
                if !briefing.schedule.conflicts.isEmpty {
                    let count = briefing.schedule.conflicts.count
                    Button {
                        prepare(String(
                            localized: "Review my scheduling conflicts and duplicate bookings today and suggest how to resolve them.",
                            bundle: .module,
                            locale: locale
                        ))
                    } label: {
                        proactiveRadarRow(
                            icon: "exclamationmark.triangle.fill",
                            tint: theme.warning.color,
                            title: count == 1
                                ? String(localized: "1 calendar conflict today", bundle: .module, locale: locale)
                                : String(localized: "\(count) calendar conflicts today", bundle: .module, locale: locale),
                            subtitle: briefing.schedule.conflicts.first?.primary.event.summary ?? ""
                        )
                    }
                    .buttonStyle(.plain)
                }

                ForEach(briefing.schedule.inviteCollisions.prefix(2)) { item in
                    Button {
                        if let onOpenBriefingMessage {
                            onOpenBriefingMessage(item.sourceID, item.header)
                        } else {
                            prepare(String(
                                localized: "Check if the invite \"\(item.inviteTitle)\" conflicts with my schedule.",
                                bundle: .module,
                                locale: locale
                            ))
                        }
                    } label: {
                        proactiveRadarRow(
                            icon: "calendar.badge.exclamationmark",
                            tint: theme.warning.color,
                            title: String(localized: "Invite conflict", bundle: .module, locale: locale),
                            subtitle: item.inviteTitle
                        )
                    }
                    .buttonStyle(.plain)
                }

                ForEach(briefing.alerts.prefix(2)) { alert in
                    let tint: Color = alert.kind == .billingFailure
                        ? theme.danger.color
                        : alert.kind == .opsFailure ? theme.warning.color : theme.info.color
                    Button {
                        if let onOpenBriefingMessage {
                            onOpenBriefingMessage(alert.sourceID, alert.header)
                        } else {
                            prepare(alert.header.subject)
                        }
                    } label: {
                        proactiveRadarRow(
                            icon: alert.kind.systemImage,
                            tint: tint,
                            title: "\(alert.reasonLabel) · \(alert.header.from.name ?? alert.header.from.email)",
                            subtitle: alert.header.subject
                        )
                    }
                    .buttonStyle(.plain)
                }

                if let sweepSummary = briefing.quickSweep.compactSummaryLine() {
                    Button {
                        prepare(String(
                            localized: "Help me review and clean up \(sweepSummary) in my inbox.",
                            bundle: .module,
                            locale: locale
                        ))
                    } label: {
                        proactiveRadarRow(
                            icon: "sparkles.rectangle.stack",
                            tint: theme.accent.color,
                            title: String(localized: "Quick sweep available", bundle: .module, locale: locale),
                            subtitle: sweepSummary
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }

    private func proactiveRadarRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String
    ) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .brevFont(.callout)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: BrevSpacing.xs)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func handleActionChip(_ chip: AssistantAnswerActionChip) {
        switch chip {
        case .reply(_, let card):
            onReplyCard(card)
        case .followUpPrompt(let prompt):
            prepare(prompt)
        case .archiveUpdates(_, let cards):
            guard !cards.isEmpty else { return }
            controller.stageArchiveCards(cards)
        }
    }
}
