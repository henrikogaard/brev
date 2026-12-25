// Temporary: only used by the Reader stall check workflow. Removed before review.
import Foundation
import SwiftUI
import UIKit
import WebKit

/// Writes what SwiftUI re-evaluates to a file, blocks SwiftUI's background queue on request and
/// reports every three seconds what the main thread, the push animation and the web views are doing.
public enum FreezeTrial {
    private static let started: Void = start()
    private nonisolated(unsafe) static let stop: UnsafeMutablePointer<Int32> = {
        let flag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        flag.initialize(to: 0)
        return flag
    }()

    /// Called first in the app, before SwiftUI has prepared anything.
    public static func begin() { started }

    static func note(_ text: String) {
        print(String(format: "%.3f ", Date().timeIntervalSince1970) + text)
    }

    /// The message text is on its way to the screen. The test waits for this file.
    static func textShown() {
        note("TEXT SHOWN")
        guard let folder = ProcessInfo.processInfo.environment["BREV_TRIAL_DIR"] else { return }
        _ = FileManager.default.createFile(atPath: folder + "/shown", contents: nil)
    }

    private static func block() {
        // SwiftUI prepares its types on this queue. Loops that came first and do not end keep it waiting.
        // At the lowest priority they hold their place in the queue, but give way to the rest of the system.
        // Without that they also slow down everything else in the simulator, as in the first rounds.
        let low = ProcessInfo.processInfo.environment["BREV_TRIAL_LOOPS"] == "low"
        for _ in 0 ..< ProcessInfo.processInfo.activeProcessorCount * 2 {
            DispatchQueue.global(qos: .utility).async {
                if low { setpriority(PRIO_DARWIN_THREAD, 0, PRIO_DARWIN_BG) }
                while stop.pointee == 0 {}
                if low { setpriority(PRIO_DARWIN_THREAD, 0, 0) }
            }
        }
        note("BLOCKED")
    }

    /// The reader asks for its message text. When the test asked for it, the text now meets the state from the
    /// process dumps, for 25 seconds: iOS can't start processes, or all Swift worker threads are taken.
    static func textRequested() {
        note("TEXT REQUESTED")
        guard let folder = ProcessInfo.processInfo.environment["BREV_TRIAL_DIR"] else { return }
        let files = FileManager.default
        if (try? files.removeItem(atPath: folder + "/arm-launcher")) != nil {
            _ = files.createFile(atPath: folder + "/pause", contents: nil)
            var tries = 0
            while access(folder + "/paused", F_OK) != 0, tries < 100 {
                usleep(50000)
                tries += 1
            }
            note(tries < 100 ? "LAUNCHER PAUSED" : "LAUNCHER NOT PAUSED")
        }
        if (try? files.removeItem(atPath: folder + "/arm-threads")) != nil {
            let count = ProcessInfo.processInfo.activeProcessorCount * 2
            let end = DispatchSemaphore(value: 0)
            for _ in 0 ..< count {
                Task.detached(priority: .userInitiated) { hold(end) }
            }
            note("THREADS HELD")
            Thread.detachNewThread {
                Thread.sleep(forTimeInterval: 10)
                _ = FileManager.default.createFile(atPath: folder + "/dump-request", contents: Data("threads".utf8))
                Thread.sleep(forTimeInterval: 15)
                note("THREADS FREED")
                for _ in 0 ..< count { end.signal() }
            }
        }
    }

    private static func hold(_ end: DispatchSemaphore) { end.wait() }

    /// How often the main run loop has come to rest. SwiftUI applies updates just before that.
    private nonisolated(unsafe) static var rests = 0

    @MainActor
    private static func screen() -> String {
        var webViews: [String] = []
        var moving = false
        func walk(_ view: UIView, _ alpha: CGFloat) {
            let alpha = view.isHidden ? 0 : alpha * view.alpha
            if let web = view as? WKWebView {
                webViews.append(String(
                    format: "loading=%d progress=%.2f %.0fx%.0f alpha=%.2f",
                    web.isLoading ? 1 : 0, web.estimatedProgress, web.bounds.width, web.bounds.height, alpha
                ))
            }
            view.subviews.forEach { walk($0, alpha) }
        }
        func walk(_ controller: UIViewController) {
            if controller.transitionCoordinator != nil { moving = true }
            controller.children.forEach(walk)
            if let presented = controller.presentedViewController { walk(presented) }
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                walk(window, 1)
                window.rootViewController.map(walk)
            }
        }
        return "rests=\(rests) mode=\(RunLoop.main.currentMode?.rawValue ?? "none") moving=\(moving) web=\(webViews)"
    }

    private static func start() {
        guard let folder = ProcessInfo.processInfo.environment["BREV_TRIAL_DIR"] else { return }
        freopen(folder + "/app.log", "a", stdout)
        setvbuf(stdout, nil, _IOLBF, 0)
        note("START pid=\(getpid())")
        let mode = ProcessInfo.processInfo.environment["BREV_TRIAL_STARVE"]
        if mode == "launch" { block() }
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { _, _ in rests += 1 }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        Thread.detachNewThread {
            var waiting = mode == "later"
            while stop.pointee == 0 {
                if waiting, access(folder + "/block", F_OK) == 0 {
                    waiting = false
                    block()
                }
                if access(folder + "/release", F_OK) == 0 {
                    stop.pointee = 1
                    note("RELEASED")
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        Thread.detachNewThread {
            while true {
                let sent = Date()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    note("ALIVE pid=\(getpid()) \(screen())")
                    answered.signal()
                }
                if answered.wait(timeout: .now() + 20) == .timedOut {
                    note("FROZEN pid=\(getpid())")
                    _ = FileManager.default.createFile(atPath: folder + "/frozen-\(getpid())", contents: nil)
                    if answered.wait(timeout: .now() + 90) == .timedOut { kill(getpid(), SIGKILL) }
                    note("RECOVERED after \(Int(Date().timeIntervalSince(sent))) s")
                }
                Thread.sleep(forTimeInterval: 3)
            }
        }
    }
}
