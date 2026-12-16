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
        #expect(await tracker.waitForPendingSaves(timeout: .seconds(5)))
    }

    @Test("waiting returns once every tracked save has finished")
    func waitReturnsWhenSavesFinish() async {
        let tracker = ComposeDismissalSaveTracker()
        var finished = 0
        tracker.track { try? await Task.sleep(for: .milliseconds(20)); finished += 1 }
        tracker.track { finished += 1 }
        #expect(await tracker.waitForPendingSaves(timeout: .seconds(5)))
        #expect(finished == 2)
        #expect(!tracker.hasPendingSaves)
    }

    @Test("a save that never finishes cannot hold the wait past its timeout")
    func waitIsBounded() async {
        let tracker = ComposeDismissalSaveTracker()
        let gate = AsyncStream<Void>.makeStream()
        tracker.track { for await _ in gate.stream {} }
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await !tracker.waitForPendingSaves(timeout: .milliseconds(50)))
        #expect(clock.now - start < .seconds(2))
        #expect(tracker.hasPendingSaves)
        gate.continuation.finish()
    }
}
