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
    /// Whether archiving means moving to All Mail, as in Gmail.
    let supportsAllMailArchive: Bool
    let actionProviderLabel: String
    let executeAction: MailboxChatActionExecute?
    let toolRuntime: MailboxToolRuntime?
    let memoryStore: AgentMemoryStore?
    let activeContext: MailboxAgentActiveContext?
    let undoQueue: UndoQueue?
    let search: MailboxChatSearch
    let onOpenCitation: (MailboxChatCitation) -> Void
    /// Absent when the host has no Settings to open; the setup button is then left out.
    let onOpenSettings: (() -> Void)?
    let onScheduleFollowUpReminder: (@MainActor (FollowUpReminder, String) -> Void)?

    @State private var localDraft = ""
    private let sharedDraft: Binding<String>?
    private var draft: Binding<String> { sharedDraft ?? $localDraft }
    @State private var showAIConsent = false
    @State private var chosenStarter: AssistantStarterPrompt?
    @FocusState private var isFieldFocused: Bool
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
        supportsAllMailArchive: Bool = false,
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
        self.supportsAllMailArchive = supportsAllMailArchive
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
            supportsAllMailArchive: supportsAllMailArchive,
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

        VStack(spacing: 0) {
            if showsCurrentSession, !controller.turns.isEmpty {
                AssistantTranscript(
                    controller: controller,
                    currentService: aiBackend?.transparencyLabel,
                    folderName: { id in actionFolders.first { $0.id == id }?.name },
                    onOpen: { onOpenCitation($0.citation) },
                    onAskAgain: { ask($0) }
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
                promptBar
                    .padding(BrevSpacing.md)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .aiConsentPrompt(isPresented: $showAIConsent, backend: aiBackend) { isFieldFocused = true }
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
                supportsAllMailArchive: supportsAllMailArchive,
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

    /// Example questions right above the field, where the hand already is.
    private var suggestions: some View {
        GeometryReader { proxy in
            ScrollView {
                AssistantSuggestionList(
                    suggestions: AssistantStarterPrompt.suggestions(for: effectiveScope ?? scope, locale: locale)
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
            text: draft,
            isFocused: $isFieldFocused,
            prompt: fieldPrompt,
            scope: promptScope,
            includesAttachments: canIncludeAttachmentsForNextMessage ? $includeAttachmentsForNextMessage : nil,
            service: aiBackend.map { AssistantPromptService(label: $0.transparencyLabel) },
            isWorking: controller.isSending,
            onSend: { ask(draft.wrappedValue) },
            onStop: { controller.cancel() },
            onStartOver: controller.turns.isEmpty ? nil : { controller.startOver() }
        )
        .disabled(!showsCurrentSession)
    }

    private var promptScope: AssistantPromptScope {
        let choices = MailboxChatScopeChipPolicy.chips(context: scopeContext, selected: selectedChipKind)
        let selected = choices.first(where: \.isSelected)
        return AssistantPromptScope(
            title: selected?.title ?? scopeTitle,
            systemImage: selectedChipKind.symbolName,
            choices: choices
        ) { kind in
            includeAttachmentsForNextMessage = false
            controller.selectChip(kind, in: scopeContext)
        }
    }

    private var fieldPrompt: String {
        switch effectiveScope ?? scope {
        case .sender: String(localized: "Ask about this sender…", bundle: .module)
        case .folder: String(localized: "Ask about this folder…", bundle: .module)
        case .account: String(
                localized: "askYourMail.prompt", defaultValue: "Ask about your mail…", bundle: .module
            )
        }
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
            scope: effectiveScope ?? scope, sourceID: sourceID, aiBackend: aiBackend,
            aiRouteRevision: aiRouteRevision, focusedFolder: focusedFolder
        )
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

    private func ask(_ question: String) {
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
            includeAttachmentsForNextMessage = false
            chosenStarter = nil
            draft.wrappedValue = ""
            Task {
                await controller.send(
                    userText: question, starterIntent: starter, allowAttachmentReading: allowAttachments
                )
            }
        }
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
