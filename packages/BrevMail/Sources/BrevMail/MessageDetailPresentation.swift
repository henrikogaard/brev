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
import Foundation

struct MessageDetailStatus: Equatable, Sendable {
    let title: String
    let icon: String
    let subtitle: String
    let actionTitle: String?
}

struct MessageDetailInlineStatus: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case danger
    }

    let message: String
    let tone: Tone
    let isDismissible: Bool
    let lineLimit: Int?
}

/// A send may finish after the reader switches messages or accounts.
struct MessageReadReceiptResponses {
    enum Status: Equatable {
        case pending
        case sending
        case sent
        case declined
        case failed

        var message: String? {
            switch self {
            case .pending, .sending: nil
            case .sent: String(localized: "Read receipt sent.", bundle: .module)
            case .declined: String(localized: "Read receipt declined.", bundle: .module)
            case .failed: String(localized: "Couldn't send read receipt. Try again.", bundle: .module)
            }
        }

        var canRespond: Bool { self == .pending || self == .failed }
    }

    private var statuses: [SourceMessageID: Status] = [:]

    subscript(id: SourceMessageID) -> Status { statuses[id] ?? .pending }

    mutating func beginSending(for id: SourceMessageID) -> Bool {
        guard self[id].canRespond else { return false }
        statuses[id] = .sending
        return true
    }

    mutating func finishSending(for id: SourceMessageID, succeeded: Bool) {
        guard self[id] == .sending else { return }
        statuses[id] = succeeded ? .sent : .failed
    }

    mutating func decline(for id: SourceMessageID) {
        guard self[id].canRespond else { return }
        statuses[id] = .declined
    }
}

struct MessageReadReceiptPrompt: Equatable, Sendable {
    let title: String
    let subtitle: String
    let sendTitle: String
    let declineTitle: String
}

struct MessageReadReceiptNotificationPresentation: Equatable, Sendable {
    let title: String
    let subtitle: String
    let icon: String
}

enum MessageDetailBodyPresentation: Equatable {
    case loading
    case error(String)
    case richHTML(String)
    case remoteBlocked(html: String, plainText: String?)
    case plainText(String)
    case attributedHTML(String)
    case htmlFallback(String)
    case empty

    struct Context {
        let isLoading: Bool
        let errorMessage: String?
        let html: String?
        let plainText: String?
        let renderedHTML: AttributedString?
        let useRichRenderer: Bool
        let isRemoteContentBlocked: Bool
    }

    static func resolve(_ context: Context) -> MessageDetailBodyPresentation {
        if let errorMessage = context.errorMessage { return .error(errorMessage) }
        if context.isLoading,
           nonEmpty(context.html) == nil,
           nonEmpty(context.plainText) == nil {
            return .loading
        }

        if let html = nonEmpty(context.html) {
            if context.useRichRenderer {
                return .richHTML(html)
            }
            if context.isRemoteContentBlocked {
                if let text = nonEmpty(context.plainText) {
                    return .plainText(text)
                }
                return .remoteBlocked(html: html, plainText: nonEmpty(context.plainText))
            }
            if context.renderedHTML != nil {
                return .attributedHTML(html)
            }
        }

        if let text = nonEmpty(context.plainText) {
            return .plainText(text)
        }
        if let html = nonEmpty(context.html) {
            return .htmlFallback(html)
        }
        return .empty
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

enum MessageDetailBodyLoadFailureOutcome: Equatable {
    case surfaceError(String)
    case surfaceFallbackNotice(String)
}

enum MessageOpenVisibilityStage: Equatable {
    case bodyState
    case webView
}

enum MessageOpenRenderCompletionPolicy {
    static func stage(hasHTML: Bool, usesRichRenderer: Bool) -> MessageOpenVisibilityStage {
        hasHTML && usesRichRenderer ? .webView : .bodyState
    }
}

enum MessageDetailPresentation {
    static func readReceiptPrompt(for request: ReadReceiptRequest) -> MessageReadReceiptPrompt {
        _ = request
        return MessageReadReceiptPrompt(
            title: String(localized: "Read receipt requested", bundle: .module),
            subtitle: String(
                localized: "The sender asked to be notified that you opened this message. Brev will only send a receipt if you choose to.",
                bundle: .module
            ),
            sendTitle: String(localized: "Send Receipt", bundle: .module),
            declineTitle: String(localized: "Decline", bundle: .module)
        )
    }

    static func readReceiptNotification(
        _ notification: ReadReceiptNotification
    ) -> MessageReadReceiptNotificationPresentation {
        MessageReadReceiptNotificationPresentation(
            title: String(localized: "Read receipt received", bundle: .module),
            subtitle: readReceiptNotificationSubtitle(notification),
            icon: "checkmark.seal"
        )
    }

    static func sentReadReceiptNotification(
        _ records: [MessageReadReceiptNotificationRecord]
    ) -> MessageReadReceiptNotificationPresentation {
        if records.count == 1, let record = records.first {
            return MessageReadReceiptNotificationPresentation(
                title: String(localized: "Read receipt received", bundle: .module),
                subtitle: sentReadReceiptNotificationSubtitle(record),
                icon: "checkmark.seal"
            )
        }
        return MessageReadReceiptNotificationPresentation(
            title: String(localized: "Read receipts received", bundle: .module),
            subtitle: String(
                localized: "\(records.count) recipients sent read receipts for this message.",
                bundle: .module
            ),
            icon: "checkmark.seal"
        )
    }

    static func displayPlainText(bodyPlainText: String?, fallbackSnippet: String) -> String? {
        let body = bodyPlainText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let body, !body.isEmpty {
            return bodyPlainText
        }
        let snippet = fallbackSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return snippet.isEmpty ? nil : fallbackSnippet
    }

    static func displayBody(
        loaded: MessageBody,
        rendered: RenderedBody,
        fallbackSnippet: String
    ) -> MessageBody {
        MessageBody(
            messageID: loaded.messageID,
            html: rendered.html,
            plainText: displayPlainText(
                bodyPlainText: rendered.plainText,
                fallbackSnippet: fallbackSnippet
            ),
            attachments: rendered.attachments,
            listUnsubscribe: loaded.listUnsubscribe,
            readReceiptRequest: loaded.readReceiptRequest,
            readReceiptNotification: loaded.readReceiptNotification,
            authenticationResults: loaded.authenticationResults
        )
    }

    static func previewFallbackPlainText(_ snippet: String) -> String? {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : snippet
    }

    static func bodyLoadErrorMessage(for error: any Error) -> String {
        localizedMessage(
            for: error,
            fallback: String(localized: "Couldn't load message body.", bundle: .module)
        )
    }

    /// Decides how a failed body load is surfaced. A failure with no displayed
    /// body replaces the reader with the error state; a failure while the
    /// snippet fallback is on screen keeps the snippet but must still surface
    /// a visible notice — silently keeping the snippet made live fetch
    /// failures indistinguishable from short messages.
    static func bodyLoadFailureOutcome(
        error: any Error,
        hasDisplayedFallbackBody: Bool
    ) -> MessageDetailBodyLoadFailureOutcome {
        let reason = bodyLoadErrorMessage(for: error)
        return hasDisplayedFallbackBody
            ? .surfaceFallbackNotice(reason)
            : .surfaceError(reason)
    }

    /// Collapsed recipient summary shared by the reader header and thread
    /// cards — "to A, B" or "to A, B + N more" past three recipients.
    static func collapsedRecipientLine(_ recipients: [Correspondent]) -> String {
        if recipients.isEmpty { return "" }
        let lead = recipients.prefix(3).map { $0.displayName }.joined(separator: ", ")
        let extra = recipients.count - 3
        return extra > 0
            ? String(localized: "to \(lead) + \(extra) more", bundle: .module)
            : String(localized: "to \(lead)", bundle: .module)
    }

    static func attachmentDisplayName(_ filename: String) -> String {
        safeDisplayFilename(filename)
    }

    static func attachmentDownloadErrorMessage(filename: String, error: any Error) -> String {
        let reason = localizedMessage(
            for: error,
            fallback: String(localized: "Unknown error.", bundle: .module)
        )
        return String(
            localized: "Couldn't download \"\(attachmentDisplayName(filename))\": \(reason)",
            bundle: .module
        )
    }

    static func attachmentDownloadErrorStatus(filename: String, error: any Error) -> MessageDetailInlineStatus {
        MessageDetailInlineStatus(
            message: attachmentDownloadErrorMessage(filename: filename, error: error),
            tone: .danger,
            isDismissible: true,
            lineLimit: nil
        )
    }

    static func bodyLoadErrorStatus(_ message: String) -> MessageDetailStatus {
        MessageDetailStatus(
            title: String(localized: "Couldn't load message", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: message,
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func markReadErrorStatus(for error: any Error) -> MessageDetailStatus {
        MessageDetailStatus(
            title: String(localized: "Couldn't mark as read", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: localizedMessage(
                for: error,
                fallback: String(localized: "Couldn't mark this message as read.", bundle: .module)
            ),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func inviteResponseErrorStatus(for error: any Error) -> MessageDetailStatus {
        MessageDetailStatus(
            title: String(localized: "Couldn't respond to invite", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: localizedMessage(
                for: error,
                fallback: String(localized: "Couldn't send your invite response.", bundle: .module)
            ),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func inviteLoadErrorStatus(for error: any Error) -> MessageDetailStatus {
        MessageDetailStatus(
            title: String(localized: "Couldn't load calendar invite", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: localizedMessage(
                for: error,
                fallback: String(localized: "Couldn't load the calendar invite.", bundle: .module)
            ),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func inviteParseErrorStatus(filename: String) -> MessageDetailStatus {
        MessageDetailStatus(
            title: String(localized: "Couldn't read calendar invite", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: String(
                localized: "Brev couldn't parse \"\(attachmentDisplayName(filename))\" as a calendar invite.",
                bundle: .module
            ),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    private static func safeDisplayFilename(_ filename: String) -> String {
        MessageAttachmentDownloadFilenamePolicy.safeFilename(
            suggestedName: filename
        )
    }

    private static func readReceiptNotificationSubtitle(
        _ notification: ReadReceiptNotification
    ) -> String {
        let action = readReceiptDispositionAction(notification.disposition)
        let recipient = nonEmpty(notification.finalRecipient)
        let originalMessageID = nonEmpty(notification.originalMessageID)

        switch (recipient, originalMessageID) {
        case (let recipient?, let originalMessageID?):
            // Subject-verb-object order is the same in every shipped language, so this frame
            // needs no catalog key (a key made only of specifiers cannot be a symbol).
            return "\(recipient) \(action) \(originalMessageID)."
        case (let recipient?, nil):
            return String(localized: "\(recipient) \(action) the message.", bundle: .module)
        case (nil, let originalMessageID?):
            return String(localized: "The recipient \(action) \(originalMessageID).", bundle: .module)
        case (nil, nil):
            return String(localized: "The recipient \(action) the message.", bundle: .module)
        }
    }

    private static func sentReadReceiptNotificationSubtitle(
        _ record: MessageReadReceiptNotificationRecord
    ) -> String {
        let action = readReceiptDispositionAction(record.disposition)
        if let recipient = nonEmpty(record.finalRecipient) {
            return String(localized: "\(recipient) \(action) this message.", bundle: .module)
        }
        return String(localized: "The recipient \(action) this message.", bundle: .module)
    }

    private static func readReceiptDispositionAction(_ disposition: String) -> String {
        let components = disposition
            .split(separator: ";", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let last = components.last, !last.isEmpty else {
            return String(localized: "reported receipt for", bundle: .module)
        }
        // MDN disposition modifiers (RFC 8098 section 3.2.6.2) become part of a
        // sentence, so the known ones are translated; anything else is shown as sent.
        switch last.lowercased() {
        case "displayed": return String(localized: "displayed", bundle: .module)
        case "deleted": return String(localized: "Deleted", bundle: .module).lowercased()
        case "dispatched": return String(localized: "dispatched", bundle: .module)
        case "processed": return String(localized: "processed", bundle: .module)
        case "denied": return String(localized: "denied", bundle: .module)
        case "failed": return String(localized: "failed", bundle: .module)
        default: return last.lowercased()
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func localizedMessage(for error: any Error, fallback: String) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? fallback : message
    }
}

/// One run of a plain-text body split at quote boundaries — contiguous
/// `>`-prefixed lines become a `quote` segment, everything else `text`.
enum PlainBodyQuoteSegment: Equatable, Sendable {
    case text(String)
    case quote(String)
}

/// Splits a plain-text message body into alternating normal/quoted runs so
/// the reader can render `>` quote lines as a styled block instead of
/// literal angle brackets (the sent-copy path has no HTML to style).
enum PlainBodyQuoteSegmentation {
    /// Quote runs collapse leading whitespace, the run of `>` markers, and
    /// one optional space; a line is quoted only when it starts with `>`
    /// after leading spaces. Empty lines between two quoted runs keep the
    /// runs separate so the visual block stays tight.
    static func segments(of body: String, checkingCancellation: Bool = false) -> [PlainBodyQuoteSegment] {
        var segments: [PlainBodyQuoteSegment] = []
        var textLines: [String] = []
        var quoteLines: [String] = []
        var pendingGap: [String] = []

        func flushText() {
            guard !textLines.isEmpty else { return }
            segments.append(.text(textLines.joined(separator: "\n")))
            textLines = []
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            segments.append(.quote(quoteLines.joined(separator: "\n")))
            quoteLines = []
        }

        for slice in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if checkingCancellation, Task.isCancelled { return [] }
            let line = String(slice)
            if let stripped = quoteContent(of: line) {
                if quoteLines.isEmpty {
                    textLines.append(contentsOf: pendingGap)
                    pendingGap = []
                    flushText()
                } else {
                    quoteLines.append(contentsOf: pendingGap)
                    pendingGap = []
                }
                quoteLines.append(stripped)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // Blank line: could sit inside a quote block — hold it until
                // the next content line decides which run it belongs to.
                pendingGap.append(line)
            } else {
                textLines.append(contentsOf: pendingGap)
                pendingGap = []
                flushQuote()
                textLines.append(line)
            }
        }
        // Keep a trailing newline with the quote instead of inserting an empty text run before it.
        if quoteLines.isEmpty {
            textLines.append(contentsOf: pendingGap)
        } else {
            quoteLines.append(contentsOf: pendingGap)
        }
        flushText()
        flushQuote()
        return segments
    }

    /// `"> > nested"` → `"nested"`; `nil` when the line isn't a quote line.
    private static func quoteContent(of line: String) -> String? {
        var rest = line.drop(while: { $0 == " " || $0 == "\t" })
        guard rest.hasPrefix(">") else { return nil }
        while rest.hasPrefix(">") {
            rest = rest.dropFirst()
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
        }
        return String(rest)
    }
}
