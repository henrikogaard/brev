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

/// An Outbox with a message in every state and two changes that wait.
@MainActor
enum OutboxFixture {
    static func list() -> OutboxList {
        let date = Date(timeIntervalSince1970: 1_788_780_000)
        return OutboxList(
            scheduled: [
                PendingScheduledSend(draftID: "waiting", scheduledFor: date, subject: "Monday project update"),
                PendingScheduledSend(draftID: "delivering", scheduledFor: date, subject: "Meeting notes", state: .delivering),
                PendingScheduledSend(
                    draftID: "review",
                    scheduledFor: date,
                    subject: "Proposal for the new office",
                    state: .needsReview,
                    lastError: "Delivery could not be confirmed. Check Sent before trying again."
                )
            ],
            changes: [
                PendingMutation(
                    kind: .move(folderID: "receipts"), messageIDs: ["1", "2"], createdAt: date.addingTimeInterval(-900)
                ),
                PendingMutation(kind: .setRead(true), messageIDs: ["1"], createdAt: date.addingTimeInterval(-3000))
            ],
            folders: [Folder(id: "receipts", name: "Receipts", role: .custom)],
            notice: OutboxNotice(
                message: "2 changes are still waiting. Brev tries again when the server answers.", tone: .warning
            ),
            isBusy: false,
            canEditSchedules: true,
            onChangeTime: { _ in },
            onMoveToDrafts: { _ in },
            onDiscard: { _ in },
            onDiscardAll: {},
            onSync: {}
        )
    }
}
