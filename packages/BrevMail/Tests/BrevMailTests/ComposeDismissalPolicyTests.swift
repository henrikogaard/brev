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

import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("Compose dismissal policy")
struct ComposeDismissalPolicyTests {
    private let blank = ComposeDismissalContent.blank

    private func content(
        to: [String] = [],
        subject: String = "",
        body: String = "",
        attachments: Int = 0
    ) -> ComposeDismissalContent {
        ComposeDismissalContent(
            to: to,
            cc: [],
            bcc: [],
            subject: subject,
            userBody: body,
            attachmentCount: attachments
        )
    }

    private func state(
        isDirty: Bool = false,
        hasEdits: Bool = false,
        isBusy: Bool = false,
        isUndoSendPending: Bool = false,
        hasCompletedExplicitOperation: Bool = false
    ) -> ComposeDismissalState {
        ComposeDismissalState(
            isDirty: isDirty,
            hasEdits: hasEdits,
            isBusy: isBusy,
            isUndoSendPending: isUndoSendPending,
            hasCompletedExplicitOperation: hasCompletedExplicitOperation
        )
    }

    // MARK: Dirty detection

    @Test("an untouched compose is not dirty")
    func untouchedComposeIsClean() {
        #expect(!ComposeDismissalPolicy.isDirty(current: blank, baseline: blank))
    }

    @Test("typing a subject, recipient, body or attaching a file makes the draft dirty")
    func editsMakeDraftDirty() {
        #expect(ComposeDismissalPolicy.isDirty(current: content(subject: "Hi"), baseline: blank))
        #expect(ComposeDismissalPolicy.isDirty(current: content(to: ["a@b.co"]), baseline: blank))
        #expect(ComposeDismissalPolicy.isDirty(current: content(body: "Hello"), baseline: blank))
        #expect(ComposeDismissalPolicy.isDirty(current: content(attachments: 1), baseline: blank))
    }

    @Test("whitespace-only input does not count as an edit")
    func whitespaceOnlyIsNotAnEdit() {
        #expect(!ComposeDismissalPolicy.isDirty(current: content(subject: "  ", body: "\n\n"), baseline: blank))
    }

    @Test("a reply whose prefilled fields are unchanged is clean")
    func unchangedReplyIsClean() {
        let reply = content(to: ["ingrid@acme.example"], subject: "Re: Notes")
        #expect(!ComposeDismissalPolicy.isDirty(current: reply, baseline: reply))
    }

    @Test("editing a prefilled reply makes it dirty")
    func editedReplyIsDirty() {
        let baseline = content(to: ["ingrid@acme.example"], subject: "Re: Notes")
        let edited = content(to: ["ingrid@acme.example"], subject: "Re: Notes", body: "Thanks")
        #expect(ComposeDismissalPolicy.isDirty(current: edited, baseline: baseline))
    }

    @Test("removing everything from a saved draft is an edit")
    func clearingSavedDraftIsDirty() {
        let baseline = content(to: ["a@b.co"], subject: "Plan", body: "Text")
        #expect(ComposeDismissalPolicy.isDirty(current: blank, baseline: baseline))
    }

    // MARK: Cancel decision

    @Test("cancel on a clean draft closes without asking")
    func cancelOnCleanDraftCloses() {
        #expect(ComposeDismissalPolicy.decision(for: state(isDirty: false)) == .closeNow)
    }

    @Test("cancel on a dirty draft asks Delete Draft or Save Draft")
    func cancelOnDirtyDraftAsks() {
        #expect(ComposeDismissalPolicy.decision(for: state(isDirty: true)) == .askDeleteOrSave)
    }

    @Test("cancel still asks about edits that an autosave wrote, but closing on Mac has nothing left to save")
    func savedEditsAreAskedAboutButNotWrittenAgain() {
        let saved = state(hasEdits: true)
        #expect(ComposeDismissalPolicy.decision(for: saved) == .askDeleteOrSave)
        #expect(ComposeDismissalPolicy.blocksInteractiveDismissal(for: saved))
        #expect(macDecision(saved) == .closeWithoutSaving)
        #expect(macDecision(saved, reason: .teardown) == .closeWithoutSaving)
    }

    @Test("a finished send, save or discard closes without asking even when dirty")
    func completedOperationClosesWithoutAsking() {
        let finished = state(isDirty: true, hasCompletedExplicitOperation: true)
        #expect(ComposeDismissalPolicy.decision(for: finished) == .closeNow)
    }

    @Test("cancel is ignored while sending, saving or counting down to send")
    func cancelIgnoredWhileBusy() {
        #expect(ComposeDismissalPolicy.decision(for: state(isDirty: true, isBusy: true)) == .ignore)
        #expect(ComposeDismissalPolicy.decision(for: state(isDirty: false, isUndoSendPending: true)) == .ignore)
    }

    // MARK: Interactive (swipe-down) dismissal

    @Test("swipe-down is allowed only on a clean draft")
    func swipeDownAllowedOnlyWhenClean() {
        #expect(!ComposeDismissalPolicy.blocksInteractiveDismissal(for: state(isDirty: false)))
        #expect(ComposeDismissalPolicy.blocksInteractiveDismissal(for: state(isDirty: true)))
    }

    @Test("swipe-down is blocked while sending or counting down to send")
    func swipeDownBlockedWhileBusy() {
        #expect(ComposeDismissalPolicy.blocksInteractiveDismissal(for: state(isBusy: true)))
        #expect(ComposeDismissalPolicy.blocksInteractiveDismissal(for: state(isUndoSendPending: true)))
    }

    @Test("swipe-down is allowed once the operation that dirtied the draft has finished")
    func swipeDownAllowedAfterCompletion() {
        let finished = state(isDirty: true, hasCompletedExplicitOperation: true)
        #expect(!ComposeDismissalPolicy.blocksInteractiveDismissal(for: finished))
    }

    @Test("A clean sheet stays open if another delegate refused the swipe")
    func cleanRefusedSwipeRespectsVeto() {
        let clean = state(isDirty: false)
        #expect(ComposeDismissalPolicy.decision(forAttemptedSwipeWith: clean) == .ignore)
        #expect(ComposeDismissalPolicy.decision(for: clean) == .closeNow)
    }

    @Test("a blocked swipe routes to the same choice as Cancel")
    func blockedSwipeRoutesToCancelChoice() {
        let dirty = state(isDirty: true)
        #expect(ComposeDismissalPolicy.decision(forAttemptedSwipeWith: dirty) == ComposeDismissalPolicy.decision(for: dirty))
        #expect(ComposeDismissalPolicy.decision(forAttemptedSwipeWith: dirty) == .askDeleteOrSave)
    }

    // MARK: macOS close (window close button, Command-W, File > Close, toolbar Close)

    private func macDecision(
        _ state: ComposeDismissalState,
        unsavedRecovery: Bool = false,
        sendingOrSaving: Bool = false,
        reason: ComposeMacCloseReason = .window
    ) -> ComposeMacCloseDecision {
        ComposeDismissalPolicy.macCloseDecision(
            for: state,
            isSendingOrSaving: sendingOrSaving,
            isUnsavedRecovery: unsavedRecovery,
            reason: reason
        )
    }

    @Test("closing an untouched compose on Mac, including a prefilled reply, closes without saving a draft")
    func macCloseOfCleanComposeSkipsSave() {
        #expect(macDecision(state()) == .closeWithoutSaving)
    }

    @Test("closing an edited compose on Mac closes only after it was saved as a draft")
    func macCloseOfDirtyComposeSaves() {
        #expect(macDecision(state(isDirty: true)) == .saveThenClose)
    }

    @Test("an untouched message recovered after a crash is saved on close until it was saved once")
    func macCloseOfUnsavedRecoverySaves() {
        #expect(macDecision(state(), unsavedRecovery: true) == .saveThenClose)
    }

    @Test("a finished send, save or discard closes without saving again")
    func macCloseAfterExplicitOperationSkipsSave() {
        #expect(macDecision(state(isDirty: true, hasCompletedExplicitOperation: true), unsavedRecovery: true)
            == .closeWithoutSaving)
    }

    @Test("closing a window on Mac is refused while sending, saving, using AI or counting down to send")
    func macCloseIsRefusedMidOperation() {
        #expect(macDecision(state(isDirty: true, isBusy: true)) == .ignore)
        #expect(macDecision(state(isDirty: true, isBusy: true), sendingOrSaving: true) == .ignore)
        #expect(macDecision(state(isDirty: true, isUndoSendPending: true)) == .ignore)
    }

    // MARK: Quit and main-window teardown

    @Test("quitting during the undo-send countdown cancels the send and saves the message as a draft")
    func teardownDuringCountdownSavesDraft() {
        #expect(macDecision(state(isDirty: true, isUndoSendPending: true), reason: .teardown)
            == .cancelCountdownThenSaveAndClose)
    }

    @Test("quitting while AI Writer runs saves what the compose has now, and nothing if it is untouched")
    func teardownDuringAISaves() {
        #expect(macDecision(state(isDirty: true, isBusy: true), reason: .teardown) == .saveAndClose)
        #expect(macDecision(state(isBusy: true), unsavedRecovery: true, reason: .teardown) == .saveAndClose)
        #expect(macDecision(state(isBusy: true), reason: .teardown) == .closeWithoutSaving)
    }

    @Test("quitting mid-send or mid-save leaves that operation to finish")
    func teardownMidSendLeavesItRunning() {
        #expect(macDecision(state(isDirty: true, isBusy: true), sendingOrSaving: true, reason: .teardown) == .ignore)
        #expect(macDecision(
            state(isDirty: true, isBusy: true, isUndoSendPending: true),
            sendingOrSaving: true,
            reason: .teardown
        ) == .ignore)
    }

    @Test("quitting closes clean composes without a draft and saves edited ones behind the close")
    func teardownOfIdleComposeSavesBehindTheClose() {
        #expect(macDecision(state(), reason: .teardown) == .closeWithoutSaving)
        #expect(macDecision(state(isDirty: true), reason: .teardown) == .saveAndClose)
        #expect(macDecision(state(), unsavedRecovery: true, reason: .teardown) == .saveAndClose)
    }

    // MARK: What the account can hold

    private func version(_ text: String, files: Set<String> = []) -> ComposeAccountCopy.Version {
        ComposeAccountCopy.Version(screen: autoSaveSnapshot(bodyText: text), attachmentIDs: files)
    }

    private func differs(
        _ copy: ComposeAccountCopy, from screen: ComposeAccountCopy.Version, isEdited: Bool = false, unsent: Bool = false
    ) -> Bool {
        copy.differs(from: screen, isEdited: isEdited, hasUnsentFiles: unsent)
    }

    @Test("before any write only the user's own changes need saving")
    func openedCopyFollowsEdits() {
        #expect(!differs(.asOpened, from: version("Old")))
        #expect(differs(.asOpened, from: version("New"), isEdited: true))
    }

    @Test("a failed write of the opened draft as it is leaves nothing uncertain, but one of a new message does")
    func failedWriteOfUntouchedDraft() {
        var copy = ComposeAccountCopy.asOpened
        copy.willWrite(version("Old"), matchesOpenedDraft: true)
        #expect(!differs(copy, from: version("Old")))
        copy.willWrite(version("Old"), matchesOpenedDraft: false)
        #expect(differs(copy, from: version("Old")), "the account can hold nothing at all")
    }

    @Test("after a failed write of other text every screen needs saving, until a save succeeds")
    func failedWriteOfOtherText() {
        var copy = ComposeAccountCopy.saved(version("Old"))
        copy.willWrite(version("Old"), matchesOpenedDraft: false)
        #expect(!differs(copy, from: version("Old"), isEdited: true), "both versions are the same")
        copy.willWrite(version("New"), matchesOpenedDraft: false)
        #expect(differs(copy, from: version("Old")))
        #expect(differs(copy, from: version("New")))
        copy = .saved(version("New"))
        #expect(!differs(copy, from: version("New"), isEdited: true))
        #expect(differs(copy, from: version("Old")))
    }

    @Test("a saved draft still needs saving while a file is not in it")
    func savedCopyWithoutItsFile() {
        let copy = ComposeAccountCopy.saved(version("Old"))
        #expect(differs(copy, from: version("Old"), unsent: true))
        #expect(differs(copy, from: version("Old", files: ["uploaded"])))
        #expect(!differs(.saved(version("Old", files: ["uploaded"])), from: version("Old", files: ["uploaded"])))
    }

    // MARK: Opening baseline

    @Test("a recovered draft is compared against a blank compose on every platform")
    func recoveredDraftComparesAgainstBlank() {
        #expect(ComposeDismissalPolicy.comparesAgainstBlank(isRecoveredDraft: true, isPrefilledNewMessage: false, isMac: true))
        #expect(ComposeDismissalPolicy.comparesAgainstBlank(isRecoveredDraft: true, isPrefilledNewMessage: false, isMac: false))
    }

    @Test("a prefilled new message counts as unsaved on iOS but as clean when untouched on Mac")
    func prefilledNewMessageBaselineByPlatform() {
        #expect(ComposeDismissalPolicy.comparesAgainstBlank(isRecoveredDraft: false, isPrefilledNewMessage: true, isMac: false))
        #expect(!ComposeDismissalPolicy.comparesAgainstBlank(isRecoveredDraft: false, isPrefilledNewMessage: true, isMac: true))
        #expect(!ComposeDismissalPolicy.comparesAgainstBlank(isRecoveredDraft: false, isPrefilledNewMessage: false, isMac: true))
    }

    @Test("a reply that carries quick-reply text counts as edited until that text is removed")
    func replyCarryingQuickReplyTextIsEdited() {
        let opening = ComposeDismissalContent(
            to: ["ada@example.com"], cc: [], bcc: [], subject: "Re: Lunch", userBody: "Sounds good!", attachmentCount: 0
        )
        let baseline = ComposeDismissalPolicy.openingBaseline(
            for: opening, comparesAgainstBlank: false, carriesQuickReplyText: true
        )
        #expect(ComposeDismissalPolicy.isDirty(current: opening, baseline: baseline))

        var cleared = opening
        cleared.userBody = "\n"
        #expect(!ComposeDismissalPolicy.isDirty(current: cleared, baseline: baseline))
    }

    @Test("other composes keep their opening state, or a blank one, as baseline")
    func openingBaselineWithoutQuickReplyText() {
        let opening = ComposeDismissalContent(
            to: ["ada@example.com"], cc: [], bcc: [], subject: "Re: Lunch", userBody: "", attachmentCount: 0
        )
        #expect(ComposeDismissalPolicy.openingBaseline(
            for: opening, comparesAgainstBlank: false, carriesQuickReplyText: false
        ) == opening)
        #expect(ComposeDismissalPolicy.openingBaseline(
            for: opening, comparesAgainstBlank: true, carriesQuickReplyText: true
        ) == blank)
    }

    // MARK: Changes beyond the visible text

    private func autoSaveSnapshot(
        identityID: String? = nil,
        subject: String = "Re: Hi",
        bodyText: String = "Hello",
        bodyHTML: String? = nil,
        attachmentIDs: [UUID] = [],
        inlineImageCIDs: [String] = [],
        requestReadReceipt: Bool = false,
        remindIfNoReply: Bool = false,
        scheduledFor: Date? = nil,
        securityMode: OutboundMessageSecurityMode = .none
    ) -> ComposeAutoSaveFingerprint {
        ComposeAutoSaveFingerprint(
            senderID: "account",
            identityID: identityID,
            to: ["a@example.com"],
            cc: [],
            bcc: [],
            subjectUTF16: Array(subject.utf16),
            body: ComposeEditorBody(text: bodyText, html: bodyHTML),
            bodyFormat: .richTextHTML,
            attachmentIDs: attachmentIDs,
            inlineImageCIDs: inlineImageCIDs,
            requestReadReceipt: requestReadReceipt,
            remindIfNoReply: remindIfNoReply,
            scheduledFor: scheduledFor,
            securityMode: securityMode
        )
    }

    @Test("Send Later and message protection edits survive opening HTML and attachment callbacks")
    func deliveryOptions() {
        let date = Date(timeIntervalSince1970: 2_100_000_000)
        let file = UUID()
        var baseline = ComposeCloseBaseline(autoSaveSnapshot(scheduledFor: date, securityMode: .signAndEncrypt))
        baseline.observe(autoSaveSnapshot(bodyHTML: "<p>Hello</p>"))
        baseline.includeOpeningAttachments([file])
        func snapshot(_ scheduledFor: Date?, _ mode: OutboundMessageSecurityMode) -> ComposeAutoSaveFingerprint {
            autoSaveSnapshot(bodyHTML: "<p>Hello</p>", attachmentIDs: [file], scheduledFor: scheduledFor, securityMode: mode)
        }
        #expect(baseline.hasChanges(comparedWith: snapshot(nil, .signAndEncrypt)))
        #expect(baseline.hasChanges(comparedWith: snapshot(date.addingTimeInterval(60), .signAndEncrypt)))
        #expect(baseline.hasChanges(comparedWith: snapshot(date, .encrypt)))
        #expect(baseline.hasChanges(comparedWith: snapshot(date, .sign)))
        #expect(!baseline.hasChanges(comparedWith: snapshot(date, .signAndEncrypt)))
        #expect(ComposeCloseBaseline(autoSaveSnapshot()).hasChanges(comparedWith: autoSaveSnapshot(scheduledFor: date)))
    }

    @Test("A literal Unicode edit makes a draft dirty and retriggers autosave")
    func unicodeEditIsAChange() {
        let before = "Cafe\u{301}"
        let after = "Caf\u{E9}"
        #expect(ComposeDismissalPolicy.isDirty(current: content(body: after), baseline: content(body: before)))
        #expect(ComposeDismissalPolicy.isDirty(current: content(subject: after), baseline: content(subject: before)))
        #expect(autoSaveSnapshot(subject: before) != autoSaveSnapshot(subject: after))
        #expect(ComposeCloseBaseline(autoSaveSnapshot(subject: before))
            .hasChanges(comparedWith: autoSaveSnapshot(subject: after)))
        #expect(autoSaveSnapshot(bodyText: before) != autoSaveSnapshot(bodyText: after))
        let baseline = ComposeCloseBaseline(autoSaveSnapshot(bodyText: before, bodyHTML: before))
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(bodyText: after, bodyHTML: after)))
    }

    @Test("an unchanged compose has no changes, even after the editor first publishes its HTML")
    func unchangedComposeHasNoChanges() {
        var baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(!baseline.hasChanges(comparedWith: autoSaveSnapshot()))
        baseline.observe(autoSaveSnapshot(bodyHTML: "<p>Hello</p>"))
        #expect(!baseline.hasChanges(comparedWith: autoSaveSnapshot(bodyHTML: "<p>Hello</p>")))
    }

    @Test("changing the From alias counts as a change")
    func aliasChangeIsAChange() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(identityID: "alias")))
    }

    @Test("formatting a word without changing the text counts as a change")
    func formattingOnlyChangeIsAChange() {
        var baseline = ComposeCloseBaseline(autoSaveSnapshot())
        baseline.observe(autoSaveSnapshot(bodyHTML: "<p>Hello</p>"))
        let bold = autoSaveSnapshot(bodyHTML: "<p><b>Hello</b></p>")
        baseline.observe(bold)
        #expect(baseline.hasChanges(comparedWith: bold))
    }

    @Test("swapping one attachment for another counts as a change")
    func attachmentSwapIsAChange() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot(attachmentIDs: [UUID()]))
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(attachmentIDs: [UUID()])))
    }

    @Test("files a prefill attaches after opening are part of the opening state")
    func prefillAttachmentsJoinTheBaseline() {
        let file = UUID()
        var baseline = ComposeCloseBaseline(autoSaveSnapshot())
        baseline.includeOpeningAttachments([file])
        #expect(!baseline.hasChanges(comparedWith: autoSaveSnapshot(attachmentIDs: [file])))
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot()))
    }

    @Test("toggling Read Receipt counts as a change")
    func readReceiptToggleIsAChange() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(requestReadReceipt: true)))
    }

    @Test("toggling Remind Me counts as a change")
    func remindMeToggleIsAChange() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(remindIfNoReply: true)))
    }

    @Test("adding an inline image counts as a change")
    func inlineImageIsAChange() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(inlineImageCIDs: ["image1@brev"])))
    }

    @Test("the editor's HTML for a body Brev rewrote itself, such as a quote arriving, is not a change")
    func bodyRewriteByBrevIsAdopted() {
        var baseline = ComposeCloseBaseline(autoSaveSnapshot(bodyText: "\n\n> provisional"))
        // The view may not have reported the first HTML yet when the full quote arrives.
        baseline.expectBodyRewrite(
            to: "\n\n> full quote",
            from: autoSaveSnapshot(bodyText: "\n\n> provisional", bodyHTML: "<p>provisional</p>")
        )
        // The text changes first; the editor's HTML for it follows.
        baseline.observe(autoSaveSnapshot(bodyText: "\n\n> full quote", bodyHTML: "<p>provisional</p>"))
        let upgraded = autoSaveSnapshot(bodyText: "\n\n> full quote", bodyHTML: "<p>full quote</p>")
        baseline.observe(upgraded)
        #expect(!baseline.hasChanges(comparedWith: upgraded))
        // Only that one rewrite is adopted: formatting it afterwards is a change.
        let bold = autoSaveSnapshot(bodyText: "\n\n> full quote", bodyHTML: "<p><b>full quote</b></p>")
        baseline.observe(bold)
        #expect(baseline.hasChanges(comparedWith: bold))
    }

    @Test("a formatting edit followed by a whitespace-only text change still counts")
    func formattingThenWhitespaceIsAChange() {
        var baseline = ComposeCloseBaseline(autoSaveSnapshot(bodyHTML: "<p>Hello</p>"))
        baseline.observe(autoSaveSnapshot(bodyHTML: "<p><b>Hello</b></p>"))
        let withNewline = autoSaveSnapshot(bodyText: "Hello\n", bodyHTML: "<p><b>Hello</b></p><p></p>")
        baseline.observe(withNewline)
        #expect(baseline.hasChanges(comparedWith: withNewline))
    }

    @Test("HTML for edited text is not adopted, and a later formatting change still counts")
    func editedTextHTMLIsNotAdopted() {
        var baseline = ComposeCloseBaseline(autoSaveSnapshot())
        baseline.observe(autoSaveSnapshot(bodyHTML: "<p>Hello</p>"))
        let typed = autoSaveSnapshot(bodyText: "Hello there", bodyHTML: "<p>Hello there</p>")
        baseline.observe(typed)
        #expect(baseline.hasChanges(comparedWith: typed))
    }

    @Test("body text is left to the signature- and quote-aware content check")
    func bodyTextAloneIsNotCompared() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot())
        #expect(!baseline.hasChanges(comparedWith: autoSaveSnapshot(bodyText: "Hello\n\n-- \nSignature")))
    }

    @Test("a reopened draft is compared as a whole, body text included")
    func reopenedDraftComparesBodyText() {
        let baseline = ComposeCloseBaseline(autoSaveSnapshot(), comparesBodyText: true)
        #expect(!baseline.hasChanges(comparedWith: autoSaveSnapshot()))
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(bodyText: "Hello\n\n-- \nSignature")))
        #expect(baseline.hasChanges(comparedWith: autoSaveSnapshot(requestReadReceipt: true)))
    }

    // MARK: User-authored body

    @Test("the quoted original and managed signature do not count as user text")
    func userBodyExcludesQuoteAndSignature() {
        let marker = "On Jan 1, Ada wrote:"
        let body = "\n\n-- \nHenrik\n\n\(marker)\n> original"
        let stripped = ComposeDismissalContent.userBody(
            from: body,
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom),
            managedSignatureBody: "Henrik"
        )
        #expect(stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test("text typed above the quote counts as user text")
    func userBodyKeepsTypedText() {
        let marker = "On Jan 1, Ada wrote:"
        let body = "Thanks!\n\n\(marker)\n> original"
        let stripped = ComposeDismissalContent.userBody(
            from: body,
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom),
            managedSignatureBody: nil
        )
        #expect(stripped.trimmingCharacters(in: .whitespacesAndNewlines) == "Thanks!")
    }

    @Test("text typed below the exact quote of a new reply or forward counts, and the quote never does")
    func userBodyKeepsTextBelowExactQuote() {
        let marker = "---------- Forwarded message ----------"
        // The original is a forward itself, and ends with the user's own signature.
        let quote = "\(marker)\nFrom: a@b.co\n\nLook\n\n\(marker)\nFrom: c@d.co\n\nHi\n\n-- \nHenrik"
        func userBody(_ body: String) -> String {
            ComposeDismissalContent.userBody(
                from: body,
                quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom),
                quotedOriginal: quote,
                managedSignatureBody: "Henrik"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(userBody("\n\n\(quote)").isEmpty)
        #expect(userBody("\n\n-- \nHenrik\n\n\(quote)").isEmpty)
        #expect(userBody("\n\n-- \nHenrik\n\n\(quote)\n\nYes.") == "Yes.")
        #expect(userBody("Hi\n\n-- \nHenrik\n\n\(quote) Yes.") == "Hi\n Yes.")
        #expect(userBody("\(quote)\n\nBelow\n\n-- \nHenrik") == "Below")
        #expect(userBody("Changed quote").isEmpty == false)
    }

    @Test("a top-quote reply keeps text typed below the quote")
    func userBodyTopQuote() {
        let marker = "On Jan 1, Ada wrote:"
        let body = "\(marker)\n> original\n\nSounds good"
        let stripped = ComposeDismissalContent.userBody(
            from: body,
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .top),
            managedSignatureBody: nil
        )
        #expect(stripped.trimmingCharacters(in: .whitespacesAndNewlines) == "Sounds good")
    }

    @Test("without quote protection the body is used as written")
    func userBodyWithoutQuote() {
        let stripped = ComposeDismissalContent.userBody(
            from: "Hello",
            quoteProtection: nil,
            managedSignatureBody: nil
        )
        #expect(stripped == "Hello")
    }
}
