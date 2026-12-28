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

import BrevAI
@testable import BrevMail
import Testing

@Suite("Mailbox chat availability")
struct MailboxChatAvailabilityTests {
    @Test("availability requires enabled consented AI backend")
    func availabilityRequiresEnabledConsentedAIBackend() {
        let base = MailboxChatAvailabilityState(
            settings: AIWriterSettings(isEnabled: true, consentGiven: true),
            hasProviderBackend: true
        )

        #expect(MailboxChatAvailability.disabledReason(in: base) == nil)
        #expect(MailboxChatAvailability.disabledReason(in: base.with(hasProviderBackend: false)) == .missingBackend)
        #expect(MailboxChatAvailability.disabledReason(in: base.with(settings: .defaults)) == .notEnabled)
        #expect(MailboxChatAvailability.disabledReason(
            in: base.with(settings: AIWriterSettings(isEnabled: true, consentGiven: false))
        ) == .consentRequired)
    }

    @Test("a question is sent only when it says something and nothing is running")
    func aQuestionIsSentOnlyWhenItCanBeAnswered() {
        func outcome(
            _ prompt: String,
            isSending: Bool = false,
            _ reason: MailboxChatDisabledReason? = nil
        ) -> AssistantPromptSubmissionGate.Outcome {
            AssistantPromptSubmissionGate.evaluate(prompt: prompt, isSending: isSending, disabledReason: reason)
        }

        #expect(outcome("  Any invoices?\n") == .send("Any invoices?"))
        #expect(outcome(" \n ") == .ignore)
        #expect(outcome("Any invoices?", isSending: true) == .ignore)
        #expect(outcome("Any invoices?", .missingBackend) == .openSettings)
        #expect(outcome("Any invoices?", .notEnabled) == .requestConsent)
        #expect(outcome("Any invoices?", .consentRequired) == .requestConsent)
        // Nothing to send opens nothing either.
        #expect(outcome("", .missingBackend) == .ignore)
    }
}

private extension MailboxChatAvailabilityState {
    func with(
        settings: AIWriterSettings? = nil,
        hasProviderBackend: Bool? = nil
    ) -> MailboxChatAvailabilityState {
        MailboxChatAvailabilityState(
            settings: settings ?? self.settings,
            hasProviderBackend: hasProviderBackend ?? self.hasProviderBackend
        )
    }
}
