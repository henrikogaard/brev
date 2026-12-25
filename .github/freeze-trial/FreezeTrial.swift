// Temporary: only used by the Freeze trial workflow. Removed before review.
import Foundation
import SwiftUI

/// Writes what SwiftUI re-evaluates to a file and reports when the main thread stops answering.
public enum FreezeTrial {
    private static let started: Void = start()

    /// Called first in the app, before SwiftUI has prepared anything.
    public static func begin() { started }

    static func note(_ text: String) {
        print(String(format: "%.3f ", Date().timeIntervalSince1970) + text)
    }

    private static func start() {
        guard let folder = ProcessInfo.processInfo.environment["BREV_TRIAL_DIR"] else { return }
        freopen(folder + "/app.log", "a", stdout)
        setvbuf(stdout, nil, _IOLBF, 0)
        note("START pid=\(getpid())")
        if ProcessInfo.processInfo.environment["BREV_TRIAL_STARVE"] == "1" {
            // SwiftUI prepares its types on this queue. Blocks that came first and never end keep it
            // waiting for good, which is the worst a busy iPhone can do for a while.
            for _ in 0 ..< ProcessInfo.processInfo.activeProcessorCount * 2 {
                DispatchQueue.global(qos: .utility).async { while true {} }
            }
        }
        Thread.detachNewThread {
            while true {
                let sent = Date()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 20) == .timedOut {
                    note("FROZEN pid=\(getpid())")
                    _ = FileManager.default.createFile(atPath: folder + "/frozen-\(getpid())", contents: nil)
                    if answered.wait(timeout: .now() + 90) == .timedOut { kill(getpid(), SIGKILL) }
                    note("RECOVERED after \(Int(Date().timeIntervalSince(sent))) s")
                }
                note("ALIVE pid=\(getpid())")
                Thread.sleep(forTimeInterval: 3)
            }
        }
    }
}
