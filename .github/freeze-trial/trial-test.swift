
// Temporary: only used by the Freeze trial workflow. Removed before review.
extension MailWalkthroughUITests {
    func testFreezeTrial() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = try XCTUnwrap(environment["TRIAL_DIR"])
        let end = Date().addingTimeInterval(60 * (Double(environment["TRIAL_MINUTES"] ?? "") ?? 20))
        func note(_ text: String) {
            let line = String(format: "%.3f TEST ", Date().timeIntervalSince1970) + text + "\n"
            guard let file = FileHandle(forWritingAtPath: folder + "/app.log") else { return }
            file.seekToEndOfFile()
            file.write(Data(line.utf8))
            try? file.close()
        }

        // A run that stopped early is started again and goes on where it was.
        let first = Int(environment["TRIAL_FIRST"] ?? "") ?? 0
        var round = first
        var openings = 0
        while Date() < end {
            // Something is wrong with the trial itself. Do not use up the time.
            if round == first + 3, openings == 0 { note("GIVING UP"); break }
            round += 1
            let norwegian = round.isMultiple(of: 2)
            // Four launches with the audits of the walkthrough, then four as a person would do it.
            let audits = (round - 1) % 8 < 4
            let labels = norwegian ? Labels.norwegian : Labels()
            launch(
                language: norwegian ? "nb" : "en",
                size: (round - 1) % 4 < 2 ? .standard : .accessibility3,
                environment: ["BREV_TRIAL_DIR": folder, "BREV_TRIAL_STARVE": environment["TRIAL_STARVE"] ?? "0"]
            )
            note("LAUNCH \(round) audits=\(audits)")
            try? showMailboxes()
            if audits { try? capture("mailboxes") }
            try? openFolder(labels.inbox)
            for opening in 1 ... 2 {
                guard row(containing: Self.threadSubject).waitForExistence(timeout: 20) else { note("NO ROW"); break }
                if audits { try? capture("inbox") }
                note("TAP round=\(round) opening=\(opening) audits=\(audits)")
                openMessage(containing: Self.threadSubject)
                let opened = row(containing: Self.threadSubject).waitForNonExistence(timeout: 15)
                let running = app.state == .runningForeground
                note("RESULT round=\(round) opening=\(opening) audits=\(audits) opened=\(opened) running=\(running)")
                openings += 1
                guard opened, running, opening == 1 else { break }
                app.navigationBars.buttons.firstMatch.tap()
            }
            app.terminate()
        }
        note("DONE rounds=\(round) openings=\(openings)")
    }
}
