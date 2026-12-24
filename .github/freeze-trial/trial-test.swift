
// Temporary: only used by the Freeze trial workflow. Removed before review.
extension MailWalkthroughUITests {
    func testFreezeTrial() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = try XCTUnwrap(environment["TRIAL_DIR"])
        let mode = try XCTUnwrap(environment["TRIAL_MODE"])
        let end = Date().addingTimeInterval(60 * (Double(environment["TRIAL_MINUTES"] ?? "") ?? 20))
        func note(_ text: String) {
            let line = String(format: "%.3f TEST ", Date().timeIntervalSince1970) + text + "\n"
            guard let file = FileHandle(forWritingAtPath: folder + "/app.log") else { return }
            file.seekToEndOfFile()
            file.write(Data(line.utf8))
            try? file.close()
        }

        var round = 0
        while Date() < end {
            round += 1
            let norwegian = round.isMultiple(of: 2)
            app = XCUIApplication()
            app.launchEnvironment = [
                "BREV_USE_MOCK": "1", "BREV_UI_TESTING": "1", "OS_ACTIVITY_MODE": "disable", "BREV_TRIAL_DIR": folder
            ]
            app.launchArguments = [
                "-AppleLanguages", norwegian ? "(nb)" : "(en)", "-AppleLocale", norwegian ? "nb_NO" : "en_US",
                "-mail.home.openAtLaunch", "NO"
            ]
            if mode != "textsize" {
                app.launchArguments += [
                    "-UIPreferredContentSizeCategoryName",
                    round % 4 < 2 ? "UICTContentSizeCategoryL" : "UICTContentSizeCategoryAccessibilityXL"
                ]
            }
            app.launch()
            continueAfterFailure = true
            note("LAUNCH \(round) mode=\(mode)")
            let inbox = app.buttons[norwegian ? "Innboks" : "Inbox"].firstMatch
            guard inbox.waitForExistence(timeout: 40) else { note("NO INBOX"); continue }
            for _ in 0 ..< 4 where !inbox.isHittable { app.swipeUp(velocity: .slow) }
            inbox.tap()
            for opening in 1 ... 2 {
                let thread = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Hytte weekend in Hemsedal'")).firstMatch
                guard thread.waitForExistence(timeout: 20) else { note("NO ROW"); break }
                switch mode {
                case "audit":
                    _ = app.screenshot()
                    _ = app.debugDescription
                    try? app.performAccessibilityAudit(for: .all) { _ in true }
                case "textsize":
                    // The Mac changes the simulator's text size, as Control Center does on an iPhone.
                    let size = (round + opening).isMultiple(of: 2) ? "extra-extra-large" : "large"
                    try? size.write(toFile: folder + "/request-size", atomically: true, encoding: .utf8)
                    for _ in 0 ..< 50 where FileManager.default.fileExists(atPath: folder + "/request-size") {
                        Thread.sleep(forTimeInterval: 0.2)
                    }
                default:
                    Thread.sleep(forTimeInterval: 2)
                }
                _ = thread.waitForExistence(timeout: 15)
                note("TAP round=\(round) opening=\(opening)")
                thread.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.8)).tap()
                let opened = thread.waitForNonExistence(timeout: 15)
                note("RESULT round=\(round) opening=\(opening) opened=\(opened) running=\(app.state == .runningForeground)")
                guard opened, app.state == .runningForeground else { break }
                app.navigationBars.buttons.firstMatch.tap()
            }
            app.terminate()
        }
        note("DONE rounds=\(round)")
    }
}
