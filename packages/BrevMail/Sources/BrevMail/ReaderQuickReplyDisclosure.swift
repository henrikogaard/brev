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

import Observation

/// Keeps the iPhone reader's reply field out of the way until the user asks for it.
///
/// The pushed iPhone reader has one bottom bar. Its Reply button opens the
/// field, which folds away again once it is empty and no longer in use.
/// iPad, unfolded iPhone Duo and Mac pass no disclosure and always show the field.
/// Only the reply bar reads this object, so opening the field never re-evaluates
/// the mail root.
@MainActor
@Observable
final class ReaderQuickReplyDisclosure {
    /// Whether the user asked for the field and has not left it empty since.
    private(set) var isOpen = false
    /// Goes up with every request, so asking again moves focus back to the field.
    private(set) var focusRequest = 0

    /// Opens the field and asks for keyboard focus.
    func open() {
        isOpen = true
        focusRequest &+= 1
    }

    /// Folds the field away. Text already typed keeps it on screen.
    func close() {
        guard isOpen else { return }
        isOpen = false
    }
}

/// When the reply field of a reader with a `ReaderQuickReplyDisclosure` is on screen.
enum ReaderQuickReplyDisclosurePolicy {
    /// - Parameters:
    ///   - isOnDemand: `false` for readers that always show the field.
    ///   - isOpen: The user asked for the field.
    ///   - hasDraft: The field holds text, also from an earlier visit.
    ///   - isSending: A reply is counting down or being sent.
    ///   - needsAttention: The last send failed or was stopped.
    static func showsField(
        isOnDemand: Bool,
        isOpen: Bool,
        hasDraft: Bool,
        isSending: Bool,
        needsAttention: Bool
    ) -> Bool {
        !isOnDemand || isOpen || hasDraft || isSending || needsAttention
    }

    /// Whether leaving the field folds it away.
    static func closesWhenFocusLeaves(hasDraft: Bool, isSending: Bool) -> Bool {
        !hasDraft && !isSending
    }
}
