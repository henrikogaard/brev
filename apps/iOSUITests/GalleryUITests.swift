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

import XCTest

/// Takes Brev's own pictures on fictional mail (`BREV_GALLERY=1`). A step that can't be reached is skipped and noted.
@MainActor
final class GalleryUITests: XCTestCase {
    private var app = XCUIApplication()
    private var look = "light"
    private var device = "ios"

    override func setUp() async throws {
        continueAfterFailure = true
        executionTimeAllowance = 1200
    }

    func testPhoneLight() { phone("light") }
    func testPhoneDark() { phone("dark") }
    func testPadLight() { pad("light") }
    func testPadDark() { pad("dark") }
    func testDuoLight() { duo("light") }
    func testDuoDark() { duo("dark") }

    // MARK: - Devices

    private func phone(_ look: String) {
        self.look = look
        launch()
        openInbox()
        pause(2); shoot("inbox")
        openThread()
        pause(3); shoot("reader")
        if tap("Reply") {
            pause(2)
            app.typeText("Friday at four works. I’ll bring bread.")
            pause(1); shoot("reply")
        }

        launch(ai: true)
        toMailboxes()
        pause(1); shoot("mailboxes")
        if tap("Ask Brev") {
            ask("When is the trip to Hemsedal?")
            shoot("ask")
        }

        launch(home: true)
        toMailboxes()
        _ = tap("Home")
        pause(3); shoot("today")

        launch()
        openInbox()
        if tap("Calendar") {
            pause(3); shoot("calendar")
            if tap("Week") { pause(2); shoot("week") }
            _ = tap("Agenda")
            pause(1)
            if tapText("Winter collection, final pick") { pause(2); shoot("event") }
        }
        launch()
        openInbox()
        if tap("Contacts") {
            pause(3); shoot("contacts")
            if tapText("Kari Nesheim") { pause(2); shoot("contact") }
        }
        launch()
        openInbox()
        if tap("Tasks") { pause(3); shoot("tasks") }

        launch()
        openInbox()
        if tap("Compose") {
            pause(2)
            app.typeText("jonas.ryland@example.org\n")
            let subject = app.textFields.matching(NSPredicate(format: "label == 'Subject' OR placeholderValue == 'Subject'")).firstMatch
            if subject.waitForExistence(timeout: 5) { subject.tap(); subject.typeText("Packing for Hemsedal") }
            let body = app.textViews["Message body"]
            if body.waitForExistence(timeout: 5) {
                body.tap()
                body.typeText("Hi Jonas,\n\nI’ll bring bread and the big thermos. Do we need more firewood?\n\nAlex")
            }
            pause(1); shoot("compose")
        }

        launch()
        toMailboxes()
        if tap("Settings") {
            pause(1); shoot("settings")
            if tap("Appearance") {
                pause(1); shoot("appearance")
                if tapText(look == "dark" ? "Graphite" : "Paper") { pause(2); shoot("picker") }
            }
        }

        launch()
        openInbox()
        if tap("Search") {
            pause(1)
            app.typeText("Hemsedal")
            pause(2); shoot("search")
        }
    }

    private func pad(_ look: String) {
        self.look = look
        device = "ipad"
        launch(ai: true, turned: .landscapeLeft)
        openThread()
        pause(3); shoot("landscape-mail")
        if tap("Calendar") {
            pause(3); shoot("landscape-calendar")
            if tap("Week") { pause(2); shoot("landscape-week") }
        }
        if tap("Mail") { pause(2); _ = tap("Home"); pause(2); shoot("landscape-today") }
        launch(turned: .portrait)
        openThread()
        pause(3); shoot("mail")
    }

    private func duo(_ look: String) {
        self.look = look
        device = "duo"
        launch(turned: .landscapeLeft)
        openThread()
        pause(3); shoot("mail")
        launch(turned: .portrait)
        pause(2); shoot("portrait")
        openThread()
        pause(3); shoot("portrait-reader")
    }

    // MARK: - Steps

    private func launch(ai: Bool = false, home: Bool = false, turned: UIDeviceOrientation = .portrait) {
        let given = ProcessInfo.processInfo.environment
        app.terminate()
        app = XCUIApplication()
        app.launchEnvironment = [
            "BREV_USE_MOCK": "1", "BREV_UI_TESTING": "1", "BREV_GALLERY": "1", "BREV_GALLERY_AI": ai ? "1" : "0",
            "OS_ACTIVITY_MODE": "disable", "TZ": "Europe/Oslo"
        ]
        if let clock = given["GALLERY_CLOCK"], !clock.isEmpty, let target = given["GALLERY_TIME"].flatMap(Double.init) {
            app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = clock
            app.launchEnvironment["CLOCK_SHIFT"] = String(Int(target - Date().timeIntervalSince1970))
        }
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-mail.home.openAtLaunch", home ? "YES" : "NO",
            "-appearance.themeMode", look == "dark" ? "alwaysDark" : "alwaysLight"
        ]
        XCUIDevice.shared.orientation = turned
        app.launch()
        _ = app.windows.firstMatch.waitForExistence(timeout: 30)
        pause(4)
    }

    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// Taps the button with this exact name, whichever of several can be reached.
    private func tap(_ name: String) -> Bool {
        let all = app.buttons.matching(NSPredicate(format: "label == %@", name))
        for _ in 0 ..< 3 {
            if all.firstMatch.waitForExistence(timeout: 4), let one = all.allElementsBoundByIndex.first(where: \.isHittable) {
                one.tap()
                return true
            }
            if app.collectionViews.firstMatch.exists { app.swipeUp(velocity: .slow) }
        }
        note("no button \(name)")
        return false
    }

    private func tapText(_ text: String) -> Bool {
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        guard all.firstMatch.waitForExistence(timeout: 6),
              let one = all.allElementsBoundByIndex.last(where: \.isHittable) else { note("no text \(text)"); return false }
        one.tap()
        return true
    }

    private func toMailboxes() {
        for _ in 0 ..< 3 where !app.descendants(matching: .any)["mail.home"].firstMatch.isHittable {
            let back = app.navigationBars.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label IN {'Back', 'Mailboxes'}")).firstMatch
            guard back.waitForExistence(timeout: 5) else { break }
            back.tap()
            pause(1.5)
        }
    }

    private func openInbox() {
        if row("A weekend in Hemsedal").waitForExistence(timeout: 6) { return }
        toMailboxes()
        _ = tap("Inbox")
        _ = row("A weekend in Hemsedal").waitForExistence(timeout: 10)
    }

    private func openThread() {
        let thread = row("A weekend in Hemsedal")
        guard thread.waitForExistence(timeout: 15) else { note("no thread"); return }
        thread.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.8)).tap()
    }

    private func row(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func ask(_ question: String) {
        pause(2)
        let field = app.descendants(matching: .any).matching(NSPredicate(
            format: "(elementType == 48 OR elementType == 49 OR elementType == 52)"
        )).firstMatch
        guard field.waitForExistence(timeout: 6) else { note("no question field"); return }
        field.tap()
        field.typeText(question)
        if !tap("Send") { _ = tap("Ask") }
        pause(5)
    }

    private func note(_ text: String) {
        let attachment = XCTAttachment(string: text + "\n\n" + app.debugDescription)
        attachment.name = "\(device)-NOTE-\(text.replacingOccurrences(of: " ", with: "-"))-\(look)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
        attachment.name = "\(device)-\(name)-\(look)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
