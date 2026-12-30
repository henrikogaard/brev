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

/// An example question that fills the field (#294). Its intent finds the mail by
/// date, state or attachment instead of by the words of the question.
struct AssistantStarterPrompt: Identifiable, Equatable {
    let id: String
    let intent: MailboxChatStarterIntent
    let icon: String
    let title: String

    static func defaults(locale: Locale = .current) -> [Self] {
        [
            Self(
                id: "needs-me-today",
                intent: .needsMeToday,
                icon: "sun.max",
                title: String(localized: "What needs me today?", bundle: .module, locale: locale)
            ),
            Self(
                id: "who-hasnt-replied",
                intent: .whoHasntReplied,
                icon: "clock.arrow.circlepath",
                title: String(localized: "Who hasn't replied?", bundle: .module, locale: locale)
            ),
            Self(
                id: "summarize-recent",
                intent: .summarizeRecentThreads,
                icon: "text.alignleft",
                title: String(localized: "Summarize recent conversations", bundle: .module, locale: locale)
            ),
            Self(
                id: "find-attachments",
                intent: .findRecentAttachments,
                icon: "paperclip",
                title: String(localized: "Find recent attachments", bundle: .module, locale: locale)
            ),
        ]
    }

    /// The ones that make sense for one sender, one folder or the whole mailbox.
    static func suggestions(for scope: MailboxChatScope, locale: Locale = .current) -> [Self] {
        if case .thread = scope {
            return [Self(
                id: "summarize-thread", intent: .summarizeRecentThreads, icon: "text.alignleft",
                title: String(localized: "Summarize this thread", bundle: .module, locale: locale)
            )]
        }
        return defaults(locale: locale).filter { starter in
            switch scope {
            case .thread: false
            case .account: true
            // Who hasn't replied is found in Sent, not in this folder.
            case .folder: starter.intent != .whoHasntReplied
            case .sender: starter.intent == .summarizeRecentThreads || starter.intent == .findRecentAttachments
            }
        }
    }
}

/// Ask Brev as a page of its own (#294, ADR-0047 amendment): the question field
/// with examples first, then the conversation. A service only gets text when Send
/// is pressed, and its name is always under the field (ADR-0051).
struct AssistantDestinationView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.mailboxChatProfileID) private var profileID

    @AppStorage(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false

    let sourceID: MailSourceID?
    private let scopeContext: MailboxChatScopeContext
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
    let threadSearch: MailboxChatThreadSearch?
    let onOpenCard: (AssistantConversationCard) -> Void
    let onReplyCard: (AssistantConversationCard) -> Void
    let onOpenSettings: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?
    let availableAssistants: [AIAssistantOption]
    let onSelectAssistant: ((AIAssistantChoice.Assistant) -> Void)?
    let proactiveBriefing: TodayProactiveBriefing?
    let onOpenBriefingMessage: ((MailSourceID, MessageHeader) -> Void)?
    let availabilityOverride: MailboxChatAvailabilityState?

    @StateObject private var controller: MailboxChatController
    @State private var chosenStarter: AssistantStarterPrompt?
    @FocusState private var promptFocused: Bool
    @State private var includeAttachmentsForNextMessage = false
    @State private var isAttachmentIndexingEnabled = false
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
        threadSearch: MailboxChatThreadSearch? = nil,
        onOpenCard: @escaping (AssistantConversationCard) -> Void,
        onReplyCard: @escaping (AssistantConversationCard) -> Void,
        onOpenSettings: (() -> Void)? = nil,
        onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)? = nil,
        availableAssistants: [AIAssistantOption] = [],
        onSelectAssistant: ((AIAssistantChoice.Assistant) -> Void)? = nil,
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
        self.threadSearch = threadSearch
        self.onOpenCard = onOpenCard
        self.onReplyCard = onReplyCard
        self.onOpenSettings = onOpenSettings
        self.onScheduleFollowUpReminder = onScheduleFollowUpReminder
        self.availableAssistants = availableAssistants
        self.onSelectAssistant = onSelectAssistant
        self.proactiveBriefing = proactiveBriefing
        self.onOpenBriefingMessage = onOpenBriefingMessage
        self.availabilityOverride = availabilityOverride
        let context = MailboxMailContextScopeWiring.chatScopeContext(
            mailboxChatScope: .account, sourceID: sourceID, focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope, activeContext: activeContext, actionFolders: actionFolders
        )
        scopeContext = context
        _controller = StateObject(wrappedValue: MailboxChatController(
            scope: context.scope(for: context.defaultChipKind) ?? .account,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: context.inbox ?? focusedFolder,
            actionSourceScope: actionSourceScope,
            supportsAllMailArchive: supportsAllMailArchive,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            turns: preloadedTurns,
            store: preloadedTurns.isEmpty ? .shared : nil,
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
            if controller.historyUnavailable { MailboxChatStorageWarning() }
            if showsCurrentSession, !controller.turns.isEmpty {
                AssistantTranscript(
                    controller: controller,
                    currentService: aiBackend?.transparencyLabel,
                    maxWidth: Self.contentWidth,
                    folderName: { id in actionFolders.first { $0.id == id }?.name },
                    onOpen: onOpenCard,
                    onReply: onReplyCard,
                    onAskAgain: { submit($0) }
                )
                bottomBar
            } else if let disabledReason {
                AssistantSetupState(
                    reason: disabledReason,
                    onOpenSettings: onOpenSettings,
                    onTurnOn: { showAIConsent = true }
                )
            } else {
                welcome
            }
        }
        .onDisappear { controller.cancel() }
        .background(theme.bgPrimary.color)
        .task(id: configurationID) {
            includeAttachmentsForNextMessage = false
            chosenStarter = nil
            let thread = await controller.prepareHistory(
                scope: effectiveScope, sourceID: sourceID, threadSearch: threadSearch
            )
            guard !Task.isCancelled else { return }
            reconfigureController(thread: thread)
        }
        .task(id: attachmentConsentAccountID) {
            includeAttachmentsForNextMessage = false
            refreshAttachmentIndexingAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AttachmentIndexConsentStore.didChangeNotification)) { _ in
            refreshAttachmentIndexingAvailability()
        }
        .aiConsentPrompt(isPresented: $showAIConsent, backend: aiBackend) { promptFocused = true }
    }

    private static let contentWidth: CGFloat = 640

    // MARK: - Before the first question

    #if os(iOS)
    /// The field stays at the bottom, within reach of the thumb.
    private var welcome: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    Text(verbatim: introduction)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, BrevSpacing.sm)
                    examples
                }
                .frame(maxWidth: Self.contentWidth, alignment: .leading)
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.lg)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            bottomBar
        }
    }
    #else
    private var welcome: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: BrevSpacing.xl) {
                    VStack(spacing: BrevSpacing.sm) {
                        Text("Ask about your mail", bundle: .module)
                            .brevFont(.title)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: introduction)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    promptBar
                    examples
                }
                .frame(maxWidth: Self.contentWidth)
                .padding(BrevSpacing.xl)
                // A little above the middle, where the eye starts.
                .padding(.bottom, proxy.size.height * 0.08)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
    #endif

    private var introduction: String {
        String(localized: "Ask in your own words. Answers link to the messages they come from.", bundle: .module)
    }

    @ViewBuilder
    private var examples: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            groupTitle(String(localized: "Examples", bundle: .module))
            AssistantSuggestionList(suggestions: AssistantStarterPrompt.suggestions(
                for: effectiveScope,
                locale: locale
            )) { starter in
                prepare(starter.title, starter: starter)
            }
        }
        if selectedChipKind == .account || selectedChipKind == .inbox, let briefing = radarBriefing {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                groupTitle(String(localized: "Today", bundle: .module))
                todayRows(briefing)
            }
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(verbatim: title)
            .brevFont(.callout)
            .fontWeight(.semibold)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.horizontal, BrevSpacing.sm)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - The field

    private var bottomBar: some View {
        Group {
            if let disabledReason {
                AssistantBlockedNotice(
                    reason: disabledReason, onOpenSettings: onOpenSettings, onTurnOn: { showAIConsent = true }
                )
            } else {
                promptBar
            }
        }
        .frame(maxWidth: Self.contentWidth)
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.top, BrevSpacing.sm)
        .padding(.bottom, BrevSpacing.md)
        .frame(maxWidth: .infinity)
    }

    private var promptBar: some View {
        AssistantPromptBar(
            text: showsCurrentSession ? $controller.draft : .constant(""),
            isFocused: $promptFocused,
            prompt: effectiveScope.fieldPrompt,
            scope: scopeContext.promptScope(selected: selectedChipKind) { kind in
                includeAttachmentsForNextMessage = false
                controller.selectChip(kind, in: scopeContext)
            },
            includesAttachments: canIncludeAttachmentsForNextMessage ? $includeAttachmentsForNextMessage : nil,
            service: aiBackend.map {
                AssistantPromptService(
                    label: $0.transparencyLabel, choices: availableAssistants, onSelect: onSelectAssistant
                )
            },
            isWorking: controller.isSending,
            onSend: submitComposerPrompt,
            onStop: { controller.cancel() },
            onStartOver: controller.turns.isEmpty ? nil : { controller.startOver() },
            savesHistory: controller.supportsPersistence ? $controller.savesHistory : nil
        )
        .disabled(!showsCurrentSession)
    }

    private func prepare(_ question: String, starter: AssistantStarterPrompt? = nil) {
        guard showsCurrentSession else { return }
        chosenStarter = starter
        controller.draft = question
        promptFocused = true
    }

    private var selectedChipKind: MailboxChatScopeChipKind { controller.selectedChip(in: scopeContext) }
    private var effectiveScope: MailboxChatScope { scopeContext.scope(for: selectedChipKind) ?? .account }
    private var chatFolder: Folder? { selectedChipKind == .inbox ? scopeContext.inbox : focusedFolder }

    private var showsCurrentSession: Bool {
        controller.matchesSession(
            scope: effectiveScope, sourceID: sourceID, aiBackend: aiBackend, aiRouteRevision: aiRouteRevision,
            focusedFolder: chatFolder, profileID: profileID
        )
    }

    private var configurationID: MailboxChatConfigurationID {
        MailboxChatConfigurationID(
            selectedChipKind: selectedChipKind, scopeTitle: scopeContext.chipTitle(for: selectedChipKind),
            sourceID: sourceID, aiBackendIdentifier: Self.routeIdentity(revision: aiRouteRevision, backend: aiBackend),
            aiRouteRevision: aiRouteRevision, actionFolders: actionFolders, focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope, activeContext: activeContext,
            profileID: profileID
        )
    }

    static func routeIdentity(revision: Int, backend: (any AIBackend)?) -> String {
        "\(revision)|\(backend?.identifier ?? "none")|\(backend?.transparencyLabel ?? "")"
    }

    private func reconfigureController(thread: ConversationSnapshot?) {
        controller.configure(
            scope: effectiveScope,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: chatFolder,
            actionSourceScope: actionSourceScope,
            supportsAllMailArchive: supportsAllMailArchive,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            profileID: profileID,
            thread: thread,
            search: search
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
        let intent = !allowAttachments && chosenStarter?.title == controller.draft ? chosenStarter?.intent : nil
        submit(controller.draft, starterIntent: intent, allowAttachmentReading: allowAttachments)
    }

    private func submit(
        _ prompt: String,
        starterIntent: MailboxChatStarterIntent? = nil,
        allowAttachmentReading: Bool = false
    ) {
        guard showsCurrentSession else { return }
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
            controller.draft = ""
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

    /// What today's calendar and mail suggest asking about, or opening.
    private func todayRows(_ briefing: TodayProactiveBriefing) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let nextMeeting {
                AssistantLinkRow(
                    icon: "calendar", tint: nil,
                    title: String(localized: "Prepare for my next meeting", bundle: .module, locale: locale),
                    detail: nextMeeting.title
                ) {
                    prepare(String(
                        localized: "Prepare me for my next meeting. Find related emails and open tasks.",
                        bundle: .module, locale: locale
                    ))
                }
            }
            if !briefing.schedule.conflicts.isEmpty {
                let count = briefing.schedule.conflicts.count
                AssistantLinkRow(
                    icon: "exclamationmark.triangle", tint: theme.warning.color,
                    title: count == 1
                        ? String(localized: "1 calendar conflict today", bundle: .module, locale: locale)
                        : String(localized: "\(count) calendar conflicts today", bundle: .module, locale: locale),
                    detail: briefing.schedule.conflicts.first?.primary.event.summary
                ) {
                    prepare(String(
                        localized: "Review my scheduling conflicts and duplicate bookings today and suggest how to resolve them.",
                        bundle: .module, locale: locale
                    ))
                }
            }
            ForEach(briefing.schedule.inviteCollisions.prefix(2)) { item in
                AssistantLinkRow(
                    icon: "calendar.badge.exclamationmark", tint: theme.warning.color,
                    title: String(localized: "Overlapping invitation", bundle: .module, locale: locale),
                    detail: item.inviteTitle
                ) {
                    if let onOpenBriefingMessage {
                        onOpenBriefingMessage(item.sourceID, item.header)
                    } else {
                        prepare(String(
                            localized: "Check if the invitation “\(item.inviteTitle)” overlaps with anything in my calendar.",
                            bundle: .module, locale: locale
                        ))
                    }
                }
            }
            ForEach(briefing.alerts.prefix(2)) { alert in
                AssistantLinkRow(
                    icon: alert.kind.systemImage,
                    tint: alert.kind == .billingFailure ? theme.danger.color
                        : alert.kind == .opsFailure ? theme.warning.color : nil,
                    title: "\(alert.reasonLabel) · \(alert.header.from.name ?? alert.header.from.email)",
                    detail: alert.header.subject
                ) {
                    if let onOpenBriefingMessage {
                        onOpenBriefingMessage(alert.sourceID, alert.header)
                    } else {
                        prepare(alert.header.subject)
                    }
                }
            }
            if let summary = briefing.quickSweep.compactSummaryLine() {
                AssistantLinkRow(
                    icon: "tray.and.arrow.down", tint: nil,
                    title: String(localized: "Ready to clean up", bundle: .module, locale: locale),
                    detail: summary
                ) {
                    prepare(String(
                        localized: "Help me review and clean up \(summary) in my inbox.",
                        bundle: .module, locale: locale
                    ))
                }
            }
        }
    }
}
