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

import Foundation

/// The user-visible parts of a compose session that decide whether closing it
/// would lose work. The quoted original and the managed signature are left out
/// so an untouched reply or forward still counts as clean.
struct ComposeDismissalContent: Equatable {
    var to: [String]
    var cc: [String]
    var bcc: [String]
    var subject: String
    var userBody: String
    var attachmentCount: Int

    /// An empty compose: the baseline for new messages, recovered drafts and,
    /// on iOS, `mailto:` prefills, which exist nowhere on the server yet.
    static let blank = ComposeDismissalContent(
        to: [],
        cc: [],
        bcc: [],
        subject: "",
        userBody: "",
        attachmentCount: 0
    )

    /// Whitespace and recipient separators are normalised so a stray space or
    /// newline never counts as an edit.
    fileprivate var normalized: ComposeDismissalContent {
        ComposeDismissalContent(
            to: ComposeDraftBuilder.recipientAddresses(from: to),
            cc: ComposeDraftBuilder.recipientAddresses(from: cc),
            bcc: ComposeDraftBuilder.recipientAddresses(from: bcc),
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
            userBody: userBody.trimmingCharacters(in: .whitespacesAndNewlines),
            attachmentCount: attachmentCount
        )
    }

    /// The part of `body` the user wrote: the managed signature and the
    /// read-only quoted original are cut out.
    static func userBody(
        from body: String,
        quoteProtection: ComposeQuoteProtection?,
        managedSignatureBody: String?
    ) -> String {
        let withoutSignature = ComposeSignatureBodyPolicy.body(
            removing: managedSignatureBody,
            from: body
        )
        guard let quoteProtection else { return withoutSignature }
        let storage = withoutSignature as NSString
        guard let quoteRange = ComposeQuoteEditGuard.protectedRange(
            in: storage,
            protection: quoteProtection
        ) else {
            return withoutSignature
        }
        return storage.replacingCharacters(in: quoteRange, with: "")
    }
}

/// Snapshot of the compose session fed to `ComposeDismissalPolicy`.
struct ComposeDismissalState: Equatable {
    var isDirty: Bool
    /// Sending, saving a draft or an AI action is in flight.
    var isBusy: Bool
    /// The undo-send countdown is running.
    var isUndoSendPending: Bool
    /// A send, save or discard already finished; closing is now plain cleanup.
    var hasCompletedExplicitOperation: Bool
}

/// What closing the compose sheet should do.
enum ComposeDismissalDecision: Equatable {
    /// Nothing to lose: close without touching the draft.
    case closeNow
    /// Unsaved work: ask "Delete Draft" or "Save Draft" first.
    case askDeleteOrSave
    /// A send or save is in flight; closing now would abandon it.
    case ignore
}

/// Why a compose on Mac is closing.
enum ComposeMacCloseReason: Equatable {
    /// The window's close button, Command-W, File > Close or the toolbar Close.
    case window
    /// Brev is quitting, or the main window that owns the compose is closing.
    case teardown
}

/// What closing a compose on Mac does. Mac has no Delete/Save prompt, so
/// unsaved work is saved instead of asked about.
enum ComposeMacCloseDecision: Equatable {
    /// Nothing new to keep: close without writing a draft.
    case closeWithoutSaving
    /// Close and save the compose as a draft, even while AI Writer runs.
    case saveAndClose
    /// Stop the undo-send countdown without sending, then save and close.
    case cancelCountdownThenSaveAndClose
    /// Leave the compose open: closing now would abandon an operation.
    case ignore
}

/// The opening autosave fingerprint of a compose, so a Mac close can tell
/// whether it would drop a change that the visible-content check misses:
/// sender or alias, formatting, swapped attachments, inline images, Read
/// Receipt or Remind Me. Body text is left to `ComposeDismissalPolicy.isDirty`,
/// which ignores the managed signature and the quoted original.
struct ComposeCloseBaseline: Equatable {
    private var fingerprint: ComposeAutoSaveFingerprint
    private var brevRewrittenBodyText: String?

    /// - Parameter fingerprint: The compose's fingerprint when it opened.
    init(_ fingerprint: ComposeAutoSaveFingerprint) {
        self.fingerprint = fingerprint
    }

    /// Feeds every fingerprint change. The rich editor publishes its own HTML
    /// for the opening text; that first HTML becomes the opening HTML. So does
    /// the HTML for a body Brev rewrites itself (see `expectBodyRewrite`).
    /// Any other HTML change is the user's: a formatting edit counts even when
    /// the text around it changes too.
    mutating func observe(_ current: ComposeAutoSaveFingerprint) {
        guard let html = current.bodyHTML, html != fingerprint.bodyHTML,
              current.bodyFormat == fingerprint.bodyFormat else { return }
        let isFirstEditorHTML = fingerprint.bodyHTML == nil && current.bodyText == fingerprint.bodyText
        let isBrevRewrite = brevRewrittenBodyText == current.bodyText
        guard isFirstEditorHTML || isBrevRewrite else { return }
        fingerprint = fingerprint.replacingBody(text: current.bodyText, html: html)
        if isBrevRewrite {
            brevRewrittenBodyText = nil
        }
    }

    /// Brev is about to replace the body with `text` on its own (the quoted
    /// original arriving after a reply opened, or the account's signature
    /// loading). The editor's next HTML for exactly that text is adopted as
    /// opening HTML, once.
    mutating func expectBodyRewrite(to text: String) {
        brevRewrittenBodyText = text
    }

    /// Counts files a prefill attaches after the compose opened (`mailto:`,
    /// App Intents) as part of the opening state.
    mutating func includeOpeningAttachments(_ ids: [UUID]) {
        fingerprint = fingerprint.replacingAttachmentIDs(with: fingerprint.attachmentIDs + ids)
    }

    /// Whether `current` differs from the opening state outside the body text.
    func hasChanges(comparedWith current: ComposeAutoSaveFingerprint) -> Bool {
        current.replacingBodyText(with: "") != fingerprint.replacingBodyText(with: "")
    }
}

private extension ComposeAutoSaveFingerprint {
    func replacingBodyText(with text: String) -> Self {
        replacingBody(text: text, html: bodyHTML)
    }

    func replacingAttachmentIDs(with ids: [UUID]) -> Self {
        Self(
            senderID: senderID, identityID: identityID, to: to, cc: cc, bcc: bcc, subject: subject,
            bodyText: bodyText, bodyHTML: bodyHTML, bodyFormat: bodyFormat, attachmentIDs: ids,
            inlineImageCIDs: inlineImageCIDs, requestReadReceipt: requestReadReceipt, remindIfNoReply: remindIfNoReply
        )
    }

    func replacingBody(text: String, html: String?) -> Self {
        Self(
            senderID: senderID, identityID: identityID, to: to, cc: cc, bcc: bcc, subject: subject,
            bodyText: text, bodyHTML: html, bodyFormat: bodyFormat, attachmentIDs: attachmentIDs,
            inlineImageCIDs: inlineImageCIDs, requestReadReceipt: requestReadReceipt, remindIfNoReply: remindIfNoReply
        )
    }
}

/// The Cancel / swipe-down policy for the compose sheet, modelled on iOS Mail:
/// a clean draft closes, a dirty one asks, and nothing closes mid-operation.
enum ComposeDismissalPolicy {
    /// Whether `current` differs from the state the session opened with.
    static func isDirty(current: ComposeDismissalContent, baseline: ComposeDismissalContent) -> Bool {
        current.normalized != baseline.normalized
    }

    /// The outcome of tapping Cancel.
    static func decision(for state: ComposeDismissalState) -> ComposeDismissalDecision {
        if state.isBusy || state.isUndoSendPending { return .ignore }
        if state.hasCompletedExplicitOperation || !state.isDirty { return .closeNow }
        return .askDeleteOrSave
    }

    /// Whether the sheet must refuse an interactive swipe-down dismissal.
    static func blocksInteractiveDismissal(for state: ComposeDismissalState) -> Bool {
        decision(for: state) != .closeNow
    }

    /// The outcome of a swipe-down that `interactiveDismissDisabled` blocked.
    /// It routes to the same choice as Cancel.
    static func decision(forAttemptedSwipeWith state: ComposeDismissalState) -> ComposeDismissalDecision {
        decision(for: state)
    }

    /// The outcome of closing a compose on Mac. An untouched compose (an
    /// unedited reply included) leaves no draft behind. Edits are saved rather
    /// than asked about, and so is a compose an autosave already wrote, so the
    /// saved draft ends up matching what was on screen.
    ///
    /// A window close is refused mid-operation, like Cancel. Quit and
    /// main-window teardown cannot wait for the user, so they keep the text
    /// instead: a pending undo-send countdown is cancelled and the message
    /// saved as a draft, and a compose busy with AI Writer is closed like an
    /// idle one. Only a send or save already under way is left to finish.
    /// - Parameters:
    ///   - isSendingOrSaving: A send (after the countdown) or explicit save is
    ///     running. `state.isBusy` also covers AI Writer.
    ///   - hasWrittenDraftInSession: An autosave or save wrote, or is writing,
    ///     this compose's draft.
    static func macCloseDecision(
        for state: ComposeDismissalState,
        isSendingOrSaving: Bool,
        hasWrittenDraftInSession: Bool,
        reason: ComposeMacCloseReason
    ) -> ComposeMacCloseDecision {
        switch reason {
        case .window:
            if state.isBusy || state.isUndoSendPending { return .ignore }
        case .teardown:
            if isSendingOrSaving { return .ignore }
            if state.isUndoSendPending { return .cancelCountdownThenSaveAndClose }
            // AI Writer alone (`state.isBusy`) does not block: the rules below
            // save what the compose has now, or nothing if it is untouched.
        }
        if state.hasCompletedExplicitOperation { return .closeWithoutSaving }
        if !state.isDirty, !hasWrittenDraftInSession { return .closeWithoutSaving }
        return .saveAndClose
    }

    /// Whether the inactivity autosave may write a draft on Mac. An untouched
    /// compose (a reply, a forward, a prefilled message) is not autosaved, so
    /// closing it later leaves no draft behind.
    /// - Parameters:
    ///   - isDirty: The compose differs from what it opened with.
    ///   - hasWrittenDraftInSession: This compose already has a draft to keep
    ///     current.
    static func allowsMacInactivityAutoSave(isDirty: Bool, hasWrittenDraftInSession: Bool) -> Bool {
        isDirty || hasWrittenDraftInSession
    }

    /// Whether a compose is compared against a blank compose rather than what
    /// it opened with, so closing it untouched still keeps it. A recovered
    /// draft always is. A prefilled new message (`mailto:`, App Intents) is on
    /// iOS, where Cancel offers to save it; on Mac an untouched prefilled
    /// window closes without leaving a draft.
    static func comparesAgainstBlank(isRecoveredDraft: Bool, isPrefilledNewMessage: Bool, isMac: Bool) -> Bool {
        isRecoveredDraft || (isPrefilledNewMessage && !isMac)
    }

    /// The state close and Cancel compare a compose against. Text carried
    /// over from the quick reply field is the user's own writing, so a reply
    /// that carries it counts as edited until that text is removed.
    /// - Parameters:
    ///   - opening: The compose as it opened.
    ///   - comparesAgainstBlank: See `comparesAgainstBlank(isRecoveredDraft:isPrefilledNewMessage:isMac:)`.
    ///   - carriesQuickReplyText: The reply opened with text from the quick
    ///     reply field.
    static func openingBaseline(
        for opening: ComposeDismissalContent,
        comparesAgainstBlank: Bool,
        carriesQuickReplyText: Bool
    ) -> ComposeDismissalContent {
        if comparesAgainstBlank { return .blank }
        guard carriesQuickReplyText else { return opening }
        var baseline = opening
        baseline.userBody = ""
        return baseline
    }
}
