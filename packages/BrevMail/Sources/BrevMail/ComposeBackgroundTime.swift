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

/// Asks iOS to keep Brev running after it leaves the foreground until the draft
/// saves and sends under way have finished.
@MainActor
enum ComposeBackgroundTime {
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

    /// Holds background time for what `tracker` tracks now. When iOS calls time
    /// the task ends but the work is not cancelled: it goes on if Brev is
    /// resumed, and a cancelled write could leave a draft Brev does not know.
    static func finishPendingSaves(in tracker: ComposeDismissalSaveTracker, begin: Begin) {
        guard tracker.hasPendingSaves else { return }
        let assertion = Assertion()
        assertion.end = begin { assertion.finish() }
        Task { @MainActor in
            // iOS grants about half a minute.
            _ = await tracker.waitForPendingSaves(timeout: .seconds(60))
            assertion.finish()
        }
    }

    #if os(iOS)
    /// Tests replace this: they run without an application object.
    static var beginTask: Begin = { onExpiration in
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Save drafts") {
            MainActor.assumeIsolated { onExpiration() }
        }
        return {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
        }
    }

    /// Holds background time for the draft saves and sends running now.
    static func finishPendingSaves() {
        finishPendingSaves(in: .shared, begin: beginTask)
    }
    #endif
}
