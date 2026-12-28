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
@testable import BrevMail
import Foundation
import Testing

@Suite("Compose AI preview flow")
struct ComposeAIPreviewFlowTests {
    @Test("successful whole-draft result previews before replace")
    func successfulWholeDraftResultPreviewsBeforeReplace() {
        let request = ComposeAIShortcutRequest(
            action: .formal,
            bodyText: "Ship it today.",
            target: .wholeDraft
        )
        let preview = ComposeAIPreviewState(
            id: 1,
            action: .shortcut(.formal, scope: .wholeDraft),
            request: request,
            providerLabel: AIWriterDisclosure.defaultProvider.transparencyLabel,
            phase: .loading
        ).succeeded(with: "Please ship it today.")

        #expect(preview.title == "Make Formal")
        #expect(preview.originalText == "Ship it today.")
        #expect(preview.generatedText == "Please ship it today.")
        #expect(preview.replaceActionTitle == "Replace Draft")
        #expect(preview.copyText == "Please ship it today.")
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .replaceTarget,
            currentBodyText: "Ship it today.",
            currentSelection: nil,
            insertionPoint: nil
        ) == "Please ship it today.")
    }

    @Test("a suggestion for a reply keeps the signature and the quoted message")
    func wholeDraftKeepsSignatureAndQuote() {
        let marker = "On Tue, Sep 4, 2026 at 14:20 Maya Okafor <maya@example.com> wrote:"
        let rest = "\n\n-- \nAlex Chen\n\n" + marker + "\n> Can you make Tuesday?"
        let body = "tuesday ok" + rest
        let request = ComposeAIShortcutRequest(
            action: .formal,
            bodyText: body,
            target: .wholeDraft,
            written: ComposeWrittenText(
                body: body,
                quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom),
                managedSignatureBody: "Alex Chen"
            )
        )
        let preview = Self.preview(.shortcut(.formal, scope: .wholeDraft), request: request)
            .succeeded(with: "Tuesday works for me.")

        #expect(request.inputText == "tuesday ok")
        #expect(preview.reference == .init(title: "Original", text: "tuesday ok"))
        #expect(preview.replaceActionTitle == "Replace Draft")
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .replaceTarget,
            currentBodyText: body,
            currentSelection: nil,
            insertionPoint: nil
        ) == "Tuesday works for me." + rest)
    }

    @Test("the preview shows what the person asked for, not what was sent to the service")
    func referenceNamesThePersonsOwnWords() {
        let request = ComposeAIShortcutRequest(action: .improveWriting, bodyText: "", target: .wholeDraft)
        let sent = "From: Maya Okafor\nSubject: Q4 roadmap"
        #expect(Self.preview(.draftReply, request: request, originalText: sent).reference == nil)
        #expect(Self.preview(.replyStarter(.sayYes), request: request, originalText: sent).reference == nil)
        #expect(Self.preview(.replyStarter(.described("yes, next week")), request: request, originalText: sent)
            .reference?.text == "yes, next week")
        #expect(Self.preview(.draftFromPrompt, request: request, originalText: "Invite Maya to lunch")
            .reference?.text == "Invite Maya to lunch")
        #expect(Self.preview(
            .suggestSubject, request: request, applyTarget: .subject(subjectSnapshot: "Hello"), originalText: "Long text"
        ).reference?.text == "Hello")
        #expect(Self.preview(
            .suggestSubject, request: request, applyTarget: .subject(subjectSnapshot: " "), originalText: "Long text"
        ).reference == nil)
    }

    @Test("with nothing written there is no draft to replace")
    func firstTextHasItsOwnButton() {
        let empty = ComposeAIShortcutRequest(action: .improveWriting, bodyText: "\n\n", target: .wholeDraft)
        #expect(!empty.hasWrittenText)
        #expect(Self.preview(.draftReply, request: empty).replaceActionTitle == "Use This Text")
    }

    private static func preview(
        _ action: ComposeAIAction,
        request: ComposeAIShortcutRequest,
        applyTarget: ComposeAIPreviewApplyTarget = .body,
        originalText: String? = nil
    ) -> ComposeAIPreviewState {
        ComposeAIPreviewState(
            id: 1,
            action: action,
            request: request,
            providerLabel: "On this Mac",
            phase: .loading,
            applyTarget: applyTarget,
            originalText: originalText
        )
    }

    @Test("selected-text result applies only to unchanged selection")
    func selectedTextResultAppliesOnlyToUnchangedSelection() throws {
        let body = "Please ship Brev today."
        let selection = try #require(ComposeBodyTextSelection(
            bodyText: body,
            nsRange: (body as NSString).range(of: "ship Brev")
        ))
        let request = ComposeAIShortcutRequest(
            action: .formal,
            bodyText: body,
            target: .selection(selection)
        )
        let preview = ComposeAIPreviewState(
            id: 2,
            action: .shortcut(.formal, scope: .selection),
            request: request,
            providerLabel: AIWriterDisclosure.defaultProvider.transparencyLabel,
            phase: .loading
        ).succeeded(with: "send Brev")

        #expect(preview.replaceActionTitle == "Replace Selection")
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .replaceTarget,
            currentBodyText: body,
            currentSelection: selection,
            insertionPoint: nil
        ) == "Please send Brev today.")
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .replaceTarget,
            currentBodyText: "Please ship Brev tomorrow.",
            currentSelection: selection,
            insertionPoint: nil
        ) == nil)
    }

    @Test("insert at cursor requires unchanged draft and insertion point")
    func insertAtCursorRequiresUnchangedDraftAndInsertionPoint() throws {
        let body = "Hello "
        let insertionPoint = try #require(ComposeBodyInsertionPoint(
            bodyText: body,
            nsRange: NSRange(location: (body as NSString).length, length: 0)
        ))
        let request = ComposeAIShortcutRequest(
            action: .expand,
            bodyText: body,
            target: .wholeDraft
        )
        let preview = ComposeAIPreviewState(
            id: 3,
            action: .shortcut(.expand, scope: .wholeDraft),
            request: request,
            providerLabel: AIWriterDisclosure.defaultProvider.transparencyLabel,
            phase: .loading
        ).succeeded(with: "from Brev")

        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .insertAtCursor,
            currentBodyText: body,
            currentSelection: nil,
            insertionPoint: insertionPoint
        ) == "Hello from Brev")
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: .insertAtCursor,
            currentBodyText: "Hello edited ",
            currentSelection: nil,
            insertionPoint: insertionPoint
        ) == nil)
    }

    @Test("loading and failed previews cannot apply but can retry when snapshot matches")
    func loadingAndFailedPreviewsCannotApplyButCanRetryWhenSnapshotMatches() {
        let request = ComposeAIShortcutRequest(
            action: .shorten,
            bodyText: "Please shorten this.",
            target: .wholeDraft
        )
        let loading = ComposeAIPreviewState(
            id: 4,
            action: .shortcut(.shorten, scope: .wholeDraft),
            request: request,
            providerLabel: AIWriterDisclosure.defaultProvider.transparencyLabel,
            phase: .loading
        )
        let failed = loading.failed(with: "AI Writer failed.")

        #expect(loading.generatedText == nil)
        #expect(ComposeAIPreviewApplyPolicy.appliedText(
            loading,
            action: .replaceTarget,
            currentBodyText: "Please shorten this.",
            currentSelection: nil,
            insertionPoint: nil
        ) == nil)
        #expect(failed.errorMessage == "AI Writer failed.")
        #expect(failed.canRetry(currentBodyText: "Please shorten this.", currentSelection: nil))
        #expect(!failed.canRetry(currentBodyText: "Edited text.", currentSelection: nil))
    }
}
