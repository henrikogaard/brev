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

/// Ask Brev beside a message or a folder: the conversation above one question
/// field. The Mac's AI Sidebar and the iPhone sheet show it; the full page is
/// ``AssistantDestinationView``.
struct MailboxChatPanel: View {
    @Environment(\.locale) private var locale
    @Environment(\.mailboxChatProfileID) private var profileID

    @BrevPreference(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @BrevPreference(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false

    let scope: MailboxChatScope
    let sourceID: MailSourceID?
    private let scopeContext: MailboxChatScopeContext
    let aiBackend: (any AIBackend)?
    let aiRouteRevision: Int
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let actionSourceScope: MailboxActionAgentSourceScope
    /// Whether archiving means moving to All Mail, as in Gmail.
    let supportsAllMailArchive: Bool
    let actionProviderLabel: String
    let executeAction: MailboxChatActionExecute?
    let toolRuntime: MailboxToolRuntime?
    let memoryStore: AgentMemoryStore?
    let activeContext: MailboxAgentActiveContext?
    let undoQueue: UndoQueue?
    let search: MailboxChatSearch
    let threadSearch: MailboxChatThreadSearch?
    let onOpenCitation: (MailboxChatCitation) -> Void
    /// Absent when the host has no Settings to open; the setup button is then left out.
    let onOpenSettings: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?

    private var draft: Binding<String> { $controller.draft }
    @State private var showAIConsent = false
    @State private var chosenStarter: AssistantStarterPrompt?
    @FocusState private var isFieldFocused: Bool
    @State private var includeAttachmentsForNextMessage = false
    @State private var isAttachmentIndexingEnabled = false
    private var selectedChipKind: MailboxChatScopeChipKind { controller.selectedChip(in: scopeContext) }
    @StateObject private var controller: MailboxChatController

    init(
        scope: MailboxChatScope,
        sharedController: MailboxChatController? = nil,
        sourceID: MailSourceID? = nil,
        senderDisplayName: String? = nil,
        aiBackend: (any AIBackend)?,
        aiRouteRevision: Int = 0,
        actionFolders: [Folder] = [],
        focusedFolder: Folder? = nil,
        focusedFolderDisplayName: String? = nil,
        actionSourceScope: MailboxActionAgentSourceScope = .currentMailbox,
        supportsAllMailArchive: Bool = false,
        actionProviderLabel: String = MailboxChatController.localActionProviderLabel,
        executeAction: MailboxChatActionExecute? = nil,
        toolRuntime: MailboxToolRuntime? = nil,
        memoryStore: AgentMemoryStore? = nil,
        activeContext: MailboxAgentActiveContext? = nil,
        undoQueue: UndoQueue? = nil,
        search: @escaping MailboxChatSearch = { _, _ in [] },
        threadSearch: MailboxChatThreadSearch? = nil,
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
            senderName: senderDisplayName,
            activeContext: activeContext,
            actionFolders: actionFolders
        )
        let initialChipKind = context.defaultChipKind
        let initialScope = context.scope(for: initialChipKind) ?? scope

        self.scope = scope
        self.sourceID = sourceID
        scopeContext = context
        self.aiBackend = aiBackend
        self.aiRouteRevision = aiRouteRevision
        self.actionFolders = actionFolders
        self.focusedFolder = focusedFolder
        self.actionSourceScope = actionSourceScope
        self.supportsAllMailArchive = supportsAllMailArchive
        self.actionProviderLabel = actionProviderLabel
        self.executeAction = executeAction
        self.toolRuntime = toolRuntime
        self.memoryStore = memoryStore
        self.activeContext = activeContext
        self.undoQueue = undoQueue
        self.search = search
        self.threadSearch = threadSearch
        self.onOpenCitation = onOpenCitation
        self.onOpenSettings = onOpenSettings
        self.onScheduleFollowUpReminder = onScheduleFollowUpReminder
        _controller = StateObject(wrappedValue: sharedController ?? MailboxChatController(
            scope: initialScope,
            sourceID: sourceID,
            aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: context.inbox ?? focusedFolder,
            actionSourceScope: actionSourceScope,
            supportsAllMailArchive: supportsAllMailArchive,
            actionProviderLabel: actionProviderLabel,
            executeAction: executeAction,
            toolRuntime: toolRuntime,
            memoryStore: memoryStore,
            activeContext: activeContext,
            undoQueue: undoQueue,
            onScheduleFollowUpReminder: onScheduleFollowUpReminder,
            turns: initialTurns,
            store: initialTurns.isEmpty ? .shared : nil,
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

        VStack(spacing: 0) {
            if controller.historyUnavailable { MailboxChatStorageWarning() }
            if showsCurrentSession, !controller.turns.isEmpty {
                AssistantTranscript(
                    controller: controller,
                    currentService: aiBackend?.transparencyLabel,
                    folderName: { id in actionFolders.first { $0.id == id }?.name },
                    onOpen: { onOpenCitation($0.citation) },
                    onAskAgain: { ask($0, origin: .retry) }
                )
                Group {
                    if let disabledReason {
                        AssistantBlockedNotice(
                            reason: disabledReason,
                            onOpenSettings: onOpenSettings,
                            onTurnOn: { showAIConsent = true }
                        )
                    } else {
                        promptBar
                    }
                }
                .padding(BrevSpacing.md)
            } else if let disabledReason {
                AssistantSetupState(
                    reason: disabledReason,
                    onOpenSettings: onOpenSettings,
                    onTurnOn: { showAIConsent = true }
                )
            } else {
                suggestions
                    .disabled(!showsCurrentSession)
                promptBar
                    .padding(BrevSpacing.md)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .aiConsentPrompt(isPresented: $showAIConsent, backend: aiBackend) { isFieldFocused = true }
        .task(id: controllerConfigurationID) {
            let thread = await controller.prepareHistory(
                scope: effectiveScope, sourceID: sourceID, threadSearch: threadSearch
            )
            guard !Task.isCancelled else { return }
            controller.configure(
                scope: effectiveScope,
                sourceID: sourceID,
                aiBackend: aiBackend,
                aiRouteRevision: aiRouteRevision,
                actionFolders: actionFolders,
                focusedFolder: chatFolder,
                actionSourceScope: actionSourceScope,
                supportsAllMailArchive: supportsAllMailArchive,
                actionProviderLabel: actionProviderLabel,
                executeAction: controllerExecuteAction,
                toolRuntime: toolRuntime,
                memoryStore: memoryStore,
                activeContext: activeContext,
                undoQueue: undoQueue,
                onScheduleFollowUpReminder: onScheduleFollowUpReminder,
                profileID: profileID,
                thread: thread,
                search: controllerSearch
            )
        }
        .onChange(of: controllerConfigurationID) { _, _ in
            includeAttachmentsForNextMessage = false
            chosenStarter = nil
        }
        .task(id: attachmentConsentAccountID) {
            includeAttachmentsForNextMessage = false
            refreshAttachmentIndexingAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AttachmentIndexConsentStore.didChangeNotification)) { _ in
            refreshAttachmentIndexingAvailability()
        }
    }

    /// Example questions right above the field, where the hand already is.
    private var suggestions: some View {
        GeometryReader { proxy in
            ScrollView {
                AssistantSuggestionList(
                    suggestions: AssistantStarterPrompt.suggestions(for: effectiveScope, locale: locale)
                ) { starter in
                    chosenStarter = starter
                    draft.wrappedValue = starter.title
                    isFieldFocused = true
                }
                .padding(.horizontal, BrevSpacing.sm)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var promptBar: some View {
        AssistantPromptBar(
            text: showsCurrentSession ? draft : .constant(""),
            isFocused: $isFieldFocused,
            prompt: effectiveScope.fieldPrompt,
            scope: promptScope,
            includesAttachments: canIncludeAttachmentsForNextMessage ? $includeAttachmentsForNextMessage : nil,
            service: aiBackend.map { AssistantPromptService(label: $0.transparencyLabel) },
            isWorking: controller.isSending,
            onSend: { ask(draft.wrappedValue, origin: .composer) },
            onStop: { controller.cancel() },
            onStartOver: controller.turns.isEmpty ? nil : { controller.startOver() },
            savesHistory: controller.supportsPersistence ? $controller.savesHistory : nil
        )
        .disabled(!showsCurrentSession)
    }

    private var promptScope: AssistantPromptScope {
        scopeContext.promptScope(selected: selectedChipKind) { kind in
            includeAttachmentsForNextMessage = false
            controller.selectChip(kind, in: scopeContext)
        }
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

    private var availabilityState: MailboxChatAvailabilityState {
        MailboxChatAvailabilityState(
            settings: AIWriterSettings(isEnabled: aiEnabled, consentGiven: aiConsentGiven),
            hasProviderBackend: aiBackend != nil
        )
    }

    private var disabledReason: MailboxChatDisabledReason? {
        MailboxChatAvailability.disabledReason(in: availabilityState)
    }

    private var showsCurrentSession: Bool {
        controller.matchesSession(
            scope: effectiveScope, sourceID: sourceID, aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision, focusedFolder: chatFolder, profileID: profileID, activeContext: activeContext
        )
    }

    private var controllerConfigurationID: MailboxChatConfigurationID {
        MailboxChatConfigurationID(
            selectedChipKind: selectedChipKind,
            scopeTitle: scopeContext.chipTitle(for: selectedChipKind),
            sourceID: sourceID,
            aiBackendIdentifier: aiBackend?.identifier,
            aiRouteRevision: aiRouteRevision,
            actionFolders: actionFolders,
            focusedFolder: focusedFolder,
            actionSourceScope: actionSourceScope,
            activeContext: activeContext,
            profileID: profileID
        )
    }

    private var effectiveScope: MailboxChatScope {
        scopeContext.scope(for: selectedChipKind) ?? scope
    }

    private var chatFolder: Folder? {
        selectedChipKind == .inbox ? scopeContext.inbox : focusedFolder
    }

    private func ask(_ question: String, origin: MailboxChatController.SubmissionOrigin) {
        guard showsCurrentSession else { return }
        switch AssistantPromptSubmissionGate.evaluate(
            prompt: question, isSending: controller.isSending, disabledReason: disabledReason
        ) {
        case .ignore:
            break
        case .requestConsent:
            showAIConsent = true
        case .openSettings:
            onOpenSettings?()
        case .send(let question):
            let allowAttachments = canIncludeAttachmentsForNextMessage && includeAttachmentsForNextMessage
            // Attachment text is only read by the runner that checks the consent for it.
            let starter = !allowAttachments && chosenStarter?.title == question ? chosenStarter?.intent : nil
            if origin == .composer {
                includeAttachmentsForNextMessage = false
                chosenStarter = nil
            }
            controller.submit(
                userText: question, starterIntent: starter, allowAttachmentReading: allowAttachments, origin: origin,
                visibleSelection: (activeContext, chatFolder)
            )
        }
    }
}

/// Compare the folder array by value, avoiding stringifying every folder on every streamed update.
struct MailboxChatConfigurationID: Equatable {
    let selectedChipKind: MailboxChatScopeChipKind
    let scopeTitle: String
    let sourceID: MailSourceID?
    let aiBackendIdentifier: String?
    var aiRouteRevision = 0
    let actionFolders: [Folder]
    let focusedFolder: Folder?
    let actionSourceScope: MailboxActionAgentSourceScope
    var activeContext: MailboxAgentActiveContext?
    var profileID = MailProfile.allMailboxesID
}
