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

import BrevSettings
import Foundation

/// Where compose completion feedback should appear in the mail chrome.
enum ComposeCompletionFeedback: Equatable, Sendable {
    /// Sticky/actionable top rail via `MailRootStatus`.
    case topStatus(MailRootStatus)
    /// Ephemeral bottom toast (benign success).
    case toast(message: String, tone: MailRootStatus.Tone)
    /// A toast now and the top rail after it: while offline the rail shows only
    /// the offline status, and a failed refresh can replace what it shows.
    case toastAndTopStatus(MailRootStatus)
}

enum ComposeCompletionPresentation {
    static var draftSavedMessage: String { String(localized: "Draft saved.", bundle: .module) }

    /// Told in the top rail, where it stays: the save itself succeeded and shows its own toast.
    static var draftKeptSeparatelyStatus: MailRootStatus {
        MailRootStatus(
            message: String(
                localized: "A draft has another version on the server, probably from another app. Brev saved your text as a separate draft and left the other version unchanged.",
                bundle: .module
            ),
            tone: .warning
        )
    }

    /// Maps a compose completion to rail or toast feedback.
    static func feedback(for completion: ComposeCompletion) -> ComposeCompletionFeedback? {
        switch completion {
        case .savedDraft:
            return .toast(message: draftSavedMessage, tone: .success)
        case .keptDraftOnDevice:
            return .toastAndTopStatus(MailRootStatus(
                message: String(
                    localized: "The draft is stored on this device and not uploaded yet. Open it from Drafts and save it again to upload it.",
                    bundle: .module
                ),
                tone: .warning
            ))
        case .sentMessage(_, let result, _):
            if result.warnings.contains(.sentCopyAppendFailed) {
                return .topStatus(MailRootStatus(
                    message: String(localized: "Message sent, but Brev couldn't save a copy to Sent.", bundle: .module),
                    tone: .warning
                ))
            }
            if result.warnings.contains(.remoteDraftCleanupFailed) {
                return .topStatus(MailRootStatus(
                    message: String(localized: "Message sent, but Brev couldn't remove the saved draft.", bundle: .module),
                    tone: .warning
                ))
            }
            if result.warnings.contains(.queuedForRetry) {
                return .topStatus(MailRootStatus(
                    message: String(
                        localized: "The message is in the Outbox. Brev sends it when the account is online.",
                        bundle: .module
                    ),
                    tone: .warning
                ))
            }
            guard let scheduledFor = result.scheduledFor else { return nil }
            let time = ScheduleSendDateResolver.formattedScheduleDate(
                scheduledFor, locale: CalendarClockFormat.displayLocale()
            )
            return .toast(
                message: String(localized: "Message scheduled for \(time).", bundle: .module),
                tone: .success
            )
        }
    }

    /// Top-rail statuses only (warnings). Prefer `feedback(for:)` at call sites.
    static func status(for completion: ComposeCompletion) -> MailRootStatus? {
        guard case .topStatus(let status) = feedback(for: completion) else {
            return nil
        }
        return status
    }
}
