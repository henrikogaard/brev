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
import Foundation

struct ComposeAIPreviewState: Equatable, Identifiable, Sendable {
    enum Phase: Equatable, Sendable {
        case loading
        case success(String)
        case failure(String)
    }

    /// What the suggestion answers, shown above it.
    struct Reference: Equatable {
        let title: String
        let text: String
    }

    let id: Int
    let action: ComposeAIAction
    let request: ComposeAIShortcutRequest
    let providerLabel: String
    let operation: ComposeAIPreviewOperation
    let applyTarget: ComposeAIPreviewApplyTarget
    let originalTextOverride: String?
    let promptText: String?
    var phase: Phase

    init(
        id: Int,
        action: ComposeAIAction,
        request: ComposeAIShortcutRequest,
        providerLabel: String,
        phase: Phase,
        operation: ComposeAIPreviewOperation? = nil,
        applyTarget: ComposeAIPreviewApplyTarget = .body,
        originalText: String? = nil,
        promptText: String? = nil
    ) {
        self.id = id
        self.action = action
        self.request = request
        self.providerLabel = providerLabel
        self.phase = phase
        self.operation = operation ?? .shortcut(request.action)
        self.applyTarget = applyTarget
        originalTextOverride = originalText
        self.promptText = promptText
    }

    var title: String {
        action.title
    }

    var originalText: String {
        originalTextOverride ?? request.inputText
    }

    /// The text the suggestion rewrites, what the person asked for, or the
    /// subject it would replace. A drafted reply answers the message being
    /// read, so it has none: what was sent to the AI service isn't something
    /// the person wrote.
    var reference: Reference? {
        let title: String
        let text: String
        switch action {
        case .shortcut:
            title = String(localized: "Original", bundle: .module)
            text = originalText
        case .draftFromPrompt:
            title = String(localized: "Your request", bundle: .module)
            text = promptText ?? originalText
        case .replyStarter(.described(let request)):
            title = String(localized: "Your request", bundle: .module)
            text = request
        case .suggestSubject:
            guard case .subject(let current) = applyTarget else { return nil }
            title = String(localized: "Current subject", bundle: .module)
            text = current
        case .draftReply, .replyStarter:
            return nil
        }
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return shown.isEmpty ? nil : Reference(title: title, text: shown)
    }

    var generatedText: String? {
        guard case .success(let text) = phase else {
            return nil
        }
        return text
    }

    var errorMessage: String? {
        guard case .failure(let message) = phase else {
            return nil
        }
        return message
    }

    var copyText: String? {
        generatedText
    }

    var replaceActionTitle: String {
        if case .subject = applyTarget {
            return String(localized: "Replace Subject", bundle: .module)
        }
        switch request.target {
        case .wholeDraft where !request.hasWrittenText:
            return String(localized: "Use This Text", bundle: .module)
        case .wholeDraft:
            return String(localized: "Replace Draft", bundle: .module)
        case .selection:
            return String(localized: "Replace Selection", bundle: .module)
        }
    }

    func succeeded(with text: String) -> Self {
        var updated = self
        updated.phase = .success(text)
        return updated
    }

    func failed(with message: String) -> Self {
        var updated = self
        updated.phase = .failure(message)
        return updated
    }

    func canRetry(
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?,
        currentSubject: String? = nil
    ) -> Bool {
        guard ComposeAIShortcutResponsePolicy.canApplySnapshot(
            request: request,
            currentBodyText: currentBodyText,
            currentSelection: currentSelection
        ) else {
            return false
        }
        if case .subject(let subjectSnapshot) = applyTarget {
            return currentSubject == subjectSnapshot
        }
        return true
    }
}

/// Rebuilds a Compose AI preview operation before retry using current draft, recipient, and
/// consent state so revoked voice-matching context or stale recipients are never replayed.
enum ComposeAIPreviewRetryResolver {
    @MainActor
    static func rebuildForRetry(
        preview: ComposeAIPreviewState,
        providerLabel: String,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?,
        currentSubject: String,
        replyingTo: MessageHeader?,
        loadVoiceStyle: () async -> ComposeVoiceStyleContext
    ) async -> ComposeAIPreviewState? {
        guard preview.canRetry(
            currentBodyText: currentBodyText,
            currentSelection: currentSelection,
            currentSubject: currentSubject
        ) else {
            return nil
        }

        let rebuiltOperation: ComposeAIPreviewOperation
        let rebuiltOriginalText: String?
        let rebuiltPromptText: String?

        switch preview.action {
        case .shortcut(let shortcut, _):
            rebuiltOperation = .shortcut(shortcut)
            rebuiltOriginalText = preview.originalTextOverride
            rebuiltPromptText = nil
        case .suggestSubject:
            guard let context = ComposeAIGenerativeContext.subjectSuggestion(
                bodyText: currentBodyText,
                currentSubject: currentSubject
            ) else {
                return nil
            }
            rebuiltOperation = .generateReply(messages: context.messages, instruction: context.instruction)
            rebuiltOriginalText = currentBodyText
            rebuiltPromptText = nil
        case .draftFromPrompt:
            let prompt = preview.promptText ?? preview.originalTextOverride ?? ""
            let voiceStyle = await loadVoiceStyle()
            guard let context = ComposeAIGenerativeContext.promptDraft(
                prompt: prompt,
                voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
            ) else {
                return nil
            }
            rebuiltOperation = .generateReply(messages: context.messages, instruction: context.instruction)
            rebuiltOriginalText = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            rebuiltPromptText = rebuiltOriginalText
        case .draftReply:
            let voiceStyle = await loadVoiceStyle()
            guard let context = ComposeAIGenerativeContext.replyDraft(
                replyingTo: replyingTo,
                draftBody: currentBodyText,
                voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
            ) else {
                return nil
            }
            rebuiltOperation = .generateReply(messages: context.messages, instruction: context.instruction)
            rebuiltOriginalText = context.messages.map(\.content).joined(separator: "\n\n")
            rebuiltPromptText = nil
        case .replyStarter(let starter):
            let voiceStyle = await loadVoiceStyle()
            guard let context = ComposeAIGenerativeContext.replyDraft(
                replyingTo: replyingTo,
                draftBody: currentBodyText,
                guidance: starter.guidance,
                voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
            ) else {
                return nil
            }
            rebuiltOperation = .generateReply(messages: context.messages, instruction: context.instruction)
            rebuiltOriginalText = context.messages.map(\.content).joined(separator: "\n\n")
            rebuiltPromptText = nil
        }

        return ComposeAIPreviewState(
            id: preview.id,
            action: preview.action,
            request: preview.request,
            providerLabel: providerLabel,
            phase: .loading,
            operation: rebuiltOperation,
            applyTarget: preview.applyTarget,
            originalText: rebuiltOriginalText,
            promptText: rebuiltPromptText
        )
    }
}

enum ComposeAIPreviewOperation: Equatable, Sendable {
    case shortcut(AIShortcutAction)
    case generateReply(messages: [AIMessage], instruction: String?)
}

enum ComposeAIPreviewApplyTarget: Equatable, Sendable {
    case body
    case subject(subjectSnapshot: String)
}

enum ComposeAIPreviewApplyAction: Equatable, Sendable {
    case replaceTarget
    case insertAtCursor
}

enum ComposeAIPreviewApplyPolicy {
    static func appliedText(
        _ preview: ComposeAIPreviewState,
        action: ComposeAIPreviewApplyAction,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?,
        insertionPoint: ComposeBodyInsertionPoint?
    ) -> String? {
        guard let generatedText = preview.generatedText else {
            return nil
        }
        guard preview.applyTarget == .body else {
            return nil
        }
        guard ComposeAIShortcutResponsePolicy.canApplySnapshot(
            request: preview.request,
            currentBodyText: currentBodyText,
            currentSelection: currentSelection
        ) else {
            return nil
        }

        switch action {
        case .replaceTarget:
            return ComposeAIShortcutResponsePolicy.appliedPreviewText(
                for: preview.request,
                currentBodyText: currentBodyText,
                currentSelection: currentSelection,
                responseText: generatedText
            )
        case .insertAtCursor:
            return insertionPoint?.insertingText(generatedText, in: currentBodyText)
        }
    }

    static func appliedSubject(
        _ preview: ComposeAIPreviewState,
        currentBodyText: String,
        currentSubject: String
    ) -> String? {
        guard case .subject(let subjectSnapshot) = preview.applyTarget else {
            return nil
        }
        guard currentSubject == subjectSnapshot else {
            return nil
        }
        guard ComposeAIShortcutResponsePolicy.canApplySnapshot(
            request: preview.request,
            currentBodyText: currentBodyText,
            currentSelection: nil
        ) else {
            return nil
        }
        guard let generatedText = preview.generatedText else {
            return nil
        }
        let subject = generatedText
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return subject.isEmpty ? nil : subject
    }
}
