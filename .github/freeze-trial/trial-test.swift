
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
        /// Opens a conversation as usual. Asks for a dump when the text takes long.
        func normal(_ name: String) -> Bool {
            guard open(name) else { return false }
            var shown = appears("shown", within: 14)
            if !shown {
                make("dump-request", "late")
                shown = appears("shown", within: 76)
            }
            note("TEXT \(name) shown=\(shown)")
            back(name)
            return true
        }
        /// Opens a conversation while iOS can't start any process, and then lets it.
        func paused(_ name: String, leftEarly: Int) -> Bool {
            clear("paused", "resumed")
            make("pause")
            defer { clear("pause") }
            guard appears("paused", within: 10) else { note("NOT PAUSED \(name)"); return false }
            for number in 0 ..< leftEarly {
                guard open("\(name) left=\(number + 1)") else { return false }
                back("\(name) left=\(number + 1)")
            }
            guard open(name) else { return false }
            var shown = appears("shown", within: 12)
            if !shown {
                make("dump-request", leftEarly == 0 ? "single" : "crowd")
                shown = appears("shown", within: 13)
            }
            note("WHILE PAUSED \(name) shown=\(shown)")
            clear("pause")
            guard appears("resumed", within: 10) else { note("NOT RESUMED \(name)"); return false }
            if !shown { shown = appears("shown", within: 60) }
            note("TEXT \(name) shown=\(shown)")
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
            clear("pause", "paused", "resumed", "shown", "dump-request")
            launch(
                language: "en",
                size: round.isMultiple(of: 2) ? .accessibility3 : .standard,
                environment: ["BREV_TRIAL_DIR": folder, "BREV_TRIAL_STARVE": "none"]
            )
            note("LAUNCH \(round)")
            try? showMailboxes()
            try? openFolder(Labels().inbox)
            // The first opening of launch 2 was slow in all four jobs without a load. It came after an audit.
            if (round - 1) % 4 < 2 {
                note("AUDIT")
                try? capture("inbox")
            }
            let steps: [() -> Bool] = [
                { normal("round=\(round) opening=1 kind=normal") },
                { normal("round=\(round) opening=2 kind=normal") },
                { paused("round=\(round) opening=3 kind=single", leftEarly: 0) },
                { normal("round=\(round) opening=4 kind=normal") },
                { paused("round=\(round) opening=5 kind=crowd", leftEarly: 3) },
                { normal("round=\(round) opening=6 kind=normal") }
            ]
            for step in steps {
                guard step() else { break }
                openings += 1
            }
            app.terminate()
        }
        note("DONE rounds=\(round) openings=\(openings)")
    }
}
