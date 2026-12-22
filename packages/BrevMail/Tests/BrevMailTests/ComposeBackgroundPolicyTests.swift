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

@testable import BrevMail
import Testing

@Suite("Compose background policy")
struct ComposeBackgroundPolicyTests {
    private func decision(
        isDirty: Bool = false,
        isBusy: Bool = false,
        isUndoSendPending: Bool = false,
        isCompleted: Bool = false,
        sendingOrSaving: Bool = false,
        written: Bool = false,
        matchesLastSave: Bool = false
    ) -> ComposeBackgroundDecision {
        ComposeDismissalPolicy.backgroundDecision(
            for: ComposeDismissalState(
                isDirty: isDirty,
                isBusy: isBusy,
                isUndoSendPending: isUndoSendPending,
                hasCompletedExplicitOperation: isCompleted
            ),
            isSendingOrSaving: sendingOrSaving,
            hasWrittenDraftInSession: written,
            matchesLastSave: matchesLastSave
        )
    }

    @Test("leaving Brev with an untouched compose creates no draft")
    func untouchedComposeCreatesNoDraft() {
        #expect(decision() == .doNothing)
        #expect(decision(isBusy: true) == .doNothing, "AI Writer alone is not an edit")
    }

    @Test("leaving Brev saves an edited compose, also while AI Writer runs")
    func editedComposeIsSaved() {
        #expect(decision(isDirty: true) == .save)
        #expect(decision(isDirty: true, isBusy: true) == .save)
        #expect(decision(written: true) == .save, "an autosaved draft follows edits back to the opening state")
    }

    @Test("a draft that already holds what is on screen is not written again")
    func savedComposeIsNotSavedAgain() {
        #expect(decision(isDirty: true, written: true, matchesLastSave: true) == .doNothing)
    }

    @Test("leaving Brev during the undo-send countdown keeps the message as a draft instead of sending it")
    func countdownIsCancelledAndSaved() {
        #expect(decision(isDirty: true, isUndoSendPending: true) == .cancelCountdownThenSave)
        // An untouched mailto: message can be sent too, and exists nowhere else.
        #expect(decision(isUndoSendPending: true) == .cancelCountdownThenSave)
        #expect(decision(isUndoSendPending: true, written: true, matchesLastSave: true) == .cancelCountdownThenSave)
    }

    @Test("a send or save already running is left to finish, never saved beside")
    func runningOperationIsLeftToFinish() {
        #expect(decision(isDirty: true, isBusy: true, sendingOrSaving: true) == .finishRunningOperation)
        #expect(decision(isDirty: true, isUndoSendPending: true, sendingOrSaving: true) == .finishRunningOperation)
    }

    @Test("a finished send, save or discard is left alone")
    func completedOperationIsLeftAlone() {
        #expect(decision(isDirty: true, isCompleted: true, written: true) == .doNothing)
    }
}
