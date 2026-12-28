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

@Suite("Mailbox chat provider labels")
struct MailboxChatProviderLabelPolicyTests {
    @Test("what Brev says itself names this device, not a service")
    func ownTurnsNameThisDevice() {
        #expect(MailboxChatProviderLabelPolicy.localClarification() == OnDeviceAIPlatformLabel.transparencyLabel)
        #expect(MailboxChatProviderLabelPolicy.localError() == OnDeviceAIPlatformLabel.transparencyLabel)
    }

    @Test("action planner turns use local planner label")
    func actionPlannerTurnsUseLocalPlannerLabel() {
        #expect(MailboxChatProviderLabelPolicy.actionPlanner() == MailboxChatController.localActionProviderLabel)
    }
}
