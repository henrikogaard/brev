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
import BrevSettings
import Foundation

enum NotificationInlineReplyComposer {
    /// Builds the same plain-text reply draft as the compose surface, without
    /// adding a quote that the user cannot see or edit from the notification.
    static func draft(
        id: String,
        userText: String,
        header: MessageHeader,
        accountEmail: String,
        signatureBody: String?,
        securityMode: OutboundMessageSecurityMode
    ) -> Draft? {
        let normalizedText = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedText.isEmpty else { return nil }

        let recipients = ComposeReplyResolver.recipients(
            for: header,
            mode: .sender,
            accountEmail: accountEmail
        )
        guard !recipients.isEmpty else { return nil }

        return ComposeDraftBuilder.draft(
            id: id,
            replyingTo: header,
            forwardingFrom: nil,
            to: recipients,
            cc: [],
            bcc: [],
            subject: ComposeReplyFormatter.subject(for: header.subject),
            bodyText: normalizedText,
            signatureBody: signatureBody,
            securityMode: securityMode
        )
    }
}

enum NotificationInlineReplyOutcome: Equatable, Sendable {
    case sent
    /// `reason` is the account's own explanation, when it has one the user can act on.
    case failed(draftWasSaved: Bool, reason: String? = nil)

    /// What the quick reply bar says about a failure. Nil leaves its general text.
    var quickReplyFailureMessage: String? {
        guard case .failed(let draftWasSaved, let reason) = self else { return nil }
        if let reason { return Self.explanation(reason, draftWasSaved: draftWasSaved) }
        return draftWasSaved
            ? String(localized: "Couldn't send. Your reply was saved as a draft.", bundle: .module)
            : nil
    }

    fileprivate static func explanation(_ reason: String, draftWasSaved: Bool) -> String {
        guard draftWasSaved else { return reason }
        return reason + "\n" + String(localized: "Your reply was saved as a draft.", bundle: .module)
    }
}

enum NotificationInlineReplyPipeline {
    /// Saves first because a notification reply has no open compose surface to
    /// retain the text if SMTP delivery fails. Sending the persisted value also
    /// preserves any backend-assigned remote draft identifier.
    @MainActor
    static func deliver(
        draft: Draft,
        accountID: String,
        store: RecentRecipientStore = RecentRecipientStore(),
        save: (Draft) async throws -> Draft,
        send: (Draft) async throws -> SendResult
    ) async -> NotificationInlineReplyOutcome {
        let saved: Draft
        do {
            saved = try await save(draft)
        } catch {
            return .failed(draftWasSaved: false, reason: ComposePresentation.replyFailureReason(for: error))
        }

        do {
            let result = try await send(saved)
            store.recordDelivery(of: saved, result: result, accountID: accountID)
            return .sent
        } catch {
            return .failed(draftWasSaved: true, reason: ComposePresentation.replyFailureReason(for: error))
        }
    }
}

struct NotificationReplyFailurePayload: Equatable, Sendable {
    let title: String
    let body: String
    let threadIdentifier: String
    let userInfo: [String: String]
}

enum NotificationReplyFailurePolicy {
    static func payload(
        route: NotificationMailRoute,
        draftWasSaved: Bool,
        reason: String? = nil
    ) -> NotificationReplyFailurePayload {
        let title: String
        let body: String
        if let reason {
            // The reason can be that the reply may have been delivered after all.
            title = String(localized: "Check your reply", bundle: .module)
            body = NotificationInlineReplyOutcome.explanation(reason, draftWasSaved: draftWasSaved)
        } else {
            title = String(localized: "Reply not sent", bundle: .module)
            body = draftWasSaved
                ? String(localized: "Your reply is saved in Drafts. Open Brev to try again.", bundle: .module)
                : String(localized: "Open Brev to review the message and try again.", bundle: .module)
        }
        return NotificationReplyFailurePayload(
            title: title,
            body: body,
            threadIdentifier: "\(route.accountID):\(route.folderID)",
            userInfo: NotificationRoutingPolicy.userInfo(for: route)
        )
    }
}
