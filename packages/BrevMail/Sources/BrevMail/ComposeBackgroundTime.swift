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

import Foundation
#if os(iOS)
import UIKit
#endif

/// Holds background time for work that is already in progress when iOS suspends Brev.
@MainActor
enum BackgroundSaveTime {
    /// Starts a background task that runs the given closure if iOS calls time,
    /// and returns the closure that ends the task.
    typealias Begin = @MainActor (_ onExpiration: @escaping @MainActor () -> Void) -> @MainActor () -> Void

    /// Ends one background task exactly once, whichever comes first: the work
    /// finishing or iOS calling time.
    @MainActor
    private final class Assertion {
        var end: (@MainActor () -> Void)?

        func finish() {
            let end = end
            self.end = nil
            end?()
        }
    }

    /// Acquire the assertion synchronously, before returning from the scene
    /// change. Expiration releases it without interrupting an atomic save.
    static func run(begin: Begin, work: @escaping @MainActor () async -> Void) {
        let assertion = Assertion()
        assertion.end = begin { assertion.finish() }
        Task { @MainActor in
            await work()
            assertion.finish()
        }
    }

    #if os(iOS)
    static func begin(named name: String) -> Begin {
        { onExpiration in
            let identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
                MainActor.assumeIsolated { onExpiration() }
            }
            return {
                guard identifier != .invalid else { return }
                UIApplication.shared.endBackgroundTask(identifier)
            }
        }
    }
    #endif
}

@MainActor
enum ComposeBackgroundTime {
    static func finishPendingSaves(in tracker: ComposeDismissalSaveTracker, begin: BackgroundSaveTime.Begin) {
        guard tracker.hasPendingSaves else { return }
        BackgroundSaveTime.run(begin: begin) {
            _ = await tracker.waitForPendingSaves(timeout: .seconds(60))
        }
    }

    #if os(iOS)
    /// Tests replace this because they run without an application object.
    static var beginTask = BackgroundSaveTime.begin(named: "Save drafts")

    /// Holds background time for the draft saves and sends running now.
    static func finishPendingSaves() {
        finishPendingSaves(in: .shared, begin: beginTask)
    }
    #endif
}
