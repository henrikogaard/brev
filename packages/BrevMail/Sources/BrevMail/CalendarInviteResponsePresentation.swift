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

struct CalendarInviteLocalResponse: Equatable {
    let messageID: MessageHeader.ID
    let response: AttendeeState
}

struct CalendarInviteResponseRequest: Equatable, Sendable {
    let messageID: MessageHeader.ID
    let sourceID: MailSourceID?
    let response: AttendeeState

    init(
        messageID: MessageHeader.ID,
        sourceID: MailSourceID? = nil,
        response: AttendeeState
    ) {
        self.messageID = messageID
        self.sourceID = sourceID
        self.response = response
    }
}

enum CalendarInviteResponseStartPolicy {
    static func canStartResponse(
        activeRequest: CalendarInviteResponseRequest?,
        isBlocked: Bool
    ) -> Bool {
        !isBlocked && activeRequest == nil
    }
}

enum CalendarInviteResponsePolicy {
    static func canApplyResponse(
        request: CalendarInviteResponseRequest,
        activeRequest: CalendarInviteResponseRequest?,
        currentSourceID: MailSourceID? = nil,
        currentMessageID: MessageHeader.ID?
    ) -> Bool {
        activeRequest == request
            && currentSourceID == request.sourceID
            && currentMessageID == request.messageID
    }
}

struct CalendarInviteResponsePresentation: Equatable {
    /// The answer on record, as a sentence. Nil until there is one.
    let label: String?
    let showsActions: Bool

    static var cannotAnswerText: String {
        String(localized: "This account can't answer invitations.", bundle: .module)
    }

    static func resolve(
        header: MessageHeader,
        localResponse: CalendarInviteLocalResponse?
    ) -> CalendarInviteResponsePresentation? {
        if let localResponse, localResponse.messageID == header.id {
            return CalendarInviteResponsePresentation(
                label: sentence(for: localResponse.response),
                showsActions: false
            )
        }

        if header.isAnswered {
            return CalendarInviteResponsePresentation(
                label: sentence(for: .needsAction),
                showsActions: false
            )
        }

        return CalendarInviteResponsePresentation(
            label: nil,
            showsActions: true
        )
    }

    static func confirmationMessage(for response: AttendeeState) -> String {
        confirmationStatus(for: response).message
    }

    static func confirmationStatus(
        for response: AttendeeState,
        sendResult: SendResult? = nil
    ) -> MailRootStatus {
        if sendResult?.warnings.contains(.sentCopyAppendFailed) == true {
            return MailRootStatus(
                message: String(
                    localized:
                    "\(sentence(for: response)), but Brev couldn't save a copy to Sent.",
                    bundle: .module
                ),
                tone: .warning
            )
        }
        return MailRootStatus(
            message: sentence(for: response) + ".",
            tone: .success
        )
    }

    /// The confirmation shown after the mail reply succeeded and the
    /// shared-calendar reconciliation ran (#10). The mail outcome is
    /// always stated first; the calendar outcome follows so a partial
    /// failure never reads as a full success.
    static func confirmationStatus(
        for response: AttendeeState,
        sendResult: SendResult? = nil,
        reconciliation: CalendarInviteReconciliation
    ) -> MailRootStatus {
        let base = confirmationStatus(
            for: response,
            sendResult: sendResult
        )
        switch reconciliation {
        case .updated(let sourceName):
            return MailRootStatus(
                message: base.message + " " + String(
                    localized: "The calendar “\(sourceName)” is updated.",
                    bundle: .module
                ),
                tone: .success
            )
        case .notSynced:
            return MailRootStatus(
                message: base.message + " " + String(
                    localized:
                    "The event isn't in your calendar in Brev.",
                    bundle: .module
                ),
                tone: .info
            )
        case .notWritable(let sourceName):
            return MailRootStatus(
                message: base.message + " " + String(
                    localized:
                    "“\(sourceName)” can only be viewed, so the event there is unchanged.",
                    bundle: .module
                ),
                tone: .warning
            )
        case .noMatchingAttendee:
            return MailRootStatus(
                message: base.message + " " + String(
                    localized:
                    "You aren't on the guest list in your calendar, so the event there is unchanged.",
                    bundle: .module
                ),
                tone: .info
            )
        case .failed(let sourceName, let message):
            return MailRootStatus(
                message: base.message + " " + String(
                    localized: "Couldn't update the calendar “\(sourceName)”. \(message)",
                    bundle: .module
                ),
                tone: .warning
            )
        }
    }

    /// Your answer as a sentence without its full stop. `AttendeeState` lives in
    /// BrevBackend, so its English `displayLabel` stays a model token.
    private static func sentence(for response: AttendeeState) -> String {
        switch response {
        case .accepted:
            String(localized: "You accepted this invitation", bundle: .module)
        case .tentative:
            String(localized: "You answered maybe to this invitation", bundle: .module)
        case .declined:
            String(localized: "You declined this invitation", bundle: .module)
        case .needsAction:
            String(localized: "You have answered this invitation", bundle: .module)
        }
    }
}
