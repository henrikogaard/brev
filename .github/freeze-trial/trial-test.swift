
// Temporary: only used by the Reader stall check workflow. Removed before review.
extension MailWalkthroughUITests {
    func testFreezeTrial() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = try XCTUnwrap(environment["TRIAL_DIR"])
        let mode = environment["TRIAL_STARVE"] ?? "none"
        let end = Date().addingTimeInterval(60 * (Double(environment["TRIAL_MINUTES"] ?? "") ?? 20))
        func note(_ text: String) {
            let line = String(format: "%.3f TEST ", Date().timeIntervalSince1970) + text + "\n"
            for name in ["app.log", "events.log"] {
                guard let file = FileHandle(forWritingAtPath: folder + "/" + name) else { continue }
                file.seekToEndOfFile()
                file.write(Data(line.utf8))
                try? file.close()
            }
        }

        // A run that stopped early is started again and goes on where it was.
        let first = Int(environment["TRIAL_FIRST"] ?? "") ?? 0
        var round = first
        var openings = 0
        while Date() < end {
            // Something is wrong with the check itself. Do not use up the time.
            if round == first + 3, openings == 0 { note("GIVING UP"); break }
            round += 1
            for name in ["block", "release", "shown"] { try? FileManager.default.removeItem(atPath: folder + "/" + name) }
            launch(
                language: "en",
                size: round.isMultiple(of: 2) ? .accessibility3 : .standard,
                environment: [
                    "BREV_TRIAL_DIR": folder,
                    "BREV_TRIAL_STARVE": mode,
                    "BREV_TRIAL_LOOPS": environment["TRIAL_LOOPS"] ?? "plain"
                ]
            )
            note("LAUNCH \(round)")
            try? showMailboxes()
            try? openFolder(Labels().inbox)
            // Most known stalls came in launches with the accessibility audit.
            let audits = (round - 1) % 4 < 2
            for opening in 1 ... 8 {
                guard row(containing: Self.threadSubject).waitForExistence(timeout: 20) else { note("NO ROW"); break }
                if audits, opening <= 2 {
                    note("AUDIT")
                    try? capture("inbox")
                }
                if mode == "later", opening == 2 {
                    // The old code freezes on the first opening under a block. From here on both versions carry the same load.
                    _ = FileManager.default.createFile(atPath: folder + "/block", contents: nil)
                    sleep(2)
                }
                // Every other time, go back before the message text has loaded and see how the next opening goes.
                let early = opening.isMultiple(of: 2) == (mode == "later")
                let name = "round=\(round) opening=\(opening) audits=\(audits) early=\(early)"
                try? FileManager.default.removeItem(atPath: folder + "/shown")
                note("TAP \(name)")
                openMessage(containing: Self.threadSubject)
                let opened = row(containing: Self.threadSubject).waitForNonExistence(timeout: 15)
                let running = app.state == .runningForeground
                note("RESULT \(name) opened=\(opened) running=\(running)")
                openings += 1
                // The outside recorder steps in when an opening stalls. Such a launch is over.
                guard opened, running, !FileManager.default.fileExists(atPath: folder + "/release") else { break }
                if early {
                    note("BACK \(name)")
                    app.navigationBars.buttons.firstMatch.tap()
                    continue
                }
                let start = Date()
                var shown = false
                while !shown, Date().timeIntervalSince(start) < 20 {
                    usleep(200_000)
                    shown = FileManager.default.fileExists(atPath: folder + "/shown")
                }
                note("TEXT \(name) shown=\(shown)")
                sleep(1)
                if !shown || (round <= first + 2 && opening <= 2) {
                    try? XCUIScreen.main.screenshot().pngRepresentation
                        .write(to: URL(fileURLWithPath: folder + "/\(shown ? "ok" : "notext")-\(round)-\(opening).png"))
                }
                note("BACK \(name)")
                app.navigationBars.buttons.firstMatch.tap()
            }
            app.terminate()
        }
        note("DONE rounds=\(round) openings=\(openings)")
    }
}
