// Temporary: only used by the Freeze trial workflow. Removed before review.
import Foundation
import SwiftUI

/// Writes what SwiftUI re-evaluates to a file and reports when the main thread stops answering.
enum FreezeTrial {
    static let started: Void = start()

    static func note(_ text: String) {
        print(String(format: "%.3f ", Date().timeIntervalSince1970) + text)
    }

    private static func start() {
        guard let folder = ProcessInfo.processInfo.environment["BREV_TRIAL_DIR"] else { return }
        freopen(folder + "/app.log", "a", stdout)
        setvbuf(stdout, nil, _IOLBF, 0)
        note("START pid=\(getpid())")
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
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }
}
