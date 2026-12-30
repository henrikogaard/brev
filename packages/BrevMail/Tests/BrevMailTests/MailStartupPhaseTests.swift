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
import Observation
import Testing

@Suite("MailStartupPhase")
struct MailStartupPhaseTests {
    @Test("Retention waits for background startup and source loading", arguments: [false, true])
    @MainActor
    func initialRetention(slowSecondAccount: Bool) {
        let controller = MailStartupPhaseController()
        controller.advance(to: .cachedUsable)
        controller.advance(to: .interactive)
        if slowSecondAccount { controller.advance(to: .background) }
        #expect(controller.retentionRevision(loadingSources: true, sourceRevision: 1) == nil)
        if !slowSecondAccount {
            #expect(controller.retentionRevision(loadingSources: false, sourceRevision: 2) == nil)
            controller.advance(to: .background)
        }
        #expect(controller.retentionRevision(loadingSources: false, sourceRevision: 2) == 2)
    }

    @Test("A successful retry after a source timeout sweeps only the newly available mailbox")
    @MainActor
    func initialRetentionAfterRetry() {
        let controller = MailStartupPhaseController()
        controller.advance(to: .background)
        let first = MailSourceID(accountID: "first", mailboxID: "inbox")
        let late = MailSourceID(accountID: "second", mailboxID: "inbox")
        #expect(controller.retentionRevision(loadingSources: false, sourceRevision: 1) == 1)
        #expect(controller.needsInitialRetention(for: first))
        controller.finishedInitialRetention(for: first)
        #expect(controller.retentionRevision(loadingSources: true, sourceRevision: 1) == nil)
        #expect(controller.retentionRevision(loadingSources: false, sourceRevision: 2) == 2)
        #expect([first, late].filter { controller.needsInitialRetention(for: $0) } == [late])
        controller.finishedInitialRetention(for: late)
        #expect(!controller.needsInitialRetention(for: first))
        #expect(!controller.needsInitialRetention(for: late))
    }

    @Test("Opening live sync waits for cached content and does not restart for maintenance")
    @MainActor
    func readinessGates() async {
        let controller = MailStartupPhaseController()
        controller.advance(to: .cachedUsable)
        #expect(!controller.allows(.interactive))
        #expect(!controller.allows(.background))
        await confirmation("interactive gate invalidated") { observed in
            withObservationTracking {
                _ = controller.allows(.interactive)
            } onChange: {
                observed()
            }
            controller.advance(to: .interactive)
        }
        let live = controller.allows(.interactive)
        #expect(live)
        #expect(!controller.allows(.background))
        controller.advance(to: .background)
        #expect(live == controller.allows(.interactive))
    }

    @Test("phase controller advances only forward")
    @MainActor
    func phaseControllerAdvancesOnlyForward() {
        let controller = MailStartupPhaseController()
        #expect(controller.phase == .cold)
        #expect(controller.advance(to: .cachedUsable))
        #expect(controller.phase == .cachedUsable)
        #expect(!controller.advance(to: .cold))
        #expect(controller.phase == .cachedUsable)
        #expect(controller.advance(to: .interactive))
        #expect(controller.allows(.cachedUsable))
        #expect(controller.advance(to: .background))
        #expect(controller.allows(.background))
    }
}
