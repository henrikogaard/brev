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
    /// - Parameter quotedOriginal: The exact text Brev quoted in a new reply or
    ///   forward. Then only that text is cut, so what the user typed below it
    ///   counts. Without it, a bottom quote runs from its marker to the end.
    static func userBody(
        from body: String,
        quoteProtection: ComposeQuoteProtection?,
        quotedOriginal: String? = nil,
        managedSignatureBody: String?
    ) -> String {
        if let quotedOriginal {
            let storage = body as NSString
            let quote = storage.range(of: quotedOriginal, options: .literal)
            if quote.location != NSNotFound {
                // The managed signature ends one of the two parts. The quote can hold the same signature.
                return [storage.substring(to: quote.location), storage.substring(from: NSMaxRange(quote))].map { part in
                    var part = part
                    while part.last?.isWhitespace == true {
                        part.removeLast()
                    }
                    return ComposeSignatureBodyPolicy.body(removing: managedSignatureBody, from: part)
                }.joined(separator: "\n")
            }
            return ComposeSignatureBodyPolicy.body(removing: managedSignatureBody, from: body)
        }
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

/// What the account holds of a compose's draft, as far as the compose knows.
/// Close, Cancel, leaving Brev and the autosave compare the screen with it, so
/// they decide from content and not from what was tried.
enum ComposeAccountCopy: Equatable {
    /// What the screen showed when a version was written, and that version's files.
    struct Version: Equatable {
        var screen: ComposeAutoSaveFingerprint
        var attachmentIDs: Set<String>
    }

    /// What the compose opened with: a saved draft, or nothing for a new message.
    case asOpened
    /// What the last save wrote.
    case saved(Version)
    /// Another version is being written or failed. The account can hold that one or the one before.
    case uncertain

    /// Call right before a save or send of `version`.
    /// - Parameter matchesOpenedDraft: The account has the draft this compose
    ///   opened, and `version` is no different.
    mutating func willWrite(_ version: Version, matchesOpenedDraft: Bool) {
        if self == .saved(version) || (self == .asOpened && matchesOpenedDraft) { return }
        self = .uncertain
    }

    /// Whether the account can hold anything else than what is on screen.
    /// - Parameters:
    ///   - isEdited: The screen differs from what the compose opened with.
    ///   - hasUnsentFiles: A file was not uploaded, or an image is still being read.
    func differs(from current: @autoclosure () -> Version, isEdited: Bool, hasUnsentFiles: Bool) -> Bool {
        switch self {
        case .asOpened: isEdited
        case .saved(let version): hasUnsentFiles || version != current()
        case .uncertain: true
        }
    }
}

/// Snapshot of the compose session fed to `ComposeDismissalPolicy`.
struct ComposeDismissalState: Equatable {
    /// The account can hold something else than what is on screen
    /// (`ComposeAccountCopy`), so closing has something to write.
    var isDirty: Bool
    /// The user changed the message since it opened, saved or not.
    var hasEdits = false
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
    /// Unsaved work, or edits an autosave already wrote: ask "Delete Draft" or
    /// "Save Draft" first.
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
    /// Save the compose as a draft and close once that save succeeded. A failed
    /// save leaves the compose open with the error, so closing again retries.
    case saveThenClose
    /// Close at once and save behind it, even while AI Writer runs. Quit and
    /// main-window teardown cannot keep the compose open.
    case saveAndClose
    /// Stop the undo-send countdown without sending, then save and close.
    case cancelCountdownThenSaveAndClose
    /// Leave the compose open: closing now would abandon an operation.
    case ignore
}

/// The opening autosave fingerprint of a compose, so a close or swipe can tell
/// whether it would drop a change that the visible-content check misses:
/// sender or alias, formatting, swapped attachments, inline images, Read
/// Receipt, Remind Me, Send Later or signing and encryption choices.
/// Body text is left to `ComposeDismissalPolicy.isDirty`,
/// which ignores the managed signature and the quoted original.
/// A reopened draft is compared as a whole instead: Brev never rewrites its
/// body, so any other text is the user's.
struct ComposeCloseBaseline: Equatable {
    private var opening: ComposeAutoSaveFingerprint
    private var brevRewrittenBodyText: String?
    private let comparesBodyText: Bool

    /// - Parameters:
    ///   - opening: The compose's fingerprint when it opened.
    ///   - comparesBodyText: The compose reopened a saved draft.
    init(_ opening: ComposeAutoSaveFingerprint, comparesBodyText: Bool = false) {
        self.opening = opening
        self.comparesBodyText = comparesBodyText
    }

    /// Feeds every fingerprint change. The rich editor publishes its own HTML
    /// for the opening text; that first HTML becomes the opening HTML. So does
    /// the HTML for a body Brev rewrites itself (see `expectBodyRewrite`).
    /// Any other HTML change is the user's: a formatting edit counts even when
    /// the text around it changes too.
    mutating func observe(_ current: ComposeAutoSaveFingerprint) {
        guard let html = current.body.html, opening.body.html?.utf16.elementsEqual(html.utf16) != true,
              current.bodyFormat == opening.bodyFormat else { return }
        let isFirstEditorHTML = opening.body.html == nil && current.body.text.utf16.elementsEqual(opening.body.text.utf16)
        let isBrevRewrite = brevRewrittenBodyText?.utf16.elementsEqual(current.body.text.utf16) == true
        guard isFirstEditorHTML || isBrevRewrite else { return }
        opening.body = current.body
        if isBrevRewrite {
            brevRewrittenBodyText = nil
        }
    }

    /// Brev is about to replace the body with `text` on its own (the quoted
    /// original arriving after a reply opened, or the account's signature
    /// loading). The editor's next HTML for exactly that text is adopted as
    /// opening HTML, once.
    /// - Parameter current: The fingerprint before the rewrite. SwiftUI can report the editor's HTML for the old
    ///   text together with the new text, and that HTML must not be taken for the new one.
    mutating func expectBodyRewrite(to text: String, from current: ComposeAutoSaveFingerprint) {
        observe(current)
        brevRewrittenBodyText = text
    }

    /// Counts files a prefill attaches after the compose opened (`mailto:`,
    /// App Intents) as part of the opening state.
    mutating func includeOpeningAttachments(_ ids: [UUID]) {
        opening.attachmentIDs.append(contentsOf: ids)
    }

    /// Whether `current` differs from the opening state, body text included for
    /// a reopened draft only.
    func hasChanges(comparedWith current: ComposeAutoSaveFingerprint) -> Bool {
        if comparesBodyText { return current != opening }
        return current.replacingBodyText(with: "") != opening.replacingBodyText(with: "")
    }
}

private extension ComposeAutoSaveFingerprint {
    func replacingBodyText(with text: String) -> Self {
        var copy = self
        copy.body.text = text
        return copy
    }
}

/// The Cancel / swipe-down policy for the compose sheet, modelled on iOS Mail:
/// a clean draft closes, a dirty one asks, and nothing closes mid-operation.
enum ComposeDismissalPolicy {
    /// Whether `current` differs from the state the session opened with.
    static func isDirty(current: ComposeDismissalContent, baseline: ComposeDismissalContent) -> Bool {
        let lhs = current.normalized
        let rhs = baseline.normalized
        return lhs != rhs || !lhs.subject.utf16.elementsEqual(rhs.subject.utf16)
            || !lhs.userBody.utf16.elementsEqual(rhs.userBody.utf16)
    }

    /// The outcome of tapping Cancel.
    static func decision(for state: ComposeDismissalState) -> ComposeDismissalDecision {
        if state.isBusy || state.isUndoSendPending { return .ignore }
        if state.hasCompletedExplicitOperation || !(state.isDirty || state.hasEdits) { return .closeNow }
        return .askDeleteOrSave
    }

    /// Whether the sheet must refuse an interactive swipe-down dismissal.
    static func blocksInteractiveDismissal(for state: ComposeDismissalState) -> Bool {
        decision(for: state) != .closeNow
    }

    /// A refused swipe can ask about unsaved work. Never override another delegate's veto by closing programmatically.
    static func decision(forAttemptedSwipeWith state: ComposeDismissalState) -> ComposeDismissalDecision {
        decision(for: state) == .askDeleteOrSave ? .askDeleteOrSave : .ignore
    }

    /// The outcome of closing a compose on Mac. An untouched compose (an
    /// unedited reply included) leaves no draft behind. Edits are saved rather
    /// than asked about. A draft that already holds the screen is not written
    /// again.
    ///
    /// A window close is refused mid-operation, like Cancel, and waits for its
    /// save so a failed one leaves the edits on screen. Quit and main-window
    /// teardown cannot wait for the user, so they keep the text instead: a
    /// pending undo-send countdown is cancelled and the message saved as a
    /// draft, and a compose busy with AI Writer is closed like an idle one.
    /// Only a send or save already under way is left to finish.
    /// - Parameters:
    ///   - isSendingOrSaving: A send (after the countdown) or explicit save is
    ///     running. `state.isBusy` also covers AI Writer.
    ///   - isUnsavedRecovery: The compose recovered a message after a crash and
    ///     has not saved it yet. It is saved even when untouched, because closing
    ///     forgets its recovery record.
    static func macCloseDecision(
        for state: ComposeDismissalState,
        isSendingOrSaving: Bool,
        isUnsavedRecovery: Bool,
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
        if !state.isDirty, !isUnsavedRecovery { return .closeWithoutSaving }
        return reason == .window ? .saveThenClose : .saveAndClose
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
