
// Temporary: only used by the Reader stall check workflow. Removed before review.
extension MailWalkthroughUITests {
    func testFreezeTrial() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = try XCTUnwrap(environment["TRIAL_DIR"])
        let end = Date().addingTimeInterval(60 * (Double(environment["TRIAL_MINUTES"] ?? "") ?? 20))
        let files = FileManager.default
        func note(_ text: String) {
            let line = String(format: "%.3f TEST ", Date().timeIntervalSince1970) + text + "\n"
            for name in ["app.log", "events.log"] {
                guard let file = FileHandle(forWritingAtPath: folder + "/" + name) else { continue }
                file.seekToEndOfFile()
                file.write(Data(line.utf8))
                try? file.close()
            }
        }
        func make(_ name: String, _ text: String = "") {
            _ = files.createFile(atPath: folder + "/" + name, contents: Data(text.utf8))
        }
        func clear(_ names: String...) {
            for name in names { try? files.removeItem(atPath: folder + "/" + name) }
        }
        func appears(_ name: String, within seconds: Double) -> Bool {
            let start = Date()
            while !files.fileExists(atPath: folder + "/" + name) {
                if Date().timeIntervalSince(start) > seconds { return false }
                usleep(100_000)
            }
            return true
        }
        func open(_ name: String) -> Bool {
            guard row(containing: Self.threadSubject).waitForExistence(timeout: 20) else { note("NO ROW \(name)"); return false }
            clear("shown")
            note("TAP \(name)")
            openMessage(containing: Self.threadSubject)
            let opened = row(containing: Self.threadSubject).waitForNonExistence(timeout: 15)
            let running = app.state == .runningForeground
            note("RESULT \(name) opened=\(opened) running=\(running)")
            return opened && running
        }
        func back(_ name: String) {
            note("BACK \(name)")
            app.navigationBars.buttons.firstMatch.tap()
        }
        /// Opens a conversation and waits for its text. `arm` names what goes wrong when the text is asked for.
        /// The test tool can also hang meanwhile, so only the app's own log tells what happened.
        func step(_ name: String, arm: String? = nil) -> Bool {
            if let arm { make(arm) }
            defer { clear("arm-launcher", "arm-threads") }
            _ = open(name)
            let shown = appears("shown", within: 75)
            note("TEXT \(name) shown=\(shown)")
            guard app.state == .runningForeground else { note("NOT RUNNING \(name)"); return false }
            back(name)
            return true
        }

        // A run that stopped early is started again and goes on where it was.
        let first = Int(environment["TRIAL_FIRST"] ?? "") ?? 0
        var round = first
        var openings = 0
        while Date() < end {
            // Something is wrong with the check itself. Do not use up the time.
            if round == first + 3, openings == 0 { note("GIVING UP"); break }
            round += 1
            clear("pause", "paused", "shown", "dump-request", "arm-launcher", "arm-threads")
            launch(
                language: "en",
                size: round.isMultiple(of: 2) ? .accessibility3 : .standard,
                environment: ["BREV_TRIAL_DIR": folder, "BREV_TRIAL_STARVE": "none"]
            )
            note("LAUNCH \(round)")
            try? showMailboxes()
            try? openFolder(Labels().inbox)
            let steps: [(String, String?)] = [
                ("normal", nil), ("threads", "arm-threads"), ("normal", nil), ("launcher", "arm-launcher"),
                ("normal", nil), ("threads", "arm-threads"), ("normal", nil), ("launcher", "arm-launcher")
            ]
            for (index, (kind, arm)) in steps.enumerated() {
                // In every other launch iOS already can't start processes at the first opening.
                let first = index == 0 && round.isMultiple(of: 2)
                guard step("round=\(round) opening=\(index + 1) kind=\(first ? "launcher" : kind)", arm: first ? "arm-launcher" : arm)
                else { break }
                openings += 1
            }
            app.terminate()
        }
        note("DONE rounds=\(round) openings=\(openings)")
    }
}
