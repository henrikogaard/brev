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

/// What a compose on iPhone and iPad does when its scene goes to the
/// background, where iOS may end Brev without telling it.
enum ComposeBackgroundDecision: Equatable {
    /// Nothing new to keep.
    case doNothing
    /// Save what is on screen as a draft, once.
    case save
    /// Stop the undo-send countdown without sending, then save. Sending in the
    /// background could be cut off with no way to tell whether it went out.
    case cancelCountdownThenSave
    /// A send or save is already running: only ask iOS for time to finish it.
    case finishRunningOperation
}

extension ComposeDismissalPolicy {
    /// The outcome of leaving Brev while composing. An untouched compose leaves
    /// no draft behind, and a draft that already holds what is on screen is not
    /// written again.
    /// - Parameters:
    ///   - isSendingOrSaving: A send (after the countdown) or explicit save is
    ///     running. `state.isBusy` also covers AI Writer, which does not stop
    ///     the save.
    ///   - hasWrittenDraftInSession: An autosave, save or send wrote this
    ///     compose's draft, tried to, or is writing it.
    ///   - matchesLastSave: That draft already holds what is on screen.
    static func backgroundDecision(
        for state: ComposeDismissalState,
        isSendingOrSaving: Bool,
        hasWrittenDraftInSession: Bool,
        matchesLastSave: Bool
    ) -> ComposeBackgroundDecision {
        if state.hasCompletedExplicitOperation { return .doNothing }
        if isSendingOrSaving { return .finishRunningOperation }
        if state.isUndoSendPending { return .cancelCountdownThenSave }
        guard state.isDirty || hasWrittenDraftInSession, !matchesLastSave else { return .doNothing }
        return .save
    }
}
