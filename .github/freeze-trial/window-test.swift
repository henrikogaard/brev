
// Temporary: only used by the iPad window check. Removed before review.
extension MailWalkthroughUITests {
    func testOpenInNewWindow() throws {
        let folder = try XCTUnwrap(ProcessInfo.processInfo.environment["TRIAL_DIR"])
        var log = ""
        func note(_ text: String) {
            log += text + "\n"
            try? Data(log.utf8).write(to: URL(fileURLWithPath: folder + "/window.log"))
        }
        func picture(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
            try? Data(app.debugDescription.utf8).write(to: URL(fileURLWithPath: folder + "/\(name).txt"))
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        for (name, subject) in [("thread", Self.threadSubject), ("single", "Garage door remotes")] {
            launch()
            continueAfterFailure = true
            sleep(5)
            let entry = row(containing: subject)
            for _ in 0 ..< 5 where !entry.waitForExistence(timeout: 5) || !entry.isHittable { app.swipeUp(velocity: .slow) }
            guard entry.exists else { note("\(name): NO ROW"); picture("\(name)-0-no-row"); continue }
            openMessage(containing: subject)
            sleep(4)
            picture("\(name)-1-reader")
            let more = app.buttons.matching(NSPredicate(format: "label == 'More message actions'")).allElementsBoundByIndex
            note("\(name): \(more.count) menus, \(app.windows.count) windows")
            var opened = false
            for menu in more where menu.isHittable && !opened {
                menu.tap()
                sleep(1)
                let item = app.buttons["Open in New Window"].firstMatch
                picture("\(name)-2-menu")
                if item.exists, item.isHittable {
                    item.tap()
                    opened = true
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
                    sleep(1)
                }
            }
            sleep(8)
            picture("\(name)-3-after")
            note("\(name): tapped=\(opened), \(app.windows.count) windows, running=\(app.state == .runningForeground)")
            app.terminate()
        }
    }
}
