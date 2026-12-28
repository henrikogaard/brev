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

@Suite("Mailbox chat notice")
struct MailboxChatNoticeTests {
    private let reasons: [MailboxChatDisabledReason] = [.missingBackend, .notEnabled, .consentRequired]

    @Test("every blocked state offers a way out")
    func everyBlockedStateOffersAWayOut() {
        for reason in reasons {
            #expect(!reason.message.isEmpty)
            #expect(!reason.actionTitle.isEmpty)
            #expect(reason.actionTitle != reason.message)
        }
    }

    @Test("a missing service is chosen in Settings")
    func missingServiceIsChosenInSettings() {
        let reason = MailboxChatDisabledReason.missingBackend

        #expect(reason.step == .chooseService)
        #expect(reason.actionTitle == "Set Up AI…")
        // Says what is missing, and that online is only one of the choices.
        #expect(reason.message.contains("AI service"))
        #expect(reason.message.contains("online"))
    }

    @Test("a service that only needs turning on asks right here")
    func aServiceThatOnlyNeedsTurningOnAsksRightHere() {
        for reason in [MailboxChatDisabledReason.notEnabled, .consentRequired] {
            #expect(reason.step == .turnOn)
            #expect(reason.actionTitle == "Turn On AI…")
        }
    }
}
