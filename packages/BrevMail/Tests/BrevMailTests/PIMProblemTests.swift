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

import BrevCalendar
@testable import BrevMail
import Foundation
import Testing

@Suite("What Calendar, Contacts and Tasks say when something fails")
struct PIMProblemTests {
    private static func source(
        _ name: String = "Work", status: PIMSourceStatus, detail: String? = nil
    ) -> PIMSource {
        PIMSource(id: name, kind: .calendar, provider: .calDAV, displayName: name, status: status, statusDetail: detail)
    }

    @Test("Each account that couldn't sync is named, with the reason")
    func failedSync() {
        let sources = [
            Self.source("Work", status: .failed, detail: "The server is busy."),
            Self.source("Home", status: .ready),
            Self.source("Club", status: .ready, detail: "This server can't sync calendars."),
            Self.source("Old", status: .disconnected),
        ]
        #expect(PIMProblem.syncFailures(of: sources, lastSyncAt: Date()) == [
            "Couldn't sync Work. The server is busy.",
            "Couldn't sync everything in Club. This server can't sync calendars.",
        ])
    }

    @Test("With one account the text also says how old the list is")
    func lastUpdated() throws {
        let texts = PIMProblem.syncFailures(
            of: [Self.source(status: .authenticationRequired, detail: "Sign in again.")],
            lastSyncAt: Date().addingTimeInterval(-2 * 86400)
        )
        let text = try #require(texts.first)
        #expect(text.hasPrefix("Couldn't sync Work. Sign in again. Last updated "))
    }

    @Test("A sync that never started is told apart from one the account knows about")
    func unsavedFailure() {
        #expect(PIMProblem.unsavedSyncFailure(of: Self.source(status: .ready), reason: "The disk is full.")
            == "Couldn't sync Work. The disk is full.")
        #expect(PIMProblem.unsavedSyncFailure(
            of: Self.source(status: .failed, detail: "The server is busy."), reason: "The server is busy."
        ) == nil)
    }

    @Test("A change that may be saved isn't called unsaved")
    func unknownOutcome() {
        for error in [PIMWriteInterruption.outcomeUnknown, .serverError(retryAfter: nil)] {
            #expect(PIMProblem.saving("Couldn't save the event.", error) == error.localizedDescription)
        }
        #expect(PIMProblem.saving("Couldn't save the event.", PIMEventWriteService.WriteError.notWritable)
            == "Couldn't save the event. This calendar is read-only.")
    }
}
