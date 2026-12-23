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
import Foundation
import Testing

@Suite("Compose dismissal save tracker")
@MainActor
struct ComposeDismissalSaveTrackerTests {
    @Test("waiting with no saves in flight returns at once")
    func waitWithoutSavesReturns() async {
        let tracker = ComposeDismissalSaveTracker()
        #expect(await tracker.waitForPendingSaves(timeout: .seconds(60)))
    }

    @Test("waiting returns once every tracked save has finished")
    func waitReturnsWhenSavesFinish() async {
        let tracker = ComposeDismissalSaveTracker()
        var finished = 0
        tracker.track { try? await Task.sleep(for: .milliseconds(20)); finished += 1 }
        tracker.track { finished += 1 }
        #expect(await tracker.waitForPendingSaves(timeout: .seconds(30)))
        #expect(finished == 2)
        #expect(!tracker.hasPendingSaves)
    }

    @Test("a save that never finishes cannot hold the wait past its timeout", .timeLimit(.minutes(1)))
    func waitIsBounded() async {
        let tracker = ComposeDismissalSaveTracker()
        let gate = AsyncStream<Void>.makeStream()
        tracker.track { for await _ in gate.stream {} }
        // The save never finishes, so only the timeout can end this wait. The
        // elapsed time is not asserted: the main actor the timeout resumes on
        // can be busy with other tests for seconds.
        #expect(await !tracker.waitForPendingSaves(timeout: .milliseconds(50)))
        #expect(tracker.hasPendingSaves)
        gate.continuation.finish()
    }

    @Test("background time is held until the saves finish, and ends once when iOS calls time first", arguments: [false, true])
    func backgroundTimeEndsOnce(expires: Bool) async {
        let tracker = ComposeDismissalSaveTracker()
        let gate = AsyncStream<Void>.makeStream()
        var saved = false
        let save = tracker.track {
            for await _ in gate.stream {}
            saved = true
        }
        var expire: (@MainActor () -> Void)?
        var ended = 0
        ComposeBackgroundTime.finishPendingSaves(in: tracker) { onExpiration in
            expire = onExpiration
            return { ended += 1 }
        }
        #expect(ended == 0)
        if expires {
            expire?()
            #expect(ended == 1)
        }
        gate.continuation.finish()
        await save.value
        #expect(saved, "calling time does not cancel the save")
        for _ in 0 ..< 200 where ended == 0 {
            await Task.yield()
        }
        #expect(ended == 1)
    }

    @Test("no background time is asked for when nothing is being saved or sent")
    func noBackgroundTimeWithoutWork() {
        var begins = 0
        ComposeBackgroundTime.finishPendingSaves(in: ComposeDismissalSaveTracker()) { _ in
            begins += 1
            return {}
        }
        #expect(begins == 0)
    }

    @Test("work run in place starts before anything else on the main actor, and is tracked until it returns")
    func performRunsWorkInPlace() async {
        let tracker = ComposeDismissalSaveTracker()
        let gate = AsyncStream<Void>.makeStream()
        var isSending = false
        var seenByNextTurn: Bool?
        let send = Task { @MainActor in
            // A close landing on the next main-actor turn must already see the send.
            Task { @MainActor in seenByNextTurn = isSending }
            await tracker.perform {
                isSending = true
                for await _ in gate.stream {}
            }
        }
        while seenByNextTurn == nil {
            await Task.yield()
        }
        #expect(seenByNextTurn == true)
        #expect(tracker.hasPendingSaves)
        #expect(await !tracker.waitForPendingSaves(timeout: .milliseconds(20)))
        gate.continuation.finish()
        await send.value
        #expect(!tracker.hasPendingSaves)
    }
}
